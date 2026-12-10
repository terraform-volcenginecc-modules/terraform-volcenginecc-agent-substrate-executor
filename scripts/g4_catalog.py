"""Read the native Terraform JSON catalog used by both selection and verification."""
import json
from pathlib import Path

CATALOG = json.loads((Path(__file__).resolve().parents[1] / "modules" / "catalog" / "g4_catalog.tf.json").read_text())["locals"]


def regional_sizes(region, family):
    region_defaults = CATALOG["family_regions"].get(family, {}).get(region, {})
    return CATALOG["instance_profiles"].get(region_defaults.get("profile"), {})


def candidates(region, vcpu, family="g4i"):
    sizes = regional_sizes(region, family)
    if str(vcpu) not in sizes:
        choices = ", ".join(sizes) or "none"
        raise ValueError(f"No {family} mapping for {region} with {vcpu} vCPU. Supported vCPU: {choices}.")
    return sizes[str(vcpu)]
