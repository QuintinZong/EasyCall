#!/usr/bin/env bash
# 构建 macOS 教师端: dist-mac/EasyCall 教师端.app + dmg(首次安装) + zip(在线更新用)
# 实际编译由仓库根目录的 CMakeLists.txt 完成, 本脚本负责架构选择、签名与打包。
#
# 用法: scripts/build_mac.sh            # 默认 arm64 (M 系列芯片)
#       ARCH=x86_64 scripts/build_mac.sh   # Intel
#       ARCH=universal scripts/build_mac.sh
#
# 依赖: Xcode Command Line Tools (xcode-select --install) + CMake 3.21+, 无需第三方库(使用系统 libcurl)
# 签名: 默认 ad-hoc 签名(Apple 芯片上的程序必须至少有它);
#       设置 MAC_SIGN_IDENTITY="Developer ID Application: ..." 时改用正式证书签名。
set -euo pipefail
cd "$(dirname "$0")/.."

ARCH="${ARCH:-arm64}"
VERSION="$(grep -oE 'EC_VERSION = L"[^"]+"' src/ec_update.h | sed -E 's/.*L"([^"]+)"/\1/')"
[ -n "$VERSION" ] || { echo "无法从 src/ec_update.h 读取 EC_VERSION" >&2; exit 1; }

case "$ARCH" in
  arm64|x86_64) CMAKE_ARCH="$ARCH" ;;
  universal)    CMAKE_ARCH="arm64;x86_64" ;;
  *) echo "未知 ARCH: $ARCH" >&2; exit 1 ;;
esac

APP_NAME="EasyCall 教师端"
OUT=dist-mac
APP="$OUT/$APP_NAME.app"
BUILT_APP="$OUT/EasyCall-Teacher.app"
BUILD=build-mac
rm -rf "$OUT" "$BUILD"

echo "==> 配置 EasyCall-Teacher v$VERSION ($ARCH)"
cmake -S . -B "$BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES="$CMAKE_ARCH" \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=11.0 \
  -DEC_MAC_ARCH="$ARCH" \
  -DEC_MAC_OUTPUT_DIR="$PWD/$OUT"

echo "==> 编译 EasyCall-Teacher v$VERSION ($ARCH)"
cmake --build "$BUILD" --parallel

[ -d "$BUILT_APP" ] || { echo "构建产物不存在: $BUILT_APP" >&2; exit 1; }
# CMake 使用固定的英文 App 名, 这里改成面向用户的中文名(Info.plist 里已声明可执行文件名)
mv "$BUILT_APP" "$APP"

echo "==> 签名"
if [ -n "${MAC_SIGN_IDENTITY:-}" ]; then
  codesign --force --options runtime --timestamp -s "$MAC_SIGN_IDENTITY" "$APP"
else
  codesign --force -s - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
for cpu in ${CMAKE_ARCH//;/ }; do
  lipo -verify_arch "$cpu" "$APP/Contents/MacOS/EasyCall-Teacher"
done
for key in CFBundleShortVersionString CFBundleVersion; do
  actual="$(/usr/libexec/PlistBuddy -c "Print :$key" "$APP/Contents/Info.plist")"
  [[ "$actual" == "$VERSION" ]] || { echo "$key=$actual, expected $VERSION" >&2; exit 1; }
done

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
