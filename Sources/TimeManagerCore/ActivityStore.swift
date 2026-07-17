import Foundation

private final class FlushWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var isCancelled = false
    private var isCompleted = false

    func register(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled, !isCompleted else { return false }
        self.continuation = continuation
        return true
    }

    func cancel() -> CheckedContinuation<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        guard !isCompleted else { return nil }
        isCancelled = true
        defer { continuation = nil }
        return continuation
    }

    func complete() -> CheckedContinuation<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        guard !isCompleted else { return nil }
        isCompleted = true
        defer { continuation = nil }
        return continuation
    }
}

public protocol ActivityStoring: Sendable {
    func insert(_ interval: ActivityInterval) async throws
    func intervals(from: Date, to: Date) async throws -> [ActivityInterval]
    func rules() async throws -> [Rule]
    func upsert(_ rule: Rule) async throws
    func deleteRule(scope: RuleScope, value: String) async throws
    func deleteAllActivity() async throws
}

public actor RetryingActivityWriter: ActivityIntervalWriting {
    public typealias Sleep = @Sendable (Duration) async -> Void

    private let store: any ActivityStoring
    private let sleep: Sleep
    private let capacity: Int
    private var queue: [ActivityInterval] = []
    private var worker: Task<Void, Never>?
    private var flushWaiters: [UUID: FlushWaiter] = [:]
    private var healthHandler: (@Sendable (ActivityWriterHealth) -> Void)?
    private var retryCount = 0

    public private(set) var droppedIntervalCount = 0

    public func setHealthHandler(_ handler: (@Sendable (ActivityWriterHealth) -> Void)?) {
        healthHandler = handler
        publishHealth()
    }

    public var health: ActivityWriterHealth {
        ActivityWriterHealth(pendingCount: queue.count, retryCount: retryCount, droppedCount: droppedIntervalCount)
    }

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
        publishHealth()

        guard worker == nil else { return }
        worker = Task { await processQueue() }
    }

    public func flush() async {
        guard worker != nil else { return }
        let id = UUID()
        let waiter = FlushWaiter()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard waiter.register(continuation) else {
                    continuation.resume()
                    return
                }
                guard worker != nil else {
                    waiter.complete()?.resume()
                    return
                }
                flushWaiters[id] = waiter
            }
        } onCancel: {
            waiter.cancel()?.resume()
            Task { await self.removeFlushWaiter(id) }
        }
    }

    private func processQueue() async {
        while !queue.isEmpty {
            let interval = queue.removeFirst()
            do {
                try await store.insert(interval)
                publishHealth()
            } catch {
                retryCount += 1
                queue.insert(interval, at: 0)
                trimQueueToCapacity()
                publishHealth()
                await sleep(.seconds(5))
            }
        }
        worker = nil
        let waiters = Array(flushWaiters.values)
        flushWaiters.removeAll()
        waiters.forEach { $0.complete()?.resume() }
    }

    private func trimQueueToCapacity() {
        if queue.count > capacity {
            queue.removeFirst(queue.count - capacity)
            droppedIntervalCount += 1
            publishHealth()
        }
    }

    private func removeFlushWaiter(_ id: UUID) {
        flushWaiters.removeValue(forKey: id)
    }

    private func publishHealth() { healthHandler?(health) }

}

public struct ActivityWriterHealth: Equatable, Sendable {
    public let pendingCount: Int
    public let retryCount: Int
    public let droppedCount: Int
    public init(pendingCount: Int, retryCount: Int, droppedCount: Int) {
        self.pendingCount = pendingCount; self.retryCount = retryCount; self.droppedCount = droppedCount
    }
}
