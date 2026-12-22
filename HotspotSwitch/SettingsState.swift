import Foundation
import ServiceManagement

// Wake recovery and user commands are independent. Waking again should not
// replay a failed command or hide a tracking issue that is still unresolved.
struct PowerNotices {
    private var trackingError: String?
    private var lastFailureBanner: String?
    var commandNote: String?
    var message: String? { commandNote ?? trackingError }

    mutating func trackingResult(_ succeeded: Bool) -> String? {
        if succeeded { trackingError = nil; return nil }
        guard trackingError == nil else { return nil }
        trackingError = L("Open the lid and check task detection settings.")
        return trackingError
    }

    mutating func commandSucceeded() {
        lastFailureBanner = nil
        commandNote = nil
    }

    mutating func record(_ text: String, failure: Bool, visibleInSettings: Bool) -> Bool {
        commandNote = text
        guard failure, !visibleInSettings, text != lastFailureBanner else { return false }
        lastFailureBanner = text
        return true
    }
}

enum SettingsPage: Int, CaseIterable, Identifiable {
    case power, detection, hotspot, remote
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .power: return L("Prevent sleep")
        case .detection: return L("Automatic task detection")
        case .hotspot: return L("iPhone hotspot")
        case .remote: return L("Remote display")
        }
    }
    var symbol: String {
        switch self {
        case .power: return "laptopcomputer"
        case .detection: return "chevron.left.forwardslash.chevron.right"
        case .hotspot: return "personalhotspot"
        case .remote: return "display"
        }
    }
}

enum SettingsAction: Equatable {
    case power, finish, automatic(Bool), workOnly(Bool), wifiMenu(Bool), remote(Bool)
    case manual(ManualMode), provider(WorkProvider, Bool), grace(Int)
    case unplugEnabled(Bool), unplugMinutes(Int)
    case launchAtLogin(Bool), refreshHooks
    case location, check, login, log, editPhone(Bool), remember(WiFi), forget
    case getStarted, welcome(Set<WorkProvider>), finishGuide(Bool), skipSetup, remove, updateService, updateApp
}

// The system owns this preference. Re-read it before applying a click because
// the user can also change it in System Settings while this window is open.
enum LoginItem: String {
    case enabled, disabled, needsApproval, notFound, unavailable

    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        case .notRegistered: self = .disabled
        case .requiresApproval: self = .needsApproval
        case .notFound: self = .notFound
        @unknown default: self = .unavailable
        }
    }

    enum Change { case register, unregister, openSettings, none }
    func change(to enabled: Bool) -> Change {
        switch self {
        case .enabled: return enabled ? .none : .unregister
        // A first launch can have no main-app record yet. A user-initiated
        // request can still register it. Only .enabled means the item is on.
        case .disabled, .notFound: return enabled ? .register : .none
        case .needsApproval: return enabled ? .openSettings : .unregister
        case .unavailable: return .openSettings
        }
    }
}

// The welcome example and the live menu use the same controls and duration labels.
// A choice belongs to the open app, never to the worker or an active lease.
enum TimerChoice: Equatable {
    case minutes(Int), unlimited
    static let presets = [15, 30, 60, 120]
    var custom: Int? {
        guard case .minutes(let value) = self, !Self.presets.contains(value) else { return nil }
        return value
    }
    var label: String {
        guard case .minutes(let value) = self else { return L("Unlimited") }
        if value < 60 { return PowerHeader.duration(value) }
        if value % 60 == 0 { return L("{0} hr", String(value / 60)) }
        return L("{0} hr {1} min", String(value / 60), String(value % 60))
    }
    var subtitle: String {
        self == .unlimited ? L("Switch on with no time limit") : L("Switch on for {0}", label)
    }
}

