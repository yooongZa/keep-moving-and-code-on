import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsModel: ObservableObject {
    enum GuideMode { case firstRun, migration, review }
    @Published var showWelcome = false { didSet { updateMonitoring() } }
    @Published private(set) var guideMode: GuideMode = .firstRun
    @Published private(set) var guideStep = 1 { didSet { updateMonitoring() } }
    @Published private(set) var guideConnected: Set<WorkProvider> = []
    @Published private(set) var guideFailed: Set<WorkProvider> = []
    private(set) var initialTools: Set<WorkProvider> = []
    var upgrading: Bool { guideMode == .migration }
    var reviewingGuide: Bool { guideMode == .review }
    @Published var page: SettingsPage = .power { didSet { updateMonitoring() } }
    @Published private(set) var state: SettingsState
    private let read: () -> SettingsState
    private let handle: (SettingsAction) -> Void
    private let approvals: CodexApprovalMonitor?
    private var observing = false
    private var scope: CodexApprovalScope?
    private var approvalInvalidated = false
    var windowOpen = false { didSet { updateMonitoring() } }

    init(read: @escaping () -> SettingsState, handle: @escaping (SettingsAction) -> Void,
         approvals: CodexApprovalMonitor? = nil) {
        self.read = read
        self.handle = handle
        self.approvals = approvals
        self.state = read()
    }
    private func updateMonitoring() {
        guard let approvals else { return }
        let visible = showWelcome ? guideStep == 4 && guideConnected.contains(.codex) : page == .power
        let enabled = windowOpen && visible && state.detects(.codex)
            && state.hookStatus["codex"] == "ready" && state.power.codexHistory != "checking"
        guard enabled != observing else { return }
        observing = enabled
        if enabled {
            approvals.start { [weak self] verdict in
                self?.scope = verdict
                self?.approvalInvalidated = verdict == .checking || verdict == .unavailable
                self?.refresh()
            }
        } else {
            // A close or tab change can precede the file event or its debounced check.
            // Keep stale approvals hidden in the menu until the next successful check.
            if !approvals.stop() { approvalInvalidated = true }
            scope = nil
            refresh()
        }
    }
    func revalidateApprovals() { approvals?.revalidate() }
    func refresh(recovered: Bool = false) {
        var next = read()
        if recovered { approvalInvalidated = false }
        if approvals != nil { next.codexScope = scope }
        if approvalInvalidated && next.detects(.codex) && next.power.codexHistory != "checking" {
            next.power.codexTrust = "unknown"
            next.power.codexHookChecks = [:]
        }
        if state != next { state = next }
        updateMonitoring()
    }
    func beginGuide(_ mode: GuideMode) {
        guard !showWelcome else { return }
        refresh()
        guideMode = mode
        guideStep = upgrading ? 3 : 1
        guideFailed = []
        guideConnected = reviewingGuide ? Set(WorkProvider.allCases.filter(state.detects)) : []
        initialTools = upgrading ? state.upgrades : guideConnected
        showWelcome = true
    }

    var canGetStarted: Bool {
        showWelcome && guideMode == .firstRun && !state.busy && !state.installing && state.power.serviceReady
    }

    func finishFirstRun(skipping: Bool = false, completion: () -> Void) {
        guard showWelcome, guideMode == .firstRun, skipping || canGetStarted else { return }
        showWelcome = false
        completion()
    }

    func guideNext() {
        guard showWelcome, !state.busy, reviewingGuide, guideStep < 4 else { return }
        guideStep += 1
    }
    func guideBack() {
        guard showWelcome, !state.busy, reviewingGuide, guideStep > 1 else { return }
        guideStep -= 1
    }
    func guideRequests(_ selected: Set<WorkProvider>) -> Set<WorkProvider>? {
        guard showWelcome, upgrading, guideStep == 3, !state.busy else { return nil }
        return guideFailed.isEmpty ? selected.subtracting(guideConnected) : guideFailed
    }
    func recordGuideResult(requested: Set<WorkProvider>, failed: Set<WorkProvider>) {
        guard showWelcome, upgrading, guideStep == 3 else { return }
        guideConnected.formUnion(requested.subtracting(failed))
        guideFailed = failed
    }
    func perform(_ action: SettingsAction) {
        handle(action)
        // A permission prompt or confirmation may have been cancelled.
        refresh()
    }
}


