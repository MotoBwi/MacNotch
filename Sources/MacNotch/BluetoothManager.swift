import Foundation
import IOBluetooth
import IOKit

/// Listens for Bluetooth device connections (AirPods, headphones, mouse, keyboard)
/// and triggers a short notch peek with device name and battery percentage.
@MainActor
final class BluetoothManager: NSObject, ObservableObject {
    struct ConnectedDevice {
        let name: String
        let icon: String
        let batteryPercent: Int?
    }

    @Published private(set) var lastDevice: ConnectedDevice?
    @Published private(set) var connectCount = 0

    private var notification: IOBluetoothUserNotification?

    override init() {
        super.init()
        notification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(handleConnect(_:device:))
        )
    }

    @objc private func handleConnect(_ note: IOBluetoothUserNotification?, device: IOBluetoothDevice?) {
        guard let device, let rawName = device.name, !rawName.isEmpty else { return }
        let address = device.addressString
        let icon = Self.symbol(for: rawName)

        // Battery info in IORegistry can take ~0.6s to populate after BT handshake.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self else { return }
            let battery = Self.batteryLevel(forName: rawName, address: address)
            self.lastDevice = ConnectedDevice(name: rawName, icon: icon, batteryPercent: battery)
            self.connectCount += 1
        }
    }

    private static func symbol(for name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") || lower.contains("headphone") || lower.contains("wh-") || lower.contains("qc") {
            return "headphones"
        }
        if lower.contains("mouse") { return "computermouse.fill" }
        if lower.contains("trackpad") { return "rectangle.and.hand.point.up.left.filled" }
        if lower.contains("keyboard") { return "keyboard.fill" }
        return "wave.3.right"
    }

    /// Reads Bluetooth device battery percentage from IOKit HID/BT registry entries.
    private static func batteryLevel(forName name: String, address: String?) -> Int? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("AppleDeviceManagementHIDEventService"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        let targetAddr = address?.replacingOccurrences(of: ":", with: "-").lowercased()
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let props = propsRef?.takeRetainedValue() as? [String: Any]
            else { continue }

            let product = (props["Product"] as? String)?.lowercased() ?? ""
            let devAddr = (props["DeviceAddress"] as? String)?.replacingOccurrences(of: ":", with: "-").lowercased()
            let matchesName = !product.isEmpty && (product == name.lowercased() || name.lowercased().contains(product))
            let matchesAddr = targetAddr != nil && devAddr == targetAddr
            guard matchesName || matchesAddr else { continue }

            if let pct = props["BatteryPercent"] as? Int { return pct }
            if let left = props["BatteryPercentLeft"] as? Int { return left }
            if let right = props["BatteryPercentRight"] as? Int { return right }
        }
        return nil
    }
}
