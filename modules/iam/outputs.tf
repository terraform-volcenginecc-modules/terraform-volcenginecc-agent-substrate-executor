output "substrate_role_name" {
  description = "Substrate 对象存储角色名称。"
  value       = volcenginecc_iam_role.workload["substrate"].role_name
}

output "substrate_role_trn" {
  description = "Substrate 对象存储角色TRN。"
  value       = volcenginecc_iam_role.workload["substrate"].trn
}

output "cr_role_name" {
  description = "CR 私有镜像角色名称。"
  value       = volcenginecc_iam_role.workload["cr"].role_name
}

output "cr_role_trn" {
  description = "CR 私有镜像角色TRN。"
  value       = volcenginecc_iam_role.workload["cr"].trn
}

output "csi_role_name" {
  description = "CSI 存储角色名称。"
  value       = volcenginecc_iam_role.workload["csi"].role_name
}

output "csi_role_trn" {
  description = "CSI 存储角色TRN。"
  value       = volcenginecc_iam_role.workload["csi"].trn
}

output "identity_role_name" {
  description = "Agent Identity角色名称。"
  value       = volcenginecc_iam_role.workload["identity"].role_name
}

output "identity_role_trn" {
  description = "Agent Identity角色TRN。"
  value       = volcenginecc_iam_role.workload["identity"].trn
}
