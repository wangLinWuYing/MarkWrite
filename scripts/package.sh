#!/bin/bash
# Package only the exact bundle that passed the regression suite.
set -euo pipefail
cd "$(dirname "$0")/.."
app=源码/app/dist/MarkWrite.app
plist="$app/Contents/Info.plist"
cmp 源码/app/Packaging/Info.plist "$plist"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist")"
python3 scripts/version.py --tag "v$version"
arch="$(lipo -archs "$app/Contents/MacOS/MarkWrite")"
case "$arch" in
  "arm64 x86_64"|"x86_64 arm64") arch=universal ;;
  arm64|x86_64) ;;
  *) echo "不支持的构建架构 $arch" >&2; exit 1 ;;
esac
if [ "${MW_UNIVERSAL:-0}" = "1" ] && [ "$arch" != universal ]; then
  echo "通用包应包含 arm64 和 x86_64，实际为 $arch" >&2
  exit 1
fi
codesign --verify --deep --strict "$app"
for asset in katex.inlined.css katex.min.js mermaid.min.js; do
  test -s "$app/Contents/Resources/mw-assets/$asset"
done

out="$PWD/dist/v$version"
mkdir -p "$out"
staging="$(mktemp -d "$PWD/dist/.package.XXXXXXXX")"
trap 'rm -r "$staging"' EXIT
name="MarkWrite-v$version-$arch"
mkdir "$staging/image"
ditto "$app" "$staging/image/MarkWrite.app"
ln -s /Applications "$staging/image/Applications"
ditto -c -k --keepParent "$app" "$staging/$name.zip"
unzip -tq "$staging/$name.zip"
ditto -x -k "$staging/$name.zip" "$staging/check"
codesign --verify --deep --strict "$staging/check/MarkWrite.app"
hdiutil create -quiet -volname "MarkWrite $version" -srcfolder "$staging/image" -fs HFS+ -format UDZO "$staging/$name.dmg"
hdiutil verify -quiet "$staging/$name.dmg"
(
  cd "$staging"
  shasum -a 256 "$name.dmg" "$name.zip" > SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
  mv "$name.dmg" "$name.zip" SHA256SUMS.txt "$out/"
)
echo "已验证安装包 $out"
