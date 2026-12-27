import Darwin
import Foundation

/// Facts about running processes that don't need administrator rights.
enum ProcessLookup {
    static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    private static func info(_ pid: pid_t) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var result = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &result, &size, nil, 0) == 0, size > 0 else { return nil }
        return result
    }

    static func parent(_ pid: pid_t) -> pid_t? { info(pid)?.kp_eproc.e_ppid }

    static func userName(_ pid: pid_t) -> String? {
        guard let uid = info(pid)?.kp_eproc.e_ucred.cr_uid, let entry = getpwuid(uid) else { return nil }
        return String(cString: entry.pointee.pw_name)
    }

    static func isRunning(_ pid: pid_t, executable: String?) -> Bool {
        guard info(pid) != nil else { return false }
        return executable == nil || executablePath(pid) == executable
    }

    /// "/Applications/Foo.app/Contents/Helpers/Bar.app/…" → "/Applications/Foo.app"
    static func outermostApp(in path: String) -> String? {
        var built = ""
        for part in path.split(separator: "/") {
            built += "/" + part
            if part.hasSuffix(".app") { return built }
        }
        return nil
    }

    // macOS tracks which app is responsible for each helper process. The call is not in the
    // public headers, so look it up at run time and fall back to walking up the parents.
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: ResponsibleFn? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    /// The app a process belongs to or was started from: its bundle path and process id.
    static func owningApp(of pid: pid_t) -> (path: String, pid: pid_t)? {
        if let responsible = responsibleFn?(pid), responsible > 1,
           let path = executablePath(responsible), let app = outermostApp(in: path) {
            return (app, responsible)
        }
        var current = pid
        var found: (path: String, pid: pid_t)?
        for _ in 0..<32 {
            if let path = executablePath(current), let app = outermostApp(in: path) {
                if let found, found.path != app { return found }
                found = (app, current)
            }
            guard let next = parent(current), next > 1, next != current else { break }
            current = next
        }
        return found
    }
}
