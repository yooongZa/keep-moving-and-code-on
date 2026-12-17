import Foundation

// Only built-in copy goes into the page. Network names, user preferences and
// request data never become HTML or part of a shortcut.
enum PhoneShortcut: String, CaseIterable, Identifiable {
    case automation = "27", action = "26"
    var id: String { rawValue }
    var label: String { self == .automation ? L("iOS 27 이상", "iOS 27 or later") : L("iOS 26 이하", "iOS 26 or earlier") }
    var name: String { self == .automation ? "HotspotSwitch Wi-Fi" : "HotspotSwitch On" }
    var fileName: String { name + ".shortcut" }
    var download: String { rawValue + ".shortcut" }
    static let summary = L("Wi-Fi가 끊기면 iPhone이 핫스팟을 켭니다.", "Your iPhone turns on Personal Hotspot when Wi-Fi disconnects.")
    static let anyNetwork = L("네트워크 중 아무거나", "Any Network")

    var steps: [(String, String)] {
        let add = (L("단축어 추가", "Add the shortcut"), L("Safari 다운로드 → \(name)", "Safari Downloads → \(name)"))
        switch self {
        case .automation:
            return [
                add,
                (L("Wi-Fi 조건 확인", "Check the Wi-Fi trigger"), L("\(Self.anyNetwork) → 연결 해제될 때", "\(Self.anyNetwork) → Is Disconnected")),
                (L("자동화 켜기", "Enable the automation"), L("단축어 편집에서 ‘즉시 실행’을 선택하고 자동화를 켜세요.", "Edit the shortcut, choose Run Immediately, then enable the automation."))
            ]
        case .action:
            return [
                add,
                (L("Wi-Fi 자동화 만들기", "Create a Wi-Fi automation"), L("단축어 앱 → 자동화 → + → Wi-Fi → \(Self.anyNetwork)", "Shortcuts → Automation → + → Wi-Fi → \(Self.anyNetwork)")),
                (L("단축어 연결", "Choose the shortcut"), L("연결 해제될 때 → 즉시 실행 → 다음 → \(name)", "Is Disconnected → Run Immediately → Next → \(name)"))
            ]
        }
    }

    var manualSteps: [(String, String)] {
        let conditions = L("\(Self.anyNetwork) → 연결 해제될 때 → 즉시 실행", "\(Self.anyNetwork) → Is Disconnected → Run Immediately")
        switch self {
        case .automation:
            return [
                (L("단축어 만들기", "Create a shortcut"), L("단축어 앱 → + → 개인용 핫스팟 설정 → 켬", "Shortcuts → + → Set Personal Hotspot → On")),
                (L("Wi-Fi 조건 추가", "Add a Wi-Fi trigger"), L("편집 → 자동화 → Wi-Fi → \(conditions)", "Edit → Automation → Wi-Fi → \(conditions)")),
                (L("자동화 켜기", "Enable the automation"), L("자동화를 켜고 단축어를 저장하세요.", "Enable the automation and save the shortcut."))
            ]
        case .action:
            return [
                (L("자동화 만들기", "Create an automation"), L("단축어 앱 → 자동화 → + → Wi-Fi", "Shortcuts → Automation → + → Wi-Fi")),
                (L("실행 조건 선택", "Choose when it runs"), L("\(conditions) → 다음", "\(conditions) → Next")),
                (L("핫스팟 켜기", "Turn on Personal Hotspot"), L("새로운 빈 자동화 → 개인용 핫스팟 설정 → 켬 → 완료", "New Blank Automation → Set Personal Hotspot → On → Done"))
            ]
        }
    }

    func file(in folder: URL?) -> URL? {
        guard let url = folder?.appendingPathComponent(fileName),
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }

    var page: String {
        let items = steps.map { "<li><strong>\($0.0)</strong><p>\($0.1)</p></li>" }.joined()
        return """
        <!doctype html><html lang="\(L("ko", "en"))"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(L("iPhone 자동화 설정", "iPhone Automation")) · KEEP MOVING AND CODE ON</title>
        <style>
        :root{color-scheme:light dark;--blue:#075dc5;--muted:#515764;--tint:#edf5ff;--line:#dfe3eb}
        @media(prefers-color-scheme:dark){:root{--blue:#84bcff;--muted:#c2c7d2;--tint:#17283b;--line:#3a414d}}
        body{font:1rem/1.52 -apple-system,BlinkMacSystemFont,sans-serif;margin:0 auto;max-width:31rem;
        padding:1.4rem 1.2rem 2rem;word-break:keep-all;overflow-wrap:anywhere;-webkit-text-size-adjust:100%}
        header{color:var(--blue);font-weight:700;font-size:.91rem}
        h1{font-size:1.55rem;letter-spacing:-.04em;margin:.55rem 0 .25rem}
        p{color:var(--muted);margin:.25rem 0 0}nav{margin:1.25rem 0 1rem;display:flex;border:1px solid var(--line);
        border-radius:.8rem;padding:.2rem}a,b{display:block;text-decoration:none;text-align:center;padding:.65rem .25rem;
        font-weight:600;border-radius:.62rem;flex:1;font-size:.94rem;color:inherit;min-height:44px;box-sizing:border-box}
        b{color:var(--blue);background:var(--tint)}
        .get{background:#0661ce;color:white;padding:.86rem .45rem;font-size:1.04rem}
        small{display:block;color:var(--muted);text-align:center;margin-top:.45rem;font-size:.84rem}
        ol{counter-reset:step;list-style:none;padding:0;margin:1rem 0 0}
        li{position:relative;padding:.8rem 0 .8rem 2.3rem}li+li{border-top:1px solid var(--line)}
        li:before{counter-increment:step;content:counter(step);position:absolute;left:0;top:.82rem;
        width:1.62rem;line-height:1.62rem;border-radius:50%;text-align:center;background:var(--tint);
        color:var(--blue);font-size:.86rem;font-weight:700}li p{font-size:.93rem}
        </style></head><body>
        <header>KEEP MOVING AND CODE ON</header>
        <h1>\(L("iPhone 핫스팟 자동화", "Automate Personal Hotspot"))</h1><p>\(Self.summary)</p>
        <nav aria-label="\(L("iOS 버전", "iOS version"))">\(Self.allCases.map {
            $0 == self ? "<b aria-current=\"page\">\($0.label)</b>" : "<a href=\"\($0.rawValue)\">\($0.label)</a>"
        }.joined())</nav>
        <a class="get" href="\(download)" download="\(fileName)">\(L("단축어 받기", "Get Shortcut"))</a>
        <small>\(L("파일을 받는 동안 Mac의 QR 창을 열어 두세요.", "Keep the QR window open on your Mac until the download finishes."))</small>
        <ol role="list">\(items)</ol>
        </body></html>
        """
    }
}
