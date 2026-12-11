# Stage 80 (M9): runtime security. Falco (threat detection) and the Kubernetes API audit-log shipper, both in
# namespace runtime-security (stage 10: PSA privileged, quota, default-deny). Decisions: ADR 0008.
# Order: the Kyverno exception first (the DaemonSet would be refused without it), then the agents.

locals {
  ns        = "runtime-security"
  repo_root = "${path.module}/../../.."
}

# The one exception to disallow-privileged-and-host. Needs Kyverno's PolicyException feature (stage 20).
resource "kubernetes_manifest" "agents_exception" {
  manifest = yamldecode(file("${local.repo_root}/kubernetes/policies/exceptions/runtime-security-agents.yaml"))
}

resource "helm_release" "falco" {
  name       = "falco"
  namespace  = local.ns
  repository = "https://falcosecurity.github.io/charts"
  chart      = "falco"
  version    = "9.2.2" # Falco 0.45.2, the version validated by the eBPF gate (ADR 0002)
  timeout    = 600
  wait       = true

  values = [
    file("${local.repo_root}/security/falco/values.yaml"),
    yamlencode({ customRules = { "sentinel-rules.yaml" = file("${local.repo_root}/security/falco/sentinel-rules.yaml") } }),
  ]
  postrender = {
    binary_path = "${local.repo_root}/security/falco/postrender.sh" # every hostPath mount read-only
  }

  depends_on = [kubernetes_manifest.agents_exception, kubernetes_network_policy_v1.prometheus_to_falco]
}

resource "helm_release" "audit_shipper" {
  name       = "audit-shipper"
  namespace  = local.ns
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = "1.16.1" # same as the monitoring Alloy (stage 60)
  timeout    = 300
  wait       = true
  values     = [file("${local.repo_root}/security/falco/audit-shipper.yaml")]

  depends_on = [kubernetes_manifest.agents_exception, kubernetes_network_policy_v1.audit_shipper_egress]
}

# --- NetworkPolicies (stage 10 already denies everything but DNS) ---

resource "kubernetes_network_policy_v1" "prometheus_to_falco" {
  metadata {
    name      = "allow-prometheus-scrape"
    namespace = local.ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "falco" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "monitoring" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "prometheus" }
        }
      }
      ports {
        port     = "8765"
        protocol = "TCP"
      }
    }
  }
}

# Follow-up 4 of INC-2026-12-11-01: Prometheus scrapes the audit shipper's break-glass counter. Port 12345 also
# serves Alloy's read-only UI/API, so only Prometheus may reach it.
resource "kubernetes_network_policy_v1" "prometheus_to_audit_shipper" {
  metadata {
    name      = "allow-prometheus-scrape-audit-shipper"
    namespace = local.ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "audit-shipper" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "monitoring" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "prometheus" }
        }
      }
      ports {
        port     = "12345"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "audit_shipper_egress" {
  metadata {
    name      = "allow-audit-shipper-to-loki"
    namespace = local.ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "audit-shipper" }
    }
    policy_types = ["Egress"]
    egress {
      to {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "monitoring" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "loki" }
        }
      }
      ports {
        port     = "3100"
        protocol = "TCP"
      }
    }
  }
}

output "falco_pods" {
  value = "kubectl -n ${local.ns} get pods -l app.kubernetes.io/name=falco -o wide"
}
