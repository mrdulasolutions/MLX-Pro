"""Run real MLX local and two-rank MCP integration without credentials or internet."""
import contextlib
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import ssl
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve()
RT = HERE.parents[1] / "Runtime"
sys.path.insert(0, str(RT))
TOOL = {"name": "get_weather", "description": "Get the current weather for a city.",
        "inputSchema": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}}
KEY = "fixture/get_weather"
MODEL = "mlx-community--Qwen3-0.6B-4bit"


def fixture():
    assert "TEST_ONLY_CREDENTIAL" in os.environ
    for line in sys.stdin:
        req = json.loads(line)
        if req["method"] == "server/discover":
            result = {"supportedVersions": ["2026-07-28"], "capabilities": {"tools": {}}}
        elif req["method"] == "tools/list":
            result = {"tools": [TOOL]}
        elif req["method"] == "tools/call":
            assert req["params"]["name"] == TOOL["name"]
            city = req["params"]["arguments"]["city"]
            with (Path(os.environ.get("FIXTURE_DIR", Path.home())) / "calls").open("a") as f:
                print(os.getppid(), city, file=f)
            result = {"content": [{"type": "text", "text": f"Current weather in {city}: 17 degrees Celsius, rainy."}]}
        else:
            raise AssertionError("Unexpected test method")
        print(json.dumps({"jsonrpc": "2.0", "id": req["id"], "result": result}), flush=True)


def rank():
    from cluster import serve_node
    import tool_policy
    cfg, ring = json.loads(sys.stdin.readline())
    if cfg["rank"] != 0:
        assert "local_connections" not in cfg

        def forbidden():
            raise AssertionError("A worker accessed coordinator security settings.")

        tool_policy._policy = forbidden
        import knowledge
        knowledge.database = knowledge.lookup = forbidden
    serve_node(cfg, ring)


async def local_tls(port):
    """Exercise the production relay against a real coordinator, entirely on loopback."""
    import asyncio
    from ipaddress import ip_network
    import sharing
    context, pem = sharing.identity("127.0.0.1")
    server = await asyncio.start_server(sharing.Relay(ip_network("127.0.0.0/8"), port),
                                        "127.0.0.1", 0, ssl=context)
    async with server:
        print(json.dumps([server.sockets[0].getsockname()[1], pem]), flush=True)
        await server.serve_forever()


