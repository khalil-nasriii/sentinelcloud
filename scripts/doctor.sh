#!/usr/bin/env bash
# Prints the version of every SentinelCloud tool. A non-zero exit means a tool is missing.
set -u
export PATH="$HOME/.local/bin:$PATH"
missing=0
check() { local name=$1; shift
  if command -v "$name" >/dev/null 2>&1; then printf '%-11s %s\n' "$name" "$("$@" 2>&1 | head -1)"
  else printf '%-11s MISSING\n' "$name"; missing=1; fi; }
check kubectl   kubectl version --client
check helm      helm version --short
check k3d       k3d version
check tofu      tofu version
check ansible   ansible --version
check trivy     trivy --version
check cosign    sh -c 'cosign version 2>&1 | grep GitVersion'
check kyverno   sh -c 'kyverno version 2>&1 | grep -i version'
check argocd    argocd version --client --short
check vault     vault version
check gh        gh --version
check yq        yq --version
check jq        jq --version
check k9s       sh -c 'k9s version --short 2>&1 | grep -i version'
check gitleaks  gitleaks version
check pre-commit pre-commit --version
check docker    docker version --format 'client {{.Client.Version}} / server {{.Server.Version}}'
exit $missing
