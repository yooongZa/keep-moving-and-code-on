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
            guard PowerResources.verify() else { print("Power resources invalid"); exit(1) }
            if Bundle.main.object(forInfoDictionaryKey: "KMManualShortcuts") as? Bool != true && PhoneFiles(folder: Bundle.main.resourceURL) == nil {
                print("iPhone shortcut resources missing or invalid"); exit(1)
            }
            print("KEEP MOVING AND CODE ON 3.0.1 · power resources verified")
            return
        }
        if CommandLine.arguments.contains("--check") {
            print("Login item:", LoginItem(SMAppService.mainApp.status).rawValue)
            print("ExternalConnected:", externalPower().map(String.init) ?? "unknown")
            let location = CLLocationManager()
            print("Location authorization:", location.authorizationStatus.rawValue)
            print("Use Wi-Fi menu:", WiFiMenu.optedIn, "access:", AXIsProcessTrusted())
            print("Work only:", UserDefaults.standard.object(forKey: Monitor.workKey) as? Bool ?? true)
            let power = PowerSnapshot.read()
            let sample = ACPower.sample(power)
            var state = SettingsState(power: power, powerSource: "")
            state.keepOnAC = UserDefaults.standard.object(forKey: AppPreferences.ac) as? Bool ?? AppPreferences.previous
            print("Saved hotspot:", HotspotProfile.decode(UserDefaults.standard.data(forKey: HotspotProfile.key)) != nil)
            print("Power service:", power.service, "AC idle:", state.keepOnAC)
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
        handle: { [weak self] in self?.applySetting($0) })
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
        monitor.powerChanged = { [weak self] in self?.ac.poll() }
        monitor.start()
        let initial = PowerSnapshot.read()
        resumeTracking()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.checkDeadline() }
        }
        checkProviders(atLaunch: true)
        monitor.log("KEEP MOVING AND CODE ON v3.0.1 hook=\(initial.hook.rawValue) service=\(initial.service) resources=\(PowerResources.verify())")
        remote.poweredProtection = { [weak self] in self?.ac.holding == true }
        remote.start { [weak self] message in self?.monitor.log(message) }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke),
            name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenOn),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        location.delegate = self
        updatePermission()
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
        model.showWelcome = true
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
            guard !PowerResources.run(.reconcile) else { return }
            DispatchQueue.main.async { [weak self] in
                self?.powerNote(L("덮개를 열고 작업 감지 설정을 확인하세요.", "Open the lid and check task detection settings."))
            }
        }
    }
    @MainActor private func checkDeadline() {
        let current = PowerSnapshot.read()
        guard let minutes = current.expiring(at: Date().timeIntervalSince1970),
              current.nextExpiry != warnedDeadline, NSScreen.main != nil else { return }
        warnedDeadline = current.nextExpiry
        showBanner(L("활동 신호가 없으면 \(minutes)분 후 감지가 끝납니다. 메뉴에서 1시간 연장할 수 있습니다.",
                     "Task detection expires in \(minutes) min without activity. Use the menu to stay awake for an hour."))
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
            alert.messageText = L("로그인 시 자동 실행을 변경하지 못했습니다.", "Couldn’t change the Open at Login setting.")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: L("로그인 항목 열기", "Open Login Items"))
            alert.addButton(withTitle: L("닫기", "Close"))
            if alert.runModal() == .alertFirstButtonReturn { loginSettings() }
        }
    }
    private func powerNote(_ text: String) {
        lastPowerNote = text
        monitor.log(text)
        showBanner(text)
    }
    private func checkProviders(atLaunch: Bool = false) {
        powerQueue.async { [weak self] in
            let status = PowerResources.providerStatus()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.hookStatus = status
                self.missingProviders = Set(WorkProvider.allCases.filter { status[$0.rawValue] != "ready" })
                self.model.refresh()
                if atLaunch && UserDefaults.standard.bool(forKey: AppPreferences.complete) &&
                        !UserDefaults.standard.bool(forKey: self.reviewedUpgrade) &&
                        !self.model.state.upgrades.isEmpty {
                    self.model.upgrading = true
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
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.powerBusy = false
                self.ac.poll()
                defer { self.model.refresh() }
                if case .cleanup = command {
                    guard ok else { self.powerNote(L("작업 도구 설정을 확인하세요. 서비스 제거를 중단했습니다.", "Removal stopped. Check your task detection settings.")); return }
                    self.setLaunchAtLogin(false)
                    self.monitor.forgetHotspot()
                    self.editPhone(false)
                    if self.remote.enabled { self.remote.toggle() }
                    WiFiMenu.optedIn = false
                    UserDefaults.standard.set(false, forKey: AppPreferences.ac)
                    UserDefaults.standard.set(false, forKey: AppPreferences.complete)
                    guard PowerSnapshot.read().canMaintain,
                          NSWorkspace.shared.open(PowerResources.file(PowerResources.uninstaller)) else {
                        self.powerNote(L("연동을 해제했습니다. 전원 서비스 제거를 다시 시도하세요.", "Integrations removed. Try removing the power service again."))
                        return
                    }
                    self.powerNote(L("설치 프로그램에서 제거를 마친 뒤 앱을 종료하세요.", "Finish removing the service in Installer, then quit the app."))
                } else if case .finish = command {
                    self.powerNote(ok ? L("작업을 종료 처리했습니다.", "Marked tasks as finished.") : L("작업 목록이 바뀌었거나 연동을 확인할 수 없습니다. 기존 작업을 유지합니다.", "The task list changed or the integration couldn’t be verified. Tasks remain active."))
                } else if case .grace = command {
                    if !ok { self.powerNote(L("작업 종료 후 유지 시간을 확인해 주세요.", "Check how long your Mac stays awake after tasks finish.")) }
                } else if case .connect(let tool) = command {
                    self.checkProviders()
                    if ok && tool == .codex {
                        self.powerNote(L("Codex 설정의 Hooks에서 명령을 승인하세요.", "Approve the commands in Codex Settings → Hooks."))
                        return
                    }
                    self.powerNote(ok ? L("\(tool.name)을 다시 실행하면 작업 감지를 시작합니다.", "Restart \(tool.name) to start detecting tasks.") :
                        L("\(tool.name)의 작업 감지 설정을 확인해 주세요.", "Check task detection settings for \(tool.name)."))
                } else if case .disconnect = command {
                    self.checkProviders()
                    if !ok { self.powerNote(L("도구 설정이 바뀌어 연동을 해제하지 못했습니다.", "Tool settings changed. The integration was kept.")) }
                } else if case .provider = command {
                    if !ok { self.powerNote(L("작업 감지 설정을 확인해 주세요.", "Check your task detection settings.")) }
                } else if case .manual = command {
                    if !ok { self.powerNote(L("수동 잠자기 방지 상태를 확인해 주세요.", "Check the manual Keep Awake timer.")) }
                } else if ok {
                    self.powerNote(command == .pause ? L("잠자기 방지를 일시 정지했습니다.", "Keep Awake paused.") : L("잠자기 방지를 다시 시작했습니다.", "Keep Awake resumed."))
                } else {
                    self.powerNote(L("전원 관리 설정을 완료하지 못했습니다. 작업 유지 탭에서 상태를 확인하세요.", "Power setup failed. Check the Keep Awake tab."))
                }
            }
        }
    }
    @objc private func finishWork() {
        guard !powerBusy else { return }
        let power = PowerSnapshot.read()
        guard power.hook == .integrated, let token = power.workToken else { return }
        let dialog = NSAlert()
        dialog.messageText = L("자동으로 감지한 작업이 모두 끝났나요?", "Have all detected tasks finished?")
        let result = power.lidClosed != true || power.graceMinutes == 0 ? L("대기 없이 자동 보호를 끝냅니다.", "Automatic Keep Awake ends immediately.") :
            L("지금부터 \(power.graceMinutes)분 동안 잠자기를 막습니다.", "Your Mac will stay awake for another \(power.graceMinutes) min.")
        dialog.informativeText = result + L(" 수동으로 지정한 시간은 유지됩니다.", " Your manual timer remains unchanged.")
        dialog.addButton(withTitle: L("취소", "Cancel"))
        dialog.addButton(withTitle: L("작업 종료 처리", "Mark Tasks as Finished"))
        if dialog.runModal() == .alertSecondButtonReturn { runPower(.finish(token)) }
    }
    @MainActor private func powerAction() {
        guard !powerBusy else { return }
        let power = PowerSnapshot.read()
        if power.service == "missing" || power.needsRepair { manageService(remove: false); return }
        if power.paused { runPower(.resume); return }
        if confirm(L("잠자기 방지를 일시 정지할까요?", "Pause Keep Awake?"), L("덮개가 닫혀 있으면 Mac이 잠들어 원격 연결이 끊길 수 있습니다.", "With the lid closed, your Mac may sleep and disconnect your remote session."), L("일시 정지", "Pause")) {
            runPower(.pause)
        }
    }

    @MainActor private func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.addButton(withTitle: action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    @MainActor private func manageService(remove: Bool) {
        let state = PowerSnapshot.read()
        guard !powerBusy, PowerResources.verify(), state.lidClosed == false, !savingPhone,
              state.service == "missing" || state.canMaintain else {
            powerNote(L("덮개를 열고 작업과 잠자기 방지가 끝난 뒤 다시 시도하세요.", "Open the lid and try again after your tasks and Keep Awake sessions end."))
            return
        }
        if remove {
            guard confirm(L("연동과 전원 서비스를 제거할까요?", "Remove integrations and the power service?"),
                L("이 계정의 작업 감지, 로그인 항목, 핫스팟 등록을 해제한 뒤 Mac 전체의 전원 서비스 제거 창을 엽니다. iPhone 자동화는 단축어 앱에서 끄세요.", "This removes task detection, the login item and the saved hotspot for this account, then opens the power service uninstaller for all users on this Mac. Turn off iPhone automations in Shortcuts."),
                L("연동 해제 및 제거…", "Disconnect and Remove…")) else { return }
            guard PowerSnapshot.read().canMaintain else { return }
            runPower(.cleanup)
        } else {
            guard confirm(L("전원 서비스를 설치할까요?", "Install the power service?"),
                L("작업 중 덮개를 닫으면 이 Mac의 잠자기를 일시적으로 막습니다. 화면 잠금은 유지합니다. 설치와 업데이트에는 관리자 인증이 필요합니다.", "The service temporarily keeps your Mac awake when you close the lid during a task. The screen stays locked. Installation and updates require administrator approval."),
                L("설치 계속…", "Continue Installation…")) else { return }
            if !NSWorkspace.shared.open(PowerResources.file(PowerResources.package)) {
                powerNote(L("전원 관리 설치 창을 열 수 없습니다.", "Couldn’t open the power service installer."))
            }
        }
    }

    @MainActor private func closeWelcome() {
        UserDefaults.standard.set(true, forKey: AppPreferences.complete)
        UserDefaults.standard.set(true, forKey: reviewedUpgrade)
        model.showWelcome = false
        model.upgrading = false
    }

    @MainActor private func completeWelcome(_ tools: Set<WorkProvider>, login: Bool, hotspot: Bool) {
        guard !powerBusy, PowerSnapshot.read().serviceReady else { return }
        powerBusy = true
        lastPowerNote = nil
        let complete: @Sendable @MainActor ([WorkProvider]) -> Void = { [weak self] failed in
            guard let self else { return }
            self.powerBusy = false
            self.checkProviders()
            defer { self.model.refresh() }
            guard failed.isEmpty, PowerSnapshot.read().serviceReady else {
                self.powerNote(failed.isEmpty ? L("전원 서비스를 확인하고 다시 시도하세요.", "Check the power service and retry.") :
                    L("설정을 확인한 뒤 다시 연결하세요 · ", "Check settings and retry · ") + failed.map(\.name).joined(separator: ", "))
                return
            }
            self.closeWelcome()
            if login { self.setLaunchAtLogin(true) }
            self.model.page = hotspot ? .hotspot : .power
            if tools.contains(.codex) {
                self.powerNote(L("Codex 설정의 Hooks에서 명령을 승인하세요.", "Approve the commands in Codex Settings → Hooks."))
            } else if !tools.isEmpty {
                self.powerNote(L("연결한 도구를 다시 실행하세요.", "Restart the tools you connected."))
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
            } else { self.phoneError = L("연결이 바뀌었습니다. 현재 Wi-Fi를 다시 확인하세요.", "The connection changed. Check your current Wi-Fi network.") }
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
        alert.messageText = L("Mac의 Wi-Fi 메뉴에서 자동으로 선택할까요?", "Select networks from the Wi-Fi menu?")
        alert.informativeText = L("이 기능은 화면이 켜져 있을 때 메뉴 막대의 Wi-Fi 아이콘을 눌러 등록한 핫스팟 또는 출발 전에 쓰던 Wi-Fi만 선택합니다. macOS의 손쉬운 사용 권한을 허용하면 앱이 Mac을 제어할 수 있습니다. Wi-Fi 아이콘을 메뉴 막대에 표시해 두세요.", "When the screen is on, the app can use the Wi-Fi menu to select your saved hotspot or previous network. Accessibility access lets the app control your Mac. Keep the Wi-Fi icon visible in the menu bar.")
        alert.addButton(withTitle: AXIsProcessTrusted() ? L("사용", "Enable") : L("권한 요청", "Request Access"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { WiFiMenu.optedIn = false; return }
        WiFiMenu.optedIn = true
        if !AXIsProcessTrusted() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
    }
    @objc private func quit() {
        guard !powerBusy else { return }
        if PowerSnapshot.read().hook == .integrated {
            let alert = NSAlert()
            alert.messageText = L("KEEP MOVING AND CODE ON을 종료할까요?", "Quit KEEP MOVING AND CODE ON?")
            alert.informativeText = L("덮개 닫힘 감지와 가상 화면, Wi-Fi 자동 전환이 중단됩니다. 원격 연결이 끊길 수 있습니다. 수동 잠자기 방지는 설정한 시간까지 유지됩니다.", "Lid detection, the virtual display and automatic Wi-Fi switching will stop. Your remote session may disconnect. The manual timer stays active until it expires.")
            alert.addButton(withTitle: L("종료", "Quit"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            if alert.runModal() != .alertFirstButtonReturn { return }
        }
        NSApp.terminate(nil)
    }

    @MainActor @objc private func toggleMenu() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        model.refresh()
        let view = StatusMenu(model: model, select: { [weak self] page in
            self?.openSettings(page)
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
        // The daemon reports idle before there is a request. Show why a
        // new request would be declined even when the lid is still open.
        if ["idle", "expired"].contains(power.service), power.hook == .integrated, !power.paused {
            let sample = ACPower.sample(power)
            if !sample.safe { power.service = "thermal" }
            else if let capacity = sample.capacity, capacity < 20 { power.service = "low-battery" }
            else if sample.capacity == nil { power.service = "battery-unknown" }
        }
        let source = ac.holding && power.lidClosed == true ? L("전원이 연결된 동안 깨어 있습니다.", "Your Mac stays awake while plugged in.") : ac.status
        var snapshot = SettingsState(power: power, powerSource: source, busy: powerBusy,
            installing: false, missingProviders: missingProviders, message: lastPowerNote, note: status, allowed: allowed,
            automatic: !paused, workOnly: UserDefaults.standard.bool(forKey: Monitor.workKey),
            wifiMenu: WiFiMenu.optedIn, accessibility: AXIsProcessTrusted(), trip: Store.read(),
            remoteEnabled: remote.enabled, remoteStatus: remote.status)

        snapshot.hookStatus = hookStatus
        snapshot.hotspot = monitor.hotspot
        snapshot.editingPhone = editingPhone
        snapshot.savingPhone = savingPhone
        snapshot.phoneError = phoneError
        snapshot.keepOnAC = AppPreferences.keepOnAC
        snapshot.updateAvailable = updater.configured
        snapshot.serviceUpdate = power.needsRepair || (power.service != "missing" && !PowerResources.installedHelperMatches(allowLegacy: false))
        if power.lidClosed == false && (power.active > 0 || (snapshot.keepOnAC && power.externalPowerConnected == true)) {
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
                if vendor == 4711 && product == 2202 { snapshot.virtualName = L("원격 화면", "Remote Display") }
                else if vendor == 20753 && product == 2 && NSScreen.screens.contains(where: {
                    $0.localizedName == "Sill Desktop" &&
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == id
                }) { snapshot.virtualName = "Sill Desktop" }
                else { snapshot.virtualName = L("가상 화면", "Virtual Display") }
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
        case .power: powerAction()
        case .remove: manageService(remove: true)
        case .updateService: manageService(remove: false)
        case .updateApp: updater.check()
        case .welcome(let tools, let login, let hotspot):
            completeWelcome(tools, login: login, hotspot: hotspot)
        case .skipSetup:
            if !powerBusy { closeWelcome() }
        case .editPhone(let editing):
            guard !savingPhone, editingPhone != editing else { return }
            editPhone(editing)
            if editing && !allowed { askForAccess() }
        case .remember(let wifi): remember(wifi)
        case .forget:
            guard !savingPhone, confirm(L("등록한 핫스팟을 지울까요?", "Forget this hotspot?"), L("현재 연결은 유지하고 자동 전환과 복귀 예약을 해제합니다.", "Your current connection stays active. Automatic switching and the scheduled return to Wi-Fi will stop."), L("등록 해제", "Forget")) else { return }
            monitor.forgetHotspot()
            editPhone(false)
        case .keepOnAC(let enabled):
            guard PowerSnapshot.read().lidClosed == false else { return }
            UserDefaults.standard.set(enabled, forKey: AppPreferences.ac)
            ac.poll()
        case .finish: if !powerBusy && !PowerSnapshot.read().paused { finishWork() }
        case .grace(let minutes):
            let state = currentSettings()
            guard state.canConfigure, GracePeriod.range.contains(minutes),
                  minutes != state.power.graceMinutes else { return }
            runPower(.grace(minutes))
        case .provider(let tool, let enabled):
            guard currentSettings().canConfigure else { return }
            if enabled && !currentSettings().power.serviceReady {
                powerNote(L("전원 서비스를 먼저 확인하세요.", "Check the power service first."))
                return
            }
            if enabled && missingProviders.contains(tool) {
                let alert = NSAlert()
                alert.messageText = L("\(tool.name) 작업을 자동으로 감지할까요?", "Detect \(tool.name) tasks automatically?")
                alert.informativeText = L("작업 시작과 종료를 알리는 명령을 \(tool.name) 사용자 설정에 추가합니다.", "This adds commands to your \(tool.name) settings to report when tasks start and finish.")
                if hookStatus[tool.rawValue] == "upgrade" {
                    alert.informativeText = L("기존 명령을 백업하고 앱에 포함된 작업 감지기로 전환합니다.", "Your existing commands will be backed up and switched to the built-in detector.")
                }
                alert.addButton(withTitle: L("연동", "Connect"))
                alert.addButton(withTitle: L("취소", "Cancel"))
                if alert.runModal() == .alertFirstButtonReturn { runPower(.connect(tool)) }
            } else if enabled { runPower(.provider(tool, true)) }
            else {
                guard !currentSettings().power.activeProviders.contains(tool) ||
                    confirm(L("작업 감지를 해제할까요?", "Disconnect task detection?"),
                            L("이 도구에서 진행 중인 작업의 보호도 끝납니다.", "Protection for this tool’s running tasks will end."),
                            L("연동 해제", "Disconnect")) else { return }
                runPower(.disconnect(tool))
            }
        case .manual(let mode):
            let state = currentSettings()
            if mode == .extend {
                guard state.canConfigure, state.power.serviceReady,
                      state.power.expiring(at: Date().timeIntervalSince1970) != nil else { return }
            } else if mode == .stop ? !state.canConfigure : !state.canStart { return }
            if mode == .stop && state.power.lidClosed != false {
                let alert = NSAlert()
                alert.messageText = L("수동 잠자기 방지를 끝낼까요?", "Stop the manual Keep Awake timer?")
                alert.informativeText = L("Mac이 잠들면 원격 연결이 끊길 수 있습니다.", "Your remote session may disconnect if your Mac goes to sleep.")
                alert.addButton(withTitle: L("취소", "Cancel"))
                alert.addButton(withTitle: L("수동 유지 종료", "Stop Timer"))
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            runPower(.manual(mode))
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
        if popup && ![.switching, .check, .phone, .home, .skipped, .retrying, .testing].contains(note) {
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
