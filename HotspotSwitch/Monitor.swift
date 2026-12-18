import Foundation
import IOKit.ps

enum Store {
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/HotspotSwitch", isDirectory: true)
    static let tripURL = folder.appendingPathComponent("trip.json")
    static let logURL = folder.appendingPathComponent("events.log")
    static func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }
    static func read() -> Trip? {
        guard let data = try? Data(contentsOf: tripURL) else { return nil }
        return try? JSONDecoder().decode(Trip.self, from: data)
    }
    static func save(_ t: Trip?) {
        if let t {
            do {
                try JSONEncoder().encode(t).write(to: tripURL, options: .atomic)
            } catch { log(L("Couldn’t save the switching state.")) }
        } else if FileManager.default.fileExists(atPath: tripURL.path) {
            try? FileManager.default.removeItem(at: tripURL)
        }
    }
    static func log(_ message: String) {
        let line = Date().formatted(.iso8601) + " " + message + "\n"
        let old = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let tail = old.split(separator: "\n").suffix(49).map { String($0) + "\n" }.joined()
        try? (tail + line).write(to: logURL, atomically: true, encoding: .utf8)
    }
}

final class Monitor {
    var powerChanged: (@MainActor () -> Void)?
    static let workKey = "WorkOnly"
    private let worker = DispatchQueue(label: "HotspotSwitch.radio", qos: .userInitiated)
    private let controller: Controller
    private let lock = NSLock()
    private var running = false
    private var readOnly = false
    private var registered: WiFi?
    // Invalidate an in-flight scan/menu request immediately. The worker
    // reopens the gate only after applying the last configuration change.
    private var requested = 0
    private var applied = 0
    private var observedLink: Link = .unavailable
    var hotspot: WiFi? { lock.withLock { registered } }
    var currentLink: Link {
        lock.lock(); defer { lock.unlock() }
        return running ? observedLink : .unavailable
    }
    private var timer: DispatchSourceTimer?
    private var source: CFRunLoopSource?
    private let probe = Connectivity()
    private var revision = 0
    private let show: (Note) -> Void
    init(show: @escaping (Note) -> Void) {
        self.show = show
        let target = HotspotProfile.decode(UserDefaults.standard.data(forKey: HotspotProfile.key))
        registered = target
        let trip = Store.read()
        controller = Controller(MacWiFi(), hotspot: target, saved: trip)
        // Rewrite legacy trips without the departure SSID or old timer fields.
        if trip != nil {
            let sanitized = controller.plan.trip
            worker.async { Store.save(sanitized) }
        }
        UserDefaults.standard.register(defaults: [Monitor.workKey: true])
        controller.record = { Store.save($0) }
        controller.report = { [weak self] note in self?.receive(note) }
        controller.lid = { PowerSnapshot.property("AppleClamshellState") }
        controller.workOnly = { UserDefaults.standard.bool(forKey: Monitor.workKey) }
        controller.working = { PowerSnapshot.read().canStartHotspotTrip }
        controller.enabled = { [weak self] in self?.canSwitch == true }
        (controller.radio as? MacWiFi)?.allowed = controller.enabled
    }

    func remember(_ expected: WiFi, completion: @escaping @MainActor (Bool) -> Void) {
        let request = lock.withLock {
            requested += 1
            return requested
        }
        worker.async { [self] in
            let link = controller.radio.link
            let data = lock.withLock { () -> Data? in
                guard running, requested == request,
                      let data = HotspotProfile.confirm(expected, observed: observedLink, current: link)
                else { return nil }
                registered = expected
                return data
            }
            if let data { UserDefaults.standard.set(data, forKey: HotspotProfile.key) }
            finishRegistration(request, replaced: data != nil)
            DispatchQueue.main.async { [self] in
                completion(data != nil && lock.withLock { requested == request })
            }
        }
    }

    func forgetHotspot() {
        let request = lock.withLock {
            requested += 1
            registered = nil
            return requested
        }
        worker.async { [self] in
            UserDefaults.standard.removeObject(forKey: HotspotProfile.key)
            finishRegistration(request, replaced: true)
        }
    }

    private func finishRegistration(_ request: Int, replaced: Bool) {
        revision += 1
        if replaced { controller.setHotspot(hotspot) }
        else { controller.suspendForEditing(on: controller.radio.link) }
        lock.withLock { applied = request }
        tick()
    }

