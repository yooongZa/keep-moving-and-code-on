import Foundation
import CoreWLAN

final class FakeRadio: Radio {
    var link = Link.connected(home)
    var found = false
    var failScan = false
    var failJoin = false
    var onScan: () -> Void = {}
    var beforeJoin: () -> Void = {}
    var duringJoin: () -> Void = {}
    var afterJoin: () -> Void = {}
    var checks: [Data] = []
    var joins: [Data] = []
    func visible(_ network: WiFi) throws -> Bool {
        checks.append(network.id)
        onScan()
        if failScan { throw CocoaError(.fileReadUnknown) }
        return found
    }
    func join(_ target: WiFi) -> Link {
        let id = target.id
        beforeJoin()
        guard link == .disconnected else { return link }
        joins.append(id)
        duringJoin()
        if !failJoin && link == .disconnected { link = .connected(target) }
        defer { afterJoin() }
        return link
    }
}

let home = WiFi(id: Data("출발 Wi-Fi 1".utf8), security: 4)
let phone = WiFi(id: Data("My Phone".utf8), security: 4)
let other = WiFi(id: Data("Other".utf8), security: 4)

@main struct Tests {
    static func main() throws {
        var count = 0
        func test(_ title: String, _ scenario: (FakeRadio, Controller) throws -> Void) rethrows {
            let r = FakeRadio()
            let c = Controller(r, hotspot: phone)
            c.update(now: 0)
            try scenario(r, c)
            count += 1
            print("PASS", title)
        }
        func drop(_ r: FakeRadio, _ c: Controller) {
            r.link = .disconnected
            c.update(now: 1)
            c.update(now: 2)
        }
        try test("confirmation stores only the connected SSID bytes and personal security mode") { _, _ in
            for mode in [4, 11, 13] {
                let target = WiFi(id: Data("여행자의 iPhone".utf8), security: mode)
                let data = HotspotProfile.confirm(target, observed: .connected(target), current: .connected(target))!
                let fields = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                precondition(Set(fields.keys) == ["id", "security"])
                precondition(HotspotProfile.decode(data) == target)
            }
            precondition(HotspotProfile.decode(nil) == nil && HotspotProfile.decode(Data("{}".utf8)) == nil)
        }
        try test("reject concealed, unsafe and public network profiles at save and load") { _, _ in
            let invalidIDs = ["", " ", "<redacted>", "<hidden>", "-option", "Tab\tName",
                              String(repeating: "x", count: 33)].map { Data($0.utf8) } + [Data([0,1]), Data([255])]
            let invalid = invalidIDs.map { WiFi(id: $0, security: 4) } +
                [0, 1, 9, 12, 14, 15, Int.max, -1].map { WiFi(id: phone.id, security: $0) }
            for target in invalid {
                precondition(!target.canRemember)
                precondition(HotspotProfile.confirm(target, observed: .connected(target), current: .connected(target)) == nil)
                let encoded = try JSONEncoder().encode(target)
                precondition(HotspotProfile.decode(encoded) == nil)
            }
        }
        test("confirmation rejects a changed or unavailable network, even under the same SSID") { _, _ in
            for changed in [Link.off, .unavailable, .disconnected, .connected(other),
                            .connected(WiFi(id: phone.id, security: 11))] {
                precondition(HotspotProfile.confirm(phone, observed: .connected(phone), current: changed) == nil)
                precondition(HotspotProfile.confirm(phone, observed: changed, current: .connected(phone)) == nil)
            }
        }
        test("every network status is translated in the selected language") { _, _ in
            if let forced = ProcessInfo.processInfo.environment["KMC_TEST_LANGUAGE"], AppLanguage(rawValue: forced) != nil {
                precondition(AppLanguage.current.rawValue == forced)
            }
            for note in Note.allCases {
                let message = note.message
                precondition(!message.isEmpty)
                let containsKorean = message.range(of: "[가-힣]", options: .regularExpression) != nil
                precondition(containsKorean == (AppLanguage.current == .ko))
            }
        }
        test("exact menu identifier, no prefix or lookalike SSID") { _,_ in
            precondition(WiFiMenu.matches("wifi-network-My Phone", id: phone.id))
            precondition(!WiFiMenu.matches("wifi-network-My Phone Pro", id: phone.id))
            precondition(!WiFiMenu.matches("wifi-network-My Phon", id: phone.id))
            precondition(!WiFiMenu.matches("wifi-network-my phone", id: phone.id))
            precondition(WiFiMenu.matches("wifi-network-출발 Wi-Fi 1", id: home.id))
        }
        test("work filter is opt-in for new profiles and preserves prior defaults and choices") { _,_ in
            for existing in [true,false] {
                for value in [true, false, nil] as [Bool?] {
                    let id = "HotspotSwitch.Tests." + UUID().uuidString
                    let prefs = UserDefaults(suiteName: id)!
                    defer { prefs.removePersistentDomain(forName: id) }
                    if let value { prefs.set(value, forKey: HotspotProfile.workKey) }
                    let expected = value ?? existing
                    precondition(HotspotProfile.workOnly(in: prefs, registered: existing) == expected)
                    HotspotProfile.rememberWorkPreference(in: prefs, registered: existing)
                    HotspotProfile.rememberWorkPreference(in: prefs, registered: true)
                    precondition(prefs.bool(forKey: HotspotProfile.workKey) == expected)
                }
            }
        }
        test("no confirmed profile means no automatic Wi-Fi action or persisted trip") { r,_ in
            for target in [nil, WiFi(id: phone.id, security: 0)] {
                r.link = .connected(home)
                let c = Controller(r, hotspot: target)
                c.record = { _ in preconditionFailure("unexpected trip") }
                c.working = { true }
                c.update(now: 0)
                drop(r,c)
                precondition(r.joins.isEmpty && r.checks.isEmpty && c.plan.trip == nil)
            }
        }
        test("steady connection never switches or announces cancellation on external events") { r,c in
            c.report = { _ in preconditionFailure("unexpected notification") }
            c.working = { preconditionFailure("no reason to read task status") }
            c.workOnly = { true }
            for t in [1.0, 1.32, 1.9, 4, 5, 8, 3000] { c.update(now: t) }
            precondition(r.joins.isEmpty && c.plan.trip == nil)
        }
        test("starting offline, Wi-Fi off, redaction and unavailable readings are not drops") { r,_ in
            for link in [Link.disconnected, .off, .unavailable, .connected(phone),
                         .connected(WiFi(id: phone.id, security: 0)),
                         .connected(WiFi(id: Data("<redacted>".utf8), security: 4))] {
                let c = Controller(r, hotspot: phone)
                r.link = link
                c.update(now: 0)
                drop(r,c); c.update(now: 3000)
                precondition(r.joins.isEmpty && c.plan.trip == nil)
            }
        }
        test("only sustained disconnect triggers a join, including without coding work") { r,c in
            var notes: [Note] = []
            c.report = { notes.append($0) }
            r.link = .disconnected
            c.update(now: 1); c.update(now: 1.99)
            precondition(r.joins.isEmpty && notes.isEmpty)
            c.update(now: 2); c.update(now: 2000)
            precondition(r.joins == [phone.id] && notes == [.switching, .phone])
            precondition(c.plan.trip?.joined == true && c.plan.trip?.original == nil)
        }
        test("roaming, manual changes and losing permission suppress the pending switch") { _,_ in
            for link in [Link.connected(home), .connected(other), .connected(phone), .off, .unavailable] {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0)
                c.report = { _ in preconditionFailure("a brief gap must be silent") }
                r.link = .disconnected; c.update(now: 1)
                r.link = link; c.update(now: 1.5); c.update(now: 100)
                precondition(r.joins.isEmpty)
            }
        }
        test("a stale gap after wake cannot cause a first association") { r,c in
            r.link = .disconnected
            c.update(now: 1); c.update(now: 13.1); c.update(now: 2000)
            precondition(c.plan.trip == nil && r.joins.isEmpty)
        }
        test("grace does not qualify as work but active tasks and manual timers do") { _,_ in
            func signal(_ active: Int, _ manual: Int, paused: Bool = false) -> PowerSnapshot {
                PowerSnapshot(hook: .integrated, service: "active", disabled: true, lidClosed: false,
                              paused: paused, active: active, seconds: 1200, manualSeconds: manual)
            }
            precondition(!signal(0,0).canStartHotspotTrip)
            var unplugged = signal(0,0)
            unplugged.unplugSeconds = 600
            precondition(!unplugged.canStartHotspotTrip)
            precondition(signal(1,0).canStartHotspotTrip)
            precondition(signal(0,600).canStartHotspotTrip && signal(0,-1).canStartHotspotTrip)
            let paused = signal(1,600, paused: true)
            precondition(!paused.canStartHotspotTrip)
        }
        test("work only accepts a task at loss or a late hook for at most three seconds") { _,_ in
            for delay in [0, 1.2, 3, 3.01] {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.workOnly = { true }
                c.update(now: 0)
                r.link = .disconnected
                c.working = { delay == 0 }
                c.update(now: 1)
                c.working = { true }
                c.update(now: 1 + delay); c.update(now: 5)
                precondition(r.joins.count == (delay <= 3 ? 1 : 0))
                precondition(!c.plan.waitingForWork)
            }
        }
        test("enabling work-only cancels pending joins and retries without work") { _,_ in
            for retry in [false, true] {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0)
                r.link = .disconnected
                r.failJoin = true
                c.update(now: 1)
                if retry { c.update(now: 2) }
                c.workOnly = { true }
                var notes = [Note]()
                c.report = { notes.append($0) }
                c.update(now: retry ? 8 : 2)
                c.update(now: 30)
                precondition(notes == [.skipped] && c.plan.trip == nil)
                precondition(r.joins.count == (retry ? 1 : 0))
            }
        }
        test("reassociation cancels the late hook window and rearms the next drop") { r,c in
            c.workOnly = { true }
            drop(r,c)
            precondition(c.plan.waitingForWork && r.joins.isEmpty)
            r.link = .connected(other); c.working = { true }
            c.update(now: 3)
            precondition(!c.plan.waitingForWork && r.joins.isEmpty)
            r.link = .disconnected; c.update(now: 4)
            precondition(c.plan.trip?.original == other)
            c.update(now: 5)
            precondition(r.joins == [phone.id])
        }
        test("disabled monitoring makes no requests") { r,c in
            c.enabled = { false }; drop(r,c)
            c.reset(); c.enabled = { true }; c.update(now: 4)
            precondition(r.joins.isEmpty && c.plan.trip == nil)
        }
        test("forget or replacement cancels outstanding switches and requires a new drop") { r,c in
            c.workOnly = { true }; drop(r,c)
            c.setHotspot(nil); c.working = { true }; c.update(now: 3)
            precondition(!c.plan.waitingForWork && r.joins.isEmpty)
            c.setHotspot(other); c.update(now: 4)
            precondition(r.joins.isEmpty)
            r.link = .connected(home); c.update(now: 5)
            r.link = .disconnected; c.update(now: 6); c.update(now: 7)
            precondition(r.joins == [other.id])
            r.link = .disconnected; c.update(now: 8)
            c.setHotspot(nil); c.update(now: 12); c.update(now: 2000)
            precondition(r.joins == [other.id] && c.plan.trip == nil)
        }
        test("editing preserves only a completed uninterrupted hotspot connection") { _,_ in
            for phase in 0...4 {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0)
                r.link = .disconnected; c.update(now: 1)
                if phase != 0 {
                    r.failJoin = phase == 1
                    c.update(now: 2)
                    if phase == 2 { r.link = .disconnected; c.update(now: 10); r.link = .connected(phone) }
                    if phase == 3 { r.link = .connected(other) }
                }
                let joins = r.joins
                c.suspendForEditing(on: r.link)
                c.update(now: 2000)
                precondition((c.plan.trip != nil) == (phase == 4) && r.joins == joins)
            }
        }
        test("same SSID with different security cannot be a hotspot or a new source") { r,c in
            drop(r,c)
            r.link = .connected(WiFi(id: phone.id, security: 0)); c.update(now: 5)
            r.link = .disconnected; c.update(now: 7); c.update(now: 10)
            precondition(r.joins == [phone.id] && c.plan.trip == nil)
        }
        test("manual or macOS return to Wi-Fi ends retries without disconnecting that network") { r,c in
            var notes: [Note] = []
            c.report = { notes.append($0) }
            drop(r,c)
            r.link = .connected(other); c.update(now: 4); c.update(now: 30); c.update(now: 3600)
            precondition(r.joins == [phone.id] && c.plan.trip == nil && r.link == .connected(other))
            precondition(notes == [.switching, .phone, .home])
            r.link = .disconnected; c.update(now: 3601); c.update(now: 3602)
            precondition(r.joins == [phone.id, phone.id])
        }
        test("last-minute manual selection before or during a join wins") { _,_ in
            for before in [true,false] {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0)
                if before { r.beforeJoin = { r.link = .connected(other) } }
                else { r.duringJoin = { r.link = .connected(other) } }
                drop(r,c); c.update(now: 2000)
                precondition(r.joins.count == (before ? 0 : 1) && r.link == .connected(other))
                precondition(c.plan.trip == nil && r.checks.isEmpty)
            }
        }
        test("failed join may recover the original network only if still visible") { _,_ in
            for mode in 0...4 {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0)
                r.failJoin = true; r.found = mode != 1; r.failScan = mode == 2
                r.onScan = {
                    r.failJoin = false
                    if mode == 3 { c.enabled = { false } }
                    if mode == 4 { r.link = .connected(other) }
                }
                drop(r,c)
                precondition(r.checks == [home.id] && r.joins == (mode == 0 ? [phone.id, home.id] : [phone.id]))
                if mode == 0 { precondition(c.plan.trip == nil && r.link == .connected(home)) }
                if mode == 4 { precondition(r.link == .connected(other)) }
            }
        }
        try test("persistence excludes departure SSID and charger state; pending joins never resume") { r,c in
            r.failJoin = true
            drop(r,c)
            let trip = c.plan.trip!
            precondition(trip.original == home)
            let data = try JSONEncoder().encode(trip)
            let fields = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(fields["original"] == nil && fields["plugged"] == nil && fields["allowRetryOnWake"] == nil)
            let decoded = try JSONDecoder().decode(Trip.self, from: data)
            precondition(Controller(r, hotspot: phone, saved: decoded).plan.trip == nil)
        }
        try test("only the same confirmed, still-connected hotspot resumes legacy trips") { r,c in
            drop(r,c)
            let saved = c.plan.trip!
            for target in [nil, other, WiFi(id: phone.id, security: 11)] {
                precondition(Controller(r, hotspot: target, saved: saved).plan.trip == nil)
            }
            var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
            legacy["original"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(home))
            legacy["plugged"] = true
            legacy["allowRetryOnWake"] = true
            let decoded = try JSONDecoder().decode(Trip.self, from: JSONSerialization.data(withJSONObject: legacy))
            let resumed = Controller(r, hotspot: phone, saved: decoded)
            resumed.update(now: 3000)
            precondition(resumed.plan.trip?.joined == true && resumed.plan.trip?.original == nil)
            r.link = .disconnected
            let offline = Controller(r, hotspot: phone, saved: decoded)
            offline.update(now: 3000); offline.update(now: 3010)
            precondition(offline.plan.trip == nil && r.joins == [phone.id])
            legacy.removeValue(forKey: "hotspot")
            let oldTrip = try JSONDecoder().decode(Trip.self, from: JSONSerialization.data(withJSONObject: legacy))
            precondition(Controller(r, hotspot: phone, saved: oldTrip).plan.trip == nil)
        }
        test("only an exhausted hotspot switch while still offline needs a banner") { _,_ in
            for link in [Link.off, .unavailable, .connected(home), .connected(phone), .disconnected] {
                let banners = Note.allCases.filter { $0.needsBanner(on: link) }
                precondition(banners == (link == .disconnected ? [.manual] : []))
            }
        }
        test("a late Wi-Fi recovery suppresses the last failed join alert") { r,c in
            r.failJoin = true
            var notes: [Note] = []
            c.report = { notes.append($0) }
            drop(r,c)
            c.update(now: 8)
            r.afterJoin = { [weak r] in r?.link = .connected(home) }
            c.update(now: 28)
            precondition(notes.last == .home && !notes.contains(.manual) && c.plan.trip == nil)
        }
        test("failed hotspot attempts are bounded, expire silently and require a new drop") { r,c in
            var banners: [Note] = []
            c.report = { if $0.needsBanner(on: r.link) { banners.append($0) } }
            r.failJoin = true; drop(r,c)
            c.update(now: 7.99); precondition(r.joins.count == 1)
            c.update(now: 8); c.update(now: 27.99); precondition(r.joins.count == 2)
            precondition(banners.isEmpty)
            c.update(now: 28); c.update(now: 1800.99); precondition(r.joins.count == 3)
            precondition(banners == [.manual])
            precondition(c.plan.trip != nil)
            c.report = { _ in preconditionFailure("unexpected delayed notification") }
            c.update(now: 1801); c.update(now: 3000)
            precondition(c.plan.trip == nil && r.joins.count == 3)
        }
        test("an association at any point after failure stops retries") { _,_ in
            for network in [phone, home, other] {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0); r.failJoin = true; drop(r,c)
                r.link = .connected(network); c.update(now: 6); c.update(now: 26)
                precondition(r.joins == [phone.id] && r.link == .connected(network))
                precondition((c.plan.trip != nil) == (network == phone))
            }
        }
        test("lost hotspot waits before rejoining") { r,c in
            drop(r,c); r.link = .disconnected
            c.update(now: 30); c.update(now: 32.9)
            precondition(r.joins.count == 1)
            c.update(now: 33); c.update(now: 36)
            precondition(r.joins == [phone.id,phone.id] && c.plan.trip?.departed == 1)
        }
        test("user changes network during hotspot loss") { r,c in
            drop(r,c); r.link = .disconnected; c.update(now: 6)
            r.link = .connected(other); c.update(now: 9)
            precondition(c.plan.trip == nil && r.joins.count == 1)
        }
        test("recovery is bounded and Wi-Fi off cancels it") { r,c in
            var banners: [Note] = []
            c.report = { if $0.needsBanner(on: r.link) { banners.append($0) } }
            drop(r,c); r.link = .disconnected; r.failJoin = true
            for t in [20,23,25,38] { c.update(now: Double(t)) }
            precondition(banners.isEmpty)
            for t in [83,400,800] { c.update(now: Double(t)) }
            precondition(r.joins.count == 4 && banners == [.manual])
            r.link = .off; c.update(now: 900); precondition(c.plan.trip == nil)
            precondition(banners == [.manual])
        }
        test("portal, redirection, server error and no reply are not success") { _,_ in
            let ok = Data("<HTML><BODY>Success</BODY></HTML>".utf8)
            precondition(Connectivity.success(200,ok))
            precondition(!Connectivity.success(302,ok) && !Connectivity.success(500,ok))
            precondition(!Connectivity.success(200,Data("sign in".utf8)))
            precondition(!Connectivity.success(nil,nil))
        }
        print("\(count) scenarios passed")
    }
}
