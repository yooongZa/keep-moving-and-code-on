import Foundation

// The policy is independent of Wi-Fi, the remote client's process name and the user's credentials.
struct RemoteScreenPlan {
    // With no physical screen macOS publishes its own "unkn"/"virt" placeholder.
    // That specific pair is not a monitor or an app-provided remote desktop.
    static func isPlaceholder(vendor: UInt32, model: UInt32) -> Bool {
        vendor == 0x756e6b6e && model == 0x76697274
    }
    static func occupied(builtIn: Bool, active: Bool, vendor: UInt32, model: UInt32) -> Bool {
        builtIn ? active : !isPlaceholder(vendor: vendor, model: model)
    }
    struct Sample {
        var enabled = true
        var closed: Bool? = nil
        var suspended = false
        var owner = true
        var safeTemperature = true
        var battery: Int? = nil
        var diskCompatible = true
        var supported = true
        var displaysKnown = true
        var otherDisplay = false
        var ownedID: UInt32?
        var borrowedID: UInt32?
        var visible = false
        var main = false
        var awake = false
        var protectedWork = false
        var poweredProtection = false
        var locked = false
    }
    enum Step: Equatable {
        case release(String), settle, create, hold(lit: Bool, wake: Bool)
    }
    private var eligibleSince: TimeInterval?
    private var seenID: UInt32?
    private var foundAt: TimeInterval = 0
    private var didPulse = false
    private var wasLit = false
    private var retryAfter: TimeInterval = 0
    private(set) var failures = 0

    mutating func failed(at now: TimeInterval) {
        failures += 1
        retryAfter = now + (failures == 1 ? 15 : 120)
    }
    private mutating func release(_ reason: String) -> Step {
        eligibleSince = nil
        seenID = nil
        return .release(reason)
    }
    mutating func next(_ s: Sample, now: TimeInterval) -> Step {
        if !s.enabled || s.closed == false {
            self = Self()
            return .release(s.enabled ? "덮개를 닫으면 준비합니다." : "가상 화면 꺼짐")
        }
        guard s.closed == true, !s.suspended, s.owner else { return release("사용자 화면 대기 중") }
        guard s.safeTemperature else { return release("발열로 가상 화면 중지") }
        guard let battery = s.battery, (20...100).contains(battery) else { return release("배터리 상태로 가상 화면 중지") }
        guard s.diskCompatible else { return release("DiskOUT 충돌 방지로 가상 화면 보류") }
        guard s.supported else { return release("이 macOS에서 가상 화면을 지원하지 않습니다.") }
        guard s.displaysKnown else {
            // Never create a second display or tear down a working one on a transient query error.
            eligibleSince = nil
            return s.ownedID == nil ? .settle : .hold(lit: false, wake: false)
        }
        guard !s.otherDisplay else { return release("이미 연결된 화면 사용 중") }
        // If another host supplies a remote desktop, drop only our own screen.
        if s.borrowedID != nil && (s.ownedID != nil || !s.poweredProtection) {
            return release("이미 연결된 화면 사용 중")
        }
        guard let id = s.ownedID ?? s.borrowedID else {
            seenID = nil
            if eligibleSince == nil { eligibleSince = now }
            if now < retryAfter { return .release("가상 화면 재시도 대기 중") }
            // Let clamshell, monitor hot-plug and other virtual display providers settle.
            return now - (eligibleSince ?? now) >= 3 ? .create : .settle
        }
        if id != seenID {
            seenID = id
            foundAt = now
            didPulse = false
            wasLit = false
        }
        if !s.visible && now - foundAt >= 8 {
            failed(at: now)
            return release("가상 화면 연결 확인 실패")
        }
        if s.visible && s.awake && s.main { failures = 0; retryAfter = 0 }
        // Never keep an unlocked desktop lit. Do not repeatedly wake a screen put to sleep by the user.
        let protected = s.protectedWork || s.poweredProtection
        let lit = s.visible && protected && s.locked
        if !lit { didPulse = false }
        if lit && !wasLit { foundAt = now }
        wasLit = lit
        let wake = lit && !didPulse && (!s.awake || !s.main) && now - foundAt >= 1
        if wake || (lit && s.awake && s.main) { didPulse = true }
        return .hold(lit: lit, wake: wake)
    }
}
