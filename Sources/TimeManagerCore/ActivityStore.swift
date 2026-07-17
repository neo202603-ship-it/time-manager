import Foundation

public protocol ActivityStoring: Sendable {
    func insert(_ interval: ActivityInterval) async throws
    func intervals(from: Date, to: Date) async throws -> [ActivityInterval]
    func rules() async throws -> [Rule]
    func upsert(_ rule: Rule) async throws
    func deleteAllActivity() async throws
}

public actor RetryingActivityWriter: ActivityIntervalWriting {
    public typealias Sleep = @Sendable (Duration) async -> Void

    private let store: any ActivityStoring
    private let sleep: Sleep
    private let capacity: Int
    private var queue: [ActivityInterval] = []
    private var worker: Task<Void, Never>?
    private var flushWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var cancelledFlushes: Set<UUID> = []

    public private(set) var droppedIntervalCount = 0

    public init(
        store: any ActivityStoring,
        capacity: Int = 100,
        sleep: @escaping Sleep = { duration in
            try? await Task<Never, Never>.sleep(for: duration)
        }
    ) {
        self.store = store
        self.capacity = max(1, capacity)
        self.sleep = sleep
    }

    public func enqueue(_ interval: ActivityInterval) {
        queue.append(interval)
        trimQueueToCapacity()

        guard worker == nil else { return }
        worker = Task { await processQueue() }
    }

    public func flush() async {
        guard worker != nil else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if worker == nil || cancelledFlushes.remove(id) != nil {
                    continuation.resume()
                } else {
                    flushWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelFlush(id) }
        }
    }

    private func processQueue() async {
        while !queue.isEmpty {
            let interval = queue.removeFirst()
            do {
                try await store.insert(interval)
            } catch {
                queue.insert(interval, at: 0)
                trimQueueToCapacity()
                await sleep(.seconds(5))
            }
        }
        worker = nil
        let waiters = Array(flushWaiters.values)
        flushWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func trimQueueToCapacity() {
        if queue.count > capacity {
            queue.removeFirst(queue.count - capacity)
            droppedIntervalCount += 1
        }
    }

    private func cancelFlush(_ id: UUID) {
        if let continuation = flushWaiters.removeValue(forKey: id) {
            continuation.resume()
        } else {
            cancelledFlushes.insert(id)
        }
    }

}
