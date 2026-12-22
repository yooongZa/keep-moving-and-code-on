import AppKit
import SwiftUI
import CoreLocation
import ServiceManagement
import ApplicationServices

@main
final class App: NSObject, NSApplicationDelegate, CLLocationManagerDelegate {
    static func main() {
        if CommandLine.arguments.contains("--screen-check") {
            RemoteScreen().check()
            return
        }
        if CommandLine.arguments.contains("--verify-resources") {
            guard AppLanguage.catalogsComplete else { print("Translation resources invalid"); exit(1) }
            guard MenuPreview.verifyResources() else { print("Menu screenshots invalid"); exit(1) }
            guard HookPicture.verifyResources() else { print("Task setup screenshots invalid"); exit(1) }
            guard PowerResources.verify() else { print("Power resources invalid"); exit(1) }
            if Bundle.main.object(forInfoDictionaryKey: "KMManualShortcuts") as? Bool != true && PhoneFiles(folder: Bundle.main.resourceURL) == nil {
                print("iPhone shortcut resources missing or invalid"); exit(1)
            }
            print("KEEP MOVING AND CODE ON 3.5.1 · resources verified · language=\(AppLanguage.current.rawValue)")
            return
        }
        if CommandLine.arguments.contains("--check") {
            print("Login item:", LoginItem(SMAppService.mainApp.status).rawValue)
            print("ExternalConnected:", externalPower().map(String.init) ?? "unknown")
            let location = CLLocationManager()
            print("Location authorization:", location.authorizationStatus.rawValue)
            print("Use Wi-Fi menu:", WiFiMenu.optedIn, "access:", AXIsProcessTrusted())
            let registered = HotspotProfile.decode(UserDefaults.standard.data(forKey: HotspotProfile.key)) != nil
            print("Work only:", HotspotProfile.workOnly(in: .standard, registered: registered))
            let power = PowerSnapshot.read()
            print("Keep awake after unplug:", power.unplugEnabled, "minutes:", power.unplugMinutes)
            let sample = ACPower.sample(power)
            let state = SettingsState(power: power)
            print("Saved hotspot:", registered)
            print("Power service:", power.service)
            print("Built-in Python:", PowerResources.interpreter.path.hasPrefix(Bundle.main.bundlePath + "/"))
            print("Power:", power.status)
            print("Menu:", state.powerTitle, "·", state.powerDetail)
            print("Watching lid:", sample.watchAngle(power), "angle:", HSLidSensor().angle())
            return
        }
        if CommandLine.arguments.contains("--test-connection") {
            let check = Connectivity()
            check.check { ok in
                print(ok ? "Apple connectivity check passed" : "No verified reply")
                exit(ok ? 0 : 1)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(9))
            exit(1)
        }
        let application = NSApplication.shared
        let delegate = App()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }

    private let location = CLLocationManager()
    private var item: NSStatusItem!
    @MainActor private lazy var popover = NSPopover()
    @MainActor private lazy var model = SettingsModel(
        read: { [unowned self] in self.currentSettings() },
        handle: { [weak self] in self?.applySetting($0) },
        approvals: CodexApprovalMonitor(queue: powerQueue))
    @MainActor private var settings: SettingsWindow?
    private var banner: NSPanel?
    private var status: Note = .ready
    private var paused = UserDefaults.standard.bool(forKey: "Paused")
    private var lastAuth: CLAuthorizationStatus?
    private var powerBusy = false
    private let powerQueue = DispatchQueue(label: "local.yongza.HotspotSwitch.settings", qos: .userInitiated)
    private var missingProviders = Set(WorkProvider.allCases)
    private var initialSetup: Timer?
    private var expiryTimer: Timer?
    private var warnedDeadline: TimeInterval?
    private var hookStatus: [String:String] = [:]
    private var recoveryFailed = false
    private var startingDetection = true
    private let reviewedUpgrade = "ReviewedBuiltInHooks19"
    private var editingPhone = false
    private var savingPhone = false
    private var phoneError: String?
    @MainActor private lazy var updater = AppUpdates()
    private var lastPowerNote: String?
    @MainActor private lazy var remote = RemoteScreen()
    @MainActor private lazy var ac = ACPower()
    private lazy var monitor: Monitor = Monitor { [weak self] note in
        guard let self, self.monitor.enabled else { return }
        self.display(note)
    }

