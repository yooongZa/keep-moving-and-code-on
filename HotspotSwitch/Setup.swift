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
    @State private var hotspot = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L("이동 중에도 작업 이어가기", "Keep working on the move"), systemImage: "laptopcomputer")
                .font(.title2.bold())
            Text(L("작업 중에 덮개를 닫으면 잠자기를 막고, 마지막 작업이 끝난 뒤 20분 더 유지합니다.", "Close the lid during a task to stay awake. Protection lasts 20 minutes after the last task ends."))
                .fixedSize(horizontal: false, vertical: true)
            if model.upgrading {
                Text(L("기존 명령을 백업하고 앱에 포함된 작업 감지기로 전환합니다. 직접 수정한 명령은 유지합니다.", "Back up existing hooks and switch to the built-in task detector. Custom commands are preserved."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.state.power.serviceReady {
                Text(model.state.power.status).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.state.power.service == "missing" || model.state.power.needsRepair {
                Button(L("전원 서비스 설치…", "Install Power Service…")) { model.perform(.power) }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(L("자동 감지할 도구", "Detect tasks in")).font(.headline)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 10) {
                    ForEach(WorkProvider.allCases, id: \.self) { tool in
                        Toggle(tool.name, isOn: Binding(get: { selected.contains(tool) }, set: {
                            if $0 { selected.insert(tool) } else { selected.remove(tool) }
                        }))
                    }
                }
                if selected.isEmpty {
                    Text(L("메뉴 막대에서 유지 시간을 직접 설정할 수 있습니다.", "Set a timer from the menu bar at any time."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    DisclosureGroup(L("사용자 설정에 추가할 명령", "Commands added to your settings"), isExpanded: $details) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(WorkProvider.allCases.filter(selected.contains), id: \.self) { tool in
                                    Text(tool.name + "  ·  " + tool.events).font(.caption.bold())
                                    Text(tool.command).font(.caption.monospaced()).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: 118).padding(.top, 5)
                    }
                    if selected.contains(.codex) {
                        Text(L("등록 후 Codex 설정의 Hooks에서 명령을 승인하세요.", "After setup, approve the commands in Codex Settings → Hooks."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }.padding(14).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            if !model.upgrading {
                Toggle(L("로그인 시 자동 실행", "Start at login"), isOn: $login)
                Toggle(L("다음 단계에서 iPhone 핫스팟 설정", "Set up iPhone hotspot next"), isOn: $hotspot)
            }
            if let message = model.state.message {
                Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(L("나중에", "Later")) { model.perform(.skipSetup) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(selected.isEmpty ? (model.upgrading ? L("기존 설정 유지", "Keep current settings") : L("수동으로 시작", "Use timers")) : L("선택한 도구 연결", "Connect selected tools")) {
                    model.perform(.welcome(selected, !model.upgrading && login, hotspot))
                }.keyboardShortcut(.defaultAction)
                    .disabled(!model.state.power.serviceReady)
            }.disabled(model.state.busy)
        }.padding(24).frame(width: 446)
    }
}
