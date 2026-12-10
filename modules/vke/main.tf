# VKE 底座：创建 VKE >= 1.36 集群（含 IRSA 与 app=substrate 标签）、固定节点池与预装基础组件。

locals {
  certificate_feature_gates = {
    cluster_trust_bundle            = true
    cluster_trust_bundle_projection = true
    pod_certificate_request         = true
  }
  supported_node_types = toset(flatten([for group in var.zone_support : group.types if length(setintersection(group.zones, var.node_availability_zones)) > 0]))
  optional_tags        = length(var.tags) > 0 ? var.tags : null
  # AgentKit 通过集群标签 app=substrate 检索目标 VKE 集群
  cluster_tags = concat([{ key = "app", value = "substrate" }], [for t in var.tags : t if t.key != "app"])
  # atelet 的预热接口只接受 repository@digest；去掉可选 tag，仍固定同一 digest。
  sandbox_prewarm_images = distinct([
    for image in var.sandbox_prewarm_images :
    replace(image, "/:[^/:@]+@/", "@")
  ])
  # 初始化脚本内联，兼容 InfraManager 的配置限制。
  node_initialize_script = base64encode(<<-NODE_INITIALIZE
#!/bin/sh
set -eu
data=/mnt/vke-data
mountpoint -q "$data" || { echo "Missing VKE data disk at $data" >&2; exit 1; }
for name in ate objectstore-plugin; do
  source_dir="$data/$name"
  target="/var/lib/$name"
  mkdir -p "$source_dir" "$target"
  if mountpoint -q "$target"; then
    [ "$(stat -c '%d:%i' "$source_dir")" = "$(stat -c '%d:%i' "$target")" ] || exit 1
  else
    [ -z "$(ls -A "$target")" ] || { echo "Occupied mount target: $target" >&2; exit 1; }
    mount --bind "$source_dir" "$target"
  fi
  entry="$source_dir $target none bind,x-systemd.requires-mounts-for=$data 0 0"
  grep -Fqx "$entry" /etc/fstab || printf '%s\n' "$entry" >> /etc/fstab
done
%{if length(local.sandbox_prewarm_images) > 0~}

# Install a node-local task; do not wait for the downstream Substrate installation.
install -d -m 0755 /usr/local/sbin
cat > /usr/local/sbin/agentkit-image-prewarm <<'PREWARM_SCRIPT'
#!/bin/bash
set -euo pipefail
socket=/run/atelet/atelet.sock
marker=/run/agentkit-image-prewarm.done
marker_dir=/run/agentkit-image-prewarm
concurrency=${var.sandbox_prewarm_concurrency}
command -v flock >/dev/null
exec 9>/run/agentkit-image-prewarm.lock
flock -n 9 || exit 0
mkdir -p "$marker_dir"
jobs=(
%{for image in local.sandbox_prewarm_images~}
'${image} ${sha256(image)} ${base64encode(jsonencode({ image = image }))}'
%{endfor~}
)
pending=()
for job in "$${jobs[@]}"; do
  read -r image key payload <<<"$job"
  [[ -f "$marker_dir/$key.done" ]] || pending+=("$job")
done
if (( $${#pending[@]} == 0 )); then
  touch "$marker"
  exit 0
fi
rm -f "$marker"
if [[ ! -S "$socket" ]]; then
  echo "Waiting for atelet socket $socket"
  exit 0
fi
command -v base64 >/dev/null
command -v curl >/dev/null
prewarm_one() {
  local image key payload status
  read -r image key payload <<<"$1"
  echo "Prewarming image: $image"
  if ! status=$(printf '%s' "$payload" | base64 --decode | \
    curl --silent --show-error --unix-socket "$socket" \
    --connect-timeout 5 --max-time 1800 \
    --output /dev/null --write-out '%%{http_code}' \
    --header 'Content-Type: application/json' \
    --data-binary @- http://localhost/v1/images/preheat); then
    echo "Prewarm request failed: $image; retry in 60 seconds" >&2
    return 1
  fi
  if [[ "$status" != "204" ]]; then
    echo "Prewarm failed: $image; HTTP $status; retry in 60 seconds" >&2
    return 1
  fi
  printf '%s\n' "$image" > "$marker_dir/$key.done"
  echo "Substrate image prewarm completed (HTTP 204): $image"
}
failed=0
pids=()
wait_batch() {
  local pid
  for pid in "$${pids[@]}"; do
    if ! wait "$pid"; then failed=1; fi
  done
  pids=()
}
for job in "$${pending[@]}"; do
  prewarm_one "$job" &
  pids+=("$!")
  if (( $${#pids[@]} >= concurrency )); then wait_batch; fi
done
wait_batch
if (( failed != 0 )); then exit 1; fi
touch "$marker"
echo "Substrate image prewarm completed for all configured images"
PREWARM_SCRIPT
chmod 0755 /usr/local/sbin/agentkit-image-prewarm
cat > /etc/systemd/system/agentkit-image-prewarm.service <<'PREWARM_SERVICE'
[Unit]
Description=Prewarm AgentKit sandbox images in the local atelet image cache
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=root
UMask=0077
ExecStart=/usr/local/sbin/agentkit-image-prewarm
TimeoutStartSec=${31 * ceil(length(local.sandbox_prewarm_images) / var.sandbox_prewarm_concurrency)}min
PREWARM_SERVICE
cat > /etc/systemd/system/agentkit-image-prewarm.timer <<'PREWARM_TIMER'
[Unit]
Description=Wait for atelet and retry public AgentKit sandbox images

[Timer]
OnBootSec=60s
OnUnitInactiveSec=60s
AccuracySec=1s

[Install]
WantedBy=timers.target
PREWARM_TIMER
rm -f /run/agentkit-image-prewarm.done
systemctl daemon-reload
systemctl enable --now agentkit-image-prewarm.timer
%{endif~}
NODE_INITIALIZE
  )
}

data "volcenginecc_ecs_image" "selected" {
  count = var.image_id != "" ? 1 : 0
  id    = var.image_id
}

resource "volcenginecc_vke_cluster" "this" {
  name                      = var.name_prefix
  project_name              = var.project_name
  description               = "VKE ${var.kubernetes_version} foundation cluster for AgentKit Substrate and AX"
  kubernetes_version_create = var.kubernetes_version
  delete_protection_enabled = var.cluster_delete_protection_enabled

  cluster_config = {
    subnet_ids                             = var.control_plane_subnet_ids
    api_server_public_access_enabled       = false
    resource_public_access_default_enabled = true
  }

  pods_config = {
    pod_network_mode = "VpcCniShared"
    vpc_cni_config = {
      subnet_ids = var.pod_subnet_ids
    }
  }

  services_config = {
    service_cidrsv_4 = [var.service_cidr]
  }

  kubernetes_config = {
    control_plane_config = {
      kube_api_server_config = {
        feature_gates = local.certificate_feature_gates
      }
    }
  }

  irsa_config = {
    enabled = true
  }

  tags = local.cluster_tags

  lifecycle {
    precondition {
      condition     = length(setsubtract(var.instance_types, local.supported_node_types)) == 0
      error_message = "节点子网可用区未覆盖选定的 节点规格，请检查节点子网或新建网络可用区。所选两区中至少一个区支持各候选规格即可。"
    }
    precondition {
      condition     = var.create_vpc || var.existing_network_checks.inputs_present
      error_message = "create_vpc = false 时，vpc_id、control_plane_subnet_ids（至少 2 个）、node_subnet_ids 与 pod_subnet_ids 均为必填。"
    }
    precondition {
      condition     = var.create_vpc || var.existing_network_checks.vpc_available
      error_message = "目标 VPC (${var.vpc_id}) 必须处于 Available 状态。"
    }
    precondition {
      condition     = var.create_vpc || var.existing_network_checks.service_cidr_isolated
      error_message = "service_cidr (${var.service_cidr}) 不能与目标 VPC 网段重叠。"
    }
    precondition {
      condition     = var.create_vpc || var.existing_network_checks.subnets_same_vpc_and_available
      error_message = "control_plane_subnet_ids、node_subnet_ids 与 pod_subnet_ids 必须全部归属于同一目标 VPC (${var.vpc_id}) 且处于 Available 状态。"
    }
    precondition {
      condition     = var.create_vpc || var.existing_network_checks.control_plane_zone_count >= 2
      error_message = "control_plane_subnet_ids 必须覆盖至少 2 个不同可用区。"
    }
    precondition {
      condition     = var.create_vpc || var.existing_network_checks.control_plane_min_ips_ok
      error_message = "每个控制面子网至少需要预留 16 个空闲 IPv4 地址。"
    }
    precondition {
      condition     = var.create_vpc || var.existing_network_checks.workload_min_ips >= var.node_count * 32 + 16
      error_message = "节点与 Pod 子网中最少的空闲 IP (${var.existing_network_checks.workload_min_ips}) 不足，至少需要 node_count * 32 + 16 (${var.node_count * 32 + 16}) 个。"
    }
    precondition {
      condition = (
        var.image_id == "" ? false :
        contains(["amd64", "x86_64"], lower(data.volcenginecc_ecs_image.selected[0].architecture)) &&
        can(regex("ubuntu.*24\\.04|24\\.04", lower("${data.volcenginecc_ecs_image.selected[0].os_name} ${data.volcenginecc_ecs_image.selected[0].image_name}")))
      )
      error_message = "节点镜像 ${var.image_id} 必须为 x86_64 (amd64) 架构的 Ubuntu 24.04 镜像。"
    }
    precondition {
      condition     = trimspace(var.tos_bucket_name) != ""
      error_message = "tos_bucket_name 不能为空。"
    }
    precondition {
      condition     = var.existing_bucket_region_ok
      error_message = "复用已有 TOS 桶时，目标桶必须位于与集群相同的地域 (${var.region})。"
    }
  }
}

resource "volcenginecc_vke_node_pool" "workers" {
  cluster_id = volcenginecc_vke_cluster.this.cluster_id
  name       = "${var.name_prefix}-workers"

  auto_scaling = {
    enabled          = false
    min_replicas     = 0
    desired_replicas = var.node_count
    max_replicas     = var.node_count
    subnet_policy    = "ZoneBalance"
  }

  management = {
    enabled = true
  }

  kubernetes_config = {
    kubelet_config = {
      feature_gates = local.certificate_feature_gates
    }
  }

  node_config = {
    instance_charge_type  = "PostPaid"
    instance_type_ids     = var.instance_types
    image_id              = var.image_id
    subnet_ids            = var.node_subnet_ids
    project_name          = var.project_name
    public_access_enabled = false
    initialize_script     = local.node_initialize_script

    additional_container_storage_enabled = true
    data_volumes = [{
      type        = var.data_volume_type
      size        = var.data_volume_size
      mount_point = "/mnt/vke-data"
    }]
    system_volume = {
      type = var.system_volume_type
      size = var.system_volume_size
    }

    security = {
      # 显式沿用 VKE 为集群创建的默认安全组，避免二次 Plan 因默认安全组回读发生漂移
      security_group_ids = volcenginecc_vke_cluster.this.cluster_config.security_group_ids
      login = {
        password = base64encode(var.node_password)
      }
    }

    tags = local.optional_tags
  }

  tags = local.optional_tags

  lifecycle {
    precondition {
      condition     = length(local.node_initialize_script) <= 8192
      error_message = "节点初始化脚本经 Base64 编码后不能超过 VKE 的 8 KiB 限制，请减少预热镜像数量或缩短镜像引用。"
    }
    precondition {
      condition     = var.data_volume_type != "TSSD_TL0" || var.data_volume_size >= 40
      error_message = "TSSD_TL0 数据盘至少需要 40 GiB。"
    }
    precondition {
      condition     = var.data_volume_type != "RSSD_PL0" || (var.data_volume_size >= 256 && var.data_volume_size <= 16384)
      error_message = "RSSD_PL0 数据盘容量须在 256～16384 GiB 之间。"
    }
  }
}

resource "volcenginecc_vke_addon" "core_dns" {
  cluster_id       = volcenginecc_vke_cluster.this.cluster_id
  name             = "core-dns"
  version          = var.core_dns_version
  deploy_mode      = "Unmanaged"
  deploy_node_type = "Node"
  config           = "{}"
}

resource "volcenginecc_vke_addon" "csi_ebs" {
  cluster_id       = volcenginecc_vke_cluster.this.cluster_id
  name             = "csi-ebs"
  version          = var.csi_ebs_version
  deploy_mode      = "Unmanaged"
  deploy_node_type = "Node"
  config           = "{}"
}

resource "volcenginecc_vke_addon" "fsxset_controller" {
  cluster_id  = volcenginecc_vke_cluster.this.cluster_id
  name        = "fsxset-controller"
  version     = var.fsxset_controller_version
  deploy_mode = "Managed"
  config      = "{}"
}
