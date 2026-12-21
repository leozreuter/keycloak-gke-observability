output "gke_cluster_name" {
  description = "Nome do cluster GKE"
  value       = module.gke.cluster_name
}

output "gke_location" {
  description = "Localização do cluster"
  value       = module.gke.location
}

output "vpc_id" {
  description = "ID da VPC"
  value       = module.network.network_id
}

output "keycloak_ip_address" {
  description = "IP público fixo do Keycloak"
  value       = module.network.keycloak_ip_address
}

output "keycloak_ip_name" {
  description = "Nome do IP (usado na annotation do Ingress)"
  value       = module.network.keycloak_ip_name
}

output "keycloak_domain" {
  description = "Domínio do Keycloak via nip.io"
  value       = "keycloak.${module.network.keycloak_ip_address}.nip.io"
}

output "keycloak_db_private_ip" {
  description = "IP privado do Cloud SQL"
  value       = module.database.private_ip
}

output "keycloak_ssl_policy_name" {
  description = "Nome da SSL policy (usado no FrontendConfig)"
  value       = google_compute_ssl_policy.keycloak.name
}

output "keycloak_public_url" {
  description = "URL pública do Keycloak (via Cloudflare Tunnel)"
  value       = "https://${local.keycloak_hostname}"
}

output "cloudflare_tunnel_id" {
  description = "ID do Cloudflare Tunnel"
  value       = cloudflare_zero_trust_tunnel_cloudflared.keycloak.id
}
