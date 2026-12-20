#if !APP_STORE
import AppKit
import ApplicationServices
import Foundation

/// Watches macOS NotificationCenter banners via Accessibility (AXObserver),
/// surfaces the notifying app's icon for 5s in the collapsed notch, and keeps
/// recent notifications in Page 0 with View, Clear, and Direct Reply actions.
@MainActor
final class NotificationMonitor: ObservableObject {
    static let shared = NotificationMonitor()

    struct NotificationItem: Identifiable {
        let id = UUID()
        let appName: String
        let bundleID: String?
        let appIcon: NSImage
        let title: String
        let body: String
        let date: Date
        let isMessaging: Bool
        var bannerElement: AXUIElement?
    }

    @Published private(set) var activeIcon: NSImage?
    @Published private(set) var activeAppName: String?
    @Published private(set) var items: [NotificationItem] = []

    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private var retryTimer: Timer?
    private var clearIconTask: Task<Void, Never>?
    private var lastTriggerAt = Date.distantPast

    private static let messagingKeywords = [
        "messages", "whatsapp", "slack", "discord", "telegram",
        "teams", "signal", "messenger", "mail", "imessage"
    ]

    private init() {}

    func start() {
        attachOrWait()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.apple.notificationcenterui" else { return }
            MainActor.assumeIsolated { self?.attach() }
        }
    }

    func clear(_ item: NotificationItem) {
        if let banner = item.bannerElement {
            Self.dismissBanner(banner)
        }
        items.removeAll { $0.id == item.id }
    }

    func clearAll() {
        for item in items {
            if let banner = item.bannerElement {
                Self.dismissBanner(banner)
            }
        }
        items.removeAll()
        activeIcon = nil
        activeAppName = nil
    }

    func open(_ item: NotificationItem) {
        if let banner = item.bannerElement, Self.pressBanner(banner) {
            items.removeAll { $0.id == item.id }
            return
        }
        if let bundleID = item.bundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } else if let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.localizedName?.lowercased() == item.appName.lowercased()
        }) {
            app.activate()
        }
        items.removeAll { $0.id == item.id }
    }

    /// Attempts inline AX reply on the live banner; falls back to opening the app
    /// (with the reply text copied to the clipboard) if the banner already dismissed.
    func reply(to item: NotificationItem, text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if let banner = item.bannerElement, Self.sendInlineReply(on: banner, text: trimmed) {
            items.removeAll { $0.id == item.id }
            return true
        }

        // Banner already dismissed: copy reply to clipboard and open the app so user can paste & send.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trimmed, forType: .string)
        open(item)
        return false
    }

    // MARK: AXObserver

    private func attachOrWait() {
        if AXIsProcessTrusted() {
            attach()
        } else {
            retryTimer?.invalidate()
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard AXIsProcessTrusted() else { return }
                    timer.invalidate()
                    self?.attach()
                }
            }
        }
    }

    private func attach() {
        guard AXIsProcessTrusted() else { return }
        guard let ncApp = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
        else { return }

        let pid = ncApp.processIdentifier
        if pid == observedPID, observer != nil { return }

        if let old = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .commonModes)
            observer = nil
        }

        var obs: AXObserver?
        let callback: AXObserverCallback = { _, element, _, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<NotificationMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.handleAXEvent(element: element) }
        }

        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let axApp = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        AXObserverAddNotification(obs, axApp, kAXWindowCreatedNotification as CFString, refcon)
        AXObserverAddNotification(obs, axApp, kAXCreatedNotification as CFString, refcon)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)

        observer = obs
        observedPID = pid
    }

    private func handleAXEvent(element: AXUIElement) {
        let now = Date()
        guard now.timeIntervalSince(lastTriggerAt) > 0.35 else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            guard let item = Self.parseNotification(from: element) else { return }
            self.lastTriggerAt = Date()

            // Keep most recent 5 notifications.
            self.items.insert(item, at: 0)
            if self.items.count > 5 {
                self.items = Array(self.items.prefix(5))
            }

            if UserDefaults.standard.bool(forKey: SettingsKey.notificationIcon) {
                self.showCollapsedIcon(item.appIcon, appName: item.appName)
            }
        }
    }

    private func showCollapsedIcon(_ icon: NSImage, appName: String) {
        clearIconTask?.cancel()
        activeIcon = icon
        activeAppName = appName

        clearIconTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            activeIcon = nil
            activeAppName = nil
        }
    }

    // MARK: AX Parsing & Actions

    private static func parseNotification(from root: AXUIElement) -> NotificationItem? {
        var strings: [String] = []
        var isBanner = false
        var hasReplyAction = false
        collectInfo(from: root, depth: 0, maxDepth: 6, strings: &strings, isBanner: &isBanner, hasReply: &hasReplyAction)

        if !isBanner && strings.isEmpty { return nil }

        // Deduplicate preserving order.
        var uniqueStrings: [String] = []
        for s in strings where !uniqueStrings.contains(s) {
            uniqueStrings.append(s)
        }

        var matchedName: String?
        var matchedBundleID: String?
        var matchedIcon: NSImage?

        let running = NSWorkspace.shared.runningApplications
        for candidate in uniqueStrings {
            if let app = matchRunningApp(candidate, in: running), let icon = app.icon {
                matchedName = app.localizedName
                matchedBundleID = app.bundleIdentifier
                matchedIcon = icon
                break
            }
        }

        if matchedIcon == nil {
            for candidate in uniqueStrings {
                for part in splitParts(candidate) {
                    if let appURL = Self.findAppURL(named: part) {
                        matchedName = part
                        matchedIcon = NSWorkspace.shared.icon(forFile: appURL.path)
                        break
                    }
                }
                if matchedIcon != nil { break }
            }
        }

        let appName = matchedName ?? "Notification"
        let icon = matchedIcon ?? NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "Notification") ?? NSImage()

        // Filter out strings that are just the app name or generic button labels.
        let ignored = Set(["close", "clear", "reply", "options", "actions", appName.lowercased()])
        let contentStrings = uniqueStrings.filter { !ignored.contains($0.lowercased()) }

        let title = contentStrings.first ?? appName
        let body = contentStrings.dropFirst().first ?? ""
        let lowerApp = appName.lowercased()
        let isMessaging = hasReplyAction || messagingKeywords.contains { lowerApp.contains($0) }

        return NotificationItem(
            appName: appName,
            bundleID: matchedBundleID,
            appIcon: icon,
            title: title,
            body: body,
            date: Date(),
            isMessaging: isMessaging,
            bannerElement: root
        )
    }

    private static func findAppURL(named name: String) -> URL? {
        let dirs = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
        ]
        for dir in dirs {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent("\(name).app")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func collectInfo(
        from element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        strings: inout [String],
        isBanner: inout Bool,
        hasReply: inout Bool
    ) {
        guard depth <= maxDepth else { return }

        if let subrole = stringAttr(element, kAXSubroleAttribute),
           subrole.localizedCaseInsensitiveContains("NotificationCenterBanner") ||
           subrole.localizedCaseInsensitiveContains("Banner") {
            isBanner = true
        }
        if let identifier = stringAttr(element, kAXIdentifierAttribute),
           identifier.localizedCaseInsensitiveContains("banner") ||
           identifier.localizedCaseInsensitiveContains("notification") {
            isBanner = true
        }
        if let role = stringAttr(element, kAXRoleAttribute),
           role == kAXTextFieldRole as String || role == kAXTextAreaRole as String {
            hasReply = true
        }

        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute] {
            if let text = stringAttr(element, attr), !text.isEmpty {
                if text.lowercased() == "reply" { hasReply = true }
                strings.append(text)
            }
        }

        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children.prefix(24) {
                collectInfo(from: child, depth: depth + 1, maxDepth: maxDepth, strings: &strings, isBanner: &isBanner, hasReply: &hasReply)
            }
        }
    }

    private static func dismissBanner(_ banner: AXUIElement) {
        if let closeBtn = findElement(in: banner, role: kAXButtonRole as String, titleContains: "close") ??
            findElement(in: banner, role: kAXButtonRole as String, titleContains: "clear") {
            AXUIElementPerformAction(closeBtn, kAXPressAction as CFString)
        }
    }

    private static func pressBanner(_ banner: AXUIElement) -> Bool {
        AXUIElementPerformAction(banner, kAXPressAction as CFString) == .success
    }

    private static func sendInlineReply(on banner: AXUIElement, text: String) -> Bool {
        // 1. If a Reply button exists, press it to reveal the text field.
        if let replyBtn = findElement(in: banner, role: kAXButtonRole as String, titleContains: "reply") {
            _ = AXUIElementPerformAction(replyBtn, kAXPressAction as CFString)
        }
        // 2. Find the text field and set its value.
        guard let field = findElement(in: banner, role: kAXTextFieldRole as String, titleContains: nil) ??
                findElement(in: banner, role: kAXTextAreaRole as String, titleContains: nil)
        else { return false }

        guard AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, text as CFTypeRef) == .success else {
            return false
        }
        // 3. Confirm/send via Send button or AXConfirm action on the text field.
        if let sendBtn = findElement(in: banner, role: kAXButtonRole as String, titleContains: "send") {
            return AXUIElementPerformAction(sendBtn, kAXPressAction as CFString) == .success
        }
        return AXUIElementPerformAction(field, kAXConfirmAction as CFString) == .success
    }

    private static func findElement(in root: AXUIElement, role: String, titleContains: String?, depth: Int = 0) -> AXUIElement? {
        guard depth <= 6 else { return nil }
        let currentRole = stringAttr(root, kAXRoleAttribute)
        if currentRole == role {
            if let needle = titleContains {
                let title = (stringAttr(root, kAXTitleAttribute) ?? "").lowercased()
                let desc = (stringAttr(root, kAXDescriptionAttribute) ?? "").lowercased()
                if title.contains(needle) || desc.contains(needle) {
                    return root
                }
            } else {
                return root
            }
        }
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children.prefix(24) {
                if let match = findElement(in: child, role: role, titleContains: titleContains, depth: depth + 1) {
                    return match
                }
            }
        }
        return nil
    }

    private static func stringAttr(_ element: AXUIElement, _ attr: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func matchRunningApp(_ text: String, in apps: [NSRunningApplication]) -> NSRunningApplication? {
        let parts = splitParts(text)
        for part in parts {
            let lower = part.lowercased()
            if let exact = apps.first(where: { $0.localizedName?.lowercased() == lower }) {
                return exact
            }
            if let bundleMatch = apps.first(where: { $0.bundleIdentifier?.lowercased() == lower }) {
                return bundleMatch
            }
        }
        return nil
    }

    private static func splitParts(_ text: String) -> [String] {
        var result = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
        for sep in [",", ":", "\n", " - "] {
            let pieces = text.components(separatedBy: sep)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 2 && $0.count <= 40 }
            result.append(contentsOf: pieces)
        }
        return result
    }
}
#endif
