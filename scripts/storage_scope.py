"""Validate CSI storage scopes shared by preflight and IAM policy verification."""
import re

FILE_SYSTEM_TRN = re.compile(r"trn:efs:([a-z0-9-]+):([0-9]+):filesystem/(efs-[a-z0-9-]+)")


def read_only(entry):
    value = entry.get("read_only")
    if value is None:
        return False
    if isinstance(value, bool):
        return value
    # Terraform converts these exact strings to bool at the variable boundary.
    if value in ("true", "false"):
        return value == "true"
    raise ValueError("read_only must be a boolean.")


def tos_bucket_modes(inputs):
    legacy = inputs.get("csi_tos_bucket_names", [])
    entries = inputs.get("csi_tos_buckets", [])
    if not isinstance(legacy, list) or not isinstance(entries, list):
        raise ValueError("CSI TOS bucket lists must be JSON arrays.")
    if legacy and entries:
        raise ValueError("Choose only one of csi_tos_buckets and csi_tos_bucket_names.")

    modes = {}
    for entry in entries or [{"bucket_name": name} for name in legacy]:
        name = entry.get("bucket_name") if isinstance(entry, dict) else None
        if not isinstance(name, str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,61}[a-z0-9]", name):
            raise ValueError("Each CSI TOS entry requires an exact bucket name.")
        if name in modes:
            raise ValueError(f"Duplicate CSI TOS bucket {name}.")
        modes[name] = read_only(entry)
    return modes


def efs_targets(points, region, account):
    if not isinstance(points, list):
        raise ValueError("csi_efs_access_points must be a JSON array.")
    targets = []
    seen = set()
    for point in points:
        if not isinstance(point, dict):
            raise ValueError("Each EFS entry requires file_system_trn and access_point_id.")
        trn = point.get("file_system_trn")
        access_point = point.get("access_point_id")
        if not isinstance(trn, str) or not isinstance(access_point, str):
            raise ValueError("Each EFS entry requires string file_system_trn and access_point_id fields.")
        match = FILE_SYSTEM_TRN.fullmatch(trn)
        if not match or not re.fullmatch(r"ap-[a-z0-9-]+", access_point):
            raise ValueError("Expected a concrete EFS file_system_trn and access_point_id.")
        if match.group(1) != region or match.group(2) != str(account):
            raise ValueError(f"EFS target {trn} must belong to region {region} and account {account}.")
        if (trn, access_point) in seen:
            raise ValueError(f"Duplicate EFS access point {trn}, {access_point}.")
        seen.add((trn, access_point))
        targets.append((trn, match.group(3), access_point, read_only(point)))
    return targets
