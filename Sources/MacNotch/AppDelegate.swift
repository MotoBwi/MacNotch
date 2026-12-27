import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notchController: NotchController?
    private var statusItem: NSStatusItem?
    #if !APP_STORE
    private let mediaKeyTap = MediaKeyTap()
    #endif
    private let settingsWindow = SettingsWindowController()
    private let permissionsWindow = PermissionsWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        SettingsKey.registerDefaults()
        notchController = NotchController()
        notchController?.show()
        setupStatusItem()
        #if !APP_STORE
        mediaKeyTap.start()
        NotificationMonitor.shared.start()
        UpdateManager.shared.startAutomaticChecks()
        #endif

        // Check required permissions shortly after launch so any initial prompts settle.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.permissionsWindow.showIfNeeded()
        }

        // Re-place the panel when displays change (plug/unplug, resolution).
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.notchController?.reposition() }
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Same sparkle as the app icon; template images follow light/dark menu bars.
        let image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "NotchDock")
        image?.isTemplate = true
        item.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false // so the update item can be greyed out while busy

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let permissions = NSMenuItem(title: "Permissions…", action: #selector(openPermissions), keyEquivalent: "")
        permissions.target = self
        menu.addItem(permissions)

        #if !APP_STORE
        let update = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        update.target = self
        menu.addItem(update)
        UpdateManager.shared.menuItem = update
        #endif

        let login = NSMenuItem(title: "Launch at Login",
                               action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.tag = Self.loginItemTag
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit NotchDock",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    private static let loginItemTag = 1

    @objc private func openSettings() {
        settingsWindow.show()
    }

    @objc private func openPermissions() {
        permissionsWindow.show()
    }

    #if !APP_STORE
    @objc private func checkForUpdates() {
        UpdateManager.shared.checkNow()
    }
    #endif

    /// Registers the app as a login item (only works when run as MacNotch.app).
    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change Launch at Login"
            alert.informativeText = "Run NotchDock from the Applications folder, not from the terminal.\n\n\(error.localizedDescription)"
            alert.runModal()
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    /// Refresh the checkmark each time the menu opens.
    func menuWillOpen(_ menu: NSMenu) {
        menu.item(withTag: Self.loginItemTag)?.state =
            SMAppService.mainApp.status == .enabled ? .on : .off
    }
}
