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
        // As high as possible but BELOW the drag image layer (500). At `.maximumWindow`
        // macOS never delivers Finder drags to this panel, which broke the file shelf.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)) - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false
        isMovable = false
    }

    var allowKeyInput = false
    override var canBecomeKey: Bool { allowKeyInput }
    override var canBecomeMain: Bool { false }
}

/// Panel content view that receives files dragged from Finder.
///
/// Why not do this in the hosting view: NSHostingView manages its own registered
/// drag types from the SwiftUI tree. With no `.onDrop` in SwiftUI it clears them,
/// which silently removed our `.fileURL` registration. A plain NSView parent keeps it.
final class DropContainerView: NSView {
    var onDragTargeted: ((Bool) -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    init(content: NSView) {
        super.init(frame: content.frame)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let urls = Self.extractFileURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        onDragTargeted?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let urls = Self.extractFileURLs(from: sender)
        return urls.isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onDragTargeted?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onDragTargeted?(false)
        let urls = Self.extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    private static func extractFileURLs(from sender: any NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}

/// Lets the first click hit SwiftUI buttons even though the panel never becomes active.
/// Also turns a two-finger horizontal trackpad swipe into one page change.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    /// +1 = next page (fingers move left), -1 = previous page (fingers move right).
    var onSwipe: ((Int) -> Void)?

    private var swipeDistance: CGFloat = 0
    private var didSwipeThisGesture = false
    private let swipeThreshold: CGFloat = 40

    /// File drags must reach DropContainerView (our superview), so this view
    /// never registers as a drag destination itself.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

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
        hosting.unregisterDraggedTypes()

        let container = DropContainerView(content: hosting)
        container.onDragTargeted = { [weak model] targeted in
            MainActor.assumeIsolated { model?.setDragTargeted(targeted) }
        }
        container.onFilesDropped = { [weak model] urls in
            MainActor.assumeIsolated { model?.dropFiles(urls) }
        }
        panel.contentView = container
        model.onKeyInputChanged = { [weak panel] enabled in
            panel?.allowKeyInput = enabled
            if enabled {
                panel?.makeKey()
            }
        }
        panel.orderFrontRegardless()
        self.panel = panel

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { [weak panel] _ in
            MainActor.assumeIsolated { panel?.orderFrontRegardless() }
        }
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
