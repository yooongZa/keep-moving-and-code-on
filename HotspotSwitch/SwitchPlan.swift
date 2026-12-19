import Foundation
import CoreWLAN

struct WiFi: Codable, Equatable {
    let id: Data
    let security: Int
    var name: String? {
        guard (1...32).contains(id.count), !id.contains(0),
              let name = String(data: id, encoding: .utf8),
              !name.hasPrefix("-"), name.rangeOfCharacter(from: .controlCharacters) == nil,
              !["", "<redacted>", "<hidden>", "<unknown ssid>"].contains(
                name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else { return nil }
        return name
    }

    // macOS supplies the security type, not a trustworthy iPhone identity.
    // The user must confirm the connected network before it becomes a target.
    var canRemember: Bool {
        guard name != nil, let mode = CWSecurity(rawValue: security) else { return false }
        return [.wpa2Personal, .wpa3Personal, .wpa3Transition].contains(mode)
    }
}

enum HotspotProfile {
    static let key = "RememberedHotspot"

    static func decode(_ data: Data?) -> WiFi? {
        guard let data, let wifi = try? JSONDecoder().decode(WiFi.self, from: data),
              wifi.canRemember else { return nil }
        return wifi
    }

    static func confirm(_ expected: WiFi, observed: Link, current: Link) -> Data? {
        guard expected.canRemember, observed == .connected(expected), current == observed else { return nil }
        return try? JSONEncoder().encode(expected)
    }
}

enum Link: Equatable {
    case unavailable, off, disconnected, connected(WiFi)
    var network: WiFi? {
        guard case let .connected(n) = self else { return nil }
        return n
    }
}

struct Trip: Codable, Equatable {
    // Used only to recover a failed departure. Never persist or replay this SSID.
    var original: WiFi? = nil
    let departed: TimeInterval
    // Trips from versions without a confirmed target must never be replayed.
    let hotspot: WiFi?
    var plugged = false
    var requested = false
    var joined = false
    var checkWhenReady = false
    // Optional for trips saved by 2.0. Never disconnect a working network to retry.
    var attempts: Int?
    var retryAt: TimeInterval?
    var lostAt: TimeInterval?
    var allowRetryOnWake: Bool?

    private enum CodingKeys: String, CodingKey {
        case departed, hotspot, plugged, requested, joined, attempts, retryAt, lostAt, allowRetryOnWake
    }
}

enum Action: Equatable {
    case idle, wait, cancelled, switchToPhone(WiFi?), connected, check
    case changed, disabled, unknown, reconnect, skipped
}

// Accessed by one serial queue. Each battery-to-AC edge can trigger one scan.
struct SwitchPlan {
    let hotspot: WiFi?
    var trip: Trip?
    private(set) var plugged: Bool?
    private(set) var closed: Bool?
    private var recentWiFi: WiFi?
    private var lastSeen: TimeInterval?
    // Give a start hook a few seconds to arrive. This is not a trip yet:
    // never persist it, and never follow the user onto a different Wi-Fi.
    private var awaitingWork: Trip?
    var waitingForWork: Bool { awaitingWork != nil }
    init(hotspot: WiFi?, saved: Trip? = nil) {
        self.hotspot = hotspot?.canRemember == true ? hotspot : nil
        guard let target = self.hotspot, let saved, saved.hotspot == target, saved.joined else { return }
        trip = saved
        trip?.original = nil
        plugged = saved.plugged
    }

