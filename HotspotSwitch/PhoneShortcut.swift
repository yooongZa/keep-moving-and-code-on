import Foundation

// Only built-in copy goes into the page. Network names, user preferences and
// request data never become HTML or part of a shortcut.
enum PhoneShortcut: String, CaseIterable, Identifiable {
    case automation = "27", action = "26"
    var id: String { rawValue }
    var guide: PhoneGuide { PhoneGuide(variant: self, language: .current) }
    func label(in language: AppLanguage) -> String {
        self == .automation ? language.text("iOS 27 or later") : language.text("iOS 26 or earlier")
    }
    var name: String { self == .automation ? "HotspotSwitch Wi-Fi" : "HotspotSwitch On" }
    var fileName: String { name + ".shortcut" }
    var download: String { rawValue + ".shortcut" }

    func file(in folder: URL?) -> URL? {
        guard let url = folder?.appendingPathComponent(fileName),
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }
}

struct PhoneGuide {
    let variant: PhoneShortcut
    let language: AppLanguage

    var summary: String { language.text("Your iPhone turns on Personal Hotspot when Wi-Fi disconnects.") }
    private var anyNetwork: String { language.text("Any Network") }
    var testInstructions: String { language.text("With Personal Hotspot off, connect your iPhone to Wi-Fi, then disconnect. Personal Hotspot should turn on.") }

    var manualNote: String? {
        guard variant == .automation else { return nil }
        return language.text("If your shortcut already has an Is Disconnected trigger, touch and hold the shortcut, tap Edit and go to step 3.")
    }

    private var openTrigger: String { language.text("Tap the blue arrow (›) next to Is Disconnected.") }
    private var setSwitches: String { language.text("Turn on the first two switches (Run After Connection Interruption and Is Active). Turn off Confirm Before Run.") }
    private var enableAutomation: (String, String) {
        (language.text("Enable the automation"), openTrigger + " " + setSwitches)
    }

    var checkSetup: String {
        switch variant {
        case .automation:
            return language.text("Check that “Automation is turned off” has disappeared.")
        case .action:
            return language.text("In the Automation tab, check that the Wi-Fi automation is set to Run Immediately.")
        }
    }

    // Keep the Mac QR panel brief. The phone page carries the detailed steps.
    var qrSteps: [String] {
        [
            language.text("Scan the QR code with your iPhone"),
            language.text("Add “{0}”", variant.name),
            variant == .automation ? language.text("Enable the automation in Shortcuts")
                                   : language.text("Create a Wi-Fi automation")
        ]
    }

    var manualSteps: [(String, String)] {
        let conditions = language.text("{0} → Is Disconnected", anyNetwork)
        switch variant {
        case .automation:
            return [
                (language.text("Create a shortcut"), language.text("Shortcuts → + → Set Personal Hotspot → On")),
                (language.text("Add a Wi-Fi trigger"), language.text("Edit → Automation → Wi-Fi → {0}", conditions)),
                enableAutomation
            ]
        case .action:
            return [
                (language.text("Create an automation"), language.text("Shortcuts → Automation → + → Wi-Fi")),
                (language.text("Choose when it runs"), language.text("{0} → Run Immediately → Next", conditions)),
                (language.text("Turn on Personal Hotspot"), language.text("New Blank Automation → Set Personal Hotspot → On → Done"))
            ]
        }
    }

