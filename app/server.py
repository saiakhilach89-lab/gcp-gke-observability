"""Stateless HTTP applications with JSON logs, metrics, Cloud Trace spans,
Error Reporting events and optional Cloud Profiler.

Tracing and error reporting use only the standard library: spans are sent to
the Cloud Trace v2 REST API with a Workload Identity token from the metadata
server, and errors are structured log entries Error Reporting picks up.
"""

import html
import json
import os
import queue
import secrets
import sys
import threading
import time
import traceback
from collections import defaultdict
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
from urllib.request import Request, urlopen


BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5)
ROUTES = ("/", "/healthz", "/readyz", "/metrics", "/api/catalog",
          "/api/quote", "/api/order", "/demo/error")
ERROR_EVENT_TYPE = ("type.googleapis.com/google.devtools.clouderrorreporting."
                    "v1beta1.ReportedErrorEvent")
METADATA = "http://metadata.google.internal/computeMetadata/v1"
TRACE_API = "https://cloudtrace.googleapis.com/v2/projects/{}/traces:batchWrite"


class Metrics:
    def __init__(self):
        self.lock = threading.Lock()
        self.counts = defaultdict(int)
        self.sums = defaultdict(float)
        self.buckets = defaultdict(lambda: [0] * len(BUCKETS))

    def observe(self, method, route, status, duration):
        key = (method, route, str(status))
        with self.lock:
            self.counts[key] += 1
            self.sums[key] += duration
            for index, boundary in enumerate(BUCKETS):
                if duration <= boundary:
                    self.buckets[key][index] += 1

    def render(self, app_name):
        lines = [
            "# TYPE http_server_requests_total counter",
            "# TYPE http_server_request_duration_seconds histogram",
        ]
        with self.lock:
            for key, count in sorted(self.counts.items()):
                method, route, status = key
                labels = (
                    f'app="{app_name}",method="{method}",route="{route}",'
                    f'status="{status}"'
                )
                lines.append(f"http_server_requests_total{{{labels}}} {count}")
                prefix = "http_server_request_duration_seconds"
                for boundary, value in zip(BUCKETS, self.buckets[key]):
                    lines.append(
                        f'{prefix}_bucket{{{labels},le="{boundary}"}} {value}'
                    )
                lines.extend([
                    f'{prefix}_bucket{{{labels},le="+Inf"}} {count}',
                    f"{prefix}_sum{{{labels}}} {self.sums[key]}",
                    f"{prefix}_count{{{labels}}} {count}",
                ])
        return "\n".join(lines) + "\n"


def _is_hex(value, length):
    if len(value) != length:
        return False
    try:
        int(value, 16)
    except ValueError:
        return False
    return value.strip("0") != ""


def parse_trace_context(headers):
    """Return (trace_id, parent_span_id or None) from W3C or Google headers.

    A fresh trace id is generated when the request carries no valid context.
    The Google Cloud load balancer adds X-Cloud-Trace-Context, whose span id
    is decimal; Cloud Trace v2 needs 16 hex characters.
    """
    traceparent = (headers.get("traceparent") or "").strip().lower()
    parts = traceparent.split("-")
    if len(parts) == 4 and _is_hex(parts[1], 32) and _is_hex(parts[2], 16):
        return parts[1], parts[2]
    cloud = (headers.get("X-Cloud-Trace-Context") or "").strip()
    trace_id, _, rest = cloud.partition("/")
    trace_id = trace_id.lower()
    if _is_hex(trace_id, 32):
        span = rest.partition(";")[0]
        parent = None
        if span.isdigit() and 0 < int(span) < 2 ** 64:
            parent = f"{int(span):016x}"
        return trace_id, parent
    return secrets.token_hex(16), None


def rfc3339(timestamp):
    return (datetime.fromtimestamp(timestamp, timezone.utc)
            .isoformat(timespec="microseconds").replace("+00:00", "Z"))


