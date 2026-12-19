import AppKit
import Foundation

/// Simple countdown timer kept in memory.
@MainActor
final class TimerManager: ObservableObject {
    @Published private(set) var remaining: TimeInterval = 0
    @Published private(set) var isRunning = false
    /// Increments each time a timer ends, so the view can react.
    @Published private(set) var finishCount = 0

    private var endDate: Date?
    private var ticker: Timer?

    func start(minutes: Int) {
        endDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
        isRunning = true
        tick()
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func cancel() {
        stop()
        remaining = 0
    }

    private func tick() {
        guard let endDate else { return }
        remaining = max(0, endDate.timeIntervalSinceNow)
        if remaining == 0 {
            stop()
            finishCount += 1
            NSSound(named: "Glass")?.play()
        }
    }

    private func stop() {
        ticker?.invalidate()
        ticker = nil
        endDate = nil
        isRunning = false
    }

    /// "4:59" style text.
    var remainingText: String {
        let total = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
