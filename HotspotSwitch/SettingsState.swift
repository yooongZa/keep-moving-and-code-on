import Foundation
import ServiceManagement

enum SettingsPage: Int, CaseIterable, Identifiable {
    case power, hotspot, remote
    var id: Int { rawValue }
    var name: String {
        switch self {
        case .power: return L("Keep Awake")
        case .hotspot: return L("Hotspot")
        case .remote: return L("Remote Display")
        }
    }
    var symbol: String {
        switch self {
        case .power: return "bolt.fill"
        case .hotspot: return "personalhotspot"
        case .remote: return "display"
        }
    }
}

enum SettingsAction: Equatable {
    case power, finish, automatic(Bool), workOnly(Bool), wifiMenu(Bool), remote(Bool)
    case manual(ManualMode), provider(WorkProvider, Bool), grace(Int)
    case launchAtLogin(Bool)
    case location, check, login, log, keepOnAC(Bool), editPhone(Bool), remember(WiFi), forget
    case welcome(Set<WorkProvider>, Bool), finishGuide(Bool), skipSetup, remove, updateService, updateApp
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

struct PowerHeader {
    enum Style { case ready, active, timer, grace, paused, safety, attention, pending }
    let style: Style
    let title: String
    let detail: String

    init(_ style: Style, _ title: String, _ detail: String) {
        self.style = style
        self.title = title
        self.detail = detail
    }

