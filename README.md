# SentinelCloud

A local-first enterprise cloud and DevSecOps platform running on one Windows 11 PC.
It covers Kubernetes (k3d), infrastructure as code (OpenTofu and Ansible), IAM (Keycloak with MFA), secrets (Vault),
CI/CD (GitHub Actions and Trivy), GitOps (Argo CD), policy (Kyverno), observability (Prometheus, Grafana and Loki),
and runtime security with eBPF (Cilium/Hubble, Tetragon and Falco).

> Status: **Milestone 1: host and development environment.** Nothing beyond M1 is claimed as working yet.

## Milestones
| # | Milestone | Status |
|---|-----------|--------|
| M1 | Host inspection and dev environment | in progress |
| M2 | Docker and infrastructure automation | planned |
| M3 | Kubernetes cluster and HR application | planned |
| M4 | Kubernetes security and policies | planned |
| M5 | Keycloak, MFA, RBAC and Vault | planned |
| M6 | GitHub Actions and Trivy | planned |
| M7 | Argo CD and GitOps | planned |
| M8 | Prometheus, Grafana and Loki | planned |
| M9 | Falco and incident response | planned |
| eBPF | Cilium, Hubble, Tetragon (independent module) | planned |
| M10 | Testing, documentation and presentation | planned |

See [docs/host-inspection.md](docs/host-inspection.md) for the verified host baseline.
