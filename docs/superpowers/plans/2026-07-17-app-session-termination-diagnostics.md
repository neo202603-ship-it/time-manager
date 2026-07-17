# App Session Termination Diagnostics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Persist app-session start and termination outcomes, infer unclean previous exits, show a dismissible menu-bar warning and settings history, and maintain a privacy-safe rolling JSONL diagnostic log.

**Architecture:** Add session records to the existing SQLite store as the source of truth, with an actor-owned lifecycle coordinator that starts, recovers, finishes, acknowledges, and deletes sessions. Mirror completed records to an Application Support JSONL file; `AppModel` publishes the resulting warning/history state while menu-bar and settings views remain presentation-only.

**Tech Stack:** Swift 6, Swift Concurrency actors, SQLite through CSQLite, SwiftUI, XCTest, macOS 14.

## Global Constraints

- Store only session UUID, start/end/detection times, termination reason, app version, build version, and acknowledgement state.
- Never store app names, domains, URLs, file paths, page content, or user input in termination diagnostics.
- Treat force quit, crash, and power loss as one inferred abnormal outcome; do not claim to distinguish them.
- Retain completed records for at most 30 days and at most 100 entries; never prune the active session.
- A diagnostic persistence failure must not block activity tracking or app termination.
- SQLite is authoritative; JSONL is a rebuildable local diagnostic mirror.

---

## File Map

- Create `Sources/TimeManagerCore/AppSessionDiagnostics.swift`: session value types, storage/log protocols, lifecycle actor, retention policy.
- Modify `Sources/TimeManagerCore/SQLiteActivityStore.swift`: `app_sessions` schema and transactional session operations.
- Create `Tests/TimeManagerCoreTests/AppSessionDiagnosticsTests.swift`: lifecycle recovery, JSONL privacy, error-tolerance tests.
- Modify `Tests/TimeManagerCoreTests/SQLiteActivityStoreTests.swift`: SQLite round-trip, recovery, retention, acknowledgement, deletion tests.
- Modify `Sources/TimeManagerApp/AppModel.swift`: construct/start/finish diagnostics, publish warning/history/log status, user-quit intent.
- Modify `Tests/TimeManagerAppTests/AppModelTests.swift`: model startup, dismissal, deletion, and shutdown-reason tests.
- Modify `Sources/TimeManagerApp/MenuBarView.swift`: abnormal-exit warning banner and model-owned quit action.
- Modify `Sources/TimeManagerApp/SettingsView.swift`: diagnostic history, log status, and deletion confirmation.
- Modify `Sources/TimeManagerCore/Models.swift`: stable Korean termination-reason presentation helpers used by both views and tests.
- Modify `Tests/TimeManagerCoreTests/AppPresentationTests.swift`: termination presentation copy and accessibility labels.
- Modify `README.md`: local diagnostic location, retained fields, and retention policy.

---

### Task 1: Session Domain Model and SQLite Source of Truth

**Files:**
- Create: `Sources/TimeManagerCore/AppSessionDiagnostics.swift`
- Modify: `Sources/TimeManagerCore/SQLiteActivityStore.swift`
- Modify: `Tests/TimeManagerCoreTests/SQLiteActivityStoreTests.swift`

**Interfaces:**
- Produces: `AppTerminationReason`, `AppSessionRecord`, `AppSessionStartResult`, `AppSessionRetentionPolicy`, `AppSessionStoring`.
- Produces on `SQLiteActivityStore`: `startSession(id:startedAt:appVersion:buildVersion:policy:)`, `finishSession(id:endedAt:reason:)`, `sessions()`, `acknowledgeSession(id:)`, `deleteCompletedSessions()`.

- [ ] **Step 1: Add failing SQLite session tests**

Append focused tests that define recovery, normal completion, acknowledgement, deletion, and the dual retention boundary:

```swift
func testStartingSessionRecoversOpenPredecessorAndCreatesCurrentSession() async throws {
    let store = try SQLiteActivityStore(path: ":memory:")
    let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let secondID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    let policy = AppSessionRetentionPolicy(maxAge: 30 * 86_400, maxCount: 100)

    _ = try await store.startSession(
        id: firstID, startedAt: Date(timeIntervalSince1970: 100),
        appVersion: "1.0", buildVersion: "1", policy: policy
    )
    let result = try await store.startSession(
        id: secondID, startedAt: Date(timeIntervalSince1970: 200),
        appVersion: "1.0", buildVersion: "2", policy: policy
    )

    XCTAssertEqual(result.recovered?.id, firstID)
    XCTAssertEqual(result.recovered?.endedAt, Date(timeIntervalSince1970: 200))
    XCTAssertEqual(result.recovered?.terminationReason, .abnormalInferred)
    XCTAssertEqual(result.current.id, secondID)
    XCTAssertNil(result.current.endedAt)
}

func testFinishedSessionIsNotRecoveredAndCanBeAcknowledged() async throws {
    let store = try SQLiteActivityStore(path: ":memory:")
    let id = UUID()
    let policy = AppSessionRetentionPolicy(maxAge: 30 * 86_400, maxCount: 100)
    _ = try await store.startSession(
        id: id, startedAt: Date(timeIntervalSince1970: 100),
        appVersion: "1.0", buildVersion: "1", policy: policy
    )
    try await store.finishSession(
        id: id, endedAt: Date(timeIntervalSince1970: 110), reason: .userQuit
    )
    try await store.acknowledgeSession(id: id)

    let saved = try await store.sessions()
    XCTAssertEqual(saved.count, 1)
    XCTAssertEqual(saved[0].terminationReason, .userQuit)
    XCTAssertTrue(saved[0].diagnosticAcknowledged)
}
```

Add a retention test that seeds 101 completed sessions across 31 days plus one open session, starts a new session, and asserts that only the active row plus the newest eligible 100 completed rows remain. Add a deletion test asserting `deleteCompletedSessions()` preserves the active row.

- [ ] **Step 2: Run the tests and verify RED**

Run: `swift test --filter SQLiteActivityStoreTests`

Expected: compilation fails because the session types and SQLite methods do not exist.

- [ ] **Step 3: Define the session contracts**

Create `Sources/TimeManagerCore/AppSessionDiagnostics.swift` with these public contracts:

```swift
import Foundation

public enum AppTerminationReason: String, Codable, CaseIterable, Sendable {
    case userQuit
    case systemTermination
    case persistenceDelayed
    case abnormalInferred
}

public struct AppSessionRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let startedAt: Date
    public let endedAt: Date?
    public let terminationReason: AppTerminationReason?
    public let appVersion: String
    public let buildVersion: String
    public let diagnosticAcknowledged: Bool
}

public struct AppSessionStartResult: Equatable, Sendable {
    public let current: AppSessionRecord
    public let recovered: AppSessionRecord?
}

public struct AppSessionRetentionPolicy: Equatable, Sendable {
    public let maxAge: TimeInterval
    public let maxCount: Int
    public static let standard = Self(maxAge: 30 * 86_400, maxCount: 100)
}

public protocol AppSessionStoring: Sendable {
    func startSession(
        id: UUID, startedAt: Date, appVersion: String, buildVersion: String,
        policy: AppSessionRetentionPolicy
    ) async throws -> AppSessionStartResult
    func finishSession(id: UUID, endedAt: Date, reason: AppTerminationReason) async throws
    func sessions() async throws -> [AppSessionRecord]
    func acknowledgeSession(id: UUID) async throws
    func deleteCompletedSessions() async throws
}
```

Give every public struct an explicit public initializer so app and test targets can construct deterministic fixtures.

- [ ] **Step 4: Add SQLite schema and transactional operations**

Extend the schema with:

```sql
CREATE TABLE IF NOT EXISTS app_sessions (
  id TEXT PRIMARY KEY,
  started_at REAL NOT NULL,
  ended_at REAL,
  termination_reason TEXT,
  app_version TEXT NOT NULL,
  build_version TEXT NOT NULL,
  diagnostic_acknowledged INTEGER NOT NULL DEFAULT 0,
  CHECK ((ended_at IS NULL AND termination_reason IS NULL)
      OR (ended_at IS NOT NULL AND termination_reason IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS app_sessions_started_idx
  ON app_sessions(started_at DESC, id ASC);
```

Make `SQLiteActivityStore` conform to `AppSessionStoring`. Implement `startSession` with one `BEGIN IMMEDIATE` transaction:

1. Select the newest row with `ended_at IS NULL`.
2. Update every stale open row to `ended_at = startedAt`, `termination_reason = abnormalInferred`.
3. Insert the new active session.
4. Delete completed rows older than `startedAt - policy.maxAge`.
5. Delete completed rows outside the newest `policy.maxCount` IDs.
6. Commit and return the newly inserted row plus the newest recovered row.

