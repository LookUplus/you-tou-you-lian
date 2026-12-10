#!/bin/bash
set -euo pipefail
YELLOWPAGE_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$YELLOWPAGE_ROOT"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --universal ) ]]; then
    printf '用法：bash scripts/build-app.sh [--universal]\n' >&2
    exit 2
fi

YELLOWPAGE_XCODE="${DEVELOPER_DIR:-$(xcode-select -p)}"
if [[ -d "$YELLOWPAGE_XCODE/Contents/Developer" ]]; then
    YELLOWPAGE_XCODE="$YELLOWPAGE_XCODE/Contents/Developer"
fi
if [[ ! -x "$YELLOWPAGE_XCODE/usr/bin/actool" ]]; then
    YELLOWPAGE_XCODE=/Applications/Xcode.app/Contents/Developer
fi
if [[ -z "${DEVELOPER_DIR:-}" && -x "$YELLOWPAGE_XCODE/usr/bin/actool" ]]; then
    export DEVELOPER_DIR="$YELLOWPAGE_XCODE"
fi

YELLOWPAGE_BUILD_OPTIONS=(-c release --disable-sandbox)
if [[ "${1:-}" == --universal ]]; then
    if [[ ! -x "$YELLOWPAGE_XCODE/usr/bin/actool" ]]; then
        printf '构建通用版需要完整 Xcode。请安装 Xcode，或用 DEVELOPER_DIR 指定位置。\n' >&2
        exit 1
    fi
    # Use Xcode's Swift compatibility libraries for both architectures.
    export DEVELOPER_DIR="$YELLOWPAGE_XCODE"
    YELLOWPAGE_BUILD_OPTIONS+=(--arch arm64 --arch x86_64)
fi
swift build "${YELLOWPAGE_BUILD_OPTIONS[@]}" --product YellowPageApp
YELLOWPAGE_BIN="$(swift build "${YELLOWPAGE_BUILD_OPTIONS[@]}" --show-bin-path)/YellowPageApp"
if [[ "${1:-}" == --universal ]]; then
    YELLOWPAGE_ARCHS="$(xcrun lipo -archs "$YELLOWPAGE_BIN")"
    if [[ "$YELLOWPAGE_ARCHS" != "x86_64 arm64" && "$YELLOWPAGE_ARCHS" != "arm64 x86_64" ]]; then
        printf '通用版需要 arm64 和 x86_64，当前构建为 %s。\n' "$YELLOWPAGE_ARCHS" >&2
        exit 1
    fi
fi
YELLOWPAGE_APP="$YELLOWPAGE_ROOT/dist/有头有脸.app"
# Build and sign in the system temporary directory. Synced folders can attach
# Finder metadata to generated bundles before codesign runs.
YELLOWPAGE_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/yellowpage-bundle.XXXXXXXX")"
trap 'rm -rf "$YELLOWPAGE_STAGE"' EXIT
YELLOWPAGE_BUILD="$YELLOWPAGE_STAGE/有头有脸.app"
YELLOWPAGE_RESOURCES="$YELLOWPAGE_BUILD/Contents/Resources"
YELLOWPAGE_PLIST="$YELLOWPAGE_BUILD/Contents/Info.plist"
mkdir -p "$YELLOWPAGE_BUILD/Contents/MacOS" "$YELLOWPAGE_RESOURCES"
cp "$YELLOWPAGE_BIN" "$YELLOWPAGE_BUILD/Contents/MacOS/YellowPageApp"
cp App/Info.plist "$YELLOWPAGE_PLIST"

YELLOWPAGE_ICONSET="$YELLOWPAGE_STAGE/AppIcon.iconset"
mkdir -p "$YELLOWPAGE_ICONSET"
for YELLOWPAGE_SIZE in 16 32 128 256 512; do
    sips -s format png -z "$YELLOWPAGE_SIZE" "$YELLOWPAGE_SIZE" App/Resources/AppIcon.png --out "$YELLOWPAGE_ICONSET/icon_${YELLOWPAGE_SIZE}x${YELLOWPAGE_SIZE}.png" >/dev/null
    YELLOWPAGE_RETINA=$((YELLOWPAGE_SIZE * 2))
    sips -s format png -z "$YELLOWPAGE_RETINA" "$YELLOWPAGE_RETINA" App/Resources/AppIcon.png --out "$YELLOWPAGE_ICONSET/icon_${YELLOWPAGE_SIZE}x${YELLOWPAGE_SIZE}@2x.png" >/dev/null
done
iconutil -c icns "$YELLOWPAGE_ICONSET" -o "$YELLOWPAGE_RESOURCES/AppIcon.icns"
cp App/Resources/AppIcon.png "$YELLOWPAGE_RESOURCES/AppIcon-light.png"
cp App/Resources/AppIcon-dark.png "$YELLOWPAGE_RESOURCES/AppIcon-dark.png"

# Use the standalone macOS icon when the full Xcode toolchain is available.
if [[ -x "$YELLOWPAGE_XCODE/usr/bin/actool" ]]; then
    YELLOWPAGE_SDK="$(DEVELOPER_DIR="$YELLOWPAGE_XCODE" xcrun --sdk macosx --show-sdk-version)"
    if [[ "${YELLOWPAGE_SDK%%.*}" -ge 26 ]]; then
        DEVELOPER_DIR="$YELLOWPAGE_XCODE" xcrun actool --compile "$YELLOWPAGE_RESOURCES" \
            --platform macosx --minimum-deployment-target 13.0 --target-device mac --app-icon YellowPageIcon \
            --output-partial-info-plist "$YELLOWPAGE_STAGE/icon.plist" "$YELLOWPAGE_ROOT/App/YellowPageIcon.icon"
        test -s "$YELLOWPAGE_RESOURCES/Assets.car"
        YELLOWPAGE_ICON_FILE="$(plutil -extract CFBundleIconFile raw "$YELLOWPAGE_STAGE/icon.plist")"
        YELLOWPAGE_ICON_NAME="$(plutil -extract CFBundleIconName raw "$YELLOWPAGE_STAGE/icon.plist")"
        test -s "$YELLOWPAGE_RESOURCES/$YELLOWPAGE_ICON_FILE.icns"
        plutil -replace CFBundleIconFile -string "$YELLOWPAGE_ICON_FILE" "$YELLOWPAGE_PLIST"
        plutil -insert CFBundleIconName -string "$YELLOWPAGE_ICON_NAME" "$YELLOWPAGE_PLIST"
        rm "$YELLOWPAGE_RESOURCES/AppIcon.icns"
    fi
fi

codesign --force --sign - "$YELLOWPAGE_BUILD"
codesign --verify --deep --strict --all-architectures "$YELLOWPAGE_BUILD"
mkdir -p "$YELLOWPAGE_ROOT/dist"
if [[ -e "$YELLOWPAGE_APP" ]]; then
    mv "$YELLOWPAGE_APP" "$YELLOWPAGE_STAGE/previous.app"
fi
if ! mv "$YELLOWPAGE_BUILD" "$YELLOWPAGE_APP"; then
    if [[ -e "$YELLOWPAGE_STAGE/previous.app" ]]; then mv "$YELLOWPAGE_STAGE/previous.app" "$YELLOWPAGE_APP"; fi
    exit 1
fi
printf '已生成图形版：%s\n' "$YELLOWPAGE_APP"
