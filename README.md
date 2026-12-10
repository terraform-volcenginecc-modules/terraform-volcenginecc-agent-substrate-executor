# Agent Substrate and Agent Executor Cluster Preparation Solution

This template prepares Volcengine VKE infrastructure for AgentKit by orchestrating network provisioning or validation, a private TOS snapshot bucket, a managed VKE cluster with IRSA and certificate feature gates enabled, a fixed-size worker node pool, 3 foundation addons, and 4 cluster-specific workload IAM roles, together with read-only preflight and post-deployment verification scripts.

## 1. Business Background

Before AgentKit can deploy Agent Substrate and AX sandbox workloads, the target environment must satisfy strict prerequisites:

- **Strict node and network constraints**: Sandbox runtimes require x86_64 Ubuntu 24.04 nodes with Linux kernel `>= 6.6`, `>= 8` vCPU, at least `2` fixed nodes (default `32` vCPU per node), `>= 40` GiB system disks, and a dedicated data disk, along with dual-AZ control-plane placement, sufficient free subnet IPs, and an isolated Service CIDR.
- **Strict identity isolation and certificate prerequisites**: The cluster must enable private API Server access, Pod public egress, IRSA, and three certificate feature gates (`ClusterTrustBundle`, `ClusterTrustBundleProjection`, and `PodCertificateRequest`). Substrate snapshots, CR private image pulls, CSI storage, and Agent Identity each require an isolated OIDC-trusted IAM role with least-privilege permissions.
- **Error-prone addon and node bootstrap setup**: Beyond preinstalling `core-dns`, `csi-ebs`, and managed `fsxset-controller`, each node must persistently bind-mount `/var/lib/ate` and `/var/lib/objectstore-plugin` onto its data disk and optionally configure node-local anonymous prewarming for public sandbox images.

This solution packages network validation, bucket preparation, VKE cluster and node bootstrap, and four-role least-privilege IAM into a reusable Terraform template with standardized outputs, reducing manual setup omissions and environment drift.

## 2. Solution Overview

The root module orchestrates five local child modules (`catalog`, `network`, `tos`, `vke`, and `iam`): it resolves regional instance types, default Ubuntu 24.04 image, and dual-AZ mappings, provisions or validates the VPC and TOS snapshot bucket, creates a Kubernetes `>= 1.36` VKE cluster followed in parallel by the worker node pool and 3 foundation addons, and finally provisions 4 OIDC workload roles with on-demand custom policies.

- **Flexible VPC and TOS bucket modes**: Uses `create_vpc` to reuse an existing VPC/subnets (default `false`) or provision `1` new VPC and `2` dual-AZ subnets, and `use_existing_tos_bucket` to create (default `false`) or validate an existing `substrate-` prefixed private standard FNS TOS bucket while outputting its regional S3-compatible internal endpoint.
- **Ready-to-use cluster foundation and node initialization**: Enables `VpcCniShared`, private API Server access, Pod public egress, IRSA, the `app=substrate` tag, and control-plane plus node kubelet certificate feature gates. Each node mounts a data disk at `/mnt/vke-data`, persists Substrate directory bind mounts, and optionally installs `agentkit-image-prewarm.timer` via `sandbox_prewarm_images` for anonymous public image prewarming.
- **Least-privilege four-role isolation**: Role names include the cluster ID (`<RolePrefix>-<cluster_id>`), and each role trusts only its dedicated Kubernetes ServiceAccount OIDC subjects. Substrate is scoped to the snapshot bucket and Identity uses its dedicated policy; CSI and CR have no policies attached by default and receive custom policies only when their lists are populated or allow-all toggles are enabled.

For existing stack upgrades, review role replacements, policy detachments, and node pool changes in the execution plan; if roles change, downstream consumers must switch to the new role names and TRNs.

```mermaid
flowchart LR
  classDef main fill:#EAF4FF,stroke:#5B8FF9,color:#1D2129,stroke-width:1.5px;
  classDef note fill:#FFFDE7,stroke:#FBC02D,color:#4E342E,stroke-dasharray:4 2;

  subgraph NET["Network Module (modules/network)"]
    NVPC["create_vpc=true<br/>Create 1 VPC + 2 dual-AZ subnets"]:::note
    EVPC["create_vpc=false (default)<br/>Validate existing VPC & subnets"]:::main
  end

  subgraph TOS["Object Storage Module (modules/tos)"]
    BKT["volcenginecc_tos_bucket<br/>Create (default) or reuse substrate-*"]:::main
  end

  subgraph VKE["VKE Foundation Module (modules/vke)"]
    CLU["volcenginecc_vke_cluster (x1)<br/>K8s>=1.36 / IRSA / Cert Gates / app=substrate"]:::main
    NP["volcenginecc_vke_node_pool (x1)<br/>Default: 2 × 32 vCPU G4i / Ubuntu 24.04 / Data Disk"]:::main
    BASE["Preinstalled Core Addons (x2)<br/>core-dns + csi-ebs"]:::main
    FSX["Preinstalled FSX Addon (x1)<br/>fsxset-controller"]:::main
  end

  subgraph IAM["IAM Module (modules/iam)"]
    SUBIAM["Substrate + Identity roles and policies"]:::main
    CSIIAM["CSI + CR roles and optional policies"]:::main
  end

  subgraph EXT["Cluster Verification and Setup"]
    OUT["13 Outputs & scripts/verify_bootstrap.py"]:::note
    OUT --> AK["Use the cluster in AgentKit (recommended)"]:::note
    OUT -.-> MAN["Deploy in the VKE console (optional)"]:::note
  end

  NVPC -.-> CLU
  EVPC --> CLU
  NVPC -.-> NP
  EVPC --> NP
  BKT --> CLU
  CLU --> NP
  CLU --> BASE
  CLU --> FSX
  CLU -- "irsa_issuer / oidc_trn" --> SUBIAM
  BKT --> SUBIAM
  CLU -- "irsa_issuer / oidc_trn" --> CSIIAM
  CLU -.-> OUT
  NP -.-> OUT
  SUBIAM --> OUT
  CSIIAM --> OUT
  BKT --> OUT
```

Diagram notes: Solid nodes represent the **12** cloud resources created under variable defaults (`create_vpc = false`, `use_existing_tos_bucket = false`, and no CSI/CR authorization configured). Enabling `create_vpc = true` adds **3** network resources (**15** total with the root `terraform.tfvars` example); setting `use_existing_tos_bucket = true` removes **1** created bucket (**11** total); enabling CSI or CR authorization adds **1** policy resource each (**11**–**17** total). `modules/catalog` provides local static mappings only and creates no cloud resources.

