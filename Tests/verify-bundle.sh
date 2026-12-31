#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$HOME/Applications/MLX Pro.app"
if [[ "$#" == 1 ]]; then app="$1"; fi
plist="$app/Contents/Info.plist"
for key in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    [[ "$(plutil -extract "$key" raw "$plist")" == "MLX Pro" ]]
done
[[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == com.matthewdula.MLXPRO ]]
[[ "$(plutil -extract CFBundleIconName raw "$plist")" == MLXProAppleWhite ]]
[[ -s "$app/Contents/Resources/MLXProAppleWhite.icns" && -s "$app/Contents/Resources/Assets.car" ]]
[[ -x "$app/Contents/MacOS/MLX Pro" && -x "$app/Contents/Helpers/uv" ]]
codesign --verify --strict --deep "$app"
for script in Runtime/*.py Runtime/*.sh Runtime/*.lock Runtime/*.json Runtime/VecturaKit-LICENSE.txt Runtime/example.jsonl; do
    cmp "$script" "$app/Contents/Resources/$script"
done
echo 'PASS MLX Pro metadata, icon resources, packaged runtime and signature'
