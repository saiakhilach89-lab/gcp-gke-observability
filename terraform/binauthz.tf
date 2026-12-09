# Binary Authorization: images must carry a KMS-signed attestation from the
# "built-by-ci" attestor. Roll out with binauthz_enforcement_mode = DRYRUN_AUDIT_LOG_ONLY
# (violations only logged), then enforce once every image is attested.
# GKE system images are exempted by the Google-maintained global policy.
resource "google_project_service" "binauthz" {
  for_each           = var.enable_binary_authorization ? toset(["binaryauthorization.googleapis.com", "containeranalysis.googleapis.com", "cloudkms.googleapis.com"]) : toset([])
  service            = each.value
  disable_on_destroy = false
  depends_on         = [terraform_data.cost_consent]
}

resource "google_kms_key_ring" "binauthz" {
  count      = var.enable_binary_authorization ? 1 : 0
  name       = "${var.name}-binauthz"
  location   = var.region
  depends_on = [google_project_service.binauthz]
}

resource "google_kms_crypto_key" "attestor" {
  count    = var.enable_binary_authorization ? 1 : 0
  name     = "attestor-signing"
  key_ring = google_kms_key_ring.binauthz[0].id
  purpose  = "ASYMMETRIC_SIGN"
  version_template {
    algorithm = "EC_SIGN_P256_SHA256"
  }
}

data "google_kms_crypto_key_version" "attestor" {
  count      = var.enable_binary_authorization ? 1 : 0
  crypto_key = google_kms_crypto_key.attestor[0].id
}

resource "google_container_analysis_note" "attestor" {
  count = var.enable_binary_authorization ? 1 : 0
  name  = "${var.name}-built-by-ci"
  attestation_authority {
    hint {
      human_readable_name = "Images built and pushed by scripts/Build-Image.ps1"
    }
  }
  depends_on = [google_project_service.binauthz]
}

resource "google_binary_authorization_attestor" "ci" {
  count = var.enable_binary_authorization ? 1 : 0
  name  = "${var.name}-built-by-ci"
  attestation_authority_note {
    note_reference = google_container_analysis_note.attestor[0].name
    public_keys {
      id = data.google_kms_crypto_key_version.attestor[0].id
      pkix_public_key {
        public_key_pem      = data.google_kms_crypto_key_version.attestor[0].public_key[0].pem
        signature_algorithm = data.google_kms_crypto_key_version.attestor[0].public_key[0].algorithm
      }
    }
  }
}

resource "google_binary_authorization_policy" "project" {
  count                         = var.enable_binary_authorization ? 1 : 0
  global_policy_evaluation_mode = "ENABLE"
  # Pinned upstream images of the self-managed Grafana/Prometheus stack.
  dynamic "admission_whitelist_patterns" {
    for_each = ["docker.io/grafana/*", "quay.io/kiwigrid/*", "quay.io/prometheus/*", "quay.io/prometheus-operator/*", "registry.k8s.io/kube-state-metrics/*"]
    content {
      name_pattern = admission_whitelist_patterns.value
    }
  }
  default_admission_rule {
    evaluation_mode         = "REQUIRE_ATTESTATION"
    enforcement_mode        = var.binauthz_enforcement_mode
    require_attestations_by = [google_binary_authorization_attestor.ci[0].name]
  }
}
