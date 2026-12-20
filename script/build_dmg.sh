#!/usr/bin/env bash
# 构建可分发的 macOS 安装包（DMG）。
#
#   ./script/build_dmg.sh                # 当前架构 release 包（默认自动将构建号 +1）
#   UNIVERSAL=1 ./script/build_dmg.sh    # arm64 + x86_64 通用包
#   BUMP_BUILD=0 ./script/build_dmg.sh   # 跳过构建号自增（如同版本打包第二个架构时）
#   APP_VERSION=1.2.0 BUILD_NUMBER=42 ./script/build_dmg.sh
#   SIGN_IDENTITY="Developer ID Application: ..." ./script/build_dmg.sh
#
# 产物：dist/BarTuck-<版本>-<架构>.dmg
# 流程：校验图标 → release 编译 → 组装 .app（同步全部设计资源）→ 签名
#       → 生成 DMG → 挂载回读校验。
set -euo pipefail

APP_NAME="BarTuck"
BUNDLE_ID="com.bartuck.app"
DISPLAY_NAME="BarTuck"
MIN_SYSTEM_VERSION="14.0"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
UNIVERSAL="${UNIVERSAL:-0}"
DMG_LAYOUT="${DMG_LAYOUT:-1}"
SCREEN_CAPTURE_USAGE="BarTuck 需要屏幕录制权限以捕获已收纳的状态栏图标并在浮窗栏中显示。"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/App/AppVersion.swift"
BUMP_BUILD="${BUMP_BUILD:-1}"
DIST_DIR="$ROOT_DIR/dist"
RESOURCES_SRC="$ROOT_DIR/Resources"
ICON_SOURCE="$RESOURCES_SRC/AppIcon.icns"
ICON_SCRIPT="$ROOT_DIR/script/generate_icon.swift"
PLIST_TEMPLATE="$ROOT_DIR/script/Info.plist.template"

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bartuck-dmg.XXXXXX")"
APP_BUNDLE="$STAGE_DIR/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
DMG_SRC="$STAGE_DIR/dmgroot"
VERIFY_MNT="$STAGE_DIR/verify"
MOUNTED_VOLUME=""

log()  { printf '\033[1m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33m警告:\033[0m %s\n' "$*" >&2; }
fail() { printf '\033[31m错误:\033[0m %s\n' "$*" >&2; exit 1; }

# 每次编译默认将构建号 +1；显式传入 BUILD_NUMBER 或 BUMP_BUILD=0 时跳过。
if [ -z "${BUILD_NUMBER:-}" ] && [ "$BUMP_BUILD" != "0" ]; then
  CURRENT_BUILD="$(sed -n 's/.*static let build = "\([0-9][0-9]*\)".*/\1/p' "$VERSION_FILE" | head -1)"
  if [ -n "$CURRENT_BUILD" ]; then
    NEXT_BUILD=$((CURRENT_BUILD + 1))
    sed -i '' "s/static let build = \"$CURRENT_BUILD\"/static let build = \"$NEXT_BUILD\"/" "$VERSION_FILE"
    log "构建号自增：$CURRENT_BUILD -> $NEXT_BUILD"
  fi
fi

# 版本号唯一来源：App/AppVersion.swift，避免脚本与包内信息不一致。
APP_VERSION="${APP_VERSION:-$(sed -n 's/.*static let marketing = "\([^"]*\)".*/\1/p' "$VERSION_FILE" | head -1)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(sed -n 's/.*static let build = "\([^"]*\)".*/\1/p' "$VERSION_FILE" | head -1)}"

cleanup() {
  if [ -n "$MOUNTED_VOLUME" ] && [ -d "$MOUNTED_VOLUME" ]; then
    hdiutil detach "$MOUNTED_VOLUME" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$STAGE_DIR"
}
trap cleanup EXIT

for tool in swift hdiutil codesign iconutil sips plutil shasum ditto; do
  command -v "$tool" >/dev/null 2>&1 || fail "缺少必需工具：$tool"
done
[ -f "$PLIST_TEMPLATE" ] || fail "缺少 Info.plist 模板：$PLIST_TEMPLATE"

# ---------------------------------------------------------------------------
# 1. 图标：确保存在，并校验 10 个标准尺寸齐全
# ---------------------------------------------------------------------------
ICON_SLOTS=(
  "icon_16x16.png:16"
  "icon_16x16@2x.png:32"
  "icon_32x32.png:32"
  "icon_32x32@2x.png:64"
  "icon_128x128.png:128"
  "icon_128x128@2x.png:256"
  "icon_256x256.png:256"
  "icon_256x256@2x.png:512"
  "icon_512x512.png:512"
  "icon_512x512@2x.png:1024"
)

