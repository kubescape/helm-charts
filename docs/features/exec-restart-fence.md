# Exec restart fence: operator runbook

The exec restart fence keeps exec enforcement for Strict SandboxPolicy pods in
force while node-agent is not running on a node: during a restart, an upgrade,
a crash, or when it has been deleted. It is a small BPF program graph pinned in
the host bpffs (`/sys/fs/bpf/kubescape/fence-*`). When node-agent stops, the
graph is armed and denies every exec in the Strict pods it holds (EPERM). When
node-agent starts again, it adopts the graph and hands the pods back to the
policy engine. Because the fence outlives node-agent, removing it takes a
deliberate step: an authorized uninstall, a reboot, or break-glass.

This page puts the operator steps in order, from install to bringing a node
back. Details and edge cases live in:

- the chart [README](../../charts/kubescape-operator/README.md):
  "Changing the fence object (exec restart fence)" and "Uninstall";
- node-agent's [sandbox policy doc](https://github.com/kubescape/node-agent/blob/main/docs/features/sandbox-policy.md):
  "Node-local fence provisioning" and "Emergency removal of exec enforcement
  on a node (break-glass)";
- IG's [restart fence README](https://github.com/kubescape/inspektor-gadget/blob/main/gadgets/enforce_exec/restartfence/README.md):
  the kernel side and the exact `bpftool` commands.


## 1. Prerequisites

**Image.** The restart fence is part of the regular node-agent image from
**v0.3.395** on (`quay.io/kubescape/node-agent:v0.3.395@sha256:e2eaca0e3964c6f39b09b5cbef37a34ab61b5667f52dec0f699f93cf08ce27ed`,
amd64 and arm64). It stays dormant unless the chart turns it on:
`fenceRetirement.enabled` renders `EXEC_RESTART_FENCE=enabled` and the other
fence environment. A dormant node-agent never creates, adopts or arms a fence.
If it finds one left on its node, its exec policies report Ready False
`ExecFenceOrphaned`, except for a retired graph it can prove is this image's
(the tombstone an uninstall leaves until a reboot), which reports `Degraded`
`ExecFenceRetired` and keeps Ready. There is no separate fence
or gadget image: the fence object is a precompiled BPF ELF in
inspektor-gadget (`gadgets/enforce_exec/restartfence/bpf/fence_<arch>.elf`),
embedded with `go:embed` into both `node-agent` and IG's
`/usr/bin/fence-provision`, which ship in the same image and are built from
the same IG version. The chart's default `nodeAgent.image.tag` is v0.3.395;
with the fence on, pin it by digest: `nodeAgent.image.tag` must be
`<tag>@sha256:<digest>`.

**Storage.** node-agent waits for the chart's storage component. On a
cluster without a default StorageClass (for example plain EKS without the EBS
CSI driver), its volume claim never binds: install a CSI driver, or set
`configurations.persistence: disable`.

**Nodes.** Exec enforcement itself (the shared exec engine) and the fence
have separate requirements. On each node:

| Requirement | Check on the host | If missing |
|---|---|---|
| x86_64, or aarch64 with Linux 6.0 or later | `uname -m`, `uname -r` | no engine: Ready False `KernelNotQualified`, exec not enforced |
| readable vmlinux BTF | `test -r /sys/kernel/btf/vmlinux` | no engine: Ready False `KernelNotQualified` |
| BPF LSM active | `cat /sys/kernel/security/lsm` lists `bpf` | no engine: Ready False `SharedEngineUnavailable` |
| `ftrace_enabled=1`, no livepatch | `sysctl kernel.ftrace_enabled`; `ls /sys/kernel/livepatch` is empty | no engine: Ready False `SharedEngineUnavailable` |
| cgroup v2 | `stat -fc %T /sys/fs/cgroup` is `cgroup2fs` | not supported by sandbox policy |
| bpffs mounted at `/sys/fs/bpf` before node-agent starts | `stat -fc %T /sys/fs/bpf` is `bpf_fs` | engine runs, fence not opened: Ready False `ExecFenceOrphaned` until node-agent restarts with it mounted |

