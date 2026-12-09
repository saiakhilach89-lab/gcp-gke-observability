# Deployment evidence

**Status: deployed to GCP project `project-986b600f-aa8f-48af-96d` on
2026-12-09 (UTC).** Everything below was captured from the live environment;
nothing is simulated except the clearly labelled demo-error exercise.

## Live GKE deployment

| Evidence | File | Observed result |
|---|---|---|
| Two GKE clusters | [gke-clusters.json](gke-clusters.json) | `gke-observe-primary` (us-central1-a) and `gke-observe-secondary` (us-central1-b): `RUNNING`, 2 nodes each, private nodes, Workload Identity |
| Public endpoint (primary) | [screenshot](gke-primary-endpoint-catalog.png), [URLs](primary-endpoints.txt) | `http://136.82.122.179/api/catalog` and `/api/quote` returned HTTP 200 |
| Public endpoint (secondary) | [screenshot](gke-secondary-endpoint-catalog.png), [URLs](secondary-endpoints.txt) | `http://34.120.204.112/api/catalog` and `/api/quote` returned HTTP 200 |
| Replicas | [primary](primary-deployments.json), [secondary](secondary-deployments.json) | storefront and checkout each have 2/2 available replicas on both clusters |
| HPA | [primary](primary-hpa.json), [secondary](secondary-hpa.json) | min 2 / max 5, CPU target 60%, `ScalingActive=True` (about 1% CPU at capture) |
| In-cluster traffic | `scripts\Send-Traffic.ps1` output | "Verified 240 successful HTTP requests" on each cluster |
| `scripts\Test-Deployment.ps1` | console output | "Replica/HPA and BigQuery checks passed" |

## Grafana dashboard (live data)

The 6-panel dashboard ([export](../observability/dashboard.json)) was captured
through `kubectl port-forward`. Grafana data-source health checks returned OK
for `Prometheus-primary`, `Prometheus-secondary` (cross-cluster internal load
balancer) and `BigQuery` (Workload Identity).

| Metrics cluster | Screenshot |
|---|---|
| Primary | ![Grafana primary](grafana-dashboard-primary.png) |
| Secondary | ![Grafana secondary](grafana-dashboard-secondary.png) |

Panels: BigQuery 5xx error rate, pod restarts by namespace, latency
p50/p95/p99, CPU utilization, memory utilization and request throughput.
The 5xx spike at 13:34 UTC comes from the labelled demo-error exercise below.
The `monitoring` restart curve on the primary cluster is the real Grafana
CrashLoopBackOff described in [troubleshooting](../docs/troubleshooting.md).

## BigQuery log analysis (real results)

The sink table `stdout` was created by Cloud Logging. The `request_logs` view
was created by `scripts\Initialize-BigQuery.ps1`. The queries in
[`bigquery/queries.sql`](../bigquery/queries.sql) were run against the past hour:

| Query | Output | Highlights |
|---|---|---|
| Request counts by cluster/app | [bigquery-request-counts.json](bigquery-request-counts.json) | Rows for all four cluster/app pairs; the latest 1-hour rerun shows 3 to 6 requests each (an earlier capture showed 122 to 131) |
| 1. Error rate per minute | [bigquery-query1.json](bigquery-query1.json) | 28 rows; primary/storefront at 13:34 had 30 of 82 requests as 5xx (36.6%) |
| 2. Latency p50/p95/p99 | [bigquery-query2.json](bigquery-query2.json) | Server-side p50 about 0.3 ms, p99 1.2 to 2.2 ms for all four pairs |
| 3. Recent failures | [bigquery-query3.json](bigquery-query3.json) | 30 rows: `/demo/error` HTTP 500 from two storefront pods |
| 4. GKE cluster logs by source/severity | [bigquery-query4-cluster-logs.json](bigquery-query4-cluster-logs.json) | Control plane (`apiserver`, `scheduler`, `controller-manager`), node (`kubelet`, `container-runtime`) and audit logs from both clusters |
| 5. Cluster warnings per 10 minutes | [bigquery-query5-cluster-warnings.json](bigquery-query5-cluster-warnings.json) | Warning-or-worse counts by cluster and resource type |

**Labelled exercise:** to give the error-rate panel and query 3 real data,
`ENABLE_DEMO_ERRORS=true` was set on primary storefront. 30 requests were
sent to `/demo/error` (all HTTP 500), then the variable was removed. After the
revert, `/demo/error` returned 404.

## Operations add-ons (resolved previously skipped items)

All captured live from the deployed project:

