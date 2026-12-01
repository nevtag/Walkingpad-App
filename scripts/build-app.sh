#!/bin/zsh

set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
DIST_DIR="$PROJECT_DIR/dist"
APP_NAME="WalkingPad SF-2310.app"
APP_DIR="$DIST_DIR/$APP_NAME"

cd "$PROJECT_DIR"

export CLANG_MODULE_CACHE_PATH="$PROJECT_DIR/.build/clang-module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PROJECT_DIR/.build/swiftpm-module-cache"

mkdir -p "$DIST_DIR"
# Stage on the destination volume. Keep the current app until the replacement
# has both architectures, all its resources and a verified signature.
STAGE_DIR="$(mktemp -d "$DIST_DIR/.walkingpad-build.XXXXXXXX")"
STAGED_APP="$STAGE_DIR/$APP_NAME"
CONTENTS_DIR="$STAGED_APP/Contents"
BACKUP_APP="$STAGE_DIR/previous.app"
cleanup() {
    if [[ -e "$BACKUP_APP" && ! -e "$APP_DIR" ]]; then
        mv "$BACKUP_APP" "$APP_DIR" || return 1
    fi
    if [[ "$STAGE_DIR" == "$DIST_DIR"/.walkingpad-build.???????? && -d "$STAGE_DIR" && ! -L "$STAGE_DIR" ]]; then
        find "$STAGE_DIR" -depth -delete
    fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

typeset -a slices
typeset -a build_args
RESOURCE_BUNDLE=""
for cpu in arm64 x86_64; do
    build_args=(--disable-sandbox -c release --jobs 2 --triple "${cpu}-apple-macosx14.0" -Xswiftc -gnone)
    swift build "${build_args[@]}" --product WalkingPadMac
    bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
    xcrun lipo "$bin_dir/WalkingPadMac" -verify_arch "$cpu"
    slices+=("$bin_dir/WalkingPadMac")
    if [[ -z "$RESOURCE_BUNDLE" ]]; then
        RESOURCE_BUNDLE="$bin_dir/WalkingPadMac_WalkingPadCore.bundle"
    fi
done

mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
EXECUTABLE="$CONTENTS_DIR/MacOS/WalkingPadMac"
xcrun lipo -create "${slices[@]}" -output "$EXECUTABLE"
xcrun strip -S -x "$EXECUTABLE"
chmod 755 "$EXECUTABLE"
xcrun lipo "$EXECUTABLE" -verify_arch arm64 x86_64
cp "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$PROJECT_DIR/Resources/AppIcon.iconset/icon_512x512.png" "$CONTENTS_DIR/Resources/AppIcon.png"

# Keep the SwiftPM localization bundle inside the installed application.
ditto "$RESOURCE_BUNDLE" "$CONTENTS_DIR/Resources/WalkingPadMac_WalkingPadCore.bundle"
for language in en de fr es pt ru zh-Hans; do
    mkdir -p "$CONTENTS_DIR/Resources/$language.lproj"
    cp "$PROJECT_DIR/Resources/$language.lproj/InfoPlist.strings" \
        "$CONTENTS_DIR/Resources/$language.lproj/InfoPlist.strings"
done

xcrun actool "$PROJECT_DIR/Resources/Assets.xcassets" \
    --compile "$CONTENTS_DIR/Resources" \
    --platform macosx \
    --minimum-deployment-target 14.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$STAGE_DIR/AppIcon-Info.plist" \
    --warnings \
    --notices

codesign --force --sign - "$STAGED_APP"
codesign --verify --deep --strict --all-architectures "$STAGED_APP"

if [[ -L "$APP_DIR" || ( -e "$APP_DIR" && ! -d "$APP_DIR" ) ]]; then
    print -u2 -- "Refusing to replace a non-bundle destination: $APP_DIR"
    exit 1
fi
if [[ -d "$APP_DIR" ]]; then
    if [[ "$(plutil -extract CFBundleExecutable raw "$APP_DIR/Contents/Info.plist")" != "WalkingPadMac" ]]; then
        print -u2 -- "Refusing to replace an unrelated bundle: $APP_DIR"
        exit 1
    fi
    mv "$APP_DIR" "$BACKUP_APP"
fi
mv "$STAGED_APP" "$APP_DIR"

echo "$APP_DIR"
