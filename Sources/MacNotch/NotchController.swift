import AppKit
import SwiftUI

/// Borderless panel that floats above the menu bar, over the notch.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click hit SwiftUI buttons even though the panel never becomes active.
/// Also turns a two-finger horizontal trackpad swipe into one page change.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    /// +1 = next page (fingers move left), -1 = previous page (fingers move right).
    var onSwipe: ((Int) -> Void)?

    private var swipeDistance: CGFloat = 0
    private var didSwipeThisGesture = false
    private let swipeThreshold: CGFloat = 40

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
        // Only trackpad gestures have phases; a normal mouse wheel is ignored.
        guard event.hasPreciseScrollingDeltas else { return super.scrollWheel(with: event) }

        if event.phase == .began {
            swipeDistance = 0
            didSwipeThisGesture = false
        }
        // Ignore mostly vertical scrolls and the momentum after lifting fingers.
        if event.momentumPhase == [], abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            // Natural scrolling flips the sign; convert to real finger direction.
            let fingerDX = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
            swipeDistance += fingerDX
            if !didSwipeThisGesture, abs(swipeDistance) > swipeThreshold {
                didSwipeThisGesture = true // one page per swipe
                onSwipe?(swipeDistance < 0 ? 1 : -1)
            }
        }
        super.scrollWheel(with: event)
    }
}

/// Notch geometry for a screen. Falls back to a fake notch on screens without one.
struct NotchGeometry {
    let notchSize: CGSize

    init(screen: NSScreen) {
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            notchSize = CGSize(width: width, height: screen.safeAreaInsets.top)
        } else {
            let menuBarHeight = screen.frame.maxY - screen.visibleFrame.maxY
            notchSize = CGSize(width: 200, height: max(menuBarHeight, 24))
        }
    }
}

@MainActor
final class NotchController {
    /// The panel is sized for the expanded state; SwiftUI draws the smaller shape inside it.
    static let expandedSize = CGSize(width: 420, height: 300)

    private var panel: NotchPanel?
    let model = NotchModel()

    func show() {
        guard let screen = targetScreen() else { return }
        model.notchSize = NotchGeometry(screen: screen).notchSize

        let panel = NotchPanel(contentRect: frame(for: screen))
        let hosting = ClickThroughHostingView(rootView: NotchView(model: model))
        hosting.onSwipe = { [weak model] direction in
            MainActor.assumeIsolated { model?.swipe(direction) }
        }
        hosting.frame = NSRect(origin: .zero, size: Self.expandedSize)
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func reposition() {
        guard let screen = targetScreen(), let panel else { return }
        model.notchSize = NotchGeometry(screen: screen).notchSize
        panel.setFrame(frame(for: screen), display: true)
    }

    /// Prefer the built-in screen (the one with a notch).
    private func targetScreen() -> NSScreen? {
        NSScreen.screens.first { $0.auxiliaryTopLeftArea != nil } ?? NSScreen.main
    }

    private func frame(for screen: NSScreen) -> NSRect {
        let size = Self.expandedSize
        return NSRect(x: screen.frame.midX - size.width / 2,
                      y: screen.frame.maxY - size.height,
                      width: size.width, height: size.height)
    }
}
