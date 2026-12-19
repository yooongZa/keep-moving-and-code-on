<p align="center">
  <img src="docs/images/keep-moving-and-code-on.png" width="192" alt="A MacBook with a wireless link on a red KEEP MOVING AND CODE ON poster">
</p>

<p align="center">
  <a href="https://github.com/yooongZa/keep-moving-and-code-on/releases/download/v3.1.1/KEEP-MOVING-AND-CODE-ON-3.1.1-26.pkg"><img src="docs/images/download-en.svg" width="192" alt="Download for Mac (.pkg)"></a>
</p>

<h1 align="center">KEEP MOVING AND CODE ON</h1>

<p align="center">
  <a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · <a href="README.ja.md">日本語</a> · <a href="README.zh-Hans.md">简体中文</a> · <a href="README.zh-Hant.md">繁體中文</a><br>
  <a href="https://lazinessisthemotherof.dev/products/keep-moving-and-code-on/en/">LIMOD setup and usage guide</a> · <a href="CONTRIBUTING.md">Contributing</a> · <a href="SECURITY.md">Security</a>
</p>

A free macOS menu bar app for keeping local tasks running when you close your MacBook. Use a timer or connect Codex, Claude Code, Antigravity or Gemini CLI. Optionally switch to your iPhone’s hotspot when you leave.

The [current product specification](docs/APP_SPEC.md) defines the baseline for this version, including task protection, hotspot switching and recovery.

