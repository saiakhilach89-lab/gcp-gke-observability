# Log export contract

`schema.json` describes the normalized **view**, not the raw Logging table.
Cloud Logging creates the `stdout` table and infers its nested schema from
real JSON request logs. Do not precreate `stdout` using the flattened view
schema. Terraform enables partitioned sink tables; there is no date suffix.

| Raw field | View field |
|---|---|
| `timestamp` | `timestamp` (UTC TIMESTAMP) |
| `resource.labels.cluster_name` | `cluster_name` |
| `resource.labels.namespace_name` | `namespace_name` |
| `resource.labels.pod_name` | `pod_name` |
| `jsonPayload.app`, `.method`, `.route` | `app`, `method`, `route` |
| `jsonPayload.status` | `status` (INT64) |
| `jsonPayload.duration_ms` | `duration_ms` (FLOAT64) |

Structured log fields retain the same names/types in every application.
Cloud Logging promotes `severity` into the LogEntry severity. The sink only
exports `event="http_request"` records in the `apps` namespace from this lab's
two clusters. Probe logs and Prometheus scrapes are excluded.

The dataset expires tables/partitions after seven days; the view also bounds
raw access to the last seven days. It does not backfill logs written before
the sink existed. Export and newly-created table visibility are asynchronous.
If the dataset has no `stdout` table yet, generate real application requests,
wait and retry `scripts\Initialize-BigQuery.ps1`.

The Grafana BigQuery data source uses Workload Identity via GCE metadata
credentials, dataset-scoped `dataViewer` and project `jobUser`; it never
needs a JSON key. Its `MaxBytesBilled` is 1 GiB per query. This is a query
cap, not a billing budget. Use a short dashboard range and billing alerts.
The cluster selector controls Prometheus panels; the BigQuery panel
intentionally shows **both clusters**.

Grafana SQL is embedded in `observability\dashboard.json`; its
`$__timeFilter(timestamp)` macro supplies the selected time range.
Standalone SQL is in `queries.sql`; substitute tokens before running it
with `bq query --use_legacy_sql=false --maximum_bytes_billed=1073741824`.
An empty result must not be interpreted as a healthy/zero-error system until
the request count and export pipeline have been verified.

## Queries used in the Grafana dashboard

| Panel | Data source | Query |
|---|---|---|
| Application 5xx error rate (both clusters) | BigQuery | `SELECT TIMESTAMP_SECONDS(DIV(UNIX_SECONDS(timestamp), 60) * 60) AS time, CONCAT(cluster_name, '/', app) AS metric, 100.0 * SAFE_DIVIDE(COUNTIF(status >= 500), COUNT(*)) AS error_rate FROM request_logs WHERE $__timeFilter(timestamp) GROUP BY time, metric ORDER BY time` |
| Pod restarts by namespace | Prometheus | `sum by (namespace) (increase(kube_pod_container_status_restarts_total[15m]))` |
| Request latency p50/p95/p99 | Prometheus | `histogram_quantile(0.50 / 0.95 / 0.99, sum by (le, app) (rate(http_server_request_duration_seconds_bucket{namespace="apps"}[5m])))` |
| CPU utilization (% of request) | Prometheus | `rate(container_cpu_usage_seconds_total{namespace="apps"}[5m])` divided by `kube_pod_container_resource_requests{resource="cpu"}` |
| Memory utilization (% of limit) | Prometheus | `container_memory_working_set_bytes{namespace="apps"}` divided by `kube_pod_container_resource_limits{resource="memory"}` |
| Request throughput | Prometheus | `sum by (app) (rate(http_server_requests_total{namespace="apps"}[5m]))` |

The exact, fully filtered expressions are in `observability\dashboard.json`.

## GKE cluster log export

A second sink (`gke-observe-cluster-logs`) exports GKE **cluster** logs into a
separate dataset (`gke_observe_cluster_logs`): control-plane components
(`k8s_control_plane_component`: kube-apiserver, scheduler,
controller-manager), node logs (`k8s_node`: kubelet, container runtime) and
cluster-level logs (`k8s_cluster`: audit and events). Cloud Logging creates
one table per log ID. Queries 4 and 5 in `queries.sql` read them through a
wildcard table and only use fields common to every LogEntry table.
