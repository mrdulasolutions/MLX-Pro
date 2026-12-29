"""Offline protocol tests. Every endpoint is a temporary loopback or local Python fixture."""
import base64
import contextlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import time
import unittest
from unittest.mock import patch

runtime = Path(__file__).resolve().parents[1] / "Runtime"
sys.path.insert(0, str(runtime))
import mcp_client as mcp


TOOL = {"name": "lookup", "description": "Fixture", "inputSchema": {
    "type": "object", "properties": {"q": {"type": "string", "x-mcp-header": "Query"}}}}
NEXT = {"name": "more", "inputSchema": {"type": "object"}}


@contextlib.contextmanager
def fixture(modern=False, mode=None):
    events = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_DELETE(self):
            events.append(("delete", self.headers, None))
            self.send_response(204)
            self.end_headers()

        def do_POST(self):
            message = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            operation = message["method"]
            events.append((operation, self.headers, message))
            response = {"jsonrpc": "2.0", "id": message.get("id")}
            status = 200
            mime = "application/json"
            if mode in ("redirect", "unauthorized"):
                status = 307 if mode == "redirect" else 401
                response["error"] = {"code": -32000, "message": "Bearer secret-marker"}
            elif operation == "server/discover":
                if modern:
                    response["result"] = {"capabilities": {"tools": {}}, "supportedVersions": [mcp.MODERN]}
                else:
                    status = 400
                    response["error"] = {"code": -32600, "message": "session required"}
            elif operation == "initialize":
                response["result"] = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}}
            elif operation == "notifications/initialized":
                status = 202
            elif operation == "tools/list":
                if message["params"].get("cursor") == "page2" and mode != "cursor":
                    response["result"] = {"tools": [NEXT]}
                else:
                    response["result"] = {"tools": [TOOL], "nextCursor": "page2"}
                    if mode == "cursor":
                        response["result"]["tools"] = []
                    if mode == "oversize":
                        response["result"]["extra"] = "x" * (mcp.MAX_BYTES + 1)
                    if mode == "bad-header":
                        response["result"]["tools"] = [
                            dict(TOOL, inputSchema={"properties": {"bad": {
                                "type": "string", "x-mcp-header": "Foo\r\nBar"
                            }}})]
            elif operation == "tools/call":
                mime = "text/event-stream"
                text = message["params"]["arguments"]["q"]
                if mode == "echo":
                    text = self.headers["Authorization"]
                if mode == "mismatch":
                    response["id"] += 1
                response["result"] = {"content": [{"type": "text", "text": text}]}
            body = json.dumps(response).encode()
            if mime == "text/event-stream":
                # Ignore keepalives and a progress notification. Accept multiline data.
                first, rest = body.split(b",", 1)
                body = (b": ping\r\n\r\ndata: \n\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\n"
                        b"event: message\r\ndata: " + first + b",\r\ndata: " + rest + b"\r\n\r\n")
            if status == 202:
                body = b""
            self.send_response(status)
            self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(len(body)))
            if operation == "initialize":
                self.send_header("Mcp-Session-Id", "session-local-123")
            if status == 307:
                self.send_header("Location", "/redirected")
            self.end_headers()
            if mode == "slow":
                time.sleep(.7)
                return
            self.wfile.write(body)

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, args=(.02,), daemon=True)
        thread.start()
        try:
            yield {"transport": "http", "url": f"http://127.0.0.1:{server.server_port}/mcp/",
                   "token": "secret-marker"}, events
        finally:
            server.shutdown()
            thread.join(timeout=1)


STDIO = """
import json, os, sys
for line in sys.stdin:
    item = json.loads(line)
    method = item.get('method')
    if not method or 'id' not in item: continue
    assert not os.environ.get('MLX_PRO_EXTRA_SECRET')
    assert os.environ.get('FIXTURE_CREDENTIAL') == 'stdio-secret'
    assert sys.argv[-1] == 'two words; $HOME'
    reply = {'jsonrpc':'2.0','id':item['id']}
    if method == 'server/discover':
        reply['error'] = {'code':-32601,'message':'no discovery'}
    elif method == 'initialize':
        reply['result'] = {'protocolVersion':'2025-11-25', 'capabilities':{'tools':{}}}
    elif method == 'tools/list':
        reply['result'] = {'tools':[{'name':'test','inputSchema':{'type':'object'}}]}
    elif method == 'tools/call':
        reply['result'] = {'content':[{'type':'text','text':item['params']['arguments']['text']}]}
    print(json.dumps(reply), flush=True)
"""


def local(script=STDIO):
    return {"transport": "stdio", "command": sys.executable,
            "args": ["-IBu", "-c", script, "two words; $HOME"],
            "env": {"FIXTURE_CREDENTIAL": "stdio-secret"}}


