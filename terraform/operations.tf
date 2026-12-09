# Former "skipped" items that fit the credit budget: tracing/profiling IAM,
# private DNS for Google APIs, uptime checks, Cloud Armor and firewall logging.

locals {
  uptime_targets = var.enable_public_ingress ? merge([
    for cluster, address in google_compute_global_address.ingress : {
      "${cluster}-storefront" = { host = address.address, path = "/" }
      "${cluster}-checkout"   = { host = address.address, path = "/api/quote" }
    }
  ]...) : {}
}

resource "google_project_iam_member" "apps_telemetry" {
  for_each = toset(["roles/cloudtrace.agent", "roles/cloudprofiler.agent"])
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.apps.email}"
}

# Private Service Access for Google APIs: *.googleapis.com resolves to the
# private.googleapis.com VIP, reachable from private nodes without NAT.
resource "google_dns_managed_zone" "googleapis" {
  name       = "${var.name}-googleapis"
  dns_name   = "googleapis.com."
  visibility = "private"
  private_visibility_config {
    networks {
      network_url = google_compute_network.lab.id
    }
  }
  depends_on = [google_project_service.api]
}

resource "google_dns_record_set" "private_googleapis" {
  managed_zone = google_dns_managed_zone.googleapis.name
  name         = "private.googleapis.com."
  type         = "A"
  ttl          = 300
  rrdatas      = ["199.36.153.8", "199.36.153.9", "199.36.153.10", "199.36.153.11"]
}

resource "google_dns_record_set" "googleapis_wildcard" {
  managed_zone = google_dns_managed_zone.googleapis.name
  name         = "*.googleapis.com."
  type         = "CNAME"
  ttl          = 300
  rrdatas      = ["private.googleapis.com."]
}

resource "google_dns_managed_zone" "internal" {
  name       = "${var.name}-internal"
  dns_name   = "${var.name}.internal."
  visibility = "private"
  private_visibility_config {
    networks {
      network_url = google_compute_network.lab.id
    }
  }
  depends_on = [google_project_service.api]
}

resource "google_dns_record_set" "secondary_metrics" {
  managed_zone = google_dns_managed_zone.internal.name
  name         = "prometheus-secondary.${google_dns_managed_zone.internal.dns_name}"
  type         = "A"
  ttl          = 300
  rrdatas      = [google_compute_address.secondary_metrics.address]
}

resource "google_monitoring_uptime_check_config" "web" {
  for_each     = local.uptime_targets
  display_name = "${var.name}-${each.key}"
  timeout      = "10s"
  period       = "300s"
  http_check {
    path         = each.value.path
    port         = 80
    validate_ssl = false
    accepted_response_status_codes {
      status_class = "STATUS_CLASS_2XX"
    }
  }
  monitored_resource {
    type   = "uptime_url"
    labels = { project_id = var.project_id, host = each.value.host }
  }
  depends_on = [google_project_service.api]
}

resource "google_monitoring_alert_policy" "uptime" {
  count        = var.enable_public_ingress ? 1 : 0
  display_name = "${var.name} endpoint down"
  combiner     = "OR"
  conditions {
    display_name = "Uptime check failing"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND resource.type=\"uptime_url\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1
      duration        = "600s"
      aggregations {
        alignment_period     = "1200s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE"
        group_by_fields      = ["resource.label.host"]
      }
    }
  }
  documentation {
    content = "A storefront/checkout endpoint failed uptime checks from more than one location. See docs/troubleshooting.md."
  }
}

resource "google_compute_security_policy" "edge" {
  count       = var.enable_cloud_armor ? 1 : 0
  name        = "${var.name}-edge"
  description = "OWASP SQLi/XSS deny rules and per-IP throttling for the web ingress"
  rule {
    action      = "deny(403)"
    priority    = 1000
    description = "SQL injection"
    match {
      expr {
        expression = "evaluatePreconfiguredWaf('sqli-v33-stable', {'sensitivity': 1})"
      }
    }
  }
  rule {
    action      = "deny(403)"
    priority    = 1001
    description = "Cross-site scripting"
    match {
      expr {
        expression = "evaluatePreconfiguredWaf('xss-v33-stable', {'sensitivity': 1})"
      }
    }
  }
  rule {
    action      = "throttle"
    priority    = 2000
    description = "Per-client rate limit"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = 600
        interval_sec = 60
      }
    }
  }
  rule {
    action      = "allow"
    priority    = 2147483647
    description = "Default allow"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }
}

# Explicit, logged version of the implied deny so blocked probes appear in Cloud Logging.
resource "google_compute_firewall" "deny_ingress_logged" {
  name          = "${var.name}-deny-ingress"
  network       = google_compute_network.lab.id
  direction     = "INGRESS"
  priority      = 65000
  source_ranges = ["0.0.0.0/0"]
  deny {
    protocol = "all"
  }
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}
