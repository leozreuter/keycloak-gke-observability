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
