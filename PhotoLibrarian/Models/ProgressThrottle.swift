import Foundation

/// Hands progress on at most ten times a second, and always the latest of it.
///
/// A copy reports every 8 MB and every file, and a compare every folder: from a fast disk
/// that's hundreds of reports a second, and each one redraws whatever shows it — the bar,
/// the sidebar, the menu. What `isUrgent` picks out goes at once: a new stage, the end.
/// One that's held back goes once its tenth of a second is up, so the last report before a
/// pause still shows.
@MainActor
final class ProgressThrottle<Value> {
    private let interval: Duration
    private let isUrgent: (_ new: Value, _ last: Value?) -> Bool
    private let deliver: (Value) -> Void
    private var last: Value?
    private var lastSent: ContinuousClock.Instant?
    private var waiting: Value?
    private var flush: Task<Void, Never>?

    init(
        every interval: Duration = .milliseconds(100),
        urgent isUrgent: @escaping (_ new: Value, _ last: Value?) -> Bool = { _, _ in false },
        deliver: @escaping (Value) -> Void
    ) {
        self.interval = interval
        self.isUrgent = isUrgent
        self.deliver = deliver
    }

    func send(_ value: Value) {
        let now = ContinuousClock.now
        guard let lastSent, now - lastSent < interval, !isUrgent(value, last) else {
            hand(value, at: now)
            return
        }
        waiting = value
        guard flush == nil else { return }
        let due = lastSent + interval
        flush = Task { [weak self] in
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.flush = nil
            if let waiting = self.waiting { self.hand(waiting, at: .now) }
        }
    }

    private func hand(_ value: Value, at time: ContinuousClock.Instant) {
        flush?.cancel()
        flush = nil
        waiting = nil
        last = value
        lastSent = time
        deliver(value)
    }
}