## 3. IaC Design

### 3.1 Resource Inventory

Under variable defaults (`create_vpc = false`, `use_existing_tos_bucket = false`, and no CSI/CR authorization enabled), this template creates **12** cloud resources; the root `terraform.tfvars` ships with a `create_vpc = true` example creating **15** cloud resources. Depending on network, bucket, and CSI/CR authorization toggles, total created resources range from **11** to **17**:

| Terraform Resource | Count | Purpose |
| --- | --- | --- |
| `volcenginecc_vpc_vpc` | 0 (1 when `create_vpc = true`) | When `create_vpc = true`, creates `${name_prefix}-vpc` |
| `volcenginecc_vpc_subnet` | 0 (2 when `create_vpc = true`) | When `create_vpc = true`, creates 2 dual-AZ subnets shared by control plane, nodes, and pods |
| `volcenginecc_tos_bucket` | 1 (0 when `use_existing_tos_bucket = true`) | Creates a private standard FNS TOS snapshot bucket for Substrate; reuse mode only validates read-only without destroying |
| `volcenginecc_vke_cluster` | 1 | Creates a Kubernetes `>= 1.36` cluster with `VpcCniShared`, private API Server, Pod public egress, IRSA, control-plane certificate feature gates, and `app=substrate` tag (deletion protection defaults to off via `cluster_delete_protection_enabled`) |
| `volcenginecc_vke_node_pool` | 1 | Creates a fixed `node_count` (`>= 2`) worker node pool with `>= 8` vCPU, Ubuntu 24.04, kubelet certificate feature gates, a default 80 GiB system disk and 300 GiB FlexPL data disk (mounted at `/mnt/vke-data`), optional sandbox image prewarming, and no public IPs |
| `volcenginecc_vke_addon` | 3 | Pre-installs 3 foundation addons: `core-dns` (`Unmanaged`), `csi-ebs` (`Unmanaged`), and `fsxset-controller` (`Managed`) |
| `volcenginecc_iam_policy` | 2–4 | Creates 2 policies by default (Substrate, Identity), plus 1 additional custom policy (`${name_prefix}-<purpose>-policy`) for each enabled CSI or CR scope |
| `volcenginecc_iam_role` | 4 | Creates 4 cluster OIDC workload roles: `SubstrateRole-<cluster_id>`, `SubstrateCRRole-<cluster_id>`, `SubstrateCSIRole-<cluster_id>`, and `SubstrateIdentityRole-<cluster_id>` |

Read-only data sources note: The template reads `volcenginecc_vpc_vpc`, `volcenginecc_vpc_subnet`, `volcenginecc_tos_bucket`, and `volcenginecc_ecs_image` as needed. These do not count toward created resources and are not deleted when the stack is destroyed.

### 3.2 Project Structure

```text
modules/
  catalog/
    g4_catalog.tf.json
    outputs.tf
    variables.tf
  iam/
    main.tf
    outputs.tf
    variables.tf
    versions.tf
  network/
    main.tf
    outputs.tf
    variables.tf
    versions.tf
  tos/
    main.tf
    outputs.tf
    variables.tf
    versions.tf
  vke/
    main.tf
    outputs.tf
    variables.tf
    versions.tf
scripts/
  cloud_api.py
  g4_catalog.py
  preflight_check.py
  storage_scope.py
  verify_bootstrap.py
.gitattributes
.gitignore
README.md
README.zh-CN.md
main.tf
outputs.tf
providers.tf
terraform.tfvars
variables.tf
versions.tf
```

- **Root module (`main.tf`, `variables.tf`, `outputs.tf`, `providers.tf`, `versions.tf`, `terraform.tfvars`)**: Configures the provider, validates template inputs, resolves regional instance family defaults, wires child modules, and exposes the `13` outputs.
- **Catalog module (`modules/catalog`)**: Uses the static mapping `modules/catalog/g4_catalog.tf.json` to resolve candidate instance types, default Ubuntu 24.04 image, default dual AZs, and per-zone SKU support from `region`, `instance_family`, and `vcpu` (creates no cloud resources).
- **Network module (`modules/network`)**: Handles both `create_vpc` creation and existing-network validation (CIDR isolation, dual-AZ spread, free IPs).
- **TOS module (`modules/tos`)**: Creates or validates the `substrate-` prefixed TOS bucket and outputs the regional `tos_s3_internal_endpoint`.
- **VKE module (`modules/vke`)**: Validates image architecture and prerequisites, creates the cluster with IRSA and control-plane certificate feature gates, then starts in parallel the worker node pool (with kubelet certificate feature gates, data disk bind mounts, and optional sandbox image prewarming) and each of the three addons (`core-dns`, `csi-ebs`, `fsxset-controller`).
- **IAM module (`modules/iam`)**: Creates 4 independent workload roles trusting the cluster OIDC provider and attaches 2–4 custom policies according to authorization inputs.
- **Helper scripts (`scripts/`)**: Provides Python `3.9+` standard-library tools for read-only preflight checks and post-deployment verification.

### 3.3 Key Code Examples

Root `main.tf` invokes `catalog` to resolve regional defaults and wires the `network`, `tos`, `vke`, and `iam` child modules:

