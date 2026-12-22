#!/bin/zsh
set -euo pipefail
umask 022
cd "$(dirname "$0")"
work="$(mktemp -d "${TMPDIR:-/private/tmp}/HotspotSwitch-build.XXXXXXXX")"
app="$work/KEEP MOVING AND CODE ON.app"
flags=(-swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$work/modules" -warnings-as-errors)
export KMC_TEST_LANGUAGE=ko
languages=(en ko ja zh-Hans zh-Hant)
/usr/bin/python3 -IB check-localizations.py "${languages[@]}"
if [[ ! -s 'Shortcuts/HotspotSwitch Wi-Fi.shortcut' || ! -s 'Shortcuts/HotspotSwitch On.shortcut' ]]; then
    export KMC_MANUAL_SHORTCUTS=1
fi
sources=(Localization.swift Updates.swift SwitchPlan.swift Controller.swift MacWiFi.swift WiFiMenu.swift PowerControl.swift Connectivity.swift)
swiftc "${flags[@]}" "${sources[@]}" Tests.swift -o "$work/Tests"
"$work/Tests"
swiftc "${flags[@]}" Localization.swift Updates.swift PowerControl.swift PowerTests.swift -o "$work/PowerTests"
"$work/PowerTests"
swiftc "${flags[@]}" Localization.swift RemoteScreenPlan.swift RemoteScreenTests.swift -o "$work/RemoteScreenTests"
"$work/RemoteScreenTests"
clang -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.0 -O2 -c VirtualScreen.m -o "$work/VirtualScreen.o"
clang -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.0 -O2 -c ACSupport.m -o "$work/ACSupport.o"
remote=(-import-objc-header VirtualScreen.h RemoteScreenPlan.swift RemoteScreen.swift ACPower.swift)
phone=(PhoneSetup.swift PhoneTransfer.swift PhoneShortcut.swift)
settings=(CodexApprovalMonitor.swift Setup.swift MenuIcon.swift SettingsState.swift SettingsWindow.swift "${phone[@]}")
swiftc "${flags[@]}" Localization.swift "${phone[@]}" PhoneTests.swift -o "$work/PhoneTests"
"$work/PhoneTests"
swiftc "${flags[@]}" "${sources[@]}" "${settings[@]}" RemoteScreenPlan.swift SettingsTests.swift -o "$work/SettingsTests"
"$work/SettingsTests"
resources="$app/Contents/Resources/Power"
guide="$app/Contents/Resources/HookGuide"
mkdir -p "$guide"
/usr/bin/install -m 644 HookGuide/{codex-1,codex-2,claude-1,antigravity-1}.png "$guide/"
for language in "${languages[@]}"; do
    dir="$app/Contents/Resources/$language.lproj"
    mkdir -p "$dir" "$guide/$language"
    /usr/bin/install -m 644 "$language.lproj/"{InfoPlist.strings,Messages.json,MenuPreview.png} "$dir/"
    /usr/bin/install -m 644 "HookGuide/$language/"{codex-3,claude-2,antigravity-2}.png "$guide/$language/"
done
if [[ -z "${KMC_MANUAL_SHORTCUTS:-}" ]]; then
    /usr/bin/install -m 644 "Shortcuts/HotspotSwitch Wi-Fi.shortcut" "Shortcuts/HotspotSwitch On.shortcut" "$app/Contents/Resources/"
    /usr/bin/install -m 644 Shortcuts/wifi-trigger.webp Shortcuts/wifi-switches.webp "$app/Contents/Resources/"
fi
if [[ -s Assets/AppIcon.png ]]; then
    /usr/bin/swift -module-cache-path "$work/modules" Assets/MakeIcon.swift Assets/AppIcon.png "$work/AppIcon.iconset"
    /usr/bin/iconutil -c icns "$work/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
fi
/bin/zsh ../LidGuard/build.sh --resources "$resources"
unset KMC_TEST_LANGUAGE
/bin/bash ../release/test-install.sh
if [[ "${1:-}" == "--test" ]]; then
    swiftc "${flags[@]}" "${sources[@]}" "${remote[@]}" "${settings[@]}" -typecheck Monitor.swift App.swift
    exit 0
fi
mkdir -p "$app/Contents/MacOS"
plutil -lint Info.plist HotspotSwitch.entitlements
info="$app/Contents/Info.plist"
cp Info.plist "$info"
if [[ -n "${KMC_MANUAL_SHORTCUTS:-}" ]]; then
    plutil -insert KMManualShortcuts -bool YES "$info"
fi
if [[ ! -s Assets/AppIcon.png ]]; then
    plutil -remove CFBundleIconFile "$info"
fi
timestamp=--timestamp=none
if [[ "${1:-}" = --portable || "${1:-}" = --release ]]; then
    /bin/bash ../release/dependencies.sh
    /bin/bash ../release/bundle-python.sh "$app"
    plutil -insert KMBundledPython -bool YES "$info"
    /bin/bash ../release/updates.sh "$app" "$work"
    flags+=(-F "$app/Contents/Frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
fi
if [[ "${1:-}" == --release ]]; then
    : "${HOTSPOT_INSTALLER_ID:?Missing installer signing identity}" "${HOTSPOT_SIGN_ID:?Missing app signing identity}" "${KMC_FEED:?Missing update feed}" "${KMC_PUBLIC_KEY:?Missing EdDSA public key}"
    timestamp=--timestamp
    plutil -replace LSMinimumSystemVersion -string 26.0 "$info"
fi
swiftc "${flags[@]}" -O "${sources[@]}" "${remote[@]}" "${settings[@]}" "$work/VirtualScreen.o" "$work/ACSupport.o" Monitor.swift App.swift -o "$app/Contents/MacOS/KEEP MOVING AND CODE ON"
appSignOptions=(--options runtime)
if [[ "${HOTSPOT_SIGN_ID:--}" = - && "${1:-}" = --portable ]]; then appSignOptions=(); fi
codesign --sign "${HOTSPOT_SIGN_ID:--}" --identifier local.yongza.HotspotSwitch "${appSignOptions[@]}" --entitlements HotspotSwitch.entitlements "$timestamp" "$app"
codesign --verify --deep --strict "$app"
codesign --display --entitlements - "$app" | /usr/bin/grep -q 'com.apple.security.personal-information.location'
"$app/Contents/MacOS/KEEP MOVING AND CODE ON" --verify-resources
printf '%s\n' "$app"
