output "cluster_id" {
  description = "新建 VKE 托管集群 ID。"
  value       = volcenginecc_vke_cluster.this.cluster_id
}

output "cluster_name" {
  description = "新建 VKE 托管集群名称。"
  value       = volcenginecc_vke_cluster.this.name
}

output "kubernetes_version" {
  description = "VKE 集群实际运行的 Kubernetes 版本号。"
  value       = volcenginecc_vke_cluster.this.kubernetes_version
}

output "irsa_issuer" {
  description = "集群开启 IRSA 后生成的 OIDC Issuer URL。"
  value       = volcenginecc_vke_cluster.this.irsa_config.issuer
}

output "oidc_provider_trn" {
  description = "集群开启 IRSA 后生成的 OIDC Identity Provider TRN。"
  value       = volcenginecc_vke_cluster.this.irsa_config.oidc_trn
}

output "node_pool_id" {
  description = "工作节点池 ID。"
  value       = volcenginecc_vke_node_pool.workers.node_pool_id
}

output "core_dns_addon_id" {
  description = "core-dns 组件资源 ID。"
  value       = volcenginecc_vke_addon.core_dns.id
}

output "csi_ebs_addon_id" {
  description = "csi-ebs 组件资源 ID。"
  value       = volcenginecc_vke_addon.csi_ebs.id
}

output "fsxset_controller_addon_id" {
  description = "fsxset-controller 组件资源 ID。"
  value       = volcenginecc_vke_addon.fsxset_controller.id
}