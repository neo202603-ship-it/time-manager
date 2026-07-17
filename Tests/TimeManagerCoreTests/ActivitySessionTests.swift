import XCTest
@testable import TimeManagerCore

final class ActivitySessionTests: XCTestCase {
    let codex = ActivityIdentity(
        appBundleID: "com.openai.codex",
        appName: "Codex",
        domain: nil
    )
    let youtube = ActivityIdentity(
        appBundleID: "com.apple.Safari",
        appName: "Safari",
        domain: "youtube.com"
    )

    func testIdentityChangeClosesExactlyOneInterval() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        XCTAssertTrue(
            machine.handle(
                .observed(codex, lastInputAgo: 0),
                at: 0,
                wallTime: .init(timeIntervalSince1970: 1_000)
            ).isEmpty
        )

        let closed = machine.handle(
            .observed(youtube, lastInputAgo: 0),
            at: 10,
            wallTime: .init(timeIntervalSince1970: 1_010)
        )

        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed[0].identity, codex)
        XCTAssertEqual(closed[0].start, .init(timeIntervalSince1970: 1_000))
        XCTAssertEqual(closed[0].end, .init(timeIntervalSince1970: 1_010))
    }

    func testIdleClosesAtLastInputAndResumeStartsFresh() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 0,
            wallTime: .init(timeIntervalSince1970: 2_000)
        )

        let closed = machine.handle(
            .observed(codex, lastInputAgo: 305),
            at: 305,
            wallTime: .init(timeIntervalSince1970: 2_305)
        )

        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed[0].start, .init(timeIntervalSince1970: 2_000))
        XCTAssertEqual(closed[0].end, .init(timeIntervalSince1970: 2_000))
        XCTAssertEqual(closed[0].duration, 0, accuracy: 0.001)
        XCTAssertTrue(
            machine.handle(
                .observed(codex, lastInputAgo: 0),
                at: 306,
                wallTime: .init(timeIntervalSince1970: 2_306)
            ).isEmpty
        )

        let resumed = machine.handle(
            .terminate,
            at: 307,
            wallTime: .init(timeIntervalSince1970: 2_307)
        )
        XCTAssertEqual(resumed.count, 1)
        XCTAssertEqual(resumed[0].start, .init(timeIntervalSince1970: 2_306))
    }

    func testIdleIntervalIsDiscardedAcrossForwardWallClockJump() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 100,
            wallTime: .init(timeIntervalSince1970: 2_500)
        )

        let closed = machine.handle(
            .observed(codex, lastInputAgo: 300),
            at: 500,
            wallTime: .init(timeIntervalSince1970: 20_000)
        )

        XCTAssertTrue(closed.isEmpty)
    }

    func testIdleResumeAfterBackwardWallClockDoesNotOverlapPriorInterval() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 100,
            wallTime: .init(timeIntervalSince1970: 2_700)
        )
        let idle = machine.handle(
            .observed(codex, lastInputAgo: 300),
            at: 500,
            wallTime: .init(timeIntervalSince1970: 2_000)
        )

        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 501,
            wallTime: .init(timeIntervalSince1970: 2_100)
        )
        let resumed = machine.handle(
            .terminate,
            at: 511,
            wallTime: .init(timeIntervalSince1970: 2_110)
        )

        XCTAssertTrue(idle.isEmpty)
        XCTAssertEqual(resumed.count, 1)
        XCTAssertEqual(resumed[0].start, Date(timeIntervalSince1970: 2_100))
        XCTAssertEqual(resumed[0].duration, 10, accuracy: 0.001)
    }

    func testRepeatedObservationOfSameIdentityDoesNotSplitInterval() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 0,
            wallTime: .init(timeIntervalSince1970: 3_000)
        )

        XCTAssertTrue(
            machine.handle(
                .observed(codex, lastInputAgo: 1),
                at: 10,
                wallTime: .init(timeIntervalSince1970: 3_010)
            ).isEmpty
        )

        let closed = machine.handle(
            .pause,
            at: 20,
            wallTime: .init(timeIntervalSince1970: 3_020)
        )
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed[0].start, .init(timeIntervalSince1970: 3_000))
        XCTAssertEqual(closed[0].end, .init(timeIntervalSince1970: 3_020))
    }

    func testIdentityChangeDiscardsIntervalWhenWallAndMonotonicClocksDiverge() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 50,
            wallTime: .init(timeIntervalSince1970: 3_500)
        )

        let closed = machine.handle(
            .observed(youtube, lastInputAgo: 0),
            at: 60,
            wallTime: .init(timeIntervalSince1970: 7_000)
        )

        XCTAssertTrue(closed.isEmpty)
    }

    func testBackwardWallClockIdentityChangeDoesNotOverlapSuccessor() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 100,
            wallTime: .init(timeIntervalSince1970: 3_800)
        )

        let predecessor = machine.handle(
            .observed(youtube, lastInputAgo: 0),
            at: 110,
            wallTime: .init(timeIntervalSince1970: 3_000)
        )
        let successor = machine.handle(
            .terminate,
            at: 120,
            wallTime: .init(timeIntervalSince1970: 3_010)
        )

        XCTAssertTrue(predecessor.isEmpty)
        XCTAssertEqual(successor.count, 1)
        XCTAssertEqual(successor[0].start, Date(timeIntervalSince1970: 3_000))
        XCTAssertEqual(successor[0].duration, 10, accuracy: 0.001)
    }

    func testPauseSleepAndTerminateCloseAndClearOpenInterval() {
        for event in [ActivitySessionEvent.pause, .sleep, .terminate] {
            var machine = ActivitySessionMachine(idleThreshold: 300)
            _ = machine.handle(
                .observed(codex, lastInputAgo: 0),
                at: 0,
                wallTime: .init(timeIntervalSince1970: 4_000)
            )

            let closed = machine.handle(
                event,
                at: 5,
                wallTime: .init(timeIntervalSince1970: 4_005)
            )
            XCTAssertEqual(closed.count, 1)
            XCTAssertEqual(closed[0].identity, codex)
            XCTAssertEqual(closed[0].end, .init(timeIntervalSince1970: 4_005))
            XCTAssertTrue(
                machine.handle(
                    event,
                    at: 6,
                    wallTime: .init(timeIntervalSince1970: 4_006)
                ).isEmpty
            )
        }
    }

    func testPauseResumeAfterBackwardWallClockDoesNotOverlapPriorInterval() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 100,
            wallTime: .init(timeIntervalSince1970: 4_500)
        )
        let paused = machine.handle(
            .pause,
            at: 110,
            wallTime: .init(timeIntervalSince1970: 3_500)
        )

        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 120,
            wallTime: .init(timeIntervalSince1970: 3_600)
        )
        let resumed = machine.handle(
            .terminate,
            at: 130,
            wallTime: .init(timeIntervalSince1970: 3_610)
        )

        XCTAssertTrue(paused.isEmpty)
        XCTAssertEqual(resumed.count, 1)
        XCTAssertEqual(resumed[0].start, Date(timeIntervalSince1970: 3_600))
        XCTAssertEqual(resumed[0].duration, 10, accuracy: 0.001)
    }

    func testDayBoundaryClosesAndImmediatelyReopensSameIdentityWithoutOverlap() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(
            .observed(codex, lastInputAgo: 0),
            at: 0,
            wallTime: .init(timeIntervalSince1970: 5_000)
        )

        let boundary = Date(timeIntervalSince1970: 5_100)
        let first = machine.handle(.dayBoundary, at: 25, wallTime: boundary)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].identity, codex)
        XCTAssertEqual(first[0].end, boundary)

        let successor = machine.handle(
            .terminate,
            at: 35,
            wallTime: .init(timeIntervalSince1970: 5_110)
        )
        XCTAssertEqual(successor.count, 1)
        XCTAssertEqual(successor[0].identity, codex)
        XCTAssertEqual(successor[0].start, boundary)
        XCTAssertEqual(first[0].end, successor[0].start)
    }

    func testForwardClockDriftDiscardsIntervalAndReanchorsAtCurrentWallTime() {
        var machine = ActivitySessionMachine(idleThreshold: 300, wallClockTolerance: 5)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: Date(timeIntervalSince1970: 1_000))
        let discarded = machine.handle(.observed(youtube, lastInputAgo: 0), at: 10, wallTime: Date(timeIntervalSince1970: 5_000))
        XCTAssertTrue(discarded.isEmpty)
        let successor = machine.handle(.terminate, at: 20, wallTime: Date(timeIntervalSince1970: 5_010))
        XCTAssertEqual(successor.first?.start, Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(successor.first?.end, Date(timeIntervalSince1970: 5_010))
    }

    func testBackwardClockDriftDiscardsIntervalWithoutCreatingFutureRecord() {
        var machine = ActivitySessionMachine(idleThreshold: 300, wallClockTolerance: 5)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: Date(timeIntervalSince1970: 5_000))
        let discarded = machine.handle(.observed(youtube, lastInputAgo: 0), at: 10, wallTime: Date(timeIntervalSince1970: 1_000))
        XCTAssertTrue(discarded.isEmpty)
        let successor = machine.handle(.terminate, at: 20, wallTime: Date(timeIntervalSince1970: 1_010))
        XCTAssertEqual(successor.first?.start, Date(timeIntervalSince1970: 1_000))
        XCTAssertLessThanOrEqual(successor.first!.end, Date(timeIntervalSince1970: 1_010))
    }

    func testBackwardReanchorNeverOverlapsPreviouslyEmittedInterval() {
        var machine = ActivitySessionMachine(idleThreshold: 300, wallClockTolerance: 5)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: Date(timeIntervalSince1970: 1_000))
        let persisted = machine.handle(.observed(youtube, lastInputAgo: 0), at: 10, wallTime: Date(timeIntervalSince1970: 1_010))
        XCTAssertEqual(persisted.first?.end, Date(timeIntervalSince1970: 1_010))
        XCTAssertTrue(machine.handle(.observed(codex, lastInputAgo: 0), at: 20, wallTime: Date(timeIntervalSince1970: 500)).isEmpty)
        XCTAssertTrue(machine.handle(.terminate, at: 30, wallTime: Date(timeIntervalSince1970: 510)).isEmpty)
    }

    func testOpenIntervalSnapshotAdvancesWithoutClosingOrDoubleCounting() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(machine.snapshot(at: 5, wallTime: Date(timeIntervalSince1970: 1_005))?.duration, 5)
        XCTAssertEqual(machine.snapshot(at: 10, wallTime: Date(timeIntervalSince1970: 1_010))?.duration, 10)
        XCTAssertEqual(machine.handle(.pause, at: 10, wallTime: Date(timeIntervalSince1970: 1_010)).first?.duration, 10)
    }

    func testSnapshotAndPersistedIntervalReuseStableIDForDeduplication() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: Date(timeIntervalSince1970: 1_000))
        let snapshot = machine.snapshot(at: 5, wallTime: Date(timeIntervalSince1970: 1_005))!
        let persisted = machine.handle(.pause, at: 10, wallTime: Date(timeIntervalSince1970: 1_010)).first!
        XCTAssertEqual(snapshot.id, persisted.id)
        XCTAssertEqual(ActivityInterval.deduplicatingByID([persisted, snapshot]), [persisted])
    }

    func testSameIdentityForwardClockDriftDiscardsAndReanchorsSnapshot() {
        var machine = ActivitySessionMachine(idleThreshold: 300, wallClockTolerance: 5)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: Date(timeIntervalSince1970: 1_000))
        XCTAssertTrue(machine.handle(.observed(codex, lastInputAgo: 0), at: 10, wallTime: Date(timeIntervalSince1970: 5_000)).isEmpty)
        XCTAssertEqual(machine.snapshot(at: 15, wallTime: Date(timeIntervalSince1970: 5_005))?.start, Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(machine.handle(.pause, at: 15, wallTime: Date(timeIntervalSince1970: 5_005)).first?.end, Date(timeIntervalSince1970: 5_005))
    }

    func testSameIdentityBackwardClockDriftNeverEmitsFutureInterval() {
        var machine = ActivitySessionMachine(idleThreshold: 300, wallClockTolerance: 5)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: Date(timeIntervalSince1970: 5_000))
        XCTAssertTrue(machine.handle(.observed(codex, lastInputAgo: 0), at: 10, wallTime: Date(timeIntervalSince1970: 1_000)).isEmpty)
        let snapshot = machine.snapshot(at: 15, wallTime: Date(timeIntervalSince1970: 1_005))
        XCTAssertEqual(snapshot?.start, Date(timeIntervalSince1970: 1_000))
        XCTAssertLessThanOrEqual(snapshot!.end, Date(timeIntervalSince1970: 1_005))
    }
}
