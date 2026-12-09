# Deployment evidence

**Current status: project verified, not deployed; no cloud evidence exists.**

The supplied GCP project ID was verified and billing is enabled. No resources
have been provisioned, and no app endpoint, Grafana dashboard screenshot/export,
BigQuery query result or cloud telemetry has been verified. Do not treat the
dashboard JSON as a screenshot or claim the architecture is running.

A Terraform plan was generated for review: **43 resources to add, 0 to change,
0 to destroy**. The plan was not applied. It is a resource-change plan, not a
price estimate or spending cap. The operator authorized using existing credits
only; no out-of-pocket spend or resource provisioning was authorized.

After an approved deployment, place only genuine, reviewed evidence here:

- The endpoint URLs and a timestamped successful API check.
- A Grafana screenshot/export showing the six panels with real data.
- Sample BigQuery query output with project-sensitive identifiers reviewed.
- The result of `scripts\Test-Deployment.ps1`.

Redact account names, tokens, secret values, and other sensitive information.
The deployment verification script writes generated JSON output into this
directory; this README is retained in source control while generated output
files are ignored.

