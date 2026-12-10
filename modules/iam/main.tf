locals {
  account_id = try(split(":", var.oidc_provider_trn)[3], "")
  roles = {
    substrate = {
      name     = "SubstrateRole-${var.cluster_id}"
      subjects = ["ate-system:atelet", "ate-system:ate-api-server", "ate-system:substrate-stack-storage"]
    }
    cr = {
      name     = "SubstrateCRRole-${var.cluster_id}"
      subjects = ["ate-system:atelet"]
    }
    csi = {
      name     = "SubstrateCSIRole-${var.cluster_id}"
      subjects = ["kube-system:csi-fsx-controller", "kube-system:fsx-agent"]
    }
    identity = {
      name     = "SubstrateIdentityRole-${var.cluster_id}"
      subjects = ["agent-identity-system:vke-credential-provider"]
    }
  }

  enabled_policies = toset(concat(
    ["substrate", "identity"],
    var.cr_allow_all_repositories || length(var.cr_repositories) > 0 ? ["cr"] : [],
    var.csi_allow_all_storage || length(local.csi_buckets) + length(var.csi_efs_access_points) > 0 ? ["csi"] : []
  ))

  bucket_actions       = ["tos:HeadBucket", "tos:ListBucket"]
  object_write_actions = ["tos:PutObject", "tos:DeleteObject", "tos:AbortMultipartUpload", "tos:ListMultipartUploadParts"]
  object_actions       = concat(["tos:GetObject"], local.object_write_actions)
  mount_actions        = ["efs:ClientMount", "efs:ClientWrite", "efs:ClientRootAccess"]
  lookup_actions       = ["efs:DescribeAccessPoints", "efs:VerifyAccessPoint"]

  csi_buckets               = sort(concat(var.csi_tos_bucket_names, var.csi_tos_buckets[*].bucket_name))
  csi_writable_buckets      = sort(concat(var.csi_tos_bucket_names, [for b in var.csi_tos_buckets : b.bucket_name if !b.read_only]))
  csi_has_read_only_buckets = length(local.csi_writable_buckets) < length(local.csi_buckets)
  efs_file_systems          = sort(distinct([for ap in var.csi_efs_access_points : ap.file_system_trn]))
  cr_prefix                 = "trn:cr:${var.region}:${local.account_id}:"

  csi_statements = concat(
    var.csi_allow_all_storage || length(local.csi_buckets) > 0 ? [
      {
        Effect   = "Allow"
        Action   = local.bucket_actions
        Resource = var.csi_allow_all_storage ? ["*"] : [for b in local.csi_buckets : "trn:tos:::${b}"]
      },
      {
        Effect   = "Allow"
        Action   = local.csi_has_read_only_buckets ? ["tos:GetObject"] : local.object_actions
        Resource = var.csi_allow_all_storage ? ["*"] : [for b in local.csi_buckets : "trn:tos:::${b}/*"]
      }
    ] : [],
    local.csi_has_read_only_buckets && length(local.csi_writable_buckets) > 0 ? [{
      Effect   = "Allow"
      Action   = local.object_write_actions
      Resource = [for b in local.csi_writable_buckets : "trn:tos:::${b}/*"]
    }] : [],
    var.csi_allow_all_storage ? [{ Effect = "Allow", Action = local.mount_actions, Resource = ["*"] }] : [],
    [for ap in var.csi_efs_access_points : {
      Effect    = "Allow"
      Action    = ap.read_only ? ["efs:ClientMount"] : local.mount_actions
      Resource  = [ap.file_system_trn]
      Condition = { StringEquals = { "volc:RequestTag/accesspoint" = ap.access_point_id } }
    }],
    var.csi_allow_all_storage || length(local.efs_file_systems) > 0 ? [{
      Effect   = "Allow"
      Action   = local.lookup_actions
      Resource = var.csi_allow_all_storage ? ["*"] : local.efs_file_systems
    }] : []
  )

  policy_documents = {
    substrate = jsonencode({ Statement = [
      { Effect = "Allow", Action = local.bucket_actions, Resource = ["trn:tos:::${var.tos_bucket_name}"] },
      { Effect = "Allow", Action = local.object_actions, Resource = ["trn:tos:::${var.tos_bucket_name}/*"] }
    ] })
    identity = jsonencode({ Statement = [{
      Effect   = "Allow"
      Action   = ["id:GetWorkloadAccessTokenForJWT", "id:GetResourceApiKey", "id:GetUserPool", "id:GetUserPoolClient", "id:GetUser"]
      Resource = ["*"]
    }] })
    csi = jsonencode({ Statement = local.csi_statements })
    cr = jsonencode({ Statement = [
      {
        Effect   = "Allow"
        Action   = ["cr:ListDomains", "cr:GetAuthorizationToken"]
        Resource = var.cr_allow_all_repositories ? ["*"] : sort(distinct([for r in var.cr_repositories : "${local.cr_prefix}instance/${r.registry}"]))
      },
      {
        Effect   = "Allow"
        Action   = ["cr:PullRepository"]
        Resource = var.cr_allow_all_repositories ? ["*"] : sort(distinct([for r in var.cr_repositories : "${local.cr_prefix}repository/${r.registry}/${r.namespace}/${r.repository}"]))
      }
    ] })
  }
}

