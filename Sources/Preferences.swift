import AppKit
import ServiceManagement
import SwiftUI

/// The app's settings, and the parts of it that they switch on and off.
@MainActor @Observable
final class Preferences {
    private(set) var ejectsBeforeSleep = false
    private(set) var usesHotKey = false
    private(set) var opensOnFailedEject = DriveStore.opensOnFailedEject
    private(set) var loginStatus = SMAppService.mainApp.status
    /// Why the last change didn't work.
    private(set) var problem: String?

    @ObservationIgnored private let store: DriveStore
    @ObservationIgnored private let ejectAll: () -> Void
    @ObservationIgnored private var sleepWatcher: SleepWatcher?
    @ObservationIgnored private var hotKey: HotKey?

    init(store: DriveStore, ejectAll: @escaping () -> Void) {
        self.store = store
        self.ejectAll = ejectAll
        if UserDefaults.standard.bool(forKey: "ejectsBeforeSleep") { setEjectsBeforeSleep(true) }
        if UserDefaults.standard.bool(forKey: "usesHotKey") { setUsesHotKey(true) }
        problem = nil // Nobody is looking yet.
    }

    func setEjectsBeforeSleep(_ isOn: Bool) {
        problem = nil
        sleepWatcher?.stop()
        sleepWatcher = isOn ? SleepWatcher(beforeSleep: { [store] in await store.unmountForSleep() },
                                           afterWake: { [store] in await store.remountAfterSleep() }) : nil
        ejectsBeforeSleep = isOn
        UserDefaults.standard.set(isOn, forKey: "ejectsBeforeSleep")
    }

    func setUsesHotKey(_ isOn: Bool) {
        problem = nil
        hotKey?.stop()
        hotKey = isOn ? HotKey(action: ejectAll) : nil
        usesHotKey = hotKey != nil
        UserDefaults.standard.set(usesHotKey, forKey: "usesHotKey")
        if isOn, !usesHotKey { problem = "The shortcut couldn't be turned on. Another app may already be using Control-Option-Command-E." }
    }

    func setOpensOnFailedEject(_ isOn: Bool) {
        problem = nil
        opensOnFailedEject = isOn
        DriveStore.opensOnFailedEject = isOn
    }

    func setStartsAtLogin(_ isOn: Bool) {
        problem = nil
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            problem = "Start at Login couldn't be changed. \(error.localizedDescription)"
        }
        checkLogin()
        if loginStatus == .requiresApproval { problem = nil } // The window says what to do instead.
    }

    /// It can also be changed in System Settings.
    func checkLogin() { loginStatus = SMAppService.mainApp.status }
}

enum AppInfo {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
}

/// "by Gabe Silverstein", with the version.
struct Credit: View {
    var body: some View {
        Text("by [Gabe Silverstein](https://gabesilverstein.com) · v\(AppInfo.version)")
            .font(.caption).foregroundStyle(.secondary).tint(.secondary)
    }
}

struct PreferencesView: View {
    let store: DriveStore
    let preferences: Preferences

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("General") {
                    toggle("Start at Login", "Catches failed ejects without you opening the app.",
                           preferences.loginStatus == .enabled || preferences.loginStatus == .requiresApproval,
                           preferences.setStartsAtLogin)
                    if preferences.loginStatus == .requiresApproval {
                        HStack {
                            Text("macOS needs you to allow this in Login Items.").foregroundStyle(.secondary)
                            Spacer()
                            Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        }
                    }
                    toggle("Open when an eject fails", "Shows what is using the drive, even if you ejected it in Finder.",
                           preferences.opensOnFailedEject, preferences.setOpensOnFailedEject)
                }
                Section("Ejecting") {
                    toggle("Eject drives before sleep", "Drives that are still plugged in come back when your Mac wakes.",
                           preferences.ejectsBeforeSleep, preferences.setEjectsBeforeSleep)
                    toggle("Eject All with ⌃⌥⌘E", "Works in any app.",
                           preferences.usesHotKey, preferences.setUsesHotKey)
                }
                Section("Leave connected") {
                    if store.drives.isEmpty {
                        Text("Plug in a drive to choose it here.").foregroundStyle(.secondary)
                    }
                    ForEach(store.drives) { drive in
                        Toggle(drive.name, isOn: Binding { store.isKept(drive) } set: { store.setKept(drive, $0) })
                    }
                    Text("Eject All and sleep skip the drives you turn on here.").font(.caption).foregroundStyle(.secondary)
                }
                if let problem = preferences.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .formStyle(.grouped)
            Divider()
            Credit().padding(12)
        }
        .frame(width: 460, height: 600)
        .task {
            // Runs only while the window is open.
            while !Task.isCancelled {
                preferences.checkLogin()
                await store.refresh()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func toggle(_ title: String, _ detail: String, _ isOn: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding { isOn } set: { set($0) }) {
            Text(title)
            Text(detail)
        }
    }
}