The fence object exists for amd64 and arm64, and the fence adds no
requirement beyond the engine's. Where the engine runs but provisioning
refuses the node as unsupported, exec policies are enforced while node-agent
runs, without restart protection (`Degraded` `ExecFenceUnavailable`). A
refusal over an existing graph it cannot use (for example `unadoptable-graph`
or `stale-record`) is different: exec policies report Ready False
`ExecFenceOrphaned`, and that graph can keep denying exec in Strict pods until
a reboot.

**Cluster and tooling.**

- Helm v3.22.1 or newer, run as the Helm CLI or a Helm-SDK controller. Do not
  install from rendered manifests (`helm template | kubectl apply`, Kustomize
  `helmCharts` without `skipHooks`). Argo CD and Flux may not run the
  `pre-delete` hook: deleting the application there counts as an uninstall
  without hooks, which leaves the fence armed (see 5).
- One release per cluster enables it: the `FenceRetirement` CRD is
  cluster-scoped.
- The render fails (safely) unless: `nodeAgent.image.tag` is digest-pinned
  (and, if it is a version tag, v0.3.395 or later), `fenceObjectSHA256` has at
  least one architecture entry, `ksNamespace` equals the
  release namespace, the release name is at most 50 characters,
  `nodeAgent.sandboxPolicy.fenceSelector` is off, and neither
  `nodeAgent.multipleDaemonSets` nor `nodeAgent.autoscaler` is used.
- Access rules, because write access to the release namespace is equivalent
  to admin for the uninstall lift:
  - grant no `edit` or `admin` (nor `create pods`, `create`/`update secrets`,
    `update configmaps`) in the release namespace to anyone who is not a
    cluster admin;
  - disable the autoupdater, or treat its ServiceAccount as cluster-admin;
  - treat the `operator` and `synchronizer` ServiceAccounts, and whoever
    drives them, as admin-equivalent.

## 2. Install

1. Get the fence object digest of the image for each node architecture you
   run: the `sha256sum` of `gadgets/enforce_exec/restartfence/bpf/fence_<arch>.elf`
   in the inspektor-gadget version the image's `go.mod` pins (the
   `kubescape/inspektor-gadget` replace). For v0.3.395 the digests are
   amd64 `6609d8ecb3d47049b948e7ee121e4091922662ad7a63656973429d07b7d9db89` and
   arm64 `e3465ef20fe684f42450da1937646c89eb17d0d762d31f1dc844199ac37811ce`.
2. Prepare break-glass now: an exclusion label in node-agent's affinity lets
   you keep node-agent off a single node later. Adding it after install
   changes the pod template and restarts node-agent on every node. Put the
   `DoesNotExist` entry in the **same** `matchExpressions` term as
   `kubernetes.io/os`; separate `nodeSelectorTerms` are ORed and would
   exclude nothing.
3. Install:

```yaml
nodeAgent:
  image:
    tag: v0.3.395@sha256:e2eaca0e3964c6f39b09b5cbef37a34ab61b5667f52dec0f699f93cf08ce27ed
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - key: kubernetes.io/os
                operator: In
                values: [linux]
              - key: <break-glass-label>
                operator: DoesNotExist
  sandboxPolicy:
    enabled: true
    fenceRetirement:
      enabled: true
      fenceObjectSHA256:   # one entry per node architecture (step 1)
        amd64: 6609d8ecb3d47049b948e7ee121e4091922662ad7a63656973429d07b7d9db89
        arm64: e3465ef20fe684f42450da1937646c89eb17d0d762d31f1dc844199ac37811ce
```

The chart then renders the `FenceRetirement` CRD, the uninstall hook and the
ConfigMap `<release>-fence-release`, which stores the release revision and
`fenceObjectSHA256`. Nothing is enrolled from the cluster: at every start,
node-agent provisions its own node's fence (step 3).

Turning `fenceRetirement` on for a release whose nodes still carry a fence
from an earlier install is not checked against that fence's object, and its
first upgrade after that, from a `<release>-fence-release` with no digest
stored, needs `acknowledgeNodeCycling` (see 4).

## 3. How it runs, and how to check it

At each start, node-agent runs `fence-provision` from its own image. The
command creates this boot's fence graph and a per-boot record
`/run/kubescape/fence-enrollment-v1/enrollment-<boot_id>.json` on the host
(`created`), or finds them (`no-op`), or refuses with a reason. node-agent
then adopts the graph. A refusal never blocks or restarts node-agent: the
outcome is logged and added to the exec-policy status, and exec policies are
then enforced without restart protection. A new node, and a node after a
reboot, provisions on its own at node-agent's first start; there is no
fleet-wide enrollment step. A node that still has the qualification-era
fleet enrollment directory `/etc/kubescape/fence-retirement` on the host is
refused (`fleet-managed`): remove or archive that directory, then reboot
the node, or replace it.

