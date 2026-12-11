# Stage 70 (M7): Argo CD and its Git source.
#
# GitHub is the intended source. Until the repository is pushed there, Argo CD reads an in-cluster,
# read-only mirror of the local repository (mirror.tf). Moving to GitHub changes the repoURL only:
# `make gitops-repo URL=https://github.com/<user>/sentinelcloud.git` (docs/gitops.md).

locals {
  gitops_ns = "gitops" # created with its quota, LimitRange and default-deny by stage 10
}

resource "helm_release" "argocd" {
  name       = "argocd"
  namespace  = local.gitops_ns
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "10.20.9" # Argo CD v3.6.6 = the pinned CLI in tools.yml
  timeout    = 600
  wait       = true

  values = [file("${path.module}/../../../gitops/argocd/values.yaml")]

  depends_on = [
    kubernetes_role_binding_v1.controller,
    kubernetes_secret_v1.in_cluster,
    kubernetes_network_policy_v1.gitops_internal,
    kubernetes_network_policy_v1.kube_api_egress,
  ]
}

output "argocd_url" {
  value = "https://argocd.localhost:8443"
}

output "repo_url" { # what Argo CD reads (gitops/argocd/values.yaml); the mirror stays as a fallback
  value = yamldecode(file("${path.module}/../../../gitops/argocd/values.yaml")).configs.repositories.sentinelcloud.url
}

output "mirror_url" {
  value = local.mirror_url
}
