# SentinelCloud

A local-first enterprise cloud and DevSecOps platform on one Windows 11 PC: a hardened Kubernetes cluster built
from code, an HR application behind Keycloak (MFA) and Vault, a CI security gate, GitOps delivery with Argo CD,
policy enforcement with Kyverno, Prometheus/Grafana/Loki observability, and runtime threat detection with Falco,
with incident-response playbooks and a fully worked incident.

> **Status (2026-12-11): M1-M9 done and tested; M10 documentation done.** Repository:
> https://github.com/khalil-nasriii/sentinelcloud. GitHub Actions builds, scans, signs (cosign keyless) and
> publishes `ghcr.io/khalil-nasriii/hr-api`; Argo CD deploys from this GitHub repository. The whole lab was
> destroyed and rebuilt from code in 14 minutes, then every suite re-run ([`tests/rebuild-final`](tests/rebuild-final/README.md)).
> The HR API runs that CI-signed image, pinned by digest; Kyverno refuses unsigned or wrongly signed HR images
> in production ([`tests/github`](tests/github/image-signatures.txt)). `main` is branch-protected.
> Not done yet: the demonstration video and screenshots. Everything claimed below has raw evidence in
> [`tests/`](tests/); failures are kept there too.

## Executive summary
| Question | Answer |
|---|---|
| What is it? | A small, real platform: 3-node k3d cluster, 15 namespaces, 41 running pods, everything as code (OpenTofu stages 00-80, Ansible, Helm, Argo CD). |
| What does it prove? | That the security controls work, not that they are installed: each one has a negative test (refused login, refused pod, refused image, refused network path, detected attack). |
| The six demo scenarios | employee denied an admin resource; vulnerable image rejected; suspicious activity detected; analyst investigation; security fix through GitOps; rollback. [Script](docs/demo-script.md), runnable with `scripts/demo.sh`. |
| How big? | WSL uses **7.1 GB** with every component running (`tests/m9/ram.txt`); the cluster nodes are capped at 4 GB each. |
| Exposure | Nothing listens beyond 127.0.0.1. Synthetic data only. Attacks only inside the isolated `sec-lab` namespace. |

## Architecture
```mermaid
flowchart LR
  subgraph host["Windows 11 + WSL2 (Ubuntu 24.04) + Docker Desktop"]
    U[Browser / kubectl<br/>127.0.0.1 only]
    subgraph k3d["k3d cluster 'sentinel' (1 server + 2 agents)"]
      TR[Traefik :8443]
      subgraph apps["production / development"]
        HR[HR API<br/>FastAPI] --> DB[(PostgreSQL<br/>CloudNativePG)]
      end
      KC[Keycloak<br/>OIDC + TOTP]
      VA[Vault<br/>dynamic DB creds]
      KY[Kyverno + PSA<br/>admission]
      AR[Argo CD]
      MON[Prometheus, Alertmanager,<br/>Grafana, Loki, Alloy]
      FA[Falco eBPF<br/>+ API audit shipper]
    end
  end
  GH[GitHub repo + Actions<br/>tests, Trivy, SBOM, cosign, GHCR] -->|Argo CD pulls over HTTPS| AR
  U --> TR --> HR & KC & VA & MON & AR
  HR -. JWT .-> KC
  HR -. Vault Agent .-> VA
  AR -->|sync from Git| apps
  FA --> MON
  HR --> MON
```
More diagrams (namespaces, delivery, detection): [`architecture/`](architecture/README.md).
Threat model (STRIDE): [`docs/threat-model.md`](docs/threat-model.md).

