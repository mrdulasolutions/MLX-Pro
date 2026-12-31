"""Install the same pinned chat library for the text and media runtimes."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import tempfile

RUNTIME = Path(__file__).resolve().parent
TARGET = Path(sys.prefix).parent / "Chat-1"


def install():
    if (TARGET / ".ready").is_file():
        return
    helper = RUNTIME.parent.parent / "Helpers/uv"
    uv = str(helper) if helper.is_file() else shutil.which("uv")
    command = [uv, "--no-config", "pip", "install", "--python", sys.executable] if uv else [
        sys.executable, "-Im", "pip", "install"]
    os.umask(0o077)
    with tempfile.TemporaryDirectory(dir=TARGET.parent) as tmp:
        path = Path(tmp) / "Chat-1"
        subprocess.run(command + ["--only-binary", ":all:", "--require-hashes", "--target", str(path),
                                  "-r", str(RUNTIME / "chat.lock")], check=True)
        sys.path.append(str(path))
        from llama_index.core.chat_engine import ContextChatEngine, SimpleChatEngine
        from llama_index.core.memory import ChatMemoryBuffer
        (path / ".ready").touch(mode=0o600)
        path.rename(TARGET)


if __name__ == "__main__":
    install()
