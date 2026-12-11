# Kubernetes security baseline (M4)

Each control is listed with what it does, the threat it mitigates and how it is tested. Evidence is in `tests/m4/`.
Run everything again with: `make test-policies test-netpol test-rbac` and `tests/m4/admission.sh`.

## Layers at a glance
```mermaid
flowchart LR
  subgraph Admission["Admission (who may create what)"]
    RBAC[RBAC personas] --> PSA[Pod Security Admission<br/>restricted / baseline] --> KY[Kyverno<br/>6 ValidatingPolicies]
  end
  subgraph Runtime["Runtime (what a running pod can reach)"]
    NP[NetworkPolicies<br/>default-deny + allow-lists]
    SC[securityContext<br/>non-root, read-only FS, no caps]
  end
  KY --> NP
  KY --> SC
```

## 1. Network: default-deny plus explicit allow-lists
| Control | Threat mitigated | Tested by |
|---|---|---|
| `default-deny-all` (ingress and egress) in production, development, identity, security and monitoring. Managed by OpenTofu stage 10 | A compromised pod scanning or attacking other services (lateral movement), and pulling tools from or sending data to the internet | `tests/m4/netpol.sh`: a dev pod cannot reach the prod DB, a prod pod cannot reach 1.1.1.1, and dev hr-api cannot reach the prod DB |
| `allow-dns-egress` to CoreDNS only | Keeps name resolution working without opening general egress | the same script: DNS resolves from both namespaces |
| `hr-api`: ingress only from Traefik (kube-system) on 8000; egress only to its own `hr-db` on 5432 | Bypassing the ingress (TLS, routing, path allow-list) or reaching other databases | prod probe → hr-api: BLOCKED; hr-api → own DB: OPEN |
| `hr-db`: ingress from hr-api and the CNPG operator; egress to the API server and its peers only | Anyone else reaching PostgreSQL directly | dev probe → dev DB (not hr-api): BLOCKED; CNPG still healthy and recovers a deleted primary |
| Kyverno `GeneratingPolicy` gives any **new** namespace the same deny + DNS pair, and puts them back if deleted | A hand-made namespace that starts wide open | `tests/m4/audit-mode-and-generate-check.txt`: generated, deleted, re-created |
| X-Forwarded-For is trusted only from the pod network (`FORWARDED_ALLOW_IPS=10.42.0.0/16`), and only Traefik can connect | Spoofing the client IP recorded in the audit log | spoofed header from localhost is ignored (netpol.sh) |

Enforcement was **proven before relying on it** (`tests/m4/netpol-enforcement-probe.txt`). The k3s embedded
kube-router controller blocked, re-allowed and egress-blocked traffic exactly as specified.

Monitoring scrape rules (Prometheus → 8000 and 9187) are commented placeholders in the chart, to be enabled in M8.

## 2. Admission: Pod Security Admission plus Kyverno
PSA is built in and cannot be switched off by a webhook outage. Kyverno adds the rules PSA cannot express.
The webhook order is: built-in PSA first, then Kyverno, so in production a pod must pass both.

| Policy (`kubernetes/policies/`) | Scope | Threat mitigated |
|---|---|---|
| `disallow-privileged-and-host` | all namespaces except kube-system and kyverno | Container escape to the node (privileged, host network/PID/IPC, hostPath, added capabilities). Covers platform namespaces where PSA only enforces `baseline` |
| `require-pod-hardening` | production, development | Root in container, writable filesystem for dropped tools, kernel capabilities. Adds `readOnlyRootFilesystem`, which PSA lacks |
| `require-requests-limits` | all namespaces except kube-system and kyverno | One pod exhausting the shared 20 GB node (noisy neighbour, DoS) |
| `disallow-latest-tag` | all namespaces except kube-system and kyverno | Mutable images: what runs differs from what was reviewed, and rollbacks are unreliable |
| `restrict-image-registries` | production, development | Typosquatted or attacker-controlled public images. Only `sentinel-registry:5000/`, `127.0.0.1:5001/`, `ghcr.io/<owner>/` and `ghcr.io/cloudnative-pg/` are allowed |
| `require-labels` | production, development | Unowned workloads: NetworkPolicies, dashboards and incident response depend on `app.kubernetes.io/name` and `part-of` |
| `restrict-sa-token-automount` (M9, after INC-2026-12-11-01) | production, development, sec-lab | A stolen Kubernetes API token: the pod must set `automountServiceAccountToken: false`, except ServiceAccount `hr-db` (CloudNativePG calls the API). A projected token for another audience (Vault Agent) is allowed |
| `generate-default-deny` | new namespaces | See the network section |
| `verify-image-signatures` (ImageValidatingPolicy, 2026-12-11) | production (Deny, fail closed), development (Audit) | A tampered or foreign HR API image, or one built outside CI: it must carry the cosign keyless signature of this repository's `ci.yml` on `main` (Fulcio certificate, Rekor log) and be pinned by digest. Locally built `hr-api` images are matched too, so they cannot bypass it. Rollout: Audit (reports flagged the then-running local images), signed image rolled out, Enforce ([evidence](../tests/github/image-signatures-rollout.txt)) |

