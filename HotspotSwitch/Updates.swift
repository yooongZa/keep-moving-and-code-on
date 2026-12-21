import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

extension PowerSnapshot {
    var canMaintain: Bool {
        stateReadable && codexHistory != "checking" && lidClosed == false &&
            active == 0 && manualSeconds == 0 && unplugSeconds == 0 && seconds == 0 &&
            disabled == false && !["active", "arming"].contains(service)
    }
}

enum UpdatePolicy {
    static func configured(_ info: [String: Any]) -> Bool {
        guard let feed = info["SUFeedURL"] as? String, let url = URL(string: feed),
              url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil,
              let key = info["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32 else { return false }
        return ["SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction", "SURequireFeedBundleIdentifier",
                "SUAllowsPackageUpdates"].allSatisfy { info[$0] as? Bool == true }
    }
}

// Developer builds do not contact a server. Only a build with an explicit
// signed feed and a pinned public key can create an updater.
@MainActor final class AppUpdates: NSObject {
    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController?
    private var pending: Timer?
    #endif
    var configured: Bool {
        #if canImport(Sparkle)
        controller != nil
        #else
        false
        #endif
    }
    func start() {
        #if canImport(Sparkle)
        guard UpdatePolicy.configured(Bundle.main.infoDictionary ?? [:]) else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        #endif
    }
    func check() {
        #if canImport(Sparkle)
        if PowerSnapshot.read().canMaintain { controller?.checkForUpdates(nil) }
        #endif
    }
}

#if canImport(Sparkle)
extension AppUpdates: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard PowerSnapshot.read().canMaintain else {
            throw NSError(domain: "KeepMoving.Update", code: 1, userInfo: [NSLocalizedDescriptionKey:
                L("Open the lid and try again after your tasks finish.")])
        }
    }
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        try self.updater(updater, mayPerform: updateCheck)
    }
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock install: @escaping () -> Void) -> Bool {
        guard !PowerSnapshot.read().canMaintain else { return false }
        pending?.invalidate()
        pending = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { timer in
            if PowerSnapshot.read().canMaintain {
                timer.invalidate()
                install()
            }
        }
        return true
    }
}
#endif
