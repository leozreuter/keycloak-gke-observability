resource "cloudflare_zero_trust_access_identity_provider" "otp" {
  account_id = data.cloudflare_zone.main.account.id
  name       = "One-time PIN"
  type       = "onetimepin"
  config     = {}
}

# Quem pode entrar: só os e-mails da lista.
resource "cloudflare_zero_trust_access_policy" "keycloak_admins" {
  account_id       = data.cloudflare_zone.main.account.id
  name             = "Keycloak admins"
  decision         = "allow"
  session_duration = "8h"

  include = [
    for e in var.keycloak_admin_emails : {
      email = { email = e }
    }
  ]
}

# console admin e o realm master (onde fica o login do admin).
resource "cloudflare_zero_trust_access_application" "keycloak_admin" {
  account_id                = data.cloudflare_zone.main.account.id
  name                      = "Keycloak admin"
  type                      = "self_hosted"
  session_duration          = "8h"
  app_launcher_visible      = false
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.otp.id]
  auto_redirect_to_identity = true

  destinations = [
    { type = "public", uri = "${local.keycloak_hostname}/admin" },
    { type = "public", uri = "${local.keycloak_hostname}/realms/master" },
  ]

  policies = [
    {
      id         = cloudflare_zero_trust_access_policy.keycloak_admins.id
      precedence = 1
    },
  ]
}