struct SleepTimer {
    let seconds: Int
    var afterUnplug = false
    var duration: TimeInterval?
    var fractionRemaining: Double? {
        guard seconds > 0, let duration, duration.isFinite, duration > 0 else { return nil }
        return min(1, Double(seconds) / duration)
    }
    var isOn: Bool { seconds != 0 }
    var title: String { L("Keep Awake timer") }
    static var displayHint: String { L("Display sleep and screen saver follow Mac settings.") }
    var remainingLabel: String {
        seconds < 0 ? L("Unlimited timer") : L("Timer · {0} min left", "\((seconds + 59) / 60)")
    }
    var subtitle: String {
        if seconds < 0 { return L("Running indefinitely") }
        guard seconds > 0 else { return TimerChoice.minutes(60).subtitle }
        let m = String(seconds / 60 % 60), s = String(format: "%02d", seconds % 60)
        if seconds < 3600 { return L("{0} min {1} sec left", m, s) }
        return L("{0} hr {1} min {2} sec left", String(seconds / 3600), m, s)
    }
    var clock: String? {
        guard seconds > 0 else { return nil }
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    var detail: String {
        if afterUnplug { return L("Unplugging started this timer. Reconnecting power stops it.") }
        return seconds < 0 ? L("Your Mac stays awake even with the lid closed until you turn this off.")
            : L("Your Mac stays awake for the time you choose, even with the lid closed.")
    }
}

struct PowerHeader {
    enum Style { case ready, active, timer, grace, paused, safety, attention, pending, external }
    let style: Style
    let title: String
    let detail: String
    let page: SettingsPage

    init(_ style: Style, _ title: String, _ detail: String, page: SettingsPage = .power) {
        self.style = style
        self.title = title
        self.detail = detail
        self.page = page
    }

    static func duration(_ minutes: Int) -> String {
        switch minutes {
        case 60, 120: return L("{0} hr", "\(minutes / 60)")
        default: return L("{0} min", "\(minutes)")
        }
    }
}

// Codex numbers hooks separately within each event. An ordinal is not an identifier.
enum CodexHook: String, CaseIterable {
    case before = "PreToolUse", after = "PostToolUse", session = "SessionEnd"
    case prompt = "UserPromptSubmit", stop = "Stop", interrupt = "Interrupt"