verify_icon() {
  local icns="$1" label="$2"
  local iconset="$STAGE_DIR/verify-$(basename "$icns").iconset"
  rm -rf "$iconset"
  iconutil -c iconset "$icns" -o "$iconset" >/dev/null 2>&1 \
    || fail "${label}：无法解析 icns（文件损坏或格式不符）"
  local slot file expected actual
  for slot in "${ICON_SLOTS[@]}"; do
    file="${slot%%:*}"
    expected="${slot##*:}"
    [ -f "$iconset/$file" ] || fail "${label}：缺少尺寸 $file"
    actual="$(sips -g pixelWidth "$iconset/$file" 2>/dev/null | awk '/pixelWidth/{print $2}')"
    [ "$actual" = "$expected" ] \
      || fail "${label}：$file 像素宽度为 ${actual:-未知}，应为 $expected"
  done
  log "${label}：10 个标准尺寸齐全（16 → 1024px）"
}

log "检查设计资源"
[ -d "$RESOURCES_SRC" ] || fail "缺少资源目录：$RESOURCES_SRC"
if [ ! -f "$ICON_SOURCE" ] || [ "$ICON_SCRIPT" -nt "$ICON_SOURCE" ]; then
  log "重新生成 AppIcon.icns"
  swift "$ICON_SCRIPT" "$ICON_SOURCE"
fi
verify_icon "$ICON_SOURCE" "源图标 Resources/AppIcon.icns"

RESOURCE_FILES=()
while IFS= read -r path; do
  RESOURCE_FILES+=("${path#"$RESOURCES_SRC"/}")
done < <(find "$RESOURCES_SRC" -type f ! -name '.DS_Store' | sort)
[ "${#RESOURCE_FILES[@]}" -gt 0 ] || fail "Resources 目录为空，没有可打包的设计资源"
log "待打包资源 ${#RESOURCE_FILES[@]} 个：${RESOURCE_FILES[*]}"

# ---------------------------------------------------------------------------
# 2. release 编译
# ---------------------------------------------------------------------------
BUILD_ARGS=(-c release --disable-sandbox)
ARCH_LABEL="$(uname -m)"
if [ "$UNIVERSAL" = "1" ]; then
  BUILD_ARGS+=(--arch arm64 --arch x86_64)
  ARCH_LABEL="universal"
fi

log "release 编译（${ARCH_LABEL}）"
swift build "${BUILD_ARGS[@]}"
BUILD_BINARY="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/$APP_NAME"
[ -f "$BUILD_BINARY" ] || fail "未找到编译产物：$BUILD_BINARY"

# ---------------------------------------------------------------------------
# 3. 组装 .app
# ---------------------------------------------------------------------------
log "组装 $APP_NAME.app"
mkdir -p "$APP_CONTENTS/MacOS" "$APP_CONTENTS/Resources"
cp "$BUILD_BINARY" "$APP_CONTENTS/MacOS/$APP_NAME"
chmod +x "$APP_CONTENTS/MacOS/$APP_NAME"

# 同步 Resources 目录下的全部设计资源（图标、界面素材等），排除 .DS_Store
ditto "$RESOURCES_SRC" "$APP_CONTENTS/Resources"
find "$APP_CONTENTS/Resources" -name '.DS_Store' -delete

sed \
  -e "s|@@APP_NAME@@|$APP_NAME|g" \
  -e "s|@@BUNDLE_ID@@|$BUNDLE_ID|g" \
  -e "s|@@DISPLAY_NAME@@|$DISPLAY_NAME|g" \
  -e "s|@@APP_VERSION@@|$APP_VERSION|g" \
  -e "s|@@BUILD_NUMBER@@|$BUILD_NUMBER|g" \
  -e "s|@@MIN_SYSTEM_VERSION@@|$MIN_SYSTEM_VERSION|g" \
  -e "s|@@SCREEN_CAPTURE_USAGE@@|$SCREEN_CAPTURE_USAGE|g" \
  "$PLIST_TEMPLATE" >"$APP_CONTENTS/Info.plist"
plutil -lint "$APP_CONTENTS/Info.plist" >/dev/null || fail "Info.plist 格式非法"

# 校验：包内资源与源目录逐个对应
for rel in "${RESOURCE_FILES[@]}"; do
  [ -f "$APP_CONTENTS/Resources/$rel" ] || fail "资源未进入包内：$rel"
