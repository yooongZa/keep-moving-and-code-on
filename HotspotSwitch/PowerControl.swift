import Foundation
import IOKit
import CryptoKit

enum HookKind: String { case original, integrated, changed }

enum CodexApprovalScope: Equatable {
    case checking, exclusive, individual, unavailable

    init(response: Data) {
        switch String(decoding: response, as: UTF8.self) {
        case "exclusive\n": self = .exclusive
        case "individual\n": self = .individual
        default: self = .unavailable
        }
    }
}

enum WorkProvider: String, CaseIterable {
    case codex, claude, antigravity, gemini
    var name: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .gemini: return "Gemini CLI"
        }
    }
}

enum ManualMode: Equatable {
    case timed(Int), unlimited, stop, extend, add30, add60

    static func duration(_ text: String) -> ManualMode? {
        guard let minutes = Int(text.trimmingCharacters(in: .whitespaces)),
              (1...1440).contains(minutes) else { return nil }
        return .timed(minutes)
    }
}

// Neither task protection nor a user-selected duration depends on the charger.
struct WorkProtectionPlan {
    var lid: Bool?
    var capacity: Int?
    var safe: Bool
    var owner: Bool
    var paused: Bool

    var safeToHold: Bool {
        owner && !paused && safe && (20...100).contains(capacity ?? -1)
    }
    func needsIdleProtection(_ work: PowerSnapshot) -> Bool {
        // Maintain the independent task hold across a manual timer's expiry.
        safeToHold && lid == false && work.canProtectIdleTask
    }
    // Keep sampling across unplug. An open lid, a countdown alone or a stale
    // heartbeat never starts a new work lease.
    func watchAngle(_ work: PowerSnapshot) -> Bool {
        safeToHold && lid == false && work.hasAutoWork && work.manualSeconds == 0
    }
    func preCloseWork(_ work: PowerSnapshot, closing: Bool) -> Bool {
        closing && watchAngle(work)
    }
    static func approaching(previous: Int, angle: Int) -> Bool {
        (0...50).contains(angle) && previous > angle && previous <= 180 &&
            (previous > 50 || previous - angle >= 3)
    }
}

// Independent of AC and the closed-lid service. Renew before the 30-second
// IOKit timeout, retaining the previous lease only until its original deadline.
struct IdleSleepLease {
    private var renewedAt: TimeInterval?

    func held(at now: TimeInterval) -> Bool {
        guard let renewedAt else { return false }
        return now < renewedAt + 30
    }

    mutating func update(needed: Bool, now: TimeInterval, renew: () -> Bool, release: () -> Void) {
        guard needed else {
            if renewedAt != nil { release() }
            renewedAt = nil
            return
        }
        if let renewedAt, now < renewedAt + 10 { return }
        if renew() { renewedAt = now }
    }
}

// The helper already accepts a short-lived work lease (1/0) independently
// from AC (A/C/a). Only the angle fast path needs to bypass the Python worker.
struct LidTransition {
    enum Step { case idle, arm, sync }
    private var lastClosed: Bool?
    private(set) var arming = false
    mutating func armFailed() { arming = false }
    mutating func next(_ sample: WorkProtectionPlan, work: PowerSnapshot, closing: Bool) -> Step {
        let previous = lastClosed
        if let lid = sample.lid { lastClosed = lid }
        if sample.preCloseWork(work, closing: closing) {
            if arming { return .idle }
            arming = true
            return .arm
        }
        if arming {
            arming = false
            return .sync
        }
        if let lid = sample.lid, previous != lid {
            // Recheck under events.lock, including a partially completed
            // close, a wake or a relaunch with pending work or grace.
            if previous != nil || work.working || work.service == "active" { return .sync }
        }
        return .idle
    }
}

// A real AC-to-battery edge is the only way to start this timer. It never
// counts as a manual request or an active coding task.
struct UnplugTimer {
    static let enabledKey = "KeepAwakeAfterUnplug"
    static let minutesKey = "UnplugMinutes"
    static let presets = [10, 20, 30]
    static let defaultMinutes = 10
    private var previousAC: Bool?

