resource "google_project_service" "sqladmin" {
  service            = "sqladmin.googleapis.com"
  disable_on_destroy = false
}

# Motivo: o Google não deixa reutilizar o nome de uma instância apagada
# por cerca de 1 semana. Sem sufixo, um destroy + apply falharia.
resource "random_id" "db_suffix" {
  byte_length = 3
}

resource "google_sql_database_instance" "keycloak" {
  name             = "keycloak-db-${random_id.db_suffix.hex}"
  database_version = "POSTGRES_17"
  region           = var.region

  # Permite destroy. Em prod seria true.
  deletion_protection = false

  settings {
    edition           = "ENTERPRISE"
    tier              = "db-f1-micro"
    availability_type = "ZONAL"

    disk_type       = "PD_SSD"
    disk_size       = 10
    disk_autoresize = true

    ip_configuration {
      ipv4_enabled    = false
      private_network = var.network_id
      ssl_mode        = "ENCRYPTED_ONLY"
    }

    backup_configuration {
      enabled    = true
      start_time = "03:00" # UTC
    }

    database_flags {
      name  = "max_connections"
      value = "50"
    }
  }

  depends_on = [google_project_service.sqladmin]
}

resource "google_sql_database" "keycloak" {
  name     = "keycloak_db"
  instance = google_sql_database_instance.keycloak.name
}

resource "random_password" "keycloak_db" {
  length  = 32
  special = false # evita caracteres que quebram URLs de conexão
}

resource "google_sql_user" "keycloak" {
  name     = "keycloak_user"
  instance = google_sql_database_instance.keycloak.name
  password = random_password.keycloak_db.result
}

# Credenciais no Secret Manager (lidas pelo ESO)
# devem ser iguais em k8s/keycloak/keycloak-db-external-secret.yaml
resource "google_secret_manager_secret" "db_name" {
  secret_id = "keycloak-db-name"
  replication {
    auto {}
  }
}
resource "google_secret_manager_secret" "db_username" {
  secret_id = "keycloak-db-username"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret" "db_password" {
  secret_id = "keycloak-db-password"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret" "db_host" {
  secret_id = "keycloak-db-host"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "db_name" {
  secret      = google_secret_manager_secret.db_name.id
  secret_data = google_sql_database.keycloak.name
}

resource "google_secret_manager_secret_version" "db_username" {
  secret      = google_secret_manager_secret.db_username.id
  secret_data = google_sql_user.keycloak.name
}

resource "google_secret_manager_secret_version" "db_password" {
  secret      = google_secret_manager_secret.db_password.id
  secret_data = random_password.keycloak_db.result
}

resource "google_secret_manager_secret_version" "db_host" {
  secret      = google_secret_manager_secret.db_host.id
  secret_data = google_sql_database_instance.keycloak.private_ip_address
}
