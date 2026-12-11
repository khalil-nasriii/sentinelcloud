# In-cluster, read-only Git mirror of the local repository: Argo CD's source until the GitHub push.
#
# Read path: `git daemon` (git://, port 9418), no receive-pack, reachable only from the Argo CD repo-server
#            (netpol.tf). Read-only Git needs no credentials, so none exist to leak.
# Write path: `make gitops-push` runs `git push` through `kubectl exec` (git's ext:: transport). Pushing
#            therefore needs pods/exec in namespace gitops, which only platform-admins have (stage 10 RBAC).
#            History is append-only: non-fast-forward pushes and branch deletion are refused.

locals {
  mirror_image = "docker.io/alpine/git:v2.56.1@sha256:e4b3f90659bd0bb4f68a3ebbefe976ec5d7b65e9299ec7f11448ecb876b719ec"
  mirror_url   = "git://git-mirror.gitops.svc.cluster.local/sentinelcloud.git"
  mirror_labels = {
    "app.kubernetes.io/name"    = "git-mirror"
    "app.kubernetes.io/part-of" = "sentinelcloud"
  }
  restricted_container = {
    allow_privilege_escalation = false
    read_only_root_filesystem  = true
    run_as_non_root            = true
  }
}

resource "kubernetes_persistent_volume_claim_v1" "mirror" {
  metadata {
    name      = "git-mirror"
    namespace = local.gitops_ns
    labels    = local.mirror_labels
  }
  spec {
    access_modes = ["ReadWriteOnce"]
    resources {
      requests = { storage = "1Gi" }
    }
  }
  wait_until_bound = false # local-path binds on first use (WaitForFirstConsumer)
}

resource "kubernetes_deployment_v1" "mirror" {
  metadata {
    name      = "git-mirror"
    namespace = local.gitops_ns
    labels    = local.mirror_labels
  }
  spec {
    replicas = 1
    strategy {
      type = "Recreate" # RWO volume
    }
    selector {
      match_labels = { "app.kubernetes.io/name" = "git-mirror" }
    }
    template {
      metadata {
        labels = local.mirror_labels
      }
      spec {
        automount_service_account_token = false
        enable_service_links            = false
        security_context {
          run_as_user     = 65532
          run_as_group    = 65532
          fs_group        = 65532
          run_as_non_root = true
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }
        affinity {
          node_affinity {
            required_during_scheduling_ignored_during_execution {
              node_selector_term {
                match_expressions {
                  key      = "node-role.kubernetes.io/control-plane"
                  operator = "DoesNotExist"
                }
              }
            }
          }
        }
        init_container {
          name    = "init-repo"
          image   = local.mirror_image
          command = ["/bin/sh", "-ec"]
          args = [<<-EOT
            r=/srv/git/sentinelcloud.git
            [ -d "$r/objects" ] || git init --quiet --bare --initial-branch=main "$r"
            git -C "$r" config receive.denyNonFastForwards true
            git -C "$r" config receive.denyDeletes true
            git -C "$r" config core.sharedRepository false
            echo "mirror ready: $(git -C "$r" rev-parse --verify --quiet main || echo empty)"
          EOT
          ]
          env {
            name  = "HOME"
            value = "/tmp"
          }
          resources {
            requests = { cpu = "10m", memory = "16Mi" }
            limits   = { cpu = "200m", memory = "64Mi" }
          }
          security_context {
            allow_privilege_escalation = local.restricted_container.allow_privilege_escalation
            read_only_root_filesystem  = local.restricted_container.read_only_root_filesystem
            run_as_non_root            = local.restricted_container.run_as_non_root
            capabilities {
              drop = ["ALL"]
            }
          }
          volume_mount {
            name       = "repos"
            mount_path = "/srv/git"
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }
        container {
          name  = "git"
          image = local.mirror_image
          # No --enable=receive-pack: the daemon serves fetch/clone only. --verbose logs every request (Loki).
          command = ["git", "daemon", "--verbose", "--reuseaddr", "--port=9418",
          "--base-path=/srv/git", "--export-all", "--max-connections=16", "/srv/git"]
          env {
            name  = "HOME"
            value = "/tmp"
          }
          port {
            name           = "git"
            container_port = 9418
          }
          readiness_probe {
            tcp_socket {
              port = "git"
            }
            period_seconds = 10
          }
          liveness_probe {
            tcp_socket {
              port = "git"
            }
            period_seconds = 30
          }
          resources {
            requests = { cpu = "10m", memory = "16Mi" }
            limits   = { cpu = "500m", memory = "256Mi" } # receive-pack during a push runs in this container
          }
          security_context {
            allow_privilege_escalation = local.restricted_container.allow_privilege_escalation
            read_only_root_filesystem  = local.restricted_container.read_only_root_filesystem
            run_as_non_root            = local.restricted_container.run_as_non_root
            capabilities {
              drop = ["ALL"]
            }
          }
          volume_mount {
            name       = "repos"
            mount_path = "/srv/git"
          }
          volume_mount {
            name       = "tmp"
            mount_path = "/tmp"
          }
        }
        volume {
          name = "repos"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim_v1.mirror.metadata[0].name
          }
        }
        volume {
          name = "tmp"
          empty_dir {
            size_limit = "64Mi"
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "mirror" {
  metadata {
    name      = "git-mirror"
    namespace = local.gitops_ns
    labels    = local.mirror_labels
  }
  spec {
    selector = { "app.kubernetes.io/name" = "git-mirror" }
    port {
      name        = "git"
      port        = 9418
      target_port = "git"
    }
  }
}
