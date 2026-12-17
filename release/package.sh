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
cat > "$scripts/postinstall" <<'INSTALL'
#!/bin/sh
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
[ "$(id -u)" = 0 ] && [ "$3" = / ] || exit 1
src=$(cd -P "$(dirname "$0")" && pwd -P)
# Keep direct component installs subject to the same host checks as Installer.
[ "$(uname -m)" = arm64 ] || exit 1
minimum=$(cat "$src/minimum-system-version")
current=$(sw_vers -productVersion)
awk -v actual="$current" -v minimum="$minimum" 'BEGIN {
    split(actual, a, "[.]"); split(minimum, m, "[.]")
    for (i = 1; i <= 3; ++i) {
        if (a[i] + 0 < m[i] + 0) exit 1
        if (a[i] + 0 > m[i] + 0) exit 0
    }
}'
name='KEEP MOVING AND CODE ON.app'
app="/Applications/$name"
[ -d /Applications ] && [ ! -L /Applications ] && [ ! -L "$app" ] || exit 1
if pgrep -f '^/.*KEEP MOVING AND CODE ON\.app/Contents/MacOS/KEEP MOVING AND CODE ON( |$)' >/dev/null; then
    echo 'Quit KEEP MOVING AND CODE ON before installation.' >&2
    exit 1
fi
# Stage privately on the destination volume. Revalidate the app after extraction.
stage=$(mktemp -d '/Applications/.MovingInstall.XXXXXXXX')
moved=no
placed=no
finish() {
    result=$?
    trap - EXIT HUP INT TERM
    if [ "$result" -ne 0 ]; then
        if [ "$placed" = yes ]; then mv "$app" "$stage/rejected"; fi
        if [ "$moved" = yes ]; then mv "$stage/prior" "$app"; fi
    fi
    rm -rf "$stage"
    exit "$result"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
ditto -x -k "$src/Application.zip" "$stage"
next="$stage/$name"
codesign --verify --strict --deep "$next"
[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$next/Contents/Info.plist")" = "$minimum" ]
[ -x "$next/Contents/Resources/Python/bin/python3" ]
if [ -e "$app" ]; then
    [ -d "$app" ] && [ "$(stat -f %u "$app")" = 0 ] || exit 1
    # Restrict replacement to the same product and designated signing identity.
    req=$(codesign -d -r- "$next" 2>&1 | sed -n 's/^designated => //p')
    [ -n "$req" ] && codesign --verify --strict -R="$req" "$app" || exit 1
    old=$(plutil -extract CFBundleVersion raw -o - "$app/Contents/Info.plist")
    new=$(plutil -extract CFBundleVersion raw -o - "$next/Contents/Info.plist")
    [ "$old" -le "$new" ] || exit 1
    mv "$app" "$stage/prior"
    moved=yes
fi
mv "$next" "$app"
placed=yes
/bin/sh "$src/service" "$@"
INSTALL
chmod 755 "$scripts/postinstall"
/bin/sh -n "$scripts/postinstall"
pkgbuild --nopayload --scripts "$scripts" --identifier local.yongza.HotspotSwitch.distribution \
    --version "$build" ${sign[@]+"${sign[@]}"} "$work/component.pkg"
productbuild --product "$requirements" --package "$work/component.pkg" ${sign[@]+"${sign[@]}"} "$work/installer.pkg"
pkgutil --expand-full "$work/installer.pkg" "$work/check"
grep -q 'hostArchitectures="arm64"' "$work/check/Distribution"
grep -Fq "os-version min=\"$minimum\"" "$work/check/Distribution"
payload=$(find "$work/check" -name Application.zip -print -quit)
cmp "$scripts/Application.zip" "$payload"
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
