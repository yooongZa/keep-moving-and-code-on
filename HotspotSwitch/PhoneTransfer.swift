import CoreWLAN
import Foundation
import Network
import Combine

// A short-lived, read-only transfer. No directory serving, uploads, discovery,
// external dependencies or access to the Wi-Fi switching queue.
struct PhoneFiles {
    let path = "/" + UUID().uuidString + "/"
    let files: [String: Data]

    init?(folder: URL?) {
        var result = [String: Data]()
        for variant in PhoneShortcut.allCases {
            guard let file = variant.file(in: folder), let bytes = try? Data(contentsOf: file),
                  bytes.starts(with: "AEA1".utf8) else { return nil }
            result[variant.download] = bytes
        }
        files = result
    }

    func response(_ request: Data) -> Data {
        let first = String(decoding: request.prefix { $0 != 13 }, as: UTF8.self).split(separator: " ")
        var status = "404 Not Found", type = "text/plain", disposition = ""
        var data = Data()
        if first.count == 3, first[0] == "GET" || first[0] == "HEAD",
           first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0" {
            for variant in PhoneShortcut.allCases {
                if first[1] == path + variant.rawValue {
                    status = "200 OK"
                    type = "text/html; charset=utf-8"
                    data = Data(variant.page.utf8)
                } else if first[1] == path + variant.download, let file = files[variant.download] {
                    status = "200 OK"
                    type = "application/octet-stream"
                    disposition = "Content-Disposition: attachment; filename=\"\(variant.fileName)\"\r\n"
                    data = file
                }
            }
        }
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n\(disposition)Content-Length: \(data.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"
            + "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'\r\n"
            + "Connection: close\r\n\r\n"
        return Data(header.utf8) + (first.first == "HEAD" ? Data() : data)
    }
}

@MainActor
final class PhoneTransfer: ObservableObject {
    enum State: Equatable {
        case idle, starting, ready(URL, Date), failed, expired
    }
    @Published private(set) var state: State = .idle
    private var listener: NWListener?
    private var peers: [ObjectIdentifier: NWConnection] = [:]
    private var files: PhoneFiles?
    private var expiry: Date = .distantPast

    nonisolated static func wifiAddress() -> IPv4Address? {
        guard let wifi = CWWiFiClient.shared().interface()?.interfaceName else { return nil }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let start = list else { return nil }
        defer { freeifaddrs(start) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = start
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard String(cString: entry.ifa_name) == wifi, let address = entry.ifa_addr,
                  address.pointee.sa_family == AF_INET else { continue }
            var v4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let bytes = withUnsafeBytes(of: &v4) { Data($0) }
            if bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
               (bytes[0] == 192 && bytes[1] == 168) { return IPv4Address(bytes) }
        }
        return nil
    }

    func start(address: IPv4Address? = PhoneTransfer.wifiAddress(),
               folder: URL? = Bundle.main.resourceURL, duration: TimeInterval = 300) {
        stop()
        guard let address, let source = PhoneFiles(folder: folder) else { state = .failed; return }
        let params = NWParameters.tcp
        params.acceptLocalOnly = true
        // Bind only the current Wi-Fi address. Pinning the interface type too
        // would reject the Mac's own route to that address over loopback.
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: .any)
        guard let server = try? NWListener(using: params) else { state = .failed; return }
        listener = server
        files = source
        state = .starting
        expiry = Date().addingTimeInterval(duration)
        // All handlers run on the main queue. Discard callback events from a previous session.
        server.stateUpdateHandler = { [weak self, weak server] status in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server else { return }
                switch status {
                case .ready:
                    guard let port = server.port,
                          let url = URL(string: "http://\(address):\(port.rawValue)\(source.path)")
                    else { self.stop(.failed); return }
                    self.state = .ready(url, self.expiry)
                case .failed, .waiting: self.stop(.failed)
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self, weak server] client in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server, self.peers.count < 6,
                      Date() < self.expiry else { client.cancel(); return }
                self.peers[ObjectIdentifier(client)] = client
                client.start(queue: .main)
                self.read(client, Data())
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak client] in
                    if let client { self?.close(client) }
                }
            }
        }
        server.start(queue: .main)
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + duration) { [weak self, weak server] in
            if let self, let server, self.listener === server { self.stop(.expired) }
        }
    }

    private func read(_ client: NWConnection, _ partial: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192 - partial.count) { [weak self] bytes, _, done, error in
            MainActor.assumeIsolated {
                guard let self, self.peers[ObjectIdentifier(client)] != nil else { return }
                guard let bytes, error == nil, let files = self.files, Date() < self.expiry else {
                    self.close(client); return
                }
                let request = partial + bytes
                if request.range(of: Data("\r\n\r\n".utf8)) != nil {
                    client.send(content: files.response(request), completion: .contentProcessed { [weak self] _ in
                        MainActor.assumeIsolated { self?.close(client) }
                    })
                } else if done || request.count >= 8192 {
                    self.close(client)
                } else {
                    self.read(client, request)
                }
            }
        }
    }

    private func close(_ client: NWConnection) {
        peers.removeValue(forKey: ObjectIdentifier(client))
        client.cancel()
    }

    func stop(_ next: State = .idle) {
        listener?.cancel()
        listener = nil
        peers.values.forEach { $0.cancel() }
        peers.removeAll()
        files = nil
        state = next
    }
}
