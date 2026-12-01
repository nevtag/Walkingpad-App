#!/bin/zsh

set -euo pipefail

project_dir="${0:A:h:h}"
dist_dir="$project_dir/dist"
app_name="WalkingPad SF-2310.app"
app_dir="$dist_dir/$app_name"

if (( $# == 0 )); then
    "$project_dir/scripts/build-app.sh"
elif (( $# != 1 )) || [[ "$1" != "--from-built-app" ]]; then
    print -u2 "Usage: ${0:t} [--from-built-app]"
    exit 2
fi

info="$app_dir/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
app_id="$(plutil -extract CFBundleIdentifier raw "$info")"
executable="$(plutil -extract CFBundleExecutable raw "$info")"
minimum_os="$(plutil -extract LSMinimumSystemVersion raw "$info")"
if [[ -z "$version" || "$version" == *[^0-9.]* ]]; then
    print -u2 "Invalid app version for a package filename: $version"
    exit 1
fi
lipo "$app_dir/Contents/MacOS/$executable" -verify_arch arm64 x86_64
codesign --verify --deep --strict --all-architectures "$app_dir"

# Stage exactly this app. Publish the .pkg only after productbuild succeeds.
work_dir="$(mktemp -d "$dist_dir/.installer.XXXXXXXX")"
trap 'rm -rf -- "$work_dir"' EXIT
mkdir "$work_dir/payload"
ditto --norsrc "$app_dir" "$work_dir/payload/$app_name"
pkgbuild --analyze --root "$work_dir/payload" "$work_dir/components.plist"
# This root has exactly one top-level bundle. Do not follow a moved copy
# (including the developer's dist/ app) when installing an update.
[[ "$(plutil -extract 0.RootRelativeBundlePath raw "$work_dir/components.plist")" == "$app_name" ]]
plutil -replace 0.BundleIsRelocatable -bool NO "$work_dir/components.plist"
pkgbuild --root "$work_dir/payload" --install-location /Applications \
    --component-plist "$work_dir/components.plist" --identifier "$app_id.pkg" \
    --version "$version" --ownership recommended "$work_dir/WalkingPadComponent.pkg"

requirements="$work_dir/requirements.plist"
plutil -create xml1 "$requirements"
plutil -insert arch -json '["arm64","x86_64"]' "$requirements"
plutil -insert os -array "$requirements"
plutil -insert os.0 -string "$minimum_os" "$requirements"
productbuild --synthesize --product "$requirements" \
    --package "$work_dir/WalkingPadComponent.pkg" "$work_dir/Distribution"
package_name="WalkingPad-SF-2310-${version}-universal.pkg"
productbuild --distribution "$work_dir/Distribution" --package-path "$work_dir" \
    "$work_dir/$package_name"
mv -f "$work_dir/$package_name" "$dist_dir/$package_name"
print -r -- "$dist_dir/$package_name"
