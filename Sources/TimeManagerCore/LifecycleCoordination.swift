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

public final class AppLifecycleCoordinator<State: Sendable>: @unchecked Sendable {
    public typealias StateHandler = @Sendable (State) async -> Void

    private let stateRelay: OrderedStateRelay<State>
    private let refresh = SerializedRefreshCoordinator()
    private let midnight = ReplacingTaskCoordinator()

    public init(stateHandler: @escaping StateHandler) {
        stateRelay = OrderedStateRelay(handler: stateHandler)
    }

    public func sendState(_ state: State) {
        stateRelay.send(state)
    }

    public func requestRefresh(_ operation: @escaping SerializedRefreshCoordinator.Operation) {
        refresh.request(operation)
    }

    public func waitForRefreshes() async {
        await refresh.waitUntilIdle()
    }

    public func replaceMidnightTask(
        _ operation: @escaping @Sendable () async -> Void
    ) async {
        await midnight.replace(with: operation)
    }

    public func shutdown() async {
        await midnight.cancelAndWait()
        await refresh.cancelAndWait()
        await stateRelay.cancelAndWait()
    }
}

private final class OrderedStateRelay<State: Sendable>: @unchecked Sendable {
    typealias Handler = @Sendable (State) async -> Void

    private let lock = NSLock()
    private let handler: Handler
    private var queue: [State] = []
    private var worker: Task<Void, Never>?
    private var stopped = false

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func send(_ state: State) {
        lock.withLock {
            guard !stopped else { return }
            queue.append(state)
            guard worker == nil else { return }
            worker = Task { [weak self] in await self?.drain() }
        }
    }

    func cancelAndWait() async {
        let task = lock.withLock { () -> Task<Void, Never>? in
            stopped = true
            queue.removeAll()
            worker?.cancel()
            return worker
        }
        await task?.value
    }

    private func drain() async {
        while !Task.isCancelled, let state = nextState() {
            await handler(state)
        }
        if Task.isCancelled {
            lock.withLock {
                queue.removeAll()
                worker = nil
            }
        }
    }

    private func nextState() -> State? {
        lock.withLock {
            guard !stopped, !queue.isEmpty else {
                worker = nil
                return nil
            }
            return queue.removeFirst()
        }
    }
}

private final class ReplacingTaskCoordinator: @unchecked Sendable {
    typealias Operation = @Sendable () async -> Void

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var current: Task<Void, Never>?
    private var stopped = false

    func replace(with operation: @escaping Operation) async {
        let request = lock.withLock { () -> (UInt64, Task<Void, Never>?)? in
            guard !stopped else { return nil }
            generation &+= 1
            current?.cancel()
            return (generation, current)
        }
        guard let (requestedGeneration, previous) = request else { return }
        await previous?.value
        guard !Task.isCancelled else { return }

        lock.withLock {
            guard !stopped, generation == requestedGeneration else { return }
            current = Task(operation: operation)
        }
    }

    func cancelAndWait() async {
        let task = lock.withLock { () -> Task<Void, Never>? in
            stopped = true
            generation &+= 1
            current?.cancel()
            return current
        }
        await task?.value
        lock.withLock { current = nil }
    }
}
