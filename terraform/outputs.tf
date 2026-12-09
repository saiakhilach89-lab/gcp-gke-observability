output "deployment" {
  value = {
    project_id              = var.project_id
    region                  = var.region
    name                    = var.name
    zones                   = var.zones
    cluster_names           = { for key, cluster in google_container_cluster.lab : key => cluster.name }
    image_repository        = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.apps.repository_id}"
    dataset                 = google_bigquery_dataset.logs.dataset_id
    cluster_logs_dataset    = google_bigquery_dataset.cluster_logs.dataset_id
    cicd_service_account    = google_service_account.cicd.email
    subnets                 = merge({ for key, subnet in google_compute_subnetwork.cluster : key => subnet.ip_cidr_range }, { lb_proxy = google_compute_subnetwork.lb_proxy.ip_cidr_range, ops = google_compute_subnetwork.ops.ip_cidr_range })
    app_service_account     = google_service_account.apps.email
    grafana_service_account = google_service_account.grafana.email
    secondary_metrics_ip    = google_compute_address.secondary_metrics.address
    primary_node_cidr       = local.clusters.primary.node_cidr
    primary_pod_cidr        = local.clusters.primary.pod_cidr
    enable_public_ingress   = var.enable_public_ingress
    ingress_names           = { for key, address in google_compute_global_address.ingress : key => address.name }
    ingress_ips             = { for key, address in google_compute_global_address.ingress : key => address.address }
    https_hosts             = { for key, address in google_compute_global_address.ingress : key => "${replace(address.address, ".", "-")}.sslip.io" }
    cloud_armor_policy      = var.enable_cloud_armor ? google_compute_security_policy.edge[0].name : ""
    managed_prometheus      = var.enable_managed_prometheus
    binauthz_attestor       = var.enable_binary_authorization ? google_binary_authorization_attestor.ci[0].name : ""
    binauthz_kms_key        = var.enable_binary_authorization ? data.google_kms_crypto_key_version.attestor[0].name : ""
  }
}
