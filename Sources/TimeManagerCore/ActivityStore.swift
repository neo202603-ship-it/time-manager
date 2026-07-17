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
        while let worker {
            await worker.value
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
    }

    private func trimQueueToCapacity() {
        if queue.count > capacity {
            queue.removeFirst(queue.count - capacity)
            droppedIntervalCount += 1
        }
    }
}
