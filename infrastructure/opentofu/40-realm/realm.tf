# Realm "sentinel" as code: login policy, roles, groups, MFA flows and clients.
# People (synthetic users) are data, not configuration: scripts/keycloak-users.sh provisions them.

locals {
  issuer_host = "https://auth.localhost:8443"
  # Roles that must pass a second factor. They are composites that include "mfa-required", and the
  # conditional OTP step checks for that one role, so the rule lives in one place.
  mfa_roles = ["manager", "hr-admin", "security-analyst"]
}

resource "keycloak_realm" "sentinel" {
  realm        = "sentinel"
  enabled      = true
  display_name = "SentinelCloud"

  ssl_required    = "external"
  password_policy = "length(12) and upperCase(1) and lowerCase(1) and digits(1) and specialChars(1) and notUsername and notEmail and passwordHistory(3)"

  registration_allowed     = false
  reset_password_allowed   = false # no mail server in the lab
  remember_me              = false
  login_with_email_allowed = false
  duplicate_emails_allowed = false

  # Short-lived tokens: an access token is a bearer credential, so a stolen one is useful for minutes only.
  access_token_lifespan    = "5m"
  sso_session_idle_timeout = "30m"
  sso_session_max_lifespan = "8h"
  access_code_lifespan     = "1m"
  revoke_refresh_token     = true
  refresh_token_max_reuse  = 0

  otp_policy {
    type      = "totp"
    algorithm = "HmacSHA1" # what authenticator apps support universally
    digits    = 6
    period    = 30
  }

  security_defenses {
    headers {
      x_frame_options                     = "DENY"
      content_security_policy             = "frame-src 'self'; frame-ancestors 'self'; object-src 'none';"
      x_content_type_options              = "nosniff"
      x_robots_tag                        = "none"
      strict_transport_security           = "max-age=31536000; includeSubDomains"
      referrer_policy                     = "no-referrer"
      content_security_policy_report_only = ""
    }
    brute_force_detection {
      permanent_lockout                = false
      max_login_failures               = 5
      wait_increment_seconds           = 60
      quick_login_check_milli_seconds  = 1000
      minimum_quick_login_wait_seconds = 60
      max_failure_wait_seconds         = 900
      failure_reset_time_seconds       = 43200
    }
  }

  # Login events are kept for the security analyst (and shipped to Loki in M8).
  lifecycle {
    ignore_changes = [browser_flow, direct_grant_flow] # bound below by keycloak_authentication_bindings
  }
}

resource "keycloak_realm_events" "events" {
  realm_id                     = keycloak_realm.sentinel.id
  events_enabled               = true
  events_expiration            = 604800 # 7 days
  admin_events_enabled         = true
  admin_events_details_enabled = false # details could include credentials in request bodies
  events_listeners             = ["jboss-logging"]
}

# ------------------------------------------------------------------ roles
resource "keycloak_role" "mfa_required" {
  realm_id    = keycloak_realm.sentinel.id
  name        = "mfa-required"
  description = "Marker role: anyone holding it must pass TOTP at login"
}

resource "keycloak_role" "employee" {
  realm_id    = keycloak_realm.sentinel.id
  name        = "employee"
  description = "HR app: own profile and leave"
}

resource "keycloak_role" "manager" {
  realm_id        = keycloak_realm.sentinel.id
  name            = "manager"
  description     = "HR app: direct reports and their leave. MFA required."
  composite_roles = [keycloak_role.employee.id, keycloak_role.mfa_required.id]
}

resource "keycloak_role" "hr_admin" {
  realm_id        = keycloak_realm.sentinel.id
  name            = "hr-admin"
  description     = "HR app: everything, including salaries and the audit log. MFA required."
  composite_roles = [keycloak_role.employee.id, keycloak_role.mfa_required.id]
}

resource "keycloak_role" "security_analyst" {
  realm_id        = keycloak_realm.sentinel.id
  name            = "security-analyst"
  description     = "Read-only security views (Kubernetes group security-analysts). MFA required."
  composite_roles = [keycloak_role.mfa_required.id]
}

# ------------------------------------------------------------------ groups (same names as the Kubernetes persona groups)
resource "keycloak_group" "developers" {
  realm_id = keycloak_realm.sentinel.id
  name     = "developers"
}

resource "keycloak_group" "security_analysts" {
  realm_id = keycloak_realm.sentinel.id
  name     = "security-analysts"
}

resource "keycloak_group" "platform_admins" {
  realm_id = keycloak_realm.sentinel.id
  name     = "platform-admins"
}

resource "keycloak_group_roles" "developers" {
  realm_id = keycloak_realm.sentinel.id
  group_id = keycloak_group.developers.id
  role_ids = [keycloak_role.employee.id]
}

resource "keycloak_group_roles" "security_analysts" {
  realm_id = keycloak_realm.sentinel.id
  group_id = keycloak_group.security_analysts.id
  role_ids = [keycloak_role.security_analyst.id]
}

resource "keycloak_group_roles" "platform_admins" {
  realm_id = keycloak_realm.sentinel.id
  group_id = keycloak_group.platform_admins.id
  role_ids = [keycloak_role.mfa_required.id]
}