    var title: String {
        switch self {
        case .before: return L("Pre-tool use")
        case .after: return L("Post-tool use")
        case .session: return L("Session end")
        case .prompt: return L("User prompt submit")
        case .stop: return L("Stop response")
        case .interrupt: return L("Interrupt")
        }
    }
}

// Only the two desktop integrations that need no approval use this check.
enum TaskTrial {
    case waiting, running, verified, incomplete, unavailable
}

// Read-only presentation. Selecting a page never changes the radio or a power request.
struct SettingsState: Equatable {
    // A positive bulk recommendation is live UI state, never a saved preference.
    var codexScope: CodexApprovalScope?
    private var hasCodexRegistration: Bool {
        detects(.codex) && power.stateReadable && hookStatus["codex"] == "ready" &&
            power.codexHistory != "checking" && codexScope != .checking && codexScope != .unavailable
    }
    var approvedHookCount: Int {
        guard hasCodexRegistration else { return 0 }
        return CodexHook.allCases.filter { power.codexHookChecks[$0.rawValue] == "trusted" }.count
    }
    var codexApproved: Bool {
        power.codexTrust == "trusted" && approvedHookCount == CodexHook.allCases.count
    }
    var suggestTrustAll: Bool {
        guard codexScope == .exclusive, hasCodexRegistration, power.codexTrust == "review",
              power.codexHookChecks.count == CodexHook.allCases.count,
              approvedHookCount < CodexHook.allCases.count else { return false }
        return CodexHook.allCases.allSatisfy {
            ["trusted", "review"].contains(power.codexHookChecks[$0.rawValue])
        }
    }
    func codexApproval(_ event: CodexHook) -> String {
        guard hasCodexRegistration else { return L("Review") }
        switch power.codexHookChecks[event.rawValue] {
        case "trusted": return L("Trusted")
        case "review": return L("Approval required")
        case "disabled": return L("Disabled in tool")
        default: return L("Review")
        }
    }
    static var codexHistoryNotice: String {
        L("This app adds commands to Codex Hooks. When you connect Codex or open this app, it checks local history once for ongoing tasks. It saves no task content.")
    }
    static var detectionPurpose: String {
        L("We check when tasks start and end so your Mac can stay awake while you work with the lid closed.")
    }
    static func hookSteps(_ tool: WorkProvider, trustAll: Bool = false) -> [String] {
        let verify = L("Run a short task in {0}, then look for “{1}” here.", tool.name, L("Start and end verified"))
        switch tool {
        case .codex:
            return [L("Open Codex Settings → Hooks → User configuration."),
                    trustAll ? L("If you see only this app’s six hooks, click Trust all.")
                             : L("Expand each hook. Click Trust only if it matches the command below."),
                    verify]
        case .claude:
            return [L("In Claude, open Code (</>) and start a new local session in a folder you trust."), verify]
        case .antigravity:
            return [L("Click + in the top right of the agent panel and choose a project."), verify]
        case .gemini:
            return []
        }
    }
    var power: PowerSnapshot
    var busy = false
    var installing = false
    var missingProviders: Set<WorkProvider> = []
    func detects(_ tool: WorkProvider) -> Bool {
        power.hook == .integrated && !missingProviders.contains(tool) && !power.disabledProviders.contains(tool)
    }
    var hookStatus: [String:String] = [:]
    func taskTrial(_ tool: WorkProvider) -> TaskTrial? {
        guard tool == .claude || tool == .antigravity else { return nil }
        guard power.stateReadable, detects(tool), hookStatus[tool.rawValue] == "ready" else {
            return .unavailable
        }
        switch power.checks[tool.rawValue] {
        case "verified": return .verified
        case "started": return power.activeProviders.contains(tool) ? .running : .incomplete
        default: return .waiting
        }
    }
    var upgrades: Set<WorkProvider> {
        Set(WorkProvider.allCases.filter {
            hookStatus[$0.rawValue] == "upgrade" && !power.disabledProviders.contains($0)
        })
    }
    var guideTools: [WorkProvider] {
        WorkProvider.allCases.filter { tool in
            guard !power.disabledProviders.contains(tool) else { return false }
            if tool == .codex && (power.codexHistory != nil || power.codexTrust != nil) { return true }
            return detects(tool) || ["disabled", "partial", "upgrade"].contains(hookStatus[tool.rawValue])
        }
    }

    private func receivedSignal(_ tool: WorkProvider) -> Bool {
        ["started", "verified"].contains(power.checks[tool.rawValue])
    }

    private func needsCheck(_ tool: WorkProvider) -> Bool {
        guard detects(tool) else { return true }
        if let trial = taskTrial(tool) { return trial != .verified }
        if tool == .codex {
            if ["review", "disabled", "unknown"].contains(power.codexTrust) { return true }
            if let status = power.codexHistory, status != "ok" { return true }
        }
        if let status = hookStatus[tool.rawValue], status != "ready" { return true }
        return !receivedSignal(tool)
    }

    private var uncertainTasks: PowerHeader? {
        guard power.active == 0 else { return nil }
        if !power.stateReadable {
            return PowerHeader(.attention, L("Check task detection"),
                L("Can’t read task status. Keep the lid open and check your settings."), page: .detection)
        }
        guard let tool = guideTools.first(where: needsCheck) else { return nil }
        if tool == .codex && power.codexHistory == "checking" &&
            !["review", "disabled"].contains(power.codexTrust) {
            return PowerHeader(.pending, L("Checking for active tasks"),
                L("Wait for Codex task detection before closing the lid."), page: .detection)
        }
        return PowerHeader(.attention, L("Check task detection"),
                           L("{0} · {1}. Use a timer before closing the lid.", tool.name, detectionStatus(tool)), page: .detection)
    }

