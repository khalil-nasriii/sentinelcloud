# Stage 20: shared platform operators. These are cluster-wide singletons, so they are owned by OpenTofu
# (see ADR 0001). The per-application databases (CNPG Cluster resources) belong to each app's Helm chart.

locals {
  cert_manager_version = "v1.21.3"
  cnpg_chart_version   = "0.29.2" # operator 1.30.2
}

resource "helm_release" "cert_manager" {
  name             = "cert-manager"
  repository       = "https://charts.jetstack.io"
  chart            = "cert-manager"
  version          = local.cert_manager_version
  namespace        = "cert-manager"
  create_namespace = true
  wait             = true
  timeout          = 600

  values = [yamlencode({
    crds = { enabled = true }
    # Small footprint for a single-node lab: one replica each, modest limits.
    resources = { requests = { cpu = "10m", memory = "48Mi" }, limits = { memory = "128Mi" } }
    webhook = {
      resources = { requests = { cpu = "10m", memory = "24Mi" }, limits = { memory = "64Mi" } }
    }
    cainjector = {
      resources = { requests = { cpu = "10m", memory = "48Mi" }, limits = { memory = "160Mi" } }
    }
    prometheus = { enabled = true } # metrics endpoint, scraped from M8
  })]
}

resource "helm_release" "cnpg" {
  name             = "cnpg"
  repository       = "https://cloudnative-pg.github.io/charts"
  chart            = "cloudnative-pg"
  version          = local.cnpg_chart_version
  namespace        = "cnpg-system"
  create_namespace = true
  wait             = true
  timeout          = 600

  values = [yamlencode({
    replicaCount = 1
    resources    = { requests = { cpu = "20m", memory = "64Mi" }, limits = { memory = "256Mi" } }
  })]
}

# Self-signed root CA -> CA ClusterIssuer "sentinel-ca", used for every *.localhost ingress certificate.
resource "helm_release" "cluster_issuers" {
  name       = "cluster-issuers"
  chart      = "${path.module}/../../platform/cluster-issuers"
  namespace  = "cert-manager"
  wait       = true
  depends_on = [helm_release.cert_manager]
}

output "cluster_issuer" {
  value = "sentinel-ca"
}
