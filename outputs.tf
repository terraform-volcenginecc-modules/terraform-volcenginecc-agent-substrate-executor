output "cluster_name" {
  description = "新建 VKE 集群名称。"
  value       = module.vke.cluster_name
}

output "cluster_id" {
  description = "新建 VKE 集群 ID。"
  value       = module.vke.cluster_id
}

output "substrate_role_name" {
  description = "Substrate 对象存储角色名称。"
  value       = module.iam.substrate_role_name
}

output "substrate_role_trn" {
  description = "Substrate 对象存储角色TRN。"
  value       = module.iam.substrate_role_trn
}

output "cr_role_name" {
  description = "CR 私有镜像角色名称。"
  value       = module.iam.cr_role_name
}

output "cr_role_trn" {
  description = "CR 私有镜像角色TRN。"
  value       = module.iam.cr_role_trn
}

output "csi_role_name" {
  description = "CSI 存储角色名称。"
  value       = module.iam.csi_role_name
}

output "csi_role_trn" {
  description = "CSI 存储角色TRN。"
  value       = module.iam.csi_role_trn
}

output "identity_role_name" {
  description = "Agent Identity角色名称。"
  value       = module.iam.identity_role_name
}

output "identity_role_trn" {
  description = "Agent Identity角色TRN。"
  value       = module.iam.identity_role_trn
}

output "tos_bucket_name" {
  description = "已创建或校验通过的 Substrate 快照 TOS 桶名称。"
  value       = module.tos.tos_bucket_name
}

output "tos_s3_internal_endpoint" {
  description = "桶所在地域的 TOS S3 兼容内网访问地址（含 https://）。"
  value       = module.tos.tos_s3_internal_endpoint
}

output "cluster_console_url" {
  description = "VKE 集群控制台详情页链接。"
  value       = "https://console.volcengine.com/vke/region:vke+${var.region}/cluster/${module.vke.cluster_id}"
}
