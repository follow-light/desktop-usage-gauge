#!/bin/bash
# Exercise the real signed bundle in isolation without launching or replacing any desktop app.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p .build
test_dir="$(mktemp -d "$PWD/.build/upgrade.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
destination="$test_dir/Test Applications"
app="$destination/ReclaudeGauge.app"
mkdir -p "$test_dir/bin" "$app"
printf '#!/bin/sh\nexit 91\n' > "$test_dir/bin/open"
chmod +x "$test_dir/bin/open"
export PATH="$test_dir/bin:$PATH"
echo "unrelated" > "$app/marker"

# A folder with a matching name must not be overwritten.
if scripts/bundle.sh --install-to "$destination" 0 >"$test_dir/unrelated.log" 2>&1; then exit 1; fi
test "$(cat "$app/marker")" = unrelated
mv "$app" "$test_dir/other"
ln -s "$test_dir/other" "$app"
if scripts/bundle.sh --install-to "$destination" 0 >"$test_dir/symlink.log" 2>&1; then exit 1; fi
test -L "$app"
unlink "$app"

scripts/bundle.sh --install-to "$destination" 0
codesign --verify --strict --deep "$app"
test -f "$app/Contents/Resources/Artwork/eva-frame.png"
old_id="$(stat -f %i "$app")"
result=0
scripts/bundle.sh --install-to "$destination" 1 >"$test_dir/launch.log" 2>&1 || result=$?
test "$result" = 91
test "$(stat -f %i "$app")" = "$old_id"
codesign --verify --strict --deep "$app"
scripts/bundle.sh --install-to "$destination" 0
codesign --verify --strict --deep "$app"
test "$(stat -f %i "$app")" != "$old_id"
test "$(find "$destination" -maxdepth 1 -name '.ReclaudeGauge.*' | wc -l)" -eq 0
echo "Install, safe destination, rollback and upgrade checks passed."
