import Foundation

enum AppLanguage {
    static let isKorean: Bool = {
        if let override = ProcessInfo.processInfo.environment["KMC_TEST_LANGUAGE"],
           ["ko", "en"].contains(override) { return override == "ko" }
        // A bundled app honors the language selected for it in System Settings.
        // Standalone test binaries have no localization resources.
        let bundle = Bundle.main
        let preferred = bundle.localizations.contains("ko")
            ? bundle.preferredLocalizations.first : Locale.preferredLanguages.first
        return preferred?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first == "ko"
    }()
}

func L(_ korean: String, _ english: String) -> String {
    AppLanguage.isKorean ? korean : english
}
