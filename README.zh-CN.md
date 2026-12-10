# Agent Substrate 与 Agent Executor 集群准备方案

本模板面向火山引擎 AgentKit 运行基座准备场景，通过 Terraform 模块化编排完成网络新建或复用校验、私有 TOS 快照存储桶、启用 IRSA 与证书特性开关的 VKE 托管集群、固定规格工作节点池、3 项基础组件及 4 个集群专属工作负载 IAM 角色的准备，并配套只读预检与部署后验收脚本。

## 1. 业务背景

在接入 AgentKit 运行 Agent Substrate 与 AX 沙箱工作负载前，目标环境需要同时满足多项前置约束：

- **节点规格与网络条件严格**：沙箱运行时要求节点为 x86_64 Ubuntu 24.04 系统、Linux `>= 6.6` 内核、`>= 8` vCPU、至少 `2` 个固定节点（默认每节点 `32` vCPU）、`>= 40` GiB 系统盘并挂载独立数据盘，同时要求控制面跨双可用区、子网空闲 IP 充足且与 Service CIDR 隔离。
- **身份权限隔离与证书能力要求高**：集群须启用私网 API Server、Pod 公网出口、IRSA 及 `ClusterTrustBundle`、`ClusterTrustBundleProjection`、`PodCertificateRequest` 三项证书特性开关；同时 Substrate 对象存储、CR 私有镜像拉取、CSI 存储和 Agent Identity 分别需要独立 OIDC 信任角色并按最小权限范围授权。
- **基础组件与节点初始化准备繁琐**：除预装 `core-dns`、`csi-ebs` 与托管 `fsxset-controller` 外，还需在各节点将 `/var/lib/ate` 与 `/var/lib/objectstore-plugin` 持久化绑定挂载到数据盘，并按需配置公共沙箱镜像的本机匿名预热。

本方案将上述网络校验、存储准备、VKE 底座、节点初始化及四角色最小权限 IAM 封装为可复用的 Terraform 模板，并统一输出集群与角色接入参数，降低手工配置遗漏和环境漂移风险。

## 2. 方案概述

根模块串联 `catalog`、`network`、`tos`、`vke` 与 `iam` 五个本地子模块：先依据地域、规格族与单节点 vCPU 解析候选机型、默认 Ubuntu 24.04 镜像与双可用区映射，再按需新建或只读校验网络与 TOS 快照桶，随后创建 VKE `>= 1.36` 集群并并行创建节点池与 3 项基础组件，最后基于集群 OIDC 信息创建 4 个工作负载角色与按需策略。

- **网络与 TOS 桶灵活适配**：通过 `create_vpc` 支持复用已有 VPC/子网（默认 `false`）或新建 `1` 个 VPC 与 `2` 个跨可用区子网；通过 `use_existing_tos_bucket` 支持新建（默认 `false`）或只读复用 `substrate-` 前缀私有标准扁平（FNS）TOS 桶，并统一输出区域级 S3 兼容内网地址。
- **集群底座与节点初始化就绪**：集群自动启用 `VpcCniShared`、私网 API Server、Pod 公网出口、IRSA、`app=substrate` 标签及控制面与节点 kubelet 证书特性开关；每个节点挂载数据盘到 `/mnt/vke-data` 并持久化绑定挂载 Substrate 目录，可选通过 `sandbox_prewarm_images` 安装本机 `agentkit-image-prewarm.timer` 匿名预热公共镜像。
- **最小权限四角色隔离**：四个角色名由集群 ID 确定（`<RolePrefix>-<cluster_id>`），分别限定各自的 Kubernetes ServiceAccount OIDC 主体。Substrate 仅授权快照桶，Identity 绑定专用策略；CSI 和 CR 默认不绑定策略，填写清单或开启对应全量开关后才创建并绑定策略。

已有资源栈升级时，请在执行计划中核对角色替换、策略解绑和节点池规格变化；如角色发生变化，下游工作负载须切换到新输出的角色名称与 TRN。

