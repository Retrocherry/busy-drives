import AppKit
import Security
import SwiftUI

/// Finds newer versions on GitHub, and installs one only if it is signed by the same
/// developer as the copy that is running.
@MainActor @Observable
final class Updater {
    struct Release: Equatable, Sendable {
        let version: String
        let notes: String
        let download: URL
    }

    enum State: Equatable { case checking, upToDate, available(Release), installing, failed(String) }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static let page = URL(string: "https://github.com/Retrocherry/busy-drives/releases/latest")!
    nonisolated private static let feed = URL(string: "https://api.github.com/repos/Retrocherry/busy-drives/releases/latest")!
    nonisolated private static let archive = "Busy-Drives.zip", appName = "Busy Drives.app"
    /// The developer who signed this copy. Nil when it was built from source, which can't update itself.
    nonisolated private static let team = signingTeam()
    nonisolated static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    static var isSupported: Bool { team != nil }

    private(set) var state = State.checking
    /// A newer version that hasn't been skipped.
    private(set) var newer: Release?
    private(set) var checksAutomatically = UserDefaults.standard.object(forKey: "checksForUpdates") as? Bool ?? true
    /// Called when an automatic check finds something.
    @ObservationIgnored var onFound: () -> Void = {}
    /// Whether quitting now would cut something short.
    @ObservationIgnored var isAppWorking: () -> Bool = { false }
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var isBusy = false

    // MARK: Checking

    func start() {
        schedule?.cancel()
        guard Self.isSupported, checksAutomatically else { return }
        schedule = Task {
            try? await Task.sleep(for: .seconds(5)) // Lets the app finish opening.
            while !Task.isCancelled {
                let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
                // A date in the future means the clock was changed.
                if abs(last.timeIntervalSinceNow) >= 24 * 60 * 60 { await check(isAutomatic: true) }
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    func setChecksAutomatically(_ isOn: Bool) {
        checksAutomatically = isOn
        UserDefaults.standard.set(isOn, forKey: "checksForUpdates")
        start()
    }

    func check(isAutomatic: Bool) async {
        while isBusy {
            guard !isAutomatic, state != .installing else { return }
            try? await Task.sleep(for: .milliseconds(200)) // An automatic check is already running.
        }
        isBusy = true
        defer { isBusy = false }
        if !isAutomatic { state = .checking }
        do {
            let release = try await Self.latest()
            UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
            guard Self.isNewer(release.version, than: Self.version) else {
                newer = nil
                state = .upToDate
                return
            }
            if isAutomatic, UserDefaults.standard.string(forKey: "skippedVersion") == release.version { return }
            newer = release
            state = .available(release)
            if isAutomatic { onFound() }
        } catch {
            // Automatic checks try again in an hour without bothering anyone.
            if !isAutomatic { state = .failed("Busy Drives couldn't check GitHub for a newer version. Make sure you're online, then try again.") }
        }
    }

    /// Goes back to the offer, for example after an install that didn't work.
    func offer() {
        if let newer, !isBusy { state = .available(newer) }
    }

    func skip(_ release: Release) {
        UserDefaults.standard.set(release.version, forKey: "skippedVersion")
        newer = nil
    }

    nonisolated private static func latest() async throws -> Release {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String, browser_download_url: URL }
            let tag_name: String, body: String?, assets: [Asset]
        }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        let version = answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name
        guard let asset = answer.assets.first(where: { $0.name == archive }), !numbers(version).isEmpty else { throw URLError(.cannotParseResponse) }
        // The steps for updating by hand aren't needed here.
        let notes = (answer.body ?? "").components(separatedBy: "**To update:**")[0]
        return Release(version: version, notes: notes.trimmingCharacters(in: .whitespacesAndNewlines), download: asset.browser_download_url)
    }

    /// 1.10 is newer than 1.9, and 1.2 is the same as 1.2.0.
    nonisolated static func isNewer(_ version: String, than other: String) -> Bool {
        let a = numbers(version), b = numbers(other)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Empty unless every part is a number.
    nonisolated private static func numbers(_ version: String) -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.contains(nil) ? [] : parts.compactMap { $0 }
    }

    // MARK: Installing

    func install(_ release: Release) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        state = .installing
        do {
            let app = Bundle.main.bundleURL
            try await Task.detached { try await Self.replace(app, with: release) }.value
            while isAppWorking() { try await Task.sleep(for: .milliseconds(200)) }
            try Self.reopen(app)
            NSApp.terminate(nil)
        } catch let failure as Failure {
            state = .failed(failure.localizedDescription)
        } catch {
            state = .failed("Version \(release.version) couldn't be installed, so nothing was changed. \(error.localizedDescription)")
        }
    }