    func detectionStatus(_ tool: WorkProvider) -> String {
        switch hookStatus[tool.rawValue] {
        case "upgrade": return L("Update hooks")
        case "partial": return L("Reconnect")
        case "disabled": return L("Disabled in tool")
        case "conflict", "error": return L("Check settings")
        default: break
        }
        guard detects(tool) else {
            return guideTools.contains(tool) ? L("Reconnect") : L("Not connected")
        }
        if let trial = taskTrial(tool) {
            switch trial {
            case .waiting: return L("Registered automatically")
            case .running: return L("Start received")
            case .verified: return L("Start and end verified")
            case .incomplete: return L("End not verified")
            case .unavailable: return power.stateReadable ? L("Checking") : L("Check settings")
            }
        }
        if tool == .codex {
            if codexScope == .checking { return L("Checking") }
            switch power.codexTrust {
            case "review": return L("Approval required")
            case "disabled": return L("Disabled in tool")
            default: break
            }
            switch power.codexHistory {
            case "checking": return L("Checking")
            case "partial", "unavailable": return L("Check task recovery")
            default: break
            }
            // A persisted start/end pair can predate a change to hook permissions.
            if power.codexTrust == "unknown" { return L("Check approval") }
        }
        switch power.checks[tool.rawValue] {
        case "verified": return L("Start and end verified")
        case "started": return L("Start received")
        default: break
        }
        if tool == .codex && codexApproved { return L("Approval complete") }
        return L("Registered")
    }
    var message: String?
    var note: Note = .ready
    var allowed = true
    var automatic = true
    var workOnly = false
    var wifiMenu = false
    var accessibility = false
    var remoteEnabled = true
    var remoteStatus = ""
    var remoteDisplay: RemoteDisplayState = .standby
    var virtualName: String?
    var resolution: String?
    var currentLink: Link = .unavailable
    var loginItem: LoginItem = .disabled

    var hotspot: WiFi?
    var editingPhone = false
    var savingPhone = false
    var phoneError: String?
    var lidSensorReady = true
    var updateAvailable = false
    var updateDelay: String?
    var serviceUpdate = false
    var connectedToPhone: Bool { hotspot != nil && currentLink.network == hotspot }
    var registrationNetwork: String {
        guard allowed else { return L("Allow location access") }
        switch currentLink {
        case .off: return L("Wi-Fi off")
        case .disconnected: return L("Not connected")
        case .connected(let wifi): if let name = wifi.name { return name }
        case .unavailable: break
        }
        return L("Can’t read the Wi-Fi name")
    }
    var candidate: WiFi? {
        guard allowed, let wifi = currentLink.network, wifi.canRemember, wifi != hotspot else { return nil }
        return wifi
    }
    var powerOn: Bool {
        power.idleProtectionActive || (!power.paused && power.service == "active" && power.disabled == true)
    }
    var powerTitle: String { header.title }
    var powerDetail: String { header.detail }

