# Argo CD without cluster-wide rights.
#
# The chart's default gives the application controller a ClusterRole on every resource of the cluster.
# Here createClusterRoles=false, and:
#  1. the in-cluster cluster is registered with a namespace list and clusterResources=false, so the controller
#     only watches and changes these namespaces and never cluster-scoped objects;
#  2. the controller gets a Role in each of those namespaces (the chart already gives it one in gitops);
#  3. the API server (UI) gets read-only Roles there.
# A compromised Argo CD can therefore change the two app namespaces, nothing else: not kube-system, not
# security (Vault), not identity (Keycloak), not RBAC at cluster level.

locals {
  managed_namespaces = ["development", "production", "sec-lab"] # sec-lab: M9 attack-simulation target
}

resource "kubernetes_secret_v1" "in_cluster" {
  metadata {
    name      = "cluster-in-cluster"
    namespace = local.gitops_ns
    labels = {
      "argocd.argoproj.io/secret-type" = "cluster"
      "app.kubernetes.io/part-of"      = "argocd"
    }
  }
  data = {
    name             = "in-cluster"
    server           = "https://kubernetes.default.svc"
    namespaces       = join(",", concat(local.managed_namespaces, [local.gitops_ns]))
    clusterResources = "false"
    config           = jsonencode({ tlsClientConfig = { insecure = false } })
  }
}

resource "kubernetes_role_v1" "controller" {
  for_each = toset(local.managed_namespaces)
  metadata {
    name      = "argocd-application-controller"
    namespace = each.key
  }
  rule {
    api_groups = ["*"]
    resources  = ["*"]
    verbs      = ["*"]
  }
}

resource "kubernetes_role_binding_v1" "controller" {
  for_each = toset(local.managed_namespaces)
  metadata {
    name      = "argocd-application-controller"
    namespace = each.key
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.controller[each.key].metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = "argocd-application-controller"
    namespace = local.gitops_ns
  }
}

# In its own namespace the chart's Role lets the controller manage Applications; to cache that namespace
# (the root app's destination) it must also be able to read the other resource types there. Read only.
resource "kubernetes_role_v1" "controller_read_gitops" {
  metadata {
    name      = "argocd-application-controller-read"
    namespace = local.gitops_ns
  }
  rule {
    api_groups = ["*"]
    resources  = ["*"]
    verbs      = ["get", "list", "watch"]
  }
}

resource "kubernetes_role_binding_v1" "controller_read_gitops" {
  metadata {
    name      = "argocd-application-controller-read"
    namespace = local.gitops_ns
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.controller_read_gitops.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = "argocd-application-controller"
    namespace = local.gitops_ns
  }
}

resource "kubernetes_role_v1" "server_read" {
  for_each = toset(local.managed_namespaces)
  metadata {
    name      = "argocd-server-read"
    namespace = each.key
  }
  rule {
    api_groups = ["*"]
    resources  = ["*"]
    verbs      = ["get", "list", "watch"]
  }
}

resource "kubernetes_role_binding_v1" "server_read" {
  for_each = toset(local.managed_namespaces)
  metadata {
    name      = "argocd-server-read"
    namespace = each.key
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "Role"
    name      = kubernetes_role_v1.server_read[each.key].metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = "argocd-server"
    namespace = local.gitops_ns
  }
}
