import AppKit
import CoreWLAN
import SwiftUI

// Exercises the SwiftUI popover and the preferences model. Never launches a Wi-Fi
// monitor, requests permission, or sends a request to the power service.
@main @MainActor
enum SettingsTests {
    private static var count = 0
    private static let phone = WiFi(id: Data("Test Phone".utf8), security: CWSecurity.wpa2Personal.rawValue)
    private static func check(_ value: Bool, line: UInt = #line) {
        precondition(value, "Settings check failed at line \(line)")
        count += 1
    }

    static func main() {
        let suite = "KMC-tests-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        AppPreferences.prepare(prefs, previous: false)
        check(prefs.object(forKey: "KeepOnAC") == nil && prefs.bool(forKey: "RemoteScreenDisabled"))
        // Ignore a previous build's preference without rewriting it.
        prefs.set(true, forKey: "KeepOnAC")
        prefs.removeObject(forKey: AppPreferences.complete)
        AppPreferences.prepare(prefs, previous: false)
        check(prefs.bool(forKey: "KeepOnAC"))
        prefs.removePersistentDomain(forName: suite)
        prefs.set(true, forKey: "RemoteScreenDisabled")
        AppPreferences.prepare(prefs, previous: true)
        check(prefs.object(forKey: "KeepOnAC") == nil && prefs.bool(forKey: "RemoteScreenDisabled"))
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--setup-previews" {
            renderSetup(to: CommandLine.arguments[2])
            renderMenus(to: CommandLine.arguments[2])
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--menu-picture" {
            renderMenuPicture(to: CommandLine.arguments[2])
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--hook-samples" {
            renderHookSamples(to: CommandLine.arguments[2])
            return
        }
        try! checkApprovalMonitor()
        checkGuide()
        checkTimerMenu()
        checkTimerSelection()
        checkTimerTransitions()
        checkPowerNotices()
        checkSettingsNavigation()
        checkTaskTrials()
        check(LoginItem(.notRegistered) == .disabled)
        check(LoginItem(.enabled) == .enabled)
        check(LoginItem(.requiresApproval) == .needsApproval)
        check(LoginItem(.notFound) == .notFound)
        check(LoginItem.notFound.change(to: true) == .register)
        check(LoginItem.notFound.change(to: false) == .none)
        check(LoginItem.disabled.change(to: true) == .register)
        check(LoginItem.enabled.change(to: false) == .unregister)
        check(LoginItem.enabled.change(to: true) == .none)
        check(LoginItem.disabled.change(to: false) == .none)
        check(LoginItem.needsApproval.change(to: true) == .openSettings)
        check(LoginItem.needsApproval.change(to: false) == .unregister)
        check(LoginItem.unavailable.change(to: true) == .openSettings)
        var state = SettingsState(power: PowerSnapshot(hook: .integrated, service: "active", disabled: true,
            lidClosed: true, paused: false, active: 4, seconds: 0, workToken: "sample",
            activeProviders: [.codex]),
            note: .permission, allowed: false,
            wifiMenu: true, accessibility: true, remoteStatus: "연결된 가상 화면 사용 중",
            remoteDisplay: .otherDisplay, virtualName: "Sill Desktop", resolution: "2568 × 1600", hotspot: phone)
        check(state.networkDetail?.contains("위치 접근") == true)
        var preview = state
        preview.allowed = true
        for note in [Note.ready, .testing, .paused] {
            preview.note = note
            check(preview.networkDetail == nil)
        }
        for note in [Note.unverified, .manual, .skipped, .phoneOnline] {
            preview.note = note
            check(preview.networkDetail == note.message)
        }
        for note in [Note.disabled, .skipped, .manual, .lost, .unknown] {
            preview.note = note
            preview.currentLink = .off
            check(preview.networkTitle == L("Wi-Fi off"))
            preview.currentLink = .connected(WiFi(id: Data("local".utf8), security: 4))
            check(preview.networkTitle == L("Ready to switch") && preview.networkDetail == nil)
            preview.currentLink = .connected(phone)
            check(preview.networkTitle == L("Using hotspot") && preview.networkDetail == Note.phone.message)
        }
        preview.automatic = false
        check(preview.networkDetail == nil)
        check(state.powerTitle == "이동하며 작업 중")
        check(state.powerDetail == "작업이 끝난 후 20분 기다립니다.")
        check(state.menuNetwork == "위치 권한 필요")
        check(state.menuRemote == "가상 화면 사용 중")
        check(state.toolNames == "Codex")
        check(SettingsPage.allCases.map(\.name) == ["잠자기 방지", "작업 자동 감지", "iPhone 핫스팟", "원격 화면"])
        check(MenuPreview.verifyResources())
        checkPresentation()
        checkCodexHistory()
        checkMenuIcon()
        check(state.canConfigure && state.canStart)
        check(WorkProvider.allCases.allSatisfy(state.detects))
        var signals = state
        signals.hookStatus = ["codex": "ready", "claude": "upgrade", "gemini": "conflict", "antigravity": "disabled"]
        check(signals.upgrades == [.claude])
        check(signals.detectionStatus(.codex) == "설정 등록됨")
        signals.power.checks["codex"] = "started"
        check(signals.detectionStatus(.codex) == "시작 신호 확인")
        signals.power.checks["codex"] = "verified"
        check(signals.detectionStatus(.codex) == "시작·종료 확인")
        check(signals.detectionStatus(.gemini) == "사용자 설정 확인")
        check(signals.detectionStatus(.antigravity) == "도구에서 꺼짐")
        signals.power.disabledProviders = [.claude]
        check(signals.upgrades.isEmpty)
        preview.missingProviders = [.claude]
        preview.power.disabledProviders = [.antigravity]
        check(!preview.detects(.claude) && !preview.detects(.antigravity))
        check(preview.detects(.gemini) && preview.detects(.codex))
        preview.power.manualSeconds = -1
        check(!preview.canStart && preview.powerTitle == "잠자기 방지 중")
        check(preview.powerDetail == "직접 해제할 때까지 깨어 있습니다.")
        preview.power.manualSeconds = 65
        check(!preview.canStart && preview.powerDetail == "설정한 시간이 2분 남았습니다.")
        for signals in [0, 1, 3, 20] {
            preview.power = PowerSnapshot(hook: .integrated, service: "active", disabled: true,
                lidClosed: true, paused: false, active: signals, seconds: 0, workToken: signals > 0 ? "sample" : nil,
                activeProviders: signals > 0 ? [.codex] : [])
            if signals > 0 {
                check(preview.powerTitle == state.powerTitle && preview.powerDetail == state.powerDetail)
            } else {
                check(preview.header.style == .pending)
            }
            check(preview.toolNames == (signals > 0 ? "Codex" : "확인 필요"))
            check(preview.canFinish == (signals > 0))
        }
        state.busy = true
        check(!state.canFinish && !state.canConfigure && !state.canStart && state.powerButton == nil)
        state.busy = false
        check(state.canFinish)
        var actions = [SettingsAction]()
        let model = SettingsModel(read: { state }, handle: { actions.append($0) })
        for value in [LoginItem.enabled, .disabled, .needsApproval, .unavailable, .enabled] {
            state.loginItem = value
            model.refresh()
            check(model.state.loginItem == value && model.state.automatic && actions.isEmpty)
        }
        var pages: [SettingsPage?] = []
        var quit = false
        let menu = StatusMenu(model: model, select: { pages.append($0) }, quit: { quit = true })
        for page in SettingsPage.allCases {
            model.page = page
            model.refresh()
            menu.select(page)
        }
        menu.select(nil)
        check(pages == [.power, .detection, .hotspot, .remote, nil] && !quit)
        menu.quit()
        check(quit)
        check(actions.isEmpty)
        let cmds: [SettingsAction] = [.power,.finish,.refreshHooks,.automatic(false),.workOnly(true),.wifiMenu(false),
                                       .remote(false),.location,.check,.launchAtLogin(false),.launchAtLogin(true),.login,.log,
                                       .manual(.timed(15)),.manual(.unlimited),.manual(.stop),
                                       .unplugEnabled(true),.unplugMinutes(10),.unplugMinutes(20),.unplugMinutes(30),.unplugEnabled(false),
                                       .grace(0),.grace(37),.grace(20),
                                       .provider(.codex, false),.provider(.claude, true),
                                       .provider(.antigravity, true),.provider(.gemini, false)]
        for command in cmds { model.perform(command) }
        check(actions == cmds)
        for minutes in [0, 37, 20] {
            state.power.graceMinutes = minutes
            model.refresh()
            check(model.state.power.graceMinutes == minutes && model.state.canFinish)
            check(model.state.powerTitle == "이동하며 작업 중")
        }
        check(actions == cmds)
        if CommandLine.arguments.count == 2 {
            render(model, to: CommandLine.arguments[1]) { remaining in
                state.power.manualSeconds = remaining
                model.refresh()
            }
            state.power.manualSeconds = 0
        }
        state.allowed = true
        state.note = .phoneOnline
        state.remoteEnabled = false
        state.power = PowerSnapshot(hook: .integrated, service: "idle", disabled: false, lidClosed: false,
                                   paused: true, active: 0, seconds: 0)
        model.refresh()
        check(!model.state.powerOn && model.state.powerButton == "다시 시작")
        check(!model.state.canStart && model.state.canConfigure)
        check(!model.state.canFinish && model.state.menuRemote == nil)
        check(model.state.menuNetwork == "핫스팟 사용 중")
        check(!state.hotspotHint.contains("충전기") && state.hotspotHint.contains("Wi-Fi"))
        check(state.hotspotHint.contains("핫스팟") && !state.hotspotHint.contains("30분"))
        state.power = PowerSnapshot(hook: .integrated, service: "active", disabled: true, lidClosed: true,
                                   paused: false, active: 0, seconds: 65)
        check(state.powerTitle == "작업을 마치고 대기 중")
        check(state.powerDetail == "2분 후 잠자기 방지를 해제합니다." && !state.canFinish)
        state.power = PowerSnapshot(hook: .original, service: "missing", disabled: false, lidClosed: false,
                                   paused: false, active: 0, seconds: 0)
        check(state.powerButton == "잠자기 방지 설정…")
        state.automatic = false
        check(state.menuNetwork.contains("정지"))
        for page in SettingsPage.allCases {
            check(NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil) != nil)
        }
        print("\(count) settings and menu checks passed")
    }

    private static func sample(closed: Bool = false, ac: Bool = false, tools: Set<WorkProvider> = [.codex],
                               grace: Int = 0, manual: Int = 0, service: String? = nil) -> SettingsState {
        let active = manual != 0 || (closed && (!tools.isEmpty || grace > 0))
        let mode = service ?? (active ? "active" : "idle")
        let power = PowerSnapshot(hook: .integrated, service: mode, disabled: mode == "active",
            lidClosed: closed, paused: false, active: tools.count, seconds: grace,
            manualSeconds: manual, activeProviders: tools)
        return SettingsState(power: power, missingProviders: Set(WorkProvider.allCases).subtracting(tools),
            remoteDisplay: closed && mode == "active" ? .keepingAwake : .standby,
            virtualName: closed && mode == "active" ? "가상 화면" : nil,
            currentLink: .connected(closed && !ac ? phone : WiFi(id: Data("Test".utf8), security: 0)), hotspot: phone)
    }

    private static func checkTimerTransitions() {
        var live = sample()
        var sent = [SettingsAction]()
        let model = SettingsModel(read: { live }, handle: { sent.append($0); live.busy = true })
        let idle = live
        model.perform(.manual(.timed(60)))
        check(model.changingTimer && model.switchOn && model.state.busy && model.sleepState == idle)
        model.perform(.manual(.timed(60)))
        check(sent == [.manual(.timed(60))])
        live.power.manualSeconds = 3600
        model.refresh()
        check(model.switchOn && model.displayedTimer.clock == nil && model.sleepState == idle && !model.sleepState.hasInactiveTimer)
        live.power = PowerSnapshot(hook: .integrated, service: "idle", disabled: true, lidClosed: false,
            paused: false, active: 1, seconds: 0, manualSeconds: 3600, activeProviders: [.codex])
        model.refresh()
        check(model.sleepState == idle)
        let mismatch = live
        live = sample(manual: 3600)
        model.refresh()
        check(!model.changingTimer && model.switchOn && model.sleepState.header.style == .timer)
        model.perform(.manual(.add30))
        check(model.sleepState.timer.clock == "01:00:00" && !model.sleepState.hasInactiveTimer)
        live = sample(manual: 5400)
        model.refresh()
        check(model.sleepState.timer.clock == "01:30:00")
        model.perform(.manual(.stop))
        live.power.manualSeconds = 0
        model.refresh()
        check(!model.switchOn && model.sleepState.header.style == .timer && model.sleepState.timer.clock == "01:30:00")
        check(!model.displayedTimer.isOn && model.displayedTimer.clock == nil)
        live = idle
        model.refresh()
        check(!model.changingTimer && !model.switchOn && model.sleepState == idle)
        model.perform(.manual(.unlimited))
        check(model.changingTimer && model.switchOn)
        live = idle  // failed start
        model.refresh()
        check(!model.changingTimer && !model.switchOn)
        live = sample(manual: -1)
        model.refresh()
        model.perform(.manual(.stop))
        check(!model.switchOn)
        live.busy = false  // failed stop
        model.refresh()
        check(!model.changingTimer && model.switchOn)
        live = idle
        model.refresh()
        check(sent == [.manual(.timed(60)), .manual(.add30), .manual(.stop), .manual(.unlimited), .manual(.stop)])

        // A persistent mismatch or a real service refusal must remain visible.
        model.perform(.manual(.timed(60)))
        live = mismatch
        live.busy = false
        model.refresh()
        check(model.sleepState.header.style == .pending && model.sleepState.hasInactiveTimer)
        for service in ["thermal", "low-battery", "battery-unknown", "preexisting", "external-change", "missing"] {
            live = idle
            model.refresh()
            model.perform(.manual(.unlimited))
            live.power.service = service
            model.refresh()
            check(!model.changingTimer && model.sleepState.power.service == service)
            live.busy = false
            model.refresh()
            check([.safety, .attention].contains(model.sleepState.header.style))
        }
        live = idle
        model.refresh()
        model.perform(.power)
        check(!model.changingTimer && model.sleepState.header.style == .pending)
    }

    private static func checkSettingsNavigation() {
        var s = sample(tools: [])
        s.allowed = false
        s.hotspot = nil
        s.currentLink = .connected(phone)
        check(s.candidate == nil && !s.registrationNetwork.contains("Test Phone"))
        s.allowed = true
        check(s.registrationNetwork == "Test Phone" && s.candidate == phone)
        for link in [Link.off, .disconnected, .unavailable] {
            s.currentLink = link
            check(s.candidate == nil && !s.registrationNetwork.contains("Test Phone"))
        }
        s.editingPhone = true
        var sent = [SettingsAction]()
        let model = SettingsModel(read: { s }, handle: { sent.append($0); s.editingPhone = false })
        model.select(.hotspot)
        check(sent.isEmpty && model.state.editingPhone)
        model.select(.detection)
        check(model.page == .detection && sent == [.editPhone(false)] && !model.state.editingPhone)
        model.select(.remote)
        model.select(.power)
        check(sent.count == 1 && !s.timerSet && s.hotspot == nil)
        s.editingPhone = true
        s.savingPhone = true
        model.refresh()
        model.windowOpen = true
        model.select(.hotspot)
        check(model.hotspotVisible)
        model.select(.detection)
        check(!model.hotspotVisible && sent.count == 1 && model.state.savingPhone)
        model.select(.hotspot)
        model.windowOpen = false
        check(!model.hotspotVisible && sent.count == 1)
        s.missingProviders.remove(.codex)
        s.hookStatus["codex"] = "ready"
        s.power.codexTrust = "review"
        check(s.header.page == .detection)
        s.power.service = "missing"
        check(s.header.page == .power)
    }

    private static func checkTimerSelection() {
        var live = sample(tools: [])
        var sent = [SettingsAction]()
        let model = SettingsModel(read: { live }, handle: { sent.append($0); live.busy = true })
        check(model.timerChoice == .minutes(60) && !model.switchOn)
        for value in [15, 30, 60, 120, 1, 1440, 75] {
            model.selectDuration(.minutes(value))
            check(model.timerChoice == .minutes(value) && sent.isEmpty && !model.switchOn)
        }
        model.selectDuration(.minutes(1441))
        model.selectDuration(.minutes(0))
        model.select(.detection)
        model.select(.power)
        model.refresh()
        check(model.timerChoice.custom == 75 && model.timerChoice.label == "1시간 15분")
        check(model.timerChoice.subtitle == "켜면 1시간 15분 동안 유지됩니다")
        model.setTimer(true)
        model.setTimer(true)
        model.selectDuration(.unlimited)
        check(sent == [.manual(.timed(75))] && model.timerChoice == .minutes(75))
        live = sample(tools: [], manual: 2250)
        live.power.timerDuration = 4500
        model.refresh()
        check(model.displayedTimer.fractionRemaining == 0.5 && model.switchOn)
        model.selectDuration(.minutes(30))
        check(model.timerChoice == .minutes(75))
        model.setTimer(false)
        check(sent.last == .manual(.stop))
        live = sample(tools: [])
        model.refresh()
        check(!model.switchOn && model.timerChoice == .minutes(75))
        model.selectDuration(.unlimited)
        check(sent.count == 2 && !model.switchOn)
        model.setTimer(true)
        check(sent.last == .manual(.unlimited))
        live = externalTimer()
        live.power.manualSeconds = -1
        model.refresh()
        check(model.switchOn && model.displayedTimer.fractionRemaining == nil)
        model.setTimer(false)
        check(sent.last == .manual(.stop) && sent.count == 4)
        live = externalTimer()
        live.power.manualSeconds = 0
        model.refresh()
        check(model.timerChoice == .unlimited && !model.switchOn && model.state.canStart)
        model.selectDuration(.minutes(30))
        check(model.timerChoice == .minutes(30) && sent.count == 4)
        model.setTimer(true)
        check(sent.last == .manual(.timed(30)) && sent.count == 5)
        live = sample()
        live.power.nextExpiry = Date().timeIntervalSince1970 + 300
        model.refresh()
        model.selectDuration(.minutes(60))
        check(sent.count == 5)
        model.setTimer(true)
        check(sent.last == .manual(.extend))
        live = sample(tools: [])
        model.refresh()
        // A new automatic timer or a safety stop can arrive between selection and start.
        live.power.unplugSeconds = 200
        model.setTimer(true)
        check(sent.count == 6 && model.displayedTimer.afterUnplug)
        live = sample(service: "thermal")
        model.setTimer(true)
        check(sent.count == 6 && !model.switchOn)
        live = sample(tools: [])
        model.setTimer(true)
        check(sent.last == .manual(.timed(60)))
        let both: [String:Any] = ["manualStartedAt": 110.0, "manualUntil": 410.0,
                                 "unplugStartedAt": 100.0, "unplugUntil": 700.0]
        check(PowerSnapshot.duration(both, unplug: false, now: 250) == 300)
        check(PowerSnapshot.duration(both, unplug: true, now: 250) == 600)
        check(PowerSnapshot.duration(both, unplug: false, now: 109) == nil)
        check(PowerSnapshot.duration(both, unplug: false, now: 410) == nil)
        check(PowerSnapshot.duration(["manualUntil": 300.0], unplug: false, now: 250) == nil)
        check(SleepTimer(seconds: 1, duration: 0).fractionRemaining == nil)
        check(SleepTimer(seconds: 61, duration: 60).fractionRemaining == 1)
    }

    private static func checkTimerMenu() {
        var idle = sample(tools: [])
        idle.hotspot = nil
        check(idle.timer.title == "잠자기 방지 타이머" && !idle.timer.isOn)
        check(idle.timer.clock == nil && idle.detectionHint.contains("설정하면") && idle.detectionDetail.contains("Codex"))
        check(idle.timer.subtitle == "켜면 1시간 동안 유지됩니다")
        check(SleepTimer.displayHint == "화면 꺼짐과 화면 보호기는 Mac의 설정에 따라 작동합니다.")
        check(sample().unplugHint == "잠자기 방지 중에는 새 타이머를 시작하지 않습니다.")
        for duration in [1, 15, 30, 60, 120, 1440] { check(idle.allowsManual(.timed(duration))) }
        check(!idle.allowsManual(.timed(0)) && !idle.allowsManual(.timed(1441)))
        check(idle.allowsManual(.unlimited) && !idle.allowsManual(.stop) && !idle.allowsManual(.add30))

        check(!idle.power.unplugEnabled && idle.power.unplugMinutes == 10)
        check(UnplugTimer.presets == [10, 20, 30])
        var unplugged = sample(tools: [], service: "active")
        unplugged.power.unplugEnabled = true
        unplugged.power.unplugSeconds = 550
        check(unplugged.timer.afterUnplug && unplugged.timer.clock == "00:09:10")
        check(unplugged.unplugHint != idle.unplugHint && unplugged.timer.detail.contains("전원"))
        check(unplugged.header.style == .timer && unplugged.timer.isOn)
        check(unplugged.allowsManual(.stop) && !unplugged.allowsManual(.timed(30)) && !unplugged.allowsManual(.unlimited))
        check(!unplugged.allowsManual(.add30) && !unplugged.allowsManual(.add60))
        check(!unplugged.power.canStartHotspotTrip)
        unplugged.power.manualSeconds = 3600
        check(!unplugged.timer.afterUnplug && unplugged.timer.clock == "01:00:00")

        var timed = sample(tools: [], manual: 2912)
        check(!timed.hasInactiveTimer && timed.timer.isOn && timed.timer.title == "잠자기 방지 타이머")
        check(timed.timer.clock == "00:48:32" && timed.allowsManual(.stop))
        check(timed.allowsManual(.add30) && timed.allowsManual(.add60))
        check(timed.timer.subtitle == "48분 32초 남음" && !timed.canChooseDuration)
        check(!timed.allowsManual(.timed(60)) && !timed.allowsManual(.unlimited))
        check(!timed.allowsManual(.timed(0)) && !timed.allowsManual(.timed(1441)))
        timed.power.manualSeconds = 86400
        check(timed.timer.clock == "24:00:00" && !timed.allowsManual(.add60))
        timed.power.manualSeconds = -1
        check(timed.timer.clock == nil && timed.allowsManual(.stop) && !timed.allowsManual(.add30))
        check(!timed.canChooseDuration && !timed.allowsManual(.timed(15)))
        check(timed.timer.subtitle == "무제한으로 실행 중")
        timed.busy = true
        check(!timed.canChooseDuration && !timed.allowsManual(.stop) && !timed.allowsManual(.add60))

        for closed in [true, false] {
            for ac in [true, false] {
                let off = sample(closed: closed, ac: ac)
                check(off.timer.title == "잠자기 방지 타이머" && !off.timer.isOn)
                let on = sample(closed: closed, ac: ac, manual: 3600)
                check(on.timer.title == "잠자기 방지 타이머" && on.timer.isOn)
                check(on.timer.detail.contains("덮개") && on.timer.detail.contains("설정한 시간"))
                check(on.powerOn && on.timer.clock == "01:00:00")
            }
        }
        check(sample(manual: -1).timer.detail.contains("직접"))
        var mixed = sample(manual: 1)
        check(mixed.timer.title == "잠자기 방지 타이머" && mixed.timer.clock == "00:00:01")
        check(mixed.detectionDetail.contains("Codex") && mixed.detectionHint == "작업 중에는 맥북이 잠들지 않습니다.")
        check(!mixed.allowsManual(.extend))
        mixed.power.manualSeconds = 0
        mixed.power.nextExpiry = 1400
        check(mixed.allowsManual(.extend, now: 1000) && !mixed.allowsManual(.extend, now: 1401))
        check(mixed.preset(60, now: 1000) == .extend && mixed.preset(60, now: 1401) == .timed(60))
        check(mixed.preset(30, now: 1000) == .timed(30))
        mixed.power.service = "idle"
        // The service has released its request but another setting still prevents sleep.
        check(mixed.header.style == .external && !mixed.powerOn && mixed.canStart)
        mixed = sample()
        check(!mixed.allowsManual(.add30) && !mixed.allowsManual(.stop))
        check(sample(closed: true, manual: 60).detectionDetail == mixed.detectionDetail)
        for ac in [true, false] {
            let idle = sample(closed: true, ac: ac, tools: [])
            check(!idle.powerOn && idle.power.service == "idle" && idle.header.style == .paused)
            check(sample(closed: true, ac: ac, tools: [], manual: 60).header.style == .timer)
            let waiting = sample(closed: true, ac: ac, tools: [], grace: 180, manual: 60)
            check(waiting.detectionDetail.contains("3분"))
        }
        for service in ["thermal", "low-battery", "battery-unknown", "missing", "wrong-owner", "stale"] {
            let blocked = sample(manual: 120, service: service)
            check(!blocked.allowsManual(.add60) && !blocked.allowsManual(.add30))
            check(!blocked.canChooseDuration && blocked.hasInactiveTimer)
            check(blocked.allowsManual(.stop) && !sample(service: service).allowsManual(.timed(60)))
        }
    }

    private static func externalTimer(disabled: Bool? = true) -> SettingsState {
        var s = sample()
        s.power = PowerSnapshot(hook: .integrated, service: "preexisting", disabled: disabled,
            lidClosed: false, paused: false, active: 2, seconds: 0, manualSeconds: 3600, activeProviders: [.codex])
        return s
    }

    private static func checkMenuIcon() {
        for icon in [MenuIcon.active, .inactive, .unknown] {
            let image = icon.image()
            check(image.isTemplate && image.size == NSSize(width: 24, height: 18))
            check(image.accessibilityDescription == icon.label)
            // Sample inside the screen, clear of the laptop frame at any scale.
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
            func ink(_ x: Int, _ y: Int) -> Bool {
                bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.2
            }
            let hasLogo = (h / 4 ..< 3 * h / 4).contains { y in
                (w / 4 ..< 3 * w / 4).contains { x in ink(x, y) }
            }
            check(hasLogo == (icon == .active))
            check(!ink(w / 5, h / 2)) // The screen stays unfilled even when active.
        }
        check(MenuIcon.active.label.contains("잠자기 방지 중"))
        check(MenuIcon.inactive.label.contains("잠자기 방지 해제"))
        check(MenuIcon.unknown.label.contains("전원 상태 확인"))
        var p = externalTimer().power
        check(MenuIcon(power: p) == .active)
        p = PowerSnapshot(hook: .integrated, service: "idle", disabled: true,
                          lidClosed: false, paused: true, active: 0, seconds: 0)
        check(MenuIcon(power: p) == .active)
        p = externalTimer(disabled: nil).power
        check(MenuIcon(power: p) == .unknown)
        p = PowerSnapshot(hook: .integrated, service: "idle", disabled: false,
                          lidClosed: false, paused: false, active: 1, seconds: 0)
        p.nextExpiry = Date().timeIntervalSince1970 + 580
        check(MenuIcon(power: p) == .inactive)
        p.idleSleepPrevented = true
        check(MenuIcon(power: p) == .active)
        p.idleSleepPrevented = false
        check(MenuIcon(power: p) == .inactive)
        p.manualSeconds = 3600
        for service in ["arming", "thermal", "low-battery", "active"] {
            p.service = service
            check(MenuIcon(power: p) == .inactive)
        }
        for confirmed in [sample(manual: 60), sample(closed: true, tools: [.codex]),
                          sample(closed: true, tools: [], grace: 60)] {
            check(MenuIcon(power: confirmed.power) == .active)
        }
    }

    private static func checkPowerNotices() {
        var notices = PowerNotices()
        check(notices.trackingResult(true) == nil)
        check(notices.trackingResult(false) != nil)
        check(notices.trackingResult(false) == nil && notices.message != nil)
        check(!notices.record("instructions", failure: false, visibleInSettings: false))
        check(notices.message == "instructions")
        check(!notices.record("failed", failure: true, visibleInSettings: true))
        check(notices.message == "failed")
        // A previous inline result is not a banner. Allow one if the user
        // tries again from the status item after closing Settings.
        check(notices.record("failed", failure: true, visibleInSettings: false))
        check(!notices.record("failed", failure: true, visibleInSettings: false))
        notices.commandSucceeded()
        check(notices.trackingResult(false) == nil && notices.message != nil)
        check(notices.trackingResult(true) == nil && notices.message == nil)
        check(notices.record("failed", failure: true, visibleInSettings: false))
        check(!notices.record("failed", failure: true, visibleInSettings: false))
        check(notices.trackingResult(false) != nil)
        var s = externalTimer()
        check(s.header.style == .external && s.header.title == "잠자기 방지 중")
        check(s.header.detail.contains("다른 설정") && s.powerButton == nil)
        check(!s.powerOn && !s.power.protectedWork && s.hasInactiveTimer)
        check(s.detectionBadge == nil && s.detectionHint == "Codex · 작업 2개 진행 중")
        check(s.timer.remainingLabel == "타이머 60분 남음" && s.allowsManual(.stop))
        check(SleepTimer(seconds: 61).remainingLabel == "타이머 2분 남음")
        check(SleepTimer(seconds: -1).remainingLabel == "타이머 무제한")
        check(!s.canChooseDuration && s.allowsManual(.add30))
        s.power.manualSeconds = 0
        check(s.header.style == .external && !s.hasInactiveTimer && s.power.active == 2)
        check(s.canChooseDuration && s.allowsManual(.unlimited) && !s.power.serviceReady)
        s.power.stateReadable = false
        check(!s.canStart)
        for disabled in [false, nil] as [Bool?] {
            s = externalTimer(disabled: disabled)
            check(!s.allowsManual(.add30))
            s.power.manualSeconds = 0
            check(!s.canStart)
        }
        s = externalTimer(disabled: nil)
        check(s.header.style == .attention && !s.header.detail.contains("다른 설정"))
        check(!s.power.status.contains("다른 설정"))
        for service in ["idle", "expired"] {
            s = externalTimer()
            s.power.service = service
            check(s.header.style == .pending && !s.header.detail.contains("다른 설정"))
            s.power.manualSeconds = 0
            check(s.header.style == .external && !s.header.detail.contains("다른 설정"))
        }
        for service in ["stale", "stopped", "wrong-owner", "service-mismatch", "error"] {
            let failed = sample(tools: [], service: service)
            check(failed.header.style == .attention && failed.offersRepair && !failed.canStart)
            check(failed.header.title == "잠자기 방지를 시작할 수 없습니다." && failed.powerButton == "다시 설정하기")
            check(failed.canRepair && failed.header.detail.contains("다시 설정"))
        }
        var live = sample(tools: [], service: "stale")
        var actions = [SettingsAction]()
        let model = SettingsModel(read: { live }, handle: { actions.append($0) })
        model.retryKeepAwake()
        check(actions == [.updateService])
        for blocked in [sample(closed: true, tools: [], service: "stale"), sample(service: "stale"),
                        sample(tools: [], manual: 120, service: "stale")] {
            live = blocked
            model.retryKeepAwake()
            check(actions == [.updateService] && !model.state.canRepair && model.state.header.detail.contains("덮개"))
        }
        live = sample(tools: [])
        model.retryKeepAwake()
        check(actions == [.updateService] && !model.state.offersRepair)
        for service in ["low-battery", "thermal", "battery-unknown"] {
            let limited = sample(service: service)
            check(limited.header.style == .safety && !limited.offersRepair)
        }
        s = sample(closed: true, manual: 60)
        check(s.menuRemote == "가상 화면 유지 중" && s.remoteTitle == s.menuRemote)
        s.remoteDisplay = .asleep
        check(s.menuRemote == "가상 화면 절전 중" && s.remoteDetail?.contains("깨우지") == true)
        s.remoteDisplay = .ready
        check(s.remoteTitle == "가상 화면 연결됨" && s.menuRemote == s.remoteTitle)
        s.remoteDisplay = .otherDisplay
        s.virtualName = "Sill Desktop"
        check(s.remoteTitle == "Sill Desktop" && s.menuRemote == "가상 화면 사용 중")
        s.remoteEnabled = false
        check(s.menuRemote == nil && s.remoteTitle == "가상 화면 꺼짐")
    }

    private static func checkPresentation() {
        for ac in [false, true] {
            let open = sample(ac: ac)
            check(!open.powerOn && open.powerTitle == "이동 준비 완료")
            check(open.powerDetail == "맥북을 닫아도 작업은 계속됩니다.")
            check(open.menuNetwork == "Wi-Fi" && open.menuRemote == nil)
        }
        var detecting = sample()
        detecting.power.nextExpiry = Date().timeIntervalSince1970 + 4000
        detecting.power.idleSleepPrevented = true
        check(detecting.powerOn && detecting.header.style == .active && detecting.timer.title == "잠자기 방지 타이머")
        check(detecting.detectionHint == L("Your Mac stays awake during tasks."))
        let confirmedHint = detecting.detectionHint
        var expiring = detecting
        let now = Date().timeIntervalSince1970
        expiring.power.nextExpiry = now + 580
        check(expiring.detectionHint == L("Detection ends in {0} min without activity.", "10"))
        check(expiring.preset(60, now: now) == .extend)
        detecting.power.idleSleepPrevented = false
        check(!detecting.powerOn && detecting.header.style == .attention)
        detecting.power.idleSleepPrevented = true
        detecting.power.manualSeconds = 60
        check(detecting.header.style == .pending && detecting.hasInactiveTimer)
        check(detecting.detectionHint == detecting.detectionDetail && detecting.detectionBadge == nil)
        var concurrent = sample(manual: 60)
        concurrent.power.nextExpiry = detecting.power.nextExpiry
        concurrent.power.idleSleepPrevented = true
        check(concurrent.header.style == .timer && !concurrent.hasInactiveTimer)
        check(concurrent.detectionHint == confirmedHint && concurrent.detectionDetail == detecting.detectionDetail)
        detecting.power.service = "low-battery"
        check(!detecting.powerOn && detecting.header.style == .safety)
        check(detecting.detectionBadge == nil && detecting.detectionHint == detecting.detectionDetail)
        var fresh = sample(ac: true, tools: [])
        fresh.hotspot = nil
        check(fresh.menuNetwork == "핫스팟 설정…" && !fresh.connectedToPhone)
        check(fresh.header.detail.contains("작업이 없어"))
        fresh.currentLink = .connected(phone)
        check(fresh.candidate == phone)
        fresh.allowed = false
        check(fresh.candidate == nil)
        fresh.allowed = true
        fresh.hotspot = phone
        check(fresh.candidate == nil && fresh.connectedToPhone)
        check(fresh.networkTitle == "핫스팟 사용 중")
        fresh.note = .phone
        fresh.currentLink = .connected(WiFi(id: Data("Desk".utf8), security: 4))
        check(fresh.networkTitle == "자동 전환 대기 중" && fresh.networkDetail == nil)
        check(WorkProvider.codex.command.hasPrefix("exec ") && WorkProvider.gemini.command.hasSuffix("provider-gemini"))
        var unknown = sample()
        unknown.lidSensorReady = false
        check(unknown.header.style == .attention)
        unknown.power.service = "wrong-owner"
        check(!unknown.canStart && unknown.powerButton == "다시 설정하기")
        let protected = sample(closed: true, ac: true)
        check(protected.powerTitle == "이동하며 작업 중")
        let idle = sample(tools: [])
        check(idle.toolNames == "없음" && idle.powerDetail == "진행 중인 작업이 없어 Mac이 잠자기에 들어갈 수 있습니다.")
        var moving = sample(closed: true)
        check(moving.powerOn && moving.powerTitle == "이동하며 작업 중")
        check(moving.powerDetail == "작업이 끝난 후 20분 기다립니다.")
        check(moving.menuNetwork == "Test Phone 핫스팟")
        moving.power.graceMinutes = 0
        check(moving.powerDetail == "작업이 끝나면 잠자기 방지를 해제합니다.")
        moving.currentLink = .disconnected
        check(moving.menuNetwork == "연결 안 됨")
        moving.note = .retrying
        check(moving.menuNetwork == "핫스팟 연결 중")
        moving.currentLink = .off
        check(moving.menuNetwork == "Wi-Fi 꺼짐")
        let tools = sample(tools: Set(WorkProvider.allCases))
        check(tools.toolNames == "Codex · Claude Code · Antigravity · Gemini CLI")
        let grace = sample(closed: true, tools: [], grace: 1080)
        check(grace.powerTitle == "작업을 마치고 대기 중" && grace.toolNames == nil)
        check(grace.powerDetail == "18분 후 잠자기 방지를 해제합니다.")
        check(grace.detectionHint == "작업 후 대기 18분 남음" && grace.detectionBadge == nil)
        let plugged = sample(closed: true, ac: true, tools: [], grace: 1080)
        check(plugged.powerTitle == grace.powerTitle && plugged.toolNames == nil)
        check(plugged.powerDetail == grace.powerDetail && plugged.detectionDetail == grace.detectionDetail)
        let timed = sample(manual: 2700)
        check(timed.powerTitle == "잠자기 방지 중" && timed.powerDetail == "설정한 시간이 45분 남았습니다.")
        let unlimited = sample(closed: true, ac: true, manual: -1)
        check(unlimited.powerTitle == "잠자기 방지 중" && unlimited.powerDetail == "직접 해제할 때까지 깨어 있습니다.")
        for service in ["low-battery", "thermal", "battery-unknown"] {
            let stopped = sample(closed: true, ac: true, manual: -1, service: service)
            check(stopped.powerTitle == "잠자기 방지 중단" && !stopped.canStart && !stopped.powerOn)
        }
        for service in ["idle", "expired", "stale", "missing", "preexisting", "external-change"] {
            let stopped = sample(closed: true, service: service)
            check(stopped.header.style == .attention && !stopped.powerOn)
            check(stopped.detectionBadge == nil && stopped.detectionHint == "Codex · 작업 1개 진행 중")
        }
        let arming = sample(closed: true, service: "arming")
        check(arming.header.style == .pending && arming.detectionHint == arming.detectionDetail)
        let mismatch = sample(closed: false, manual: 3600, service: "idle")
        check(mismatch.hasInactiveTimer && mismatch.detectionBadge == nil && mismatch.detectionHint == mismatch.detectionDetail)
    }

    private static func checkApprovalMonitor() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hooks = directory.appendingPathComponent("hooks.json")
        let settings = directory.appendingPathComponent("config.toml")
        try Data("own".utf8).write(to: hooks)
        let queue = DispatchQueue(label: "temporary-approval-check")
        var calls = 0
        let monitor = CodexApprovalMonitor(folder: directory, queue: queue) {
            calls += 1
            if !FileManager.default.fileExists(atPath: hooks.path) { return .unavailable }
            return (try? Data(contentsOf: hooks)) == Data("own".utf8) ? .exclusive : .individual
        }
        var snapshot = sample(tools: [])
        snapshot.missingProviders.remove(.codex)
        snapshot.hookStatus["codex"] = "ready"
        snapshot.power.codexHistory = "ok"
        snapshot.power.codexTrust = "review"
        snapshot.power.codexHookChecks = Dictionary(uniqueKeysWithValues: CodexHook.allCases.map { ($0.rawValue, "review") })
        let model = SettingsModel(read: { snapshot }, handle: { _ in preconditionFailure() }, approvals: monitor)
        func until(_ condition: () -> Bool, line: UInt = #line) {
            let limit = Date().addingTimeInterval(3)
            while !condition() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            check(condition(), line: line)
        }
        model.windowOpen = true
        check(model.state.codexScope == nil)
        model.select(.detection)
        check(!model.state.suggestTrustAll && model.state.codexScope == .checking)
        until { model.state.suggestTrustAll }
        try Data().write(to: directory.appendingPathComponent("unrelated.log"))
        model.revalidateApprovals()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        check(queue.sync { calls } == 1)
        // A new preferences file, in-place write and atomic replacement must all refresh.
        snapshot.power.codexHookChecks["Stop"] = "trusted"
        try Data("partial".utf8).write(to: settings)
        until { model.state.approvedHookCount == 1 && model.state.suggestTrustAll }
        try Data("mixed".utf8).write(to: hooks)
        until { model.state.codexScope == .individual }
        check(!model.state.suggestTrustAll)
        snapshot.power.codexTrust = "trusted"
        snapshot.power.codexHookChecks = snapshot.power.codexHookChecks.mapValues { _ in "trusted" }
        try Data("complete".utf8).write(to: settings, options: .atomic)
        until { model.state.codexApproved }
        check(model.state.detectionStatus(.codex) == "승인 완료" && model.state.header.style == .attention)
        snapshot.power.checks["codex"] = "verified"
        try FileManager.default.removeItem(at: hooks)
        until { model.state.codexScope == .unavailable }
        model.windowOpen = false
        model.refresh()
        check(model.state.detectionStatus(.codex) == "승인 여부 확인 필요" && !model.state.codexApproved)
        try Data("own".utf8).write(to: hooks)
        model.windowOpen = true
        until { model.state.codexApproved }
        try Data("mixed".utf8).write(to: hooks, options: .atomic)
        model.page = .hotspot  // No run loop tick between file replacement and leaving the tab.
        model.refresh()
        check(!model.state.codexApproved && model.state.power.codexTrust == "unknown")
        model.refresh(recovered: true)
        check(model.state.detectionStatus(.codex) == "시작·종료 확인")
        model.page = .power
        check(model.state.codexScope == nil)
        model.page = .detection
        until { model.state.codexScope == .individual }
        snapshot.power.codexTrust = "review"
        snapshot.power.codexHookChecks["Stop"] = "review"
        try Data("own".utf8).write(to: hooks, options: .atomic)
        until { model.state.suggestTrustAll }
        model.page = .hotspot
        check(!model.state.suggestTrustAll)
        let previous = queue.sync { calls }
        try FileManager.default.removeItem(at: settings)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        check(queue.sync { calls } == previous)
        model.beginGuide(.review)
        model.guideNext()
        model.guideNext()
        model.guideNext()
        until { model.state.suggestTrustAll }
        model.windowOpen = false
        check(model.state.codexScope == nil && !model.state.suggestTrustAll)
        // A check completing after the screen closes cannot reinstate its recommendation.
        queue.suspend()
        model.windowOpen = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        model.windowOpen = false
        queue.resume()
        queue.sync {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        model.refresh()
        check(model.state.codexScope == nil && model.state.power.codexTrust == "unknown")
    }

    private static func checkCodexHistory() {
        let key = "This app adds commands to Codex Hooks. When you connect Codex or open this app, it checks local history once for ongoing tasks. It saves no task content."
        check(SettingsState.codexHistoryNotice == AppLanguage.current.text(key))
        for language in AppLanguage.allCases {
            let notice = language.text(key)
            check(notice.contains("Codex") && notice.contains("Hooks"))
            if language != .en { check(notice != AppLanguage.en.text(key)) }
        }
        var selection = HookGuideSelection()
        check(selection.expanded == nil)
        for tool in [WorkProvider.codex, .claude, .antigravity] {
            selection.toggle(tool)
            check(selection.expanded == tool)
            check(!SettingsState.hookSteps(tool).isEmpty)
        }
        selection.toggle(.antigravity)
        check(selection.expanded == nil)
        selection.toggle(.gemini)
        check(selection.expanded == nil && SettingsState.hookSteps(.gemini).isEmpty)
        check(SettingsState.hookSteps(.codex).count == 3)
        check(SettingsState.hookSteps(.claude).count == 2)
        check(SettingsState.hookSteps(.antigravity).count == 2)
        check(SettingsState.hookSteps(.codex)[0].contains("Hook"))
        check(SettingsState.hookSteps(.codex)[0].contains("사용자 구성"))
        check(SettingsState.hookSteps(.codex)[1].contains("일치"))
        check(SettingsState.hookSteps(.codex)[1].contains("신뢰"))
        check(WorkProvider.codex.command.contains("codex_awake.py"))
        check(!SettingsState.hookSteps(.codex)[1].contains("모두 신뢰"))
        check(SettingsState.hookSteps(.codex, trustAll: true)[1].contains("모두 신뢰"))
        check(HookPicture.load(.codex, at: 1)?.trustAll == false)
        check(HookPicture.load(.codex, at: 1, trustAll: true)?.trustAll == true)
        check(Set(CodexHook.allCases.map(\.rawValue)) == Set(WorkProvider.codex.events.components(separatedBy: " · ")))
        var approvals = sample(tools: [])
        approvals.missingProviders.remove(.codex)
        approvals.hookStatus["codex"] = "ready"
        approvals.power.codexHistory = "ok"
        approvals.power.codexTrust = "review"
        approvals.power.codexHookChecks = ["PreToolUse": "trusted", "UserPromptSubmit": "review",
                                           "Interrupt": "disabled", "Stop": "unexpected"]
        check(approvals.codexApproval(.before) == "신뢰함" && approvals.codexApproval(.prompt) == "승인 필요")
        check(approvals.codexApproval(.interrupt) == "도구에서 꺼짐")
        check(approvals.codexApproval(.session) == "확인 필요" && approvals.codexApproval(.stop) == "확인 필요")
        approvals.codexScope = .exclusive
        check(!approvals.suggestTrustAll)
        approvals.power.codexHookChecks = Dictionary(uniqueKeysWithValues: CodexHook.allCases.map { ($0.rawValue, "review") })
        check(approvals.suggestTrustAll)
        approvals.power.codexHookChecks["Stop"] = "unknown"
        check(!approvals.suggestTrustAll)
        approvals.power.codexHookChecks["Stop"] = "trusted"
        approvals.codexScope = .unavailable
        check(!approvals.suggestTrustAll && approvals.approvedHookCount == 0)
        approvals.codexScope = .exclusive
        approvals.power.codexHistory = "checking"
        check(approvals.codexApproval(.before) == "확인 필요")
        approvals.power.codexHistory = "ok"
        approvals.hookStatus["codex"] = "partial"
        check(approvals.codexApproval(.before) == "확인 필요")
        check(HookPicture.verifyResources())
        for tool in [WorkProvider.claude, .antigravity] {
            let picture = HookPicture.load(tool, at: 0)!
            let target = picture.target!
            check(picture.image.size.width > 2000 && picture.image.size.height > 1500)
            check(target.width > 0.02 && target.height > 0.03 && target.midY < 0.08)
            check(tool == .claude ? (0.12...0.14).contains(target.midX) : (0.97...0.99).contains(target.midX))
        }
        check(HookPicture.load(.codex, at: 0)?.isExample == false)
        check(HookPicture.load(.codex, at: 1)?.isExample == false)
        check(HookPicture.load(.gemini, at: 0) == nil)
        check(SettingsState.hookSteps(.antigravity)[0].contains("+"))
        check(SettingsState.hookSteps(.claude)[0].contains("Code"))
        for tool in WorkProvider.allCases {
            if let last = SettingsState.hookSteps(tool).indices.last {
                check(HookPicture.load(tool, at: last)?.isExample == true)
            }
            let steps = SettingsState.hookSteps(tool).joined()
            check(!steps.contains("/hooks") && !steps.contains("CLI") && !steps.contains("~/"))
            var connected = sample(tools: [])
            connected.missingProviders.remove(tool)
            connected.hookStatus[tool.rawValue] = "ready"
            check(connected.guideTools == [tool] && connected.header.style == .attention)
            check(connected.powerDetail.contains(tool.name) && connected.powerDetail.contains("타이머"))
            connected.power.checks[tool.rawValue] = "started"
            check(connected.toolNames == (tool == .claude || tool == .antigravity ? "확인 필요" : "없음"))
        }
        for closed in [true, false] {
            var idle = sample(closed: closed, tools: [])
            idle.power.codexHistory = "checking"
            check(idle.guideTools == [.codex] && idle.header.style == .pending)
            idle.power.codexHistory = "ok"
            idle.power.checks["codex"] = "verified"
            for status in ["missing", "error", "conflict"] {
                idle.hookStatus["codex"] = status
                check(idle.header.style == .attention && idle.toolNames == "확인 필요")
            }
            idle.power.checks = [:]
            idle.hookStatus["codex"] = "ready"
            idle.missingProviders.remove(.codex)
            idle.power.codexTrust = "trusted"
            idle.power.codexHistory = "checking"
            check(idle.header.style == .pending && idle.toolNames == "확인 중")
            for status in ["partial", "unavailable"] {
                idle.power.codexHistory = status
                check(idle.header.style == .attention && idle.powerDetail.contains("타이머"))
                check(idle.detectionStatus(.codex) == "작업 복구 확인 필요")
            }
            idle.power.codexHistory = "ok"
            idle.power.codexTrust = "unknown"
            check(idle.detectionStatus(.codex) == "승인 여부 확인 필요" && idle.toolNames == "확인 필요")
            idle.power.checks["codex"] = "verified"
            check(idle.detectionStatus(.codex) == "승인 여부 확인 필요" && idle.toolNames == "확인 필요")
            idle.power.codexTrust = "trusted"
            check(idle.detectionStatus(.codex) == "시작·종료 확인" && idle.toolNames == "없음")
            for status in ["partial", "unavailable"] {
                idle.power.codexHistory = status
                check(idle.detectionStatus(.codex) == "작업 복구 확인 필요" && idle.toolNames == "확인 필요")
            }
            idle.power.codexHistory = "ok"
            idle.power.codexTrust = "review"
            check(idle.detectionStatus(.codex) == "승인 필요" && idle.toolNames == "확인 필요")
            idle.power.codexTrust = "disabled"
            check(idle.detectionStatus(.codex) == "도구에서 꺼짐" && idle.header.style == .attention)
            idle.power.codexTrust = "trusted"
            idle.power.stateReadable = false
            check(idle.header.style == .attention && idle.toolNames == "확인 필요")
            check(idle.powerDetail.contains("작업 상태"))
        }
        var idleOnPower = sample(ac: true, tools: [])
        idleOnPower.missingProviders.remove(.codex)
        idleOnPower.power.codexTrust = "review"
        idleOnPower.power.codexHistory = "unavailable"
        check(!idleOnPower.powerOn && idleOnPower.header.page == .detection && idleOnPower.canChooseDuration)
        check(idleOnPower.detectionHint.contains("승인"))
        for initial in [sample(), sample(closed: true), sample(tools: [.claude]),
                        sample(tools: [], manual: 600), sample(closed: true, tools: [], grace: 600),
                        sample(closed: true, ac: true, tools: [], manual: 120), sample(tools: [], service: "thermal")] {
            var uncertain = initial
            uncertain.missingProviders.remove(.codex)
            uncertain.power.codexTrust = "review"
            uncertain.power.codexHistory = "unavailable"
            check(uncertain.powerTitle == initial.powerTitle && uncertain.powerDetail == initial.powerDetail)
            if initial.power.active > 0 { check(uncertain.toolNames == initial.toolNames) }
        }
    }

    private static func checkTaskTrials() {
        var state = sample(tools: [])
        check(state.taskTrial(.codex) == nil && state.taskTrial(.gemini) == nil)
        for tool in [WorkProvider.claude, .antigravity] {
            let other: WorkProvider = tool == .claude ? .antigravity : .claude
            state = sample(tools: [])
            state.missingProviders.remove(tool)
            state.hookStatus[tool.rawValue] = "ready"
            let model = SettingsModel(read: { state }, handle: { _ in preconditionFailure() })
            var selection = HookGuideSelection()
            selection.toggle(tool)
            model.refresh()
            check(state.taskTrial(tool) == .waiting && state.detectionStatus(tool) == "자동 등록 완료")
            check(!selection.showsTroubleshooting(tool, state: model.state))
            selection.reportMiss(other, state: model.state)
            check(!selection.showsTroubleshooting(tool, state: model.state))
            selection.reportMiss(tool, state: model.state)
            check(selection.showsTroubleshooting(tool, state: model.state))
            selection.toggle(other)
            selection.toggle(tool)
            check(!selection.showsTroubleshooting(tool, state: model.state))
            selection.reportMiss(tool, state: model.state)
            state.power = sample(tools: [tool]).power
            state.power.checks[tool.rawValue] = "started"
            model.refresh()
            check(model.state.taskTrial(tool) == .running && model.state.detectionStatus(tool) == "시작 신호 확인")
            check(!selection.showsTroubleshooting(tool, state: model.state))
            selection.trialChanged(.running)
            selection.reportMiss(tool, state: model.state)
            check(selection.showsTroubleshooting(tool, state: model.state) && model.state.power.active == 1)
            state.power = sample(tools: []).power
            state.power.checks[tool.rawValue] = "started"
            model.refresh()
            selection.trialChanged(.incomplete)
            check(model.state.detectionStatus(tool) == "종료 신호 미확인" && model.state.header.style == .attention)
            check(!selection.showsTroubleshooting(tool, state: model.state))
            selection.reportMiss(tool, state: model.state)
            check(selection.showsTroubleshooting(tool, state: model.state))
            state.power.checks[tool.rawValue] = "verified"
            model.refresh()
            selection.reportMiss(tool, state: model.state)
            check(model.state.taskTrial(tool) == .verified && model.state.detectionStatus(tool) == "시작·종료 확인")
            check(!selection.showsTroubleshooting(tool, state: model.state))
            selection.trialChanged(.verified)
            check(selection.expanded == nil && model.state.toolNames == "없음")
            state.power.stateReadable = false
            check(state.taskTrial(tool) == .unavailable && state.detectionStatus(tool) != "시작·종료 확인")
            state.power.stateReadable = true
            state.hookStatus[tool.rawValue] = "disabled"
            check(state.taskTrial(tool) == .unavailable && state.detectionStatus(tool) == "도구에서 꺼짐")
        }
    }

    private static func checkGuide() {
        var s = sample(tools: [])
        s.missingProviders = [.claude, .antigravity, .gemini]
        s.hookStatus = ["claude": "upgrade"]
        var actions: [SettingsAction] = []
        let model = SettingsModel(read: { s }, handle: { actions.append($0) })
        let detected: Set<WorkProvider> = [.codex, .claude]
        model.beginGuide(.firstRun)
        check(model.guideStep == 1 && model.initialTools.isEmpty && model.guideConnected.isEmpty)
        check(model.guideRequests(detected) == nil && model.canGetStarted)
        model.guideNext()
        check(model.guideStep == 1)
        var menuOpens = 0
        for service in ["missing", "low-battery", "thermal", "battery-unknown", "service-mismatch"] {
            s.power.service = service
            model.refresh()
            check(!model.canGetStarted)
            model.finishFirstRun { menuOpens += 1 }
            check(menuOpens == 0 && model.showWelcome)
        }
        s.power.service = "idle"
        s.busy = true
        model.refresh()
        check(!model.canGetStarted)
        s.busy = false
        model.refresh()
        model.finishFirstRun { menuOpens += 1 }
        check(!model.showWelcome && menuOpens == 1)
        model.finishFirstRun { menuOpens += 1 }
        check(menuOpens == 1 && actions.isEmpty)
        model.beginGuide(.review)
        check(model.reviewingGuide && model.guideConnected == [.codex] && model.initialTools == [.codex])
        for step in 1...4 {
            check(model.guideStep == step && model.guideRequests(detected) == nil)
            model.guideNext()
        }
        model.guideBack()
        check(model.guideStep == 3 && actions.isEmpty)
        model.showWelcome = false
        model.beginGuide(.migration)
        model.guideBack()
        check(model.upgrading && model.guideStep == 3 && model.initialTools == [.claude])
        check(!model.canGetStarted && model.guideRequests(detected) == detected)
        s.busy = true
        model.refresh()
        check(model.guideRequests(detected) == nil)
        s.busy = false
        model.refresh()
        model.recordGuideResult(requested: detected, failed: [.claude])
        check(model.guideStep == 3 && model.guideConnected == [.codex])
        check(model.guideRequests(detected) == [.claude])
        model.recordGuideResult(requested: [.claude], failed: [])
        check(model.guideStep == 3 && model.guideConnected == detected && model.guideFailed.isEmpty)
        model.showWelcome = false
        s.hookStatus["codex"] = "ready"
        model.beginGuide(.firstRun)
        check(model.initialTools.isEmpty && model.guideConnected.isEmpty && model.state.detects(.codex))
        check(model.guideRequests(detected) == nil && actions.isEmpty)
        s.power.service = "missing"
        model.refresh()
        var closed = false
        model.finishFirstRun(skipping: true) { closed = true }
        check(!model.showWelcome && closed && menuOpens == 1 && actions.isEmpty)
    }

    // Capture the actual collapsed row, without loading or embedding its own example.
    private static func renderHookSamples(to path: String) {
        NSApp.finishLaunching()
        let folder = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(AppLanguage.current.rawValue, isDirectory: true)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for tool in WorkProvider.allCases {
            let steps = SettingsState.hookSteps(tool)
            guard !steps.isEmpty else { continue }
            var state = sample(tools: [])
            state.missingProviders.remove(tool)
            state.hookStatus[tool.rawValue] = "ready"
            state.power.checks[tool.rawValue] = "verified"
            if tool == .codex {
                state.power.codexTrust = "trusted"
                state.power.codexHistory = "ok"
            }
            check(state.detectionStatus(tool) == L("Start and end verified"))
            let model = SettingsModel(read: { state }, handle: { _ in preconditionFailure() })
            let content = NSHostingView(rootView: HookGuide(model: model, tools: [tool]).title(tool)
                .font(.callout).padding(.horizontal, 14).padding(.vertical, 6)
                .frame(width: 345).background(Color(nsColor: .windowBackgroundColor))
                .environment(\.displayScale, 2).environment(\.colorScheme, .dark))
            savePicture(content, to: folder.appendingPathComponent("\(tool.rawValue)-\(steps.count).png"))
        }
    }

    private static func savePicture(_ content: NSView, to url: URL) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: content.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.18))
        content.layoutSubtreeIfNeeded()
        let size = content.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        content.cacheDisplay(in: content.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: url)
        print(url.path, rep.pixelsWide, rep.pixelsHigh)
        window.close()
    }

    // Capture the real menu controls on a sample desktop, with no personal
    // network names, live timers, notification icons or interactive controls.
    private static func renderMenuPicture(to path: String) {
        NSApp.finishLaunching()
        let bar = HStack(spacing: 14) {
            Label(L("Menu preview"), systemImage: "camera").font(.system(size: 13, weight: .semibold))
            Spacer()
            Image(systemName: "battery.100percent")
            Image(systemName: "wifi")
            Text("9:41").font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(.white).padding(.horizontal, 16).frame(height: 30)
        .background(.black.opacity(0.22))
        .overlay {
            Image(nsImage: MenuIcon.inactive.image()).renderingMode(.template).foregroundStyle(.white)
                .frame(width: 42, height: 26)
                .background(.white.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
        }
        let menu = KeepAwakeControls(timer: SleepTimer(seconds: 0), switchOn: .constant(false),
                                     showManual: .constant(false), choice: .minutes(60), canExtend: false, warning: nil, open: { _ in },
                                     select: { _ in preconditionFailure() }, extend: { _ in preconditionFailure() })
            .padding(.horizontal, 18).padding(.vertical, 14).frame(width: 342)
            .background(Color(red: 0.095, green: 0.13, blue: 0.21).opacity(0.95),
                        in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(.white.opacity(0.23), lineWidth: 1))
            .shadow(color: .black.opacity(0.38), radius: 14, y: 5)
        let desktop = VStack(spacing: 10) {
            bar
            menu.padding(.bottom, 18)
        }
        .frame(width: 480)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.12, green: 0.25, blue: 0.62),
                                        Color(red: 0.14, green: 0.65, blue: 0.88)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Ellipse().fill(.blue.opacity(0.56)).frame(width: 720, height: 280)
                    .rotationEffect(.degrees(-22)).offset(x: -90, y: 76)
                Ellipse().fill(.indigo.opacity(0.58)).frame(width: 660, height: 160)
                    .rotationEffect(.degrees(-19)).offset(x: 40, y: 116)
            }.clipped()
        }
        .overlay(alignment: .top) {
            Image(systemName: "cursorarrow").font(.system(size: 18)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.9), radius: 1).offset(x: 16, y: 18)
        }
        let content = NSHostingView(rootView: desktop.environment(\.displayScale, 2).environment(\.colorScheme, .dark))
        savePicture(content, to: URL(fileURLWithPath: path))
    }

    private static func renderSetup(to path: String) {
        NSApp.finishLaunching()
        var s = sample(tools: [])
        s.currentLink = .connected(phone)
        s.remoteEnabled = false
        s.workOnly = true
        s.loginItem = .enabled
        s.missingProviders = [.antigravity, .gemini]
        let model = SettingsModel(read: { s }, handle: { _ in preconditionFailure() })
        let lang = AppLanguage.current.rawValue
        func capture<V: View>(_ view: V, _ name: String, size: NSSize? = nil) {
            let controller = NSHostingController(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            let win = NSWindow(contentViewController: controller)
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: name.hasSuffix("light") ? .aqua : .darkAqua)
            let content = controller.view
            win.setContentSize(size ?? content.fittingSize)
            win.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.18))
            content.layoutSubtreeIfNeeded()
            let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: rep)
            let url = URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(lang).png")
            try! rep.representation(using: .png, properties: [:])!.write(to: url)
            win.close()
        }
        let tools: Set<WorkProvider> = [.codex, .claude, .antigravity]
        model.beginGuide(.firstRun)
        capture(WelcomeView(model: model, selected: []), "first-run")
        capture(WelcomeView(model: model, selected: []), "first-run-light")
        for minutes in [0, 37] {
            s.power.graceMinutes = minutes
            model.refresh()
            capture(WelcomeView(model: model, selected: []), "first-run-grace-\(minutes)")
        }
        s.power.graceMinutes = GracePeriod.defaultMinutes
        s.power.service = "missing"
        model.refresh()
        capture(WelcomeView(model: model, selected: []), "first-install")
        let firstRunPower = s.power
        s.power = externalTimer().power
        model.refresh()
        capture(WelcomeView(model: model, selected: []), "first-existing")
        s.power = firstRunPower
        s.power.service = "idle"
        model.showWelcome = false
        model.beginGuide(.review)
        capture(WelcomeView(model: model, selected: tools), "welcome")
        model.guideNext()
        capture(WelcomeView(model: model, selected: tools), "guide-2")
        model.guideNext()
        capture(WelcomeView(model: model, selected: model.initialTools), "guide-opt-in")
        capture(WelcomeView(model: model, selected: [.codex]), "guide-codex")
        capture(WelcomeView(model: model, selected: tools), "guide-3")
        s.power.codexTrust = "review"
        s.power.codexHistory = "ok"
        s.missingProviders = [.gemini]
        s.hookStatus = Dictionary(uniqueKeysWithValues: tools.map { ($0.rawValue, "ready") })
        s.power.codexHookChecks = Dictionary(uniqueKeysWithValues: CodexHook.allCases.map { ($0.rawValue, "review") })
        model.refresh()
        model.showWelcome = false
        model.beginGuide(.review)
        for _ in 1...3 { model.guideNext() }
        capture(WelcomeView(model: model, selected: tools), "guide-4")
        s.missingProviders = []
        model.refresh()
        let providers = WorkProvider.allCases
        capture(HookGuide(model: model, tools: providers).padding(14).frame(width: 390), "instructions-collapsed")
        for tool in providers {
            var selection = HookGuideSelection()
            selection.toggle(tool)
            if tool == .codex {
                s.codexScope = .exclusive
                model.refresh()
                capture(HookGuide(model: model, tools: providers, selection: selection)
                    .padding(14).frame(width: 390), "instructions-exclusive")
                capture(HookPictureViewer(picture: HookPicture.load(.codex, at: 1, trustAll: true)!), "zoom-exclusive")
                s.power.codexTrust = "trusted"
                s.power.codexHookChecks = s.power.codexHookChecks.mapValues { _ in "trusted" }
                model.refresh()
                capture(HookGuide(model: model, tools: providers, selection: selection)
                    .padding(14).frame(width: 390), "instructions-approved")
                s.codexScope = .individual
                s.power.codexTrust = "review"
                s.power.codexHookChecks = s.power.codexHookChecks.mapValues { _ in "review" }
                model.refresh()
            }
            capture(HookGuide(model: model, tools: providers, selection: selection)
                .padding(14).frame(width: 390), "instructions-" + tool.rawValue)
            if s.taskTrial(tool) == .waiting {
                selection.reportMiss(tool, state: s)
                capture(HookGuide(model: model, tools: providers, selection: selection)
                    .padding(14).frame(width: 390), "troubleshooting-" + tool.rawValue)
                s.power.checks[tool.rawValue] = "verified"
                model.refresh()
                capture(HookGuide(model: model, tools: [tool])
                    .padding(14).frame(width: 390), "verified-" + tool.rawValue)
                s.power.checks[tool.rawValue] = nil
                model.refresh()
            }
            for index in SettingsState.hookSteps(tool).indices {
                if let picture = HookPicture.load(tool, at: index) {
                    capture(HookPictureViewer(picture: picture), "zoom-" + picture.id)
                }
            }
        }
        s.missingProviders = [.antigravity, .gemini]
        s.hookStatus = [:]
        s.power.codexHookChecks = [:]
        model.refresh()
        model.showWelcome = false
        s.missingProviders = Set(WorkProvider.allCases)
        model.beginGuide(.review)
        for _ in 1...3 { model.guideNext() }
        capture(WelcomeView(model: model, selected: []), "guide-manual")
        model.showWelcome = false
        model.beginGuide(.migration)
        capture(WelcomeView(model: model, selected: tools), "upgrade")
        model.showWelcome = false
        let original = s
        s = sample(tools: [])
        s.remoteEnabled = false
        s.loginItem = .enabled
        s.hotspot = nil
        s.allowed = false
        model.refresh()
        for page in SettingsPage.allCases {
            model.page = page
            capture(SettingsContent(model: model), "settings-\(page)", size: SettingsWindow.defaultSize)
            capture(SettingsContent(model: model), "settings-\(page)-light", size: SettingsWindow.defaultSize)
        }
        model.page = .power
        let idlePower = s.power
        let originalRemote = s
        s = sample(closed: true, manual: 3600)
        s.resolution = "1600 × 1000"
        s.remoteStatus = L("1600 × 1000 · Screen locked")
        model.page = .remote
        for mode in [RemoteDisplayState.keepingAwake, .asleep, .ready] {
            s.remoteDisplay = mode
            model.refresh()
            capture(SettingsContent(model: model), "settings-remote-\(mode)", size: SettingsWindow.defaultSize)
        }
        model.page = .power
        s = originalRemote
        s.power = sample().power
        model.refresh()
        capture(SettingsContent(model: model), "settings-power-task", size: SettingsWindow.defaultSize)
        s.power = sample(tools: [], service: "active").power
        s.power.unplugEnabled = true
        s.power.unplugMinutes = 20
        s.power.unplugSeconds = 1180
        model.refresh()
        capture(SettingsContent(model: model), "settings-unplug", size: SettingsWindow.defaultSize)
        capture(StatusMenu(model: model, select: { _ in }, quit: {}), "menu-unplug")
        s.power = idlePower
        model.page = .hotspot
        s.allowed = true
        s.editingPhone = true
        s.currentLink = .connected(phone)
        model.refresh()
        capture(SettingsContent(model: model), "settings-registration", size: SettingsWindow.defaultSize)
        s.editingPhone = false
        s.hotspot = phone
        model.refresh()
        capture(SettingsContent(model: model), "settings-registered", size: SettingsWindow.defaultSize)
        s = original
        s.hookStatus = ["claude": "ready", "antigravity": "ready"]
        s.missingProviders = [.codex, .gemini]
        s.power.codexTrust = nil
        s.power.codexHistory = nil
        model.refresh()
        model.page = .detection
        capture(SettingsContent(model: model), "work-trial", size: SettingsWindow.defaultSize)
        s.missingProviders = [.antigravity, .gemini]
        s.hookStatus = ["codex": "ready", "claude": "ready"]
        s.power.codexHistory = "ok"
        s.power.codexTrust = "trusted"
        s.power.codexHookChecks = Dictionary(uniqueKeysWithValues: CodexHook.allCases.map { ($0.rawValue, "trusted") })
        s.power.checks = ["claude": "verified", "codex": "started"]
        model.refresh()
        capture(SettingsContent(model: model), "work", size: SettingsWindow.defaultSize)
        s.power.checks.removeValue(forKey: "codex")
        for status in ["checking", "partial", "unavailable", "review", "unknown", "disabled"] {
            let trust = ["review", "unknown", "disabled"].contains(status)
            s.power.codexTrust = trust ? status : "trusted"
            s.power.codexHistory = trust ? "ok" : status
            model.refresh()
            capture(SettingsContent(model: model), "work-" + status, size: SettingsWindow.defaultSize)
            capture(StatusMenu(model: model, select: { _ in }, quit: {}), "menu-" + status)
        }
        s.power.codexHistory = "ok"
        model.page = .hotspot
        s.hotspot = nil
        s.editingPhone = true
        model.refresh()
        capture(SettingsContent(model: model), "register", size: NSSize(width: 468, height: 468))
        s.hotspot = phone
        s.editingPhone = false
        s.note = .phoneOnline
        model.refresh()
        capture(SettingsContent(model: model), "saved", size: NSSize(width: 468, height: 468))
        check(s.connectedToPhone && s.candidate == nil)
        check(s.networkTitle == L("Using hotspot"))
        print("Setup and registered-hotspot previews passed for " + lang)
    }

    private static func renderMenus(to path: String) {
        var fresh = sample(tools: [])
        fresh.hotspot = nil
        var countdown = fresh
        countdown.power = sample(tools: [], manual: 2912).power
        countdown.power.timerDuration = 3600
        var paused = fresh
        paused.power = PowerSnapshot(hook: .integrated, service: "idle", disabled: false, lidClosed: false,
                                     paused: true, active: 0, seconds: 0, manualSeconds: 1800)
        var detecting = sample()
        detecting.power.nextExpiry = Date().timeIntervalSince1970 + 4000
        detecting.power.idleSleepPrevented = true
        var expiring = detecting
        expiring.power.nextExpiry = Date().timeIntervalSince1970 + 580
        var unlimited = fresh
        unlimited.power = sample(tools: [], manual: -1).power
        var timed = sample(manual: 1642)
        timed.power.timerDuration = 1800
        var otherUnlimited = externalTimer()
        otherUnlimited.power.manualSeconds = -1
        var otherStopped = externalTimer()
        otherStopped.power.manualSeconds = 0
        let cases: [(String, SettingsState)] = [
            ("other-stopped", otherStopped),
            ("other-unlimited", otherUnlimited), ("selected", sample()),
            ("other", externalTimer()), ("other-light", externalTimer()),
            ("repair", sample(tools: [], service: "stale")),
            ("repair-timer", sample(manual: 3600, service: "stopped")),
            ("fresh-unlimited", unlimited), ("expiring", expiring),
            ("unprotected", sample(closed: true, service: "idle")),
            ("detecting", detecting), ("fresh", fresh), ("countdown", countdown), ("paused", paused),
            ("near-limit", sample(tools: [], manual: 85800)),
            ("stopped", sample(tools: [], manual: -1, service: "thermal")),
            ("missing", sample(tools: [], service: "missing")),
            ("open", sample(ac: true)), ("idle", sample(tools: [])),
            ("moving", sample(closed: true)), ("grace", sample(closed: true, tools: [], grace: 1080)),
            ("powered", sample(closed: true, ac: true, tools: [])), ("timed", timed),
            ("unlimited", sample(manual: -1)), ("manual", sample(ac: true)),
            ("low", sample(service: "low-battery")), ("all-tools", sample(tools: Set(WorkProvider.allCases))),
            ("light", sample(closed: true)), ("fresh-light", fresh)
        ]
        var sizes: [String: NSSize] = [:]
        for (name, sample) in cases {
            let model = SettingsModel(read: { sample }, handle: { _ in preconditionFailure() })
            if name == "selected" { model.selectDuration(.minutes(30)) }
            if name == "other-stopped" { model.selectDuration(.unlimited) }
            let view = StatusMenu(model: model, select: { _ in }, quit: {}, showManual: name == "manual")
                .background(Color(nsColor: .windowBackgroundColor))
            let controller = NSHostingController(rootView: view)
            let win = NSWindow(contentViewController: controller)
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: name.hasSuffix("light") ? .aqua : .darkAqua)
            let content = controller.view
            win.setContentSize(content.fittingSize)
            win.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            content.layoutSubtreeIfNeeded()
            sizes[name] = content.bounds.size
            precondition(abs(content.bounds.width - 342) < 1 && (145...440).contains(content.bounds.height),
                         "Unexpected menu size for \(name): \(content.bounds.size)")
            let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: rep)
            let dest = URL(fileURLWithPath: path).appendingPathComponent("menu-\(name).png")
            try! rep.representation(using: .png, properties: [:])!.write(to: dest)
            win.close()
        }
        precondition(sizes["fresh-unlimited"]!.height < sizes["fresh"]!.height)
        for pair in [("fresh", "countdown"),
                     ("detecting", "timed"), ("detecting", "expiring"), ("detecting", "manual")] {
            precondition(sizes[pair.0] == sizes[pair.1], "Menu moved: \(pair) \(sizes)")
        }
    }

    // Optional, isolated preview of just this window's content. No screen capture.
    private static func render(_ model: SettingsModel, to path: String, setRemaining: (Int) -> Void) {
        NSApp.finishLaunching()
        renderMenus(to: path)
        let settings = SettingsWindow(model)
        for (theme, remaining) in [("dark", 0), ("light", 0), ("timed", 3530),
                                   ("unlimited", -1), ("small", 0)] {
            setRemaining(remaining)
            for page in SettingsPage.allCases where remaining == 0 || page == .power {
                settings.show(page)
                let panel = settings.window!
                panel.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua)
                let content = panel.contentView!
                if theme == "small" {
                    panel.setContentSize(NSSize(width: 438, height: 320))
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                content.layoutSubtreeIfNeeded()
                if theme == "small" {
                    check(content.bounds.size == NSSize(width: 438, height: 320))
                } else {
                    check(content.bounds.size == SettingsWindow.defaultSize)
                }
                let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: rep)
                let name = "\(page)-\(theme).png"
                try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
            }
        }
        settings.window?.close()
        let first = settings.window
        settings.show(.hotspot)
        check(first === settings.window && model.page == .hotspot)
        check(settings.window?.contentView?.bounds.size == NSSize(width: 438, height: 320))
        settings.window?.close()
        let sample = URL(string: "http://127.0.0.1:50000/\(UUID().uuidString)/")!
        let ready = PhoneTransfer.State.ready(sample, Date().addingTimeInterval(300))
        for (name, state, manual) in [("start", .idle, false), ("qr", ready, false), ("manual", .idle, true),
                                     ("expired", .expired, false), ("failed", .failed, false)] {
            for variant in PhoneShortcut.allCases {
                let view = PhoneSetupPanel(variant: .constant(variant), manual: .constant(manual),
                    state: state, start: {}, close: {}, folder: URL(fileURLWithPath: "Shortcuts"))
                let controller = NSHostingController(rootView: view)
                let win = NSWindow(contentViewController: controller)
                win.isReleasedWhenClosed = false
                win.appearance = NSAppearance(named: variant == .automation ? .aqua : .darkAqua)
                let content = controller.view
                win.setContentSize(content.fittingSize)
                win.orderFront(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.12))
                content.layoutSubtreeIfNeeded()
                let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: rep)
                let destination = URL(fileURLWithPath: path).appendingPathComponent("iphone-\(variant.rawValue)-\(name).png")
                try! rep.representation(using: .png, properties: [:])!.write(to: destination)
                win.close()
            }
        }
    }
}
