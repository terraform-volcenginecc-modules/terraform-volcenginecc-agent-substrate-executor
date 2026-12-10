output "vpc_id" {
  description = "最终生效的 VPC ID。"
  value       = var.create_vpc ? volcenginecc_vpc_vpc.this[0].vpc_id : var.vpc_id
}

output "control_plane_subnet_ids" {
  description = "最终生效的 VKE 控制面子网 ID 列表。"
  value       = var.create_vpc ? [for s in volcenginecc_vpc_subnet.this : s.subnet_id] : var.control_plane_subnet_ids
}

output "node_subnet_ids" {
  description = "最终生效的节点池子网 ID 列表。"
  value       = var.create_vpc ? [for s in volcenginecc_vpc_subnet.this : s.subnet_id] : var.node_subnet_ids
}

output "pod_subnet_ids" {
  description = "最终生效的 VPC-CNI Pod 子网 ID 列表。"
  value       = var.create_vpc ? [for s in volcenginecc_vpc_subnet.this : s.subnet_id] : var.pod_subnet_ids
}

output "existing_checks" {
  description = "复用已有网络模式下的前置只读校验汇总。"
  value = {
    inputs_present        = var.create_vpc ? true : local.existing_inputs_present
    vpc_available         = var.create_vpc ? true : try(data.volcenginecc_vpc_vpc.existing[0].status == "Available", false)
    service_cidr_isolated = var.create_vpc ? true : (length(data.volcenginecc_vpc_vpc.existing) == 1 ? (local.svc_end < local.existing_vpc_start || local.svc_start > local.existing_vpc_end) : true)
    subnets_same_vpc_and_available = var.create_vpc ? true : (
      length(data.volcenginecc_vpc_subnet.existing) == length(local.existing_all_subnet_ids) &&
      alltrue([
        for s in values(data.volcenginecc_vpc_subnet.existing) :
        s.vpc_id == var.vpc_id && s.status == "Available"
      ])
    )
    control_plane_zone_count = var.create_vpc ? 2 : length(distinct([for id in var.control_plane_subnet_ids : data.volcenginecc_vpc_subnet.existing[id].zone_id]))
    control_plane_min_ips_ok = var.create_vpc ? true : alltrue([for id in var.control_plane_subnet_ids : data.volcenginecc_vpc_subnet.existing[id].available_ip_address_count >= 16])
    workload_min_ips         = var.create_vpc || length(local.existing_workload_ids) == 0 ? 0 : min([for id in local.existing_workload_ids : data.volcenginecc_vpc_subnet.existing[id].available_ip_address_count]...)
  }
}

output "node_availability_zones" {
  description = "新建或已有节点子网的可用区。"
  value       = var.create_vpc ? [for subnet in volcenginecc_vpc_subnet.this : subnet.zone_id] : distinct([for id in var.node_subnet_ids : data.volcenginecc_vpc_subnet.existing[id].zone_id])
}
