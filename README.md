<p align="center">
  <img src="docs/images/keep-moving-and-code-on.png" width="192" alt="A MacBook with a wireless link on a red KEEP MOVING AND CODE ON poster">
</p>

<h1 align="center">KEEP MOVING AND CODE ON</h1>

<p align="center">
  <a href="README.ko.md">한국어</a> · <a href="CONTRIBUTING.md">Contributing</a> · <a href="SECURITY.md">Security</a>
</p>

A free macOS menu bar app for keeping local tasks running when you close your MacBook. Use a timer or connect Codex, Claude Code, Antigravity or Gemini CLI. Optionally switch to your iPhone’s hotspot when you leave.

With the lid open, automatic detection follows your Mac’s sleep settings. Close the lid during a task and the power service requests that your Mac stay awake. After the last task ends with the lid closed, the default wait is 20 minutes. Opening the lid cancels the wait. **Manual timers also apply with the lid open.** Keeping the Mac awake on external power without a task and creating a virtual display are separate options.

## Build and install

Local builds target Apple silicon MacBooks running macOS 14 or later. The release build targets macOS 26 or later. Lid sensors and virtual displays depend on the model and macOS version. Test on your Mac before relying on remote access.

If you have a signed release package, quit the app, open the lid, and run the installer. It installs the app and the power service. Open the app from Applications to select tools and set up your hotspot. To build your own copy, follow the steps below.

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

In 3.0.1 the app stops tracking a task after two hours without a matching signal. Tool events from Codex and Claude Code refresh the deadline when the conversation and task identifiers match. Expiration leaves the command running. If the lid is closed, the configured wait starts when the last task ends or expires.

During the last ten minutes, choose **Stay awake for one hour** from the menu. For long commands with no progress signals or tools that omit task identifiers, set a manual timer before starting.

## Remember one iPhone

1. Join your iPhone’s Personal Hotspot once from the Mac Wi-Fi menu.
2. Open **Settings → Hotspot**, allow Location access to read the network name and confirm the displayed name belongs to your iPhone. Select **Use this hotspot**.
3. Return to your regular Wi-Fi and enable **Auto-join on the move** if desired. The app remembers the network name and security type for this Mac account. macOS handles the password.

By default, auto-join only runs during a detected task or a manual timer. With switching enabled, unplugging power or closing the lid on battery can trigger a connection attempt. Reconnecting power or reaching 30 minutes triggers a check for the previous Wi-Fi. If it is unavailable, the app leaves the hotspot connected. Your iPhone needs to make the hotspot available. Network handoffs can interrupt sessions and use cellular data.

The source build uses manual iPhone setup. To enable an optional automation in Shortcuts, choose Wi-Fi disconnection from any network, set it to run immediately, and set Personal Hotspot to **On**. This runs whenever the iPhone leaves Wi-Fi, even without the Mac.

## Update or remove

If your 3.0 installation has no update feed, run the signed 3.0.1 installer manually. After upgrading from 2.8 or 3.0, choose which integrations to migrate. The app backs up recognized hook settings and points them to its bundled scripts. It leaves custom commands in place and displays **Check settings**. Approve changed commands in Codex again.

Open the lid, finish active tasks and stop all timers. In **Settings**, open the **Version** menu at the bottom. Install a service update when offered. To uninstall, choose **Remove Integrations and Service** before deleting the app.

Official builds with an update feed use Sparkle to check for signed updates and ask before installing. Checks are deferred during tasks, timers, the post-task delay and while the lid is closed. Local builds have no feed configured.

The app clears this account’s task integrations, saved hotspot and login item. Complete the administrator prompt to remove the power service for **all users** of this Mac. On a shared Mac, disconnect other users’ tool integrations in their accounts first. If a modified hook blocks removal, review that setting and its backup. After the installer finishes, quit the app, move it to the Trash and disable any iPhone automation in Shortcuts.

[Local data and backups](SECURITY.md) · [MIT license](LICENSE) · [Branding](BRANDING.md) · [Dependencies](THIRD_PARTY_NOTICES.md)