// The status item and the preferences window use the same action handlers.
// Closing the popover cancels only its status refresh, not any running work.
struct StatusMenu: View {
    @ObservedObject var model: SettingsModel
    let select: (SettingsPage?) -> Void
    let quit: () -> Void
    @State private var showManual: Bool
    private var s: SettingsState { model.state }

    init(model: SettingsModel, select: @escaping (SettingsPage?) -> Void,
         quit: @escaping () -> Void, showManual: Bool = false) {
        self.model = model
        self.select = select
        self.quit = quit
        _showManual = State(initialValue: showManual)
    }

    var body: some View {
        VStack(spacing: 0) {
            if showManual && s.canStart {
                ManualPanel(back: { showManual = false }) { mode in
                    showManual = false
                    model.perform(.manual(mode))
                }
            } else {
                overview
            }
        }
        .frame(width: 342)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                model.refresh()
            }
        }
        .onChange(of: s.canStart) { _, canStart in
            if !canStart { showManual = false }
        }
    }

    @ViewBuilder private var overview: some View {
        VStack(spacing: 13) {
            if showsPowerStatus {
                Button { select(.power) } label: {
                    PowerSummary(header: s.header)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("Open Keep Awake settings"))
                .accessibilityIdentifier("power-summary")
            }
            if s.hasInactiveTimer {
                HStack {
                    Text(s.power.manualSummary ?? "").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("Stop timer")) { model.perform(.manual(.stop)) }
                        .disabled(!s.allowsManual(.stop))
                        .accessibilityIdentifier("manual-stop")
                }
            } else if s.canStart || s.timerSet {
                KeepAwakeControls(timer: s.timer, canExtend: s.allowsManual(.add30),
                    choose: { model.perform(.manual($0)) }, custom: { showManual = true })
                    .disabled(!s.allowsManual(s.timer.switchMode))
            }
            if let detail = s.automaticDetail {
                Label(detail, systemImage: "bolt.fill")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if s.power.paused && s.canConfigure && s.power.serviceReady {
                Button(L("Resume Keep Awake")) { model.perform(.power) }
            } else if !s.canStart && !s.timerSet && !s.busy && !s.installing && s.header.style == .attention {
                Button(L("Open Keep Awake settings")) { select(.power) }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        if let minutes = s.power.expiring(at: Date().timeIntervalSince1970) {
            separator
            VStack(alignment: .leading, spacing: 7) {
                Text(L("Without activity, task detection ends in {0} min.", "\(minutes)"))
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("Stay awake for one hour")) { model.perform(.manual(.extend)) }
                    .disabled(!s.allowsManual(.extend))
                    .accessibilityIdentifier("extend-work")
            }.padding(12)
        }
        separator
        VStack(spacing: 0) {
            row(.power, "chevron.left.forwardslash.chevron.right", L("Automatic task detection"), s.detectionDetail)
            row(.hotspot, "personalhotspot", L("iPhone hotspot"), s.hotspot == nil ? nil : s.menuNetwork)
            if let screen = s.menuRemote { row(.remote, "display", L("Remote display"), screen) }
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        separator
        HStack(spacing: 5) {
            Button { select(nil) } label: { command("gearshape", L("Settings…"), "⌘,") }
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityIdentifier("open-settings")
            Spacer(minLength: 0)
            Button(action: quit) { command("power", L("Quit"), "⌘Q") }
                .keyboardShortcut("q", modifiers: .command)
                .disabled(s.busy)
                .accessibilityIdentifier("quit-app")
        }
        .buttonStyle(StatusButton())
        .padding(7)
    }

    private var showsPowerStatus: Bool {
        // The timer and automatic detail below cover normal protection.
        switch s.header.style {
        case .ready, .active, .grace, .timer: return false
        case .paused: return s.power.paused
        case .attention, .pending, .safety: return true
        }
    }

    private var separator: some View { Divider().padding(.horizontal, 17) }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16))
            .frame(width: 19).foregroundStyle(.secondary).accessibilityHidden(true)
    }

    private func command(_ icon: String, _ title: String, _ shortcut: String) -> some View {
        HStack(spacing: 10) {
            symbol(icon)
            Text(title).font(.system(size: 14))
            Text(shortcut).font(.system(size: 12.5)).foregroundStyle(.secondary).accessibilityHidden(true)
        }.padding(.horizontal, 12).frame(minHeight: 35)
    }

    private func row(_ page: SettingsPage, _ icon: String, _ title: String, _ value: String?) -> some View {
        Button { select(page) } label: {
            HStack(spacing: 11) {
                symbol(icon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium))
                    if let value {
                        Text(value).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold())
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 36)
        }
        .buttonStyle(StatusButton())
        .help(L("Open {0} settings", page.name))
        .accessibilityIdentifier("status-\(page.rawValue)")
    }

}

