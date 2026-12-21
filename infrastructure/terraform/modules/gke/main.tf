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

  deletion_protection = false
}

resource "google_container_node_pool" "primary_nodes" {
  name     = "keycloak-node-pool"
  location = "${var.region}-a" # Zonal para testes
  cluster  = google_container_cluster.primary.name

  node_count = 2

  node_config {
    machine_type = "e2-standard-2"
    disk_size_gb = 30
    disk_type    = "pd-balanced"
    oauth_scopes = [
      "https://www.googleapis.com/auth/cloud-platform"
    ]

    workload_metadata_config {
      mode = "GKE_METADATA"
    }
  }
}
