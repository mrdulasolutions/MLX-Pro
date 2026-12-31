#!/bin/bash
set -euo pipefail
umask 077
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
folder="$HOME/Library/Application Support/Brasswing"
if [[ ! -d "$folder" ]]; then folder="$HOME/Library/Application Support/MLX Pro"; fi
mkdir -p "$folder"
runtime="$folder/Engine-0.33"
lock="$(dirname "$0")/requirements.lock"
helper="$(dirname "$0")/../../Helpers/uv"
if [[ -x "$helper" ]]; then
    export UV_PYTHON_INSTALL_DIR="$folder/Python"
    export UV_CACHE_DIR="$folder/Cache"
    if [[ ! -x "$runtime/bin/python" ]]; then
        "$helper" --no-config venv --managed-python --python 3.12 "$runtime"
    fi
    "$helper" --no-config pip install --python "$runtime/bin/python" --only-binary :all: --require-hashes -r "$lock"
elif command -v uv >/dev/null; then
    if [[ ! -x "$runtime/bin/python" ]]; then
        uv venv --python 3.12 "$runtime"
    fi
    uv pip install --python "$runtime/bin/python" --only-binary :all: --require-hashes -r "$lock"
elif command -v python3.12 >/dev/null; then
    python3.12 -m venv "$runtime"
    "$runtime/bin/python" -m pip install --only-binary :all: --require-hashes -r "$lock"
else
    echo 'Install uv or Python 3.12, then try again.' >&2
    exit 1
fi
"$runtime/bin/python" -I -c 'import mlx.core, mlx_lm, mlx_lm.lora; print(mlx.core.device_info()["device_name"])'
"$runtime/bin/python" -IB "$(dirname "$0")/setup_chat.py"