    static func minutes(in settings: UserDefaults) -> Int {
        let value = settings.integer(forKey: minutesKey)
        return presets.contains(value) ? value : defaultMinutes
    }

    mutating func observe(ac: Bool?, sample: WorkProtectionPlan, work: PowerSnapshot,
                          pending: PowerResources.Command? = nil) -> PowerResources.Command? {
        defer { previousAC = ac }
        guard work.unplugEnabled, ac != true, !work.paused else {
            return work.unplugSeconds > 0 || pending != nil ? .endUnplug : nil
        }
        // During a rapid replug/unplug the previous stop is ahead of us on
        // the same serial queue but its deadline may still be on disk.
        guard previousAC == true, ac == false, sample.safeToHold,
              work.serviceReady, work.stateReadable,
              work.active == 0, work.seconds == 0, work.manualSeconds == 0,
              work.unplugSeconds == 0 || pending == .endUnplug,
              Self.presets.contains(work.unplugMinutes) else { return nil }
        return .unplug(work.unplugMinutes)
    }
}

enum GracePeriod {
    static let defaultMinutes = 20
    static let range = 0...1440
    static let presets = [0, 5, 10, 15, 20, 30, 45, 60, 120]

    static func parse(_ input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard text.utf8.allSatisfy({ (48...57).contains($0) }),
              let minutes = Int(text), range.contains(minutes) else { return nil }
        return minutes
    }
    static func stored(_ raw: Any?) -> Int {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = parse(number.stringValue) else { return defaultMinutes }
        return value
    }
    static func title(_ minutes: Int) -> String {
        minutes == 0 ? L("No delay") : L("{0} min", "\(minutes)")
    }
}

struct PowerSnapshot: Equatable {
    let hook: HookKind
    var service: String
    let disabled: Bool?
    let lidClosed: Bool?
    let paused: Bool
    let active: Int
    let seconds: Int
    var workToken: String? = nil
    var manualSeconds = 0
    var unplugEnabled = false
    var unplugMinutes = UnplugTimer.defaultMinutes
    var unplugSeconds = 0
    // Optional display metadata. Deadlines alone still control sleep protection.
    var timerDuration: TimeInterval?
    var idleSleepPrevented: Bool? = nil // No result until the menu app requests an idle hold.
    var graceMinutes = GracePeriod.defaultMinutes
    var disabledProviders: Set<WorkProvider> = []
    var activeProviders: Set<WorkProvider> = []
    var checks: [String: String] = [:]
    var nextExpiry: TimeInterval?
    var stateReadable = true
    var codexHistory: String? = nil
    var codexTrust: String? = nil
    var codexHookChecks: [String: String] = [:]

    static func historyStatus(_ state: [String:Any], now: TimeInterval) -> String? {
        guard state["codexHistoryEnabled"] as? Bool == true,
              (state["disabledProviders"] as? [String])?.contains("codex") != true else { return nil }
        // A completed recovery is a snapshot, not a recurring heartbeat.
        if state["codexHistory"] as? String == "checking" {
            guard let stamp = state["codexHistoryAt"] as? Double,
                  (-1..<60).contains(now - stamp) else { return "unavailable" }
        }
        return state["codexHistory"] as? String ?? "unavailable"
    }
    var serviceReady: Bool {
        hook == .integrated && ["idle", "active", "expired", "arming"].contains(service)
    }

    // The command writes the timer first. The service then changes SleepDisabled
    // and publishes its status separately. Sample on the worker queue only.
    static func waitForTimerUpdate(read: () -> PowerSnapshot = { PowerSnapshot.read() },
                                   pause: () -> Void = { Thread.sleep(forTimeInterval: 0.05) }) {
        for _ in 0..<24 {
            let sample = read()
            guard sample.serviceReady, sample.stateReadable, !sample.paused else { return }
            if sample.manualSeconds != 0 || sample.unplugSeconds > 0 {
                if sample.service == "active", sample.disabled == true { return }
            } else if sample.service == "active" {
                // A closed lid may still be protected by a task or its grace period.
                if sample.disabled == true, sample.lidClosed == true,
                   sample.active > 0 || sample.seconds > 0 { return }
            } else if sample.service != "arming", sample.disabled == false {
                return
            }
            pause()
        }
    }

