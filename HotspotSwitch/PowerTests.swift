import Foundation

@main
struct PowerTests {
    static func main() {
        func state(_ hook: HookKind = .integrated, _ service: String = "idle",
                   disabled: Bool? = false, closed: Bool? = false, paused: Bool = false,
                   active: Int = 0, seconds: Int = 0) -> PowerSnapshot {
            PowerSnapshot(hook: hook, service: service, disabled: disabled, lidClosed: closed,
                          paused: paused, active: active, seconds: seconds)
        }
        var count = 0
        func test(_ result: Bool) { precondition(result); count += 1 }
        // Simulate the separate timer, kernel property and daemon status writes.
        func pauses(_ sequence: [PowerSnapshot]) -> Int {
            var index = 0
            PowerSnapshot.waitForTimerUpdate(read: { sequence[min(index, sequence.count - 1)] },
                                             pause: { index += 1 })
            return index
        }
        var start = state()
        start.manualSeconds = 3600
        var acquiring = state(disabled: true)
        acquiring.manualSeconds = 3600
        var protected = state(.integrated, "active", disabled: true)
        protected.manualSeconds = 3600
        test(pauses([start, acquiring, protected]) == 2)
        test(pauses([protected]) == 0)
        protected.manualSeconds = -1
        test(pauses([protected]) == 0)
        test(pauses([state(.integrated, "active", disabled: true),
                     state(.integrated, "active", disabled: false), state()]) == 2)
        test(pauses([state(.integrated, "active", disabled: true, closed: true, active: 1)]) == 0)
        test(pauses([state(.integrated, "active", disabled: true, closed: true, seconds: 120)]) == 0)
        let releasingTimer = state(.integrated, "active", disabled: true, closed: true)
        test(pauses([releasingTimer, state(closed: true)]) == 1)
        test(pauses([releasingTimer]) == 24)
        test(pauses([state(.integrated, "arming"), state()]) == 1)
        test(pauses([acquiring]) == 24)
        for blocked in ["preexisting", "external-change", "thermal", "low-battery", "battery-unknown",
                        "stopped", "error", "restore-error", "missing", "wrong-owner"] {
            var failure = acquiring
            failure.service = blocked
            test(pauses([acquiring, failure]) == 1)
        }
        acquiring.stateReadable = false
        test(pauses([acquiring]) == 0)
        test(pauses([state(.integrated, "arming", paused: true)]) == 0)
        var history: [String:Any] = ["codexHistoryEnabled": true, "codexHistoryAt": 100.0, "codexHistory": "ok"]
        test(PowerSnapshot.historyStatus([:], now: 101) == nil)
        test(PowerSnapshot.historyStatus(history, now: 101) == "ok")
        test(PowerSnapshot.historyStatus(history, now: 7200) == "ok")
        test(PowerResources.Command.recoverCodex.argument == "recover-codex")
        test(PowerResources.Command.checkCodexApproval.argument == "check-codex-approval")
        test(CodexApprovalScope(response: Data("exclusive\n".utf8)) == .exclusive)
        test(CodexApprovalScope(response: Data("individual\n".utf8)) == .individual)
        test(CodexApprovalScope(response: Data("extra\nexclusive\n".utf8)) == .unavailable)
        test(CodexApprovalScope(response: Data()) == .unavailable)
        history["codexHistory"] = "checking"
        test(PowerSnapshot.historyStatus(history, now: 161) == "unavailable")
        test(PowerSnapshot.historyStatus(history, now: 80) == "unavailable")
        history["disabledProviders"] = ["codex"]
        test(PowerSnapshot.historyStatus(history, now: 101) == nil)
        test(state(.original, "missing").action == "잠자기 방지 설정…")
        test(state(.original).readyForTest)
        test(!state(.original, closed: true).readyForTest)
        test(!state(.original, closed: nil).readyForTest)
        test(!state(.original, disabled: true).readyForTest)
        test(!state(.original, "missing").readyForTest)
        test(state(.changed).action == nil)
        test(state(.integrated, "active", disabled: true).status.contains("방지 중"))
        test(!state(.integrated, "active", disabled: false).status.contains("방지 중"))
        test(state(.integrated, "thermal").status.contains("발열"))
        test(state(.integrated, "low-battery").status.contains("20%"))
        test(state(.integrated, paused: true).action?.contains("다시 시작") == true)
        test(state(.integrated, active: 3).graceSummary == nil)
        test(state(.integrated, seconds: 1199).graceSummary == "작업 후 대기 20분 남음")
        test(state(.integrated, seconds: 1).graceSummary == "작업 후 대기 1분 남음")
        test(state().graceMinutes == 20)
        test(GracePeriod.presets.contains(GracePeriod.defaultMinutes))
        test(GracePeriod.presets.allSatisfy { GracePeriod.range.contains($0) })
        test(GracePeriod.title(0) == "대기 없음")
        test(GracePeriod.title(37) == "37분")
        for value in [0, 1, 17, 20, 1440] {
            test(GracePeriod.parse(" \(value) ") == value)
            test(GracePeriod.stored(NSNumber(value: value)) == value)
            test(PowerResources.Command.grace(value).argument == "grace-\(value)")
        }
        for text in ["", "-1", "1441", "1.5", "0분", "abc", "9999999999999999999999"] {
            test(GracePeriod.parse(text) == nil)
        }
        for raw: Any? in [nil, true, false, -1, 1441, 1.5, "10"] {
            test(GracePeriod.stored(raw) == GracePeriod.defaultMinutes)
        }
        test(state().graceSummary == nil)
        test(state(active: 1, seconds: 60).graceSummary == nil)
        test(state(paused: true, seconds: 60).graceSummary == nil)
        test(state(.changed, seconds: 60).graceSummary == nil)
        test(state(.original, active: 1).working)
        test(state(.integrated, seconds: 1).working)
        test(!state(.integrated, paused: true, active: 1).working)
        test(!state(.changed, active: 1).working)
        test(!state().working)
        test(WorkProvider.allCases.map(\.name) == ["Codex", "Claude Code", "Antigravity", "Gemini CLI"])
        test(state().disabledProviders.isEmpty)
        test(ManualMode.duration(" 1 ") == .timed(1))
        test(ManualMode.duration("1440") == .timed(1440))
        for input in ["", "-1", "0", "1441", "1.5", "10분"] { test(ManualMode.duration(input) == nil) }
        test(PowerResources.Command.manual(.timed(17)).argument == "manual-17")
        test(PowerResources.Command.manual(.unlimited).argument == "manual-unlimited")
        test(PowerResources.Command.manual(.stop).argument == "manual-stop")
        test(PowerResources.Command.restoreManual.argument == "restore-manual")
        test(PowerResources.Command.provider(.claude, true).argument == "enable-claude")
        test(PowerResources.Command.provider(.gemini, false).argument == "disable-gemini")
        test(PowerSnapshot.remaining(100, now: 99.9) == 1)
        test(PowerSnapshot.remaining(100, now: 100) == 0)
        test(PowerSnapshot.remaining(-1, now: 100) == -1)
        var manual = state(.integrated, "active", disabled: true)
        manual.manualSeconds = -1
        test(manual.working && manual.protectedWork)
        manual.manualSeconds = 61
        test(manual.working && manual.protectedWork)
        var pausedManual = state(paused: true)
        pausedManual.manualSeconds = -1
        test(!pausedManual.working && !pausedManual.protectedWork)
        let closed = WorkProtectionPlan(lid: true, capacity: 100, safe: true, owner: true, paused: false)
        test(!closed.watchAngle(state()) && !closed.preCloseWork(state(), closing: true))
        test(!state(closed: true).working)
        test(!state(.original, "missing", closed: true).protectionPaused)
        test(!state(.integrated, "idle", closed: true).protectionPaused)
        test(state(.integrated, "manual-override", closed: true).protectionPaused)
        test(state(.integrated, "thermal").protectionPaused)
        test(state(.integrated, "low-battery").protectionPaused)
        test(state(.integrated, paused: true).protectionPaused)
        test(state(.changed).protectionPaused)
        test(!state(.integrated, "active", disabled: true, closed: true).protectedWork)
        test(state(.integrated, "active", disabled: true, closed: true, seconds: 1).protectedWork)
        test(state(.original, "missing", closed: true, active: 1).protectedWork)
        var sample = closed
        sample.lid = false
        sample.capacity = 20
        let domain = "test.unplug." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        test(!preferences.bool(forKey: UnplugTimer.enabledKey))
        test(UnplugTimer.minutes(in: preferences) == 10)
        test(UnplugTimer.presets == [10, 20, 30])
        preferences.set(15, forKey: UnplugTimer.minutesKey)
        test(UnplugTimer.minutes(in: preferences) == 10)
        var unplugWork = state()
        var unplug = UnplugTimer()
        test(unplug.observe(ac: true, sample: sample, work: unplugWork) == nil)
        test(unplug.observe(ac: false, sample: sample, work: unplugWork) == nil) // off by default
        unplugWork.unplugEnabled = true
        test(unplug.observe(ac: false, sample: sample, work: unplugWork) == nil)
        for minutes in UnplugTimer.presets {
            preferences.set(minutes, forKey: UnplugTimer.minutesKey)
            unplugWork.unplugMinutes = UnplugTimer.minutes(in: preferences)
            unplug = UnplugTimer()
            test(unplug.observe(ac: false, sample: sample, work: unplugWork) == nil) // launch on battery
            test(unplug.observe(ac: true, sample: sample, work: unplugWork) == nil)
            test(unplug.observe(ac: false, sample: sample, work: unplugWork) == .unplug(minutes))
            test(PowerResources.Command.unplug(minutes).argument == "unplug-\(minutes)")
            test(unplug.observe(ac: false, sample: closed, work: unplugWork) == nil)
            test(unplug.observe(ac: true, sample: sample, work: unplugWork, pending: .unplug(minutes)) == .endUnplug)
        }
        test(unplug.observe(ac: nil, sample: sample, work: unplugWork) == nil)
        test(unplug.observe(ac: false, sample: sample, work: unplugWork) == nil)
        test(PowerResources.Command.endUnplug.argument == "unplug-stop")
        var automatic = state(.integrated, "active", disabled: true, closed: true)
        automatic.unplugEnabled = true
        automatic.unplugSeconds = 600
        test(automatic.working && automatic.protectedWork && automatic.manualSeconds == 0)
        test(unplug.observe(ac: true, sample: closed, work: automatic) == .endUnplug)
        test(unplug.observe(ac: false, sample: closed, work: automatic, pending: .endUnplug) == .unplug(10))
        for var takenOver in [state(active: 1), state(seconds: 1200), manual] {
            takenOver.unplugEnabled = true
            _ = unplug.observe(ac: true, sample: closed, work: takenOver)
            test(unplug.observe(ac: false, sample: closed, work: takenOver, pending: .endUnplug) == nil)
        }
        automatic.unplugEnabled = false
        test(unplug.observe(ac: false, sample: closed, work: automatic) == .endUnplug)
        var waiting = state()
        waiting.unplugSeconds = 60
        test(!waiting.canMaintain && pauses([waiting, automatic]) == 1)
        for var blocked in [state(active: 1), state(seconds: 1), manual, waiting,
                            state(.changed), state(.integrated, "missing"), state(paused: true)] {
            blocked.unplugEnabled = true
            _ = unplug.observe(ac: true, sample: sample, work: blocked)
            test(unplug.observe(ac: false, sample: sample, work: blocked) == nil)
        }
        for capacity in [nil, 19, 101] as [Int?] {
            var unsafe = sample
            unsafe.capacity = capacity
            _ = unplug.observe(ac: true, sample: unsafe, work: unplugWork)
            test(unplug.observe(ac: false, sample: unsafe, work: unplugWork) == nil)
        }
        for invalid in ["owner", "thermal", "paused"] {
            var unsafe = sample
            unsafe.owner = invalid != "owner"
            unsafe.safe = invalid != "thermal"
            unsafe.paused = invalid == "paused"
            _ = unplug.observe(ac: true, sample: unsafe, work: unplugWork)
            test(unplug.observe(ac: false, sample: unsafe, work: unplugWork) == nil)
        }
        test(!sample.preCloseWork(state(), closing: true))
        test(WorkProtectionPlan.approaching(previous: 86, angle: 36))
        test(WorkProtectionPlan.approaching(previous: 38, angle: 33))
        test(!WorkProtectionPlan.approaching(previous: 70, angle: 58))
        test(!WorkProtectionPlan.approaching(previous: -1, angle: 29))
        test(!WorkProtectionPlan.approaching(previous: 40, angle: 40))
        test(!WorkProtectionPlan.approaching(previous: 40, angle: 39))
        test(!WorkProtectionPlan.approaching(previous: 35, angle: 40))
        test(!WorkProtectionPlan.approaching(previous: 10, angle: -1))
        test(WorkProtectionPlan.approaching(previous: 60, angle: 0))
        test(PowerSnapshot.providers(["old":["turn":"123"],
             "m":["provider":"claude"], "s":["provider":"claude"],
             "invalid":["provider":"other"]]) == [.codex, .claude])
        test(PowerResources.Command.syncLid.argument == "sync-lid")
        let job = state(active: 1)
        test(PowerSnapshot.ownsRequest(mode: S_IFIFO | 0o200, owner: 734, user: 734))
        test(!PowerSnapshot.ownsRequest(mode: S_IFIFO | 0o200, owner: 735, user: 734))
        test(!PowerSnapshot.ownsRequest(mode: S_IFREG | 0o200, owner: 734, user: 734))
        test(!PowerSnapshot.ownsRequest(mode: S_IFIFO | 0o222, owner: 734, user: 734))
        test(state(.integrated, "wrong-owner").needsRepair && state(.integrated, "wrong-owner").protectionPaused)
        test(state(.integrated, "stale").needsRepair && state(.integrated, "stopped").needsRepair)
        var workOnly = sample
        test(!workOnly.watchAngle(state()))
        test(workOnly.watchAngle(job) && workOnly.preCloseWork(job, closing: true))
        var task = job
        test(!workOnly.needsIdleProtection(task)) // No deadline to enforce.
        task.nextExpiry = 7200
        test(workOnly.needsIdleProtection(task))
        test(!task.protectedWork)
        task.idleSleepPrevented = true
        test(task.protectedWork && task.status == L("Keeping Mac awake"))
        for service in ["stale", "external-change", "low-battery", "thermal", "missing", "wrong-owner"] {
            var blocked = task
            blocked.service = service
            test(!workOnly.needsIdleProtection(blocked) && !blocked.idleProtectionActive)
        }
        for change: (inout WorkProtectionPlan) -> Void in [
            { $0.capacity = 19 }, { $0.capacity = nil }, { $0.safe = false },
            { $0.owner = false }, { $0.paused = true }, { $0.lid = nil }, { $0.lid = true }
        ] {
            var blocked = workOnly
            change(&blocked)
            test(!blocked.needsIdleProtection(task))
        }
        test(!workOnly.needsIdleProtection(state(seconds: 1200)))
        test(!workOnly.needsIdleProtection(state()))
        var timedTask = task
        timedTask.manualSeconds = 90
        test(workOnly.needsIdleProtection(timedTask))
        timedTask.manualSeconds = -1
        test(workOnly.needsIdleProtection(timedTask))
        timedTask.manualSeconds = 0
        test(workOnly.needsIdleProtection(timedTask) && timedTask.idleProtectionActive)
        timedTask.nextExpiry = nil
        test(!workOnly.needsIdleProtection(timedTask) && !timedTask.idleProtectionActive)
        var lease = IdleSleepLease()
        var renewals = 0, releases = 0
        func poll(_ now: TimeInterval, _ needed: Bool, success: Bool = true) -> Bool {
            lease.update(needed: needed, now: now, renew: { renewals += 1; return success },
                         release: { releases += 1 })
            return lease.held(at: now)
        }
        test(!poll(0, false) && renewals == 0 && releases == 0)
        test(!poll(1, true, success: false) && !poll(2, false) && releases == 0)
        test(poll(3, true) && poll(12, true) && renewals == 2)
        test(poll(13, true) && renewals == 3)
        test(poll(23, true, success: false) && lease.held(at: 42) && !lease.held(at: 43))
        test(poll(44, true) && !poll(45, false) && !poll(46, false) && releases == 1)
        test(poll(47, true) && !poll(48, false) && releases == 2)
        workOnly.lid = true
        test(!workOnly.preCloseWork(job, closing: true))
        let oldTasks: [String:Any] = ["active": ["old": ["expires": 100.0]], "graceMinutes": 20]
        test(PowerSnapshot.tasks(oldTasks, now: 99, closed: true).active.count == 1)
        test(PowerSnapshot.tasks(oldTasks, now: 100, closed: true).active.isEmpty)
        test(PowerSnapshot.tasks(oldTasks, now: 200, closed: true).until == 1300)
        test(PowerSnapshot.tasks(oldTasks, now: 200, closed: false).until == 0)
        var expiring = state(active: 1)
        expiring.nextExpiry = 800
        test(expiring.expiring(at: 199) == nil && expiring.expiring(at: 200) == 10)
        test(expiring.expiring(at: 799) == 1 && expiring.expiring(at: 800) == nil)
        expiring.manualSeconds = -1
        test(expiring.expiring(at: 200) == nil)
        test(state().serviceReady && !state(.integrated, "missing").serviceReady)
        test(PowerResources.Command.manual(.extend).argument == "manual-extend")
        test(PowerResources.Command.manual(.add30).argument == "manual-add-30")
        test(PowerResources.Command.manual(.add60).argument == "manual-add-60")
        test(state().canMaintain && !job.canMaintain && !state(closed: true).canMaintain)
        test(!state(seconds: 20).canMaintain && !manual.canMaintain)
        var recovering = state()
        recovering.codexHistory = "checking"
        test(!recovering.canMaintain)
        var unreadable = state()
        unreadable.stateReadable = false
        test(!unreadable.canMaintain)
        // The app may restart with externally managed sleep prevention. Helper
        // replacement/removal still follows the stricter maintenance policy.
        let other = state(.integrated, "preexisting", disabled: true)
        test(other.updateDelay == nil && !other.canMaintain)
        test(state(disabled: true).updateDelay == nil)
        test(state().updateDelay == nil && state(.integrated, "missing").updateDelay == nil)
        var timed = other
        timed.manualSeconds = 60
        var unlimited = other
        unlimited.manualSeconds = -1
        var onBattery = other
        onBattery.unplugSeconds = 600
        let updating = [job, state(.integrated, "preexisting", disabled: true, active: 2),
                        timed, unlimited, onBattery, state(seconds: 1), state(closed: true),
                        state(closed: nil), unreadable, recovering, state(.integrated, "arming"),
                        state(.integrated, "active", disabled: true), state(.integrated, "stopping"),
                        state(.integrated, "restore-error")]
        var current = state()
        var reads = 0, installs = 0
        var menuTransitions = [Bool]()
        let updates = AppUpdates(power: { reads += 1; return current })
        updates.refreshMenu = { [weak updates] in
            if let updates { menuTransitions.append(updates.waiting) }
        }
        for sample in updating {
            current = sample
            updates.check()
            test(reads == 0 && !updates.waiting && sample.updateDelay != nil)
        }
        // A task starts during download. Only a fresh, safe snapshot can
        // resume the approved installation, once, even after repeat clicks.
        current = job
        test(updates.postponeIfNeeded { installs += 1 })
        test(updates.waiting && menuTransitions == [true])
        for sample in updating {
            current = sample
            let previousReads = reads
            updates.check()
            test(reads == previousReads + 1)
            updates.resumeIfReady()
            test(reads == previousReads + 2 && installs == 0 && updates.waiting)
            test(menuTransitions == [true])
        }
        current = other
        updates.resumeIfReady()
        updates.resumeIfReady()
        test(installs == 1 && !updates.waiting)
        test(!updates.postponeIfNeeded { installs += 1 })
        test(menuTransitions == [true, false])
        current = timed
        test(updates.postponeIfNeeded { installs += 1 })
        updates.clearPendingInstall()
        updates.clearPendingInstall()
        current = state()
        updates.resumeIfReady()
        test(installs == 1 && !updates.waiting)
        test(menuTransitions == [true, false, true, false])
        current = job
        test(updates.postponeIfNeeded { installs += 1 })
        current = other
        updates.check()
        updates.resumeIfReady()
        test(installs == 2 && !updates.waiting && menuTransitions.suffix(2) == [true, false])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        test(PowerSnapshot.loadState(file)?.isEmpty == true)
        try! Data(#"{"active":{},"manualUntil":-1,"until":0}"#.utf8).write(to: file)
        test(PowerSnapshot.loadState(file) != nil)
        try! Data(#"{"active":[]}"#.utf8).write(to: file)
        test(PowerSnapshot.loadState(file) == nil)
        try! FileManager.default.removeItem(at: file)
        var info: [String:Any] = ["SUFeedURL": "https://localhost/appcast.xml",
            "SUPublicEDKey": Data(repeating: 1, count: 32).base64EncodedString(),
            "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true,
            "SURequireFeedBundleIdentifier": true, "SUAllowsPackageUpdates": true]
        test(UpdatePolicy.configured(info))
        for key in info.keys {
            test(!UpdatePolicy.configured(info.filter { $0.key != key }))
        }
        info["SUFeedURL"] = "http://localhost/appcast.xml"
        test(!UpdatePolicy.configured(info))
        var moving = LidTransition()
        var battery = sample
        test(battery.watchAngle(job))
        test(moving.next(battery, work: job, closing: false) == .sync)
        test(moving.next(battery, work: job, closing: false) == .idle)
        test(!battery.watchAngle(state()))
        test(!battery.watchAngle(state(seconds: 900)))
        test(!battery.watchAngle(state(paused: true, active: 1)))
        test(!battery.preCloseWork(state(seconds: 900), closing: true))
        test(!battery.preCloseWork(state(.changed, active: 1), closing: true))
        test(!battery.preCloseWork(manual, closing: true))
        test(!battery.preCloseWork(job, closing: false))
        test(moving.next(battery, work: job, closing: true) == .arm)
        test(moving.next(battery, work: job, closing: true) == .idle)
        test(moving.next(battery, work: job, closing: false) == .sync) // aborted close
        test(moving.next(battery, work: job, closing: true) == .arm)
        battery.lid = true
        test(moving.next(battery, work: job, closing: false) == .sync)
        test(moving.next(battery, work: job, closing: false) == .idle)
        battery.lid = false
        test(moving.next(battery, work: job, closing: false) == .sync)
        test(moving.next(battery, work: job, closing: false) == .idle)
        battery.capacity = 19
        test(!battery.watchAngle(job))
        battery.capacity = 90
        battery.safe = false
        test(!battery.preCloseWork(job, closing: true))
        battery.safe = true
        battery.owner = false
        test(!battery.preCloseWork(job, closing: true))
        let blockers: [(inout WorkProtectionPlan) -> Void] = [
            { $0.lid = true }, { $0.lid = nil },
            { $0.owner = false }, { $0.safe = false }, { $0.paused = true },
            { $0.capacity = nil }, { $0.capacity = 19 }, { $0.capacity = 101 }
        ]
        for block in blockers {
            var blocked = sample
            block(&blocked)
            test(!blocked.watchAngle(job) && !blocked.preCloseWork(job, closing: true))
            test(!blocked.needsIdleProtection(task))
        }
        test(PowerSnapshot.token(["2":["turn":"one"], "3":["turn":"three"], "20":["turn":"two"]]) == "f06c4d15eb9ff6fa0867ac388b92d441")
        test(PowerSnapshot.token([:]) == nil && PowerSnapshot.token(["bad":1]) == nil)
        test(PowerSnapshot.serviceState("active 20\n", installed: true, now: 30) == "active")
        test(PowerSnapshot.serviceState("active 20\n", installed: true, now: 60) == "stale")
        test(PowerSnapshot.serviceState("active 20\n", installed: false, now: 22) == "missing")
        print("\(count) integrated menu state checks passed")
    }
}
