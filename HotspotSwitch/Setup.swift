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

    static func detected(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         system: URL = URL(fileURLWithPath: "/")) -> Set<WorkProvider> {
        let manager = FileManager.default
        let candidates: [(WorkProvider, String?, [String])] = [
            (.codex, "Codex", ["codex"]), (.claude, nil, ["claude"]),
            (.antigravity, "Antigravity", ["agy", "antigravity"]), (.gemini, nil, ["gemini"])
        ]
        let roots = [home, system]
        let folders = ["opt/homebrew/bin", "usr/local/bin"].map { system.appendingPathComponent($0) }
            + [".local/bin", ".npm-global/bin", ".bun/bin", ".volta/bin", ".claude/local"].map { home.appendingPathComponent($0) }
        return Set(candidates.compactMap { tool, app, commands in
            if let app, roots.contains(where: {
                manager.fileExists(atPath: $0.appendingPathComponent("Applications/\(app).app/Contents/Info.plist").path)
            }) { return tool }
            if tool == .codex && roots.contains(where: {
                manager.isExecutableFile(atPath: $0.appendingPathComponent("Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path)
            }) { return tool }
            return folders.contains { folder in
                commands.contains { manager.isExecutableFile(atPath: folder.appendingPathComponent($0).path) }
            } ? tool : nil
        })
    }
}

extension WorkProvider {
    var command: String {
        func shell(_ path: String) -> String {
            "'" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
        }
        let base = shell(PowerResources.interpreter.path) + " -IB " + shell(PowerResources.file("codex_awake.py").path)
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

struct WelcomeView: View {
    @ObservedObject var model: SettingsModel
    @State var selected: Set<WorkProvider>
    @State private var login = true
    @State private var details = false
    @State private var conditions = false

    private var step: Int { model.upgrading ? 3 : model.guideStep }
    private var busy: Bool { model.state.busy || model.state.installing }
    private var reviewing: Bool { model.reviewingGuide }
    private var tools: Set<WorkProvider> {
        model.guideFailed.isEmpty ? selected : model.guideFailed
    }

    var body: some View {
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

    // An illustration only. The real timer starts from the menu bar.
    @ViewBuilder private var timerExample: some View {
        heading(L("Stay awake for as long as you need"),
                L("Click the laptop icon in the menu bar, then choose “{0}” and set a duration.", L("Set a timer")))
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Spacer()
                Image(nsImage: MenuIcon.image()).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                Image(systemName: "wifi")
                Image(systemName: "battery.100percent")
            }
            .padding(.horizontal, 20).frame(height: 38).background(Color.primary.opacity(0.06))
            VStack(spacing: 17) {
                Text(L("Set a timer")).font(.headline)
                Text(PowerHeader.duration(60)).font(.system(size: 28, weight: .semibold))
                HStack(spacing: 6) {
                    ForEach([15, 30, 60, 120], id: \.self) { value in
                        Text(PowerHeader.duration(value))
                            .foregroundStyle(value == 60 ? Color.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background((value == 60 ? Color.accentColor : Color.primary).opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                Text(L("Start")).font(.headline).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 34).background(Color.blue, in: RoundedRectangle(cornerRadius: 9))
            }
            .padding(16).frame(width: 334)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
            .padding(.vertical, 16)
        }
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        Text(L("To finish early, choose “{0}” from the menu.", L("Stop timer"))).foregroundStyle(.secondary)
    }

    @ViewBuilder private var taskSetup: some View {
        if model.upgrading {
            heading(L("Keep working on the move"),
                    L("Back up existing hooks and switch to the built-in task detector. Custom commands are preserved."))
        } else {
            heading(L("Detect tasks automatically?"),
                    L("Your Mac stays awake with the lid closed while a selected tool is working."))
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
            if !selected.isEmpty {
                DisclosureGroup(L("Commands added to your settings"), isExpanded: $details) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(WorkProvider.allCases.filter(selected.contains), id: \.self) { tool in
                            Text(tool.name + "  ·  " + tool.events).font(.caption.bold())
                            Text(tool.command).font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                }
            }
            if reviewing {
                Text(L("You’re viewing your current settings.")).foregroundStyle(.secondary)
            } else if !model.upgrading && model.guideFailed.isEmpty {
                Text(selected.isEmpty ? L("Set a timer from the menu bar at any time.") : L("Deselect all tools to use timers only."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if selected.contains(.codex) && !reviewing {
                Text(L("After setup, approve the commands in Codex Settings → Hooks."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        if !model.upgrading {
            Toggle(L("Start at login"), isOn: reviewing ? .constant(model.state.loginItem == .enabled) : $login)
                .disabled(reviewing || model.state.loginItem == .unavailable)
        }
        if !reviewing, let message = model.state.message {
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var confirmation: some View {
        if model.guideConnected.isEmpty {
            heading(L("Start from the menu bar"),
                    L("Choose a duration in “{0}”, then click “{1}”.", L("Set a timer"), L("Start")))
            Image(systemName: "timer").font(.system(size: 54, weight: .light)).foregroundStyle(.tint)
                .frame(maxWidth: .infinity, minHeight: 126)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
        } else {
            heading(L("Check task detection"), L("Reopen the tools you connected and finish a short task."))
            if model.guideConnected.contains(.codex) {
                Label(L("Approve the commands in Codex Settings → Hooks."), systemImage: "info.circle")
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(WorkProvider.allCases.filter(model.guideConnected.contains), id: \.self) { tool in
                    HStack {
                        Text(tool.name).fontWeight(.medium)
                        Spacer()
                        Text(model.state.detectionStatus(tool)).foregroundStyle(.secondary)
                    }
                }
                Divider()
                Text(L("In Settings → Keep Awake, “{0}” changes to “{1}” when the app detects both signals.",
                       L("Registered"), L("Start and end verified"))).foregroundStyle(.secondary)
            }.padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        }
        Divider()
        Button { model.perform(.finishGuide(true)) } label: {
            Label(L("Set up iPhone hotspot"), systemImage: "iphone")
        }.buttonStyle(.link).font(.headline).accessibilityIdentifier("guide-iphone")
        Text(L("You can also do this later in Settings → Hotspot.")).font(.callout).foregroundStyle(.secondary)
    }

    private var applyTitle: String {
        if !model.guideFailed.isEmpty { return L("Retry") }
        if !selected.isEmpty { return L("Connect selected tools") }
        return model.upgrading ? L("Keep current settings") : L("Use timers")
    }

    private var navigation: some View {
        HStack {
            if model.upgrading {
                Button(L("Later")) { model.perform(.skipSetup) }.keyboardShortcut(.cancelAction)
            } else if step > 1 && (step < 4 || reviewing) {
                Button(L("Back")) { model.guideBack() }.accessibilityIdentifier("guide-back")
            }
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if step == 4 {
                Button(L("Done")) { model.perform(.finishGuide(false)) }
                    .keyboardShortcut(.defaultAction).accessibilityIdentifier("guide-done")
            } else if step == 3 && !reviewing {
                Button(applyTitle) {
                    model.perform(.welcome(tools, !model.upgrading && login && model.state.loginItem != .unavailable))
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
