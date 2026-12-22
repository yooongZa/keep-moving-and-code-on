<p align="center">
  <img src="docs/images/keep-moving-and-code-on.png" width="192" alt="A MacBook with a wireless link on a red KEEP MOVING AND CODE ON poster">
</p>

<p align="center">
  <a href="https://github.com/yooongZa/keep-moving-and-code-on/releases/download/v3.6/KEEP-MOVING-AND-CODE-ON-3.6-33.pkg"><img src="docs/images/download-en.svg" width="192" alt="Download for Mac (.pkg)"></a>
</p>

<h1 align="center">KEEP MOVING AND CODE ON</h1>

<p align="center">
  <a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · <a href="README.ja.md">日本語</a> · <a href="README.zh-Hans.md">简体中文</a> · <a href="README.zh-Hant.md">繁體中文</a><br>
  <a href="#permissions">Installation and permissions</a> · <a href="https://lazinessisthemotherof.dev/products/keep-moving-and-code-on/en/">User guide</a> · <a href="CONTRIBUTING.md">Contributing</a> · <a href="SECURITY.md">Security</a>
</p>

A free macOS menu bar app for keeping local tasks running when you close your MacBook. Use a timer or connect Codex, Claude Code, Antigravity or Gemini CLI. Optionally switch to your iPhone’s hotspot when you leave.

The [3.6 product specification](docs/APP_SPEC.md) explains when the app keeps your Mac awake, switches to a hotspot and restores a connection.