class TransportTests(unittest.TestCase):
    def test_http_legacy_session_and_pagination(self):
        with fixture() as (server, events):
            self.assertEqual(mcp.list_tools(server), [TOOL, NEXT])
            self.assertEqual([e[0] for e in events],
                             ["server/discover", "initialize", "notifications/initialized",
                              "tools/list", "tools/list", "delete"])
            for _, headers, _ in events[2:]:
                self.assertEqual(headers["MCP-Protocol-Version"], "2025-06-18")
                self.assertEqual(headers["Mcp-Session-Id"], "session-local-123")
                self.assertEqual(headers["Authorization"], "Bearer secret-marker")
            self.assertEqual(mcp.call_tool(server, "lookup", {"q": "café"})["content"][0]["text"], "café")

    def test_modern_metadata_and_sse(self):
        with fixture(modern=True) as (server, events):
            value = "ü\nhello"
            self.assertEqual(mcp.call_tool(server, "lookup", {"q": value})["content"][0]["text"], value)
            self.assertEqual([e[0] for e in events], ["server/discover", "tools/list", "tools/list", "tools/call"])
            for method, headers, message in events:
                self.assertEqual(headers["Mcp-Method"], method)
                self.assertEqual(headers["Mcp-Protocol-Version"], mcp.MODERN)
                self.assertEqual(message["params"]["_meta"], mcp.META)
            self.assertEqual(events[-1][1]["Mcp-Name"], "lookup")
            encoded = base64.b64encode(value.encode()).decode()
            self.assertEqual(events[-1][1]["Mcp-Param-Query"], f"=?base64?{encoded}?=")

    def test_no_retry_or_credentials_in_errors(self):
        for mode in ("redirect", "unauthorized", "echo", "mismatch"):
            with self.subTest(mode=mode), fixture(mode=mode) as (server, events):
                with self.assertRaises(mcp.MCPError) as caught:
                    mcp.call_tool(server, "lookup", {"q": "private phrase"})
                self.assertNotIn("secret-marker", str(caught.exception))
                self.assertNotIn("private phrase", str(caught.exception))
                self.assertLessEqual(sum(e[0] == "tools/call" for e in events), 1)
                if mode in ("redirect", "unauthorized"):
                    self.assertEqual(len(events), 1)

    def test_caps_and_invalid_header(self):
        for mode in ("oversize", "cursor"):
            with self.subTest(mode=mode), fixture(mode=mode) as (server, _):
                with self.assertRaises(mcp.MCPError):
                    mcp.list_tools(server)
        with fixture(modern=True, mode="bad-header") as (server, _):
            self.assertEqual(mcp.list_tools(server), [NEXT])

    def test_urls(self):
        for url in ("file:///tmp/a", "http://some.remote", "https://user:password@host",
                    "https://host#x", "https://host\nheader", "https://host\\extra"):
            with self.subTest(url=url), self.assertRaises(mcp.MCPError):
                mcp.list_tools({"transport": "http", "url": url})
        with patch.object(mcp.socket, "getaddrinfo", return_value=[(None, None, None, None, ("10.0.0.10", 443))]):
            with self.assertRaises(mcp.MCPError):
                mcp.list_tools({"transport": "http", "url": "https://test.invalid"})
        with fixture() as (server, events):
            with self.assertRaises(mcp.MCPError):
                mcp.list_tools(server | {"token": "one\r\nInjected: two"})
            self.assertFalse(events)

    def test_stdio_cli_and_no_environment_leak(self):
        with patch.dict(os.environ, MLX_PRO_EXTRA_SECRET="unrelated"):
            self.assertEqual(mcp.list_tools(local())[0]["name"], "test")
        payload = {"operation": "call", "server": local(), "name": "test", "arguments": {"text": "π"}}
        p = subprocess.run([sys.executable, "-IB", str(runtime / "mcp_client.py")],
                           input=json.dumps(payload), capture_output=True, text=True, timeout=5)
        self.assertEqual(p.returncode, 0)
        self.assertEqual(json.loads(p.stdout)["result"]["content"][0]["text"], "π")
        self.assertFalse(p.stderr)
        with self.assertRaises(mcp.MCPError):
            mcp.list_tools(local() | {"command": "python"})

    def test_stdio_timeout_and_limits(self):
        with patch.object(mcp, "TIMEOUT", 0.25), self.assertRaises(mcp.MCPError):
            mcp.list_tools(local("import time; time.sleep(5)"))
        with self.assertRaises(mcp.MCPError):
            mcp.list_tools(local("print('x'*3000000, flush=True)"))

    def test_http_timeout(self):
        with fixture(mode="slow") as (server, events), patch.object(mcp, "TIMEOUT", .2):
            with self.assertRaises(mcp.MCPError):
                mcp.list_tools(server)
            self.assertEqual(len(events), 1)

    def test_modern_stdio_and_discovery_errors(self):
        code = STDIO.replace(
            "reply['error'] = {'code':-32601,'message':'no discovery'}",
            "reply['result'] = {'supportedVersions':['2026-07-28'], 'capabilities':{'tools':{}}}"
        ).replace("method = item.get('method')", """
    assert item['params']['_meta']['io.modelcontextprotocol/protocolVersion'] == '2026-07-28'
    method = item.get('method')
    assert method in ('server/discover', 'tools/list', 'tools/call')
""")
        self.assertEqual(mcp.list_tools(local(code))[0]["name"], "test")
        with self.assertRaises(mcp.MCPError):
            mcp.list_tools(local(STDIO.replace("-32601", "-32022")))
        legacy = STDIO.replace("reply['error'] =", "reply['id'] = None; reply['error'] =")
        self.assertEqual(mcp.list_tools(local(legacy))[0]["name"], "test")


if __name__ == "__main__":
    unittest.main()
