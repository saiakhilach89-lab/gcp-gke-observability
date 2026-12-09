-- Run only after the Logging sink has created stdout from real application logs.
CREATE OR REPLACE VIEW `__PROJECT_ID__.__DATASET__.request_logs` AS
SELECT
  timestamp,
  resource.labels.cluster_name AS cluster_name,
  resource.labels.namespace_name AS namespace_name,
  resource.labels.pod_name AS pod_name,
  jsonPayload.app AS app,
  jsonPayload.method AS method,
  jsonPayload.route AS route,
  SAFE_CAST(jsonPayload.status AS INT64) AS status,
  SAFE_CAST(jsonPayload.duration_ms AS FLOAT64) AS duration_ms
FROM `__PROJECT_ID__.__DATASET__.stdout`
WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
  AND jsonPayload.event = 'http_request';
