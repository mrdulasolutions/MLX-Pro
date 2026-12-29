"""Launch only explicit, trusted SSH peers. Mirrors MLX's JACCL host map and rank environment."""
import ipaddress
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time
from library import check_model, MODELS, event
import tool_secrets

def host_list(data):
    if isinstance(data, dict):
        if data.get("backend") not in (None, "", "jaccl") or data.get("envs"):
            raise ValueError("Use a JACCL host file without environment overrides.")
        data = data.get("hosts")
    if not isinstance(data, list) or len(data) < 2:
        raise ValueError("Choose an MLX JACCL JSON file with two or more Macs.")
    names = set()
    for i, host in enumerate(data):
        name = host["ssh"]
        if i == 0 and name != "127.0.0.1":
            raise ValueError("Set the first ssh field to 127.0.0.1 for this Mac.")
        if not re.fullmatch(r"(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*@)?[a-zA-Z0-9][a-zA-Z0-9.-]*", name) or name in names:
            raise ValueError("Use unique SSH host names or user@host entries.")
        names.add(name)
        rdma = host["rdma"]
        if len(rdma) != len(data) or rdma[i] is not None:
            raise ValueError("Each RDMA row needs one entry per Mac and null for itself.")
        seen = set()
        for j, devices in enumerate(rdma):
            if i == j:
                continue
            devices = devices if isinstance(devices, list) else [devices]
            if not devices:
                raise ValueError("Every Mac must be directly connected to every peer.")
            for d in devices:
                if not isinstance(d, str) or not re.fullmatch("rdma_en[0-9]+", d) or d in seen:
                    raise ValueError("Check RDMA port names and links in the host file.")
                seen.add(d)
    addr = ipaddress.IPv4Address(data[0]["ips"][0])
    if addr.is_loopback or addr.is_unspecified or addr.is_multicast:
        raise ValueError("Rank zero needs a LAN IPv4 address reachable from every Mac.")
    return data

REMOTE = ('app="$HOME/Applications/MLX Pro.app"; [ -d "$app" ] || app="/Applications/MLX Pro.app"; '
          'support="$HOME/Library/Application Support/Brasswing"; '
          '[ -d "$support" ] || support="$HOME/Library/Application Support/MLX Pro"; '
          'exec "$support/Engine-0.33/bin/python" -IBu '
          '"$app/Contents/Resources/Runtime/engine.py" node')

def launch(model, hostfile, port, split):
    credentials = tool_secrets.from_app()
    hosts = host_list(hostfile)
    if model.parent != MODELS or not (model / ".revision").is_file():
        raise ValueError("Use a model downloaded in MLX Pro on every Mac.")
    devices = subprocess.check_output(["/usr/bin/ibv_devices"], text=True)
    if not re.search(r"rdma_en\d+", devices):
        raise ValueError("No Thunderbolt RDMA devices. Check the cables and RDMA settings.")
    info = dict(model=model.name, revision=(model / ".revision").read_text(), port=port,
                split=split, coordinator=hosts[0]["ips"][0] + ":32323",
                matrix=[h["rdma"] for h in hosts])
    children = []
    def end(*args):
        raise SystemExit(0)
    signal.signal(signal.SIGTERM, end)
    try:
        for i, h in enumerate(hosts):
            command = [sys.executable, "-IBu", str(Path(__file__).with_name("engine.py")), "node"]
            if i:
                command = ["/usr/bin/ssh", "-T", "-a", "-x", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes",
                           "-oConnectTimeout=10", "-oClearAllForwardings=yes", h["ssh"], REMOTE]
            proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=None if not i else subprocess.DEVNULL)
            children.append(proc)
            # Keep the private snapshot out of shared info and every SSH pipe.
            payload = info | {"rank": i}
            if i == 0:
                payload["local_connections"] = credentials
            proc.stdin.write((json.dumps(payload) + "\n").encode())
            proc.stdin.flush()
        while all(p.poll() is None for p in children):
            time.sleep(.3)
        raise RuntimeError("A cluster worker stopped. Check SSH, app versions, weights and the RDMA map.")
    finally:
        for proc in children:
            proc.stdin.close()
        for proc in children:
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                proc.terminate()

def node():
    cfg = json.loads(sys.stdin.buffer.readline())
    def watch_pipe():
        if not sys.stdin.buffer.read(1):
            os._exit(0)
    threading.Thread(target=watch_pipe, daemon=True).start()
    try:
        serve_node(cfg)
    except Exception as exc:
        print(f"Rank {cfg['rank']}: {exc}", file=sys.stderr, flush=True)
        raise

def serve_node(cfg, ring=None):
    local = cfg.pop("local_connections", {})
    if cfg["rank"] == 0:
        tool_secrets.activate(local)
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9._-]*", cfg["model"]):
        raise ValueError("Invalid cluster model name.")
    model = MODELS / cfg["model"]
    if model.parent != MODELS or (model / ".revision").read_text() != cfg["revision"]:
        raise ValueError("Every node must have the same model revision.")
    check_model(model)
    if cfg["split"] not in ("tensor", "pipeline"):
        raise ValueError("Invalid split mode.")
    with tempfile.NamedTemporaryFile(mode="w") as file:
        os.environ["MLX_RANK"] = str(cfg["rank"])
        if ring is not None:  # Local two-process integration test only.
            os.environ["MLX_HOSTFILE"] = file.name
            json.dump(ring, file)
        else:
            os.environ["MLX_IBV_DEVICES"] = file.name
            os.environ["MLX_JACCL_COORDINATOR"] = cfg["coordinator"]
            json.dump(cfg["matrix"], file)
        file.flush()
        import mlx.core as mx
        group = mx.distributed.init(strict=True, backend="ring" if ring is not None else "jaccl")
    if group.size() != len(ring or cfg["matrix"]) or group.rank() != cfg["rank"]:
        raise RuntimeError("MLX started with the wrong rank or group size.")
    from inference import Runner
    runner = Runner(model, group=group, split=cfg["split"])
    # Earlier workers used a scalar 1 as their readiness barrier. Detect them
    # before entering the new collective so unlike builds cannot disagree.
    if mx.distributed.all_sum(2).item() != 2 * group.size():
        raise ValueError("Use the same MLX Pro version on every Mac.")
    windows = mx.distributed.all_gather(mx.array([runner.context]), group=group)
    runner.context = int(mx.min(windows).item())
    runner.serve(cfg["port"], model.name)
