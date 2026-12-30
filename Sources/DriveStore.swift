import AppKit
import Observation

@MainActor @Observable
final class DriveStore {
    struct Problem: Equatable {
        let title: String
        let message: String
        /// False when something other than an eject went wrong.
        var isFailedEject = false
        /// The blocker the message names, so the message can go away when it does.
        var blocker: String?
        /// True until something is found that explains it.
        var isUnexplained = false
    }

    private(set) var drives: [Drive] = []
    private(set) var hasScanned = false
    private(set) var ejecting: Set<String> = []
    private(set) var checkingSystem = false
    private(set) var systemCheckedAt: [String: Date] = [:]
    private(set) var shares: [String: [NetworkShare]] = [:]
    private(set) var stoppingSharing = false
    /// What went wrong, by drive.
    private(set) var problems: [String: Problem] = [:]
    /// Says which drives are safe to unplug.
    private(set) var ejectedMessage: String?
    /// Drives that Eject All leaves connected, by `Drive.key`.
    private var keptKeys = Set(UserDefaults.standard.stringArray(forKey: "keptDrives") ?? [])
    /// Drives to eject once nothing is using them, by drive.
    private var waits: [String: Wait] = [:]
    var selection: String?

    /// Called when an eject made elsewhere, such as in Finder, didn't work.
    @ObservationIgnored var onEjectFailedElsewhere: () -> Void = {}
    /// Called when a drive that was being waited for has been ejected.
    @ObservationIgnored var onEjectedAfterWait: () -> Void = {}

    private var userBlockers: [String: [Blocker]] = [:]
    private var systemBlockers: [String: [Blocker]] = [:]
    /// The process macOS itself named when an eject failed.
    private var namedBlocker: [String: Blocker] = [:]

    @ObservationIgnored private var watcher: EjectWatcher?
    @ObservationIgnored private var following: Set<String> = []
    @ObservationIgnored private var waiter: Task<Void, Never>?
    @ObservationIgnored private var messageTimer: Task<Void, Never>?
    @ObservationIgnored private var justEjected: Set<String> = []
    @ObservationIgnored private var unmountForSleepTask: Task<[Drive], Never>?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var waitingForRefresh: [CheckedContinuation<Void, Never>] = []

    /// Whether quitting now would cut something short.
    var isWorking: Bool { !ejecting.isEmpty || !waits.isEmpty || stoppingSharing }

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

    /// What is in the way of ejecting this drive.
    func blockers(on drive: Drive) -> [Blocker] {
        let suspect = problems[drive.id]?.blocker
        let suspectsHarmless = systemBlockers[drive.id]?.contains { $0.letsGoOnEject && $0.id == suspect } == true
        return blockers(on: drive, suspectingHarmless: suspectsHarmless)
    }

    /// Services the last check found that have files open but aren't in the way.
    func harmlessServices(on drive: Drive) -> [Blocker] {
        let inTheWay = Set(blockers(on: drive).map(\.id))
        return (systemBlockers[drive.id] ?? []).filter { $0.letsGoOnEject && !inTheWay.contains($0.id) }
    }

    private func blockers(on drive: Drive, suspectingHarmless: Bool) -> [Blocker] {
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
        // Spotlight has files open on most drives and lets go when asked. Suspect it only when
        // macOS named it, or when a check made after a failed eject found nothing else.
        let suspects = result.filter { !$0.letsGoOnEject || $0.blockedLastEject }
        return suspects.isEmpty && suspectingHarmless ? result : suspects
    }

    /// Returns once a scan that started after this call has finished.
    func refresh() async {
        if isRefreshing { return await withCheckedContinuation { waitingForRefresh.append($0) } }
        isRefreshing = true
        defer { isRefreshing = false }
        await scan()
        while !waitingForRefresh.isEmpty {
            let served = waitingForRefresh
            waitingForRefresh = []
            await scan()
            served.forEach { $0.resume() }
        }
    }

