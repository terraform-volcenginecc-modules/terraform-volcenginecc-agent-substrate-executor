variable "name_prefix" {
  type        = string
  description = "四个用途的自定义策略命名前缀。"
}

variable "tos_bucket_name" {
  type        = string
  description = "授权 Substrate 角色访问的指定快照 TOS 桶名称。"
}

variable "irsa_issuer" {
  type        = string
  description = "目标 VKE 集群的 IRSA OIDC Issuer URL。"
}

variable "oidc_provider_trn" {
  type        = string
  description = "目标 VKE 集群的 OIDC Identity Provider TRN。"
}

variable "tags" {
  type = list(object({
    key   = string
    value = string
  }))
  description = "绑定到 IAM 角色的自定义标签列表。"
}

variable "csi_allow_all_storage" {
  type        = bool
  description = "允许 CSI 读写全部 TOS 和 EFS。开启时所有 CSI 清单须为空。"
  nullable    = false
}

variable "csi_tos_buckets" {
  type = list(object({
    bucket_name = string
    read_only   = optional(bool, false)
  }))
  description = "CSI 挂载的 TOS 桶清单。read_only 默认 false（读写）。"
  nullable    = false
  default     = []

  validation {
    condition = try(
      length(distinct(var.csi_tos_buckets[*].bucket_name)) == length(var.csi_tos_buckets) &&
      alltrue([for b in var.csi_tos_buckets : can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", b.bucket_name))]), false
    )
    error_message = "CSI 桶清单须填写准确桶名，同一桶名只能出现一次。"
  }
}

variable "csi_tos_bucket_names" {
  type        = list(string)
  description = "旧版 CSI 读写桶名清单，与 csi_tos_buckets 互斥。"
  nullable    = false
  default     = []

  validation {
    condition = length(distinct(var.csi_tos_bucket_names)) == length(var.csi_tos_bucket_names) && alltrue([
      for b in var.csi_tos_bucket_names : can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", b))
    ])
    error_message = "CSI 桶清单须填写准确桶名，同一桶名只能出现一次。"
  }
}

variable "csi_efs_access_points" {
  type = list(object({
    file_system_trn = string
    access_point_id = string
    read_only       = optional(bool, false)
  }))
  description = "EFS 文件系统完整 TRN 与接入点 ID 清单。read_only 默认 false（读写）。"
  nullable    = false
  default     = []

  validation {
    condition = try(
      length(distinct([
        for ap in var.csi_efs_access_points : [ap.file_system_trn, ap.access_point_id]
        ])) == length(var.csi_efs_access_points) && alltrue([
        for ap in var.csi_efs_access_points :
        regex("^trn:efs:[a-z0-9-]+:[0-9]+:([a-z]+)/efs-[a-z0-9-]+$", ap.file_system_trn)[0] == "filesystem" &&
        can(regex("^ap-[a-z0-9-]+$", ap.access_point_id))
      ]), false
    )
    error_message = "EFS 清单须填写具体文件系统的完整 TRN 和接入点 ID，不得使用通配符或重复组合。"
  }
}

variable "cr_allow_all_repositories" {
  type        = bool
  description = "允许拉取全部 CR 仓库镜像。开启时仓库清单须为空。"
  nullable    = false
}

variable "cr_repositories" {
  type        = list(object({ registry = string, namespace = string, repository = string }))
  description = "本地域私有仓库清单，只填写实例名、命名空间和仓库名。"
  nullable    = false
}

variable "cluster_id" {
  type = string
}

variable "region" {
  type = string
}
