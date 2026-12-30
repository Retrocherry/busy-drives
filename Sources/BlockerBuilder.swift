import AppKit

/// Turns raw processes into names and explanations a person can act on.
enum BlockerBuilder {
    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "tcsh", "csh", "ksh", "dash", "nu", "login"]

    /// Background services whose names mean nothing to most people.
    private static func knownService(_ command: String) -> (name: String, explanation: String)? {
        switch command {
        case "mds", "mds_stores", "mdworker", "mdworker_shared", "mdbulkimport", "mdsync":
            ("Spotlight", "Your Mac's search has files open on this drive. It usually finishes by itself. To stop it for good, add the drive under Search Privacy in System Settings › Spotlight.")
        case "backupd", "backupd-helper":
            ("Time Machine", "A backup is using this drive. Choose Skip This Backup from the Time Machine menu, or wait for it to finish.")
        case "quicklookd", "QuickLookUIService", "QuickLookSatellite", "ThumbnailsAgent",
             "com.apple.quicklook.ThumbnailsAgent", "ThumbnailExtension_macOS":
            ("Quick Look", "macOS is making previews of files on this drive. Close any preview windows and wait a few seconds.")
        case "photolibraryd", "photoanalysisd", "mediaanalysisd":
            ("Photos library service", "A Photos library on this drive is open or being analyzed. Quit Photos and wait a minute.")
        case "fseventsd":
            ("macOS file tracking", "macOS keeps a small change log on every drive. This normally lets go by itself when you eject.")
        case "revisiond":
            ("macOS file versions", "macOS is saving document versions on this drive. Wait a few seconds and try again.")
        case "bird", "cloudd", "fileproviderd":
            ("iCloud Drive", "iCloud is syncing something on this drive. Wait for it to finish.")
        case "smbd":
            ("File Sharing", "Another computer is using this drive over your network. Disconnect it there, or turn off File Sharing on this Mac.")
        case let name where name.hasPrefix("fsck"):
            ("Disk check", "macOS is checking this drive for errors. Let it finish before you unplug.")
        case "dynamiclinkmanager", "dynamiclinkmediaserver":
            ("Adobe Dynamic Link", "An Adobe helper that can stay open after Premiere Pro or After Effects has quit.")
        default: nil
        }
    }

    static func blockers(from uses: [ProcessUse]) -> [Blocker] {
        var order: [String] = []
        var found: [String: Blocker] = [:]
        for use in uses {
            let blocker = describe(use)
            if found[blocker.id] == nil {
                order.append(blocker.id)
                found[blocker.id] = blocker
            } else {
                found[blocker.id]!.processes.append(use)
            }
        }
        return order.compactMap { found[$0] }
    }

    /// For a process macOS named as the reason an eject failed.
    static func blocker(forPID pid: pid_t) -> Blocker? {
        guard let user = ProcessLookup.userName(pid) else { return nil }
        let path = ProcessLookup.executablePath(pid)
        var result = describe(ProcessUse(pid: pid, command: (path as NSString?)?.lastPathComponent ?? "Process \(pid)",
                                         user: user, executable: path, files: []))
        result.blockedLastEject = true
        return result
    }

    private static func describe(_ use: ProcessUse) -> Blocker {
        let command = (use.executable as NSString?)?.lastPathComponent ?? use.command
        let service = knownService(command)
        let letsGoOnEject = ["Spotlight", "macOS file tracking"].contains(service?.name)

        if use.user != NSUserName() {
            return Blocker(id: "system:\(service?.name ?? command)", kind: command == "smbd" ? .fileSharing : .system, name: service?.name ?? command,
                           explanation: service?.explanation
                               ?? "A background process run by “\(use.user)”. It may let go if you wait a moment and try again.",
                           iconPath: nil, mainPID: use.pid, mainExecutable: use.executable, processes: [use],
                           letsGoOnEject: letsGoOnEject)
        }

        let owner = ProcessLookup.owningApp(of: use.pid)
        let ownBundle = use.executable.flatMap(ProcessLookup.outermostApp)

        // Helpers inside an app, or macOS services working for it, count as that app.
        let isServiceForApp = use.executable?.contains(".xpc/") == true || use.executable?.contains(".appex/") == true
        if service == nil, let owner, canQuitNormally(owner.pid),
           ownBundle == owner.path || (ownBundle == nil && isServiceForApp) {
            return app(path: owner.path, pid: owner.pid, use: use)
        }
        if service == nil, let ownBundle, canQuitNormally(use.pid) {
            return app(path: ownBundle, pid: use.pid, use: use)
        }

        if shells.contains(command), let owner, hasWindows(owner.pid) {
            return Blocker(id: "pid:\(use.pid)", kind: .shell, name: "\(appName(owner.path)) window",
                           explanation: "A command-line window is sitting in a folder on this drive. Close that window, or type “cd” there and press Return.",
                           iconPath: owner.path, mainPID: owner.pid,
                           mainExecutable: ProcessLookup.executablePath(owner.pid), processes: [use])
        }

        let startedFrom = owner.map { " It was started from \(appName($0.path))." } ?? ""
        return Blocker(id: "pid:\(use.pid)", kind: .tool, name: service?.name ?? command,
                       explanation: service?.explanation ?? "A program running in the background." + startedFrom,
                       iconPath: nil, mainPID: use.pid, mainExecutable: use.executable, processes: [use])
    }

    /// Real apps can be asked to quit and may offer to save. Command-line programs that
    /// happen to live inside an app bundle, such as Python, can't.
    private static func canQuitNormally(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return app.activationPolicy != .prohibited
    }

    private static func hasWindows(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }

    private static func app(path: String, pid: pid_t, use: ProcessUse) -> Blocker {
        let name = appName(path)
        let isFinder = path == "/System/Library/CoreServices/Finder.app"
        return Blocker(id: "app:\(path)", kind: isFinder ? .finder : .app, name: name,
                       explanation: isFinder
                           ? "Finder may still be copying, previewing or emptying the Trash. Let it finish. If nothing is happening, hold Option, right-click Finder in the Dock and choose Relaunch."
                           : pid == getpid()
                           ? "You opened Busy Drives from this drive. Quit it, drag it into your Applications folder, and open it from there."
                           : "Close what it has open from this drive, or quit it.",
                       iconPath: path, mainPID: pid, mainExecutable: ProcessLookup.executablePath(pid), processes: [use])
    }

    private static func appName(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}