    func expiring(at now: TimeInterval) -> Int? {
        guard let deadline = nextExpiry, active > 0, !paused, manualSeconds != -1,
              deadline > now, deadline - now <= 600, manualSeconds < 3600 else { return nil }
        return Int(ceil((deadline - now) / 60))
    }

    // The worker may still be resuming from sleep. Project the same deadlines
    // before deciding whether a handoff, uninstall or update can start.
    static func tasks(_ state: [String:Any], now: TimeInterval, closed: Bool?)
        -> (active: [String:Any], until: TimeInterval, next: TimeInterval?) {
        let all = state["active"] as? [String:Any] ?? [:]
        let deadlines = all.compactMapValues { ($0 as? [String:Any])?["expires"] as? Double }
        let active = all.filter { (deadlines[$0.key] ?? .infinity) > now }
        var until = state["until"] as? Double ?? 0
        if !all.isEmpty && active.isEmpty, let last = deadlines.values.max() {
            until = closed == true ? last + Double(GracePeriod.stored(state["graceMinutes"]) * 60) : 0
        }
        return (active, until, deadlines.values.filter { $0 > now }.min())
    }
    var hasAutoWork: Bool { hook == .integrated && !protectionPaused && active > 0 }
    static func providers(_ active: [String:Any]) -> Set<WorkProvider> {
        Set(active.values.compactMap {
            guard let job = $0 as? [String:Any] else { return nil }
            return WorkProvider(rawValue: job["provider"] as? String ?? "codex")
        })
    }
    var working: Bool {
        hook != .changed && !paused && (active > 0 || seconds > 0 || manualSeconds != 0 || unplugSeconds > 0)
    }
    static func remaining(_ until: TimeInterval, now: TimeInterval) -> Int {
        if until == -1 { return -1 }
        guard until.isFinite, until > now else { return 0 }
        return Int(min(ceil(until - now), 86400))
    }
    static func duration(_ state: [String:Any], unplug: Bool, now: TimeInterval) -> TimeInterval? {
        let key = unplug ? "unplug" : "manual"
        guard let start = state[key + "StartedAt"] as? Double, start.isFinite, start <= now,
              let end = state[key + "Until"] as? Double, end.isFinite, end > now else { return nil }
        return end - start
    }
    var needsRepair: Bool {
        ["stale", "stopped", "wrong-owner", "service-mismatch"].contains(service)
    }
    var protectionPaused: Bool {
        paused || hook == .changed || needsRepair || ["thermal", "low-battery", "battery-unknown", "no-console-owner",
             "manual-override", "external-change", "stopping", "stopped"].contains(service)
    }
    var canProtectIdleTask: Bool {
        lidClosed == false && hasAutoWork && serviceReady && stateReadable && nextExpiry != nil
    }
    var idleProtectionActive: Bool { idleSleepPrevented == true && canProtectIdleTask }
    var protectedWork: Bool {
        working && (hook == .original || (service == "active" && disabled == true) || idleProtectionActive)
    }
    static func token(_ active: [String:Any]) -> String? {
        var rows = [String]()
        for id in active.keys.sorted() {
            guard let job = active[id] as? [String:Any], let turn = job["turn"] as? String else { return nil }
            rows.append(id + ":" + turn)
        }
        guard !rows.isEmpty else { return nil }
        let bytes = Data(rows.joined(separator: "\n").utf8)
        return String(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined().prefix(32))
    }

