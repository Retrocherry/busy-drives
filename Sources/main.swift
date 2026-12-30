import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let store = DriveStore()
    private var statusItem: NSStatusItem!
    private var window: NSWindow?
    private var preferencesWindow: NSWindow?
    private var updateWindow: NSWindow?
    private let updater = Updater()
    /// Counts changes to the menu bar icon, so that an old message doesn't clear a newer one.
    private var menuBarChanges = 0
    private lazy var preferences = Preferences(store: store) { [weak self] in self?.ejectAll() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        showInMenuBar(nil)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false // Lines without an action are dimmed below.
        statusItem.menu = menu
        installMainMenu()

        store.onEjectFailedElsewhere = { [weak self] in self?.showWindow() }
        store.onEjectedAfterWait = { [weak self] in self?.showWindow(takingFocus: false) }
        store.start()
        _ = preferences // Turns on what was on last time.
        updater.onFound = { [weak self] in self?.showUpdate(takingFocus: false) }
        updater.isAppWorking = { [store] in store.isWorking }
        updater.start()

        let event = NSAppleEventManager.shared().currentAppleEvent
        let openedAtLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !openedAtLogin { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    // MARK: Window

    @objc private func openWindow() { showWindow() }

    func showWindow(takingFocus: Bool = true) {
        if window == nil {
            let created = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
            created.title = "Busy Drives"
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            created.setFrameAutosaveName("main")
            window = created
        }
        if window?.contentViewController == nil {
            let frame = window!.frame
            window!.contentViewController = NSHostingController(rootView: MainView(store: store))
            window!.setFrame(frame, display: false)
        }
        // A Dock icon only while the window is open; otherwise just the menu bar.
        NSApp.setActivationPolicy(.regular)
        if takingFocus {
            window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window?.orderFrontRegardless() // Visible, but typing stays in the app in use.
        }
    }

    @objc private func openPreferences() {
        preferencesWindow = show(preferencesWindow, titled: "Preferences", PreferencesView(
            store: store, preferences: preferences, updater: updater, checkForUpdates: { [weak self] in self?.checkForUpdates() }))
    }

    @objc private func checkForUpdates() {
        showUpdate()
        Task { await updater.check(isAutomatic: false) }
    }

    @objc private func openUpdate() {
        updater.offer()
        showUpdate()
    }

    private func showUpdate(takingFocus: Bool = true) {
        updateWindow = show(updateWindow, titled: "Software Update", takingFocus: takingFocus, UpdateView(
            updater: updater, store: store, close: { [weak self] in self?.updateWindow?.close() }))
    }

    private func show(_ existing: NSWindow?, titled title: String, takingFocus: Bool = true, _ view: some View) -> NSWindow {
        let shown = existing ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        shown.title = title
        shown.isReleasedWhenClosed = false
        shown.delegate = self
        if shown.contentViewController == nil {
            shown.contentViewController = NSHostingController(rootView: view)
            shown.center()
        }
        NSApp.setActivationPolicy(.regular)
        if takingFocus {
            shown.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            shown.orderFrontRegardless() // Visible, but typing stays in the app in use.
        }
        return shown
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        closing.contentViewController = nil // Stops the repeating scan.
        if closing === window { store.clearEjectedMessage() }
        let isLast = [window, preferencesWindow, updateWindow].allSatisfy { $0?.contentViewController == nil }
        if isLast { NSApp.setActivationPolicy(.accessory) }
    }

    // MARK: Menu bar

    /// Shows the usual icon, or a short message beside a different one.
    private func showInMenuBar(_ message: String?, symbol: String = "externaldrive.badge.questionmark") {
        menuBarChanges += 1
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Busy Drives")
        statusItem.button?.title = message ?? ""
        statusItem.button?.imagePosition = message == nil ? .imageOnly : .imageLeading
    }

    @objc private func ejectAll() {
        guard store.ejecting.isEmpty else { return }
        Task {
            await store.refresh()
            guard store.ejecting.isEmpty else { return } // The shortcut was pressed twice.
            let leaving = store.drivesForEjectAll
            let staysBehind = leaving.count < store.drives.count
            if leaving.isEmpty { return await flash(staysBehind ? "Drives left connected" : "No drives", symbol: "externaldrive") }
            showInMenuBar("Ejecting…", symbol: "eject")
            guard await store.eject(leaving) else {
                showInMenuBar(nil)
                return showWindow() // On the first drive that wouldn't leave.
            }
            // Never "safe to unplug" while a drive is still connected.
            await flash(staysBehind ? "\(leaving.count) ejected" : "Safe to unplug", symbol: "checkmark.circle")
        }
    }

    private func flash(_ message: String, symbol: String) async {
        showInMenuBar(message, symbol: symbol)
        let change = menuBarChanges
        try? await Task.sleep(for: .seconds(6))
        if change == menuBarChanges { showInMenuBar(nil) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu)
        Task {
            await store.refresh()
            fill(menu)
        }
    }

    /// Changes only the lines that differ. Refilling the whole menu while it is open leaves a gap at the bottom.
    private func fill(_ menu: NSMenu) {
        let wanted = menuItems()
        for old in menu.items where !wanted.contains(where: { $0.identifier == old.identifier }) { menu.removeItem(old) }
        for (index, new) in wanted.enumerated() {
            if index < menu.items.count, menu.items[index].identifier == new.identifier {
                let old = menu.items[index]
                if old.title != new.title { old.title = new.title }
                if old.action != new.action { old.action = new.action }
                if old.isEnabled != new.isEnabled { old.isEnabled = new.isEnabled }
                if old.keyEquivalent != new.keyEquivalent {
                    old.keyEquivalent = new.keyEquivalent
                    old.keyEquivalentModifierMask = new.keyEquivalentModifierMask
                }
                if #available(macOS 14.4, *), old.subtitle != new.subtitle { old.subtitle = new.subtitle }
            } else {
                if let moved = menu.items.first(where: { $0.identifier == new.identifier }) { menu.removeItem(moved) }
                menu.insertItem(new, at: index)
            }
        }
    }

    /// Every line the menu should have now, each with its own identifier.
    private func menuItems() -> [NSMenuItem] {
        let menu = NSMenu()
        if store.drives.isEmpty {
            menu.addItem(withTitle: store.hasScanned ? "No drives to eject" : "Checking drives…", action: nil, keyEquivalent: "")
                .identifier = .init("empty")
        }
        for drive in store.drives {
            let item = NSMenuItem(title: drive.name, action: #selector(openDrive), keyEquivalent: "")
            item.target = self
            item.representedObject = drive.id
            item.identifier = .init("drive " + drive.id)
            let icon = NSWorkspace.shared.icon(forFile: drive.path)
            icon.size = NSSize(width: 24, height: 24)
            item.image = icon
            if #available(macOS 14.4, *) { item.subtitle = Wording.status(of: drive, in: store) }
            menu.addItem(item)
        }
        if store.drives.count > 1 {
            menu.addItem(.separator())
            let item = add(to: menu, "Eject All", #selector(ejectAll))
            item.image = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: nil)
            if preferences.usesHotKey {
                item.keyEquivalent = "e"
                item.keyEquivalentModifierMask = [.control, .option, .command]
            }
            if !store.ejecting.isEmpty || store.drivesForEjectAll.isEmpty { item.action = nil } // Dims it.
        }
        menu.addItem(.separator())
        add(to: menu, "Open Busy Drives", #selector(openWindow))
        if let newer = updater.newer { add(to: menu, "Update to \(newer.version)…", #selector(openUpdate)) }
        add(to: menu, "Preferences…", #selector(openPreferences)).keyEquivalent = ","
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Busy Drives", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let items = menu.items
        menu.removeAllItems() // So that they can go in the real menu.
        for (index, item) in items.enumerated() {
            item.isEnabled = item.action != nil
            // Lines above the bottom section come and go, so a separator is known by its distance from the end.
            if item.isSeparatorItem { item.identifier = .init("separator \(items.count - index)") }
            if item.identifier == nil { item.identifier = .init(item.title) }
        }
        return items
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func openDrive(_ sender: NSMenuItem) {
        store.selection = sender.representedObject as? String
        showWindow()
    }

    @objc private func showAbout() {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let credit = NSMutableAttributedString(string: "by Gabe Silverstein", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered,
        ])
        credit.addAttribute(.link, value: "https://gabesilverstein.com", range: (credit.string as NSString).range(of: "Gabe Silverstein"))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credit])
    }

    private func installMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        add(to: appMenu, "About Busy Drives", #selector(showAbout))
        if Updater.isSupported { add(to: appMenu, "Check for Updates…", #selector(checkForUpdates)) }
        appMenu.addItem(.separator())
        add(to: appMenu, "Preferences…", #selector(openPreferences)).keyEquivalent = ","
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Busy Drives", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Busy Drives", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = windowMenu
        NSApp.mainMenu = main
    }
}

/// `BusyDrives --scan` prints what the app would show, without opening it.
func printScan() {
    let drives = Scanner.drives()
    let uses = Scanner.openFiles(on: drives) ?? [:], shares = Scanner.shares(on: drives)
    for drive in drives {
        let blockers = BlockerBuilder.blockers(from: uses[drive.path] ?? [])
        print("\(drive.name) [\(drive.physicalDisk ?? "?")]: \(Wording.status(blockers, isShared: shares[drive.path] != nil))")
        for share in shares[drive.path] ?? [] {
            print("  - shared: \(share.path)\(share.allowsGuests ? " (guests allowed)" : "")")
        }
        for blocker in blockers {
            print("  - \(blocker.name) (\(blocker.kind), pid \(blocker.mainPID)): \(Wording.fileCount(blocker))")
            for file in blocker.files.prefix(5) { print("      \(file.path) [\(file.kind)]") }
        }
    }
}

if CommandLine.arguments.contains("--scan") {
    printScan()
} else {
    MainActor.assumeIsolated {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}
