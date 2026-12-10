# 默认案例参数文件（全新建模式），Terraform / InfraManager 执行时会自动加载。
# node_password 为敏感必填参数。请通过平台敏感参数栏或环境变量 TF_VAR_node_password 传入。

# --- 基础与新建网络参数（create_vpc = true） ---
region             = "cn-beijing"
name_prefix        = "agentkit-demo2"
create_vpc         = true
vpc_cidr           = "10.0.0.0/16"
subnet_cidrs       = ["10.0.0.0/20", "10.0.16.0/20"]
availability_zones = []
service_cidr       = "172.28.96.0/22"

# --- VKE 集群、节点池与基础组件参数 ---
kubernetes_version                = "1.36"
instance_family                   = "g4i" # 可选 g3i
vcpu                              = 32
node_count                        = 2
image_id                          = ""
sandbox_prewarm_images            = []
sandbox_prewarm_concurrency       = 2
system_volume_type                = "ESSD_PL0"
system_volume_size                = 80
data_volume_type                  = "ESSD_FlexPL"
data_volume_size                  = 300
core_dns_version                  = "1.12.4"
csi_ebs_version                   = "v1.6.0"
fsxset_controller_version         = "v0.7.1"
cluster_delete_protection_enabled = false

# --- Substrate TOS 桶与项目标签 ---
use_existing_tos_bucket = false
tos_bucket_name         = "substrate-snapshots"
project_name            = "default"
tags = [
  {
    key   = "env"
    value = "demo"
  }
]

# --- 以下 4 项仅在 create_vpc = false（复用已有网络）时填写；create_vpc = true 新建网络时必须留空 ---
vpc_id                   = ""
control_plane_subnet_ids = []
node_subnet_ids          = []
pod_subnet_ids           = []

# Actor 存储及 CR 授权。开启全量授权时，对应清单须为空。
csi_allow_all_storage     = false
csi_tos_buckets           = [] # 示例：[{"bucket_name":"actor-input","read_only":true},{"bucket_name":"actor-output"}]
csi_tos_bucket_names      = [] # 旧版读写桶名清单，与 csi_tos_buckets 互斥
csi_efs_access_points     = [] # 示例：[{"file_system_trn":"trn:efs:cn-beijing:<account-id>:filesystem/efs-example","access_point_id":"ap-example","read_only":true}]
cr_allow_all_repositories = false
cr_repositories           = [] # 示例：[{ registry = "agentkit", namespace = "runtime", repository = "worker" }]
