#!/usr/bin/env bash
# Renders the kube-apiserver files mounted into the k3d server node at /etc/sentinel/apiserver:
#   audit-policy.yaml             copied from infrastructure/k3d/apiserver/
#   authentication-config.yaml    from the .tpl, with the lab root CA once it exists
# Usage: apiserver-config.sh init   (before the cluster exists: no CA yet, OIDC logins fail until "ca")
#        apiserver-config.sh ca     (after 'make ca': adds the CA; the API server reloads the file itself)
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$HOME/.sentinelcloud/apiserver"
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
mode=${1:-init}
mkdir -p "$OUT"; chmod 755 "$OUT"   # read by the API server (root) inside the node; nothing secret here
cp infrastructure/k3d/apiserver/audit-policy.yaml "$OUT/audit-policy.yaml"
if [ "$mode" = ca ]; then
  [ -s "$CA" ] || { echo "missing $CA: run make ca first"; exit 1; }
  block="      certificateAuthority: |"$'\n'"$(sed 's/^/        /' "$CA")"
else
  block="      # certificateAuthority: added by 'scripts/apiserver-config.sh ca' after cert-manager created the lab CA"
fi
python3 - "$block" infrastructure/k3d/apiserver/authentication-config.yaml.tpl "$OUT/authentication-config.yaml.new" <<'PY'
import sys
block, src, dst = sys.argv[1:]
open(dst, "w").write(open(src).read().replace("__CA_BLOCK__", block))
PY
mv "$OUT/authentication-config.yaml.new" "$OUT/authentication-config.yaml"   # atomic swap for the file watcher
chmod 644 "$OUT"/*.yaml
echo "apiserver files ($mode) in $OUT"
