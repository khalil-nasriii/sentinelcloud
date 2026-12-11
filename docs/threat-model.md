# Threat model (STRIDE)

Scope: the SentinelCloud lab as built (M1-M9) on one Windows 11 PC. It is a lab: everything binds to 127.0.0.1, data
is synthetic, and the person at the keyboard is the platform owner. The model still treats the platform as if it
held real HR data, because that is what it demonstrates.

## Assets
| Asset | Where | Why it matters |
|---|---|---|
| HR records, salaries, audit log | PostgreSQL (CloudNativePG) in `production` / `development` | confidentiality (salaries), integrity of the audit trail |
| Identities and MFA seeds | Keycloak (`identity`) and its database | whoever controls them controls every role |
| Database credentials, Vault unseal keys | Vault (`security`); unseal keys in `~/.sentinelcloud/vault/` (outside Git) | full data access |
| Deployment authority | Git `main` on GitHub (khalil-nasriii/sentinelcloud) -> Argo CD (`gitops`), pulled over HTTPS | whatever is in Git runs in production; branch protection makes every change a pull request with the 5 CI checks green, except admin pushes (bypass kept on for a solo repository) |
| Cluster admin | break-glass certificate (`~/.sentinelcloud/personas`), k3d admin kubeconfig | everything |
| Detection | Falco (`runtime-security`), audit shipper, Prometheus/Loki (`monitoring`) | blind spots hide everything else |

## Trust boundaries
```mermaid
flowchart LR
  U[Browser / kubectl<br/>on the PC] -->|TLS 127.0.0.1:8443| T[Traefik]
  T --> HR[hr-api]
  T --> KC[Keycloak]
  T --> VA[Vault]
  T --> G[Grafana / Argo CD]
  HR -->|dynamic creds| DB[(PostgreSQL)]
  HR -->|Vault Agent, k8s auth| VA
  U -->|kubectl 127.0.0.1:6550<br/>OIDC or break-glass cert| API[kube-apiserver]
  GIT[Git main] -->|make gitops-push<br/>platform-admin only| M[git mirror] --> AR[Argo CD] --> API
  CI[GitHub Actions<br/>pending] -.->|signed images| R[(registry)]
  subgraph cluster[k3d cluster: default-deny NetworkPolicies per namespace]
    T; HR; KC; VA; G; DB; API; M; AR
  end
```
Boundaries: host -> cluster (only 127.0.0.1 ports), namespace -> namespace (default-deny), pod -> API server
(RBAC, no token unless needed), Git -> cluster (only Argo CD applies, within AppProjects), supply chain -> cluster
(gate and admission).

## STRIDE
| Threat | Example in this platform | Controls (tested) | Residual risk |
|---|---|---|---|
| **S**poofing | forged or replayed JWT; token from another realm; stolen password | API validates signature, issuer, audience, expiry (tests/m5: tampered and foreign-realm tokens -> 401); TOTP for managers, HR admins, analysts, admins; brute-force lockout; X-Forwarded-For trusted only from Traefik | employees have no MFA (by design of the brief); break-glass certificate cannot be revoked before expiry (7 days) |
| **S** | spoofed client IP in the audit log | trusted proxy list = pod network, only Traefik can connect (tests/m4/netpol) | none known |
| **T**ampering | change the audit log; change production directly | audit table append-only at the database level (tests/m3); Argo CD self-heal reverts drift (tests/m7: 1-2 s); mirror refuses force-push and anonymous push | someone with platform-admin can push to the mirror; no branch protection until GitHub |
| **T** | tampered dependency or image | hash-locked Python dependencies (tampering stops the build, tests/m6); Trivy gate; digest-pinned base images; Kyverno registry allow-list and no `:latest`; HR API images must carry CI's cosign keyless signature and a digest (Kyverno, production; tests/github/image-signatures.txt) | CloudNativePG and Vault images are digest-pinned, not signature-checked; signature checks need GHCR and Sigstore reachable (fail closed) |
| **R**epudiation | "I did not open that shell" | Kubernetes API audit log in Loki with user and groups (tests/m9); app audit log with actor and request ID; Vault audit device | the API audit log on the node is root-only but local; no off-host copy |
| **I**nformation disclosure | developer reads production secrets; app pod token used against the API; DB password in Git | RBAC matrix (tests/m4/m5: developers cannot read Secrets or exec); `automountServiceAccountToken: false`, enforced by Kyverno `restrict-sa-token-automount` in the app namespaces and sec-lab (tests/m9); Vault dynamic DB credentials (1 h prod, 2 min dev); gitleaks over full history; secrets only in `~/.sentinelcloud` | Kubernetes Secrets in etcd are not encrypted at rest (k3s default); Grafana/Argo CD break-glass passwords stored in files on the PC |
| **I** | lateral movement from a compromised pod | default-deny NetworkPolicies, explicit allow-lists (tests/m4, m5, m7, m8 netpol suites) | DNS egress is open to CoreDNS in every namespace |
| **D**enial of service | runaway pod fills a node; request flood | ResourceQuotas, LimitRanges, requests/limits required by Kyverno; preStop drain for zero-downtime rollouts (tests/m7) | one PC, one kernel: a host or WSL failure stops everything; no rate limiting at Traefik |
| **E**levation of privilege | privileged pod, hostPath, added capabilities; container escape | PSA `restricted` on app namespaces; Kyverno `disallow-privileged-and-host` everywhere except kube-system/kyverno; one audited exception for Falco with compensating checks and expiry (tests/m9: 12 boundary checks); non-root, read-only root FS, drop ALL | Falco runs with BPF/PERFMON/SYS_PTRACE/SYS_RESOURCE on every node; audit shipper runs as uid 0 (both inside the exception) |
| **E** | Argo CD used to deploy into `security` or `identity` | AppProjects restrict destinations; Argo CD's ServiceAccount has no rights outside app namespaces (tests/m7) | a platform admin can change AppProjects (by design) |

## Detection coverage (M9)
Runtime: interactive shell, credential search, sensitive-file reads (successful only), API contact from workloads,
fileless execution, dropped binaries, plus the rest of the upstream Falco rules. API: exec/attach/port-forward,
401/403, writes to Secrets, RBAC, NetworkPolicies and Kyverno objects; exec/attach/port-forward with a client
certificate (break-glass) alerts on its own (`BreakGlassExec`, INC-2026-12-11-01 follow-up 4), independent of Falco.
Gaps: refused file reads, TOCTOU races on this kernel, anything Falco would see during a Falco outage (PB-05), and
break-glass actions other than exec/attach/port-forward (for example reading Secrets with the certificate) are
logged but do not alert.

## Out of scope
Physical access to the PC, Windows host compromise, Docker Desktop vulnerabilities, a malicious platform owner.
Exposure to the internet is out of scope by construction (127.0.0.1 only).
