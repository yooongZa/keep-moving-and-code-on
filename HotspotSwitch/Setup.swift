import SwiftUI
import CryptoKit

enum AppPreferences {
    static let ac = "KeepOnAC"
    static let complete = "WelcomeComplete"
    static var keepOnAC: Bool { UserDefaults.standard.bool(forKey: ac) }

    // Only migrate the previous app's own integration. A Codex installation
    // alone should never enable always-on power or a virtual screen.
    static func prepare(_ settings: UserDefaults, previous: Bool) {
        guard settings.object(forKey: complete) == nil else { return }
        if settings.object(forKey: ac) == nil { settings.set(previous, forKey: ac) }
        if settings.object(forKey: "RemoteScreenDisabled") == nil {
            settings.set(!previous, forKey: "RemoteScreenDisabled")
        }
        settings.set(previous, forKey: complete)
    }
    static var previous: Bool {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/hooks/codex_awake.py")
        guard let data = try? Data(contentsOf: path) else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() ==
            "b3c7f47d9b86e96a049de17522b7df3ec4f9f77048ac5312f0f9996420011614"
    }
}

extension WorkProvider {
    var command: String {
        // Match provider_config.hook_group: Process standardizes the executable,
        // Python resolves the script and shlex only quotes unsafe paths.
        func shell(_ path: String) -> String {
            if path.range(of: "[^A-Za-z0-9_@%+=:,./-]", options: .regularExpression) == nil { return path }
            return "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        }
        func resolved(_ path: String) -> String {
            guard let value = realpath(path, nil) else { return path }
            defer { free(value) }
            return String(cString: value)
        }
        let base = shell(PowerResources.interpreter.standardizedFileURL.path) + " -IB " +
            shell(resolved(PowerResources.file("codex_awake.py").path))
        return self == .codex ? "exec " + base : base + " provider-" + rawValue
    }

    var events: String {
        switch self {
        case .codex: return "UserPromptSubmit · PreToolUse · PostToolUse · Stop · Interrupt · SessionEnd"
        case .claude: return "UserPromptSubmit · PreToolUse · PostToolUse · Stop · StopFailure · SessionEnd"
        case .antigravity: return "PreInvocation · Stop"
        case .gemini: return "BeforeAgent · AfterAgent · SessionEnd"
        }
    }
}

struct HookGuideSelection {
    private(set) var expanded: WorkProvider?
    private var reported: TaskTrial?

    mutating func toggle(_ tool: WorkProvider) {
        guard !SettingsState.hookSteps(tool).isEmpty else { return }
        expanded = expanded == tool ? nil : tool
        reported = nil
    }

    // No signal can also mean the user hasn't tried the tool yet.
    mutating func reportMiss(_ tool: WorkProvider, state: SettingsState) {
        guard expanded == tool, let trial = state.taskTrial(tool),
              trial != .verified && trial != .unavailable else { return }
        reported = trial
    }

    func showsTroubleshooting(_ tool: WorkProvider, state: SettingsState) -> Bool {
        guard expanded == tool, let trial = state.taskTrial(tool) else { return false }
        return trial == reported
    }

    mutating func trialChanged(_ trial: TaskTrial?) {
        reported = nil
        if trial == .verified { expanded = nil }
    }
}

struct HookPicture: Identifiable {
    let id: String
    let label: String
    let image: NSImage
    let isExample: Bool
    let trustAll: Bool

    private static let folder: URL? = {
        let root = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.resourceURL : URL(fileURLWithPath: ".", isDirectory: true)
        return root?.appendingPathComponent("HookGuide", isDirectory: true)
    }()