    private func publish(_ note: Note) {
        let request = lock.withLock { applied }
        Store.log(note.message)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lock.withLock({ self.requested == request && self.running }) else { return }
            self.show(note)
        }
    }
    private func receive(_ note: Note) {
        guard enabled else { return }
        revision += 1
        publish(note)
        if note == .home, let home = controller.pendingHome {
            verify(home, revision, retry: true, home: true)
        } else if [.phone, .restored].contains(note), let phone = controller.radio.link.network, phone == hotspot {
            verify(phone, revision, retry: true, home: false)
        }
    }
    func checkConnection() {
        worker.async { [self] in
            guard canSwitch else { return }
            // The automatic return probe already checks this connection.
            guard controller.pendingHome == nil else { publish(.testing); return }
            guard let network = controller.radio.link.network else { receive(.lost); return }
            receive(.testing)
            verify(network, revision, retry: true, home: false)
        }
    }
    private func verify(_ network: WiFi, _ version: Int, retry: Bool, home: Bool) {
        worker.asyncAfter(deadline: .now() + (retry ? 1 : 4)) { [weak self] in
            guard let self, self.stillChecking(network, version) else { return }
            self.probe.check { [weak self] ok in
                guard let self else { return }
                self.worker.async {
                    guard self.stillChecking(network, version) else { return }
                    if !ok && retry { self.verify(network, version, retry: false, home: home) }
                    else if home {
                        self.controller.finishReturn(network, online: ok)
                        self.tick()
                    } else if ok { self.publish(network == self.hotspot ? .phoneOnline : .wifiOnline) }
                    else { self.publish(.unverified) }
                }
            }
        }
    }
    private func stillChecking(_ network: WiFi, _ version: Int) -> Bool {
        guard canSwitch, version == revision else { return false }
        guard controller.radio.link.network == network else {
            if controller.pendingHome == network {
                controller.finishReturn(network, online: false)
            } else {
                receive(.lost)
            }
            return false
        }
        return true
    }
    var enabled: Bool {
        lock.withLock { running && requested == applied }
    }
    private var canSwitch: Bool {
        lock.withLock { running && !readOnly && registered != nil && requested == applied }
            && MacWiFi.isConsoleUser
    }
    func start() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<Monitor>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { [weak monitor] in monitor?.powerChanged?() }
            monitor.wake()
        }, ctx)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        let timer = DispatchSource.makeTimerSource(queue: worker)
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.activate()
        log("power=\(externalPower().map { $0 ? "ac" : "battery" } ?? "unknown") events=\(source != nil)")
    }
    func setEnabled(_ flag: Bool, discardTrip: Bool = false, readingOnly: Bool = false) {
        lock.lock()
        requested += 1
        let request = requested
        let editing = readingOnly || readOnly
        readOnly = readingOnly
        running = flag
        if !flag { observedLink = .unavailable }
        lock.unlock()
        worker.async { [self] in
            revision += 1
            if discardTrip { controller.reset() }
            else if editing { controller.suspendForEditing(on: flag ? controller.radio.link : .unavailable) }
            else { controller.cancelReturn() }
            lock.withLock { applied = request }
            if enabled {
                let state: String
                switch controller.radio.link {
                case .connected(let n): state = n == hotspot ? "hotspot" : "wifi"
                case .off: state = "off"
                case .unavailable: state = "unavailable"
                case .disconnected: state = "disconnected"
                }
                Store.log("monitor=active link=" + state)
            }
            tick()
        }
    }
    func log(_ text: String) { worker.async { Store.log(text) } }
    func wake() { worker.async { [weak self] in self?.tick() } }
    private func tick() {
        guard enabled else { timer?.schedule(deadline: .distantFuture); return }
        guard MacWiFi.isConsoleUser else {
            lock.withLock { observedLink = .unavailable }
            if controller.plan.plugged != nil {
                revision += 1
                controller.reset()
            }
            timer?.schedule(deadline: .now() + 3)
            return
        }
        controller.update()
        guard enabled else { timer?.schedule(deadline: .distantFuture); return }
        let link = controller.radio.link
        // A manual network change cancels the old trip even if the user
        // reconnects to the old hotspot before dismissing the editor.
        if lock.withLock({ readOnly && requested == applied }), controller.plan.trip != nil,
           link.network != controller.plan.hotspot {
            controller.reset()
        }
        lock.lock()
        if running && requested == applied { observedLink = link }
        lock.unlock()
        let fallback = source == nil ? 1.0 : (controller.plan.closed == true ? 2.0 : 1.0)
        let delay = min(fallback, controller.nextDelay)
        timer?.schedule(deadline: .now() + max(0.05, delay), leeway: .milliseconds(75))
    }
}