```hcl
module "catalog" {
  source          = "./modules/catalog"
  region          = var.region
  instance_family = var.instance_family
  vcpu            = var.vcpu
}

locals {
  resolved_image_id           = var.image_id != "" ? var.image_id : module.catalog.selection.image_id
  resolved_availability_zones = length(var.availability_zones) > 0 ? var.availability_zones : module.catalog.selection.availability_zones
}

module "network" {
  source = "./modules/network"

  region                   = var.region
  name_prefix              = var.name_prefix
  create_vpc               = var.create_vpc
  vpc_cidr                 = var.vpc_cidr
  subnet_cidrs             = var.subnet_cidrs
  availability_zones       = local.resolved_availability_zones
  vpc_id                   = var.vpc_id
  control_plane_subnet_ids = var.control_plane_subnet_ids
  node_subnet_ids          = var.node_subnet_ids
  pod_subnet_ids           = var.pod_subnet_ids
  service_cidr             = var.service_cidr
  node_count               = var.node_count
  project_name             = var.project_name
  tags                     = var.tags
}

module "tos" {
  source = "./modules/tos"

  region                  = var.region
  use_existing_tos_bucket = var.use_existing_tos_bucket
  tos_bucket_name         = var.tos_bucket_name
  project_name            = var.project_name
  tags                    = var.tags
}

module "vke" {
  source = "./modules/vke"

  region                      = var.region
  name_prefix                 = var.name_prefix
  create_vpc                  = var.create_vpc
  vpc_id                      = module.network.vpc_id
  control_plane_subnet_ids    = module.network.control_plane_subnet_ids
  node_subnet_ids             = module.network.node_subnet_ids
  pod_subnet_ids              = module.network.pod_subnet_ids
  existing_network_checks     = module.network.existing_checks
  tos_bucket_name             = module.tos.tos_bucket_name
  existing_bucket_region_ok   = module.tos.existing_bucket_region_ok
  node_availability_zones     = module.network.node_availability_zones
  zone_support                = module.catalog.selection.zone_support
  instance_types              = module.catalog.selection.instance_types
  image_id                    = local.resolved_image_id
  sandbox_prewarm_images      = var.sandbox_prewarm_images
  sandbox_prewarm_concurrency = var.sandbox_prewarm_concurrency
  # Remaining version, node count, disk, password, and addon inputs are passed from root variables (see main.tf)
}

module "iam" {
  source = "./modules/iam"

  cluster_id                = module.vke.cluster_id
  region                    = var.region
  csi_allow_all_storage     = var.csi_allow_all_storage
  csi_tos_buckets           = var.csi_tos_buckets
  csi_tos_bucket_names      = var.csi_tos_bucket_names
  csi_efs_access_points     = var.csi_efs_access_points
  cr_allow_all_repositories = var.cr_allow_all_repositories
  cr_repositories           = var.cr_repositories
  name_prefix               = var.name_prefix
  tos_bucket_name           = module.tos.tos_bucket_name
  irsa_issuer               = module.vke.irsa_issuer
  oidc_provider_trn         = module.vke.oidc_provider_trn
  tags                      = var.tags
}
```

## 4. Usage

This project supports cloud deployment through InfraManager or local deployment using the downloaded template. Cloud deployment is recommended: you do not need to prepare a Terraform runtime, and you can create and manage resources by entering parameters in the platform.

### 4.1 Cloud Deployment

InfraManager is Volcengine's managed Terraform workspace. For more information, see the [InfraManager product introduction](https://docs.volcengine.com/docs/infrastructure-management/product-introduction?lang=zh).

The template requires `volcengine/volcenginecc >= 0.0.81`. If you package a custom template ZIP for upload, run `git archive --format=zip -o template.zip HEAD` from the committed template version so locally generated `.terraform.lock.hcl` and `.terraform/` files are excluded.

#### 4.1.1 Prepare Permissions

Before deployment, confirm that VKE, ECS, VPC, NAT/EIP, IAM, TOS, and the VKE service-linked role are enabled in your account, then prepare an InfraManager delegated execution role:

