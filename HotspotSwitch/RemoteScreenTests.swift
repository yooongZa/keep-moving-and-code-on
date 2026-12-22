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
        check(p.next(s, now: 4) == .release(.otherDisplay, L("Using the connected display")))
        s.otherDisplay = false
        check(p.next(s, now: 5) == .settle)
        s.displaysKnown = false
        check(p.next(s, now: 9) == .settle)
        s.displaysKnown = true
        check(p.next(s, now: 10) == .settle)
        check(p.next(s, now: 14) == .create)
        s.ownedID = 8
        check(p.next(s, now: 15) == .hold(.preparing))
        s.visible = true
        s.locked = true
        s.active = true
        s.protectedWork = true
        check(p.next(s, now: 16) == .hold(.preparing)) // not the main display
        s.main = true
        check(p.next(s, now: 18) == .hold(.keepingAwake))
        s.locked = false
        check(p.next(s, now: 20) == .hold(.keepingAwake))
        s.locked = true
        check(p.next(s, now: 22) == .hold(.keepingAwake))
        // A sleeping display stays connected without an assertion or a wake request.
        s.asleep = true
        check(p.next(s, now: 24) == .hold(.asleep))
        s.locked = false
        s.active = false
        s.main = false
        check(p.next(s, now: 26) == .hold(.asleep))
        s.locked = true
        check(p.next(s, now: 28) == .hold(.asleep))
        s.asleep = false
        s.main = true
        check(p.next(s, now: 29) == .hold(.preparing))
        s.active = true
        check(p.next(s, now: 30) == .hold(.keepingAwake))
        s.protectedWork = false
        check(p.next(s, now: 32) == .hold(.ready))
        s.protectedWork = true
        s.displaysKnown = false
        check(p.next(s, now: 34) == .hold(.preparing))
        s.displaysKnown = true
        check(p.next(s, now: 36) == .hold(.keepingAwake))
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
        check(p.next(s, now: 81) == .hold(.preparing))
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
                        main: true, active: true, locked: true)
        // A connected display alone never extends the lifetime of a task.
        check(p.next(s, now: 160) == .hold(.ready))
        s.protectedWork = true
        check(p.next(s, now: 161) == .hold(.keepingAwake))
        s.otherDisplay = true
        check(released(p.next(s, now: 162)))
        s.ownedID = nil
        s.active = false
        check(released(p.next(s, now: 163)))
        check(released(p.next(s, now: 170)))
        s.otherDisplay = false
        check(p.next(s, now: 171) == .settle)
        s.ownedID = 9
        s.active = true
        check(p.next(s, now: 177) == .hold(.keepingAwake))
        s.protectedWork = false
        check(p.next(s, now: 179) == .hold(.ready))
        // Simulate lock and unlock transitions across several display idle timeouts.
        s.protectedWork = true
        for (index, elapsed) in [0, 2, 318, 320, 636, 638, 954, 956].enumerated() {
            s.locked = index.isMultiple(of: 2)
            check(p.next(s, now: 180 + Double(elapsed)) == .hold(.keepingAwake))
        }
        s.enabled = false
        check(p.next(s, now: 1200) == .release(.standby, L("Virtual display off")))
        print("\(checks) remote screen policy checks passed")
    }
}