```mermaid
flowchart LR
  classDef main fill:#EAF4FF,stroke:#5B8FF9,color:#1D2129,stroke-width:1.5px;
  classDef note fill:#FFFDE7,stroke:#FBC02D,color:#4E342E,stroke-dasharray:4 2;

  subgraph NET["网络模块 (modules/network)"]
    NVPC["create_vpc=true<br/>新建 1 VPC + 2 跨AZ子网"]:::note
    EVPC["create_vpc=false (默认)<br/>只读校验已有 VPC 与子网"]:::main
  end

  subgraph TOS["对象存储模块 (modules/tos)"]
    BKT["volcenginecc_tos_bucket<br/>新建(默认)或只读复用 substrate-* 桶"]:::main
  end

  subgraph VKE["容器底座模块 (modules/vke)"]
    CLU["volcenginecc_vke_cluster (x1)<br/>K8s>=1.36 / IRSA / 证书开关 / app=substrate"]:::main
    NP["volcenginecc_vke_node_pool (x1)<br/>默认 2 台 × 32 vCPU G4i / Ubuntu 24.04 / 数据盘"]:::main
    BASE["预装核心组件 (x2)<br/>core-dns + csi-ebs"]:::main
    FSX["预装 FSX 托管组件 (x1)<br/>fsxset-controller"]:::main
  end

  subgraph IAM["身份权限模块 (modules/iam)"]
    SUBIAM["Substrate + Identity 角色与策略"]:::main
    CSIIAM["CSI + CR 角色与按需策略"]:::main
  end

  subgraph EXT["集群验收与接入"]
    OUT["13 项输出与 scripts/verify_bootstrap.py"]:::note
    OUT --> AK["AgentKit 运行基座（推荐）"]:::note
    OUT -.-> MAN["VKE 控制台手动部署（可选）"]:::note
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

图注：实线节点为变量默认配置（`create_vpc = false`、`use_existing_tos_bucket = false`，且未配置 CSI/CR 授权）创建的 **12** 个云资源；开启 `create_vpc = true` 额外创建 **3** 个网络资源（当前 `terraform.tfvars` 预置示例合计创建 **15** 个）；设置 `use_existing_tos_bucket = true` 减少 **1** 个新建桶（**11** 个）；按需启用 CSI 或 CR 授权策略时分别额外增加 **1** 个策略资源（总计 **11**–**17** 个）。`modules/catalog` 仅提供本地机型目录映射，不创建云资源。

## 3. IaC 设计

### 3.1 资源清单

按变量默认开关（`create_vpc = false`、`use_existing_tos_bucket = false`，且未开启 CSI/CR 授权）共创建 **12** 个云资源；根目录 `terraform.tfvars` 已预置 `create_vpc = true` 全新建示例，直接创建 **15** 个云资源。启用或关闭网络、存储桶及 CSI/CR 授权开关时，资源总数在 **11**–**17** 个之间随条件变化：

| Terraform 资源 | 数量 | 用途 |
| --- | --- | --- |
| `volcenginecc_vpc_vpc` | 0（`create_vpc = true` 时为 1） | 仅在 `create_vpc = true` 时新建 `${name_prefix}-vpc` |
| `volcenginecc_vpc_subnet` | 0（`create_vpc = true` 时为 2） | 仅在 `create_vpc = true` 时在 2 个不同可用区新建控制面、节点与 Pod 共用子网 |
| `volcenginecc_tos_bucket` | 1（`use_existing_tos_bucket = true` 时为 0） | 创建私有标准扁平（FNS）Substrate 快照 TOS 桶；复用模式仅只读校验，不纳入销毁 |
| `volcenginecc_vke_cluster` | 1 | 创建 Kubernetes `>= 1.36` 托管集群，启用 `VpcCniShared`、私网 API Server、Pod 公网出口、IRSA、控制面证书特性开关与 `app=substrate` 标签（删除保护默认关闭，可通过 `cluster_delete_protection_enabled` 开启） |
| `volcenginecc_vke_node_pool` | 1 | 创建固定 `node_count`（`>= 2`）台 `>= 8` vCPU、Ubuntu 24.04、启用 kubelet 证书特性开关、默认 80 GiB 系统盘与 300 GiB FlexPL 数据盘（挂载 `/mnt/vke-data`）、支持可选沙箱镜像预热且无公网 IP 的节点池 |
| `volcenginecc_vke_addon` | 3 | 预装 3 项基础组件：`core-dns`（`Unmanaged`）、`csi-ebs`（`Unmanaged`）与 `fsxset-controller`（`Managed`） |
| `volcenginecc_iam_policy` | 2–4 | 默认创建 2 条策略（Substrate、Identity），启用 CSI 或 CR 授权时各增加 1 条自定义策略（`${name_prefix}-<purpose>-policy`） |
| `volcenginecc_iam_role` | 4 | 创建 4 个绑定集群 OIDC 的工作负载角色：`SubstrateRole-<cluster_id>`、`SubstrateCRRole-<cluster_id>`、`SubstrateCSIRole-<cluster_id>`、`SubstrateIdentityRole-<cluster_id>` |

只读数据源说明：模板根据当前开关按需读取 `volcenginecc_vpc_vpc`、`volcenginecc_vpc_subnet`、`volcenginecc_tos_bucket` 与 `volcenginecc_ecs_image`，不计入新建资源数量，销毁栈时也不会删除既有 VPC、子网或复用桶。

### 3.2 工程结构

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

- **根模块（`main.tf`、`variables.tf`、`outputs.tf`、`providers.tf`、`versions.tf`、`terraform.tfvars`）**：配置 Provider、校验模板输入变量、解析地域与规格族默认值，串联子模块并输出 `13` 项交付结果。
- **机型目录子模块（`modules/catalog`）**：通过静态映射 `modules/catalog/g4_catalog.tf.json` 按 `region`、`instance_family` 与 `vcpu` 解析候选机型、默认 Ubuntu 24.04 镜像、默认双可用区及可用区支持列表（不创建云资源）。
- **网络子模块（`modules/network`）**：支持 `create_vpc` 新建或复用模式，校验网段隔离、跨可用区分布与子网空闲 IP 容量。
- **存储子模块（`modules/tos`）**：创建或校验 `substrate-` 前缀 TOS 桶并输出区域级 S3 内网访问地址 `tos_s3_internal_endpoint`。
- **VKE 子模块（`modules/vke`）**：校验镜像架构与已有依赖，创建启用 IRSA 与控制面证书特性开关的集群后，并行创建启用 kubelet 证书特性开关、数据盘绑定挂载与可选沙箱镜像预热的节点池，以及 3 项基础组件（`core-dns`、`csi-ebs`、`fsxset-controller`）。
- **IAM 子模块（`modules/iam`）**：基于集群 OIDC 信息创建 4 个独立工作负载角色，按授权配置创建 2–4 条自定义策略并绑定。
- **辅助脚本目录（`scripts/`）**：提供纯 Python `3.9+` 标准库实现的部署前只读预检与部署后只读验收工具。

### 3.3 核心代码示例

根模块 `main.tf` 先调用 `catalog` 解析地域默认配置，再按依赖关系串联 `network`、`tos`、`vke` 与 `iam` 子模块：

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
  # 其余版本、节点数、系统盘/数据盘、密码与组件参数透传自根变量（完整调用见 main.tf）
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

## 4. 使用说明

本工程支持通过 InfraManager 在云上一键部署或下载模板在本地运行。推荐使用云上部署方式，无需自行准备 Terraform 运行环境，只需在平台填写参数即可完成资源创建和托管。

### 4.1 云上部署

InfraManager 是火山引擎提供的 Terraform 托管工作台，更多产品介绍参见 [InfraManager 产品介绍](https://docs.volcengine.com/docs/infrastructure-management/product-introduction?lang=zh)。

模板要求 `volcengine/volcenginecc >= 0.0.81`。如需自行打包上传自定义模板 ZIP，请从已提交版本运行 `git archive --format=zip -o template.zip HEAD`，不包含本地生成的 `.terraform.lock.hcl` 和 `.terraform/`。

#### 4.1.1 准备权限

部署前请确认目标账号已开通 VKE、ECS、VPC、NAT/EIP、IAM、TOS 服务及 VKE 服务关联角色，并准备 InfraManager 执行委托角色：

1. 在 **访问控制 > 角色** 创建服务角色（例如 `AgentKitInfraManagerExecutionRole`），可信服务选择 **基础设施管理器（IaC 工作台）**，授信策略使用下方第一段 JSON。
2. 在 **访问控制 > 权限策略** 创建一份自定义策略，粘贴第二段 JSON，保存后绑定到该角色（如始终使用复用网络或复用 TOS 桶模式，可按最小权限原则裁减对应的 VPC/子网或 TOS 桶创建与删除动作）。
3. 创建资源栈时，在 **委托角色** 中选择该角色，操作参见 [创建资源栈](https://docs.volcengine.com/docs/infrastructure-management/create-a-resource-stack?lang=zh)。

若后续在本地或跳板机运行只读辅助脚本，调用凭证还需具备以下只读权限：`scripts/verify_bootstrap.py` 需具备 `vke:ForwardKubernetesApi` 及目标集群 Kubernetes 只读 RBAC；`scripts/preflight_check.py` 需具备 `ecs:DescribeInstanceTypes`、`ecs:DescribeAvailableResource`、`vke:ListSupportedResourceTypes`、`vke:ListSupportedImages`、`vke:ListSupportedAddons`（校验 EFS 接入点时另需 `sts:GetCallerIdentity` 与 `efs:DescribeAccessPoints`）。

**角色授信策略**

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

**执行角色权限策略**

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

#### 4.1.2 选择模板

打开 [InfraManager 控制台](https://console.volcengine.com/iac)，进入 **模板管理 > 公开模板**，搜索“Agent Substrate 与 Agent Executor 集群准备方案”。

#### 4.1.3 创建资源栈

选择模板并点击 **创建资源栈**，根据实际需求填写资源栈信息和模板参数。创建并检查执行计划，确认变更符合预期后，点击 **执行部署**。

参数填写要点（完整参数清单见第 4.2.1 节）：

- **网络模式**：`create_vpc = false`（变量默认）时填写已有 `vpc_id` 及三类 `subnet_ids`（控制面至少 2 个跨可用区）；若选择 `create_vpc = true`（`terraform.tfvars` 预置示例），请将 `vpc_id` 与三类 `subnet_ids` 留空，由模板新建 1 个 VPC 与 2 个跨可用区子网。
- **TOS 存储桶**：必填全局唯一的 `tos_bucket_name`（必须以 `substrate-` 开头）。默认 `use_existing_tos_bucket = false` 新建私有桶；如需复用已有桶请设为 `true`。
- **节点配置与敏感密码**：`node_password` 请在平台敏感参数栏填写，不要写入普通参数文件；默认规格为 `g4i`、`32` vCPU、固定 `2` 节点、系统盘 `80` GiB `ESSD_PL0`、数据盘 `300` GiB `ESSD_FlexPL`，可按需配置 `sandbox_prewarm_images` 与 CSI/CR 授权。
- **资源数量预期**：按变量默认新建 `12` 个资源（`create_vpc = true` 为 `15` 个；`use_existing_tos_bucket = true` 减 `1` 个；启用 CSI 或 CR 授权策略各加 `1` 个，合计 `11`–`17` 个）。模板预装 `core-dns`、`csi-ebs` 与 `fsxset-controller`，`csi-fsx` 与 `vke-agent-identity` 不在模板安装范围内。

#### 4.1.4 部署验证

在资源栈详情页确认状态为“成功”，并在 **资源** 页签核对资源数量（变量默认 `12` 个；`create_vpc = true` 时 `15` 个；`use_existing_tos_bucket = true` 减 `1` 个；启用 CSI/CR 授权策略各加 `1` 个），然后查看以下 `13` 项非敏感输出：

| 输出 | 用途 |
| --- | --- |
| `cluster_name` | 新建 VKE 集群名称（非敏感） |
| `cluster_id` | VKE 集群 ID，用于在 AgentKit 选择运行基座时核对集群（非敏感） |
| `substrate_role_name` | Substrate 对象存储 IAM 角色名称（非敏感） |
| `substrate_role_trn` | Substrate 对象存储 IAM 角色 TRN，供下游配置（非敏感） |
| `cr_role_name` | CR 私有镜像拉取 IAM 角色名称（非敏感） |
| `cr_role_trn` | CR 私有镜像拉取 IAM 角色 TRN（非敏感） |
| `csi_role_name` | CSI 存储 IAM 角色名称（非敏感） |
| `csi_role_trn` | CSI 存储 IAM 角色 TRN，供下游 `csi-fsx` 配置（非敏感） |
| `identity_role_name` | Agent Identity IAM 角色名称（非敏感） |
| `identity_role_trn` | Agent Identity IAM 角色 TRN（非敏感） |
| `tos_bucket_name` | 已创建或校验通过的 Substrate 快照 TOS 桶名称（非敏感） |
| `tos_s3_internal_endpoint` | 桶所在地域的 TOS S3 兼容内网地址，含 `https://`（非敏感） |
| `cluster_console_url` | VKE 集群控制台详情页链接（非敏感） |

##### 步骤 1：核对基础资源

1. **VKE 集群**：打开 `cluster_console_url` 进入集群详情页。
   - 预期：集群状态为 `Running`、Kubernetes 版本 `>= 1.36`、标签含 `app=substrate`；在 **总览 > 概览** 确认 IRSA 已开启并记录真实 `Issuer`（格式 `https://oidc-vke-<region>.tos-<region>.volces.com/<cluster_id>`）。
   - 异常排查：若集群创建失败或长时间未就绪，优先核对子网空闲 IP、双可用区分布以及执行角色 VKE/VPC 权限。
2. **节点池与预装组件**：
   - 预期：在 **节点管理 > 节点池** 确认 `${name_prefix}-workers` 就绪节点数等于 `node_count`（默认 `2`）、系统为 Ubuntu 24.04、数据盘挂载至 `/mnt/vke-data`；在 **组件管理** 确认 `core-dns`、`csi-ebs` 与 `fsxset-controller`（`Managed`）均为 `Running`。
   - 异常排查：若节点未就绪，检查目标可用区 ECS 机型库存、系统盘/数据盘类型兼容性及节点初始化脚本是否超过 8 KiB 限制。
3. **工作负载角色与快照桶**：
   - 预期：在 **访问控制 > 角色** 核对四组角色名称与 TRN，确认 Substrate 与 Identity 已绑定对应自定义策略，CR 与 CSI 的绑定状态与所填授权清单或全量开关一致；在 TOS 控制台确认 `tos_bucket_name` 位于目标地域且访问权限为私有。
   - 异常排查：若策略未绑定，核对 CSI/CR 清单与全量开关是否按预期配置。

