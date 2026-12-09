resource "google_bigquery_dataset" "logs" {
  dataset_id                  = replace("${var.name}_logs", "-", "_")
  location                    = var.region
  default_table_expiration_ms = 604800000
  delete_contents_on_destroy  = false
  depends_on                  = [google_project_service.api]
}

resource "google_logging_project_sink" "apps" {
  name                   = "${var.name}-app-logs"
  destination            = "bigquery.googleapis.com/${google_bigquery_dataset.logs.id}"
  unique_writer_identity = true
  filter                 = <<-FILTER
    resource.type="k8s_container"
    resource.labels.namespace_name="apps"
    (resource.labels.cluster_name="${var.name}-primary" OR resource.labels.cluster_name="${var.name}-secondary")
    logName="projects/${var.project_id}/logs/stdout"
    jsonPayload.event="http_request"
  FILTER
  bigquery_options {
    use_partitioned_tables = true
  }
}

resource "google_bigquery_dataset_iam_member" "sink_writer" {
  dataset_id = google_bigquery_dataset.logs.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = google_logging_project_sink.apps.writer_identity
}

resource "google_bigquery_dataset" "cluster_logs" {
  dataset_id                  = replace("${var.name}_cluster_logs", "-", "_")
  location                    = var.region
  default_table_expiration_ms = 604800000
  delete_contents_on_destroy  = false
  depends_on                  = [google_project_service.api]
}

resource "google_logging_project_sink" "cluster" {
  name                   = "${var.name}-cluster-logs"
  destination            = "bigquery.googleapis.com/${google_bigquery_dataset.cluster_logs.id}"
  unique_writer_identity = true
  filter                 = <<-FILTER
    resource.type=("k8s_cluster" OR "k8s_node" OR "k8s_control_plane_component")
    (resource.labels.cluster_name="${var.name}-primary" OR resource.labels.cluster_name="${var.name}-secondary")
  FILTER
  bigquery_options {
    use_partitioned_tables = true
  }
}

resource "google_bigquery_dataset_iam_member" "cluster_sink_writer" {
  dataset_id = google_bigquery_dataset.cluster_logs.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = google_logging_project_sink.cluster.writer_identity
}

resource "google_service_account" "grafana" {
  account_id   = "${var.name}-grafana"
  display_name = "Grafana keyless BigQuery reader"
  depends_on   = [google_project_service.api]
}

resource "google_service_account_iam_member" "grafana_workload" {
  service_account_id = google_service_account.grafana.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[monitoring/grafana]"
  # The workload identity pool only exists after the first WI-enabled cluster is created.
  depends_on = [google_container_cluster.lab]
}

resource "google_project_iam_member" "grafana_jobs" {
  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${google_service_account.grafana.email}"
}

resource "google_bigquery_dataset_iam_member" "grafana_reader" {
  dataset_id = google_bigquery_dataset.logs.dataset_id
  role       = "roles/bigquery.dataViewer"
  member     = "serviceAccount:${google_service_account.grafana.email}"
}

resource "google_service_account" "apps" {
  account_id   = "${var.name}-apps"
  display_name = "Application Workload Identity"
  depends_on   = [google_project_service.api]
}

resource "google_service_account_iam_member" "apps_workload" {
  service_account_id = google_service_account.apps.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[apps/web]"
  depends_on         = [google_container_cluster.lab]
}

resource "google_secret_manager_secret" "example" {
  secret_id = "${var.name}-example"
  replication {
    auto {}
  }
  depends_on = [google_project_service.api]
}

resource "google_secret_manager_secret_iam_member" "apps_reader" {
  secret_id = google_secret_manager_secret.example.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.apps.email}"
}