Use `ROLLBACK` on any thrown error. `finishSession` must update only `WHERE id = ? AND ended_at IS NULL`, making repeated calls harmless. Decode unknown termination reason values as `SQLITE_CORRUPT`, following the store's existing error style.

- [ ] **Step 5: Run focused tests and verify GREEN**

Run: `swift test --filter SQLiteActivityStoreTests`

Expected: all SQLite activity and session tests pass with zero failures.

- [ ] **Step 6: Commit the source-of-truth layer**

```bash
git add Sources/TimeManagerCore/AppSessionDiagnostics.swift Sources/TimeManagerCore/SQLiteActivityStore.swift Tests/TimeManagerCoreTests/SQLiteActivityStoreTests.swift
git commit -m "feat: persist app session termination state"
```

---

### Task 2: Privacy-Safe JSONL Mirror and Lifecycle Actor

**Files:**
- Modify: `Sources/TimeManagerCore/AppSessionDiagnostics.swift`
- Create: `Tests/TimeManagerCoreTests/AppSessionDiagnosticsTests.swift`

**Interfaces:**
- Consumes: `AppSessionStoring`, `AppSessionRecord`, `AppTerminationReason`.
- Produces: `SessionDiagnosticLogWriting`, `JSONLSessionDiagnosticLogWriter`, `AppSessionLifecycle`, `AppSessionSnapshot`.

- [ ] **Step 1: Write failing lifecycle and JSONL tests**

Create tests using an in-memory `AppSessionStoring` fake and a temporary directory:

```swift
func testStartPublishesRecoveredWarningAndSynchronizesCompletedJSONL() async throws {
    let recovered = AppSessionRecord(
        id: UUID(), startedAt: Date(timeIntervalSince1970: 10),
        endedAt: Date(timeIntervalSince1970: 20),
        terminationReason: .abnormalInferred,
        appVersion: "1.0", buildVersion: "1", diagnosticAcknowledged: false
    )
    let store = SessionMemoryStore(recoveredOnStart: recovered)
    let log = RecordingSessionLogWriter()
    let lifecycle = AppSessionLifecycle(
        store: store, logWriter: log, appVersion: "1.0", buildVersion: "2"
    )

    let snapshot = try await lifecycle.start(id: UUID(), at: Date(timeIntervalSince1970: 20))

    XCTAssertEqual(snapshot.warning, recovered)
    XCTAssertEqual(await log.lastRecords, [recovered])
}

func testJSONLContainsOnlyApprovedFieldsAndExcludesActiveSession() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let url = directory.appendingPathComponent("session-termination.jsonl")
    let writer = JSONLSessionDiagnosticLogWriter(fileURL: url)
    let completed = makeSession(reason: .userQuit)
    let active = makeSession(reason: nil)

    try await writer.synchronize(records: [active, completed])

    let text = try String(contentsOf: url, encoding: .utf8)
    XCTAssertTrue(text.contains(completed.id.uuidString))
    XCTAssertFalse(text.contains(active.id.uuidString))
    for forbidden in ["appName", "domain", "url", "filePath", "userInput"] {
        XCTAssertFalse(text.contains(forbidden))
    }
}
```

Also test finish idempotence, acknowledgement, completed-record deletion, SQLite-success/JSONL-failure reporting, and SQLite failure that returns a restricted snapshot instead of preventing the caller from continuing.

- [ ] **Step 2: Run tests and verify RED**

Run: `swift test --filter AppSessionDiagnosticsTests`

Expected: compilation fails because lifecycle and log types do not exist.

- [ ] **Step 3: Implement log writer and lifecycle actor**

Add these contracts:

```swift
public protocol SessionDiagnosticLogWriting: Sendable {
    func synchronize(records: [AppSessionRecord]) async throws
}

public struct AppSessionSnapshot: Equatable, Sendable {
    public let records: [AppSessionRecord]
    public let warning: AppSessionRecord?
    public let logWriteFailed: Bool
    public let persistenceRestricted: Bool
}

public actor AppSessionLifecycle {
    public init(
        store: any AppSessionStoring,
        logWriter: any SessionDiagnosticLogWriting,
        appVersion: String,
        buildVersion: String,
        retentionPolicy: AppSessionRetentionPolicy = .standard
    )
    public func start(id: UUID = UUID(), at: Date = Date()) async -> AppSessionSnapshot
    public func finish(reason: AppTerminationReason, at: Date = Date()) async -> AppSessionSnapshot
    public func acknowledgeWarning() async -> AppSessionSnapshot
    public func deleteCompletedSessions() async -> AppSessionSnapshot
}
```

