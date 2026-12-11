# SentinelCloud

A local-first enterprise cloud and DevSecOps platform running on one Windows 11 PC.
It covers Kubernetes (k3d), infrastructure as code (OpenTofu and Ansible), IAM (Keycloak with MFA), secrets (Vault),
CI/CD (GitHub Actions and Trivy), GitOps (Argo CD), policy (Kyverno), observability (Prometheus, Grafana and Loki),
and runtime security with eBPF (Cilium/Hubble, Tetragon and Falco).

> **Status: M5, M7 and M8 complete; M6 built and tested locally** (publishing to GHCR and keyless signing run on
> the first push to GitHub, not yet done; until then Argo CD reads an in-cluster mirror of this repository). Only what is listed as done below has been tested. Evidence is in `tests/`.

## Quick start (WSL2 Ubuntu 24.04 with Docker Desktop WSL integration)
```bash
make bootstrap   # Ansible: install the pinned toolchain (asks for your sudo password)
make doctor      # print every tool version
make up          # OpenTofu: cluster, namespace baseline, cert-manager + lab CA, CloudNativePG (~60 s)
make status
make ca          # export the lab root CA (trust it in Windows to open the https:// URLs without warnings)
make keycloak-image identity   # Keycloak (https://localhost:8443) and Vault (https://vault.localhost:8443)
make vault-init vault-unseal vault-db-bootstrap vault-config   # first time only (docs/secrets.md); then make realm
make test push   # HR API: lint + 43 tests, build, push to 127.0.0.1:5001 (tag = git SHA)
make deploy-dev deploy-prod   # https://hr-dev.localhost:8443 and https://hr.localhost:8443 (Keycloak login, Vault DB creds)
make test-m5     # live MFA / role / Vault tests; tests/m3/e2e.sh still runs (now with Keycloak tokens)
make policies    # Kyverno policies (MODE=Audit|Enforce); make test-policies test-netpol test-rbac
make personas    # kubectl through Keycloak (kubelogin) per persona + a 7-day break-glass admin certificate
make gitops      # Argo CD (https://argocd.localhost:8443) owns hr-api dev/prod; make release ENV=dev TAG=<sha>; make test-m7
make observability   # Prometheus, Alertmanager, Grafana (https://grafana.localhost:8443), Loki, Alloy; make test-m8
make ci          # the CI pipeline locally: gitleaks (history), lint, tests, Trivy gate + SBOM, negative gate test
make lab         # OR all of the above in one go, timed (scripts/rebuild.sh); see tests/m5-rebuild
make down        # stop the cluster, keep data   |  make start  to resume
make destroy     # delete the cluster and all data (asks you to type the cluster name)
```
Everything listens on 127.0.0.1 only:
- Kubernetes API: 6550
- HTTP ingress: 8080
- HTTPS ingress: 8443
- local registry: 5001

## Milestones
| # | Milestone | Status |
|---|-----------|--------|
| M1 | Host inspection and dev environment | ✅ done ([evidence](tests/m1), [baseline](docs/host-inspection.md)) |
| M2 | Docker and infrastructure automation | ✅ done ([evidence](tests/m2), [ADR 0001](docs/adr/0001-k3d-opentofu-ansible-split.md), [versions](docs/versions.md)) |
| M3 | Kubernetes cluster and HR application | ✅ done ([evidence](tests/m3), [HR app](docs/hr-app.md)) |
| eBPF gate | Do eBPF tools work on the WSL2 kernel? | ✅ passed ([evidence](tests/ebpf-gate), [ADR 0002](docs/adr/0002-ebpf-gate.md)) |
| M4 | Kubernetes security and policies | ✅ done ([evidence](tests/m4), [security baseline](docs/security-baseline.md), [ADR 0003](docs/adr/0003-netpol-and-admission-control.md)) |
| M5 | Keycloak, MFA, RBAC and Vault | ✅ done ([evidence](tests/m5), [IAM](docs/iam.md), [secrets](docs/secrets.md), [ADR 0004](docs/adr/0004-identity-and-secrets.md)) |
| M6 | GitHub Actions and Trivy | 🟡 local part done ([evidence](tests/m6), [CI/CD](docs/cicd.md), [ADR 0005](docs/adr/0005-ci-supply-chain.md)); first GitHub run pending |
| M7 | Argo CD and GitOps | ✅ done locally ([evidence](tests/m7), [guide](docs/gitops.md), [ADR 0007](docs/adr/0007-gitops.md)); source switches to GitHub after the push |
| M8 | Prometheus, Grafana and Loki | ✅ done ([evidence](tests/m8), [guide](docs/observability.md), [ADR 0006](docs/adr/0006-observability.md), [runbooks](incident-response/README.md)) |
| M9 | Falco and incident response | ✅ done ([evidence](tests/m9), [guide](docs/runtime-security.md), [ADR 0008](docs/adr/0008-runtime-security.md), [playbooks](incident-response/README.md), [worked incident](incident-response/incidents/INC-2026-12-11-01.md)) |
| eBPF | Cilium, Hubble, Tetragon (independent module) | planned |
| M10 | Testing, documentation and presentation | planned |

## Repository layout
| Path | Contents |
|------|----------|
| `infrastructure/ansible/` | workstation toolchain (pinned, sha256-verified) |
| `infrastructure/k3d/` | cluster shape: 1 server + 2 agents, k3s v1.36.7 |
| `infrastructure/opentofu/00-cluster` | cluster lifecycle |
| `infrastructure/opentofu/10-baseline` | namespaces, Pod Security Admission, quotas, limits, default-deny NetworkPolicies, RBAC personas |
| `infrastructure/opentofu/20-platform` | cert-manager, lab CA ClusterIssuer, CloudNativePG operator, Kyverno |
| `infrastructure/opentofu/30-identity` | Keycloak (own chart, `infrastructure/platform/keycloak`) and Vault (official chart), their NetworkPolicies |
| `infrastructure/opentofu/40-realm` | realm "sentinel" as code: roles, groups, conditional MFA flows, clients |
| `infrastructure/opentofu/50-vault` | Vault as code: audit, Kubernetes auth, KV v2, database engine, policies |
| `kubernetes/policies/` | Kyverno policies (CEL) with offline tests in `tests/` |
| `applications/hr-api/` | FastAPI HR service, Dockerfile, hash-locked requirements, Alembic migrations, Helm chart |
| `.github/` | CI workflow (SHA-pinned actions) and Dependabot |
| `security/trivy/` | gate exceptions file and the deliberately vulnerable demo image |
| `scripts/ci-tools.sh`, `scripts/trivy-gate.sh` | pinned tool installer and the Trivy gate, shared by CI and the workstation |
| `infrastructure/opentofu/70-gitops` | Argo CD (no cluster-wide rights), in-cluster read-only Git mirror, NetworkPolicies |
| `gitops/` | Argo CD values, projects + root app (`bootstrap/`), Applications (`apps/`), mirror image |
| `infrastructure/opentofu/60-observability` | kube-prometheus-stack, Loki, Alloy, dashboards, monitoring NetworkPolicies |
| `monitoring/` | Helm values, Prometheus alert rules, Grafana dashboards (JSON) |
| `incident-response/` | alert runbooks |
| `scripts/k3d-refresh-binds.sh` | repairs Docker Desktop WSL bind mounts before `make start` |
| `docs/` | baseline, versions, guides, architecture decision records |
| `tests/` | raw evidence for each milestone |
