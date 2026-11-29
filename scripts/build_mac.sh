#!/usr/bin/env bash
# 构建 macOS 教师端: dist-mac/EasyCall 教师端.app + dmg(首次安装) + zip(在线更新用)
#
# 用法: scripts/build_mac.sh            # 默认 arm64 (M 系列芯片)
#       ARCH=x86_64 scripts/build_mac.sh   # Intel
#       ARCH=universal scripts/build_mac.sh
#
# 依赖: Xcode Command Line Tools (xcode-select --install), 无需第三方库(使用系统 libcurl)
# 签名: 默认 ad-hoc 签名(Apple 芯片上的程序必须至少有它);
#       设置 MAC_SIGN_IDENTITY="Developer ID Application: ..." 时改用正式证书签名。
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="${ARCH:-arm64}"
VERSION="$(grep -oE 'EC_VERSION = L"[^"]+"' src/ec_update.h | sed -E 's/.*L"([^"]+)"/\1/')"
[ -n "$VERSION" ] || { echo "无法从 src/ec_update.h 读取 EC_VERSION" >&2; exit 1; }

case "$ARCH" in
  arm64|x86_64) ARCH_FLAGS=(-arch "$ARCH") ;;
  universal)    ARCH_FLAGS=(-arch arm64 -arch x86_64) ;;
  *) echo "未知 ARCH: $ARCH" >&2; exit 1 ;;
esac

APP_NAME="EasyCall 教师端"
OUT=dist-mac
APP="$OUT/$APP_NAME.app"
BUILD=build-mac
rm -rf "$OUT" "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BUILD"

echo "==> 编译 EasyCall-Teacher v$VERSION ($ARCH)"
COMMON=(-O2 -Wall -mmacosx-version-min=11.0 "${ARCH_FLAGS[@]}"
        -DEC_VERSION_STR="\"$VERSION\"" -DEC_MAC_ARCH="\"$ARCH\"")
clang++ -std=c++17 "${COMMON[@]}" -c src/mac/ec_core.cpp -o "$BUILD/ec_core.o"
clang++ -std=c++17 "${COMMON[@]}" -c src/ec_xlsx.cpp -o "$BUILD/ec_xlsx.o"
clang++ -std=c++17 -fobjc-arc "${COMMON[@]}" -c src/mac/teacher_mac.mm -o "$BUILD/teacher_mac.o"
clang++ "${ARCH_FLAGS[@]}" -mmacosx-version-min=11.0 "$BUILD/ec_core.o" "$BUILD/ec_xlsx.o" "$BUILD/teacher_mac.o" \
  -framework Cocoa -lcurl -liconv \
  -o "$APP/Contents/MacOS/EasyCall-Teacher"

echo "==> 生成 Info.plist / 图标"
sed "s/@VERSION@/$VERSION/g" src/mac/Info.plist.in > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

ICON_PNG=icon/Teacher.png   # 256x256, 由 Teacher.ico 内嵌的 PNG 导出
ICONSET="$BUILD/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICON_PNG" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d "$ICON_PNG" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> 签名"
if [ -n "${MAC_SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp -s "$MAC_SIGN_IDENTITY" "$APP"
else
  codesign --force -s - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
lipo -info "$APP/Contents/MacOS/EasyCall-Teacher"

echo "==> 打包 zip(在线更新用, 资产名固定, 不带版本号)"
ZIP="$OUT/EasyCall-Teacher-macOS-$ARCH.zip"
# ditto 会保留签名与扩展属性; --keepParent 让 zip 里是 xxx.app 目录
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "==> 打包 dmg(首次安装用)"
DMG="$OUT/EasyCall-Teacher-v$VERSION-macOS-$ARCH.dmg"
STAGE="$BUILD/dmg"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "EasyCall 教师端 $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
if [ -n "${MAC_SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp -s "$MAC_SIGN_IDENTITY" "$DMG"
fi

echo "==> 完成"
ls -l "$OUT"