    mutating func observe(plugged ac: Bool, link: Link, now: TimeInterval,
                          lid: Bool? = nil, working: Bool = false,
                          workOnly: Bool = false) -> Action {
        guard let hotspot else { return .idle }
        defer {
            plugged = ac
            if let lid { closed = lid }
            if let network = link.network {
                recentWiFi = network.id == hotspot.id ? nil : network
                lastSeen = now
            } else if link == .off || link == .unavailable {
                recentWiFi = nil
            }
        }
        let left = plugged == true && !ac
        let returned = plugged == false && ac
        let packed = closed == false && lid == true && !ac
        let reopened = closed == true && lid == false
        let current = link.network
        if let current, current.id == hotspot.id, current != hotspot {
            let wasBusy = trip != nil
            awaitingWork = nil
            trip = nil
            return wasBusy ? .changed : .idle
        }
        if link == .off {
            let wasBusy = trip != nil
            awaitingWork = nil
            trip = nil
            return left || wasBusy ? .disabled : .idle
        }
        if let candidate = awaitingWork {
            if let current, current != candidate.original {
                awaitingWork = nil
                return .idle
            }
            if ac || reopened || link == .unavailable || !(0...3).contains(now - candidate.departed) {
                awaitingWork = nil
            } else if working {
                trip = candidate
                awaitingWork = nil
            }
        }
        if (left || (packed && trip == nil)), current != hotspot, !(current == nil && trip?.joined == true) {
            guard link != .unavailable, current == nil || current?.name != nil else {
                trip = nil
                return .unknown
            }
            let last = lastSeen.flatMap { now >= $0 && now - $0 <= 10 ? recentWiFi : nil }
            let departure = Trip(original: current ?? (packed && !left ? last : nil), departed: now, hotspot: hotspot)
            if !working && (workOnly || !left) && trip == nil {
                if awaitingWork == nil { awaitingWork = departure }
                return left ? .skipped : .idle
            }
            trip = departure
            awaitingWork = nil
        }
        // This also covers starting the app on battery while already tethered.
        if returned && current == hotspot && trip == nil {
            trip = Trip(departed: now, hotspot: hotspot, joined: true)
        }
        guard var t = trip else { return .idle }
        t.plugged = ac
        t.checkWhenReady = ac && (returned || t.checkWhenReady)

        if current == hotspot {
            let first = !t.joined
            t.joined = true
            t.original = nil
            let recovered = t.lostAt != nil
            t.retryAt = nil
            t.lostAt = nil
            t.attempts = nil
            t.allowRetryOnWake = nil
            if t.checkWhenReady {
                t.checkWhenReady = false
                trip = t
                return .check
            }
            trip = t
            return first || recovered ? .connected : .idle
        }
        // Never override a different manually selected network.
        if let current, t.joined || current != t.original {
            trip = nil
            return .changed
        }
        if t.joined {
            // Let the system reassociate first. A redacted SSID is not proof of a drop.
            if link == .disconnected {
                if t.lostAt == nil {
                    t.lostAt = now
                    t.retryAt = now + 3
                    t.attempts = 0
                }
                if let retry = t.retryAt, now >= retry {
                    let n = t.attempts ?? 0
                    t.attempts = n + 1
                    t.retryAt = n < 2 ? now + (n == 0 ? 15 : 45) : nil
                    trip = t
                    return .reconnect
                }
            }
            trip = t
            return .idle
        }
        // Clear stale retries silently, including on wake after the deadline.
        if now - t.departed >= 30 * 60 {
            trip = nil
            return .idle
        }
        if ac {
            trip = nil
            return .cancelled
        }
        if t.requested {
            // Do not pull a user away from working Wi-Fi a second time. Retry
            // after a real drop, or once when a locked Mac is opened again.
            let retryWake = reopened && t.allowRetryOnWake == true && now - t.departed < 90
            if retryWake || (link == .disconnected && now >= (t.retryAt ?? .infinity)) {
                let n = t.attempts ?? 1
                if n < 3 {
                    t.allowRetryOnWake = false
                    t.attempts = n + 1
                    t.retryAt = n < 2 ? now + 20 : nil
                    trip = t
                    return .switchToPhone(t.original)
                }
            }
            trip = t
            return .idle
        }
        if now - t.departed < 0.65 && lid != true {
            trip = t
            return .wait
        }
        if link == .unavailable || now - t.departed > 12 {
            trip = nil
            return .unknown
        }
        t.requested = true
        t.attempts = 1
        t.retryAt = now + 6
        t.allowRetryOnWake = lid == true
        trip = t
        return .switchToPhone(t.original)
    }
}
