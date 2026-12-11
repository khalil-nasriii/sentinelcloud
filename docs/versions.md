# Pinned versions

Looked up on 2026-12-10 from each project's official release source and pinned in
`infrastructure/ansible/group_vars/all/tools.yml` (tools) and `infrastructure/k3d/sentinel.yaml` (k3s).
Every download is sha256-verified by Ansible before install.

| Tool | Version | Source | Checksum source | Why this version |
|------|---------|--------|-----------------|------------------|
| k3s (cluster) | v1.36.7+k3s1 | hub.docker.com/r/rancher/k3s | image digest pulled by k3d | Newest patch one minor **behind** the latest k3s (1.37.3). A minor that has been out a while has had its early bugs fixed, and Helm charts (Argo CD, Kyverno, Cilium) usually certify against N-1 first. |
| kubectl | v1.36.8 | dl.k8s.io (`stable-1.36.txt`) | vendor `.sha256` | Matches the cluster minor (supported skew is ±1). |
| k3d | v5.9.0 | github.com/k3d-io/k3d | GitHub asset digest | Latest stable. Config API `k3d.io/v1alpha5`. |
| OpenTofu | v1.13.11 | github.com/opentofu/opentofu | GitHub asset digest | Latest stable. Open-source (MPL) Terraform fork, CLI-compatible. |
| hashicorp/kubernetes provider | ~> 3.6 (3.6.0) | registry.opentofu.org | `.terraform.lock.hcl` (committed) | Latest. Uses the `_v1` resource names. |
| Ansible | core 2.16.3 | Ubuntu 24.04 apt | apt (signed repo) | The distro package receives Ubuntu security updates, and only `ansible.builtin` is used, so no Galaxy collections are needed. |
| Helm | v4.3.3 | get.helm.sh | vendor `.sha256sum` | Latest stable (Helm 4). |
| Trivy | v0.77.0 | github.com/aquasecurity/trivy | GitHub asset digest | Latest stable. |
| cosign | v3.1.6 | github.com/sigstore/cosign | GitHub asset digest | Latest stable. Used for keyless image signing in M6/M7. |
| Kyverno CLI | v1.20.0 | github.com/kyverno/kyverno | GitHub asset digest | Latest. Must match the in-cluster Kyverno version installed in M4. |
| Argo CD CLI | v3.6.6 | github.com/argoproj/argo-cd | GitHub asset digest | Latest. Must match the server version installed in M7. |
| Vault CLI | 2.2.2 | releases.hashicorp.com | vendor `SHA256SUMS` | Latest. BSL licence, free for this use (OpenBao is the drop-in alternative). |
| gh | v2.106.1 | github.com/cli/cli | GitHub asset digest | Latest. |
| yq | v4.54.3 | github.com/mikefarah/yq | GitHub asset digest | Latest. |
| k9s | v0.60.0 | github.com/derailed/k9s | GitHub asset digest | Latest. |
| gitleaks | v8.30.1 | github.com/gitleaks/gitleaks | GitHub asset digest | Latest. Secret scanning in pre-commit and CI. |
| pre-commit | 4.7.0 | PyPI via pipx | pip hash of the wheel | Latest. pipx keeps it in its own virtualenv. |
| Docker Desktop | 4.85.0 (engine 29.6.2) | already installed | n/a | The only Docker daemon; WSL2 backend. |

## M3 platform and application (pinned)
| Component | Version | Pinning |
|-----------|---------|---------|
| cert-manager (Helm) | v1.21.3 | chart version |
| CloudNativePG operator (Helm) | chart 0.29.2 / operator 1.30.2 | chart version |
| PostgreSQL image | 18.7-minimal-trixie | image digest sha256:549fb90b... |
| Python base image | 3.14.11-slim-trixie | image digest sha256:4f5e968f... |
| FastAPI / SQLAlchemy / psycopg / Alembic | 0.166.0 / 2.1.10 / 3.3.10 / 1.20.1 | requirements.txt (exact pins) |
| PyJWT / pydantic / uvicorn | 2.15.1 / 2.14.4 / 0.56.0 | requirements.txt |
| Kyverno (Helm) | chart 3.10.0 / v1.20.0 | chart version; CLI v1.20.0 matches |

## M5 identity and secrets (pinned)
| Component | Version | Pinning |
|-----------|---------|---------|
| Keycloak (official image, optimized build) | 26.8.2 | base digest sha256:b12c63c2...; lab image `keycloak:26.8.2-s1` |
| Vault server (official chart `hashicorp/vault`) | chart 0.35.0 / Vault 2.2.2 | chart version + image digest sha256:dfa48c2f... |
| Vault Agent (sidecar, mirrored to the lab registry) | 2.2.2 | digest sha256:18c03dcc... (single-platform copy of the official image) |
| vault-k8s (Agent Injector) | 1.8.0 | digest sha256:9a8b5abf... |
| OpenTofu provider keycloak/keycloak | ~> 5.11 | `.terraform.lock.hcl` |
| OpenTofu provider hashicorp/vault | ~> 5.14 | `.terraform.lock.hcl` |
| kubelogin (kubectl-oidc_login) | v1.36.5 | `tools.yml`, GitHub asset digest sha256:7be27e33... (`make bootstrap`, or `make kubelogin` without sudo) |
| Keycloak database | PostgreSQL 18.7 (same CNPG image as the HR app) | image digest |
| eBPF gate images | Tetragon v1.8.0, Falco 0.45.2, Cilium v1.20.5 (bpftool only), alpine 3.22 | tags (test only) |

