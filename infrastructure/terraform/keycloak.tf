resource "random_password" "keycloak_admin" {
  length  = 24
  special = false
}

resource "google_secret_manager_secret" "keycloak_admin_password" {
  secret_id = "keycloak-admin-password"
  replication {
    auto {}
  }

  depends_on = [google_project_service.secretmanager]
}

resource "google_secret_manager_secret_version" "keycloak_admin_password" {
  secret      = google_secret_manager_secret.keycloak_admin_password.id
  secret_data = random_password.keycloak_admin.result
}
