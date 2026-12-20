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
recover() {
    echo "Application changed during installation. Recover from $stage" >&2
    exit 1
}
finish() {
    result=$?
    trap - EXIT
    trap '' HUP INT TERM
    case "$placed" in
        exchanging)
            # The helper could have failed on either side of the syscall.
            # Clean up only if the private copy still belongs to this package.
            [ "$(identity "$prior")" = "$nextID" ] || recover ;;
        exchanged)
            [ "$(identity "$app")" = "$nextID" ] && [ "$(identity "$prior")" = "$oldID" ] || recover
            if [ "$result" -ne 0 ]; then
                (set -e; check_prior "$prior") || recover
                "$tool" swap "$app" "$prior" "$nextID" "$oldID" || recover
                (set -e; check_prior "$app") || recover
            fi ;;
        fresh)
            [ "$(identity "$app")" = "$nextID" ] || recover
            if [ "$result" -ne 0 ]; then
                "$tool" move "$app" "$stage/rejected.app" || recover
                [ "$(identity "$stage/rejected.app")" = "$nextID" ] || recover
            fi ;;
    esac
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
    codesign --verify --strict --deep "$1" || exit 1
    [ "$(field "$1" CFBundleIdentifier)" = local.yongza.HotspotSwitch ] || exit 1
    if [ "$team" != preview ]; then
        codesign --verify --strict -R="identifier \"local.yongza.HotspotSwitch\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\"" "$1" || exit 1
    fi
}
check_new() {
    [ "$(identity "$1")" = "$nextID" ] || exit 1
    verify "$1"
    for dir in Contents Contents/Resources Contents/Resources/Power Contents/Resources/Python Contents/Resources/Python/bin; do
        [ -d "$1/$dir" ] && [ ! -L "$1/$dir" ] || exit 1
    done
    hook="$1/Contents/Resources/Power/codex_awake.py"
    python="$1/Contents/Resources/Python/bin/python3"
    [ -f "$hook" ] && [ ! -L "$hook" ] && [ -s "$hook" ] || exit 1
    [ "$(stat -f %u "$1")" = 0 ] && [ "$(stat -f %u "$hook")" = 0 ] || exit 1
    [ "$(stat -f %Lp "$hook")" = 644 ] || exit 1
    [ -f "$python" ] && [ ! -L "$python" ] && [ -x "$python" ] || exit 1
    [ "$(stat -f %u "$python")" = 0 ] && [ "$(stat -f %Lp "$python")" = 755 ] || exit 1
    [ "$(identity "$1")" = "$nextID" ] || exit 1
}
check_new "$next"
[ "$(field "$next" LSMinimumSystemVersion)" = "$minimum" ]
[ "$(field "$next" CFBundleVersion)" = "$build" ]
[ -x "$next/Contents/MacOS/KEEP MOVING AND CODE ON" ]
for language in en ko ja zh-Hans zh-Hant; do
    for file in InfoPlist.strings Messages.json MenuPreview.png; do
        resource="$next/Contents/Resources/$language.lproj/$file"
        [ -f "$resource" ] && [ -r "$resource" ] && [ -s "$resource" ] || exit 1
    done
done
check_prior() {
    [ "$(identity "$1")" = "$oldID" ] || exit 1
    verify "$1"
    old=$(field "$1" CFBundleVersion) || exit 1
    case "$old" in ''|*[!0-9]*) exit 1 ;; esac
    [ "$old" -le "$build" ] || exit 1
    [ "$(stat -f %u "$1")" = "$oldOwner" ] || exit 1
    if [ "$oldOwner" != 0 ]; then
        [ "$team" != preview ] && [ "$old" = 18 ] &&
            [ "$(field "$1" CFBundleShortVersionString)" = 3.0 ] || exit 1
    fi
    [ "$(identity "$1")" = "$oldID" ] || exit 1
}
if [ -e "$app" ] || [ -L "$app" ]; then
    [ "$team" != preview ] || exit 1
    oldID=$(identity "$app")
    oldOwner=$(stat -f %u "$app")
    check_prior "$app"
    # Only rename inside the private staging directory before exchanging.
    "$tool" move "$next" "$prior"
    trap '' HUP INT TERM
    placed=exchanging
    "$tool" swap "$app" "$prior" "$oldID" "$nextID"
    placed=exchanged
    check_prior "$prior"
else
    trap '' HUP INT TERM
    "$tool" move "$next" "$app"
    placed=fresh
fi
check_new "$app"
# Service failures exit nonzero only after their own restore handler has run.
/bin/sh "$src/service" "$@"
