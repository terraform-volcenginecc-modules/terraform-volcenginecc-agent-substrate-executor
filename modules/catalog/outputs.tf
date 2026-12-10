locals {
  region_defaults = try(local.family_regions[var.instance_family][var.region], null)
  sizes           = try(local.instance_profiles[local.region_defaults.profile], {})
  instance_types  = try(local.sizes[tostring(var.vcpu)], [])
}

output "selection" {
  description = "按地域、规格族和 vCPU 选出的节点规格、默认镜像和可用区。"
  value = {
    instance_types     = local.instance_types
    image_id           = try(local.region_defaults.image_id, "")
    availability_zones = try(local.region_defaults.availability_zones, [])
    zone_support       = try(local.family_zone_support[var.instance_family][var.region], [])
  }

  precondition {
    condition     = length(local.instance_types) > 0
    error_message = "地域 ${var.region} 无 ${var.vcpu} vCPU 的 ${var.instance_family} 映射。可选 vCPU：${length(local.sizes) > 0 ? join(", ", keys(local.sizes)) : "无"}。"
  }
}
