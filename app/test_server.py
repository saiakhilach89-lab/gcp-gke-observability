import io
import json
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import urlopen

from server import create_server, parse_trace_context


class RecordingExporter:
    def __init__(self):
        self.spans = []

    def submit(self, span):
        self.spans.append(span)


class ApplicationTests(unittest.TestCase):
    def setUp(self):
        self.servers = []

    def tearDown(self):
        for server, thread in self.servers:
            server.shutdown()
            server.server_close()
            thread.join(timeout=3)

    def start(self, name="storefront", errors=False, **options):
        logs = io.StringIO()
        server = create_server("127.0.0.1", 0, name, errors, logs, **options)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.servers.append((server, thread))
        return f"http://127.0.0.1:{server.server_port}", logs

    def get(self, base, path):
        try:
            response = urlopen(base + path, timeout=3)
        except HTTPError as error:
            response = error
        with response:
            return response.status, response.read().decode()

    def test_distinct_stateless_apis(self):
        for name, api, field in (
            ("storefront", "/api/catalog", "items"),
            ("checkout", "/api/quote", "total_usd"),
        ):
            with self.subTest(app=name):
                base, _ = self.start(name)
                status, body = self.get(base, api)
                self.assertEqual(status, 200)
                self.assertIn(field, json.loads(body))
                wrong = "/api/quote" if name == "storefront" else "/api/catalog"
                self.assertEqual(self.get(base, wrong)[0], 404)

    def test_errors_are_opt_in_and_logged(self):
        base, _ = self.start()
        self.assertEqual(self.get(base, "/demo/error")[0], 404)
        base, logs = self.start(errors=True)
        self.assertEqual(self.get(base, "/demo/error")[0], 500)
        record = json.loads(logs.getvalue().splitlines()[-1])
        self.assertEqual(record["status"], 500)
        self.assertEqual(record["severity"], "ERROR")
        self.assertEqual(record["event"], "http_request")
        self.assertGreaterEqual(record["duration_ms"], 0)

    def test_metrics_histogram_and_bounded_routes(self):
        base, logs = self.start()
        self.get(base, "/arbitrary-user-value?token=do-not-log")
        _, body = self.get(base, "/metrics")
        self.assertIn('route="unmatched"', body)
        self.assertIn('le="+Inf"} 1', body)
        self.assertIn("http_server_request_duration_seconds_sum", body)
        self.assertNotIn("arbitrary-user-value", body)
        self.assertNotIn("do-not-log", logs.getvalue())

    def test_probes_are_healthy_and_not_exported_as_app_logs(self):
        base, logs = self.start()
        for path in ("/healthz", "/readyz"):
            status, body = self.get(base, path)
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(body)["status"], "ok")
        self.assertEqual(logs.getvalue(), "")

    def test_trace_context_parsing(self):
        trace = "0af7651916cd43dd8448eb211c80319c"
        self.assertEqual(
            parse_trace_context({"traceparent": f"00-{trace}-b7ad6b7169203331-01"}),
            (trace, "b7ad6b7169203331"))
        self.assertEqual(
            parse_trace_context({"X-Cloud-Trace-Context": f"{trace.upper()}/255;o=1"}),
            (trace, "00000000000000ff"))
        generated, parent = parse_trace_context({"traceparent": "00-" + "0" * 32 + "-x-01"})
        self.assertEqual((len(generated), parent), (32, None))

    def test_unhandled_error_is_reported_with_trace(self):
        base, logs = self.start(errors=True, project_id="demo-project")
        self.assertEqual(self.get(base, "/demo/error")[0], 500)
        report, request = (json.loads(line) for line in logs.getvalue().splitlines())
        self.assertIn("ReportedErrorEvent", report["@type"])
        self.assertIn("Traceback (most recent call last)", report["message"])
        self.assertIn("RuntimeError: intentional lab error", report["message"])
        self.assertEqual(report["serviceContext"]["service"], "storefront")
        self.assertEqual(request["event"], "http_request")
        self.assertEqual(report["logging.googleapis.com/trace"],
                         request["logging.googleapis.com/trace"])

    def test_order_propagates_trace_to_checkout(self):
        checkout_spans, storefront_spans = RecordingExporter(), RecordingExporter()
        checkout, checkout_logs = self.start(
            "checkout", project_id="p", exporter=checkout_spans)
        storefront, _ = self.start(
            project_id="p", exporter=storefront_spans, checkout_url=checkout)
        status, body = self.get(storefront, "/api/order")
        self.assertEqual(status, 200)
        order = json.loads(body)
        self.assertEqual(order["quote"]["total_usd"], 12.5)
        server_span, client_span = (
            next(s for s in storefront_spans.spans if s["spanKind"] == kind)
            for kind in ("SERVER", "CLIENT"))
        (checkout_span,) = checkout_spans.spans
        for span in (server_span, client_span, checkout_span):
            self.assertIn(f"/traces/{order['trace_id']}/spans/", span["name"])
        self.assertEqual(client_span["parentSpanId"], server_span["spanId"])
        self.assertEqual(checkout_span["parentSpanId"], client_span["spanId"])
        logged = json.loads(checkout_logs.getvalue().splitlines()[-1])
        self.assertEqual(logged["logging.googleapis.com/spanId"], checkout_span["spanId"])

    def test_order_failure_returns_500(self):
        base, logs = self.start(project_id="p", checkout_url="http://127.0.0.1:9")
        self.assertEqual(self.get(base, "/api/order")[0], 500)
        self.assertIn("error_report", logs.getvalue())

    def test_invalid_identity_is_rejected(self):
        with self.assertRaises(ValueError):
            create_server(app_name="unknown")


if __name__ == "__main__":
    unittest.main()
