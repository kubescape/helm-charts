#!/usr/bin/env bash
set -euo pipefail

# Keep generated snapshots owned by the runner. Its UID may have no home
# directory in the image, so Helm needs a writable cache to load the plugin.
exec docker run --rm \
  --user "${HELM_UNITTEST_USER:-$(id -u):$(id -g)}" \
  --env XDG_CACHE_HOME=/tmp/.cache \
  --volume "$PWD:/apps" \
  helmunittest/helm-unittest@sha256:28ea86c3e0b07f501f0c2e9c08b9f41e240f4a4b571cb5106b36cf0f0607e989 \
  "$@" charts/kubescape-operator/
