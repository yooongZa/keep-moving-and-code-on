import Foundation

extension PowerSnapshot {
    // A grace timer keeps an existing task awake. It does not start a new trip.
    var canStartHotspotTrip: Bool { !protectionPaused && (active > 0 || manualSeconds != 0) }
}

enum Note: CaseIterable {
    case ready, switching, skipped, retrying, phoneOnline, homeOnline, wifiOnline, testing
    case unverified, phone, check, missing, scanError, home, restored, manual
    case lost, cancelled, changed, disabled, unknown, permission, power, paused

    var message: String {
        switch self {
        case .ready: return L("Ready to switch to your hotspot")
        case .switching: return L("Connecting to your hotspot.")
        case .skipped: return L("No active tasks. Staying on Wi-Fi.")
        case .retrying: return L("Reconnecting to your hotspot.")
        case .phoneOnline: return L("Hotspot connected · Internet verified")
        case .homeOnline: return L("Wi-Fi connected · Internet verified")
        case .wifiOnline: return L("Internet access verified on the current Wi-Fi network.")
        case .testing: return L("Checking internet access…")
        case .unverified: return L("Wi-Fi is connected, but internet access couldn’t be verified.")
        case .phone: return L("Connected to your hotspot.")
        case .check: return L("Looking for saved Wi-Fi networks nearby.")
        case .missing: return L("No saved Wi-Fi networks found. Staying on your hotspot.")
        case .scanError: return L("Couldn’t scan for Wi-Fi. Staying on your hotspot.")
        case .home: return L("Connected to Wi-Fi. Checking internet access…")
        case .restored: return L("Couldn’t use Wi-Fi. Back on your hotspot.")
        case .manual: return L("Select your hotspot from the Mac Wi-Fi menu.")
        case .lost: return L("Couldn’t verify the connection. Check the Wi-Fi menu.")
        case .cancelled: return L("Staying on the current network.")
        case .changed: return L("Staying on your current Wi-Fi. Automatic return canceled.")
        case .disabled: return L("Stopped switching because Wi-Fi is off.")
        case .unknown: return L("Couldn’t read the Wi-Fi name. Switching stopped.")
        case .permission: return L("Allow location access to read the Wi-Fi name.")
        case .power: return L("Couldn’t determine whether the charger is connected.")
        case .paused: return L("Automatic switching paused.")
        }
    }
}

// Network calls may block. Only the worker queue owns the plan or initiates
// associations. Re-sample power and the current link after every blocking step.
final class Controller {
    let radio: Radio
    private(set) var plan: SwitchPlan
    private(set) var pendingHome: WiFi?
    var record: (Trip?) -> Void = { _ in }
    var report: (Note) -> Void = { _ in }
    var enabled: () -> Bool = { true }
    var workOnly: () -> Bool = { false }
    var working: () -> Bool = { false }
    var lid: () -> Bool? = { nil }

    init(_ radio: Radio, hotspot: WiFi?, saved: Trip? = nil) {
        self.radio = radio
        plan = SwitchPlan(hotspot: hotspot, saved: saved)
    }

    func reset() { setHotspot(plan.hotspot) }

    func setHotspot(_ hotspot: WiFi?) {
        pendingHome = nil
        plan = SwitchPlan(hotspot: hotspot)
        record(nil)
    }

    // Only a completed, uninterrupted connection may survive the edit. Never
    // carry a pending join, loss retry, or return verification into a new mode.
    func suspendForEditing(on link: Link) {
        guard let target = plan.hotspot, let trip = plan.trip, trip.joined,
              trip.lostAt == nil, pendingHome == nil, link == .connected(target) else {
            reset()
            return
        }
        plan = SwitchPlan(hotspot: target, saved: trip)
    }

    // Ignore any late probe results once the destination changes.
    func cancelReturn() {
        guard pendingHome != nil else { return }
        endTrip()
    }

    private func endTrip() {
        pendingHome = nil
        plan.trip = nil
        record(nil)
    }

    func finishReturn(_ network: WiFi, online: Bool) {
        guard let hotspot = plan.hotspot, pendingHome == network else { return }
        let live = radio.link
        guard enabled(), radio.power == true, live == .connected(network) || live == .disconnected else {
            cancelReturn()
            if enabled() { report(.changed) }
            return
        }
        if online && live == .connected(network) {
            cancelReturn()
            report(.homeOnline)
            return
        }
        restore(hotspot, from: live)
    }

