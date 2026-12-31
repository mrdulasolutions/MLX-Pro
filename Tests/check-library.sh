#!/bin/bash
# Run with existing local models. No hosted inference, personal documents or app history.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 3 ]]; then
    echo 'Usage: Tests/check-library.sh <text folder> <SmolVLM folder> <Gemma 4 E2B folder>' >&2
    exit 2
fi
root="$HOME/Library/Application Support/Brasswing"
if [[ ! -d "$root" ]]; then root="$HOME/Library/Application Support/MLX Pro"; fi
mkdir -p .build
dir="$(mktemp -d "$PWD/.build/library.XXXXXX")"
echo "$dir"
ln -s "$PWD/Runtime" "$dir/Runtime"
"$root/Media-0.8.6/bin/python" -IB - "$dir" <<'PY'
import sys,zipfile,cv2,numpy as np
from pathlib import Path
from PIL import Image
folder=Path(sys.argv[1])
with zipfile.ZipFile(folder / 'Brief.docx','w') as doc:
    doc.writestr('word/document.xml','<doc><p><t>Our project is called Apricot.</t></p></doc>')
Image.new("RGB",(300,250),"red").save(folder / "Sample.jpg")
writer=cv2.VideoWriter(str(folder / "Clip.mp4"),cv2.VideoWriter_fourcc(*'mp4v'),10,(320,240))
for _ in range(30):
    frame=np.zeros((240,320,3),dtype=np.uint8)
    frame[:,:,2]=255
    writer.write(frame)
writer.release()
PY
/usr/bin/say -o "$dir/Voice.aiff" "The blue bicycle is parked near the library. The number is forty two."
bash Scripts/probe-swiftc.sh -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -D CHAT_DISPLAY_TEST \
    Sources/MLXPro/*.swift Tests/ChatLibraryProbe.swift -o "$dir/ChatLibraryProbe"
"$dir/ChatLibraryProbe" "$@"
