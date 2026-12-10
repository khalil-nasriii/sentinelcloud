# Conditional MFA. Both flows (browser and direct grant) end in a CONDITIONAL sub-flow:
#   "Condition - user role" = mfa-required   ->   OTP is REQUIRED
# Users without the role (employees, developers) log in with a password only. A user with the role but no
# OTP device is sent to "Configure OTP" on their first browser login; a direct grant without a code fails.

locals {
  otp_condition_config = { condUserRole = "mfa-required", negate = "false" }
}

# ---------------------------------------------------------------- browser
resource "keycloak_authentication_flow" "browser" {
  realm_id    = keycloak_realm.sentinel.id
  alias       = "browser-conditional-otp"
  description = "Cookie, or username+password then OTP for mfa-required roles"
}

resource "keycloak_authentication_execution" "browser_cookie" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_flow.browser.alias
  authenticator     = "auth-cookie"
  requirement       = "ALTERNATIVE"
  priority          = 10
}

resource "keycloak_authentication_subflow" "browser_forms" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_flow.browser.alias
  alias             = "browser-conditional-otp-forms"
  requirement       = "ALTERNATIVE"
  priority          = 20
  depends_on        = [keycloak_authentication_execution.browser_cookie]
}

resource "keycloak_authentication_execution" "browser_password" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_subflow.browser_forms.alias
  authenticator     = "auth-username-password-form"
  requirement       = "REQUIRED"
  priority          = 10
}

resource "keycloak_authentication_subflow" "browser_otp" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_subflow.browser_forms.alias
  alias             = "browser-conditional-otp-step"
  requirement       = "CONDITIONAL"
  priority          = 20
  depends_on        = [keycloak_authentication_execution.browser_password]
}

resource "keycloak_authentication_execution" "browser_otp_condition" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_subflow.browser_otp.alias
  authenticator     = "conditional-user-role"
  requirement       = "REQUIRED"
  priority          = 10
}

resource "keycloak_authentication_execution_config" "browser_otp_condition" {
  realm_id     = keycloak_realm.sentinel.id
  execution_id = keycloak_authentication_execution.browser_otp_condition.id
  alias        = "browser-mfa-required-role"
  config       = local.otp_condition_config
}

resource "keycloak_authentication_execution" "browser_otp_form" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_subflow.browser_otp.alias
  authenticator     = "auth-otp-form"
  requirement       = "REQUIRED"
  priority          = 20
  depends_on        = [keycloak_authentication_execution.browser_otp_condition]
}

# ---------------------------------------------------------------- direct grant (test client only, see clients.tf)
resource "keycloak_authentication_flow" "direct_grant" {
  realm_id    = keycloak_realm.sentinel.id
  alias       = "direct-grant-conditional-otp"
  description = "Password grant with OTP (parameter 'totp') for mfa-required roles"
}

resource "keycloak_authentication_execution" "dg_username" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_flow.direct_grant.alias
  authenticator     = "direct-grant-validate-username"
  requirement       = "REQUIRED"
  priority          = 10
}

resource "keycloak_authentication_execution" "dg_password" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_flow.direct_grant.alias
  authenticator     = "direct-grant-validate-password"
  requirement       = "REQUIRED"
  priority          = 20
  depends_on        = [keycloak_authentication_execution.dg_username]
}

resource "keycloak_authentication_subflow" "dg_otp" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_flow.direct_grant.alias
  alias             = "direct-grant-conditional-otp-step"
  requirement       = "CONDITIONAL"
  priority          = 30
  depends_on        = [keycloak_authentication_execution.dg_password]
}

resource "keycloak_authentication_execution" "dg_otp_condition" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_subflow.dg_otp.alias
  authenticator     = "conditional-user-role"
  requirement       = "REQUIRED"
  priority          = 10
}

resource "keycloak_authentication_execution_config" "dg_otp_condition" {
  realm_id     = keycloak_realm.sentinel.id
  execution_id = keycloak_authentication_execution.dg_otp_condition.id
  alias        = "direct-grant-mfa-required-role"
  config       = local.otp_condition_config
}

resource "keycloak_authentication_execution" "dg_otp" {
  realm_id          = keycloak_realm.sentinel.id
  parent_flow_alias = keycloak_authentication_subflow.dg_otp.alias
  authenticator     = "direct-grant-validate-otp"
  requirement       = "REQUIRED"
  priority          = 20
  depends_on        = [keycloak_authentication_execution.dg_otp_condition]
}

resource "keycloak_authentication_bindings" "sentinel" {
  realm_id          = keycloak_realm.sentinel.id
  browser_flow      = keycloak_authentication_flow.browser.alias
  direct_grant_flow = keycloak_authentication_flow.direct_grant.alias
  depends_on = [
    keycloak_authentication_execution.browser_otp_form,
    keycloak_authentication_execution_config.browser_otp_condition,
    keycloak_authentication_execution.dg_otp,
    keycloak_authentication_execution_config.dg_otp_condition,
  ]
}

resource "keycloak_required_action" "configure_totp" {
  realm_id = keycloak_realm.sentinel.id
  alias    = "CONFIGURE_TOTP"
  name     = "Configure OTP"
  enabled  = true
}
