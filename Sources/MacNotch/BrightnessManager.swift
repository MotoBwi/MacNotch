#if !APP_STORE
import CoreGraphics
import Foundation

/// Reads and changes the built-in display brightness.
/// Uses the private DisplayServices framework (same as Alcove), loaded at runtime
/// so the app still launches if Apple removes or renames it.
@MainActor
final class BrightnessManager: ObservableObject {
    static let shared = BrightnessManager()

    @Published private(set) var brightness: Float = 0 // 0...1
    /// Increments on every change, so the view can open the notch.
    @Published private(set) var changeCount = 0

    private static let step: Float = 1.0 / 16 // same step as macOS

    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let getBrightness: GetFn?
    private let setBrightness: SetFn?

    /// False when DisplayServices could not be loaded; then brightness keys are left to macOS.
    var isAvailable: Bool { getBrightness != nil && setBrightness != nil }

    private init() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        let handle = dlopen(path, RTLD_LAZY)
        getBrightness = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }
            .map { unsafeBitCast($0, to: GetFn.self) }
        setBrightness = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }
            .map { unsafeBitCast($0, to: SetFn.self) }
        read()
    }

    func up() { set(brightness + Self.step) }
    func down() { set(brightness - Self.step) }

    private func set(_ value: Float) {
        guard let setBrightness else { return }
        _ = setBrightness(Self.builtInDisplay(), min(max(value, 0), 1))
        read()
        changeCount += 1
    }

    private func read() {
        guard let getBrightness else { return }
        var value: Float = 0
        if getBrightness(Self.builtInDisplay(), &value) == 0 {
            brightness = value
        }
    }

    /// The laptop screen; falls back to the main display.
    private static func builtInDisplay() -> CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(16, &ids, &count)
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }
}
#endif
