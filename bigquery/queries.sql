-- Replace __PROJECT_ID__ and __DATASET__. All queries bound the partition scan.
-- 1. Error count and error percentage per minute, cluster and application.
SELECT
  TIMESTAMP_SECONDS(DIV(UNIX_SECONDS(timestamp), 60) * 60) AS minute,
  cluster_name,
  app,
  COUNT(*) AS requests,
  COUNTIF(status >= 500) AS server_errors,
  100 * SAFE_DIVIDE(COUNTIF(status >= 500), COUNT(*)) AS error_percent
FROM `__PROJECT_ID__.__DATASET__.request_logs`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 HOUR)
GROUP BY minute, cluster_name, app
ORDER BY minute;

-- 2. Log-derived latency quantiles. Different estimator from Prometheus histograms.
SELECT
  cluster_name,
  app,
  APPROX_QUANTILES(duration_ms, 100)[OFFSET(50)] AS p50_ms,
  APPROX_QUANTILES(duration_ms, 100)[OFFSET(95)] AS p95_ms,
  APPROX_QUANTILES(duration_ms, 100)[OFFSET(99)] AS p99_ms
FROM `__PROJECT_ID__.__DATASET__.request_logs`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 HOUR)
GROUP BY cluster_name, app;

-- 3. Triage recent failures without logging request bodies or query parameters.
SELECT timestamp, cluster_name, namespace_name, pod_name, app, route, status
FROM `__PROJECT_ID__.__DATASET__.request_logs`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 HOUR)
  AND status >= 500
ORDER BY timestamp DESC
LIMIT 100;

-- 4. GKE cluster logs (control plane, node, cluster audit/events) by source and severity.
-- Uses the separate cluster-log dataset (default gke_observe_cluster_logs). Common fields only.
SELECT
  resource.type AS resource_type,
  resource.labels.cluster_name AS cluster_name,
  REPLACE(REGEXP_EXTRACT(logName, r'/logs/(.+)$'), '%2F', '/') AS log_id,
  severity,
  COUNT(*) AS entries
FROM `__PROJECT_ID__.__CLUSTER_DATASET__.*`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 HOUR)
GROUP BY resource_type, cluster_name, log_id, severity
ORDER BY entries DESC
LIMIT 50;

-- 5. Warning-or-worse cluster events per 10 minutes (node pressure, kubelet, API server errors).
SELECT
  TIMESTAMP_SECONDS(DIV(UNIX_SECONDS(timestamp), 600) * 600) AS window_start,
  resource.labels.cluster_name AS cluster_name,
  resource.type AS resource_type,
  COUNT(*) AS warnings_or_worse
FROM `__PROJECT_ID__.__CLUSTER_DATASET__.*`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 6 HOUR)
  AND severity IN ('WARNING', 'ERROR', 'CRITICAL', 'ALERT', 'EMERGENCY')
GROUP BY window_start, cluster_name, resource_type
ORDER BY window_start DESC;
