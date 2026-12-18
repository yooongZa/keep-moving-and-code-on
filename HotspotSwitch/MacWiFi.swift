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
    func nearbySavedNetworks(excluding hotspot: WiFi) throws -> [WiFi]
    // nil means the request was cancelled before releasing the hotspot.
    func allowAutoJoin(from hotspot: WiFi) -> Link?
    func join(_ target: WiFi, from expected: Link, powered: Bool) -> Link
}

final class MacWiFi: Radio {
    private enum ScanError: Error { case unavailable }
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

    // Compare raw SSID bytes and advertised security. CoreWLAN sometimes
    // describes saved profiles by family rather than the negotiated mode.
    static func candidates(_ profiles: [WiFi], excluding hotspot: WiFi,
                           supports: (Data, CWSecurity) -> Bool) -> [WiFi] {
        var matches: [WiFi] = []
        for profile in profiles {
            guard profile.id != hotspot.id, profile.name != nil,
                  let mode = CWSecurity(rawValue: profile.security), mode != .unknown,
                  mode == .none || !supports(profile.id, .none) else { continue }
            let modes: [CWSecurity]
            switch mode {
            case .personal:
                modes = [.wpaPersonal, .wpaPersonalMixed, .wpa2Personal, .wpa3Personal, .wpa3Transition, .personal]
            case .enterprise:
                modes = [.wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise, .enterprise]
            case .wpa3Transition where supports(profile.id, .wpa3Transition):
                modes = [.wpa3Transition, .wpa2Personal, .wpa3Personal]
            default: modes = [mode]
            }
            for security in modes where supports(profile.id, security) {
                matches.append(WiFi(id: profile.id, security: security.rawValue))
            }
        }
        return matches
    }

    func nearbySavedNetworks(excluding hotspot: WiFi) throws -> [WiFi] {
        guard allowed(), power == true, let wifi = interface, wifi.powerOn(),
              link == .connected(hotspot), let config = wifi.configuration() else { throw ScanError.unavailable }
        let profiles = config.networkProfiles.compactMap { item -> WiFi? in
            guard let profile = item as? CWNetworkProfile, let id = profile.ssidData else { return nil }
            return WiFi(id: id, security: profile.security.rawValue)
        }
        let networks = try wifi.scanForNetworks(withSSID: nil)
        let bySSID = Dictionary(grouping: networks, by: { $0.ssidData })
        return Self.candidates(profiles, excluding: hotspot) { id, security in
            bySSID[id]?.contains { $0.supportsSecurity(security) } == true
        }
    }

    func allowAutoJoin(from hotspot: WiFi) -> Link? {
        guard let wifi = interface, wifi.powerOn(), allowed(), power == true,
              link == .connected(hotspot), allowed() else { return nil }
        // Release only the registered hotspot. macOS chooses the destination
        // using its own Auto-Join settings. Never select a destination by name.
        wifi.disassociate()
        for _ in 0..<40 {
            let state = link
            guard allowed(), power == true, state != .off else { return state }
            Thread.sleep(forTimeInterval: 0.25)
            if let network = state.network, network.id != hotspot.id, link == state { return state }
        }
        return link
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
