#!/bin/bash
# Build a local, ad-hoc signed app bundle for install.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export CLANG_MODULE_CACHE_PATH="$ROOT/.build/clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.build/module-cache"
swift build -c release --cache-path "$ROOT/.build/cache"
BIN="$(swift build -c release --show-bin-path --cache-path "$ROOT/.build/cache")"
DEST="$ROOT/dist"
LAUNCH=0
if [ "$#" -ne 0 ]; then
  if [ "$#" -ne 3 ] || [ "$1" != "--install-to" ] || [ -z "$2" ] || [[ "$3" != [01] ]]; then
    echo "usage: $0 [--install-to DIRECTORY 0|1]" >&2
    exit 2
  fi
  DEST="$2"
  LAUNCH="$3"
fi
mkdir -p "$DEST"
TARGET="$DEST/ReclaudeGauge.app"
if [ -L "$TARGET" ] || { [ -e "$TARGET" ] && [ "$(plutil -extract CFBundleIdentifier raw -o - "$TARGET/Contents/Info.plist" 2>/dev/null || true)" != local.reclaude-gauge ]; }; then
  echo "目标是链接或其他应用，已停止安装 $TARGET" >&2
  exit 1
fi

# Stage on the target volume. Keep the old application intact until the new
# bundle is signed, verified and (for a normal install) accepted by LaunchServices.
STAGE="$(mktemp -d "$DEST/.ReclaudeGauge.XXXXXX")"
APP="$STAGE/ReclaudeGauge.app"
OLD="$STAGE/previous.bundle"
PUBLISHING=0
cleanup() {
  if [ "$PUBLISHING" = 1 ]; then
    if [ ! -e "$APP" ] && [ -e "$TARGET" ]; then
      mv "$TARGET" "$APP" || { echo "无法撤回安装，已保留 $STAGE" >&2; return 1; }
    fi
    if [ -e "$OLD" ]; then
      mv "$OLD" "$TARGET" || { echo "旧版保留在 $OLD" >&2; return 1; }
    fi
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/ReclaudeGauge" "$APP/Contents/MacOS/ReclaudeGauge"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# SwiftPM provides Bundle.module for swift run. A standalone .app owns its artwork.
mkdir -p "$APP/Contents/Resources/Artwork"
ART="$ROOT/Sources/ReclaudeGauge/Artwork"
for skin in orbit coast crane mecha eva bujin huolin sakura lavender mint; do
  cp "$ART/$skin.jpg" "$APP/Contents/Resources/Artwork/"
  case "$skin" in
    orbit|coast|crane) ;;
    *) cp "$ART/$skin-frame.png" "$APP/Contents/Resources/Artwork/" ;;
  esac
done
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>local.reclaude-gauge</string>
    <key>CFBundleName</key><string>Reclaude Gauge</string>
    <key>CFBundleExecutable</key><string>ReclaudeGauge</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.5</string>
    <key>CFBundleVersion</key><string>4</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
codesign --verify --strict --deep "$APP"
PUBLISHING=1
if [ -e "$TARGET" ]; then mv "$TARGET" "$OLD"; fi
mv "$APP" "$TARGET"
codesign --verify --strict --deep "$TARGET"
if [ "$LAUNCH" = 1 ]; then open -n -g "$TARGET"; fi
PUBLISHING=0
printf '%s\n' "$TARGET"