done
verify_icon "$APP_CONTENTS/Resources/AppIcon.icns" "包内图标"
ICON_KEY="$(plutil -extract CFBundleIconFile raw "$APP_CONTENTS/Info.plist")"
[ -f "$APP_CONTENTS/Resources/$ICON_KEY.icns" ] \
  || fail "Info.plist 的 CFBundleIconFile=$ICON_KEY 在包内找不到对应文件"

# ---------------------------------------------------------------------------
# 4. 签名
# ---------------------------------------------------------------------------
xattr -cr "$APP_BUNDLE"
if [ -z "$SIGN_IDENTITY" ] && command -v security >/dev/null 2>&1; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"ZzerFu Local Sign"'; then
    SIGN_IDENTITY="ZzerFu Local Sign"
  fi
fi

if [ -n "$SIGN_IDENTITY" ]; then
  if [[ "$SIGN_IDENTITY" == *"Developer ID Application"* ]]; then
    log "签名：${SIGN_IDENTITY}（Hardened Runtime + 时间戳）"
    codesign --force --options runtime --timestamp \
      --identifier "$BUNDLE_ID" \
      --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
    SIGN_LABEL="$SIGN_IDENTITY"
    IS_LOCAL_SIGN=0
  else
    log "签名：${SIGN_IDENTITY}（本地证书，无公证时间戳）"
    codesign --force --timestamp=none \
      --identifier "$BUNDLE_ID" \
      --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
    SIGN_LABEL="$SIGN_IDENTITY (local)"
    IS_LOCAL_SIGN=1
  fi
else
  log "签名：ad-hoc（本机无可用签名证书）"
  codesign --force --sign - \
    --identifier "$BUNDLE_ID" \
    --requirements "=designated => identifier \"$BUNDLE_ID\"" \
    "$APP_BUNDLE"
  SIGN_LABEL="ad-hoc"
  IS_LOCAL_SIGN=1
fi
codesign --verify --deep --strict "$APP_BUNDLE" || fail "签名校验失败"
touch "$APP_BUNDLE"

# ---------------------------------------------------------------------------
# 5. 生成 DMG
# ---------------------------------------------------------------------------
log "生成 DMG"
mkdir -p "$DMG_SRC" "$DIST_DIR"
ditto "$APP_BUNDLE" "$DMG_SRC/$APP_NAME.app"
ln -s /Applications "$DMG_SRC/Applications"

RW_DMG="$STAGE_DIR/$APP_NAME-rw.dmg"
hdiutil create -srcfolder "$DMG_SRC" -volname "$APP_NAME" \
  -fs HFS+ -format UDRW -ov "$RW_DMG" >/dev/null

MOUNTED_VOLUME=""
ATTACH_OUT="$(hdiutil attach "$RW_DMG" -readwrite -noverify)"
MOUNTED_VOLUME="$(printf '%s\n' "$ATTACH_OUT" | awk -F'\t' '$NF ~ /^\/Volumes\// {print $NF}' | tail -1)"
[ -n "$MOUNTED_VOLUME" ] && [ -d "$MOUNTED_VOLUME" ] || fail "DMG 挂载失败"
VOLUME_NAME="$(basename "$MOUNTED_VOLUME")"

# 卷图标：让挂载后的磁盘映像也显示应用图标
cp "$ICON_SOURCE" "$MOUNTED_VOLUME/.VolumeIcon.icns"
SetFile -a C "$MOUNTED_VOLUME" >/dev/null 2>&1 || warn "设置卷图标失败（SetFile 不可用），已跳过"

if [ "$DMG_LAYOUT" = "1" ]; then
  if osascript >/dev/null 2>&1 <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOLUME_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {240, 160, 800, 520}
    set theViewOptions to the icon view options of container window
    set arrangement of theViewOptions to not arranged
    set icon size of theViewOptions to 128
    set position of item "$APP_NAME.app" of container window to {170, 190}
    set position of item "Applications" of container window to {390, 190}
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT
  then
    log "已设置安装窗口布局（左：应用，右：Applications）"
  else
    warn "无法设置窗口布局：需在『系统设置 › 隐私与安全性 › 自动化』中允许终端控制 Finder。已跳过，不影响安装"
  fi
fi

# 可写卷挂载期间，Finder / HFS+ 可能给包内文件附加 FinderInfo、资源分叉等
# “detritus”，会导致 codesign --strict 校验失败；转换前清理并复验签名。
xattr -cr "$MOUNTED_VOLUME/$APP_NAME.app"
find "$MOUNTED_VOLUME/$APP_NAME.app" -name '.DS_Store' -delete
codesign --verify --deep --strict "$MOUNTED_VOLUME/$APP_NAME.app" \
  || fail "挂载卷上的应用签名校验失败（清理扩展属性后仍不通过）"

