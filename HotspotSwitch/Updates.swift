import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

extension PowerSnapshot {
    // Only this app's work and protection need to finish before a restart.
    // SleepDisabled may belong to the user or another app.
    var updateDelay: String? {
        guard stateReadable, codexHistory != "checking", lidClosed != nil else {
            return L("Waiting to install while task status is checked.")
        }
        if active > 0 { return L("The update will install after your tasks finish.") }
        if manualSeconds != 0 || unplugSeconds != 0 {
            return L("The update will install after the Keep Awake timer ends.")
        }
        if seconds > 0 { return L("Waiting for the post-task delay to end before installing.") }
        if lidClosed == true { return L("Open the lid to continue installing the update.") }
        if ["active", "arming", "stopping", "restore-error"].contains(service) {
            return L("Waiting for Keep Awake to finish before installing.")
        }
        return nil
    }

    // Changing or removing the helper still requires the original power checks.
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
    #endif
    private let power: () -> PowerSnapshot
    private var retry: Timer?
    private var pendingInstall: (() -> Void)?
    var waiting: Bool { pendingInstall != nil }
    var notify: ((String) -> Void)?

    init(power: @escaping () -> PowerSnapshot = { PowerSnapshot.read() }) {
        self.power = power
    }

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
        // Sparkle can only run one session. A waiting update has already been
        // checked, downloaded and approved. Report its status on repeat clicks.
        if waiting {
            resumeIfReady(reportDelay: true)
            return
        }
        #if canImport(Sparkle)
        controller?.checkForUpdates(nil)
        #endif
    }

    func postponeIfNeeded(_ install: @escaping () -> Void) -> Bool {
        clearPendingInstall()
        guard let reason = power().updateDelay else { return false }
        pendingInstall = install
        retry = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.resumeIfReady()
            }
        }
        notify?(reason)
        return true
    }

    func resumeIfReady(reportDelay: Bool = false) {
        guard let install = pendingInstall else { return }
        if let reason = power().updateDelay {
            if reportDelay { notify?(reason) }
            return
        }
        clearPendingInstall()
        install()
    }

    func clearPendingInstall() {
        retry?.invalidate()
        retry = nil
        pendingInstall = nil
    }
}

#if canImport(Sparkle)
extension AppUpdates: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock install: @escaping () -> Void) -> Bool {
        guard postponeIfNeeded(install) else { return false }
        // Hide the consumed Install and Relaunch button while the app waits.
        controller?.userDriver.dismissUpdateInstallation()
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        clearPendingInstall()
    }
}
#endif
