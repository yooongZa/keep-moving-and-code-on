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
    private var timer: Timer?
    private var plan = RemoteScreenPlan()
    private var suspend = false
    private var log: ((String) -> Void)?
    private(set) var displayState: RemoteDisplayState = .standby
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
        _ = light.keepLit(false)
        screen = nil
        displayState = .standby
        status = ""
    }
    func toggle() {
        UserDefaults.standard.set(enabled, forKey: Self.disabledKey)
        poll()
    }
    @objc private func sleep() { suspend = true; poll() }
    @objc private func wake() { suspend = false; poll() }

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
            let active = CGDisplayIsActive(id) != 0
            let asleep = CGDisplayIsAsleep(id) != 0
            if id == s.ownedID {
                s.visible = true
                s.main = CGMainDisplayID() == id
                s.active = active
                s.asleep = asleep
            } else if RemoteScreenPlan.occupied(builtIn: CGDisplayIsBuiltin(id) != 0, active: active && !asleep,
                                                 vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id)) {
                // Leave other displays, including another app's virtual desktop, alone.
                s.otherDisplay = true
            }
        }
        if s.visible {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            s.locked = session?["CGSSessionScreenIsLocked"] as? Bool == true
            s.protectedWork = PowerSnapshot.read().protectedWork
        }
        return s
    }
    private func setStatus(_ state: RemoteDisplayState, _ value: String) {
        if displayState == state && status == value { return }
        displayState = state
        status = value
        log?("remoteScreen=" + value)
    }
    @objc private func poll() {
        let now = ProcessInfo.processInfo.systemUptime
        let input = sample()
        switch plan.next(input, now: now) {
        case .release(let state, let reason):
            _ = light.keepLit(false)
            screen = nil
            setStatus(state, reason)
        case .settle:
            _ = light.keepLit(false)
            setStatus(.preparing, L("Checking display connection"))
        case .create:
            guard screen == nil else { return }
            // Read the full topology once more in case another app supplied a screen.
            guard case .create = plan.next(sample(), now: now) else { return }
            guard let created = HSVirtualScreen.make() else {
                plan.failed(at: now)
                setStatus(.unavailable, L("Couldn’t create the virtual display."))
                return
            }
            screen = created
            setStatus(.preparing, L("Connecting virtual display"))
        case .hold(let state):
            guard light.keepLit(state == .keepingAwake) else {
                setStatus(.unavailable, L("Couldn’t keep the virtual display awake"))
                return
            }
            if state == .asleep { setStatus(state, L("Virtual display asleep")) }
            else if state == .preparing {
                setStatus(state, input.visible && !input.main ? L("Virtual display connected · Waiting to switch")
                                                            : L("Checking the virtual display"))
            }
            else { setStatus(state, input.locked ? L("1600 × 1000 · Screen locked") : L("1600 × 1000 · Ready for remote access")) }
        }
    }
}
