# ADR 0003: NetworkPolicy engine and admission controller

- Status: accepted (2026-12-10)
- Evidence: `tests/m4/`

## 1. NetworkPolicy enforcement: k3s embedded kube-router (not Calico)

**Options**
| Option | For | Against |
|---|---|---|
| **k3s embedded controller (kube-router) + flannel** | Already in the cluster, no rebuild, no extra RAM; enforces standard `networking.k8s.io/v1` policies | No L7 rules, no cluster-wide policy kind, no flow logs |
| Calico | Global policies, richer selectors, flow logs | Replaces the CNI, so the core cluster must be rebuilt (approval needed); ~300–500 MB more RAM |
| Cilium | L7 policies, Hubble flow visibility, eBPF | Same rebuild cost. It belongs to the separate eBPF module cluster (ADR 0002), not the core platform |

**Decision:** kube-router. Before choosing it, a throwaway namespace proved it enforces ingress deny, a selective allow
and egress deny (`tests/m4/netpol-enforcement-probe.txt`). Standard NetworkPolicy objects are portable: the same
YAML works on Calico or Cilium if we ever switch. Flow visibility comes from Hubble in the eBPF module.

## 2. Admission control: PSA plus Kyverno (not PSA alone, not Gatekeeper)

| Option | For | Against |
|---|---|---|
| PSA alone | Built in, cannot fail open or closed | Only the three fixed profiles: cannot check registries, tags, labels, `readOnlyRootFilesystem` or resources, and cannot generate objects |
| OPA Gatekeeper | Mature; Rego is very expressive | Rego is a separate language to learn and review; generating resources needs extra tooling |
| **Kyverno 1.20** | Policies are Kubernetes YAML with CEL expressions (the same language as built-in ValidatingAdmissionPolicy); validate and generate in one tool; `kyverno test` gives offline unit tests for CI; reports as PolicyReports | Another webhook in the request path (fails closed); one more component to run (~250 MB) |

**Decision:** keep PSA as the non-bypassable floor and add Kyverno for everything else.

**Note on Kyverno 1.20:** it no longer runs the legacy `kyverno.io` `ClusterPolicy` type, and the API now rejects
creating one. All policies here use the CEL-based `policies.kyverno.io/v1` types (`ValidatingPolicy`,
`GeneratingPolicy`). Any blog-era `ClusterPolicy` examples must be migrated before use.

## 3. Human access: groups plus short-lived client certificates until OIDC
Bindings target **groups** (`sentinel:developers` and the others), never individual users. In the lab, users get
7-day client certificates from the cluster's CSR API. They cannot be revoked, hence the short validity. Keycloak OIDC
(M5) issues tokens carrying the same groups, so the bindings stay as they are when the identity source changes.
