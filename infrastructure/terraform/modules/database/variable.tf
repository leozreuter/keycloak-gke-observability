variable "region" {
  type = string
}

variable "network_id" {
  description = "VPC onde o Cloud SQL terá IP privado"
  type        = string
}
