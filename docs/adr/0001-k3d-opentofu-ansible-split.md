# ADR 0001: Tool ownership: Ansible vs OpenTofu vs k3d vs Argo CD

- Status: accepted (M2, 2026-12-10)

## Context
SentinelCloud uses several automation tools whose scopes overlap. If two tools manage the same object,
they fight each other (drift, flapping) and nobody can say what the source of truth is.

## Decision
| Layer | Owner | Source of truth |
|-------|-------|-----------------|
| Workstation (packages, CLI versions, shell setup) | **Ansible** | `infrastructure/ansible/` |
| Cluster shape (nodes, k3s version, ports, registry) | **k3d config file** | `infrastructure/k3d/sentinel.yaml` |
| Cluster lifecycle (create, replace, destroy) | **OpenTofu stage 00** | `infrastructure/opentofu/00-cluster` |
| Platform baseline (namespaces, PSA labels, quotas, limits; later the platform Helm releases, Keycloak realm, Vault policies) | **OpenTofu stage 10+** | `infrastructure/opentofu/10-baseline` |
| Applications and Kyverno policies (M7+) | **Argo CD** (GitOps) | `gitops/` |

Rules:
1. Ansible configures *machines*. OpenTofu provisions *infrastructure and platform APIs*. Argo CD delivers *workloads*.
2. Each object has exactly one owner. Nothing applied by Argo CD is also in OpenTofu state.
3. Stages are separate root modules with separate state. A provider is never configured from a resource
   created in the same apply (the kubeconfig does not exist at plan time).

## Why OpenTofu wraps k3d with `terraform_data` + `local-exec`
There is no official k3d provider, and community providers lag k3d releases. k3d already has a
declarative config file. OpenTofu tracks a hash of that file (`triggers_replace`), so editing it plans a
replacement, and `tofu destroy` runs `k3d cluster delete`. The trade-off: OpenTofu cannot detect drift
*inside* the cluster shape (for example, someone deleting a node by hand). `make status` covers that.

## Consequences
- `make destroy && make up` rebuilds everything from Git in about 30 seconds (measured in M2).
- Local state lives in `.state/` (git-ignored). This is fine for a single-operator lab. A team would use a
  remote backend with locking.
