import AppKit
import EventKit
import Foundation

/// Reads the next upcoming calendar event with EventKit (read-only).
@MainActor
final class CalendarManager: ObservableObject {
    struct UpcomingEvent {
        let title: String
        let start: Date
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

        nextEvent = next.map { UpcomingEvent(title: $0.title ?? "Untitled", start: $0.startDate) }
    }
}
