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
        let executor = BlockingPermissionExecutor()
        let requester = AppleEventBrowserAccessRequester(executor: executor)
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

        await executor.releaseNext(status: .allowed)
        await executor.waitForCallCount(2)
        let finishedAfterSecondStart = await completion.value()
        XCTAssertFalse(finishedAfterSecondStart)

        await executor.releaseNext(status: .allowed)
        try await request.value
        let finished = await completion.value()
        let callCount = await executor.count()
        let bundleIdentifiers = await executor.recordedBundleIdentifiers()
        XCTAssertTrue(finished)
        XCTAssertEqual(callCount, 2)
        XCTAssertEqual(bundleIdentifiers, ["com.apple.Safari", "com.google.Chrome"])
    }

    func testPermissionExecutorMapsAllowedDeniedAndUnavailableStatuses() async {
        let checker = SequencePermissionChecker(statuses: [
            noErr,
            OSStatus(errAEEventNotPermitted),
            OSStatus(procNotFound)
        ])
        let executor = SerialAutomationPermissionExecutor(checker: checker)

        let allowed = await executor.determinePermission(for: "com.apple.Safari")
        let denied = await executor.determinePermission(for: "com.apple.Safari")
        let unavailable = await executor.determinePermission(for: "com.apple.Safari")

        XCTAssertEqual(allowed, .allowed)
        XCTAssertEqual(denied, .denied)
        XCTAssertEqual(unavailable, .targetUnavailable)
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

private actor BlockingPermissionExecutor: AutomationPermissionExecuting {
    private var continuations: [CheckedContinuation<AutomationPermissionStatus, Never>] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var callCount = 0
    private var bundleIdentifiers: [String] = []

    func determinePermission(for bundleIdentifier: String) async -> AutomationPermissionStatus {
        callCount += 1
        bundleIdentifiers.append(bundleIdentifier)
        resumeSatisfiedWaiters()
        return await withCheckedContinuation { continuations.append($0) }
    }

    func waitForCallCount(_ expected: Int) async {
        if callCount >= expected { return }
        await withCheckedContinuation { waiters.append((expected, $0)) }
    }

    func releaseNext(status: AutomationPermissionStatus) {
        continuations.removeFirst().resume(returning: status)
    }

    func count() -> Int { callCount }
    func recordedBundleIdentifiers() -> [String] { bundleIdentifiers }

    private func resumeSatisfiedWaiters() {
        let satisfied = waiters.filter { callCount >= $0.0 }
        waiters.removeAll { callCount >= $0.0 }
        for waiter in satisfied { waiter.1.resume() }
    }
}

private final class SequencePermissionChecker: AutomationPermissionChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [OSStatus]

    init(statuses: [OSStatus]) { self.statuses = statuses }

    func determinePermission(bundleIdentifier: String) -> OSStatus {
        lock.withLock { statuses.removeFirst() }
    }
}

private actor CompletionFlag {
    private(set) var isFinished = false
    func markFinished() { isFinished = true }
    func value() -> Bool { isFinished }
}
