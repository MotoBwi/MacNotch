import AppKit
import ApplicationServices

/// Catches the volume keys (F10/F11/F12) with a CGEventTap, so the system
/// volume popup is replaced by our notch HUD. Needs Accessibility permission.
@MainActor
final class MediaKeyTap {
    private var tap: CFMachPort?
    private var retryTimer: Timer?

    // Key codes from IOKit's ev_keymap.h (NX_KEYTYPE_*).
    private static let soundUp: Int = 0
    private static let soundDown: Int = 1
    private static let mute: Int = 7
    private static let brightnessUp: Int = 2
    private static let brightnessDown: Int = 3

    /// Shows the macOS Accessibility prompt if permission is missing, then starts the tap.
    func start() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) {
            createTap()
        } else {
            // Wait until the user turns MacNotch on in System Settings.
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard AXIsProcessTrusted() else { return }
                    timer.invalidate()
                    self?.createTap()
                }
            }
        }
    }

    private func createTap() {
        guard tap == nil else { return }
        // NSEvent.EventType.systemDefined = 14 (media keys arrive as this type).
        let mask = CGEventMask(1 << 14)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()

            // macOS disables slow taps; turn it back on.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                MainActor.assumeIsolated { me.reenable() }
                return Unmanaged.passUnretained(event)
            }
            let handled = MainActor.assumeIsolated { me.handle(event) }
            return handled ? nil : Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                          place: .headInsertEventTap,
                                          options: .defaultTap,
                                          eventsOfInterest: mask,
                                          callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
    }

    private func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Returns true when the key was a volume key we handled (event is swallowed).
    private func handle(_ cgEvent: CGEvent) -> Bool {
        guard let event = NSEvent(cgEvent: cgEvent),
              event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }

        let keyCode = (event.data1 & 0xFFFF_0000) >> 16
        let keyDown = ((event.data1 & 0xFF00) >> 8) == 0xA

        switch keyCode {
        case Self.soundUp, Self.soundDown, Self.mute:
            guard UserDefaults.standard.bool(forKey: SettingsKey.volumeHUD) else { return false }
            guard keyDown else { return true } // swallow key-up too
            let volume = VolumeManager.shared
            if keyCode == Self.soundUp { volume.up() }
            else if keyCode == Self.soundDown { volume.down() }
            else { volume.toggleMute() }
            return true
        case Self.brightnessUp, Self.brightnessDown:
            let brightness = BrightnessManager.shared
            guard brightness.isAvailable,
                  UserDefaults.standard.bool(forKey: SettingsKey.brightnessHUD)
            else { return false } // let macOS handle it
            guard keyDown else { return true }
            if keyCode == Self.brightnessUp { brightness.up() } else { brightness.down() }
            return true
        default:
            return false
        }
    }
}
