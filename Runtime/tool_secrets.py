"""Private coordinator-only inputs, separate from the on-disk permissions list."""
import json
import os
import sys

_connections = {}


def from_app():
    if os.environ.pop("MLX_PRO_TOOL_INPUT", None) != "1":
        return {}
    raw = sys.stdin.buffer.read(1024 * 1024 + 1)
    if len(raw) > 1024 * 1024:
        raise ValueError("Too many MCP connection settings.")
    return json.loads(raw)


def activate(connections):
    global _connections
    if not isinstance(connections, dict):
        raise ValueError("Invalid MCP connection settings.")
    _connections = connections


def available(server):
    if not isinstance(server.get("credentialID"), str):
        return False
    entry = _connections.get(server["credentialID"])
    return isinstance(entry, dict) and entry.get("id") == server["id"] and entry.get("transport") == server["transport"]


def resolve_server(server):
    if not available(server):
        raise ValueError("Restart the server to load this connection.")
    return {**server, **_connections[server["credentialID"]]}
