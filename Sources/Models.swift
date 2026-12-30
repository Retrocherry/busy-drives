import Foundation

/// A mounted external drive, memory card or disk image.
struct Drive: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    /// What to call it on screen. Two drives called "Untitled" become "Untitled" and "Untitled 1".
    let name: String
    /// The name saved on the drive itself.
    let volumeName: String
    let device: UInt64
    /// The whole physical disk this volume lives on, e.g. "disk6".
    let physicalDisk: String?
    /// The volume's own device, e.g. "disk7s1".
    let volumeDevice: String?
    let uuid: String?
    let totalBytes: Int64
    let freeBytes: Int64

    /// Recognizes the drive when it is plugged in again.
    var key: String { uuid ?? "name:\(volumeName)" }
}

/// A folder this Mac shares with other computers through File Sharing.
struct NetworkShare: Hashable, Sendable {
    /// macOS's own name for the share, which is what turning it off needs.
    let record: String
    let path: String
    let allowsGuests: Bool
}

struct OpenFile: Hashable, Sendable {
    enum Kind: Sendable { case open, writing, workingFolder, loaded }
    let path: String
    let kind: Kind
}

/// One process with something open on a drive.
struct ProcessUse: Hashable, Sendable {
    let pid: pid_t
    let command: String
    let user: String
    let executable: String?
    var files: [OpenFile]
}

/// What the person sees: an app, tool or system service that is holding a drive.
struct Blocker: Identifiable, Sendable {
    enum Kind: Sendable {
        case app          // A normal app that can be asked to quit
        case finder       // Must not be quit like a normal app
        case shell        // A terminal window sitting in a folder on the drive
        case tool         // A command-line or background program
        case system       // Part of macOS, or owned by another user
        case fileSharing  // Another computer has something open over the network
    }
    let id: String
    let kind: Kind
    let name: String
    let explanation: String
    let iconPath: String?
    /// The process to act on: the app itself for apps, else the process holding the drive.
    let mainPID: pid_t
    let mainExecutable: String?
    var processes: [ProcessUse]
    var blockedLastEject = false
    /// True for services that have files open on most drives and let go when a drive is ejected.
    var letsGoOnEject = false

    var files: [OpenFile] {
        var seen = Set<String>()
        return processes.flatMap(\.files).filter { seen.insert($0.path).inserted }
    }
    var isWriting: Bool { processes.contains { $0.files.contains { $0.kind == .writing } } }
}
