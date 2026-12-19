#!/bin/zsh
set -euo pipefail
umask 022
cd "$(dirname "$0")"
if [[ "${1:-}" != "--resources" ]]; then
    exec /bin/zsh ../HotspotSwitch/build.sh "$@"
fi
base="$2"
mkdir -p "$base"
chmod 755 "$base"
work="$(mktemp -d "${TMPDIR:-/private/tmp}/LidGuard.XXXXXXXX")"
label=local.yongza.CodexLidGuard
scripts="$work/scripts"
mkdir -p "$scripts"
clang -std=c11 -Wall -Wextra -Werror Tests.c -o "$work/TestRules"
"$work/TestRules"
/usr/bin/python3 -B -m unittest -q test_guard test_deadlines test_switch test_work_modes test_provider_config test_codex_sessions test_codex_history test_codex_trust
binary="$scripts/$label"
clang -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.0 -O2 -framework IOKit -framework Foundation -framework SystemConfiguration LidGuard.m -o "$binary"

# The app, daemon and both Installer packages must share a release build.
identity=-
timestamp=--timestamp=none
packageSigning=()
if [[ -n "${HOTSPOT_INSTALLER_ID:-}" ]]; then
    identity="${HOTSPOT_SIGN_ID:?Set HOTSPOT_SIGN_ID for release packages}"
    [[ "$identity" != - ]] || { echo 'A release requires Developer ID Application' >&2; exit 1; }
    timestamp=--timestamp
    packageSigning=(--sign "$HOTSPOT_INSTALLER_ID" --timestamp)
fi
codesign --force --sign "$identity" --identifier "$label" --options runtime "$timestamp" "$binary"
codesign --verify --strict "$binary"
if [[ -n "${HOTSPOT_INSTALLER_ID:-}" ]]; then
    codesign -dv --verbose=4 "$binary" 2>&1 | grep '^Authority=Developer ID Application:'
fi
plutil -lint "$label.plist"
/usr/bin/install -m 644 "$label.plist" "$scripts/"
for script in preinstall postinstall; do
    /bin/sh -n "$script"
    /usr/bin/install -m 755 "$script" "$scripts/$script"
done
/usr/bin/shasum -a 256 "$binary" | /usr/bin/awk '{print $1}' > "$scripts/helper.sha256"
# Last 1.1.0 helper distributed before console-user routing.
echo 492a195a0b2f2c6caf287fde0ace1fe65fd3547d29e5f4dc8c0f29ee3bec42e8 > "$scripts/legacy-helper.sha256"
/bin/sh test_service.sh "$scripts"
/usr/bin/install -m 644 switch_bridge.py codex_awake.py codex_history.py codex_sessions.py codex_trust.py provider_config.py "$label.plist" "$scripts/"*.sha256 "$base/"
for action in install remove; do
    echo "$action" > "$scripts/action"
    file=HotspotSwitch-Power.pkg
    manifest=installer.sha256
    if [[ "$action" == remove ]]; then
        file=HotspotSwitch-Power-Uninstall.pkg
        manifest=uninstaller.sha256
    fi
    pkgbuild --nopayload --identifier "$label.$action" --version 1.2.0 --scripts "$scripts" "${packageSigning[@]}" "$work/$file"
    if [[ -n "${HOTSPOT_INSTALLER_ID:-}" ]]; then
        pkgutil --check-signature "$work/$file" | grep 'Developer ID Installer:'
    fi
    pkgutil --expand-full "$work/$file" "$work/$action"
    for entry in "$label" "$label.plist" preinstall postinstall action helper.sha256 legacy-helper.sha256; do
        cmp "$scripts/$entry" "$work/$action/Scripts/$entry"
    done
    /usr/bin/install -m 644 "$work/$file" "$base/$file"
    /usr/bin/shasum -a 256 "$base/$file" | /usr/bin/awk '{print $1}' > "$base/$manifest"
done
printf "build=%s\n" "$work"
