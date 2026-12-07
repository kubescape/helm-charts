# Sandbox gateway templates

Rendered when `capabilities.sandboxGateway: enable`. See
`docs/features/sandbox-gateway.md` for what each object does and why.

| File | Objects |
|---|---|
| `daemonset.yaml` | the gateway DaemonSet (Envoy, node controller, processor) |
| `configmap.yaml` | the Envoy bootstrap and start script, from `assets/sandbox-gateway-envoy.yaml` and `assets/sandbox-gateway-run-envoy.sh` |
| `serviceaccount.yaml`, `clusterrole.yaml`, `clusterrolebinding.yaml` | the gateway's identity and RBAC |
| `_helpers.tpl` | the render-time checks, the issuer URL, the fixed trust ConfigMap and root Secret names, node-agent's pod selector |

Elsewhere: `operator/admission-webhook/sandbox-gateway-trust-webhook.yaml` (the trust
webhook), `node-agent/sandbox-gateway-rbac.yaml` (node-agent's Roles), and the gateway
blocks in the operator's ConfigMap, roles, Service, Deployment and NetworkPolicy and in
node-agent's ConfigMap and NetworkPolicy.

`assets/sandbox-gateway-envoy.yaml` and `assets/sandbox-gateway-run-envoy.sh` are copies of
`deploy/envoy/envoy.yaml` and `deploy/envoy/run-envoy.sh` in kubescape/sandbox-gateway;
update them together.

Tests: `tests/sandbox_gateway_*_test.yaml`.