## Technology choices
| Need | Choice | Why (details in the ADRs) |
|---|---|---|
| Cluster | k3d (k3s v1.36.7) | lightest certified Kubernetes; NetworkPolicy enforcement, Traefik and local storage included; created and deleted by one command ([ADR 0001](docs/adr/0001-k3d-opentofu-ansible-split.md)) |
| Provisioning | OpenTofu, in stages | open-source Terraform; one state per layer, so a layer can be rebuilt alone |
| Workstation | Ansible | pinned, checksum-verified CLIs, idempotent ([versions](docs/versions.md)) |
| Identity | Keycloak 26.8 | OIDC for the app **and** kubectl; conditional TOTP per role; realm as code ([ADR 0004](docs/adr/0004-identity-and-secrets.md)) |
| Secrets | Vault 2.2 + Agent Injector | short-lived database logins per pod (1 h prod, 2 min dev); nothing in Kubernetes Secrets or Git |
| Policy | Pod Security Admission + Kyverno 1.20 (CEL) | PSA for the baseline, Kyverno for what PSA cannot express (registries, tags, labels, limits, generated default-deny) ([ADR 0003](docs/adr/0003-netpol-and-admission-control.md)) |
| Supply chain | Trivy gate, hash-locked deps, SBOM, cosign keyless | fail on fixable HIGH/CRITICAL; sign by digest from CI's identity ([ADR 0005](docs/adr/0005-ci-supply-chain.md)) |
| Delivery | Argo CD, app-of-apps, AppProjects | pull-based (no inbound port), drift reverted, rollback = `git revert` ([ADR 0007](docs/adr/0007-gitops.md)) |
| Observability | kube-prometheus-stack, Loki, Alloy | standard stack, Alloy instead of the deprecated Promtail ([ADR 0006](docs/adr/0006-observability.md)) |
| Runtime security | Falco 0.45.2, modern eBPF, least privilege | worked on the WSL2 kernel in the eBPF gate; no privileged mode ([ADR 0002](docs/adr/0002-ebpf-gate.md), [ADR 0008](docs/adr/0008-runtime-security.md)) |

## Hardware and resources
Tested on: i5-13400F (10 cores), 32 GB RAM, 1 TB NVMe SSD, Windows 11 Pro 26300, WSL kernel 6.18.58.1.
`.wslconfig`: 20 GB, 12 CPUs, 8 GB swap. Measured with everything running (2026-12-11): WSL 7.1 GB used; nodes
server-0 3.5 GB, agent-0 3.4 GB, agent-1 2.7 GB (of 4 GB each). Per-milestone measurements: `tests/m*/ram.txt`.
Minimum to reproduce: 16 GB RAM may work with `make observability-metrics` (no Loki) and without M9; untested.

## Installation from a clean machine
Prerequisites (you, once): Windows 11 with virtualization; `wsl --install -d Ubuntu-24.04` (admin, reboot);
Docker Desktop with WSL integration for Ubuntu-24.04; `.wslconfig` as above; clone this repository into the WSL
file system (`~/src/sentinelcloud`, not `/mnt/c` and not OneDrive).
```bash
make bootstrap        # Ansible: pinned toolchain (asks for your sudo password); make doctor prints versions
make lab              # everything in one go, timed: cluster, platform, policies, Keycloak, Vault (init + unseal),
                      #   apps, personas, observability (M8), Argo CD from GitHub (M7), Falco (M9)
                      #   14 min 20 s with a warm image cache (tests/rebuild-final)
make ca               # export the lab root CA; import it into Windows "Trusted Root" to browse without warnings
make ci               # M6 locally: gitleaks, linters, tests, Trivy gate, negative gate test
```
`make observability`, `make gitops` and `make runtime-security` re-apply a single layer. On a fork, point Argo CD
at your repository first: `make gitops-repo URL=https://github.com/<you>/sentinelcloud.git`, commit, push.
Vault unseal keys and every generated password stay in `~/.sentinelcloud/` (mode 0600), never in the repository.
After a PC restart: `make start` then `make vault-unseal`. Stop: `make down` (keeps data). Delete:
`make destroy` (asks for the cluster name; identity state is archived, not deleted).

> Proven 2026-12-11: `make destroy` (3 min 41 s), then `make lab` (14 min 20 s, no manual step), then every
> live suite: [tests/rebuild-final](tests/rebuild-final/README.md).