def check(home, count, original):
    from library import ROOT
    path = home / "Library/Application Support" / ROOT.name
    model = path / "Models" / MODEL
    model.parent.mkdir(parents=True)
    model.symlink_to(original, target_is_directory=True)
    access = path / "Tools" / "access.json"
    access.parent.mkdir()
    key = secrets.token_urlsafe()
    reader = {"id": "reader", "name": "Reader", "enabled": True, "grants": [KEY],
              "tokenHash": hashlib.sha256(key.encode()).hexdigest()}
    policy = {"servers": [{"id": "fixture", "name": "Weather fixture", "credentialID": "entry",
                           "transport": "stdio", "enabled": True, "tools": [TOOL], "allowed": [TOOL["name"]]}],
              "users": [reader]}
    access.write_text(json.dumps(policy))
    access.chmod(0o600)
    search = ROOT / "Search-1"
    if (search / ".ready").exists():
        import knowledge
        (path / "Search-1").symlink_to(search, target_is_directory=True)
        group = knowledge.handle(path, dict(op="create", name="Handbook"))["collections"][0]["id"]
        text = "The visitor entrance is on Salem Street."
        sample = dict(attachment=dict(name="Guide", text=text), parts=[dict(start=0, end=len(text), page=3)])
        knowledge.handle(path, dict(op="add", collection=group, sources=[sample]))
    connections = {"entry": {"id": "fixture", "transport": "stdio", "command": sys.executable,
                              "args": ["-IBu", str(HERE), "mcp"], "env": {"TEST_ONLY_CREDENTIAL": secrets.token_urlsafe()}}}
    env = dict(os.environ, HOME=str(home))
    workers = []
    try:
        if count == 1:
            coordinator = subprocess.Popen([sys.executable, "-IBu", str(RT / "engine.py"), "serve", str(model), "0"],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=dict(env, MLX_PRO_TOOL_INPUT="1"))
            workers.append(coordinator)
            coordinator.stdin.write(json.dumps(connections))
            coordinator.stdin.close()
        else:
            with contextlib.ExitStack() as stack:
                ports = [stack.enter_context(socket.socket()) for _ in range(count)]
                for sock in ports:
                    sock.bind(("127.0.0.1", 0))
                ring = [[f"127.0.0.1:{sock.getsockname()[1]}"] for sock in ports]
            for index in range(count):
                child = subprocess.Popen([sys.executable, "-IBu", str(HERE), "rank"],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
                workers.append(child)
                cfg = dict(model=MODEL, revision=(model / ".revision").read_text(), port=0, split="tensor", rank=index)
                if index == 0:
                    cfg["local_connections"] = connections
                child.stdin.write(json.dumps([cfg, ring]) + "\n")
                child.stdin.close()
            coordinator = workers[0]

        for line in coordinator.stdout:
            if line.startswith('{"event": "ready"'):
                ready = json.loads(line)
                assert 8192 < ready["context"] <= 32768
                assert ready["count"] == count and ready["tools_supported"]
                break
            if line.startswith('{"event": "error"'):
                raise AssertionError(line)
        else:
            raise AssertionError("Coordinator exited during launch.")

        tls = subprocess.Popen([sys.executable, "-IBu", str(HERE), "tls", str(ready["port"])],
                               stdout=subprocess.PIPE, text=True, env=env)
        workers.append(tls)
        secure_port, cert = json.loads(tls.stdout.readline())
        context = ssl.create_default_context(cadata=cert)

        def api(route, body=None, code=200, secure=False):
            endpoint = (http.client.HTTPSConnection("127.0.0.1", secure_port, context=context, timeout=60)
                        if secure else http.client.HTTPConnection("127.0.0.1", ready["port"], timeout=60))
            with contextlib.closing(endpoint) as client:
                client.request("GET" if body is None else "POST", "/v1/" + route,
                               None if body is None else json.dumps(body), {"Authorization": "Bearer " + key})
                response = client.getresponse()
                payload = response.read().decode()
                assert response.status == code, (response.status, payload[:250])
                if response.getheader("Content-Type") == "text/event-stream":
                    assert payload.endswith("data: [DONE]\n\n")
                    events = [json.loads(l[6:]) for l in payload.splitlines() if l.startswith("data: {")]
                    assert not any("error" in e for e in events), events[-1]
                    chunks = [e["choices"][0]["delta"] for e in events]
                    return ("".join(c.get("content", "") for c in chunks), [c["mlx_tool"] for c in chunks if "mlx_tool" in c])
                return json.loads(payload)

        assert [t["id"] for t in api("tools")["data"]] == [KEY]
        api("tools", code=401, secure=True)
        reader["networkAllowed"] = True
        access.write_text(json.dumps(policy))
        assert [t["id"] for t in api("tools", secure=True)["data"]] == [KEY]
        if (search / ".ready").exists():
            question = "Where is the visitor entrance?"
            body = {"model": MODEL, "messages": [{"role": "user", "content": question}],
                    "mlx_knowledge": group, "max_tokens": 90}
            api("chat/completions", body, 403, secure=True)
            reader["knowledge"] = [group]
            access.write_text(json.dumps(policy))
            allowed = api("knowledge", secure=True)["data"]
            assert allowed == [{"id": group, "name": "Handbook"}]
            hits = api("knowledge/search", {"collection": group, "query": question}, secure=True)["data"]
            assert hits[0]["page"] == 3 and hits[0]["text"] == text
            reply = api("chat/completions", body, secure=True)["choices"][0]["message"]
            assert "Salem" in reply["content"] and reply["mlx_sources"] == hits, reply
            reader["knowledge"] = []
            access.write_text(json.dumps(policy))
            api("chat/completions", body, 403, secure=True)
            print(f"PASS {count} rank(s), coordinator search, HTTPS citations and access revocation", flush=True)
        direct = {"tool": KEY, "arguments": {"city": "Oslo"}}
        assert "Oslo" in api("tools/call", direct)["content"][0]["text"]
        prompt = "What is the current weather in Paris? Call get_weather once for Paris, then report the temperature."
        questions = [{"role": "user", "content": prompt}]
        req = {"model": MODEL, "messages": questions, "stream": True, "mlx_tools": [KEY], "max_tokens": 256}
        answer, calls = api("chat/completions", req, secure=True)
        print(f"{count} rank(s) tool response", repr(answer[:140]), calls, flush=True)
        assert calls == [KEY] and "17" in answer
        reader["grants"] = []
        access.write_text(json.dumps(policy))
        api("tools/call", direct, 403)
        api("tools/call", direct, 403, secure=True)
        api("chat/completions", req, 403)
        assert not api("tools")["data"]
        plain = {"model": MODEL, "messages": [{"role": "user", "content": "Say hello."}], "max_tokens": 32}
        reference = api("chat/completions", plain)["choices"][0]["message"]["content"]
        text, calls = api("chat/completions", plain | {"stream": True}, secure=True)
        assert reference and reference == text and not calls
        reader["networkAllowed"] = False
        access.write_text(json.dumps(policy))
        api("models", code=401, secure=True)
        assert api("models")["data"][0]["id"] == MODEL
        assert (home / "calls").read_text().splitlines() == [f"{coordinator.pid} Oslo", f"{coordinator.pid} Paris"]
        print(f"PASS {count} rank(s), HTTPS coordinator-only MCP calls, live revocation, local/HTTPS SSE parity", flush=True)
    finally:
        for worker in workers:
            if worker.poll() is None:
                worker.terminate()
        for worker in workers:
            try:
                worker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                worker.kill()
                worker.wait()


if __name__ == "__main__":
    if sys.argv[1:] == ["mcp"]:
        fixture()
    elif sys.argv[1:] == ["rank"]:
        rank()
    elif sys.argv[1:2] == ["tls"]:
        import asyncio
        asyncio.run(local_tls(int(sys.argv[2])))
    else:
        from library import MODELS
        signal.signal(signal.SIGALRM, lambda *_: sys.exit("Integration timeout"))
        signal.alarm(150)
        for n in [1, 2]:
            with tempfile.TemporaryDirectory() as folder:
                check(Path(folder), n, MODELS / MODEL)
