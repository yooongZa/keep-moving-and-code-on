#!/bin/bash
# This runs on the verified Sparkle archive downloaded by dependencies.sh.
set -euo pipefail
app="${1:?app path}"
work="${2:?build folder}/Sparkle"
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
src="$repo/.build/Sparkle-2.11.0.tar.xz"
digest="$(awk '$2=="Sparkle-2.11.0.tar.xz"{print $3}' "$repo/release/dependencies.sh")"
[[ ${#digest} -eq 64 && "$(shasum -a 256 "$src" | awk '{print $1}')" = "$digest" ]]
mkdir -p "$work" "$app/Contents/Frameworks"
tar -xf "$src" -C "$work" ./Sparkle.framework ./LICENSE ./bin/sign_update ./bin/generate_keys
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$work/Sparkle.framework" "$framework"
install -m 644 "$work/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
args=(--options runtime --force --sign "${HOTSPOT_SIGN_ID:--}")
if [[ -n "${HOTSPOT_INSTALLER_ID:-}" ]]; then args+=(--timestamp); else args+=(--timestamp=none); fi
for binary in XPCServices/Downloader.xpc XPCServices/Installer.xpc Updater.app Autoupdate; do
    codesign "${args[@]}" --preserve-metadata=entitlements "$framework/Versions/B/$binary"
done
codesign "${args[@]}" "$framework"
codesign --verify --deep --strict "$framework"
if [[ -n "${KMC_FEED:-}${KMC_PUBLIC_KEY:-}" ]]; then
    info="$app/Contents/Info.plist"
    [[ "${KMC_FEED:-}" == https://* && "$(printf '%s' "$KMC_PUBLIC_KEY" | base64 -D | wc -c)" -eq 32 ]]
    plutil -insert SUFeedURL -string "$KMC_FEED" "$info"
    plutil -insert SUPublicEDKey -string "$KMC_PUBLIC_KEY" "$info"
    for key in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier SUEnableAutomaticChecks SUAllowsPackageUpdates; do
        plutil -insert "$key" -bool YES "$info"
    done
    for key in SUAllowsAutomaticUpdates SUEnableSystemProfiling; do
        plutil -insert "$key" -bool NO "$info"
    done
    plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$info"
fi
