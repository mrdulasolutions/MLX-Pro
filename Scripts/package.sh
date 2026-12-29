#!/bin/bash
# Local builds are ad hoc. For Developer ID set SIGN_ID to a Developer ID Application identity.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build dist
if [[ ! -f .build/uv.whl ]]; then
    curl -fsSL 'https://files.pythonhosted.org/packages/d2/26/9ac45211123244ea68be852775093af487a64debc13621a2de239f8ebe73/uv-0.13.5-py3-none-macosx_11_0_arm64.whl' -o .build/uv.whl
fi
echo 'a42c85fa8156e1e5e2cecdbc77bb818ea1dcf5f78b8e2a8f84c7fe4f16f0702e  .build/uv.whl' | shasum -a 256 -c -
Scripts/build.sh Release
dest="$(mktemp -d "$PWD/dist/Build.XXXXXX")"
app="$dest/MLX Pro.app"
ditto ".build/Derived/Build/Products/Release/MLX Pro.app" "$app"
uv="$app/Contents/Helpers/uv"
mkdir -p "$app/Contents/Helpers" "$app/Contents/Resources/Notices"
unzip -p .build/uv.whl uv-0.13.5.data/scripts/uv > "$uv"
chmod 755 "$uv"
unzip -jq .build/uv.whl 'uv-0.13.5.dist-info/licenses/*' 'uv-0.13.5.dist-info/sboms/*' -d "$app/Contents/Resources/Notices"
flags=(--force --options runtime --sign -)
if [[ -n "${SIGN_ID:-}" ]]; then
    flags=(--force --options runtime --timestamp --sign "$SIGN_ID")
fi
codesign "${flags[@]}" "$uv"
codesign "${flags[@]}" "$app"
codesign --verify --strict --deep "$app"
plutil -extract CFBundleIconName raw "$app/Contents/Info.plist"
ditto -c -k --keepParent "$app" "$dest/MLX Pro-Mac-arm64.zip"
(cd "$dest" && shasum -a 256 "MLX Pro-Mac-arm64.zip" > SHA256SUMS)
echo "$dest"
