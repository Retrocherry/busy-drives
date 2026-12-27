import AppKit
import Observation

@MainActor @Observable
final class DriveStore {
    enum Notice: Equatable {
        /// `blocker` is the one the message names, so the message can go away when it does.
        case failed(drive: String, message: String, blocker: String? = nil)
        case ejected(String)
    }

    private(set) var drives: [Drive] = []
    private(set) var hasScanned = false
    private(set) var ejecting: Set<String> = []
    private(set) var checkingSystem = false
    private(set) var systemCheckedAt: [String: Date] = [:]
    var selection: String?
    var notice: Notice?

    /// Called when an eject made elsewhere, such as in Finder, didn't work.
    @ObservationIgnored var onEjectFailedElsewhere: () -> Void = {}

    private var userBlockers: [String: [Blocker]] = [:]
    private var systemBlockers: [String: [Blocker]] = [:]
    /// The process macOS itself named when an eject failed.
    private var namedBlocker: [String: Blocker] = [:]

    @ObservationIgnored private var watcher: EjectWatcher?
    @ObservationIgnored private var following: Set<String> = []
    @ObservationIgnored private var isRefreshing = false

    var selectedDrive: Drive? { drives.first { $0.id == selection } }

    static var opensOnFailedEject: Bool {
        get { UserDefaults.standard.object(forKey: "opensOnFailedEject") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "opensOnFailedEject") }
    }

    func start() {
        watcher = EjectWatcher { [weak self] path in
            Task { @MainActor in await self?.follow(path) }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.refresh() }
            }
        }
        Task { await refresh() }
    }

    // MARK: Scanning

    func blockers(on drive: Drive) -> [Blocker] {
        var result = (userBlockers[drive.id] ?? []) + (systemBlockers[drive.id] ?? [])
        if let named = namedBlocker[drive.id] {
            if let index = result.firstIndex(where: { blocker in
                blocker.id == named.id || blocker.processes.contains { $0.pid == named.processes[0].pid }
            }) {
                result[index].blockedLastEject = true
                result.insert(result.remove(at: index), at: 0)
            } else {
                // It may be holding another volume on the same disk; if so, show what it has open there.
                var blocker = userBlockers.values.joined().first { other in
                    other.processes.contains { $0.pid == named.processes[0].pid }
                } ?? named
                blocker.blockedLastEject = true
                result.insert(blocker, at: 0)
            }
        }
        return result
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let (found, scanned) = await Task.detached(priority: .userInitiated) {
            let drives = Scanner.drives()
            return (drives, Scanner.openFiles(on: drives).mapValues(BlockerBuilder.blockers))
        }.value

        drives = found
        userBlockers = scanned
        let isFirstScan = !hasScanned
        hasScanned = true
        let ids = Set(found.map(\.id))
        systemBlockers = systemBlockers.filter { ids.contains($0.key) }.mapValues { list in
            list.filter { ProcessLookup.isRunning($0.mainPID, executable: $0.mainExecutable) }
        }
        systemCheckedAt = systemCheckedAt.filter { ids.contains($0.key) }
        namedBlocker = namedBlocker.filter { id, named in
            guard ids.contains(id) else { return false }
            // This user's own processes show up in the scan, so if one isn't there it has let go.
            if named.kind != .system {
                return scanned.values.joined().contains { b in b.processes.contains { $0.pid == named.processes[0].pid } }
            }
            return ProcessLookup.isRunning(named.mainPID, executable: named.mainExecutable)
        }
        if case .failed(let id, _, let named) = notice {
            let drive = found.first { $0.id == id }
            let isStillThere = drive.map { drive in blockers(on: drive).contains { $0.id == named } } ?? false
            if drive == nil || (named != nil && !isStillThere) { notice = nil }
        }
        // When the selected drive leaves, select nothing. Moving on to another drive would put
        // its Eject button under the pointer.
        if let selection, !ids.contains(selection) { self.selection = nil }
        if isFirstScan {
            selection = (found.first { scanned[$0.id]?.isEmpty == false } ?? found.first)?.id
        }
    }

    func checkSystemProcesses(on drive: Drive) async {
        checkingSystem = true
        defer { checkingSystem = false }
        do {
            let uses = try await Task.detached { try Scanner.openFilesAsAdministrator(on: drive) }.value
            systemBlockers[drive.id] = BlockerBuilder.blockers(from: uses.filter { $0.user != NSUserName() })
            systemCheckedAt[drive.id] = Date()
        } catch Scanner.AdminScanError.cancelled {
            // The person closed the password window.
        } catch Scanner.AdminScanError.failed(let message) {
            notice = .failed(drive: drive.id, message: "Couldn't check macOS services. \(message)")
        } catch {
            notice = .failed(drive: drive.id, message: error.localizedDescription)
        }
    }

    // MARK: Ejecting

    /// Other volumes that leave together with this one because they share a physical disk.
    func companions(of drive: Drive) -> [Drive] {
        guard let disk = drive.physicalDisk else { return [] }
        return drives.filter { $0.physicalDisk == disk && $0.id != drive.id }
    }

    func eject(_ drive: Drive) async {
        guard !ejecting.contains(drive.id) else { return }
        let together = [drive] + companions(of: drive)
        ejecting.formUnion(together.map(\.id))
        notice = nil
        namedBlocker[drive.id] = nil

        let error: NSError? = await withCheckedContinuation { continuation in
            FileManager.default.unmountVolume(at: URL(fileURLWithPath: drive.path),
                                              options: [.allPartitionsAndEjectDisk, .withoutUI]) {
                continuation.resume(returning: $0 as NSError?)
            }
        }
        if let error {
            if let pid = error.userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] as? pid_t, pid > 0 {
                namedBlocker[drive.id] = BlockerBuilder.blocker(forPID: pid)
            }
            await refresh()
            notice = failure(for: drive, error: error)
        } else {
            await refresh()
            let ejected = Notice.ejected(together.map(\.name).formatted(.list(type: .and)))
            notice = ejected
            Task {
                try? await Task.sleep(for: .seconds(10))
                if notice == ejected { notice = nil }
            }
        }
        ejecting.subtract(together.map(\.id))
    }

    private func failure(for drive: Drive, error: NSError?) -> Notice {
        if let first = blockers(on: drive).first {
            return .failed(drive: drive.id, message: "\(first.name) is still using this drive.", blocker: first.id)
        }
        if let error, (error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code != 49168 {
            return .failed(drive: drive.id, message: error.localizedDescription)
        }
        return .failed(drive: drive.id, message: "macOS says this drive is busy, but none of your own apps have files open on it. Check macOS services below, or wait a few seconds and try again.")
    }

    /// After an eject attempt made elsewhere, see whether the drive really left.
    private func follow(_ path: String) async {
        guard Self.opensOnFailedEject, !ejecting.contains(path), !following.contains(path),
              drives.contains(where: { $0.path == path }) else { return }
        following.insert(path)
        defer { following.remove(path) }

        for wait in [2.0, 2.0, 4.0] {
            try? await Task.sleep(for: .seconds(wait))
            guard Scanner.isMounted(path) else { return }
            await refresh()
            if let drive = drives.first(where: { $0.path == path }), !blockers(on: drive).isEmpty { break }
        }
        guard Scanner.isMounted(path), !ejecting.contains(path),
              let drive = drives.first(where: { $0.path == path }) else { return }
        selection = drive.id
        notice = failure(for: drive, error: nil)
        onEjectFailedElsewhere()
    }

    // MARK: Closing what's in the way

    func quit(_ blocker: Blocker) async {
        guard ProcessLookup.isRunning(blocker.mainPID, executable: blocker.mainExecutable) else { return await refresh() }
        if blocker.kind == .app, let app = NSRunningApplication(processIdentifier: blocker.mainPID) {
            app.terminate() // Same as choosing Quit, so the app can still ask about unsaved work.
        } else {
            kill(blocker.mainPID, SIGTERM)
        }
        await settle()
    }

    func forceQuit(_ blocker: Blocker) async {
        guard ProcessLookup.isRunning(blocker.mainPID, executable: blocker.mainExecutable) else { return await refresh() }
        kill(blocker.mainPID, SIGKILL)
        await settle()
    }

    private func settle() async {
        for wait in [0.6, 1.5] {
            try? await Task.sleep(for: .seconds(wait))
            await refresh()
        }
    }
}