**What the fence does not cover: a new pod's first seconds.** The fence
holds Strict pods that node-agent has already bound to their policy. A pod
that has just started is not bound yet:

- An exec in roughly its first second, before node-agent has seen the
  container, is not checked and runs.
- From then until the policy is bound (the node's status shows
  `BindingPending`), every exec in the pod is denied, allowed commands
  included. In test runs this lasted from about 10 seconds to about 40.
- After that, the policy decides as usual.

A Strict workload that execs during startup can therefore see one unchecked
exec and then EPERM on commands its policy allows. Restarts, outages and
reboots of node-agent do not reopen this window for pods that are already
bound.

**Check a node.** A node is protected only when both checks below pass.

1. The provisioning outcome, in node-agent's log on that node (the success
   line is an Info message, so it is not printed when node-agent's log level
   is `warning` or higher):

   ```sh
   pod=$(kubectl get pods -n <release-namespace> -l app=node-agent \
     --field-selector spec.nodeName=<node>,status.phase=Running -o name)
   kubectl logs -n <release-namespace> "$pod" -c node-agent | grep 'exec fence'
   ```

   Expect `exec fence provisioned` with `outcome` `created` or `no-op` and the
   `objectSHA256` from 2.1. Anything else is a warning:
   - `exec fence provisioning refused`: read `outcome` and `reason`. With
     `objectSkew=true` the outcome can even be `created`: the command's fence
     object differs from node-agent's, and node-agent cannot adopt the graph.
   - `exec fence provisioning failed`: the command did not run or answer; the
     error says why.
   - `exec fence not provisioned or opened: the agent does not see the host
     bpffs`: see the bpffs row in 1.
2. The node's status for an **active** policy **with exec rules** (Off
   policies and policies without exec rules do not carry the fence reasons):

   ```sh
   kubectl get sandboxpolicynodestatuses -A -o json \
     | jq -r --arg n "<node>" '.items[] | select(.spec.nodeRef.name == $n)
         | "\(.metadata.namespace)/\(.metadata.name) lastReported=\(.status.lastReported): "
           + ([.status.conditions[]? | "\(.type)=\(.status) \(.reason)"] | join("; "))'
   ```

   Protected means: `Ready=True`, `lastReported` less than 15 minutes old
   (after a crash, the last report can still read Ready True for up to
   15 minutes), and no `ExecFenceUnavailable`, `ExecFenceRetired`,
   `ExecFenceOrphaned` or `More` (reasons are cut at 128 characters, with
   `More` at the end) in its reasons. `ExecFenceGCUnavailable` can appear with
   an adopted fence; it is about cleaning up pods that exited, not about
   protection.

   | Reason | Meaning |
   |---|---|
   | `Degraded` `ExecFenceUnavailable` | no fence (unsupported node, or not provisioned); exec policies enforced only while node-agent runs |
   | `Degraded` `ExecFenceRetired` | the fence was retired (uninstall or break-glass); see 7 |
   | Ready False `ExecFenceOrphaned` | a leftover graph that node-agent cannot adopt may still deny exec in Strict pods; reboot the node (or break-glass) |
   | `Degraded` `ExecFenceObjectMismatch` | the node's architecture entry in `fenceObjectSHA256` does not match the fence object in this node-agent image, so the upgrade guard did not protect this upgrade; set it to the image's digest. If only `fence-provision`'s object differs, the image itself is inconsistent: deploy an image whose binaries share one inspektor-gadget version |
   | Ready False `AgentStopping` / `AgentStoppingUnconfirmed` | node-agent stopped; its last report, nothing is checked while it is down |

3. Optional drill, on a test node only and after checks 1 and 2 pass, because
   it briefly denies every exec in that node's Strict pods: delete the
   node-agent pod on that node, and while the new one starts, `kubectl exec`
   an allowed command into a Strict pod there. It fails with
   `operation not permitted`. Wait until that policy's status for the node
   reports `Ready=True` again (not only the node-agent pod: it can turn Ready
   before enforcement has started); the same exec then succeeds.

