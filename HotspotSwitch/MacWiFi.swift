import Foundation
import CoreWLAN
import SystemConfiguration
import IOKit
import IOKit.ps

func externalPower() -> Bool? {
    // The charger can be attached even when battery charging is paused.
    let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    if battery != 0 {
        defer { IOObjectRelease(battery) }
        if let flag = IORegistryEntryCreateCFProperty(battery, "ExternalConnected" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool {
            return flag
        }
    }
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
    switch type {
    case "AC Power": return true
    case "Battery Power": return false
    default: return nil
    }
}

protocol Radio {
    var link: Link { get }
    var power: Bool? { get }
    func visible(_ source: WiFi) throws -> Bool
    func join(_ target: WiFi, from expected: Link, powered: Bool) -> Link
}

final class MacWiFi: Radio {
    static var isConsoleUser: Bool {
        var uid: uid_t = 0
        return SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil && uid == getuid()
    }
    var allowed: () -> Bool = { true }
    private var interface: CWInterface? { CWWiFiClient.shared().interface() }
    var power: Bool? { externalPower() }
    var link: Link {
        guard Self.isConsoleUser, let wifi = interface else { return .unavailable }
        guard wifi.powerOn() else { return .off }
        guard let data = wifi.ssidData(), data != Data("<redacted>".utf8) else {
            return wifi.wlanChannel() == nil ? .disconnected : .unavailable
        }
        let network = WiFi(id: data, security: wifi.security().rawValue)
        guard wifi.ssidData() == data, network.name != nil else { return .unavailable }
        return .connected(network)
    }

    func visible(_ source: WiFi) throws -> Bool {
        guard allowed(), let wifi = interface, wifi.powerOn(), source.name != nil,
              let security = CWSecurity(rawValue: source.security), security != .unknown else { return false }
        let networks = try wifi.scanForNetworks(withSSID: source.id).filter { $0.ssidData == source.id }
        // Retain the hotspot if an open network is impersonating a protected SSID.
        if source.security != 0 && networks.contains(where: { $0.supportsSecurity(.none) }) { return false }
        return networks.contains(where: { $0.supportsSecurity(security) })
    }

    func join(_ target: WiFi, from expected: Link, powered: Bool) -> Link {
        guard let wifi = interface, wifi.powerOn(), let device = wifi.interfaceName,
              let name = target.name, let mode = CWSecurity(rawValue: target.security),
              mode != .unknown, expected.network?.id != target.id else { return link }
        func stillWanted() -> Bool {
            guard allowed(), expected == link, powered == power else { return false }
            // Instant Hotspot may appear only after the menu opens. Reject
            // known same-name conflicts without requiring a new scan first.
            let matches = wifi.cachedScanResults()?.filter { $0.ssidData == target.id } ?? []
            guard matches.allSatisfy({ $0.supportsSecurity(mode) &&
                (mode == .none || !$0.supportsSecurity(.none)) }) else { return false }
            return allowed()
        }
        guard stillWanted() else { return link }
        if WiFiMenu.select(target.id, stillWanted: stillWanted) {
            return waitForAssociation(target, polls: 60)
        }
        guard stillWanted() else { return link }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        command.arguments = ["-setairportnetwork", device, name]
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        guard stillWanted() else { return link }
        do { try command.run() } catch { return link }

        // Exit code zero by itself does not prove that the Mac joined.
        let start = ProcessInfo.processInfo.systemUptime
        while command.isRunning && allowed() && ProcessInfo.processInfo.systemUptime - start < 15 {
            Thread.sleep(forTimeInterval: 0.15)
        }
        if command.isRunning { command.terminate() }
        return waitForAssociation(target, polls: 24)
    }

    private func waitForAssociation(_ target: WiFi, polls: Int) -> Link {
        for _ in 0..<polls {
            let state = link
            if state.network == target {
                Thread.sleep(forTimeInterval: 0.35)
                if link.network == target { return state }
            }
            if state.network?.id == target.id && state.network != target { return state }
            if state == .off || !allowed() { return state }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return link
    }
}