##### 步骤 2：核验四个角色、证书特性开关和集群

云上部署无本地 Terraform State，请下载完整模板到本地，确认包含 `scripts/verify_bootstrap.py`、`scripts/cloud_api.py`、`scripts/storage_scope.py`、`scripts/g4_catalog.py` 及 `modules/catalog/g4_catalog.tf.json`，在具备 Python `3.9+` 与只读凭证环境变量（`VOLCENGINE_ACCESS_KEY`、`VOLCENGINE_SECRET_KEY`）的终端进入模板根目录执行（传入资源栈输出的实际值）。

脚本为只读操作，可安全重复执行，单次 API 请求超时 `30` 秒，退出码 `0` 表示通过、`1` 表示存在未通过项。`--full` 会额外检查控制面 API Server、节点池及各节点 kubelet 的 `ClusterTrustBundle`、`ClusterTrustBundleProjection`、`PodCertificateRequest` 开关与 `certificates.k8s.io/v1beta1` API 发现结果。若修改了非默认节点数、规格族、vCPU、数据盘、删除保护、Service CIDR、组件版本或启用了 CSI/CR 授权，请按需追加 `--expected-nodes`、`--instance-family`、`--vcpu`、`--data-volume-type`、`--data-volume-size`、`--expect-delete-protection`、`--service-cidr`、`--iam-inputs <scope.json>` 参数。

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

- **预期结果**：JSON 输出 `"passed": true`、`"failures": []`，进程退出码为 `0`。
- **异常排查**：出现 HTTP `403` 时优先核对执行凭证的 `vke:ForwardKubernetesApi` 权限与集群 Kubernetes RBAC；证书特性开关未通过时确认部署所用 Provider 版本至少为 `0.0.81`；IAM 策略不匹配时确认已通过 `--iam-inputs` 传入非默认 CSI/CR 授权输入。

##### 步骤 3：选择集群接入方式

###### 通过 AgentKit 选择运行基座（推荐）

