# Clients. Every token meant for the HR API carries aud=hr-api (audience mapper), which the API checks.

locals {
  hr_urls = ["https://hr.localhost:8443", "https://hr-dev.localhost:8443"]
}

# The API itself: a resource server only. No login flow can obtain a token *for* this client.
resource "keycloak_openid_client" "hr_api" {
  realm_id                     = keycloak_realm.sentinel.id
  client_id                    = "hr-api"
  name                         = "HR API (resource server)"
  access_type                  = "CONFIDENTIAL"
  standard_flow_enabled        = false
  implicit_flow_enabled        = false
  direct_access_grants_enabled = false
  service_accounts_enabled     = false
}

# Browser / single-page clients: public client, Authorization Code + PKCE (S256). No secret to leak.
resource "keycloak_openid_client" "hr_web" {
  realm_id                        = keycloak_realm.sentinel.id
  client_id                       = "hr-web"
  name                            = "HR web (browser, PKCE)"
  access_type                     = "PUBLIC"
  standard_flow_enabled           = true
  implicit_flow_enabled           = false
  direct_access_grants_enabled    = false
  pkce_code_challenge_method      = "S256"
  valid_redirect_uris             = [for u in local.hr_urls : "${u}/*"]
  valid_post_logout_redirect_uris = [for u in local.hr_urls : "${u}/*"]
  web_origins                     = local.hr_urls
}

# Automation only: the live test suite needs tokens without a browser. Password grant is deprecated
# (OAuth 2.1) and exists here for the lab's tests; MFA is still enforced on it ('totp' parameter).
resource "keycloak_openid_client" "hr_test_cli" {
  realm_id                     = keycloak_realm.sentinel.id
  client_id                    = "hr-test-cli"
  name                         = "LAB TESTS ONLY: password grant with OTP"
  description                  = "Used by tests/m5. Would not exist in a production realm."
  access_type                  = "PUBLIC"
  standard_flow_enabled        = false
  implicit_flow_enabled        = false
  direct_access_grants_enabled = true
}

resource "keycloak_openid_audience_protocol_mapper" "hr_api_audience" {
  for_each                 = { web = keycloak_openid_client.hr_web.id, cli = keycloak_openid_client.hr_test_cli.id }
  realm_id                 = keycloak_realm.sentinel.id
  client_id                = each.value
  name                     = "aud-hr-api"
  included_client_audience = keycloak_openid_client.hr_api.client_id
  add_to_access_token      = true
  add_to_id_token          = false
}

# Prepared for kubectl OIDC login (kubelogin). Not wired to the API server yet: see docs/iam.md.
resource "keycloak_openid_client" "kubernetes" {
  realm_id                     = keycloak_realm.sentinel.id
  client_id                    = "kubernetes"
  name                         = "Kubernetes API (kubelogin)"
  access_type                  = "PUBLIC"
  standard_flow_enabled        = true
  direct_access_grants_enabled = false
  pkce_code_challenge_method   = "S256"
  valid_redirect_uris          = ["http://localhost:8000", "http://localhost:18000"]
}

resource "keycloak_openid_group_membership_protocol_mapper" "kubernetes_groups" {
  realm_id            = keycloak_realm.sentinel.id
  client_id           = keycloak_openid_client.kubernetes.id
  name                = "groups"
  claim_name          = "groups"
  full_path           = false
  add_to_id_token     = true
  add_to_access_token = true
  add_to_userinfo     = true
}

resource "keycloak_openid_audience_protocol_mapper" "kubernetes_audience" {
  realm_id                 = keycloak_realm.sentinel.id
  client_id                = keycloak_openid_client.kubernetes.id
  name                     = "aud-kubernetes"
  included_client_audience = keycloak_openid_client.kubernetes.client_id
  add_to_id_token          = true
  add_to_access_token      = true
}

# Single sign-on for Grafana (M8) and Argo CD (M7): defined now, used later. Their secrets stay in
# Keycloak and in the (git-ignored) OpenTofu state; they will be delivered through Vault.
resource "keycloak_openid_client" "grafana" {
  realm_id                   = keycloak_realm.sentinel.id
  client_id                  = "grafana"
  name                       = "Grafana (M8)"
  access_type                = "CONFIDENTIAL"
  standard_flow_enabled      = true
  pkce_code_challenge_method = "S256"
  valid_redirect_uris        = ["https://grafana.localhost:8443/login/generic_oauth"]
  web_origins                = ["https://grafana.localhost:8443"]
}

resource "keycloak_openid_client" "argocd" {
  realm_id                   = keycloak_realm.sentinel.id
  client_id                  = "argocd"
  name                       = "Argo CD (M7)"
  access_type                = "CONFIDENTIAL"
  standard_flow_enabled      = true
  pkce_code_challenge_method = "S256"
  valid_redirect_uris        = ["https://argocd.localhost:8443/auth/callback"]
  web_origins                = ["https://argocd.localhost:8443"]
}

resource "keycloak_openid_group_membership_protocol_mapper" "sso_groups" {
  for_each   = { grafana = keycloak_openid_client.grafana.id, argocd = keycloak_openid_client.argocd.id }
  realm_id   = keycloak_realm.sentinel.id
  client_id  = each.value
  name       = "groups"
  claim_name = "groups"
  full_path  = false
}

output "issuer" {
  value = "${local.issuer_host}/realms/${keycloak_realm.sentinel.realm}"
}