`AppSessionLifecycle` owns the current session ID and serializes start/finish calls. `start` invokes the store once, fetches newest-first records, then synchronizes completed records to JSONL. `finish` is idempotent: after the first finish it only refreshes and returns the snapshot. On log failure, preserve SQLite data and set `logWriteFailed`. On store failure, return `persistenceRestricted = true` with empty records and no warning.

Implement `JSONLSessionDiagnosticLogWriter` as an actor. Map each completed record to a private log DTO containing only `id`, `startedAt`, `endedAt`, `terminationReason`, `appVersion`, and `buildVersion`; `diagnosticAcknowledged` remains SQLite-only. Encode with `JSONEncoder` using ISO-8601 dates, join with newline plus a trailing newline, create the parent directory with user-only defaults, write to a sibling temporary file using `.atomic`, then replace the target. Empty completed history writes an empty file.

- [ ] **Step 4: Run focused tests and verify GREEN**

Run: `swift test --filter AppSessionDiagnosticsTests`

Expected: all lifecycle and JSONL tests pass with zero failures.

- [ ] **Step 5: Commit the diagnostic coordinator**

```bash
git add Sources/TimeManagerCore/AppSessionDiagnostics.swift Tests/TimeManagerCoreTests/AppSessionDiagnosticsTests.swift
git commit -m "feat: coordinate termination diagnostics"
```

---

### Task 3: Integrate Session Diagnostics with AppModel and Shutdown

**Files:**
- Modify: `Sources/TimeManagerApp/AppModel.swift`
- Modify: `Sources/TimeManagerApp/MenuBarView.swift`
- Modify: `Tests/TimeManagerAppTests/AppModelTests.swift`

**Interfaces:**
- Consumes: `AppSessionLifecycle.start`, `finish`, `acknowledgeWarning`, `deleteCompletedSessions`.
- Produces on `AppModel`: `terminationWarning`, `sessionHistory`, `sessionDiagnosticMessage`, `dismissTerminationWarning()`, `deleteSessionDiagnostics()`, `requestQuit()`, `shutdown(reason:)`.

- [ ] **Step 1: Add failing AppModel behavior tests**

Add an injected `AppSessionLifecycle` backed by test fakes and cover these behaviors:

```swift
func testStartupPublishesRecoveredTerminationWarningAndHistory() async {
    let recovered = makeRecoveredSession()
    let diagnostics = makeDiagnostics(recoveredOnStart: recovered)
    let model = makeModel(sessionLifecycle: diagnostics)

    model.start()
    await model.waitForStartup()

    XCTAssertEqual(model.terminationWarning, recovered)
    XCTAssertEqual(model.sessionHistory.first, recovered)
    await model.shutdown(reason: .systemTermination)
}

func testDismissAcknowledgesWarningAndDeleteKeepsCurrentSession() async {
    let diagnostics = makeDiagnostics(recoveredOnStart: makeRecoveredSession())
    let model = makeModel(sessionLifecycle: diagnostics)
    model.start()
    await model.waitForStartup()

    await model.dismissTerminationWarning()
    XCTAssertNil(model.terminationWarning)
    await model.deleteSessionDiagnostics()
    XCTAssertTrue(model.sessionHistory.filter { $0.endedAt != nil }.isEmpty)
    await model.shutdown(reason: .systemTermination)
}
```

Strengthen the existing shutdown tests to assert `.userQuit`, `.systemTermination`, and `.persistenceDelayed` are passed to diagnostics based on quit intent and monitor flush result. Assert diagnostic startup failure leaves monitor tracking available and publishes `종료 진단 기록을 사용할 수 없습니다.`

- [ ] **Step 2: Run tests and verify RED**

Run: `swift test --filter AppModelTests`

Expected: compilation fails because diagnostic properties and methods are missing.

- [ ] **Step 3: Construct live diagnostics and publish snapshots**

In `AppModel.live`, create:

```swift
let diagnosticURL = applicationSupport
    .appendingPathComponent("diagnostics", isDirectory: true)
    .appendingPathComponent("session-termination.jsonl")
let sessionLifecycle = AppSessionLifecycle(
    store: store,
    logWriter: JSONLSessionDiagnosticLogWriter(fileURL: diagnosticURL),
    appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
    buildVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
)
```

