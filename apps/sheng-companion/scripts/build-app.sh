#!/bin/sh
# 在 macOS 上把 SwiftPM 可执行文件打成未签名的 .app 和 zip。
# 用法：sh scripts/build-app.sh [debug|release] [--universal]
set -eu

cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
ARCH_FLAGS="--arch arm64"
if [ "${2:-}" = "--universal" ]; then
    ARCH_FLAGS="--arch arm64 --arch x86_64"
fi

echo "==> swift build -c $CONFIG $ARCH_FLAGS"
# shellcheck disable=SC2086
swift build -c "$CONFIG" $ARCH_FLAGS --product ShengCompanion

# shellcheck disable=SC2086
BIN_DIR="$(swift build -c "$CONFIG" $ARCH_FLAGS --show-bin-path 2>/dev/null || true)"
if [ -z "$BIN_DIR" ] || [ ! -x "$BIN_DIR/ShengCompanion" ]; then
    BIN_DIR="$(find .build -type d -name "$CONFIG" -path '*arm64*' | head -n 1 || true)"
fi
if [ -z "$BIN_DIR" ] || [ ! -x "$BIN_DIR/ShengCompanion" ]; then
    echo "找不到编译产物（期望在 $BIN_DIR/ShengCompanion）" >&2
    exit 1
fi
echo "==> bin: $BIN_DIR"

APP="build/ShengCompanion.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/ShengCompanion" "$APP/Contents/MacOS/ShengCompanion"
cp packaging/Info.plist "$APP/Contents/Info.plist"
# 直接把网页复制到 Contents/Resources/index.html，应用优先从这里读取，不依赖 Bundle.module 查找。
cp Sources/ShengCompanionKit/Resources/index.html "$APP/Contents/Resources/index.html"

# SwiftPM 的资源 bundle（含 Resources/index.html）必须放进 Contents/Resources，Bundle.module 才能找到。
BUNDLE_COUNT=0
for bundle in "$BIN_DIR"/*.bundle; do
    if [ -d "$bundle" ]; then
        cp -R "$bundle" "$APP/Contents/Resources/"
        BUNDLE_COUNT=$((BUNDLE_COUNT + 1))
    fi
done
if [ "$BUNDLE_COUNT" -eq 0 ]; then
    BUNDLE_PATH="$(find .build -type d -name '*.bundle' | head -n 1 || true)"
    if [ -n "$BUNDLE_PATH" ]; then
        cp -R "$BUNDLE_PATH" "$APP/Contents/Resources/"
        BUNDLE_COUNT=1
    fi
fi
if ! find "$APP/Contents/Resources" -type f -path '*Resources/index.html' | grep -q .; then
    echo "警告：没有找到资源 bundle 中的 Resources/index.html；应用会退回内置简易页面。" >&2
fi

# 未签名应用：做一次 ad-hoc 签名，避免 Apple Silicon 直接报“已损坏”。
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "==> 架构：$(lipo -archs "$APP/Contents/MacOS/ShengCompanion" 2>/dev/null || echo unknown)"
echo "==> 版本：$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo unknown)"

ZIP="build/ShengCompanion-macos-arm64.zip"
if [ "${2:-}" = "--universal" ]; then
    ZIP="build/ShengCompanion-macos-universal.zip"
fi
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "==> 产物：$APP"
echo "==> 压缩包：$ZIP"