## 4. Upgrade

An upgrade that keeps the same fence object needs nothing special. An upgrade
that **changes** the fence object makes every node's fence unadoptable: from
the moment the old node-agent stops on a node until that node reboots or is
replaced, every exec in its Strict pods is denied and exec policies report
`ExecFenceOrphaned`. The fence object is per architecture: the chart blocks
an upgrade that changes an architecture's `fenceObjectSHA256` entry unless
`fenceRetirement.acknowledgeNodeCycling.<arch>` equals the new digest, and
only that architecture's nodes need the roll.
Follow the 5-step node roll in the chart README, "Changing the fence object
(exec restart fence)". The guard does not run under `helm template`,
client-side `--dry-run`, Argo CD or `helm rollback`; use
`helm upgrade --dry-run=server` to test it.

Do not turn `fenceRetirement.enabled` off with `helm upgrade` while nodes
carry a fence: node-agent goes dormant and reports `ExecFenceOrphaned`
without removing it, the upgrade removes the CRD and the uninstall hook, and
a later uninstall leaves the fence armed. Uninstall with it enabled instead.

## 5. Uninstall

```sh
helm uninstall <release> -n <release-namespace> --timeout 360s
kubectl delete ns <release-namespace>     # only after the uninstall succeeded
```

The `pre-delete` hook creates the `FenceRetirement` `<release-namespace>.<release>`.
Each node-agent retires its node's fence and reports per node, and the hook
succeeds only when every node reports `Retired` or `NoGraph`. A retired fence
denies nothing; its graph stays pinned as a tombstone until a reboot.

- Keep `--timeout` at 360 s or more: the hook Job has a 300 s deadline.
- If the hook fails, the uninstall fails, but some nodes may already be
  retired. Read the per-node results before you retry or act by hand:
  `kubectl logs -n <release-namespace> job/<release>-fence-retire`, and
  `kubectl get fenceretirement <release-namespace>.<release> -o yaml` if the
  request still exists. `Retired` and `NoGraph` are final; `Failed`,
  `Observed` or no result means unknown.
- If a request is left after a failed hook, node-agent keeps retrying it, so
  a node that comes back later still retires. If you do not want that,
  delete it at once:
  `kubectl delete fenceretirement <release-namespace>.<release>`.
- Afterwards, check each node: an exec in a Strict pod must no longer fail
  with EPERM. All node-agents share one ServiceAccount, so one node could
  report another as `Retired`.

**Nothing else turns the fence off.** `helm uninstall --no-hooks`,
`kubectl delete ns`, deleting the DaemonSet, setting
`sandboxPolicy.enabled: false`, turning `fenceRetirement.enabled` off,
rolling back to a node-agent image without the restart fence, or removing
only some pins all leave the fence armed: every exec in the Strict pods it
holds stays denied, and their restarted containers crash-loop, until a reboot
or break-glass. To stop using the fence, uninstall with `fenceRetirement`
enabled first. For the same reason, reboot (or break-glass) a node
before you exclude it from node-agent while it runs Strict workloads, and
before a reinstall that follows an uninstall without hooks.

## 6. Break-glass: remove enforcement on one node

