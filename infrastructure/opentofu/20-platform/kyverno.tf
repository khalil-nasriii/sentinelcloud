# Kyverno (M4): admission control for the rules PSA cannot express (registries, tags, labels,
# requests/limits, generated NetworkPolicies). The policies live in kubernetes/policies/ and are
# applied by `make policies`. Their lifecycle is separate from the engine, so Argo CD can own them from M7.

locals {
  kyverno_chart_version = "3.10.0" # Kyverno v1.20.0, matches the kyverno CLI in tools.yml
}

resource "kubernetes_namespace_v1" "kyverno" {
  metadata {
    name = "kyverno"
    labels = {
      "app.kubernetes.io/part-of"          = "sentinelcloud-platform"
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

resource "kubernetes_resource_quota_v1" "kyverno" {
  metadata {
    name      = "kyverno-quota"
    namespace = kubernetes_namespace_v1.kyverno.metadata[0].name
  }
  spec {
    hard = {
      "requests.cpu"    = "1"
      "requests.memory" = "1Gi"
      "limits.cpu"      = "4"
      "limits.memory"   = "2Gi"
      "pods"            = "15"
    }
  }
}

resource "kubernetes_limit_range_v1" "kyverno" {
  metadata {
    name      = "kyverno-limits"
    namespace = kubernetes_namespace_v1.kyverno.metadata[0].name
  }
  spec {
    limit {
      type            = "Container"
      default_request = { cpu = "20m", memory = "32Mi" }
      default         = { cpu = "500m", memory = "128Mi" }
    }
  }
}

resource "helm_release" "kyverno" {
  name       = "kyverno"
  repository = "https://kyverno.github.io/kyverno/"
  chart      = "kyverno"
  version    = local.kyverno_chart_version
  namespace  = kubernetes_namespace_v1.kyverno.metadata[0].name
  wait       = true
  timeout    = 600

  values = [yamlencode({
    # One replica per controller: a lab trade-off. In production, run 3 admission replicas, because the
    # webhook fails closed: while Kyverno is down, matching pods cannot be created.
    admissionController = {
      replicas  = 1
      container = { resources = { requests = { cpu = "50m", memory = "128Mi" }, limits = { memory = "384Mi" } } }
    }
    backgroundController = {
      replicas  = 1
      resources = { requests = { cpu = "20m", memory = "64Mi" }, limits = { memory = "192Mi" } }
    }
    reportsController = {
      replicas  = 1
      resources = { requests = { cpu = "20m", memory = "64Mi" }, limits = { memory = "192Mi" } }
    }
    cleanupController = {
      replicas  = 1
      resources = { requests = { cpu = "10m", memory = "48Mi" }, limits = { memory = "128Mi" } }
    }
    # kube-system, kube-public, kube-node-lease and kyverno itself are excluded by the chart defaults.
    # The pre-install check Job pulls the kyverno-cli image; on a fresh cluster that pull took 2 min 45 s
    # and the chart's 120 s deadline failed the install (M5 rebuild). 10 minutes, still bounded.
    upgrade = { legacyPolicyCheck = { activeDeadlineSeconds = 600 } }
    # M9: PolicyExceptions on, but only those created in namespace kyverno count. Writing there needs
    # platform-admin rights, so nobody can grant themselves an exception from an app namespace.
    # The only exception so far: Falco (kubernetes/policies/exceptions/falco.yaml, ADR 0008).
    features = { policyExceptions = { enabled = true, namespace = "kyverno" } }
  })]

  depends_on = [kubernetes_resource_quota_v1.kyverno, kubernetes_limit_range_v1.kyverno]
}

# The GeneratingPolicy creates NetworkPolicies in new namespaces. Kyverno's background controller only gets
# read access by default; this aggregated role grants exactly that one resource type.
resource "kubernetes_cluster_role_v1" "kyverno_generate_netpol" {
  metadata {
    name   = "kyverno:background-controller:networkpolicies"
    labels = { "rbac.kyverno.io/aggregate-to-background-controller" = "true" }
  }
  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["networkpolicies"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete"]
  }
}