- **Heat and battery protection with the lid closed** — The app stops preventing sleep if the battery drops below 20%, the charge level is unavailable, or macOS reports a `serious` or `critical` thermal state.
- **Automatic hotspot switching** — Set up an iPhone Shortcuts automation to turn on Personal Hotspot when your iPhone loses Wi-Fi. With Auto-join on the move enabled, your Mac tries to connect to that hotspot when you unplug it or close the lid on battery power. By default, it only tries during a detected task or manual timer. [Set up your hotspot](#remember-one-iphone)
- **Apple notarization** — The [3.1.1 build 26 installer](https://github.com/yooongZa/keep-moving-and-code-on/releases/tag/v3.1.1) (`.pkg`) is signed with Developer ID and notarized by Apple.

Version 3.1.1 supports English, Korean, Japanese, Simplified Chinese and Traditional Chinese. The Mac app uses its language setting in macOS. The QR guide follows the language preferences of the browser on your iPhone. [Release notes](docs/releases/3.1.1.md)

With the lid open, automatic detection follows your Mac’s sleep settings. Close the lid during a task and the power service requests that your Mac stay awake. After the last task ends with the lid closed, the default wait is 20 minutes. Opening the lid cancels the wait. **Manual timers also apply with the lid open.** Keeping the Mac awake on external power without a task and creating a virtual display are separate options.

## Build and install

Local builds target Apple silicon MacBooks running macOS 14 or later. The release build targets macOS 26 or later. Lid sensors and virtual displays depend on the model and macOS version. Test on your Mac before relying on remote access.

Finish tasks and timers, open the lid and quit the app. Download the `.pkg` from [GitHub Releases](https://github.com/yooongZa/keep-moving-and-code-on/releases/latest) and run it. macOS may ask for administrator authorization to install the app and power service.

Open the app from Applications. The four-step guide covers working on the move, using a timer, connecting tools and checking task detection. You can also open iPhone hotspot settings in the last step. To review the guide without changing your settings, choose **Settings → Version → Show Guide Again**.

### Build from source

1. Install Xcode with its command line tools. Run this command in the source directory.

   ```sh
   /bin/zsh HotspotSwitch/build.sh --portable
   ```

   The script runs tests, downloads versioned build inputs, checks their SHA-256 digests and builds a locally signed app with its own Python runtime. The build prints the app path. It does not install a system service.
2. Move **KEEP MOVING AND CODE ON.app** to Applications before opening it. Keep this location stable because tools register absolute paths to the app. To move it later, disconnect the tools first.
3. Keep the lid open and select **Install Power Service**. Approve the macOS installer with an administrator account. The service temporarily changes sleep behavior for the Mac and accepts requests from the active login session. Your screen lock remains in effect.
4. Select the tools you want and review their events. Choose **Use timers** with no tools selected to start manually. Restart connected tools. For Codex, review and approve the entries under **Settings → Hooks** or run [`/hooks`](https://developers.openai.com/codex/hooks/).
5. Try a one-minute timer on a ventilated desk. The service stops protection if the battery falls below 20%, its level is unavailable or the Mac reports high thermal pressure. Keep the vents clear while it runs.

## Verify task detection

Run a short task in each connected tool. In **Settings → Keep Awake**, look for **Registered**, then **Start received**, then **Start and end verified**. If no event arrives, restart the tool and review its commands and approvals.

The app stops tracking a task after two hours without a matching signal. Tool events from Codex and Claude Code refresh the deadline when the conversation and task identifiers match. Expiration leaves the command running. If the lid is closed, the configured wait starts when the last task ends or expires.

During the last ten minutes, choose **Stay awake for one hour** from the menu. For long commands with no progress signals or tools that omit task identifiers, set a manual timer before starting.

## Remember one iPhone

1. Join your iPhone’s Personal Hotspot once from the Mac Wi-Fi menu.
2. Open **Settings → Hotspot**, allow Location access to read the network name and confirm the displayed name belongs to your iPhone. Select **Use this hotspot**.
3. Return to your regular Wi-Fi and enable **Auto-join on the move** if desired. The app remembers the network name and security type for this Mac account. macOS handles the password.

By default, auto-join runs only during a detected task or manual timer. When active, the app tries to connect as soon as it detects the lid closing on battery power. If you unplug with the lid open, it waits about 0.7 seconds before trying. Connection time depends on your iPhone and wireless conditions. Switching networks can briefly interrupt sessions. The hotspot uses cellular data.

If you plug the charger back in while using the registered hotspot, the app looks for nearby Wi-Fi networks saved on your Mac. If it finds one, the app briefly disconnects from the hotspot so macOS can auto-join. The app checks internet access once connected. If no saved network is available or the connection fails, the app stays on the hotspot or tries to reconnect to it. It leaves any network you select manually in place.

### Turn on Personal Hotspot when your iPhone disconnects from Wi-Fi (optional)

On your Mac, open **Settings → Hotspot → Set up iPhone automation** and select your iOS version. If a QR code is available, connect your iPhone to the same Wi-Fi, then scan the code. To switch languages, use **Language** at the top of the guide. Open the file in Safari Downloads to add the shortcut. If you already added it, go straight to the steps below.

- **iOS 27 or later** adds shared shortcuts with automation turned off. In Shortcuts, touch and hold **HotspotSwitch Wi-Fi**, then tap **Edit**. Tap the blue arrow (›) next to **Is Disconnected**. Turn on the first two switches (**Run After Connection Interruption** and **Is Active**). Turn off **Confirm Before Run**. Check that “Automation is turned off” has disappeared.
- **iOS 26 or earlier** requires a separate automation. In Shortcuts, choose **Automation → + → Wi-Fi → Any Network → Is Disconnected → Run Immediately → Next**, then select **HotspotSwitch On**.
- **Builds without a QR code** show manual instructions on the Mac. Follow them to set up **Set Personal Hotspot → On** and the Wi-Fi disconnection trigger in Shortcuts.

With Personal Hotspot off, connect your iPhone to Wi-Fi, then disconnect. Personal Hotspot should turn on. With Any Network selected, this also happens when you leave your Mac behind.

## Update or remove

If your 3.0 installation has no update feed, run the signed installer for the new version manually. After upgrading from 2.8 or 3.0, choose which integrations to migrate. The app backs up recognized hook settings and points them to its bundled scripts. It leaves custom commands in place and displays **Check settings**. Approve changed commands in Codex again.

Open the lid, finish active tasks and stop all timers. In **Settings**, open the **Version** menu at the bottom. Install a service update when offered. To uninstall, choose **Remove Integrations and Service** before deleting the app.

Official builds with an update feed use Sparkle to check for signed updates and ask before installing. Checks are deferred during tasks, timers, the post-task delay and while the lid is closed. Local builds have no feed configured.

The app clears this account’s task integrations, saved hotspot and login item. Complete the administrator prompt to remove the power service for **all users** of this Mac. On a shared Mac, disconnect other users’ tool integrations in their accounts first. If a modified hook blocks removal, review that setting and its backup. After the installer finishes, quit the app, move it to the Trash and disable any iPhone automation in Shortcuts.

[Local data and backups](SECURITY.md) · [MIT license](LICENSE) · [Branding](BRANDING.md) · [Dependencies](THIRD_PARTY_NOTICES.md)
