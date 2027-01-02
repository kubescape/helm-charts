# Sandbox gateway DaemonSet

`capabilities.sandboxGateway: enable` deploys the per-node egress gateway of the
SandboxPolicy `http` section, the operator wiring it depends on (the trust webhook and the
intermediate signing endpoint), and the gateway inputs of node-agent. It is experimental.

It needs:

- the SandboxPolicy CRDs (`templates/sandbox-policy-crds/`);
- `capabilities.operator: enable`: the operator serves the trust webhook and signs each node
  controller's intermediate CA;
- an operator image with the gateway issuer and trust webhook: `operator.image.tag` newer than
  v0.2.279, as the chart default v0.2.342 is. A release tag up to v0.2.279 fails rendering;
  a non-release tag (a dev build) is accepted;
- `capabilities.admissionController: enable` with `certificates.strategy: template`:
  the operator's admission server serves the trust webhook with its certificate, and the
  `initContainer` strategy patches the caBundle of the validating webhook only;
- Kubernetes 1.30 or later (the native `sleep` preStop action);
- Linux 5.19 or later on the gateway nodes (or a kernel with that change backported) where
  `kernel.unprivileged_bpf_disabled` is non-zero, the default on most distributions: up to 5.18
  the kernel refuses every `bpf(2)` command to a process without `CAP_BPF` in effect, opening a
  pin read-only included, so the processor exits with "operation not permitted". EKS Amazon
  Linux 2023 kernels are 6.1 or later. With the handoff off, `net.ipv4.tcp_migrate_req`, which
  node-agent sets (see "Upgrades that drain"), needs 5.14; on an older kernel node-agent reports
  it and upgrades reset queued connections;
- tags for the node controller, processor and drain helper images
  (`sandboxGateway.*.image.tag`); the chart defaults to sandbox-gateway v0.2.0. The handoff
  (`sandboxGateway.handoffPort`, off by default) needs node controller and drain helper images
  newer than v0.1.0, a node-agent newer than v0.3.487 and an operator newer than v0.2.307; the
  chart defaults (v0.2.0, node-agent v0.3.569, operator v0.2.342) meet this;
- a memory limit on the Envoy container (`sandboxGateway.envoy.resources.limits.memory`);
- for the redirect itself, `nodeAgent.sandboxPolicy.enabled` and a node-agent release that
  reads the `sandboxPolicyGateway*` keys, including `sandboxPolicyGatewayProcessorGID` (an older
  one leaves its pins root's and the processor exits with "permission denied").

The chart judges node-agent's tag (`nodeAgent.sandboxPolicy.image` and `controlRoot` required before v0.3.389,
`startupTaint` needing v0.3.426) for any repository, so a mirror of an old release is still refused. A build
versioned on its own line (a private `v0.0.x` tag) sets `nodeAgent.sandboxPolicy.privateBuild: true` to skip those
comparisons.

Rendering fails with a message naming the setting when the operator, operator image, admission
controller, certificate strategy, Kubernetes version, image tag (a null tag counts as missing)
Envoy memory limit or handoff image requirement is not met (a tag that is not a plain
`vX.Y.Z` release is not checked), when the four ports are not distinct
port numbers, or when
`sandboxGateway.captureConfig.reportReceiverUrl` is set and is not `https`.

## The DaemonSet

One pod per node on the host network, under the `sandboxGateway.name` service account:

