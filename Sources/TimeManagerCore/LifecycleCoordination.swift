import Foundation

public final class SerializedRefreshCoordinator: @unchecked Sendable {
    public typealias Operation = @Sendable () async -> Void

    private let lock = NSLock()
    private var pending: Operation?
    private var worker: Task<Void, Never>?
    private var stopped = false

    public init() {}

    public func request(_ operation: @escaping Operation) {
        lock.withLock {
            guard !stopped else { return }
            pending = operation
            guard worker == nil else { return }
            worker = Task { [weak self] in await self?.drain() }
        }
    }

    public func waitUntilIdle() async {
        while let task = lock.withLock({ worker }) {
            await task.value
        }
    }

    public func cancelAndWait() async {
        let task = lock.withLock { () -> Task<Void, Never>? in
            stopped = true
            pending = nil
            worker?.cancel()
            return worker
        }
        await task?.value
    }

    private func drain() async {
        while !Task.isCancelled, let operation = nextOperation() {
            await operation()
        }
        if Task.isCancelled {
            lock.withLock {
                pending = nil
                worker = nil
            }
        }
    }

    private func nextOperation() -> Operation? {
        lock.withLock {
            guard !stopped else { return nil }
            let operation = pending
            pending = nil
            if operation == nil { worker = nil }
            return operation
        }
    }
}

public struct GenerationToken: Equatable, Sendable {
    fileprivate let value: UInt64
}

public final class GenerationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    public init() {}

    public func begin() -> GenerationToken {
        lock.withLock {
            generation &+= 1
            return GenerationToken(value: generation)
        }
    }

    public func isCurrent(_ token: GenerationToken) -> Bool {
        lock.withLock { token.value == generation }
    }

    public func invalidate() {
        lock.withLock { generation &+= 1 }
    }
}
