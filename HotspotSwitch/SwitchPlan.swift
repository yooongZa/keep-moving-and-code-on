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

    static let workKey = "WorkOnly"

    // Preserve the former opt-out default for existing registrations only.
    static func workOnly(in defaults: UserDefaults, registered: Bool) -> Bool {
        defaults.object(forKey: workKey) == nil ? registered : defaults.bool(forKey: workKey)
    }

    static func rememberWorkPreference(in defaults: UserDefaults, registered: Bool) {
        if defaults.object(forKey: workKey) == nil {
            defaults.set(workOnly(in: defaults, registered: registered), forKey: workKey)
        }
    }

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
    var requested = false
    var joined = false
    var attempts: Int?
    var retryAt: TimeInterval?
    var lostAt: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case departed, hotspot, requested, joined, attempts, retryAt, lostAt
    }
}

enum Action: Equatable {
    case idle, switchToPhone(WiFi?), connected, home
    case disabled, unknown, reconnect, skipped
}

// Owned exclusively by the radio queue. A positive observation of an ordinary
// network followed by a confirmed disconnect is the only way to start a trip.
struct SwitchPlan {
    let hotspot: WiFi?
    private(set) var trip: Trip?
    private(set) var lastLink: Link?
    private var awaitingWork: Trip?
    var waitingForWork: Bool { awaitingWork != nil }

    init(hotspot: WiFi?, saved: Trip? = nil) {
        self.hotspot = hotspot?.canRemember == true ? hotspot : nil
        guard let target = self.hotspot, let saved, saved.hotspot == target, saved.joined else { return }
        trip = saved
        trip?.original = nil
    }

    mutating func observe(link: Link, now: TimeInterval, working: () -> Bool, workOnly: Bool) -> Action {
        guard let hotspot else { return .idle }
        defer { lastLink = link }

        // A restart must not replay a disconnect that occurred while the app
        // was absent. Retain a completed trip only if the phone is still in use.
        if lastLink == nil && link != .connected(hotspot) { trip = nil }

        switch link {
        case .off, .unavailable:
            let pending = trip?.requested == true || trip?.joined == true
            awaitingWork = nil
            trip = nil
            return pending ? (link == .off ? .disabled : .unknown) : .idle
        case .connected(let network):
            awaitingWork = nil
            guard var t = trip else { return .idle }
            guard t.requested || t.joined else { trip = nil; return .idle }
            // Any association, including a return to the source, takes
            // precedence over retries. Never disrupt a manual selection.
            guard network == hotspot else {
                trip = nil
                return network.id == hotspot.id ? .unknown : .home
            }
            let connected = !t.joined || t.lostAt != nil
            t.joined = true
            t.original = nil
            t.retryAt = nil
            t.lostAt = nil
            t.attempts = nil
            trip = t
            return connected ? .connected : .idle
        case .disconnected:
            break
        }

        if let source = lastLink?.network, source.id != hotspot.id, source.name != nil {
            awaitingWork = Trip(original: source, departed: now, hotspot: hotspot)
        }
        if let candidate = awaitingWork {
            let elapsed = now - candidate.departed
            if workOnly {
                guard (0...3).contains(elapsed) else {
                    awaitingWork = nil
                    return .skipped
                }
                guard working() else { return .idle }
            }
            awaitingWork = nil
            trip = candidate
        }
        guard var t = trip else { return .idle }
        if t.joined {
            // Give macOS a chance to associate before attempting recovery.
            if t.lostAt == nil {
                t.lostAt = now
                t.retryAt = now + 3
                t.attempts = 0
                trip = t
            }
            guard let retry = t.retryAt, now >= retry else { return .idle }
            let n = t.attempts ?? 0
            t.attempts = n + 1
            t.retryAt = n < 2 ? now + (n == 0 ? 15 : 45) : nil
            trip = t
            return .reconnect
        }

        // Clear stale work silently on wake. A short gap while roaming
        // between access points must not cause a hotspot association.
        let age = now - t.departed
        guard age >= 0, age < 30 * 60, t.requested || age <= 12 else {
            trip = nil
            return .idle
        }
        guard age >= 1, !t.requested || now >= (t.retryAt ?? .infinity) else { return .idle }
        // The user may have enabled the restriction during the initial
        // roaming window or between failed attempts.
        if workOnly && !working() {
            trip = nil
            return .skipped
        }
        let n = t.attempts ?? 0
        t.requested = true
        t.attempts = n + 1
        t.retryAt = n < 2 ? now + (n == 0 ? 6 : 20) : nil
        trip = t
        return .switchToPhone(t.original)
    }
}
