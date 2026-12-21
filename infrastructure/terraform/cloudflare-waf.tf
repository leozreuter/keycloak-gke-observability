# Regras de firewall customizadas (plano Free: até 5 regras na zona).
resource "cloudflare_ruleset" "waf_custom" {
  zone_id     = data.cloudflare_zone.main.zone_id
  name        = "keycloak-custom-rules"
  description = "Regras de firewall do Keycloak (Terraform)"
  kind        = "zone"
  phase       = "http_request_firewall_custom"

  rules = [
    {
      description = "Bloqueia X-Forwarded-For enviado pelo cliente (IP forjado)"
      expression  = "(http.host eq \"${local.keycloak_hostname}\" and any(lower(http.request.headers.names[*])[*] eq \"x-forwarded-for\"))"
      action      = "block"
      enabled     = true
    },
    {
      description = "Bloqueia tráfego fora do Brasil"
      expression  = "(ip.src.country ne \"BR\")"
      action      = "block"
      enabled     = true
    },
  ]
}

# Rate limit por IP nos endpoints de login (plano Free: 1 regra, janela de 10s).
resource "cloudflare_ruleset" "rate_limit" {
  zone_id     = data.cloudflare_zone.main.zone_id
  name        = "keycloak-rate-limit"
  description = "Rate limit de login do Keycloak (Terraform)"
  kind        = "zone"
  phase       = "http_ratelimit"

  rules = [
    {
      description = "Limita tentativas de login por IP"
      expression  = "(http.request.uri.path contains \"/protocol/openid-connect/token\") or (http.request.uri.path contains \"/login-actions/authenticate\")"
      action      = "block"
      enabled     = true
      ratelimit = {
        characteristics     = ["ip.src", "cf.colo.id"]
        period              = 10
        requests_per_period = var.login_rate_limit_per_10s
        mitigation_timeout  = 10
      }
    },
  ]
}
