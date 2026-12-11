#!/usr/bin/env bash
# Publish this repository to a NEW public GitHub repository, for the owner to run after `gh auth login`.
# It never reads or prints a credential: gh uses its own login.
#   scripts/publish-github.sh               keep history as is; only future commits use the noreply address
#   REWRITE=yes scripts/publish-github.sh   also rewrite the author e-mail of all (unpushed) commits to the noreply
#                                           address: every commit hash changes (see docs/github-checklist.md)
# Stops on: not logged in, existing remote, existing GitHub repo, dirty tree, any gitleaks finding.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.local/bin:$PATH"
# REPO_NAME, not NAME: WSL exports NAME=<hostname> in every shell, which made the first publish create
# khalil-nasriii/PEXA instead of sentinelcloud (renamed afterwards, 2026-12-11).
NAME=${REPO_NAME:-sentinelcloud}

gh auth status >/dev/null 2>&1 || { echo "gh is not logged in: run 'gh auth login' first"; exit 2; }
[ -z "$(git remote)" ] || { echo "a git remote already exists, stopping:"; git remote -v; exit 3; }
[ -z "$(git status --porcelain)" ] || { echo "working tree not clean, stopping"; exit 4; }
login=$(gh api user --jq .login); id=$(gh api user --jq .id)
noreply="${id}+${login}@users.noreply.github.com"
echo "GitHub account: $login"
if gh repo view "$login/$NAME" >/dev/null 2>&1; then echo "repo $login/$NAME already exists, stopping"; exit 5; fi

git config user.email "$noreply"
echo "future commits use the GitHub noreply address"
if [ "${REWRITE:-no}" = yes ]; then
  mkdir -p ~/.sentinelcloud/backups
  b=~/.sentinelcloud/backups/$NAME-before-email-rewrite-$(date -u +%Y%m%dT%H%M%SZ).bundle
  git bundle create "$b" --all >/dev/null 2>&1 && echo "backup of the old history: $b"
  old=$(git log -1 --format=%ae)
  FILTER_BRANCH_SQUELCH_WARNING=1 NEW="$noreply" OLD="$old" git filter-branch -f --env-filter '
    [ "$GIT_AUTHOR_EMAIL" = "$OLD" ] && export GIT_AUTHOR_EMAIL="$NEW"
    [ "$GIT_COMMITTER_EMAIL" = "$OLD" ] && export GIT_COMMITTER_EMAIL="$NEW"
    true' -- --all >/dev/null 2>&1
  git for-each-ref --format='%(refname)' refs/original/ | xargs -r -n1 git update-ref -d
  echo "history rewritten: $(git rev-list --count HEAD) commits; commit hashes in docs/ and tests/ now refer to the backup"
fi

echo "== full-history secret scan (gitleaks), must be clean"
gitleaks git --redact --no-banner --exit-code 1 --log-opts="--all" .
# The files at HEAD, exactly as they will be pushed. Not `gitleaks dir .`: that also reads git-ignored local
# state (.state/*.tfstate, provider caches), which holds lab secrets by design and is never pushed.
# Scanned from inside the snapshot so the reviewed exceptions in .gitleaksignore (relative paths) apply.
snap=$(mktemp -d); git archive HEAD | tar -x -C "$snap"
(cd "$snap" && gitleaks dir --redact --no-banner --exit-code 1 .); rm -rf "$snap"

gh repo create "$NAME" --public --source . --remote origin \
  --description "Local-first DevSecOps platform on one Windows 11 PC: k3d, OpenTofu, Keycloak MFA, Vault, Kyverno, Trivy, Argo CD, Prometheus/Grafana/Loki, Falco"
for i in 1 2 3 4; do git push -u origin main && break; echo "push failed, retry $i"; sleep $((i * 5)); done
gh repo view "$login/$NAME" --json url,visibility --jq '"\(.url) \(.visibility)"'
echo "next: docs/github-checklist.md, steps 4-7 (CI run, GHCR, cosign verify, Argo CD source)"
