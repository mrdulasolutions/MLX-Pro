"""Small synchronous MCP tools client for MLX Pro. A call never retries side effects."""
import base64
import contextlib
import http.client
import ipaddress
import json
import os
import queue
import re
import select
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time
from urllib.parse import urlsplit

MODERN = "2026-07-28"
LEGACY = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
CLIENT = {"name": "mlx-pro", "version": "1"}
META = {"io.modelcontextprotocol/protocolVersion": MODERN,
        "io.modelcontextprotocol/clientInfo": CLIENT,
        "io.modelcontextprotocol/clientCapabilities": {}}
TIMEOUT = 45
MAX_BYTES = 2 * 1024 * 1024
MAX_TOOLS = 512


class MCPError(Exception):
    """Only fixed, non-secret diagnostics may cross the worker boundary."""


class _Legacy(Exception):
    """Only a read-only discovery probe can raise this."""


def _remaining(deadline):
    seconds = deadline - time.monotonic()
    if seconds <= 0:
        raise TimeoutError
    return seconds


def _encode(value):
    raw = json.dumps(value, allow_nan=False, separators=(",", ":")).encode()
    if len(raw) > MAX_BYTES:
        raise MCPError("MCP message exceeds 2 MiB.")
    return raw


def _decode(raw):
    if len(raw) > MAX_BYTES:
        raise MCPError("MCP response exceeds 2 MiB.")
    message = json.loads(raw.decode("utf-8"))
    if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
        raise MCPError("Invalid MCP response.")
    return message


def _result(reply, request):
    if "error" in reply:
        code = reply["error"].get("code")
        if code in (-32020, -32021, -32022):
            raise MCPError("The server requires a different MCP version or capability.")
        if request["method"] == "server/discover":
            raise _Legacy
        raise MCPError("MCP server rejected the request.")
    if reply.get("id") != request["id"] or type(reply.get("id")) is not int:
        raise MCPError("Mismatched MCP response ID.")
    if not isinstance(reply.get("result"), dict):
        raise MCPError("Missing MCP result.")
    return reply["result"]


def _header(value):
    if (value != value.strip() or not re.fullmatch(r"[ -~]*", value)
            or (value.startswith("=?base64?") and value.endswith("?="))):
        return "=?base64?" + base64.b64encode(value.encode()).decode() + "?="
    return value


def _param_headers(schema, args):
    """Validate modern Streamable HTTP parameter bindings, including nested objects."""
    names, headers = set(), {}

    def walk(node, path):
        if isinstance(node, list):
            for child in node:
                walk(child, None)
        if not isinstance(node, dict):
            return
        if "x-mcp-header" in node:
            name = node["x-mcp-header"]
            kind = {"string": str, "integer": int, "boolean": bool}.get(node.get("type"))
            if (not path or not kind or not isinstance(name, str)
                    or not re.fullmatch(r"[a-zA-Z0-9!#$%&'*+.^_|~\x60-]+", name)
                    or name.lower() in names):
                raise ValueError
            names.add(name.lower())
            value = args
            for key in path:
                if not isinstance(value, dict) or key not in value:
                    break
                value = value[key]
            else:
                if type(value) is not kind or (kind is int and abs(value) >= 2**53):
                    raise MCPError("Invalid MCP header parameter.")
                headers["Mcp-Param-" + name] = _header(value if kind is str else json.dumps(value))
        for key, child in node.items():
            if key == "properties" and isinstance(child, dict) and path is not None:
                for prop, nested in child.items():
                    walk(nested, path + (prop,))
            else:
                walk(child, None)

    walk(schema, ())
    return headers


def _endpoint(url, deadline):
    # Resolve once and connect to this address, retaining the original hostname
    # for TLS and Host. Never follow redirects or use environment proxy settings.
    if not isinstance(url, str) or re.search(r"[\x00-\x20\\#\x7f]", url):
        raise MCPError("Enter an HTTPS MCP endpoint.")
    parsed = urlsplit(url)
    host = parsed.hostname
    if (not host or parsed.scheme not in ("https", "http") or parsed.username is not None
            or "%" in host or parsed.port == 0):
        raise MCPError("Use an HTTPS endpoint without embedded credentials.")
    loopback = host in ("localhost", "127.0.0.1", "::1")
    if not loopback and parsed.scheme != "https":
        raise MCPError("Plain HTTP is allowed only on localhost.")
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    if loopback:
        return parsed, ["127.0.0.1" if host == "localhost" else host], port
    resolved = queue.Queue()

    def resolve():
        try:
            resolved.put(socket.getaddrinfo(host, port, type=socket.SOCK_STREAM))
        except OSError:
            resolved.put([])

    threading.Thread(target=resolve, daemon=True).start()
    records = resolved.get(timeout=min(10, _remaining(deadline)))
    addresses = list(dict.fromkeys(item[4][0] for item in records))
    if not addresses:
        raise MCPError("Could not resolve the MCP host.")
    for address in addresses:
        ip = ipaddress.ip_address(address)
        if not ip.is_global or ip.is_multicast or ip.is_reserved:
            raise MCPError("Use a public HTTPS endpoint or an explicit localhost address.")
    return parsed, addresses, port


