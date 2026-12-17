import AppKit
import Combine
import SwiftUI

@MainActor
final class SettingsModel: ObservableObject {
    @Published var showWelcome = false
    @Published var upgrading = false
    @Published var page: SettingsPage = .power
    @Published private(set) var state: SettingsState
    private let read: () -> SettingsState
    private let handle: (SettingsAction) -> Void

    init(read: @escaping () -> SettingsState, handle: @escaping (SettingsAction) -> Void) {
        self.read = read
        self.handle = handle
        self.state = read()
    }
    func refresh() {
        let next = read()
        if state != next { state = next }
    }
    func perform(_ action: SettingsAction) {
        handle(action)
        // A permission prompt or confirmation may have been cancelled.
        state = read()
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
        Button { select(.power) } label: {
            PowerSummary(header: s.header)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("작업 유지 설정 열기", "Open Keep Awake settings"))
        .accessibilityIdentifier("power-summary")
        separator
        VStack(spacing: 0) {
            if let tools = s.toolNames {
                row(.power, "chevron.left.forwardslash.chevron.right", L("작업 도구", "Tools"), tools)
            }
            row(.hotspot, s.connectedToPhone || [.switching, .retrying].contains(s.note) ? "personalhotspot" : "wifi",
                L("네트워크", "Network"), s.menuNetwork)
            if let screen = s.menuRemote { row(.remote, "display", L("원격 화면", "Remote display"), screen) }
        }
        .padding(.horizontal, 7).padding(.vertical, 6)
        if let minutes = s.power.expiring(at: Date().timeIntervalSince1970) {
            separator
            VStack(alignment: .leading, spacing: 7) {
                Text(L("활동 신호가 없으면 \(minutes)분 후 작업 감지가 끝납니다.", "Without activity, task detection ends in \(minutes) min."))
                    .fixedSize(horizontal: false, vertical: true)
                Button(L("지금부터 1시간 깨어 있기", "Stay awake for one hour")) { model.perform(.manual(.extend)) }
                    .disabled(!s.canConfigure || !s.power.serviceReady)
                    .accessibilityIdentifier("extend-work")
            }.padding(12)
        }
        if s.canStart || s.power.manualSeconds != 0 {
            separator
            let stopping = s.power.manualSeconds != 0
            Button {
                if !stopping { showManual = true }
                else { model.perform(.manual(.stop)) }
            } label: {
                HStack(spacing: 11) {
                    symbol(stopping ? "stop.circle" : "timer")
                    Text(stopping ? L("수동 잠자기 방지 종료", "Stop timer") : L("잠자기 방지 설정", "Set a timer"))
                        .font(.system(size: 14.5, weight: .medium))
                    Spacer()
                    if !stopping {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12).frame(minHeight: 37)
            }
            .buttonStyle(StatusButton())
            .disabled(stopping && !s.canConfigure)
            .accessibilityIdentifier(stopping ? "manual-stop" : "manual-open")
            .padding(.horizontal, 7).padding(.vertical, 5)
        }
        separator
        HStack(spacing: 5) {
            Button { select(nil) } label: { command("gearshape", L("설정…", "Settings…"), "⌘,") }
                .keyboardShortcut(",", modifiers: .command)
                .accessibilityIdentifier("open-settings")
            Spacer(minLength: 0)
            Button(action: quit) { command("power", L("종료", "Quit"), "⌘Q") }
                .keyboardShortcut("q", modifiers: .command)
                .disabled(s.busy)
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

    private func row(_ page: SettingsPage, _ icon: String, _ title: String, _ value: String) -> some View {
        Button { select(page) } label: {
            HStack(spacing: 11) {
                symbol(icon)
                Text(title).font(.system(size: 14.5)).fixedSize()
                Spacer(minLength: 0)
                Text(value).font(.system(size: 14)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 6).frame(minHeight: 36)
        }
        .buttonStyle(StatusButton())
        .help(L("\(page.name) 설정 열기", "Open \(page.name) settings"))
        .accessibilityIdentifier("status-\(page.rawValue)")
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
            Text(L("잠자기 방지 설정", "Set a timer")).font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .overlay(alignment: .leading) {
                    circleButton("chevron.left", title: L("뒤로", "Back"), action: back)
                }
            Picker(L("유지 시간", "Duration"), selection: $unlimited) {
                Text(L("시간 지정", "Set duration")).tag(false)
                Text(L("제한 없음", "No limit")).tag(true)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
            Group {
                if unlimited {
                    VStack(spacing: 7) {
                        Image(systemName: "infinity").font(.system(size: 42)).foregroundStyle(Color.accentColor)
                        Text(L("직접 끌 때까지 유지합니다.", "Stay awake until you stop the timer.")).foregroundStyle(.secondary)
                    }
                } else {
                    durationPicker
                }
            }
            .frame(height: 141)
            Text(mode == nil ? L("1분부터 1,440분까지 입력하세요.", "Enter 1 to 1,440 minutes.") : L("덮개가 열려 있어도 잠자기를 막습니다.", "Also stays awake with the lid open."))
                .font(.system(size: 13)).foregroundStyle(mode == nil ? Color.red : Color.secondary)
                .padding(.bottom, 13)
            Button {
                if let mode { start(mode) }
            } label: {
                Text(L("잠자기 방지 시작", "Start")).font(.system(size: 14, weight: .semibold))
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
                circleButton("minus", title: L("5분 줄이기", "Subtract 5 minutes")) { adjust(-5) }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    TextField(L("분", "min"), text: $minutes)
                        .textFieldStyle(.plain).multilineTextAlignment(.center)
                        .font(.system(size: 38, weight: .semibold)).monospacedDigit()
                        .frame(width: CGFloat(max(2, min(4, minutes.count))) * 25)
                        .accessibilityLabel(L("유지 시간(분)", "Duration in minutes"))
                    Text(L("분", "min")).font(.system(size: 16, weight: .medium))
                }
                circleButton("plus", title: L("5분 늘리기", "Add 5 minutes")) { adjust(5) }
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
        guard let panel = window, !userResized, !panel.inLiveResize else { return }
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
        if window == nil {
            let content = NSHostingController(rootView: SettingsContent(model: model))
            content.sizingOptions = []
            let panel = NSWindow(contentViewController: content)
            panel.title = L("KEEP MOVING AND CODE ON 설정", "KEEP MOVING AND CODE ON Settings")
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
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }
    @objc private func refresh() {
        if window?.isVisible == true && window?.isMiniaturized == false { model.refresh() }
    }
    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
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
                    Toggle(L("로그인 시 자동 실행", "Start at login"), isOn: Binding(
                        get: { s.loginItem == .enabled },
                        set: { model.perform(.launchAtLogin($0)) }))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(s.loginItem == .unavailable)
                        .help(L("Mac에 로그인하면 메뉴 막대에서 앱을 시작합니다.", "Launch the menu bar app at login."))
                        .accessibilityIdentifier("launch-at-login")
                    Button { model.perform(.login) } label: {
                        if s.loginItem == .needsApproval || s.loginItem == .unavailable {
                            Text(s.loginItem == .needsApproval ? L("승인 필요", "Approve") : L("확인 필요", "Review"))
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel(L("로그인 항목 열기", "Open Login Items"))
                    .help(L("시스템 설정에서 로그인 항목 열기", "Open Login Items in System Settings"))
                }
                Divider().frame(height: 14)
                Button { model.perform(.log) } label: {
                    Label(L("최근 기록", "Recent activity"), systemImage: "clock.arrow.circlepath")
                }
                .help(L("최근 동작 기록 열기", "Open the activity log"))
                Spacer()
                Menu {
                    if s.updateAvailable {
                        Button(L("업데이트 확인…", "Check for Updates…")) { model.perform(.updateApp) }
                            .disabled(!s.power.canMaintain)
                    }
                    if s.serviceUpdate || s.power.service == "missing" {
                        Button(L("전원 서비스 설치 또는 업데이트…", "Install or Update Power Service…")) { model.perform(.updateService) }
                    }
                    Button(L("연동 및 전원 서비스 제거…", "Remove Integrations and Service…")) { model.perform(.remove) }
                } label: {
                    Text(L("버전 ", "Version ") + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "3.0.1"))
                }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(L("앱 및 서비스 관리", "Manage app and service"))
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
            WelcomeView(model: model, selected: model.upgrading ? s.upgrades : AppPreferences.detected()).interactiveDismissDisabled()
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
        group(L("작업 자동 감지", "Automatic task detection")) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                ForEach(WorkProvider.allCases, id: \.self) { tool in
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(tool.name, isOn: Binding(
                            get: { s.detects(tool) },
                            set: { model.perform(.provider(tool, $0)) }))
                            .toggleStyle(.checkbox)
                            .help(s.missingProviders.contains(tool) ? L("선택하면 작업 감지 설정을 추가합니다.", "Select to add task hooks.") : tool.name)
                            .accessibilityIdentifier("detect-" + tool.rawValue)
                        Text(s.detectionStatus(tool)).font(.caption).foregroundStyle(.secondary)
                            .padding(.leading, 20)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .disabled(!s.canConfigure)
            if WorkProvider.allCases.contains(where: { s.detects($0) && s.power.checks[$0.rawValue] != "verified" }) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L("도구를 다시 열고 짧은 작업을 끝내세요. 신호가 없으면 도구 설정을 확인하고 다시 연결하세요.", "Restart the tool and complete a short task. If no signal arrives, check its settings and reconnect."))
                    if s.detects(.codex) && s.power.checks["codex"] != "verified" {
                        Text(L("Codex 설정의 Hooks에서 변경된 명령을 승인하세요.", "Approve changed commands in Codex Settings → Hooks."))
                    }
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 10)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().padding(.leading, 14)
            GracePicker(minutes: s.power.graceMinutes) { model.perform(.grace($0)) }
                .disabled(!s.canConfigure)
            Divider().padding(.leading, 14)
            setting(L("전원 연결 시 작업이 없어도 유지", "Stay awake on power without a task"),
                on: s.keepOnAC, action: SettingsAction.keepOnAC)
                .disabled(s.power.lidClosed != false || !s.canConfigure)
                .help(L("덮개를 닫은 동안에만 적용됩니다.", "Only applies while the lid is closed."))
        }
        HStack(alignment: .top) {
            Text(L("과열되거나 배터리가 20% 미만이면 잠자기 방지를 중지합니다.", "Protection stops if the Mac overheats or the battery drops below 20%."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if s.power.hook == .integrated && !s.power.paused && s.power.service != "missing" {
                Menu {
                    Button(L("잠자기 방지 일시 정지…", "Pause protection…")) { model.perform(.power) }
                    if s.canFinish {
                        Button(L("작업 종료 처리…", "Mark tasks as finished…")) { model.perform(.finish) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 16))
                }
                .disabled(!s.canConfigure)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel(L("작업 유지 추가 옵션", "More options"))
                .help(L("잠자기 방지 일시 정지 및 작업 종료 처리", "Pause protection or mark tasks as finished"))
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var hotspot: some View {
        if s.hotspot == nil || s.editingPhone {
            summary(L("내 핫스팟 등록", "Remember my hotspot"),
                    detail: L("Mac의 Wi-Fi 메뉴에서 iPhone에 한 번 연결하세요.", "Connect to your iPhone once in the Mac Wi-Fi menu."),
                    icon: "personalhotspot", color: .blue) {
                if s.editingPhone && s.hotspot != nil {
                    Button(L("취소", "Cancel")) { model.perform(.editPhone(false)) }.disabled(s.savingPhone)
                }
            }
            group(L("개인용 핫스팟", "Personal Hotspot")) {
                VStack(alignment: .leading, spacing: 10) {
                    if !s.editingPhone || !s.allowed {
                        Text(s.allowed ? L("연결된 iPhone 이름을 확인한 뒤 등록하세요.", "Confirm the connected iPhone name before saving.") : L("현재 Wi-Fi 이름을 확인하려면 위치 접근이 필요합니다.", "Allow location access to read your current Wi-Fi name."))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button(s.allowed ? L("현재 Wi-Fi 확인", "Check current Wi-Fi") : L("위치 접근 허용…", "Allow location access…")) {
                            model.perform(s.editingPhone ? .location : .editPhone(true))
                        }.buttonStyle(.borderedProminent)
                    } else {
                        HStack {
                            Text(L("현재 Wi-Fi", "Current Wi-Fi")).foregroundStyle(.secondary)
                            Spacer()
                            Text(s.currentLink.network?.name ?? L("연결 확인 중", "Checking…"))
                                .lineLimit(1).truncationMode(.middle).fontWeight(.semibold)
                        }
                        if let error = s.phoneError {
                            Text(error).foregroundStyle(.orange)
                        } else {
                            Text(L("iPhone 이름을 확인하고 등록하세요. 자동 연결 시 셀룰러 데이터를 사용합니다.",
                                   "Check your iPhone’s name before saving. Auto-join uses cellular data."))
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        let candidate = s.candidate
                        Button(L("이 핫스팟 사용", "Use this hotspot")) {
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
                    Button(L("위치 권한 설정…", "Location access…")) { model.perform(.location) }
                } else if s.automatic {
                    Button(L("연결 확인", "Check connection")) { model.perform(.check) }.disabled(s.note == .testing)
                }
            }
            group(L("개인용 핫스팟", "Personal Hotspot")) {
                HStack(spacing: 10) {
                    symbol("iphone")
                    Text(s.hotspot?.name ?? "").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("변경", "Change")) { model.perform(.editPhone(true)) }
                    Menu {
                        Button(L("등록 해제…", "Forget hotspot…")) { model.perform(.forget) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }.padding(.horizontal, 14).frame(minHeight: 44)
                Divider().padding(.leading, 14)
                setting(L("이동 시 자동 연결", "Auto-join on the move"), on: s.automatic, action: SettingsAction.automatic)
                if s.automatic {
                    Divider().padding(.leading, 14)
                    Text(s.returnHint).foregroundStyle(.secondary).font(.callout)
                        .fixedSize(horizontal: false, vertical: true).padding(14)
                }
            }
            DisclosureGroup(L("고급 설정", "Advanced"), isExpanded: $advanced) {
                setting(L("작업 중에만 자동 연결", "Only during tasks or timers"), on: s.workOnly, action: SettingsAction.workOnly)
                setting(L("Mac의 Wi-Fi 메뉴로 연결", "Use the Mac Wi-Fi menu"),
                        hint: s.wifiMenu && !s.accessibility ? L("손쉬운 사용 권한이 필요합니다.", "Requires Accessibility access.") : nil,
                        on: s.wifiMenu && s.accessibility, action: SettingsAction.wifiMenu)
            }
        }
        Button { showsPhoneSetup = true } label: {
            Label(L("iPhone 자동화 설정", "Set up iPhone automation"), systemImage: "qrcode.viewfinder")
        }.buttonStyle(.link).help(PhoneShortcut.summary).accessibilityIdentifier("iphone-automation")
    }

    @ViewBuilder private var remote: some View {
        if s.power.lidClosed == true || !s.remoteEnabled {
            summary(s.remoteTitle, detail: s.remoteStatus, icon: "display",
                    color: s.remoteEnabled ? .indigo : .secondary) { EmptyView() }
        }
        group(L("가상 화면", "Virtual display")) {
            setting(L("덮개를 닫으면 가상 화면 준비", "Prepare a display when the lid closes"), on: s.remoteEnabled, action: SettingsAction.remote)
            Divider().padding(.leading, 14)
            detail("display", s.resolution == nil ? L("기본 해상도", "Default resolution") : L("해상도", "Resolution"), s.resolution ?? "1600 × 1000")
        }
        Text(L("다른 앱이 만든 가상 화면이 있으면 그 화면을 사용합니다.", "An existing virtual display takes priority."))
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        group(L("화면 잠금", "Screen lock")) {
            detail("lock", L("잠금 시간과 암호", "Lock delay and password"), L("macOS 설정 따름", "Use macOS settings"))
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
            Text(L("작업 종료 후 유지", "Keep awake after tasks"))
            Spacer(minLength: 4)
            Picker(L("작업 종료 후 유지", "Keep awake after tasks"), selection: selection) {
                ForEach(choices, id: \.self) { value in
                    Text(GracePeriod.title(value)).tag(value)
                }
                Divider()
                Text(L("직접 입력…", "Custom…")).tag(-1)
            }
            .pickerStyle(.menu).labelsHidden().frame(width: 124)
            .accessibilityIdentifier("grace-minutes")
            .help(L("마지막 작업이 끝난 시각부터 계산합니다.", "Starts when the last task ends."))
        }
        .padding(.horizontal, 14).frame(minHeight: 43)
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("작업 종료 후 유지", "Keep awake after tasks")).font(.headline)
                HStack {
                    TextField("0~1440", text: $draft)
                        .accessibilityLabel(L("작업 종료 후 유지 시간(분)", "Additional minutes"))
                        .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 78)
                    Text(L("분", "min"))
                }
                Text(L("최대 1,440분 · 0분은 대기 없음", "Up to 1,440 min · 0 ends protection immediately"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(L("취소", "Cancel")) { editing = false }.keyboardShortcut(.cancelAction)
                    Button(L("적용", "Apply")) {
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
