#!/usr/bin/env bash
# Helm post-renderer for the Falco chart (stage 80): mount every host path read-only.
# The chart leaves /host/run/k3s/containerd and /host/lib/modules writable; Falco only reads them (a UNIX
# socket on a read-only mount still accepts connections). The Kyverno exception refuses any writable hostPath.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
exec yq 'with(select(.kind == "DaemonSet") | .spec.template.spec.containers[].volumeMounts[] | select(.mountPath | test("^/host/")); .readOnly = true)'
