# NetworkPolicies for the monitoring namespace (M8). Stage 10 already denies everything except DNS.
# Inside the namespace, the monitoring components talk to each other freely (Grafana -> Prometheus/Loki/
# Alertmanager, Alloy -> Loki, Prometheus -> its own exporters). Everything that crosses the namespace
# boundary is listed explicitly below. Tests: tests/m8/netpol.sh.

locals {
  # Kubernetes API: the Service VIP (443) and, after kube-proxy DNAT, the k3d node network (6443).
  # Same values as stage 30 and the hr-api chart.
  api_server_cidrs = ["10.43.0.1/32", "172.18.0.0/16"]
  node_cidr        = "172.18.0.0/16" # kubelet (10250) on every k3d node

  # Pods that read the Kubernetes API: the operator (CRDs, Secrets it renders), kube-state-metrics,
  # Prometheus (service discovery), Grafana's sidecars (dashboard/data source ConfigMaps) and Alloy (log tailing).
  api_clients = [
    "kube-prometheus-stack-prometheus-operator",
    "kube-state-metrics",
    "prometheus",
    "grafana",
    "alloy",
  ]

  # Namespaces whose workloads Prometheus scrapes, and the ports (each target namespace also needs a matching
  # ingress rule, because it denies all ingress by default).
  scrape_targets = [
    { namespace = "kube-system", port = 9153 }, # CoreDNS
    { namespace = "production", port = 8000 },  # hr-api /metrics
    { namespace = "development", port = 8000 },
    { namespace = "gitops", port = 8082 }, # M7: Argo CD controller, server, repo-server metrics
    { namespace = "gitops", port = 8083 },
    { namespace = "gitops", port = 8084 },
    { namespace = "runtime-security", port = 8765 },  # M9: Falco rule-match counters
    { namespace = "runtime-security", port = 12345 }, # M9 follow-up: audit shipper (break-glass counter)
  ]
}

# M9: the API audit-log shipper (namespace runtime-security, stage 80) pushes to Loki.
resource "kubernetes_network_policy_v1" "audit_shipper_to_loki" {
  metadata {
    name      = "allow-audit-shipper-to-loki"
    namespace = local.monitoring_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "loki" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "runtime-security" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "audit-shipper" }
        }
      }
      ports {
        port     = "3100"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "monitoring_internal" {
  metadata {
    name      = "allow-monitoring-internal"
    namespace = local.monitoring_ns
  }
  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
    ingress {
      from {
        pod_selector {}
      }
    }
    egress {
      to {
        pod_selector {}
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "kube_api_egress" {
  metadata {
    name      = "allow-kube-api-egress"
    namespace = local.monitoring_ns
  }
  spec {
    pod_selector {
      match_expressions {
        key      = "app.kubernetes.io/name"
        operator = "In"
        values   = local.api_clients
      }
    }
    policy_types = ["Egress"]
    egress {
      dynamic "to" {
        for_each = local.api_server_cidrs
        content {
          ip_block { cidr = to.value }
        }
      }
      ports {
        port     = "443"
        protocol = "TCP"
      }
      ports {
        port     = "6443"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "prometheus_scrape_egress" {
  metadata {
    name      = "allow-prometheus-scrape-egress"
    namespace = local.monitoring_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "prometheus" }
    }
    policy_types = ["Egress"]
    egress { # kubelet + cAdvisor on every node
      to {
        ip_block { cidr = local.node_cidr }
      }
      ports {
        port     = "10250"
        protocol = "TCP"
      }
    }
    dynamic "egress" {
      for_each = local.scrape_targets
      content {
        to {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = egress.value.namespace }
          }
        }
        ports {
          port     = tostring(egress.value.port)
          protocol = "TCP"
        }
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "grafana_ingress" {
  metadata {
    name      = "allow-traefik-to-grafana"
    namespace = local.monitoring_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "grafana" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "traefik" }
        }
      }
      ports {
        port     = "3000"
        protocol = "TCP"
      }
    }
  }
}
