#!/usr/bin/env python3
"""Read-only preflight check for VPC/subnets (new or existing), TOS bucket, ECS stock/images, and addon compatibility."""
import argparse
import ipaddress
import json
import os
from pathlib import Path
import re
import sys
from cloud_api import APIError, VKE, ecs, query, tos_request, vpc
from storage_scope import efs_targets
from g4_catalog import CATALOG, candidates



def parse_csv_list(items):
    out = []
    for raw in items or []:
        for part in raw.split(","):
            val = part.strip()
            if val and val not in out:
                out.append(val)
    return out


def semver(value):
    match = re.fullmatch(r"v?(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?", value or "")
    if not match:
        raise ValueError(f"Unsupported version syntax: {value}")
    major, minor, patch, suffix = match.groups()
    suffix_key = tuple((0, int(p)) if p.isdigit() else (1, p) for p in (suffix or "").split("."))
    return (int(major), int(minor), int(patch or 0), suffix is None, suffix_key)


def k8s_compatible(actual, expression):
    current = semver(actual)
    for alt in expression.split("||"):
        checks = []
        for expr in alt.split():
            match = re.fullmatch(r"(>=|<=|>|<|=)?(v?\d+\.\d+(?:\.\d+)?(?:-[\w.-]+)?)", expr)
            if not match:
                return False
            op, val = match.groups()
            target = semver(val)
            checks.append({
                ">=": current >= target,
                "<=": current <= target,
                ">": current > target,
                "<": current < target,
                "=": current == target,
            }[op or "="])
        if checks and all(checks):
            return True
    return False


def fetch_subnets(region, vpc_id, subnet_ids):
    found = {}
    cont = ""
    while True:
        payload = {"VpcId": vpc_id, "SubnetIds": subnet_ids, "MaxResults": 100}
        if cont:
            payload["NextToken"] = cont
        res = vpc(region, "DescribeSubnets", payload)
        for s in res.get("Subnets") or []:
            found[s["SubnetId"]] = s
        cont = res.get("NextToken") or ""
        if not cont:
            break
    return found


def check_tos_bucket(region, bucket_name, use_existing, failures):
    report = {"bucket_name": bucket_name, "use_existing": use_existing}
    if not (11 <= len(bucket_name) <= 63) or not re.fullmatch(r"substrate-[a-z0-9]([a-z0-9-]*[a-z0-9])?", bucket_name):
        failures.append(f"TOS bucket '{bucket_name}' must start with 'substrate-' and match TOS naming rules (11..63 lowercase/digit/hyphen).")
        return report

    _, _, list_body = tos_request(region, "GET")
    buckets = (list_body or {}).get("Buckets") or []
    matched = [b for b in buckets if b.get("Name") == bucket_name]
    report["in_account_list"] = bool(matched)

    head_status, head_headers, _ = tos_request(region, "HEAD", bucket=bucket_name)
    head_region = head_headers.get("x-tos-bucket-region", "")
    report["head_status"] = head_status
    report["head_region"] = head_region

    if use_existing:
        if not matched:
            failures.append(f"Existing TOS bucket '{bucket_name}' was not found in current account ListBuckets.")
        elif matched[0].get("Location") != region:
            failures.append(f"Existing TOS bucket '{bucket_name}' region is {matched[0].get('Location')}, expected {region}.")
        if head_status != 200:
            failures.append(f"HeadBucket for existing TOS bucket '{bucket_name}' returned HTTP {head_status} (expected 200).")
        elif head_region and head_region != region:
            failures.append(f"Existing TOS bucket '{bucket_name}' x-tos-bucket-region header is {head_region}, expected {region}.")
    else:
        if matched:
            failures.append(f"TOS bucket '{bucket_name}' already exists in current account; use --use-existing-tos-bucket or rename.")
        elif head_status == 200:
            failures.append(f"TOS bucket name '{bucket_name}' is already taken globally (HeadBucket HTTP 200).")
        elif head_status != 404:
            failures.append(f"HeadBucket for new TOS bucket '{bucket_name}' returned HTTP {head_status} (expected 404 before CreateBucket).")
    return report


def check_efs_access_points(region, points):
    if points == []:
        return []
    caller = query(region, "sts", "2018-01-01", "GetCallerIdentity", {}, "sts.volcengineapi.com")
    targets = efs_targets(points, region, caller["AccountId"])
    for trn, fs_id, ap_id, _ in targets:
        result = query(region, "efs", "2025-01-01", "DescribeAccessPoints",
                       {"FileSystemId": fs_id, "AccessPointId": ap_id}, f"efs.{region}.volcengineapi.com")
        if not any(ap.get("AccessPointId") == ap_id and ap.get("Status") == "Running" and ap.get("EnableIam") is True
                   for ap in result.get("AccessPoints", [])):
            raise ValueError(f"EFS access point {ap_id} must belong to {trn}, be Running, and have IAM enabled.")
    return points


