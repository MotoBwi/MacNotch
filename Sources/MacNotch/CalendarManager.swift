import AppKit
import EventKit
import Foundation

/// Reads the next upcoming calendar event with EventKit (read-only).
@MainActor
final class CalendarManager: ObservableObject {
    struct UpcomingEvent {
        let title: String
        let start: Date
        let end: Date
        let meetingURL: URL?

        var isStartingSoon: Bool {
            let now = Date()
            return start.timeIntervalSince(now) <= 5 * 60 && end > now
        }
    }

    @Published private(set) var nextEvent: UpcomingEvent?
    @Published private(set) var hasAccess = false

    private let store = EKEventStore()
    private var timer: Timer?

    init() {
        Task { await requestAccess() }

        // Calendar data changed (new event, iCloud sync, etc.).
        NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // Re-check permission and refresh when returning from System Settings.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hasAccess = EKEventStore.authorizationStatus(for: .event) == .fullAccess
                self?.refresh()
            }
        }
        // Refresh every minute so a finished event drops off.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func requestAccess() async {
        do {
            hasAccess = try await store.requestFullAccessToEvents()
        } catch {
            hasAccess = false
        }
        refresh()
    }

    func refresh() {
        guard hasAccess else { nextEvent = nil; return }
        let now = Date()
        guard let end = Calendar.current.date(byAdding: .day, value: 2, to: now) else { return }

        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        let next = store.events(matching: predicate)
            .filter { $0.endDate > now && !$0.isAllDay } // timed events fit the notch best
            .min { $0.startDate < $1.startDate }

        nextEvent = next.map {
            UpcomingEvent(
                title: $0.title ?? "Untitled",
                start: $0.startDate,
                end: $0.endDate,
                meetingURL: Self.extractMeetingURL(from: $0)
            )
        }
    }

    /// Finds a video-call link in the event's URL, location, or notes.
    private static func extractMeetingURL(from event: EKEvent) -> URL? {
        if let url = event.url, isMeetingHost(url) { return url }
        let candidates = [event.location, event.notes].compactMap { $0 }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return event.url
        }
        for text in candidates {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in detector.matches(in: text, options: [], range: range) {
                if let url = match.url, isMeetingHost(url) {
                    return url
                }
            }
        }
        return event.url
    }

    private static func isMeetingHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        let hosts = ["meet.google.com", "zoom.us", "teams.microsoft.com", "webex.com", "whereby.com", "around.co"]
        return hosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }
}
