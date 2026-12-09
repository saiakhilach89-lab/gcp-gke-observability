variable "project_id" {
  type        = string
  description = "Explicit existing GCP project. Never inferred by Terraform."
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "Supply a valid GCP project ID."
  }
}

variable "allow_billable_resources" {
  type        = bool
  default     = false
  description = "Explicit acknowledgement that this two-cluster lab is not free."
}

variable "name" {
  type    = string
  default = "gke-observe"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,17}[a-z0-9]$", var.name))
    error_message = "Use 2-19 lowercase letters, digits or hyphens, beginning with a letter."
  }
}

variable "region" {
  type    = string
  default = "us-central1"
}

variable "zones" {
  type    = map(string)
  default = { primary = "us-central1-a", secondary = "us-central1-b" }
  validation {
    condition     = toset(keys(var.zones)) == toset(["primary", "secondary"])
    error_message = "Exactly primary and secondary zones are required."
  }
}

variable "operator_cidrs" {
  type        = list(string)
  description = "Trusted public IPv4 CIDRs allowed to reach cluster API servers."
  validation {
    condition = length(var.operator_cidrs) > 0 && alltrue([
      for cidr in var.operator_cidrs :
      can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) >= 24, false)
    ])
    error_message = "Supply explicit narrow IPv4 CIDRs (/24 or narrower), normally your public IP/32."
  }
}

variable "machine_type" {
  type    = string
  default = "e2-standard-2"
}

variable "team_members" {
  type        = map(list(string))
  default     = {}
  description = "Optional IAM principals per persona (dev, ops, sre, cicd), e.g. group:sre@example.com."
  validation {
    condition     = alltrue([for k in keys(var.team_members) : contains(["dev", "ops", "sre", "cicd"], k)])
    error_message = "team_members keys must be dev, ops, sre or cicd."
  }
}

variable "enable_public_ingress" {
  type        = bool
  default     = false
  description = "Reserve two billable global IPs and allow public ingress installation."
}

variable "enable_cloud_armor" {
  type        = bool
  default     = false
  description = "Attach a Cloud Armor policy (about USD 5/month plus USD 1/rule). Free-trial projects have a SECURITY_POLICY_RULES quota of 0, so this is off by default."
}

variable "enable_managed_prometheus" {
  type        = bool
  default     = true
  description = "Enable Google Cloud Managed Service for Prometheus (billed per ingested sample)."
}

variable "enable_flow_logs" {
  type        = bool
  default     = true
  description = "Enable sampled VPC Flow Logs on the cluster and ops subnets."
}

variable "enable_binary_authorization" {
  description = "Create a KMS-backed attestor and project Binary Authorization policy and evaluate it on both clusters."
  type        = bool
  default     = true
}

variable "binauthz_enforcement_mode" {
  description = "DRYRUN_AUDIT_LOG_ONLY (log violations) or ENFORCED_BLOCK_AND_AUDIT_LOG (block unattested images)."
  type        = string
  default     = "ENFORCED_BLOCK_AND_AUDIT_LOG"
  validation {
    condition     = contains(["DRYRUN_AUDIT_LOG_ONLY", "ENFORCED_BLOCK_AND_AUDIT_LOG"], var.binauthz_enforcement_mode)
    error_message = "Use DRYRUN_AUDIT_LOG_ONLY or ENFORCED_BLOCK_AND_AUDIT_LOG."
  }
}
