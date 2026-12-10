#!/usr/bin/env python3
"""Read-only post-deployment verification aligned with Step 8; --full adds certificate gate checks."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from cloud_api import APIError, VKE, iam, tos_request, vpc
from storage_scope import efs_targets, tos_bucket_modes
from g4_catalog import candidates, regional_sizes

ROOT = Path(__file__).resolve().parents[1]
CERT_GATES = ("ClusterTrustBundle", "ClusterTrustBundleProjection", "PodCertificateRequest")
POOL_LABEL = "cluster.vke.volcengine.com/machinepool-name"

SUBSTRATE_TRUST_SAS = {
    "system:serviceaccount:ate-system:atelet",
    "system:serviceaccount:ate-system:ate-api-server",
    "system:serviceaccount:ate-system:substrate-stack-storage",
}
SUBSTRATE_TOS_OBJECT_ACTIONS = {
    "tos:GetObject",
    "tos:PutObject",
    "tos:DeleteObject",
    "tos:AbortMultipartUpload",
    "tos:ListMultipartUploadParts",
}

CSI_TRUST_SAS = {
    "system:serviceaccount:kube-system:csi-fsx-controller",
    "system:serviceaccount:kube-system:fsx-agent",
}
IDENTITY_TRUST_SA = "system:serviceaccount:agent-identity-system:vke-credential-provider"
IDENTITY_ACTIONS = {
    "id:GetWorkloadAccessTokenForJWT",
    "id:GetResourceApiKey",
    "id:GetUserPool",
    "id:GetUserPoolClient",
    "id:GetUser",
}


ROLE_PREFIX = {"substrate": "SubstrateRole", "cr": "SubstrateCRRole", "csi": "SubstrateCSIRole", "identity": "SubstrateIdentityRole"}
TRUST_SUBJECTS = {
    "substrate": SUBSTRATE_TRUST_SAS,
    "cr": {"system:serviceaccount:ate-system:atelet"},
    "csi": CSI_TRUST_SAS,
    "identity": {IDENTITY_TRUST_SA},
}


def version_tuple(value):
    match = re.match(r"^v?(\d+)\.(\d+)", str(value or ""))
    if not match:
        raise RuntimeError(f"Missing or malformed version: {value}")
    return tuple(map(int, match.groups()))


def parse_doc(value):
    if isinstance(value, str):
        value = json.loads(value)
    if not isinstance(value, dict) or not isinstance(value.get("Statement"), list):
        raise RuntimeError("Missing IAM Statement list")
    return value["Statement"]


def as_set(value):
    if isinstance(value, str):
        return {value}
    if isinstance(value, list) and all(isinstance(v, str) for v in value):
        return set(value)
    raise RuntimeError("Malformed IAM statement field")


def is_ok(status_obj):
    status = status_obj or {}
    conditions = status.get("Conditions") or []
    return status.get("Phase") == "Running" and any(c.get("Type") == "Ok" for c in conditions)


def state_config(binary):
    result = subprocess.run([binary, f"-chdir={ROOT}", "show", "-json"], capture_output=True, text=True, timeout=60)
    if result.returncode:
        raise RuntimeError("Terraform show failed; ensure state exists or supply --cluster-id, --substrate-role-name, --csi-role-name, and --tos-bucket-name.")
    state = json.loads(result.stdout)
    outputs = (state.get("values") or {}).get("outputs") or {}
    if not outputs.get("cluster_id"):
        raise RuntimeError("No cluster_id in Terraform state. Supply explicit CLI flags.")
    cfg = {
        k: outputs[k]["value"]
        for k in (
            "cluster_id",
            "substrate_role_name",
            "substrate_role_trn",
            "csi_role_name",
            "csi_role_trn",
            "cr_role_name", "cr_role_trn", "identity_role_name", "identity_role_trn",
            "tos_bucket_name",
            "tos_s3_internal_endpoint",
        )
        if k in outputs
    }
    pools = {}
    pool_types = {}
    pool_data_volumes = {}
    policies = {}
    addons = {}
    service_cidr = None
    delete_protection_enabled = None
    has_managed_bucket = False

    def visit(mod):
        nonlocal service_cidr, delete_protection_enabled, has_managed_bucket
        for res in mod.get("resources", []):
            if res.get("mode") != "managed":
                continue
            vals = res.get("values") or {}
            rtype = res.get("type")
            if rtype == "volcenginecc_vke_node_pool":
                pool_id = vals["node_pool_id"]
                pools[pool_id] = vals["auto_scaling"]["desired_replicas"]
                pool_types[pool_id] = vals["node_config"]["instance_type_ids"]
                disks = vals["node_config"].get("data_volumes") or []
                if len(disks) == 1:
                    pool_data_volumes[pool_id] = disks[0]
            elif rtype == "volcenginecc_iam_policy" and res.get("index") in ROLE_PREFIX:
                policies[res["index"]] = parse_doc(vals["policy_document"])
            elif rtype == "volcenginecc_vke_addon":
                addons[vals["name"]] = vals["version"]
            elif rtype == "volcenginecc_vke_cluster":
                cidrs = (vals.get("services_config") or {}).get("service_cidrsv_4") or []
                if cidrs:
                    service_cidr = cidrs[0]
                if "delete_protection_enabled" in vals:
                    delete_protection_enabled = vals.get("delete_protection_enabled")
            elif rtype == "volcenginecc_tos_bucket":
                has_managed_bucket = True
        for child in mod.get("child_modules", []):
            visit(child)

    visit((state.get("values") or {}).get("root_module") or {})
    if not pools:
        raise RuntimeError("No Terraform-managed VKE node pool found in state.")
    cfg["pools"] = pools
    cfg["pool_types"] = pool_types
    cfg["pool_data_volumes"] = pool_data_volumes
    cfg["state_policies"] = policies
    cfg["addons"] = addons
    cfg["service_cidr"] = service_cidr
    cfg["delete_protection_enabled"] = delete_protection_enabled
    cfg["use_existing_tos_bucket"] = not has_managed_bucket
    return cfg


def check_oidc_statement(stmt, irsa):
    cond = stmt.get("Condition") or {}
    terms = cond.get("StringLike") or {}
    if (
        set(stmt) != {"Effect", "Action", "Principal", "Condition"}
        or set(stmt.get("Principal") or {}) != {"Federated"}
        or stmt.get("Effect") != "Allow"
        or as_set(stmt.get("Action")) != {"sts:AssumeRoleWithOIDC"}
        or as_set((stmt.get("Principal") or {}).get("Federated")) != {irsa["OidcTrn"]}
        or as_set(terms.get("oidc:iss")) != {irsa["Issuer"]}
        or as_set(terms.get("oidc:aud")) != {"sts.volcengine.com"}
        or set(terms) != {"oidc:iss", "oidc:aud", "oidc:sub"}
        or set(cond) != {"StringLike"}
    ):
        return None
    return as_set(terms.get("oidc:sub"))


def allow(actions, resources, **extra):
    return {"Effect": "Allow", "Action": sorted(actions), "Resource": sorted(set(resources)), **extra}


def expected_statements(purpose, inputs, region, account, bucket):
    if purpose == "identity":
        return [allow(IDENTITY_ACTIONS, ["*"])]
    if purpose == "substrate":
        return [allow(["tos:HeadBucket", "tos:ListBucket"], [f"trn:tos:::{bucket}"]),
                allow(SUBSTRATE_TOS_OBJECT_ACTIONS, [f"trn:tos:::{bucket}/*"])]
    if purpose == "cr":
        repos = inputs.get("cr_repositories", [])
        all_cr = inputs.get("cr_allow_all_repositories", False)
        if not all_cr and not repos:
            return []
        prefix = f"trn:cr:{region}:{account}:"
        return [
            allow(["cr:ListDomains", "cr:GetAuthorizationToken"], ["*"] if all_cr else
                  [f"{prefix}instance/{r['registry']}" for r in repos]),
            allow(["cr:PullRepository"], ["*"] if all_cr else
                  [f"{prefix}repository/{r['registry']}/{r['namespace']}/{r['repository']}" for r in repos]),
        ]
    statements = []
    buckets = tos_bucket_modes(inputs)
    writable_buckets = [name for name, read_only in buckets.items() if not read_only]
    has_read_only_buckets = len(writable_buckets) < len(buckets)
    targets = efs_targets(inputs.get("csi_efs_access_points", []), region, account)
    all_csi = inputs.get("csi_allow_all_storage", False)
    if all_csi and (buckets or targets):
        raise ValueError("All-storage mode requires empty CSI bucket and EFS lists.")
    if all_csi or buckets:
        statements.extend([
            allow(["tos:HeadBucket", "tos:ListBucket"], ["*"] if all_csi else [f"trn:tos:::{b}" for b in buckets]),
            allow(["tos:GetObject"] if has_read_only_buckets else SUBSTRATE_TOS_OBJECT_ACTIONS,
                  ["*"] if all_csi else [f"trn:tos:::{b}/*" for b in buckets]),
        ])
    if has_read_only_buckets and writable_buckets:
        statements.append(allow(SUBSTRATE_TOS_OBJECT_ACTIONS - {"tos:GetObject"},
                                [f"trn:tos:::{b}/*" for b in writable_buckets]))
    mount_actions = ["efs:ClientMount", "efs:ClientWrite", "efs:ClientRootAccess"]
    lookup_actions = ["efs:DescribeAccessPoints", "efs:VerifyAccessPoint"]
    if all_csi:
        statements.append(allow(mount_actions, ["*"]))
        statements.append(allow(lookup_actions, ["*"]))
    elif targets:
        for trn, _, access_point, read_only in targets:
            actions = ["efs:ClientMount"] if read_only else mount_actions
            statements.append(allow(actions, [trn], Condition={"StringEquals": {"volc:RequestTag/accesspoint": access_point}}))
        statements.append(allow(lookup_actions, [trn for trn, _, _, _ in targets]))
    return statements


def canonical_policy(statements):
    # Normalize IAM array order while retaining conditions, effects and additional fields.
    result = []
    for stmt in statements:
        normalized = dict(stmt)
        for key in ("Action", "Resource"):
            normalized[key] = sorted(as_set(stmt[key]))
        result.append(json.dumps(normalized, sort_keys=True))
    return sorted(result)


def inspect_role(purpose, name, expected_trn, irsa, policy_name, wanted):
    role = iam("GetRole", {"RoleName": name}).get("Role") or {}
    account = irsa["OidcTrn"].split(":")[3]
    trn = f"trn:iam::{account}:role/{name}"
    if role.get("RoleName") != name or role.get("Trn") != trn or (expected_trn and expected_trn != trn):
        raise RuntimeError(f"{name}: role name or TRN mismatch")
    subjects = [check_oidc_statement(stmt, irsa) for stmt in parse_doc(role.get("TrustPolicyDocument"))]
    if None in subjects or set().union(*subjects) != TRUST_SUBJECTS[purpose]:
        raise RuntimeError(f"{name}: unexpected OIDC trust policy")
    policies = iam("ListAttachedRolePolicies", {"RoleName": name}).get("AttachedPolicyMetadata", [])
    attached = {(p["PolicyName"], p["PolicyType"]) for p in policies}
    if attached != ({(policy_name, "Custom")} if wanted else set()):
        raise RuntimeError(f"{name}: attached policies differ from the requested scope")
    if wanted:
        actual = iam("GetPolicy", {"PolicyName": policy_name, "PolicyType": "Custom"}).get("Policy") or {}
        if canonical_policy(parse_doc(actual.get("PolicyDocument"))) != canonical_policy(wanted):
            raise RuntimeError(f"{policy_name}: statements or resource restrictions differ")
    return {"role_name": name, "role_trn": trn, "policies": sorted(attached), "verified": True}


def inspect_tos(region, bucket_name):
    _, _, body = tos_request(region, "GET")
    buckets = (body or {}).get("Buckets") or []
    matched = [b for b in buckets if b.get("Name") == bucket_name]
    if not matched:
        raise RuntimeError(f"TOS bucket '{bucket_name}' not found in current account ListBuckets")
    if matched[0].get("Location") != region:
        raise RuntimeError(f"TOS bucket '{bucket_name}' location is {matched[0].get('Location')}, expected {region}")

    status, headers, _ = tos_request(region, "HEAD", bucket=bucket_name)
    if status != 200:
        raise RuntimeError(f"HeadBucket '{bucket_name}' returned HTTP {status}")
    hdr_region = headers.get("x-tos-bucket-region", "")
    if hdr_region and hdr_region != region:
        raise RuntimeError(f"HeadBucket '{bucket_name}' region is {hdr_region}, expected {region}")
    return {
        "bucket_name": bucket_name,
        "location": region,
        "s3_internal_endpoint": f"https://tos-s3-{region}.ivolces.com",
        "verified": True,
    }


def check_gates(gates, label, failures):
    if not isinstance(gates, dict) or any(gates.get(g) is not True for g in CERT_GATES):
        failures.append(f"{label}: certificate feature gates {CERT_GATES} must all be boolean true")


def inspect(config):
    api = VKE(config)
    matches = api.pages("ListClusters", {"Ids": [api.cluster_id]})
    if len(matches) != 1:
        raise RuntimeError(f"Expected 1 cluster for {api.cluster_id}, got {len(matches)}")
    current = matches[0]
    failures = []

    if not is_ok(current.get("Status")) or version_tuple(current.get("KubernetesVersion")) < (1, 36):
        failures.append("Cluster must be Running/Ok with Kubernetes >= 1.36")
    expected_dp = config.get("expect_delete_protection")
    if expected_dp is not None and current.get("DeleteProtectionEnabled") is not expected_dp:
        failures.append(f"Cluster DeleteProtectionEnabled mismatch (expected {expected_dp}, got {current.get('DeleteProtectionEnabled')})")
    if not any(t.get("Key") == "app" and t.get("Value") == "substrate" for t in (current.get("Tags") or [])):
        failures.append("Cluster must carry tag app=substrate for AgentKit discovery")

    ccfg = current.get("ClusterConfig") or {}
    if ccfg.get("ApiServerPublicAccessEnabled") is not False or ccfg.get("ResourcePublicAccessDefaultEnabled") is not True:
        failures.append("Expected ApiServerPublicAccessEnabled=false and ResourcePublicAccessDefaultEnabled=true")
    if (current.get("ServicesConfig") or {}).get("ServiceCidrsv4") != [config["service_cidr"]]:
        failures.append(f"Service CIDR mismatch; expected {[config['service_cidr']]}")

    cp_subnets = ccfg.get("SubnetIds") or []
    cp_vpc = ccfg.get("VpcId")
    if cp_subnets and cp_vpc:
        sub_res = vpc(config["region"], "DescribeSubnets", {"VpcId": cp_vpc, "SubnetIds": cp_subnets, "MaxResults": 100})
        cp_zones = {s.get("ZoneId") for s in (sub_res.get("Subnets") or []) if s.get("VpcId") == cp_vpc}
        if len(cp_zones) < 2:
            failures.append("Control plane subnets must belong to the same VPC and cover >= 2 AZs")

    irsa = current.get("IrsaConfig") or {}
    if irsa.get("Enabled") is not True or not irsa.get("Issuer") or not irsa.get("OidcTrn"):
        failures.append("IRSA must be enabled with non-empty Issuer and OidcTrn")

    pools = api.pages("ListNodePools", {"ClusterIds": [api.cluster_id]})
    expected = config.get("pools")
    if expected:
        pools = [p for p in pools if p.get("Id") in expected]
        if {p.get("Id") for p in pools} != set(expected):
            failures.append("Managed node pool ID not found in cluster")
    else:
        pools = [p for p in pools if p.get("Name") == current["Name"] + "-workers"]
    if not pools:
        failures.append("No template-managed node pool found")

    all_nodes = api.k8s_list("/api/v1/nodes")
    pool_report = []
    for pool in pools:
        pool_id = pool.get("Id")
        if config.get("full"):
            kubelet = (pool.get("KubernetesConfig") or {}).get("KubeletConfig") or {}
            check_gates(kubelet.get("FeatureGates"), f"NodePool({pool_id})", failures)
        scaling = pool.get("AutoScaling") or {}
        ncfg = pool.get("NodeConfig") or {}
        count = expected[pool_id] if expected else config["expected_nodes"]
        expected_cpu = config.get("vcpu")
        family = config.get("instance_family")
        if expected:
            desired_types = set(config["pool_types"][pool_id])
            if family is None:
                family = next((f for f in ("g4i", "g3i") if desired_types and
                               all(sku.startswith(f"ecs.{f}.") for sku in desired_types)), None)
            if expected_cpu is None:
                sizes = regional_sizes(config["region"], family)
                expected_cpu = next((int(v) for v, ids in sizes.items() if set(ids) == desired_types), None)
                if expected_cpu is None:
                    raise ValueError(f"{pool_id}: node types in state do not match the regional catalog.")
        family = family or "g4i"
        expected_cpu = expected_cpu or 32
        allowed = set(candidates(config["region"], expected_cpu, family))
        if set(ncfg.get("InstanceTypeIds") or []) != allowed:
            failures.append(f"{pool_id}: {family} candidate list differs from the {expected_cpu} vCPU selection")
        if (
            count < 2
            or (pool.get("NodeStatistics") or {}).get("RunningCount") != count
            or not is_ok(pool.get("Status"))
            or scaling.get("Enabled") is not False
            or scaling.get("DesiredReplicas") != count
            or scaling.get("MinReplicas") != 0
            or scaling.get("MaxReplicas") != count
        ):
            failures.append(f"{pool_id}: expected Running/Ok with fixed DesiredReplicas={count} (>=2)")
        system_disk = ncfg.get("SystemVolume") or {}
        if (system_disk.get("Size") or 0) < 40:
            failures.append(f"{pool_id}: system volume size must be >= 40 GiB")
        data_disks = ncfg.get("DataVolumes") or []
        state_disk = config.get("pool_data_volumes", {}).get(pool_id, {})
        disk_size = config.get("data_volume_size")
        if disk_size is None:
            disk_size = state_disk.get("size", 300)
        disk_type = config.get("data_volume_type") or state_disk.get("type", "ESSD_FlexPL")
        expected_disk = {"Size": disk_size, "Type": disk_type, "MountPoint": "/mnt/vke-data"}
        if len(data_disks) != 1 or any(data_disks[0].get(k) != v for k, v in expected_disk.items()):
            failures.append(f"{pool_id}: expected one {disk_size} GiB {disk_type} data disk at /mnt/vke-data")
        if ncfg.get("AdditionalContainerStorageEnabled") is not True:
            failures.append(f"{pool_id}: container runtime and kubelet data disk mounting is disabled")

        members = [n for n in all_nodes if (n.get("metadata", {}).get("labels") or {}).get(POOL_LABEL) == pool_id]
        if len(members) != count:
            failures.append(f"{pool_id}: expected {count} registered K8s nodes, found {len(members)}")

        node_items = []
        for node in members:
            nname = (node.get("metadata") or {}).get("name")
            nstatus = node.get("status") or {}
            info = nstatus.get("nodeInfo") or {}
            nspec = node.get("spec") or {}
            ready = any(c.get("type") == "Ready" and c.get("status") == "True" for c in (nstatus.get("conditions") or []))
            taints = [t.get("effect") for t in (nspec.get("taints") or []) if t.get("effect") in ("NoSchedule", "NoExecute")]
            if not ready or nspec.get("unschedulable", False) or taints:
                failures.append(f"{nname}: node must be Ready, schedulable, and free of NoSchedule/NoExecute taints")
            if (
                info.get("architecture") != "amd64"
                or version_tuple(info.get("kernelVersion")) < (6, 6)
                or version_tuple(info.get("kubeletVersion")) < (1, 36)
                or node["metadata"]["labels"].get("node.kubernetes.io/instance-type") not in allowed
                or int((nstatus.get("capacity") or {}).get("cpu", 0)) != expected_cpu
                or "Ubuntu 24.04" not in info.get("osImage", "")
                or not info.get("containerRuntimeVersion", "").startswith("containerd://")
            ):
                failures.append(f"{nname}: node OS/arch/kernel/kubelet/CPU/runtime fails baseline")
            kubelet_gates = None
            if config.get("full") and nname:
                try:
                    cfg_z = api.forward(f"/api/v1/nodes/{nname}/proxy/configz")
                    kubelet_gates = (cfg_z.get("kubeletconfig") or {}).get("featureGates")
                    check_gates(kubelet_gates, f"kubelet({nname})", failures)
                except RuntimeError as exc:
                    failures.append(f"kubelet({nname}) /proxy/configz failed: {exc}")
            node_items.append({
                "name": nname,
                "ready": ready,
                "kernel": info.get("kernelVersion"),
                "os": info.get("osImage"),
                "kubelet_feature_gates": kubelet_gates,
            })
        pool_report.append({"id": pool_id, "expected_nodes": count, "nodes": node_items})

    # Addons
    installed = api.pages("ListAddons", {"ClusterIds": [api.cluster_id]})
    for name, (ver, expected_mode, expected_node_type) in config["addons_contract"].items():
        found = [a for a in installed if a.get("Name") == name]
        if len(found) != 1:
            failures.append(f"{name}: expected 1 installed addon, found {len(found)}")
            continue
        addon = found[0]
        mode_ok = addon.get("Version") == ver and addon.get("DeployMode") == expected_mode
        node_ok = (expected_node_type is None) or (addon.get("DeployNodeType") == expected_node_type)
        if not (mode_ok and node_ok):
            failures.append(f"{name}: version/deployMode mismatch (expected {ver} {expected_mode})")
        if not is_ok(addon.get("Status")):
            failures.append(f"{name}: addon must be Running/Ok")

    # In-cluster kube-system workloads, kube-dns, StorageClass, FSX CRD & default FSXSet
    ks_pods = api.k8s_list("/api/v1/namespaces/kube-system/pods")
    for label, prefixes in (
        ("coredns", ("coredns",)),
        ("csi-ebs", ("csi-ebs", "ebs-csi")),
    ):
        matched_pods = [
            p for p in ks_pods
            if any(prefix in (p.get("metadata") or {}).get("name", "") for prefix in prefixes)
        ]
        if not matched_pods:
            failures.append(f"kube-system: no pods matched '{label}'")
        elif not all(
            any(c.get("type") == "Ready" and c.get("status") == "True" for c in ((p.get("status") or {}).get("conditions") or []))
            for p in matched_pods
        ):
            failures.append(f"kube-system: not all '{label}' pods are Ready")

    try:
        ep = api.forward("/api/v1/namespaces/kube-system/endpoints/kube-dns")
        addrs = [a for sub in (ep.get("subsets") or []) for a in (sub.get("addresses") or [])]
        if not addrs:
            failures.append("kube-system/endpoints/kube-dns has no ready addresses")
    except RuntimeError as exc:
        failures.append(str(exc))

    try:
        sc = api.forward("/apis/storage.k8s.io/v1/storageclasses/ebs-ssd")
        if sc.get("kind") != "StorageClass" or (sc.get("metadata") or {}).get("name") != "ebs-ssd":
            failures.append("StorageClass ebs-ssd metadata mismatch")
    except RuntimeError as exc:
        failures.append(str(exc))

    try:
        crd = api.forward("/apis/apiextensions.k8s.io/v1/customresourcedefinitions/fsxsets.csi.vke.volcengine.com")
        conds = (crd.get("status") or {}).get("conditions") or []
        if not any(c.get("type") == "Established" and c.get("status") == "True" for c in conds):
            failures.append("CRD fsxsets.csi.vke.volcengine.com is not Established=True")
    except RuntimeError as exc:
        failures.append(str(exc))

    try:
        fsxset = api.forward("/apis/csi.vke.volcengine.com/v1alpha1/fsxsets/default")
        if (fsxset.get("metadata") or {}).get("name") != "default":
            failures.append("Default FSXSet 'default' metadata mismatch")
    except RuntimeError as exc:
        failures.append(str(exc))

    # TOS bucket
    tos_report = {"verified": False}
    try:
        tos_report = inspect_tos(config["region"], config["tos_bucket_name"])
    except (APIError, RuntimeError, ValueError) as exc:
        failures.append(f"TOS bucket verification failed: {exc}")

    # IAM roles
    iam_report = {}
    if irsa.get("Enabled") is True and irsa.get("Issuer") and irsa.get("OidcTrn"):
        for purpose, prefix in ROLE_PREFIX.items():
            try:
                name = f"{prefix}-{api.cluster_id}"
                if config.get(purpose + "_role_name", name) != name:
                    raise RuntimeError(f"Expected {name} in the role output")
                if config.get("state_policies") is not None and purpose in ("cr", "csi"):
                    wanted = config["state_policies"].get(purpose, [])
                else:
                    wanted = expected_statements(purpose, config["iam_inputs"], config["region"],
                                                 irsa["OidcTrn"].split(":")[3], config["tos_bucket_name"])
                iam_report[purpose] = inspect_role(purpose, name, config.get(purpose + "_role_trn"), irsa,
                                                   f"{current['Name']}-{purpose}-policy", wanted)
            except (APIError, RuntimeError, ValueError) as exc:
                failures.append(f"{purpose} IAM verification failed: {exc}")

    # Control plane feature gates & certificate API discovery (--full)
    if config.get("full"):
        cp = ((current.get("KubernetesConfig") or {}).get("ControlPlaneConfig") or {})
        check_gates((cp.get("KubeApiServerConfig") or {}).get("FeatureGates"), "API Server", failures)
        try:
            disc = api.forward("/apis/certificates.k8s.io/v1beta1")
            res_names = {r.get("name") for r in (disc.get("resources") or [])}
            if not {"clustertrustbundles", "podcertificaterequests"} <= res_names:
                failures.append("certificates.k8s.io/v1beta1 missing clustertrustbundles or podcertificaterequests")
        except RuntimeError as exc:
            failures.append(f"Certificate API discovery failed: {exc}")

    return {
        "scope": "cluster-preparation-with-certificates" if config.get("full") else "cluster-preparation",
        "cluster_id": api.cluster_id,
        "node_pools": pool_report,
        "tos": tos_report,
        "iam": iam_report,
        "irsa_enabled": irsa.get("Enabled"),
        "delete_protection_enabled": current.get("DeleteProtectionEnabled"),
        "passed": not failures,
        "failures": failures,
        "notes": [
            "Pod outbound connectivity to OIDC Discovery/JWKS requires a running test pod and is not mutated by this script.",
            "EFS file systems, access points, and Substrate/AX applications belong to downstream deployment.",
        ],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cluster-id")
    parser.add_argument("--substrate-role-name")
    parser.add_argument("--substrate-role-trn")
    parser.add_argument("--csi-role-name")
    parser.add_argument("--csi-role-trn")
    parser.add_argument("--tos-bucket-name")
    parser.add_argument("--region", default=os.environ.get("TF_VAR_region", "cn-beijing"))
    parser.add_argument("--pre", action="store_true")
    parser.add_argument("--core-dns-version")
    parser.add_argument("--csi-ebs-version")
    parser.add_argument("--fsxset-controller-version")
    parser.add_argument("--instance-family", choices=["g4i", "g3i"], help="Expected family (inferred from state or g4i by default)")
    parser.add_argument("--vcpu", type=int, help="Expected vCPU (state selection or 32 by default)")
    parser.add_argument("--iam-inputs", type=Path, help="JSON with CSI/CR Terraform inputs for verification without state")
    parser.add_argument("--expect-delete-protection", choices=["true", "false"])
    parser.add_argument("--data-volume-type", help="Expected worker data disk type (from state, defaults to ESSD_FlexPL)")
    parser.add_argument("--data-volume-size", type=int, help="Expected worker data disk size in GiB (from state, defaults to 300)")
    parser.add_argument("--expected-nodes", type=int, default=2)
    parser.add_argument("--service-cidr")
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--terraform-bin", default=os.environ.get("TERRAFORM_BIN", "terraform"))
    args = parser.parse_args()

    try:
        if args.expected_nodes < 2:
            raise RuntimeError("--expected-nodes must be >= 2")
        if args.cluster_id:
            if not args.tos_bucket_name:
                raise ValueError("--tos-bucket-name is required with --cluster-id")
            src = {
                "cluster_id": args.cluster_id,
                "substrate_role_name": args.substrate_role_name or f"SubstrateRole-{args.cluster_id}",
                "substrate_role_trn": args.substrate_role_trn,
                "csi_role_name": args.csi_role_name or f"SubstrateCSIRole-{args.cluster_id}",
                "csi_role_trn": args.csi_role_trn,
                "tos_bucket_name": args.tos_bucket_name,
            }
            addons = {}
        else:
            src = state_config(args.terraform_bin)
            addons = src.get("addons") or {}

        addons_contract = {
            "core-dns": (args.core_dns_version or addons.get("core-dns", "1.12.4"), "Unmanaged", "Node"),
            "csi-ebs": (args.csi_ebs_version or addons.get("csi-ebs", "v1.6.0"), "Unmanaged", "Node"),
            "fsxset-controller": (args.fsxset_controller_version or addons.get("fsxset-controller", "v0.7.1"), "Managed", None),
        }

        config = {
            "region": args.region,
            "environment": "pre" if args.pre else "production",
            "cluster_id": src["cluster_id"],
            "substrate_role_name": src["substrate_role_name"],
            "substrate_role_trn": src.get("substrate_role_trn"),
            "csi_role_name": src["csi_role_name"],
            "csi_role_trn": src.get("csi_role_trn"),
            "tos_bucket_name": src["tos_bucket_name"],
            "addons_contract": addons_contract,
            **{key: val for key, val in src.items() if key.endswith(("_role_name", "_role_trn"))},
            "iam_inputs": json.loads(args.iam_inputs.read_text()) if args.iam_inputs else {},
            "state_policies": None if args.iam_inputs else src.get("state_policies"),
            "pool_types": src.get("pool_types", {}),
            "pool_data_volumes": src.get("pool_data_volumes", {}),
            "data_volume_type": args.data_volume_type,
            "data_volume_size": args.data_volume_size,
            "vcpu": args.vcpu,
            "instance_family": args.instance_family,
            "expect_delete_protection": (
                args.expect_delete_protection == "true"
                if args.expect_delete_protection is not None
                else src.get("delete_protection_enabled")
            ),
            "expected_nodes": args.expected_nodes,
            "pools": src.get("pools"),
            "service_cidr": args.service_cidr or src.get("service_cidr") or "172.28.96.0/22",
            "full": args.full,
        }
        report = inspect(config)
    except (APIError, RuntimeError, ValueError, KeyError, TypeError, OSError, subprocess.TimeoutExpired) as exc:
        report = {"scope": "cluster-preparation-with-certificates" if args.full else "cluster-preparation", "passed": False, "failures": [str(exc)]}

    text = json.dumps(report, indent=2, ensure_ascii=False) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(text, encoding="utf-8")
    print(text, end="")
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
