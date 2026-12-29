import SwiftUI

struct MainView: View {
    @Bindable var store: DriveStore

    var body: some View {
        NavigationSplitView {
            List(store.drives, selection: $store.selection) { drive in
                DriveRow(store: store, drive: drive)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if store.drives.count > 1 { ejectAll }
                    Credit().padding(.bottom, 10)
                }
            }
        } detail: {
            VStack(spacing: 0) {
                if let message = store.ejectedMessage {
                    Label(message, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24).padding(.vertical, 12)
                        .background(.green.opacity(0.1))
                }
                Group {
                    if let drive = store.selectedDrive {
                        DriveDetail(store: store, drive: drive).id(drive.id)
                    } else if !store.drives.isEmpty {
                        ContentUnavailableView("Choose a drive", systemImage: "externaldrive",
                                               description: Text("Pick one on the left to see what is using it."))
                    } else if store.hasScanned {
                        ContentUnavailableView("No drives to eject", systemImage: "externaldrive",
                                               description: Text("Plug in a drive or memory card and it will show up here."))
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity) // Keeps the green bar at the top.
            }
        }
        .frame(minWidth: 700, minHeight: 440)
        .task {
            // Runs only while the window is open.
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private var ejectAll: some View {
        let kept = store.drives.filter(store.staysConnected).map(\.name)
        return VStack(spacing: 0) {
            Divider()
            VStack(spacing: 6) {
                Button {
                    Task { await store.eject(store.drivesForEjectAll) }
                } label: {
                    Label(store.ejecting.isEmpty ? "Eject All" : "Ejecting…", systemImage: "eject.fill")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .disabled(!store.ejecting.isEmpty || store.drivesForEjectAll.isEmpty)
                if !kept.isEmpty {
                    Text("Leaves \(kept.formatted(.list(type: .and))) connected")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .lineLimit(2).help(kept.joined(separator: "\n"))
                }
            }
            .padding(12)
        }
    }
}

private struct DriveRow: View {
    let store: DriveStore
    let drive: Drive

    private var isEjecting: Bool { store.ejecting.contains(drive.id) }
    private var isInTheWay: Bool { !store.blockers(on: drive).isEmpty || store.problems[drive.id] != nil }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: drive.path))
                .resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(drive.name).lineLimit(1).truncationMode(.middle)
                Text(isEjecting ? "Ejecting…" : Wording.status(of: drive, in: store))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if store.staysConnected(drive) {
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                    .help("Eject All leaves this drive connected").accessibilityLabel("Stays connected")
            }
            if isEjecting {
                ProgressView().controlSize(.small)
            } else if store.isWaiting(drive) {
                Image(systemName: "hourglass").foregroundStyle(.secondary).accessibilityLabel("Waiting to eject")
            } else if isInTheWay {
                Image(systemName: "exclamationmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
                    .accessibilityLabel("Needs attention")
            }
        }
        .padding(.vertical, 4)
        .help(drive.name)
    }
}

private struct DriveDetail: View {
    let store: DriveStore
    let drive: Drive
    @State private var confirmingCompanions = false
    @State private var waitsUntilFinished = false

