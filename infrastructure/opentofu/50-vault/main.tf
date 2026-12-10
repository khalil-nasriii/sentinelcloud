# Vault configuration as code: audit, Kubernetes auth, KV v2, the database secrets engine and least-
# privilege policies. One Vault role, one policy and one database role per application environment.

locals {
  envs = {
    production = {
      db_host     = "hr-db-rw.production.svc"
      default_ttl = 3600  # 1 h
      max_ttl     = 86400 # 24 h
    }
    development = {
      db_host     = "hr-db-rw.development.svc"
      default_ttl = 120 # 2 min: short on purpose, so credential rotation is visible in tests/m5
      max_ttl     = 600 # 10 min
    }
  }
}

# Bootstrap passwords of the "vault" PostgreSQL role (scripts/vault-db-bootstrap.sh). Vault rotates them
# immediately (database/rotate-root), after which only Vault knows the real password and these values,
# kept in the git-ignored state, are dead.
variable "db_bootstrap_passwords" {
  type      = map(string)
  sensitive = true
  default   = {}
}

# ------------------------------------------------------------------ audit: every request, to stdout -> Loki (M8)
resource "vault_audit" "stdout" {
  type        = "file"
  path        = "stdout"
  description = "All requests and responses (secrets HMAC-ed), collected from the pod log"
  options = {
    file_path = "stdout"
    format    = "json"
  }
}

# ------------------------------------------------------------------ Kubernetes auth
resource "vault_auth_backend" "kubernetes" {
  type = "kubernetes"
  path = "kubernetes"
}

resource "vault_kubernetes_auth_backend_config" "in_cluster" {
  backend         = vault_auth_backend.kubernetes.path
  kubernetes_host = "https://kubernetes.default.svc:443"
  # Vault uses its own ServiceAccount (system:auth-delegator) to call TokenReview, and the pod's CA.
}

resource "vault_kubernetes_auth_backend_role" "hr_api" {
  for_each                         = local.envs
  backend                          = vault_auth_backend.kubernetes.path
  role_name                        = "hr-api-${each.key}"
  bound_service_account_names      = ["hr-api"]
  bound_service_account_namespaces = [each.key]
  audience                         = "vault" # only tokens minted for Vault (projected volume) are accepted
  token_policies                   = [vault_policy.hr_api[each.key].name]
  token_ttl                        = 3600
  token_max_ttl                    = 86400
  token_type                       = "service"
}

# ------------------------------------------------------------------ KV v2: application configuration
resource "vault_mount" "kv" {
  path        = "kv"
  type        = "kv"
  options     = { version = "2" }
  description = "Application configuration (non-generated secrets)"
}

resource "vault_kv_secret_v2" "hr_api_config" {
  for_each = local.envs
  mount    = vault_mount.kv.path
  name     = "hr-api/${each.key}/config"
  data_json = jsonencode({
    log_level    = each.key == "production" ? "INFO" : "DEBUG"
    environment  = each.key
    data_classes = "synthetic"
  })
}

# ------------------------------------------------------------------ database secrets engine
resource "vault_mount" "database" {
  path        = "database"
  type        = "database"
  description = "Dynamic PostgreSQL credentials for the HR databases"
}

resource "vault_database_secret_backend_connection" "hr" {
  for_each      = local.envs
  backend       = vault_mount.database.path
  name          = "hr-${each.key}"
  allowed_roles = ["hr-api-${each.key}"]

  postgresql {
    connection_url          = "postgresql://{{username}}:{{password}}@${each.value.db_host}:5432/app?sslmode=require"
    username                = "vault"
    password                = lookup(var.db_bootstrap_passwords, each.key, "")
    password_authentication = "scram-sha-256" # gitleaks:allow (algorithm name, not a password)
    max_open_connections    = 2
  }

  lifecycle {
    ignore_changes = [postgresql[0].password] # rotated by Vault (rotate-root) right after creation
  }
}

resource "vault_database_secret_backend_role" "hr_api" {
  for_each    = local.envs
  backend     = vault_mount.database.path
  name        = "hr-api-${each.key}"
  db_name     = vault_database_secret_backend_connection.hr[each.key].name
  default_ttl = each.value.default_ttl
  max_ttl     = each.value.max_ttl

  # Each credential is a short-lived login that acts as the "app" role: every session switches to it
  # (ALTER ROLE ... SET role), so tables created by migrations stay owned by "app", never by a user
  # that Vault will drop.
  creation_statements = [
    "CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}' IN ROLE app;",
    "ALTER ROLE \"{{name}}\" SET role = 'app';",
  ]
  # Revocation also kills live sessions, so a revoked credential stops working at once.
  # No REASSIGN/DROP OWNED: the login owns nothing (every session runs as "app"), and since PostgreSQL 16
  # the creator of a role gets only ADMIN on it, not its privileges, so REASSIGN OWNED is refused
  # (found by tests/m5/vault.sh: "permission denied to reassign objects").
  revocation_statements = [
    "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = '{{name}}';",
    "DROP ROLE IF EXISTS \"{{name}}\";",
  ]
}

# ------------------------------------------------------------------ policies (least privilege)
resource "vault_policy" "hr_api" {
  for_each = local.envs
  name     = "hr-api-${each.key}"
  policy   = <<-HCL
    # hr-api in ${each.key}: its own database credentials and its own configuration. Nothing else.
    path "database/creds/hr-api-${each.key}" {
      capabilities = ["read"]
    }
    path "kv/data/hr-api/${each.key}/*" {
      capabilities = ["read"]
    }
  HCL
}

# Day-to-day administration after the root token is revoked. Deliberately NOT root: it cannot seal,
# rekey, generate a root token, read raw storage or restore Raft snapshots.
resource "vault_policy" "platform_admin" {
  name   = "platform-admin"
  policy = <<-HCL
    path "sys/audit*"            { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }
    path "sys/auth*"             { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }
    path "sys/mounts*"           { capabilities = ["create", "read", "update", "delete", "list"] }
    # tuning an AUTH mount goes through sys/mounts/auth/<path>/tune and needs sudo, like sys/auth
    # (found when the first change after root revocation failed to refresh with 403)
    path "sys/mounts/auth/*"     { capabilities = ["read", "update", "sudo"] }
    path "sys/policies/acl/*"    { capabilities = ["create", "read", "update", "delete", "list"] }
    path "sys/policy/*"          { capabilities = ["create", "read", "update", "delete", "list"] }
    path "sys/leases/*"          { capabilities = ["create", "read", "update", "list", "sudo"] }
    path "sys/capabilities-self" { capabilities = ["update"] }
    path "auth/kubernetes/*"     { capabilities = ["create", "read", "update", "delete", "list"] }
    path "auth/token/lookup-self" { capabilities = ["read"] }
    path "auth/token/renew-self"  { capabilities = ["update"] }
    path "database/*"            { capabilities = ["create", "read", "update", "delete", "list"] }
    path "kv/*"                  { capabilities = ["create", "read", "update", "delete", "list"] }
  HCL
}