def build_span(project_id, trace_id, span_id, parent_span_id, name, kind,
               start, end, attributes):
    span = {
        "name": f"projects/{project_id}/traces/{trace_id}/spans/{span_id}",
        "spanId": span_id,
        "displayName": {"value": name[:128]},
        "startTime": rfc3339(start),
        "endTime": rfc3339(end),
        "spanKind": kind,
        "attributes": {"attributeMap": {
            key: ({"intValue": str(value)} if isinstance(value, int)
                  else {"stringValue": {"value": str(value)[:256]}})
            for key, value in attributes.items()
        }},
    }
    if parent_span_id:
        span["parentSpanId"] = parent_span_id
    return span


def metadata_get(path, timeout=5):
    request = Request(f"{METADATA}/{path}", headers={"Metadata-Flavor": "Google"})
    with urlopen(request, timeout=timeout) as response:
        return response.read().decode()


class TraceExporter:
    """Batches spans on a daemon thread; export failures never affect requests."""

    def __init__(self, project_id, log_stream=None, flush_seconds=5.0):
        self.project_id = project_id
        self.log_stream = log_stream
        self.flush_seconds = flush_seconds
        self.spans = queue.Queue(maxsize=5000)
        self.token, self.token_expiry = None, 0.0
        threading.Thread(target=self._run, daemon=True).start()

    def submit(self, span):
        try:
            self.spans.put_nowait(span)
        except queue.Full:
            pass

    def _access_token(self):
        if time.time() < self.token_expiry - 60:
            return self.token
        data = json.loads(metadata_get("instance/service-accounts/default/token"))
        self.token = data["access_token"]
        self.token_expiry = time.time() + int(data.get("expires_in", 300))
        return self.token

    def _run(self):
        while True:
            batch = [self.spans.get()]
            deadline = time.monotonic() + self.flush_seconds
            while len(batch) < 500:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                try:
                    batch.append(self.spans.get(timeout=remaining))
                except queue.Empty:
                    break
            try:
                request = Request(
                    TRACE_API.format(self.project_id), method="POST",
                    data=json.dumps({"spans": batch}).encode(),
                    headers={"Authorization": f"Bearer {self._access_token()}",
                             "Content-Type": "application/json"})
                with urlopen(request, timeout=10):
                    pass
            except Exception as error:  # noqa: BLE001 - telemetry is best effort
                print(json.dumps({
                    "severity": "WARNING", "event": "trace_export_failed",
                    "spans": len(batch), "error": str(error)[:200],
                }), file=self.log_stream, flush=True)


def start_profiler(app_name, version, log_stream=None):
    """Start Cloud Profiler when the optional agent is installed."""
    try:
        import googlecloudprofiler
        googlecloudprofiler.start(service=app_name, service_version=version,
                                  verbose=0)
        return True
    except Exception as error:  # noqa: BLE001 - profiling is optional
        print(json.dumps({"severity": "WARNING", "event": "profiler_disabled",
                          "error": str(error)[:200]}),
              file=log_stream, flush=True)
        return False


