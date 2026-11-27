import os
from pathlib import Path
import sys
import tempfile
import unittest

from starlette.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from lan_http import http_app, load_token


class LanHttpTests(unittest.TestCase):
    def test_first_start_creates_private_reusable_token(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "wow-mcp" / "http-token"
            token = load_token(path)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(token, load_token(path))
            path.write_bytes(b"\n")
            with self.assertRaises(ValueError):
                load_token(path)

    def test_tools_require_token_and_expected_authority(self):
        host, port = "192.168.1.33", 8765
        token = os.urandom(32).hex()
        headers = {"Authorization": f"Bearer {token}", "Accept": "application/json, text/event-stream",
                   "MCP-Protocol-Version": "2025-11-25"}
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
        with TestClient(http_app(host, port, token.encode()), base_url=f"http://{host}:{port}") as client:
            self.assertEqual(client.post("/mcp", json=request).status_code, 401)
            bad = {**headers, "Authorization": "Bearer wrong"}
            self.assertEqual(client.post("/mcp", headers=bad, json=request).status_code, 401)
            for field, status in (("Host", 421), ("Origin", 403)):
                bad = {**headers, field: "http://other.invalid" if field == "Origin" else "other.invalid"}
                self.assertEqual(client.post("/mcp", headers=bad, json=request).status_code, status)
            response = client.post("/mcp", headers=headers, json=request)
            self.assertEqual(response.status_code, 200)
            self.assertIn("wow_player_state", {tool["name"] for tool in response.json()["result"]["tools"]})
