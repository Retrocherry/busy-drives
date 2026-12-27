import Darwin
import Foundation
import IOKit

enum Scanner {
    // MARK: Drives

    static func drives() -> [Drive] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsEjectableKey,
                                      .volumeIsRemovableKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url -> Drive? in
            let path = url.path
            guard path != "/", let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.volumeIsLocal == true else { return nil }
            let canLeave = values.volumeIsInternal != true || values.volumeIsEjectable == true
                || values.volumeIsRemovable == true
            var info = stat()
            guard canLeave, stat(path, &info) == 0 else { return nil }
            return Drive(path: path,
                         name: values.volumeName ?? url.lastPathComponent,
                         device: UInt64(UInt32(bitPattern: info.st_dev)),
                         physicalDisk: physicalDisk(forVolumeAt: path),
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

    /// Walks from the volume up to the outermost whole disk, through any APFS container.
    private static func physicalDisk(forVolumeAt path: String) -> String? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let source = withUnsafeBytes(of: &info.f_mntfromname) {
            String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
        }
        guard source.hasPrefix("/dev/") else { return nil }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault,
                                                IOBSDNameMatching(kIOMainPortDefault, 0, String(source.dropFirst(5))))
        var whole: String?
        while entry != 0 {
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            if IOObjectConformsTo(entry, "IOMedia") != 0, property("Whole") as? Bool == true,
               let name = property("BSD Name") as? String {
                whole = name
            }
            var next: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &next)
            IOObjectRelease(entry)
            entry = result == KERN_SUCCESS ? next : 0
        }
        return whole
    }

    // MARK: Open files

    private static let lsofArguments = ["-w", "-n", "-P", "-F", "pcLfatDn", "--"]

    /// Everything this user's own processes have open, keyed by drive path.
    static func openFiles(on drives: [Drive]) -> [String: [ProcessUse]] {
        guard !drives.isEmpty else { return [:] }
        let output = run("/usr/sbin/lsof", lsofArguments + drives.map(\.path)).output
        return parse(output, drives: drives)
    }

    enum AdminScanError: Error { case cancelled, failed(String) }

    /// The same scan as administrator, which also sees macOS services and other users.
    /// macOS shows its own password window; this app never sees the password.
    static func openFilesAsAdministrator(on drive: Drive) throws -> [ProcessUse] {
        // The path travels as an argument and through `quoted form of`, so a drive with a
        // strange name can't turn into a command.
        let command = "LC_ALL=en_US.UTF-8 /usr/sbin/lsof " + lsofArguments.joined(separator: " ") + " "
        let script = [
            "on run argv",
            "do shell script \"\(command)\" & quoted form of (item 1 of argv) & \" || true\" "
                + "with prompt \"Busy Drives wants to check which macOS services are using this drive.\" "
                + "with administrator privileges without altering line endings",
            "end run",
        ]
        let result = run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + [drive.path])
        guard result.status == 0 else {
            if result.errors.contains("-128") { throw AdminScanError.cancelled }
            throw AdminScanError.failed(result.errors.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return parse(result.output, drives: [drive])[drive.path] ?? []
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
                guard let drive, pid > 0, pid != getpid() else { continue }
                let kind: OpenFile.Kind = switch descriptor {
                case "cwd", "rtd": .workingFolder
                case "txt", "mem": .loaded
                default: access == "w" || access == "u" ? .writing : .open
                }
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

    private static func run(_ tool: String, _ arguments: [String]) -> (output: String, errors: String, status: Int32) {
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
        var errorData = Data()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { errorData = err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), String(decoding: errorData, as: UTF8.self),
                process.terminationStatus)
    }
}