    private func scan() async {
        let (found, newBlockers, shared) = await Task.detached(priority: .userInitiated) {
            let drives = Scanner.drives()
            return (drives, Scanner.openFiles(on: drives)?.mapValues(BlockerBuilder.blockers), Scanner.shares(on: drives))
        }.value

        // While a drive isn't answering, the last thing known is better than "nothing is using it".
        let scanned = newBlockers ?? userBlockers
        shares = shared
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
            if named.processes[0].pid == getpid() { return true }
            // This user's own processes show up in the scan, so if one isn't there it has let go.
            if named.processes[0].user == NSUserName() {
                return scanned.values.joined().contains { b in b.processes.contains { $0.pid == named.processes[0].pid } }
            }
            return ProcessLookup.isRunning(named.mainPID, executable: named.mainExecutable)
        }
        problems = problems.filter { id, problem in
            guard let drive = found.first(where: { $0.id == id }) else { return false }
            return problem.blocker == nil || blockers(on: drive).contains { $0.id == problem.blocker }
        }
        // The message would be wrong once one of those drives is plugged in again.
        if !justEjected.isDisjoint(with: ids) { clearEjectedMessage() }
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
            // The message said to run this check, so say what it found.
            if problems[drive.id]?.isUnexplained == true {
                problems[drive.id] = failure(for: drive, error: nil, justChecked: true)
            }
        } catch Scanner.AdminError.cancelled {
            // The person closed the password window.
        } catch {
            problems[drive.id] = Problem(title: "Couldn't check macOS services", message: Self.describe(error))
        }
    }

    private static func describe(_ error: Error) -> String {
        if case Scanner.AdminError.failed(let message) = error { return message }
        return error.localizedDescription
    }

    // MARK: Sharing

    /// Takes the drive off the network, then ejects it if asked to. macOS asks for a password.
    func stopSharing(_ drive: Drive, thenEject: Bool) async {
        guard !stoppingSharing else { return }
        // Volumes on the same disk leave together, so another shared one would be in the way too.
        let affected = thenEject ? [drive] + companions(of: drive) : [drive]
        stoppingSharing = true
        defer { stoppingSharing = false }
        problems[drive.id] = nil

        var failure: String?
        do {
            let toStop = affected.flatMap { shares[$0.id] ?? [] }
            if !toStop.isEmpty { try await Task.detached { try Scanner.stopSharingAsAdministrator(toStop) }.value }
        } catch Scanner.AdminError.cancelled {
            return
        } catch {
            failure = Self.describe(error)
        }
        await refresh()
        // What counts is whether it is still shared, not what the tool said.
        if affected.contains(where: { shares[$0.id] != nil }) {
            problems[drive.id] = Problem(title: "“\(drive.name)” is still shared",
                                         message: failure ?? "macOS didn't turn sharing off. Try it in System Settings › General › Sharing.")
        } else if thenEject {
            await eject([drive])
        }
    }

    // MARK: Ejecting

    /// Other volumes that leave together with this one because they share a physical disk.
    func companions(of drive: Drive) -> [Drive] {
        guard let disk = drive.physicalDisk else { return [] }
        return drives.filter { $0.physicalDisk == disk && $0.id != drive.id }
    }

    /// Ejects these drives at the same time. Returns whether every one of them left.
    @discardableResult
    func eject(_ requested: [Drive]) async -> Bool {
        // One request per physical disk, because its volumes leave together.
        var disks: [[Drive]] = []
        var leaving = Set<String>()
        for drive in requested where !leaving.contains(drive.id) && !ejecting.contains(drive.id) {
            let together = [drive] + companions(of: drive)
            disks.append(together)
            leaving.formUnion(together.map(\.id))
        }
        guard !disks.isEmpty else { return false }
        ejecting.formUnion(leaving)
        clearEjectedMessage()
        for id in leaving {
            problems[id] = nil
            namedBlocker[id] = nil
        }

        let errors = await withTaskGroup(of: (Int, EjectError?).self) { group in
            for (index, disk) in disks.enumerated() {
                group.addTask { (index, await Self.unmount(disk[0].path)) }
            }
            return await group.reduce(into: [Int: EjectError]()) { $0[$1.0] = $1.1 }
        }
        for (index, error) in errors where error.pid > 0 {
            guard let named = BlockerBuilder.blocker(forPID: error.pid) else { continue }
            for drive in disks[index] { namedBlocker[drive.id] = named }
        }
        await refresh()

        var ejected: [Drive] = [], stuck: [Drive] = []
        for (index, disk) in disks.enumerated() {
            guard let error = errors[index] else {
                ejected += disk
                for drive in disk { waits[drive.id] = nil }
                continue
            }
            // Some volumes of a busy disk may have left before the one that couldn't.
            for drive in disk where drives.contains(where: { $0.id == drive.id }) {
                problems[drive.id] = failure(for: drive, error: error)
                stuck.append(drive)
            }
        }
        if disks.count > 1, let first = stuck.first { selection = first.id }
        if !ejected.isEmpty { announce(ejected) }
        ejecting.subtract(leaving)
        return stuck.isEmpty
    }

    private struct EjectError: Sendable {
        let pid: pid_t
        let isBusy: Bool
        let message: String
    }

    private nonisolated static func unmount(_ path: String, andEject: Bool = true) async -> EjectError? {
        await withCheckedContinuation { continuation in
            FileManager.default.unmountVolume(at: URL(fileURLWithPath: path),
                                              options: andEject ? [.allPartitionsAndEjectDisk, .withoutUI] : .withoutUI) { error in
                continuation.resume(returning: (error as NSError?).map { error in
                    EjectError(pid: error.userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] as? pid_t ?? 0,
                               isBusy: (error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code == 49168,
                               message: error.localizedDescription)
                })
            }
        }
    }

    private func announce(_ ejected: [Drive]) {
        let names = ejected.map { "“\($0.name)”" }.formatted(.list(type: .and))
        ejectedMessage = "\(names) \(ejected.count == 1 ? "was" : "were") ejected."
        justEjected = Set(ejected.map(\.id))
        messageTimer = Task {
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { clearEjectedMessage() }
        }
    }

    func clearEjectedMessage() {
        messageTimer?.cancel()
        ejectedMessage = nil
        justEjected = []
    }

    private func failure(for drive: Drive, error: EjectError?, justChecked: Bool = false) -> Problem {
        let title = "“\(drive.name)” didn't eject"
        if let first = blockers(on: drive, suspectingHarmless: justChecked).first {
            if first.letsGoOnEject, !first.blockedLastEject {
                return Problem(title: title, message: "\(first.name) may be in the way, because nothing else was found. Wait a few seconds and try again.",
                               isFailedEject: true, blocker: first.id, isUnexplained: true)
            }
            let message = first.kind == .fileSharing
                ? "Another computer is using this drive over your network."
                : "\(first.name) is still using this drive."
            return Problem(title: title, message: message, isFailedEject: true, blocker: first.id)
        }
        if let error, !error.isBusy { return Problem(title: title, message: error.message, isFailedEject: true) }
        if justChecked {
            return Problem(title: title, message: "macOS says this drive is busy, but nothing was found using it. Wait a few seconds and try again.",
                           isFailedEject: true, isUnexplained: true)
        }
        if shares[drive.id] != nil {
            return Problem(title: title, message: "macOS says this drive is busy, but none of your own apps have files open on it. It's shared on your network, so another computer may be using it. You can stop sharing it below.", isFailedEject: true, isUnexplained: true)
        }
        return Problem(title: title, message: "macOS says this drive is busy, but none of your own apps have files open on it. Check macOS services below, or wait a few seconds and try again.", isFailedEject: true, isUnexplained: true)
    }

    // MARK: Leaving drives out of Eject All

    func isKept(_ drive: Drive) -> Bool { keptKeys.contains(drive.key) }

    func setKept(_ drive: Drive, _ isKept: Bool) {
        if isKept { keptKeys.insert(drive.key) } else { keptKeys.remove(drive.key) }
        UserDefaults.standard.set(keptKeys.sorted(), forKey: "keptDrives")
    }

    /// Whether Eject All leaves this drive connected. A disk leaves as a whole, so one kept
    /// volume keeps the others on it too.
    func staysConnected(_ drive: Drive) -> Bool { isKept(drive) || companions(of: drive).contains(where: isKept) }

    var drivesForEjectAll: [Drive] { drives.filter { !staysConnected($0) } }

    // MARK: Ejecting once a drive is free

    private struct Wait {
        var quietSince = Date()
        var checkedAt = Date()
        var bytesMoved: UInt64?
    }

    /// How long a drive has to be left alone before it counts as finished with.
    static let quietSeconds = 15.0
    /// Background upkeep on an idle drive stays well under this; a copy goes far over it.
    private static let quietBytesPerSecond = 500_000.0

    func isWaiting(_ drive: Drive) -> Bool {
        waits[drive.id] != nil || companions(of: drive).contains { waits[$0.id] != nil }
    }

    func ejectWhenFinished(_ drive: Drive) {
        for one in [drive] + companions(of: drive) { problems[one.id] = nil }
        waits[drive.id] = Wait(bytesMoved: drive.physicalDisk.flatMap(Scanner.bytesMoved))
        guard waiter == nil else { return }
        waiter = Task {
            while !waits.isEmpty {
                try? await Task.sleep(for: .seconds(3))
                await refresh()
                for id in waits.keys { await checkWait(id) }
            }
            waiter = nil
        }
    }

    func stopWaiting(_ drive: Drive) {
        for one in [drive] + companions(of: drive) { waits[one.id] = nil }
    }

    private func checkWait(_ id: String) async {
        guard var wait = waits[id], !ejecting.contains(id) else { return }
        guard let drive = drives.first(where: { $0.id == id }) else { return waits[id] = nil }
        let disk = [drive] + companions(of: drive)
        let now = Date(), elapsed = now.timeIntervalSince(wait.checkedAt)
        let bytes = drive.physicalDisk.flatMap(Scanner.bytesMoved)
        // Between two files, a copy has nothing open for a moment, so also look for data still moving.
        var isBusy = disk.contains { userBlockers[$0.id]?.isEmpty == false }
        if let bytes, let before = wait.bytesMoved, bytes > before,
           Double(bytes - before) / max(elapsed, 1) > Self.quietBytesPerSecond { isBusy = true }
        // After a long gap, such as sleep, nobody has been watching, so start over.
        if elapsed > 10 { isBusy = true }
        wait.bytesMoved = bytes
        wait.checkedAt = now
        if isBusy { wait.quietSince = now }
        waits[id] = wait
        guard now.timeIntervalSince(wait.quietSince) >= Self.quietSeconds else { return }

        if await eject([drive]) {
            messageTimer?.cancel() // Stays up until it has been seen.
            onEjectedAfterWait()
        } else {
            // Probably a macOS service. Keep waiting, and try again after another quiet spell.
            for one in disk { problems[one.id] = nil }
            waits[id]?.quietSince = Date()
        }
    }

    // MARK: Sleep

    /// Unmounts rather than ejects, so that drives still plugged in can come back on waking.
    func unmountForSleep() async {
        let leaving = drivesForEjectAll.filter { !ejecting.contains($0.id) }
        let ids = leaving.map(\.id)
        ejecting.formUnion(ids)
        defer { ejecting.subtract(ids) }
        let task = Task {
            await withTaskGroup(of: Drive?.self) { group in
                for drive in leaving {
                    group.addTask { await Self.unmount(drive.path, andEject: false) == nil ? drive : nil }
                }
                return await group.reduce(into: [Drive]()) { if let drive = $1 { $0.append(drive) } }
            }
        }
        unmountForSleepTask = task
        _ = await task.value
    }

    func remountAfterSleep() async {
        guard let task = unmountForSleepTask else { return }
        unmountForSleepTask = nil
        // A slow one may still have been leaving when the Mac fell asleep.
        let returning = await task.value
        guard !returning.isEmpty else { return }
        try? await Task.sleep(for: .seconds(3)) // USB drives take a moment to reappear.
        await Task.detached { returning.forEach(Scanner.remount) }.value
        await refresh()
    }

    /// After an eject attempt made elsewhere, see whether the drive really left.
    private func follow(_ path: String) async {
        guard Self.opensOnFailedEject, !ejecting.contains(path), !following.contains(path),
              drives.contains(where: { $0.path == path }) else { return }
        following.insert(path)
        defer { following.remove(path) }

        // macOS gives every open app 10 seconds to agree to an eject, so a drive that nothing
        // is using can take that long to leave.
        for wait in [2.0, 2.0, 4.0, 3.0] {
            try? await Task.sleep(for: .seconds(wait))
            guard Scanner.isMounted(path) else { return }
            await refresh()
            if let drive = drives.first(where: { $0.path == path }), !blockers(on: drive).isEmpty { break }
        }
        guard Scanner.isMounted(path), !ejecting.contains(path),
              let drive = drives.first(where: { $0.path == path }) else { return }
        selection = drive.id
        problems[drive.id] = failure(for: drive, error: nil)
        onEjectFailedElsewhere()
    }

    // MARK: Closing what's in the way

    func quit(_ blocker: Blocker) async {
        guard ProcessLookup.isRunning(blocker.mainPID, executable: blocker.mainExecutable) else { return await refresh() }
        if blocker.mainPID == getpid() { return NSApp.terminate(nil) }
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