def create_server(host="0.0.0.0", port=8080, app_name="storefront",
                  demo_errors=False, log_stream=None, project_id=None,
                  exporter=None, checkout_url="http://checkout.apps.svc.cluster.local",
                  version="dev"):
    if app_name not in ("storefront", "checkout"):
        raise ValueError("APP_NAME must be storefront or checkout")
    metrics = Metrics()

    def emit(record):
        print(json.dumps(record), file=log_stream, flush=True)

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def trace_fields(self):
            if not project_id:
                return {}
            return {
                "logging.googleapis.com/trace":
                    f"projects/{project_id}/traces/{self.trace_id}",
                "logging.googleapis.com/spanId": self.span_id,
                "logging.googleapis.com/trace_sampled": True,
            }

        def call_checkout(self):
            client_span = secrets.token_hex(8)
            started = time.time()
            status = 0
            try:
                request = Request(f"{checkout_url}/api/quote", headers={
                    "traceparent": f"00-{self.trace_id}-{client_span}-01"})
                with urlopen(request, timeout=3) as response:
                    status = response.status
                    return json.loads(response.read().decode())
            finally:
                if exporter:
                    exporter.submit(build_span(
                        project_id, self.trace_id, client_span, self.span_id,
                        f"{app_name} -> checkout GET /api/quote", "CLIENT",
                        started, time.time(),
                        {"/http/status_code": status, "/http/method": "GET",
                         "/http/url": f"{checkout_url}/api/quote"}))

        def route(self, path):
            if path in ("/healthz", "/readyz"):
                return 200, "application/json", {"status": "ok", "app": app_name}
            if path == "/":
                api = "/api/catalog" if app_name == "storefront" else "/api/quote"
                return 200, "text/html; charset=utf-8", (
                    "<!doctype html><html><head><title>GKE lab</title></head>"
                    f"<body><h1>{html.escape(app_name)}</h1>"
                    "<p>Stateless GKE observability application</p>"
                    f'<a href="{api}">Application API</a></body></html>')
            if path == "/api/catalog" and app_name == "storefront":
                return 200, "application/json", {
                    "items": [{"sku": "demo-1", "price_usd": 12.50}]}
            if path == "/api/order" and app_name == "storefront":
                return 200, "application/json", {
                    "sku": "demo-1", "quote": self.call_checkout(),
                    "trace_id": self.trace_id}
            if path == "/api/quote" and app_name == "checkout":
                return 200, "application/json", {
                    "sku": "demo-1", "quantity": 1, "total_usd": 12.50,
                    "persisted": False}
            if path == "/demo/error" and demo_errors:
                raise RuntimeError("intentional lab error")
            return 404, "application/json", {"error": "not found"}

        def do_GET(self):
            wall_start, started = time.time(), time.perf_counter()
            path = urlsplit(self.path).path
            route = path if path in ROUTES else "unmatched"
            if path == "/metrics":
                self.respond(200, metrics.render(app_name).encode(),
                             "text/plain; version=0.0.4; charset=utf-8")
                return
            self.trace_id, parent = parse_trace_context(self.headers)
            self.span_id = secrets.token_hex(8)
            try:
                status, content_type, payload = self.route(path)
            except Exception:  # noqa: BLE001 - convert any failure into a 500
                status, content_type = 500, "application/json"
                payload = {"error": "internal error", "trace_id": self.trace_id}
                emit({
                    "@type": ERROR_EVENT_TYPE, "severity": "ERROR",
                    "event": "error_report", "message": traceback.format_exc(),
                    "serviceContext": {"service": app_name, "version": version},
                    "context": {"httpRequest": {
                        "method": "GET", "url": route,
                        "responseStatusCode": status}},
                    **self.trace_fields(),
                })
            body = (json.dumps(payload) if isinstance(payload, dict)
                    else payload).encode()
            self.respond(status, body, content_type)
            duration = time.perf_counter() - started
            metrics.observe("GET", route, status, duration)
            if path in ("/healthz", "/readyz"):
                return
            if exporter:
                exporter.submit(build_span(
                    project_id, self.trace_id, self.span_id, parent,
                    f"{app_name} GET {route}", "SERVER", wall_start, time.time(),
                    {"/http/status_code": status, "/http/method": "GET",
                     "/http/route": route, "/component": app_name}))
            emit({
                "severity": "ERROR" if status >= 500 else "INFO",
                "event": "http_request", "app": app_name, "method": "GET",
                "route": route, "status": status, "duration_ms": duration * 1000,
                **self.trace_fields(),
            })

        def respond(self, status, body, content_type):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

    server = ThreadingHTTPServer((host, port), Handler)
    server.daemon_threads = True
    return server


def flag(name):
    return os.environ.get(name, "false").lower() == "true"


if __name__ == "__main__":
    app = os.environ.get("APP_NAME", "storefront")
    version = os.environ.get("APP_VERSION", "dev")
    project = os.environ.get("GOOGLE_CLOUD_PROJECT") or None
    if (flag("ENABLE_TRACING") or flag("ENABLE_PROFILER")) and not project:
        project = metadata_get("project/project-id")
    if flag("ENABLE_PROFILER"):
        start_profiler(app, version, sys.stdout)
    create_server(
        port=int(os.environ.get("PORT", "8080")),
        app_name=app,
        demo_errors=flag("ENABLE_DEMO_ERRORS"),
        project_id=project,
        exporter=TraceExporter(project) if flag("ENABLE_TRACING") else None,
        checkout_url=os.environ.get(
            "CHECKOUT_URL", "http://checkout.apps.svc.cluster.local"),
        version=version,
    ).serve_forever()
