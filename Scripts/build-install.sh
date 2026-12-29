#!/bin/bash
# Development Mac only. Builds with the same local ad-hoc settings as package.sh.
set -euo pipefail
cd -P "$(dirname "$0")/.."
unset SIGN_ID
version="$(awk '$1 == "MARKETING_VERSION" {print $3}' 'MLX Pro.xcconfig')"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
release="$PWD/dist/MLX Pro $version"
if [[ -e "$release" ]]; then
    echo "Version $version already packaged. Increment MARKETING_VERSION and CURRENT_PROJECT_VERSION for a new build." >&2
    echo "To install the existing ZIP run python3 -IB Scripts/install-local.py --release '$release' --apply --zip-only --defer" >&2
    exit 1
fi
mkdir -p .build
log="$(mktemp "$PWD/.build/package.XXXXXX")"
Scripts/package.sh | tee "$log"
package="$(tail -1 "$log")"
[[ "$package" == "$PWD"/dist/Build.* && -d "$package" ]]
Tests/verify-bundle.sh "$package/MLX Pro.app"
[[ "$(plutil -extract CFBundleShortVersionString raw "$package/MLX Pro.app/Contents/Info.plist")" == "$version" ]]
mv -n "$package" "$release"
python3 -IB Scripts/install-local.py --release "$release" --apply --zip-only --defer
python3 -IB Scripts/install-local.py --audit
