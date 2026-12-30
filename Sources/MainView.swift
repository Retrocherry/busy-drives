import SwiftUI

struct MainView: View {
    @Bindable var store: DriveStore
    /// An eject that would take other volumes on the same disk along, so it needs a yes first.
    @State private var asking: Request?

    private struct Request {
        let drive: Drive
        let waitsUntilFinished: Bool
    }

    var body: some View {
        NavigationSplitView {
            ScrollViewReader { sidebar in
                List(selection: $store.selection) {
                    section("Drives", store.drivesForEjectAll)
                    section("Stay Connected", store.drives.filter(store.staysConnected))
                }
                .listStyle(.sidebar)
                .onAppear {
                    if let selected = store.selection { sidebar.scrollTo(selected) }
                }
                .onChange(of: store.selection) { _, selected in
                    if let selected { sidebar.scrollTo(selected) }
                }
                // Start a fresh list when drives come, go or change section. Changing the rows of the old one
                // makes AppKit warn about a reentrant table update, which it says will become a crash.
                .id(store.drives.map { $0.id + (store.staysConnected($0) ? " stays" : "") })
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            Group {
                if let drive = store.selectedDrive {
                    DriveDetail(store: store, drive: drive, eject: { request(drive, waitsUntilFinished: $0) }).id(drive.id)
                } else if let message = store.ejectedMessage {
                    ContentUnavailableView {
                        Label {
                            Text("Safe to Unplug")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .green)
                        }
                    } description: {
                        Text(message)
                    }
                } else if !store.drives.isEmpty {
                    ContentUnavailableView("Choose a Drive", systemImage: "externaldrive",
                                           description: Text("Pick one in the sidebar to see what is using it."))
                } else if store.hasScanned {
                    ContentUnavailableView("No Drives", systemImage: "externaldrive",
                                           description: Text("Plug in a drive or memory card and it will show up here."))
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            if store.drives.count > 1 {
                ToolbarItem(placement: .primaryAction) { ejectAll }
            }
        }
        .frame(minWidth: 700, minHeight: 440)
        .confirmationDialog("Eject the whole disk?", isPresented: Binding { asking != nil } set: { if !$0 { asking = nil } },
                            presenting: asking) { request in
            Button(request.waitsUntilFinished ? "Eject Whole Disk When Finished" : "Eject Whole Disk") { eject(request) }
        } message: { request in
            Text("This is all one physical disk, so these will be ejected too: \(store.companions(of: request.drive).map(\.name).formatted(.list(type: .and))).")
        }
        .task {
            // Runs only while the window is open.
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private var ejectAll: some View {
        let staying = store.drives.filter(store.staysConnected).map(\.name)
        return Button {
            Task { await store.eject(store.drivesForEjectAll) }
        } label: {
            Label(store.ejecting.isEmpty ? "Eject All" : "Ejecting…", systemImage: "eject.fill").labelStyle(.titleAndIcon)
        }
        .disabled(!store.ejecting.isEmpty || store.drivesForEjectAll.isEmpty)
        .help(staying.isEmpty ? "Eject every drive" : "Eject every drive except \(staying.formatted(.list(type: .and)))")
    }

    @ViewBuilder private func section(_ title: String, _ drives: [Drive]) -> some View {
        if !drives.isEmpty {
            Section(title) {
                ForEach(drives) { drive in
                    DriveRow(store: store, drive: drive) { request(drive, waitsUntilFinished: false) }
                }
            }
        }
    }

    private func request(_ drive: Drive, waitsUntilFinished: Bool) {
        let request = Request(drive: drive, waitsUntilFinished: waitsUntilFinished)
        if store.companions(of: drive).isEmpty { eject(request) } else { asking = request }
    }

    private func eject(_ request: Request) {
        if request.waitsUntilFinished { return store.ejectWhenFinished(request.drive) }
        Task {
            // Show what is in the way, even if the eject button in the sidebar was used.
            if await !store.eject([request.drive]), store.drives.contains(request.drive) { store.selection = request.drive.id }
        }
    }
}

/// How a drive is doing, in one symbol and a few words.
private struct StatusLabel: View {
    let store: DriveStore
    let drive: Drive
    /// The sidebar leaves this out, so that drives needing attention stand out there.
    var marksReady = false

    var body: some View {
        HStack(spacing: 4) {
            if store.isWaiting(drive) {
                Image(systemName: "hourglass")
            } else if !store.blockers(on: drive).isEmpty || store.problems[drive.id] != nil {
                Image(systemName: "exclamationmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
            } else if marksReady, !store.ejecting.contains(drive.id) {
                Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .green)
            }
            Text(store.ejecting.contains(drive.id) ? "Ejecting…" : Wording.status(of: drive, in: store)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

private struct DriveRow: View {
    let store: DriveStore
    let drive: Drive
    let eject: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: drive.path))
                .resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(drive.name).lineLimit(1).truncationMode(.middle)
                StatusLabel(store: store, drive: drive).font(.caption)
            }
            Spacer(minLength: 0)
            if store.ejecting.contains(drive.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("Eject \(drive.name)", systemImage: "eject.fill", action: eject)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                    .help("Eject “\(drive.name)”")
            }
        }
        .padding(.vertical, 4)
        .help(drive.name)
    }
}

private struct DriveDetail: View {
    let store: DriveStore
    let drive: Drive
    /// True to wait until nothing is using the drive.
    let eject: (Bool) -> Void

    private var blockers: [Blocker] { store.blockers(on: drive) }
    private var isEjecting: Bool { store.ejecting.contains(drive.id) }

    var body: some View {
        Form {
            if let message = store.ejectedMessage {
                Section { Notice(symbol: "checkmark.circle.fill", color: .green, title: "Safe to unplug", message: message) }
            }
            Section {
                header
                if drive.totalBytes > 0 { capacity }
            }
            if store.isWaiting(drive) {
                Section {
                    HStack {
                        Notice(symbol: "hourglass", color: .blue, title: "Waiting to eject",
                               message: "Keep it plugged in. It will eject once nothing has used it for \(Int(DriveStore.quietSeconds)) seconds, and this window will tell you.")
                        Button("Stop Waiting") { store.stopWaiting(drive) }
                    }
                }
            }
            if let problem = store.problems[drive.id] {
                Section { Notice(symbol: "exclamationmark.triangle.fill", color: .orange, title: problem.title, message: problem.message) }
            }
            Section("In Use By") {
                if blockers.isEmpty { Text("None of your apps").foregroundStyle(.secondary) }
                ForEach(blockers) { BlockerRow(store: store, drive: drive, blocker: $0) }
                if !store.isWaiting(drive), !blockers.isEmpty || store.problems[drive.id]?.isFailedEject == true {
                    LabeledContent {
                        Button("Eject When Finished") { eject(true) }.disabled(isEjecting)
                    } label: {
                        Text("Still copying or exporting?")
                        Text("Busy Drives can wait, then eject the drive once nothing is using it.")
                    }
                }
                systemCheck
            }
            Section("Network Sharing") {
                if let shares = store.shares[drive.id] {
                    SharingRow(store: store, drive: drive, shares: shares)
                } else {
                    Text("Not shared").foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle(isOn: Binding { store.isKept(drive) } set: { store.setKept(drive, $0) }) {
                    Text("Stay connected")
                    Text("Eject All skips this drive.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: drive.path))
                .resizable().frame(width: 56, height: 56).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(drive.name).font(.title2.weight(.semibold)).lineLimit(2)
                StatusLabel(store: store, drive: drive, marksReady: true)
            }
            Spacer(minLength: 12)
            Button { eject(false) } label: {
                Label(isEjecting ? "Ejecting…" : "Eject", systemImage: "eject.fill")
            }
            .controlSize(.large).buttonStyle(.borderedProminent)
            .disabled(isEjecting)
        }
        .padding(.vertical, 4)
    }

    private var capacity: some View {
        let used = max(0, drive.totalBytes - drive.freeBytes)
        return VStack(spacing: 6) {
            ProgressView(value: min(1, Double(used) / Double(drive.totalBytes)))
            HStack {
                Text("\(Wording.size(used)) used")
                Spacer()
                Text("\(Wording.size(drive.freeBytes)) available")
            }
            .font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var systemCheck: some View {
        LabeledContent {
            HStack {
                if store.checkingSystem { ProgressView().controlSize(.small) }
                Button(store.systemCheckedAt[drive.id] == nil ? "Check…" : "Check Again…") {
                    Task { await store.checkSystemProcesses(on: drive) }
                }
                .disabled(store.checkingSystem)
            }
        } label: {
            Text("macOS services")
            if let date = store.systemCheckedAt[drive.id] {
                let harmless = store.harmlessServices(on: drive).map(\.name)
                Text("Checked at \(date.formatted(date: .omitted, time: .shortened))."
                     + (harmless.isEmpty ? "" : " \(harmless.formatted(.list(type: .and))) \(harmless.count == 1 ? "has" : "have") files open here, but should let go when you eject."))
            } else {
                Text("Spotlight, Time Machine and others. Checking needs your password.")
            }
        }
    }
}

/// A short message with a colored symbol.
private struct Notice: View {
    let symbol: String
    let color: Color
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(color).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(message).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

/// Shown for a drive that other computers can open through File Sharing.
private struct SharingRow: View {
    let store: DriveStore
    let drive: Drive
    let shares: [NetworkShare]
    @State private var confirming = false
    @State private var ejectsAfter = false

    private var explanation: String {
        let folders = shares.filter { $0.path != drive.path }.map { "“\(($0.path as NSString).lastPathComponent)”" }
        let what = folders.count < shares.count
            ? "this drive"
            : "\(folders.formatted(.list(type: .and))) on this drive"
        let guests = shares.contains(where: \.allowsGuests) ? ", and guests don't need a password" : ""
        return "Other computers can open \(what)\(guests). Try Eject first. If another computer has something open on it, stop sharing it."
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "network").font(.system(size: 22)).foregroundStyle(.secondary).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text("Shared on your network").fontWeight(.semibold)
                Text(explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 6) {
                Button("Stop Sharing and Eject…") { ejectsAfter = true; confirming = true }
                Button("Stop Sharing…") { ejectsAfter = false; confirming = true }
            }
            .disabled(store.stoppingSharing || store.ejecting.contains(drive.id))
        }
        .alert("Stop sharing “\(drive.name)”?", isPresented: $confirming) {
            Button(ejectsAfter ? "Stop Sharing and Eject" : "Stop Sharing") {
                Task { await store.stopSharing(drive, thenEject: ejectsAfter) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(warning)
        }
    }

    private var warning: String {
        let companions = ejectsAfter ? store.companions(of: drive).map(\.name) : []
        let others = companions.isEmpty ? ""
            : " This is all one physical disk, so \(companions.formatted(.list(type: .and))) will be ejected too."
        return "Anyone using it over the network could lose their connection, and a file they are copying could be left incomplete.\(others) macOS will ask for your password. To share it again later, add it in System Settings › General › Sharing."
    }
}

private struct BlockerRow: View {
    let store: DriveStore
    let drive: Drive
    let blocker: Blocker
    @State private var showsFiles = false
    @State private var confirmingStop = false
    @State private var confirmingForce = false
    @State private var askedToQuit = false

    private let fileLimit = 100

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon.frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(blocker.name).fontWeight(.semibold)
                if blocker.blockedLastEject {
                    Text("Blocked the last eject").font(.callout.weight(.medium)).foregroundStyle(.orange)
                }
                Text(blocker.explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !blocker.files.isEmpty { fileList.padding(.top, 4) }
            }
            Spacer(minLength: 12)
            actions
        }
        .alert("Stop \(blocker.name)?", isPresented: $confirmingStop) {
            Button("Stop", role: .destructive) { askedToQuit = true; Task { await store.quit(blocker) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(blocker.isWriting
                 ? "It may be writing to this drive right now. A file it is in the middle of could be left incomplete."
                 : "Whatever it is doing will end.")
        }
        .alert("Force \(blocker.name) to quit?", isPresented: $confirmingForce) {
            Button("Force Quit", role: .destructive) { Task { await store.forceQuit(blocker) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unsaved work in \(blocker.name) will be lost, and a file it is writing could be damaged.")
        }
    }

    @ViewBuilder private var icon: some View {
        if let path = blocker.iconPath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable()
        } else {
            Image(systemName: blocker.kind == .fileSharing ? "network" : blocker.kind == .system ? "gearshape.fill" : "terminal.fill")
                .font(.system(size: 22)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch blocker.kind {
        case .app:
            VStack(alignment: .trailing, spacing: 6) {
                Button("Quit") { askedToQuit = true; Task { await store.quit(blocker) } }
                if askedToQuit { Button("Force Quit…") { confirmingForce = true } }
            }
        case .tool:
            VStack(alignment: .trailing, spacing: 6) {
                Button("Stop…") { confirmingStop = true }
                if askedToQuit { Button("Force Quit…") { confirmingForce = true } }
            }
        case .shell:
            Button("Show Window") { NSRunningApplication(processIdentifier: blocker.mainPID)?.activate() }
        case .fileSharing:
            Button("Sharing Settings…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!)
            }
        case .finder, .system:
            EmptyView()
        }
    }

    private var fileList: some View {
        DisclosureGroup(isExpanded: $showsFiles) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(blocker.files.prefix(fileLimit), id: \.path) { file in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(Wording.fileName(file, on: drive)).lineLimit(1).truncationMode(.middle)
                            Text(Wording.fileDetail(file, on: drive))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Button("Show in Finder", systemImage: "magnifyingglass") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show in Finder")
                    }
                    .help(file.path)
                }
                if blocker.files.count > fileLimit {
                    Text("and \(blocker.files.count - fileLimit) more").foregroundStyle(.secondary)
                }
            }
            .padding(.top, 6)
        } label: {
            Text(Wording.fileCount(blocker))
                .contentShape(.rect)
                .onTapGesture { withAnimation { showsFiles.toggle() } }
        }
    }
}

enum Wording {
    @MainActor static func status(of drive: Drive, in store: DriveStore) -> String {
        let blockers = store.blockers(on: drive)
        if store.isWaiting(drive) { return blockers.isEmpty ? "Waiting to eject" : "Waiting, \(status(blockers, isShared: false).lowercasedFirst)" }
        // It isn't "ready" if it has just refused to leave, even when nothing seems to be using it.
        if blockers.isEmpty, store.problems[drive.id]?.isFailedEject == true { return "Didn't eject" }
        return status(blockers, isShared: store.shares[drive.id] != nil)
    }

    static func status(_ blockers: [Blocker], isShared: Bool) -> String {
        let use = switch blockers.count {
        case 0: "Ready to eject"
        case 1: "Used by \(blockers[0].name)"
        default: "Used by \(blockers.count) \(blockers.allSatisfy { [.app, .finder, .shell].contains($0.kind) } ? "apps" : "programs")"
        }
        return isShared ? "Shared, \(use.lowercasedFirst)" : use
    }

    static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    static func fileCount(_ blocker: Blocker) -> String {
        let folders = blocker.files.filter { $0.kind == .workingFolder }.count
        let files = blocker.files.count - folders
        var parts: [String] = []
        if files > 0 { parts.append(files == 1 ? "1 file open" : "\(files) files open") }
        if folders > 0 { parts.append(folders == 1 ? "1 folder in use" : "\(folders) folders in use") }
        return parts.joined(separator: ", ")
    }

    static func fileName(_ file: OpenFile, on drive: Drive) -> String {
        file.path == drive.path ? drive.name : (file.path as NSString).lastPathComponent
    }

    static func fileDetail(_ file: OpenFile, on drive: Drive) -> String {
        let folder = (file.path as NSString).deletingLastPathComponent
        let isOnThisDrive = file.path == drive.path || file.path.hasPrefix(drive.path + "/")
        // Files on another volume of the same disk are shown with that volume's name.
        let base = isOnThisDrive ? drive.path + "/" : "/Volumes/"
        let place = file.path == drive.path || folder == drive.path
            ? "Top level of the drive"
            : String(folder.dropFirst(base.count)).replacingOccurrences(of: "/", with: " › ")
        return file.kind == .writing ? "\(place) (open for writing)" : place
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
