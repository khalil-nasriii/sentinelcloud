# Vault: official hashicorp/vault chart, standalone server with integrated (Raft) storage on a PVC,
# TLS end to end (cert from the lab CA), never dev mode. Initialised and unsealed by hand:
# scripts/vault-init.sh and 'make vault-unseal' (see docs/secrets.md).

locals {
  vault_chart_version = "0.35.0"
  # Mirrored into the lab registry: the Agent sidecar runs inside production/development, where
  # Kyverno only admits images from the lab registry (restrict-image-registries).
  vault_image          = "2.2.2@sha256:dfa48c2fa2b0099ccb47681ec5c4804bf5aec9d6879ecfee07ad4b92a5427ad6"
  vault_agent_image    = "2.2.2@sha256:18c03dcc5589b1a67eb3c7bd74d6982747f0d835a285516b87e3992f085de5a4"
  vault_k8s_image      = "1.8.0@sha256:9a8b5abfc04052a754c37c138bfda9ae6d8de0117c07e902be1ac083fc58f9b6"
  not_on_control_plane = <<-YAML
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - { key: node-role.kubernetes.io/control-plane, operator: DoesNotExist }
  YAML
  # The two namespaces whose pods get a Vault Agent and whose databases Vault manages.
  app_namespaces = ["production", "development"]
}

# Server certificate from the lab CA. The Secret also carries ca.crt, which clients use to verify Vault.
resource "kubernetes_manifest" "vault_tls" {
  manifest = {
    apiVersion = "cert-manager.io/v1"
    kind       = "Certificate"
    metadata   = { name = "vault-tls", namespace = "security" }
    spec = {
      secretName  = "vault-tls"
      duration    = "2160h"
      renewBefore = "360h"
      privateKey  = { algorithm = "ECDSA", size = 256, rotationPolicy = "Always" }
      dnsNames = [
        "vault", "vault.security", "vault.security.svc", "vault.security.svc.cluster.local",
        "vault-0.vault-internal", "vault-active.security.svc", "vault.localhost", "localhost",
      ]
      ipAddresses = ["127.0.0.1"]
      issuerRef   = { name = "sentinel-ca", kind = "ClusterIssuer" }
    }
  }
}

# The CA certificate (public) in each app namespace, for the Vault Agent to verify Vault's TLS.
# Read from the exported PUBLIC certificate (make ca), not from the cert-manager Secret: a data source
# stores the whole Secret in the state file, and that Secret also holds the CA's private key.
variable "root_ca_file" {
  type    = string
  default = "~/.sentinelcloud/sentinel-root-ca.crt"
}

resource "kubernetes_secret_v1" "vault_ca" {
  for_each = toset(local.app_namespaces)
  metadata {
    name      = "vault-ca"
    namespace = each.key
    labels    = { "app.kubernetes.io/part-of" = "sentinelcloud" }
  }
  data = { "ca.crt" = file(pathexpand(var.root_ca_file)) }
}

