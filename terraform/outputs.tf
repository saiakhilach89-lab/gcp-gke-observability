output "deployment" {
  value = {
    project_id              = var.project_id
    region                  = var.region
    name                    = var.name
    zones                   = var.zones
    cluster_names           = { for key, cluster in google_container_cluster.lab : key => cluster.name }
    image_repository        = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.apps.repository_id}"
    dataset                 = google_bigquery_dataset.logs.dataset_id
    app_service_account     = google_service_account.apps.email
    grafana_service_account = google_service_account.grafana.email
    secondary_metrics_ip    = google_compute_address.secondary_metrics.address
    primary_node_cidr       = local.clusters.primary.node_cidr
    primary_pod_cidr        = local.clusters.primary.pod_cidr
    enable_public_ingress   = var.enable_public_ingress
    ingress_names           = { for key, address in google_compute_global_address.ingress : key => address.name }
    ingress_ips             = { for key, address in google_compute_global_address.ingress : key => address.address }
  }
}