// Onboarding renders the same SwiftUI controls without access to the live action handler.
struct KeepAwakeControls: View {
    let timer: SleepTimer
    let canExtend: Bool
    let choose: (ManualMode) -> Void
    let custom: () -> Void

    static var example: some View {
        KeepAwakeControls(timer: SleepTimer(seconds: 0), canExtend: false, choose: { _ in }, custom: {})
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Menu preview") + ". " + L("Switch on for 1 hour") + ". " + SleepTimer(seconds: 0).detail)
    }

    var body: some View {
        VStack(spacing: 12) {
            timerSwitch
            if let clock = timer.clock {
                Text(clock)
                    .font(.system(size: 36, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .accessibilityLabel(L("{0} min left", "\((timer.seconds + 59) / 60)"))
                    .accessibilityIdentifier("timer-clock")
                if canExtend {
                    HStack(spacing: 8) {
                        if timer.seconds < 86400 - 1800 {
                            timerButton("+" + PowerHeader.duration(30), "manual-add-30") { choose(.add30) }
                        }
                        let label = timer.seconds > 86400 - 3600 ? L("Extend to 24 hr") : "+" + PowerHeader.duration(60)
                        timerButton(label, "manual-add-60") { choose(.add60) }
                    }
                }
            } else if !timer.isOn {
                presets
            }
            Text(timer.detail)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var timerSwitch: some View {
        HStack(spacing: 11) {
            Image(systemName: timer.isOn ? "timer" : "laptopcomputer")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white).frame(width: 39, height: 39)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(timer.title).font(.system(size: 18, weight: .semibold))
                if !timer.isOn || timer.seconds < 0 {
                    Text(timer.isOn ? L("Until stopped") : L("Switch on for 1 hour"))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Toggle(timer.title, isOn: Binding(get: { timer.isOn }, set: { enabled in
                guard enabled != timer.isOn else { return }
                choose(timer.switchMode)
            }))
            .toggleStyle(.switch).labelsHidden().controlSize(.large)
            .help(timer.isOn ? L("Stop timer") : L("Stay awake for one hour"))
            .accessibilityLabel(timer.isOn ? L("Stop timer") : L("Stay awake for one hour"))
            .accessibilityIdentifier("timer-switch")
        }
    }

    private var presets: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                ForEach([15, 30, 60, 120], id: \.self) { minutes in
                    timerButton(PowerHeader.duration(minutes), "manual-\(minutes)") {
                        choose(.timed(minutes))
                    }
                }
            }
            HStack(spacing: 7) {
                timerButton(L("Custom…"), "manual-open", icon: "slider.horizontal.3") { custom() }
                timerButton(L("Unlimited"), "manual-unlimited", icon: "infinity") { choose(.unlimited) }
            }
        }
    }

    private func timerButton(_ title: String, _ id: String, icon: String? = nil,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                Text(title)
            }
            .font(.system(size: 13, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 33)
            .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(StatusButton())
        .accessibilityIdentifier(id)
    }
}

private struct StatusButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabelView(configuration: configuration)
    }

    private struct LabelView: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(Color.primary.opacity(enabled ? (configuration.isPressed ? 0.15 : hovered ? 0.08 : 0) : 0),
                            in: RoundedRectangle(cornerRadius: 10))
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovered = $0 }
        }
    }
}