    static func duration(_ minutes: Int) -> String {
        switch minutes {
        case 60, 120: return L("{0} hr", "\(minutes / 60)")
        default: return L("{0} min", "\(minutes)")
        }
    }
}

// Read-only presentation. Selecting a page never changes the radio or a power request.
struct SettingsState: Equatable {
    var power: PowerSnapshot
    var powerSource: String
    var busy = false
    var installing = false
    var missingProviders: Set<WorkProvider> = []
    func detects(_ tool: WorkProvider) -> Bool {
        power.hook == .integrated && !missingProviders.contains(tool) && !power.disabledProviders.contains(tool)
    }
    var hookStatus: [String:String] = [:]
    var upgrades: Set<WorkProvider> {
        Set(WorkProvider.allCases.filter {
            hookStatus[$0.rawValue] == "upgrade" && !power.disabledProviders.contains($0)
        })
    }
    func detectionStatus(_ tool: WorkProvider) -> String {
        switch hookStatus[tool.rawValue] {
        case "upgrade": return L("Update hooks")
        case "partial": return L("Reconnect")
        case "disabled": return L("Disabled in tool")
        case "conflict", "error": return L("Check settings")
        default: break
        }
        guard detects(tool) else { return L("Not connected") }
        switch power.checks[tool.rawValue] {
        case "verified": return L("Start and end verified")
        case "started": return L("Start received")
        default: return L("Registered")
        }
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
    var virtualName: String?
    var resolution: String?
    var currentLink: Link = .unavailable
    var loginItem: LoginItem = .disabled

    var hotspot: WiFi?
    var editingPhone = false
    var savingPhone = false
    var phoneError: String?
    var lidSensorReady = true
    var keepOnAC = true
    var updateAvailable = false
    var serviceUpdate = false
    var connectedToPhone: Bool { hotspot != nil && currentLink.network == hotspot }
    var candidate: WiFi? {
        guard allowed, let wifi = currentLink.network, wifi.canRemember, wifi != hotspot else { return nil }
        return wifi
    }
    var powerOn: Bool { !power.paused && power.service == "active" && power.disabled == true }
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
        if power.hook == .original { return PowerHeader(.attention, L("Switch power service"), power.status) }
        if power.paused { return PowerHeader(.paused, L("Keep Awake paused"), L("Resume in Keep Awake settings.")) }

        if powerOn {
            if power.manualSeconds != 0 {
                let remaining = PowerHeader.duration((power.manualSeconds + 59) / 60)
                return PowerHeader(.timer, L("Keeping Mac awake"), power.manualSeconds < 0
                    ? L("Your Mac stays awake until you stop the timer.") : L("{0} left on the timer.", remaining))
            }
            if power.lidClosed == true {
                // Power alone can keep a closed laptop awake even after grace ends.
                if (keepOnAC && power.externalPowerConnected == true) {
                    return PowerHeader(.active, L("Ready to work"), L("Your Mac stays awake while plugged in."))
                }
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
            if power.disabled == true {
                return PowerHeader(.attention, L("Check sleep settings"), L("Another setting is keeping this Mac awake."))
            }
            guard power.lidClosed != nil, power.disabled != nil else {
                return PowerHeader(.attention, L("Check power status"), L("Lid and sleep status are unavailable."))
            }
            if power.manualSeconds != 0 {
                return PowerHeader(.pending, L("Preparing Keep Awake"), L("Checking the manual timer."))
            }
            if power.lidClosed == true {
                if power.active > 0 || (keepOnAC && power.externalPowerConnected == true) || power.seconds > 0 {
                    return PowerHeader(.attention, L("Check Keep Awake"), L("Open the lid and check Keep Awake settings."))
                }
                return PowerHeader(.paused, L("Sleep allowed"), L("No active tasks. Your Mac can sleep."))
            }
            if !lidSensorReady {
                return PowerHeader(.attention, L("Check lid sensor"),
                    L("Start a manual timer before closing the lid."))
            }
            if power.active > 0 { return PowerHeader(.ready, L("Ready to go"), L("Your tasks can continue with the lid closed.")) }
            if (keepOnAC && power.externalPowerConnected == true) {
                return PowerHeader(.ready, L("Ready to go"), L("Stays awake with the lid closed while plugged in."))
            }
            return PowerHeader(.ready, L("Ready to go"), L("No active tasks. Your Mac can sleep."))
        case "arming": return PowerHeader(.pending, L("Preparing Keep Awake"), power.status)
        case "preexisting": return PowerHeader(.attention, L("Check sleep settings"), power.status)
        default: return PowerHeader(.attention, L("Check power status"), power.status)
        }
    }

    var toolNames: String? {
        if power.active > 0 {
            let names = WorkProvider.allCases.filter { power.activeProviders.contains($0) }.map(\.name)
            return names.isEmpty ? L("Checking") : names.joined(separator: " · ")
        }
        if power.lidClosed == true && ((keepOnAC && power.externalPowerConnected == true) || power.seconds > 0) { return nil }
        return L("None")
    }

    var canFinish: Bool {
        power.hook == .integrated && !power.paused && power.workToken != nil && !busy && !installing
    }
    var canConfigure: Bool { power.hook == .integrated && !busy && !installing }
    var canStart: Bool {
        canConfigure && !power.acPaused && power.manualSeconds == 0 &&
            ["active", "arming", "idle", "expired"].contains(power.service)
    }
    var powerButton: String? {
        if busy || installing { return nil }
        if power.needsRepair { return L("Repair service…") }
        if power.hook == .integrated && power.service != "missing" { return power.paused ? L("Resume") : L("Pause…") }
        return power.action
    }

    private var networkNote: Note {
        guard case .connected = currentLink else { return note }
        // A manual change after registration can happen with no pending trip.
        if !connectedToPhone && [.phoneOnline, .phone, .restored, .missing, .scanError].contains(note) { return .ready }
        if connectedToPhone && [.ready, .home, .homeOnline, .wifiOnline].contains(note) { return .phone }
        return note
    }
    var networkTitle: String {
        if hotspot == nil { return L("Set up hotspot") }
        if !automatic { return L("Auto-switching paused") }
        if !allowed { return L("Allow location access") }
        switch networkNote {
        case .switching, .retrying: return L("Connecting to hotspot")
        case .phone, .phoneOnline, .missing, .scanError, .restored: return L("Using hotspot")
        case .home, .homeOnline, .wifiOnline: return L("Wi-Fi connected")
        case .testing: return L("Checking internet")
        case .check: return L("Checking Wi-Fi")
        case .disabled: return L("Wi-Fi off")
        case .manual, .lost, .unknown, .permission, .unverified, .power: return L("Check connection")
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
    var returnHint: String {
        L("When you plug in, macOS can join a saved Wi-Fi network nearby. If it can’t get online, the app returns to your hotspot.")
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
        if let name = virtualName { return name }
        return power.lidClosed == false ? L("Virtual display on standby") : L("Check display status")
    }
    var menuRemote: String? {
        guard remoteEnabled, power.lidClosed == true, virtualName != nil else { return nil }
        return L("Virtual display active")
    }
}
