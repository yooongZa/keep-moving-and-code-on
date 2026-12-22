import AppKit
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
    @Published private(set) var timerChoice: TimerChoice = .minutes(60)
    // Keep only the sleep controls on the last confirmed frame during a command.
    // The rest of the window and all action guards continue to use live state.
    private var timerPresentation: (confirmed: SettingsState, switchOn: Bool)?
    var sleepState: SettingsState { timerPresentation?.confirmed ?? state }
    var switchOn: Bool { timerPresentation?.switchOn ?? state.timer.isOn }
    var displayedTimer: SleepTimer { switchOn ? sleepState.timer : SleepTimer(seconds: 0) }
    var changingTimer: Bool { timerPresentation != nil }
    private let read: () -> SettingsState
    private let handle: (SettingsAction) -> Void
    private let approvals: CodexApprovalMonitor?
    private var observing = false
    private var scope: CodexApprovalScope?
    private var approvalInvalidated = false
    var windowOpen = false { didSet { updateMonitoring() } }
    var hotspotVisible: Bool { windowOpen && page == .hotspot }

    init(read: @escaping () -> SettingsState, handle: @escaping (SettingsAction) -> Void,
         approvals: CodexApprovalMonitor? = nil) {
        self.read = read
        self.handle = handle
        self.approvals = approvals
        self.state = read()
    }
    private func updateMonitoring() {
        guard let approvals else { return }
        let visible = showWelcome ? guideStep == 4 && guideConnected.contains(.codex) : page == .detection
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
        if !next.busy || !next.power.serviceReady || !next.power.stateReadable || next.installing || next.power.paused {
            timerPresentation = nil
        }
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
    func select(_ target: SettingsPage) {
        if target != .hotspot && state.editingPhone && !state.savingPhone { perform(.editPhone(false)) }
        page = target
    }

    func retryKeepAwake() {
        refresh()
        guard state.canRepair else { return }
        perform(.updateService)
    }

    func selectDuration(_ choice: TimerChoice) {
        guard !changingTimer, state.canChooseDuration else { return }
        if case .minutes(let value) = choice, !(1...1440).contains(value) { return }
        timerChoice = choice
    }

    func setTimer(_ enabled: Bool) {
        guard !changingTimer else { return }
        refresh()
        guard enabled != state.timerSet else { return }
        let mode: ManualMode
        if !enabled {
            mode = .stop
        } else {
            switch timerChoice {
            case .minutes(let minutes): mode = state.preset(minutes)
            case .unlimited: mode = .unlimited
            }
        }
        guard state.allowsManual(mode) else { return }
        perform(.manual(mode))
    }

    func perform(_ action: SettingsAction) {
        if case .manual = action, state.busy || changingTimer { return }
        handle(action)
        if case .manual(let mode) = action {
            // Reflect the click immediately so NSSwitch never jumps back while
            // the service catches up. Only show a countdown once confirmed.
            timerPresentation = (state, mode != .stop)
        }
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
        VStack(spacing: 0) { overview }
        .frame(width: 342)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                model.refresh()
            }
        }
        .onChange(of: s.canChooseDuration) { _, available in
            if !available { showManual = false }
        }
    }

    @ViewBuilder private var overview: some View {
        SleepControls(model: model, showManual: $showManual, open: { select($0) })
            .padding(.horizontal, 18).padding(.vertical, 14)
        separator
        VStack(spacing: 0) {
            DetectionLink(state: model.sleepState) { select(.detection) }
            row(.hotspot, s.hotspot == nil ? nil : s.menuNetwork)
            if let screen = s.menuRemote { row(.remote, screen) }
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        separator
        HStack(spacing: 5) {
            Button { select(nil) } label: { command("gearshape", L("Settings…"), "⌘,") }
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityIdentifier("open-settings")
            Spacer(minLength: 0)
            Button { if !s.busy { quit() } } label: { command("power", L("Quit"), "⌘Q") }
                .keyboardShortcut("q", modifiers: .command)
                .disabled(model.sleepState.busy)
                .accessibilityIdentifier("quit-app")
        }
        .buttonStyle(StatusButton())
        .padding(7)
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

    private func row(_ page: SettingsPage, _ value: String?) -> some View {
        Button { select(page) } label: {
            HStack(spacing: 11) {
                symbol(page.symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.name).font(.system(size: 14, weight: .medium))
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

private struct SleepOptionLabel<Title: View>: View {
    let symbol: String
    let hint: String
    @ViewBuilder let title: () -> Title

    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: symbol).font(.system(size: 16))
                .frame(width: 19).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title().font(.system(size: 14, weight: .medium))
                Text(hint).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Keep setup guidance, running tasks and the post-task delay with the link
// that controls them. The timer switch never toggles detection.
private struct DetectionLink: View {
    let state: SettingsState
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 11) {
                SleepOptionLabel(symbol: SettingsPage.detection.symbol, hint: state.detectionHint) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { title; status }.fixedSize()
                        VStack(alignment: .leading, spacing: 2) { title; status }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold())
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .buttonStyle(StatusButton())
        .help(L("Open {0} settings", SettingsPage.detection.name))
        .accessibilityIdentifier("status-\(SettingsPage.detection.rawValue)")
    }

    private var title: some View {
        Text(SettingsPage.detection.name)
    }

    @ViewBuilder private var status: some View {
        if let badge = state.detectionBadge {
            Text(badge).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// The menu and the first settings tab share the same switch, presets and protection status.
private struct SleepControls: View {
    @ObservedObject var model: SettingsModel
    @Binding var showManual: Bool
    var open: ((SettingsPage) -> Void)?
    private var s: SettingsState { model.sleepState }

    var body: some View {
        VStack(spacing: 13) {
            if showsPowerStatus && !s.canStart && !(s.timerSet && s.header.style == .external) {
                if let open {
                    Button { open(s.header.page) } label: {
                        PowerSummary(header: s.header)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("Open {0} settings", s.header.page.name))
                    .accessibilityIdentifier("power-summary")
                } else {
                    HStack(spacing: 10) {
                        PowerSummary(header: s.header)
                        Spacer(minLength: 0)
                        if let button = s.powerButton, !s.offersRepair {
                            Button(button) { model.perform(.power) }
                        } else if s.busy || s.installing {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                if s.offersRepair, let button = s.powerButton {
                    Button(button) { model.retryKeepAwake() }
                        .disabled(!s.canRepair)
                        .accessibilityIdentifier("repair-keep-awake")
                }
            }
            if s.canStart || s.timerSet {
                KeepAwakeControls(timer: model.displayedTimer, switchOn: switchBinding,
                                  showManual: $showManual, choice: model.timerChoice,
                                  canExtend: s.allowsManual(.add60),
                                  warning: showsPowerStatus && (s.canStart || s.header.style == .external) ? s.header : nil,
                                  open: open, select: model.selectDuration,
                                  extend: { model.perform(.manual($0)) })
                    .disabled(s.timerSet ? !s.allowsManual(.stop) : !s.canStart)
            }
            if let open {
                if s.power.paused && s.canConfigure && s.power.serviceReady {
                    Button(L("Resume Keep Awake")) { model.perform(.power) }
                } else if !s.canStart && !s.timerSet && !s.busy && !s.installing && !s.offersRepair && s.header.style == .attention {
                    Button(L("Open {0} settings", SettingsPage.power.name)) { open(.power) }
                }
            }
        }
        .allowsHitTesting(!model.changingTimer)
    }

    private var switchBinding: Binding<Bool> {
        Binding(get: { model.switchOn }, set: { enabled in
            guard !model.changingTimer, enabled != s.timer.isOn else { return }
            showManual = false
            model.setTimer(enabled)
        })
    }

    private var showsPowerStatus: Bool {
        // Tool setup belongs in the detection row, even if a timer is running.
        guard s.header.page == .power else { return false }
        switch s.header.style {
        case .ready, .active, .grace, .timer: return false
        case .paused: return s.power.paused
        case .attention, .pending, .safety, .external: return true
        }
    }
}

struct KeepAwakeControls: View {
    let timer: SleepTimer
    @Binding var switchOn: Bool
    @Binding var showManual: Bool
    let choice: TimerChoice
    let canExtend: Bool
    let warning: PowerHeader?
    let open: ((SettingsPage) -> Void)?
    let select: (TimerChoice) -> Void
    let extend: (ManualMode) -> Void
    @State private var draft = "60"
    @FocusState private var editingMinutes: Bool
    private var invalid: Bool { showManual && ManualMode.duration(draft) == nil }

    var body: some View {
        VStack(spacing: 14) {
            timerSwitch
            if timer.isOn {
                if timer.seconds > 0 { runningControls }
            } else if showManual {
                durationEditor
                if invalid {
                    Text(L("Enter 1 to 1,440 minutes.")).font(.callout).foregroundStyle(.red)
                }
            } else {
                presets
            }
            if let warning {
                if warning.style == .external {
                    Label(timer.isOn ? L("Your Mac will stay awake even if you stop the timer.")
                                     : L("Another setting is keeping your Mac awake."),
                          systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if let open {
                    Button { open(warning.page) } label: { warningLabel(warning) }
                        .buttonStyle(.plain)
                        .help(L("Open {0} settings", warning.page.name))
                        .accessibilityIdentifier("power-summary")
                } else {
                    warningLabel(warning)
                }
            }
            if open == nil || timer.afterUnplug {
                VStack(alignment: .leading, spacing: 4) {
                    Text(timer.detail)
                    if open == nil { Text(SleepTimer.displayHint) }
                }
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func warningLabel(_ header: PowerHeader) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: header.style == .pending ? "clock" : "exclamationmark.triangle.fill")
                .foregroundStyle(header.style == .pending ? Color.blue : .orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(header.title).fontWeight(.semibold).foregroundStyle(.primary)
                Text(header.detail)
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timerSwitch: some View {
        HStack(spacing: 11) {
            Image(systemName: "laptopcomputer")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white).frame(width: 39, height: 39)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(timer.title).font(.system(size: 17.5, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(timer.isOn ? timer.subtitle : choice.subtitle)
                    .font(.callout).monospacedDigit()
                    .foregroundStyle(timer.isOn ? Color.accentColor : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 17, alignment: .leading)
                    .accessibilityIdentifier("timer-status")
            }
            Spacer(minLength: 0)
            Toggle(timer.title, isOn: $switchOn)
                .toggleStyle(.switch).labelsHidden().controlSize(.large)
                .disabled(showManual && !timer.isOn)
                .help(switchOn ? L("Stop timer") : L("Start timer"))
                .accessibilityLabel(timer.title)
                .accessibilityHint(Text(timer.isOn ? timer.subtitle : choice.subtitle))
                .accessibilityIdentifier("timer-switch")
        }
    }

    private var runningControls: some View {
        VStack(spacing: 0) {
            if let fraction = timer.fractionRemaining {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .controlSize(.small)
                    .frame(height: canExtend ? 33 : 8)
                    .accessibilityLabel(L("Keep Awake timer"))
                    .accessibilityValue(timer.subtitle)
                    .accessibilityIdentifier("timer-progress")
            }
            if canExtend {
                HStack(spacing: 7) {
                    if timer.seconds < 86400 - 1800 {
                        timerButton(L("Extend by {0}", PowerHeader.duration(30)), "manual-add-30", icon: "plus") {
                            extend(.add30)
                        }
                    }
                    let label = timer.seconds > 86400 - 3600 ? L("Extend to 24 hr") : L("Extend by {0}", PowerHeader.duration(60))
                    timerButton(label, "manual-add-60", icon: "plus") { extend(.add60) }
                }
                .padding(.top, timer.fractionRemaining == nil ? 0 : 8)
            }
        }
    }

    private var presets: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                ForEach(TimerChoice.presets, id: \.self) { minutes in
                    timerButton(PowerHeader.duration(minutes), "manual-\(minutes)",
                                selected: choice == .minutes(minutes)) {
                        select(.minutes(minutes))
                    }
                    .help(L("Select {0}", PowerHeader.duration(minutes)))
                }
            }
            HStack(spacing: 7) {
                timerButton(choice.custom == nil ? L("Custom…") : choice.label, "manual-open",
                            icon: "slider.horizontal.3", selected: choice.custom != nil) {
                    if case .minutes(let value) = choice { draft = String(value) } else { draft = "60" }
                    showManual = true
                }
                .help(L("Custom…"))
                timerButton(L("Unlimited"), "manual-unlimited", icon: "infinity", selected: choice == .unlimited) {
                    select(.unlimited)
                }
            }
        }
    }

    // Edit in the same two rows. The switch, guidance and navigation stay put.
    private var durationEditor: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                adjustButton("minus", L("Subtract 5 minutes"), by: -5)
                TextField(L("min"), text: $draft)
                    .font(.system(size: 18, weight: .semibold)).monospacedDigit()
                    .multilineTextAlignment(.center).frame(width: 74)
                    .focused($editingMinutes)
                    .onAppear { editingMinutes = true }
                    .accessibilityLabel(L("Duration in minutes"))
                    .accessibilityIdentifier("manual-minutes")
                Text(L("min")).font(.system(size: 13, weight: .medium))
                adjustButton("plus", L("Add 5 minutes"), by: 5)
            }
            .frame(height: 33)
            HStack(spacing: 7) {
                timerButton(L("Cancel"), "manual-cancel") { showManual = false }
                    .keyboardShortcut(.cancelAction)
                timerButton(L("Select"), "manual-select", tint: .accentColor) {
                    guard case .timed(let minutes) = ManualMode.duration(draft) else { return }
                    select(.minutes(minutes))
                    showManual = false
                }
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                .keyboardShortcut(.defaultAction)
                .disabled(invalid)
            }
        }
    }

    private func adjustButton(_ icon: String, _ title: String, by step: Int) -> some View {
        Button {
            let value = min(1440, max(1, Int(draft) ?? 60))
            draft = String(min(1440, max(1, value + step)))
        } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 33, height: 33).background(Color.primary.opacity(0.065), in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
    }

    private func timerButton(_ title: String, _ id: String, icon: String? = nil, selected: Bool = false,
                             tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if selected {
                    Image(systemName: "checkmark").fontWeight(.bold).accessibilityHidden(true)
                } else if let icon {
                    Image(systemName: icon).accessibilityHidden(true)
                }
                Text(title).lineLimit(1).minimumScaleFactor(0.85)
            }
            .font(.system(size: 13, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.white : tint)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, minHeight: 33)
            .background(selected ? Color.accentColor : Color.primary.opacity(0.065),
                        in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(StatusButton())
        .accessibilityAddTraits(selected ? .isSelected : [])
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
        case .ready, .external: return ("laptopcomputer", .blue)
        case .active: return ("bolt.fill", .green)
        case .grace: return ("clock", .orange)
        case .timer: return ("timer", .purple)
        case .paused: return ("pause.fill", .gray)
        case .pending: return ("clock", .blue)
        case .attention: return ("exclamationmark.triangle", .orange)
        case .safety: return ("exclamationmark.triangle", .orange)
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

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private(set) var window: NSWindow?
    private var timer: Timer?
    private var showingFirstRun = false
    static let defaultSize = NSSize(width: 520, height: 564)

    init(_ model: SettingsModel) {
        self.model = model
        super.init()
    }

    func show(_ page: SettingsPage?) {
        model.refresh()
        if let page { model.select(page) }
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
            panel.setContentSize(Self.defaultSize)
            panel.center()
            panel.delegate = self
            window = panel
        }
        if timer == nil {
            let t = Timer(timeInterval: 1, target: self, selector: #selector(refresh), userInfo: nil, repeats: true)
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
        if model.state.editingPhone && !model.state.savingPhone { model.perform(.editPhone(false)) }
    }
}

struct SettingsContent: View {
    @ObservedObject var model: SettingsModel
    @State private var showsPhoneSetup = false
    @State private var showManual = false
    @State private var advanced = false
    private var s: SettingsState { model.state }
    @Environment(\.colorScheme) private var scheme
    private var surface: Color { Color.primary.opacity(scheme == .dark ? 0.065 : 0.035) }
    private var outline: Color { Color.primary.opacity(scheme == .dark ? 0.09 : 0.08) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                ForEach(SettingsPage.allCases) { page in
                    let selected = page == model.page
                    Button { model.select(page) } label: {
                        VStack(spacing: 5) {
                            Image(systemName: page.symbol)
                                .font(.system(size: 18, weight: .medium))
                                .frame(height: 22).accessibilityHidden(true)
                            ViewThatFits(in: .horizontal) {
                                Text(page.name).fixedSize()
                                Text(page == .hotspot ? L("iPhone\nhotspot") : page.name)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 4).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .background(Color.accentColor.opacity(selected ? 0.13 : 0),
                                    in: RoundedRectangle(cornerRadius: 11))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(page.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("tab-\(page.rawValue)")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 18).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.page {
                    case .power: power
                    case .detection: detection
                    case .hotspot: hotspot
                    case .remote: remote
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.vertical, 16)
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
                        if let reason = s.updateDelay { Text(reason) }
                    }
                    if s.serviceUpdate || s.power.service == "missing" {
                        Button(L("Install or Update Power Service…")) { model.perform(.updateService) }
                    }
                    Button(L("Remove Integrations and Service…")) { model.perform(.remove) }
                } label: {
                    Text(L("Version ") + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.6"))
                }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(L("Manage app and service"))
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .padding(.horizontal, 24).frame(minHeight: 47)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: model.page, initial: true) { _, page in
            if page != .power { showManual = false }
            if page == .hotspot && s.hotspot == nil && !s.editingPhone && s.allowed {
                model.perform(.editPhone(true))
            }
        }
        .onChange(of: s.canChooseDuration) { _, available in
            if !available { showManual = false }
        }
        .sheet(isPresented: $model.showWelcome) {
            WelcomeView(model: model, selected: model.initialTools).interactiveDismissDisabled()
        }
        .sheet(isPresented: $showsPhoneSetup) { PhoneSetupView() }
    }

    @ViewBuilder private var power: some View {
        SleepControls(model: model, showManual: $showManual)
        if let message = s.message {
            Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        card {
            DetectionLink(state: model.sleepState) { model.select(.detection) }
                .padding(.vertical, 5)
            Divider().padding(.leading, 42)
            unplugOptions
        }
        protectionOptions
    }

    private var unplugOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { s.power.unplugEnabled },
                                 set: { model.perform(.unplugEnabled($0)) })) {
                SleepOptionLabel(symbol: "powerplug", hint: s.unplugHint) {
                    Text(L("Stay awake after unplugging"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .accessibilityLabel(Text(L("Stay awake after unplugging")))
            .accessibilityHint(Text(s.unplugHint))
            .accessibilityIdentifier("unplug-enabled")
            HStack {
                Text(L("Duration")).foregroundStyle(s.power.unplugEnabled ? .primary : .secondary)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                Picker(L("Time after unplugging"), selection: Binding(
                    get: { s.power.unplugMinutes },
                    set: { model.perform(.unplugMinutes($0)) })) {
                    ForEach(UnplugTimer.presets, id: \.self) { minutes in
                        Text(PowerHeader.duration(minutes)).tag(minutes)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityIdentifier("unplug-minutes")
            }
            .padding(.leading, 30)
            .disabled(!s.power.unplugEnabled)
        }
        .padding(12)
        .disabled(!s.canConfigure)
    }

    private var protectionOptions: some View {
        HStack(alignment: .top) {
            Text(L("Protection stops if the Mac overheats or the battery drops below 20%."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if s.power.hook == .integrated && !s.power.paused && s.power.service != "missing" {
                Menu {
                    Button(L("Pause all protection…")) { model.perform(.power) }
                        .disabled(s.offersRepair)
                    if s.canFinish {
                        Button(L("Mark tasks as finished…")) { model.perform(.finish) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 16))
                }
                .disabled(!model.sleepState.canConfigure)
                .allowsHitTesting(!model.changingTimer)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel(L("More options"))
                .help(L("Pause protection or mark tasks as finished"))
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var detection: some View {
        summary(SettingsPage.detection.name, detail: s.power.active > 0 ? s.detectionDetail :
                    L("Choose which coding agents can keep your Mac awake while they work."),
                icon: SettingsPage.detection.symbol, color: .blue) { EmptyView() }
        if let message = s.message {
            Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !s.power.serviceReady || s.power.paused {
            Button { model.select(.power) } label: {
                PowerSummary(header: s.header)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help(L("Open {0} settings", SettingsPage.power.name))
        }
        card {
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
            Divider().padding(.leading, 14)
            GracePicker(minutes: s.power.graceMinutes) { model.perform(.grace($0)) }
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
        }
        if s.canFinish {
            Button(L("Mark tasks as finished…")) { model.perform(.finish) }
        }
    }

    private func registrationStep<Content: View>(_ number: Int, _ title: String, complete: Bool = false,
                                                  @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: complete ? "checkmark.circle.fill" : "\(number).circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(complete ? .green : (number == 1 || s.allowed ? Color.accentColor : .secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
    }

    @ViewBuilder private var registration: some View {
        summary(SettingsPage.hotspot.name, detail: L("Register the iPhone your Mac should use on the go."),
                icon: SettingsPage.hotspot.symbol, color: .blue) {
            if s.editingPhone && s.hotspot != nil {
                Button(L("Cancel")) { model.perform(.editPhone(false)) }.disabled(s.savingPhone)
            }
        }
        card {
            registrationStep(1, s.allowed ? L("Location access allowed") : L("Check the Wi-Fi name"), complete: s.allowed) {
                if !s.allowed {
                    Text(L("Allow location access to read your current Wi-Fi name."))
                        .font(.callout).foregroundStyle(.secondary)
                    Button(L("Allow location access…")) {
                        model.perform(s.editingPhone ? .location : .editPhone(true))
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("allow-location")
                }
            }
            Divider().padding(.leading, 46)
            registrationStep(2, L("Remember my hotspot")) {
                Text(L("Join your iPhone from the Mac Wi-Fi menu, then confirm its name."))
                    .font(.callout).foregroundStyle(.secondary)
                if s.allowed && !s.editingPhone {
                    Button(L("Check current Wi-Fi")) { model.perform(.editPhone(true)) }
                } else if s.allowed {
                    HStack {
                        Text(s.registrationNetwork).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                        Spacer(minLength: 4)
                        let candidate = s.candidate
                        Button(L("Use this hotspot")) {
                            if let candidate { model.perform(.remember(candidate)) }
                        }
                        .buttonStyle(.borderedProminent).disabled(candidate == nil || s.savingPhone)
                        .accessibilityIdentifier("remember-hotspot")
                    }.padding(.top, 2)
                    if let error = s.phoneError {
                        Text(error).font(.callout).foregroundStyle(.orange)
                    } else if s.candidate != nil {
                        Text(L("Auto-join uses cellular data.")).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private var hotspot: some View {
        if s.hotspot == nil || s.editingPhone {
            registration
        } else {
            summary(s.networkTitle, detail: s.networkDetail, icon: SettingsPage.hotspot.symbol, color: .blue) {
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
                setting(L("Auto-join when Wi-Fi disconnects"), on: s.automatic, action: SettingsAction.automatic)
                if s.automatic {
                    Divider().padding(.leading, 14)
                    Text(s.hotspotHint).foregroundStyle(.secondary).font(.callout)
                        .fixedSize(horizontal: false, vertical: true).padding(14)
                }
            }
            DisclosureGroup(L("Advanced"), isExpanded: $advanced) {
                setting(L("Only during tasks or timers"),
                        hint: L("Only detected tasks and manual timers count. Staying awake after unplugging doesn’t trigger a connection."),
                        on: s.workOnly, action: SettingsAction.workOnly)
                setting(L("Use the Mac Wi-Fi menu"),
                        hint: s.wifiMenu && !s.accessibility ? L("Requires Accessibility access.") : nil,
                        on: s.wifiMenu && s.accessibility, action: SettingsAction.wifiMenu)
            }
        }
        Button { showsPhoneSetup = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "qrcode.viewfinder").font(.system(size: 21)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Set up iPhone automation")).font(.headline)
                    Text(PhoneShortcut.automation.guide.summary).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .padding(.vertical, 12).padding(.horizontal, 14)
            .background(surface, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(StatusButton()).accessibilityIdentifier("iphone-automation")
    }

    @ViewBuilder private var remote: some View {
        summary(s.remoteTitle, detail: s.remoteDetail, icon: SettingsPage.remote.symbol,
                color: s.remoteEnabled ? .indigo : .secondary) { EmptyView() }
        group(L("Virtual display")) {
            setting(L("Keep a virtual display awake with the lid closed"),
                    hint: L("Keep the display on for remote access while Keep Awake is active."),
                    on: s.remoteEnabled, action: SettingsAction.remote)
                .accessibilityIdentifier("remote-display-enabled")
            Divider().padding(.leading, 14)
            detail("display", s.resolution == nil ? L("Default resolution") : L("Resolution"), s.resolution ?? "1600 × 1000")
        }
        Text(L("An external monitor or another app’s virtual display takes priority."))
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
            card(rows)
        }
    }
    private func card<Content: View>(@ViewBuilder _ rows: () -> Content) -> some View {
        VStack(spacing: 0, content: rows)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(outline, lineWidth: 1))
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
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Keep awake after tasks"))
                Text(L("Applies after the last task ends with the lid closed."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 10)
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
