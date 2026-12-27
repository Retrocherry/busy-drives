import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let store = DriveStore()
    private var statusItem: NSStatusItem!
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "externaldrive.badge.questionmark",
                                           accessibilityDescription: "Busy Drives")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        installMainMenu()

        store.onEjectFailedElsewhere = { [weak self] in self?.showWindow() }
        store.start()

        let event = NSAppleEventManager.shared().currentAppleEvent
        let openedAtLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !openedAtLogin { showWindow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showWindow()
        return false
    }

    // MARK: Window

    @objc func showWindow() {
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
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil // Stops the repeating scan.
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: Menu bar

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu)
        Task {
            await store.refresh()
            fill(menu)
        }
    }

    private func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        if store.drives.isEmpty {
            menu.addItem(withTitle: store.hasScanned ? "No drives to eject" : "Checking drives…", action: nil, keyEquivalent: "")
        }
        for drive in store.drives {
            let item = NSMenuItem(title: drive.name, action: #selector(openDrive), keyEquivalent: "")
            item.target = self
            item.representedObject = drive.id
            let icon = NSWorkspace.shared.icon(forFile: drive.path)
            icon.size = NSSize(width: 24, height: 24)
            item.image = icon
            if #available(macOS 14.4, *) { item.subtitle = Wording.status(store.blockers(on: drive)) }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        add(to: menu, "Open Busy Drives", #selector(showWindow))
        add(to: menu, "Open When an Eject Fails", #selector(toggleAutoOpen)).state = DriveStore.opensOnFailedEject ? .on : .off
        add(to: menu, "Start at Login", #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Busy Drives", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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

    @objc private func toggleAutoOpen() { DriveStore.opensOnFailedEject.toggle() }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            NSAlert(error: error).runModal()
        }
    }

    private func installMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Busy Drives", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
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
    let uses = Scanner.openFiles(on: drives)
    for drive in drives {
        let blockers = BlockerBuilder.blockers(from: uses[drive.path] ?? [])
        print("\(drive.name) [\(drive.physicalDisk ?? "?")]: \(Wording.status(blockers))")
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
