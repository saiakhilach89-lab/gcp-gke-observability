# Troubleshooting exercise

**Status: reproducible exercise, not a production incident.** No GCP
deployment has been performed for this repository, so this document does not
claim observed cloud logs, screenshots or a real incident.

## Scenario: BigQuery has no `stdout` table and the dashboard query fails

**Symptom:** `scripts\Initialize-BigQuery.ps1` cannot find
`PROJECT.DATASET.stdout`, or Grafana's error-rate panel returns a table-not-
found error / no data.

**Why it happens:** Cloud Logging sink delivery is asynchronous. BigQuery
creates the sink table after matching log entries arrive; creating the
Terraform sink and dataset does not create the raw table or backfill earlier
logs. The normalized `request_logs` view is intentionally created only after
`stdout` exists.

**Reproduce after a successful deployment:**

1. Check the project sink and dataset from the Terraform output:

   ```powershell
   gcloud logging sinks list --project YOUR_PROJECT_ID
   bq --project_id=YOUR_PROJECT_ID ls YOUR_PROJECT_ID:YOUR_DATASET
   ```

2. Send app traffic to both clusters:

   ```powershell
   ./scripts/Send-Traffic.ps1
   ```

3. If ingress is enabled, inspect Cloud Logging for an app request matching
   the sink filter. The matching record has `resource.type="k8s_container"`,
   namespace `apps`, log `stdout`, and `jsonPayload.event="http_request"`.
   Check sink writer access on the dataset if matching entries exist but
   export still fails.

4. Wait for delivery, list the dataset again, then create the normalized view:

   ```powershell
   bq --project_id=YOUR_PROJECT_ID ls YOUR_PROJECT_ID:YOUR_DATASET
   ./scripts/Initialize-BigQuery.ps1
   ```

5. Run the request-count query in `bigquery\queries.sql`. Confirm rows exist
   for both cluster names and both apps before interpreting the Grafana panel.

**Resolution:** Ensure traffic reaches the application, the sink filter
matches, the sink writer identity has `roles/bigquery.dataEditor` on the
dataset, and allow time for asynchronous delivery. Then create/refresh the
view after the raw table is present. If the panel remains empty, check
Grafana's BigQuery data-source health and query time range. Missing exported
rows are not evidence of a zero-error rate.