def _read_http(response, request, deadline):
    if response.headers.get_content_type() == "application/json":
        return _result(_decode(response.read(MAX_BYTES + 1)), request)
    if response.headers.get_content_type() != "text/event-stream":
        raise MCPError("Expected MCP JSON or an event stream.")
    fields, remaining = [], MAX_BYTES
    while True:
        _remaining(deadline)
        line = response.readline(remaining + 1)
        remaining -= len(line)
        if remaining < 0:
            raise MCPError("MCP event stream exceeds 2 MiB.")
        if not line:
            raise MCPError("Incomplete MCP event stream.")
        line = line.rstrip(b"\r\n")
        if line.startswith(b"data:"):
            fields.append(line[5:].removeprefix(b" "))
        elif not line and fields:
            raw = b"\n".join(fields)
            fields.clear()
            if not raw.strip():
                continue
            reply = _decode(raw)
            if "method" not in reply:
                return _result(reply, request)


class _HTTP:
    def __init__(self, server, deadline):
        self.deadline = deadline
        self.url, self.addresses, self.port = _endpoint(server["url"], deadline)
        self.session = self.version = None
        self.headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
        token = server.get("token")
        if token:
            if not re.fullmatch(r"[!-~]{1,8192}", token):
                raise MCPError("Invalid MCP bearer credential.")
            self.headers["Authorization"] = "Bearer " + token

    def _connect(self):
        for ip in self.addresses:
            timeout = min(10, _remaining(self.deadline))
            try:
                return socket.create_connection((ip, self.port), timeout=timeout)
            except OSError:
                pass
        raise MCPError("Could not connect to the MCP server.")

    def send(self, request, extra=None):
        headers = self.headers.copy()
        method = request.get("method")
        if self.version:
            headers["MCP-Protocol-Version"] = self.version
        if self.version == MODERN and method:
            headers["Mcp-Method"] = method
            if method == "tools/call":
                headers["Mcp-Name"] = _header(request["params"]["name"])
                headers.update(extra or {})
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        conn = http.client.HTTPConnection(self.url.hostname, self.port)
        if self.url.scheme == "https":
            conn.default_port = 443
        with contextlib.closing(conn):
            raw = self._connect()
            with contextlib.closing(raw):
                if self.url.scheme == "https":
                    ctx = ssl.create_default_context()
                    raw.settimeout(min(10, _remaining(self.deadline)))
                    raw = ctx.wrap_socket(raw, server_hostname=self.url.hostname)
                conn.sock = raw
                raw.settimeout(_remaining(self.deadline))
                # A socket read timeout alone doesn't bound a server trickling bytes.
                def expire():
                    with contextlib.suppress(OSError):
                        raw.shutdown(socket.SHUT_RDWR)
                timer = threading.Timer(_remaining(self.deadline), expire)
                timer.daemon = True
                timer.start()
                try:
                    path = self.url.path or "/"
                    if self.url.query:
                        path += "?" + self.url.query
                    conn.request("POST" if method else "DELETE", path, _encode(request) if method else None, headers)
                    with conn.getresponse() as response:
                        if method is None or (response.status == 202 and "id" not in request):
                            return
                        if response.status in (401, 403):
                            raise MCPError("MCP authorization failed. Check the server credential.")
                        if method == "server/discover" and response.status in (400, 404):
                            body = response.read(MAX_BYTES + 1)
                            try:
                                error = json.loads(body).get("error", {}).get("code")
                            except (ValueError, AttributeError):
                                error = None
                            if error in (-32020, -32021, -32022):
                                raise MCPError("Unsupported MCP version or request metadata.")
                            raise _Legacy
                        if response.status != 200:
                            raise MCPError(f"MCP server returned HTTP {response.status}.")
                        if method == "initialize":
                            sid = response.getheader("Mcp-Session-Id")
                            if sid and not re.fullmatch(r"[!-~]{1,1024}", sid):
                                raise MCPError("Invalid MCP session ID.")
                            self.session = sid
                        if "id" in request:
                            return _read_http(response, request, self.deadline)
                finally:
                    timer.cancel()

    def close(self):
        if self.session:
            self.deadline = min(self.deadline, time.monotonic() + 1)
            with contextlib.suppress(Exception):
                self.send({})