    // A job signal is not proof that this app is keeping the Mac awake.
    var header: PowerHeader {
        switch power.service {
        case "thermal": return PowerHeader(.safety, L("Keep Awake unavailable"), L("Keep Awake stopped due to high temperature."))
        case "low-battery": return PowerHeader(.safety, L("Keep Awake unavailable"), L("Battery is below 20%."))
        case "battery-unknown": return PowerHeader(.safety, L("Keep Awake unavailable"), L("Battery status is unavailable."))
        default: break
        }
        if installing { return PowerHeader(.pending, L("Waiting for installation"), L("Leave the lid open until installation finishes.")) }
        if busy { return PowerHeader(.pending, L("Checking settings"), L("Confirming your changes.")) }
        if power.hook == .changed { return PowerHeader(.attention, L("Check integrations"), power.status) }
        if power.service == "missing" { return PowerHeader(.attention, L("Set up power service"), power.status) }
        if offersRepair {
            return PowerHeader(.attention, L("Can’t start Keep Awake"), canRepair
                ? L("Set up Keep Awake again.")
                : L("Open the lid and try again after your tasks and Keep Awake sessions end."))
        }
        if power.hook == .original { return PowerHeader(.attention, L("Switch power service"), power.status) }
        if power.paused { return PowerHeader(.paused, L("Keep Awake paused"), L("Resume in “{0}” settings.", SettingsPage.power.name)) }

        if power.idleProtectionActive && !timerSet {
            if !lidSensorReady {
                return PowerHeader(.attention, L("Check lid sensor"), L("Start a manual timer before closing the lid."))
            }
            return PowerHeader(.active, L("Keeping Mac awake"), L("Detected tasks are keeping your Mac awake."))
        }
        if power.service == "active" && power.disabled == true {
            if timer.afterUnplug {
                return PowerHeader(.timer, L("Stay awake after unplugging"), timer.subtitle)
            }
            if power.manualSeconds != 0 {
                let remaining = PowerHeader.duration((power.manualSeconds + 59) / 60)
                return PowerHeader(.timer, L("Keeping Mac awake"), power.manualSeconds < 0
                    ? L("Your Mac stays awake until you stop the timer.") : L("{0} left on the timer.", remaining))
            }
            if power.lidClosed == true {
                if power.active > 0 {
                    return PowerHeader(.active, L("Working on the go"), power.graceMinutes == 0
                        ? L("Your Mac can sleep when the task ends.")
                        : L("Stays awake for {0} after the task ends.", PowerHeader.duration(power.graceMinutes)))
                }
                if power.seconds > 0 {
                    return PowerHeader(.grace, L("Task complete"), L("Your Mac can sleep in {0} min.", "\((power.seconds + 59) / 60)"))
                }
            }
            return PowerHeader(.pending, L("Keeping Mac awake"), L("Checking lid and power status."))
        }

        switch power.service {
        case "idle", "expired":
            guard power.lidClosed != nil, power.disabled != nil else {
                return PowerHeader(.attention, L("Check power status"), L("Lid and sleep status are unavailable."))
            }
            if power.disabled == true {
                // The helper publishes its status separately from the Mac sleep setting.
                // Do not attribute a pending request to another app.
                if timerSet || (power.lidClosed == true && power.working) {
                    return PowerHeader(.pending, L("Checking Keep Awake"), L("Checking your Mac’s sleep settings."))
                }
                return PowerHeader(.external, L("Keeping Mac awake"), L("Sleep prevention is already on for this Mac."))
            }
            if timerSet {
                return PowerHeader(.pending, L("Preparing Keep Awake"), L("Checking the timer."))
            }
            if power.lidClosed == true {
                if power.active > 0 || power.seconds > 0 {
                    return PowerHeader(.attention, L("Check Keep Awake"), L("Open the lid and check “{0}” settings.", SettingsPage.power.name))
                }
                return uncertainTasks ?? PowerHeader(.paused, L("Sleep allowed"), L("No active tasks. Your Mac can sleep."))
            }
            if !lidSensorReady {
                return PowerHeader(.attention, L("Check lid sensor"),
                    L("Start a manual timer before closing the lid."))
            }
            if power.canProtectIdleTask && power.idleSleepPrevented == false {
                return PowerHeader(.attention, L("Check Keep Awake"), L("Automatic protection failed. Use the switch to prevent sleep."))
            }
            if power.active > 0 { return PowerHeader(.ready, L("Ready to go"), L("Your tasks can continue with the lid closed.")) }
            return uncertainTasks ?? PowerHeader(.ready, L("Ready to go"), L("No active tasks. Your Mac can sleep."))
        case "arming": return PowerHeader(.pending, L("Preparing Keep Awake"), power.status)
        case "preexisting":
            return power.disabled == true ? PowerHeader(.external, L("Keeping Mac awake"), power.status)
                : PowerHeader(.attention, L("Check power status"), power.status)
        default: return PowerHeader(.attention, L("Check power status"), power.status)
        }
    }

    var toolNames: String? {
        if power.active > 0 {
            let names = WorkProvider.allCases.filter { power.activeProviders.contains($0) }.map(\.name)
            return names.isEmpty ? L("Checking") : names.joined(separator: " · ")
        }
        if power.lidClosed == true && power.seconds > 0 { return nil }
        if let status = uncertainTasks { return status.style == .pending ? L("Checking") : L("Needs attention") }
        return L("None")
    }