sync
hdiutil detach "$MOUNTED_VOLUME" >/dev/null
MOUNTED_VOLUME=""

OUT_DMG="$DIST_DIR/${APP_NAME}-${APP_VERSION}-${ARCH_LABEL}.dmg"
rm -f "$OUT_DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUT_DMG" >/dev/null
[ -f "$OUT_DMG" ] || fail "DMG 生成失败"

# ---------------------------------------------------------------------------
# 6. 挂载回读校验
# ---------------------------------------------------------------------------
log "校验产物"
hdiutil verify "$OUT_DMG" >/dev/null || fail "DMG 镜像校验失败"

mkdir -p "$VERIFY_MNT"
hdiutil attach "$OUT_DMG" -readonly -nobrowse -noverify -mountpoint "$VERIFY_MNT" >/dev/null
MOUNTED_VOLUME="$VERIFY_MNT"

MOUNTED_APP="$VERIFY_MNT/$APP_NAME.app"
[ -d "$MOUNTED_APP" ] || fail "DMG 内缺少 $APP_NAME.app"
[ -L "$VERIFY_MNT/Applications" ] || fail "DMG 内缺少 /Applications 软链（无法拖拽安装）"
[ -x "$MOUNTED_APP/Contents/MacOS/$APP_NAME" ] || fail "DMG 内可执行文件缺失或不可执行"
codesign --verify --deep --strict "$MOUNTED_APP" || fail "DMG 内应用签名校验失败"
for rel in "${RESOURCE_FILES[@]}"; do
  [ -f "$MOUNTED_APP/Contents/Resources/$rel" ] || fail "DMG 内资源缺失：$rel"
done
verify_icon "$MOUNTED_APP/Contents/Resources/AppIcon.icns" "DMG 内图标"

MOUNTED_ARCH="$(lipo -archs "$MOUNTED_APP/Contents/MacOS/$APP_NAME" | tr '\n' ' ')"
MOUNTED_VERSION="$(plutil -extract CFBundleShortVersionString raw "$MOUNTED_APP/Contents/Info.plist")"
GATEKEEPER="$(spctl -a -t open --context context:primary-signature "$MOUNTED_APP" 2>&1 || true)"
GATEKEEPER_LINE="$(printf '%s' "$GATEKEEPER" | tr '\n' ' ')"

hdiutil detach "$VERIFY_MNT" >/dev/null
MOUNTED_VOLUME=""

# ---------------------------------------------------------------------------
# 7. 结果
# ---------------------------------------------------------------------------
SIZE="$(du -h "$OUT_DMG" | awk '{print $1}')"
SHA="$(shasum -a 256 "$OUT_DMG" | awk '{print $1}')"

printf '\n'
log "完成"
printf '  文件      %s\n' "$OUT_DMG"
printf '  体积      %s\n' "$SIZE"
printf '  架构      %s\n' "$MOUNTED_ARCH"
printf '  版本      %s (build %s)\n' "$MOUNTED_VERSION" "$BUILD_NUMBER"
printf '  最低系统  macOS %s\n' "$MIN_SYSTEM_VERSION"
printf '  签名      %s\n' "$SIGN_LABEL"
printf '  资源      %s\n' "${RESOURCE_FILES[*]}"
printf '  SHA-256   %s\n' "$SHA"
if [ "$SIGN_LABEL" = "ad-hoc" ]; then
  printf '\n'
  warn "ad-hoc 签名无法通过 Gatekeeper 公证：分发到其他 Mac 时，首次打开需右键『打开』，"
  warn "或执行 xattr -dr com.apple.quarantine \"/Applications/$APP_NAME.app\"。"
  warn "正式对外分发请使用 Developer ID 证书并公证：SIGN_IDENTITY=\"Developer ID Application: ...\" $0"
elif [ "$IS_LOCAL_SIGN" = "1" ]; then
  printf '\n'
  warn "本地自签名证书（非 Developer ID 公证）：本机可保持稳定签名身份，分发到其他 Mac 首次打开仍需信任或右键『打开』。"
  warn "正式对外分发请使用 Developer ID 证书并公证：SIGN_IDENTITY=\"Developer ID Application: ...\" $0"
else
  printf '  Gatekeeper %s\n' "$GATEKEEPER_LINE"
fi
