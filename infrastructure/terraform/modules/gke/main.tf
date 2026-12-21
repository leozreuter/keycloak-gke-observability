resource "google_container_cluster" "primary" {
  name     = var.cluster_name
  location = "${var.region}-a" # Zonal para testes

  network    = var.network_id
  subnetwork = var.subnet_name

  initial_node_count = 1

  networking_mode   = "VPC_NATIVE"
  datapath_provider = "ADVANCED_DATAPATH"
  ip_allocation_policy {
    cluster_secondary_range_name  = var.pods_range_name
    services_secondary_range_name = var.services_range_name
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  private_cluster_config {
    enable_private_nodes = true
  }

  deletion_protection = false
}

resource "google_service_account" "gke_nodes" {
  account_id   = "gke-nodes"
  display_name = "GKE nodes"
}

resource "google_project_iam_member" "gke_nodes_default" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = "serviceAccount:${google_service_account.gke_nodes.email}"
}

resource "google_container_node_pool" "private_nodes" {
  name     = "keycloak-private-pool"
  location = "${var.region}-a"
  cluster  = google_container_cluster.primary.name

  node_count = 2

  network_config {
    enable_private_nodes = true
  }

  node_config {
    machine_type    = "e2-standard-2"
    disk_size_gb    = 20
    disk_type       = "pd-balanced"
    service_account = google_service_account.gke_nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }

  upgrade_settings {
    max_surge       = 1
    max_unavailable = 0
  }

  # A SA precisa do papel antes de o nó registrar logs/métricas.
  depends_on = [google_project_iam_member.gke_nodes_default]
}
