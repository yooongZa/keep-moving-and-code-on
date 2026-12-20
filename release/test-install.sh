#!/bin/bash
# Exercise the Installer logic with real file operations, no admin rights.
set -euo pipefail
cd "$(dirname "$0")"
sandbox=$(mktemp -d /private/tmp/kmco-install.XXXXXXXX)
trap 'rm -rf "$sandbox"' EXIT
export sandbox
destination="$sandbox/Applications"
scripts="$sandbox/scripts"
name='KEEP MOVING AND CODE ON.app'
next="$sandbox/$name"
app="$destination/$name"
mkdir -p "$destination" "$scripts" "$sandbox/fakes" "$next/Contents/MacOS" \
    "$next/Contents/Resources/Python/bin" "$next/Contents/Resources/Power"
clang -O2 -Wall -Wextra -Werror stage-app.c -o "$scripts/real-stage"
cat > "$scripts/stage-app" <<'FAKE'
#!/bin/sh
set -eu
app="$sandbox/Applications/KEEP MOVING AND CODE ON.app"
check_hook() {
    test -x "$app/Contents/Resources/Python/bin/python3"
    test -s "$app/Contents/Resources/Power/codex_awake.py"
}
if test -f "$sandbox/continuous"; then check_hook; fi
if test "$1" = swap; then
    echo swap >> "$sandbox/operations"
    if test -f "$sandbox/before-exchange"; then
        mv "$app" "$sandbox/prior-raced"
        mkdir "$app"
        echo preserve > "$app/data"
    fi
fi
"$sandbox/scripts/real-stage" "$@"
if test -f "$sandbox/continuous"; then check_hook; fi
FAKE
chmod +x "$scripts/stage-app"
sed -e 's|^export PATH=.*|export PATH="$sandbox/fakes:/usr/bin:/bin"|' \
    -e 's|^destination=/Applications$|destination="$sandbox/Applications"|' \
    -e 's|/private/var/tmp/|/private/tmp/|' \
    -e "s|'/private/tmp/.MovingInstall.XXXXXXXX'|\"$sandbox/.MovingInstall.XXXXXXXX\"|" \
    install-app.sh > "$scripts/postinstall"
grep -Fqx 'destination="$sandbox/Applications"' "$scripts/postinstall"
grep -Fq "stage=\$(mktemp -d \"$sandbox/" "$scripts/postinstall"
grep -Fq 'export PATH="$sandbox/fakes:' "$scripts/postinstall"
cat > "$sandbox/fakes/stat" <<'FAKE'
#!/bin/sh
if test "$2" = %u; then
    if test -f "$3/old-owner"; then echo 501; else echo 0; fi