1. 集群验收通过后，登录 [AgentKit 控制台](https://console.volcengine.com/agentkit)，切换到集群所在地域。
2. 选择本资源栈创建的 VKE 集群作为运行基座，并用资源栈输出的 `cluster_id` 核对所选集群。

###### 在 VKE 控制台手动部署（可选）

以下步骤使用集群内的 PostgreSQL 和本资源栈准备的 TOS 快照桶。使用已有 RDS PostgreSQL 时，可跳过第 1 步，在 Substrate 应用模板中填写数据库连接信息。

**第 1 步：部署 PostgreSQL（如改用外部 RDS 可跳过）**

1. **应用中心 > 应用模板 > 数据库** → 点 **postgres** → 点右上角 **部署**。
2. 填写：
   - **名称**：`postgres`
   - **集群**：选择目标集群（`<cluster_name>`）
   - **命名空间**：`postgres-system`（下拉框新建）
   - **`values.yaml`**：保持默认即可
3. 勾选协议 → 点 **确定**。
4. 预期：`postgres-system` 下 `statefulset/postgres-postgres` 为 `1/1 Ready`，`pvc/data-postgres-postgres-0` 为 `Bound`。

**第 2 步：部署 Substrate（须等第 1 步就绪后）**

1. **应用中心 > 应用模板 > AI** → 点 **substrate** → 选版本（示例 `v0.1.0` 或当前可用版本）→ 点右上角 **部署**。
2. 填写：
   - **名称**：`substrate`
   - **集群**：选择目标集群（`<cluster_name>`）
   - **命名空间**：`ate-system`（下拉框新建）
   - **`values.yaml`（对接集群 IRSA 与本模板输出的 TOS 桶及角色）**：点击编辑图标，配置步骤 1 记录的真实 IRSA Issuer；同时按 Chart 文档在 `objectStore` 段填入 `tos_bucket_name`、`tos_s3_internal_endpoint`，并将对象存储 `nodeRoleTrn`、`controlRoleTrn` 设为 `substrate_role_trn`（启用私有 CR 拉取时使用 `cr_role_trn`，其余 PostgreSQL 参数保持默认）：

```yaml
auth:
  kubernetesIssuer: https://oidc-vke-<region>.tos-<region>.volces.com/<cluster_id>
```

3. 勾选协议 → 点 **确定**。
4. 预期：`ate-system` 下 `ate-api-server`、`atelet` 等工作负载全部 `Ready`，初始化 Job 全部 `1/1 Succeeded`，且集群内已签发 `ClusterTrustBundle`。如配置了 `sandbox_prewarm_images`，可在 Substrate 就绪后按第 4.2.4 节第 3 部分在节点上核验镜像预热结果。

**第 3 步：部署 AX（须等第 2 步 Substrate 就绪后）**

1. **应用中心 > 应用模板 > AI** → 点 **ax** → 选版本（示例 `0.1.0` 或当前可用版本）→ 点右上角 **部署**。
2. 填写：
   - **名称**：`ax`
   - **集群**：选择目标集群（`<cluster_name>`）
   - **命名空间**：`ax-system`（下拉框新建）
   - **`values.yaml`**：保持默认即可
3. 勾选协议 → 点 **确定**。
4. 预期：`ax-system` 下 `ax-server` 与 `ax-pool` 全部 `Ready`，初始化 Job 全部 `1/1 Succeeded`。

**在 Substrate 就绪后安装 CSI 和 Identity**

1. 安装 `csi-fsx` 时配置 IRSA，使用 `csi_role_trn`，开启 Substrate 对接和 TLS。组件就绪后更新 `FSXSet/default` 的 `spec.enableSubstrate=true`、`spec.createMode=Immediate`、`spec.scaleDownAfterNoDependency=false`。
2. 使用目标账号查询 `ListSupportedAddons`。可安装 `vke-agent-identity v0.0.2` 后，在组件安装配置中启用 `SubstrateProvider` 并指定 `identity_role_name` 对应的独立角色。其他应用和存储组件可先行部署。
3. 如需在本地使用 `kubectl` 与 `ax` CLI 验证沙箱任务快照，可临时在集群 **连接信息** 开启 API Server 公网访问（测完后关闭），或使用 VKE **CloudShell** 操作。

### 4.2 本地部署

您也可以下载本工程模板在本地运行，需要按照下述步骤操作。

#### 4.2.1 环境准备

**基础环境**：

- Terraform **1.5.7**（根模块与子模块均锁定 `required_version = "= 1.5.7"`）。
- Provider `volcengine/volcenginecc` 的版本须满足 `>= 0.0.81`。如果本地锁文件记录的版本低于此要求，运行 `terraform init -upgrade`。
- Python **3.9+**（运行 `scripts/` 独立辅助脚本，仅需标准库）。

**服务与配额**：

- 已开通 VKE、ECS、VPC、NAT/EIP、IAM、TOS 及 VKE 服务关联角色，具备第 4.1.1 节所需权限与目标地域配额。
- 复用模式需已有同地域跨双可用区 VPC 与子网；新建模式需预留 `1` 个 VPC 与 `2` 个子网配额。

**凭证注入**（推荐使用环境变量，不要写入代码或 `tfvars`）：

```bash
export VOLCENGINE_ACCESS_KEY="your_access_key"
export VOLCENGINE_SECRET_KEY="your_secret_key"
export VOLCENGINE_REGION="cn-beijing"
```

地域说明：`providers.tf` 已显式配置 `region = var.region`，`VOLCENGINE_REGION` 不会覆盖 `terraform.tfvars` 或 `-var` 中的 `region`（默认 `"cn-beijing"`）；运行 `scripts/` 脚本时请通过 `--region` 与之保持一致。

**敏感业务变量**：`node_password`（根变量 `node_password`，`sensitive = true`）用于设置工作节点 `root` 登录密码，请通过环境变量注入，不要写入 `terraform.tfvars`（`terraform.tfvars` 中同名字段优先级高于 `TF_VAR_*`）：

```bash
# 须为 8~30 位，不能以 / 或 $6$ 开头，不得使用弱口令占位符，至少包含大小写字母、数字、特殊字符中的三类
export TF_VAR_node_password="<your-strong-node-password>"
```

**重点参数**（`terraform.tfvars` 会自动加载，部署前请替换为目标环境真实配置）：

| 参数 | 默认值/入口 | 说明 |
| --- | --- | --- |
| `region` | `"cn-beijing"` | 目标部署地域，决定默认机型、镜像、双可用区与地址 |
| `name_prefix` | 必填（`terraform.tfvars` 示例 `"agentkit-demo2"`） | 集群、节点池、四项工作负载自定义策略（`${name_prefix}-<purpose>-policy`）及新建网络命名前缀 |
| `create_vpc` | `false`（`terraform.tfvars` 示例 `true`） | 是否新建 1 个 VPC 与 2 个跨可用区子网 |
| `vpc_cidr` | `"10.0.0.0/16"` | 新建模式 VPC IPv4 网段 |
| `subnet_cidrs` | `["10.0.0.0/20", "10.0.16.0/20"]` | 新建模式 2 个跨可用区子网网段 |
| `availability_zones` | `[]` | 可选新建模式双可用区；留空按地域取机型目录中的默认值 |
| `vpc_id` | `""`（`create_vpc = false` 时必填） | 复用模式已有 VPC ID；`create_vpc = true` 时留空 |
| `control_plane_subnet_ids` | `[]`（`create_vpc = false` 时必填） | 复用模式控制面子网 ID 列表（至少 2 个跨 AZ） |
| `node_subnet_ids` | `[]`（`create_vpc = false` 时必填） | 复用模式节点子网 ID 列表 |
| `pod_subnet_ids` | `[]`（`create_vpc = false` 时必填） | 复用模式 Pod 子网 ID 列表 |
| `service_cidr` | `"172.28.96.0/22"` | Service 网段，不与 VPC 或互通网络重叠 |
| `kubernetes_version` | `"1.36"` | VKE 集群版本（要求 `>= 1.36`） |
| `instance_family` | `"g4i"` | 节点规格族。可选 `g4i` 或 `g3i`。 |
| `vcpu` | `32` | 单节点 CPU 数（整数，至少 8）；按地域和规格族查表 |
| `node_count` | `2` | 节点池固定节点数（2–100） |
| `sandbox_prewarm_images` | `[]` | 支持匿名拉取的公共镜像列表，按 digest 引用预热。留空关闭预热。 |
| `sandbox_prewarm_concurrency` | `2` | 每台节点同时预热的镜像数量上限，1～8 的整数 |
| `image_id` | `""` | x86_64 Ubuntu 24.04 镜像 ID；留空按地域取默认值 |
| `system_volume_type` | `"ESSD_PL0"` | 系统盘类型（`ESSD_PL0` / `ESSD_FlexPL`） |
| `system_volume_size` | `80` | 系统盘容量（GiB，`40`~`2048`） |
| `data_volume_type` | `"ESSD_FlexPL"` | 每节点数据盘类型。支持 `ESSD_FlexPL`、`ESSD_PL0`、`TSSD_TL0`、`Ultra_Disk`、`RSSD_PL0`，以账号、可用区及机型支持为准。 |
| `data_volume_size` | `300` | 每节点数据盘容量，单位 GiB，取整数。范围 20～32768，`TSSD_TL0` 为 40～32768，`RSSD_PL0` 为 256～16384。 |
| `node_password` | 必填（`sensitive`，环境变量注入） | 节点 `root` 登录密码 |
| `csi_allow_all_storage` | `false` | 允许读写所有 TOS 和 EFS，开启时所有 CSI 清单须为空。 |
| `csi_tos_buckets` | `[]` | 每桶一项，填写 `bucket_name`。可选 `read_only`，默认 `false`（读写）。 |
| `csi_tos_bucket_names` | `[]` | 旧版读写桶名清单，与 `csi_tos_buckets` 互斥。 |
| `csi_efs_access_points` | `[]` | 每组 `file_system_trn` 和 `access_point_id` 填写一次。可选 `read_only`，默认 `false`。文件系统须属于当前账号和目标地域，接入点须启用 IAM。 |
| `cr_allow_all_repositories` | `false` | 允许拉取所有 CR 仓库，开启时仓库清单须为空。 |
| `cr_repositories` | `[]` | registry、namespace、repository 对象清单。 |
| `use_existing_tos_bucket` | `false` | 是否复用已有 TOS 桶（`false` 时创建新桶） |
| `tos_bucket_name` | 必填（`terraform.tfvars` 示例 `"substrate-snapshots"`） | Substrate 快照 TOS 桶名称（须以 `substrate-` 开头，总长 11–63 字符，部署前替换为全局唯一名称） |
| `core_dns_version` | `"1.12.4"` | `core-dns` 组件版本 |
| `csi_ebs_version` | `"v1.6.0"` | `csi-ebs` 组件版本 |
| `fsxset_controller_version` | `"v0.7.1"` | `fsxset-controller` 托管组件版本 |
| `cluster_delete_protection_enabled` | `false` | 是否开启集群删除保护（默认关闭；生产环境可设为 `true`） |
| `project_name` | `"default"` | 火山引擎项目名称 |
| `tags` | `[]`（`terraform.tfvars` 示例含 `env=demo`） | 附加标签 `{ key, value }` 列表（VKE 集群自动附加 `app=substrate`） |

每个新节点挂载一块数据盘（默认 300 GiB FlexPL）到 `/mnt/vke-data`。VKE 将 kubelet 和 containerd 目录绑定到这块盘；节点初始化脚本绑定 `/var/lib/ate` 和 `/var/lib/objectstore-plugin` 并在重启时恢复。

CSI 授权输入示例（`terraform.tfvars.json`）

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

只读桶允许列举和读取对象，仅向读写桶授予对象写入和删除权限。每条 EFS 挂载语句同时限定文件系统 TRN 和接入点 ID。只读接入点仅授予 `efs:ClientMount`，读写接入点另授予 `efs:ClientWrite` 和 `efs:ClientRootAccess`。

默认地域为北京。32 vCPU 对应 `ecs.g4i.8xlarge` 或 `ecs.g3i.8xlarge`，取决于 `instance_family`，新建子网默认选择北京 A、D 区。完整地域、vCPU、镜像与可用区映射见机型目录 `modules/catalog/g4_catalog.tf.json`。打包时须包含 `modules/catalog/g4_catalog.tf.json`。库存按目标账号在部署前使用预检脚本查询。

已有资源栈升级时请删除旧参数 `instance_types`，改传 `vcpu`。首次创建后保留已有子网位置。权限清单变更后重新计划并部署同一栈；清空清单且关闭全量开关会移除对应策略绑定。使用有状态验收时脚本读取栈中的预期策略；无本地状态时用 `--iam-inputs <scope.json>` 指定非默认清单或开关。

#### 4.2.2 场景化部署示例

在工程根目录执行初始化与语法校验（不创建云资源）：

```bash
terraform init
terraform fmt -check -recursive
terraform validate
```

**场景 1：复用已有 VPC + 新建 TOS 桶（默认新建 12 个资源）**

- **适用条件**：已有跨可用区 VPC 与子网，需要模板新建私有 TOS 桶并准备集群底座。
- **输入配置**：在 `terraform.tfvars` 中设置 `create_vpc = false`、`use_existing_tos_bucket = false`，填入真实网络 ID 与全局唯一 `tos_bucket_name`，注入 `TF_VAR_node_password`。
- **执行命令**：

```bash
terraform plan -out=tfplan
terraform apply tfplan
```

- **预期变化**：新建 `12` 个资源（`1` 个 TOS 桶、`1` 个 VKE 集群、`1` 个节点池、`3` 个预装组件、`2` 条策略、`4` 个角色）；如改设 `use_existing_tos_bucket = true` 则少建 `1` 个桶（`11` 个资源）；启用 CSI 或 CR 授权策略时分别增加 `1` 个策略资源。

**场景 2：全自动新建跨可用区 VPC 与子网（新建 15 个资源）**

- **适用条件**：暂无现成网络，需由模板一并创建 `1` 个 VPC 与 `2` 个跨可用区子网。
- **输入配置**：根目录 `terraform.tfvars` 已默认预置 `create_vpc = true`（且 `vpc_id` 与三类 `subnet_ids` 为空），替换全局唯一 `tos_bucket_name` 并注入 `TF_VAR_node_password` 后可直接执行，或按需显式传参覆盖。
- **执行命令**：

```bash
terraform plan -var="create_vpc=true" -var="vpc_id=" -var='control_plane_subnet_ids=[]' -var='node_subnet_ids=[]' -var='pod_subnet_ids=[]' -out=tfplan
terraform apply tfplan
```

- **预期变化**：在场景 1 基础上额外创建 `1` 个 VPC 与 `2` 个子网（默认共 `15` 个资源；启用 CSI 或 CR 授权策略时分别再增加 `1` 个策略资源）。

**场景 3：按需变更 CSI/CR 授权范围或配置沙箱镜像预热（存量栈更新）**

- **适用条件**：已在运行的目标集群需要新增或回收 CSI 存储桶/EFS 接入点权限、CR 私有仓库拉取权限，或为后续新建/替换节点开启公共沙箱镜像匿名预热。
- **输入配置**：在 `terraform.tfvars` 或 `-var-file` 中修改 `csi_tos_buckets` / `csi_efs_access_points` / `csi_allow_all_storage`、`cr_repositories` / `cr_allow_all_repositories` 或 `sandbox_prewarm_images` / `sandbox_prewarm_concurrency`。
- **执行命令**：

```bash
terraform plan -out=tfplan
terraform apply tfplan
```

- **预期变化**：变更 CSI/CR 授权清单或开关时，仅原地增删或更新对应 `volcenginecc_iam_policy` 与角色策略绑定（清空清单且关闭对应全量开关会删除该策略并解绑），不重建集群与节点池；变更 `sandbox_prewarm_images` 或 `sandbox_prewarm_concurrency` 会更新节点池 `initialize_script`，对新建或替换节点自动生效（已有节点按第 4.2.4 节第 3 部分处理）。

#### 4.2.3 部署预期结果

场景 1 默认新建 `12` 个资源，场景 2（当前 `terraform.tfvars` 预置示例）默认新建 `15` 个资源；`use_existing_tos_bucket = true` 减少 `1` 个桶，启用 CSI 或 CR 授权策略各增加 `1` 个策略（总计 `11`–`17` 个）。运行以下命令查看 `13` 项非敏感输出（完整说明见第 4.1.4 节输出表）：

```bash
terraform output
```

#### 4.2.4 部署后验证

交付脚本说明（下载完整模板后，均在工程根目录使用 Python `3.9+` 与第 4.2.1 节凭证环境变量运行；所有脚本均为只读查询、不修改云资源、可重复执行；单次 API 请求超时 `30` 秒，`terraform show` 超时 `60` 秒；退出码 `0` 表示通过，`1` 表示失败）：

- `scripts/cloud_api.py`：OpenAPI V4、TOS4 与 `ForwardKubernetesApi` 公共只读客户端（被预检与验收脚本依赖）。
- `scripts/g4_catalog.py`：读取 `modules/catalog/g4_catalog.tf.json` 的公共机型目录模块（被预检与验收脚本依赖）。
- `scripts/storage_scope.py`：CSI TOS 桶与 EFS 接入点授权范围解析校验模块（被预检与验收脚本依赖）。
- `scripts/preflight_check.py`：部署前只读预检，校验网络/子网、至少 1 区可用库存、镜像交集、TOS 桶、EFS 接入点及 3 项预装组件。
- `scripts/verify_bootstrap.py`：部署后只读验收，核对集群、节点池与节点基线、3 项组件与集群内对象、TOS 桶、四个角色及对应策略（有本地状态时自动读取数据盘与预期策略；无状态使用 `--cluster-id` 验收自定义配置时，传入对应参数，例如 `--data-volume-type ESSD_PL0 --data-volume-size 500` 及 `--iam-inputs <scope.json>`）。

**1. 部署前预检（可选，在工程根目录执行）**

```bash
# 复用已有网络模式检查示例（新建网络模式改传 --create-vpc 即可）
python3 scripts/preflight_check.py \
  --region cn-beijing \
  --vpc-id <VPC_ID> \
  --control-plane-subnets <SUBNET_C> <SUBNET_D> \
  --node-subnets <SUBNET_C> <SUBNET_D> \
  --pod-subnets <SUBNET_C> <SUBNET_D> \
  --tos-bucket-name <TOS_BUCKET_NAME> \
  --node-count 2 --vcpu 32
```

- **预期结果**：输出 `"passed": true` 与 `"failures": []`，退出码为 `0`。
- **异常排查**：按 `failures` 列表逐项检查目标可用区 ECS 实时库存、子网空闲 IP 是否满足 `node_count * 32 + 16`、镜像是否在 VKE 支持交集中、TOS 桶名是否全局冲突或地域不匹配，以及 EFS 接入点是否已启用 IAM。

**2. 部署后验收**

1. 按第 4.1.4 节步骤 1 在控制台核对集群、节点池、预装组件、角色与快照桶。
2. 在工程根目录执行只读验收脚本（本地部署自动读取当前 Terraform State）：

```bash
# 阶段一：刚完成 terraform apply 后验收基础底座
python3 scripts/verify_bootstrap.py --region cn-beijing

# 全量验收：检查控制面与每个节点的证书特性开关实际值
python3 scripts/verify_bootstrap.py --region cn-beijing --full
```

- **预期结果**：输出 `"passed": true` 与 `"failures": []`，退出码为 `0`。
- **异常排查**：出现 HTTP `403` 时核对凭证的 `vke:ForwardKubernetesApi` 权限与集群 Kubernetes RBAC；证书特性开关未通过时确认 Provider 版本至少为 `0.0.81`；节点基线或组件未通过时核对对应 Pod 与节点状态。

验收通过后，推荐在 AgentKit 选择 VKE 集群作为运行基座。如需在 VKE 控制台手动部署下游应用，参见第 4.1.4 节步骤 3。

**3. 沙箱镜像预热（可选，云上与本地部署均适用）**

每台新节点通过 Base64 编码的 `InitializeScript` 先将数据盘上的 Substrate 目录进行绑定挂载。配置预热镜像后，脚本安装 `agentkit-image-prewarm.timer`，等待本机 atelet 就绪后调用 `/run/atelet/atelet.sock` 的 `POST /v1/images/preheat`，将镜像下载并解包到 Substrate 缓存；仅拉取到 containerd 缓存不能替代此步骤。

在 `terraform.tfvars` 中填写镜像列表（将示例仓库及 64 位小写十六进制 digest 替换为实际公共镜像引用）：

```hcl
sandbox_prewarm_images = [
  "registry.example.com/team/image-a@sha256:<64-lowercase-hex-digest>",
  "registry.example.com/team/image-b@sha256:<64-lowercase-hex-digest>",
]
sandbox_prewarm_concurrency = 2
```

脚本去掉 tag、保留 digest 并去重，按并发上限分批预热所有镜像。每个镜像成功后写入 `/run/agentkit-image-prewarm/<镜像引用的SHA256>.done`，文件内容为完整镜像引用；全部成功后生成 `/run/agentkit-image-prewarm.done`。失败时保留已成功镜像的标记，约 60 秒后仅重试未成功的镜像。服务总超时按镜像数量和并发数计算，每批最多 31 分钟。

初始化脚本内联于 `modules/vke/main.tf`，不使用 InfraManager 禁止的 `file` / `templatefile` 文件读取函数。

预热需要支持匿名预热的 atelet，每个请求仅发送镜像引用：

```json
{"image":"<registry/repository>@sha256:<64-lowercase-hex-digest>"}
```

运行前提：atelet 已在每台目标工作节点运行并将 `/run/atelet` 挂载到宿主机；节点可访问目标镜像仓库，并已安装 Bash、`flock`、`curl` 和 GNU `base64`。在每台工作节点宿主机执行以下命令核验：

```bash
sudo systemctl start agentkit-image-prewarm.service
sudo journalctl -u agentkit-image-prewarm.service -n 50 --no-pager
sudo grep -H . /run/agentkit-image-prewarm/*.done
sudo test -f /run/agentkit-image-prewarm.done && echo "prewarm-done"
```

- **预期结果**：每个成功镜像日志均输出 `Substrate image prewarm completed (HTTP 204): <镜像引用>`，每个镜像均生成对应 `.done` 文件，且最后一条命令输出 `prewarm-done`。
- **异常排查**：缺少 `/run/atelet/atelet.sock` 时任务会保持等待并每 60 秒重试；返回 `400` 时核对镜像引用格式及 atelet 是否支持匿名预热；返回 `404` 时核对接口版本；返回 `403` 时确认目标镜像仓库允许匿名拉取。

预热在 Substrate 安装就绪后执行。配置镜像列表后，新建和替换节点会自动安装预热任务。更新已有节点时，下发渲染后的脚本以及对应的 systemd service 和 timer，执行 `sudo systemctl daemon-reload` 和 `sudo systemctl enable --now agentkit-image-prewarm.timer`，再按上述命令验收。

初始化脚本的 Base64 长度受 VKE 8 KiB 限制，超限时需减少镜像数量或缩短引用。预热成功后，节点会在下次启动时重新预热，缓存受 atelet GC 管理。需要再次预热某个镜像时，删除其独立 `.done` 和全局 `.done` 后重新启动服务。将 `sandbox_prewarm_images` 设为 `[]` 可关闭新节点的预热；已有节点可执行 `sudo systemctl disable --now agentkit-image-prewarm.timer` 停用定时任务。

#### 4.2.5 销毁资源

集群删除保护默认关闭（`cluster_delete_protection_enabled = false`），支持整栈销毁；但新建 TOS 桶在非空时无法直接删除，销毁前请按以下步骤操作：

1. 确认没有应用继续使用该集群。若选择了手动部署，按安装的反向顺序卸载组件和应用，再清理不再使用的工作负载和 PVC。
2. 如使用 `use_existing_tos_bucket = false` 且桶内已有对象或分片碎片，须先在 TOS 控制台清空对应桶（`use_existing_tos_bucket = true` 时复用桶不在本栈销毁范围内，不会被删除）。
3. 若此前手动将 `cluster_delete_protection_enabled` 设为 `true`，请先改回 `false` 并执行一次 `terraform apply` 关闭删除保护（保持默认 `false` 时可跳过此步）。
4. 审核销毁计划并销毁整栈：

```bash
terraform plan -destroy
terraform destroy
```

注意事项：

- 销毁前审核待删除资源；销毁会删除 Terraform 管理的资源。
- 若使用 `create_vpc = false`（复用模式）或 `use_existing_tos_bucket = true`，既有 VPC、子网与复用桶不会被销毁；若使用 `create_vpc = true`，新建 VPC 与双子网会随栈一并删除。
- 销毁完成后建议在 VPC/EIP 控制台复核无残留集群关联资源。

## 5. 总结

- **网络与存储双模适配**：支持复用或自动新建跨可用区 VPC 与子网，并支持新建或复用 `substrate-` 私有 TOS 快照桶，统一输出区域级 S3 内网地址。
- **集群底座与节点就绪**：统一编排 Kubernetes `>= 1.36` 托管集群、IRSA、控制面与节点 kubelet 证书特性开关、数据盘持久化绑定挂载、3 项基础组件及可选公共沙箱镜像匿名预热。
- **最小权限四角色隔离**：四个工作负载角色均绑定集群 ID 与独立 OIDC 信任主体；CSI 与 CR 默认无授权，按资源清单或各自全量开关精确绑定策略。
- **只读预检与部署验收配套**：提供纯 Python 标准库预检与全量验收脚本，适用于云上与本地两种部署方式，便于交付前核验基础底座与证书特性开关状态。
