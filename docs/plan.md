# Project brief and plan (reconstructed), and what changed

The brief and the plan were written in chat on 2026-12-09, before the repository existed, and were never committed.
This file rebuilds them from that conversation (same content, condensed) so the repository records what was asked
and what was planned, then lists where the result differs and why.

## The brief (2026-12-09)
**Objective.** An integrated enterprise cloud and security platform on one Windows 11 PC that demonstrates
infrastructure as code, Kubernetes, IAM, secrets management, CI/CD, GitOps, vulnerability scanning, runtime
security, observability and incident response; reproducible and documented, for Cloud Security / DevSecOps
applications. Local-first, no paid cloud services, about 3 hours a day.

**Stack asked for.** WSL2 Ubuntu 24.04, Docker Desktop (one daemon), OpenTofu, Ansible, k3d, Helm, Keycloak with
MFA and RBAC, Vault, GitHub Actions, Trivy, Kyverno, Argo CD, Prometheus, Grafana, Loki, Alertmanager, Falco
(subject to a WSL2 kernel test).

**Namespaces.** production, development, security, monitoring, identity.

**Application.** A small HR service with employee and manager roles, secure APIs, persistent storage, Keycloak
login and audit logs; synthetic data only.

**Functional requirements.** 1 reproducible setup and teardown; 2 deployments, services, ingress, namespaces,
volumes; 3 RBAC, NetworkPolicies, quotas, workload restrictions; 4 central authentication, MFA, role-based
authorisation; 5 Vault, no hard-coded credentials; 6 CI with tests and Trivy; 7 GitOps deploy and rollback; 8
Kyverno admission policies; 9 Prometheus/Grafana monitoring; 10 Loki logging; 11 Falco runtime detection where
supported; 12 incident recording, investigation and remediation.

**Demonstration scenarios.** (1) an employee is denied an administrator-only resource; (2) a vulnerable test image
is rejected by the pipeline or admission; (3) controlled suspicious activity in an isolated container raises an
alert; (4) an analyst investigates through logs and dashboards; (5) a security fix is committed, scanned and
deployed through GitOps; (6) rollback and recovery. Script: [demo-script.md](demo-script.md).

**Rules.** Small testable milestones; never claim untested work; no secrets in Git; nothing exposed publicly; attacks
only inside the lab; ask before destructive or system-level changes; pin versions and explain them.

**Acceptance criteria.** Repeatable documented installation; working workloads; IAM authorisation and MFA shown; no
hard-coded secrets; automated scanning; enforced policies; GitOps deploy and rollback; dashboards and logs; at least
one verified detection; documented investigation and remediation; polished README and a demonstration video.

## The plan (2026-12-09)
- **Feasible** on the actual hardware (i5-13400F, 32 GB, 1 TB NVMe SSD; the brief assumed an HDD). Blockers then:
  WSL not installed; Falco on the WSL kernel unproven (test early; fallback: Falco's audit-log plugin).
- **Architecture.** WSL2 VM capped by `.wslconfig` (20 GB, 12 CPUs, 8 GB swap); Docker Desktop is the only
  daemon; k3d cluster with Traefik on 127.0.0.1 only; GitHub hosts the repo and CI; Argo CD *pulls*, so no inbound
  port is opened.
- **Ownership.** Ansible configures the workstation; OpenTofu creates the cluster and platform (and the Keycloak
  realm and Vault configuration as code); Argo CD deploys the application from Git.
- **Supply chain.** Trivy gate in CI; cosign keyless signing; Kyverno admits only signed images from GHCR.
- **Budget.** ~11 GB for everything (core 2.5, identity 2.5, security 1.5, GitOps 1, observability 3.5), one replica
  each, requests and limits everywhere, stages switched on separately.
- **Milestones** (~210 h): M1 host (12 h), M2 automation (18), M3 cluster and app (30), M4 Kubernetes security
  (20), M5 IAM and secrets (30), M6 CI (16), M7 GitOps (16), M8 observability (22), M9 runtime detection and IR
  (22), M10 proof and presentation (24).

## Plan versus result
| Planned | Result | Why |
|---|---|---|
| k3d 1 server + 1 agent | 1 server + 2 agents, 4 GB each | the server node filled up with Kyverno, Keycloak and Vault (M4/M5); apps moved to the agents |
| Postgres StatefulSet | CloudNativePG operator (official PostgreSQL image, one instance per environment) | a maintained operator instead of a hand-written StatefulSet; Bitnami charts were ruled out in the plan (M3) |
| Falco in namespace `security`; fallback audit plugin | Falco in its own namespace `runtime-security`, modern eBPF worked (eBPF gate) | `security` hosts Vault at PSA baseline; the agents need privileged PSA, so they are isolated and admitted by one Kyverno exception (ADR 0008) |
| Argo CD namespace `argocd`, pulling from GitHub | namespace `gitops`, pulling from an in-cluster read-only Git mirror | GitHub not signed in yet; `make gitops-repo` switches the source (docs/gitops.md) |
| Kyverno admits only cosign-signed GHCR images | **done 2026-12-11** for HR API images (`verify-image-signatures`, production Deny, development Audit) | first a stub, until GitHub Actions had signed images; CloudNativePG and Vault images are digest-pinned and registry-restricted, not signature-checked |
| Keycloak at `auth.localhost` | at `https://localhost:8443` | WSL and Go programs cannot resolve `*.localhost` names; a hosts-file change was avoided |
| A small web UI for the HR app | API only (interactive `/docs` in development; disabled in production) | time went to security; the brief allowed a simple app |
| Demonstration video, screenshots | **not made** | must be recorded by a person on the running lab; `screenshots/README.md` lists what to capture |
| Total ~11 GB | WSL used 7.1 GB with everything running (M9, `tests/m9/ram.txt`) | measured at every milestone |
| Tetragon / Cilium / Hubble (optional eBPF module) | Tetragon and Falco tested in the eBPF gate; Cilium/Hubble module not built | Falco covers the detection requirement; the module was planned for a separate disposable cluster (ADR 0002, 0008) |
