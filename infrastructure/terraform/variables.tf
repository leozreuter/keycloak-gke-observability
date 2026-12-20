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
