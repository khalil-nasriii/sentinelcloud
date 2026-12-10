# Human access (M4). Personas are groups. Lab users get short-lived client certificates
# (scripts/personas.sh). From M5, Keycloak OIDC groups map onto the same group names, so these bindings stay.
#
#   sentinel:developers         deploy and debug in development (no secrets, no exec: M5), read-only in production
#   sentinel:security-analysts  read pods, logs, events, network and Kyverno policies and reports
#                               everywhere; never secrets
#   sentinel:platform-admins    cluster-admin. BREAK-GLASS ONLY: kubeconfig kept apart, every use is reviewed
#
# Application ServiceAccounts get no RBAC at all (hr-api runs with automountServiceAccountToken: false).

locals {
  groups = {
    developers = "sentinel:developers"
    analysts   = "sentinel:security-analysts"
    admins     = "sentinel:platform-admins"
  }
}

# M5: the built-in "edit" role (M4) let developers read every Secret in development and exec into pods,
# which would expose the Vault-rendered credentials. This role is "edit" without Secrets, exec, attach,
# port-forward, ephemeral containers, and without changing the namespace's NetworkPolicies.
# Mounting a Secret through a pod they create is blocked by the Kyverno policy restrict-secret-references.
resource "kubernetes_cluster_role_v1" "developer" {
  metadata {
    name   = "sentinel-developer"
    labels = { "app.kubernetes.io/part-of" = "sentinelcloud" }
  }
  rule {
    api_groups = [""]
    resources  = ["pods", "services", "configmaps", "persistentvolumeclaims"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete", "deletecollection"]
  }
  rule {
    api_groups = [""]
    resources  = ["pods/log", "events", "endpoints", "serviceaccounts", "resourcequotas", "limitranges"]
    verbs      = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["apps"]
    resources  = ["deployments", "deployments/scale", "statefulsets", "statefulsets/scale", "replicasets", "daemonsets"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete", "deletecollection"]
  }
  rule {
    api_groups = ["batch"]
    resources  = ["jobs", "cronjobs"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete", "deletecollection"]
  }
  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["ingresses"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete"]
  }
  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["networkpolicies"]
    verbs      = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["autoscaling", "policy"]
    resources  = ["horizontalpodautoscalers", "poddisruptionbudgets"]
    verbs      = ["get", "list", "watch", "create", "update", "patch", "delete"]
  }
  rule {
    api_groups = ["postgresql.cnpg.io"]
    resources  = ["clusters", "backups"]
    verbs      = ["get", "list", "watch"]
  }
}

resource "kubernetes_role_binding_v1" "developers_edit_development" {
  metadata {
    name      = "developers-edit"
    namespace = kubernetes_namespace_v1.ns["development"].metadata[0].name
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.developer.metadata[0].name
  }
  subject {
    kind      = "Group"
    name      = local.groups.developers
    api_group = "rbac.authorization.k8s.io"
  }
}

resource "kubernetes_role_binding_v1" "developers_view_production" {
  metadata {
    name      = "developers-view"
    namespace = kubernetes_namespace_v1.ns["production"].metadata[0].name
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = "view" # built-in; excludes Secrets, exec, port-forward
  }
  subject {
    kind      = "Group"
    name      = local.groups.developers
    api_group = "rbac.authorization.k8s.io"
  }
}

resource "kubernetes_cluster_role_v1" "security_analyst" {
  metadata {
    name   = "sentinel-security-analyst"
    labels = { "app.kubernetes.io/part-of" = "sentinelcloud" }
  }
  rule {
    api_groups = [""]
    resources  = ["pods", "pods/log", "events", "namespaces", "services", "endpoints", "serviceaccounts", "nodes"]
    verbs      = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["events.k8s.io"]
    resources  = ["events"]
    verbs      = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["apps"]
    resources  = ["deployments", "daemonsets", "statefulsets", "replicasets"]
    verbs      = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["networking.k8s.io"]
    resources  = ["networkpolicies", "ingresses"]
    verbs      = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["rbac.authorization.k8s.io"]
    resources  = ["roles", "rolebindings", "clusterroles", "clusterrolebindings"]
    verbs      = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["kyverno.io", "policies.kyverno.io"]
    resources = [
      "clusterpolicies", "policies", "policyexceptions",
      "validatingpolicies", "namespacedvalidatingpolicies", "generatingpolicies", "namespacedgeneratingpolicies",
      "mutatingpolicies", "namespacedmutatingpolicies", "imagevalidatingpolicies", "namespacedimagevalidatingpolicies",
      "deletingpolicies", "namespaceddeletingpolicies",
    ]
    verbs = ["get", "list", "watch"]
  }
  rule {
    api_groups = ["wgpolicyk8s.io", "openreports.io"]
    resources  = ["policyreports", "clusterpolicyreports", "reports", "clusterreports"]
    verbs      = ["get", "list", "watch"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "security_analysts" {
  metadata {
    name = "sentinel-security-analysts"
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.security_analyst.metadata[0].name
  }
  subject {
    kind      = "Group"
    name      = local.groups.analysts
    api_group = "rbac.authorization.k8s.io"
  }
}

resource "kubernetes_cluster_role_binding_v1" "platform_admins" {
  metadata {
    name        = "sentinel-platform-admins-breakglass"
    annotations = { "sentinelcloud.io/break-glass" = "true. Use only when the normal path is broken; every use is reviewed." }
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = "cluster-admin"
  }
  subject {
    kind      = "Group"
    name      = local.groups.admins
    api_group = "rbac.authorization.k8s.io"
  }
}
