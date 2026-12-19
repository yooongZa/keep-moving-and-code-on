import Foundation

// Watch only while the connection screen is open. A file source catches writes
// in place. The directory source catches creation and atomic replacement.
@MainActor
final class CodexApprovalMonitor {
    private struct Stamp: Equatable {
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private let folder: URL
    private let queue: DispatchQueue
    private let check: () -> CodexApprovalScope
    private var sources: [DispatchSourceFileSystemObject] = []
    private var stamps: [Stamp?] = []
    private var revision = 0
    private var pending: DispatchWorkItem?
    private var running = false
    private var needsCheck = false
    private var notify: ((CodexApprovalScope) -> Void)?

    init(folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"),
         queue: DispatchQueue, check: @escaping () -> CodexApprovalScope = PowerResources.checkCodexApproval) {
        self.folder = folder
        self.queue = queue
        self.check = check
    }

    private var files: [URL] {
        ["hooks.json", "config.toml"].map { folder.appendingPathComponent($0) }
    }

    func start(_ notify: @escaping (CodexApprovalScope) -> Void) {
        guard self.notify == nil else { return }
        self.notify = notify
        changed()
    }

    func stop() -> Bool {
        let unchanged = !sources.isEmpty && files.map(Stamp.init) == stamps
        revision += 1
        notify = nil
        needsCheck = false
        pending?.cancel()
        pending = nil
        cancelSources()
        return unchanged
    }

    private func cancelSources() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    // Ignore directory traffic such as logs and SQLite journals. Never inspect
    // session contents here. Rebind each source when its file is replaced.
    func revalidate() {
        guard notify != nil else { return }
        if sources.isEmpty || files.map(Stamp.init) != stamps { changed() }
    }

    private func watch(_ url: URL, directory: Bool, version: Int) -> Bool {
        let fd = open(url.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .attrib, .delete, .rename, .revoke], queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self, weak source] in
            guard let self, version == self.revision, let source else { return }
            if directory && source.data == .write { self.revalidate() }
            else { self.changed() }
        }
        sources.append(source)
        source.resume()
        return true
    }

    private func changed() {
        revision += 1
        let version = revision
        pending?.cancel()
        needsCheck = false
        cancelSources()
        stamps = files.map(Stamp.init)
        let watched = watch(folder, directory: true, version: version)
        var complete = watched
        if watched {
            for (file, stamp) in zip(files, stamps) where stamp != nil {
                if !watch(file, directory: false, version: version) { complete = false }
            }
        }
        guard complete else {
            notify?(.unavailable)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, version == self.revision else { return }
            self.needsCheck = true
            self.runCheck()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
        notify?(.checking)
    }

    private func runCheck() {
        guard needsCheck, !running, notify != nil else { return }
        needsCheck = false
        running = true
        let version = revision
        queue.async { [weak self, check] in
            let result = check()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.running = false
                if version == self.revision {
                    self.revalidate()
                    if version == self.revision { self.notify?(result) }
                }
                self.runCheck()
            }
        }
    }

    deinit {
        sources.forEach { $0.cancel() }
    }
}
