# TOS 模块：支持创建或只读复用单个私有标准扁平（FNS）Substrate 快照桶，并输出 S3 内网访问地址。

locals {
  optional_tags = length(var.tags) > 0 ? var.tags : null
  raw_intranet  = trimspace(var.use_existing_tos_bucket ? data.volcenginecc_tos_bucket.existing[0].intranet_endpoint : volcenginecc_tos_bucket.this[0].intranet_endpoint)
  clean_host    = replace(replace(local.raw_intranet, "https://", ""), "http://", "")
  # 统一转换为区域级 S3 兼容内网服务地址（https://tos-s3-<region>.ivolces.com）
  s3_host = local.clean_host == "" ? "tos-s3-${var.region}.ivolces.com" : startswith(local.clean_host, "tos-s3-") ? local.clean_host : startswith(local.clean_host, "tos-") ? "tos-s3-${substr(local.clean_host, 4, -1)}" : local.clean_host
}

resource "volcenginecc_tos_bucket" "this" {
  count = var.use_existing_tos_bucket ? 0 : 1

  name          = var.tos_bucket_name
  storage_class = "STANDARD"
  az_redundancy = "single-az"
  bucket_type   = "fns"
  project_name  = var.project_name
  tags          = local.optional_tags
}

data "volcenginecc_tos_bucket" "existing" {
  count = var.use_existing_tos_bucket ? 1 : 0
  id    = var.tos_bucket_name
}