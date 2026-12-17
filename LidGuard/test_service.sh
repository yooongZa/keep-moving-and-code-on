#!/bin/sh
# Exercise the exact package lifecycle in a disposable tree. The daemon and
# launchctl are fakes. No system service, power setting or receipt is touched.
set -eu
sandbox=$(mktemp -d "${TMPDIR:-/private/tmp}/LidGuardTest.XXXXXXXX")
trap 'rm -rf "$sandbox"' EXIT
export sandbox
src=$sandbox/scripts
mkdir -p "$src" "$sandbox/fakes"
label=local.yongza.CodexLidGuard
bin=$sandbox/Library/PrivilegedHelperTools/$label
job=$sandbox/Library/LaunchDaemons/$label.plist
run=$sandbox/private/var/run/$label
export bin job run
cp "$1/$label.plist" "$src/"
sed -e 's|^export PATH=.*|export PATH="$sandbox/fakes:/usr/bin:/bin"|' \
    -e 's|/usr/bin/id -u|echo 0|' -e 's|^bin=/|bin=$sandbox/|' \
    -e 's|^job=/|job=$sandbox/|' -e 's|^run=/|run=$sandbox/|' \
    "$1/postinstall" > "$src/postinstall"
# Abort if an edit changed any of these redirections.
for assignment in 'bin=$sandbox/Library/' 'job=$sandbox/Library/' 'run=$sandbox/private/var/run/' 'export PATH="$sandbox/fakes:'; do
    grep -Fq "$assignment" "$src/postinstall"
done
cat > "$sandbox/fakes/launchctl" <<'FAKE'
#!/bin/sh
set -eu
case "$1" in
    print) test -e "$sandbox/loaded" ;;
    bootstrap)
        test "$3" = "$job"
        if test -f "$sandbox/fail-always"; then exit 1; fi
        if test -f "$sandbox/fail"; then rm "$sandbox/fail"; exit 1; fi
        mkdir -p "$run"
        mkfifo "$run/request"
        echo "idle 1" > "$run/status"
        touch "$sandbox/loaded"
        ;;
    bootout)
        rm "$sandbox/loaded"
        rm -f "$run/request"
        ;;
    *) exit 1 ;;
esac
FAKE
cat > "$sandbox/fakes/stat" <<'FAKE'
#!/bin/sh
if test "$2" = %u; then echo 0; else /usr/bin/stat "$@"; fi
FAKE
for cmd in codesign sleep; do printf '#!/bin/sh\nexit 0\n' > "$sandbox/fakes/$cmd"; done
printf '#!/bin/sh\nexit 1\n' > "$sandbox/fakes/pkgutil"
cat > "$src/$label" <<'FAKE'
#!/bin/sh
set -eu
case "$1" in
    --check) echo "lid=$(cat "$sandbox/lid")" ;;
    --restore)
        if [ -e "$sandbox/no-restore" ]; then exit 1; fi
        mkdir -p "$run"
        touch "$run/lock"
        if [ -f "$bin.owned" ]; then rm "$bin.owned"; echo 0 > "$sandbox/power"; fi
        ;;
    *) exit 1 ;;
esac
FAKE
chmod 755 "$sandbox/fakes/"* "$src/$label"
seal() { shasum -a 256 "$src/$label" | awk '{print $1}' > "$src/helper.sha256"; }
apply() {
    echo "$1" > "$src/action"
    /bin/sh "$src/postinstall" pkg / /
}
reject() {
    if apply "$1" > "$sandbox/errors" 2>&1; then
        echo "Unexpected success: $1" >&2; exit 1
    fi
    if ! grep -Fq "$2" "$sandbox/errors"; then cat "$sandbox/errors" >&2; exit 1; fi
}
seal
echo 0 > "$sandbox/lid"
echo 1 > "$sandbox/power"
apply remove
apply install
test -e "$sandbox/loaded"
cmp "$bin" "$src/$label"
cmp "$job" "$src/$label.plist"
touch "$sandbox/fail"
apply install
test -f "$sandbox/fail" # no restart for an identical, healthy installation
cp "$bin" "$sandbox/first"
echo '# new version' >> "$src/$label"
seal
reject install 'restoring previous installation'
cmp "$bin" "$sandbox/first"
test -e "$sandbox/loaded"
echo unknown > "$sandbox/lid"
reject install 'Open the lid'
cmp "$bin" "$sandbox/first"
touch "$sandbox/fail-always"
echo 0 > "$sandbox/lid"
reject install 'Backup retained at'
saved=$(sed -n 's/.*Backup retained at //p' "$sandbox/errors")
cmp "$saved/bin" "$sandbox/first"
cmp "$saved/job" "$job"
rm "$sandbox/fail-always"
"$sandbox/fakes/launchctl" bootstrap system "$job"
echo 1 > "$sandbox/lid"
reject install 'Open the lid'
reject remove 'Open the lid'
echo 0 > "$sandbox/lid"
echo restore > "$bin.owned"
reject install 'Stop power protection'
touch "$sandbox/no-restore"
reject remove 'Cannot restore sleep settings'
test -e "$sandbox/loaded"
test -e "$bin.owned"
rm "$sandbox/no-restore" "$bin.owned"
# Migrate a known legacy helper with no installed digest.
mv "$bin.sha256" "$src/legacy-helper.sha256"
apply install
cmp "$bin" "$src/$label"
cmp "$bin.sha256" "$src/helper.sha256"
echo '# modified' >> "$bin"
reject remove 'Modified service'
reject install 'Modified service'
cp "$src/$label" "$bin"
mv "$job" "$job.orig"
ln -s "$job.orig" "$job"
reject install 'Unrecognized helper'
rm "$job"
mv "$job.orig" "$job"
apply remove
test "$(cat "$sandbox/power")" = 1
test ! -e "$sandbox/loaded"
test ! -e "$bin"
test ! -e "$bin.sha256"
test ! -e "$job"
test ! -e "$run"
apply install
echo restore > "$bin.owned"
apply remove
test "$(cat "$sandbox/power")" = 0
test ! -e "$bin.owned"
touch "$sandbox/fail"
reject install 'restoring previous installation'
test ! -e "$bin"
test ! -e "$job"
test ! -e "$run"
apply install
apply remove
echo 'Service installation, upgrade, rollback, integrity and removal tests passed'
