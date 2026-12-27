import AppKit
import ApplicationServices
import EventKit
import SwiftUI

/// Checks macOS permissions needed by MacNotch and guides the user to fix missing ones.
@MainActor
final class PermissionsManager: ObservableObject {
    static let shared = PermissionsManager()

    struct Item: Identifiable {
        enum Kind: String {
            case accessibility
            case calendars
            case automation
        }

        let kind: Kind
        let title: String
        let icon: String
        let isGranted: Bool
        let statusText: String
        let instruction: String
        let settingsURL: URL

        var id: String { kind.rawValue }
    }

    @Published private(set) var items: [Item] = []

    var hasMissingPermissions: Bool {
        items.contains { !$0.isGranted }
    }

    private let eventStore = EKEventStore()
    private var pollTimer: Timer?

    private init() {
        refresh()
    }

    func refresh() {
        let calStatus = EKEventStore.authorizationStatus(for: .event)
        let calGranted = calStatus == .fullAccess

        #if APP_STORE
        items = [
            Item(
                kind: .calendars,
                title: "Calendars",
                icon: "calendar",
                isGranted: calGranted,
                statusText: calGranted ? "Allowed" : (calStatus == .notDetermined ? "Not Requested" : "Not Allowed"),
                instruction: "Needed to show your next event. Click Fix, then allow Full Access for NotchDock in Privacy & Security → Calendars.",
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!
            ),
        ]
        #else
        let axGranted = AXIsProcessTrusted()
        let autoCheck = checkAutomation()

        items = [
            Item(
                kind: .accessibility,
                title: "Accessibility",
                icon: "hand.raised.fill",
                isGranted: axGranted,
                statusText: axGranted ? "Allowed" : "Not Allowed",
                instruction: "Needed for Volume & Brightness HUD. Click Fix, then turn on MacNotch (or click + to add it). If already on, toggle off & on.",
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
            ),
            Item(
                kind: .calendars,
                title: "Calendars",
                icon: "calendar",
                isGranted: calGranted,
                statusText: calGranted ? "Allowed" : (calStatus == .notDetermined ? "Not Requested" : "Not Allowed"),
                instruction: "Needed to show your next event. Click Fix, then allow Full Access for NotchDock in Privacy & Security → Calendars.",
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!
            ),
            Item(
                kind: .automation,
                title: "Automation (Media Apps)",
                icon: "gearshape.2.fill",
                isGranted: autoCheck.granted,
                statusText: autoCheck.status,
                instruction: "Needed to read & control Music, Spotify, Chrome, or Safari. Click Fix and enable toggles under MacNotch. For YouTube progress in Chrome: View → Developer → Allow JavaScript from Apple Events.",
                settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
            ),
        ]
        #endif
    }

    func fix(_ item: Item) {
        switch item.kind {
        case .accessibility:
            // Register the app in the Accessibility list if not present, then open Settings.
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            NSWorkspace.shared.open(item.settingsURL)

        case .calendars:
            if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
                Task {
                    _ = try? await eventStore.requestFullAccessToEvents()
                    refresh()
                }
            } else {
                NSWorkspace.shared.open(item.settingsURL)
            }

        case .automation:
            NSWorkspace.shared.open(item.settingsURL)
        }
    }

    func startPolling() {
        stopPolling()
        refresh()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// Checks Automation permission for currently running media players / browsers.
    private func checkAutomation() -> (granted: Bool, status: String) {
        let targets = [
            "com.spotify.client",
            "com.apple.Music",
            "com.google.Chrome",
            "com.apple.Safari",
        ]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let activeTargets = targets.filter { running.contains($0) }
        guard !activeTargets.isEmpty else {
            return (true, "Allowed (or no player running)")
        }

        var needsConsent = false
        for bundleID in activeTargets {
            guard let data = bundleID.data(using: .utf8) else { continue }
            var desc = AEDesc()
            let createErr = data.withUnsafeBytes { ptr in
                AECreateDesc(DescType(typeApplicationBundleID), ptr.baseAddress, data.count, &desc)
            }
            guard createErr == noErr else { continue }
            defer { AEDisposeDesc(&desc) }

            let status = AEDeterminePermissionToAutomateTarget(&desc, typeWildCard, typeWildCard, false)
            if status == OSStatus(errAEEventNotPermitted) {
                return (false, "Denied")
            }
            if status == OSStatus(errAEEventWouldRequireUserConsent) {
                needsConsent = true
            }
        }
        return needsConsent ? (false, "Needs Approval") : (true, "Allowed")
    }
}

/// Dialog view listing missing/granted permissions with one-click Fix buttons.
struct PermissionsView: View {
    @ObservedObject var manager: PermissionsManager
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: manager.hasMissingPermissions ? "lock.shield.fill" : "checkmark.shield.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(manager.hasMissingPermissions ? .orange : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(manager.hasMissingPermissions ? "Permissions Required" : "All Permissions Allowed")
                        .font(.headline)
                    Text("NotchDock needs these macOS permissions for Calendar, Camera, and Media controls.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(spacing: 10) {
                ForEach(manager.items) { item in
                    PermissionRow(item: item) {
                        manager.fix(item)
                    }
                }
            }

            Divider()

            HStack {
                Button("Re-check") {
                    manager.refresh()
                }
                Spacer()
                Button(manager.hasMissingPermissions ? "Continue Anyway" : "Done") {
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { manager.startPolling() }
        .onDisappear { manager.stopPolling() }
    }
}

private struct PermissionRow: View {
    let item: PermissionsManager.Item
    let onFix: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.isGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 18))
                .foregroundStyle(item.isGranted ? .green : .orange)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                    Text("• \(item.statusText)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(item.isGranted ? .green : .orange)
                }
                Text(item.instruction)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if !item.isGranted {
                Button("Fix", action: onFix)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Manages the Permissions dialog window.
@MainActor
final class PermissionsWindowController {
    private var window: NSWindow?

    func showIfNeeded() {
        PermissionsManager.shared.refresh()
        if PermissionsManager.shared.hasMissingPermissions {
            show()
        }
    }

    func show() {
        PermissionsManager.shared.refresh()
        if window == nil {
            let view = PermissionsView(manager: .shared) { [weak self] in
                self?.window?.close()
            }
            let win = NSWindow(contentViewController: NSHostingController(rootView: view))
            win.title = "NotchDock Permissions"
            win.styleMask = [.titled, .closable]
            win.isReleasedWhenClosed = false
            win.center()
            self.window = win
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
