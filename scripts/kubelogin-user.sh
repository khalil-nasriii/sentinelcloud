#!/usr/bin/env bash
# Installs kubelogin (kubectl-oidc_login) into ~/.local/bin WITHOUT sudo, using the exact version, URL and
# sha256 pinned in infrastructure/ansible/group_vars/all/tools.yml. 'make bootstrap' installs the same
# file system-wide (/usr/local/bin); this is for machines where the playbook has not been re-run yet.
set -euo pipefail
cd "$(dirname "$0")/.."
T=infrastructure/ansible/group_vars/all/tools.yml
url=$(yq '.tools[] | select(.name == "kubectl-oidc_login") | .url' "$T")
sum=$(yq '.tools[] | select(.name == "kubectl-oidc_login") | .sha256' "$T")
ver=$(yq '.tools[] | select(.name == "kubectl-oidc_login") | .version' "$T")
dst="$HOME/.local/bin/kubectl-oidc_login"
if [ -x "$dst" ] && "$dst" --version 2>/dev/null | grep -q "$ver"; then echo "kubelogin $ver already in $dst"; exit 0; fi
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
curl -fsSL -o "$w/k.zip" "$url"
echo "$sum  $w/k.zip" | sha256sum -c --quiet || { echo "CHECKSUM MISMATCH for $url"; exit 1; }
unzip -q -o "$w/k.zip" kubelogin -d "$w"
mkdir -p "$HOME/.local/bin"; install -m 0755 "$w/kubelogin" "$dst"
echo "installed kubelogin $ver (sha256 verified) to $dst"
