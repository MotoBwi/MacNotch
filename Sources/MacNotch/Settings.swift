import AppKit
import ServiceManagement
import SwiftUI

/// UserDefaults keys for every on/off option. All default to on.
enum SettingsKey {
    static let showMusic = "showMusic"
    static let showCalendar = "showCalendar"
    static let showTimer = "showTimer"
    static let showBatteryPercent = "showBatteryPercent"
    static let chargingAnimation = "chargingAnimation"
    static let volumeHUD = "volumeHUD"
    static let brightnessHUD = "brightnessHUD"
    static let bluetoothPeek = "bluetoothPeek"
    static let cpuSpikeAlert = "cpuSpikeAlert"
    static let showSystemStats = "showSystemStats"
    static let showFileShelf = "showFileShelf"
    static let notificationIcon = "notificationIcon"
    static let autoUpdateCheck = "autoUpdateCheck"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            showMusic: true, showCalendar: true, showTimer: true,
            showBatteryPercent: true, chargingAnimation: true,
            volumeHUD: true, brightnessHUD: true,
            bluetoothPeek: true, cpuSpikeAlert: true,
            showSystemStats: true, showFileShelf: true,
            notificationIcon: true,
            autoUpdateCheck: true,
        ])
    }
}

/// The settings form.
struct SettingsView: View {
    @AppStorage(SettingsKey.showMusic) private var showMusic = true
    @AppStorage(SettingsKey.showCalendar) private var showCalendar = true
    @AppStorage(SettingsKey.showTimer) private var showTimer = true
    @AppStorage(SettingsKey.showBatteryPercent) private var showBatteryPercent = true
    @AppStorage(SettingsKey.chargingAnimation) private var chargingAnimation = true
    @AppStorage(SettingsKey.volumeHUD) private var volumeHUD = true
    @AppStorage(SettingsKey.brightnessHUD) private var brightnessHUD = true
    @AppStorage(SettingsKey.bluetoothPeek) private var bluetoothPeek = true
    @AppStorage(SettingsKey.cpuSpikeAlert) private var cpuSpikeAlert = true
    @AppStorage(SettingsKey.showSystemStats) private var showSystemStats = true
    @AppStorage(SettingsKey.showFileShelf) private var showFileShelf = true
    @AppStorage(SettingsKey.notificationIcon) private var notificationIcon = true
    @AppStorage(SettingsKey.autoUpdateCheck) private var autoUpdateCheck = true

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Notch content") {
                Toggle("Music player", isOn: $showMusic)
                Toggle("Calendar event", isOn: $showCalendar)
                Toggle("Timer", isOn: $showTimer)
                Toggle("File shelf (drag & drop)", isOn: $showFileShelf)
                Toggle("Network & CPU stats", isOn: $showSystemStats)
                Toggle("Battery % when closed", isOn: $showBatteryPercent)
            }
            Section("Pop-ups") {
                Toggle("Charging animation", isOn: $chargingAnimation)
                Toggle("Bluetooth connect peek", isOn: $bluetoothPeek)
                Toggle("CPU spike alert", isOn: $cpuSpikeAlert)
                #if !APP_STORE
                Toggle("Notification app icon (5s)", isOn: $notificationIcon)
                Toggle("Volume HUD", isOn: $volumeHUD)
                Toggle("Brightness HUD", isOn: $brightnessHUD)
                Text("When a HUD is off, macOS shows its own pop-up instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #endif
            }
            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
            #if !APP_STORE
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $autoUpdateCheck)
                HStack {
                    Text("Version \(UpdateManager.currentVersion)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { UpdateManager.shared.checkNow() }
                }
            }
            #else
            Section("About") {
                HStack {
                    Text("Version")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                        .foregroundStyle(.secondary)
                }
            }
            #endif
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        // Skip when the toggle was reset after an error.
        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Could not change: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// Opens one settings window and brings it to the front.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "NotchDock Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        // Agent apps are never "active" by default, so activate first.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
