#!/bin/bash
# Use --preview for local packaging, or --release to sign. Never upload by default.
set -euo pipefail
umask 022
mode="${1:?--preview or --release}"
app="${2:?absolute path of the portable .app}"
out="${3:?new absolute .pkg path}"
[[ "$app" = /* && "$out" = /*.pkg && ! -e "$out" && ! -L "$out" ]]
[[ "$mode" = --preview || "$mode" = --release ]]
name='KEEP MOVING AND CODE ON.app'
[[ "${app##*/}" = "$name" ]]
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
work="$(mktemp -d "${TMPDIR:-/private/tmp}/MovingPackage.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
codesign --verify --deep --strict "$app"
info="$app/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw -o - "$info")" = local.yongza.HotspotSwitch ]]
[[ -x "$app/Contents/Resources/Python/bin/python3" && -d "$app/Contents/Frameworks/Sparkle.framework" ]]
build="$(plutil -extract CFBundleVersion raw -o - "$info")"
[[ "$build" =~ ^[0-9]+$ ]]
minimum="$(plutil -extract LSMinimumSystemVersion raw -o - "$info")"
[[ "$minimum" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
requirements="$work/requirements.plist"
plutil -create xml1 "$requirements"
plutil -insert arch -json '["arm64"]' "$requirements"
plutil -insert os -json "[\"$minimum\"]" "$requirements"
sign=()
resources="$app/Contents/Resources/Power"
verify_installer() {
    pkgutil --check-signature "$1" |
        grep -E "^[[:space:]]*1[.][[:space:]]+Developer ID Installer: .+ \($team\)[[:space:]]*$"
}
if [[ "$mode" = --release ]]; then
    : "${HOTSPOT_INSTALLER_ID:?Developer ID Installer required}"
    [[ "$minimum" = 26.0 ]]
    [[ "$(plutil -extract SURequireSignedFeed raw -o - "$info")" = true ]]
    [[ "$(plutil -extract SUFeedURL raw -o - "$info")" = https://* ]]
    codesign -dv --verbose=4 "$app" 2>&1 | grep '^Authority=Developer ID Application:'
    codesign -dv --verbose=4 "$app" 2>&1 | grep '^Timestamp='
    team="$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [[ "$team" =~ ^[A-Z0-9]{10}$ ]]
    for package in "$resources/"*.pkg; do verify_installer "$package"; done
    sign=(--sign "$HOTSPOT_INSTALLER_ID" --timestamp)
fi
# Use the identical, verified service package for first installs and updates.
pkgutil --expand-full "$resources/HotspotSwitch-Power.pkg" "$work/power"
scripts="$work/power/Scripts"
[[ "$(cat "$scripts/action")" = install ]]
cmp "$scripts/helper.sha256" "$resources/helper.sha256"
cmp "$scripts/postinstall" "$repo/LidGuard/postinstall"
mv "$scripts/postinstall" "$scripts/service"
printf '%s\n' "$minimum" > "$scripts/minimum-system-version"
ditto -c -k --norsrc --keepParent "$app" "$scripts/Application.zip"
printf '%s\n' "$build" > "$scripts/expected-build"
printf '%s\n' "${team:-preview}" > "$scripts/expected-team"
clang -Wall -Wextra -Werror -mmacosx-version-min=14.0 -O2 "$repo/release/stage-app.c" -o "$scripts/stage-app"
if [[ "$mode" = --release ]]; then
    : "${HOTSPOT_SIGN_ID:?Developer ID Application required}"
    codesign --force --options runtime --timestamp --sign "$HOTSPOT_SIGN_ID" "$scripts/stage-app"
    codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$scripts/stage-app"
fi
cp "$repo/release/install-app.sh" "$scripts/postinstall"
chmod 755 "$scripts/postinstall"
/bin/sh -n "$scripts/postinstall"
pkgbuild --nopayload --scripts "$scripts" --identifier local.yongza.HotspotSwitch.distribution \
    --version "$build" ${sign[@]+"${sign[@]}"} "$work/component.pkg"
productbuild --product "$requirements" --package "$work/component.pkg" ${sign[@]+"${sign[@]}"} "$work/installer.pkg"
pkgutil --expand-full "$work/installer.pkg" "$work/check"
grep -q 'hostArchitectures="arm64"' "$work/check/Distribution"
grep -Fq "os-version min=\"$minimum\"" "$work/check/Distribution"
payload=$(find "$work/check" -name Application.zip -print -quit)
for file in Application.zip postinstall service stage-app expected-build expected-team minimum-system-version; do
    cmp "$scripts/$file" "${payload%/*}/$file"
done
ditto -x -k "$payload" "$work/unpack"
codesign --verify --deep --strict "$work/unpack/$name"
if [[ "$mode" = --release ]]; then
    verify_installer "$work/installer.pkg"
    if [[ -n "${KMC_NOTARY_PROFILE:-}" ]]; then
        xcrun notarytool submit "$work/installer.pkg" --keychain-profile "$KMC_NOTARY_PROFILE" --wait
        xcrun stapler staple "$work/installer.pkg"
        xcrun stapler validate "$work/installer.pkg"
        spctl --assess --type install --verbose=2 "$work/installer.pkg"
    fi
fi
install -m 644 "$work/installer.pkg" "$out"
shasum -a 256 "$out"
