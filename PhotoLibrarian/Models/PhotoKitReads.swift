import Foundation

/// Where PhotoKit's reads run: on threads of their own, a few at a time.
///
/// Fetching assets and listing their resources block until the system's Photos service
/// answers, and if it restarts mid-call they can wait for good. Run on Swift's shared
/// threads, a handful of those once took every one of them: the grid's tiles were all
/// waiting on Photos, and nothing else in the app could run — not photolib, not the
/// mirrors. Here a stuck Photos service holds at most `width` threads of its own, and only
/// what's waiting for Photos waits.
enum PhotoKitReads {
    /// How many reads run at once.
    static let width = 4

    private static let queue = DispatchQueue(
        label: "com.ardennl.PhotoLibrarian.photokit", qos: .userInitiated, attributes: .concurrent
    )
    private static let slots = Slots(width)

    /// Runs `read` once a slot is free, and returns what it read.
    static func run<Value: Sendable>(_ read: @escaping @Sendable () -> Value) async -> Value {
        await slots.acquire()
        let value = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: read()) }
        }
        await slots.release()
        return value
    }

    /// The same, but nothing is read for a task cancelled while it waited its turn: a tile
    /// scrolled past.
    static func runUnlessCancelled<Value: Sendable>(_ read: @escaping @Sendable () -> Value) async -> Value? {
        await slots.acquire()
        guard !Task.isCancelled else {
            await slots.release()
            return nil
        }
        let value = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: read()) }
        }
        await slots.release()
        return value
    }

    /// A counting semaphore for tasks: waiting suspends the task, and holds no thread.
    private actor Slots {
        private var free: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(_ count: Int) {
            free = count
        }

        func acquire() async {
            if free > 0 {
                free -= 1
                return
            }
            await withCheckedContinuation { waiting.append($0) }
        }

        func release() {
            if waiting.isEmpty {
                free += 1
            } else {
                waiting.removeFirst().resume()
            }
        }
    }
}
