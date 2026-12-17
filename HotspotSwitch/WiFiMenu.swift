import AppKit
import ApplicationServices

// Optional, off by default. Only the owner can grant Accessibility in System
// Settings. Only the system Wi-Fi menu and an exact network row are pressed.
enum WiFiMenu {
    static let key = "UseWiFiMenu"
    static var optedIn: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func matches(_ identifier: String, id: Data) -> Bool {
        Data(identifier.utf8) == Data("wifi-network-".utf8) + id
    }
    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
    private static func find(_ nodes: [AXUIElement], _ match: (String) -> Bool) -> AXUIElement? {
        var pending = nodes
        var count = 0
        while let element = pending.popLast(), count < 250 {
            count += 1
            if let id = attribute(element, kAXIdentifierAttribute) as? String, match(id) { return element }
            if let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] {
                pending.append(contentsOf: children)
            }
        }
        return nil
    }

    static func select(_ id: Data, stillWanted: () -> Bool) -> Bool {
        guard optedIn, AXIsProcessTrusted(), CGDisplayIsActive(CGMainDisplayID()) != 0,
              let service = NSRunningApplication.runningApplications(
                  withBundleIdentifier: "com.apple.controlcenter"
              ).first(where: { $0.bundleURL?.path == "/System/Library/CoreServices/ControlCenter.app" }) else { return false }
        let center = AXUIElementCreateApplication(service.processIdentifier)
        AXUIElementSetMessagingTimeout(center, 0.4)
        guard let raw = attribute(center, kAXExtrasMenuBarAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
        let bar = raw as! AXUIElement
        guard let item = find([bar], { $0 == "com.apple.menuextra.wifi" }),
              stillWanted(),
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { return false }

        // Avoid global key presses or coordinate clicks. A different SSID,
        // a checked entry, a power change or a manual choice cancels selection.
        var opened: AXUIElement?
        defer {
            if let window = opened {
                AXUIElementPerformAction(window, kAXCancelAction as CFString)
            }
        }
        for _ in 0..<16 {
            Thread.sleep(forTimeInterval: 0.2)
            guard optedIn, stillWanted() else { return false }
            let windows = attribute(center, kAXWindowsAttribute) as? [AXUIElement] ?? []
            for window in windows {
                guard let row = find([window], { matches($0, id: id) }) else {
                    if find([window], { $0.hasPrefix("wifi-network-") }) != nil { opened = window }
                    continue
                }
                opened = window
                guard (attribute(row, kAXValueAttribute) as? NSNumber)?.boolValue != true,
                      stillWanted() else { return false }
                return AXUIElementPerformAction(row, kAXPressAction as CFString) == .success
            }
        }
        return false
    }
}
