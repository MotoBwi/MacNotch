import AppKit

// Entry point: run as an agent app (no Dock icon), like a menu bar utility.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