resource "volcenginecc_iam_policy" "workload" {
  for_each        = local.enabled_policies
  policy_name     = "${var.name_prefix}-${each.key}-policy"
  policy_type     = "Custom"
  description     = "Substrate cluster ${each.key} permissions"
  policy_document = local.policy_documents[each.key]

  lifecycle {
    precondition {
      condition     = length(var.csi_tos_buckets) == 0 || length(var.csi_tos_bucket_names) == 0
      error_message = "csi_tos_buckets 与旧参数 csi_tos_bucket_names 不能同时填写。"
    }
    precondition {
      condition     = !var.csi_allow_all_storage || length(local.csi_buckets) + length(var.csi_efs_access_points) == 0
      error_message = "全量存储授权与 CSI 桶或接入点清单不能同时填写。"
    }
    precondition {
      condition = alltrue([for trn in local.efs_file_systems :
        startswith(trn, "trn:efs:${var.region}:${local.account_id}:")
      ])
      error_message = "EFS 文件系统 TRN 的地域和账号须与目标 VKE 集群一致。"
    }
    precondition {
      condition     = !var.cr_allow_all_repositories || length(var.cr_repositories) == 0
      error_message = "全量仓库授权与 cr_repositories 清单不能同时填写。"
    }
  }
}

resource "volcenginecc_iam_role" "workload" {
  for_each             = local.roles
  role_name            = each.value.name
  display_name         = each.value.name
  description          = "Substrate cluster ${each.key} role"
  max_session_duration = each.key == "identity" ? 7200 : 3600
  tags                 = length(var.tags) > 0 ? var.tags : null

  trust_policy_document = jsonencode({
    Statement = [for subject in each.value.subjects : {
      Effect    = "Allow"
      Action    = ["sts:AssumeRoleWithOIDC"]
      Principal = { Federated = [var.oidc_provider_trn] }
      Condition = { StringLike = {
        "oidc:iss" = var.irsa_issuer
        "oidc:aud" = "sts.volcengine.com"
        "oidc:sub" = "system:serviceaccount:${subject}"
      } }
    }]
  })

  policies = [for purpose, policy in volcenginecc_iam_policy.workload : {
    policy_name = policy.policy_name
    policy_type = "Custom"
  } if purpose == each.key]

  lifecycle {
    precondition {
      condition     = trimspace(var.irsa_issuer) != "" && can(regex("^trn:iam::[0-9]+:oidc-provider/", var.oidc_provider_trn))
      error_message = "集群 IRSA 必须返回 Issuer 和包含当前账号的 OIDC Provider TRN。"
    }
  }
}

moved {
  from = volcenginecc_iam_policy.substrate
  to   = volcenginecc_iam_policy.workload["substrate"]
}
moved {
  from = volcenginecc_iam_policy.identity
  to   = volcenginecc_iam_policy.workload["identity"]
}
moved {
  from = volcenginecc_iam_policy.csi
  to   = volcenginecc_iam_policy.workload["csi"]
}
moved {
  from = volcenginecc_iam_role.substrate
  to   = volcenginecc_iam_role.workload["substrate"]
}
moved {
  from = volcenginecc_iam_role.csi
  to   = volcenginecc_iam_role.workload["csi"]
}
