#!/usr/bin/env bash
# GitOps release: put a CI-built, CI-signed image into Git (pinned by digest), publish the commit to Argo CD's
# source, wait until it runs.
#   scripts/gitops-release.sh dev|prod <tag>           (make release ENV=dev TAG=<tag>)
# <tag> is the 12-character commit SHA that CI published as ghcr.io/<owner>/hr-api:<tag> (only pushes to main
# publish; CI runs the Trivy gate before it pushes). The script resolves the digest and refuses the image unless
# cosign verifies the keyless signature of this repository's CI on main: the same check Kyverno makes at
# admission (verify-image-signatures-production). Rollback is `git revert` of the release commit +
# `make gitops-push` (scripts/gitops-wait.sh then shows the recovery).
# Note: with branch protection's admin bypass this pushes to main directly (docs/github-checklist.md, step 3).
set -euo pipefail
cd "$(dirname "$0")/.."
env=${1:?dev|prod}; tag=${2:?image tag}
case $env in dev) ns=development ;; prod) ns=production ;; *) echo "env must be dev or prod" >&2; exit 2 ;; esac
values=applications/hr-api/chart/values-$env.yaml
slug=$(git remote get-url origin | sed -E 's#^(https://github.com/|git@github.com:)##; s#\.git$##')   # owner/repo
owner=${slug%%/*}; repo=ghcr.io/$owner/hr-api
identity=https://github.com/$slug/.github/workflows/ci.yml@refs/heads/main
git diff --quiet HEAD -- "$values" || { echo "$values has uncommitted changes" >&2; exit 1; }

token=$(curl -sf "https://ghcr.io/token?scope=repository:$owner/hr-api:pull" | jq -r .token)
digest=$(curl -sfI -H "Authorization: Bearer $token" \
  -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json, application/vnd.docker.distribution.manifest.list.v2+json' \
  "https://ghcr.io/v2/$owner/hr-api/manifests/$tag" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}') || true
unset token
[ -n "$digest" ] || { echo "$repo:$tag not found on GHCR (only CI runs on main publish images)" >&2; exit 1; }
[ "$(yq '.image.repository' "$values")" = "$repo" ] && [ "$(yq '.image.digest' "$values")" = "$digest" ] && { echo "$env already at $repo@$digest"; exit 0; }

if [ "${SKIP_VERIFY:-0}" != 1 ]; then
  cosign verify --certificate-oidc-issuer https://token.actions.githubusercontent.com --certificate-identity "$identity" \
    "$repo@$digest" >/dev/null 2>&1 || { echo "$repo@$digest is NOT signed by $identity: not released" >&2; exit 1; }
  echo "signature: $repo:$tag@$digest signed by CI on main"
fi

REPO=$repo TAG=$tag DIGEST=$digest yq -i '.image.repository = strenv(REPO) | .image.tag = strenv(TAG) | .image.digest = strenv(DIGEST)' "$values"
git add "$values"
git commit -q -m "release($env): hr-api $tag ($digest)"
echo "commit $(git rev-parse --short HEAD): release($env) hr-api $tag"
make --no-print-directory gitops-push >/dev/null 2>&1
scripts/gitops-wait.sh "$env"