def check_preflight(args):
    points = check_efs_access_points(args.region, args.csi_efs_access_points)
    instance_types = candidates(args.region, args.vcpu, args.instance_family)
    defaults = CATALOG["family_regions"][args.instance_family][args.region]
    if not 2 <= args.node_count <= 100:
        raise ValueError("--node-count must be between 2 and 100")
    image_id = (args.image_id or "").strip() or defaults.get("image_id", "")

    failures = []
    if not image_id:
        failures.append(f"Region {args.region} has no built-in default image_id; supply --image-id.")

    cp_subnets = parse_csv_list(args.control_plane_subnets)
    node_subnets = parse_csv_list(args.node_subnets)
    pod_subnets = parse_csv_list(args.pod_subnets)
    required_ips = args.node_count * 32 + 16
    service_net = ipaddress.ip_network(args.service_cidr, strict=False)

    workload_ips = 0
    cp_zones = set()
    node_zones = []

    if args.create_vpc:
        if (args.vpc_id or "").strip() or cp_subnets or node_subnets or pod_subnets:
            failures.append("When --create-vpc is set, --vpc-id and all subnet ID inputs must be omitted.")
        vpc_net = ipaddress.ip_network(args.vpc_cidr, strict=False)
        if len(args.subnet_cidrs) != 2 or args.subnet_cidrs[0] == args.subnet_cidrs[1]:
            failures.append("--subnet-cidrs must specify 2 distinct CIDRs when --create-vpc is set.")
        else:
            s0 = ipaddress.ip_network(args.subnet_cidrs[0], strict=False)
            s1 = ipaddress.ip_network(args.subnet_cidrs[1], strict=False)
            if not (s0.subnet_of(vpc_net) and s1.subnet_of(vpc_net)) or s0.overlaps(s1):
                failures.append("Both --subnet-cidrs must be non-overlapping subnets inside --vpc-cidr.")
            if service_net.overlaps(vpc_net):
                failures.append(f"--service-cidr ({service_net}) overlaps --vpc-cidr ({vpc_net}).")
            for idx, net in enumerate((s0, s1)):
                usable = net.num_addresses - 4
                if usable < required_ips:
                    failures.append(f"subnet_cidrs[{idx}] usable IPs ({usable}) < required node_count*32+16 ({required_ips}).")
            workload_ips = (s0.num_addresses - 4) + (s1.num_addresses - 4)

        azs = parse_csv_list(args.availability_zones) or list(defaults.get("availability_zones", []))
        if len(azs) != 2 or len(set(azs)) != 2:
            failures.append("--create-vpc requires 2 distinct availability zones; supply --availability-zones.")
        cp_zones = set(azs)
        node_zones = list(azs)
    else:
        all_subnets = list(dict.fromkeys(cp_subnets + node_subnets + pod_subnets))
        if not (args.vpc_id or "").strip():
            failures.append("--vpc-id is required when --create-vpc is false.")
        if len(cp_subnets) < 2:
            failures.append("control_plane_subnet_ids requires at least 2 distinct subnets.")
        if not node_subnets or not pod_subnets:
            failures.append("Both --node-subnets and --pod-subnets must be non-empty.")

        if args.vpc_id and all_subnets:
            vpc_res = vpc(args.region, "DescribeVpcAttributes", {"VpcId": args.vpc_id})
            vpc_cidr = vpc_res.get("CidrBlock")
            if vpc_res.get("Status") != "Available":
                failures.append(f"VPC {args.vpc_id} status is {vpc_res.get('Status')}, expected Available.")
            if vpc_cidr and service_net.overlaps(ipaddress.ip_network(vpc_cidr, strict=False)):
                failures.append(f"--service-cidr ({service_net}) overlaps existing VPC CIDR ({vpc_cidr}).")

        subnets = fetch_subnets(args.region, args.vpc_id, all_subnets) if args.vpc_id and all_subnets else {}
        missing_subnets = [sid for sid in all_subnets if sid not in subnets]
        if missing_subnets:
            failures.append(f"Subnets missing or not in VPC {args.vpc_id}: {', '.join(missing_subnets)}")

        cp_zones = {subnets[sid].get("ZoneId") for sid in cp_subnets if sid in subnets}
        if len(cp_zones) < 2:
            failures.append("Control plane subnets must span at least 2 distinct availability zones.")
        for sid in all_subnets:
            s = subnets.get(sid)
            if s and s.get("Status") != "Available":
                failures.append(f"Subnet {sid} status is {s.get('Status')}, expected Available.")
        for sid in cp_subnets:
            s = subnets.get(sid)
            if s and int(s.get("AvailableIpAddressCount", 0)) < 16:
                failures.append(f"Control plane subnet {sid} has {s.get('AvailableIpAddressCount')} IPs (< 16).")
        workload_subnets = list(dict.fromkeys(node_subnets + pod_subnets))
        workload_ips = sum(int(subnets[sid].get("AvailableIpAddressCount", 0)) for sid in workload_subnets if sid in subnets)
        for sid in workload_subnets:
            if sid in subnets and int(subnets[sid].get("AvailableIpAddressCount", 0)) < required_ips:
                failures.append(f"Workload subnet {sid} must have at least {required_ips} free IPv4 addresses.")
        node_zones = sorted({subnets[sid].get("ZoneId") for sid in node_subnets if sid in subnets and subnets[sid].get("ZoneId")})

    vke = VKE({"region": args.region, "environment": "pre" if args.pre else "production"})

    # InstanceTypes CPU >= 8, VKE support, and ECS stock check
    type_report = []
    if instance_types:
        it_res = ecs(args.region, "DescribeInstanceTypes", {"InstanceTypeIds": instance_types, "MaxResults": 100})
        it_map = {item["InstanceTypeId"]: item for item in (it_res.get("InstanceTypes") or [])}
        supported_by_zone = {}
        if node_zones:
            srt_items = vke.pages("ListSupportedResourceTypes", {"ResourceTypes": ["Ecs"], "ZoneIds": node_zones})
            for item in srt_items:
                supported_by_zone[item.get("ZoneId")] = set(item.get("ResourceSpecifications") or [])

        any_available = False
        for it in instance_types:
            meta = it_map.get(it)
            cpus = ((meta or {}).get("Processor") or {}).get("Cpus", 0)
            mem = ((meta or {}).get("Memory") or {}).get("Size", 0)
            if not meta:
                failures.append(f"Instance type {it} not returned by DescribeInstanceTypes.")
            elif cpus != args.vcpu:
                failures.append(f"Instance type {it} has {cpus} vCPU (expected {args.vcpu}).")

            vke_zones = [z for z in node_zones if it in supported_by_zone.get(z, set())]
            if not vke_zones:
                failures.append(f"{it} is unsupported by VKE in the selected node subnet zones {node_zones}.")
            avail_zones = []
            for z in node_zones:
                ar = ecs(args.region, "DescribeAvailableResource", {
                    "ZoneId": z,
                    "DestinationResource": "InstanceType",
                    "InstanceTypeId": it,
                    "InstanceChargeType": "PostPaid",
                    "SpotStrategy": "NoSpot",
                    "VolumeType": args.system_volume_type,
                    "ElasticScheduledInstanceType": "NoEsi",
                })
                ok = any(
                    sr.get("Value") == it and sr.get("Status") == "Available"
                    for az in (ar.get("AvailableZones") or [])
                    if az.get("ZoneId") == z
                    for res in (az.get("AvailableResources") or [])
                    if res.get("Type") == "InstanceType"
                    for sr in (res.get("SupportedResources") or [])
                )
                if ok:
                    avail_zones.append(z)
                    if z in vke_zones:
                        any_available = True
            type_report.append({
                "instance_type": it,
                "cpus": cpus,
                "memory_mib": mem,
                "vke_supported_zones": vke_zones,
                "ecs_stock_available_zones": avail_zones,
            })
        if node_zones and not any_available:
            failures.append(f"No candidate instance type is both VKE-supported and in stock across zones {node_zones}.")

    # ListSupportedImages intersection + DescribeImages
    image_report = {"image_id": image_id}
    if image_id and instance_types:
        inter = vke.call("ListSupportedImages", {
            "InstanceTypeIds": instance_types,
            "Intersection": True,
            "KubernetesVersion": args.kubernetes_version,
        })
        inter_ids = {item.get("ImageId"): item.get("ImageName") for item in (inter.get("IntersectionItems") or [])}
        image_report["in_vke_intersection"] = image_id in inter_ids
        if image_id not in inter_ids:
            failures.append(f"Image {image_id} is not in VKE ListSupportedImages intersection for {instance_types}.")
        imgs = ecs(args.region, "DescribeImages", {"ImageIds": [image_id], "MaxResults": 100}).get("Images") or []
        if not imgs:
            failures.append(f"Image {image_id} not found by DescribeImages.")
        else:
            img = imgs[0]
            image_report.update({
                "image_name": img.get("ImageName"),
                "architecture": img.get("Architecture"),
                "os_name": img.get("OsName"),
            })
            arch = str(img.get("Architecture", "")).lower()
            desc = f"{img.get('OsName', '')} {img.get('ImageName', '')}".lower()
            if arch not in ("x86_64", "amd64") or "ubuntu" not in desc or "24.04" not in desc:
                failures.append(f"Image {image_id} must be x86_64/amd64 Ubuntu 24.04 (got arch={arch}, os={img.get('OsName')}).")

    # Addons compatibility check (all 3 preinstalled addons)
    desired_addons = {
        "core-dns": (args.core_dns_version, "Unmanaged", "Node"),
        "csi-ebs": (args.csi_ebs_version, "Unmanaged", "Node"),
        "fsxset-controller": (args.fsxset_controller_version, "Managed", None),
    }

    addon_report = {}
    for name, (ver, expected_mode, expected_node_type) in desired_addons.items():
        items = vke.call("ListSupportedAddons", {
            "Filter": {"Name": name, "PodNetworkModes": ["VpcCniShared"]}
        }).get("Items") or []
        if len(items) != 1 or items[0].get("Name") != name:
            failures.append(f"Addon {name} is missing from ListSupportedAddons in {args.region}.")
            addon_report[name] = {"version": ver, "supported": False}
            continue
        contract = items[0]
        modes = contract.get("DeployModes") or ([contract.get("DeployMode")] if contract.get("DeployMode") else [])
        node_types = contract.get("DeployNodeTypes") or []
        matches = [v for v in (contract.get("Versions") or []) if v.get("Version") == ver]
        compat_ok = False
        if matches:
            rules = matches[0].get("Compatibilities") or []
            compat_ok = (not rules) or any(k8s_compatible(args.kubernetes_version, r.get("KubernetesVersion", "")) for r in rules)
        mode_ok = expected_mode in modes
        node_ok = (expected_node_type is None) or (expected_node_type in node_types)
        ok = mode_ok and node_ok and bool(matches) and compat_ok
        addon_report[name] = {
            "version": ver,
            "deploy_modes": modes,
            "deploy_node_types": node_types,
            "version_found": bool(matches),
            "k8s_compatible": compat_ok,
            "supported": ok,
        }
        if not ok:
            failures.append(f"Addon {name} {ver} ({expected_mode}) is incompatible with K8s {args.kubernetes_version}.")

    tos_report = None
    if args.tos_bucket_name:
        tos_report = check_tos_bucket(args.region, args.tos_bucket_name, args.use_existing_tos_bucket, failures)

    return {
        "region": args.region,
        "environment": "pre" if args.pre else "production",
        "create_vpc": args.create_vpc,
        "vpc_id": None if args.create_vpc else args.vpc_id,
        "control_plane_zones": sorted(cp_zones),
        "node_zones": node_zones,
        "workload_available_ips": workload_ips,
        "required_workload_ips": required_ips,
        "csi_efs_access_points": points,
        "instance_family": args.instance_family,
        "instance_types": type_report,
        "image": image_report,
        "addons": addon_report,
        "tos": tos_report,
        "passed": not failures,
        "failures": failures,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--region", default=os.environ.get("TF_VAR_region", "cn-beijing"))
    parser.add_argument("--create-vpc", action="store_true")
    parser.add_argument("--vpc-cidr", default="10.0.0.0/16")
    parser.add_argument("--subnet-cidrs", nargs=2, default=["10.0.0.0/20", "10.0.16.0/20"])
    parser.add_argument("--availability-zones", nargs="*", default=[])
    parser.add_argument("--vpc-id", default="")
    parser.add_argument("--control-plane-subnets", nargs="*", default=[])
    parser.add_argument("--node-subnets", nargs="*", default=[])
    parser.add_argument("--pod-subnets", nargs="*", default=[])
    parser.add_argument("--service-cidr", default="172.28.96.0/22")
    parser.add_argument("--node-count", type=int, default=2)
    parser.add_argument("--instance-family", choices=["g4i", "g3i"], default="g4i")
    parser.add_argument("--vcpu", type=int, default=32)
    parser.add_argument("--system-volume-type", choices=["ESSD_PL0", "ESSD_FlexPL"], default="ESSD_PL0")
    parser.add_argument("--csi-efs-access-points", type=json.loads, default=[], help="JSON array of file_system_trn and access_point_id pairs with optional read_only")
    parser.add_argument("--image-id", default="")
    parser.add_argument("--kubernetes-version", default="1.36")
    parser.add_argument("--tos-bucket-name", default="")
    parser.add_argument("--use-existing-tos-bucket", action="store_true")
    parser.add_argument("--core-dns-version", default="1.12.4")
    parser.add_argument("--csi-ebs-version", default="v1.6.0")
    parser.add_argument("--fsxset-controller-version", default="v0.7.1")
    parser.add_argument("--pre", action="store_true")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()

    try:
        report = check_preflight(args)
    except (APIError, RuntimeError, ValueError, KeyError, TypeError) as exc:
        report = {"region": args.region, "create_vpc": args.create_vpc, "passed": False, "failures": [str(exc)]}

    text = json.dumps(report, indent=2, ensure_ascii=False) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(text, encoding="utf-8")
    print(text, end="")
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