Browser URLs (all 127.0.0.1; "/" redirects to the page in brackets):
| What | URL | Login |
|---|---|---|
| HR API, production | https://hr.localhost:8443 (`/healthz`; the API is `/api/v1/...` with a Keycloak token) | `scripts/demo.sh 1` shows it |
| HR API, development | https://hr-dev.localhost:8443 (`/docs`, the interactive API page; production does not route it) | |
| Keycloak admin console | https://localhost:8443 (`/admin/`) | `~/.sentinelcloud/keycloak/bootstrap-admin.env` |
| Keycloak account page (demo users) | https://localhost:8443/realms/sentinel/account/ | `~/.sentinelcloud/keycloak/users.json` (password, TOTP seed) |
| Grafana | https://grafana.localhost:8443 | `make grafana-password` (where it is stored) |
| Argo CD | https://argocd.localhost:8443 | `make argocd-password` |
| Vault | https://vault.localhost:8443 | |

Kubernetes API 127.0.0.1:6550, registry 127.0.0.1:5001. Passwords are never printed; read the file in Ubuntu.

## Configuration
| What | Where |
|---|---|
| Cluster shape, k3s version | `infrastructure/k3d/`, `infrastructure/opentofu/00-cluster` |
| Namespaces, PSA levels, quotas, default-deny, RBAC personas | `infrastructure/opentofu/10-baseline` |
| Realm, roles, MFA flows, clients | `infrastructure/opentofu/40-realm` ([IAM](docs/iam.md)) |
| Vault auth, policies, database roles and TTLs | `infrastructure/opentofu/50-vault` ([secrets](docs/secrets.md)) |
| Admission policies | `kubernetes/policies/` (+ offline tests), exceptions in `exceptions/` |
| Releases (image tag per environment) | `applications/hr-api/chart/values-{dev,prod}.yaml`, via `make release` ([GitOps](docs/gitops.md)) |
| Alert rules, dashboards, log pipeline | `monitoring/` ([observability](docs/observability.md)) |
| Falco rules and tuning | `security/falco/` ([runtime security](docs/runtime-security.md)) |
| Trivy gate exceptions | `security/trivy/trivyignore.yaml` (empty; rules for an entry: one CVE, a reason, expiry within 30 days) |

## Security architecture
Layers, each tested by trying to break it:
1. **Identity**: Keycloak OIDC for users and kubectl; TOTP for managers, HR admins, analysts and admins; lockout.
   The API validates every token itself and records every refusal ([IAM](docs/iam.md), `tests/m5`).
2. **Authorisation**: app roles (employee, manager, hr-admin); Kubernetes RBAC personas (developer, analyst,
   platform admin) checked with an `auth can-i` matrix (`tests/m4`, `tests/m5`).
3. **Secrets**: Vault dynamic credentials, rotation without restart, sealed after restart (`tests/m5/vault.txt`).
4. **Workloads**: PSA restricted, Kyverno (no privileged/host access, hardening, limits, registries, no `:latest`),
   non-root, read-only root filesystem ([baseline](docs/security-baseline.md), `tests/m4`).
5. **Network**: default-deny in every namespace, explicit allow-lists, tested for lateral movement and egress.
6. **Supply chain**: hash-locked dependencies, Trivy gate, SBOM, digest-pinned bases, cosign keyless signing in CI
   and signature verification at admission ([CI/CD](docs/cicd.md), `tests/m6`, `tests/github`).
7. **Delivery**: only Argo CD changes workloads, limited by AppProjects and RBAC; drift reverted (`tests/m7`).
8. **Detection and response**: Prometheus alerts, Loki logs, Falco runtime events, API audit log, playbooks and
   a worked incident ([incident response](incident-response/README.md), `tests/m8`, `tests/m9`).