resource "helm_release" "vault" {
  name       = "vault"
  repository = "https://helm.releases.hashicorp.com"
  chart      = "vault"
  version    = local.vault_chart_version
  namespace  = "security"
  wait       = false # a fresh Vault is sealed and uninitialised, so it never becomes "ready" here
  depends_on = [kubernetes_manifest.vault_tls]

  values = [yamlencode({
    global = { tlsDisable = false }
    injector = {
      enabled  = true
      replicas = 1
      image    = { repository = "hashicorp/vault-k8s", tag = local.vault_k8s_image }
      agentImage = {
        repository = "sentinel-registry:5000/hashicorp/vault"
        tag        = local.vault_agent_image
      }
      agentDefaults = {
        cpuRequest = "10m", cpuLimit = "200m", memRequest = "24Mi", memLimit = "64Mi"
        template   = "map"
      }
      # Only pods in the app namespaces are ever mutated.
      namespaceSelector = {
        matchExpressions = [{ key = "kubernetes.io/metadata.name", operator = "In", values = local.app_namespaces }]
      }
      failurePolicy = "Ignore" # see docs/secrets.md: a pod admitted without its agent has no DB credentials and fails readiness
      resources     = { requests = { cpu = "10m", memory = "32Mi" }, limits = { cpu = "250m", memory = "96Mi" } }
      affinity      = local.not_on_control_plane
      securityContext = {
        pod       = { runAsNonRoot = true, runAsUser = 100, runAsGroup = 1000, fsGroup = 1000, seccompProfile = { type = "RuntimeDefault" } }
        container = { allowPrivilegeEscalation = false, readOnlyRootFilesystem = true, capabilities = { drop = ["ALL"] } }
      }
    }
    server = {
      image     = { repository = "hashicorp/vault", tag = local.vault_image }
      resources = { requests = { cpu = "50m", memory = "128Mi" }, limits = { cpu = "500m", memory = "256Mi" } }
      affinity  = local.not_on_control_plane
      statefulSet = {
        securityContext = {
          pod       = { runAsNonRoot = true, runAsUser = 100, runAsGroup = 1000, fsGroup = 1000, seccompProfile = { type = "RuntimeDefault" } }
          container = { allowPrivilegeEscalation = false, readOnlyRootFilesystem = true, capabilities = { drop = ["ALL"] } }
        }
      }
      extraEnvironmentVars = { VAULT_CACERT = "/vault/userconfig/vault-tls/ca.crt" }
      volumes = [
        { name = "vault-tls", secret = { secretName = "vault-tls", defaultMode = 288 } }, # 0440
        { name = "tmp", emptyDir = { medium = "Memory", sizeLimit = "8Mi" } },            # the chart renders its config into /tmp
      ]
      volumeMounts = [
        { name = "vault-tls", mountPath = "/vault/userconfig/vault-tls", readOnly = true },
        { name = "tmp", mountPath = "/tmp" },
      ]
      dataStorage  = { enabled = true, size = "1Gi", storageClass = "local-path" }
      auditStorage = { enabled = false } # the audit device writes to stdout, collected by Loki in M8
      standalone = {
        enabled = true
        config  = <<-HCL
          ui            = true
          disable_mlock = true   # Raft storage, no swap of secrets to disk inside the container; mlock needs IPC_LOCK
          api_addr      = "https://vault.security.svc:8200"
          cluster_addr  = "https://vault-0.vault-internal:8201"

          listener "tcp" {
            address         = "[::]:8200"
            cluster_address = "[::]:8201"
            tls_cert_file   = "/vault/userconfig/vault-tls/tls.crt"
            tls_key_file    = "/vault/userconfig/vault-tls/tls.key"
            tls_min_version = "tls12"
          }

          storage "raft" {
            path    = "/vault/data"
            node_id = "vault-0"
          }
        HCL
      }
    }
    ui  = { enabled = true }
    csi = { enabled = false }
  })]
}

# Browser access: https://vault.localhost:8443. TLS passthrough, so the browser talks TLS to Vault itself
# (Vault's own certificate includes vault.localhost) and Traefik never sees tokens in clear text.
resource "kubernetes_manifest" "vault_route" {
  manifest = {
    apiVersion = "traefik.io/v1alpha1"
    kind       = "IngressRouteTCP"
    metadata   = { name = "vault-ui", namespace = "security" }
    spec = {
      entryPoints = ["websecure"]
      routes      = [{ match = "HostSNI(`vault.localhost`)", services = [{ name = "vault", port = 8200 }] }]
      tls         = { passthrough = true }
    }
  }
  depends_on = [helm_release.vault]
}

# ------------------------------------------------------------------ NetworkPolicies (security namespace)
locals {
  api_server_cidrs = ["10.43.0.1/32", "172.18.0.0/16"]
  # Webhook calls from the kube-apiserver arrive from the server node: its node IP (172.18.0.0/16) or,
  # across the flannel overlay, its flannel/cni addresses (server node pod CIDR 10.42.2.0/24).
  api_server_sources = ["172.18.0.0/16", "10.42.2.0/32", "10.42.2.1/32"]
}

resource "kubernetes_network_policy_v1" "vault_server" {
  metadata {
    name      = "vault-server"
    namespace = "security"
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "vault", component = "server" }
    }
    policy_types = ["Ingress", "Egress"]

    ingress {
      dynamic "from" {
        for_each = local.app_namespaces
        content {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = from.value }
          }
          pod_selector {
            match_labels = { "app.kubernetes.io/name" = "hr-api" }
          }
        }
      }
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "traefik" }
        }
      }
      ports {
        port     = "8200"
        protocol = "TCP"
      }
    }
    # M8 placeholder: Prometheus -> 8200 /v1/sys/metrics

    egress { # TokenReview for the Kubernetes auth method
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
    egress { # database secrets engine -> each app's PostgreSQL
      dynamic "to" {
        for_each = local.app_namespaces
        content {
          namespace_selector {
            match_labels = { "kubernetes.io/metadata.name" = to.value }
          }
          pod_selector {
            match_labels = { "cnpg.io/cluster" = "hr-db" }
          }
        }
      }
      ports {
        port     = "5432"
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "vault_injector" {
  metadata {
    name      = "vault-agent-injector"
    namespace = "security"
  }
  spec {
    pod_selector {
      match_labels = { "app.kubernetes.io/name" = "vault-agent-injector" }
    }
    policy_types = ["Ingress", "Egress"]
    ingress {
      dynamic "from" {
        for_each = local.api_server_sources
        content {
          ip_block { cidr = from.value }
        }
      }
      ports {
        port     = "8080"
        protocol = "TCP"
      }
    }
    egress { # watches its own webhook configuration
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
