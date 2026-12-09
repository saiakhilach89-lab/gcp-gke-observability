"""Dependency-free, stateless HTTP applications with JSON logs and metrics."""

import html
import json
import os
import threading
import time
from collections import defaultdict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit


BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5)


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


def create_server(host="0.0.0.0", port=8080, app_name="storefront",
                  demo_errors=False, log_stream=None):
    if app_name not in ("storefront", "checkout"):
        raise ValueError("APP_NAME must be storefront or checkout")
    metrics = Metrics()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def do_GET(self):
            started = time.perf_counter()
            path = urlsplit(self.path).path
            route = path if path in (
                "/", "/healthz", "/readyz", "/metrics", "/api/catalog",
                "/api/quote", "/demo/error",
            ) else "unmatched"
            status, content_type = 200, "application/json"
            if path in ("/healthz", "/readyz"):
                payload = {"status": "ok", "app": app_name}
            elif path == "/metrics":
                self.respond(200, metrics.render(app_name).encode(),
                             "text/plain; version=0.0.4; charset=utf-8")
                return
            elif path == "/":
                content_type = "text/html; charset=utf-8"
                api = "/api/catalog" if app_name == "storefront" else "/api/quote"
                payload = (
                    "<!doctype html><html><head><title>GKE lab</title></head>"
                    f"<body><h1>{html.escape(app_name)}</h1>"
                    "<p>Stateless GKE observability application</p>"
                    f'<a href="{api}">Application API</a></body></html>'
                )
            elif path == "/api/catalog" and app_name == "storefront":
                payload = {"items": [{"sku": "demo-1", "price_usd": 12.50}]}
            elif path == "/api/quote" and app_name == "checkout":
                payload = {"sku": "demo-1", "quantity": 1, "total_usd": 12.50,
                           "persisted": False}
            elif path == "/demo/error" and demo_errors:
                status, payload = 500, {"error": "intentional lab error"}
            else:
                status, payload = 404, {"error": "not found"}
            body = (json.dumps(payload) if isinstance(payload, dict)
                    else payload).encode()
            self.respond(status, body, content_type)
            duration = time.perf_counter() - started
            metrics.observe("GET", route, status, duration)
            record = {
                "severity": "ERROR" if status >= 500 else "INFO",
                "event": "http_request", "app": app_name, "method": "GET",
                "route": route, "status": status, "duration_ms": duration * 1000,
            }
            if path not in ("/healthz", "/readyz"):
                print(json.dumps(record), file=log_stream, flush=True)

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


if __name__ == "__main__":
    create_server(
        port=int(os.environ.get("PORT", "8080")),
        app_name=os.environ.get("APP_NAME", "storefront"),
        demo_errors=os.environ.get("ENABLE_DEMO_ERRORS", "false").lower() == "true",
    ).serve_forever()
