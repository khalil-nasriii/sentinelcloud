# Network baseline (M4). Every SentinelCloud namespace starts closed: no ingress, no egress.
# Only DNS to CoreDNS is opened here. Each workload opens exactly what it needs in its own chart
# (for example hr-api: Traefik -> api:8000, api -> hr-db:5432).
# Enforced by the k3s embedded kube-router controller. Enforcement is proven in tests/m4/netpol-enforcement-probe.txt.

resource "kubernetes_network_policy_v1" "default_deny" {
  for_each = local.namespaces

  metadata {
    name      = "default-deny-all"
    namespace = kubernetes_namespace_v1.ns[each.key].metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }
}

resource "kubernetes_network_policy_v1" "allow_dns" {
  for_each = local.namespaces

  metadata {
    name      = "allow-dns-egress"
    namespace = kubernetes_namespace_v1.ns[each.key].metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Egress"]
    egress {
      to {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "k8s-app" = "kube-dns" }
        }
      }
      ports {
        port     = "53"
        protocol = "UDP"
      }
      ports {
        port     = "53"
        protocol = "TCP"
      }
    }
  }
}
