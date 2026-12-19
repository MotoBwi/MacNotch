import Foundation
import IOKit.ps

/// Reads battery level and charging state from IOKit power sources (public API).
@MainActor
final class BatteryManager: ObservableObject {
    @Published private(set) var level: Int = 100
    @Published private(set) var isCharging = false
    /// True when a charger is connected (even if the battery is full and not charging).
    @Published private(set) var isPluggedIn = false

    private var runLoopSource: CFRunLoopSource?

    init() {
        refresh()
        startListening()
    }

    /// IOKit calls back right away when power changes (plug in, unplug, level change).
    private func startListening() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { ctx in
            guard let ctx else { return }
            let manager = Unmanaged<BatteryManager>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { manager.refresh() }
        }
        guard let source = IOPSNotificationCreateRunLoopSource(callback, context)?
            .takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        runLoopSource = source
    }

    func refresh() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return }

        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?
                    .takeUnretainedValue() as? [String: Any],
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            level = current * 100 / max
            isCharging = (desc[kIOPSIsChargingKey] as? Bool) ?? false
            isPluggedIn = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            return
        }
    }
}
