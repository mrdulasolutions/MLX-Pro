"""Exercise the GPU, loopback server and actual adapter weights, without remote requests."""
from pathlib import Path
import http.client
import json
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
from library import MODELS
from train import run
BASE = MODELS / "mlx-community--Qwen3-0.6B-4bit"
RT = Path(__file__).resolve().parents[1] / "Runtime"

def test_server(adapter=None):
    args = [sys.executable, "-IBu", str(RT / "engine.py"), "serve", str(BASE), "0"]
    if adapter:
        args.append(str(adapter))
    server = subprocess.Popen(args, stdout=subprocess.PIPE, text=True)
    try:
        for line in server.stdout:
            if not line.startswith("{"):
                continue
            ready = json.loads(line)
            if ready["event"] == "error":
                raise RuntimeError(ready["text"])
            if ready["event"] == "ready":
                break
        else:
            raise RuntimeError("Worker quit before ready")
        def api(body=None, auth=True, origin=False):
            client = http.client.HTTPConnection("127.0.0.1", ready["port"], timeout=90)
            headers = {"Authorization": "Bearer " + ready["key"]} if auth else {}
            if origin:
                headers["Origin"] = "https://example.org"
            if body is None:
                client.request("GET", "/v1/models", headers=headers)
            else:
                client.request("POST", "/v1/chat/completions", json.dumps(body), headers)
            res = client.getresponse()
            return res.status, res.read().decode()
        assert api(auth=False)[0] == 401
        assert api(origin=True)[0] == 401
        assert json.loads(api()[1])["data"][0]["id"] == BASE.name
        assert 8192 < ready["context"] <= 32768
        body = dict(model=BASE.name, messages=[dict(role="user", content="What is two plus two?")], max_tokens=40)
        assert api(body | dict(model="other"))[0] == 400
        if adapter is None:
            long = "Project nickname: Apricot. " + "The room is quiet. " * 2000 + "What is the project nickname?"
            code, raw = api(body | dict(messages=[dict(role="user", content=long)]))
            assert code == 200 and json.loads(raw)["usage"]["prompt_tokens"] > 8192, raw
            code, raw = api(body | dict(messages=[dict(role="user", content=long * 4)]))
            assert code == 400 and "The limit is" in raw, raw
            print("PASS long chat and explicit overflow rejection")
        code, raw = api(body)
        assert code == 200, raw
        response = json.loads(raw)["choices"][0]["message"]["content"]
        assert response.strip()
        print("Loaded", "adapter" if adapter else "base", "response", repr(response[:90]))
        code, raw = api(body | dict(stream=True))
        assert code == 200 and raw.endswith("data: [DONE]\n\n") and '"delta"' in raw, raw
        print("PASS authentication, text and SSE")
    finally:
        server.terminate()
        server.wait(timeout=8)

if __name__ == "__main__":
    test_server()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder / "train.jsonl").write_bytes((RT / "example.jsonl").read_bytes())
        (folder / "valid.jsonl").write_text(json.dumps({"prompt": "Where will MLX Pro run?",
                                                      "completion": "MLX Pro runs inference on your own hardware."}) + "\n")
        run(BASE, folder, 2, 2, 1e-5, out=folder / "adapters")
        adapter = next((folder / "adapters").iterdir())
        assert (adapter / "adapters.safetensors").stat().st_size > 0
        print("PASS QLoRA train and save")
        test_server(adapter)
