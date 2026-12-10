variable "region" {
  type        = string
  description = "部署目标地域，默认 cn-beijing；用于匹配地域默认机型、Ubuntu 24.04 镜像、双可用区及 TOS/控制台地址。"
  default     = "cn-beijing"

  validation {
    condition     = length(trimspace(var.region)) > 0
    error_message = "region 不能为空。"
  }
}

variable "name_prefix" {
  type        = string
  description = "生成集群名、节点池名、Substrate/CSI 角色策略名及新建网络名称的统一前缀（2~32 个字符，小写字母开头）。"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,31}$", var.name_prefix))
    error_message = "name_prefix 须为 2~32 个字符，以小写字母开头，仅含小写字母、数字和连字符 (-)。"
  }
}

variable "create_vpc" {
  type        = bool
  description = "是否新建 1 个 VPC 与 2 个跨可用区子网（默认 false 复用已有网络；true 时控制面、节点与 Pod 共用新建子网）。"
  default     = false
}

variable "vpc_cidr" {
  type        = string
  description = "仅 create_vpc = true 时生效的新建 VPC IPv4 网段，默认 10.0.0.0/16，须与 service_cidr 及互通网络不重叠。"
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr 必须是合法的 IPv4 CIDR 网段。"
  }
}

variable "subnet_cidrs" {
  type        = list(string)
  description = "仅 create_vpc = true 时生效的 2 个跨可用区子网网段列表，默认 [\"10.0.0.0/20\", \"10.0.16.0/20\"]。"
  default     = ["10.0.0.0/20", "10.0.16.0/20"]

  validation {
    condition = (
      length(var.subnet_cidrs) == 2 &&
      length(distinct(var.subnet_cidrs)) == 2 &&
      alltrue([for c in var.subnet_cidrs : can(cidrhost(c, 0))])
    )
    error_message = "subnet_cidrs 必须包含恰好 2 个不重复且格式合法的 IPv4 CIDR 网段。"
  }
}

variable "availability_zones" {
  type        = list(string)
  description = "可选新建子网目标可用区列表（2 个不同可用区）；留空时按 region 自动选用内置双可用区。"
  default     = []

  validation {
    condition = (
      length(var.availability_zones) == 0 ||
      (
        length(var.availability_zones) == 2 &&
        length(distinct(var.availability_zones)) == 2 &&
        alltrue([for z in var.availability_zones : length(trimspace(z)) > 0])
      )
    )
    error_message = "availability_zones 须留空（使用地域默认值）或提供 2 个互不相同的非空可用区 ID。"
  }
}

variable "vpc_id" {
  type        = string
  description = "create_vpc = false 时必填的已有 VPC ID；create_vpc = true 时必须留空。"
  default     = ""

  validation {
    condition     = var.vpc_id == "" || can(regex("^vpc-[a-z0-9]+$", var.vpc_id))
    error_message = "vpc_id 须为空（create_vpc = true）或以 vpc- 开头的合法火山引擎 VPC ID。"
  }
}

variable "control_plane_subnet_ids" {
  type        = list(string)
  description = "create_vpc = false 时必填的控制面子网 ID 列表（至少 2 个，同 VPC 跨可用区）；create_vpc = true 时必须留空。"
  default     = []

  validation {
    condition = (
      length(var.control_plane_subnet_ids) == 0 ||
      (
        length(var.control_plane_subnet_ids) >= 2 &&
        length(distinct(var.control_plane_subnet_ids)) == length(var.control_plane_subnet_ids) &&
        alltrue([for s in var.control_plane_subnet_ids : can(regex("^subnet-[a-z0-9]+$", s))])
      )
    )
    error_message = "control_plane_subnet_ids 须为空（create_vpc = true）或提供至少 2 个不重复且以 subnet- 开头的子网 ID。"
  }
}