    nonisolated private static func replace(_ app: URL, with release: Release) async throws {
        let files = FileManager.default
        // macOS runs a freshly downloaded app from a read-only place until it has been moved.
        guard !app.path.contains("/AppTranslocation/"), files.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw Failure("Busy Drives can't replace itself where it is now. Move it into your Applications folder, then try again.")
        }
        // On the same disk as the app, so that swapping them can't stop halfway.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: folder) }

        let (download, response) = try await URLSession(configuration: .ephemeral).download(from: release.download)
        defer { try? files.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        let unpacked = folder.appendingPathComponent("unpacked")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", download.path, unpacked.path]
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw Failure("The download was damaged, so nothing was changed. Try again.") }

        let new = unpacked.appendingPathComponent(appName)
        try check(new, is: release.version)
        _ = try files.replaceItemAt(app, withItemAt: new)
    }

    /// Throws unless this is the promised version, from the developer who signed the running copy.
    nonisolated private static func check(_ app: URL, is version: String) throws {
        let refused = Failure("The download isn't signed by the developer of this app, so it wasn't installed. Nothing was changed.")
        guard let team, let identifier = Bundle.main.bundleIdentifier else { throw refused }
        // A Developer ID signature from the same team, for the same app.
        let rule = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        var code: SecStaticCode?, requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw refused }

        // An old version with a real signature must not pass for a new one.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let found = info?["CFBundleShortVersionString"] as? String, found == version, isNewer(found, than: Self.version) else {
            throw Failure("The download isn't version \(version), so it wasn't installed. Nothing was changed.")
        }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        if let needed = info?["LSMinimumSystemVersion"] as? String,
           isNewer(needed, than: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)") {
            throw Failure("Version \(version) needs macOS \(needed) or later. Nothing was changed.")
        }
    }

    nonisolated private static func signingTeam() -> String? {
        var running: SecCode?, code: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        let team = (info as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String
        return team.flatMap { $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? $0 : nil }
    }

    /// Opens the new version once this one has quit.
    nonisolated private static func reopen(_ app: URL) throws {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$2\"",
                           "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try shell.run()
    }
}

struct UpdateView: View {
    let updater: Updater
    let store: DriveStore
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(24)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch updater.state {
        case .checking: working("Checking for updates…")
        case .installing: working("Installing the update…")
        case .upToDate:
            title("Busy Drives is up to date")
            detail("Version \(Updater.version) is the newest one.")
            buttons { Button("OK", action: close).keyboardShortcut(.defaultAction) }
        case .failed(let message):
            title("The update didn't work")
            detail(message)
            buttons {
                Button("Open Download Page") { NSWorkspace.shared.open(Updater.page); close() }
                Button("OK", action: close).keyboardShortcut(.defaultAction)
            }
        case .available(let release):
            title("Busy Drives \(release.version) is available")
            detail("You have version \(Updater.version). Your settings stay as they are.")
            if !release.notes.isEmpty {
                ScrollView {
                    Text(Self.styled(release.notes)).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(height: 170)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            if store.isWorking { detail("You can install it once your drives have finished ejecting.") }
            buttons {
                Button("Skip This Version") { updater.skip(release); close() }
                Spacer()
                Button("Later", action: close).keyboardShortcut(.cancelAction)
                Button("Install and Reopen") { Task { await updater.install(release) } }
                    .keyboardShortcut(.defaultAction).disabled(store.isWorking)
            }
        }
    }

    private func title(_ text: String) -> some View { Text(text).font(.headline) }

    private func detail(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func working(_ text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.headline)
        }
        .frame(height: 64)
    }

    private func buttons(@ViewBuilder _ content: () -> some View) -> some View {
        HStack { content() }.frame(maxWidth: .infinity, alignment: .trailing).padding(.top, 8)
    }

    private static func styled(_ notes: String) -> AttributedString {
        let bulleted = notes.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            .map { $0.hasPrefix("- ") ? "• " + $0.dropFirst(2) : $0 }.joined(separator: "\n")
        return (try? AttributedString(markdown: bulleted, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(bulleted)
    }
}
