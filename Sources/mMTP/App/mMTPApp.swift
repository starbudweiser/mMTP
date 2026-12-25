import AppKit
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?

    private let store = AppStore.shared
    private var isSilent = false
    private var capturePath: String?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        isSilent = args.contains("--silent")
        let isDemo = args.contains("--demo")
        if let idx = args.firstIndex(of: "--theme"), idx + 1 < args.count {
            let t = args[idx + 1]
            if t == "light" { store.settings.theme = .light }
            else if t == "dark" { store.settings.theme = .dark }
        }
        if let idx = args.firstIndex(of: "--capture"), idx + 1 < args.count {
            capturePath = args[idx + 1]
        }

        store.onStatusChanged = { [weak self] in
            self?.applyPresenceAndStatusItem()
        }
        store.start(demo: isDemo)
        setupMainMenu()
        applyPresenceAndStatusItem()
        createMainWindow()

        if let window = mainWindow {
            window.centerOnPointerScreen()
            if isSilent {
                window.orderBack(nil)
            } else {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        if let path = capturePath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.captureMainWindow(to: path)
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        store.settings.presence == .dock
    }

    // MARK: - Fenêtre principale

    private func createMainWindow() {
        let content = MainWindowView(store: store, onOpenSettings: { [weak self] in
            self?.showSettingsWindow()
        })
        let host = NSHostingController(rootView: content)
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 690),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = Paths.isDev ? "mMTP Dev" : "mMTP"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.backgroundColor = Theme.chatNS
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 1020, height: 620)
        w.contentViewController = host
        w.setContentSize(NSSize(width: 1140, height: 690))
        w.delegate = self

        let toolbar = NSToolbar(identifier: "mMTPMainToolbar")
        toolbar.showsBaselineSeparator = false
        w.toolbar = toolbar
        w.toolbarStyle = .unifiedCompact

        mainWindow = w
    }

    @objc func showMainWindow() {
        if mainWindow == nil { createMainWindow() }
        guard let w = mainWindow else { return }
        if !w.isVisible { w.centerOnPointerScreen() }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showSettingsWindow() {
        if settingsWindow == nil {
            let view = SettingsView(store: store)
            let host = NSHostingController(rootView: view)
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 340),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = L.t("set.title")
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.backgroundColor = Theme.chatNS
            w.isReleasedWhenClosed = false
            w.contentViewController = host
            settingsWindow = w
        }
        guard let w = settingsWindow else { return }
        w.centerOnHostAppWindow()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showAboutWindow() {
        AboutWindow.show()
    }

    // MARK: - Présence macOS (Dock + Barre de menus)

    private func applyPresenceAndStatusItem() {
        let presence = store.settings.presence
        let policy: NSApplication.ActivationPolicy = (presence == .menubar) ? .accessory : .regular
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }

        if presence == .dock {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
        } else {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.menu = nil // règle Socle : jamais assigner statusItem.menu
                if let btn = item.button {
                    btn.target = self
                    btn.action = #selector(statusItemClicked(_:))
                    btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    btn.imagePosition = .imageLeading
                }
                statusItem = item
            }
            updateStatusItemAppearance()
        }
    }

    private func updateStatusItemAppearance() {
        guard let btn = statusItem?.button else { return }
        btn.image = Self.makeAndroidMenuBarIcon()
        let count = store.totalMountedCount
        btn.title = count > 0 ? " \(count)" : ""
    }

    /// Silhouette en couleur (vert Android, sans carré de fond, 18×18 pt) demandée par l'utilisateur.
    private static func makeAndroidMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            let green = NSColor(srgbRed: 0.239, green: 0.863, blue: 0.518, alpha: 1.0)
            let cut = NSColor(srgbRed: 0.03, green: 0.15, blue: 0.08, alpha: 1.0)

            // Antennes
            green.setStroke()
            let ant = NSBezierPath()
            ant.lineWidth = 1.6
            ant.lineCapStyle = .round
            ant.move(to: NSPoint(x: 6.2, y: 13.8))
            ant.line(to: NSPoint(x: 4.5, y: 16.4))
            ant.move(to: NSPoint(x: 11.8, y: 13.8))
            ant.line(to: NSPoint(x: 13.5, y: 16.4))
            ant.stroke()

            // Corps Android arrondi
            green.setFill()
            let body = NSBezierPath(roundedRect: NSRect(x: 2.5, y: 2.0, width: 13.0, height: 12.2), xRadius: 5.5, yRadius: 5.5)
            body.fill()

            // Yeux
            cut.setFill()
            NSBezierPath(ovalIn: NSRect(x: 5.8, y: 9.8, width: 1.9, height: 1.9)).fill()
            NSBezierPath(ovalIn: NSRect(x: 10.3, y: 9.8, width: 1.9, height: 1.9)).fill()

            // Symbole USB/montage discret
            cut.setStroke()
            let plus = NSBezierPath()
            plus.lineWidth = 1.4
            plus.lineCapStyle = .round
            plus.move(to: NSPoint(x: 6.5, y: 5.8))
            plus.line(to: NSPoint(x: 11.5, y: 5.8))
            plus.move(to: NSPoint(x: 9.0, y: 4.0))
            plus.line(to: NSPoint(x: 9.0, y: 7.6))
            plus.stroke()

            return true
        }
        img.isTemplate = false
        return img
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        guard let item = statusItem else { return }
        let menu = buildStatusMenu()
        item.socleShow(menu)
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let openItem = NSMenuItem(title: L.t("menu.open"), action: #selector(showMainWindow), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(.separator())

        if store.devices.isEmpty {
            let empty = NSMenuItem(title: L.t("menu.no_device"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for dev in store.devices {
                let header = NSMenuItem(title: dev.descriptor.productName, action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)

                for vol in dev.volumes {
                    if let url = vol.status.mountURL {
                        let openVol = NSMenuItem(title: L.t("menu.open_vol", vol.storage.displayName), action: #selector(menuOpenURL(_:)), keyEquivalent: "")
                        openVol.target = self
                        openVol.representedObject = url
                        menu.addItem(openVol)

                        let ejectVol = NSMenuItem(title: L.t("menu.eject_vol", vol.storage.displayName), action: #selector(menuEjectVolume(_:)), keyEquivalent: "")
                        ejectVol.target = self
                        ejectVol.representedObject = [dev.id, vol.id]
                        menu.addItem(ejectVol)
                    } else {
                        let mountVol = NSMenuItem(title: L.t("menu.mount_vol", vol.storage.displayName), action: #selector(menuMountVolume(_:)), keyEquivalent: "")
                        mountVol.target = self
                        mountVol.representedObject = [dev.id, vol.id]
                        menu.addItem(mountVol)
                    }
                }
                menu.addItem(.separator())
            }
        }

        if store.totalMountedCount > 0 {
            let ejectAll = NSMenuItem(title: L.t("menu.eject_all"), action: #selector(menuEjectAll), keyEquivalent: "E")
            ejectAll.target = self
            menu.addItem(ejectAll)
        }

        let refresh = NSMenuItem(title: L.t("menu.refresh"), action: #selector(menuRefreshUSB), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: L.t("menu.settings"), action: #selector(showSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let aboutItem = NSMenuItem(title: L.t("menu.about"), action: #selector(showAboutWindow), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(title: L.t("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        return menu
    }

    @objc private func menuOpenURL(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            FinderMounter.openInFinder(url)
        }
    }

    @objc private func menuMountVolume(_ sender: NSMenuItem) {
        if let pair = sender.representedObject as? [String], pair.count == 2 {
            Task { await store.mountVolume(deviceID: pair[0], volumeID: pair[1]) }
        }
    }

    @objc private func menuEjectVolume(_ sender: NSMenuItem) {
        if let pair = sender.representedObject as? [String], pair.count == 2 {
            Task { await store.ejectVolume(deviceID: pair[0], volumeID: pair[1]) }
        }
    }

    @objc private func menuEjectAll() {
        Task { await store.ejectAll() }
    }

    @objc private func menuRefreshUSB() {
        store.refreshUSB()
    }

    // MARK: - Barre de menus principale macOS

    private func setupMainMenu() {
        let main = NSMenu()

        let appMenuItem = NSMenuItem()
        main.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: L.t("menu.about"), action: #selector(showAboutWindow), keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: L.t("menu.settings"), action: #selector(showSettingsWindow), keyEquivalent: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: L.t("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu

        let winMenuItem = NSMenuItem()
        main.addItem(winMenuItem)
        let winMenu = NSMenu(title: L.t("menu.window"))
        winMenu.addItem(NSMenuItem(title: L.t("menu.close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        winMenu.addItem(NSMenuItem(title: L.t("menu.minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        winMenuItem.submenu = winMenu

        NSApp.mainMenu = main
    }

    // MARK: - Capture silencieuse (boutons de fenêtre compris)

    private func captureMainWindow(to path: String) {
        guard let window = mainWindow,
              let rootView = window.contentView?.superview else { return }
        let bounds = rootView.bounds
        guard let rep = rootView.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        rootView.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }
}