variable "node_subnet_ids" {
  type        = list(string)
  description = "create_vpc = false 时必填的工作节点子网 ID 列表；create_vpc = true 时必须留空。"
  default     = []

  validation {
    condition = (
      length(var.node_subnet_ids) == 0 ||
      (
        length(var.node_subnet_ids) >= 1 &&
        length(distinct(var.node_subnet_ids)) == length(var.node_subnet_ids) &&
        alltrue([for s in var.node_subnet_ids : can(regex("^subnet-[a-z0-9]+$", s))])
      )
    )
    error_message = "node_subnet_ids 须为空（create_vpc = true）或提供至少 1 个不重复且以 subnet- 开头的子网 ID。"
  }
}

variable "pod_subnet_ids" {
  type        = list(string)
  description = "create_vpc = false 时必填的 VPC-CNI Pod 子网 ID 列表；create_vpc = true 时必须留空。"
  default     = []

  validation {
    condition = (
      length(var.pod_subnet_ids) == 0 ||
      (
        length(var.pod_subnet_ids) >= 1 &&
        length(distinct(var.pod_subnet_ids)) == length(var.pod_subnet_ids) &&
        alltrue([for s in var.pod_subnet_ids : can(regex("^subnet-[a-z0-9]+$", s))])
      )
    )
    error_message = "pod_subnet_ids 须为空（create_vpc = true）或提供至少 1 个不重复且以 subnet- 开头的子网 ID。"
  }
}

variable "service_cidr" {
  type        = string
  description = "Kubernetes Service 分配集群内虚拟 IP 的网段，默认 172.28.96.0/22，不能与 VPC 或互通网络重叠。"
  default     = "172.28.96.0/22"

  validation {
    condition     = can(cidrhost(var.service_cidr, 0))
    error_message = "service_cidr 必须是合法的 IPv4 CIDR 网段。"
  }
}

variable "kubernetes_version" {
  type        = string
  description = "VKE 集群 Kubernetes 版本，必须 >= 1.36（默认 1.36）。"
  default     = "1.36"

  validation {
    condition = (
      can(regex("^[0-9]+\\.[0-9]+$", var.kubernetes_version)) &&
      (
        try(tonumber(split(".", var.kubernetes_version)[0]), 0) > 1 ||
        (
          try(tonumber(split(".", var.kubernetes_version)[0]), 0) == 1 &&
          try(tonumber(split(".", var.kubernetes_version)[1]), 0) >= 36
        )
      )
    )
    error_message = "Agent Substrate 要求 Kubernetes 版本 >= 1.36（例如 \"1.36\"）。"
  }
}

variable "instance_family" {
  type        = string
  description = "节点 ECS 规格族，支持 g4i 和 g3i。按地域、规格族和单节点 vCPU 选择机型。"
  default     = "g4i"
  nullable    = false

  validation {
    condition     = contains(["g4i", "g3i"], var.instance_family)
    error_message = "instance_family 仅支持 g4i 或 g3i。"
  }
}

variable "vcpu" {
  type        = number
  nullable    = false
  description = "每个节点的 vCPU 数。按 region、instance_family 和 vcpu 选择机型。"
  default     = 32

  validation {
    condition     = var.vcpu >= 8 && floor(var.vcpu) == var.vcpu
    error_message = "vcpu 须为不小于 8 的整数，且目标地域须有所选规格族的对应规格。"
  }
}

variable "node_count" {
  type        = number
  description = "节点池固定节点数量（默认 2，最小 2）。"
  default     = 2

  validation {
    condition     = var.node_count >= 2 && var.node_count <= 100 && floor(var.node_count) == var.node_count
    error_message = "node_count 须为 2~100 之间的整数。"
  }
}

variable "image_id" {
  type        = string
  description = "可选 x86_64 Ubuntu 24.04 镜像 ID；留空时按 region 自动选用默认镜像，手动覆盖须兼容全部候选机型。"
  default     = ""

  validation {
    condition     = var.image_id == "" || can(regex("^image-[a-z0-9]+$", var.image_id))
    error_message = "image_id 须为空（使用地域默认值）或以 image- 开头的合法镜像 ID。"
  }
}