| Container | User | Role |
|---|---|---|
| `envoy` | 101:101 (the image's) | Listener `sandboxGateway.listenerPort` (18443) and health listener `sandboxGateway.healthPort` (18444), or the handoff pair (18445, 18446), both from the node controller over delta ADS |
| `node-controller` | 65532 | Listeners, a leaf certificate for each SNI, the node's intermediate from the operator, the capture config download, the node's `SandboxGatewayNodeStatus` |
| `processor` | 65532 | Envoy's external processor; opens node-agent's `conns` and `bindings` maps read-only |

- `/run/kubescape-sandbox` in the pod holds the sockets of Envoy, the node controller and the
  processor. With the handoff it is a pod-private emptyDir, so two pod generations never share or
  remove each other's sockets; without it, it is the hostPath both generations share on
  `listenerPort` (see "Upgrades that drain"). The `dirs` init container makes it owner 65532, group 101, mode 0750. The node
  controller and the processor run with `SANDBOX_GATEWAY_SOCKET_GID=101` and
  `supplementalGroups: [101]`, so their sockets (0660) are Envoy's group.
- node-agent's directory, the hostPath `/run/kubescape-sandbox` (`DirectoryOrCreate`), is
  mounted read-only at `/run/kubescape-sandbox-node` in the processor (its lookup socket,
  `--lookup-socket`).
- node-agent's `active-port` (the listener port its redirect uses) is in a directory of its own,
  the hostPath `/run/kubescape-sandbox-handoff` (root's, 0755), mounted read-only in the processor
  and the `handoff-ports` init container. No gateway pod keeps sockets there, so only node-agent
  writes it, also while a shared-port gateway owns `/run/kubescape-sandbox`.
- Envoy's admin socket and its rendered bootstrap are in a pod-private emptyDir
  (`/run/sandbox-gateway`), never in the shared directory.
- Only the processor mounts node-agent's redirect pin directory,
  `/sys/fs/bpf/kubescape-sandbox/http` (`hostPath` type `Directory`, so the pod waits for
  node-agent to create it), read-only at `/sandbox-bpf` (`--maps-dir=/sandbox-bpf`); the host
  bpffs root is 0700 and holds node-agent's other pins. node-agent's config gets
  `sandboxPolicyGatewayProcessorGID: 65532`, the processor's `runAsGroup` (both from the
  `sandboxGateway.processorGID` helper): node-agent gives that group search on the directory,
  read on `conns` and `bindings` (every other pin stays 0600) and the lookup socket. The kernel
  asks no capability to open a pin read-only (since Linux 5.19,
  `kernel.unprivileged_bpf_disabled` refuses only map creation and program loading), but the
  runtime's default seccomp profile allows `bpf(2)` only with `CAP_BPF` or `CAP_SYS_ADMIN` in
  the bounding set. So the processor adds `BPF`. It runs as 65532 with
  `allowPrivilegeEscalation: false` and the image has no file capabilities, so `CAP_BPF` is never
  in effect: runtimes set no ambient capabilities. A file capability would raise it, even with
  `no_new_privs`, because the runtime puts an added capability in the permitted set too; even then
  it reaches only the two maps, and node-agent makes `bindings` read-only to programs as well
  (see node-agent's docs/features/sandbox-http-gateway-redirect.md, "Capabilities").
- No container, init containers included, is privileged or holds `NET_RAW`, `NET_ADMIN`,
  `SYS_ADMIN`, `SYS_MODULE`, or `BPF` other than bounding-only as above: node-agent counts the
  gateway as down while one could (its outbound limit on the gateway pod sits on the cgroup
  socket hooks, and an init container ran before the limit was attached). The same goes for a
  container that mounts the host bpffs without an explicit non-root user and
  `allowPrivilegeEscalation: false`. The `dirs` init container keeps only `CHOWN` and `FOWNER`.
  `netnsUpstream.enabled` adds no capability to the gateway: node-agent's connector holds it.
- Seccomp: `RuntimeDefault` without `netnsUpstream`. With it, the pod runs on the `Localhost`
  profile `kubescape.io/sandbox-gateway.json` and the processor on
  `kubescape.io/sandbox-gateway-bpf.json`. node-agent writes both to the kubelet's seccomp
  directory when its redirect starts: the runtime default for that bounding set (none, and
  `CAP_BPF`) with only the native architecture. The runtime default also allows 32-bit system
  calls (`int 0x80` on amd64), and a 32-bit `setsockopt` skips node-agent's setsockopt guard. The
  kubelet starts the containers only once the files exist, and node-agent counts the gateway as
  down while a container runs on another profile (node-agent's
  docs/features/sandbox-http-gateway-redirect.md, "32-bit system calls").
- Debug servers are off (`--debug-addr=`). No container declares a port and no Service exposes
  the pod.
- Every init container has `sandboxGateway.initContainers.resources` and a read-only root
  filesystem.
- Pods get `additionalAnnotations`. The priority class is `sandboxGateway.priorityClassName`,
  else `kubescape-critical` when `configurations.priorityClass.enabled`, else
  `customScheduling.priorityClassName`, like node-agent. An empty `sandboxGateway.nodeSelector`,
  `tolerations` or `affinity` falls back to node-agent's (`nodeAgent.*`), then to the
  `customScheduling` one, as node-agent's own does, so the gateway runs on every node node-agent
  runs on, not only where `customScheduling` places the control plane. All three default to
  empty. Of an inherited affinity only `nodeAffinity` is kept: a `podAffinity` or
  `podAntiAffinity` written for node-agent (say, one node-agent per hostname) could keep the
  gateway off node-agent's own node. A `sandboxGateway.affinity` is used as set. With
  node-agent's autoscaler or per-group DaemonSets the gateway takes `nodeAgent.nodeSelector` and
  `nodeAgent.affinity`, not each group's, so it can land where no node-agent runs: nothing is
  redirected to it there. With the start gate's
  `startupTaint`, the gateway tolerates that taint too, like node-agent.

### Envoy

The ConfigMap `<sandboxGateway.name>-envoy-<hash>`, mounted at `/etc/envoy`, holds the bootstrap
(`assets/sandbox-gateway-envoy.yaml`) and `run-envoy.sh` (`assets/sandbox-gateway-run-envoy.sh`),
copies of `deploy/envoy/` in kubescape/sandbox-gateway. Its name carries the first 10 hex digits of
their sha256, so each pod generation mounts its own copy: during a rollout or rollback, a container
of a pod from the other generation that restarts runs the script its image and mounts were rendered
for, never the newer one projected into a shared ConfigMap. Helm deletes the previous generation's
ConfigMap on the upgrade; a running pod keeps what the kubelet already projected (a deleted
ConfigMap is not re-projected), so its containers still restart in place with it. A previous
pod whose sandbox is recreated (a node reboot mid-rollout) cannot set up the volume again and
does not start; the node's new gateway pod, already there, takes over once its Envoy starts. A chart release that
changes either file rolls every gateway once (the surge rollout above), netns upstream on or off. Envoy is started with
`sh /etc/envoy/run-envoy.sh`: the script reads the container's memory limit from its cgroup,
writes the bootstrap with the overload manager's `max_heap_size_bytes` at 80% of it to
`/run/sandbox-gateway/envoy.yaml`, and execs Envoy on that. Without a memory limit it refuses to
start, so the chart refuses to render without one. Near the heap limit Envoy sheds new requests
with a 503; the health listener bypasses the overload manager, so node-agent keeps the redirect.

The HTTP chains' access log goes to the node controller over the bootstrap's `access_log` cluster
(HTTP/2, `/run/kubescape-sandbox/access-log.sock`, the node controller's default listen address),
and each server name logged is kept from idle release. Keep the bootstrap and the node controller
image in step: without the cluster no entries arrive, and busy names are released as idle. The
chart leaves the flush interval and idle time at the node controller's defaults (see its
`docs/features/node-controller.md`, "The access log").

The upstream clusters carry the protocol fixes the node controller's routes rely on. `orig_dst`
and `orig_dst_netns` speak the client's protocol upstream, so gRPC over h2c stays HTTP/2 and keeps
its `grpc-status` trailer. `orig_dst_tls_h1` and `orig_dst_tls_netns_h1` are the TLS clusters with
HTTP/1.1 only: the node controller sends WebSocket upgrades on the TLS chains there, since an
upgrade over h2 fails with a 502 against servers without extended CONNECT. A node controller that
routes upgrades to them needs this bootstrap; with an older one, those upgrades get a 503. An
older node controller leaves the new clusters unused, so TLS upgrades to an h2 server still get
the 502 until the node controller image is updated too; the h2c fix needs only the bootstrap.
The TLS clusters offer P-384 after Envoy's default curves: over TLS 1.2 BoringSSL refuses a
server key on a curve the client did not offer (`BAD_ECC_CERT`, a 503 for every site with a
P-384 leaf).

### Upgrades that drain

A plain DaemonSet rollout stops the old pod before the new one listens, which node-agent's
health gate sees as a gateway outage. The chart rolls with `maxSurge: 1, maxUnavailable: 0`
and, with `handoffPort` and `handoffHealthPort` set (18445, 18446; off by default until
releases with the handoff are the chart's defaults), a blue/green handoff between two port
pairs: `listenerPort`/`healthPort` (18443, 18444) and `handoffPort`/`handoffHealthPort`.

1. The new pod starts beside the old one. Its `handoff-ports` init container (`drainctl color`)
   reads node-agent's `active-port`, the listener port the redirect uses, and takes the other
   pair, once per pod (`ports.json` in the pod's socket directory, with the pod's UID from the
   downward API). The node controller builds
   the listeners on that pair (`--ports-file`). No container declares a `containerPort` or
   `hostPort`, or the scheduler would refuse the second pod. Envoy runs with
   `--disable-hot-restart`, whose abstract socket would collide on the host network.
2. node-agent probes both health ports. Once the new pod has been healthy for the gate's
   `healthyFor` (10 s) and is newer than the old one (its `startedAt` on `/healthz/certs`), and
   node-agent has its outbound limit on that pod (by its UID), node-agent writes the new port
   into its redirect map, then `active-port`. New connections go to the new pod; open ones stay
   on the old one, whose original-destination lookups node-agent keeps answering.
3. The new pod is Ready (the processor's `drainctl ready`, every 2 s with a 1 s timeout) when its
   own Envoy reports `/ready` and two active listeners over its admin socket, and `active-port`
   names its listener. An HTTP probe of a node port could be answered by the other pod.
4. Only then does the DaemonSet controller stop the old pod. Its Envoy's preStop
   (`drainctl drain -wait <drain>s`) stops its listeners at once (`--drain-strategy immediate`)
   and serves open streams for `sandboxGateway.drainSeconds` (30). The node controller and the
   processor stay up for drain + 3 s (`preStop: sleep`). `terminationGracePeriodSeconds` is
   drain + 15.

No new connection reaches a closing listener, so no host sysctl is needed. If node-agent is
down, the redirect does not move: the new pod stays unready, the old one keeps serving, and the
rollout waits on that node until node-agent is back. On meshed pods the trust webhook excludes
both listener ports from the sidecar; meshed pods are recreated before the redirect can move to
`handoffPort`, as "On, step one" below describes, not after.

With `handoffPort` and `handoffHealthPort` 0 the two pods share `listenerPort` with
`SO_REUSEPORT` instead, and node-agent sets `net.ipv4.tcp_migrate_req=1` in the node's network
namespace each time its redirect starts, so connections queued on the old Envoy's sockets move
to the new one instead of being reset. A kernel without the key (before 5.14) is reported by
node-agent.

Turning the handoff on or off takes two upgrades each, with node-agent, operator, node controller
and drain helper images that carry the handoff throughout:

- **On, step one:** set `sandboxGateway.trustWebhook.handoffPort` to the handoff port (18445). The
  operator restarts with the new config, and with no operator pod serving, the webhook
  (`failurePolicy: Ignore`) admits pods unprepared. So wait for its rollout (`kubectl -n <release
  namespace> rollout status deployment/<operator.name>`, `operator` by default), then recreate the
  meshed sandboxed pods (a rollout restart of their owners; a container restart does not run
  admission again), and check that each one's `traffic.sidecar.istio.io/excludeOutboundPorts` or
  `config.linkerd.io/skip-outbound-ports` lists 18445, so every sidecar excludes the port before
  the redirect can move there.
  Rendering refuses the handoff until this value equals `handoffPort`.
- **On, step two:** set `handoffPort` and `handoffHealthPort` (18445, 18446). If node-agent rolls
  first, it writes `active-port` and the next gateway pod takes the other pair: a handoff. If the
  gateway rolls first, there is no `active-port` yet, so the new pod takes pair A beside the old one
  and is Ready on Envoy alone: that rollout is still the shared-port upgrade (node-agent, still in
  shared mode, has set `tcp_migrate_req`), and the next one is a handoff.
- **Off, step one:** set `handoffPort` and `handoffHealthPort` to 0. Keep the images (node-agent
  with the handoff moves the redirect back; v0.3.474 and older cannot), keep
  `trustWebhook.handoffPort`, and with node-agent egress rules (`createEgressRules`) set
  `sandboxGateway.drainingHealthPort` to the old `handoffHealthPort`, which node-agent keeps
  probing. A shared-port pod's readiness also runs `drainctl ready -active ... -listener-port
  <listenerPort>`: it is not Ready while `active-port` names another port. If the redirect is on
  `handoffPort` when the gateway rolls, the new pod on `listenerPort` stays unready and the old
  one keeps serving. node-agent started with the handoff off keeps the redirect on the port its
  pinned map holds, probes that pod on the health port it kept, and moves the redirect back to
  `listenerPort` once the new pod is healthy and a refresh lists it, by the UID its node
  controller reports (`POD_UID`), with its outbound limit attached. Then it writes `active-port`
  and the new pod turns Ready.
- **Off, step two:** only once every node's redirect is back on `listenerPort` (every gateway pod
  Ready on it), clear `trustWebhook.handoffPort` and `drainingHealthPort`, and change images if
  you need to. Do not do this in the same upgrade as step one, and do not `helm rollback` across
  the handoff while a node still redirects to `handoffPort`: a node-agent without the handoff
  writes `listenerPort` to its map at once, so the pod still on `handoffPort` gets no new
  connections, and it never removes `active-port`, so a new drainctl keeps the new pod unready.
  A v0.1.0 drainctl skips the redirect check, and a v0.1.0 node controller reports no UID, so
  node-agent never moves back.

The shared-port readiness check runs with a drain helper whose version the chart can read and is
newer than v0.1.0 (the default repository and a `vX.Y.Z` tag, a `-suffix` or `@sha256:` digest
dropped). For a tag it cannot read (a mirror, a dev build) it is off unless
`sandboxGateway.drainHelper.checksRedirect` is true; false turns it off for any tag. During
"Off, step one" the check must run: a readable release newer than v0.1.0 with `checksRedirect`
unset, or `checksRedirect: true` for any other capable build, never `false`.

Without the handoff, both gateway pods share `listenerPort`, and they share the socket directory
too (the hostPath `/run/kubescape-sandbox`, as before the handoff): the old processor answers the
new Envoy until the new processor listens. With the handoff each pod's sockets are its own.

The handoff's release checks judge only images from the default repositories with a tag of the
form `vX.Y.Z`, read without a `-suffix` (`v0.3.487-rc1` is v0.3.487) and before any
`@sha256:<digest>` (pin a digest only to a build of that version). Any other `nodeAgent.image` or
`operator.image` (a dev build, a mirror, another repository) must come from a build with the
handoff (node-agent
moves the redirect between the pairs, the operator excludes `handoffPort` from mesh sidecars). A
node-agent build without it leaves the new gateway pod unready, so a surge rollout stalls rather
than dropping traffic.

A stream longer than the drain time is cut at the deadline. With `maxSurge: 1` nodes roll one
at a time, about drain + 15 s each.

The surge pod needs a free slot on its node, CPU and the pods-per-node limit both. On a full
node the default `kubescape-critical` class (`PreemptLowerPriority`) lets the scheduler evict a
lower-priority pod for it, once per upgrade on each full node. A class that cannot preempt
(`preemptionPolicy: Never`, or no class) leaves the surge pod `Pending`: the old pod keeps
serving, but the rollout stops at that node until room appears. Deleting the old pod by hand
frees the slot but opens the same fail-open window as the in-place rollout below, so in enforce
free capacity instead. The escape hatch is `sandboxGateway.updateStrategy` `maxSurge: 0, maxUnavailable: 1`:
each pod is replaced in place and needs no slot, but the node's gateway is down while the new
pod starts, so node-agent's gate fails open there and reports it. That is acceptable in audit
only: a drain without that window is the condition for enforce and for offering `deny`.
Rendering fails when both values are 0.

`drainctl` is a small static binary copied into an emptyDir by the `drain-helper` init
container (`sandboxGateway.drainHelper.image`); the Envoy image has no HTTP client.

### The listener port in the conns key

During a handoff a pod can reach both listeners (18443 and 18445) from one source port, so a
node-agent release after this chart's processor adds the listener port to the `conns` key (20
bytes instead of 18). The processor learns its own listener port from the chart:
`--listener-port` (`sandboxGateway.listenerPort`), and with the handoff `--ports-file` on the pod's color
(`/run/kubescape-sandbox/ports.json`, written by the `handoff-ports` init container). It reads
both key sizes and follows a map node-agent pins again. The flags are passed only to a processor
that takes them (`sandboxGateway.processor.knowsListener`: unset, a release newer than v0.1.0
from the default repository).

Upgrade order: roll out a processor that reads both layouts on every cluster first, then the
node-agent release that switches the key. A node-agent with the 20-byte key beside an older
processor fails every redirected request (`connection_table_error`) until the processor is
upgraded.

### Certificates

The node controller gets its intermediate CA from the operator
(`--issuer-url=https://<operator.name>.<namespace>.svc:<sandboxGateway.issuer.port>`, 8446):

- a projected service-account token with audience `sandbox-gateway.kubescape.io`, bound to the
  pod, at `/var/run/secrets/sandbox-gateway/token`, mounted on the node controller only;
- the operator's ConfigMap `sandbox-gateway-trust` (`ca.crt`, `rotation.json`) mounted whole
  at `/etc/sandbox-gateway/trust`, so the kubelet keeps it current. It is `optional`: the
  operator writes it once its CA is ready, and the pod starts before that;
- `NODE_NAME` from the downward API.

The operator signs only for a pod of the DaemonSet `sandboxGateway.name` running as the
service account `sandboxGateway.name`, for that pod's own node. The ConfigMap name is fixed:
node-agent and the operator both use `sandbox-gateway-trust`.
`sandboxGateway.trustWebhook.bundleConfigMap` names the bundle ConfigMap in workload
namespaces only.

### Capture config

With `sandboxGateway.captureConfig.reportReceiverUrl` (https only), the node controller
downloads the capture config every `captureConfig.interval` (5m) and writes it to an emptyDir
at `/run/sandbox-gateway-capture`, which the processor mounts read-only and reads with
`--capture-config=/run/sandbox-gateway-capture/config.json`. The node controller reads the
cluster name from `clusterData.json` (the `global.cloudConfig` ConfigMap, at `/etc/config`)
and the account and access key from the cloud secret (at `/etc/credentials`); both are mounted
as directories, not `subPath`, so a rotated key reaches the file. Empty URL: no download, no
mounts, and the processor records nothing. This needs a sandbox-gateway release with the
capture config download.

The processor also gets `ACCOUNT_ID` from the cloud secret (`optional`), the tenant on each
exported record, `CLUSTER_NAME` (`clusterName`), and sheds inference requests past `sandboxGateway.maxPodRequests` (64) in
flight per pod or `sandboxGateway.maxNodeRequests` (1024) on the node with the provider's own
overload error.

### Uploads (ARMO processor)

The ARMO processor build uploads captures over OTLP gRPC to `OTEL_EVENTS_EXPORTER_ENDPOINT`,
the same variables node-agent reads. The chart copies every `OTEL_EVENTS_*` entry of
`nodeAgent.env` into the processor's env, then adds `sandboxGateway.processor.env`, whose
entries win by name (for example `GATEWAY_CAPTURE_MAX_TRANSACTIONS_PER_HOUR`). When the result
sets `OTEL_EVENTS_EXPORTER_ENDPOINT`, the processor also mounts the cloud secret at
`/etc/credentials` (its account and access key go on each upload); without it the processor
gets no mount, and the ARMO build logs its captures instead of uploading. The open processor
reads none of these. To look up the pod behind a capture (UID and labels), the ARMO processor
does a `get` on pods, which the cluster role grants.

### Upstream from the pod's network namespace

`sandboxGateway.netnsUpstream.enabled` (off by default; it needs `nodeAgent.sandboxPolicy.enabled`)
makes every upstream connection leave from inside the source pod's network namespace, so
destinations see the pod's address and the pod's NetworkPolicies apply to what the gateway
forwards. Envoy holds no capability for it: a `netns-connector` container in node-agent's
DaemonSet opens each upstream socket in the pod's namespace, only for a live redirected
connection and only to its original destination, and hands it to Envoy over a unix socket.
It needs a node-agent image with `netns-connector` and a gateway Envoy image with the netns shim
(both from SUB-10693). With it on, the chart sets together:

- node controller: `--netns-upstream` and `--netns-link-dir=/run/kubescape-sandbox/netns` (a
  virtual prefix the shim intercepts; Envoy never opens it);
- Envoy: `SANDBOX_GATEWAY_NETNS_UPSTREAM=true` (`run-envoy.sh` then loads the shim with
  `LD_PRELOAD`), still uid 101 with `capabilities: {drop: [ALL]}` and
  `allowPrivilegeEscalation: false`; the connector's socket directory
  `/run/kubescape-sandbox-connector` read-only (a root-owned hostPath, so Envoy cannot replace the
  socket). The custom gateway Envoy image is required, so rendering fails with the stock
  `envoyproxy/envoy` image;
- node-agent: `sandboxPolicyGatewayNetnsUpstream: true`, `sandboxPolicyGatewayNetnsLinkDir`,
  `sandboxPolicyGatewayNetnsConnectorContainer: netns-connector`, and the link directory mounted
  read-write as a plain hostPath; its privilege settings are untouched. Symlink links reach the
  connector without mount propagation (containerd and CRI-O create named namespaces).
  node-agent's bind-mount fallback, for runtimes without named namespaces, needs
  `Bidirectional` propagation, which the chart does not set: it is not supported and fails
  closed;
- the `netns-connector` container, from node-agent's image: root with `drop: [ALL]` and only
  `SYS_ADMIN` (`setns`), `SETUID` (`setfsuid`: the upstream sockets belong to uid 101),
  `SYS_PTRACE` (the pod's and the host's namespaces under `/proc`), `NET_ADMIN`
  (`BPF_PROG_QUERY` on its own cgroup) and `CHOWN` (the socket's group 101);
  `allowPrivilegeEscalation: false` and a read-only root. Mounts: the socket directory
  read-write, the link directory and `/var/run/netns` read-only with `HostToContainer`, the host
  bpffs and `/sys/fs/cgroup` read-only, and an empty directory over
  `/var/run/secrets/kubernetes.io/serviceaccount`, so node-agent's service account token is not
  mounted in it (it needs no Kubernetes API access; the pod's other containers keep theirs). That
  stops a plain read only: the connector runs as root with `SYS_PTRACE` in a host-PID pod (needed
  for the pods' namespaces), so a compromised connector can still reach node-agent's token, and
  other processes' files, through `/proc/<pid>/root`; it is as trusted as node-agent itself. It
  gets node-agent's SELinux type (`nodeAgent.seLinuxType`). Its
  readiness probe (`netns-connector -check`) passes once node-agent's guard is attached to its
  cgroup and pinned. `sandboxGateway.netnsUpstream.connector.resources`
  sets its resources, and its memory limit is required: every upstream socket's kernel buffers
  are charged to the connector, not to Envoy (default 512Mi).

Rendering fails with the stock Envoy image, with a node-agent tag older than v0.3.488
(before `netns-connector`) from any repository, a mirror of a kubescape release included, without
`nodeAgent.sandboxPolicy.enabled` (node-agent would never guard the connector), and when no
enabled capability deploys node-agent (nothing would run the connector); a build versioned on its own
line opts out with `nodeAgent.sandboxPolicy.privateBuild` (the same opt-out as node-agent's
other version minimums). The minimum follows the node-agent release that carries the connector.

Rollout: turning it on takes one chart upgrade, which rolls node-agent (with the connector) and the
gateway together, and nothing has to order them. Turning it off takes two upgrades (below):

- Turning it on: a new gateway pod's Envoy starts only once its node's connector serves
  (`run-envoy.sh` waits on `netns-connector-check`, which asks the connector over its socket), so
  the pod is not ready before, and the surge rollout (`maxSurge: 1`, `maxUnavailable: 0`) keeps
  the previous gateway serving until then. node-agent counts the gateway up while the connector
  comes up (a 2-minute grace), so nothing goes direct during the switch.
- node-agent replaced later (its DaemonSet has no surge): the connector restarts with it. For those
  seconds the gateway's new netns connections fail closed, never from the node's address and never
  direct; established ones keep their sockets. node-agent keeps counting the gateway up for the
  same grace.
- A connector that stays missing or unguarded past the grace counts the node's gateway as down,
  and the policy's `onUnavailable` applies as for any gateway outage (`allow` pods go direct,
  `deny` pods fail). With `maxSurge: 0` (the escape hatch) a node has no gateway while the new
  pod waits for the connector.
- **Off, step one:** set `netnsUpstream.enabled: false` and `netnsUpstream.keepConnector: true`.
  The gateway pods roll off the netns shim (each new pod needs no connector and is ready at once),
  while node-agent keeps the connector and its netns keys, so a gateway pod that still has the shim
  keeps working on every node.
- **Off, step two:** only once every gateway pod has rolled (no pod of the DaemonSet still runs
  `--netns-upstream`), set `keepConnector: false`. node-agent then drops the connector. Do not do
  this in the same upgrade as step one.
- Off in one upgrade (`enabled: false` without `keepConnector`), and a `helm rollback` to a release
  before the option: the two DaemonSets roll out separately. On a node where node-agent is replaced
  first, the old gateway pod still has the shim but no connector, so its new netns connections fail
  closed (never direct) until the gateway rollout reaches that node, one node at a time. node-agent
  does not count the gateway down for this (with the option off it guards no connector), so the
  policy's `onUnavailable` does not apply: `allow` pods fail too in that window.

`run-envoy.sh` always passes `--disable-hot-restart`, so the chart does not pass it again.

Cilium: a pod with an egress NetworkPolicy needs a CiliumNetworkPolicy allowing
`toEntities: [host]` on the gateway `listenerPort`, and on `handoffPort` with the handoff,
since the redirect goes to the node address on whichever of the two the gateway uses. Sandboxed pods should drop `NET_RAW`: on CNIs without source-IP anti-spoofing, a pod holding it
could spoof a neighbour's IP and get its network namespace.

## Operator

When the capability is on, the operator gets:

- the `gateway-issuer` port (`sandboxGateway.issuer.port`) on its container and Service; the
  Service's existing port is named `trigger`, since a Service with two ports must name both;
- a `config.json` block `sandboxGateway`: `issuerPort`, `serviceAccount` and `daemonSet`
  (`sandboxGateway.name`), `serviceName` (`operator.name`), and `trustWebhook`
  (`bundleConfigMap`, `bundleKey`, `initImage` defaulting to the operator image,
  `nssInitImage`, `gatewayPort` = `sandboxGateway.listenerPort`);
- an ingress rule for the issuer port in its NetworkPolicy. The gateway pods use the host
  network, so a pod selector does not match them; the rule admits any source unless
  `sandboxGateway.issuer.networkPolicy.ingressFrom` lists the node CIDRs. Each request that
  passes the operator's rate limits costs a TokenReview.

## RBAC

The gateway's cluster role (`sandboxGateway.name`):

| Resource | Verbs | For |
|---|---|---|
| `sandboxgatewaynodestatuses` | `get`, `create` | the node controller's status object |
| `sandboxgatewaynodestatuses/status` | `update` | same |
| `sandboxpolicies`, `clustersandboxpolicies` | `get`, `list`, `watch` | the processor's and the node view's informers |
| `pods`, `namespaces` | `list`, `watch` | the node view (pods by `spec.nodeName` field selector) |
| `pods` | `get` | the ARMO processor's lookup of the pod behind a capture |
| `nodes` | `get` | the status object's owner reference |

The operator gets:

| Resource | Verbs | Scope | For |
|---|---|---|---|
| `sandboxpolicies`, `clustersandboxpolicies` | `get`, `list`, `watch` | cluster | the trust webhook |
| ConfigMap `sandboxGateway.trustWebhook.bundleConfigMap` | `get`, `list`, `watch`, `update` | cluster, by name | the bundle sync |
| `configmaps` | `create` | cluster | the bundle sync creates a missing bundle |
| `tokenreviews` | `create` | cluster | checking the node controller's token |
| Secret `sandbox-gateway-root-ca` | `get`, `update` | release namespace, by name | the root CA |
| `secrets` | `create` | release namespace | the first root |

The operator's existing roles already cover the rest: ConfigMaps in its namespace (the trust
ConfigMap), and `get` on pods and DaemonSets.

node-agent gets:

- a Role in the release namespace: `get`, `watch` on the ConfigMap `sandbox-gateway-trust` by
  name (node-agent reads the rotation state with a `get`);
- a Role in `default`: `get` on the Service `kubernetes` and `list` on EndpointSlices, for the
  `kubernetes-api` bypass keyword;
- a Role in `kube-system`: `list` on Services and EndpointSlices, for the cluster DNS service
  behind bypass names.

With `nodeAgent.sandboxPolicy.enabled`, gateway or not, node-agent's cluster role also lists
`networking.k8s.io` `servicecidrs`: the `network` section reads the service ranges for its
`clusterInternal` class, and a refused list is not covered by the `kubeadm-config` fallback.

node-agent's existing cluster role already reads every ConfigMap and Service in the cluster, so
these Roles do not narrow what node-agent can read; they keep the gateway's needs working if
that rule is narrowed.

## Trust webhook

A `MutatingWebhookConfiguration` named
`0-<kubescape-admission-webhook>-<namespace>-sandbox-gateway-trust`, webhook
`sandbox-gateway-trust.kubescape.io`, on pod `CREATE`, calling the `kubescape-admission-webhook`
Service at `/mutate/sandbox-gateway-trust` with the same port and caBundle as the validating
webhook. The API server calls mutating configurations in name order, and the `0-` prefix sorts
it before `istio-sidecar-injector*` and `linkerd-proxy-injector-webhook-config`, which read the
annotations it sets; `reinvocationPolicy: IfNeeded` covers an injector that runs first anyway.
`failurePolicy: Ignore`: a pod the webhook did not prepare is left unbound by node-agent and
goes direct. The release namespace and `kube-system` are excluded. `sideEffects: NoneOnDryRun`:
an operator with kubescape/operator#733 (v0.2.342, the chart's default tag, or later) prepares each pod with the sandbox label `kubescape.io/sandbox: "true"`,
except a pod on the host network. For the first such pod of a namespace it writes the trust
bundle ConfigMap during admission, never in a dry run. An older operator prepares only the pods
that a policy with an `http` section selects, and writes no bundle at admission; the setting is
true for it too. The operator's ClusterRole already grants create on ConfigMaps and update on
the bundle's name in every namespace.

### Kubernetes API calls from sandboxed pods

The operator (v0.2.342 and later) prepares pods by the sandbox label. node-agent then binds every
prepared pod that an active (not `off`) policy selects to the gateway, also when the policy has no
`http` rule and in audit mode; a labeled pod with no policy still goes direct. Binding without an
`http` rule needs node-agent v0.3.569 and sandbox-gateway v0.2.0 too, not only the operator.
A bound pod that calls the Kubernetes API with its service-account CA (kubectl, client-go,
operators) gets an x509 error, because the gateway's certificate does not chain to that CA. Give such pods the bypass:

```yaml
sandbox.kubescape.io/gateway-bypass: "kubernetes-api"
```

Put it on the pod template, for future pods, and on running pods (`kubectl annotate pod`), where
node-agent applies it live. A short error is still possible at bind time, because the pod is bound
before its bypass entries are written.

## node-agent keys

With `nodeAgent.sandboxPolicy.enabled` too, node-agent's config gets
`sandboxPolicyGatewayEnabled`, the two ports, the handoff ports
(`sandboxPolicyGatewayHandoffPort`, `sandboxPolicyGatewayHandoffHealthPort`, when set),
`sandboxPolicyGatewayTrustNamespace`, the gate
timers (`sandboxPolicyGatewayProbeInterval`, `ProbeTimeout`, `HealthyFor`,
`CertificateMargin`), and the outbound limit node-agent puts on the gateway pods (a
NetworkPolicy does not apply to host-network pods):

- `sandboxPolicyGatewayProxyNamespace` and `sandboxPolicyGatewayProxyPodSelector`
  (`app.kubernetes.io/component=<sandboxGateway.name>,app.kubernetes.io/instance=<release>`,
  the DaemonSet's pod labels);
- `sandboxPolicyGatewayProxyDeniedCIDRs` from `outboundLimit.deniedCIDRs`: ranges added to the
  default deny set (loopback, link-local, cloud metadata). Pod, service, node and public
  addresses are reachable by default, since node-agent redirects all TCP of a bound pod,
  in-cluster traffic included;
- `sandboxPolicyGatewayProxyAllowedDestinations` from `outboundLimit.allowedDestinations`:
  exceptions inside the denied ranges, such as NodeLocal DNSCache (`169.254.20.10:53`).

With `sandboxGateway.ipv6.enabled`, node-agent's config also gets `sandboxPolicyGatewayIPv6: true`.
node-agent then redirects a bound pod's real IPv6 destinations to the gateway's IPv6 listener: the
node's first InternalIP of the IPv6 family that is not link-local, on `listenerPort`. Envoy already
listens on `[::]` when the node has IPv6, so the gateway needs no other setting. Off (the default),
node-agent refuses real IPv6 from bound pods with EPERM, and clients fall back to IPv4. Turn it on
for dual-stack nodes. node-agent still needs the node's IPv4 InternalIP to start the gateway, so
IPv6-only nodes are not supported, and the IPv6 redirect needs an IPv6 InternalIP that is not
link-local.

With the capability on, a `sandboxPolicyGateway*` key in `nodeAgent.config.extra` fails
rendering, since the chart writes those keys itself.

node-agent's NetworkPolicy (with `createEgressRules`) allows TCP `sandboxGateway.healthPort`,
and `sandboxGateway.handoffHealthPort` with the handoff.

node-agent probes the gateway every 500 ms with a 400 ms timeout. In the dev E2E, node-agent at
the autoscaler's 5% CPU limit (200m on a 4-CPU node) was throttled in 96% of CFS periods, missed
probes, and the gate flapped open, sending connections direct. So with sandbox policy or the
gateway on, the chart raises node-agent's default CPU limit (not its request):
`nodeAgent.resources.limits.cpu` `500m` to `1000m`, and in autoscaler mode
`nodeAgent.autoscaler.resourcePercentages.limitCPU` `5` to `25` (about 1 CPU on 4 CPUs, capped
by `maxResources.cpu`). Any other value is kept; an explicit `500m` or `5` cannot be told from
the default and is raised too. The operator clamps limits with the same
`minResources` as requests, so a fixed floor for the limit alone needs an operator change.