    var status: String {
        if hook == .changed { return L("Check your task detection settings.") }
        if hook == .original {
            if service == "missing" { return L("Using Amphetamine · Set up the power service") }
            if service == "stale" { return L("Waiting for the power service") }
            if service == "active" && disabled == true && lidClosed == true {
                return L("Codex uses Amphetamine. Open the lid to switch.")
            }
            return L("Using Amphetamine · Ready to switch")
        }
        if paused { return L("Keep Awake paused") }
        if idleProtectionActive { return L("Keeping Mac awake") }
        switch service {
        case "thermal": return L("Keep Awake stopped due to high temperature")
        case "low-battery": return L("Keep Awake stopped below 20% battery")
        case "wrong-owner": return L("The power service isn’t ready for this account.")
        case "service-mismatch": return L("Update the power service.")
        case "no-console-owner": return L("Waiting for login")
        case "preexisting": return disabled == true ? L("Another setting is keeping this Mac awake.")
            : L("Couldn’t confirm that Keep Awake is active.")
        case "active" where disabled == true: return L("Keeping this Mac awake with the lid closed")
        case "battery-unknown": return L("Keep Awake stopped because battery status is unavailable.")
        case "idle" where lidClosed == false && manualSeconds == 0 && unplugSeconds == 0:
            return active > 0 ? L("Ready to go · Using macOS sleep settings") : L("Waiting for the next task")
        case "idle" where !working: return L("Waiting for the next task")
        case "idle", "arming": return L("Checking for active tasks")
        case "missing", "stale", "stopped": return L("Check the power service")
        case "expired": return L("Keep Awake stopped because the task signal expired.")
        case "manual-override": return L("Keeping your power settings")
        default: return L("Check Keep Awake status")
        }
    }
    var graceSummary: String? {
        guard active == 0, seconds > 0, working, manualSeconds == 0 else { return nil }
        return L("After task · {0} min left", "\((seconds + 59) / 60)")
    }
    var action: String? {
        if hook == .changed { return nil }
        if service == "missing" { return L("Set Up Keep Awake…") }
        if hook == .original { return L("Review and Switch Power Service…") }
        return paused ? L("Resume Keep Awake") : L("Pause Keep Awake…")
    }
    var readyForTest: Bool {
        hook == .original && lidClosed == false && disabled == false &&
        ["idle","expired"].contains(service)
    }

