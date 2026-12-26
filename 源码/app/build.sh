#!/bin/bash
# MarkWrite — 一键构建脚本（v5，修正 Vendor 路径 + 版本号）
# 产出：dist/MarkWrite.app（ad-hoc 签名） + build-selftest.log
# 可以在 源码/app/ 里直接跑：会自动到上一级找 Vendor/ 和旧版目录里的 Packaging 资源。
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="MarkWrite"
EXECUTABLE="MarkWrite"
DIST_DIR="dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"

# ── 资源定位：优先本目录，其次上一级（源码/） ──────────────────
find_up() {  # $1 = 相对路径
  for base in "." ".."; do
    if [ -e "$base/$1" ]; then echo "$base/$1"; return 0; fi
  done
  return 1
}

VENDOR_DIR="$(find_up Vendor || true)"
PACKAGING_DIR="$(find_up Packaging || true)"
ICON="$(find_up Packaging/AppIcon.icns || find_up ../Packaging/AppIcon.icns || true)"

if [ -z "$PACKAGING_DIR" ] || [ ! -f "$PACKAGING_DIR/Info.plist" ]; then
  echo "✗ 找不到 Packaging/Info.plist"; exit 1
fi

echo "▸ 源目录 : $(pwd)"
echo "▸ 资源   : Vendor=${VENDOR_DIR:-<无>}  Packaging=${PACKAGING_DIR}"

echo "▸ [1/5] 编译（release）…"
BUILD_ARGS=(-c release)
if [ "${MW_UNIVERSAL:-0}" = "1" ]; then
  BUILD_ARGS+=(--arch arm64 --arch x86_64)
fi
swift build "${BUILD_ARGS[@]}" -Xswiftc -warnings-as-errors

BIN_PATH="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/$EXECUTABLE"
if [ ! -x "$BIN_PATH" ]; then
  echo "✗ 未找到编译产物：$BIN_PATH"
  exit 1
fi

echo "▸ [2/5] 组装应用包…"
mkdir -p "$DIST_DIR"
# 在临时目录组装，避免打包旧版遗留的文件。
STAGE="$(mktemp -d "$DIST_DIR/.build.XXXXXXXX")"
trap 'rm -r "$STAGE"' EXIT
FINAL_BUNDLE="$APP_BUNDLE"
APP_BUNDLE="$STAGE/$APP_NAME.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXECUTABLE"
cp "$PACKAGING_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"
if [ -n "$ICON" ] && [ -f "$ICON" ]; then
  cp "$ICON" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
  echo "  图标：$ICON"
fi

echo "▸ [3/5] 打包离线渲染资源（mw-assets）…"
if [ -n "$VENDOR_DIR" ] && [ -d "$VENDOR_DIR/mw-assets" ]; then
  mkdir -p "$APP_BUNDLE/Contents/Resources/mw-assets"
  cp -R "$VENDOR_DIR/mw-assets/." "$APP_BUNDLE/Contents/Resources/mw-assets/"
  echo "  mw-assets 已入包：$(ls "$VENDOR_DIR/mw-assets" | tr '\n' ' ')"
else
  echo "  ✗ 未找到 Vendor/mw-assets —— 这个包会缺失 KaTeX / Mermaid"
  exit 1
fi

echo "▸ [4/5] 校验 Info.plist…"
plutil -lint "$APP_BUNDLE/Contents/Info.plist" > /dev/null
echo "  Info.plist 格式正确（版本 $(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist") build $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP_BUNDLE/Contents/Info.plist")）"

echo "▸ [5/5] 代码签名（ad-hoc）…"
codesign --force --sign - "$APP_BUNDLE"
codesign --verify --strict "$APP_BUNDLE"

echo ""
if [ -e "$FINAL_BUNDLE" ]; then mv "$FINAL_BUNDLE" "$STAGE/previous.app"; fi
if ! mv "$APP_BUNDLE" "$FINAL_BUNDLE"; then
  if [ -d "$STAGE/previous.app" ]; then mv "$STAGE/previous.app" "$FINAL_BUNDLE"; fi
  exit 1
fi
echo "✅ 构建完成：$(pwd)/$FINAL_BUNDLE"
