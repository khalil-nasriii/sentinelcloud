# Stage 60 (M8): observability. Metrics (kube-prometheus-stack: Prometheus, Alertmanager, Grafana,
# kube-state-metrics, the operator) and logs (Loki + Alloy, logs.tf). Values live in monitoring/ so they can be
# read and reviewed without OpenTofu; this stage only wires them together. ADR 0006 explains the choices.
#
# Prerequisite: the Grafana admin Secret (scripts/grafana-admin.sh, run by `make observability`).

locals {
  kps_chart_version = "96.2.1" # Prometheus Operator v0.95.2, Grafana chart 15.0.0 (grafana-community)
  repo_root         = "${path.module}/../../.."
  monitoring_ns     = "monitoring" # created with its quota, LimitRange and default-deny by stage 10

  # Every *.json under monitoring/grafana/dashboards becomes a ConfigMap the Grafana sidecar loads.
  dashboards = fileset("${local.repo_root}/monitoring/grafana/dashboards", "*.json")
}

resource "helm_release" "kps" {
  name       = "kps"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = local.kps_chart_version
  namespace  = local.monitoring_ns
  wait       = true
  timeout    = 900

  values = [
    file("${local.repo_root}/monitoring/prometheus/kube-prometheus-stack.yaml"),
    yamlencode({
      additionalPrometheusRulesMap = {
        sentinel = yamldecode(file("${local.repo_root}/monitoring/prometheus/rules/sentinel.yaml"))
        falco    = yamldecode(file("${local.repo_root}/monitoring/prometheus/rules/falco.yaml"))     # M9
        apiaudit = yamldecode(file("${local.repo_root}/monitoring/prometheus/rules/api-audit.yaml")) # M9 follow-up
      }
      grafana = {
        additionalDataSources = var.enable_logs ? [{
          name      = "Loki"
          uid       = "loki"
          type      = "loki"
          access    = "proxy"
          url       = "http://loki.${local.monitoring_ns}.svc:3100"
          isDefault = false
          jsonData  = { maxLines = 1000 }
        }] : []
      }
    }),
  ]

  depends_on = [kubernetes_network_policy_v1.monitoring_internal]
}

resource "kubernetes_config_map_v1" "dashboards" {
  for_each = local.dashboards

  metadata {
    name        = "dashboard-${trimsuffix(each.value, ".json")}"
    namespace   = local.monitoring_ns
    labels      = { grafana_dashboard = "1", "app.kubernetes.io/part-of" = "sentinelcloud" }
    annotations = { grafana_folder = "SentinelCloud" }
  }
  data = {
    (each.value) = file("${local.repo_root}/monitoring/grafana/dashboards/${each.value}")
  }
}

output "grafana_url" {
  value = "https://grafana.localhost:8443"
}