- **Heat and battery protection with the lid closed** — The app stops preventing sleep if the battery drops below 20%, the charge level is unavailable, or macOS reports a `serious` or `critical` thermal state.
- **Automatic hotspot switching** — An iPhone automation can turn on Personal Hotspot when your phone loses Wi-Fi. With auto-join enabled, your Mac tries to join the saved hotspot when it loses Wi-Fi. [Set up your hotspot](#remember-one-iphone)
- **Apple notarization** — The [3.6 build 33 installer](https://github.com/yooongZa/keep-moving-and-code-on/releases/tag/v3.6) (`.pkg`) is signed with Developer ID and notarized by Apple.

Version 3.6 supports English, Korean, Japanese, Simplified Chinese and Traditional Chinese. The Mac app uses its language setting in macOS. The QR guide follows the language preferences of the browser on your iPhone. [Release notes](docs/releases/3.6.md)

Choose a duration, then turn on the **Keep Awake timer** switch at the top. The default is one hour. Your Mac stays awake for the selected duration with the lid open or closed. Display sleep and the screen saver follow your Mac’s settings. Optional **Automatic task detection** keeps your Mac awake while a connected coding tool is working.

<a id="permissions"></a>

## Installation and permissions

**Release 3.6** · The [latest installer](https://github.com/yooongZa/keep-moving-and-code-on/releases/latest) is for Apple silicon MacBooks running macOS 26 or later.

1. Open the lid. If you’re updating, finish your tasks and timers and quit the app. Open the downloaded `.pkg`.
2. If macOS asks for administrator approval, confirm in the installer. The app includes a Keep Awake helper shared by all accounts on this Mac. It accepts requests from the active user, temporarily adjusts sleep settings and restores only what it changed. Your screen lock stays active.
3. Open the app from Applications and click **Get Started**. Choose a duration in the menu, then turn on **Keep Awake timer**. You can connect coding tools and an iPhone hotspot later.

### Optional features

| Feature | What to allow and why |
| --- | --- |
| [Automatic task detection](#verify-task-detection) | The app adds commands called hooks to your selected tools so they can report task starts and finishes. Review and trust only this app’s commands in Codex. Claude Code and Antigravity register automatically. |
| Start at login | Enable this at the bottom of Settings to open the app when you sign in. First launch leaves your existing preference unchanged. |
| [iPhone hotspot](#remember-one-iphone) | Location Services lets the app read Wi-Fi names to detect disconnections and identify your hotspot. It doesn’t collect coordinates. macOS manages Wi-Fi passwords. |
| QR code setup | Choose “Show QR Code” to share the guide and shortcut with your iPhone over the same Wi-Fi for up to five minutes. “Set Up Manually” skips Local Network access. |
| Use the Mac Wi-Fi menu | This option is off by default. Accessibility access allows control of your Mac. The app uses it to select a network from the Wi-Fi menu. |

Task detection runs on your Mac. With Codex connected, the app checks recent local history to recover ongoing tasks. Its task state excludes your prompts and replies. [What the app stores](SECURITY.md)

You can change Location Services, Local Network and Accessibility access in System Settings → Privacy & Security on your Mac. To revisit the guide in the app, choose Settings → Version → Show Guide Again.

### Build from source

Local builds support Apple silicon MacBooks running macOS 14 or later. Lid sensors and virtual displays depend on the model and macOS version. Test on your Mac before relying on remote access.

1. Install Xcode with its command line tools. Run this command in the source directory.

   ```sh
   /bin/zsh HotspotSwitch/build.sh --portable
   ```

   The script runs tests, downloads versioned build inputs, checks their SHA-256 digests and builds a locally signed app with its own Python runtime. The build prints the app path. Install the Keep Awake helper in step 3.
2. Move **KEEP MOVING AND CODE ON.app** to Applications before opening it. Keep this location stable because tools register absolute paths to the app. To move it later, disconnect the tools first.
3. The welcome screen introduces the **Keep Awake timer** switch and **Automatic task detection**. If the helper is missing, keep the lid open, choose **Install or Update Keep Awake Helper…** and approve the macOS installer. The menu opens automatically after installation. If the helper is already installed, click **Get Started**.

### Using the Keep Awake timer

1. Choose **15 min**, **30 min**, **1 hr**, **2 hr** or **Unlimited**. You can also choose **Custom…**, enter 1–1,440 minutes and click **Select**. Choosing a duration alone doesn’t start the timer.
2. Turn on the **Keep Awake timer** switch at the top to start. For a timed session, the app shows the time remaining and a progress bar. Add 30 minutes or 1 hour at a time, up to 24 hours remaining. Turn off the same switch to stop the timer, including **Unlimited** sessions.
3. Try a one-minute timer on a ventilated desk. The helper stops protection if the battery falls below 20%, its level is unavailable or the Mac reports high thermal pressure. Keep the vents clear while it runs.

Connecting or disconnecting the charger leaves the manual timer’s end time unchanged. When the timer ends, your Mac can sleep even while plugged in if no task, post-task delay or other setting keeps it awake.

While the app is running, the menu and **Settings → Prevent sleep** share your selected duration. You can start, extend or stop the same timer in either place. Choose **Automatic task detection** or **iPhone hotspot** near the bottom of the menu to open that tab.

To leave time for a remote connection after unplugging, turn on **Stay awake after unplugging** in **Settings → Prevent sleep**. This option is off by default. Under **Duration**, choose 10 (default), 20 or 30 minutes. You can use it without automatic task detection.

The next time you unplug, the timer starts even without a coding tool, provided no task, manual timer or post-task delay is active and protection is not paused. Reconnecting power ends this timer. If the app detects a task, task detection takes over. To switch to a manual timer, turn off the switch at the top, choose a duration and turn it back on.

To use **Automatic task detection**, connect a tool from the menu and verify detection. While the app is running, it prevents idle system sleep during detected tasks with the lid open. With the lid closed, the helper keeps your Mac awake. Work continues when the display turns off, the screen saver starts or the screen locks.

When the last task ends with the lid open, automatic protection ends immediately. With the lid closed, it continues for the delay you set, 20 minutes by default. Choose **No delay** for zero minutes. Your Mac may stay awake if the switch is on or another condition still applies.

Set up **iPhone hotspot** only if needed. Open **Settings → Version → Show Guide Again** for the four-step guide.

### Keep Awake status and remote displays

> **3.5.2** · The app logo (signal waves and a chain link) inside the laptop icon in the menu bar means your Mac is being kept awake. The logo also appears when another setting prevents sleep. If sleep prevention is off or the app can’t confirm its status, only the laptop outline appears. Hover over the icon to see which state applies.
>
> You won’t see banners when task detection is about to expire, Wi-Fi connects, you pause or resume Keep Awake, or an update is waiting to install. Check the menu for the remaining time near expiry and **Settings → Version** to see why installation is waiting.

- Even if another setting keeps your Mac awake, you can turn off **Keep Awake timer** to stop just the manual timer. The logo stays visible while a detected task or another setting still prevents sleep. If Keep Awake fails to start and you see **Set Up Again**, click it and follow the instructions.
- Turn on **Keep a virtual display awake with the lid closed** in **Settings → Remote display** to use it when the lid is closed and no other display is available. The app prevents its own virtual display from sleeping only while it keeps your Mac awake for a task, timer or post-task delay. It never wakes a sleeping display. If you turned the option off, it stays off after an update.

## Verify task detection

Open Settings → Automatic task detection → Tool setup and verification. Click a tool with an arrow to expand just its instructions. Click a screenshot to enlarge it.

- Codex — On first connection, open Codex Settings → Hooks → User configuration and review this app’s commands. Choose “Trust all” only if KEEP MOVING AND CODE ON suggests it and the list contains only this app’s six hooks. Otherwise, expand each entry. Trust only the exact command that runs `codex_awake.py` inside `KEEP MOVING AND CODE ON.app`. “Hook 1” is just the first entry for an event.
- Claude Code and Antigravity IDE — Connecting each tool registers its hooks automatically. Only Codex requires the approval steps above.

With Codex connected, approval status refreshes when you open Automatic task detection settings or the last page of Show Guide Again and whenever `hooks.json` or `config.toml` changes while either screen is open. This check does not read session history. Approval alone cannot confirm that the app received task signals.

Expand the approval count to see each of the six hooks. “Approval complete” means Codex trusts the commands. To verify detection, run a short task in each connected tool. For Claude Code and Antigravity, expand the row marked “Registered automatically” and try sending “Hello”. Look for “Start and end verified” next to the tool name after the reply finishes.

If a Claude Code or Antigravity task finishes undetected, expand that tool here and select “Task finished but not detected” for screenshots. In Claude’s Code tab, start a new local session in a trusted folder. In Antigravity’s agent panel, click + to start a new conversation and choose a project. Retry the short task in the affected tool.

Waiting or clicking “Recheck connections” alone never marks a task as missed. If detection is still uncertain, start a menu bar timer before closing the lid.

With Codex detection enabled, the app checks `~/.codex/sessions/` on this Mac once when you connect Codex, open this app (including after updates) or choose Recheck connections. It recovers ongoing tasks in recent main sessions from Codex Desktop and CLI. It never polls history or saves task content. Turning off Codex detection stops these checks. For other tools, the app restores saved active task state.

The app stops tracking a task after two hours without a matching signal. Tool events from Codex and Claude Code refresh the deadline when the conversation and task identifiers match. Expiration leaves the command running. If the lid is closed, the configured wait starts when the last task ends or expires.

During the last ten minutes of task detection, select **1 hr** in the menu and turn on **Keep Awake timer**. The hour starts when you turn on the switch. For long commands with no progress signals or tools that omit task identifiers, start a manual timer before you begin.

## Remember one iPhone

1. Open **Settings → iPhone hotspot** and allow Location access so the app can read the current Wi-Fi name.
2. Join your iPhone’s Personal Hotspot from the Mac Wi-Fi menu. Check that the name in the app matches your iPhone, then choose **Use this hotspot**.
3. Return to your regular Wi-Fi and enable **Auto-join when Wi-Fi disconnects** if desired. The app remembers the network name and security type for this Mac account. macOS handles the password.

Leave Wi-Fi on. Once your Mac loses its regular Wi-Fi connection, the app gives macOS a moment to reconnect before trying the registered hotspot.

New registrations allow auto-join even with no task running. Upgrades keep your previous setting. To connect remotely with an app such as Sill before starting a task, leave **Advanced → Only during tasks or timers** off. When it’s on, only detected tasks and manual timers qualify. The unplug timer alone won’t trigger a connection.

Plugging in, unplugging or closing the lid won’t switch networks. If macOS or you select another network, the app leaves it in place. Switching can briefly interrupt connections. The hotspot uses cellular data.

### Turn on Personal Hotspot when your iPhone disconnects from Wi-Fi (optional)

On your Mac, open **Settings → iPhone hotspot → Set up iPhone automation** and select your iOS version. Connect your iPhone to the same Wi-Fi, choose “Show QR Code” on the Mac and scan the code. To switch languages, use **Language** at the top of the guide. Open the file in Safari Downloads to add the shortcut. If you already added it, go straight to the steps below.

- **iOS 27 or later** adds shared shortcuts with automation turned off. In Shortcuts, touch and hold **HotspotSwitch Wi-Fi**, then tap **Edit**. Tap the blue arrow (›) next to **Is Disconnected**. Turn on the first two switches (**Run After Connection Interruption** and **Is Active**). Turn off **Confirm Before Run**. Check that “Automation is turned off” has disappeared.
- **iOS 26 or earlier** requires a separate automation. In Shortcuts, choose **Automation → + → Wi-Fi → Any Network → Is Disconnected → Run Immediately → Next**, then select **HotspotSwitch On**.
- **Builds without a QR code** show manual instructions on the Mac. Follow them to set up **Set Personal Hotspot → On** and the Wi-Fi disconnection trigger in Shortcuts.

With Personal Hotspot off, connect your iPhone to Wi-Fi, then disconnect. Personal Hotspot should turn on. With Any Network selected, this also happens when you leave your Mac behind.

## Update or remove

Starting with 3.5.1, you can choose **Settings → Version → Check for Updates…** even while tasks are running. Official releases use Sparkle to check for signed updates. Local builds have no update feed.

After approving an update, leave the app running. Installation waits for the lid to be open and for task recovery, detected tasks, timers and any post-task delay to finish. You can leave other settings that keep your Mac awake turned on.

**If Check for Updates… is dimmed in 3.4 or 3.5**, open the lid, finish your tasks and timers, quit the app and run the 3.6 installer from the top of this page.

If your 3.0 installation has no update feed, run the signed installer for the new version manually. After upgrading from 2.8 or 3.0, choose which integrations to migrate. The app backs up recognized hook settings and points them to its bundled scripts. It leaves custom commands in place and displays **Check settings**.

Routine updates preserve settings, registered commands and verification results for unchanged hooks. On relaunch the app checks which saved tasks and timers are still active. Review Codex commands again if they change or you revoke approval. The app never changes your approvals.

Open the lid, finish active tasks and stop all timers. In **Settings**, open the **Version** menu at the bottom. Install any available helper update. Before deleting the app, choose **Remove Integrations and Keep Awake Helper…**.

The app clears this account’s task integrations, saved hotspot and login item. Complete the administrator prompt to remove the Keep Awake helper for **all users** of this Mac. On a shared Mac, disconnect other users’ tool integrations in their accounts first. If a modified hook blocks removal, review that setting and its backup. After the installer finishes, quit the app, move it to the Trash and disable any iPhone automation in Shortcuts.

[Local data and backups](SECURITY.md) · [MIT license](LICENSE) · [Branding](BRANDING.md) · [Dependencies](THIRD_PARTY_NOTICES.md)