    static func property(_ key: String, service: String = "IOPMrootDomain") -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(service))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }
    static func serviceState(_ raw: String?, installed: Bool, now: TimeInterval) -> String {
        guard installed else { return "missing" }
        let fields = (raw ?? "").split(whereSeparator: { $0.isWhitespace })
        guard fields.count == 2, let stamp = Double(fields[1]), now - stamp < 25,
              now - stamp > -1 else { return "stale" }
        return String(fields[0])
    }
    static func ownsRequest(mode: mode_t, owner: uid_t, user: uid_t) -> Bool {
        (mode & S_IFMT) == S_IFIFO && (mode & 0o777) == 0o200 && user != 0 && user == owner
    }
    static func loadState(_ file: URL) -> [String:Any]? {
        do {
            guard let state = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String:Any],
                  state["active"] == nil || state["active"] is [String:Any],
                  state["manualUntil"] == nil || state["manualUntil"] is Double,
                  state["unplugUntil"] == nil || state["unplugUntil"] is Double,
                  state["until"] == nil || state["until"] is Double else { return nil }
            return state
        } catch CocoaError.fileReadNoSuchFile {
            return [:] // No hook or timer has run on this account yet.
        } catch {
            return nil
        }
    }
    static func read() -> PowerSnapshot {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // The bundled engine also runs on accounts with no CLI or hooks.
        let kind: HookKind = FileManager.default.isReadableFile(atPath: PowerResources.file("codex_awake.py").path) ? .integrated : .changed
        let file = home.appendingPathComponent("Library/Application Support/Codex-Amphetamine/state.json")
        let loaded = loadState(file)
        let state = loaded ?? [:]
        let now = Date().timeIntervalSince1970
        let stamp = try? String(contentsOfFile: "/private/var/run/local.yongza.CodexLidGuard/status",
                                encoding: .utf8)
        let installed = FileManager.default.fileExists(atPath: "/Library/PrivilegedHelperTools/local.yongza.CodexLidGuard")
        let closed = property("AppleClamshellState")
        let tasks = tasks(state, now: now, closed: closed)
        var snapshot = PowerSnapshot(hook: kind, service: serviceState(stamp, installed: installed, now: now),
            disabled: property("SleepDisabled"), lidClosed: closed,
            paused: state["paused"] as? Bool ?? false,
            active: tasks.active.count, seconds: max(0, remaining(tasks.until, now: now)))
        if installed && ["idle", "active", "expired", "arming", "preexisting"].contains(snapshot.service) {
            var request = stat()
            if lstat("/private/var/run/local.yongza.CodexLidGuard/request", &request) != 0 ||
                !ownsRequest(mode: request.st_mode, owner: request.st_uid, user: getuid()) {
                snapshot.service = "wrong-owner"
            } else if !PowerResources.installedHelperMatches() {
                snapshot.service = "service-mismatch"
            }
        }
        snapshot.stateReadable = loaded != nil
        snapshot.codexHistory = historyStatus(state, now: now)
        snapshot.codexTrust = snapshot.codexHistory == nil ? nil : state["codexTrust"] as? String ?? "unknown"
        if snapshot.codexHistory != nil && snapshot.codexHistory != "checking" {
            snapshot.codexHookChecks = state["codexHookChecks"] as? [String: String] ?? [:]
        }
        snapshot.workToken = token(tasks.active)
        snapshot.activeProviders = providers(tasks.active)
        snapshot.nextExpiry = tasks.next
        snapshot.checks = state["checks"] as? [String: String] ?? [:]
        if kind == .integrated {
            snapshot.graceMinutes = GracePeriod.stored(state["graceMinutes"])
            snapshot.manualSeconds = remaining(state["manualUntil"] as? Double ?? 0, now: now)
            snapshot.unplugEnabled = UserDefaults.standard.bool(forKey: UnplugTimer.enabledKey)
            snapshot.unplugMinutes = UnplugTimer.minutes(in: .standard)
            snapshot.unplugSeconds = max(0, remaining(state["unplugUntil"] as? Double ?? 0, now: now))
            snapshot.timerDuration = duration(state, unplug: snapshot.manualSeconds == 0, now: now)
            snapshot.disabledProviders = Set((state["disabledProviders"] as? [String] ?? [])
                .compactMap(WorkProvider.init(rawValue:)))
        }
        return snapshot
    }
}