    private var allowed: Bool {
        location.authorizationStatus == .authorizedAlways
    }
    func applicationDidFinishLaunching(_ note: Notification) {
        AppPreferences.prepare(.standard, previous: AppPreferences.previous)
        do { try Store.prepare() } catch { NSLog("KEEP MOVING AND CODE ON: directory unavailable") }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = MenuIcon.image()
        item.button?.target = self
        item.button?.action = #selector(toggleMenu)
        popover.behavior = .transient
        popover.animates = false
        ac.start { [weak self] message in self?.monitor.log(message) }
        monitor.start()
        let initial = PowerSnapshot.read()
        resumeTracking()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.checkDeadline() }
        }
        checkProviders(atLaunch: true)
        monitor.log("KEEP MOVING AND CODE ON v3.5.1 hook=\(initial.hook.rawValue) service=\(initial.service) resources=\(PowerResources.verify())")
        remote.start { [weak self] message in self?.monitor.log(message) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke),
            name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenOn),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        location.delegate = self
        updatePermission()
        updater.notify = { [weak self] message in
            self?.showBanner(message)
            self?.model.refresh()
        }
        updater.start()
        if !UserDefaults.standard.bool(forKey: AppPreferences.complete) {
            initialSetup = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in self?.checkFirstOpen() }
            }
            checkFirstOpen()
        }
    }

    @MainActor private func checkFirstOpen() {
        guard initialSetup != nil, !NSScreen.screens.isEmpty,
              PowerSnapshot.property("AppleClamshellState") != true else { return }
        initialSetup?.invalidate()
        initialSetup = nil
        if UserDefaults.standard.bool(forKey: AppPreferences.complete) {
            guard !model.state.upgrades.isEmpty else { return }
            model.beginGuide(.migration)
        } else {
            model.beginGuide(.firstRun)
        }
        openSettings(.power)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings(nil)
        return true
    }
    @MainActor @objc private func woke() {
        resumeTracking()
        checkFirstOpen()
        checkDeadline()
        monitor.wake()
    }
    private func resumeTracking() {
        powerQueue.async { [weak self] in
            let ok = PowerResources.run(.reconcile)
            DispatchQueue.main.async { [weak self] in
                if !ok { self?.powerNote(L("Open the lid and check task detection settings.")) }
            }
        }
    }

    @MainActor private func checkDeadline() {
        let current = PowerSnapshot.read()
        guard let minutes = current.expiring(at: Date().timeIntervalSince1970),
              current.nextExpiry != warnedDeadline, NSScreen.main != nil else { return }
        warnedDeadline = current.nextExpiry
        showBanner(L("Task detection expires in {0} min without activity. Use the menu to stay awake for an hour.", "\(minutes)"))
    }
    @objc private func screenOn() {
        monitor.wake()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.checkFirstOpen()
        }
    }
    @objc private func askForAccess() {
        if location.authorizationStatus == .notDetermined {
            NSApp.activate()
            location.requestWhenInUseAuthorization()
        } else if !allowed, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if item != nil { updatePermission() }
    }
    private func updatePermission() {
        guard lastAuth != location.authorizationStatus else { return }
        lastAuth = location.authorizationStatus
        monitor.log("location=\(allowed ? "allowed" : location.authorizationStatus == .notDetermined ? "pending" : "denied")")
        let denied = location.authorizationStatus == .denied || location.authorizationStatus == .restricted
        let reading = editingPhone || monitor.hotspot == nil
        monitor.setEnabled(allowed && (editingPhone || (!paused && monitor.hotspot != nil)),
                           discardTrip: denied || paused, readingOnly: reading)
        display(paused ? .paused : allowed ? .ready : .permission, popup: false)
    }
    @objc private func togglePause() {
        paused.toggle()
        UserDefaults.standard.set(paused, forKey: "Paused")
        lastAuth = nil
        updatePermission()
        if !paused && !allowed { askForAccess() }
    }
    func applicationWillTerminate(_ notification: Notification) { remote.stop(); ac.stop() }
    @MainActor @objc private func toggleRemote() { remote.toggle() }
    @objc private func toggleWorkOnly() {
        let current = UserDefaults.standard.bool(forKey: Monitor.workKey)
        UserDefaults.standard.set(!current, forKey: Monitor.workKey)
        monitor.log("workOnly=\(!current)")
    }
    @objc private func checkConnection() { monitor.checkConnection() }
    @objc private func loginSettings() { SMAppService.openSystemSettingsLoginItems() }
    @MainActor private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            switch LoginItem(service.status).change(to: enabled) {
            case .none: return
            case .openSettings: loginSettings(); return
            case .register: try service.register()
            case .unregister: try service.unregister()
            }
            let actual = LoginItem(service.status)
            monitor.log("login=\(actual.rawValue)")
            if actual == .needsApproval && enabled { loginSettings() }
        } catch {
            let actual = LoginItem(service.status)
            monitor.log("login=\(actual.rawValue) error=\((error as NSError).code)")
            if actual == (enabled ? .enabled : .disabled) || (!enabled && actual == .notFound) { return }
            if actual == .needsApproval && enabled { loginSettings(); return }
            let alert = NSAlert()
            alert.messageText = L("Couldn’t change the Open at Login setting.")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L("Open Login Items"))
            alert.addButton(withTitle: L("Close"))
            if alert.runModal() == .alertFirstButtonReturn { loginSettings() }
        }
    }
    private func powerNote(_ text: String) {
        lastPowerNote = text
        monitor.log(text)
        showBanner(text)
    }
    private func checkProviders(atLaunch: Bool = false, recover: Bool = false) {
        let recoveryRequested = atLaunch || recover
        if recoveryRequested { startingDetection = true }
        powerQueue.async { [weak self] in
            let status = PowerResources.providerStatus()
            let ok = !recoveryRequested || PowerResources.run(.recoverCodex)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hookStatus = status
                if recoveryRequested {
                    self.startingDetection = false
                    self.recoveryFailed = !ok
                    self.ac.poll()
                    self.monitor.wake()
                }
                self.missingProviders = Set(WorkProvider.allCases.filter { status[$0.rawValue] != "ready" })
                self.model.refresh(recovered: recoveryRequested && ok)
                if atLaunch && UserDefaults.standard.bool(forKey: AppPreferences.complete) &&
                        !UserDefaults.standard.bool(forKey: self.reviewedUpgrade) &&
                        !self.model.state.upgrades.isEmpty {
                    self.initialSetup = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                        DispatchQueue.main.async { [weak self] in self?.checkFirstOpen() }
                    }
                    self.checkFirstOpen()
                }
            }
        }
    }
    private func runPower(_ command: PowerResources.Command) {
        guard !powerBusy else { return }
        powerBusy = true
        lastPowerNote = nil
        powerQueue.async { [weak self] in
            let ok = PowerResources.run(command)
            if ok {
                switch command {
                case .manual, .endUnplug: PowerSnapshot.waitForTimerUpdate()
                default: break
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.powerBusy = false
                self.ac.poll()
                defer { self.model.refresh() }
                if case .cleanup = command {
                    guard ok else { self.powerNote(L("Removal stopped. Check your task detection settings.")); return }
                    self.setLaunchAtLogin(false)
                    self.monitor.forgetHotspot()
                    self.editPhone(false)
                    if self.remote.enabled { self.remote.toggle() }
                    WiFiMenu.optedIn = false
                    UserDefaults.standard.set(false, forKey: AppPreferences.complete)
                    guard PowerSnapshot.read().canMaintain,
                          NSWorkspace.shared.open(PowerResources.file(PowerResources.uninstaller)) else {
                        self.powerNote(L("Integrations removed. Try removing the power service again."))
                        return
                    }
                    self.powerNote(L("Finish removing the service in Installer, then quit the app."))
                } else if case .finish = command {
                    self.powerNote(ok ? L("Marked tasks as finished.") : L("The task list changed or the integration couldn’t be verified. Tasks remain active."))
                } else if case .grace = command {
                    if !ok { self.powerNote(L("Check how long your Mac stays awake after tasks finish.")) }
                } else if case .connect(let tool) = command {
                    self.checkProviders(recover: ok && tool == .codex)
                    if !ok {
                        self.powerNote(L("Check task detection settings for {0}.", tool.name))
                    } else if tool == .codex {
                        self.powerNote(L("Review the hook instructions in “{0}”.", SettingsPage.detection.name))
                    }
                } else if case .disconnect = command {
                    self.checkProviders()
                    if !ok { self.powerNote(L("Tool settings changed. The integration was kept.")) }
                } else if case .provider(let tool, let enabled) = command {
                    self.checkProviders(recover: ok && enabled && tool == .codex)
                    if !ok { self.powerNote(L("Check your task detection settings.")) }
                } else if command == .endUnplug {
                    if !ok { self.powerNote(L("Check the power service")) }
                } else if case .manual = command {
                    if !ok { self.powerNote(L("Check the manual Keep Awake timer.")) }
                } else if ok {
                    self.powerNote(command == .pause ? L("Keep Awake paused.") : L("Keep Awake resumed."))
                } else {
                    self.powerNote(L("Power setup failed. Check the “{0}” tab.", SettingsPage.power.name))
                }
            }
        }
    }
    @objc private func finishWork() {
        guard !powerBusy else { return }
        let power = PowerSnapshot.read()
        guard power.hook == .integrated, let token = power.workToken else { return }
        let dialog = NSAlert()
        dialog.messageText = L("Have all detected tasks finished?")
        let result = power.lidClosed != true || power.graceMinutes == 0 ? L("Automatic Keep Awake ends immediately.") :
            L("Your Mac will stay awake for another {0} min.", "\(power.graceMinutes)")
        dialog.informativeText = result + L(" Your manual timer remains unchanged.")
        dialog.addButton(withTitle: L("Cancel"))
        dialog.addButton(withTitle: L("Mark Tasks as Finished"))
        if dialog.runModal() == .alertSecondButtonReturn { runPower(.finish(token)) }
    }
    @MainActor private func powerAction() {
        guard !powerBusy else { return }
        let power = PowerSnapshot.read()
        if power.service == "missing" || power.needsRepair { manageService(remove: false); return }
        if power.paused { runPower(.resume); return }
        if confirm(L("Pause Keep Awake?"), L("With the lid closed, your Mac may sleep and disconnect your remote session."), L("Pause")) {
            runPower(.pause)
        }
    }

    @MainActor private func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    @MainActor private func confirmTimerStop(_ power: PowerSnapshot) -> Bool {
        power.lidClosed == false || confirm(L("Stop the Keep Awake timer?"),
            L("Your remote session may disconnect if your Mac goes to sleep."), L("Stop Timer"))
    }

    @MainActor private func manageService(remove: Bool) {
        let state = PowerSnapshot.read()
        guard !powerBusy, PowerResources.verify(), state.lidClosed == false, !savingPhone,
              state.service == "missing" || state.canMaintain else {
            powerNote(L("Open the lid and try again after your tasks and Keep Awake sessions end."))
            return
        }
        if remove {
            guard confirm(L("Remove integrations and the power service?"),
                L("This removes task detection, the login item and the saved hotspot for this account, then opens the power service uninstaller for all users on this Mac. Turn off iPhone automations in Shortcuts."),
                L("Disconnect and Remove…")) else { return }
            guard PowerSnapshot.read().canMaintain else { return }
            runPower(.cleanup)
        } else {
            guard confirm(L("Install the power service?"),
                L("The service temporarily keeps your Mac awake when you close the lid during a task. The screen stays locked. Installation and updates require administrator approval."),
                L("Continue Installation…")) else { return }
            if !NSWorkspace.shared.open(PowerResources.file(PowerResources.package)) {
                powerNote(L("Couldn’t open the power service installer."))
            }
        }
    }

    @MainActor private func markSetupReviewed() {
        UserDefaults.standard.set(true, forKey: AppPreferences.complete)
        UserDefaults.standard.set(true, forKey: reviewedUpgrade)
    }

    @MainActor private func closeWelcome() {
        if !model.reviewingGuide { markSetupReviewed() }
        model.showWelcome = false
    }

    @MainActor private func completeWelcome(_ selected: Set<WorkProvider>) {
        guard !powerBusy, let tools = model.guideRequests(selected),
              PowerSnapshot.read().serviceReady else { return }
        powerBusy = true
        lastPowerNote = nil
        let complete: @Sendable @MainActor ([WorkProvider]) -> Void = { [weak self] failed in
            guard let self else { return }
            self.powerBusy = false
            self.checkProviders(recover: tools.contains(.codex) && !failed.contains(.codex))
            defer { self.model.refresh() }
            let ready = PowerSnapshot.read().serviceReady
            self.model.recordGuideResult(requested: tools, failed: Set(failed))
            guard failed.isEmpty, ready else {
                self.powerNote(failed.isEmpty ? L("Check the power service and retry.") :
                    L("Check settings and retry · ") + failed.map(\.name).joined(separator: ", "))
                return
            }
            self.closeWelcome()
            self.model.page = .detection
            if self.model.guideConnected.contains(.codex) {
                self.powerNote(L("Review the hook instructions in “{0}”.", SettingsPage.detection.name))
            }
        }
        powerQueue.async {
            let failed = WorkProvider.allCases.filter { tools.contains($0) && !PowerResources.run(.connect($0)) }
            DispatchQueue.main.async { complete(failed) }
        }
    }

    private func editPhone(_ editing: Bool) {
        editingPhone = editing
        phoneError = nil
        lastAuth = nil
        updatePermission()
    }

    @MainActor private func remember(_ wifi: WiFi) {
        guard !savingPhone, editingPhone, allowed, currentSettings().candidate == wifi else { return }
        savingPhone = true
        let first = monitor.hotspot == nil
        monitor.remember(wifi) { [weak self] saved in
            guard let self else { return }
            self.savingPhone = false
            if saved {
                if first {
                    self.paused = false
                    UserDefaults.standard.set(false, forKey: "Paused")
                }
                self.editPhone(false)
                if !self.paused { self.display(.phone, popup: false) }
            } else if self.model.hotspotVisible {
                self.phoneError = L("The connection changed. Check your current Wi-Fi network.")
            } else {
                // A save can finish after the user leaves the tab or closes the window.
                // Release read-only mode so the previous profile can switch again.
                self.editPhone(false)
            }
            self.model.refresh()
        }
    }

    @objc private func viewLog() { NSWorkspace.shared.open(Store.logURL) }
    @objc private func toggleMenuAccess() {
        if WiFiMenu.optedIn && AXIsProcessTrusted() {
            WiFiMenu.optedIn = false
            return
        }
        let alert = NSAlert()
        alert.messageText = L("Select networks from the Wi-Fi menu?")
        alert.informativeText = L("The app can use the Wi-Fi menu to connect to your hotspot or restore Wi-Fi if that fails. Accessibility access lets the app control your Mac. Keep the Wi-Fi icon visible in the menu bar.")
        alert.addButton(withTitle: AXIsProcessTrusted() ? L("Enable") : L("Request Access"))
        alert.addButton(withTitle: L("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { WiFiMenu.optedIn = false; return }
        WiFiMenu.optedIn = true
        if !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
    }
    @MainActor @objc private func quit() {
        guard !powerBusy else { return }
        if updater.waiting || PowerSnapshot.read().hook == .integrated {
            let alert = NSAlert()
            alert.messageText = L("Quit KEEP MOVING AND CODE ON?")
            alert.informativeText = L("Lid detection, the virtual display and automatic Wi-Fi switching will stop. Your remote session may disconnect. The manual timer stays active until it expires.")
            if updater.waiting {
                alert.informativeText = L("Quitting now may install the update. Keep the app open to wait.") + "\n\n" + alert.informativeText
            }
            alert.addButton(withTitle: L("Quit"))
            alert.addButton(withTitle: L("Cancel"))
            if alert.runModal() != .alertFirstButtonReturn { return }
        }
        NSApp.terminate(nil)
    }

    @MainActor @objc private func toggleMenu() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        model.refresh()
        let view = StatusMenu(model: model, select: { [weak self] page in
            self?.openSettings(page ?? .power)
        }, quit: { [weak self] in
            self?.popover.performClose(nil)
            self?.quit()
        })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.contentSize = host.view.fittingSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @MainActor private func currentSettings() -> SettingsState {
        var power = PowerSnapshot.read()
        power.idleSleepPrevented = ac.idleSleepPrevented
        if startingDetection {
            power.codexHistory = "checking"
            power.codexTrust = nil
            power.codexHookChecks = [:]
        } else if (recoveryFailed || power.codexHistory == nil) && hookStatus["codex"] == "ready" {
            power.codexHistory = "unavailable"
            power.codexTrust = "unknown"
            power.codexHookChecks = [:]
        }
        // The daemon reports idle before there is a request. Show why a
        // new request would be declined even when the lid is still open.
        if ["idle", "expired"].contains(power.service), power.hook == .integrated, !power.paused {
            let sample = ACPower.sample(power)
            if !sample.safe { power.service = "thermal" }
            else if let capacity = sample.capacity, capacity < 20 { power.service = "low-battery" }
            else if sample.capacity == nil { power.service = "battery-unknown" }
        }
        var snapshot = SettingsState(power: power, busy: powerBusy,
            installing: false, missingProviders: missingProviders, message: lastPowerNote, note: status, allowed: allowed,
            automatic: !paused, workOnly: UserDefaults.standard.bool(forKey: Monitor.workKey),
            wifiMenu: WiFiMenu.optedIn, accessibility: AXIsProcessTrusted(),
            remoteEnabled: remote.enabled, remoteStatus: remote.status, remoteDisplay: remote.displayState)

        snapshot.hookStatus = hookStatus
        snapshot.hotspot = monitor.hotspot
        snapshot.editingPhone = editingPhone
        snapshot.savingPhone = savingPhone
        snapshot.phoneError = phoneError
        snapshot.updateAvailable = updater.configured
        snapshot.updateDelay = updater.waiting ? power.updateDelay : nil
        snapshot.serviceUpdate = power.needsRepair || (power.service != "missing" && !PowerResources.installedHelperMatches(allowLegacy: false))
        if power.lidClosed == false && power.hasAutoWork {
            snapshot.lidSensorReady = HSLidSensor().angle() >= 0
        }
        snapshot.currentLink = monitor.currentLink
        snapshot.loginItem = LoginItem(SMAppService.mainApp.status)
        let id = CGMainDisplayID()
        if remote.enabled && power.lidClosed == true && id != kCGNullDirectDisplay &&
            CGDisplayIsActive(id) != 0 && HSRemoteLight.isVirtual(id) {
            let vendor = CGDisplayVendorNumber(id)
            let product = CGDisplayModelNumber(id)
            if !RemoteScreenPlan.isPlaceholder(vendor: vendor, model: product) {
                if vendor == 4711 && product == 2202 { snapshot.virtualName = L("Remote Display") }
                else if vendor == 20753 && product == 2 && NSScreen.screens.contains(where: {
                    $0.localizedName == "Sill Desktop" &&
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == id
                }) { snapshot.virtualName = "Sill Desktop" }
                else { snapshot.virtualName = L("Virtual Display") }
                if let mode = CGDisplayCopyDisplayMode(id) {
                    snapshot.resolution = "\(mode.pixelWidth) × \(mode.pixelHeight)"
                }
            }
        }
        return snapshot
    }

    @MainActor private func openSettings(_ page: SettingsPage?) {
        if popover.isShown { popover.performClose(nil) }
        checkProviders()
        if settings == nil { settings = SettingsWindow(model) }
        settings?.show(page)
        if model.page == .hotspot && monitor.hotspot == nil && !editingPhone && allowed {
            editPhone(true)
            model.refresh()
        }
    }

    @MainActor private func applySetting(_ action: SettingsAction) {
        switch action {
        case .refreshHooks:
            guard !startingDetection, !powerBusy else { return }
            lastPowerNote = nil
            checkProviders(recover: true)
            model.refresh()
        case .power: powerAction()
        case .remove: manageService(remove: true)
        case .updateService: manageService(remove: false)
        case .updateApp: updater.check()
        case .getStarted:
            model.refresh()
            guard model.canGetStarted else { return }
            UserDefaults.standard.set(true, forKey: AppPreferences.complete)
            model.finishFirstRun { [weak self] in
                guard let self else { return }
                self.settings?.window?.close()
                if !self.popover.isShown { self.toggleMenu() }
            }
        case .welcome(let tools):
            completeWelcome(tools)
        case .finishGuide(let hotspot):
            guard !powerBusy, model.showWelcome, model.guideStep == 4 else { return }
            closeWelcome()
            if hotspot { model.page = .hotspot }
        case .skipSetup:
            guard !powerBusy, model.showWelcome else { return }
            if model.guideMode == .firstRun {
                UserDefaults.standard.set(true, forKey: AppPreferences.complete)
                model.finishFirstRun(skipping: true) { [weak self] in self?.settings?.window?.close() }
            } else {
                closeWelcome()
            }
        case .editPhone(let editing):
            guard !savingPhone, editingPhone != editing else { return }
            editPhone(editing)
            if editing && !allowed { askForAccess() }
        case .remember(let wifi): remember(wifi)
        case .forget:
            guard !savingPhone, confirm(L("Forget this hotspot?"), L("Your current connection stays active. Automatic switching will stop."), L("Forget")) else { return }
            monitor.forgetHotspot()
            editPhone(false)
        case .finish: if !powerBusy && !PowerSnapshot.read().paused { finishWork() }
        case .unplugEnabled(let enabled):
            let state = currentSettings()
            guard state.canConfigure, enabled || !state.timer.afterUnplug || confirmTimerStop(state.power) else { return }
            UserDefaults.standard.set(enabled, forKey: UnplugTimer.enabledKey)
            ac.poll()
            model.refresh()
        case .unplugMinutes(let minutes):
            guard currentSettings().canConfigure, UnplugTimer.presets.contains(minutes) else { return }
            UserDefaults.standard.set(minutes, forKey: UnplugTimer.minutesKey)
            model.refresh()
        case .grace(let minutes):
            let state = currentSettings()
            guard state.canConfigure, GracePeriod.range.contains(minutes),
                  minutes != state.power.graceMinutes else { return }
            runPower(.grace(minutes))
        case .provider(let tool, let enabled):
            guard currentSettings().canConfigure else { return }
            if enabled && !currentSettings().power.serviceReady {
                powerNote(L("Check the power service first."))
                return
            }
            if enabled && missingProviders.contains(tool) {
                let alert = NSAlert()
                alert.messageText = L("Detect {0} tasks automatically?", tool.name)
                alert.informativeText = L("This adds commands to your {0} settings to report when tasks start and finish.", tool.name)
                if hookStatus[tool.rawValue] == "upgrade" {
                    alert.informativeText = L("Your existing commands will be backed up and switched to the built-in detector.")
                }
                if tool == .codex {
                    alert.informativeText += "\n\n" + SettingsState.codexHistoryNotice
                }
                alert.addButton(withTitle: L("Connect"))
                alert.addButton(withTitle: L("Cancel"))
                if alert.runModal() == .alertFirstButtonReturn { runPower(.connect(tool)) }
            } else if enabled { runPower(.provider(tool, true)) }
            else {
                guard !currentSettings().power.activeProviders.contains(tool) ||
                    confirm(L("Disconnect task detection?"),
                            L("Protection for this tool’s running tasks will end."),
                            L("Disconnect")) else { return }
                runPower(.disconnect(tool))
            }
        case .manual(let mode):
            let state = currentSettings()
            guard state.allowsManual(mode) else { return }
            guard mode != .stop || confirmTimerStop(state.power) else { return }
            runPower(mode == .stop && state.timer.afterUnplug ? .endUnplug : .manual(mode))
        case .automatic(let value): if value == paused { togglePause() }
        case .workOnly(let value): if value != UserDefaults.standard.bool(forKey: Monitor.workKey) { toggleWorkOnly() }
        case .wifiMenu(let value): if value != (WiFiMenu.optedIn && AXIsProcessTrusted()) { toggleMenuAccess() }
        case .remote(let value): if value != remote.enabled { toggleRemote() }
        case .location: askForAccess()
        case .check: if allowed && !paused { checkConnection() }
        case .launchAtLogin(let enabled): setLaunchAtLogin(enabled)
        case .login: loginSettings()
        case .log: viewLog()
        }
    }

    private func display(_ note: Note, popup: Bool = true) {
        status = note
        item.button?.toolTip = "KEEP MOVING AND CODE ON · " + note.message
        if popup && ![.switching, .phone, .home, .skipped, .retrying, .testing].contains(note) {
            showBanner(note.message)
        }
    }
    private func showBanner(_ message: String) {
        guard let screen = NSScreen.main else { return }
        banner?.orderOut(nil)
        let text = NSTextField(labelWithString: message)
        text.font = .systemFont(ofSize: 14, weight: .medium)
        text.sizeToFit()
        text.setFrameOrigin(NSPoint(x: 17, y: 15))
        let size = NSSize(width: text.frame.width + 34, height: text.frame.height + 30)
        let bounds = screen.visibleFrame
        let rect = NSRect(x: bounds.maxX - size.width - 14, y: bounds.maxY - size.height - 14,
                          width: size.width, height: size.height)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let glass = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        glass.material = .popover
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 13
        glass.layer?.masksToBounds = true
        glass.addSubview(text)
        panel.contentView = glass
        panel.orderFrontRegardless()
        banner = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak panel] in
            if self?.banner === panel { panel?.orderOut(nil); self?.banner = nil }
        }
    }
}
