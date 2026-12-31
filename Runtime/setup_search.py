"""Explicit one-time download. No search prompts, user files or credentials."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request

VERSION = "Search-1"
BGE = "BAAI/bge-small-en-v1.5/resolve/5c38ec7c405ec4b44b94cc5a9bb96e735b38267a/"
RANK = "cross-encoder/ms-marco-MiniLM-L-6-v2/resolve/233902d25c440f23af6f7d6e94d2946bac0bee0a/"
# Both releases have the identical uncased WordPiece tokenizer.
ASSETS = {
    "bge.json": (BGE + "tokenizer.json", "d241a60d5e8f04cc1b2b3e9ef7a4921b27bf526d9f6050ab90f9267a1f9e5c66"),
    "bge.onnx": (BGE + "onnx/model.onnx", "828e1496d7fabb79cfa4dcd84fa38625c0d3d21da474a00f08db0f559940cf35"),
    "rank.onnx": (RANK + "onnx/model_qint8_arm64.onnx", "3573b6b9593cb2f75987a31815d409ca3dd8808629118fd20451bb1a5d90cec7"),
}


def install(root, cache=None, helper=None):
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    dest = root / VERSION
    if (dest / ".ready").is_file():
        return
    runtime = Path(__file__).resolve().parent
    uv = helper or runtime.parent.parent / "Helpers" / "uv"
    if not uv.is_file():
        uv = shutil.which("uv", path="/opt/homebrew/bin:/usr/local/bin:" + str(Path.home() / ".local/bin"))
    if not uv:
        raise RuntimeError("Install uv first.")
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        assets = Path(tmp) / VERSION
        assets.mkdir(mode=0o700)
        subprocess.run([uv, "--no-config", "pip", "install", "--python", sys.executable,
                        "--no-deps", "--only-binary", ":all:", "--require-hashes", "-r",
                        runtime / "search.lock", "--target", assets / "lib"], check=True)
        for name, (remote, digest) in ASSETS.items():
            path = assets / name
            if cache is not None:
                shutil.copyfile(cache / name, path)
            else:
                with urllib.request.urlopen("https://huggingface.co/" + remote, timeout=90) as src, path.open("xb") as out:
                    shutil.copyfileobj(src, out)
            with path.open("rb") as stream:
                if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                    raise ValueError("The model did not match its expected checksum.")
        from knowledge import Encoder
        encoder = Encoder(assets)
        encoder.encode(["test"])
        encoder.score("test", ["test"])
        (assets / ".ready").touch(mode=0o600)
        assets.rename(dest)


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import library
    install(library.ROOT)