## M6 CI/CD and supply chain (pinned 2026-12-11)
| Component | Version | Pinning / why |
|-----------|---------|---------------|
| actionlint | v1.7.12 | `tools.yml`, GitHub asset digest. Latest. Lints the workflow (and runs shellcheck on `run:` blocks where shellcheck is installed, e.g. GitHub runners). |
| hadolint | v2.16.1 | `tools.yml`, GitHub asset digest. Latest. Dockerfile linter. |
| pip-tools (`make lock`) | 7.7.0 | exact pin in the Makefile. Latest. Generates the hash-locked `requirements*.txt`. |
| actions/checkout | v7.0.1 | commit `3d3c42e5` |
| actions/upload-artifact | v7.0.2 | commit `cf430e03` |
| docker/setup-buildx-action | v4.4.1 | commit `f87e5991` |
| docker/build-push-action | v7.4.0 | commit `c3c9e263` |
| docker/login-action | v4.8.0 | commit `8aa5831f` |
| github/codeql-action (upload-sarif) | v4.39.6 | commit `81959589` (peeled from the annotated tag) |
| GitHub runner | `ubuntu-24.04` | explicit label, not `ubuntu-latest`, so a runner image upgrade cannot change the build silently |

Actions are pinned to full commit SHAs. Tags are only in comments. CI installs trivy, cosign, gitleaks, tofu, helm,
kyverno, actionlint and hadolint from `tools.yml` with `scripts/ci-tools.sh`, so it uses the same versions and
checksums as the workstation.

The HR image is tagged with the last commit that changed the image sources (`git log -1 -- applications/hr-api`,
chart excluded). `latest` is rejected by the Helm chart.

## M7 GitOps (pinned 2026-12-11)
| Component | Version | Pinning / why |
|-----------|---------|---------------|
| argo-cd chart | 10.20.9 (Argo CD v3.6.6) | exact chart version in `70-gitops/main.tf`. Latest; matches the pinned `argocd` CLI. |
| Redis (Argo CD cache) | from the chart | chart default image |
| git-mirror image | Alpine 3.22 (digest-pinned) + git/git-daemon 2.49.1-r0 | `gitops/git-mirror/Dockerfile`, built locally, Trivy-gated, `apk upgrade` at build |

## M8 observability (pinned 2026-12-11)
| Component | Version | Pinning / why |
|-----------|---------|---------------|
| kube-prometheus-stack chart | 96.2.1 | exact chart version in `60-observability/main.tf`. Latest. |
| Prometheus Operator | v0.95.2 | from the chart |
| Prometheus | v3.17.0 | from the chart; the same image runs `promtool` in `tests/m8/rules.sh` |
| Alertmanager | v0.35.1 | from the chart |
| kube-state-metrics | v2.21.0 | from the chart |
| Grafana | 13.4.0 | grafana-community chart 15.0.0, a dependency of kube-prometheus-stack |
| Loki chart | 7.7.0 (Loki 3.6.11) | exact version in `logs.tf`, single-binary mode |
| Alloy chart | 1.16.1 (Alloy v1.22.1) | exact version in `logs.tf`. Replaces Promtail, which Grafana deprecated in favour of Alloy. |
| node-exporter | not installed | needs hostPath/hostNetwork, which our PSA and Kyverno policies forbid (ADR 0006) |

Images come from the charts' pinned tags. Digest pinning of chart images is the same open item as for M3/M5 charts.

## M9 runtime security (pinned 2026-12-11)
| Component | Version | Pinning / why |
|-----------|---------|---------------|
| Falco chart | 9.2.2 (Falco 0.45.2) | exact chart version in `80-runtime-security/main.tf`; image tag in `security/falco/values.yaml`. Same version the eBPF gate validated (ADR 0002). |
| Falco rules | bundled with the 0.45.2 image | falcoctl (rule download) disabled: no internet fetch at runtime; local tuning in `security/falco/sentinel-rules.yaml` |
| Alloy chart (audit shipper) | 1.16.1 | same chart as the M8 log pipeline, second release `audit-shipper` |
| yq (post-renderer) | v4.54.3 | from `tools.yml`; makes the Falco host mounts read-only |
| Tetragon | not installed in the cluster | tested in the eBPF gate only (ADR 0008) |

## Checksum sources, explained
- **Vendor checksum file** (kubectl, helm, vault): the project publishes the hash next to the binary.
- **GitHub asset digest** (the other tools): GitHub computes a sha256 of each release asset at upload and
  exposes it in the Releases API. That protects against a tampered or corrupted download. It does *not*
  protect against a compromised maintainer account. That would need signature verification (cosign/GPG),
  which is a planned hardening item.

## Upgrading
Change `version`, `url` and `sha256` together in `tools.yml`, run `make bootstrap`, then `make doctor`.
To change k3s, edit `image:` in `sentinel.yaml`. OpenTofu will then **replace** the cluster on the next `make up`.
