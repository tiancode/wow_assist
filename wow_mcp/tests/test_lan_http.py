from contextlib import redirect_stderr
import io
from pathlib import Path
import sys
import unittest

from starlette.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lan_http import http_app, parse_args


class LanHttpTests(unittest.TestCase):
    def test_tools_allow_anonymous_requests_and_validate_authority(self):
        host, port = "192.168.1.33", 8765
        headers = {"Accept": "application/json, text/event-stream",
                   "MCP-Protocol-Version": "2025-11-25"}
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
        with TestClient(http_app(host, port), base_url=f"http://{host}:{port}") as client:
            for field, status in (("Host", 421), ("Origin", 403)):
                bad = {**headers, field: "http://other.invalid" if field == "Origin" else "other.invalid"}
                self.assertEqual(client.post("/mcp", headers=bad, json=request).status_code, status)
            response = client.post("/mcp", headers=headers, json=request)
            self.assertEqual(response.status_code, 200)
            self.assertIn("wow_player_state", {tool["name"] for tool in response.json()["result"]["tools"]})

    def test_host_binding_allows_private_and_rejects_public_without_override(self):
        for private_ip in ("192.168.1.33", "10.0.0.5", "127.0.0.1"):
            args = parse_args(["--host", private_ip])
            self.assertEqual(str(args.host), private_ip)
            self.assertFalse(args.allow_public)

        for public_ip in ("8.8.8.8", "100.64.0.1"):
            stderr = io.StringIO()
            with redirect_stderr(stderr), self.assertRaises(SystemExit) as ctx:
                parse_args(["--host", public_ip])
            self.assertEqual(ctx.exception.code, 2)
            self.assertIn("--allow-public", stderr.getvalue())

            allowed = parse_args(["--host", public_ip, "--allow-public"])
            self.assertEqual(str(allowed.host), public_ip)
            self.assertTrue(allowed.allow_public)

        for argv in (["--host", "0.0.0.0"], ["--host", "0.0.0.0", "--allow-public"]):
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as ctx:
                parse_args(argv)
            self.assertEqual(ctx.exception.code, 2)
