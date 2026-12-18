import Foundation

enum AppLanguage: String, CaseIterable {
    case ko, en, ja, simplified = "zh-Hans", traditional = "zh-Hant"

    var name: String {
        switch self {
        case .ko: return "한국어"
        case .en: return "English"
        case .ja: return "日本語"
        case .simplified: return "简体中文"
        case .traditional: return "繁體中文"
        }
    }

    // Script beats region, e.g. zh-Hans-HK. Skip unsupported languages.
    static func matching(_ identifier: String) -> Self? {
        let parts = identifier.lowercased().split { $0 == "-" || $0 == "_" }
        switch parts.first {
        case "ko": return .ko
        case "en": return .en
        case "ja": return .ja
        case "zh":
            if parts.contains("hant") { return .traditional }
            if parts.contains("hans") { return .simplified }
            return parts.contains { ["tw", "hk", "mo"].contains($0) } ? .traditional : .simplified
        default: return nil
        }
    }

    private static let bundled = Bundle.main.bundleURL.pathExtension == "app"
    static let current: Self = {
        if !bundled, let override = ProcessInfo.processInfo.environment["KMC_TEST_LANGUAGE"],
           let language = matching(override) { return language }
        let preferred = bundled ? Bundle.main.preferredLocalizations : Locale.preferredLanguages
        return preferred.lazy.compactMap(matching).first ?? .en
    }()

    func shortTime(_ date: Date) -> String {
        let locale = Self.matching(Locale.current.identifier) == self ? Locale.current : Locale(identifier: rawValue)
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
    }

    // Test executables run from HotspotSwitch/. Never read from the working
    // directory of the installed app. Mac and phone requests share only immutable text.
    private static let catalogs: [Self: [String: String]] = {
        let root = bundled ? Bundle.main.resourceURL : URL(fileURLWithPath: ".", isDirectory: true)
        var result = [Self: [String: String]]()
        for language in allCases {
            guard let url = root?.appendingPathComponent(language.rawValue + ".lproj/Messages.json"),
                  let data = try? Data(contentsOf: url) else { continue }
            result[language] = try? JSONDecoder().decode([String: String].self, from: data)
        }
        return result
    }()

    static var catalogsComplete: Bool {
        guard let english = catalogs[.en], !english.isEmpty else { return false }
        return allCases.allSatisfy { language in
            guard let messages = catalogs[language], messages.keys == english.keys else { return false }
            return messages.values.allSatisfy { !$0.isEmpty }
        }
    }

    func text(_ key: String, _ arguments: String...) -> String {
        render(key, arguments)
    }

    fileprivate func render(_ key: String, _ arguments: [String]) -> String {
        var result = Self.catalogs[self]?[key] ?? Self.catalogs[.en]?[key] ?? key
        for (index, value) in arguments.enumerated() {
            result = result.replacingOccurrences(of: "{\(index)}", with: value)
        }
        return result
    }
}

func L(_ key: String, _ arguments: String...) -> String {
    AppLanguage.current.render(key, arguments)
}