| Item | Evidence | Observed result |
|---|---|---|
| HTTPS (Google-managed certificate) | [https-endpoints.txt](https-endpoints.txt) | `ManagedCertificate web` is Active on both clusters. `https://136-82-122-179.sslip.io` and `https://34-120-204-112.sslip.io` return 200 for `/api/catalog` and `/api/order`. |
| Cloud Trace | [cloud-trace-order.json](cloud-trace-order.json) | One trace for `/api/order`: LB span → storefront SERVER → storefront CLIENT → checkout SERVER |
| Cloud Profiler | [cloud-profiler-profiles.json](cloud-profiler-profiles.json) | CPU and WALL profiles for `checkout` and `storefront` |
| Error Reporting | [error-reporting-groups.json](error-reporting-groups.json) | Group "RuntimeError: intentional lab error", service `storefront`, count 6. This was a labelled exercise: `ENABLE_DEMO_ERRORS` was set temporarily, then reverted. The file also lists two older `k8s_pods` groups. |
| Managed Prometheus | [managed-prometheus-query.json](managed-prometheus-query.json) | PromQL `sum by (cluster, app) (rate(http_server_requests_total[5m]))` returns 4 series (2 apps × 2 clusters) |
| Uptime checks | [uptime-check-results.txt](uptime-check-results.txt) | 4 checks, `check_passed=true` from usa-virginia, usa-oregon and usa-iowa |
| Private Cloud DNS | [private-google-dns-records.json](private-google-dns-records.json) | `*.googleapis.com` CNAME to `private.googleapis.com` (199.36.153.8–11) |
| VPC flow logs | [vpc-flow-logs.json](vpc-flow-logs.json) | LB health-check flows and node traffic to 199.36.153.9:443 (private Google API VIP) |
| Firewall | [firewall-rules.txt](firewall-rules.txt) | Logged deny-all ingress rule at priority 65000. No deny hits were observed because nodes have no external IPs. |
| Binary Authorization (dry-run) | [binauthz-dryrun-before-attestation.json](binauthz-dryrun-before-attestation.json) | Before attestation, storefront pods were admitted but audit-logged: "No attestations found that were valid and signed by a key trusted by the attestor". After attestation, rollouts logged no violations. |
| Binary Authorization (enforced) | [binauthz-policy.yaml](binauthz-policy.yaml), [binauthz-attestations.json](binauthz-attestations.json), [binauthz-enforcement-test.txt](binauthz-enforcement-test.txt) | `docker.io/library/nginx:1.27` was denied with `VIOLATES_POLICY` on both clusters. The attested app and the allowlisted Grafana/Prometheus images rolled out normally. |
| Cloud Armor (blocked) | [cloud-armor-quota.txt](cloud-armor-quota.txt) | Apply failed: `SECURITY_POLICY_RULES` quota is 0 on this free-trial project |

## Verified locally (before cloud deployment)

| Application | Browser screenshot | Observed API response |
|---|---|---|
| Storefront | [local-storefront.png](local-storefront.png) | `GET /api/catalog`: HTTP 200 |
| Checkout | [local-checkout.png](local-checkout.png) | `GET /api/quote`: HTTP 200 |

## Requirement checklist

| Assignment requirement | Deliverable | Live evidence |
|---|---|---|
| Two GKE clusters, network and security | [Terraform](../terraform), [architecture](../docs/architecture.md) | gke-clusters.json; 51 Terraform resources in state (after the gap-closure apply) |
| Two applications, replicas and HPA | [k8s/apps.yaml](../k8s/apps.yaml) | deployments/HPA JSON for both clusters |
| Accessible application endpoint | [k8s/ingress.yaml](../k8s/ingress.yaml) | Two global IPs with managed HTTPS certificates; HTTP 200 screenshots and https-endpoints.txt |
| Centralized logging and BigQuery export | [Sinks](../terraform/observability.tf), [schema](../bigquery/schema.json), [queries](../bigquery/queries.sql) | Query outputs above (app logs and GKE cluster logs) |
| Grafana dashboard with at least 4 panels | [dashboard.json](../observability/dashboard.json) | Two live screenshots |
| Troubleshooting scenario | [troubleshooting.md](../docs/troubleshooting.md) | Real Grafana CrashLoopBackOff and its fix |
| Every other write-up item (done, partial or skipped) | [requirements-traceability.md](../docs/requirements-traceability.md) | n/a |

No secrets, tokens or passwords are stored here. The JSON files contain
project/resource identifiers and service-account emails only.

**Cost note:** the environment is still running at the user's request and
bills hourly against the project's credits. Remove it with
`terraform destroy -var-file .\terraform.tfvars` from `terraform\` (see
[setup](../docs/setup.md)).
