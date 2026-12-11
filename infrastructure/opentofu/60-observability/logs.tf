# M8 stage B: centralized logs. Loki stores, Alloy collects (pod logs + Kubernetes events) through the
# Kubernetes API. Values: monitoring/loki/. Toggle with -var enable_logs=false to run metrics only.

locals {
  loki_chart_version  = "7.7.0"  # Loki 3.6.20
  alloy_chart_version = "1.16.1" # Alloy v1.22.1
}

resource "helm_release" "loki" {
  count      = var.enable_logs ? 1 : 0
  name       = "loki"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "loki"
  version    = local.loki_chart_version
  namespace  = local.monitoring_ns
  wait       = true
  timeout    = 600
  values     = [file("${local.repo_root}/monitoring/loki/loki.yaml")]

  depends_on = [helm_release.kps] # ServiceMonitor CRD
}

resource "helm_release" "alloy" {
  count      = var.enable_logs ? 1 : 0
  name       = "alloy"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = local.alloy_chart_version
  namespace  = local.monitoring_ns
  wait       = true
  timeout    = 600
  values     = [file("${local.repo_root}/monitoring/loki/alloy.yaml")]

  depends_on = [helm_release.loki]
}
