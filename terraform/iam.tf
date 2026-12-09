locals {
  # Least-privilege predefined roles per operating persona.
  persona_roles = {
    dev  = ["roles/container.developer", "roles/logging.viewer", "roles/monitoring.viewer"]
    ops  = ["roles/container.clusterAdmin", "roles/compute.networkViewer", "roles/logging.viewer", "roles/monitoring.editor"]
    sre  = ["roles/container.viewer", "roles/logging.privateLogViewer", "roles/monitoring.editor", "roles/bigquery.dataViewer", "roles/bigquery.jobUser"]
    cicd = ["roles/container.developer"]
  }
  persona_members = merge(var.team_members, {
    cicd = concat(lookup(var.team_members, "cicd", []), ["serviceAccount:${google_service_account.cicd.email}"])
  })
  persona_bindings = {
    for binding in flatten([
      for persona, members in local.persona_members : [
        for pair in setproduct(members, local.persona_roles[persona]) : {
          key = "${persona}|${pair[1]}|${pair[0]}", role = pair[1], member = pair[0]
        }
      ]
    ]) : binding.key => binding
  }
}

resource "google_service_account" "cicd" {
  account_id   = "${var.name}-cicd"
  display_name = "CI/CD deployer (image push and app rollout)"
  depends_on   = [google_project_service.api]
}

resource "google_project_iam_member" "persona" {
  for_each = local.persona_bindings
  project  = var.project_id
  role     = each.value.role
  member   = each.value.member
}

resource "google_artifact_registry_repository_iam_member" "cicd_push" {
  location   = var.region
  repository = google_artifact_registry_repository.apps.name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.cicd.email}"
}