    private var blockers: [Blocker] { store.blockers(on: drive) }
    private var isEjecting: Bool { store.ejecting.contains(drive.id) }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if store.isWaiting(drive) {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Waiting to eject").fontWeight(.semibold)
                                Text("Keep it plugged in. It will eject once nothing has used it for \(Int(DriveStore.quietSeconds)) seconds, and this window will tell you.")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Button("Stop Waiting") { store.stopWaiting(drive) }
                        }
                        .padding(14)
                        .background(.blue.opacity(0.1), in: .rect(cornerRadius: 8))
                    }
                    if let problem = store.problems[drive.id] {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(problem.title).fontWeight(.semibold)
                            Text(problem.message).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(.orange.opacity(0.13), in: .rect(cornerRadius: 8))
                    }
                    if blockers.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Nothing of yours is using this drive").font(.headline)
                            Text("None of your apps have a file or folder open on it, so it should eject. If it won't, a macOS service is probably using it.")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(blockers) { blocker in
                            BlockerRow(store: store, drive: drive, blocker: blocker)
                            if blocker.id != blockers.last?.id { Divider() }
                        }
                    }
                    if let shares = store.shares[drive.id] {
                        Divider()
                        SharingRow(store: store, drive: drive, shares: shares)
                    }
                    Divider()
                    Toggle("Leave this drive connected when I use Eject All",
                           isOn: Binding { store.isKept(drive) } set: { store.setKept(drive, $0) })
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            systemCheck.padding(.horizontal, 24).padding(.vertical, 12)
        }
        .confirmationDialog("Eject the whole disk?", isPresented: $confirmingCompanions) {
            Button(waitsUntilFinished ? "Eject Whole Disk When Finished" : "Eject Whole Disk") { eject() }
        } message: {
            Text("This is all one physical disk, so these will be ejected too: \(store.companions(of: drive).map(\.name).formatted(.list(type: .and))).")
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: drive.path))
                .resizable().frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(drive.name).font(.title2.weight(.semibold)).lineLimit(2)
                Text("\(Wording.size(drive.freeBytes)) free of \(Wording.size(drive.totalBytes))")
                    .foregroundStyle(.secondary)
                Label(store.shares[drive.id] == nil ? "Not shared on your network" : "Shared on your network",
                      systemImage: "network")
                    .foregroundStyle(store.shares[drive.id] == nil ? .secondary : .primary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Button { ask(waiting: false) } label: {
                    Label(isEjecting ? "Ejecting…" : "Eject", systemImage: "eject.fill")
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                if !store.isWaiting(drive), !blockers.isEmpty || store.problems[drive.id]?.isFailedEject == true {
                    Button("Eject When Finished") { ask(waiting: true) }
                        .help("Waits until nothing is using the drive, then ejects it")
                }
            }
            .disabled(isEjecting)
        }
    }

    private func ask(waiting: Bool) {
        waitsUntilFinished = waiting
        if store.companions(of: drive).isEmpty { eject() } else { confirmingCompanions = true }
    }

    private func eject() {
        if waitsUntilFinished {
            store.ejectWhenFinished(drive)
        } else {
            Task { await store.eject([drive]) }
        }
    }

    private var systemCheck: some View {
        HStack {
            Group {
                if let date = store.systemCheckedAt[drive.id] {
                    Text("macOS services checked at \(date.formatted(date: .omitted, time: .shortened)).")
                } else {
                    Text("macOS services such as Spotlight and Time Machine are only visible with your password.")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            Spacer()
            if store.checkingSystem { ProgressView().controlSize(.small) }
            Button(store.systemCheckedAt[drive.id] == nil ? "Check macOS Services…" : "Check Again…") {
                Task { await store.checkSystemProcesses(on: drive) }
            }
            .disabled(store.checkingSystem)
        }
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
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "network").font(.system(size: 24)).foregroundStyle(.secondary).frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text("Shared on your network").font(.headline)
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
        HStack(alignment: .top, spacing: 14) {
            icon.frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(blocker.name).font(.headline)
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
                .font(.system(size: 24)).foregroundStyle(.secondary)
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
        if store.isWaiting(drive) { return blockers.isEmpty ? "Waiting to eject" : "Waiting · \(status(blockers, isShared: false))" }
        // It isn't "ready" if it has just refused to leave, even when nothing seems to be using it.
        if blockers.isEmpty, store.problems[drive.id]?.isFailedEject == true { return "Didn't eject" }
        return status(blockers, isShared: store.shares[drive.id] != nil)
    }

    static func status(_ blockers: [Blocker], isShared: Bool) -> String {
        let use = switch blockers.count {
        case 0: "Ready to eject"
        case 1: "Used by \(blockers[0].name)"
        default: "Used by \(blockers[0].name) and \(blockers.count - 1) more"
        }
        return isShared ? "Shared · \(use)" : use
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
        return file.kind == .writing ? "Open for writing · \(place)" : place
    }
}
