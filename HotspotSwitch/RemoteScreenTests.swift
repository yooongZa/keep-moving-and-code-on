import Foundation

@main
enum RemoteScreenTests {
    static func main() {
        typealias Plan = RemoteScreenPlan
        var checks = 0
        func check(_ ok: Bool, line: UInt = #line) {
            precondition(ok, "Remote screen check failed at line \(line)")
            checks += 1
        }
        func released(_ step: Plan.Step) -> Bool {
            if case .release = step { return true }
            return false
        }
        check(!Plan.occupied(builtIn: false, active: true, vendor: 1970170734, model: 1986622068))
        check(!Plan.occupied(builtIn: false, active: false, vendor: 1970170734, model: 1986622068))
        check(Plan.occupied(builtIn: false, active: false, vendor: 1970170734, model: 123))
        check(Plan.occupied(builtIn: false, active: true, vendor: 1, model: 1986622068))
        check(Plan.occupied(builtIn: false, active: true, vendor: 4711, model: 2101))
        check(Plan.occupied(builtIn: false, active: false, vendor: 4711, model: 2202))
        check(Plan.occupied(builtIn: true, active: true, vendor: 0, model: 0))
        check(!Plan.occupied(builtIn: true, active: false, vendor: 0, model: 0))
        var p = Plan()
        var s = Plan.Sample(closed: true, battery: 85)
        check(p.next(s, now: 0) == .settle)
        check(p.next(s, now: 2) == .settle)
        s.otherDisplay = true
        check(released(p.next(s, now: 4)))
        s.otherDisplay = false
        check(p.next(s, now: 5) == .settle)
        s.displaysKnown = false
        check(p.next(s, now: 9) == .settle)
        s.displaysKnown = true
        check(p.next(s, now: 10) == .settle)
        check(p.next(s, now: 14) == .create)
        s.ownedID = 8
        check(p.next(s, now: 15) == .hold(lit: false, wake: false))
        s.visible = true
        s.locked = true
        check(p.next(s, now: 16) == .hold(lit: false, wake: false))
        s.protectedWork = true
        check(p.next(s, now: 18) == .hold(lit: true, wake: false))
        check(p.next(s, now: 20) == .hold(lit: true, wake: true))
        check(p.next(s, now: 22) == .hold(lit: true, wake: false))
        s.main = true
        s.awake = true
        check(p.next(s, now: 26) == .hold(lit: true, wake: false))
        s.locked = false
        check(p.next(s, now: 28) == .hold(lit: false, wake: false))
        s.locked = true
        s.awake = false
        check(p.next(s, now: 30) == .hold(lit: true, wake: false))
        check(p.next(s, now: 31) == .hold(lit: true, wake: true))
        s.protectedWork = false
        check(p.next(s, now: 32) == .hold(lit: false, wake: false))
        s.protectedWork = true
        s.awake = true
        s.displaysKnown = false
        check(p.next(s, now: 34) == .hold(lit: false, wake: false))
        s.displaysKnown = true
        let blockers: [(inout Plan.Sample) -> Void] = [
            { $0.enabled = false }, { $0.closed = false }, { $0.closed = nil },
            { $0.battery = nil }, { $0.battery = 19 }, { $0.battery = 101 }, { $0.owner = false },
            { $0.suspended = true }, { $0.safeTemperature = false },
            { $0.otherDisplay = true }, { $0.diskCompatible = false }, { $0.supported = false }
        ]
        for block in blockers {
            var snapshot = s
            var policy = p
            block(&snapshot)
            check(released(policy.next(snapshot, now: 40)))
            snapshot.ownedID = nil
            check(released(policy.next(snapshot, now: 45)))
            check(released(policy.next(snapshot, now: 54)))
        }
        p = Plan()
        s = Plan.Sample(closed: true, battery: 20)
        check(p.next(s, now: 60) == .settle)
        check(p.next(s, now: 64) == .create)
        p.failed(at: 64)
        check(released(p.next(s, now: 70)))
        check(p.next(s, now: 80) == .create)
        s.ownedID = 9
        check(p.next(s, now: 81) == .hold(lit: false, wake: false))
        check(released(p.next(s, now: 90)))
        s.ownedID = nil
        check(released(p.next(s, now: 150)))
        s.closed = false
        check(released(p.next(s, now: 151)))
        s.closed = true
        check(p.next(s, now: 152) == .settle)
        check(p.next(s, now: 156) == .create)
        p = Plan()
        s = Plan.Sample(closed: true, battery: 85, ownedID: 8, visible: true,
                        main: true, awake: true, poweredProtection: true)
        check(p.next(s, now: 160) == .hold(lit: false, wake: false))
        s.locked = true
        check(p.next(s, now: 161) == .hold(lit: true, wake: false))
        s.borrowedID = 11
        check(released(p.next(s, now: 162)))
        s.ownedID = nil
        s.awake = false
        check(p.next(s, now: 163) == .hold(lit: true, wake: false))
        check(p.next(s, now: 165) == .hold(lit: true, wake: true))
        check(p.next(s, now: 167) == .hold(lit: true, wake: false))
        s.locked = false
        check(p.next(s, now: 169) == .hold(lit: false, wake: false))
        s.locked = true
        for block in blockers {
            var snapshot = s
            var policy = p
            block(&snapshot)
            check(released(policy.next(snapshot, now: 171)))
        }
        s.poweredProtection = false
        check(released(p.next(s, now: 173)))
        s.protectedWork = true
        check(released(p.next(s, now: 175)))
        s.borrowedID = nil
        s.ownedID = 9
        check(p.next(s, now: 177) == .hold(lit: true, wake: false))
        s.protectedWork = false
        check(p.next(s, now: 179) == .hold(lit: false, wake: false))
        print("\(checks) remote screen policy checks passed")
    }
}