Inject it through both initializers. Add published state:

```swift
@Published public private(set) var terminationWarning: AppSessionRecord?
@Published public private(set) var sessionHistory: [AppSessionRecord] = []
@Published public private(set) var sessionDiagnosticMessage: String?
```

At the start of `startupTask`, await `sessionLifecycle.start()` and apply the snapshot before starting the monitor. Snapshot application maps `logWriteFailed` to `진단 로그 파일을 갱신하지 못했습니다.` and `persistenceRestricted` to `종료 진단 기록을 사용할 수 없습니다.` without overwriting unrelated activity persistence errors.

- [ ] **Step 4: Make shutdown reasoned and idempotent**

Change the signature to:

```swift
public func shutdown(reason requestedReason: AppTerminationReason = .systemTermination) async
```

Keep the existing monitor stop/flush ordering. After the stop result, finish diagnostics with `requestedReason` when flushed and `.persistenceDelayed` otherwise. Apply the final snapshot before returning.

Add:

```swift
public func requestQuit() {
    Task { @MainActor [weak self] in
        guard let self else { return }
        await self.shutdown(reason: .userQuit)
        NSApplication.shared.terminate(nil)
    }
}

public func dismissTerminationWarning() async {
    apply(await sessionLifecycle.acknowledgeWarning())
}

public func deleteSessionDiagnostics() async {
    apply(await sessionLifecycle.deleteCompletedSessions())
}
```

The `willTerminateNotification` fallback continues to synchronously stop the monitor for system-driven exits with a three-second flush timeout. In the same detached task, call the sendable lifecycle actor's idempotent `finish` with `.systemTermination` when the flush succeeds or `.persistenceDelayed` when it times out, then signal the semaphore. A prior `requestQuit()` finish therefore cannot be overwritten.

Change the menu button to `Button("종료") { model.requestQuit() }` so user intent is recorded before process termination.

- [ ] **Step 5: Run focused tests and verify GREEN**

Run: `swift test --filter AppModelTests`

Expected: all AppModel tests pass with zero failures.

- [ ] **Step 6: Commit lifecycle integration**

```bash
git add Sources/TimeManagerApp/AppModel.swift Sources/TimeManagerApp/MenuBarView.swift Tests/TimeManagerAppTests/AppModelTests.swift
git commit -m "feat: record app shutdown outcomes"
```

---

### Task 4: Warning Banner and Settings Diagnostics UI

**Files:**
- Modify: `Sources/TimeManagerCore/Models.swift`
- Modify: `Sources/TimeManagerApp/MenuBarView.swift`
- Modify: `Sources/TimeManagerApp/SettingsView.swift`
- Modify: `Tests/TimeManagerCoreTests/AppPresentationTests.swift`

**Interfaces:**
- Consumes: `AppModel.terminationWarning`, `sessionHistory`, `sessionDiagnosticMessage`.
- Produces: `AppSessionPresentation.title(for:)`, `detail(for:)`, `accessibilityLabel(for:)`.

- [ ] **Step 1: Write failing presentation tests**

```swift
final class AppPresentationTests: XCTestCase {
    func testTerminationReasonsHaveHonestLocalizedCopy() {
        XCTAssertEqual(AppSessionPresentation.title(for: .userQuit), "사용자 종료")
        XCTAssertEqual(AppSessionPresentation.title(for: .systemTermination), "시스템 정상 종료")
        XCTAssertEqual(AppSessionPresentation.title(for: .persistenceDelayed), "종료 중 저장 지연")
        XCTAssertEqual(AppSessionPresentation.title(for: .abnormalInferred), "비정상 종료 감지")
        XCTAssertTrue(AppSessionPresentation.detail(for: .abnormalInferred).contains("강제 종료, 크래시 또는 전원 중단"))
    }
}
```

- [ ] **Step 2: Run tests and verify RED**

Run: `swift test --filter AppPresentationTests`

Expected: compilation fails because `AppSessionPresentation` does not exist.

- [ ] **Step 3: Implement stable presentation copy**

Add `AppSessionPresentation` to `Models.swift` with exhaustive switches over all four reasons. The abnormal detail must say the cause is inferred and may be force quit, crash, or power loss; it must not state one exact cause.

- [ ] **Step 4: Add the menu-bar warning banner**

Insert above `trackingHeader` only when `terminationWarning != nil`:

