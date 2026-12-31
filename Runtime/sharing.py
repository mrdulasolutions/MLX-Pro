"""Opt-in HTTPS for a single private subnet. No model, owner key or MCP secrets here."""
import asyncio
import hashlib
import ipaddress
import json
import os
import ssl
import subprocess
import tempfile
from http import HTTPStatus

import h11

import library
from tool_policy import Access, ToolError

PRIVATE = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")))
ROUTES = {b"GET": {b"/v1/models", b"/v1/tools", b"/v1/knowledge"},
          b"POST": {b"/v1/chat/completions", b"/v1/tools/call", b"/v1/knowledge/search"}}
MAX_BODY = 256 * 1024


def interface(address):
    local = ipaddress.IPv4Interface(address)
    if not any(local.network.subnet_of(net) for net in PRIVATE) or local.network.prefixlen == 32:
        raise ValueError("Choose a private Wi-Fi or Ethernet network.")
    return local


def identity(ip):
    # Reuse a server certificate for this IP. Never install a system trust root.
    folder = library.ROOT / "Network" / str(ip)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    cert, key = folder / "server.crt", folder / "server.key"
    if (folder.is_symlink() or folder.stat().st_uid != os.getuid() or folder.stat().st_mode & 0o077
            or any(p.is_symlink() or (p.exists() and (not p.is_file() or p.stat().st_uid != os.getuid()
                                                       or p.stat().st_mode & 0o077)) for p in (cert, key))):
        raise ValueError("Check the permissions on the Network folder.")
    if (not key.exists() or not cert.exists() or
            subprocess.run(["/usr/bin/openssl", "x509", "-checkend", "60", "-noout", "-in", cert],
                           capture_output=True, timeout=5).returncode):
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            subprocess.run([
                "/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "365",
                "-sha256", "-subj", "/CN=MLX Pro", "-addext", f"subjectAltName=IP:{ip}",
                "-addext", "basicConstraints=critical,CA:FALSE", "-addext", "extendedKeyUsage=serverAuth",
                "-keyout", tmp + "/server.key", "-out", tmp + "/server.crt",
            ], capture_output=True, check=True, timeout=15)
            os.replace(tmp + "/server.key", key)
            os.replace(tmp + "/server.crt", cert)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(cert, key)
    return context, cert.read_text()


async def request(reader):
    protocol = h11.Connection(h11.SERVER, max_incomplete_event_size=16384)

    async def next_event():
        while (event := protocol.next_event()) is h11.NEED_DATA:
            protocol.receive_data(await reader.read(8192))
        return event

    req = await next_event()
    if not isinstance(req, h11.Request) or req.target not in ROUTES.get(req.method, ()):
        raise ToolError(404, "Use a supported MLX Pro API path.")
    fields = dict(req.headers)
    if len(fields) != len(req.headers) or b"origin" in fields or b"transfer-encoding" in fields:
        raise ToolError(400, "Unsupported request headers.")
    length = int(fields.get(b"content-length", b"0"))
    if length > MAX_BODY or (req.method == b"POST") != (length > 0):
        raise ToolError(413, "Send up to 256 KiB with a content length.")
    auth = fields.get(b"authorization", b"")
    Access.authenticate(auth.decode("ascii"), "", network=True)
    body = bytearray()
    while isinstance(part := await next_event(), h11.Data):
        body.extend(part.data)
    if not isinstance(part, h11.EndOfMessage) or part.headers or len(body) != length:
        raise ValueError
    # One canonical request, never forward arbitrary headers, destinations or trailing bytes.
    # The coordinator checks the key and network grant again at dispatch and on each tool call.
    return (req.method + b" " + req.target + b" HTTP/1.0\r\nHost: 127.0.0.1\r\n"
            b"X-MLX-Pro-Network: 1\r\nConnection: close\r\nContent-Type: application/json\r\n"
            b"Authorization: " + auth + b"\r\nContent-Length: " + str(length).encode() + b"\r\n\r\n" + body)


def reject(writer, status, reason):
    body = json.dumps({"error": {"message": reason}}).encode()
    writer.write((f"HTTP/1.0 {status} {HTTPStatus(status).phrase}\r\nContent-Type: application/json\r\n"
                  f"Content-Length: {len(body)}\r\nCache-Control: no-store\r\n\r\n").encode() + body)


class Relay:
    def __init__(self, network, port):
        self.network = network
        self.port = port
        self.clients = 0
        self.turn = asyncio.Lock()

    async def __call__(self, reader, writer):
        peer = writer.get_extra_info("peername")
        if not peer or ipaddress.ip_address(peer[0]) not in self.network or self.clients >= 8:
            writer.close()
            return
        self.clients += 1
        upstream = None
        started = False
        try:
            async with asyncio.timeout(10):
                data = await request(reader)
            async with asyncio.timeout(600), self.turn:
                if reader.at_eof():
                    return
                response, upstream = await asyncio.open_connection("127.0.0.1", self.port)
                upstream.write(data)
                await upstream.drain()
                while chunk := await response.read(16384):
                    started = True
                    writer.write(chunk)
                    await writer.drain()
                if not started:
                    reject(writer, 503, "The server stopped.")
        except ToolError as error:
            reject(writer, error.status, "Use a key with network access." if error.status == 401 else str(error))
        except (h11.ProtocolError, ValueError):
            reject(writer, 400, "Invalid request.")
        except OSError:
            if not started:
                reject(writer, 503, "The server is busy or unavailable.")
        finally:
            self.clients -= 1
            if upstream:
                upstream.close()
            writer.close()


async def serve(local, port):
    context, pem = identity(local.ip)
    server = await asyncio.start_server(Relay(local.network, port), str(local.ip), port,
                                        ssl=context, ssl_handshake_timeout=5, backlog=16)
    async with server:
        library.event("shared", url=f"https://{local.ip}:{port}/v1", certificate=pem,
                      fingerprint=hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest())
        await server.serve_forever()


def run(address, port):
    if not 1024 <= port <= 65535:
        raise ValueError("Choose a port from 1024 to 65535.")
    try:
        asyncio.run(serve(interface(address), port))
    except (OSError, subprocess.SubprocessError):
        raise ValueError("Can’t share on this address. Check the network and port, then try again.") from None