else /usr/bin/stat "$@"; fi
FAKE
cat > "$sandbox/fakes/codesign" <<'FAKE'
#!/bin/bash
set -e
target=${!#}
test -f "$target/valid"
if [[ "$target" = */Applications/*.app && -e "$sandbox/reject-installed" &&
      "$(plutil -extract CFBundleVersion raw -o - "$target/Contents/Info.plist")" = 21 ]]; then
    exit 1
fi
case "$*" in
    *subject.OU*) grep -qx TEAM "$target/valid" ;;
esac
if [[ "$target" = */Applications/*.app && -e "$sandbox/swap" ]]; then
    mv "$target" "$sandbox/untouched"
    cp -R "$sandbox/untouched" "$target"
    rm "$sandbox/swap"
fi
FAKE
cat > "$scripts/service" <<'FAKE'
set -e
test -s "$sandbox/Applications/KEEP MOVING AND CODE ON.app/Contents/Resources/Power/codex_awake.py"
touch "$sandbox/service-called"
if test -f "$sandbox/block"; then
    mv "$sandbox/Applications/KEEP MOVING AND CODE ON.app" "$sandbox/replaced"
    mkdir "$sandbox/Applications/KEEP MOVING AND CODE ON.app"
fi
test ! -f "$sandbox/fail"
FAKE
printf '#!/bin/sh\necho 0\n' > "$sandbox/fakes/id"
printf '#!/bin/sh\nexit 1\n' > "$sandbox/fakes/pgrep"
chmod +x "$sandbox/fakes/"*
echo TEAM > "$scripts/expected-team"
cp ../HotspotSwitch/Info.plist "$next/Contents/"
plutil -extract LSMinimumSystemVersion raw -o - "$next/Contents/Info.plist" > "$scripts/minimum-system-version"
echo TEAM > "$next/valid"
touch "$next/Contents/MacOS/KEEP MOVING AND CODE ON" "$next/Contents/Resources/Python/bin/python3"
chmod 700 "$next/Contents/MacOS/KEEP MOVING AND CODE ON" "$next/Contents/Resources/Python/bin/python3"
languages=(en ko ja zh-Hans zh-Hant)
for lang in "${languages[@]}"; do
    dir="$next/Contents/Resources/$lang.lproj"
    mkdir "$dir"
    cp "../HotspotSwitch/$lang.lproj/"{InfoPlist.strings,Messages.json,MenuPreview.png} "$dir/"
    chmod 600 "$dir/"{InfoPlist.strings,Messages.json,MenuPreview.png}
    chmod 700 "$dir"
done
ln -s Contents/Resources "$next/resources"
ln -s Contents/Info.plist "$next/info"
chmod -h 700 "$next/resources" "$next/info"
version() { plutil -extract CFBundleVersion raw -o - "$1/Contents/Info.plist"; }
bundle() {
    echo "$1" > "$scripts/expected-build"
    plutil -replace CFBundleVersion -string "$1" "$next/Contents/Info.plist"
    ditto -c -k --norsrc --keepParent "$next" "$scripts/Application.zip"
}
apply() { /bin/sh "$scripts/postinstall" pkg / /; }
reject() {
    if apply > "$sandbox/log" 2>&1; then echo 'Unexpected app installation' >&2; exit 1; fi
}
hook="$next/Contents/Resources/Power/codex_awake.py"
bundle 19
reject
test ! -e "$app"
test ! -e "$sandbox/service-called"
echo '# hook' > "$hook"
for file in Messages.json MenuPreview.png; do
    missing="$next/Contents/Resources/zh-Hant.lproj/$file"
    mv "$missing" "$sandbox/held"
    bundle 19
    reject
    test ! -e "$app"
    test ! -e "$sandbox/service-called"
    mv "$sandbox/held" "$missing"
done
bundle 19
touch "$sandbox/fail"
reject
test -f "$sandbox/service-called"
test ! -e "$app"
rm "$sandbox/fail" "$sandbox/service-called"
apply
test "$(version "$app")" = 19
test -L "$app/resources"
test "$(stat -f %Lp "$app/resources")" = 755
test "$(stat -f %Lp "$app/info")" = 755
test "$(readlink "$app/info")" = Contents/Info.plist
test "$(stat -f %Lp "$app/Contents/Info.plist")" = 644
test "$(stat -f %Lp "$app/Contents/Resources/Python/bin/python3")" = 755
for lang in "${languages[@]}"; do
    dir="$app/Contents/Resources/$lang.lproj"
    test "$(stat -f %Lp "$dir")" = 755
    test "$(stat -f %Lp "$dir/InfoPlist.strings")" = 644
    test "$(stat -f %Lp "$dir/Messages.json")" = 644
    test "$(stat -f %Lp "$dir/MenuPreview.png")" = 644
done
apply
touch "$app/old-owner"
reject
plutil -replace CFBundleVersion -string 18 "$app/Contents/Info.plist"
reject
plutil -replace CFBundleShortVersionString -string 3.0 "$app/Contents/Info.plist"
echo OTHER > "$app/valid"
reject
echo TEAM > "$app/valid"
apply
test "$(version "$app")" = 19
touch "$sandbox/continuous"
bundle 20
apply
test "$(version "$app")" = 20
test "$(tail -1 "$sandbox/operations")" = swap
bundle 19
reject
mv "$app" "$sandbox/old"
ln -s "$sandbox/old" "$app"
reject
unlink "$app"
mv "$sandbox/old" "$app"
bundle 21
rm "$sandbox/service-called"
touch "$sandbox/before-exchange"
reject
test ! -e "$sandbox/service-called"
test "$(cat "$app/data")" = preserve
mv "$app" "$sandbox/raced-content"
mv "$sandbox/prior-raced" "$app"
rm "$sandbox/before-exchange"
touch "$sandbox/swap"
reject
test ! -e "$sandbox/service-called"
ln -s /tmp "$next/bad"
bundle 21
reject
test ! -e "$sandbox/service-called"
unlink "$next/bad"
bundle 21
oldID=$(stat -f '%d:%i' "$app")
touch "$sandbox/reject-installed"
reject
test ! -e "$sandbox/service-called"
test "$(stat -f '%d:%i' "$app")" = "$oldID"
rm "$sandbox/reject-installed"
: > "$sandbox/operations"
touch "$sandbox/fail"
reject
test -f "$sandbox/service-called"
test "$(version "$app")" = 20
test "$(stat -f '%d:%i' "$app")" = "$oldID"
test "$(grep -c '^swap$' "$sandbox/operations")" = 2
test -s "$app/Contents/Resources/Power/codex_awake.py"
touch "$sandbox/block"
reject
grep -q 'Recover from' "$sandbox/log"
test "$(version "$sandbox"/.MovingInstall.*/prior.app)" = 20
echo 'App install, ownership, migration, downgrade, hook continuity, link, atomic swap and rollback tests passed'
