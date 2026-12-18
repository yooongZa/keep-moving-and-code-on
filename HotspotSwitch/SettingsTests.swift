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
        check(!prefs.bool(forKey: AppPreferences.ac) && prefs.bool(forKey: "RemoteScreenDisabled"))
        prefs.set(true, forKey: AppPreferences.ac)
        AppPreferences.prepare(prefs, previous: false)
        check(prefs.bool(forKey: AppPreferences.ac))
        prefs.removePersistentDomain(forName: suite)
        prefs.set(true, forKey: "RemoteScreenDisabled")
        AppPreferences.prepare(prefs, previous: true)
        check(prefs.bool(forKey: AppPreferences.ac) && prefs.bool(forKey: "RemoteScreenDisabled"))
        let absent = URL(fileURLWithPath: "/nonexistent/" + suite)
        check(AppPreferences.detected(home: absent, system: absent).isEmpty)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--setup-previews" {
            renderSetup(to: CommandLine.arguments[2])
            renderMenus(to: CommandLine.arguments[2])
            return
        }
        checkGuide()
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
            activeProviders: [.codex], externalPowerConnected: true),
            powerSource: "전원 연결됨 · 덮개 닫힘", note: .permission, allowed: false,
            wifiMenu: true, accessibility: true, remoteStatus: "연결된 가상 화면 사용 중",
            virtualName: "Sill Desktop", resolution: "2568 × 1600", hotspot: phone)
        check(state.networkDetail?.contains("위치 접근") == true)
        var preview = state
        preview.allowed = true
        for note in [Note.ready, .testing, .paused] {
            preview.note = note
            check(preview.networkDetail == nil)
        }
        for note in [Note.unverified, .manual, .missing, .phoneOnline] {
            preview.note = note
            check(preview.networkDetail == note.message)
        }
        preview.automatic = false
        check(preview.networkDetail == nil)
        check(state.powerTitle == "작업 준비 완료")
        check(state.powerDetail == "전원이 연결된 동안 깨어 있습니다.")
        check(state.menuNetwork == "위치 권한 필요")
        check(state.menuRemote == "가상 화면 사용 중")
        check(state.toolNames == "Codex")
        check(SettingsPage.power.name == "작업 유지")
        checkPresentation()
        let icon = MenuIcon.image()
        check(icon.isTemplate && icon.size == NSSize(width: 24, height: 18))
        check(icon.accessibilityDescription == "KEEP MOVING AND CODE ON")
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
                activeProviders: signals > 0 ? [.codex] : [], externalPowerConnected: true)
            check(preview.powerTitle == state.powerTitle && preview.powerDetail == state.powerDetail)
            check(preview.toolNames == (signals > 0 ? "Codex" : nil))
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
        check(pages == [.power, .hotspot, .remote, nil] && !quit)
        menu.quit()
        check(quit)
        check(actions.isEmpty)
        let cmds: [SettingsAction] = [.power,.finish,.automatic(false),.workOnly(true),.wifiMenu(false),
                                       .remote(false),.location,.check,.launchAtLogin(false),.launchAtLogin(true),.login,.log,
                                       .manual(.timed(15)),.manual(.unlimited),.manual(.stop),
                                       .grace(0),.grace(37),.grace(20),
                                       .provider(.codex, false),.provider(.claude, true),
                                       .provider(.antigravity, true),.provider(.gemini, false)]
        for command in cmds { model.perform(command) }
        check(actions == cmds)
        for minutes in [0, 37, 20] {
            state.power.graceMinutes = minutes
            model.refresh()
            check(model.state.power.graceMinutes == minutes && model.state.canFinish)
            check(model.state.powerTitle == "작업 준비 완료")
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
        check(state.returnHint.contains("충전기") && state.returnHint.contains("저장된 Wi-Fi"))
        check(state.returnHint.contains("핫스팟") && !state.returnHint.contains("30분"))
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
        let active = manual != 0 || (closed && (ac || !tools.isEmpty || grace > 0))
        let mode = service ?? (active ? "active" : "idle")
        let power = PowerSnapshot(hook: .integrated, service: mode, disabled: mode == "active",
            lidClosed: closed, paused: false, active: tools.count, seconds: grace,
            manualSeconds: manual, activeProviders: tools, externalPowerConnected: ac)
        return SettingsState(power: power, powerSource: "", virtualName: closed && mode == "active" ? "가상 화면" : nil,
            currentLink: .connected(closed && !ac ? phone : WiFi(id: Data("Test".utf8), security: 0)), hotspot: phone)
    }

    private static func checkPresentation() {
        for ac in [false, true] {
            let open = sample(ac: ac)
            check(!open.powerOn && open.powerTitle == "이동 준비 완료")
            check(open.powerDetail == "맥북을 닫아도 작업은 계속됩니다.")
            check(open.menuNetwork == "Wi-Fi" && open.menuRemote == nil)
        }
        var fresh = sample(ac: true, tools: [])
        fresh.keepOnAC = false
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
        check(!unknown.canStart && unknown.powerButton == "서비스 복구…")
        var protected = sample(closed: true, ac: true)
        protected.keepOnAC = false
        check(protected.powerTitle == "이동하며 작업 중")
        let idle = sample(tools: [])
        check(idle.toolNames == "없음" && idle.powerDetail == "작업이 없어 잠자면서 이동합니다.")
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
        let plugged = sample(closed: true, ac: true, tools: [], grace: 1080)
        check(plugged.powerTitle == "작업 준비 완료" && plugged.toolNames == nil)
        check(plugged.powerDetail == "전원이 연결된 동안 깨어 있습니다.")
        let timed = sample(manual: 2700)
        check(timed.powerTitle == "잠자기 방지 중" && timed.powerDetail == "설정한 시간이 45분 남았습니다.")
        let unlimited = sample(closed: true, ac: true, manual: -1)
        check(unlimited.powerTitle == "잠자기 방지 중" && unlimited.powerDetail == "직접 해제할 때까지 깨어 있습니다.")
        for service in ["low-battery", "thermal", "battery-unknown"] {
            let stopped = sample(closed: true, ac: true, manual: -1, service: service)
            check(stopped.powerTitle == "이동 작업 불가" && !stopped.canStart && !stopped.powerOn)
        }
        for service in ["idle", "stale", "missing", "preexisting", "external-change"] {
            let stopped = sample(closed: true, service: service)
            check(stopped.header.style == .attention && !stopped.powerOn)
        }
    }

    private static func checkGuide() {
        var s = sample(tools: [])
        s.missingProviders = [.claude, .antigravity, .gemini]
        s.hookStatus = ["claude": "upgrade"]
        var actions: [SettingsAction] = []
        let model = SettingsModel(read: { s }, handle: { actions.append($0) })
        let detected: Set<WorkProvider> = [.codex, .claude]
        model.beginGuide(.firstRun, detected: detected)
        check(model.guideStep == 1 && model.initialTools == detected)
        check(model.guideRequests(detected) == nil)
        model.guideNext()
        check(model.guideStep == 2)
        model.guideBack()
        check(model.guideStep == 1)
        model.guideNext()
        model.guideNext()
        model.guideNext()
        check(model.guideStep == 3 && model.guideRequests(detected) == detected)
        s.busy = true
        model.refresh()
        model.guideBack()
        check(model.guideStep == 3 && model.guideRequests(detected) == nil)
        s.busy = false
        model.refresh()
        model.recordGuideResult(requested: detected, failed: [.claude], ready: true)
        check(model.guideStep == 3 && model.guideConnected == [.codex])
        check(model.guideRequests(detected) == [.claude])
        model.recordGuideResult(requested: [.claude], failed: [], ready: true)
        model.guideBack()
        check(model.guideStep == 4 && model.guideConnected == detected && model.guideFailed.isEmpty)
        check(model.guideRequests(detected) == nil)
        model.showWelcome = false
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
        model.showWelcome = false
        model.beginGuide(.firstRun)
        model.guideNext()
        model.guideNext()
        model.recordGuideResult(requested: [], failed: [], ready: false)
        check(model.guideStep == 3 && model.guideRequests([]) == [])
        model.recordGuideResult(requested: [], failed: [], ready: true)
        check(model.guideStep == 4 && model.guideConnected.isEmpty && actions.isEmpty)
    }

    private static func renderSetup(to path: String) {
        NSApp.finishLaunching()
        var s = sample(tools: [])
        s.currentLink = .connected(phone)
        s.keepOnAC = false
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
            win.appearance = NSAppearance(named: .darkAqua)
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
        let tools: Set<WorkProvider> = [.codex, .claude]
        model.beginGuide(.firstRun, detected: tools)
        capture(WelcomeView(model: model, selected: tools), "welcome")
        model.guideNext()
        capture(WelcomeView(model: model, selected: tools), "guide-2")
        model.guideNext()
        capture(WelcomeView(model: model, selected: tools), "guide-3")
        s.power.checks = ["codex": "verified"]
        model.refresh()
        model.recordGuideResult(requested: tools, failed: [], ready: true)
        capture(WelcomeView(model: model, selected: tools), "guide-4")
        model.showWelcome = false
        model.beginGuide(.firstRun)
        model.guideNext()
        model.guideNext()
        model.recordGuideResult(requested: [], failed: [], ready: true)
        capture(WelcomeView(model: model, selected: []), "guide-manual")
        model.showWelcome = false
        model.beginGuide(.migration)
        capture(WelcomeView(model: model, selected: tools), "upgrade")
        model.showWelcome = false
        s.power.checks = ["claude": "verified", "codex": "started"]
        model.refresh()
        capture(SettingsContent(model: model), "work", size: NSSize(width: 468, height: 494))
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
        let cases: [(String, SettingsState)] = [
            ("open", sample(ac: true)), ("idle", sample(tools: [])),
            ("moving", sample(closed: true)), ("grace", sample(closed: true, tools: [], grace: 1080)),
            ("powered", sample(closed: true, ac: true, tools: [])), ("timed", sample(manual: 2700)),
            ("unlimited", sample(manual: -1)), ("manual", sample(ac: true)),
            ("low", sample(service: "low-battery")), ("all-tools", sample(tools: Set(WorkProvider.allCases))),
            ("light", sample(closed: true))
        ]
        for (name, sample) in cases {
            let model = SettingsModel(read: { sample }, handle: { _ in preconditionFailure() })
            let view = StatusMenu(model: model, select: { _ in }, quit: {}, showManual: name == "manual")
                .background(Color(nsColor: .windowBackgroundColor))
            let controller = NSHostingController(rootView: view)
            let win = NSWindow(contentViewController: controller)
            win.isReleasedWhenClosed = false
            win.appearance = NSAppearance(named: name == "light" ? .aqua : .darkAqua)
            let content = controller.view
            win.setContentSize(content.fittingSize)
            win.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
            content.layoutSubtreeIfNeeded()
            check(abs(content.bounds.width - 342) < 1 && (145...440).contains(content.bounds.height))
            let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: rep)
            let dest = URL(fileURLWithPath: path).appendingPathComponent("menu-\(name).png")
            try! rep.representation(using: .png, properties: [:])!.write(to: dest)
            win.close()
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
                    settings.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: panel))
                    panel.setContentSize(NSSize(width: 438, height: 320))
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                content.layoutSubtreeIfNeeded()
                if theme == "small" {
                    check(content.bounds.size == NSSize(width: 438, height: 320))
                } else {
                    check(content.bounds.width == 468)
                    if page == .power { check((410...435).contains(content.bounds.height)) }
                    if page == .hotspot { check(content.bounds.height > 445) }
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