    var canFinish: Bool {
        power.hook == .integrated && !power.paused && power.workToken != nil && !busy && !installing
    }
    var canConfigure: Bool { power.hook == .integrated && !busy && !installing }
    // Another setting can keep sleep disabled after a timer stops. Accept a
    // manual timer without claiming that setting or enabling automatic actions.
    private var manualTimerReady: Bool {
        power.serviceReady || (power.service == "preexisting" && power.disabled == true && power.stateReadable)
    }
    var canStart: Bool {
        canConfigure && manualTimerReady && !power.protectionPaused && !timerSet
    }

    var canChooseDuration: Bool { canStart }
    var timerSet: Bool { timer.isOn }
    var hasInactiveTimer: Bool { timerSet && header.style != .timer }
    var timer: SleepTimer {
        if power.manualSeconds == 0 && power.unplugSeconds > 0 {
            return SleepTimer(seconds: power.unplugSeconds, afterUnplug: true, duration: power.timerDuration)
        }
        return SleepTimer(seconds: power.manualSeconds, duration: power.timerDuration)
    }

    var unplugHint: String {
        timer.afterUnplug ? L("Changes apply the next time you unplug.")
            : L("No new timer starts if sleep is already prevented.")
    }

    // Check live state again when handling a click. A timer may have expired
    // while the menu was open or while a different command was running.
    func allowsManual(_ mode: ManualMode, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        switch mode {
        case .stop: return canConfigure && timerSet
        case .extend: return canStart && power.expiring(at: now) != nil
        case .add30, .add60:
            return canConfigure && manualTimerReady && !power.protectionPaused &&
                (1..<86400).contains(power.manualSeconds)
        case .timed(let minutes): return canChooseDuration && (1...1440).contains(minutes)
        case .unlimited: return canChooseDuration
        }
    }

    // The one-hour preset also covers expiring tasks, without inserting
    // another panel into the menu when the timer starts or stops.
    func preset(_ minutes: Int, now: TimeInterval = Date().timeIntervalSince1970) -> ManualMode {
        minutes == 60 && allowsManual(.extend, now: now) ? .extend : .timed(minutes)
    }

    var detectionBadge: String? {
        if let warning = uncertainTasks, power.seconds == 0 {
            return warning.style == .pending ? L("Checking") : L("Needs attention")
        }
        guard canDescribeDetection, power.active > 0 || !guideTools.isEmpty else { return nil }
        return detectionDetail
    }

    private var canDescribeDetection: Bool {
        // A live service can still be idle, starting up or out of sync with
        // the actual sleep setting. Never contradict the power warning.
        switch header.style {
        case .attention, .pending, .safety, .external: return false
        case .ready, .active, .timer, .grace, .paused:
            return !power.protectionPaused && lidSensorReady &&
                !(power.canProtectIdleTask && power.idleSleepPrevented == false) &&
                !(power.active == 0 && power.seconds > 0)
        }
    }

    var detectionHint: String {
        if let warning = uncertainTasks, power.seconds == 0 { return warning.detail }
        guard canDescribeDetection else { return detectionDetail }
        if let minutes = power.expiring(at: Date().timeIntervalSince1970) {
            return L("Detection ends in {0} min without activity.", "\(minutes)")
        }
        if guideTools.isEmpty && power.active == 0 {
            return L("Set up task detection to keep your Mac awake during tasks.")
        }
        return L("Your Mac stays awake during tasks.")
    }

