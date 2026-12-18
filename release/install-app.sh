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
destination=/Applications
app="$destination/$name"
[ -d "$destination" ] && [ ! -L "$destination" ] && [ ! -L "$app" ] || exit 1
if pgrep -f '^/.*KEEP MOVING AND CODE ON\.app/Contents/MacOS/KEEP MOVING AND CODE ON( |$)' >/dev/null; then
    echo 'Quit KEEP MOVING AND CODE ON before installation.' >&2
    exit 1
fi
umask 077
stage=$(mktemp -d '/private/var/tmp/.MovingInstall.XXXXXXXX')
prior="$stage/prior.app"
next="$stage/$name"
tool="$src/stage-app"
placed=no
identity() { stat -f '%d:%i' "$1"; }
finish() {
    result=$?
    trap - EXIT
    trap '' HUP INT TERM
    if [ "$result" -ne 0 ]; then
        if [ "$placed" = yes ]; then
            if [ "$(identity "$app")" != "$nextID" ] || ! "$tool" move "$app" "$stage/rejected.app"; then
                echo "Cannot remove replacement. Recover from $stage" >&2
                exit 1
            fi
        fi
        if [ -e "$prior" ] || [ -L "$prior" ]; then
            if ! "$tool" move "$prior" "$app"; then
                echo "Restore the previous app from $prior" >&2
                exit 1
            fi
        fi
    fi
    rm -rf "$stage" || echo "Remove installation files from $stage" >&2
    exit "$result"
}
trap finish EXIT
trap 'exit 1' HUP INT TERM
[ "$(stat -f %d "$stage")" = "$(stat -f %d "$destination")" ] || exit 1
ditto -x -k "$src/Application.zip" "$stage"
[ -d "$next" ] && [ ! -L "$next" ] || exit 1
"$tool" prepare "$next"
chmod -RN "$next"
nextID=$(identity "$next")
team=$(cat "$src/expected-team")
build=$(cat "$src/expected-build")
case "$build" in ''|*[!0-9]*) exit 1 ;; esac
field() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist"; }
verify() {
    [ -d "$1" ] && [ ! -L "$1" ] || exit 1
    codesign --verify --strict --deep "$1"
    [ "$(field "$1" CFBundleIdentifier)" = local.yongza.HotspotSwitch ] || exit 1
    if [ "$team" != preview ]; then
        codesign --verify --strict -R="identifier \"local.yongza.HotspotSwitch\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\"" "$1"
    fi
}
verify "$next"
[ "$(field "$next" LSMinimumSystemVersion)" = "$minimum" ]
[ "$(field "$next" CFBundleVersion)" = "$build" ]
[ -x "$next/Contents/MacOS/KEEP MOVING AND CODE ON" ]
[ -x "$next/Contents/Resources/Python/bin/python3" ]
for language in en ko ja zh-Hans zh-Hant; do
    for file in InfoPlist.strings Messages.json; do
        resource="$next/Contents/Resources/$language.lproj/$file"
        [ -f "$resource" ] && [ -r "$resource" ] && [ -s "$resource" ] || exit 1
    done
done
check_prior() {
    [ "$(identity "$1")" = "$oldID" ] || exit 1
    verify "$1"
    old=$(field "$1" CFBundleVersion)
    case "$old" in ''|*[!0-9]*) exit 1 ;; esac
    [ "$old" -le "$build" ] || exit 1
    if [ "$(stat -f %u "$1")" != 0 ]; then
        [ "$team" != preview ] && [ "$old" = 18 ] &&
            [ "$(field "$1" CFBundleShortVersionString)" = 3.0 ] || exit 1
    fi
    [ "$(identity "$1")" = "$oldID" ] || exit 1
}
if [ -e "$app" ] || [ -L "$app" ]; then
    [ "$team" != preview ] || exit 1
    oldID=$(identity "$app")
    check_prior "$app"
    "$tool" move "$app" "$prior"
    check_prior "$prior"
fi
# Defer interruption across placement and service commit. Service failures
# exit nonzero only after their own restore handler has run.
trap '' HUP INT TERM
"$tool" move "$next" "$app"
placed=yes
[ "$(identity "$app")" = "$nextID" ]
verify "$app"
/bin/sh "$src/service" "$@"
