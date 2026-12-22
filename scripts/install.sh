#!/bin/bash
# One-step install of Reclaude Gauge: build, copy into Applications, launch.
# Safe to re-run (upgrades in place). Non-interactive, so AI agents can run it as-is.
#
#   ./scripts/install.sh              # from this repository root
#
# Options: --no-open (don't launch)   Env: RECLAUDE_GAUGE_SRC (standalone checkout when piped)
set -euo pipefail

REPO="https://github.com/follow-light/desktop-usage-gauge.git"
OPEN=1
for arg in "$@"; do
  case "$arg" in
    --no-open) OPEN=0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

step() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

# 1. Requirements
[ "$(uname -s)" = Darwin ] || fail "仅支持 macOS"
[ "$(uname -m)" = arm64 ] || fail "仅支持 Apple Silicon (arm64)"
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 14 ] || fail "需要 macOS 14 或更新版本"
command -v swift >/dev/null 2>&1 || fail "没找到 swift：先运行 xcode-select --install 安装 Command Line Tools"
command -v git >/dev/null 2>&1 || fail "没找到 git"

# 2. Source: this checkout, or clone / update one
here=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
if [ -n "$here" ] && [ -f "$here/Package.swift" ]; then
  SRC="$here"
else
  checkout="${RECLAUDE_GAUGE_SRC:-$HOME/.local/src/desktop-usage-gauge}"
  if [ -e "$checkout/.git" ]; then
    [ "$(git -C "$checkout" config --get remote.origin.url)" = "$REPO" ] || fail "$checkout 不是 $REPO 的检出目录"
    step "更新源码 $checkout"
    git -C "$checkout" pull --ff-only --quiet
  else
    step "下载源码到 $checkout"
    mkdir -p "$(dirname "$checkout")"
    git clone --depth 1 --quiet "$REPO" "$checkout"
  fi
  SRC="$checkout"
fi
[ -f "$SRC/Package.swift" ] && [ -x "$SRC/scripts/bundle.sh" ] || fail "找不到仪表源码：$SRC"

# 3. Build the .app
step "编译（首次约 1 分钟）"
"$SRC/scripts/bundle.sh" >/dev/null
BUILT="$SRC/dist/ReclaudeGauge.app"
[ -d "$BUILT" ] || fail "编译失败：没有生成 $BUILT"

# 4. Install: /Applications if writable, else ~/Applications (no sudo)
DEST_DIR=/Applications
[ -w "$DEST_DIR" ] || { DEST_DIR="$HOME/Applications"; mkdir -p "$DEST_DIR"; }
APP="$DEST_DIR/ReclaudeGauge.app"
osascript -e 'tell application id "local.reclaude-gauge" to quit' >/dev/null 2>&1 || true
pkill -x ReclaudeGauge >/dev/null 2>&1 || true
step "安装到 $APP"
rm -rf "$APP"
# Move, not copy: a leftover dist/ copy shows up as a second app in Launchpad and Spotlight.
mv "$BUILT" "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -u "$BUILT" >/dev/null 2>&1 || true

# 5. Check available sources without changing the saved selection.
if [ -d "${CODEX_HOME:-$HOME/.codex}/sessions" ]; then
  step "检查 ReCodex 用量"
  "$APP/Contents/MacOS/ReclaudeGauge" --parse-recodex || true
fi
if [ -d "${RECLAUDE_HOME:-$HOME/.rec/claude}" ]; then
  step "读取 reclaude 当前账号用量"
  "$APP/Contents/MacOS/ReclaudeGauge" --parse-usage || true
fi
if [ "$OPEN" = 1 ]; then
  open "$APP"
  step "已启动，点击仪表顶部或菜单栏图标可切换 ReCodex / Reclaude"
fi
echo "完成。卸载：rm -rf \"$APP\" \"$HOME/Library/Application Support/ReclaudeGauge\""
