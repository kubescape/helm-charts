#!/usr/bin/env bash
# Runs the chart's run-envoy.sh against the netns shim and netns-connector-check of the sandbox-gateway
# revision its header names (the Envoy image built from that revision carries the same two binaries).
# Checks that the chart's copy is that revision's deploy/envoy/run-envoy.sh, that a working preload
# reaches the connector wait and starts Envoy once the connector says ok, and that a preload that does
# not load stops it. Needs Linux, cc and curl.
set -euo pipefail
cd "$(dirname "$0")/../.."
script=charts/kubescape-operator/assets/sandbox-gateway-run-envoy.sh
rev=$(sed -n 's/^# Copy of deploy\/envoy\/run-envoy.sh from kubescape\/sandbox-gateway at \([0-9a-f]\{40\}\);.*/\1/p' "$script")
[ -n "$rev" ] || { echo "FAIL: $script names no sandbox-gateway revision"; exit 1; }
w=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$w"' EXIT
fetch() { curl -fsSL "https://raw.githubusercontent.com/kubescape/sandbox-gateway/$rev/$1" -o "$w/$2"; }
fetch deploy/envoy/run-envoy.sh upstream.sh
fetch build/envoy/netns-shim/netns_shim.c netns_shim.c
fetch build/envoy/netns-shim/netns_check.c netns_check.c
fail() { echo "FAIL: $*"; exit 1; }
diff <(grep -v '^# Copy of deploy/envoy/run-envoy.sh' "$script") "$w/upstream.sh" >/dev/null || fail "$script differs from run-envoy.sh at $rev"
cc -shared -fPIC -O2 -o "$w/libnetns_shim.so" "$w/netns_shim.c" -ldl -lpthread
cc -O2 -o "$w/netns-connector-check" "$w/netns_check.c" -ldl
: >"$w/empty.so"
# A connector that answers check with ok.
cat >"$w/connector.c" <<'C'
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
int main(int argc, char **argv)
{
	struct sockaddr_un a = { .sun_family = AF_UNIX };
	int l = socket(AF_UNIX, SOCK_STREAM, 0);
	char buf[64];
	strncpy(a.sun_path, argv[1], sizeof(a.sun_path) - 1);
	unlink(argv[1]);
	if (bind(l, (struct sockaddr *)&a, sizeof(a)) || listen(l, 8))
		return 1;
	for (;;) {
		int c = accept(l, 0, 0);
		if (read(c, buf, sizeof(buf)) > 0)
			write(c, "ok\n", 3);
		close(c);
	}
}
C
cc -O2 -o "$w/connector" "$w/connector.c"
printf '#!/bin/sh\necho "envoy started: LD_PRELOAD=$LD_PRELOAD"\n' >"$w/envoy"
chmod +x "$w/envoy"
mkdir -p "$w/cg"
echo 1000000000 >"$w/cg/memory.max"
# run SHIM TIMEOUT: the chart's script with netns upstream on and the revision's checker.
run() {
  env -i PATH="$w:$PATH" CGROUP_DIR="$w/cg" ENVOY_BIN="$w/envoy" ENVOY_NETNS_SHIM="$1" SANDBOX_GATEWAY_NETNS_UPSTREAM=true \
    ENVOY_BOOTSTRAP=charts/kubescape-operator/assets/sandbox-gateway-envoy.yaml ENVOY_RENDERED="$w/envoy.yaml" \
    NETNS_SHIM_CONNECTOR="$w/connector.sock" timeout "$2" sh "$script"
}
echo "--- the shim loads, no connector yet: the script waits"
status=0; run "$w/libnetns_shim.so" 4 >"$w/out1" 2>&1 || status=$?
cat "$w/out1"
[ "$status" = 124 ] || fail "did not wait for the connector (exit $status)"
grep -q "waiting for node-agent's netns connector" "$w/out1" || fail "no wait"
echo "--- the connector answers ok: Envoy starts with the shim preloaded"
"$w/connector" "$w/connector.sock" & sleep 0.5
run "$w/libnetns_shim.so" 10 >"$w/out2" 2>&1 || fail "did not start: $(cat "$w/out2")"
cat "$w/out2"
grep -q "envoy started: LD_PRELOAD=$w/libnetns_shim.so" "$w/out2" || fail "Envoy not started with the shim"
echo "--- a shim that does not load: the script stops before the wait"
status=0; run "$w/empty.so" 10 >"$w/out3" 2>&1 || status=$?
cat "$w/out3"
[ "$status" = 1 ] && grep -q "does not load" "$w/out3" || fail "an empty shim was not refused (exit $status)"
! grep -q "envoy started" "$w/out3" || fail "Envoy started with an empty shim"
echo "PASS (sandbox-gateway $rev)"