variable "sandbox_prewarm_images" {
  type        = list(string)
  description = "支持匿名拉取的公共沙箱镜像列表，使用完整仓库地址及 sha256 digest。空列表关闭预热。"
  default     = []

  validation {
    condition = alltrue([
      for image in var.sandbox_prewarm_images :
      can(regex("^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+(:[A-Za-z0-9_.-]+)?@sha256:[a-f0-9]{64}$", image))
    ])
    error_message = "sandbox_prewarm_images 中每项须为完整的 registry/repository[:tag]@sha256:<64 位小写十六进制 digest>。"
  }
}

variable "sandbox_prewarm_concurrency" {
  type        = number
  description = "每个节点同时预热的镜像数量上限（1～8），默认 2。"
  default     = 2

  validation {
    condition     = var.sandbox_prewarm_concurrency >= 1 && var.sandbox_prewarm_concurrency <= 8 && floor(var.sandbox_prewarm_concurrency) == var.sandbox_prewarm_concurrency
    error_message = "sandbox_prewarm_concurrency 须为 1～8 的整数。"
  }
}

variable "system_volume_type" {
  type        = string
  description = "节点系统盘云盘类型，默认 ESSD_PL0。"
  default     = "ESSD_PL0"

  validation {
    condition     = contains(["ESSD_PL0", "ESSD_FlexPL"], var.system_volume_type)
    error_message = "system_volume_type 仅支持 ESSD_PL0 或 ESSD_FlexPL。"
  }
}

variable "system_volume_size" {
  type        = number
  description = "节点系统盘容量（GiB），默认 80，范围 40～2048。"
  default     = 80

  validation {
    condition     = var.system_volume_size >= 40 && var.system_volume_size <= 2048 && floor(var.system_volume_size) == var.system_volume_size
    error_message = "system_volume_size 须为 40~2048 GiB 之间的整数。"
  }
}

variable "data_volume_type" {
  type        = string
  description = "每节点数据盘的云盘类型，须与节点规格和可用区兼容。"
  default     = "ESSD_FlexPL"
  nullable    = false

  validation {
    condition     = contains(["ESSD_FlexPL", "ESSD_PL0", "TSSD_TL0", "Ultra_Disk", "RSSD_PL0"], var.data_volume_type)
    error_message = "data_volume_type 须为 ESSD_FlexPL、ESSD_PL0、TSSD_TL0、Ultra_Disk 或 RSSD_PL0。"
  }
}

variable "data_volume_size" {
  type        = number
  description = "每节点数据盘容量（GiB），默认 300。"
  default     = 300
  nullable    = false

  validation {
    condition     = var.data_volume_size >= 20 && var.data_volume_size <= 32768 && floor(var.data_volume_size) == var.data_volume_size
    error_message = "data_volume_size 须为 20～32768 GiB 之间的整数。"
  }
}

variable "node_password" {
  type        = string
  description = "节点 root 登录明文密码（敏感必填参数，须通过环境变量 TF_VAR_node_password 注入，严禁写入 terraform.tfvars）。"
  sensitive   = true

  validation {
    condition = (
      length(var.node_password) >= 8 &&
      length(var.node_password) <= 30 &&
      !startswith(var.node_password, "/") &&
      !startswith(var.node_password, "$6$") &&
      !contains(["changeme", "password", "Password123", "Admin123!", "root1234"], var.node_password) &&
      (
        (can(regex("[a-z]", var.node_password)) ? 1 : 0) +
        (can(regex("[A-Z]", var.node_password)) ? 1 : 0) +
        (can(regex("[0-9]", var.node_password)) ? 1 : 0) +
        (can(regex("[^a-zA-Z0-9]", var.node_password)) ? 1 : 0)
      ) >= 3
    )
    error_message = "node_password 须为 8~30 位，不能以 / 或 $6$ 开头，不得使用弱口令占位符，且至少包含大小写字母、数字、特殊字符中的三类。"
  }
}

variable "use_existing_tos_bucket" {
  type        = bool
  description = "是否复用已有 TOS 桶（默认 false 创建新桶；两种模式共用 tos_bucket_name，复用桶不纳入销毁范围）。"
  default     = false
}