    private func restore(_ hotspot: WiFi, from expected: Link) {
        pendingHome = nil
        guard enabled(), radio.power == true, radio.link == expected else { endTrip(); return }
        let result = radio.join(hotspot, from: expected, powered: true)
        guard enabled() else { endTrip(); return }
        if result.network == hotspot {
            report(.restored)
        } else {
            endTrip()
            if result.network == nil { report(.lost) }
            else { report(result == expected ? .unverified : .changed) }
        }
    }

    private func stopChecking(_ hotspot: WiFi) {
        guard enabled() else { return }
        switch radio.link {
        case .connected(hotspot): report(.phone)
        case .connected: endTrip(); report(.changed)
        case .off: endTrip(); report(.disabled)
        case .unavailable: report(.unknown)
        case .disconnected: report(.lost)
        }
    }

    private func checkNearbyWiFi(from hotspot: WiFi) {
        report(.check)
        let saved: [WiFi]
        do { saved = try radio.nearbySavedNetworks(excluding: hotspot) }
        catch {
            if enabled(), radio.power == true, radio.link == .connected(hotspot) { report(.scanError) }
            else { stopChecking(hotspot) }
            return
        }
        // Any change before the app releases the hotspot belongs to the user
        // or the system. Never roll it back, even if it appears in the scan.
        guard enabled(), radio.power == true, radio.link == .connected(hotspot) else {
            stopChecking(hotspot)
            return
        }
        guard !saved.isEmpty else { report(.missing); return }
        guard let result = radio.allowAutoJoin(from: hotspot),
              enabled(), radio.power == true, result == radio.link else {
            stopChecking(hotspot)
            return
        }
        switch result {
        case .connected(hotspot):
            report(.restored)
        case .connected(let network) where saved.contains(network):
            pendingHome = network
            report(.home)
        case .disconnected:
            restore(hotspot, from: .disconnected)
        case .connected, .off, .unavailable:
            stopChecking(hotspot)
        }
    }

    func update(now: TimeInterval = Date().timeIntervalSince1970) {
        guard let hotspot = plan.hotspot, enabled() else { return }
        guard let ac = radio.power else { cancelReturn(); report(.power); return }
        if let pendingHome {
            let live = radio.link
            if ac && live == .connected(pendingHome) { return }
            if ac && live == .disconnected {
                restore(hotspot, from: .disconnected)
                return
            }
            cancelReturn()
            report(.changed)
        }
        let closed = lid()
        if plan.plugged == ac && plan.trip == nil && !plan.waitingForWork && plan.closed == closed &&
            (ac || closed == true) { return }
        let previous = plan.trip
        let started = !ac && (plan.waitingForWork || plan.plugged == true || (closed == true && plan.closed == false))
        let action = plan.observe(plugged: ac, link: radio.link, now: now, lid: closed,
                                  working: started && working(), workOnly: workOnly())
        if previous != plan.trip { record(plan.trip) }
        switch action {
        case .idle, .wait: break
        case .skipped: report(.skipped)
        case .disabled: report(.disabled)
        case .unknown: report(.unknown)
        case .changed: report(.changed)
        case .cancelled: report(.cancelled)
        case .connected: report(.phone)
        case .reconnect:
            guard enabled(), radio.link == .disconnected, radio.power == ac else { return }
            report(.retrying)
            let recovered = radio.join(hotspot, from: .disconnected, powered: ac)
            guard enabled() else { return }
            if recovered.network != nil { update(now: now) }
            else if plan.trip?.retryAt == nil { report(.lost) }
        case .switchToPhone(let source):
            let live = radio.link
            guard enabled(), radio.power == false,
                  live == .disconnected || (live.network != nil && live.network == source)
            else { return }
            report(.switching)
            var result = radio.join(hotspot, from: live, powered: false)
            if result == .disconnected, let source, enabled(),
               (try? radio.visible(source)) == true, enabled(), radio.link == .disconnected, let powered = radio.power {
                result = radio.join(source, from: .disconnected, powered: powered)
            }
            guard enabled() else { return }
            if result.network == hotspot {
                update(now: now)
            } else if result == .disconnected && plan.trip?.retryAt != nil {
                report(.retrying)
            } else if radio.power != true {
                report(.manual)
            }
        case .check:
            checkNearbyWiFi(from: hotspot)
        }
    }

    // A new event during a join is handled immediately, even if the IOKit
    // notification arrived before the network call completed.
    var nextDelay: TimeInterval {
        if plan.waitingForWork { return 0.5 }
        guard let t = plan.trip else { return 15 }
        let now = Date().timeIntervalSince1970
        if !t.requested && !t.joined { return max(0.05, t.departed + 0.66 - now) }
        if let retry = t.retryAt, retry > now { return min(2, retry - now) }
        if !t.joined { return 2 }
        return 12
    }
}
