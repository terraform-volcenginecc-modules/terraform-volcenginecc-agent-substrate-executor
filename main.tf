module "catalog" {
  source          = "./modules/catalog"
  region          = var.region
  instance_family = var.instance_family
  vcpu            = var.vcpu
}

locals {
  resolved_image_id           = var.image_id != "" ? var.image_id : module.catalog.selection.image_id
  resolved_availability_zones = length(var.availability_zones) > 0 ? var.availability_zones : module.catalog.selection.availability_zones
}

module "network" {
  source = "./modules/network"

  region                   = var.region
  name_prefix              = var.name_prefix
  create_vpc               = var.create_vpc
  vpc_cidr                 = var.vpc_cidr
  subnet_cidrs             = var.subnet_cidrs
  availability_zones       = local.resolved_availability_zones
  vpc_id                   = var.vpc_id
  control_plane_subnet_ids = var.control_plane_subnet_ids
  node_subnet_ids          = var.node_subnet_ids
  pod_subnet_ids           = var.pod_subnet_ids
  service_cidr             = var.service_cidr
  node_count               = var.node_count
  project_name             = var.project_name
  tags                     = var.tags
}

module "tos" {
  source = "./modules/tos"

  region                  = var.region
  use_existing_tos_bucket = var.use_existing_tos_bucket
  tos_bucket_name         = var.tos_bucket_name
  project_name            = var.project_name
  tags                    = var.tags
}

module "vke" {
  source = "./modules/vke"

  region                            = var.region
  name_prefix                       = var.name_prefix
  create_vpc                        = var.create_vpc
  vpc_id                            = module.network.vpc_id
  control_plane_subnet_ids          = module.network.control_plane_subnet_ids
  node_subnet_ids                   = module.network.node_subnet_ids
  pod_subnet_ids                    = module.network.pod_subnet_ids
  existing_network_checks           = module.network.existing_checks
  tos_bucket_name                   = module.tos.tos_bucket_name
  existing_bucket_region_ok         = module.tos.existing_bucket_region_ok
  service_cidr                      = var.service_cidr
  kubernetes_version                = var.kubernetes_version
  node_availability_zones           = module.network.node_availability_zones
  zone_support                      = module.catalog.selection.zone_support
  instance_types                    = module.catalog.selection.instance_types
  node_count                        = var.node_count
  image_id                          = local.resolved_image_id
  sandbox_prewarm_images            = var.sandbox_prewarm_images
  sandbox_prewarm_concurrency       = var.sandbox_prewarm_concurrency
  system_volume_type                = var.system_volume_type
  system_volume_size                = var.system_volume_size
  data_volume_type                  = var.data_volume_type
  data_volume_size                  = var.data_volume_size
  node_password                     = var.node_password
  core_dns_version                  = var.core_dns_version
  csi_ebs_version                   = var.csi_ebs_version
  fsxset_controller_version         = var.fsxset_controller_version
  cluster_delete_protection_enabled = var.cluster_delete_protection_enabled
  project_name                      = var.project_name
  tags                              = var.tags
}

module "iam" {
  source = "./modules/iam"

  cluster_id                = module.vke.cluster_id
  region                    = var.region
  csi_allow_all_storage     = var.csi_allow_all_storage
  csi_tos_buckets           = var.csi_tos_buckets
  csi_tos_bucket_names      = var.csi_tos_bucket_names
  csi_efs_access_points     = var.csi_efs_access_points
  cr_allow_all_repositories = var.cr_allow_all_repositories
  cr_repositories           = var.cr_repositories
  name_prefix               = var.name_prefix
  tos_bucket_name           = module.tos.tos_bucket_name
  irsa_issuer               = module.vke.irsa_issuer
  oidc_provider_trn         = module.vke.oidc_provider_trn
  tags                      = var.tags
}
