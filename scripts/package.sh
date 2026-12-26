#!/bin/bash
# Produce both portable archives from one build and the exact same set of skins.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/bundle.sh
app="dist/ReclaudeGauge.app"
lipo -verify_arch arm64 "$app/Contents/MacOS/ReclaudeGauge"
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
win="$stage/CodexGauge-Windows"
mkdir "$win"
cp windows/CodexGauge.cmd windows/CodexGauge.ps1 windows/README.txt LICENSE "$win/"
cp -R "$app/Contents/Resources/Artwork" "$win/Artwork"
ditto -c -k --norsrc --keepParent "$app" "$stage/ReclaudeGauge-macOS-arm64.zip"
(
  cd "$stage"
  zip -q -X -r CodexGauge-Windows.zip CodexGauge-Windows
)
for name in ReclaudeGauge-macOS-arm64 CodexGauge-Windows; do
  unzip -tq "$stage/$name.zip"
done
mv "$stage"/*.zip dist/
printf '%s\n' dist/ReclaudeGauge-macOS-arm64.zip dist/CodexGauge-Windows.zip
