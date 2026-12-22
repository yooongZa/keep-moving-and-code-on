import AppKit
import IOKit
import IOKit.ps
import SystemConfiguration

func externalPower() -> Bool? {
    // The adapter may be connected even when charging is paused.
    if let connected = PowerSnapshot.property("ExternalConnected", service: "AppleSmartBattery") {
        return connected
    }
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
    switch type {
    case "AC Power": return true
    case "Battery Power": return false
    default: return nil
    }
}

// Keep active tasks running across lid changes. Charging alone never requests a hold.
@MainActor
final class ACPower: NSObject {
    private let idleAssertion = HSIdleAssertion()
    private var idleLease = IdleSleepLease()
    private var idleOnly = false
    private var idleRequested = false
    var idleSleepPrevented: Bool? {
        idleRequested ? idleLease.held(at: ProcessInfo.processInfo.systemUptime) : nil
    }
    private let sensorQueue = DispatchQueue(label: "local.yongza.HotspotSwitch.angle", qos: .userInitiated)
    private var sensorTimer: DispatchSourceTimer?
    private var timer: Timer?
    private var closingUntil: TimeInterval = 0
    private var movement = LidTransition()
    private var powerSource: CFRunLoopSource?
    private var unplug = UnplugTimer()
    private var queuedUnplug: PowerResources.Command?
    private var unplugSequence: UInt = 0
    private let lidQueue = DispatchQueue(label: "local.yongza.HotspotSwitch.lid", qos: .userInitiated)
    private var retrySyncAt: TimeInterval?
    private var syncGeneration: UInt = 0
    private var sleeping = false
    private var log: ((String) -> Void)?
    var onPowerSample: ((PowerSnapshot) -> Void)?
    nonisolated static func batteryPercent() -> Int? {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        return IORegistryEntryCreateCFProperty(battery, "CurrentCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }
    nonisolated static func sample(_ power: PowerSnapshot) -> WorkProtectionPlan {
        var uid: uid_t = .max
        let owner = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil && uid == getuid()
        return WorkProtectionPlan(lid: power.lidClosed, capacity: batteryPercent(),
                                  safe: ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
                                  owner: owner, paused: power.protectionPaused)
    }
    func start(log: @escaping (String) -> Void) {
        guard timer == nil else { return }
        self.log = log
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let observer = Unmanaged<ACPower>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { [weak observer] in observer?.poll() }
        }, context)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        startPolling(idleOnly: false)
    }
    // Standalone alongside a release that already manages AC, the sensor,
    // and worker handoffs. Never signal or clear the other process's leases.
    func startIdleOnly() {
        guard timer == nil else { return }
        startPolling(idleOnly: true)
    }
    private func startPolling(idleOnly: Bool) {
        self.idleOnly = idleOnly
        sleeping = false
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(self, selector: #selector(poll), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(poll),
            name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
        let t = Timer(timeInterval: 1, target: self, selector: #selector(poll), userInfo: nil, repeats: true)
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }
    func stop() {
        guard timer != nil else { return }
        timer?.invalidate()
        timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        updateIdle(false)
        guard !idleOnly else { return }
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        powerSource = nil
        unplug = UnplugTimer()
        sense(false)
        if movement.arming { lidQueue.sync { _ = PowerResources.run(.syncLid) } }
    }
    private func updateIdle(_ needed: Bool) {
        idleRequested = needed
        idleLease.update(needed: needed, now: ProcessInfo.processInfo.systemUptime,
                         renew: idleAssertion.renewIdle, release: idleAssertion.releaseRequest)
    }
    @objc private func sleep() { sleeping = true; updateIdle(false); sense(false) }
    @objc private func wake() { sleeping = false; poll() }

    // A stationary half-open lid never renews a lease.
    private func sense(_ needed: Bool) {
        if !needed {
            sensorTimer?.cancel()
            sensorTimer = nil
            return
        }
        guard sensorTimer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: sensorQueue)
        var sensor: HSLidSensor?
        var previous = -1
        source.setEventHandler { [weak self] in
            if sensor == nil { sensor = HSLidSensor() }
            let angle = Int(sensor?.angle() ?? -1)
            defer { previous = angle }
            guard WorkProtectionPlan.approaching(previous: previous, angle: angle) else { return }
            let event = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sensorTimer != nil, !self.sleeping,
                      ProcessInfo.processInfo.systemUptime - event < 0.3 else { return }
                self.closingUntil = event + 1.5
                self.poll()
                // An aborted lid close must release the short pre-close request,
                // even if no power or lid notification arrives.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, self.closingUntil == event + 1.5 else { return }
                    self.poll()
                }
            }
        }
        source.schedule(deadline: .now(), repeating: .milliseconds(80), leeway: .milliseconds(8))
        sensorTimer = source
        source.activate()
    }
    private func syncLid() {
        syncGeneration &+= 1
        let current = syncGeneration
        retrySyncAt = nil
        lidQueue.async { [weak self] in
            let ok = PowerResources.run(.syncLid)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.timer != nil, current == self.syncGeneration else { return }
                if !ok {
                    self.retrySyncAt = ProcessInfo.processInfo.systemUptime + 3
                    self.log?("lid=sync-retry")
                }
            }
        }
    }
    private func checkUnplug(_ power: PowerSnapshot, _ sample: WorkProtectionPlan) {
        let ac = power.unplugEnabled && !sleeping ? externalPower() : nil
        guard let command = unplug.observe(ac: ac, sample: sample, work: power, pending: queuedUnplug),
              command != queuedUnplug else { return }
        // Serialize with lid changes. The worker rechecks power and the latest
        // task/timer state under events.lock before requesting the lease.
        queuedUnplug = command
        unplugSequence &+= 1
        let sequence = unplugSequence
        lidQueue.async { [weak self] in
            let ok = PowerResources.run(command)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.unplugSequence == sequence else { return }
                self.queuedUnplug = nil
                if !ok { self.log?("unplug=command-failed") }
            }
        }
    }
    @objc func poll() {
        guard timer != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var power = PowerSnapshot.read()
        let sample = Self.sample(power)
        updateIdle(!sleeping && sample.needsIdleProtection(power))
        guard !idleOnly else { return }
        power.idleSleepPrevented = idleSleepPrevented
        onPowerSample?(power)
        checkUnplug(power, sample)
        let watch = sample.watchAngle(power) && !sleeping
        sense(watch)
        if !watch { closingUntil = 0 }
        if power.hook == .integrated {
            let action = movement.next(sample, work: power, closing: closingUntil > now)
            if action == .arm {
                if PowerResources.installedHelperMatches() && HSBeginWorkClosure() {
                    log?("lid=work-closing")
                } else {
                    movement.armFailed()
                    log?("lid=work-closing-failed")
                }
            } else if action == .sync || (!movement.arming && now >= (retrySyncAt ?? .infinity)) {
                syncLid()
            }
        }
    }
}