1. In **IAM > Roles**, create a service role such as `AgentKitInfraManagerExecutionRole`. Select **InfraManager** as the trusted service and use the first JSON block below for the trust policy.
2. In **IAM > Policies**, create one custom policy, paste the second JSON block, save it, and attach it to the role (if you only reuse existing VPCs or TOS buckets, you may trim the corresponding VPC/subnet or bucket create/delete actions under least privilege).
3. Select this role as the **delegated role** when creating the stack. See [Create a stack](https://docs.volcengine.com/docs/infrastructure-management/create-a-resource-stack?lang=en).

If you run the read-only helper scripts from a local workstation or bastion host, the calling credentials also require read-only permissions: `scripts/verify_bootstrap.py` needs `vke:ForwardKubernetesApi` and read-only Kubernetes RBAC on the target cluster; `scripts/preflight_check.py` needs `ecs:DescribeInstanceTypes`, `ecs:DescribeAvailableResource`, `vke:ListSupportedResourceTypes`, `vke:ListSupportedImages`, and `vke:ListSupportedAddons` (plus `sts:GetCallerIdentity` and `efs:DescribeAccessPoints` when checking EFS access points).

**Role trust policy**

```json
{
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["sts:AssumeRole"],
      "Principal": { "Service": ["inframanager"] }
    }
  ]
}
```

**Execution role permissions policy**

```json
{
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "cloudcontrol:CreateResource", "cloudcontrol:DeleteResource", "cloudcontrol:GetResource",
        "cloudcontrol:GetTask", "cloudcontrol:ListResources", "cloudcontrol:UpdateResource",
        "ecs:DescribeImageSharePermission", "ecs:DescribeImages",
        "iam:AttachRolePolicy", "iam:CreatePolicy", "iam:CreateRole", "iam:DeletePolicy",
        "iam:DeleteRole", "iam:DetachRolePolicy", "iam:GetPolicy", "iam:GetRole",
        "iam:ListAttachedRolePolicies", "iam:ListEntitiesForPolicy", "iam:TagResources",
        "iam:UntagResources", "iam:UpdatePolicy", "iam:UpdateRole",
        "tos:CreateBucket", "tos:DeleteBucket", "tos:DeleteBucketPolicy", "tos:GetBucketACL",
        "tos:GetBucketLifecycle", "tos:GetBucketObjectLock", "tos:GetBucketPolicy",
        "tos:GetBucketTagging", "tos:GetBucketVersioning", "tos:GetObject", "tos:HeadBucket",
        "tos:ListBuckets", "tos:PutBucketACL", "tos:PutBucketLifecycle",
        "tos:PutBucketObjectLock", "tos:PutBucketPolicy", "tos:PutBucketStorageClass",
        "tos:PutBucketTagging", "tos:PutBucketVersioning",
        "vke:CreateAddon", "vke:CreateCluster", "vke:CreateNodePool", "vke:DeleteAddon",
        "vke:DeleteCluster", "vke:DeleteNodePool", "vke:ListAddons", "vke:ListClusters",
        "vke:ListNodePools", "vke:TagResources", "vke:UntagResources", "vke:UpdateAddonConfig",
        "vke:UpdateAddonVersion", "vke:UpdateClusterConfig", "vke:UpdateNodePoolConfig",
        "vpc:AssociateVpcCidrBlock", "vpc:AssociateVpcUserCidrBlock", "vpc:CreateSubnet",
        "vpc:CreateVpc", "vpc:DeleteSubnet", "vpc:DeleteVpc", "vpc:DescribeSubnetAttributes",
        "vpc:DescribeSubnets", "vpc:DescribeVpcAttributes", "vpc:DescribeVpcs",
        "vpc:DisassociateVpcCidrBlock", "vpc:DisassociateVpcUserCidrBlock",
        "vpc:ModifySubnetAttributes", "vpc:ModifyVpcAttributes", "vpc:TagResources",
        "vpc:UntagResources"
      ],
      "Resource": ["*"]
    }
  ]
}
```

#### 4.1.2 Select the Template

Open the [InfraManager console](https://console.volcengine.com/iac), go to **Template Management > Public Templates**, and search for “Agent Substrate and Agent Executor Cluster Preparation Solution”.

#### 4.1.3 Create a Stack

Select the template and click **Create Stack**. Enter the stack information and template parameters for your requirements. Create and review the execution plan, then click **Deploy** after confirming the changes are as expected.

Parameter reminders (see Section 4.2.1 for the full table):

- **Network mode**: When `create_vpc = false` (variable default), provide your existing `vpc_id` and subnet IDs (at least 2 dual-AZ control-plane subnets). When `create_vpc = true` (`terraform.tfvars` example), leave `vpc_id` and all three subnet ID lists empty so the template creates 1 VPC and 2 dual-AZ subnets.
- **TOS bucket**: `tos_bucket_name` is required, globally unique, and must start with `substrate-`. Leave `use_existing_tos_bucket = false` to create a new private bucket, or set it to `true` to validate and reuse an existing one.
- **Node settings and sensitive password**: Enter `node_password` in the platform's sensitive parameter field rather than plain files. Default nodes use `g4i`, `32` vCPU, `2` fixed workers, an `80` GiB `ESSD_PL0` system disk, and a `300` GiB `ESSD_FlexPL` data disk; optionally configure `sandbox_prewarm_images` and CSI/CR authorization.
- **Expected resource count**: Variable defaults create `12` resources (`15` when `create_vpc = true`; `-1` when `use_existing_tos_bucket = true`; `+1` each for enabled CSI or CR policies, `11`–`17` total). The template pre-installs `core-dns`, `csi-ebs`, and `fsxset-controller`, while `csi-fsx` and `vke-agent-identity` are outside this template's installation scope.

#### 4.1.4 Verify the Deployment

Confirm stack status is successful and verify on the **Resources** tab that the created count matches your configuration (`12` under variable defaults; `15` when `create_vpc = true`; `-1` when `use_existing_tos_bucket = true`; `+1` each for enabled CSI/CR policies), then review the `13` non-sensitive outputs:

| Output | Purpose |
| --- | --- |
| `cluster_name` | Created VKE cluster name (non-sensitive) |
| `cluster_id` | VKE cluster ID, used to match the cluster when selecting runtime infrastructure in AgentKit (non-sensitive) |
| `substrate_role_name` | Substrate object storage IAM role name (non-sensitive) |
| `substrate_role_trn` | Substrate object storage IAM role TRN for downstream configuration (non-sensitive) |
| `cr_role_name` | CR private registry pull IAM role name (non-sensitive) |
| `cr_role_trn` | CR private registry pull IAM role TRN (non-sensitive) |
| `csi_role_name` | CSI storage IAM role name (non-sensitive) |
| `csi_role_trn` | CSI storage IAM role TRN for downstream `csi-fsx` integration (non-sensitive) |
| `identity_role_name` | Agent Identity IAM role name (non-sensitive) |
| `identity_role_trn` | Agent Identity IAM role TRN (non-sensitive) |
| `tos_bucket_name` | Provisioned or verified Substrate snapshot TOS bucket name (non-sensitive) |
| `tos_s3_internal_endpoint` | Regional TOS S3-compatible internal endpoint with `https://` (non-sensitive) |
| `cluster_console_url` | Direct URL to the VKE cluster console detail page (non-sensitive) |

##### Step 1: Verify Foundation Resources

1. **VKE cluster**: Open `cluster_console_url`.
   - Expected: Cluster status is `Running`, Kubernetes version is `>= 1.36`, and the `app=substrate` tag is attached. Under **Overview > Summary**, confirm IRSA is enabled and note the real `Issuer` (`https://oidc-vke-<region>.tos-<region>.volces.com/<cluster_id>`).
   - Troubleshooting: If cluster creation fails or stalls, check free subnet IPs, dual-AZ subnet spread, and VKE/VPC permissions on the execution role.
2. **Node pool and pre-installed addons**:
   - Expected: Under **Nodes > Node Pools**, verify `${name_prefix}-workers` has `node_count` (default `2`) Ready Ubuntu 24.04 nodes with data disks mounted at `/mnt/vke-data`. Under **Addons**, verify `core-dns`, `csi-ebs`, and `fsxset-controller` (`Managed`) are all `Running`.
   - Troubleshooting: If nodes are not Ready, check regional ECS stock in the target zones, disk type compatibility, and whether the initialization script exceeds the 8 KiB limit.
3. **Workload roles and snapshot bucket**:
   - Expected: In **IAM > Roles**, verify all four role names and TRNs, confirm Substrate and Identity policies are attached, and verify CR and CSI policy bindings match your configured lists or allow-all toggles. In the TOS console, confirm `tos_bucket_name` exists in the target region with private access.
   - Troubleshooting: If an expected policy is missing, verify the CSI/CR list inputs and allow-all switches.

##### Step 2: Verify the Workload Roles, Certificate Feature Gates, and Cluster

Cloud stacks do not require local Terraform state. Download the complete template archive locally (ensuring `scripts/verify_bootstrap.py`, `scripts/cloud_api.py`, `scripts/storage_scope.py`, `scripts/g4_catalog.py`, and `modules/catalog/g4_catalog.tf.json` are present), export read-only credentials (`VOLCENGINE_ACCESS_KEY` and `VOLCENGINE_SECRET_KEY`), and run the script from the template root with Python `3.9+` using your stack outputs.

The script is read-only, safe to re-run, uses a `30`-second per-request timeout, and exits `0` on pass or `1` on failure. `--full` also verifies that `ClusterTrustBundle`, `ClusterTrustBundleProjection`, and `PodCertificateRequest` are enabled on the control plane API Server, node pool, and each node's kubelet, plus `certificates.k8s.io/v1beta1` API discovery. If you customized node count, family, vCPU, data disk, deletion protection, Service CIDR, addon versions, or CSI/CR authorization, pass the matching flags such as `--expected-nodes`, `--instance-family`, `--vcpu`, `--data-volume-type`, `--data-volume-size`, `--expect-delete-protection`, `--service-cidr`, and `--iam-inputs <scope.json>`.

```bash
python3 scripts/verify_bootstrap.py \
  --region cn-beijing \
  --cluster-id <cluster_id> \
  --substrate-role-name <substrate_role_name> \
  --substrate-role-trn <substrate_role_trn> \
  --csi-role-name <csi_role_name> \
  --csi-role-trn <csi_role_trn> \
  --tos-bucket-name <tos_bucket_name> \
  --full
```

- **Expected result**: JSON output with `"passed": true`, `"failures": []`, and exit code `0`.
- **Troubleshooting**: For HTTP `403`, check `vke:ForwardKubernetesApi` permissions and Kubernetes RBAC; if certificate feature gates fail, verify the provider version is at least `0.0.81`; if IAM policy checks fail, pass `--iam-inputs` matching your non-default CSI/CR inputs.

##### Step 3: Choose How to Use the Cluster

###### Select the VKE Cluster in AgentKit (Recommended)

1. After cluster verification passes, open the [AgentKit console](https://console.volcengine.com/agentkit) and switch to the cluster's region.
2. Select the VKE cluster created by this stack as the runtime infrastructure. Match the cluster ID against the `cluster_id` stack output.

###### Deploy Manually in the VKE Console (Optional)

The steps below use in-cluster PostgreSQL and the TOS snapshot bucket prepared by the stack. If you use an existing RDS for PostgreSQL instance, skip Step 1 and enter its connection details in the Substrate application template.

**Step 1: Deploy PostgreSQL (Skip if Using External RDS)**

1. **App Center > App Templates > Database** → **postgres** → **Deploy**.
2. Fill in:
   - **Name**: `postgres`
   - **Cluster**: target cluster (`<cluster_name>`)
   - **Namespace**: `postgres-system` (create from dropdown)
   - **`values.yaml`**: keep defaults
3. Accept terms → click **Confirm**.
4. Expected: `statefulset/postgres-postgres` is `1/1 Ready` and `pvc/data-postgres-postgres-0` is `Bound`.

**Step 2: Deploy Substrate (Wait Until Step 1 Is Ready)**

1. **App Center > App Templates > AI** → **substrate** → select version (e.g. `v0.1.0` or latest available) → **Deploy**.
2. Fill in:
   - **Name**: `substrate`
   - **Cluster**: target cluster (`<cluster_name>`)
   - **Namespace**: `ate-system` (create from dropdown)
   - **`values.yaml` (required for IRSA, TOS bucket, and roles)**: click the edit icon and configure the real cluster IRSA Issuer from Step 1; also configure `objectStore` per the chart documentation using `tos_bucket_name` and `tos_s3_internal_endpoint`, set both snapshot role TRNs (`nodeRoleTrn` and `controlRoleTrn`) to `substrate_role_trn`, and use `cr_role_trn` for private registry pulls (keep remaining PostgreSQL defaults):

```yaml
auth:
  kubernetesIssuer: https://oidc-vke-<region>.tos-<region>.volces.com/<cluster_id>
```

3. Accept terms → click **Confirm**.
4. Expected: `ate-api-server`, `atelet`, and init Jobs in `ate-system` are healthy (`Ready` / `1/1 Succeeded`), and `ClusterTrustBundle` objects are issued. If `sandbox_prewarm_images` is configured, verify prewarming on each node using Part 3 of Section 4.2.4 once Substrate is ready.

**Step 3: Deploy AX (Wait Until Step 2 Substrate Is Ready)**

1. **App Center > App Templates > AI** → **ax** → select version (e.g. `0.1.0` or latest available) → **Deploy**.
2. Fill in:
   - **Name**: `ax`
   - **Cluster**: target cluster (`<cluster_name>`)
   - **Namespace**: `ax-system` (create from dropdown)
   - **`values.yaml`**: keep defaults
3. Accept terms → click **Confirm**.
4. Expected: `ax-server` and `ax-pool` in `ax-system` are `Ready`, and init Jobs are `1/1 Succeeded`.

**Install CSI and Identity After Substrate Is Ready**

1. Install `csi-fsx` with IRSA and `csi_role_trn`. Enable Substrate integration and TLS. Once ready, set `spec.enableSubstrate=true`, `spec.createMode=Immediate`, and `spec.scaleDownAfterNoDependency=false` on `FSXSet/default`.
2. Check `ListSupportedAddons` in the target account. When `vke-agent-identity v0.0.2` is available, install it with `SubstrateProvider` enabled and `identity_role_name`. Applications and storage can be deployed independently.
3. For local `kubectl`/`ax` CLI smoke tests, temporarily enable API Server public access under **Connection Information** (and disable it afterward) or use VKE **CloudShell**.

### 4.2 Local Deployment

You can also download and run the template locally by following the steps below.

#### 4.2.1 Prepare the Environment

**Base environment**:

- Terraform **1.5.7** (pinned via `required_version = "= 1.5.7"` in root and child modules).
- Provider `volcengine/volcenginecc` must satisfy `>= 0.0.81`. If the local lock file selects an older version, run `terraform init -upgrade`.
- Python **3.9+** (standard library only for scripts under `scripts/`).

**Services and quotas**:

- VKE, ECS, VPC, NAT/EIP, IAM, TOS, and VKE service-linked role enabled with permissions from Section 4.1.1 and regional quotas.
- Existing dual-AZ VPC/subnets for reuse mode, or quota for `1` VPC and `2` subnets in `create_vpc = true` mode.

**Credential injection** (environment variables recommended; do not store in code or `tfvars`):

```bash
export VOLCENGINE_ACCESS_KEY="your_access_key"
export VOLCENGINE_SECRET_KEY="your_secret_key"
export VOLCENGINE_REGION="cn-beijing"
```

Region note: `providers.tf` sets `region = var.region`, so `VOLCENGINE_REGION` does not override `region` in `terraform.tfvars` or `-var` (default `"cn-beijing"`). Pass a matching `--region` to `scripts/`.

**Sensitive business variables**: `node_password` (root variable `node_password`, `sensitive = true`) sets the worker node `root` password. Inject it via environment variable and do not store it in `terraform.tfvars`:

```bash
# Must be 8-30 chars, not start with / or $6$, avoid weak placeholders, and include at least 3 character classes
export TF_VAR_node_password="<your-strong-node-password>"
```

**Key parameters** (`terraform.tfvars` is auto-loaded; update with your target environment values before running):

| Parameter | Default / Input Source | Description |
| --- | --- | --- |
| `region` | `"cn-beijing"` | Target region for default SKUs, image, dual AZs, and URLs |
| `name_prefix` | Required (`terraform.tfvars` example `"agentkit-demo2"`) | Naming prefix for the cluster, node pool, four custom workload policies (`${name_prefix}-<purpose>-policy`), and new network |
| `create_vpc` | `false` (`terraform.tfvars` example `true`) | Whether to create 1 VPC and 2 dual-AZ subnets |
| `vpc_cidr` | `"10.0.0.0/16"` | VPC IPv4 CIDR in create mode |
| `subnet_cidrs` | `["10.0.0.0/20", "10.0.16.0/20"]` | 2 dual-AZ subnet CIDRs in create mode |
| `availability_zones` | `[]` | Optional two distinct AZs in create mode; uses regional defaults when empty |
| `vpc_id` | `""` (required when `create_vpc = false`) | Existing VPC ID in reuse mode; leave empty when `create_vpc = true` |
| `control_plane_subnet_ids` | `[]` (required when `create_vpc = false`) | Existing control-plane subnet IDs (at least 2 across AZs) |
| `node_subnet_ids` | `[]` (required when `create_vpc = false`) | Existing worker node subnet IDs |
| `pod_subnet_ids` | `[]` (required when `create_vpc = false`) | Existing VPC-CNI pod subnet IDs |
| `service_cidr` | `"172.28.96.0/22"` | Kubernetes Service IPv4 CIDR |
| `kubernetes_version` | `"1.36"` | VKE Kubernetes version (`>= 1.36`) |
| `instance_family` | `"g4i"` | Node instance family. Select `g4i` or `g3i`. |
| `vcpu` | `32` | Integer vCPU count per node (minimum 8), resolved from the regional catalog for the selected family |
| `node_count` | `2` | Fixed worker count (2–100) |
| `sandbox_prewarm_images` | `[]` | Public images that allow anonymous pulls, referenced by digest. An empty list disables prewarming. |
| `sandbox_prewarm_concurrency` | `2` | Maximum simultaneous prewarm requests per node, an integer from 1 to 8 |
| `image_id` | `""` | x86_64 Ubuntu 24.04 image ID; uses regional default table when empty |
| `system_volume_type` | `"ESSD_PL0"` | System disk type (`ESSD_PL0` or `ESSD_FlexPL`) |
| `system_volume_size` | `80` | System disk size in GiB (`40`–`2048`) |
| `data_volume_type` | `"ESSD_FlexPL"` | Per-node data disk type. Choose `ESSD_FlexPL`, `ESSD_PL0`, `TSSD_TL0`, `Ultra_Disk` or `RSSD_PL0` according to account, zone and instance type availability. |
| `data_volume_size` | `300` | Per-node data disk size in whole GiB, 20–32768. Use 40–32768 for `TSSD_TL0` and 256–16384 for `RSSD_PL0`. |
| `node_password` | Required (`sensitive`, env injected) | Node `root` login password |
| `csi_allow_all_storage` | `false` | Grant read/write on all TOS and EFS resources. Requires empty CSI lists. |
| `csi_tos_buckets` | `[]` | One entry per bucket: `bucket_name` and optional `read_only` (default `false`). |
| `csi_tos_bucket_names` | `[]` | Legacy list of read/write bucket names. Mutually exclusive with `csi_tos_buckets`. |
| `csi_efs_access_points` | `[]` | One entry per `file_system_trn` / `access_point_id` pair in the target region and account. Enable IAM on each access point. Optional `read_only` defaults to `false`. |
| `cr_allow_all_repositories` | `false` | Allow pulls from all repositories; the CR list must then be empty. |
| `cr_repositories` | `[]` | Objects with registry, namespace and repository names. |
| `use_existing_tos_bucket` | `false` | Whether to reuse an existing TOS bucket (`false` creates a new bucket) |
| `tos_bucket_name` | Required (`terraform.tfvars` example `"substrate-snapshots"`) | Substrate snapshot TOS bucket name (must start with `substrate-`, 11–63 characters; replace with a globally unique name before deployment) |
| `core_dns_version` | `"1.12.4"` | `core-dns` addon version |
| `csi_ebs_version` | `"v1.6.0"` | `csi-ebs` addon version |
| `fsxset_controller_version` | `"v0.7.1"` | `fsxset-controller` managed addon version |
| `cluster_delete_protection_enabled` | `false` | Enables cluster deletion protection (defaults to off; set `true` in production if needed) |
| `project_name` | `"default"` | Volcengine project name |
| `tags` | `[]` (`terraform.tfvars` example includes `env=demo`) | Additional `{ key, value }` tags (VKE cluster enforces `app=substrate`) |

Each new node mounts one data disk (300 GiB FlexPL by default) at `/mnt/vke-data`. VKE binds kubelet and containerd storage to it. The node initialization script binds `/var/lib/ate` and `/var/lib/objectstore-plugin` and persists both mounts across reboots.

Example CSI inputs (`terraform.tfvars.json`)

```json
{
  "csi_allow_all_storage": false,
  "csi_tos_buckets": [
    {"bucket_name": "substrate-datasets", "read_only": true},
    {"bucket_name": "substrate-results"}
  ],
  "csi_efs_access_points": [
    {"file_system_trn": "trn:efs:cn-beijing:<account-id>:filesystem/efs-example", "access_point_id": "ap-input", "read_only": true},
    {"file_system_trn": "trn:efs:cn-beijing:<account-id>:filesystem/efs-example", "access_point_id": "ap-output"}
  ]
}
```

Read-only buckets allow listing and reading objects. Only writable buckets receive object write and delete actions. Each EFS mount statement pairs the file system TRN with its access point ID. Read-only access points receive `efs:ClientMount`; writable ones also receive `efs:ClientWrite` and `efs:ClientRootAccess`.

Beijing uses `ecs.g4i.8xlarge` or `ecs.g3i.8xlarge` at 32 vCPU according to `instance_family`, with zones A and D by default for new subnets. See the catalog file `modules/catalog/g4_catalog.tf.json` for every region, vCPU, image, and AZ mapping. Include `modules/catalog/g4_catalog.tf.json` in the template archive. Check account-specific stock with the preflight script.

When upgrading an existing stack, replace the old `instance_types` parameter with `vcpu`. Existing subnet placement is retained. Plan and deploy the same stack after permission changes; clearing a list and disabling allow-all removes its policy attachment. Verification reads expected policies from state, or accepts non-default scope inputs as `--iam-inputs <scope.json>` without local state.

#### 4.2.2 Scenario-based Deployment Examples

Initialize and validate in the project root (creates no cloud resources):

```bash
terraform init
terraform fmt -check -recursive
terraform validate
```

**Scenario 1: Reuse existing VPC + create new TOS bucket (12 created resources by default)**

- **When to use**: Existing dual-AZ VPC and subnets are ready and you want a new private TOS snapshot bucket.
- **Input setup**: Set `create_vpc = false` and `use_existing_tos_bucket = false`, fill real network IDs and a globally unique `tos_bucket_name` in `terraform.tfvars`, and export `TF_VAR_node_password`.
- **Commands**:

```bash
terraform plan -out=tfplan
terraform apply tfplan
```

- **Expected changes**: Creates `12` resources (`1` TOS bucket, `1` VKE cluster, `1` node pool, `3` addons, `2` IAM policies, and `4` IAM roles); setting `use_existing_tos_bucket = true` skips bucket creation (`11` resources); enabling CSI or CR authorization adds `1` policy resource each.

**Scenario 2: Provision a new dual-AZ VPC and subnets (15 created resources)**

- **When to use**: No existing VPC is prepared and you want Terraform to create `1` VPC and `2` dual-AZ subnets.
- **Input setup**: The root `terraform.tfvars` already defaults to `create_vpc = true` with `vpc_id` and all three subnet ID lists empty; replace `tos_bucket_name` with a globally unique name and export `TF_VAR_node_password` to run directly or override explicitly via `-var`.
- **Commands**:

```bash
terraform plan -var="create_vpc=true" -var="vpc_id=" -var='control_plane_subnet_ids=[]' -var='node_subnet_ids=[]' -var='pod_subnet_ids=[]' -out=tfplan
terraform apply tfplan
```

- **Expected changes**: Adds `1` VPC and `2` subnets on top of Scenario 1 (`15` resources by default; enabling CSI or CR authorization adds `1` policy resource each).

**Scenario 3: Update CSI/CR authorization scopes or configure sandbox image prewarming (existing stack update)**

- **When to use**: You need to grant or revoke CSI TOS bucket/EFS access point permissions, CR private repository pull permissions, or enable node-local anonymous prewarming of public sandbox images for newly created or replaced nodes.
- **Input setup**: Update `csi_tos_buckets` / `csi_efs_access_points` / `csi_allow_all_storage`, `cr_repositories` / `cr_allow_all_repositories`, or `sandbox_prewarm_images` / `sandbox_prewarm_concurrency` in `terraform.tfvars` or a `-var-file`.
- **Commands**:

```bash
terraform plan -out=tfplan
terraform apply tfplan
```

- **Expected changes**: Updating CSI/CR lists or toggles updates, adds, or removes only the corresponding `volcenginecc_iam_policy` and role policy attachments (clearing a list and disabling its allow-all toggle deletes and detaches the policy) without recreating the cluster or node pool. Changing `sandbox_prewarm_images` or `sandbox_prewarm_concurrency` updates the node pool `initialize_script`, taking effect automatically on new or replaced nodes (see Part 3 of Section 4.2.4 for existing nodes).

#### 4.2.3 Expected Deployment Results

Scenario 1 creates `12` resources by default and Scenario 2 (the root `terraform.tfvars` example) creates `15` resources; setting `use_existing_tos_bucket = true` removes `1` bucket and enabling CSI or CR authorization adds `1` policy each (`11`–`17` total). View the `13` non-sensitive outputs (see Section 4.1.4 for descriptions):

```bash
terraform output
```

#### 4.2.4 Post-deployment Verification

Delivered helper scripts (after downloading the complete template, run from the project root with Python `3.9+` and credentials from Section 4.2.1; all scripts are read-only, mutate no cloud resources, and can be re-run safely; per-request timeout is `30` seconds, `terraform show` timeout is `60` seconds; exit code `0` means pass and `1` means fail):

- `scripts/cloud_api.py`: Shared OpenAPI V4, TOS4, and `ForwardKubernetesApi` read-only client (required by preflight and verification scripts).
- `scripts/g4_catalog.py`: Shared catalog loader reading `modules/catalog/g4_catalog.tf.json` (required by preflight and verification scripts).
- `scripts/storage_scope.py`: Shared CSI TOS bucket and EFS access point scope validator (required by preflight and verification scripts).
- `scripts/preflight_check.py`: Pre-apply read-only check for network/subnets, ECS stock in at least 1 AZ, image intersection, TOS bucket, EFS access points, and 3 pre-installed addons.
- `scripts/verify_bootstrap.py`: Post-deployment read-only check for the cluster, node pool and node baselines, 3 addons and in-cluster objects, TOS bucket, four roles, and their policy scopes (reads data disk settings and expected policies from local Terraform state automatically; when using `--cluster-id` without state for custom settings, pass matching flags such as `--data-volume-type ESSD_PL0 --data-volume-size 500` and `--iam-inputs <scope.json>`).

**1. Preflight check (optional, run from the project root)**

```bash
# Existing network example (for new VPC mode, pass --create-vpc instead)
python3 scripts/preflight_check.py \
  --region cn-beijing \
  --vpc-id <VPC_ID> \
  --control-plane-subnets <SUBNET_C> <SUBNET_D> \
  --node-subnets <SUBNET_C> <SUBNET_D> \
  --pod-subnets <SUBNET_C> <SUBNET_D> \
  --tos-bucket-name <TOS_BUCKET_NAME> \
  --node-count 2 --vcpu 32
```

- **Expected result**: Outputs `"passed": true` and `"failures": []` with exit code `0`.
- **Troubleshooting**: Follow the `failures` entries to check regional ECS stock, whether subnet free IPs meet `node_count * 32 + 16`, whether the image is in VKE's supported intersection, whether the TOS bucket name conflicts or is in another region, and whether IAM is enabled on each EFS access point.

**2. Verify deployment**

1. Check the cluster, node pool, preinstalled addons, roles, and snapshot bucket in the console as described in Step 1 of Section 4.1.4.
2. Run the read-only verification script from the project root (automatically reads local Terraform state):

```bash
# Phase 1: Baseline check right after terraform apply
python3 scripts/verify_bootstrap.py --region cn-beijing

# Full check: inspect certificate feature gates on the control plane and each node
python3 scripts/verify_bootstrap.py --region cn-beijing --full
```

- **Expected result**: Outputs `"passed": true` and `"failures": []` with exit code `0`.
- **Troubleshooting**: For HTTP `403`, check `vke:ForwardKubernetesApi` permissions and Kubernetes RBAC; if certificate feature gates fail, verify the provider version is at least `0.0.81`; if node or addon checks fail, inspect the corresponding node and pod status.

After verification passes, we recommend selecting the VKE cluster in AgentKit. For manual deployment in the VKE console, see Step 3 in Section 4.1.4.

**3. Sandbox image prewarm (optional, for both cloud and local deployment)**

On each new node, the Base64-encoded `InitializeScript` bind-mounts the data disk directories for Substrate. When prewarm images are configured, it installs `agentkit-image-prewarm.timer`, waits for the local atelet, and calls `POST /v1/images/preheat` through `/run/atelet/atelet.sock` to download and unpack images into the Substrate cache. Pulling into containerd alone does not populate this cache.

Configure the image list in `terraform.tfvars` (replace the example repositories and 64-character lowercase hex digests with actual public image references):

```hcl
sandbox_prewarm_images = [
  "registry.example.com/team/image-a@sha256:<64-lowercase-hex-digest>",
  "registry.example.com/team/image-b@sha256:<64-lowercase-hex-digest>",
]
sandbox_prewarm_concurrency = 2
```

The script strips tags, preserves digests, deduplicates references, and processes all images in concurrent batches. Each successful image gets `/run/agentkit-image-prewarm/<SHA256-of-image-reference>.done`, containing the full image reference. `/run/agentkit-image-prewarm.done` is created only after all configured images succeed. On failure, successful image markers remain and only unfinished images retry after about 60 seconds. The service timeout scales with the image count and concurrency, allowing 31 minutes per batch.

The initialization script is inline in `modules/vke/main.tf` and avoids the `file` / `templatefile` functions forbidden by InfraManager.

Use an atelet version that supports anonymous prewarming. Each request contains only the image reference:

```json
{"image":"<registry/repository>@sha256:<64-lowercase-hex-digest>"}
```

Prerequisites: atelet must run on each target worker node with the host's `/run/atelet` mounted; nodes need registry network access plus Bash, `flock`, `curl`, and GNU `base64`. Run the following checks on each worker node host:

```bash
sudo systemctl start agentkit-image-prewarm.service
sudo journalctl -u agentkit-image-prewarm.service -n 50 --no-pager
sudo grep -H . /run/agentkit-image-prewarm/*.done
sudo test -f /run/agentkit-image-prewarm.done && echo "prewarm-done"
```

- **Expected result**: Each successful image logs `Substrate image prewarm completed (HTTP 204): <image-reference>`, creates its `.done` marker file, and the final command prints `prewarm-done`.
- **Troubleshooting**: If `/run/atelet/atelet.sock` is missing, the timer waits and retries every 60 seconds; for HTTP `400`, check the image reference format and whether atelet supports anonymous prewarming; for `404`, check the installed API version; for `403`, confirm that the registry allows anonymous pulls.

Prewarming runs after Substrate is ready. When images are configured, new and replacement nodes install the task automatically. On existing nodes, deploy the rendered script and its systemd service and timer, run `sudo systemctl daemon-reload` and `sudo systemctl enable --now agentkit-image-prewarm.timer`, then verify using the commands above.

VKE limits the Base64-encoded initialization script to 8 KiB. If the plan reports this limit, reduce the number of images or shorten their references. After a successful run, the node prewarms again at the next boot, and the cache is managed by atelet GC. To prewarm an image again, remove its individual `.done` and the global `.done`, then start the service. Set `sandbox_prewarm_images` to `[]` to disable prewarming on new nodes; on existing nodes, stop the timer with `sudo systemctl disable --now agentkit-image-prewarm.timer`.

#### 4.2.5 Destroy Resources

Cluster deletion protection defaults to off (`cluster_delete_protection_enabled = false`) for full-stack destruction, while non-empty managed TOS buckets cannot be deleted directly. Complete these steps before destroying:

1. Confirm that no applications still use the cluster. If you deployed manually, uninstall the addons and applications in reverse installation order, then clean up unused workloads and PVCs.
2. When `use_existing_tos_bucket = false`, empty all objects and multipart uploads from the managed TOS bucket in the console (reused buckets when `use_existing_tos_bucket = true` are untouched on destroy).
3. If you previously set `cluster_delete_protection_enabled = true`, change it back to `false` and run `terraform apply` first (skip this step when keeping the default `false`).
4. Review the plan and destroy the stack:

```bash
terraform plan -destroy
terraform destroy
```

Before proceeding:

- Review the deletion inventory; destruction removes resources managed by Terraform.
- Under `create_vpc = false` or `use_existing_tos_bucket = true`, your existing VPC, subnets, and reused bucket are not deleted; under `create_vpc = true`, the created VPC and subnets are destroyed together.
- Verify in the VPC/EIP console after destruction that no cluster-managed egress resources remain.

## 5. Summary

- **Flexible network and storage modes**: Supports reusing or provisioning a dual-AZ VPC and subnets alongside creating or reusing a private `substrate-` TOS snapshot bucket with regional S3 internal endpoints.
- **Ready-to-use cluster and node foundation**: Orchestrates a Kubernetes `>= 1.36` VKE cluster, IRSA, control-plane and kubelet certificate feature gates, persistent data disk bind mounts, 3 foundation addons, and optional anonymous sandbox image prewarming.
- **Least-privilege four-role isolation**: Binds all four workload roles to the cluster ID and dedicated OIDC subjects; CSI and CR have no default permissions and attach policies only for configured lists or allow-all switches.
- **Bundled read-only preflight and verification**: Ships Python standard-library preflight and full verification scripts for both cloud and local deployments to check baseline infrastructure and certificate feature gates before onboarding.
