# SentinelCloud

A local-first enterprise cloud and DevSecOps platform running on one Windows 11 PC.
It covers Kubernetes (k3d), infrastructure as code (OpenTofu and Ansible), IAM (Keycloak with MFA), secrets (Vault),
CI/CD (GitHub Actions and Trivy), GitOps (Argo CD), policy (Kyverno), observability (Prometheus, Grafana and Loki),
and runtime security with eBPF (Cilium/Hubble, Tetragon and Falco).

> **Status: M2 complete.** Only what is listed as done below has been tested. Evidence is in `tests/`.

## Quick start (WSL2 Ubuntu 24.04 with Docker Desktop WSL integration)
```bash
make bootstrap   # Ansible: install the pinned toolchain (asks for your sudo password)
make doctor      # print every tool version
make up          # OpenTofu: create the k3d cluster and the namespace baseline (~30 s)
make status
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
| M3 | Kubernetes cluster and HR application | next |
| M4 | Kubernetes security and policies | planned |
| M5 | Keycloak, MFA, RBAC and Vault | planned |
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
| `infrastructure/opentofu/10-baseline` | namespaces, Pod Security Admission, quotas, limits |
| `docs/` | baseline, versions, architecture decision records |
| `tests/` | raw evidence for each milestone |
