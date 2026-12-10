variable "region" {
  type        = string
  description = "部署目标地域。"
}

variable "name_prefix" {
  type        = string
  description = "新建 VPC 与子网的命名前缀。"
}

variable "create_vpc" {
  type        = bool
  description = "是否新建 1 个 VPC 与 2 个跨可用区子网（false 时复用已有网络）。"
}

variable "vpc_cidr" {
  type        = string
  description = "新建模式下的 VPC IPv4 CIDR 网段。"
}

variable "subnet_cidrs" {
  type        = list(string)
  description = "新建模式下的 2 个跨可用区子网 IPv4 CIDR 网段。"
}

variable "availability_zones" {
  type        = list(string)
  description = "新建模式下用于创建 2 个子网的跨可用区 ID 列表。"
}

variable "vpc_id" {
  type        = string
  description = "复用模式下的已有 VPC ID。"
}

variable "control_plane_subnet_ids" {
  type        = list(string)
  description = "复用模式下的 VKE 控制面子网 ID 列表。"
}

variable "node_subnet_ids" {
  type        = list(string)
  description = "复用模式下的节点池子网 ID 列表。"
}

variable "pod_subnet_ids" {
  type        = list(string)
  description = "复用模式下的 VPC-CNI Pod 子网 ID 列表。"
}

variable "service_cidr" {
  type        = string
  description = "Kubernetes Service IPv4 网段，用于隔离校验。"
}

variable "node_count" {
  type        = number
  description = "节点池节点数，用于校验子网可用 IPv4 容量。"
}

variable "project_name" {
  type        = string
  description = "新建 VPC 所属火山引擎项目名称。"
}

variable "tags" {
  type = list(object({
    key   = string
    value = string
  }))
  description = "绑定到新建 VPC 与子网的自定义标签列表。"
}