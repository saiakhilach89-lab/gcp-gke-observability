import io
import json
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import urlopen

from server import create_server


class ApplicationTests(unittest.TestCase):
    def setUp(self):
        self.servers = []

    def tearDown(self):
        for server, thread in self.servers:
            server.shutdown()
            server.server_close()
            thread.join(timeout=3)

    def start(self, name="storefront", errors=False):
        logs = io.StringIO()
        server = create_server("127.0.0.1", 0, name, errors, logs)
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

    def test_invalid_identity_is_rejected(self):
        with self.assertRaises(ValueError):
            create_server(app_name="unknown")


if __name__ == "__main__":
    unittest.main()
