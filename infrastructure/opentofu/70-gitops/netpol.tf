# NetworkPolicies for namespace gitops (M7). Stage 10 already denies everything except DNS.
# Tests: tests/m7/netpol.sh.

locals {
  api_server_cidrs = ["10.43.0.1/32", "172.18.0.0/16"] # same values as stages 30 and 60
  # Pods that talk to the Kubernetes API: the controller (deploys), the API server (UI, Application CRs),
  # and the one-shot job that creates the Redis password Secret.
  api_clients = ["argocd-application-controller", "argocd-server", "argocd-redis-secret-init"]
  # Ports Prometheus scrapes (stage 60 has the matching egress rule).
  metrics_ports = [8082, 8083, 8084] # controller, server, repo-server
}

# Argo CD components talk to each other (server/controller -> repo-server, everything -> redis).
# The Git mirror is not part of this: it has its own, narrower rule below.
resource "kubernetes_network_policy_v1" "gitops_internal" {
  metadata {
    name      = "allow-argocd-internal"
    namespace = local.gitops_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/part-of" = "argocd" }
    }
    policy_types = ["Ingress", "Egress"]
    ingress {
      from {
        pod_selector {
          match_labels = { "app.kubernetes.io/part-of" = "argocd" }
        }
      }
    }
    egress {
      to {
        pod_selector {
          match_labels = { "app.kubernetes.io/part-of" = "argocd" }
        }
      }
    }
  }
}

# Only the repo-server may read the mirror, only on 9418. Nothing may connect out of the mirror.
resource "kubernetes_network_policy_v1" "mirror_ingress" {
  metadata {
    name      = "allow-repo-server-to-git-mirror"
    namespace = local.gitops_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "git-mirror" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "argocd-repo-server" }
        }
      }
      ports {
        port     = "9418"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "repo_server_to_mirror" {
  metadata {
    name      = "allow-repo-server-egress-git"
    namespace = local.gitops_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "argocd-repo-server" }
    }
    policy_types = ["Egress"]
    egress {
      to {
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "git-mirror" }
        }
      }
      ports {
        port     = "9418"
        protocol = "TCP"
      }
    }
    # After the move to GitHub (variable allow_github_egress): HTTPS to public addresses only.
    dynamic "egress" {
      for_each = var.allow_github_egress ? [1] : []
      content {
        to {
          ip_block {
            cidr   = "0.0.0.0/0"
            except = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "127.0.0.0/8"]
          }
        }
        ports {
          port     = "443"
          protocol = "TCP"
        }
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "kube_api_egress" {
  metadata {
    name      = "allow-kube-api-egress"
    namespace = local.gitops_ns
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

resource "kubernetes_network_policy_v1" "traefik_to_server" {
  metadata {
    name      = "allow-traefik-to-argocd-server"
    namespace = local.gitops_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "argocd-server" }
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
        port     = "8080"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "prometheus_scrape" {
  metadata {
    name      = "allow-prometheus-scrape"
    namespace = local.gitops_ns
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/part-of" = "argocd" }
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
      dynamic "ports" {
        for_each = local.metrics_ports
        content {
          port     = tostring(ports.value)
          protocol = "TCP"
        }
      }
    }
  }
}
