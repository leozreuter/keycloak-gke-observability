locals {
  keycloak_hostname = "${var.keycloak_subdomain}.${var.cloudflare_zone_name}"
}

data "cloudflare_zone" "main" {
  filter = {
    name = var.cloudflare_zone_name
  }
}

resource "random_bytes" "tunnel_secret" {
  length = 32
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "keycloak" {
  account_id    = data.cloudflare_zone.main.account.id
  name          = "keycloak-gke"
  config_src    = "cloudflare"
  tunnel_secret = random_bytes.tunnel_secret.base64
}

# Rotas do tunnel o hostname público vai para o Service do Keycloak
resource "cloudflare_zero_trust_tunnel_cloudflared_config" "keycloak" {
  account_id = data.cloudflare_zone.main.account.id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.keycloak.id

  config = {
    ingress = [
      {
        hostname = local.keycloak_hostname
        service  = "http://keycloak.keycloak.svc.cluster.local:8080"
      },
      {
        # qualquer outro hostname recebe 404
        service = "http_status:404"
      },
    ]
  }
}

resource "cloudflare_dns_record" "keycloak" {
  zone_id = data.cloudflare_zone.main.zone_id
  name    = local.keycloak_hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.keycloak.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1 # 1 = automático (obrigatório com proxy ligado)
  comment = "Keycloak via Cloudflare Tunnel (Terraform)"
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "keycloak" {
  account_id = data.cloudflare_zone.main.account.id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.keycloak.id
}

# O token vai para o Secret Manager e para o ESO
resource "google_secret_manager_secret" "cloudflared_token" {
  secret_id = "cloudflared-tunnel-token"
  replication {
    auto {}
  }

  depends_on = [google_project_service.secretmanager]
}

resource "google_secret_manager_secret_version" "cloudflared_token" {
  secret      = google_secret_manager_secret.cloudflared_token.id
  secret_data = data.cloudflare_zero_trust_tunnel_cloudflared_token.keycloak.token
}