```swift
HStack(alignment: .top, spacing: 10) {
    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
    VStack(alignment: .leading, spacing: 3) {
        Text("이전 실행이 정상적으로 종료되지 않았습니다.").font(.subheadline.bold())
        Text("강제 종료, 크래시 또는 전원 중단일 수 있습니다.")
            .font(.caption).foregroundStyle(.secondary)
    }
    Spacer()
    Button("닫기", systemImage: "xmark") {
        Task { await model.dismissTerminationWarning() }
    }
    .labelStyle(.iconOnly)
}
.padding(10)
.background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
.accessibilityElement(children: .combine)
```

- [ ] **Step 5: Add settings history and deletion confirmation**

Add a `Section("종료 진단")` that:

- Shows `sessionDiagnosticMessage` in orange when present.
- Shows `종료 기록이 없습니다.` when no completed sessions exist.
- Lists completed sessions newest-first using localized date/time, reason title, and app/build version.
- Adds a destructive `종료 진단 기록 삭제` button with a separate confirmation dialog.
- States `최근 30일 또는 100건까지 Mac에만 보관합니다.`

Increase the settings window height enough to avoid clipping and keep the existing activity-deletion confirmation independent from diagnostic deletion.

- [ ] **Step 6: Run presentation and app tests**

Run: `swift test --filter AppPresentationTests && swift test --filter AppModelTests`

Expected: both commands pass with zero failures.

- [ ] **Step 7: Commit the user-facing diagnostics UI**

```bash
git add Sources/TimeManagerCore/Models.swift Sources/TimeManagerApp/MenuBarView.swift Sources/TimeManagerApp/SettingsView.swift Tests/TimeManagerCoreTests/AppPresentationTests.swift
git commit -m "feat: show termination diagnostics in app"
```

---

### Task 5: Privacy Contract, Documentation, and Full Verification

**Files:**
- Modify: `Tests/TimeManagerCoreTests/PrivacyContractTests.swift`
- Modify: `README.md`

**Interfaces:**
- Consumes: completed diagnostic implementation.
- Produces: durable privacy regression coverage and user-facing documentation.

- [ ] **Step 1: Add a failing privacy contract test**

Extend privacy coverage to create a completed session, synchronize JSONL, and assert the serialized keys are exactly:

```swift
let allowedKeys: Set<String> = [
    "id", "startedAt", "endedAt", "terminationReason",
    "appVersion", "buildVersion"
]
XCTAssertEqual(Set(decoded.keys), allowedKeys)
```

Also assert representative sensitive values (`Safari`, `github.com`, `/Users/example`, `typed text`) do not appear in the file.

- [ ] **Step 2: Run the privacy test and verify RED if the contract is incomplete**

Run: `swift test --filter PrivacyContractTests`

Expected: fail if JSON keys or privacy filtering do not match; otherwise pass as characterization evidence and record that no production change is needed for this step.

- [ ] **Step 3: Fix only contract mismatches and update README**

If the test failed, adjust the JSONL encoding DTO so it emits only the six allowed keys. Add a README section documenting:

- The in-app abnormal termination banner and settings history.
- The local path `~/Library/Application Support/TimeManager/diagnostics/session-termination.jsonl`.
- The exact retained fields and the 30-day/100-entry limit.
- That abnormal termination is inferred and not uploaded.

- [ ] **Step 4: Run full verification**

Run: `swift test`

Expected: all test targets pass with zero failures.

Run: `swift build -c release`

Expected: release build exits 0 with no compile errors.

Run: `Tests/PackagingTests/test_bundle.sh`

Expected: `bundle smoke test passed` and exit 0.

Run: `git diff --check`

Expected: no whitespace errors.

- [ ] **Step 5: Commit privacy coverage and documentation**

```bash
git add Tests/TimeManagerCoreTests/PrivacyContractTests.swift README.md
git commit -m "docs: document local termination diagnostics"
```

---

## Final Review Gate

- Run `superpowers:requesting-code-review` against the complete implementation diff.
- Resolve every Critical and Important finding and re-run its targeted verification.
- Re-run `swift test`, `swift build -c release`, `Tests/PackagingTests/test_bundle.sh`, and `git diff --check` after review fixes.
- Evaluate the execution-review cycle for reusable learning under the repository `AGENTS.md` rule. Run `ce-compound mode:headless` only if the cycle produced a non-trivial verified learning; otherwise record the concrete skip reason.
- Invoke `superpowers:finishing-a-development-branch` only after the review and knowledge-capture gate is satisfied.
