import Darwin
import Foundation
import IOKit
import os

enum Scanner {
    // MARK: Drives

    static func drives() -> [Drive] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsEjectableKey,
                                      .volumeIsRemovableKey, .volumeUUIDStringKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        let names = urls.map { (try? $0.resourceValues(forKeys: [.volumeNameKey]))?.volumeName }
        return urls.compactMap { url -> Drive? in
            let path = url.path
            guard path != "/", let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.volumeIsLocal == true else { return nil }
            let canLeave = values.volumeIsInternal != true || values.volumeIsEjectable == true
                || values.volumeIsRemovable == true
            var info = stat()
            guard canLeave, stat(path, &info) == 0 else { return nil }
            let device = volumeDevice(at: path)
            let folder = url.lastPathComponent, name = values.volumeName ?? folder
            return Drive(path: path,
                         // macOS numbers the folders of drives with the same name, which tells them apart.
                         name: names.filter { $0 == name }.count > 1 ? folder : name,
                         volumeName: name,
                         device: UInt64(UInt32(bitPattern: info.st_dev)),
                         physicalDisk: device.flatMap(physicalDisk),
                         volumeDevice: device,
                         uuid: values.volumeUUIDString,
                         totalBytes: Int64(values.volumeTotalCapacity ?? 0),
                         freeBytes: Int64(values.volumeAvailableCapacity ?? 0))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func isMounted(_ path: String) -> Bool {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        let mountPoint = withUnsafeBytes(of: &info.f_mntonname) {
            String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
        }
        return mountPoint == path
    }

    private static func volumeDevice(at path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let source = withUnsafeBytes(of: &info.f_mntfromname) {
            String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
        }
        return source.hasPrefix("/dev/") ? String(source.dropFirst(5)) : nil
    }

    /// Walks from the volume up to the outermost whole disk, through any APFS container.
    private static func physicalDisk(of device: String) -> String? {
        var whole: String?
        walkUp(from: device) { entry, property in
            if IOObjectConformsTo(entry, "IOMedia") != 0, property("Whole") as? Bool == true,
               let name = property("BSD Name") as? String {
                whole = name
            }
        }
        return whole
    }

    /// Everything read from and written to a physical disk since it was plugged in.
    static func bytesMoved(on disk: String) -> UInt64? {
        var total: UInt64?
        walkUp(from: disk) { entry, property in
            guard total == nil, IOObjectConformsTo(entry, "IOBlockStorageDriver") != 0,
                  let statistics = property("Statistics") as? [String: Any] else { return }
            total = ["Bytes (Read)", "Bytes (Write)"].reduce(0) { $0 &+ ((statistics[$1] as? NSNumber)?.uint64Value ?? 0) }
        }
        return total
    }

    private static func walkUp(from device: String, _ visit: (io_registry_entry_t, (String) -> Any?) -> Void) {
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, device))
        while entry != 0 {
            visit(entry) { key in
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            var next: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &next)
            IOObjectRelease(entry)
            entry = result == KERN_SUCCESS ? next : 0
        }
    }

    /// Brings back a volume that was unmounted before sleep, if its disk is still plugged in.
    static func remount(_ drive: Drive) {
        guard !isMounted(drive.path), let target = drive.uuid ?? drive.volumeDevice else { return }
        if drive.uuid == nil {
            // After a wake, a device number can belong to another disk, so check the name too.
            let output = run("/usr/sbin/diskutil", ["info", "-plist", target]).output
            let info = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil) as? [String: Any]
            guard info?["VolumeName"] as? String == drive.volumeName else { return }
        }
        _ = run("/usr/sbin/diskutil", ["mount", target])
    }

    // MARK: Open files

    private static let lsofArguments = ["-w", "-n", "-P", "-F", "pcLfatDn", "--"]

    /// Everything this user's own processes have open, keyed by drive path. Nil when a drive has stopped answering.
    static func openFiles(on drives: [Drive]) -> [String: [ProcessUse]]? {
        guard !drives.isEmpty else { return [:] }
        // One stuck scan is enough; more would only pile up behind it.
        if stuckTool.withLockUnchecked({ $0?.isRunning }) == true { return nil }
        let result = run("/usr/sbin/lsof", lsofArguments + drives.map(\.path), limit: 20)
        return result.status == tookTooLong ? nil : parse(result.output, drives: drives)
    }

    enum AdminError: Error { case cancelled, failed(String) }

    /// The same scan as administrator, which also sees macOS services and other users.
    /// macOS shows its own password window; this app never sees the password.
    static func openFilesAsAdministrator(on drive: Drive) throws -> [ProcessUse] {
        // The path travels as an argument and through `quoted form of`, so a drive with a
        // strange name can't turn into a command.
        let command = "LC_ALL=en_US.UTF-8 /usr/sbin/lsof " + lsofArguments.joined(separator: " ") + " "
        let output = try runAsAdministrator([
            "on run argv",
            "do shell script \"\(command)\" & quoted form of (item 1 of argv) & \" || true\" "
                + "with prompt \"Busy Drives wants to check which macOS services are using this drive.\" "
                + "with administrator privileges without altering line endings",
            "end run",
        ], arguments: [drive.path])
        return parse(output, drives: [drive])[drive.path] ?? []
    }

    private static func runAsAdministrator(_ script: [String], arguments: [String]) throws -> String {
        let result = run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + arguments, limit: nil) // Someone may be typing.
        guard result.status == 0 else {
            if result.errors.contains("-128") { throw AdminError.cancelled }
            // "12:34: execution error: Something went wrong. (1)" → "Something went wrong."
            throw AdminError.failed(result.errors.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^\d+:\d+: execution error: | \(-?\d+\)$"#, with: "", options: .regularExpression))
        }
        return result.output
    }

    // MARK: Network sharing

    /// What this Mac shares from each drive, keyed by drive path. Empty while File Sharing is off.
    static func shares(on drives: [Drive]) -> [String: [NetworkShare]] {
        guard !drives.isEmpty, isFileSharingOn() else { return [:] }
        let output = run("/usr/bin/dscl", ["-plist", ".", "-readall", "/SharePoints", "RecordName",
                                           "dsAttrTypeNative:directory_path", "dsAttrTypeNative:smb_shared",
                                           "dsAttrTypeNative:smb_guestaccess"]).output
        let shares = parseShares(output, drives: drives)
        guard shares.values.joined().contains(where: \.allowsGuests), !isGuestAccessOn() else { return shares }
        // A share's own guest setting does nothing while guests are turned off for the whole Mac.
        return shares.mapValues { $0.map { NetworkShare(record: $0.record, path: $0.path, allowsGuests: false) } }
    }

    private static func isGuestAccessOn() -> Bool {
        let result = run("/usr/sbin/sysadminctl", ["-smbGuestAccess", "status"])
        return (result.output + result.errors).localizedCaseInsensitiveContains("guest access enabled")
    }

    private static func isFileSharingOn() -> Bool {
        // The service is off unless macOS lists it here as turned on.
        run("/bin/launchctl", ["print-disabled", "system"]).output.split(separator: "\n").contains {
            $0.contains("\"com.apple.smbd\"") && ($0.hasSuffix("=> enabled") || $0.hasSuffix("=> false"))
        }
    }

    static func parseShares(_ output: String, drives: [Drive]) -> [String: [NetworkShare]] {
        let list = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil)
        let records = list as? [[String: Any]] ?? (list as? [String: Any]).map { [$0] } ?? []
        var result: [String: [NetworkShare]] = [:]
        for record in records {
            func value(_ key: String) -> String? { (record[key] as? [String])?.first }
            guard let name = value("dsAttrTypeStandard:RecordName"), value("dsAttrTypeNative:smb_shared") == "1",
                  let path = value("dsAttrTypeNative:directory_path").map({ ($0 as NSString).standardizingPath }),
                  let drive = drives.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else { continue }
            result[drive.path, default: []].append(
                NetworkShare(record: name, path: path, allowsGuests: value("dsAttrTypeNative:smb_guestaccess") == "1"))
        }
        return result
    }

    /// The same as removing the folders from File Sharing in System Settings. Nothing on the drive changes.
    static func stopSharingAsAdministrator(_ shares: [NetworkShare]) throws {
        // `Process` rewrites accented letters in arguments, and macOS then can't find the share.
        // Base64 keeps each name exact, and also means it can't be read as a command.
        let command = shares.map { share in
            "/usr/sbin/sharing -r \"$(echo \(Data(share.record.utf8).base64EncodedString()) | /usr/bin/base64 -D)\""
        }.joined(separator: " && ")
        _ = try runAsAdministrator([
            "on run argv",
            "do shell script (item 1 of argv) with prompt \"Busy Drives wants to stop sharing this drive on your network.\" "
                + "with administrator privileges",
            "end run",
        ], arguments: [command])
    }

    static func parse(_ output: String, drives: [Drive]) -> [String: [ProcessUse]] {
        var result: [String: [ProcessUse]] = [:]
        var pid: pid_t = 0, command = "", user = "", executable: String?
        var descriptor = "", access = "", device: UInt64?

        for line in output.split(separator: "\n") {
            let value = String(line.dropFirst())
            switch line.first {
            case "p":
                pid = pid_t(value) ?? 0
                executable = ProcessLookup.executablePath(pid)
                command = ""; user = ""
            case "c": command = value
            case "L": user = value
            case "f": descriptor = value; access = ""; device = nil
            case "a": access = value
            case "D": device = UInt64(value.dropFirst(2), radix: 16)
            case "n":
                let drive = drives.first { $0.device == device }
                    ?? drives.first { value == $0.path || value.hasPrefix($0.path + "/") }
                guard let drive, pid > 0 else { continue }
                let kind: OpenFile.Kind = switch descriptor {
                case "cwd", "rtd": .workingFolder
                case "txt", "mem": .loaded
                default: access == "w" || access == "u" ? .writing : .open
                }
                // This app only gets in the way when it was opened from the drive, such as from its own disk image.
                if pid == getpid(), kind != .loaded { continue }
                let file = OpenFile(path: value, kind: kind)
                if let index = result[drive.path]?.lastIndex(where: { $0.pid == pid }) {
                    result[drive.path]![index].files.append(file)
                } else {
                    result[drive.path, default: []].append(
                        ProcessUse(pid: pid, command: command, user: user, executable: executable, files: [file]))
                }
            default: break
            }
        }
        return result
    }

    private static let tookTooLong: Int32 = -2
    /// The last tool that had to be stopped. Even that can fail while a drive isn't answering.
    private static let stuckTool = OSAllocatedUnfairLock<Process?>(uncheckedState: nil)

    /// Runs a tool and gives up after `limit` seconds, so that a failing drive can't freeze the app.
    private static func run(_ tool: String, _ arguments: [String],
                            limit: Double? = 30) -> (output: String, errors: String, status: Int32) {
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.environment = ["LC_ALL": "en_US.UTF-8", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return ("", error.localizedDescription, -1) }
        // Drain both pipes at once so a full one can't stall the tool.
        var data = Data(), errorData = Data()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { data = out.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: group) { errorData = err.fileHandleForReading.readDataToEndOfFile() }
        guard group.wait(timeout: limit.map { .now() + $0 } ?? .distantFuture) == .success else {
            kill(process.processIdentifier, SIGKILL)
            stuckTool.withLockUnchecked { $0 = process }
            return ("", "\(tool) took too long.", tookTooLong)
        }
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), String(decoding: errorData, as: UTF8.self),
                process.terminationStatus)
    }
}
