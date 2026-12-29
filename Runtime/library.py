"""Local model and adapter storage. Only an explicit download is allowed online."""
import json
import os
from pathlib import Path
import re
import shutil
import sys
import threading

SUPPORT = Path.home() / "Library/Application Support"
LEGACY = SUPPORT / "Brasswing"
ROOT = LEGACY if LEGACY.exists() else SUPPORT / "MLX Pro"
MODELS = ROOT / "Models"
ADAPTERS = ROOT / "Adapters"
ENGINE = ROOT / "Engine-0.33"
os.umask(0o077)
os.environ.update(HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_IMPLICIT_TOKEN="1",
                  HF_HUB_DISABLE_PROGRESS_BARS="1", HF_HUB_OFFLINE="1",
                  TRANSFORMERS_OFFLINE="1", TOKENIZERS_PARALLELISM="false",
                  DO_NOT_TRACK="1", HF_HOME=str(ROOT / "Hub"))

def event(kind, **data):
    print(json.dumps(dict(event=kind, **data)), flush=True)

def check_model(folder):
    folder = Path(folder)
    if not (folder / "config.json").is_file() or not any(folder.glob("*.safetensors")):
        raise ValueError("Choose an MLX model folder with config.json and safetensors weights.")
    config = json.loads((folder / "config.json").read_text())
    if "model_file" in config:
        raise ValueError("Custom model code is disabled.")
    idx = folder / "model.safetensors.index.json"
    if idx.is_file():
        for name in set(json.loads(idx.read_text())["weight_map"].values()):
            if Path(name).name != name or not (folder / name).is_file():
                raise ValueError("Incomplete or invalid weight index.")
    return folder

def _existing_revision(target, expected):
    if (target.is_symlink() or not target.is_dir() or not (target / ".revision").is_file()
            or (target / ".revision").read_text().strip() != expected):
        raise ValueError("The installed model changed. Refresh your library and check again.")
    check_model(target)


def _swap_update(target, staging, previous):
    """macOS atomically exchanges the two directories on the same volume."""
    import ctypes
    _existing_revision(target, previous)
    swap = ctypes.CDLL(None, use_errno=True).renamex_np
    swap.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if swap(os.fsencode(staging), os.fsencode(target), 0x2):
        raise OSError(ctypes.get_errno(), "Couldn’t activate the new revision. The original is unchanged.")
    # The old revision stays available locally for recovery, outside the model list.
    backup = target.with_name(f".{target.name}.{previous}.{os.urandom(4).hex()}.previous")
    try:
        staging.rename(backup)
    except OSError:
        return staging
    return backup


def download(repo, revision=None, *, previous=None):
    if not re.fullmatch(r"[\w][\w.-]*/[\w][\w.-]*", repo, re.ASCII) or ".." in repo or "--" in repo:
        raise ValueError("Enter a public Hugging Face repository as owner/model.")
    if revision is not None and not re.fullmatch(r"[a-f0-9]{40,64}", revision):
        raise ValueError("Invalid model revision. Check the repository again.")
    if previous is not None and (not re.fullmatch(r"[a-f0-9]{40,64}", previous) or not revision or previous == revision):
        raise ValueError("Choose a different model revision.")
    os.environ.update(HF_HUB_OFFLINE="0", TRANSFORMERS_OFFLINE="0", HF_HUB_DISABLE_XET="1")
    from huggingface_hub import HfApi, hf_hub_download
    target = MODELS / repo.replace("/", "--")
    if previous:
        _existing_revision(target, previous)
    elif target.exists():
        check_model(target)
        event("downloaded", path=str(target))
        return
    info = HfApi().model_info(repo, revision=revision, files_metadata=True, token=False)
    if revision and info.sha != revision:
        raise ValueError("The model revision changed. Check the repository again.")
    if not re.fullmatch(r"[a-f0-9]{40,64}", info.sha):
        raise ValueError("Could not pin the repository revision.")
    staging = MODELS / ("." + target.name + "." + info.sha + ".partial")
    if staging.is_symlink() or ((staging / ".revision").is_file() and
                                (staging / ".revision").read_text().strip() != info.sha):
        raise ValueError("The staging folder contains a different revision. Check the model folder.")
    staging.mkdir(exist_ok=True, parents=True)
    files = [f for f in info.siblings if "/" not in f.rfilename and
             f.rfilename.endswith((".json", ".safetensors", ".txt", ".model", ".tiktoken", ".jinja", ".md", "LICENSE"))]
    total = sum(f.size or 0 for f in files)
    if not any(f.rfilename.endswith(".safetensors") for f in files):
        raise ValueError("No safetensors weights at the top level of that repository.")
    def saved_bytes():
        size = 0
        for path in [*(staging / f.rfilename for f in files), *staging.rglob("*.incomplete")]:
            try:
                size += path.stat().st_size
            except FileNotFoundError:
                pass
        return min(total, size)
    if total - saved_bytes() > shutil.disk_usage(staging).free - 2_000_000_000:
        raise ValueError("Insufficient disk space. Free up at least 2 GB beyond the download size.")
    stopped = threading.Event()
    def report():
        while not stopped.wait(.6):
            done = saved_bytes()
            event("progress", text=f"{repo} · {done / 1e9:.2f} of {total / 1e9:.2f} GB", fraction=done / max(total, 1))
    reporter = threading.Thread(target=report, daemon=True)
    reporter.start()
    try:
        for f in files:
            hf_hub_download(repo, f.rfilename, revision=info.sha, local_dir=staging, token=False)
    finally:
        stopped.set()
        reporter.join()
    check_model(staging)
    for f in files:
        if f.size is not None and (staging / f.rfilename).stat().st_size != f.size:
            raise ValueError("Incomplete model download. Please retry.")
    (staging / ".revision").write_text(info.sha)
    if previous:
        backup = _swap_update(target, staging, previous)
        event("downloaded", path=str(target), updated=True, backup=str(backup))
        return
    staging.rename(target)
    event("downloaded", path=str(target))

if __name__ == "__main__":
    try:
        download(sys.argv[1])
    except Exception as error:
        event("error", text=str(error))
        sys.exit(1)
