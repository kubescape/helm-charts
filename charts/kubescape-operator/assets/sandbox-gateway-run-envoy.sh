#!/bin/sh
# Copy of deploy/envoy/run-envoy.sh from kubescape/sandbox-gateway at 12fd70eb530bfd8994d113981626eca1249a4e86; keep the two in step.
# Starts Envoy with the overload manager's heap limit set from the container's memory limit.
# Envoy must be started this way: the bootstrap's max_heap_size_bytes is only a placeholder.
#
#   ENVOY_HEAP_PERCENT    share of the memory limit the heap may use (default 80)
#   ENVOY_MAX_HEAP_BYTES  the heap limit itself, for a container with no memory limit;
#                         it must stay under the memory limit when there is one
#   ENVOY_BOOTSTRAP       the bootstrap (default /etc/envoy/envoy.yaml)
#   ENVOY_RENDERED        where the bootstrap with the limit is written (default
#                         /run/sandbox-gateway/envoy.yaml)
#   SANDBOX_GATEWAY_NETNS_UPSTREAM  true loads the netns shim (LD_PRELOAD), for the node
#                         controller's -netns-upstream: node-agent's connector opens each upstream
#                         socket in the source pod's network namespace. Envoy holds no capability.
#   ENVOY_NETNS_SHIM      the shim (default /usr/local/lib/sandbox-gateway/libnetns_shim.so)
#   NETNS_SHIM_CONNECTOR  the connector's socket (default
#                         /run/kubescape-sandbox-connector/connector.sock)
#   NETNS_SHIM_PREFIX     the node controller's -netns-link-dir (default /run/kubescape-sandbox/netns)
#   NETNS_CONNECTOR_CHECK the command that checks the connector serves (default netns-connector-check);
#                         Envoy starts only once it exits 0
#   NETNS_SHIM_CHECK      the command run with "-shim" under LD_PRELOAD of the shim; it must exit 0
#                         (default netns-connector-check), else Envoy does not start
#
# With neither a memory limit nor ENVOY_MAX_HEAP_BYTES, Envoy does not start. Arguments are
# passed to Envoy. Hot restart is off: on the host network its socket would clash with
# another Envoy's on the node, such as cilium-envoy's.
set -eu

netns=${SANDBOX_GATEWAY_NETNS_UPSTREAM:-false}
case "$netns" in
true | false) ;;
*)
  echo "run-envoy: SANDBOX_GATEWAY_NETNS_UPSTREAM '$netns' is neither true nor false" >&2
  exit 1
  ;;
esac

cg=${CGROUP_DIR:-/sys/fs/cgroup}
limit=
if [ -r "$cg/memory.max" ]; then
  limit=$(cat "$cg/memory.max")
elif [ -r "$cg/memory/memory.limit_in_bytes" ]; then
  limit=$(cat "$cg/memory/memory.limit_in_bytes")
fi
case "$limit" in '' | max | *[!0-9]*) limit= ;; esac
# cgroup v1 reports no limit as a number near 2^63.
if [ ${#limit} -ge 19 ]; then limit=; fi

percent=${ENVOY_HEAP_PERCENT:-80}
case "$percent" in '' | *[!0-9]*)
  echo "run-envoy: ENVOY_HEAP_PERCENT '$percent' is not a whole number" >&2
  exit 1
  ;;
esac
if [ "$percent" -lt 1 ] || [ "$percent" -gt 99 ]; then
  echo "run-envoy: ENVOY_HEAP_PERCENT $percent is not between 1 and 99" >&2
  exit 1
fi

if [ -n "${ENVOY_MAX_HEAP_BYTES:-}" ]; then
  heap=$ENVOY_MAX_HEAP_BYTES
elif [ -n "$limit" ]; then
  heap=$((limit / 100 * percent))
else
  echo "run-envoy: no container memory limit; set one, or ENVOY_MAX_HEAP_BYTES" >&2
  exit 1
fi
case "$heap" in '' | 0 | *[!0-9]*)
  echo "run-envoy: bad heap limit '$heap'" >&2
  exit 1
  ;;
esac
if [ -n "$limit" ] && [ "$heap" -ge "$limit" ]; then
  echo "run-envoy: heap limit $heap is not under the memory limit $limit" >&2
  exit 1
fi

out=${ENVOY_RENDERED:-/run/sandbox-gateway/envoy.yaml}
sed "s/^\( *max_heap_size_bytes:\) [0-9]*\(.*\)$/\1 $heap\2/" "${ENVOY_BOOTSTRAP:-/etc/envoy/envoy.yaml}" >"$out"
if ! grep -Eq "max_heap_size_bytes: $heap( |$)" "$out"; then
  echo "run-envoy: the bootstrap has no max_heap_size_bytes" >&2
  exit 1
fi
echo "run-envoy: heap limit $heap bytes (memory limit ${limit:-none}), netns upstream $netns" >&2
if [ "$netns" = true ]; then
  shim=${ENVOY_NETNS_SHIM:-/usr/local/lib/sandbox-gateway/libnetns_shim.so}
  if [ ! -f "$shim" ]; then
    echo "run-envoy: netns upstream needs the shim, and $shim is missing" >&2
    exit 1
  fi
  # glibc ignores a preload it cannot load; Envoy would then listen and fail every netns connection.
  shimcheck=${NETNS_SHIM_CHECK:-netns-connector-check}
  if ! why=$(LD_PRELOAD="$shim" "$shimcheck" -shim 2>&1); then
    echo "run-envoy: the netns shim $shim does not load: $why" >&2
    exit 1
  fi
  export NETNS_SHIM_CONNECTOR="${NETNS_SHIM_CONNECTOR:-/run/kubescape-sandbox-connector/connector.sock}"
  export NETNS_SHIM_PREFIX="${NETNS_SHIM_PREFIX:-/run/kubescape-sandbox/netns}"
  # Envoy listens only once the node's connector serves: until then the pod is not ready, and a
  # rollout keeps the previous gateway serving.
  check=${NETNS_CONNECTOR_CHECK:-netns-connector-check}
  start=$(date +%s)
  tries=0
  until why=$("$check" "$NETNS_SHIM_CONNECTOR" 2>&1); do
    if [ $((tries % 30)) -eq 0 ]; then
      echo "run-envoy: waiting for node-agent's netns connector: $why" >&2
    fi
    tries=$((tries + 1))
    sleep 1
  done
  echo "run-envoy: the netns connector serves (waited $(($(date +%s) - start))s)" >&2
  export LD_PRELOAD="$shim"
fi
exec "${ENVOY_BIN:-envoy}" -c "$out" --disable-hot-restart "$@"
