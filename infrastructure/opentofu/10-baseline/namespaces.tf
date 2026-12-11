# Stage 10: namespace baseline. This covers isolation boundaries, Pod Security Admission and resource budgets.
#
# Memory budgets follow the plan (about 11 GB for the whole platform, inside the 20 GB WSL cap).
# PSA: app namespaces enforce "restricted". Platform namespaces enforce "baseline" and warn/audit on
# "restricted". Privileged agents (node-exporter, Falco, Tetragon) will get an explicit, documented
# exception in their own milestone. Nothing is privileged by default.

locals {
  namespaces = {
    production = {
      psa     = "restricted"
      purpose = "hr-app-production"
      quota   = { req_cpu = "2", req_mem = "2Gi", lim_cpu = "4", lim_mem = "4Gi", pods = "20", pvcs = "5", storage = "10Gi" }
    }
    development = {
      psa     = "restricted"
      purpose = "hr-app-development"
      quota   = { req_cpu = "1", req_mem = "1Gi", lim_cpu = "3", lim_mem = "2Gi", pods = "15", pvcs = "5", storage = "5Gi" } # lim_cpu 3 (M5): rolling update with a Vault Agent sidecar
    }
    identity = {
      psa     = "baseline"
      purpose = "keycloak"
      quota   = { req_cpu = "1", req_mem = "2Gi", lim_cpu = "2", lim_mem = "3Gi", pods = "10", pvcs = "3", storage = "5Gi" }
    }
    security = {
      psa     = "baseline"
      purpose = "vault-kyverno-falco"
      quota   = { req_cpu = "1", req_mem = "1536Mi", lim_cpu = "3", lim_mem = "3Gi", pods = "20", pvcs = "3", storage = "5Gi" }
    }
    monitoring = {
      psa     = "baseline"
      purpose = "prometheus-grafana-loki"
      quota   = { req_cpu = "1500m", req_mem = "2560Mi", lim_cpu = "4", lim_mem = "4Gi", pods = "20", pvcs = "5", storage = "20Gi" }
    }
    gitops = { # M7: Argo CD and the in-cluster read-only Git mirror
      psa     = "restricted"
      purpose = "argocd-git-mirror"
      quota   = { req_cpu = "1", req_mem = "1536Mi", lim_cpu = "3", lim_mem = "3Gi", pods = "15", pvcs = "2", storage = "2Gi" }
    }
    # M9: node-level security agents (Falco, the API audit-log shipper). The ONLY privileged namespace: PSA
    # cannot express "hostPath read-only and these 4 capabilities, nothing else", so PSA allows everything here
    # and Kyverno does the fine-grained check through one named PolicyException (ADR 0008). Kept apart from
    # "security" so Vault's namespace stays at baseline.
    runtime-security = {
      psa     = "privileged"
      purpose = "falco-audit-shipper"
      quota   = { req_cpu = "500m", req_mem = "1Gi", lim_cpu = "2500m", lim_mem = "2560Mi", pods = "8", pvcs = "0", storage = "0" }
    }
    # M9: an isolated workload that the controlled attack simulation runs against (managed by Argo CD).
    sec-lab = {
      psa     = "restricted"
      purpose = "falco-test-target"
      quota   = { req_cpu = "200m", req_mem = "256Mi", lim_cpu = "1", lim_mem = "512Mi", pods = "4", pvcs = "0", storage = "0" }
    }
  }
}

resource "kubernetes_namespace_v1" "ns" {
  for_each = local.namespaces

  metadata {
    name = each.key
    labels = {
      "app.kubernetes.io/part-of"                  = "sentinelcloud"
      "sentinelcloud.io/purpose"                   = each.value.purpose
      "pod-security.kubernetes.io/enforce"         = each.value.psa
      "pod-security.kubernetes.io/enforce-version" = "latest"
      "pod-security.kubernetes.io/audit"           = "restricted"
      "pod-security.kubernetes.io/warn"            = "restricted"
    }
  }
}

resource "kubernetes_resource_quota_v1" "quota" {
  for_each = local.namespaces

  metadata {
    name      = "${each.key}-quota"
    namespace = kubernetes_namespace_v1.ns[each.key].metadata[0].name
  }
  spec {
    hard = {
      "requests.cpu"           = each.value.quota.req_cpu
      "requests.memory"        = each.value.quota.req_mem
      "limits.cpu"             = each.value.quota.lim_cpu
      "limits.memory"          = each.value.quota.lim_mem
      "pods"                   = each.value.quota.pods
      "persistentvolumeclaims" = each.value.quota.pvcs
      "requests.storage"       = each.value.quota.storage
    }
  }
}

# With a quota in place, a pod that omits requests/limits is rejected.
# The LimitRange gives such pods sensible defaults and caps any single container.
resource "kubernetes_limit_range_v1" "limits" {
  for_each = local.namespaces

  metadata {
    name      = "${each.key}-limits"
    namespace = kubernetes_namespace_v1.ns[each.key].metadata[0].name
  }
  spec {
    limit {
      type = "Container"
      default_request = {
        cpu    = "50m"
        memory = "64Mi"
      }
      default = {
        cpu    = "500m"
        memory = "256Mi"
      }
      max = {
        cpu    = "2"
        memory = "2Gi"
      }
    }
  }
}

output "namespaces" {
  value = keys(kubernetes_namespace_v1.ns)
}
