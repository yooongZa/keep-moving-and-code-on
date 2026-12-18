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
    "$next/Contents/Resources/Python/bin"
clang -O2 -Wall -Wextra -Werror stage-app.c -o "$scripts/stage-app"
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
if test "$2" = %u; then cat "$sandbox/owner"; else /usr/bin/stat "$@"; fi
FAKE
cat > "$sandbox/fakes/codesign" <<'FAKE'
#!/bin/bash
set -e
target=${!#}
test -f "$target/valid"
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
echo 0 > "$sandbox/owner"
cp ../HotspotSwitch/Info.plist "$next/Contents/"
plutil -extract LSMinimumSystemVersion raw -o - "$next/Contents/Info.plist" > "$scripts/minimum-system-version"
echo TEAM > "$next/valid"
touch "$next/Contents/MacOS/KEEP MOVING AND CODE ON" "$next/Contents/Resources/Python/bin/python3"
chmod 700 "$next/Contents/MacOS/KEEP MOVING AND CODE ON" "$next/Contents/Resources/Python/bin/python3"
languages=(en ko ja zh-Hans zh-Hant)
for lang in "${languages[@]}"; do
    dir="$next/Contents/Resources/$lang.lproj"
    mkdir "$dir"
    cp "../HotspotSwitch/$lang.lproj/"{InfoPlist.strings,Messages.json} "$dir/"
    chmod 600 "$dir/"{InfoPlist.strings,Messages.json}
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
missing="$next/Contents/Resources/zh-Hant.lproj/Messages.json"
mv "$missing" "$sandbox/held"
bundle 19
reject
test ! -e "$app"
test ! -e "$sandbox/service-called"
mv "$sandbox/held" "$missing"
bundle 19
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
done
apply
echo 501 > "$sandbox/owner"
reject
plutil -replace CFBundleVersion -string 18 "$app/Contents/Info.plist"
reject
plutil -replace CFBundleShortVersionString -string 3.0 "$app/Contents/Info.plist"
echo OTHER > "$app/valid"
reject
echo TEAM > "$app/valid"
apply
test "$(version "$app")" = 19
echo 0 > "$sandbox/owner"
bundle 20
apply
test "$(version "$app")" = 20
bundle 19
reject
mv "$app" "$sandbox/old"
ln -s "$sandbox/old" "$app"
reject
unlink "$app"
mv "$sandbox/old" "$app"
bundle 21
rm "$sandbox/service-called"
touch "$sandbox/swap"
reject
test ! -e "$sandbox/service-called"
ln -s /tmp "$next/bad"
bundle 21
reject
test ! -e "$sandbox/service-called"
unlink "$next/bad"
bundle 21
touch "$sandbox/fail"
reject
test -f "$sandbox/service-called"
test "$(version "$app")" = 20
touch "$sandbox/block"
reject
grep -q 'Recover from' "$sandbox/log"
test "$(version "$sandbox"/.MovingInstall.*/prior.app)" = 20
echo 'App install, ownership, migration, downgrade, link, swap and rollback tests passed'
