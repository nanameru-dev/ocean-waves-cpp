#!/bin/sh
# Local, ad hoc App Sandbox check only. Never sign an existing app.
set -eu
cd "$(dirname "$0")/.."

entitlements=packaging/Ocean.entitlements
plutil -lint "$entitlements"
if [ ! -f assets/icon.icns ]; then
    echo "assets/icon.icns が必要です。通常ビルドでアイコンを生成してください。" >&2
    exit 1
fi

mkdir -p .artifacts/store-prep
out=$(mktemp -d .artifacts/store-prep/build.XXXXXX)
app="$out/Ocean.app"
# Use the supplied icon without regenerating files in the source tree.
make -o assets/icon.icns APP="$app" all
codesign --force --sign - --timestamp=none --entitlements "$entitlements" "$app"
codesign --verify --strict --verbose=2 "$app"
codesign --display --entitlements - --xml "$app" > "$out/signed.plist"

# Compare the complete dictionaries, including any unexpected entitlements.
plutil -convert xml1 -o "$out/expected.plist" "$entitlements"
plutil -convert xml1 -o "$out/applied.plist" "$out/signed.plist"
cmp "$out/expected.plist" "$out/applied.plist"
plutil -p "$out/applied.plist"
printf 'ローカル署名の確認用アプリ  %s\n' "$app"
