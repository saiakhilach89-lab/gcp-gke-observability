# Troubleshooting

## Real incident (GKE): Grafana CrashLoopBackOff from a malformed plugin spec

**Observed on 2026-12-09 during the live deployment, primary cluster.**

**Symptom:** `scripts\Install-Observability.ps1` failed on the primary
cluster with `Error: context deadline exceeded` after Helm's 15-minute
`--wait`. The secondary cluster, which has no Grafana, installed fine.

**Investigation:**

```powershell
kubectl -n monitoring get pods
#   grafana-6557444d44-z8wjp   2/3   CrashLoopBackOff   7 (4m55s ago)
kubectl -n monitoring logs deploy/grafana -c grafana --previous --tail=25
#   ... failed to install plugin 3.6.0@: 404: Plugin not found
```

The two dashboard sidecars were Ready; only the `grafana` container
restarted. The log showed Grafana trying to install a plugin whose *ID* was
`3.6.0`. The values had `plugins: ["grafana-bigquery-datasource 3.6.0"]`.
That space-separated `id version` form is the legacy syntax. The current
Grafana background installer (`GF_PLUGINS_PREINSTALL`) splits on spaces and
commas and expects `id@version`. So it tried to install a plugin named
`3.6.0`, received 404, and aborted startup.

**Resolution:**

1. Confirmed the version exists on grafana.com
   (`/api/plugins/grafana-bigquery-datasource/versions`: 3.6.0 is the latest).
2. Changed the value to `grafana-bigquery-datasource@3.6.0` in
   `scripts\Install-Observability.ps1`.
3. The timed-out first install left the Helm release in `pending-install`,
   so the rerun failed with `another operation ... is in progress`. Ran
   `helm -n monitoring uninstall observability` and reinstalled.
4. Verified that all Grafana containers were Ready and that the
   `Prometheus-primary`, `Prometheus-secondary` and `BigQuery` data sources
   returned OK from `/api/datasources/uid/<uid>/health`.

The "Pod restarts by namespace" panel in
[the Grafana screenshot](../evidence/grafana-dashboard-primary.png) shows the
`monitoring` restart count rising during the incident and dropping to 0 after
the fix.

**Prevention:** pin plugin versions with `id@version`. Run `helm upgrade`
with `--atomic` in CI so a failed `--wait` rolls back rather than leaving a
`pending-install` release.

## Other issues hit during the deployment

| Symptom | Cause | Fix |
|---|---|---|
| `terraform apply`: Compute API `SERVICE_DISABLED` for global addresses | API enablement had not propagated; resource lacked `depends_on` | Added `depends_on = [google_project_service.api]` |
| `Identity Pool does not exist (PROJECT.svc.id.goog)` | WI IAM bindings ran before any WI-enabled cluster existed | Bindings now depend on `google_container_cluster.lab` |
| `Cannot specify logging_config ... together with logging_service` | Legacy and new GKE logging fields both set | Removed `logging_service`/`monitoring_service` |
| kubectl: `gke-gcloud-auth-plugin ... not found` | Cloud SDK in Program Files; component install needs admin | `scripts\Get-GkeToken.ps1` exec-credential fallback in `Common.ps1` |
| Helm chart download timed out | GitHub release downloads unreachable from the operator network | `Install-Observability.ps1 -ChartPath <cached .tgz>` |
| `bq show` crashed (`OSError: [Errno 22]` in `time.localtime`) | bq 2.1.42 Windows bug formatting table expiration | Use `--format=json` |
| `bq query`: `Unknown command line flag ' Run only after ...'` | SQL beginning with a `--` comment passed as an argument | Pipe SQL via stdin |

## Observed locally: storefront route sent to checkout

With the apps running as separate Docker containers, sending
`GET /api/catalog` directly to checkout returned HTTP 404 with
`{"error":"not found"}`. Sending `GET /api/quote` to the same container
returned HTTP 200 with `total_usd: 12.5` and `persisted: false`. The checkout
container's JSON request logs independently showed `route: /api/catalog`
with `status: 404`, followed by `route: /api/quote` with `status: 200`.

To reproduce, start the image with `APP_NAME=checkout` and map port 8080 to
a local loopback port. Query the two paths against that port and compare the
results with `docker logs`. Use `/api/quote` for checkout; send
`/api/catalog` to storefront. On GKE, compare the active ingress rules with
`k8s/ingress.yaml` if requests reach the wrong service. This exercise validates
application routing locally, not the GKE ingress.

## Reference scenario: BigQuery has no `stdout` table and the dashboard query fails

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

3. Inspect Cloud Logging for an app request matching
   the sink filter. The matching record has `resource.type="k8s_container"`,
   namespace `apps`, log `stdout`, and `jsonPayload.event="http_request"`.
   Check sink writer access on the dataset if matching entries exist but
   export still fails.

4. Wait for delivery, list the dataset again, then create the normalized view:

   ```powershell
   bq --project_id=YOUR_PROJECT_ID ls YOUR_PROJECT_ID:YOUR_DATASET
   ./scripts/Initialize-BigQuery.ps1
   ```

5. Run `scripts\Test-Deployment.ps1`, which checks recent request counts.
   Confirm rows exist
   for both cluster names and both apps before interpreting the Grafana panel.

**Resolution:** Ensure traffic reaches the application, the sink filter
matches, the sink writer identity has `roles/bigquery.dataEditor` on the
dataset, and allow time for asynchronous delivery. Then create/refresh the
view after the raw table is present. If the panel remains empty, check
Grafana's BigQuery data-source health and query time range. Missing exported
rows are not evidence of a zero-error rate.