variable "tos_bucket_name" {
  type        = string
  description = "Substrate 快照 TOS 桶名称（必填，须以 substrate- 开头，长度 3~63，仅含小写字母、数字和连字符）。"

  validation {
    condition = (
      length(var.tos_bucket_name) >= 11 &&
      length(var.tos_bucket_name) <= 63 &&
      can(regex("^substrate-[a-z0-9]([a-z0-9-]*[a-z0-9])?$", var.tos_bucket_name))
    )
    error_message = "tos_bucket_name 须以 substrate- 开头，总长 11~63 字符，仅含小写字母、数字和连字符 (-)，且以字母或数字结尾。"
  }
}

variable "core_dns_version" {
  type        = string
  description = "CoreDNS 组件版本号，默认 1.12.4。"
  default     = "1.12.4"

  validation {
    condition     = length(trimspace(var.core_dns_version)) > 0
    error_message = "core_dns_version 不能为空。"
  }
}

variable "csi_ebs_version" {
  type        = string
  description = "CSI-EBS 云盘组件版本号，默认 v1.6.0。"
  default     = "v1.6.0"

  validation {
    condition     = length(trimspace(var.csi_ebs_version)) > 0
    error_message = "csi_ebs_version 不能为空。"
  }
}

variable "fsxset_controller_version" {
  type        = string
  description = "fsxset-controller 托管组件版本号，默认 v0.7.1。"
  default     = "v0.7.1"

  validation {
    condition     = length(trimspace(var.fsxset_controller_version)) > 0
    error_message = "fsxset_controller_version 不能为空。"
  }
}

variable "cluster_delete_protection_enabled" {
  type        = bool
  description = "是否开启 VKE 集群删除保护，默认 false（关闭，便于资源栈直接回滚或销毁；可按需设为 true）。"
  default     = false
}

variable "project_name" {
  type        = string
  description = "资源所属火山引擎项目名称，默认 default。"
  default     = "default"

  validation {
    condition     = length(trimspace(var.project_name)) > 0
    error_message = "project_name 不能为空。"
  }
}

variable "tags" {
  type = list(object({
    key   = string
    value = string
  }))
  description = "绑定到支持标签云资源的键值对列表，默认 []；VKE 集群会自动保留 app=substrate 标签供 AgentKit 检索目标集群。"
  default     = []

  validation {
    condition = (
      length(distinct([for t in var.tags : t.key])) == length(var.tags) &&
      alltrue([for t in var.tags : length(trimspace(t.key)) > 0]) &&
      alltrue([for t in var.tags : t.key != "app" || t.value == "substrate"])
    )
    error_message = "tags 中的 key 不能为空且不能重复，且保留键 app 仅允许设为 substrate（或省略由集群自动附加）。"
  }
}

variable "csi_allow_all_storage" {
  type        = bool
  description = "允许 CSI 读写全部 TOS 和 EFS。开启时所有 CSI 清单须为空。"
  nullable    = false
  default     = false
}

variable "csi_tos_buckets" {
  type = list(object({
    bucket_name = string
    read_only   = optional(bool, false)
  }))
  description = "CSI 挂载的 TOS 桶清单。read_only 默认 false（读写）。"
  nullable    = false
  default     = []
}

variable "csi_tos_bucket_names" {
  type        = list(string)
  description = "旧版 CSI 读写桶名清单，与 csi_tos_buckets 互斥。"
  nullable    = false
  default     = []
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
}

variable "cr_allow_all_repositories" {
  type        = bool
  description = "允许拉取全部 CR 仓库镜像。开启时仓库清单须为空。"
  nullable    = false
  default     = false
}

variable "cr_repositories" {
  type        = list(object({ registry = string, namespace = string, repository = string }))
  description = "本地域私有仓库清单，只填写实例名、命名空间和仓库名。"
  nullable    = false
  default     = []

  validation {
    condition     = alltrue([for r in var.cr_repositories : alltrue([for name in [r.registry, r.namespace, r.repository] : can(regex("^[A-Za-z0-9_-][A-Za-z0-9_.-]*$", name))]) && !can(regex("[.]", r.registry))])
    error_message = "CR 清单须填写准确名称，不接受域名、路径、tag 或通配符。"
  }
}
