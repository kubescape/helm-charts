# Sandbox gateway templates

Rendered when `capabilities.sandboxGateway: enable`. See
`docs/features/sandbox-gateway.md` for what each object does and why.

| File | Objects |
|---|---|
| `daemonset.yaml` | the gateway DaemonSet (Envoy, node controller, processor) |
| `configmap.yaml` | the Envoy bootstrap, from `assets/sandbox-gateway-envoy.yaml` |
| `serviceaccount.yaml`, `clusterrole.yaml`, `clusterrolebinding.yaml` | the gateway's identity and RBAC |
| `_helpers.tpl` | the render-time checks, node-agent's pod selector and allowed destinations |

Elsewhere: `operator/admission-webhook/sandbox-gateway-trust-webhook.yaml` (the trust
webhook), `node-agent/sandbox-gateway-rbac.yaml` (node-agent's Roles), and the gateway
blocks in the operator and node-agent ConfigMaps and cluster roles.

`assets/sandbox-gateway-envoy.yaml` is a copy of `deploy/envoy/envoy.yaml` in
kubescape/sandbox-gateway; update both together.

Tests: `tests/sandbox_gateway_*_test.yaml`.
