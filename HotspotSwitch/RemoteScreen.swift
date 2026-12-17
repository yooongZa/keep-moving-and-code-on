import AppKit
import IOKit
import SystemConfiguration

// The menu, timer and workspace notifications all run on the main run loop.
// Neither the Wi-Fi worker nor the privileged power service owns display state.
@MainActor
final class RemoteScreen: NSObject {
    private static let disabledKey = "RemoteScreenDisabled"
    private var screen: HSVirtualScreen?
    private let light = HSRemoteLight()
    var poweredProtection: () -> Bool = { false }
    private var timer: Timer?
    private var plan = RemoteScreenPlan()
    private var suspend = false
    private var pulseUntil: TimeInterval = 0
    private var log: ((String) -> Void)?
    private(set) var status = ""
    var enabled: Bool { !UserDefaults.standard.bool(forKey: Self.disabledKey) }

    func start(log: @escaping (String) -> Void) {
        self.log = log
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(sleep), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
        nc.addObserver(self, selector: #selector(poll), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(poll), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        let t = Timer(timeInterval: 2, target: self, selector: #selector(poll), userInfo: nil, repeats: true)
        t.tolerance = 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }
    func stop() {
        timer?.invalidate()
        timer = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        releaseLight()
        screen = nil
    }
    func toggle() {
        UserDefaults.standard.set(enabled, forKey: Self.disabledKey)
        poll()
    }
    @objc private func sleep() { suspend = true; poll() }
    @objc private func wake() { suspend = false; poll() }

    private func releaseLight() {
        light.endPulse()
        _ = light.keepLit(false)
    }

    private static func diskCompatible() -> Bool {
        // Read the running app's capability, not a version number or a different build in Finder.
        // If the bundle has been replaced since launch, keep waiting for the new process.
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.yongza.ejectdrives").allSatisfy { app in
            guard let bundle = app.bundleURL, let started = app.launchDate else { return false }
            let url = bundle.appendingPathComponent("Contents/Info.plist")
            guard let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  changed <= started, let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { return false }
            return plist["DiskOUTIgnoresVirtualDisplays"] as? Bool == true
        }
    }
    // Diagnostics never start a timer or touch the display configuration.
    func check() {
        print("Virtual screen enabled:", enabled, "API available:", HSVirtualScreen.isSupported())
        print("DiskOUT compatible:", Self.diskCompatible())
        print("Lid closed:", PowerSnapshot.property("AppleClamshellState").map(String.init) ?? "unknown")
        print("Locked:", (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true)
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return }
        for id in ids.prefix(Int(count)) {
            let placeholder = RemoteScreenPlan.isPlaceholder(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id))
            let kind = CGDisplayIsBuiltin(id) != 0 ? "internal" : (placeholder ? "macOS placeholder" : "external")
            let remote = CGDisplayVendorNumber(id) == 4711 && CGDisplayModelNumber(id) == 2202
            print(kind, "Remote:", remote, "virtual:", HSRemoteLight.isVirtual(id), "active:", CGDisplayIsActive(id) != 0,
                  "asleep:", CGDisplayIsAsleep(id) != 0, "main:", id == CGMainDisplayID())
        }
    }
    private func sample() -> RemoteScreenPlan.Sample {
        var s = RemoteScreenPlan.Sample()
        s.enabled = enabled
        s.suspended = suspend
        s.closed = PowerSnapshot.property("AppleClamshellState")
        s.ownedID = screen?.screenID
        guard s.enabled, s.closed == true, !s.suspended else { return s }
        var uid: uid_t = .max
        s.owner = SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil && uid == getuid()
        s.safeTemperature = ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
        s.battery = ACPower.batteryPercent()
        s.poweredProtection = poweredProtection() && externalPower() == true
        s.diskCompatible = Self.diskCompatible()
        s.supported = HSVirtualScreen.isSupported()
        guard s.owner, s.diskCompatible, s.supported else { return s }
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success, count < ids.count else {
            s.displaysKnown = false
            return s
        }
        for id in ids.prefix(Int(count)) {
            let active = CGDisplayIsActive(id) != 0 && CGDisplayIsAsleep(id) == 0
            if id == s.ownedID {
                s.visible = true
                s.main = CGMainDisplayID() == id
                s.awake = active
            } else if RemoteScreenPlan.occupied(builtIn: CGDisplayIsBuiltin(id) != 0, active: active,
                                                 vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id)) {
                // Never keep a physical display lit, including a sleeping external monitor.
                if s.poweredProtection && s.borrowedID == nil && HSRemoteLight.isVirtual(id) {
                    s.borrowedID = id
                    s.visible = true
                    s.main = CGMainDisplayID() == id
                    s.awake = active
                } else { s.otherDisplay = true }
            }
        }
        if s.visible {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            s.locked = session?["CGSSessionScreenIsLocked"] as? Bool == true
            let power = PowerSnapshot.read()
            s.protectedWork = power.protectedWork
            if power.acPaused { s.poweredProtection = false }
        }
        return s
    }
    private func setStatus(_ value: String) {
        if status == value { return }
        status = value
        log?("remoteScreen=" + value)
    }
    @objc private func poll() {
        let now = ProcessInfo.processInfo.systemUptime
        let input = sample()
        switch plan.next(input, now: now) {
        case .release(let reason):
            releaseLight()
            screen = nil
            setStatus(reason)
        case .settle:
            releaseLight()
            setStatus(L("화면 연결 확인 중", "Checking display connection"))
        case .create:
            guard screen == nil else { return }
            // Read the full topology once more in case another app supplied a screen.
            guard case .create = plan.next(sample(), now: now) else { return }
            guard let created = HSVirtualScreen.make() else {
                plan.failed(at: now)
                setStatus(L("가상 화면을 만들지 못했습니다.", "Couldn’t create the virtual display."))
                return
            }
            screen = created
            setStatus(L("가상 화면 연결 중", "Connecting virtual display"))
        case let .hold(lit, wake):
            guard screen != nil || input.borrowedID != nil else { releaseLight(); return }
            if now >= pulseUntil || !lit { light.endPulse() }
            let ok = light.keepLit(lit)
            if wake {
                pulseUntil = now + 4
                if !light.wakeOnce() { setStatus(L("가상 화면을 깨우지 못했습니다.", "Couldn’t wake the virtual display.")); return }
            }
            if !input.displaysKnown || !input.visible { setStatus(L("가상 화면 연결 확인 중", "Checking the virtual display")) }
            else if !ok { setStatus(L("가상 화면 절전 방지 실패", "Couldn’t keep the virtual display awake")) }
            else if !input.main { setStatus(L("가상 화면 연결됨 · 주 화면 전환 대기", "Virtual display connected · Waiting to switch")) }
            else if !input.awake { setStatus(L("가상 화면 절전 중", "Virtual display asleep")) }
            else if input.borrowedID != nil { setStatus(lit ? L("연결된 가상 화면 · 잠금 화면 유지 중", "Virtual display connected · Screen locked") : L("연결된 가상 화면 사용 중", "Using connected virtual display")) }
            else { setStatus(lit ? L("1600 × 1000 · 잠금 화면 유지 중", "1600 × 1000 · Screen locked") : L("1600 × 1000 · 원격 화면 준비됨", "1600 × 1000 · Ready for remote access")) }
        }
    }
}
