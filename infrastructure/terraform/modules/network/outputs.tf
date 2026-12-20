output "network_id" {
  value = google_compute_network.vpc.id
}

output "subnet_name" {
  value = google_compute_subnetwork.subnet.name
}

output "pods_range_name" {
  value = "pods-range"
}

output "services_range_name" {
  value = "services-range"
}

output "keycloak_ip_address" {
  value = google_compute_global_address.keycloak_ip.address
}

output "keycloak_ip_name" {
  value = google_compute_global_address.keycloak_ip.name
}

output "private_vpc_connection_id" {
  description = "Usado para o Cloud SQL esperar o peering estar pronto"
  value       = google_service_networking_connection.private_vpc_connection.id
}
