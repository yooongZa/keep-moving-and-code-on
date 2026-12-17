import AppKit
import IOKit
import SystemConfiguration

// No Wi-Fi permission or Codex heartbeat is needed for the AC rule.
@MainActor
final class ACPower: NSObject {
    private let assertion = HSACAssertion()
    private let sensorQueue = DispatchQueue(label: "local.yongza.HotspotSwitch.angle", qos: .userInitiated)
    private let legacyQueue = DispatchQueue(label: "local.yongza.HotspotSwitch.legacyAC")
    private var sensorTimer: DispatchSourceTimer?
    private var timer: Timer?
    private var closingUntil: TimeInterval = 0
    private var movement = LidTransition()
    private let lidQueue = DispatchQueue(label: "local.yongza.HotspotSwitch.lid", qos: .userInitiated)
    private var retrySyncAt: TimeInterval?
    private var syncGeneration: UInt = 0
    private var refreshAt: TimeInterval = 0
    private var legacyRefreshAt: TimeInterval = 0
    private var sentLegacy = false
    private var sentService = false
    private var manualOverride = false
    private var lastRequest: ACRequest = .none
    private var sleeping = false
    private var log: ((String) -> Void)?
    private(set) var status = ""
    private(set) var holding = false

    nonisolated static func batteryPercent() -> Int? {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        return IORegistryEntryCreateCFProperty(battery, "CurrentCapacity" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }
    nonisolated static func sample(_ power: PowerSnapshot) -> ACPlan {
        var uid: uid_t = .max
        let owner = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil && uid == getuid()
        return ACPlan(powered: power.externalPowerConnected ?? externalPower(), lid: power.lidClosed, capacity: batteryPercent(),
                      safe: ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
                      owner: owner, paused: power.acPaused, keepOnAC: AppPreferences.keepOnAC)
    }
    func start(log: @escaping (String) -> Void) {
        self.log = log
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
        timer?.invalidate()
        timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        sense(false)
        assertion.releaseRequest()
        if movement.arming { lidQueue.sync { _ = PowerResources.run(.syncLid) } }
        if sentService { _ = HSSendACRequest(ACRequest.none.rawValue) }
        if sentLegacy { legacyQueue.sync { _ = PowerResources.run(.legacyAC(false)) } }
        holding = false
    }
    @objc private func sleep() { sleeping = true; sense(false) }
    @objc private func wake() { sleeping = false; refreshAt = 0; poll() }

    // Watch while on AC or while actual work is in progress, including the
    // unplug transition. A stationary half-open lid never renews a lease.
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
            guard ACPlan.approaching(previous: previous, angle: angle) else { return }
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
    private func sendLegacy(_ on: Bool) {
        sentLegacy = on
        legacyQueue.async { [weak self] in
            if !PowerResources.run(.legacyAC(on)) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sentLegacy == on else { return }
                    self.legacyRefreshAt = 0
                    self.log?("ac=legacy-signal-failed")
                }
            }
        }
    }
    private func note(_ label: String) {
        if status == label { return }
        status = label
        log?("ac=" + label)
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
    @objc func poll() {
        guard timer != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let power = PowerSnapshot.read()
        var sample = Self.sample(power)
        if power.service == "external-change" || power.service == "manual-override" { manualOverride = true }
        if sample.lid == false || sample.powered == false { manualOverride = false }
        if manualOverride { sample.paused = true }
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
        let request = sample.request(closing: closingUntil > now)
        let changed = request != lastRequest
        lastRequest = request
        if request == .none {
            if holding || changed { assertion.releaseRequest() }
            holding = false
            if sentService && HSSendACRequest(ACRequest.none.rawValue) { sentService = false }
            if sentLegacy { sendLegacy(false) }
            if !sample.safe { note(L("과열로 전원 연결 보호 중지", "Stopped Keep Awake on power due to high temperature")) }
            else if !(20...100).contains(sample.capacity ?? -1) { note(L("배터리 상태로 전원 연결 보호 중지", "Stopped Keep Awake on power due to battery status")) }
            else if sample.paused || !sample.owner { note(L("전원 연결 보호 중지", "Stopped Keep Awake on power")) }
            else if sample.powered == false { note(L("배터리 사용 중", "On battery")) }
            else if !sample.keepOnAC { note(L("작업 중에만 보호", "Keep awake during tasks only")) }
            else if sample.powered == true && sample.lid == false { note(L("전원 연결 · 덮개를 닫으면 계속 보호", "Plugged in · Stays awake with the lid closed")) }
            else { note(L("전원과 덮개 상태 확인 중", "Checking power and lid status")) }
            return
        }
        if changed || now >= refreshAt || !holding || (!sentService && power.service == "idle") {
            holding = assertion.renew()
            refreshAt = now + 10
            if power.service != "missing" && PowerResources.installedHelperMatches() {
                if HSSendACRequest(request.rawValue) { sentService = true }
                else { refreshAt = now + 1 }
            }
        }
        let protectedByService = sentService && power.service == "active" && power.disabled == true
        if power.hook == .original && !power.working && !protectedByService {
            if !sentLegacy || now >= legacyRefreshAt {
                legacyRefreshAt = now + 50
                sendLegacy(true)
            }
        } else if sentLegacy && !power.working {
            sendLegacy(false)
        } else {
            // Codex owns its own trigger while work or grace is in progress.
            sentLegacy = false
        }
        if request == .closing { note(L("덮개 닫힘 확인 중", "Checking whether the lid is closed")) }
        else if !holding { note(L("전원 연결 · 시스템 보호 요청 실패", "Plugged in · Couldn’t keep this Mac awake")) }
        else if protectedByService {
            note(L("전원 연결 · 덮개를 닫은 동안 계속 보호 중", "Plugged in · Staying awake with the lid closed"))
        } else { note(L("전원 연결 · 앱에서 시스템 잠자기 방지 중", "Plugged in · App is keeping this Mac awake")) }
    }
}
