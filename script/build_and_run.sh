#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="BarTuck"
BUNDLE_ID="com.bartuck.app"
DISPLAY_NAME="BarTuck"
MIN_SYSTEM_VERSION="14.0"
SCREEN_CAPTURE_USAGE="BarTuck 需要屏幕录制权限以捕获已收纳的状态栏图标并在浮窗栏中显示。"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/App/AppVersion.swift"
BUMP_BUILD="${BUMP_BUILD:-1}"
# 每次编译默认将构建号 +1；显式传入 BUILD_NUMBER 或 BUMP_BUILD=0 时跳过。
if [ -z "${BUILD_NUMBER:-}" ] && [ "$BUMP_BUILD" != "0" ]; then
  CURRENT_BUILD="$(sed -n 's/.*static let build = "\([0-9][0-9]*\)".*/\1/p' "$VERSION_FILE" | head -1)"
  if [ -n "$CURRENT_BUILD" ]; then
    NEXT_BUILD=$((CURRENT_BUILD + 1))
    sed -i '' "s/static let build = \"$CURRENT_BUILD\"/static let build = \"$NEXT_BUILD\"/" "$VERSION_FILE"
    printf '==> 构建号自增：%s -> %s\n' "$CURRENT_BUILD" "$NEXT_BUILD"
  fi
fi
# 版本号唯一来源：App/AppVersion.swift。
APP_VERSION="${APP_VERSION:-$(sed -n 's/.*static let marketing = "\([^"]*\)".*/\1/p' "$VERSION_FILE" | head -1)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(sed -n 's/.*static let build = "\([^"]*\)".*/\1/p' "$VERSION_FILE" | head -1)}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_BINARY="$APP_MACOS/$APP_NAME"
INFO_PLIST="$APP_CONTENTS/Info.plist"
RESOURCES_SRC="$ROOT_DIR/Resources"
ICON_SOURCE="$RESOURCES_SRC/AppIcon.icns"
PLIST_TEMPLATE="$ROOT_DIR/script/Info.plist.template"

if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  sleep 0.4
  pkill -x "$APP_NAME" >/dev/null 2>&1 || true
  sleep 0.2
fi

if [ ! -f "$ICON_SOURCE" ] || [ "$ROOT_DIR/script/generate_icon.swift" -nt "$ICON_SOURCE" ]; then
  swift "$ROOT_DIR/script/generate_icon.swift" "$ICON_SOURCE"
fi

swift build --disable-sandbox
BUILD_BINARY="$(swift build --disable-sandbox --show-bin-path)/$APP_NAME"

mkdir -p "$APP_MACOS" "$APP_RESOURCES"
cp "$BUILD_BINARY" "$APP_BINARY"
chmod +x "$APP_BINARY"

# 同步 Resources 目录下的全部设计资源（图标、界面素材等），排除 .DS_Store
ditto "$RESOURCES_SRC" "$APP_RESOURCES"
find "$APP_RESOURCES" -name '.DS_Store' -delete

sed \
  -e "s|@@APP_NAME@@|$APP_NAME|g" \
  -e "s|@@BUNDLE_ID@@|$BUNDLE_ID|g" \
  -e "s|@@DISPLAY_NAME@@|$DISPLAY_NAME|g" \
  -e "s|@@APP_VERSION@@|$APP_VERSION|g" \
  -e "s|@@BUILD_NUMBER@@|$BUILD_NUMBER|g" \
  -e "s|@@MIN_SYSTEM_VERSION@@|$MIN_SYSTEM_VERSION|g" \
  -e "s|@@SCREEN_CAPTURE_USAGE@@|$SCREEN_CAPTURE_USAGE|g" \
  "$PLIST_TEMPLATE" >"$INFO_PLIST"
plutil -lint "$INFO_PLIST" >/dev/null

xattr -cr "$APP_BUNDLE"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ] && command -v security >/dev/null 2>&1; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"ZzerFu Local Sign"'; then
    SIGN_IDENTITY="ZzerFu Local Sign"
  fi
fi

if [ -n "$SIGN_IDENTITY" ]; then
  if [[ "$SIGN_IDENTITY" == *"Developer ID Application"* ]]; then
    codesign --force --options runtime --timestamp \
      --identifier "$BUNDLE_ID" \
      --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  else
    codesign --force --timestamp=none \
      --identifier "$BUNDLE_ID" \
      --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  fi
else
  codesign --force --sign - \
    --identifier "$BUNDLE_ID" \
    --requirements "=designated => identifier \"$BUNDLE_ID\"" \
    "$APP_BUNDLE"
fi
codesign --verify --deep --strict "$APP_BUNDLE"
touch "$APP_BUNDLE"

open_app() {
  /usr/bin/open "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app
    sleep 2
    pgrep -x "$APP_NAME" >/dev/null
    printf '%s launched successfully\n' "$APP_NAME"
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac
