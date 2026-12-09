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
