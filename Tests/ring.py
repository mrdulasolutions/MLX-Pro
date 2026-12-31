"""Use two actual MLX ranks on loopback to verify sharding without simulating Thunderbolt."""
import sys, os, socket, json, subprocess, http.client
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
from library import MODELS
from cluster import serve_node

if len(sys.argv) > 1:
    serve_node(json.loads(sys.argv[1]), json.loads(sys.argv[2]))
    sys.exit(0)
model = MODELS / "mlx-community--Qwen3-0.6B-4bit"
sockets = [socket.socket(), socket.socket()]
for s in sockets:
    s.bind(("127.0.0.1", 0))
ring = [[f"127.0.0.1:{s.getsockname()[1]}"] for s in sockets]
for s in sockets:
    s.close()
cfg = dict(model=model.name, revision=(model / ".revision").read_text(), port=0, split="tensor")
workers = []
try:
    for index in range(2):
        workers.append(subprocess.Popen([sys.executable,"-IBu",__file__,json.dumps(cfg | dict(rank=index)),
                                         json.dumps(ring)],stdout=subprocess.PIPE,text=True))
    import signal
    signal.signal(signal.SIGALRM, lambda *_: sys.exit("Timeout"))
    signal.alarm(75)
    for line in workers[0].stdout:
        if line.startswith('{"event": "ready"'):
            ready = json.loads(line)
            assert ready["count"] == 2
            break
    else:
        raise RuntimeError("No rank zero server")
    for q in ("What is two plus two?", "Write one word."):
        c = http.client.HTTPConnection("127.0.0.1", ready["port"], timeout=20)
        c.request("POST","/v1/chat/completions",json.dumps(dict(model=model.name,max_tokens=25,
                  messages=[dict(role="user",content=q)])),{"Authorization":"Bearer "+ready["key"]})
        r = c.getresponse()
        assert r.status == 200, r.read()
        out = json.loads(r.read())["choices"][0]["message"]["content"]
        print("Two MLX ranks:", repr(out))
        assert out
    # Public callers cannot pass the Mac's private chat fields. A local
    # owner request should work with the same sharded model, including
    # following an ordinary API request without reloading either worker.
    body = dict(model=model.name, max_tokens=40,
                messages=[dict(role="user", content="What is the project name?")],
                mlx_context=dict(mode="question", sources=["Brief.txt\nThe project name is Apricot."]))
    for native in (False, True):
        headers = {"Authorization": "Bearer " + ready["key"]}
        if native:
            headers["X-MLX-Pro-Chat"] = "1"
        c = http.client.HTTPConnection("127.0.0.1", ready["port"], timeout=30)
        c.request("POST", "/v1/chat/completions", json.dumps(body), headers)
        r = c.getresponse()
        result = json.loads(r.read())
        if native:
            assert r.status == 200 and "apricot" in result["choices"][0]["message"]["content"].lower(), result
        else:
            assert r.status == 400, result
    print("PASS two-rank native document chat and public request isolation")
finally:
    for p in workers:
        p.terminate()
    for p in workers:
        p.wait(timeout=8)