enum PowerResources {
    static func file(_ name: String) -> URL {
        Bundle.main.resourceURL!.appendingPathComponent("Power", isDirectory: true)
            .appendingPathComponent(name).standardizedFileURL
    }
    static let package = "HotspotSwitch-Power.pkg"
    static let uninstaller = "HotspotSwitch-Power-Uninstall.pkg"
    static let interpreter: URL = {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Python/bin/python3")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : URL(fileURLWithPath: "/usr/bin/python3")
    }()
    static func installedHelperMatches(allowLegacy: Bool = true) -> Bool {
        let name = "local.yongza.CodexLidGuard"
        let path = "/Library/PrivilegedHelperTools/" + name
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              attributes[.ownerAccountID] as? Int == 0,
              let mode = attributes[.posixPermissions] as? Int, mode & 0o022 == 0,
              let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let hash = try? String(contentsOf: file("helper.sha256"), encoding: .utf8),
              let job = try? Data(contentsOf: URL(fileURLWithPath: "/Library/LaunchDaemons/" + name + ".plist")),
              job == (try? Data(contentsOf: file(name + ".plist"))) else { return false }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        if digest == hash.trimmingCharacters(in: .whitespacesAndNewlines) { return true }
        guard allowLegacy, let old = try? String(contentsOf: file("legacy-helper.sha256"), encoding: .utf8) else { return false }
        return old.split(whereSeparator: { $0.isWhitespace }).contains(Substring(digest))
    }
    static func verify() -> Bool {
        if Bundle.main.object(forInfoDictionaryKey: "KMBundledPython") as? Bool == true,
           !interpreter.path.hasPrefix(Bundle.main.bundlePath + "/Contents/Resources/Python/") { return false }
        for fileName in ["legacy-helper.sha256", "switch_bridge.py", "provider_config.py", "codex_awake.py",
                         "codex_history.py", "codex_sessions.py", "codex_trust.py",
                         "helper.sha256", "local.yongza.CodexLidGuard.plist"] {
            guard let data = try? Data(contentsOf: file(fileName)), !data.isEmpty else { return false }
        }
        for (pkg, stamp) in [(package, "installer.sha256"), (uninstaller, "uninstaller.sha256")] {
            guard let bytes = try? Data(contentsOf: file(pkg)),
                  let hash = try? String(contentsOf: file(stamp), encoding: .utf8),
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() ==
                    hash.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        }
        return true
    }
    enum Command: Equatable {
        case setup, pause, resume, finish(String), syncLid, reconcile, recoverCodex, checkCodexApproval
        case manual(ManualMode), provider(WorkProvider, Bool), restoreManual
        case unplug(Int), endUnplug
        case connect(WorkProvider), disconnect(WorkProvider), cleanup, grace(Int)
        var argument: String {
            switch self {
            case .cleanup: return "cleanup"
            case .disconnect(let tool): return "disconnect-" + tool.rawValue
            case .setup: return "setup"
            case .reconcile: return "reconcile"
            case .recoverCodex: return "recover-codex"
            case .checkCodexApproval: return "check-codex-approval"
            case .manual(.extend): return "manual-extend"
            case .manual(.add30): return "manual-add-30"
            case .manual(.add60): return "manual-add-60"
            case .syncLid: return "sync-lid"
            case .unplug(let minutes): return "unplug-\(minutes)"
            case .endUnplug: return "unplug-stop"
            case .pause: return "pause"
            case .resume: return "resume"
            case .finish(let token): return "finish-" + token
            case .grace(let minutes): return "grace-\(minutes)"
            case .manual(.stop): return "manual-stop"
            case .restoreManual: return "restore-manual"
            case .manual(.unlimited): return "manual-unlimited"
            case .manual(.timed(let minutes)): return "manual-\(minutes)"
            case .provider(let tool, let on): return (on ? "enable-" : "disable-") + tool.rawValue
            case .connect(let tool): return "connect-" + tool.rawValue
            }
        }
    }
    static func providerStatus() -> [String:String] {
        let child = Process()
        let output = Pipe()
        child.executableURL = interpreter
        child.arguments = ["-IB", file("provider_config.py").path, "status"]
        child.standardOutput = output
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let errorStatus = Dictionary(uniqueKeysWithValues: WorkProvider.allCases.map { ($0.rawValue, "error") })
        do { try child.run() } catch { return errorStatus }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        guard child.terminationStatus == 0,
              let status = try? JSONDecoder().decode([String: String].self, from: data) else { return errorStatus }
        return status
    }
    static func run(_ command: Command) -> Bool {
        execute(command) != nil
    }
    static func checkCodexApproval() -> CodexApprovalScope {
        guard let result = execute(.checkCodexApproval) else { return .unavailable }
        return CodexApprovalScope(response: result)
    }
    private static func execute(_ command: Command) -> Data? {
        guard verify() else { return nil }
        let child = Process()
        let output = command == .checkCodexApproval ? Pipe() : nil
        child.executableURL = interpreter
        child.arguments = ["-IB", file("switch_bridge.py").path, command.argument]
        child.standardInput = FileHandle.nullDevice
        if let output { child.standardOutput = output }
        else { child.standardOutput = FileHandle.nullDevice }
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { return nil }
        let data = output?.fileHandleForReading.readDataToEndOfFile() ?? Data()
        child.waitUntilExit()
        return child.terminationReason == .exit && child.terminationStatus == 0 ? data : nil
    }
}
