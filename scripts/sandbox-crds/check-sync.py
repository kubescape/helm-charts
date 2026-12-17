#!/usr/bin/env python3
"""Check that the chart's sandbox policy CRDs carry the same .spec as kubescape/storage.

Usage: check-sync.py [--ref main] [--storage-dir DIR]
Exits 1 and prints a diff for each CRD whose parsed .spec differs.
"""
import argparse
import difflib
import json
import pathlib
import re
import sys
import urllib.request

import yaml

CRDS = ["clustersandboxpolicy", "sandboxgatewaynodestatus", "sandboxpolicy",
        "sandboxpolicyclasses", "sandboxpolicynodestatus"]
CHART_DIR = pathlib.Path(__file__).resolve().parents[2] / "charts/kubescape-operator/templates/sandbox-policy-crds"
RAW = "https://raw.githubusercontent.com/kubescape/storage/{ref}/artifacts/sandboxpolicy/{name}.crd.yaml"


def storage_spec(name, ref, storage_dir):
    if storage_dir:
        text = (pathlib.Path(storage_dir) / "artifacts/sandboxpolicy" / f"{name}.crd.yaml").read_text()
    else:
        with urllib.request.urlopen(RAW.format(ref=ref, name=name), timeout=30) as r:
            text = r.read().decode()
    return yaml.safe_load(text)["spec"]


def chart_spec(name):
    # Only metadata is templated; replace the actions so the file parses.
    text = re.sub(r"\{\{[^}]*\}\}", "x", (CHART_DIR / f"{name}.crd.yaml").read_text())
    return yaml.safe_load(text)["spec"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref", default="main", help="kubescape/storage ref to compare with")
    ap.add_argument("--storage-dir", help="a local kubescape/storage checkout instead of GitHub")
    args = ap.parse_args()
    drift = False
    for name in CRDS:
        want, got = storage_spec(name, args.ref, args.storage_dir), chart_spec(name)
        if want == got:
            print(f"in sync: {name}")
            continue
        drift = True
        print(f"DRIFT: {name} (- chart, + storage)")
        dump = lambda o: json.dumps(o, indent=1, sort_keys=True).splitlines()
        sys.stdout.writelines(l + "\n" for l in difflib.unified_diff(dump(got), dump(want), "chart", "storage", lineterm=""))
    return 1 if drift else 0


if __name__ == "__main__":
    sys.exit(main())
