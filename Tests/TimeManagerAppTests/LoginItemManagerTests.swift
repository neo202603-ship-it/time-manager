import Foundation
import ServiceManagement
import XCTest
@testable import TimeManagerApp

@MainActor
final class LoginItemManagerTests: XCTestCase {
    func testMapsServiceStatusAndSkipsRegistrationWhenAlreadyEnabled() throws {
        let service = FakeMainAppService(status: .enabled)
        let manager = LoginItemManager(service: service)

        XCTAssertEqual(manager.status, .enabled)
        service.status = .requiresApproval
        XCTAssertEqual(manager.status, .requiresApproval)
        service.status = .notFound
        XCTAssertEqual(manager.status, .notFound)
        service.status = .notRegistered
        XCTAssertEqual(manager.status, .notRegistered)
        service.status = .enabled
        try manager.setEnabled(true)
        XCTAssertEqual(service.registerCount, 0)
    }

    func testSkipsUnregistrationWhenAlreadyDisabled() throws {
        let service = FakeMainAppService(status: .notRegistered)
        let manager = LoginItemManager(service: service)

        try manager.setEnabled(false)
        XCTAssertEqual(service.unregisterCount, 0)
    }

    func testUserDefaultsPreferenceSurvivesStoreRecreation() {
        let suite = "LoginItemManagerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        UserDefaultsLoginItemPreferenceStore(defaults: defaults).recordedChoice = false

        XCTAssertEqual(UserDefaultsLoginItemPreferenceStore(defaults: defaults).recordedChoice, false)
    }

    func testBrowserRequestDoesNotBlockMainActorAndAwaitsBothExecutions() async throws {
        let executor = BlockingAppleScriptExecutor()
        let requester = AppleScriptBrowserAccessRequester(executor: executor)
        let completion = CompletionFlag()

        let request = Task {
            try await requester.requestAccess()
            await completion.markFinished()
        }
        await executor.waitForCallCount(1)

        var mainActorRemainedResponsive = false
        await MainActor.run { mainActorRemainedResponsive = true }
        XCTAssertTrue(mainActorRemainedResponsive)
        let finishedAfterFirstStart = await completion.value()
        XCTAssertFalse(finishedAfterFirstStart)

        await executor.releaseNext(result: true)
        await executor.waitForCallCount(2)
        let finishedAfterSecondStart = await completion.value()
        XCTAssertFalse(finishedAfterSecondStart)

        await executor.releaseNext(result: true)
        try await request.value
        let finished = await completion.value()
        let callCount = await executor.count()
        let sources = await executor.recordedSources()
        XCTAssertTrue(finished)
        XCTAssertEqual(callCount, 2)
        XCTAssertTrue(sources[0].contains("com.apple.Safari"))
        XCTAssertTrue(sources[1].contains("com.google.Chrome"))
    }
}

@MainActor
private final class FakeMainAppService: MainAppServiceProviding {
    var status: SMAppService.Status
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0

    init(status: SMAppService.Status) { self.status = status }
    func register() throws { registerCount += 1 }
    func unregister() throws { unregisterCount += 1 }
}

private actor BlockingAppleScriptExecutor: AppleScriptExecuting {
    private var continuations: [CheckedContinuation<Bool, Never>] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var callCount = 0
    private var sources: [String] = []

    func executeAndDiscard(_ source: String) async -> Bool {
        callCount += 1
        sources.append(source)
        resumeSatisfiedWaiters()
        return await withCheckedContinuation { continuations.append($0) }
    }

    func waitForCallCount(_ expected: Int) async {
        if callCount >= expected { return }
        await withCheckedContinuation { waiters.append((expected, $0)) }
    }

    func releaseNext(result: Bool) {
        continuations.removeFirst().resume(returning: result)
    }

    func count() -> Int { callCount }
    func recordedSources() -> [String] { sources }

    private func resumeSatisfiedWaiters() {
        let satisfied = waiters.filter { callCount >= $0.0 }
        waiters.removeAll { callCount >= $0.0 }
        for waiter in satisfied { waiter.1.resume() }
    }
}

private actor CompletionFlag {
    private(set) var isFinished = false
    func markFinished() { isFinished = true }
    func value() -> Bool { isFinished }
}