    // The desktop app captures are shared. The check result is from
    // this app's settings view and is captured separately in each language.
    private static func read(_ path: String) -> NSImage? {
        guard let url = folder?.appendingPathComponent(path + ".png"),
              let image = NSImage(contentsOf: url), image.isValid,
              image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    static func verifyResources() -> Bool {
        WorkProvider.allCases.allSatisfy { tool in
            let steps = SettingsState.hookSteps(tool)
            return steps.indices.allSatisfy { index in
                let name = "\(tool.rawValue)-\(index + 1)"
                if index + 1 < steps.count { return read(name) != nil }
                return AppLanguage.allCases.allSatisfy { read($0.rawValue + "/" + name) != nil }
            }
        }
    }

    private static let pictures: [String: NSImage] = {
        var result: [String: NSImage] = [:]
        for tool in WorkProvider.allCases {
            for index in SettingsState.hookSteps(tool).indices {
                let name = "\(tool.rawValue)-\(index + 1)"
                result[name] = read(AppLanguage.current.rawValue + "/" + name) ?? read(name)
            }
        }
        return result
    }()

    static func load(_ tool: WorkProvider, at index: Int, trustAll: Bool = false) -> Self? {
        let name = "\(tool.rawValue)-\(index + 1)"
        guard let image = pictures[name] else { return nil }
        let example = index + 1 == SettingsState.hookSteps(tool).count
        let label = example ? L("{0} · Example of successful detection", tool.name)
                            : L("{0} settings · Step {1}", tool.name, String(index + 1))
        return Self(id: name, label: label, image: image, isExample: example,
                    trustAll: name == "codex-2" && trustAll)
    }

    // Coordinates are relative to the full screenshots, including in the zoom view.
    var target: CGRect? {
        switch id {
        case "codex-1": return CGRect(x: 0.021, y: 0.66, width: 0.948, height: 0.27)
        case "codex-2":
            return trustAll ? CGRect(x: 0.848, y: 0.133, width: 0.114, height: 0.052)
                            : CGRect(x: 0.743, y: 0.313, width: 0.138, height: 0.051)
        case "claude-1": return CGRect(x: 410.0 / 3456, y: 6.0 / 2168, width: 92.0 / 3456, height: 76.0 / 2168)
        case "antigravity-1": return CGRect(x: 2325.0 / 2400, y: 79.0 / 1600, width: 62.0 / 2400, height: 62.0 / 1600)
        default: return nil
        }
    }

    // Preserve the whole window for orientation. On small previews, repeat the
    // real button in a callout so that its icon is still recognizable.
    private func buttonDetail(_ target: CGRect, size: CGSize) -> some View {
        let blue = Color(red: 0.28, green: 0.72, blue: 1)
        let center = CGPoint(x: target.midX * size.width, y: target.midY * size.height)
        let detail = CGPoint(x: size.width * (id == "claude-1" ? 0.35 : 0.85), y: size.height * 0.27)
        let width = min(66, size.width * 0.14)
        let scale = width / (target.width * image.size.width)
        let height = target.height * image.size.height * scale
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: center.x, y: target.maxY * size.height))
                path.addLine(to: detail)
            }.stroke(blue, lineWidth: 1.5)
            RoundedRectangle(cornerRadius: 2).stroke(blue, lineWidth: 1.5)
                .frame(width: target.width * size.width, height: target.height * size.height).position(center)
            Image(nsImage: image).resizable()
                .frame(width: image.size.width * scale, height: image.size.height * scale)
                .offset(x: -target.minX * image.size.width * scale, y: -target.minY * image.size.height * scale)
                .frame(width: width, height: height, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(blue, lineWidth: 2))
                .shadow(color: .black.opacity(0.3), radius: 3)
                .position(detail)
        }
    }

    var preview: some View {
        Image(nsImage: image).resizable().scaledToFit()
            .overlay {
                if let target {
                    GeometryReader { proxy in
                        let size = proxy.size
                        if !id.hasPrefix("codex-") && size.width < 700 {
                            buttonDetail(target, size: size)
                        } else {
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(id.hasPrefix("codex-") ? Color(red: 0.05, green: 0.35, blue: 0.84)
                                        : Color(red: 0.28, green: 0.72, blue: 1), lineWidth: 2)
                                .frame(width: target.width * size.width, height: target.height * size.height)
                                .position(x: target.midX * size.width, y: target.midY * size.height)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(label)
    }
}

struct HookPictureViewer: View {
    let picture: HookPicture
    @Environment(\.dismiss) private var dismiss
    @State var actualSize = false

    var body: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1000, height: 760)
        let size = picture.image.size
        let width = min(900, screen.width * 0.82)
        let height = min(650, screen.height * 0.72)
        let scale = actualSize ? 1 : min(1, (width - 20) / size.width, (height - 20) / size.height)
        VStack(spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                picture.preview
                    .frame(width: size.width * scale, height: size.height * scale)
                    .frame(minWidth: width - 20, minHeight: height - 20)
            }
            .frame(width: width, height: height)
            Divider()
            HStack {
                Text(picture.label).font(.headline)
                Spacer()
                Button(actualSize ? L("Fit to window") : L("Actual size")) { actualSize.toggle() }
                    .keyboardShortcut("0", modifiers: .command)
                Button(L("Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("close-hook-picture")
            }.padding(14)
        }
        .frame(width: width)
        .accessibilityAction(.escape) { dismiss() }
    }
}

struct HookGuide: View {
    @ObservedObject var model: SettingsModel
    let tools: [WorkProvider]
    @State var selection = HookGuideSelection()
    @State private var picture: HookPicture?

    private func canExpand(_ tool: WorkProvider) -> Bool {
        tool != .gemini && model.state.taskTrial(tool) != .verified
    }

    func title(_ tool: WorkProvider) -> some View {
        HStack(spacing: 8) {
            Text(tool.name).fontWeight(.semibold)
            Spacer(minLength: 4)
            Text(model.state.detectionStatus(tool)).foregroundStyle(.secondary)
            if canExpand(tool) {
                Image(systemName: selection.expanded == tool ? "chevron.down" : "chevron.forward")
                    .font(.caption.bold()).foregroundStyle(Color.accentColor).frame(width: 12)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity, minHeight: 32)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var taskPrompt: some View {
        let waiting = tools.filter { model.state.taskTrial($0) == .waiting }
        if let first = waiting.first {
            Text(waiting.count == 1 ? L("Run a short task in {0}.", first.name)
                 : L("Run a short task in both Claude Code and Antigravity."))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
        }
    }

    @ViewBuilder private func instructions(_ tool: WorkProvider) -> some View {
        if let trial = model.state.taskTrial(tool),
           !selection.showsTroubleshooting(tool, state: model.state) {
            VStack(alignment: .leading, spacing: 8) {
                if trial == .unavailable {
                    Text(model.state.power.stateReadable ? L("Check task detection settings for {0}.", tool.name)
                         : L("Can’t read task status. Keep the lid open and check your settings."))
                } else if trial != .verified {
                    Text(trial == .running ? L("We’ll check automatically when the task ends.")
                         : L("Try sending “Hello”. We’ll check automatically when the reply finishes."))
                    Button(L("Task finished but not detected")) {
                        model.refresh()
                        selection.reportMiss(tool, state: model.state)
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("missed-task-" + tool.rawValue)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4).padding(.bottom, 12)
        } else {
            details(tool, steps: SettingsState.hookSteps(tool, trustAll: model.state.suggestTrustAll))
        }
    }

    private var recheck: some View {
        Button(L("Recheck connections")) { model.perform(.refreshHooks) }
            .disabled(model.state.busy || model.state.installing)
            .accessibilityIdentifier("recheck-hooks")
    }

    private var codexChecklist: some View {
        let state = model.state
        return DisclosureGroup {
            ForEach(CodexHook.allCases, id: \.self) { event in
                HStack(spacing: 6) {
                    Text(event.title).help(event.rawValue)
                    Spacer(minLength: 2)
                    Text(state.codexApproval(event)).foregroundStyle(.secondary)
                }
                .padding(.top, 4)
                .accessibilityElement(children: .combine)
            }
        } label: {
            if state.codexApproved {
                Label(L("Approval complete"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if state.codexScope == .checking || state.power.codexHistory == "checking" {
                Text(L("Checking"))
            } else if state.codexScope == .unavailable || state.power.codexTrust == "unknown" || !state.detects(.codex) {
                Text(L("Check approval"))
            } else {
                HStack {
                    Text(L("Hooks approved · {0}/{1}", String(state.approvedHookCount), String(CodexHook.allCases.count)))
                    Spacer()
                    Text(L("Updates automatically")).foregroundStyle(.secondary).font(.caption)
                }
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("codex-hook-checks")
    }

    private func details(_ tool: WorkProvider, steps: [String]) -> some View {
        let done = tool == .codex && model.state.codexApproved
        return VStack(alignment: .leading, spacing: 10) {
            if tool == .codex { codexChecklist }
            ForEach(steps.indices.filter { !done || $0 == steps.count - 1 }, id: \.self) { index in
                Text((done ? "" : "\(index + 1). ") + steps[index])
                if tool == .codex && index == 1 && !model.state.suggestTrustAll {
                    DisclosureGroup(L("This app’s command · codex_awake.py")) {
                        Text(WorkProvider.codex.command).font(.caption.monospaced())
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let item = HookPicture.load(tool, at: index, trustAll: model.state.suggestTrustAll) {
                    Button { picture = item } label: {
                        VStack(spacing: 4) {
                            if item.isExample {
                                Label(L("Enlarge example"), systemImage: "plus.magnifyingglass")
                                    .font(.caption).foregroundStyle(.tint)
                                item.preview
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.secondary.opacity(0.5)))
                                    .frame(maxWidth: 310)
                            } else {
                                if item.id == "codex-2" {
                                    // Both controls are near the top. Keep them legible here and
                                    // show the whole list when the user opens the screenshot.
                                    item.preview.fixedSize(horizontal: false, vertical: true)
                                        .frame(height: 182, alignment: .top)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .frame(maxWidth: 440)
                                } else {
                                    item.preview
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .frame(maxWidth: 430, maxHeight: 268)
                                }
                                Label(L("Enlarge screenshot"), systemImage: "plus.magnifyingglass")
                                    .font(.caption).foregroundStyle(.tint)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("Enlarge {0}", item.label))
                    .accessibilityIdentifier("enlarge-" + item.id)
                    .help(L("Enlarge {0}", item.label))
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 4).padding(.bottom, 12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            taskPrompt
            ForEach(tools, id: \.self) { tool in
                if !canExpand(tool) {
                    title(tool)
                } else {
                    let expanded = selection.expanded == tool
                    Button { selection.toggle(tool) } label: { title(tool) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tool.name + ", " + model.state.detectionStatus(tool))
                        .accessibilityValue(expanded ? L("Expanded") : L("Collapsed"))
                        .accessibilityHint(expanded ? L("Hide setup steps") : L("Show setup steps"))
                        .accessibilityIdentifier("hook-guide-" + tool.rawValue)
                    if expanded { instructions(tool) }
                }
                Divider()
            }
            if tools.contains(where: { tool in
                model.state.taskTrial(tool) == nil || model.state.taskTrial(tool) == .unavailable
                    || selection.showsTroubleshooting(tool, state: model.state)
            }) {
                recheck.padding(.top, 10)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $picture) { HookPictureViewer(picture: $0) }
        .onChange(of: model.state.codexScope) { _, _ in
            if picture?.id == "codex-2" { picture = nil }
        }
        .onChange(of: selection.expanded.flatMap(model.state.taskTrial)) { _, trial in
            selection.trialChanged(trial)
            picture = nil
        }
        .onChange(of: tools) { _, updated in
            if let tool = selection.expanded, !updated.contains(tool) {
                selection = HookGuideSelection()
                picture = nil
            }
        }
    }
}

// A flattened capture makes this illustration inert for pointer, keyboard and VoiceOver.
struct MenuPreview: View {
    private static func load(_ language: AppLanguage) -> NSImage? {
        let root = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.resourceURL : URL(fileURLWithPath: ".", isDirectory: true)
        guard let url = root?.appendingPathComponent(language.rawValue + ".lproj/MenuPreview.png"),
              let image = NSImage(contentsOf: url), image.isValid else { return nil }
        return image
    }
    static func verifyResources() -> Bool { AppLanguage.allCases.allSatisfy { load($0) != nil } }
    private static let capture = load(.current)

    var body: some View {
        if let image = Self.capture {
            Image(nsImage: image).resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .accessibilityLabel(L("Menu preview") + ". " + L("Switch on for 1 hour") + ". " + SleepTimer(seconds: 0).detail)
                .allowsHitTesting(false)
        } else {
            Text(SleepTimer(seconds: 0).detail)
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var model: SettingsModel
    @State var selected: Set<WorkProvider>
    @State private var awaitingService = false
    @State private var details = false
    @State private var conditions = false

    private var step: Int { model.upgrading ? 3 : model.guideStep }
    private var busy: Bool { model.state.busy || model.state.installing }
    private var reviewing: Bool { model.reviewingGuide }
    private var tools: Set<WorkProvider> {
        model.guideFailed.isEmpty ? selected : model.guideFailed
    }

    var body: some View {
        if model.guideMode == .firstRun {
            firstRun
        } else {
            guide
        }
    }

    private var automaticSleep: String {
        let minutes = model.state.power.graceMinutes
        let sleep = minutes == 0
            ? L("Your Mac can automatically go to sleep as soon as the last task ends.")
            : L("Once all tasks finish, your Mac can sleep automatically. With the lid closed, it waits {0}.", GracePeriod.title(minutes))
        return L("Your Mac stays awake while your coding agents work.") + " " + sleep
    }

    private var agentSummary: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: SettingsPage.detection.symbol).foregroundStyle(Color.accentColor)
                Text(L("Coding agent activity")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 2)
                Text(L("Optional")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            Text("Codex · Claude Code · Antigravity").font(.callout.weight(.medium))
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow(alignment: .firstTextBaseline) {
                    Text(L("During tasks")).foregroundStyle(.secondary)
                    Text(L("Your Mac stays awake."))
                }
                GridRow(alignment: .firstTextBaseline) {
                    Text(L("After all tasks")).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        if model.state.power.graceMinutes > 0 {
                            Text(L("Your Mac can sleep automatically."))
                            Text(L("With the lid closed, it waits {0} longer.", GracePeriod.title(model.state.power.graceMinutes)))
                                .foregroundStyle(.secondary)
                        } else {
                            Text(L("Your Mac can sleep right away."))
                        }
                    }
                }
            }
            Divider()
            Text(L("A quick setup in “{0}” connects your coding agents.", SettingsPage.detection.name))
                .font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(L("Prevent sleep from the menu bar"),
                    model.state.power.serviceReady
                        ? L("Click “{0}”, then turn on the switch or choose a duration.", L("Get Started"))
                        : L("Use the switch or choose a duration at the top of the menu."))
            MenuPreview()
            Label(L("Work continues when the display turns off or the screen saver starts."), systemImage: "moon")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            agentSummary
        }
    }

    private var firstRun: some View {
        let power = model.state.power
        let needsInstaller = power.service == "missing" || power.needsRepair
        let maxHeight = max(300, (NSScreen.main?.visibleFrame.height ?? 760) - 72)
        return VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .vertical) {
                introduction.frame(width: 406).fixedSize(horizontal: false, vertical: true)
                ScrollView { introduction }
            }
            .frame(maxWidth: .infinity)
            if power.serviceReady {
                Label(L("Power service ready"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if needsInstaller {
                Label(L("Keeping your Mac awake with the lid closed requires a power service. macOS may ask for administrator approval to install it."),
                      systemImage: "lock.shield")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label(power.status, systemImage: "exclamationmark.triangle")
            }
            if !power.serviceReady, let message = model.state.message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button(L("Later")) { model.perform(.skipSetup) }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("guide-later")
                Spacer()
                if needsInstaller {
                    Button(L("Install or Update Power Service…")) {
                        awaitingService = true
                        model.perform(.updateService)
                    }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("guide-install")
                } else {
                    Button(L("Get Started")) { model.perform(.getStarted) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canGetStarted)
                        .accessibilityIdentifier("guide-start")
                }
            }.controlSize(.large)
        }
        .padding(26).frame(width: 458).frame(maxHeight: maxHeight)
        .disabled(busy)
        .onChange(of: model.canGetStarted) { _, ready in
            if awaitingService && ready { model.perform(.getStarted) }
        }
    }

    private var guide: some View {
        VStack(spacing: 0) {
            if !model.upgrading { progress }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    switch step {
                    case 1: journey
                    case 2: timerExample
                    case 3: taskSetup
                    default: confirmation
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26).padding(.vertical, 18)
            }
            .id(step)
            Divider()
            navigation.padding(.horizontal, 24).padding(.vertical, 15)
        }
        .frame(width: 490, height: model.upgrading ? 460 : 536)
        .disabled(busy)
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(1...4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 3)
                    .fill(index <= step ? Color.accentColor : Color.secondary.opacity(0.22))
                    .frame(width: 22, height: 5)
                    .accessibilityHidden(true)
            }
            Text("\(step) / 4").monospacedDigit().font(.callout.bold())
                .foregroundStyle(.secondary).padding(.leading, 6)
            Spacer()
            if step < 4 {
                Button(reviewing ? L("Done") : L("Later")) { model.perform(.skipSetup) }
                    .buttonStyle(.link).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("guide-later")
            }
        }
        .frame(height: 22).padding(.horizontal, 26).padding(.top, 19)
    }

    private func heading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 22, weight: .bold))
            Text(subtitle).font(.system(size: 14)).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var journey: some View {
        heading(L("How it works on the move"), L("Your MacBook keeps working with the lid closed."))
        HStack(spacing: 24) {
            Image(systemName: "laptopcomputer").font(.system(size: 58, weight: .light))
                .overlay(Image(systemName: "chevron.left.forwardslash.chevron.right").font(.title3).foregroundStyle(.cyan))
            Image(systemName: "wifi").font(.title3).foregroundStyle(.cyan)
                .frame(width: 40, height: 40).background(.white.opacity(0.10), in: Circle())
            Image(systemName: "iphone").font(.system(size: 50, weight: .light))
                .overlay(Image(systemName: "personalhotspot").font(.body.bold()).foregroundStyle(.mint))
        }
        .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 84)
        .background(Color(red: 0.08, green: 0.23, blue: 0.34).gradient, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)

        journeyRow("powerplug", .blue, L("When you unplug the charger"),
                   L("Your MacBook tries to connect to your registered iPhone hotspot."))
        journeyRow("iphone", .green, L("When your iPhone loses Wi-Fi"),
                   L("Your shortcut turns on Personal Hotspot. Your MacBook then uses your iPhone’s cellular data."))
        journeyRow("wifi", .blue, L("When you plug back in"),
                   L("Your MacBook tries to join a saved Wi-Fi network nearby. If it can’t get online, it stays on or returns to your hotspot."))
        DisclosureGroup(L("When it runs and what to set up"), isExpanded: $conditions) {
            VStack(alignment: .leading, spacing: 9) {
                Text(L("Keep Awake works during detected tasks and manual timers."))
                Text(L("Register your hotspot and turn on Auto-join on the move. On your iPhone, enable the automation that turns on Personal Hotspot when Wi-Fi disconnects."))
                Text(L("By default, your Mac tries to join the hotspot only during a task or timer. Closing the lid on battery can also trigger the switch. You may briefly lose internet access."))
            }.font(.callout).foregroundStyle(.secondary).padding(.top, 6)
        }
    }

    private func journeyRow(_ icon: String, _ color: Color, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).foregroundStyle(color)
                .frame(width: 34, height: 34).background(color.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private var timerExample: some View {
        heading(L("Prevent sleep from the menu bar"),
                L("Use the switch or choose a duration at the top of the menu."))
        MenuPreview()
        Text(L("Turn off the switch to stop the timer. Automatic task detection stays on if you enabled it."))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var taskSetup: some View {
        if model.upgrading {
            heading(L("Keep working on the move"),
                    L("Back up existing hooks and switch to the built-in task detector. Custom commands are preserved."))
        } else {
            heading(L("Automatic task detection"), automaticSleep)
        }
        let power = model.state.power
        if power.serviceReady {
            Label(L("Power service ready"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Text(power.status).foregroundStyle(.secondary)
            if !reviewing && (power.service == "missing" || power.needsRepair) {
                Button(L("Install or Update Power Service…")) { model.perform(.updateService) }
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Detect tasks in")).font(.headline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                ForEach(WorkProvider.allCases, id: \.self) { tool in
                    Toggle(tool.name, isOn: Binding(get: { selected.contains(tool) }, set: {
                        if $0 { selected.insert(tool) } else { selected.remove(tool) }
                    }))
                    .disabled(reviewing || !model.guideFailed.isEmpty || model.guideConnected.contains(tool))
                }
            }
            if selected.contains(.codex) {
                Text(SettingsState.codexHistoryNotice)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            let hookTools = WorkProvider.allCases.filter(selected.contains)
            if !hookTools.isEmpty {
                DisclosureGroup(L("Commands added to your settings"), isExpanded: $details) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(L("The app adds these commands for you. You don’t need to type them.")).font(.callout)
                        ForEach(hookTools, id: \.self) { tool in
                            Text(tool.name + "  ·  " + tool.events).font(.caption.bold())
                            Text(tool.command).font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                }
            }
            if reviewing {
                Text(L("You’re viewing your current settings.")).foregroundStyle(.secondary)
            }
        }.padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        if !reviewing, let message = model.state.message {
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var confirmation: some View {
        if model.guideConnected.isEmpty {
            heading(L("Start from the menu bar"),
                    L("Select a duration to start immediately, or choose no limit."))
            Image(systemName: "timer").font(.system(size: 54, weight: .light)).foregroundStyle(.tint)
                .frame(maxWidth: .infinity, minHeight: 126)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
        } else {
            let hasSteps = model.guideConnected.contains { !SettingsState.hookSteps($0).isEmpty }
            heading(L("Check task detection"), hasSteps
                    ? SettingsState.detectionPurpose
                    : L("Run a short task and click “Recheck connections” before closing the lid."))
            HookGuide(model: model, tools: WorkProvider.allCases.filter(model.guideConnected.contains))
                .padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var applyTitle: String {
        if !model.guideFailed.isEmpty { return L("Retry") }
        if !selected.isEmpty { return L("Connect selected tools") }
        return L("Keep current settings")
    }

    private var navigation: some View {
        HStack {
            if model.upgrading {
                Button(L("Later")) { model.perform(.skipSetup) }.keyboardShortcut(.cancelAction)
            } else if step > 1 && (step < 4 || reviewing) {
                Button(L("Back")) { model.guideBack() }.accessibilityIdentifier("guide-back")
            }
            if step == 4 {
                Button { model.perform(.finishGuide(true)) } label: {
                    Label(L("Set up iPhone hotspot"), systemImage: "iphone")
                }
                .buttonStyle(.link).controlSize(.regular).fixedSize()
                .help(L("You can also do this later in Settings → Hotspot."))
                .accessibilityIdentifier("guide-iphone")
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if step == 4 {
                Button(L("Done")) { model.perform(.finishGuide(false)) }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("guide-done")
            } else if step == 3 && !reviewing {
                Button(applyTitle) {
                    model.perform(.welcome(tools))
                }
                .keyboardShortcut(.defaultAction).disabled(!model.state.power.serviceReady)
                .accessibilityIdentifier("guide-connect")
            } else {
                Button(L("Next")) { model.guideNext() }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("guide-next")
            }
        }
        .controlSize(.large)
    }
}
