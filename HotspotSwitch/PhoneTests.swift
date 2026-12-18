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

    // The public build can verify both guides even without signed shortcut files.
    static func checkGuide(_ variant: PhoneShortcut, language: AppLanguage, folder: URL) throws {
        let guide = PhoneGuide(variant: variant, language: language)
        let page = guide.page(guideFolder: folder)
        let textOnly = guide.page(guideFolder: nil)
        check(!textOnly.contains("<img"))
        let manual = guide.manualSteps.map { $0.1 }.joined(separator: " ")
        check(page.components(separatedBy: "<li").count == 4 && guide.manualSteps.count == 3)
        check(guide.qrSteps.count == 3 && guide.qrSteps[1].contains(variant.name))
        check(guide.qrSteps.allSatisfy { !$0.contains("\n") && !$0.contains("{0}") })
        if language == .ko {
            check(guide.qrSteps.last == (variant == .automation ? "단축어 앱에서 자동화 켜기" : "Wi-Fi 자동화 만들기"))
        }
        check(page.contains("<html lang=\"\(language.rawValue)\">"))
        check(page.contains("href=\"\(variant.download)\"") && page.contains(variant.name))
        check(!page.contains(guide.summary) && !page.contains(guide.testInstructions))
        check(!page.contains(guide.checkSetup) && !page.contains("class=\"note\""))
        check(!page.contains("<footer") && !page.contains("<small"))
        check(page.contains(language.text("Safari Downloads → Open file → Add Shortcut")))
        check(page.contains(language.text("Get Shortcut")))
        check(!page.contains("Test Phone") && !page.contains("https:") && !page.contains("run-shortcut"))
        check(!page.contains("집 Wi-Fi") && !page.contains("Home Wi-Fi") && !page.contains("<aside"))
        let other = variant == .automation ? "26" : "27"
        check(page.contains("href=\"\(other)?lang=\(language.rawValue)\""))
        for choice in AppLanguage.allCases {
            check(page.contains("href=\"?lang=\(choice.rawValue)\"") && page.contains(choice.name))
        }
        check(!manual.contains(variant.name))
        let immediate: [AppLanguage: String] = [.ko: "즉시 실행", .en: "Run Immediately", .ja: "すぐに実行",
                                                .simplified: "立即运行", .traditional: "立即執行"]
        let hotspotOn: [AppLanguage: String] = [.ko: "개인용 핫스팟 설정 → 켬", .en: "Set Personal Hotspot → On",
                                                .ja: "インターネット共有を設定 → オン", .simplified: "设置个人热点 → 打开",
                                                .traditional: "設定個人熱點 → 開啟"]
        check(manual.contains(hotspotOn[language]!))
        // The language picker itself always shows all five native language names.
        let instructions = String(textOnly.components(separatedBy: "</header>").last!)
        for text in [instructions, manual] {
            check(text.contains(language.text("Any Network")) && text.contains(language.text("Is Disconnected")))
            check(!text.contains("자동차") && !text.contains("토글") && !text.contains("Toggle"))
            check(language == .ko || text.range(of: "[가-힣]", options: .regularExpression) == nil)
            check(!text.contains("{0}") && !text.contains("{1}"))
            switch variant {
            case .automation:
                check(text.contains("›") && !text.contains(immediate[language]!))
                check(text.contains(language.text("Run After Connection Interruption")))
                check(text.contains(language.text("Is Active")) && text.contains(language.text("Confirm Before Run")))
                if language == .ko {
                    check(text.contains("‘연결이 중단된 후 실행’과 ‘활성화됨’을 켜고 ‘실행 전에 확인’을 끄세요"))
                } else if language == .en {
                    check(text.contains("Run After Connection Interruption and Is Active). Turn off Confirm Before Run"))
                }
            case .action:
                check(text.contains(immediate[language]!) && !text.contains("shortcuts://"))
                check(!text.contains("role=\"img\""))
            }
        }
        if variant == .automation {
            check(guide.manualNote?.contains("3") == true)
            check(page.contains("href=\"shortcuts://open-shortcut?name=HotspotSwitch%20Wi-Fi\""))
            check(guide.checkSetup.contains(language.text("Automation is turned off")))
            check(page.contains(language.text("Open Added Shortcut")))
            check(page.contains(language.text("Or touch and hold {0} in Shortcuts → Edit", variant.name)))
            check(page.contains(language.text("Tap the arrow (›) next to Is Disconnected.")))
            check(page.contains(language.text("Turn on the top two switches and turn off the last one.")))
            check(page.contains(language.text("Run After Connection Interruption")))
            check(page.contains(language.text("Is Active")) && page.contains(language.text("Confirm Before Run")))
            if language != .ko {
                check(page == textOnly)
                check(page.contains("class=\"example trigger\"") && page.contains("class=\"example switches\""))
                return
            }
            var remaining = page[...]
            for name in ["wifi-trigger.webp", "wifi-switches.webp"] {
                let data = try Data(contentsOf: folder.appendingPathComponent(name))
                check(NSImage(data: data) != nil)
                guard let match = remaining.range(of: "data:image/webp;base64," + data.base64EncodedString()) else {
                    fatalError("Missing or out-of-order screenshot: \(name)")
                }
                let before = remaining[..<match.lowerBound]
                check(before.contains(name == "wifi-trigger.webp" ? "옆 화살표(›)" : "위 두 개는 켜고 마지막은 끄세요."))
                check(before.contains(name == "wifi-trigger.webp" ? "네트워크 중 아무거나" : "활성화됨"))
                remaining = remaining[match.upperBound...]
            }
            check(!remaining.contains("<img"))
        } else {
            check(page == textOnly)
        }
    }

    static func checkLanguages() throws {
        check(AppLanguage.catalogsComplete)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for variant in PhoneShortcut.allCases {
            try Data("AEA1-test".utf8).write(to: folder.appendingPathComponent(variant.fileName))
        }
        let source = PhoneFiles(folder: folder)!
        func request(_ target: String, _ preferences: String) -> String {
            let request = "GET \(source.path)\(target) HTTP/1.1\r\naCcEpT-LaNgUaGe: \(preferences)\r\n\r\n"
            return String(decoding: source.response(Data(request.utf8)), as: UTF8.self)
        }
        let cases: [(String, AppLanguage)] = [
            ("ja-JP, en;q=0.9", .ja), ("zh-CN", .simplified), ("zh-SG", .simplified), ("zh", .simplified),
            ("zh-TW", .traditional), ("zh-HK", .traditional), ("zh-MO", .traditional), ("zh-Hans-HK", .simplified),
            ("zh-Hant-CN", .traditional), ("ko-KR", .ko), ("", .en), ("fr-FR, *;q=0.5", .en),
            ("fr, zh-TW;q=0.3, ja;q=0.8", .ja), ("ja;q=0,ko;q=0.2,en;q=0.2", .ko),
            ("ja;q=2,ko;q=invalid", .en), ("zh;q=0, ja;q=0.1", .ja), ("ja\r\nAccept-Language: ko", .ja)
        ]
        for (preferences, expected) in cases {
            let page = request("27", preferences)
            check(page.contains("Content-Language: \(expected.rawValue)\r\nVary: Accept-Language"))
            check(page.contains("<html lang=\"\(expected.rawValue)\">"))
        }
        for language in AppLanguage.allCases {
            check(request("26?lang=\(language.rawValue)", "en").contains("<html lang=\"\(language.rawValue)\">"))
            let time = language.shortTime(Date(timeIntervalSince1970: 0))
            check(!time.isEmpty && (language == .ko || time.range(of: "[가-힣]", options: .regularExpression) == nil))
        }
        for target in ["27?lang=", "27?lang=it", "27?lang=en&other", "27.shortcut?lang=ko", "26?lang=../ko"] {
            check(request(target, "ko").hasPrefix("HTTP/1.1 404"))
        }
    }

    static func main() async throws {
        let folder = URL(fileURLWithPath: "Shortcuts", isDirectory: true)
        check(PhoneFiles(folder: nil) == nil)
        try checkLanguages()
        for variant in PhoneShortcut.allCases {
            for language in AppLanguage.allCases { try checkGuide(variant, language: language, folder: folder) }
        }
        if ProcessInfo.processInfo.environment["KMC_MANUAL_SHORTCUTS"] == "1" {
            print("\(count) iPhone setup guide checks passed")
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
            var guideRequest = URLRequest(url: url)
            guideRequest.setValue("zh-TW", forHTTPHeaderField: "Accept-Language")
            let (page, response) = try await http.data(for: guideRequest)
            check((response as? HTTPURLResponse)?.statusCode == 200 && response.mimeType == "text/html")
            check(page == Data(PhoneGuide(variant: variant, language: .traditional).page(guideFolder: folder).utf8))
            let policy = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Security-Policy")
            check(policy?.contains("default-src 'none'; img-src data:;") == true)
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