    func page(guideFolder: URL?) -> String {
        // Inline both examples so the guide remains visible after the Mac stops sharing.
        func image(_ name: String, alt: String) -> String {
            guard let url = guideFolder?.appendingPathComponent(name),
                  let data = try? Data(contentsOf: url), !data.isEmpty else { return "" }
            return #"<img alt="\#(alt)" src="data:image/webp;base64,\#(data.base64EncodedString())">"#
        }

        func triggerExample() -> String {
            let alt = anyNetwork + " · " + language.text("The arrow next to Is Disconnected is circled in red.")
            if language == .ko { return image("wifi-trigger.webp", alt: alt) }
            return """
            <div class="example trigger" role="img" aria-label="\(alt)">
              <div>\(language.text("Automation is turned off"))</div>
              <span>\(anyNetwork)</span> <span>\(language.text("Is Disconnected")) <i>›</i></span>
            </div>
            """
        }

        func switchExample() -> String {
            let alt = setSwitches
            if language == .ko { return image("wifi-switches.webp", alt: alt) }
            let on = language.text("On"), off = language.text("Off")
            return """
            <div class="example switches" role="img" aria-label="\(alt)">
              <div>\(language.text("Run After Connection Interruption"))<span>\(on)</span></div>
              <div>\(language.text("Is Active"))<span>\(on)</span></div>
              <div>\(language.text("Confirm Before Run"))<span>\(off)</span></div>
            </div>
            """
        }

        let languages = AppLanguage.allCases.map { choice in
            let current = choice == language ? " aria-current=\"true\"" : ""
            return """
            <a lang="\(choice.rawValue)" href="?lang=\(choice.rawValue)"\(current)>\(choice.name)</a>
            """
        }.joined()
        let versions = PhoneShortcut.allCases.map { choice in
            let label = choice.label(in: language)
            if choice == variant { return "<b aria-current=\"page\">\(label)</b>" }
            return "<a href=\"\(choice.rawValue)?lang=\(language.rawValue)\">\(label)</a>"
        }.joined()
        let remainingSteps: String
        switch variant {
        case .automation:
            let encodedName = variant.name.replacingOccurrences(of: " ", with: "%20")
            let trigger = triggerExample()
            let switches = switchExample()
            // Keep full control names in the image descriptions and text-only fallback.
            let arrowHint = trigger.isEmpty ? anyNetwork + " · " + openTrigger
                : language.text("Tap the arrow (›) next to Is Disconnected.")
            let switchHint = switches.isEmpty ? setSwitches
                : language.text("Turn on the top two switches and turn off the last one.")
            remainingSteps = """
            <li class="action">
              <a class="edit" href="shortcuts://open-shortcut?name=\(encodedName)">\(language.text("Open Added Shortcut"))</a>
              <p>\(language.text("Or touch and hold {0} in Shortcuts → Edit", variant.name))</p>
            </li>
            <li><strong>\(language.text("Enable the automation"))</strong>
              <p>\(arrowHint)</p>
              \(trigger)
              <p>\(switchHint)</p>
              \(switches)
            </li>
            """
        case .action:
            remainingSteps = """
            <li><strong>\(language.text("Create a Wi-Fi automation"))</strong>
              <p>\(language.text("Shortcuts → Automation → + → Wi-Fi → {0}", anyNetwork))</p>
            </li>
            <li><strong>\(language.text("Choose the shortcut"))</strong>
              <p>\(language.text("Is Disconnected → Run Immediately → Next → {0}", variant.name))</p>
            </li>
            """
        }
        return """
        <!doctype html><html lang="\(language.rawValue)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(language.text("iPhone Automation")) · KEEP MOVING AND CODE ON</title>
        <style>
        :root{color-scheme:light dark;--blue:#075dc5;--muted:#515764;--tint:#edf5ff;--line:#dfe3eb}
        @media(prefers-color-scheme:dark){:root{--blue:#84bcff;--muted:#c2c7d2;--tint:#17283b;--line:#3a414d}}
        body{font:1rem/1.52 -apple-system,BlinkMacSystemFont,sans-serif;margin:0 auto;max-width:31rem;
        padding:.75rem 1.2rem 1.5rem;word-break:keep-all;overflow-wrap:anywhere;-webkit-text-size-adjust:100%}
        :lang(zh),:lang(ja){word-break:normal}
        header{display:flex;align-items:center;gap:.5rem;flex-wrap:wrap}
        details{color:var(--blue);font-weight:600;margin-left:auto}details[open]{width:100%}
        summary{cursor:pointer;min-height:44px;line-height:44px;text-align:right;font-size:.88rem}
        details:not([open]) div{display:none}
        details[open] div{display:grid;grid-template-columns:repeat(3,1fr);gap:.25rem}
        details a[aria-current]{background:var(--tint)}
        h1{font-size:1.32rem;letter-spacing:-.035em;margin:0;text-wrap:balance}
        @media(max-width:340px){h1:lang(ja){font-size:1.15rem}.trigger:lang(ja) div{font-size:.81rem}}
        p{color:var(--muted);margin:.4rem 0 0;text-wrap:pretty}nav{margin:.5rem 0 .2rem;display:flex;border:1px solid var(--line);
        border-radius:.8rem;padding:.2rem}a,b{display:block;text-decoration:none;text-align:center;padding:.65rem .25rem;
        font-weight:600;border-radius:.62rem;flex:1;font-size:.94rem;color:inherit;min-height:44px;box-sizing:border-box}
        b,.edit{color:var(--blue);background:var(--tint)}
        .get{background:#0661ce;color:white}
        .action a{font-size:1rem;padding:.7rem .45rem}
        .action:before{top:1.47rem}
        ol{counter-reset:step;list-style:none;padding:0;margin:.35rem 0}
        li{position:relative;padding:.8rem 0 .8rem 2.3rem}li+li{border-top:1px solid var(--line)}
        li:before{counter-increment:step;content:counter(step);position:absolute;left:0;top:.82rem;
        width:1.62rem;line-height:1.62rem;border-radius:50%;text-align:center;background:var(--tint);
        color:var(--blue);font-size:.86rem;font-weight:700}li p{font-size:.93rem}
        li img,.example{display:block;width:calc(100% + 2.3rem);height:auto;margin:.7rem 0 0 -2.3rem;border-radius:.6rem}
        li img+p,.example+p{margin-top:1rem}
        .example{box-sizing:border-box;background:#262629;color:white;font-size:.88rem;line-height:1.35}
        .trigger{background:#09090a;border:2px dashed #54545a;color:#59b6ff;padding:.7rem .85rem 1rem}
        .trigger div{background:#252528;color:white;padding:.45rem .7rem;border-radius:1.1rem;margin-bottom:.85rem}
        .trigger span{display:inline-block;margin:.2rem .3rem 0 0;padding:.16rem .3rem;background:#112232;border-radius:.35rem}
        .trigger i{display:inline-block;width:1.15rem;line-height:1.15rem;text-align:center;font-style:normal;
        font-size:1.25rem;border:2px solid currentColor;outline:3px solid #ff625c;outline-offset:4px;border-radius:50%;margin:0 .4rem}
        .switches{position:relative;padding:.35rem 0}
        .switches div,.switches span{display:flex;align-items:center;gap:.6rem}
        .switches div{justify-content:space-between;padding:.56rem 1.1rem}
        .switches div+div{border-top:1px solid #46464a}
        .switches span{color:#ccc;font-size:.78rem;white-space:nowrap}
        .switches span:after{content:"";width:2.4rem;height:1.4rem;border-radius:1rem;
        background:radial-gradient(circle at 1.7rem 50%,white .56rem,transparent .61rem),#31c858}
        .switches div:last-child span:after{background:radial-gradient(circle at .7rem 50%,white .56rem,transparent .61rem),#696970}
        .switches:after{content:"";position:absolute;inset:.35rem .6rem .35rem auto;width:3.05rem;
        border:3px solid #ff625c;border-radius:1.6rem}
        </style></head><body>
        <header><h1>\(language.text("Automate Personal Hotspot"))</h1>
        <details><summary aria-label="\(language.text("Language")) · \(language.name)">\(language.name)</summary>
        <div>\(languages)<a href="\(variant.rawValue)">\(language.text("Automatic"))</a></div></details></header>
        <nav aria-label="\(language.text("iOS version"))">\(versions)</nav>
        <ol role="list">
          <li class="action">
            <a class="get" href="\(variant.download)" download="\(variant.fileName)">\(language.text("Get Shortcut"))</a>
            <p>\(language.text("Safari Downloads → Open file → Add Shortcut"))</p>
          </li>
          \(remainingSteps)
        </ol>
        </body></html>
        """
    }
}