Use this only when an authorized uninstall cannot help, for example when
node-agent is gone or broken on a node whose Strict pods stay denied, or
during an incident. It needs root on the host (where SELinux enforces, a
context that may also write the fence's BPF maps and unlink bpffs pins). No
CRD, Helm value or agent endpoint can start it.

This section is the order of the steps; the commands for the host steps are
in node-agent's "Procedure" and IG's README, "Emergency removal
(break-glass)".

1. **Keep node-agent off the node:**
   `kubectl label node <node> <break-glass-label>=true`. Check that no
   node-agent pod is scheduled there
   (`kubectl get pods -A -o wide --field-selector spec.nodeName=<node>`) and
   that no node-agent process is left on the host. If you did not prepare the
   label at install, a `NoExecute` taint that node-agent does not tolerate
   works too (it evicts every pod without a toleration, which amounts to a
   drain).
2. **Record the state before you change anything** (IG README, step 2),
   including the boot ID (`cat /proc/sys/kernel/random/boot_id`), the pins
   and the BPF link, program and map IDs.
3. **Remove enforcement**, either way:
   - **Reboot (recommended).** bpffs pins and the `/run` record do not survive
     it, so the fence graph and every section set are gone. Then verify as in
     IG README, "Recommended: reboot": the boot ID differs from step 2, there
     is no `fence-*` entry under `/sys/fs/bpf/kubescape`, `bpftool prog show`
     lists no `fence_*` program, and the section pins are gone. Do not compare
     BPF object IDs across the reboot.
   - **No reboot possible.** As root on the host:
     1. retire every fence graph under `/sys/fs/bpf/kubescape/` (IG README,
        step 3);
     2. check that a formerly denied exec in a Strict pod now succeeds;
     3. `rm -r` every `fence-*` entry there (keep the parent), and this boot's
        record `/run/kubescape/fence-enrollment-v1/enrollment-<boot_id>.json`.
        Keep the `outcome-*`, `reclaimed-*` and `retired-reclaim-*` files, and
        never remove a `retired-reclaim-<boot_id>` marker;
     4. remove the privilege, network and file section sets:
        `rm -r /sys/fs/bpf/kubescape-sandbox`, and any `sbx1_*` pins;
     5. verify that no `fence_*` program or link is left and that every link,
        program and map ID recorded in step 2 for the section pins no longer
        resolves (IG README, step 7, including what to do when a holder
        cannot be found).
4. **Delete the node's `SandboxPolicyNodeStatus` objects.** This step is
   mandatory: the last report can claim protection that no longer exists.

   ```sh
   kubectl get sandboxpolicynodestatuses -A -o json \
     | jq -r --arg n "<node>" '.items[] | select(.spec.nodeRef.name == $n) | "\(.metadata.namespace) \(.metadata.name)"' \
     | while read -r ns name; do kubectl -n "$ns" delete sandboxpolicynodestatus "$name"; done
   ```

5. **Record** who removed enforcement, when, why, on which node and boot,
   with the before and after output. The procedure writes no log of its own.
   Never edit a status to claim protection.

## 7. Bring a node back

**After break-glass.**

1. Remove the exclusion: `kubectl label node <node> <break-glass-label>-`
   (or remove the taint). The DaemonSet schedules node-agent there again.
2. node-agent provisions a fresh fence at its start, if the node has no
   `fence-*` entry under `/sys/fs/bpf/kubescape/` and no record for this boot.
   After a reboot this always holds. On the no-reboot path, both must have
   been removed: a record without its graph makes provisioning refuse
   (`stale-record`) until a reboot.
3. Check the node as in 3.

**After a reboot, a node replacement or a new node.** Nothing to do:
node-agent provisions at its first start. Check the node as in 3.

**Reinstall after an authorized uninstall, on the same boot.** Each node
still has its retired tombstone. A new install's node-agent replaces it with a
fresh fence only when all of these hold, and otherwise runs without the fence
(`Degraded` `ExecFenceRetired,ExecFenceUnavailable`) until a reboot:

- (a) no `FenceRetirement` `<release-namespace>.<release>` exists (an API
  error, such as an unreachable API server, counts as not met);
- (b) node-agent's own DaemonSet exists and is not being deleted;
- (c) the new install also enables `nodeAgent.sandboxPolicy.fenceRetirement`.

A reinstall **without** the fence (dormant node-agent) on the same boot reads
the tombstone read-only: when it proves the graph is this image's object,
this boot's and retired, exec policies report `Degraded` `ExecFenceRetired`
and keep Ready. A tombstone it cannot prove, for example one left by an older
image's fence object after an upgrade, reports Ready False
`ExecFenceOrphaned` until a reboot.

A request left behind by an uninstall that failed after its hook succeeded
blocks (a) for every later install of that release. Once no uninstall of that
release is in progress, delete it and restart node-agent on the affected
nodes:

```sh
kubectl delete fenceretirements.kubescape.io <release-namespace>.<release>
kubectl delete pod -n <release-namespace> -l app=node-agent --field-selector spec.nodeName=<node>
```

After such a reclaim, the marker
`/run/kubescape/fence-enrollment-v1/retired-reclaim-<boot_id>` stays until a
reboot, and every later fence creation on that node in the same boot needs
(a)-(c) again. Do not remove it. Rebooting the node always gives it a fresh
fence at node-agent's next start.
