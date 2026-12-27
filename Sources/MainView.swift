import SwiftUI

struct MainView: View {
    @Bindable var store: DriveStore

    var body: some View {
        NavigationSplitView {
            List(store.drives, selection: $store.selection) { drive in
                DriveRow(drive: drive, blockers: store.blockers(on: drive), isEjecting: store.ejecting.contains(drive.id))
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            VStack(spacing: 0) {
                if case .ejected(let name) = store.notice {
                    Label("\(name) is ejected. You can unplug it.", systemImage: "checkmark.circle.fill")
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
}

private struct DriveRow: View {
    let drive: Drive
    let blockers: [Blocker]
    let isEjecting: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: drive.path))
                .resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(drive.name).lineLimit(1).truncationMode(.middle)
                Text(isEjecting ? "Ejecting…" : Wording.status(blockers))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isEjecting {
                ProgressView().controlSize(.small)
            } else if !blockers.isEmpty {
                Image(systemName: "exclamationmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .orange)
                    .accessibilityLabel("In use")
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

    private var blockers: [Blocker] { store.blockers(on: drive) }
    private var isEjecting: Bool { store.ejecting.contains(drive.id) }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(24)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if case .failed(let id, let message, _) = store.notice, id == drive.id {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("“\(drive.name)” didn't eject").fontWeight(.semibold)
                            Text(message).foregroundStyle(.secondary)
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
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            systemCheck.padding(.horizontal, 24).padding(.vertical, 12)
        }
        .confirmationDialog("Eject the whole disk?", isPresented: $confirmingCompanions) {
            Button("Eject All") { Task { await store.eject(drive) } }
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
            }
            Spacer()
            Button {
                if store.companions(of: drive).isEmpty {
                    Task { await store.eject(drive) }
                } else {
                    confirmingCompanions = true
                }
            } label: {
                Label(isEjecting ? "Ejecting…" : "Eject", systemImage: "eject.fill")
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(isEjecting)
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
            Image(systemName: blocker.kind == .system ? "gearshape.fill" : "terminal.fill")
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
    static func status(_ blockers: [Blocker]) -> String {
        switch blockers.count {
        case 0: "Ready to eject"
        case 1: "Used by \(blockers[0].name)"
        default: "Used by \(blockers[0].name) and \(blockers.count - 1) more"
        }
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
