import Foundation

extension PowerSnapshot {
    // A grace timer keeps an existing task awake. It does not start a new trip.
    var canStartHotspotTrip: Bool { !protectionPaused && (active > 0 || manualSeconds != 0) }
}

enum Note: CaseIterable {
    case ready, switching, skipped, retrying, phoneOnline, homeOnline, wifiOnline, testing
    case unverified, phone, home, manual
    case lost, disabled, unknown, permission, paused

    var message: String {
        switch self {
        case .ready: return L("Ready to switch to your hotspot")
        case .switching: return L("Connecting to your hotspot.")
        case .skipped: return L("No active tasks. Hotspot skipped.")
        case .retrying: return L("Reconnecting to your hotspot.")
        case .phoneOnline: return L("Hotspot connected · Internet verified")
        case .homeOnline: return L("Wi-Fi connected · Internet verified")
        case .wifiOnline: return L("Internet access verified on the current Wi-Fi network.")
        case .testing: return L("Checking internet access…")
        case .unverified: return L("Wi-Fi is connected, but internet access couldn’t be verified.")
        case .phone: return L("Connected to your hotspot.")
        case .home: return L("Connected to Wi-Fi. Checking internet access…")
        case .manual: return L("Select your hotspot from the Mac Wi-Fi menu.")
        case .lost: return L("Couldn’t verify the connection. Check the Wi-Fi menu.")
        case .disabled: return L("Stopped switching because Wi-Fi is off.")
        case .unknown: return L("Couldn’t read the Wi-Fi name. Switching stopped.")
        case .permission: return L("Allow location access to read the Wi-Fi name.")
        case .paused: return L("Automatic switching paused.")
        }
    }
}

// Network calls may block. Only the worker queue owns the plan or initiates
// associations. Re-sample the link after every blocking step.
final class Controller {
    let radio: Radio
    private(set) var plan: SwitchPlan
    var record: (Trip?) -> Void = { _ in }
    var report: (Note) -> Void = { _ in }
    var enabled: () -> Bool = { true }
    var workOnly: () -> Bool = { false }
    var working: () -> Bool = { false }

    init(_ radio: Radio, hotspot: WiFi?, saved: Trip? = nil) {
        self.radio = radio
        plan = SwitchPlan(hotspot: hotspot, saved: saved)
    }

    func reset() { setHotspot(plan.hotspot) }

    func setHotspot(_ hotspot: WiFi?) {
        plan = SwitchPlan(hotspot: hotspot)
        record(nil)
    }

    // Only a completed, uninterrupted connection may survive the edit. Never
    // carry a pending join or loss retry into a new mode.
    func suspendForEditing(on link: Link) {
        guard let target = plan.hotspot, let trip = plan.trip, trip.joined,
              trip.lostAt == nil, link == .connected(target) else {
            reset()
            return
        }
        plan = SwitchPlan(hotspot: target, saved: trip)
    }

    func update(now: TimeInterval = Date().timeIntervalSince1970) {
        guard let hotspot = plan.hotspot, enabled() else { return }
        let action = observe(radio.link, now: now)
        switch action {
        case .idle: break
        case .skipped: report(.skipped)
        case .disabled: report(.disabled)
        case .unknown: report(.unknown)
        case .home: report(.home)
        case .connected: report(.phone)
        case .reconnect, .switchToPhone:
            guard enabled(), radio.link == .disconnected else { return }
            report(action == .reconnect ? .retrying : .switching)
            var result = radio.join(hotspot)
            if case .switchToPhone(let source?) = action, result == .disconnected,
               enabled(), radio.link == .disconnected, (try? radio.visible(source)) == true,
               enabled(), radio.link == .disconnected {
                result = radio.join(source)
            }
            guard enabled() else { return }
            if result != .disconnected {
                // The radio may have changed again while the join completed.
                // Refresh once, without scheduling another join recursively.
                let live = radio.link
                guard live != .disconnected else { return }
                switch observe(live, now: now) {
                case .connected: report(.phone)
                case .home: report(.home)
                case .disabled: report(.disabled)
                case .unknown: report(.unknown)
                default: break
                }
            } else if plan.trip?.retryAt != nil {
                report(.retrying)
            } else {
                report(action == .reconnect ? .lost : .manual)
            }
        }
    }

    private func observe(_ link: Link, now: TimeInterval) -> Action {
        let previous = plan.trip
        let action = plan.observe(link: link, now: now, working: working, workOnly: workOnly())
        if previous != plan.trip { record(plan.trip) }
        return action
    }

    var nextDelay: TimeInterval {
        if plan.waitingForWork { return 0.5 }
        guard let t = plan.trip else { return 1 }
        let now = Date().timeIntervalSince1970
        if !t.requested && !t.joined { return min(1, max(0.05, t.departed + 1 - now)) }
        if let retry = t.retryAt, retry > now { return min(1, retry - now) }
        return 1
    }
}
