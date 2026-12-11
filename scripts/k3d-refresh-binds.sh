#!/usr/bin/env bash
# Work around a Docker Desktop + WSL2 restart problem before `k3d cluster start` (called by `make start`).
#
# Problem (found 2026-12-11, tests/m8/start.txt): when a WSL distro bind-mounts one of its own paths into a
# container, Docker Desktop publishes that path inside its VM at
#   /run/desktop/mnt/host/wsl/docker-desktop-bind-mounts/<distro>/<sha256 of the path>
# After WSL or Windows restarts, those entries come back as EMPTY DIRECTORIES, and are only refreshed when a
# NEW container mounts the path. Stopped k3d nodes are restarted, not re-created, so they fail:
#   - fake /proc/meminfo (a file) -> "not a directory: Are you trying to mount a directory onto a file"
#   - the API server config dir   -> mounted empty -> "failed to load authentication configuration"
#
# Fix: create a short-lived helper container that mounts the same host paths, which makes Docker Desktop
# re-publish them; then the nodes start normally. Nothing is deleted, the cluster is not re-created.
set -euo pipefail
cluster=${1:-sentinel}
keeper="k3d-$cluster-bindmount-refresh"
image=$(docker inspect -f '{{.Config.Image}}' "k3d-$cluster-server-0")   # reuse the local k3s image: no pull

mounts=()
for node in $(docker ps -a --filter "label=k3d.cluster=$cluster" --format '{{.Names}}'); do
  # Directory/file binds given with their WSL path (e.g. the API server config dir)
  while IFS= read -r src; do
    [ -e "$src" ] && mounts+=("-v" "$src:/refresh$src:ro")
  done < <(docker inspect -f '{{range .HostConfig.Binds}}{{println .}}{{end}}' "$node" | cut -d: -f1 | grep '^/home/' || true)
  # k3d's fake meminfo file, recorded by Docker Desktop under its hashed name
  mi="$HOME/.config/k3d/.$node/meminfo"
  [ -f "$mi" ] && mounts+=("-v" "$mi:/refresh$mi:ro")
done
[ ${#mounts[@]} -gt 0 ] || { echo "no host bind mounts to refresh"; exit 0; }

docker rm -f "$keeper" >/dev/null 2>&1 || true
# k3s image has no shell utilities beyond busybox-like ones; 'sleep' is enough to hold the mounts briefly
docker run -d --rm --name "$keeper" --entrypoint /bin/sleep "${mounts[@]}" "$image" 120 >/dev/null
echo "refreshed $(( ${#mounts[@]} / 2 )) Docker Desktop bind mount(s) for cluster '$cluster' (helper: $keeper, exits in 120 s)"
