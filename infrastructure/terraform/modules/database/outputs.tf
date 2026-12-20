output "private_ip" {
  description = "IP privado do Postgres (KC_DB_URL_HOST)"
  value       = google_sql_database_instance.keycloak.private_ip_address
}

output "instance_name" {
  value = google_sql_database_instance.keycloak.name
}
