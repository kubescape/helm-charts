# Sandbox gateway DaemonSet

`capabilities.sandboxGateway: enable` deploys the per-node egress gateway of the
SandboxPolicy `http` section, the trust webhook configuration that prepares
workload pods for it, and the gateway inputs of node-agent. It is experimental.

It needs:

- the SandboxPolicy CRDs (`templates/sandbox-policy-crds/`);
- `capabilities.admissionController: enable` with `certificates.strategy: template`:
  the operator's admission server serves the trust webhook with its certificate, and the
  `initContainer` strategy patches the caBundle of the validating webhook only;
- Kubernetes 1.30 or later (the native `sleep` preStop action);
- tags for the node controller, processor and drain helper images
  (`sandboxGateway.*.image.tag`), which have no published release yet;
- for the redirect itself, `nodeAgent.sandboxPolicy.enabled` and a node-agent release that
  reads the `sandboxPolicyGateway*` keys.

Rendering fails with a message naming the setting when one of the first four is missing.

## The DaemonSet

One pod per node on the host network, under the `sandboxGateway.name` service account:

| Container | User | Role |
|---|---|---|
| `envoy` | 101:101 (the image's) | Listener `sandboxGateway.listenerPort` (18443) and health listener `sandboxGateway.healthPort` (18444), both from the node controller over LDS |
| `node-controller` | 65532 | Listeners, leaf certificates, the node's `SandboxGatewayNodeStatus` |
| `processor` | 65532 | Envoy's external processor; opens node-agent's pinned maps under `/sys/fs/bpf` |

- `/run/kubescape-sandbox` is a hostPath (`DirectoryOrCreate`) shared with node-agent and with
  the next pod generation. The `dirs` init container makes it owner 65532, group 101, mode 0750.
  The node controller and the processor run with `SANDBOX_GATEWAY_SOCKET_GID=101` and
  `supplementalGroups: [101]`, so their sockets (0660) are Envoy's group.
- Envoy's admin socket is in a pod-private emptyDir (`/run/sandbox-gateway`), never in the
  shared directory.
- The node controller and the processor mount `/sys/fs/bpf` read-only and keep only `CAP_BPF`.
  Today only the processor opens maps there.
- Debug servers are off (`--debug-addr=`). No container declares a port and no Service exposes
  the pod.
- The Envoy bootstrap is `assets/sandbox-gateway-envoy.yaml`, a copy of
  `deploy/envoy/envoy.yaml` in kubescape/sandbox-gateway.

### Upgrades that drain

A plain DaemonSet rollout stops the old pod before the new one listens, which node-agent's
health gate sees as a gateway outage. The chart rolls with `maxSurge: 1, maxUnavailable: 0`:

1. The new pod starts beside the old one. Both Envoys bind the node ports with `SO_REUSEPORT`
   (same uid), so no container may declare a `containerPort` or `hostPort`, or the scheduler
   refuses the second pod. Envoy runs with `--disable-hot-restart`, whose abstract socket would
   collide on the host network.
2. The new pod is Ready when its own Envoy reports `/ready` and two active listeners over its
   admin socket (`drainctl ready`). An HTTP probe of the node port could be answered by the old
   pod.
3. The old Envoy's preStop (`drainctl drain -wait <drain>s`) stops its listeners at once
   (`--drain-strategy immediate`) and serves open streams for `sandboxGateway.drainSeconds`
   (30). The node controller and the processor stay up for drain + 3 s (`preStop: sleep`).
   `terminationGracePeriodSeconds` is drain + 15.
4. The privileged `sysctl` init container sets `net.ipv4.tcp_migrate_req=1` on the node, so
   connections queued on the old Envoy's sockets move to the new one instead of being reset.
   The setting is node-wide; pod sysctls are refused on the host network.

A stream longer than the drain time is cut at the deadline. With `maxSurge: 1` nodes roll one
at a time, about drain + 15 s each.

`drainctl` is a small static binary copied into an emptyDir by the `drain-helper` init
container (`sandboxGateway.drainHelper.image`); the Envoy image has no HTTP client.

### Certificates

The node controller runs in its stand-in mode: with no `-ca-cert` it makes a root in memory
and signs its own intermediate (`sandboxGateway.intermediateTTL`, 24h). The root changes on
every pod start and nothing distributes it. Issuing node intermediates from a shared root,
and distributing that root to workloads, waits on the PKI choice; the `TODO(PKI)` blocks in
`values.yaml` and the DaemonSet template list what is left.

## RBAC

The gateway's cluster role (`sandboxGateway.name`):

| Resource | Verbs | For |
|---|---|---|
| `sandboxgatewaynodestatuses` | `get`, `create` | the node controller's status object |
| `sandboxgatewaynodestatuses/status` | `update` | same |
| `sandboxpolicies`, `clustersandboxpolicies` | `get`, `list`, `watch` | the processor's and the node view's informers |
| `pods`, `namespaces` | `list`, `watch` | the node view (pods by `spec.nodeName` field selector) |
| `nodes` | `get` | the status object's owner reference |

node-agent gets, when the capability is on:

- a Role in the release namespace: `get`, `watch` on ConfigMap
  `sandboxGateway.trustWebhook.bundleConfigMap` by name (node-agent reads the rotation state
  with a `get`);
- a Role in the namespace of `sandboxGateway.dnsService`: `get` on that Service by name and
  `list` on `discovery.k8s.io` EndpointSlices (listed with the Service's label selector, which
  RBAC cannot restrict);
- `list` on `networking.k8s.io` `servicecidrs` in its cluster role.

node-agent's existing cluster role already reads every ConfigMap and Service in the cluster, so
these Roles do not narrow what node-agent can read; they keep the gateway's needs working if
that rule is narrowed.

The operator's cluster role gains `get`, `list`, `watch` on the two policy kinds and on the
bundle ConfigMap by name (the operator lists it with a `metadata.name` field selector).

## Trust webhook

A `MutatingWebhookConfiguration` named
`0-<kubescape-admission-webhook>-<namespace>-sandbox-gateway-trust`, webhook
`sandbox-gateway-trust.kubescape.io`, on pod `CREATE`, calling the `kubescape-admission-webhook`
Service at `/mutate/sandbox-gateway-trust` with the same port and caBundle as the validating
webhook. The API server calls mutating configurations in name order, and the `0-` prefix sorts
it before `istio-sidecar-injector*` and `linkerd-proxy-injector-webhook-config`, which read the
annotations it sets; `reinvocationPolicy: IfNeeded` covers an injector that runs first anyway.
`failurePolicy: Ignore`: a pod the webhook did not prepare is left unbound by node-agent and
goes direct. The release namespace and `kube-system` are excluded.

The operator's `config.json` gets a `sandboxGateway.trustWebhook` block: `bundleConfigMap`,
`bundleKey`, `initImage` (default: the operator image), `nssInitImage` and `gatewayPort`
(= `sandboxGateway.listenerPort`).

## node-agent keys

With `nodeAgent.sandboxPolicy.enabled` too, node-agent's config gets
`sandboxPolicyGatewayEnabled`, the two ports, `sandboxPolicyGatewayTrustNamespace`, the gate
timers (`sandboxPolicyGatewayProbeInterval`, `ProbeTimeout`, `HealthyFor`,
`CertificateMargin`), `sandboxPolicyGatewayDNSService`, and the outbound limit node-agent puts
on the gateway pods (a NetworkPolicy does not apply to host-network pods):

- `sandboxPolicyGatewayProxyNamespace` and `sandboxPolicyGatewayProxyPodSelector`
  (`app.kubernetes.io/component=<sandboxGateway.name>,app.kubernetes.io/instance=<release>`,
  the DaemonSet's pod labels);
- `sandboxPolicyGatewayProxyAllowedDestinations`: `outboundLimit.dnsDestinations` (default:
  the DNS Service's ClusterIP on port 53, looked up at install; `helm template` cannot look it
  up, so set it there), `outboundLimit.otlpDestinations` and `outboundLimit.extraDestinations`;
- `sandboxPolicyGatewayExemptCIDRs` from `outboundLimit.exemptCIDRs`. On EKS with the VPC CNI
  node-agent cannot detect the pod and service ranges: set the VPC range, plus the service
  range if it lies outside the VPC.

node-agent's NetworkPolicy (with `createEgressRules`) allows TCP `sandboxGateway.healthPort`.