**Rollout path used:** Audit (the background scan found 0 violations in existing workloads), then a check that
Audit really reports (a bad pod was admitted and reported), then Enforce.

**Tests:**
- `make test-policies`: offline `kyverno test`, 36 good/bad fixtures in M4 (44 since the INC-2026-12-11-01 token policy), the same command CI will run. A mutation check
  proved it fails when an expectation is wrong.
- `tests/m4/admission.sh`: live server-side dry runs against the real API server, 12/12. A rejection only counts if
  Kyverno or PSA produced it, not a YAML error.

Known nuance: in namespaces with a LimitRange, defaults are filled in **before** admission webhooks run, so a pod
without resources is admitted there with the defaults. The admission test documents this. Kyverno's
requests/limits rule is what protects namespaces without a LimitRange.

## 3. RBAC: personas instead of a shared admin
| Group | development | production | cluster-wide | Never |
|---|---|---|---|---|
| `sentinel:developers` | `sentinel-developer` since M5: deploy, logs; **no Secrets, no exec/port-forward, NetworkPolicies read-only** | `view`: read pods/logs, no Secrets | nothing | Secrets in production, exec/port-forward in production, RBAC or policies |
| `sentinel:security-analysts` | read | read | pods, logs, events, NetworkPolicies, RBAC objects, Kyverno policies and reports | **any** Secret, ConfigMaps, exec, changes |
| `sentinel:platform-admins` | all | all | `cluster-admin` | Day-to-day use. **Break-glass only**: the kubeconfig is named `BREAKGLASS-…` and kept apart |
| ServiceAccount `hr-api` | none | none | none | Any API access (it has no bindings and no mounted token) |

Since the M5 rebuild, people log in through **Keycloak** (OIDC, kubelogin; `docs/iam.md`): the Keycloak group
becomes the RBAC group (`developers` -> `sentinel:developers`), so the bindings above did not change. Access is
removed by disabling the user in Keycloak, and tokens live 5 minutes. The only client certificate left is the
break-glass admin (`make personas`, **7 days**, because Kubernetes cannot revoke a certificate).
Tested by `make test-rbac` (38-row expected-vs-actual matrix, developers and analysts with their OIDC tokens) and
`tests/m5/kubectl-oidc.sh`.

## Known gaps (tracked)
- ~~No API audit policy~~ **Closed in the M5 rebuild**: `infrastructure/k3d/apiserver/audit-policy.yaml`.
  Every request by a person is recorded at Metadata level (who, groups, verb, object, decision), Secrets and
  ConfigMaps only at Metadata (never their content), RBAC changes with the request body; health probes,
  leases, events and controller reads are skipped. Evidence: `tests/m5-rebuild/kubectl-oidc.txt`.
- The `kyverno`, `cert-manager` and `cnpg-system` namespaces have no default-deny yet. Their webhooks are
  called by the API server from the node network, which needs care. Planned as hardening.
- Kyverno runs with one admission replica and its webhook fails closed. While Kyverno is down, new pods in
  matching namespaces cannot be created. That is acceptable for a lab; production would run 3 replicas.
- ~~Developers can read Secrets in development~~ **Closed in M5**: custom role `sentinel-developer` (no Secrets,
  no exec) plus Kyverno `restrict-secret-references` (a developer's pod may not mount or reference a Secret);
  the app's database credentials come from Vault, not a Secret (`docs/secrets.md`).
- Identity and Vault namespaces (M5) have their own NetworkPolicies; Keycloak's management port (9000) is not
  routed and not reachable from other namespaces.
