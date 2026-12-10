output "tos_bucket_name" {
  description = "最终生效的 Substrate 快照 TOS 桶名称。"
  value       = var.use_existing_tos_bucket ? data.volcenginecc_tos_bucket.existing[0].name : volcenginecc_tos_bucket.this[0].name
}

output "tos_s3_internal_endpoint" {
  description = "目标地域的 TOS S3 兼容内网访问地址（含 https://）。"
  value       = "https://${local.s3_host}"
}

output "existing_bucket_region_ok" {
  description = "复用模式下已有 TOS 桶是否位于目标地域。"
  value       = var.use_existing_tos_bucket ? try(data.volcenginecc_tos_bucket.existing[0].location == var.region, false) : true
}