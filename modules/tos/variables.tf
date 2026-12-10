variable "region" {
  type        = string
  description = "部署目标地域，用于核对已有桶地域并拼接 S3 内网地址。"
}

variable "use_existing_tos_bucket" {
  type        = bool
  description = "是否复用已有 TOS 桶（false 时创建新桶）。"
}

variable "tos_bucket_name" {
  type        = string
  description = "Substrate 快照 TOS 桶名称（须以 substrate- 开头）。"
}

variable "project_name" {
  type        = string
  description = "新建 TOS 桶所属火山引擎项目名称。"
}

variable "tags" {
  type = list(object({
    key   = string
    value = string
  }))
  description = "绑定到新建 TOS 桶的自定义标签列表。"
}