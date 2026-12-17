import Foundation

final class FakeRadio: Radio {
    var power: Bool? = true
    var link = Link.connected(home)
    var found = true
    var failScan = false
    var failJoin = false
    var dropOnReturn = false
    var onScan: () -> Void = {}
    var beforeJoin: () -> Void = {}
    var duringJoin: () -> Void = {}
    var checks: [Data] = []
    var joins: [Data] = []
    func visible(_ network: WiFi) throws -> Bool {
        checks.append(network.id)
        onScan()
        if failScan { throw CocoaError(.fileReadUnknown) }
        return found
    }
    func join(_ target: WiFi, from expected: Link, powered: Bool) -> Link {
        let id = target.id
        beforeJoin()
        guard link == expected, power == powered else { return link }
        joins.append(id)
        duringJoin()
        if dropOnReturn && id == home.id { link = .disconnected }
        else if !failJoin { link = .connected(target) }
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
        func unplug(_ r: FakeRadio, _ c: Controller) {
            r.power = false
            c.update(now: 1)
            c.update(now: 1.8)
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
        test("no confirmed profile means no automatic Wi-Fi action or persisted trip") { r, _ in
            for target in [nil, WiFi(id: phone.id, security: 0)] {
                let c = Controller(r, hotspot: target)
                c.record = { _ in preconditionFailure("unexpected trip") }
                c.working = { true }
                r.power = true; c.lid = { false }; c.update(now: 0)
                unplug(r,c); c.lid = { true }; c.update(now: 4)
                r.power = true; c.update(now: 7); c.update(now: 2000)
                precondition(r.joins.isEmpty && r.checks.isEmpty && c.plan.trip == nil)
            }
        }
        try test("saved trips must match both the confirmed target and its security") { r,c in
            unplug(r,c)
            let saved = c.plan.trip!
            for target in [nil, other, WiFi(id: phone.id, security: 11)] {
                let resumed = Controller(r, hotspot: target, saved: saved)
                resumed.update(now: 4000)
                precondition(resumed.plan.trip == nil && r.checks.isEmpty)
            }
            var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
            legacy.removeValue(forKey: "hotspot")
            let oldTrip = try JSONDecoder().decode(Trip.self, from: JSONSerialization.data(withJSONObject: legacy))
            precondition(Controller(r, hotspot: phone, saved: oldTrip).plan.trip == nil)
        }
        test("forget cancels late hooks and scheduled disconnect recovery") { r,c in
            c.workOnly = { true }; unplug(r,c)
            precondition(c.plan.waitingForWork)
            c.setHotspot(nil); c.working = { true }; c.update(now: 2)
            precondition(!c.plan.waitingForWork && r.joins.isEmpty)
            c.setHotspot(phone); r.power = true; c.update(now: 3)
            r.power = false; c.update(now: 4); c.update(now: 5)
            r.link = .disconnected; c.update(now: 10)
            c.setHotspot(nil); c.update(now: 14); c.update(now: 2000)
            precondition(r.joins == [phone.id] && c.plan.trip == nil)
        }
        test("replace during return cancels old verification and waits for a fresh departure") { r,c in
            let replacement = WiFi(id: other.id, security: 13)
            unplug(r,c); c.update(now: 1801)
            precondition(c.pendingHome == home)
            c.setHotspot(replacement)
            c.finishReturn(home, online: false, now: 1810); c.update(now: 2000)
            precondition(r.joins == [phone.id, home.id] && c.pendingHome == nil)
            r.power = true; c.update(now: 2010); r.power = false
            c.update(now: 2020); c.update(now: 2021)
            precondition(r.link == .connected(replacement) && c.plan.trip?.hotspot == replacement)
            c.update(now: 3820)
            precondition(r.joins == [phone.id, home.id, replacement.id, home.id])
        }
        test("cancel or failed save on the same hotspot preserves the original return deadline") { r,c in
            var saved: Trip?
            c.record = { saved = $0 }
            unplug(r,c)
            let original = saved
            c.enabled = { false }
            c.suspendForEditing(on: r.link)
            c.update(now: 100)
            precondition(HotspotProfile.confirm(other, observed: .connected(other), current: r.link) == nil)
            c.suspendForEditing(on: r.link)
            c.update(now: 900)
            c.suspendForEditing(on: r.link)
            precondition(c.plan.trip == original && saved == original && saved?.deadline == 1801)
            c.enabled = { true }; c.update(now: 1800.9)
            precondition(r.joins == [phone.id] && r.checks.isEmpty)
            c.update(now: 1801)
            precondition(c.pendingHome == home && r.joins == [phone.id, home.id])
        }
        test("replug during editing waits for cancel and checks the previous Wi-Fi once") { r,c in
            unplug(r,c)
            c.enabled = { false }; c.suspendForEditing(on: r.link)
            r.power = true; c.update(now: 10)
            precondition(r.joins == [phone.id])
            c.suspendForEditing(on: r.link)
            c.enabled = { true }; c.update(now: 11); c.update(now: 12)
            precondition(c.pendingHome == home && r.checks == [home.id])
        }
        test("editing cancels pending joins, return verification and disconnect retries") { _, _ in
            for phase in 0...3 {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0)
                if phase == 0 {
                    r.power = false; c.update(now: 1)
                } else {
                    unplug(r,c)
                    if phase == 1 { c.update(now: 1801) }
                    if phase == 2 { r.link = .disconnected; c.update(now: 10); r.link = .connected(phone) }
                    if phase == 3 { r.link = .connected(other) }
                }
                let joins = r.joins
                c.suspendForEditing(on: r.link)
                c.finishReturn(home, online: false, now: 1803)
                c.update(now: 2000)
                precondition(c.plan.trip == nil && c.pendingHome == nil && r.joins == joins)
            }
        }
        test("wrong security on the same SSID cancels the trip and blocks a new departure") { r,c in
            unplug(r,c)
            r.link = .connected(WiFi(id: phone.id, security: 0))
            r.power = true; c.update(now: 10)
            r.power = false; c.update(now: 20); c.update(now: 21); c.update(now: 2000)
            precondition(r.joins == [phone.id] && r.checks.isEmpty && c.plan.trip == nil)
        }
        test("disabling during scan suppresses both home and emergency recovery joins") { r,c in
            unplug(r,c)
            r.onScan = { c.enabled = { false } }
            c.update(now: 1801)
            precondition(r.joins == [phone.id])
            let second = FakeRadio(), pending = Controller(second, hotspot: phone)
            second.duringJoin = { second.link = .disconnected }; second.failJoin = true
            second.onScan = { pending.enabled = { false } }
            pending.update(now: 0); unplug(second,pending)
            precondition(second.checks == [home.id] && second.joins == [phone.id])
        }
        test("battery at startup") { r, _ in
            r.power = false
            let c = Controller(r, hotspot: phone)
            c.update(now: 1)
            c.update(now: 8)
            precondition(r.joins.isEmpty && c.plan.trip == nil)
        }
        test("every network status is translated in the selected language") { _, _ in
            if let forced = ProcessInfo.processInfo.environment["KMC_TEST_LANGUAGE"], ["ko", "en"].contains(forced) {
                precondition(AppLanguage.isKorean == (forced == "ko"))
            }
            for note in Note.allCases {
                let message = note.message
                precondition(!message.isEmpty)
                let containsKorean = message.range(of: "[가-힣]", options: .regularExpression) != nil
                precondition(containsKorean == AppLanguage.isKorean)
            }
        }
        test("quick unplug and replug") { r, c in
            r.power = false; c.update(now: 1)
            r.power = true; c.update(now: 1.4); c.update(now: 2)
            precondition(r.joins.isEmpty && c.plan.trip == nil)
        }
        test("unplug once, replug before deadline") { r, c in
            unplug(r,c)
            c.update(now: 2)
            precondition(r.joins == [phone.id] && c.plan.trip?.joined == true)
            r.power = true; c.update(now: 10); c.update(now: 1810)
            precondition(c.pendingHome == home && c.plan.trip?.joined == true)
            c.finishReturn(home, online: true, now: 1811)
            precondition(r.joins == [phone.id,home.id] && r.checks == [home.id] && c.plan.trip == nil)
        }
        test("replug during association") { r,c in
            r.duringJoin = { r.power = true }
            unplug(r,c)
            c.finishReturn(home, online: true, now: 12)
            precondition(r.joins == [phone.id,home.id] && c.plan.trip == nil)
        }
        test("replug away, then 29:59 and 30:00") { r,c in
            unplug(r,c)
            r.power = true; r.found = false; c.update(now: 25)
            r.found = true; c.update(now: 1800)
            precondition(r.joins == [phone.id] && r.checks.count == 1)
            c.update(now: 1801)
            precondition(r.joins.last == home.id && r.checks == [home.id, home.id])
        }
        test("battery return when still near original Wi-Fi") { r,c in
            unplug(r,c)
            c.update(now: 1800.9)
            precondition(r.checks.isEmpty)
            c.update(now: 1801)
            precondition(r.joins == [phone.id,home.id])
        }
        test("no original at 30 minutes, reconnect on later plug") { r,c in
            unplug(r,c); r.found = false
            c.update(now: 1801); c.update(now: 2000)
            precondition(r.checks == [home.id] && r.link == .connected(phone))
            r.power = true; r.found = true; c.update(now: 3600)
            precondition(r.joins == [phone.id,home.id])
        }
        test("replug and deadline together cause one scan") { r,c in
            unplug(r,c); r.found = false; r.power = true
            c.update(now: 1801); c.update(now: 1900)
            precondition(r.checks == [home.id] && r.joins == [phone.id])
        }
        test("manual Wi-Fi choice") { r,c in
            unplug(r,c); r.link = .connected(other)
            r.power = true; c.update(now: 5); c.update(now: 1900)
            precondition(r.checks.isEmpty && r.joins == [phone.id] && c.plan.trip == nil)
        }
        test("manual choice during scan") { r,c in
            unplug(r,c); r.onScan = { r.link = .connected(other) }
            r.power = true; c.update(now: 6)
            precondition(r.joins == [phone.id] && r.link == .connected(other))
        }
        test("scan error preserves hotspot") { r,c in
            unplug(r,c); r.failScan = true; c.update(now: 1801)
            precondition(r.joins == [phone.id] && r.link == .connected(phone))
        }
        test("association drops link, restore phone") { r,c in
            unplug(r,c); r.dropOnReturn = true; c.update(now: 1801)
            precondition(r.joins == [phone.id,home.id,phone.id] && r.link == .connected(phone))
        }
        test("retry by selecting phone in Wi-Fi menu") { r,c in
            r.failJoin = true; unplug(r,c); c.update(now: 10)
            precondition(r.joins == [phone.id] && r.link == .connected(home))
            r.failJoin = false; r.link = .connected(phone); c.update(now: 14)
            r.power = true; c.update(now: 15)
            precondition(r.joins.last == home.id)
        }
        test("SSID unavailable or Wi-Fi disabled") { r,c in
            r.link = .unavailable; unplug(r,c)
            r.power = true; c.update(now: 3)
            r.link = .off; r.power = false; c.update(now: 5); c.update(now: 6)
            precondition(r.joins.isEmpty)
        }
        try test("resume and check overdue deadline") { r,c in
            unplug(r,c)
            let data = try JSONEncoder().encode(c.plan.trip)
            let decoded = try JSONDecoder().decode(Trip.self, from: data)
            let resumed = Controller(r, hotspot: phone, saved: decoded)
            resumed.update(now: 3700)
            resumed.finishReturn(home, online: true, now: 3701)
            precondition(r.joins == [phone.id,home.id] && resumed.plan.trip == nil)
        }
        test("no original network") { r,c in
            r.link = .disconnected; unplug(r,c); r.power = true; c.update(now: 22)
            precondition(r.joins == [phone.id] && r.checks.isEmpty)
        }
        test("already tethered before unplug") { r,c in
            r.link = .connected(phone); unplug(r,c); r.power = true; c.update(now: 22)
            precondition(r.joins.isEmpty && r.checks.isEmpty)
        }
        test("power cycles keep first deadline") { r,c in
            unplug(r,c); r.found = false
            r.power = true; c.update(now: 101)
            r.power = false; c.update(now: 202)
            precondition(c.plan.trip?.deadline == 1801)
            r.found = true; c.update(now: 1801)
            precondition(r.joins == [phone.id,home.id])
        }
        test("exact menu identifier, no prefix or lookalike SSID") { _,_ in
            precondition(WiFiMenu.matches("wifi-network-My Phone", id: phone.id))
            precondition(!WiFiMenu.matches("wifi-network-My Phone Pro", id: phone.id))
            precondition(!WiFiMenu.matches("wifi-network-My Phon", id: phone.id))
            precondition(!WiFiMenu.matches("wifi-network-my phone", id: phone.id))
            precondition(WiFiMenu.matches("wifi-network-출발 Wi-Fi 1", id: home.id))
        }
        test("pause while away") { r,c in
            unplug(r,c)
            c.enabled = { false }; r.power = true; c.update(now: 1801)
            precondition(r.joins == [phone.id] && r.checks.isEmpty)
        }
        test("unplug again during replug scan") { r,c in
            unplug(r,c)
            r.power = true; r.onScan = { r.power = false }; c.update(now: 12); c.update(now: 15)
            precondition(r.joins == [phone.id] && c.plan.trip?.deadline == 1801)
        }
        test("new Wi-Fi captured on next departure") { r,c in
            unplug(r,c)
            r.power = true; c.update(now: 10)
            r.link = .connected(other); r.power = false; c.update(now: 30); c.update(now: 31)
            r.power = true; c.update(now: 32)
            precondition(r.joins == [phone.id,home.id,phone.id,other.id])
        }
        test("active work: battery lid close starts even without AC event") { r, _ in
            r.power = false
            let c = Controller(r, hotspot: phone)
            var shut = false
            c.lid = { shut }
            c.working = { true }
            c.update(now: 0)
            shut = true
            c.update(now: 3); c.update(now: 6)
            precondition(r.joins == [phone.id] && c.plan.trip?.deadline == 1803)
            r.power = true; c.update(now: 8)
            precondition(r.joins.last == home.id)
        }
        test("closing when idle and starting closed are not departures") { r, _ in
            r.power = false
            let c = Controller(r, hotspot: phone)
            var shut = true
            c.lid = { shut }; c.working = { true }; c.update(now: 0)
            shut = false; c.update(now: 2)
            c.working = { false }; shut = true; c.update(now: 3); c.update(now: 5)
            precondition(r.joins.isEmpty)
        }
        test("quick close during unplug does not wait or schedule twice") { r,c in
            c.lid = { false }; c.working = { true }; c.update(now: 0)
            r.power = false; c.update(now: 1)
            c.lid = { true }; c.update(now: 1.2)
            precondition(r.joins == [phone.id] && c.plan.trip?.departed == 1)
            c.update(now: 2); precondition(r.joins.count == 1)
        }
        test("work only preference, covers idle and active departure") { r,c in
            c.workOnly = { true }
            unplug(r,c); precondition(r.joins.isEmpty)
            r.power = true; c.update(now: 3)
            c.working = { true }; r.power = false
            c.update(now: 4); c.update(now: 5)
            precondition(r.joins == [phone.id])
        }
        test("grace alone never starts a trip, active and manual work do") { r,c in
            func signal(_ active: Int, _ manual: Int) -> PowerSnapshot {
                PowerSnapshot(hook: .integrated, service: "active", disabled: true, lidClosed: false,
                              paused: false, active: active, seconds: 1200, manualSeconds: manual)
            }
            precondition(!signal(0,0).canStartHotspotTrip)
            precondition(signal(1,0).canStartHotspotTrip)
            precondition(signal(0,600).canStartHotspotTrip && signal(0,-1).canStartHotspotTrip)
            c.workOnly = { true }; c.working = { signal(0,0).canStartHotspotTrip }
            c.lid = { false }; c.update(now: 0)
            unplug(r,c); c.lid = { true }; c.update(now: 2); c.update(now: 10)
            precondition(r.joins.isEmpty && c.plan.trip == nil)
            c.working = { signal(0,-1).canStartHotspotTrip }
            c.update(now: 12); precondition(r.joins.isEmpty)
            c.lid = { false }; c.update(now: 15)
            c.lid = { true }; c.update(now: 16)
            precondition(r.joins == [phone.id])
        }
        test("late hook during unplug preserves original deadline and Wi-Fi") { r,c in
            c.workOnly = { true }
            unplug(r,c); r.link = .disconnected
            c.working = { true }; c.update(now: 3)
            precondition(r.joins == [phone.id] && c.plan.trip?.original == home && c.plan.trip?.deadline == 1801)
        }
        test("late hook after closing on battery is accepted only briefly") { r,_ in
            r.power = false
            let c = Controller(r, hotspot: phone)
            c.lid = { false }; c.update(now: 0)
            c.lid = { true }; c.update(now: 5)
            c.working = { true }; c.update(now: 6)
            precondition(r.joins == [phone.id] && c.plan.trip?.departed == 5)
        }
        test("power reconnect and manual Wi-Fi selection cancel the late hook window") { r,c in
            c.workOnly = { true }; unplug(r,c)
            r.power = true; c.update(now: 2)
            c.working = { true }; c.update(now: 3)
            precondition(r.joins.isEmpty && !c.plan.waitingForWork)
            c.working = { false }; r.power = false; c.update(now: 5)
            r.link = .connected(other)
            c.working = { true }; c.update(now: 6)
            precondition(r.joins.isEmpty && !c.plan.waitingForWork)
        }
        test("Wi-Fi verification failure restores hotspot once, preserving the deadline") { r,c in
            var saved: Trip?
            c.record = { saved = $0 }
            unplug(r,c); r.power = true; c.update(now: 10)
            precondition(saved?.original == home && c.pendingHome == home)
            c.finishReturn(home, online: false, now: 21)
            c.finishReturn(home, online: false, now: 22)
            c.update(now: 100)
            precondition(r.joins == [phone.id,home.id,phone.id] && saved?.deadline == 1801)
            c.update(now: 1801); c.finishReturn(home, online: false, now: 1810)
            c.update(now: 2800)
            precondition(r.checks.count == 2 && r.joins.count == 5 && saved?.checkedAtThirty == true)
        }
        test("verification crossing 30 minutes does not return again") { r,c in
            unplug(r,c); r.power = true; c.update(now: 1799)
            c.finishReturn(home, online: false, now: 1810); c.update(now: 1812)
            precondition(r.checks.count == 1 && r.joins == [phone.id,home.id,phone.id])
        }
        test("never override manual selection or a different security type after verification") { _,_ in
            for link in [Link.connected(other), .connected(WiFi(id: home.id, security: 0)), .off, .unavailable] {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0); unplug(r,c); c.update(now: 1801)
                r.link = link
                c.finishReturn(home, online: false, now: 1807)
                precondition(r.joins == [phone.id,home.id] && c.plan.trip == nil && c.pendingHome == nil)
            }
        }
        test("pause, new power state or change while awaiting internet cancels recovery") { _,_ in
            for stop in 0..<3 {
                let r = FakeRadio(), c = Controller(r, hotspot: phone)
                c.update(now: 0); unplug(r,c); c.update(now: 1801)
                if stop == 0 { c.enabled = { false } }
                if stop == 1 { r.power = true }
                if stop == 2 { r.link = .connected(other); c.update(now: 1802); r.link = .connected(home) }
                c.finishReturn(home, online: false, now: 1807)
                precondition(r.joins == [phone.id,home.id] && c.pendingHome == nil)
            }
        }
        test("failed fallback cannot loop") { r,c in
            unplug(r,c); c.update(now: 1801); r.failJoin = true
            c.finishReturn(home, online: false, now: 1807)
            c.update(now: 1810); c.update(now: 2200)
            precondition(c.plan.trip == nil && r.joins == [phone.id,home.id,phone.id])
        }
        test("a Wi-Fi change immediately before fallback prevents association") { r,c in
            unplug(r,c); c.update(now: 1801)
            r.beforeJoin = { r.link = .connected(other) }
            c.finishReturn(home, online: false, now: 1807)
            precondition(r.joins == [phone.id,home.id] && r.link == .connected(other))
        }
        test("a manual choice during late work signal wins over lid close") { r,c in
            c.workOnly = { true }; c.lid = { false }; c.update(now: 0)
            unplug(r,c); c.lid = { true }; c.working = { true }; r.link = .connected(other)
            c.update(now: 2); c.update(now: 4)
            precondition(r.joins.isEmpty && c.plan.trip == nil)
        }
        test("lost hotspot waits before rejoining and keeps deadline") { r,c in
            unplug(r,c); r.link = .disconnected
            c.update(now: 30); c.update(now: 32.9)
            precondition(r.joins.count == 1)
            c.update(now: 33); c.update(now: 36)
            precondition(r.joins == [phone.id,phone.id] && c.plan.trip?.deadline == 1801)
        }
        test("user changes network during disconnect") { r,c in
            unplug(r,c); r.link = .disconnected; c.update(now: 6)
            r.link = .connected(other); c.update(now: 9)
            precondition(c.plan.trip == nil && r.joins.count == 1)
        }
        test("recovery is bounded and Wi-Fi off cancels it") { r,c in
            unplug(r,c); r.link = .disconnected; r.failJoin = true
            for t in [20,23,25,38,83,400,800] { c.update(now: Double(t)) }
            precondition(r.joins.count == 4)
            r.link = .off; c.update(now: 900); precondition(c.plan.trip == nil)
        }
        test("failed automatic join is retried only after Wi-Fi loss") { r,c in
            r.failJoin = true; unplug(r,c)
            c.update(now: 9); precondition(r.joins.count == 1)
            r.link = .disconnected; r.failJoin = false
            c.update(now: 10); precondition(r.joins.count == 2 && c.plan.trip?.joined == true)
        }
        test("failed locked attempt retries when lid reopens") { r,c in
            r.failJoin = true; c.lid = { true }; unplug(r,c)
            c.update(now: 7); r.failJoin = false; c.lid = { false }
            c.update(now: 8); precondition(r.joins.count == 2 && c.plan.trip?.joined == true)
        }
        test("disappearing Wi-Fi just before packing remembers previous network") { r,_ in
            let c = Controller(r, hotspot: phone)
            r.power = false; c.working = { true }
            c.lid = { false }; c.update(now: 1)
            r.link = .disconnected; c.lid = { true }; c.update(now: 4); c.update(now: 5)
            precondition(c.plan.trip?.original == home)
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
