#!/bin/bash
set -euo pipefail
umask 077
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
folder="$HOME/Library/Application Support/Brasswing"
if [[ ! -d "$folder" ]]; then folder="$HOME/Library/Application Support/MLX Pro"; fi
root="$folder/Media-0.8.6"
uv="$(dirname "$0")/../../Helpers/uv"
if [[ ! -x "$uv" ]]; then uv="$(command -v uv)"; fi
export UV_CACHE_DIR="$folder/Cache"
if [[ ! -x "$root/bin/python" ]]; then
    "$uv" --no-config venv --python "$folder/Engine-0.33/bin/python" "$root"
fi
"$uv" --no-config pip install --python "$root/bin/python" --only-binary :all: --require-hashes -r "$(dirname "$0")/media.lock"
"$root/bin/python" -IB -c 'import mlx_vlm; assert mlx_vlm.__version__ == "0.8.6"'
touch "$root/.ready"