class _Stdio:
    def __init__(self, server, deadline):
        self.deadline = deadline
        self.buffer = bytearray()
        command, args, extra = server["command"], server.get("args", []), server.get("env", {})
        if (not isinstance(command, str) or not os.path.isabs(command)
                or not isinstance(args, list) or not all(isinstance(x, str) for x in args)
                or not isinstance(extra, dict) or not all(
                    re.fullmatch("[A-Za-z_][A-Za-z0-9_]*", k) and isinstance(v, str)
                    for k, v in extra.items())):
            raise MCPError("Use an absolute executable path, an argument list and a string environment.")
        env = {"PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "LANG": "en_US.UTF-8"}
        env.update({key: os.environ[key] for key in ("HOME", "TMPDIR") if key in os.environ})
        self.process = subprocess.Popen(
            [command, *args], env=env | extra, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, start_new_session=True, bufsize=0)
        os.set_blocking(self.process.stdin.fileno(), False)
        os.set_blocking(self.process.stdout.fileno(), False)

    def _write(self, message):
        buf = memoryview(_encode(message) + b"\n")
        target = self.process.stdin
        while buf:
            if not select.select([], [target], [], _remaining(self.deadline))[1]:
                raise TimeoutError
            count = target.write(buf)
            if count:
                buf = buf[count:]

    def send(self, request, extra=None):
        self._write(request)
        if "id" not in request:
            return
        until = self.deadline
        if request["method"] == "server/discover":
            until = min(until, time.monotonic() + 4)
        remaining = MAX_BYTES
        source = self.process.stdout
        while True:
            while b"\n" not in self.buffer:
                if not select.select([source], [], [], _remaining(until))[0]:
                    if until < self.deadline:
                        raise _Legacy
                    raise TimeoutError
                chunk = source.read(65536)
                if not chunk:
                    raise MCPError("The local MCP process exited before replying.")
                remaining -= len(chunk)
                if remaining < 0:
                    raise MCPError("MCP output exceeds 2 MiB.")
                self.buffer.extend(chunk)
            line, _, self.buffer = self.buffer.partition(b"\n")
            if not line.strip():
                continue
            reply = _decode(line)
            if "method" in reply:
                if "id" in reply:
                    if reply["method"] == "ping":
                        answer = {"result": {}}
                    else:
                        answer = {"error": {"code": -32601, "message": "Unsupported request"}}
                    self._write({"jsonrpc": "2.0", "id": reply["id"], **answer})
                continue
            if request["method"] == "initialize" and reply.get("id") == 1:
                continue  # late discovery response
            return _result(reply, request)

    def close(self):
        self.process.stdin.close()
        self.process.stdout.close()
        try:
            self.process.wait(timeout=0.25)
        except subprocess.TimeoutExpired:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(self.process.pid, signal.SIGTERM)
            try:
                self.process.wait(timeout=0.25)
            except subprocess.TimeoutExpired:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(self.process.pid, signal.SIGKILL)
                self.process.wait(timeout=1)


class _Client:
    def __init__(self, transport):
        self.transport = transport
        self.transport.version = MODERN
        self.request_id = 0
        try:
            info = self.request("server/discover")
            if "supportedVersions" not in info:
                raise _Legacy
            if MODERN not in info["supportedVersions"]:
                raise MCPError("No mutually supported modern MCP version.")
        except _Legacy:
            self.transport.version = None
            info = self.request("initialize", {"protocolVersion": LEGACY[0],
                                                "clientInfo": CLIENT, "capabilities": {}})
            version = info.get("protocolVersion")
            if version not in LEGACY:
                raise MCPError("Unsupported MCP protocol version.")
            self.transport.version = version
            self.transport.send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        if "tools" not in info.get("capabilities", {}):
            raise MCPError("The server does not advertise MCP tools.")

    def request(self, method, params=None, headers=None):
        self.request_id += 1
        params = dict(params or {})
        if self.transport.version == MODERN:
            params["_meta"] = META
        return self.transport.send({"jsonrpc": "2.0", "id": self.request_id,
                                    "method": method, "params": params}, headers)

    @property
    def mirror_headers(self):
        return isinstance(self.transport, _HTTP) and self.transport.version == MODERN

    def list_tools(self):
        tools, names, cursors = [], set(), set()
        params = {}
        size = 0
        for _ in range(32):
            response = self.request("tools/list", params)
            items = response.get("tools")
            if not isinstance(items, list):
                raise MCPError("Invalid MCP tools list.")
            for tool in items:
                name = tool.get("name")
                schema = tool.get("inputSchema")
                if not isinstance(name, str) or not name or not isinstance(schema, dict):
                    raise MCPError("Invalid MCP tool definition.")
                if name in names:
                    raise MCPError("MCP server returned duplicate tool names.")
                names.add(name)
                if self.mirror_headers:
                    try:
                        _param_headers(schema, {})
                    except (ValueError, TypeError):
                        continue
                size += len(_encode(tool))
                if len(tools) >= MAX_TOOLS or size > MAX_BYTES:
                    raise MCPError("MCP tool catalog exceeds the size limit.")
                tools.append(tool)
            cursor = response.get("nextCursor")
            if cursor is None:
                return tools
            if not isinstance(cursor, str) or cursor in cursors:
                raise MCPError("Invalid MCP pagination cursor.")
            cursors.add(cursor)
            params["cursor"] = cursor
        raise MCPError("MCP catalog exceeds 32 pages.")

    def call_tool(self, name, arguments):
        if not isinstance(name, str) or not name or not isinstance(arguments, dict):
            raise MCPError("Expected a tool name and an arguments object.")
        headers = {}
        if self.mirror_headers:
            target = next((t for t in self.list_tools() if t["name"] == name), None)
            if target is None:
                raise MCPError("Tool no longer available. Refresh the MCP server.")
            headers = _param_headers(target["inputSchema"], arguments)
        result = self.request("tools/call", {"name": name, "arguments": arguments}, headers)
        if not isinstance(result.get("content"), list) and not isinstance(result.get("structuredContent"), dict):
            raise MCPError("Unsupported MCP tool result.")
        return result


def _run(server, action):
    try:
        cls = {"stdio": _Stdio, "http": _HTTP}[server["transport"]]
        with contextlib.closing(cls(server, time.monotonic() + TIMEOUT)) as transport:
            result = action(_Client(transport))
        encoded = _encode(result)
        secrets = [server.get("token"), getattr(transport, "session", None)]
        secrets += [value for key, value in (server.get("env") or {}).items()
                    if re.search("key|token|secret|pass|auth|credential", key, re.I)
                    or len(value) >= 20]
        if any(value and _encode(value)[1:-1] in encoded for value in secrets):
            raise MCPError("MCP response contained a credential and was blocked.")
        return result
    except MCPError:
        raise
    except (TimeoutError, queue.Empty, subprocess.TimeoutExpired):
        raise MCPError("MCP connection timed out.") from None
    except ssl.SSLError:
        raise MCPError("MCP TLS verification failed.") from None
    except Exception:
        raise MCPError("Couldn’t complete the MCP operation. Check the endpoint and configuration.") from None


def list_tools(server: dict) -> list[dict]:
    return _run(server, lambda client: client.list_tools())


def call_tool(server: dict, name: str, arguments: dict) -> dict:
    return _run(server, lambda client: client.call_tool(name, arguments))


def main():
    try:
        raw = sys.stdin.buffer.readline(MAX_BYTES + 1)
        if len(raw) > MAX_BYTES:
            raise MCPError("MCP request exceeds 2 MiB.")
        item = json.loads(raw)
        if item.get("operation", "list") == "list":
            output = {"tools": list_tools(item["server"])}
        elif item["operation"] == "call":
            output = {"result": call_tool(item["server"], item["name"], item["arguments"])}
        else:
            raise MCPError("Unknown MCP operation.")
        print(json.dumps(output, allow_nan=False))
        return 0
    except Exception as exc:
        print(json.dumps({"error": str(exc) if isinstance(exc, MCPError) else "Invalid MCP request."}))
        return 1


if __name__ == "__main__":
    sys.exit(main())
