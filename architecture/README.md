# Architecture

Diagrams of the platform as deployed (checked against the running cluster on 2026-12-11). Decisions and their
reasons are in [`docs/adr/`](../docs/adr/); the plan they came from is in [`docs/plan.md`](../docs/plan.md).

## 1. Host and cluster
```mermaid
flowchart TB
  subgraph win["Windows 11 (PEXA: i5-13400F, 32 GB, NVMe SSD)"]
    BR[Browser] 
    subgraph wsl["WSL2 VM, capped by .wslconfig: 20 GB RAM, 12 CPUs"]
      UB["Ubuntu 24.04 workstation<br/>Ansible-pinned CLIs: tofu, kubectl, helm, k3d,<br/>trivy, cosign, kyverno, argocd, vault, gitleaks"]
      subgraph dd["Docker Desktop engine (the only Docker daemon)"]
        REG[(registry<br/>127.0.0.1:5001)]
        subgraph k3d["k3d cluster 'sentinel': k3s v1.36.7, 1 server + 2 agents, 4 GB each"]
          S[server-0<br/>control plane, Falco, audit shipper]
          A0[agent-0]
          A1[agent-1]
        end
      end
    end
  end
  BR -->|https 127.0.0.1:8443| k3d
  UB -->|kubectl 127.0.0.1:6550| k3d
  UB -->|OpenTofu stages 00-80| k3d
```

## 2. Namespaces and what runs there
```mermaid
flowchart LR
  subgraph ingress[kube-system]
    TR[Traefik<br/>127.0.0.1:8443]
  end
  subgraph production["production (PSA restricted)"]
    P1[hr-api x2<br/>+ Vault Agent] --> P2[(hr-db<br/>CloudNativePG)]
  end
  subgraph development["development (restricted)"]
    D1[hr-api] --> D2[(hr-db)]
  end
  subgraph identity["identity (baseline)"]
    KC[Keycloak] --> KDB[(keycloak-db)]
  end
  subgraph security["security (baseline)"]
    V[Vault + Agent Injector]
  end
  subgraph monitoring["monitoring (baseline)"]
    PR[Prometheus] --> AM[Alertmanager]
    LO[(Loki)]
    AL[Alloy] --> LO
    GR[Grafana]
  end
  subgraph gitops["gitops (restricted)"]
    GM[git mirror] --> AR[Argo CD]
  end
  subgraph rts["runtime-security (privileged, one Kyverno exception)"]
    FA[Falco x3] 
    AS[audit shipper]
  end
  subgraph lab["sec-lab (restricted)"]
    LT[lab-target]
  end
  TR --> P1 & D1 & KC & V & GR & AR
  P1 -. dynamic DB creds .-> V
  P1 -. JWT validation .-> KC
  AR -->|applies| production & development & lab
  FA --> AL
  AS --> LO
  PR -. scrapes .-> P1 & FA & AR
```
Every namespace starts with default-deny NetworkPolicies (ingress and egress) plus DNS; each arrow above is an
explicit allow rule. Kyverno (namespace `kyverno`) and cert-manager / CloudNativePG operators are omitted.

## 3. Delivery: from commit to production
```mermaid
sequenceDiagram
  participant Dev as Developer
  participant CI as make ci / GitHub Actions
  participant Git as Git main
  participant M as in-cluster mirror
  participant A as Argo CD
  participant K as Kubernetes + Kyverno
  Dev->>CI: commit
  CI->>CI: gitleaks, lint, tests, Trivy gate, SBOM (cosign signing on GitHub only)
  Dev->>Git: make release ENV=prod TAG=sha (gate again, commit tag)
  Git->>M: make gitops-push (platform admins only)
  A->>M: poll / refresh
  A->>K: apply (within its AppProject)
  K->>K: admission: PSA, Kyverno (registry, tag, hardening, limits)
  Note over A,K: drift is reverted (self-heal); rollback = git revert
```

## 4. Detection and response
```mermaid
flowchart LR
  SC[syscalls] -->|eBPF| FA[Falco] -->|JSON| AL[Alloy] --> LO[(Loki)]
  FA -->|rule counters| PR[Prometheus] -->|runtime.falco| AM[Alertmanager<br/>route security]
  AU[API audit.log] --> AS[audit shipper] --> LO
  LO --> GR[Grafana<br/>Security investigation]
  AM --> GR
  GR --> AN[Analyst: playbook PB-0x]
  AN -->|fix as a commit| GIT[Git] --> AR[Argo CD] --> K8S[cluster]
```
Worked example: [INC-2026-12-11-01](../incident-response/incidents/INC-2026-12-11-01.md).
