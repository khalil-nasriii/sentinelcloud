# SentinelCloud

A local-first enterprise cloud and DevSecOps platform running on one Windows 11 PC.
It covers Kubernetes (k3d), infrastructure as code (OpenTofu and Ansible), IAM (Keycloak with MFA), secrets (Vault),
CI/CD (GitHub Actions and Trivy), GitOps (Argo CD), policy (Kyverno), observability (Prometheus, Grafana and Loki),
and runtime security with eBPF (Cilium/Hubble, Tetragon and Falco).

> **Status: M4 complete.** Only what is listed as done below has been tested. Evidence is in `tests/`.

## Quick start (WSL2 Ubuntu 24.04 with Docker Desktop WSL integration)
```bash
make bootstrap   # Ansible: install the pinned toolchain (asks for your sudo password)
make doctor      # print every tool version
make up          # OpenTofu: cluster, namespace baseline, cert-manager + lab CA, CloudNativePG (~60 s)
make status
make test push   # HR API: lint + 29 tests, build, push to 127.0.0.1:5001 (tag = git SHA)
make dev-issuer deploy-dev deploy-prod   # https://hr-dev.localhost:8443 and https://hr.localhost:8443
make ca          # export the lab root CA; then: tests/m3/e2e.sh
make policies    # Kyverno policies (MODE=Audit|Enforce); make test-policies test-netpol test-rbac
make personas    # 7-day lab kubeconfigs for developer / analyst / break-glass admin (~/.sentinelcloud/personas)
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
| M5 | Keycloak, MFA, RBAC and Vault | next |
| M6 | GitHub Actions and Trivy | planned |
| M7 | Argo CD and GitOps | planned |
| M8 | Prometheus, Grafana and Loki | planned |
| M9 | Falco and incident response | planned |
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
| `kubernetes/policies/` | Kyverno policies (CEL) with offline tests in `tests/` |
| `applications/hr-api/` | FastAPI HR service, Dockerfile, Alembic migrations, Helm chart |
| `docs/` | baseline, versions, architecture decision records |
| `tests/` | raw evidence for each milestone |