## CI/CD and GitOps workflow
`make ci` (and `.github/workflows/ci.yml`, SHA-pinned actions): gitleaks over the whole history -> actionlint,
hadolint, tofu fmt/validate, helm lint, Kyverno tests -> unit tests -> build -> Trivy gate + SBOM -> negative gate
test -> (GitHub only) push to GHCR, cosign keyless signing, SBOM attestation.
Release: `make release ENV=prod TAG=<sha>` = find the GHCR image CI published for that commit, check its signature
with cosign, commit repository + tag + digest, push, wait for the rollout (Kyverno checks the signature again). Rollback: `git revert <release commit>` and push. Details: [CI/CD](docs/cicd.md), [GitOps](docs/gitops.md).

## Monitoring and alerts
Prometheus scrapes the HR API, Kubernetes, Argo CD and Falco; Alertmanager routes `category: security` alerts to
receiver `security`. Rules (with promtool unit tests): HRApiDown, HRApiHighErrorRate, HRApiSlowRequests,
HRApiAccessDeniedBurst, K3dNodeMemoryHigh, MonitoringQuotaNearlyFull, the six Falco rules (critical/security
events, shell, API contact, Falco down, dropped events) and BreakGlassExec (API audit log: exec, attach or
port-forward with a client certificate instead of Keycloak). Dashboards: *HR API*, *Security investigation*.
Guide: [observability](docs/observability.md), [runtime security](docs/runtime-security.md).

## Incident response
[Playbooks](incident-response/README.md) for every security alert (PB-01 shell in container ... PB-05 detector
blind) and the worked incident [INC-2026-12-11-01](incident-response/incidents/INC-2026-12-11-01.md): detected in
32 s, investigated in Loki/Grafana (Falco + API audit log named the user), fixed by a Git commit that Argo CD
applied in 3 s, verified on the new pod. Both of its open follow-ups are done: Kyverno now refuses application
pods that would get a Kubernetes API token, and break-glass use raises `BreakGlassExec` on its own.

