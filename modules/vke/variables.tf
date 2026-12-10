variable "region" {
  type        = string
  description = "部署目标地域。"
}

variable "name_prefix" {
  type        = string
  description = "VKE 集群与节点池命名前缀。"
}

variable "create_vpc" {
  type        = bool
  description = "是否为新建 VPC 与子网模式。"
}

variable "vpc_id" {
  type        = string
  description = "最终生效的 VPC ID。"
}

variable "control_plane_subnet_ids" {
  type        = list(string)
  description = "VKE 控制面跨可用区子网 ID 列表（至少 2 个）。"
}

variable "node_subnet_ids" {
  type        = list(string)
  description = "节点池使用的子网 ID 列表。"
}

variable "pod_subnet_ids" {
  type        = list(string)
  description = "VPC-CNI Pod 使用的子网 ID 列表。"
}

variable "existing_network_checks" {
  type = object({
    inputs_present                 = bool
    vpc_available                  = bool
    service_cidr_isolated          = bool
    subnets_same_vpc_and_available = bool
    control_plane_zone_count       = number
    control_plane_min_ips_ok       = bool
    workload_min_ips               = number
  })
  description = "复用已有网络模式下的前置只读校验结果。"
}

variable "tos_bucket_name" {
  type        = string
  description = "已创建或校验通过的 Substrate TOS 桶名称，用于建立存储前置依赖。"
}

variable "existing_bucket_region_ok" {
  type        = bool
  description = "复用已有 TOS 桶时桶所在地域是否与 region 一致。"
}

variable "service_cidr" {
  type        = string
  description = "Kubernetes Service IPv4 网段。"
}

variable "kubernetes_version" {
  type        = string
  description = "VKE 集群 Kubernetes 版本（要求 >= 1.36）。"
}

variable "instance_types" {
  type        = list(string)
  description = "节点池候选 ECS 规格列表（>= 8 vCPU，按优先级排序）。"
}

variable "node_count" {
  type        = number
  description = "节点池固定节点数量（>= 2）。"
}

variable "image_id" {
  type        = string
  description = "节点操作系统公共镜像 ID（x86_64 Ubuntu 24.04）。"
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
    error_message = "每个预热镜像须为完整的 registry/repository[:tag]@sha256:<64 位小写十六进制 digest>。"
  }
}

variable "sandbox_prewarm_concurrency" {
  type        = number
  description = "每个节点同时预热的镜像数量上限（1～8），默认 2。"
  default     = 2

  validation {
    condition     = var.sandbox_prewarm_concurrency >= 1 && var.sandbox_prewarm_concurrency <= 8 && floor(var.sandbox_prewarm_concurrency) == var.sandbox_prewarm_concurrency
    error_message = "预热并发数须为 1～8 的整数。"
  }
}

variable "system_volume_type" {
  type        = string
  description = "节点系统盘类型（ESSD_PL0 / ESSD_FlexPL）。"
}

variable "system_volume_size" {
  type        = number
  description = "节点系统盘容量（GiB，40～2048）。"
}

variable "data_volume_type" {
  type        = string
  description = "节点数据盘云盘类型。"
}

variable "data_volume_size" {
  type        = number
  description = "节点数据盘容量（GiB）。"
}

variable "node_password" {
  type        = string
  description = "节点 root 登录明文密码（敏感参数）。"
  sensitive   = true
}

variable "core_dns_version" {
  type        = string
  description = "CoreDNS 组件版本号。"
}

variable "csi_ebs_version" {
  type        = string
  description = "CSI-EBS 存储组件版本号。"
}

variable "fsxset_controller_version" {
  type        = string
  description = "fsxset-controller 组件版本号。"
}

variable "cluster_delete_protection_enabled" {
  type        = bool
  description = "是否开启 VKE 集群删除保护。"
}

variable "project_name" {
  type        = string
  description = "资源所属火山引擎项目名称。"
}

variable "tags" {
  type = list(object({
    key   = string
    value = string
  }))
  description = "绑定到 VKE 集群、节点池与 ECS 实例的自定义标签列表。"
}

variable "zone_support" {
  type = list(object({ zones = list(string), types = list(string) }))
}

variable "node_availability_zones" {
  type = list(string)
}
