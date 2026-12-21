variable "project_id" {
  description = "ID do projeto na Google Cloud"
  type        = string
}

variable "region" {
  description = "Região onde a infraestrutura será criada"
  type        = string
  default     = "us-central1"
}

variable "cluster_name" {
  description = "Nome do cluster GKE"
  type        = string
  default     = "keycloak-gke"
}

variable "environment" {
  description = "Ambiente de implantação"
  type        = string
  default     = "dev"
}

variable "cloudflare_api_token" {
  description = "API Token da Cloudflare"
  type        = string
  sensitive   = true
}

variable "cloudflare_zone_name" {
  description = "Domínio (zona) na Cloudflare"
  type        = string
}

variable "keycloak_subdomain" {
  description = "Subdomínio público do Keycloak"
  type        = string
}

variable "login_rate_limit_per_10s" {
  description = "Máximo de requisições de login por IP a cada 10 segundos (rate limit da Cloudflare)"
  type        = number
  default     = 20
}

variable "keycloak_admin_emails" {
  description = "E-mails autorizados pelo Cloudflare Access a abrir o console admin do Keycloak"
  type        = list(string)
}