private struct PowerSummary: View {
    let header: PowerHeader
    private var badge: (name: String, color: Color) {
        switch header.style {
        case .ready: return ("laptopcomputer", .blue)
        case .active: return ("bolt.fill", .green)
        case .grace: return ("clock", .orange)
        case .timer: return ("timer", .purple)
        case .paused: return ("pause.fill", .gray)
        case .pending: return ("clock", .blue)
        case .attention: return ("exclamationmark.triangle", .orange)
        case .safety: return ("exclamationmark.triangle", .red)
        }
    }
    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: badge.name).font(.system(size: 25, weight: .medium))
                .foregroundStyle(.white).frame(width: 51, height: 51)
                .background(badge.color.gradient, in: RoundedRectangle(cornerRadius: 15))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(header.title).font(.system(size: 19, weight: .bold))
                Text(header.detail).font(.system(size: 13)).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }
}

private struct ManualPanel: View {
    let back: () -> Void
    let start: (ManualMode) -> Void
    @State private var unlimited = false
    @State private var minutes = "60"
    private var mode: ManualMode? { unlimited ? .unlimited : ManualMode.duration(minutes) }

    var body: some View {
        VStack(spacing: 0) {
            Text(L("Choose how long to prevent sleep")).font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .overlay(alignment: .leading) {
                    circleButton("chevron.left", title: L("Back"), action: back)
                }
            Picker(L("Duration"), selection: $unlimited) {
                Text(L("Set duration")).tag(false)
                Text(L("No limit")).tag(true)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
            Group {
                if unlimited {
                    VStack(spacing: 7) {
                        Image(systemName: "infinity").font(.system(size: 42)).foregroundStyle(Color.accentColor)
                        Text(L("Stay awake until you stop the timer.")).foregroundStyle(.secondary)
                    }
                } else {
                    durationPicker
                }
            }
            .frame(height: 141)
            Text(mode == nil ? L("Enter 1 to 1,440 minutes.") : L("Your Mac stays awake even with the lid closed."))
                .font(.system(size: 13)).foregroundStyle(mode == nil ? Color.red : Color.secondary)
                .padding(.bottom, 13)
            Button {
                if let mode { start(mode) }
            } label: {
                Text(L("Start")).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background(Color(red: 0.03, green: 0.49, blue: 0.94),
                                in: RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .opacity(mode == nil ? 0.4 : 1)
            .disabled(mode == nil)
            .accessibilityIdentifier("manual-start")
        }
        .padding(.horizontal, 17).padding(.bottom, 17)
    }

    private var durationPicker: some View {
        VStack(spacing: 14) {
            HStack(spacing: 15) {
                circleButton("minus", title: L("Subtract 5 minutes")) { adjust(-5) }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    TextField(L("min"), text: $minutes)
                        .textFieldStyle(.plain).multilineTextAlignment(.center)
                        .font(.system(size: 38, weight: .semibold)).monospacedDigit()
                        .frame(width: CGFloat(max(2, min(4, minutes.count))) * 25)
                        .accessibilityLabel(L("Duration in minutes"))
                    Text(L("min")).font(.system(size: 16, weight: .medium))
                }
                circleButton("plus", title: L("Add 5 minutes")) { adjust(5) }
            }
            HStack(spacing: 7) {
                ForEach([15, 30, 60, 120], id: \.self) { value in
                    let selected = mode == .timed(value)
                    Button { minutes = String(value) } label: {
                        Text(PowerHeader.duration(value))
                            .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background((selected ? Color.accentColor : Color.primary).opacity(selected ? 0.15 : 0.05),
                                        in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func circleButton(_ name: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 15, weight: .medium))
                .frame(width: 33, height: 33).background(Color.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(title))
    }

    private func adjust(_ step: Int) {
        let value = max(1, min(1440, Int(minutes) ?? 60))
        minutes = String(max(1, min(1440, value + step)))
    }
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private(set) var window: NSWindow?
    private var timer: Timer?
    private var pageChange: AnyCancellable?
    private var userResized = false
    private var showingFirstRun = false
    init(_ model: SettingsModel) {
        self.model = model
        super.init()
        pageChange = model.$page.removeDuplicates().sink { [weak self] page in
            self?.sizeForPage(page)
        }
    }

    private func height(for page: SettingsPage) -> CGFloat {
        switch page {
        case .power: return 494
        case .hotspot: return 468
        case .remote: return model.state.power.lidClosed == true || !model.state.remoteEnabled ? 406 : 348
        }
    }

    // Keep the title bar still on tab changes. A manual resize takes precedence
    // for the lifetime of this settings window, including later openings.
    private func sizeForPage(_ page: SettingsPage) {
        guard let panel = window, !showingFirstRun, !userResized, !panel.inLiveResize else { return }
        let old = panel.frame
        var content = panel.contentRect(forFrameRect: old)
        content.size.height = height(for: page)
        var frame = panel.frameRect(forContentRect: content)
        frame.origin.y = old.maxY - frame.height
        panel.setFrame(panel.constrainFrameRect(frame, to: panel.screen), display: true)
    }
    func windowWillStartLiveResize(_ notification: Notification) { userResized = true }

    func show(_ page: SettingsPage?) {
        model.refresh()
        if let page { model.page = page }
        if model.showWelcome && model.guideMode == .firstRun && !showingFirstRun {
            // Keep optional tools and permissions out of sight until requested.
            window?.close()
            showingFirstRun = true
            let content = NSHostingController(rootView: WelcomeView(model: model, selected: []))
            let panel = NSWindow(contentViewController: content)
            panel.title = "KEEP MOVING AND CODE ON"
            panel.styleMask = [.titled]
            panel.isReleasedWhenClosed = false
            panel.setContentSize(content.view.fittingSize)
            panel.center()
            panel.delegate = self
            window = panel
        } else if window == nil {
            let content = NSHostingController(rootView: SettingsContent(model: model))
            content.sizingOptions = []
            let panel = NSWindow(contentViewController: content)
            panel.title = L("KEEP MOVING AND CODE ON Settings")
            panel.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            panel.titlebarAppearsTransparent = true
            panel.isReleasedWhenClosed = false
            panel.backgroundColor = .windowBackgroundColor
            panel.contentMinSize = NSSize(width: 438, height: 320)
            panel.contentMaxSize = NSSize(width: 690, height: 800)
            panel.setContentSize(NSSize(width: 468, height: height(for: model.page)))
            panel.center()
            panel.delegate = self
            window = panel
        }
        if timer == nil {
            let t = Timer(timeInterval: 2, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
            t.tolerance = 0.25
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        NSApp.activate()
        model.windowOpen = true
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }
    @objc private func refresh() {
        if window?.isVisible == true && window?.isMiniaturized == false {
            model.refresh()
            if showingFirstRun, let panel = window, let content = panel.contentView,
               content.bounds.size != content.fittingSize {
                panel.setContentSize(content.fittingSize)
            }
        }
    }
    func windowDidBecomeKey(_ notification: Notification) {
        model.revalidateApprovals()
    }
    func windowWillClose(_ notification: Notification) {
        model.windowOpen = false
        timer?.invalidate()
        timer = nil
        if showingFirstRun {
            showingFirstRun = false
            window = nil
        }
        if model.state.editingPhone { model.perform(.editPhone(false)) }
    }
}

struct SettingsContent: View {
    @ObservedObject var model: SettingsModel
    @State private var showsPhoneSetup = false
    @State private var advanced = false
    private var s: SettingsState { model.state }
    @Environment(\.colorScheme) private var scheme
    private var surface: Color { Color.primary.opacity(scheme == .dark ? 0.065 : 0.035) }
    private var outline: Color { Color.primary.opacity(scheme == .dark ? 0.09 : 0.08) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach(SettingsPage.allCases) { page in
                    let selected = page == model.page
                    Button {
                        if page != .hotspot && s.editingPhone { model.perform(.editPhone(false)) }
                        model.page = page
                    } label: {
                        Label(page.name, systemImage: page.symbol)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(scheme == .dark ? Color.white.opacity(0.15) : Color.white)
                                        .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("tab-\(page.rawValue)")
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
            .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 4)

            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    switch model.page {
                    case .power: power
                    case .hotspot: hotspot
                    case .remote: remote
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            .id(model.page)
            Divider()
            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    Toggle(L("Start at login"), isOn: Binding(
                        get: { s.loginItem == .enabled },
                        set: { model.perform(.launchAtLogin($0)) }))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(s.loginItem == .unavailable)
                        .help(L("Launch the menu bar app at login."))
                        .accessibilityIdentifier("launch-at-login")
                    Button { model.perform(.login) } label: {
                        if s.loginItem == .needsApproval || s.loginItem == .unavailable {
                            Text(s.loginItem == .needsApproval ? L("Approve") : L("Review"))
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel(L("Open Login Items"))
                    .help(L("Open Login Items in System Settings"))
                }
                Divider().frame(height: 14)
                Button { model.perform(.log) } label: {
                    Label(L("Recent activity"), systemImage: "clock.arrow.circlepath")
                }
                .help(L("Open the activity log"))
                Spacer()
                Menu {
                    Button(L("Show Guide Again")) { model.beginGuide(.review) }
                        .disabled(s.busy || s.savingPhone)
                    Divider()
                    if s.updateAvailable {
                        Button(L("Check for Updates…")) { model.perform(.updateApp) }
                            .disabled(!s.power.canMaintain)
                    }
                    if s.serviceUpdate || s.power.service == "missing" {
                        Button(L("Install or Update Power Service…")) { model.perform(.updateService) }
                    }
                    Button(L("Remove Integrations and Service…")) { model.perform(.remove) }
                } label: {
                    Text(L("Version ") + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.2"))
                }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(L("Manage app and service"))
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .padding(.horizontal, 24).frame(minHeight: 47)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: model.page, initial: true) { _, page in
            if page == .hotspot && s.hotspot == nil && !s.editingPhone && s.allowed {
                model.perform(.editPhone(true))
            }
        }
        .sheet(isPresented: $model.showWelcome) {
            WelcomeView(model: model, selected: model.initialTools).interactiveDismissDisabled()
        }
        .sheet(isPresented: $showsPhoneSetup) { PhoneSetupView() }
    }

    @ViewBuilder private var power: some View {
        if [.paused, .safety, .attention, .pending].contains(s.header.style) {
            HStack(spacing: 10) {
                PowerSummary(header: s.header)
                Spacer(minLength: 0)
                if let button = s.powerButton {
                    Button(button) { model.perform(.power) }
                } else if s.busy || s.installing {
                    ProgressView().controlSize(.small)
                }
            }
        }
        if let message = s.message {
            Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        group(L("Automatic task detection")) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                ForEach(WorkProvider.allCases, id: \.self) { tool in
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(tool.name, isOn: Binding(
                            get: { s.detects(tool) },
                            set: { model.perform(.provider(tool, $0)) }))
                            .toggleStyle(.checkbox)
                            .help(tool == .codex ? SettingsState.codexHistoryNotice :
                                  (s.missingProviders.contains(tool) ? L("Select to add task hooks.") : tool.name))
                            .accessibilityIdentifier("detect-" + tool.rawValue)
                        Text(s.detectionStatus(tool)).font(.caption).foregroundStyle(.secondary)
                            .padding(.leading, 20)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .disabled(!s.canConfigure)
            if !s.guideTools.isEmpty {
                Divider().padding(.leading, 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Tool setup and verification")).font(.headline).accessibilityAddTraits(.isHeader)
                    if s.guideTools.contains(where: { s.taskTrial($0) == .waiting }) {
                        Text(SettingsState.detectionPurpose).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HookGuide(model: model, tools: s.guideTools)
                }
                .padding(.top, 10)
                .padding(.horizontal, 14).padding(.bottom, 12)
                .accessibilityIdentifier("hook-guide")
            }
            Divider().padding(.leading, 14)
            GracePicker(minutes: s.power.graceMinutes) { model.perform(.grace($0)) }
                .disabled(!s.canConfigure)
            Divider().padding(.leading, 14)
            setting(L("Stay awake on power without a task"),
                on: s.keepOnAC, action: SettingsAction.keepOnAC)
                .disabled(s.power.lidClosed != false || !s.canConfigure)
                .help(L("Only applies while the lid is closed."))
        }
        HStack(alignment: .top) {
            Text(L("Protection stops if the Mac overheats or the battery drops below 20%."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if s.power.hook == .integrated && !s.power.paused && s.power.service != "missing" {
                Menu {
                    Button(L("Pause all protection…")) { model.perform(.power) }
                    if s.canFinish {
                        Button(L("Mark tasks as finished…")) { model.perform(.finish) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 16))
                }
                .disabled(!s.canConfigure)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel(L("More options"))
                .help(L("Pause protection or mark tasks as finished"))
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var hotspot: some View {
        if s.hotspot == nil || s.editingPhone {
            summary(L("Remember my hotspot"),
                    detail: L("Connect to your iPhone once in the Mac Wi-Fi menu."),
                    icon: "personalhotspot", color: .blue) {
                if s.editingPhone && s.hotspot != nil {
                    Button(L("Cancel")) { model.perform(.editPhone(false)) }.disabled(s.savingPhone)
                }
            }
            group(L("Personal Hotspot")) {
                VStack(alignment: .leading, spacing: 10) {
                    if !s.editingPhone || !s.allowed {
                        Text(s.allowed ? L("Confirm the connected iPhone name before saving.") : L("Allow location access to read your current Wi-Fi name."))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button(s.allowed ? L("Check current Wi-Fi") : L("Allow location access…")) {
                            model.perform(s.editingPhone ? .location : .editPhone(true))
                        }.buttonStyle(.borderedProminent)
                    } else {
                        HStack {
                            Text(L("Current Wi-Fi")).foregroundStyle(.secondary)
                            Spacer()
                            Text(s.currentLink.network?.name ?? L("Checking…"))
                                .lineLimit(1).truncationMode(.middle).fontWeight(.semibold)
                        }
                        if let error = s.phoneError {
                            Text(error).foregroundStyle(.orange)
                        } else {
                            Text(L("Check your iPhone’s name before saving. Auto-join uses cellular data."))
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        let candidate = s.candidate
                        Button(L("Use this hotspot")) {
                            if let candidate { model.perform(.remember(candidate)) }
                        }
                        .buttonStyle(.borderedProminent).disabled(candidate == nil || s.savingPhone)
                        .accessibilityIdentifier("remember-hotspot")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        } else {
            summary(s.networkTitle, detail: s.networkDetail, icon: "personalhotspot", color: .blue) {
                if !s.allowed && s.automatic {
                    Button(L("Location access…")) { model.perform(.location) }
                } else if s.automatic {
                    Button(L("Check connection")) { model.perform(.check) }.disabled(s.note == .testing)
                }
            }
            group(L("Personal Hotspot")) {
                HStack(spacing: 10) {
                    symbol("iphone")
                    Text(s.hotspot?.name ?? "").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("Change")) { model.perform(.editPhone(true)) }
                    Menu {
                        Button(L("Forget hotspot…")) { model.perform(.forget) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }.padding(.horizontal, 14).frame(minHeight: 44)
                Divider().padding(.leading, 14)
                setting(L("Auto-join on the move"), on: s.automatic, action: SettingsAction.automatic)
                if s.automatic {
                    Divider().padding(.leading, 14)
                    Text(s.returnHint).foregroundStyle(.secondary).font(.callout)
                        .fixedSize(horizontal: false, vertical: true).padding(14)
                }
            }
            DisclosureGroup(L("Advanced"), isExpanded: $advanced) {
                setting(L("Only during tasks or timers"), on: s.workOnly, action: SettingsAction.workOnly)
                setting(L("Use the Mac Wi-Fi menu"),
                        hint: s.wifiMenu && !s.accessibility ? L("Requires Accessibility access.") : nil,
                        on: s.wifiMenu && s.accessibility, action: SettingsAction.wifiMenu)
            }
        }
        Button { showsPhoneSetup = true } label: {
            Label(L("Set up iPhone automation"), systemImage: "qrcode.viewfinder")
        }.buttonStyle(.link).help(PhoneShortcut.automation.guide.summary).accessibilityIdentifier("iphone-automation")
    }

    @ViewBuilder private var remote: some View {
        if s.power.lidClosed == true || !s.remoteEnabled {
            summary(s.remoteTitle, detail: s.remoteStatus, icon: "display",
                    color: s.remoteEnabled ? .indigo : .secondary) { EmptyView() }
        }
        group(L("Virtual display")) {
            setting(L("Prepare a display when the lid closes"), on: s.remoteEnabled, action: SettingsAction.remote)
            Divider().padding(.leading, 14)
            detail("display", s.resolution == nil ? L("Default resolution") : L("Resolution"), s.resolution ?? "1600 × 1000")
        }
        Text(L("An existing virtual display takes priority."))
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        group(L("Screen lock")) {
            detail("lock", L("Lock delay and password"), L("Use macOS settings"))
        }
    }

    private func summary<Accessory: View>(_ title: String, detail: String?, icon: String, color: Color,
                                          @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: 13) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 20, weight: .semibold))
                if let detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            accessory().fixedSize()
        }
        .padding(.horizontal, 3)
        .frame(minHeight: 57)
    }
    private func group<Content: View>(_ title: String, @ViewBuilder rows: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 3)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: rows)
                .background(surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(outline, lineWidth: 1))
        }
    }
    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 15)).foregroundStyle(.secondary)
            .frame(width: 20).accessibilityHidden(true)
    }
    private func detail(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            symbol(icon)
            Text(title)
            Spacer(minLength: 2)
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }.fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).frame(minHeight: 38)
    }
    private func setting(_ title: String, hint: String? = nil, on: Bool,
                         action: @escaping (Bool) -> SettingsAction) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { model.perform(action($0)) })) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let hint { Text(hint).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(hint ?? ""))
        .padding(.horizontal, 14).padding(.vertical, hint == nil ? 9 : 13).frame(minHeight: 46)
    }
}

private struct GracePicker: View {
    let minutes: Int
    let change: (Int) -> Void
    @State private var editing = false
    @State private var draft = ""

    private var choices: [Int] {
        GracePeriod.presets.contains(minutes) ? GracePeriod.presets : (GracePeriod.presets + [minutes]).sorted()
    }
    private var selection: Binding<Int> {
        Binding(get: { minutes }, set: { choice in
            if choice == -1 {
                draft = String(minutes)
                editing = true
            } else if choice != minutes {
                change(choice)
            }
        })
    }
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(L("Keep awake after tasks"))
            Spacer(minLength: 4)
            Picker(L("Keep awake after tasks"), selection: selection) {
                ForEach(choices, id: \.self) { value in
                    Text(GracePeriod.title(value)).tag(value)
                }
                Divider()
                Text(L("Custom…")).tag(-1)
            }
            .pickerStyle(.menu).labelsHidden().frame(width: 124)
            .accessibilityIdentifier("grace-minutes")
            .help(L("Applies after the last task ends with the lid closed."))
        }
        .padding(.horizontal, 14).frame(minHeight: 43)
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("Keep awake after tasks")).font(.headline)
                HStack {
                    TextField("0~1440", text: $draft)
                        .accessibilityLabel(L("Additional minutes"))
                        .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 78)
                    Text(L("min"))
                }
                Text(L("Up to 1,440 min · 0 ends protection immediately"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(L("Cancel")) { editing = false }.keyboardShortcut(.cancelAction)
                    Button(L("Apply")) {
                        guard let value = GracePeriod.parse(draft) else { return }
                        editing = false
                        if value != minutes { change(value) }
                    }
                    .disabled(GracePeriod.parse(draft) == nil)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22).frame(width: 315)
        }
    }
}
