module "network" {
  source = "./modules/network"

  region = var.region
}

module "gke" {
  source = "./modules/gke"

  project_id   = var.project_id
  region       = var.region
  cluster_name = var.cluster_name

  network_id          = module.network.network_id
  subnet_name         = module.network.subnet_name
  pods_range_name     = module.network.pods_range_name
  services_range_name = module.network.services_range_name
}

module "database" {
  source = "./modules/database"

  region     = var.region
  network_id = module.network.network_id

  depends_on = [module.network, google_project_service.secretmanager]
}
