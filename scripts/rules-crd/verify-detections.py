#!/usr/bin/env python3
"""Check an installed Rules CRD using server-side dry runs only.

Run with an explicit kubeconfig after installing the chart CRD in a test cluster.
"""

import argparse
import json
import subprocess


def check(kubeconfig, detections=None, *, reject=False):
    rule = {
        "id": "test-detections", "name": "Test windows", "description": "Dry run",
        "enabled": True, "profileDependency": 2, "severity": 5, "supportPolicy": False,
        "isTriggerAlert": True, "mitreTechnique": "", "mitreTactic": "",
        "expressions": {
            "message": '"Threshold reached"', "uniqueId": "string(event.pid)",
            "ruleExpression": [{"eventType": "open", "expression": "false"}],
        },
    }
    if detections is not None:
        rule["detections"] = detections
        rule["expressions"]["ruleExpression"] = [
            {"eventType": d["eventType"], "expression": f'detection.triggered("{d["name"]}")'}
            for d in detections
        ]
    obj = {
        "apiVersion": "kubescape.io/v1", "kind": "Rules",
        "metadata": {"generateName": "test-detections-", "namespace": "default"},
        "spec": {"rules": [rule]},
    }
    result = subprocess.run(
        ["kubectl", "--kubeconfig", kubeconfig, "create", "--dry-run=server",
         "--validate=strict", "-f", "-", "-o", "json"],
        input=json.dumps(obj), text=True, capture_output=True, check=False,
    )
    if reject:
        if result.returncode == 0:
            raise SystemExit(f"Unexpectedly accepted {detections}")
        if "spec.rules[0].detections" not in result.stderr:
            raise SystemExit(result.stderr)
        return
    if result.returncode:
        raise SystemExit(result.stderr)
    # Compare JSON types too. In Python False and 0 compare equal.
    stored = json.loads(result.stdout)["spec"]
    if json.dumps(stored, sort_keys=True) != json.dumps(obj["spec"], sort_keys=True):
        raise SystemExit(f"Rule changed during admission: {stored}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kubeconfig", required=True)
    config = parser.parse_args().kubeconfig
    paths = {
        "name": "paths", "type": "distinct", "eventType": "open", "scope": "container",
        "groupBy": "event.pid", "distinctBy": "event.path", "threshold": 100, "window": "1m",
        "when": [{"field": "event.flags", "op": "in", "value": ["O_WRONLY", "O_RDWR"]}],
    }
    commands = {
        "name": "commands", "type": "threshold", "eventType": "exec", "scope": "pod",
        "groupBy": "event.comm", "threshold": 5, "window": "30s",
        "when": [
            {"field": "event.hasTty", "op": "==", "value": False},
            {"field": "event.tty", "op": "!=", "value": 0},
            {"field": "event.comm", "op": "prefix", "value": "22"},
            {"field": "event.pid", "op": "in", "value": [1, 4294967295]},
        ],
    }
    ssh = {
        "name": "banners", "type": "threshold", "eventType": "ssh", "scope": "node",
        "groupBy": "event.srcIp", "threshold": 10, "window": "1m",
    }
    check(config)
    check(config, [paths, commands, ssh])
    # Future agents can extend their field and operator registries without
    # another CRD upgrade. This check covers admission only.
    future = dict(
        paths, eventType="network", groupBy="event.process.parent_pid",
        distinctBy="event.peer.remote_ip",
        when=[{"field": "event.peer.dns_name", "op": "suffix", "value": ".example"}],
    )
    check(config, [future])
    check(config, [paths, paths], reject=True)
    check(config, [dict(paths, eventType="")], reject=True)
    check(config, [dict(paths, when=[{"field": "event.pid", "op": "", "value": 1}])], reject=True)
    check(config, [dict(commands, type="distinct")], reject=True)
    check(config, [dict(paths, type="threshold")], reject=True)
    check(config, [dict(paths, threshold=0)], reject=True)
    check(config, [dict(paths, groupBy="string(event.pid)")], reject=True)
    check(config, [dict(paths, when=[{"field": "event.pid", "op": "=="}])], reject=True)
    print("Rules admission preserved all valid specs and rejected all invalid declarations.")


if __name__ == "__main__":
    main()