## Test evidence index
| Area | Suite (re-run with) | Latest result | Evidence |
|---|---|---|---|
| Host, toolchain | `make doctor` | pass | [tests/m1](tests/m1), [tests/m2](tests/m2) |
| eBPF on WSL2 | `tests/ebpf-gate/gate.sh` | Falco and Tetragon pass | [tests/ebpf-gate](tests/ebpf-gate) |
| HR app, persistence, audit log | `tests/m3/e2e.sh`, unit tests (`make test`) | e2e 15/15; 43 unit tests (52 after the M7 fix) | [tests/m3](tests/m3), [tests/m7](tests/m7/security-fix-build.txt) |
| Admission, NetworkPolicies, RBAC | `make test-policies test-netpol test-rbac`, `tests/m4/admission.sh` | 44/44 policy tests (36 in M4, +8 token policy); all suites pass | [tests/m4](tests/m4), [token policy](tests/m9/token-policy-rollout.txt) |
| IAM, MFA, Vault | `make test-m5` | 46/46 IAM, 33/33 Vault | [tests/m5](tests/m5), [rebuild](tests/m5-rebuild) |
| CI pipeline (local) | `make ci` | pass; vulnerable image blocked | [tests/m6](tests/m6) |
| CI pipeline (GitHub) | push to `main` | all 5 jobs green ([run](https://github.com/khalil-nasriii/sentinelcloud/actions/runs/48867816289)); signature + SBOM verified with cosign | [tests/github](tests/github) |
| GitOps | `make test-m7` | 43/43 with the GitHub source (40/40 with the mirror) | [tests/m7](tests/m7), [GitHub source](tests/github/test-m7-github-source.txt) |
| Image signatures at admission | `tests/github/image-signatures.sh` | 11/11: signed admitted; tag-only, unsigned, wrong signer refused; Audit -> Enforce rollout | [tests/github](tests/github/image-signatures.txt), [rollout](tests/github/image-signatures-rollout.txt), [regression](tests/github/regression-signatures/suites.txt) |
| Full rebuild from scratch | `make destroy`, `make lab`, every suite | see the rebuild README | [tests/rebuild-final](tests/rebuild-final/README.md) |
| Observability | `make test-m8` | 23/23 | [tests/m8](tests/m8), [M9 regression](tests/m9/regression-m8.txt) |
| Runtime security | `make test-m9` | 36/36 (first run 31/35, kept) | [tests/m9](tests/m9/README.md) |
| Incident follow-ups (token policy, break-glass alert) | `tests/m9/token-policy.sh`, `tests/m9/breakglass.sh` | 7/7, 8/8 (four broken test runs kept and explained) | [token](tests/m9/token-policy.txt), [break-glass](tests/m9/breakglass.txt) |
| Demo scenarios 1-4 | `scripts/demo.sh 1..4` | as expected | [tests/m10](tests/m10) |

## Known limitations
- **Signature checks need the internet**: Kyverno fetches signatures from GHCR and the Sigstore trust root and
  Rekor log; offline, new production HR pods are refused (fail closed; running pods continue). Only HR API images
  are signature-checked; CloudNativePG and Vault images are digest-pinned and registry-restricted, not verified.
  Development checks in Audit only, so local builds still run there.
- **Single machine, single kernel**: no high availability; three k3d nodes share one kernel (Falco de-duplicates,
  ADR 0008). A Windows or WSL failure stops everything.
- **Kubernetes Secrets are not encrypted at rest** (k3s default); the sensitive ones (DB credentials) come from Vault.
- **Vault is unsealed by hand** from key shares on the same PC (`make vault-unseal`); no auto-unseal.
- **Break-glass certificate** (7 days) cannot be revoked early; employees have no MFA (only privileged roles do).
- **Falco on this kernel**: no TOCTOU-mitigation tracepoints; refused file reads are not detected.
- **BreakGlassExec noise**: the lab's test scripts exec with the k3d admin kubeconfig, so the alert fires for
  `user="system:admin"` during every test run. A real cluster would give automation its own non-certificate identity.
- **No node-exporter** (needs host access our policies forbid); host metrics come from Docker/WSL tools.
- **Cilium/Hubble/Tetragon module** not built (Tetragon tested only in the eBPF gate).
- **No demo video or screenshots yet** ([what to capture](screenshots/README.md)).
- The plan and its differences from the result: [docs/plan.md](docs/plan.md).

## Troubleshooting
[docs/troubleshooting.md](docs/troubleshooting.md), plus a table in each component guide.

## Repository layout
| Path | Contents |
|------|----------|
| `infrastructure/ansible/` | workstation toolchain (pinned, sha256-verified) |
| `infrastructure/k3d/` | cluster shape (`sentinel.yaml`), API-server audit policy and OIDC authentication template |
| `infrastructure/opentofu/00-cluster` ... `80-runtime-security` | one stage per layer: cluster, baseline, platform, identity, realm, Vault, observability, GitOps, runtime security |
| `kubernetes/policies/` | Kyverno policies (CEL), offline tests, the single exception |
| `applications/hr-api/` | FastAPI HR service, Dockerfile, hash-locked requirements, migrations, Helm chart |
| `gitops/` | Argo CD values, AppProjects + root app, Applications, sec-lab target, mirror image |
| `monitoring/` | alert rules, dashboards (JSON), Loki/Alloy configuration |
| `security/` | Falco values and rules, Trivy gate exceptions and the vulnerable demo image |
| `incident-response/` | runbooks, playbooks PB-01..05, incident records |
| `.github/` | CI workflow (SHA-pinned actions), Dependabot |
| `scripts/` | Make helpers: rebuild, Vault, personas, releases, demo |
| `architecture/`, `docs/` | diagrams; guides, ADRs, versions, plan, threat model, demo script |
| `tests/` | raw evidence per milestone |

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
| eBPF | Cilium, Hubble, Tetragon (optional module) | not built |
| M10 | Testing, documentation and presentation | 🟡 documentation, demo script and evidence index done; video and screenshots pending |
