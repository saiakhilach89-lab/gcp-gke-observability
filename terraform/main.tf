locals {
  apis = toset([
    "artifactregistry.googleapis.com", "bigquery.googleapis.com",
    "cloudprofiler.googleapis.com", "cloudtrace.googleapis.com",
    "clouderrorreporting.googleapis.com", "dns.googleapis.com",
    "cloudresourcemanager.googleapis.com", "compute.googleapis.com",
    "container.googleapis.com", "iam.googleapis.com",
    "iamcredentials.googleapis.com", "logging.googleapis.com",
    "monitoring.googleapis.com", "secretmanager.googleapis.com",
    "sts.googleapis.com",
  ])
  clusters = {
    primary = {
      node_cidr    = "10.10.0.0/20", pod_cidr = "10.20.0.0/16"
      service_cidr = "10.30.0.0/20", master_cidr = "172.16.0.0/28"
    }
    secondary = {
      node_cidr    = "10.40.0.0/20", pod_cidr = "10.50.0.0/16"
      service_cidr = "10.60.0.0/20", master_cidr = "172.16.0.16/28"
    }
  }
  node_roles = toset([
    "roles/logging.logWriter", "roles/monitoring.metricWriter",
    "roles/monitoring.viewer", "roles/stackdriver.resourceMetadata.writer",
  ])
}

resource "terraform_data" "cost_consent" {
  lifecycle {
    precondition {
      condition     = var.allow_billable_resources
      error_message = "STOP: two GKE clusters, nodes, NAT and load balancers are billable. Explicitly acknowledge costs first."
    }
    precondition {
      condition     = alltrue([for zone in values(var.zones) : startswith(zone, "${var.region}-")])
      error_message = "Both cluster zones must belong to region."
    }
  }
}

resource "google_project_service" "api" {
  for_each           = local.apis
  service            = each.value
  disable_on_destroy = false
  depends_on         = [terraform_data.cost_consent]
}

resource "google_compute_network" "lab" {
  name                    = var.name
  auto_create_subnetworks = false
  depends_on              = [google_project_service.api]
}

resource "google_compute_subnetwork" "cluster" {
  for_each                 = local.clusters
  name                     = "${var.name}-${each.key}"
  region                   = var.region
  network                  = google_compute_network.lab.id
  ip_cidr_range            = each.value.node_cidr
  private_ip_google_access = true
  dynamic "log_config" {
    for_each = var.enable_flow_logs ? [1] : []
    content {
      aggregation_interval = "INTERVAL_10_MIN"
      flow_sampling        = 0.1
      metadata             = "INCLUDE_ALL_METADATA"
    }
  }
  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = each.value.pod_cidr
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = each.value.service_cidr
  }
}

# Reserved for regional Envoy-based load balancers; no cost until a proxy LB uses it.
resource "google_compute_subnetwork" "lb_proxy" {
  name          = "${var.name}-lb-proxy"
  region        = var.region
  network       = google_compute_network.lab.id
  ip_cidr_range = "10.70.0.0/23"
  purpose       = "REGIONAL_MANAGED_PROXY"
  role          = "ACTIVE"
}

resource "google_compute_subnetwork" "ops" {
  name                     = "${var.name}-ops"
  region                   = var.region
  network                  = google_compute_network.lab.id
  ip_cidr_range            = "10.80.0.0/24"
  private_ip_google_access = true
  dynamic "log_config" {
    for_each = var.enable_flow_logs ? [1] : []
    content {
      aggregation_interval = "INTERVAL_10_MIN"
      flow_sampling        = 0.1
      metadata             = "INCLUDE_ALL_METADATA"
    }
  }
}

resource "google_compute_router" "lab" {
  name    = var.name
  network = google_compute_network.lab.id
  region  = var.region
}

resource "google_compute_router_nat" "egress" {
  name                               = "${var.name}-egress"
  router                             = google_compute_router.lab.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

resource "google_service_account" "nodes" {
  account_id   = "${var.name}-nodes"
  display_name = "GKE node logging, monitoring and image pulls"
  depends_on   = [google_project_service.api]
}

resource "google_project_iam_member" "node_roles" {
  for_each = local.node_roles
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.nodes.email}"
}

resource "google_artifact_registry_repository" "apps" {
  location      = var.region
  repository_id = var.name
  format        = "DOCKER"
  depends_on    = [google_project_service.api]
}

resource "google_artifact_registry_repository_iam_member" "node_pull" {
  location   = var.region
  repository = google_artifact_registry_repository.apps.name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.nodes.email}"
}

resource "google_container_cluster" "lab" {
  for_each                 = local.clusters
  name                     = "${var.name}-${each.key}"
  location                 = var.zones[each.key]
  network                  = google_compute_network.lab.id
  subnetwork               = google_compute_subnetwork.cluster[each.key].id
  remove_default_node_pool = true
  initial_node_count       = 1
  deletion_protection      = false
  networking_mode          = "VPC_NATIVE"
  resource_labels          = { purpose = "observability-lab", environment = "lab" }
  release_channel {
    channel = "REGULAR"
  }
  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
    master_ipv4_cidr_block  = each.value.master_cidr
  }
  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = var.operator_cidrs
      content {
        cidr_block   = cidr_blocks.value
        display_name = "operator-${cidr_blocks.key}"
      }
    }
  }
  datapath_provider = "ADVANCED_DATAPATH"
  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS", "APISERVER", "SCHEDULER", "CONTROLLER_MANAGER"]
  }
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = var.enable_managed_prometheus
    }
  }
  addons_config {
    http_load_balancing {
      disabled = false
    }
  }
  enable_shielded_nodes = true
  dynamic "binary_authorization" {
    for_each = var.enable_binary_authorization ? [1] : []
    content {
      evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"
    }
  }
  depends_on = [
    google_binary_authorization_policy.project,
    google_project_iam_member.node_roles,
    google_artifact_registry_repository_iam_member.node_pull,
    google_compute_router_nat.egress,
  ]
}

resource "google_container_node_pool" "apps" {
  for_each   = local.clusters
  name       = "apps"
  cluster    = google_container_cluster.lab[each.key].name
  location   = var.zones[each.key]
  node_count = 2
  autoscaling {
    min_node_count = 2
    max_node_count = 3
  }
  management {
    auto_repair  = true
    auto_upgrade = true
  }
  node_config {
    machine_type    = var.machine_type
    disk_size_gb    = 30
    disk_type       = "pd-balanced"
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    tags            = ["${var.name}-nodes"]
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
    metadata = { disable-legacy-endpoints = "true" }
  }
  lifecycle {
    ignore_changes = [node_count]
  }
}

resource "google_compute_firewall" "health_checks" {
  name          = "${var.name}-lb-health"
  network       = google_compute_network.lab.id
  source_ranges = ["35.191.0.0/16", "130.211.0.0/22"]
  target_tags   = ["${var.name}-nodes"]
  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }
}

resource "google_compute_address" "secondary_metrics" {
  name         = "${var.name}-secondary-metrics"
  address_type = "INTERNAL"
  region       = var.region
  subnetwork   = google_compute_subnetwork.cluster["secondary"].id
}

resource "google_compute_global_address" "ingress" {
  for_each   = var.enable_public_ingress ? local.clusters : {}
  name       = "${var.name}-${each.key}-web"
  depends_on = [google_project_service.api]
}
