#!/usr/bin/env bash
# Install pinned tools from the SAME list Ansible uses (infrastructure/ansible/group_vars/all/tools.yml),
# without sudo, into a directory of your choice. Every download is checked against its pinned sha256 before
# it is unpacked or run. CI uses this, so the workstation and the pipeline run identical tool versions.
#
#   scripts/ci-tools.sh <dest-dir> <tool> [<tool>...]
#   scripts/ci-tools.sh "$RUNNER_TEMP/bin" trivy cosign gitleaks
#   scripts/ci-tools.sh ~/.local/bin actionlint hadolint
#
# Needs: curl, sha256sum, tar, unzip, yq (mikefarah v4; preinstalled on GitHub's ubuntu runners).
set -euo pipefail

TOOLS_YML="$(cd "$(dirname "$0")/.." && pwd)/infrastructure/ansible/group_vars/all/tools.yml"
dest=${1:?usage: ci-tools.sh <dest-dir> <tool>...}; shift
[ $# -gt 0 ] || { echo "name at least one tool" >&2; exit 2; }
mkdir -p "$dest"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

for name in "$@"; do
  entry=$(NAME="$name" yq -o=json '.tools[] | select(.name == strenv(NAME))' "$TOOLS_YML")
  [ -n "$entry" ] || { echo "unknown tool: $name (not in tools.yml)" >&2; exit 1; }
  url=$(jq -r .url <<<"$entry"); sha=$(jq -r '.sha256 | sub("^sha256:"; "")' <<<"$entry")
  format=$(jq -r .format <<<"$entry"); inner=$(jq -r '.path_in_archive // empty' <<<"$entry")
  version=$(jq -r .version <<<"$entry")

  if [ -x "$dest/$name" ] && [ -f "$dest/.$name.version" ] && [ "$(cat "$dest/.$name.version")" = "$version" ]; then
    echo "ok   $name $version (already installed)"; continue
  fi

  file="$work/$(basename "$url")"
  curl -fsSL --retry 3 -o "$file" "$url"
  echo "$sha  $file" | sha256sum -c --quiet - || { echo "CHECKSUM MISMATCH for $name $version: refusing to install" >&2; exit 1; }

  if [ "$format" = archive ]; then
    mkdir -p "$work/$name"
    case "$file" in
      *.zip) unzip -q -o "$file" -d "$work/$name" ;;
      *)     tar -xzf "$file" -C "$work/$name" ;;
    esac
    install -m 0755 "$work/$name/$inner" "$dest/$name"
  else
    install -m 0755 "$file" "$dest/$name"
  fi
  echo "$version" > "$dest/.$name.version"
  echo "ok   $name $version (sha256 verified)"
done
