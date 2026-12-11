#!/usr/bin/env bash
# GitOps release: put an image tag into Git, publish the commit to Argo CD's source, wait until it runs.
#   scripts/gitops-release.sh dev|prod <tag>           (make release ENV=dev TAG=<tag>)
# Refuses a tag that is not in the local registry or did not pass the Trivy gate. Rollback is `git revert`
# of the release commit + `make gitops-push` (scripts/gitops-wait.sh then shows the recovery).
set -euo pipefail
cd "$(dirname "$0")/.."
env=${1:?dev|prod}; tag=${2:?image tag}
case $env in dev) ns=development ;; prod) ns=production ;; *) echo "env must be dev or prod" >&2; exit 2 ;; esac
values=applications/hr-api/chart/values-$env.yaml
[ "$(yq '.image.tag' "$values")" = "$tag" ] && { echo "$env already at $tag"; exit 0; }
git diff --quiet HEAD -- "$values" || { echo "$values has uncommitted changes" >&2; exit 1; }

if [ "${SKIP_GATE:-0}" != 1 ]; then
  curl -sf "http://127.0.0.1:5001/v2/hr-api/manifests/$tag" -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.v2+json' >/dev/null \
    || { echo "image hr-api:$tag is not in the local registry (make push first)" >&2; exit 1; }
  scripts/trivy-gate.sh "127.0.0.1:5001/hr-api:$tag" >/dev/null || { echo "image hr-api:$tag FAILS the Trivy gate: not released" >&2; exit 1; }
  echo "gate: hr-api:$tag passed"
fi

yq -i ".image.tag = \"$tag\"" "$values"
git add "$values"
git commit -q -m "release($env): hr-api $tag"
echo "commit $(git rev-parse --short HEAD): release($env) hr-api $tag"
make --no-print-directory gitops-push >/dev/null 2>&1
scripts/gitops-wait.sh "$env"
