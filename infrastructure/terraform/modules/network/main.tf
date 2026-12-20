resource "google_compute_network" "vpc" {
  name                    = "keycloak-vpc"
  auto_create_subnetworks = false
}

resource "google_compute_subnetwork" "subnet" {
  name          = "keycloak-subnet"
  region        = var.region
  network       = google_compute_network.vpc.id
  ip_cidr_range = "10.10.0.0/20"

  secondary_ip_range {
    range_name    = "pods-range"
    ip_cidr_range = "10.20.0.0/16"
  }

  secondary_ip_range {
    range_name    = "services-range"
    ip_cidr_range = "10.30.0.0/20"
  }
}

resource "google_compute_firewall" "allow_lb_health_checks" {
  name      = "allow-gcp-lb-health-checks"
  network   = google_compute_network.vpc.id
  direction = "INGRESS"

  source_ranges = ["130.211.0.0/22", "35.191.0.0/16"] # Faixas oficiais de LB/HealthCheck https://docs.cloud.google.com/load-balancing/docs/health-check-concepts#ip-ranges-gfe

  allow {
    protocol = "tcp"
    ports    = ["8080", "9000"]
  }
}

resource "google_compute_global_address" "keycloak_ip" {
  name = "keycloak-ip"
}

resource "google_project_service" "servicenetworking" {
  service            = "servicenetworking.googleapis.com"
  disable_on_destroy = false
}

# Reserva uma faixa de IPs da VPC para os serviços do Google (Cloud SQL).
resource "google_compute_global_address" "private_service_range" {
  name          = "google-managed-services-range"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = "10.40.0.0"
  prefix_length = 16
  network       = google_compute_network.vpc.id
}

resource "google_service_networking_connection" "private_vpc_connection" {
  network                 = google_compute_network.vpc.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.private_service_range.name]

  # Evita um erro conhecido: o Google não deixa apagar o peering
  # enquanto ainda existe um Cloud SQL usando ele.
  deletion_policy = "ABANDON"

  depends_on = [google_project_service.servicenetworking]
}
