import AppKit
import CoreImage
import Network

// No live radio, trust prompts or actual hotspot changes. Bind only to localhost.
@main @MainActor
enum PhoneTests {
    static var count = 0
    static func check(_ result: Bool, line: UInt = #line) {
        precondition(result, "iPhone setup check failed on line \(line)")
        count += 1
    }

    static func main() async throws {
        let folder = URL(fileURLWithPath: "Shortcuts", isDirectory: true)
        check(PhoneFiles(folder: nil) == nil)
        if ProcessInfo.processInfo.environment["KMC_MANUAL_SHORTCUTS"] == "1" {
            for variant in PhoneShortcut.allCases {
                let instructions = variant.manualSteps.map { $0.1 }.joined(separator: " ")
                check(variant.manualSteps.count == 3)
                check(instructions.contains(L("네트워크 중 아무거나", "Any Network")))
                check(instructions.contains(L("연결 해제될 때", "Is Disconnected")))
                check(instructions.contains(L("즉시 실행", "Run Immediately")))
                check(instructions.contains(L("개인용 핫스팟 설정 → 켬", "Set Personal Hotspot → On")))
                check(!instructions.contains(variant.name))
            }
            print("\(count) manual iPhone setup checks passed")
            return
        }
        let source = PhoneFiles(folder: folder)!
        check(source.path != PhoneFiles(folder: folder)?.path)
        for path in ["/", "/27", source.path, source.path + "../Info.plist", source.path + "27?other",
                     source.path + "26.shortcut/more", source.path + "%2E%2E", source.path + "27.shortcut.zip"] {
            let bytes = source.response(Data("GET \(path) HTTP/1.1\r\n\r\n".utf8))
            check(bytes.starts(with: "HTTP/1.1 404".utf8))
        }
        check(source.response(Data("POST \(source.path)27 HTTP/1.1\r\n\r\n".utf8)).starts(with: "HTTP/1.1 404".utf8))
        let share = PhoneTransfer()
        defer { share.stop() }
        share.start(address: nil, folder: folder)
        check(share.state == .failed)
        let loopback = IPv4Address("127.0.0.1")!
        share.start(address: loopback, folder: folder, duration: 0.1)
        share.stop()
        share.start(address: loopback, folder: folder)
        for _ in 0..<150 where share.state == .starting { try await Task.sleep(nanoseconds: 20_000_000) }
        guard case .ready(let root, _) = share.state else { fatalError("localhost listener failed: \(share.state)") }
        check(root.host == "127.0.0.1" && root.port != nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.urlCache = nil
        let http = URLSession(configuration: configuration)
        defer { http.invalidateAndCancel() }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil)!
        for variant in PhoneShortcut.allCases {
            let url = root.appendingPathComponent(variant.rawValue)
            let code = PhoneCode.image(url)!
            let bitmap = CIImage(data: code.tiffRepresentation!)!
            let qr = detector.features(in: bitmap).first as? CIQRCodeFeature
            check(qr?.messageString == url.absoluteString)
            let (page, response) = try await http.data(from: url)
            check((response as? HTTPURLResponse)?.statusCode == 200 && response.mimeType == "text/html")
            check(page == Data(variant.page.utf8))
            let run = L("즉시 실행", "Run Immediately")
            let disconnected = L("연결 해제될 때", "Is Disconnected")
            check(variant.page.contains("href=\"\(variant.download)\"") && variant.page.contains(run))
            check(variant.page.contains(L("네트워크 중 아무거나", "Any Network")) && variant.page.contains(disconnected))
            check(!variant.page.contains(L("집 Wi-Fi", "Home Wi-Fi")) && variant.page.contains(PhoneShortcut.summary))
            check(variant.page.contains(L("lang=\"ko\"", "lang=\"en\"")))
            check(!variant.page.contains("Test Phone") && !variant.page.contains("https:"))
            let manual = variant.manualSteps.map { $0.1 }.joined(separator: " ")
            check(variant.steps.count == 3 && variant.manualSteps.count == 3)
            check(manual.contains(PhoneShortcut.anyNetwork) && manual.contains(disconnected) && manual.contains(run))
            check(manual.contains(L("개인용 핫스팟 설정 → 켬", "Set Personal Hotspot → On")))
            check(variant.page.contains(variant.name) && !variant.page.contains("<aside"))
            for text in [variant.page, manual] {
                check(!text.contains(L("자동차", "car")) && !text.contains(L("토글", "Toggle")))
                check(AppLanguage.isKorean || text.range(of: "[가-힣]", options: .regularExpression) == nil)
            }
            let file = root.appendingPathComponent(variant.download)
            let (bytes, headers) = try await http.data(from: file)
            let original = try Data(contentsOf: variant.file(in: folder)!)
            check(bytes == original && original.starts(with: "AEA1".utf8))
            check((headers as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.contains(variant.fileName) == true)
            var request = URLRequest(url: file)
            request.httpMethod = "HEAD"
            let (empty, meta) = try await http.data(for: request)
            check(empty.isEmpty && meta.expectedContentLength == original.count)
        }
        let (_, missing) = try await http.data(from: root.deletingLastPathComponent().appendingPathComponent("27"))
        check((missing as? HTTPURLResponse)?.statusCode == 404)
        try await Task.sleep(nanoseconds: 150_000_000)
        check(share.state != .expired)
        share.stop()
        check(share.state == .idle)
        let old = try? await http.data(from: root.appendingPathComponent("27"))
        check(old == nil)
        share.start(address: loopback, folder: folder, duration: 0.15)
        try await Task.sleep(nanoseconds: 350_000_000)
        check(share.state == .expired)
        print("\(count) iPhone QR and local transfer checks passed")
    }
}