    var detectionDetail: String {
        if power.active > 0, let tools = toolNames { return L("{0} · {1} active", tools, "\(power.active)") }
        if power.lidClosed == true && power.seconds > 0 && !power.protectionPaused {
            return L("After task · {0} min left", "\((power.seconds + 59) / 60)")
        }
        if let warning = uncertainTasks { return warning.title }
        if guideTools.isEmpty { return L("Connect Codex, Claude Code and more") }
        let connected = guideTools.map(\.name).joined(separator: " · ")
        return connected + " · " + L("Waiting for tasks")
    }
    var offersRepair: Bool {
        power.hook != .changed && (power.needsRepair || power.service == "error")
    }
    var canRepair: Bool {
        offersRepair && !busy && !installing && !savingPhone && power.canMaintain
    }
    var powerButton: String? {
        if busy || installing { return nil }
        if offersRepair { return L("Repair service…") }
        if header.style == .external { return nil }
        if power.hook == .integrated && power.service != "missing" { return power.paused ? L("Resume") : L("Pause…") }
        return power.action
    }

    private var networkNote: Note {
        if currentLink == .off { return .disabled }
        guard case .connected = currentLink else { return note }
        // A manual change after registration can happen with no pending trip.
        if [.disabled, .skipped, .manual, .lost, .unknown].contains(note) {
            return connectedToPhone ? .phone : .ready
        }
        if !connectedToPhone && [.phoneOnline, .phone].contains(note) { return .ready }
        if connectedToPhone && [.ready, .home, .homeOnline, .wifiOnline].contains(note) { return .phone }
        return note
    }
    var networkTitle: String {
        if hotspot == nil { return L("Set up hotspot") }
        if !automatic { return L("Auto-switching paused") }
        if !allowed { return L("Allow location access") }
        switch networkNote {
        case .switching, .retrying: return L("Connecting to hotspot")
        case .phone, .phoneOnline: return L("Using hotspot")
        case .home, .homeOnline, .wifiOnline: return L("Wi-Fi connected")
        case .testing: return L("Checking internet")
        case .disabled: return L("Wi-Fi off")
        case .manual, .lost, .unknown, .permission, .unverified: return L("Check connection")
        case .paused: return L("Paused")
        default: return L("Ready to switch")
        }
    }
    var networkDetail: String? {
        if !allowed { return L("Allow location access to read the Wi-Fi name.") }
        guard automatic else { return nil }
        switch networkNote {
        case .ready, .testing, .paused: return nil
        default: return networkNote.message
        }
    }
    var hotspotHint: String {
        L("If your Mac loses Wi-Fi, it tries to join your iPhone hotspot. If you or macOS join another network, your Mac stays on it.")
    }
    var menuNetwork: String {
        if hotspot == nil { return L("Set Up Hotspot…") }
        if currentLink == .off { return L("Wi-Fi off") }
        if automatic && allowed && [.switching, .retrying, .unverified].contains(note) { return networkTitle }
        switch currentLink {
        case .connected(let wifi): return wifi == hotspot ? L("{0} hotspot", wifi.name ?? "iPhone") : "Wi-Fi"
        case .disconnected: return L("Not connected")
        case .off, .unavailable: return networkTitle
        }
    }
    var remoteTitle: String {
        if !remoteEnabled { return L("Virtual display off") }
        switch remoteDisplay {
        case .standby: return L("Virtual display on standby")
        case .preparing: return L("Connecting virtual display")
        case .keepingAwake: return L("Keeping virtual display awake")
        case .ready: return L("Virtual display connected")
        case .asleep: return L("Virtual display asleep")
        case .unavailable: return L("Check display status")
        case .otherDisplay: return virtualName ?? L("Using the connected display")
        }
    }
    var remoteDetail: String? {
        guard remoteEnabled else { return L("This app won’t create a virtual display.") }
        if remoteDisplay == .asleep { return L("The app won’t wake the display automatically.") }
        if remoteDisplay == .ready { return L("The virtual display can sleep when idle.") }
        return remoteStatus.isEmpty || remoteTitle == remoteStatus ? nil : remoteStatus
    }
    var menuRemote: String? {
        guard remoteEnabled, power.lidClosed == true else { return nil }
        switch remoteDisplay {
        case .keepingAwake, .asleep, .ready: return remoteTitle
        case .otherDisplay: return virtualName == nil ? nil : L("Virtual display active")
        case .standby, .preparing, .unavailable: return nil
        }
    }
}
