# 网络模块：支持新建（1 个 VPC + 2 个跨可用区子网）或只读复用已有 VPC 与子网。

locals {
  optional_tags           = length(var.tags) > 0 ? var.tags : null
  existing_all_subnet_ids = var.create_vpc ? toset([]) : toset(concat(var.control_plane_subnet_ids, var.node_subnet_ids, var.pod_subnet_ids))
  existing_workload_ids   = var.create_vpc ? toset([]) : toset(concat(var.node_subnet_ids, var.pod_subnet_ids))

  # 将 CIDR 转换为整数区间，用于校验网段归属、互不重叠及 Service CIDR 隔离
  svc_octets = [for o in split(".", cidrhost(var.service_cidr, 0)) : tonumber(o)]
  svc_prefix = tonumber(split("/", var.service_cidr)[1])
  svc_start  = local.svc_octets[0] * 16777216 + local.svc_octets[1] * 65536 + local.svc_octets[2] * 256 + local.svc_octets[3]
  svc_end    = local.svc_start + pow(2, 32 - local.svc_prefix) - 1

  new_vpc_octets = [for o in split(".", cidrhost(var.vpc_cidr, 0)) : tonumber(o)]
  new_vpc_prefix = tonumber(split("/", var.vpc_cidr)[1])
  new_vpc_start  = local.new_vpc_octets[0] * 16777216 + local.new_vpc_octets[1] * 65536 + local.new_vpc_octets[2] * 256 + local.new_vpc_octets[3]
  new_vpc_end    = local.new_vpc_start + pow(2, 32 - local.new_vpc_prefix) - 1

  new_sub_ranges = [
    for c in var.subnet_cidrs : {
      prefix = tonumber(split("/", c)[1])
      size   = pow(2, 32 - tonumber(split("/", c)[1]))
      start = (
        tonumber(split(".", cidrhost(c, 0))[0]) * 16777216 +
        tonumber(split(".", cidrhost(c, 0))[1]) * 65536 +
        tonumber(split(".", cidrhost(c, 0))[2]) * 256 +
        tonumber(split(".", cidrhost(c, 0))[3])
      )
      end = (
        tonumber(split(".", cidrhost(c, 0))[0]) * 16777216 +
        tonumber(split(".", cidrhost(c, 0))[1]) * 65536 +
        tonumber(split(".", cidrhost(c, 0))[2]) * 256 +
        tonumber(split(".", cidrhost(c, 0))[3]) +
        pow(2, 32 - tonumber(split("/", c)[1])) - 1
      )
    }
  ]

  new_subnets_inside_vpc = alltrue([
    for r in local.new_sub_ranges :
    r.prefix >= local.new_vpc_prefix && r.start >= local.new_vpc_start && r.end <= local.new_vpc_end
  ])
  new_subnets_non_overlapping = length(local.new_sub_ranges) == 2 && (
    local.new_sub_ranges[0].end < local.new_sub_ranges[1].start ||
    local.new_sub_ranges[1].end < local.new_sub_ranges[0].start
  )
  new_service_cidr_isolated = local.svc_end < local.new_vpc_start || local.svc_start > local.new_vpc_end
  # 每个子网扣减云平台保留的 4 个地址后，均需满足 >= node_count * 32 + 16
  new_subnets_ip_capacity_ok = alltrue([
    for r in local.new_sub_ranges : (r.size - 4) >= var.node_count * 32 + 16
  ])

  existing_inputs_present = (
    var.vpc_id != "" &&
    length(var.control_plane_subnet_ids) >= 2 &&
    length(var.node_subnet_ids) >= 1 &&
    length(var.pod_subnet_ids) >= 1
  )
  existing_vpc_cidr_raw = length(data.volcenginecc_vpc_vpc.existing) == 1 ? data.volcenginecc_vpc_vpc.existing[0].cidr_block : "0.0.0.0/32"
  existing_vpc_octets   = [for o in split(".", cidrhost(local.existing_vpc_cidr_raw, 0)) : tonumber(o)]
  existing_vpc_prefix   = tonumber(split("/", local.existing_vpc_cidr_raw)[1])
  existing_vpc_start    = local.existing_vpc_octets[0] * 16777216 + local.existing_vpc_octets[1] * 65536 + local.existing_vpc_octets[2] * 256 + local.existing_vpc_octets[3]
  existing_vpc_end      = local.existing_vpc_start + pow(2, 32 - local.existing_vpc_prefix) - 1
}

data "volcenginecc_vpc_vpc" "existing" {
  count = !var.create_vpc && var.vpc_id != "" ? 1 : 0
  id    = var.vpc_id
}

data "volcenginecc_vpc_subnet" "existing" {
  for_each = local.existing_all_subnet_ids
  id       = each.value
}

resource "volcenginecc_vpc_vpc" "this" {
  count = var.create_vpc ? 1 : 0

  vpc_name     = "${var.name_prefix}-vpc"
  cidr_block   = var.vpc_cidr
  project_name = var.project_name
  tags         = local.optional_tags

  lifecycle {
    precondition {
      condition     = var.vpc_id == "" && length(var.control_plane_subnet_ids) == 0 && length(var.node_subnet_ids) == 0 && length(var.pod_subnet_ids) == 0
      error_message = "create_vpc = true 时，vpc_id、control_plane_subnet_ids、node_subnet_ids 与 pod_subnet_ids 必须留空。"
    }
    precondition {
      condition     = length(var.availability_zones) == 2 && length(distinct(var.availability_zones)) == 2
      error_message = "create_vpc = true 时必须提供 2 个不同的可用区（可在 availability_zones 显式指定，当前地域 ${var.region} 可能缺少默认双可用区映射）。"
    }
    precondition {
      condition     = local.new_subnets_inside_vpc && local.new_subnets_non_overlapping
      error_message = "subnet_cidrs 必须均位于 vpc_cidr (${var.vpc_cidr}) 内部且两个子网网段互不重叠。"
    }
    precondition {
      condition     = local.new_service_cidr_isolated
      error_message = "service_cidr (${var.service_cidr}) 不能与新建 VPC 网段 (${var.vpc_cidr}) 重叠。"
    }
    precondition {
      condition     = local.new_subnets_ip_capacity_ok
      error_message = "新建模式下每个子网可用 IP 均须不少于 node_count * 32 + 16 (${var.node_count * 32 + 16}) 个。"
    }
  }
}

resource "volcenginecc_vpc_subnet" "this" {
  count = var.create_vpc ? 2 : 0

  vpc_id      = volcenginecc_vpc_vpc.this[0].vpc_id
  zone_id     = try(var.availability_zones[count.index], "")
  subnet_name = "${var.name_prefix}-subnet-${try(var.availability_zones[count.index], count.index)}"
  cidr_block  = var.subnet_cidrs[count.index]
  tags        = local.optional_tags

  # 区域目录仅在首次新建时选择子网位置；升级模板时保留现有子网。
  lifecycle {
    ignore_changes = [zone_id, subnet_name]
  }
}
