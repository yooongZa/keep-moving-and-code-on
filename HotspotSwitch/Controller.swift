import Foundation

extension PowerSnapshot {
    // A grace timer keeps an existing task awake. It does not start a new trip.
    var canStartHotspotTrip: Bool { !acPaused && (active > 0 || manualSeconds != 0) }
}

enum Note: CaseIterable {
    case ready, switching, skipped, retrying, phoneOnline, homeOnline, wifiOnline, testing
    case unverified, phone, check, missing, scanError, home, restored, manual
    case lost, cancelled, changed, disabled, unknown, permission, power, paused

    var message: String {
        switch self {
        case .ready: return L("핫스팟 자동 전환 대기 중", "Ready to switch to your hotspot")
        case .switching: return L("핫스팟에 연결하는 중입니다.", "Connecting to your hotspot.")
        case .skipped: return L("진행 중인 작업이 없어 Wi-Fi를 유지합니다.", "No active tasks. Staying on Wi-Fi.")
        case .retrying: return L("핫스팟 연결이 끊겨 다시 연결하고 있습니다.", "Reconnecting to your hotspot.")
        case .phoneOnline: return L("핫스팟 연결 완료 · 인터넷 응답 확인", "Hotspot connected · Internet verified")
        case .homeOnline: return L("원래 Wi-Fi 복귀 완료 · 인터넷 응답 확인", "Back on your previous Wi-Fi · Internet verified")
        case .wifiOnline: return L("현재 Wi-Fi에서 인터넷 응답을 확인했습니다.", "Internet access verified on the current Wi-Fi network.")
        case .testing: return L("인터넷 연결 확인 중…", "Checking internet access…")
        case .unverified: return L("Wi-Fi에 연결했지만 인터넷 응답을 확인하지 못했습니다.", "Wi-Fi is connected, but internet access couldn’t be verified.")
        case .phone: return L("핫스팟에 연결했습니다.", "Connected to your hotspot.")
        case .check: return L("원래 Wi-Fi를 찾고 있습니다.", "Looking for your previous Wi-Fi network.")
        case .missing: return L("원래 Wi-Fi가 보이지 않아 핫스팟을 유지합니다.", "Previous Wi-Fi network not found. Staying on your hotspot.")
        case .scanError: return L("Wi-Fi를 확인하지 못해 핫스팟을 유지합니다.", "Couldn’t scan for Wi-Fi. Staying on your hotspot.")
        case .home: return L("원래 Wi-Fi에 다시 연결했습니다.", "Reconnected to your previous Wi-Fi network.")
        case .restored: return L("Wi-Fi 복귀에 실패해 핫스팟을 유지합니다.", "Couldn’t restore Wi-Fi. Back on your hotspot.")
        case .manual: return L("Mac의 Wi-Fi 메뉴에서 핫스팟을 선택해 주세요.", "Select your hotspot from the Mac Wi-Fi menu.")
        case .lost: return L("연결을 확인할 수 없습니다. Wi-Fi 메뉴를 확인해 주세요.", "Couldn’t verify the connection. Check the Wi-Fi menu.")
        case .cancelled: return L("핫스팟으로 전환하지 않고 현재 연결을 유지합니다.", "Staying on the current network.")
        case .changed: return L("현재 Wi-Fi를 유지하고 자동 복귀를 취소했습니다.", "Staying on your current Wi-Fi. Automatic return canceled.")
        case .disabled: return L("Wi-Fi가 꺼져 있어 전환을 중지했습니다.", "Stopped switching because Wi-Fi is off.")
        case .unknown: return L("Wi-Fi 이름을 확인할 수 없어 전환을 중지했습니다.", "Couldn’t read the Wi-Fi name. Switching stopped.")
        case .permission: return L("Wi-Fi 이름을 읽으려면 위치 서비스 허용이 필요합니다.", "Allow location access to read the Wi-Fi name.")
        case .power: return L("충전 케이블 상태를 읽을 수 없습니다.", "Couldn’t determine whether the charger is connected.")
        case .paused: return L("자동 전환을 일시 정지했습니다.", "Automatic switching paused.")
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

    // Editing the profile must not consume the original 30-minute deadline.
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

    // A Wi-Fi association alone does not confirm internet access. Keep the
    // original deadline until verification, and only fall back once per check.
    func cancelReturn() {
        guard pendingHome != nil else { return }
        pendingHome = nil
        plan.trip = nil
        record(nil)
    }

    func finishReturn(_ network: WiFi, online: Bool, now: TimeInterval = Date().timeIntervalSince1970) {
        guard let hotspot = plan.hotspot, pendingHome == network else { return }
        guard enabled(), radio.link.network == network, let trip = plan.trip,
              radio.power == trip.plugged else {
            cancelReturn()
            if enabled() { report(.changed) }
            return
        }
        if online {
            cancelReturn()
            report(.homeOnline)
            return
        }
        let result = radio.join(hotspot, from: .connected(network), powered: trip.plugged)
        guard enabled() else { cancelReturn(); return }
        if result.network == hotspot {
            pendingHome = nil
            if now >= trip.deadline { plan.trip?.checkedAtThirty = true }
            record(plan.trip)
            report(.restored)
        } else {
            cancelReturn()
            report(result.network == network ? .unverified : (result.network != nil ? .changed : .lost))
        }
    }

    func update(now: TimeInterval = Date().timeIntervalSince1970) {
        guard let hotspot = plan.hotspot, enabled() else { return }
        guard let ac = radio.power else { cancelReturn(); report(.power); return }
        if let pendingHome {
            if plan.plugged == ac && radio.link.network == pendingHome { return }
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
        case .check(let source):
            report(.check)
            let found: Bool
            do { found = try radio.visible(source) } catch { report(.scanError); return }
            guard enabled(), radio.link.network == hotspot else { return }
            guard found else { report(.missing); return }
            guard radio.power == ac else { return }
            var result = radio.join(source, from: .connected(hotspot), powered: ac)
            if result == .disconnected, enabled(), radio.link == .disconnected, let powered = radio.power {
                result = radio.join(hotspot, from: .disconnected, powered: powered)
            }
            guard enabled() else { return }
            if result.network == source {
                pendingHome = source
                report(.home)
            } else if result.network == hotspot {
                report(.restored)
            } else {
                report(.lost)
            }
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
        if !t.checkedAtThirty && t.deadline > now { return min(12, t.deadline - now) }
        return 12
    }
}
