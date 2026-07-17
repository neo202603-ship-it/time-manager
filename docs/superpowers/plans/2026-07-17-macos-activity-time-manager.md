# macOS 앱 활동 시간관리 앱 구현 계획

> **에이전트 작업자 필수 지침:** 이 계획을 작업별로 구현할 때 `superpowers:subagent-driven-development`(권장) 또는 `superpowers:executing-plans` 하위 스킬을 반드시 사용한다. 진행 상태는 체크박스(`- [ ]`)로 관리한다.

**목표:** 현재 사용 중인 macOS 앱과 Safari·Chrome 도메인의 시간을 로컬에서 자동 측정하고 생산적·비생산적·중립으로 분류해 오늘과 최근 7일 통계를 보여주는 네이티브 메뉴 막대 앱을 만든다.

**구조:** Swift Package Manager로 `TimeManagerCore` 라이브러리와 `TimeManagerApp` 실행 파일을 분리한다. Core에는 분류, 활동 구간 상태기계, SQLite 저장, 통계, 시스템 정보 제공기 인터페이스를 두고, App에는 macOS 어댑터와 SwiftUI 화면을 둔다. 별도 셸 스크립트가 실행 파일·Info.plist·권한 파일을 `.app` 번들로 묶고 임시 서명해 Xcode 없이도 실행 가능한 개발 빌드를 만든다.

**기술 스택:** Swift 6.3, SwiftUI, AppKit, ServiceManagement, Apple Events/AppleScript, SQLite3, Swift Package Manager, XCTest, macOS 14 이상

## 전역 제약

- macOS 14 이상만 지원하고 SwiftUI와 AppKit으로 네이티브 앱을 만든다.
- 로그인할 때 자동 실행되고, 사용자가 일시정지하기 전까지 5초 간격으로 백그라운드 추적한다.
- Safari와 Chrome은 현재 활성 도메인을 감지하고, 권한 거부나 미지원 브라우저는 앱 단위로 추적한다.
- 모든 기록과 설정은 Mac 내부 SQLite 저장소에만 보관하며 분석 정보나 동기화 데이터를 전송하지 않는다.
- 키보드와 포인터 입력이 5분 이상 없으면 마지막 입력 시각부터의 구간을 사용 시간에서 제외한다.
- 전체 URL, 페이지 제목, 키 입력, 화면 캡처, 사용자가 입력한 텍스트를 저장하거나 로그에 남기지 않는다.
- 사용자 규칙은 기본 규칙보다 우선하고, 도메인 규칙은 브라우저 앱 규칙보다 우선하며, 미분류 항목은 중립이다.
- 생산성 점수는 `생산적 시간 / (생산적 시간 + 비생산적 시간) × 100`이며 중립·자리 비움 시간은 제외한다.
- 첫 버전에는 Windows, 클라우드 동기화, 계정, 알림, 차단, 집중 세션, AI 분류, Safari·Chrome 외 브라우저를 포함하지 않는다.
- 현재 머신은 Xcode 없이 Apple Swift 6.3.3 Command Line Tools만 활성화되어 있으므로 모든 필수 빌드·테스트는 `swift build`와 `swift test`로 성공해야 한다.

## 파일 구조

```text
Package.swift                         SwiftPM 제품, 타깃, macOS 최소 버전
Sources/CSQLite/module.modulemap      시스템 SQLite3 모듈 연결
Sources/TimeManagerCore/Models.swift  활동, 규칙, 분류, 통계 값 타입
Sources/TimeManagerCore/ClassificationEngine.swift  규칙 우선순위
Sources/TimeManagerCore/ActivitySession.swift       활동 구간 상태기계
Sources/TimeManagerCore/ActivityStore.swift         저장소 프로토콜
Sources/TimeManagerCore/SQLiteActivityStore.swift   SQLite 구현과 스키마
Sources/TimeManagerCore/StatisticsService.swift     오늘·주간 집계
Sources/TimeManagerCore/Monitoring.swift            추적 오케스트레이션 인터페이스
Sources/TimeManagerApp/TimeManagerApp.swift         앱 진입점과 Scene
Sources/TimeManagerApp/AppModel.swift               화면 상태와 서비스 연결
Sources/TimeManagerApp/SystemProviders.swift        활성 앱·유휴·브라우저 제공기
Sources/TimeManagerApp/LoginItemManager.swift       로그인 항목 등록
Sources/TimeManagerApp/MenuBarView.swift            카드형 메뉴 막대 화면
Sources/TimeManagerApp/DetailView.swift             오늘·주간·규칙 화면
Sources/TimeManagerApp/SettingsView.swift           권한·추적·전체 삭제 설정
Resources/default-rules.json         버전 관리되는 기본 번들 ID·도메인
Resources/Info.plist                  앱 번들 메타데이터와 자동화 설명
Resources/TimeManager.entitlements   Apple Events 권한
scripts/build-app.sh                  릴리스 빌드·번들·임시 서명
scripts/run-app.sh                    기존 프로세스 종료 후 개발 번들 실행
Tests/TimeManagerCoreTests/*.swift    Core 단위·통합 테스트
Tests/PackagingTests/test_bundle.sh   앱 번들·개인정보 문자열 검사
docs/manual-acceptance.md             권한·추적·성능 수동 검증 절차
README.md                              한국어 빌드·실행·개인정보 안내
```

---

### Task 1: 빌드 가능한 네이티브 앱 뼈대와 번들 생성

**파일:**
- 생성: `Package.swift`
- 생성: `Sources/CSQLite/module.modulemap`
- 생성: `Sources/TimeManagerCore/ProductMetadata.swift`
- 생성: `Sources/TimeManagerApp/TimeManagerApp.swift`
- 생성: `Resources/Info.plist`
- 생성: `Resources/TimeManager.entitlements`
- 생성: `scripts/build-app.sh`
- 생성: `Tests/TimeManagerCoreTests/ProductMetadataTests.swift`
- 생성: `Tests/PackagingTests/test_bundle.sh`

**인터페이스:**
- 제공: `ProductMetadata.bundleIdentifier`, `ProductMetadata.minimumMacOS`, `ProductMetadata.pollInterval`
- 제공: `.build/app/TimeManager.app`

- [ ] **1단계: 제품 메타데이터 실패 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class ProductMetadataTests: XCTestCase {
    func testFixedProductContract() {
        XCTAssertEqual(ProductMetadata.bundleIdentifier, "com.neo.timemanager")
        XCTAssertEqual(ProductMetadata.minimumMacOS, "14.0")
        XCTAssertEqual(ProductMetadata.pollInterval, .seconds(5))
    }
}
```

- [ ] **2단계: `Package.swift`와 타깃 디렉터리만 만들고 실패를 확인한다**

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TimeManager",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TimeManagerCore", targets: ["TimeManagerCore"]),
        .executable(name: "TimeManagerApp", targets: ["TimeManagerApp"])
    ],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "TimeManagerCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "TimeManagerApp", dependencies: ["TimeManagerCore"]),
        .testTarget(name: "TimeManagerCoreTests", dependencies: ["TimeManagerCore"])
    ]
)
```

실행: `swift test --filter ProductMetadataTests`

예상: `cannot find 'ProductMetadata' in scope`로 실패한다.

- [ ] **3단계: 최소 메타데이터와 메뉴 막대 진입점을 구현한다**

```swift
// Sources/TimeManagerCore/ProductMetadata.swift
import Foundation

public enum ProductMetadata {
    public static let bundleIdentifier = "com.neo.timemanager"
    public static let minimumMacOS = "14.0"
    public static let pollInterval: Duration = .seconds(5)
}
```

```swift
// Sources/TimeManagerApp/TimeManagerApp.swift
import SwiftUI
import AppKit

@main
struct TimeManagerApp: App {
    var body: some Scene {
        MenuBarExtra("시간관리", systemImage: "timer") {
            Text("추적 준비됨")
            Divider()
            Button("종료") { NSApplication.shared.terminate(nil) }
        }
        .menuBarExtraStyle(.window)
    }
}
```

`module.modulemap`은 아래 내용으로 작성한다.

```text
module CSQLite [system] {
  header "sqlite3.h"
  link "sqlite3"
  export *
}
```

`Info.plist`에는 `CFBundleIdentifier=com.neo.timemanager`, `LSMinimumSystemVersion=14.0`, `LSUIElement=true`, `NSAppleEventsUsageDescription=현재 브라우저의 도메인별 사용 시간을 측정하기 위해 필요합니다.`를 넣는다. 권한 파일에는 `com.apple.security.automation.apple-events=true`만 넣는다.

- [ ] **4단계: 번들 생성 스크립트와 번들 검사를 구현한다**

`scripts/build-app.sh`는 `set -euo pipefail`, `swift build -c release`, `.build/app/TimeManager.app/Contents/{MacOS,Resources}` 생성, 실행 파일과 plist 복사, `Resources` 안의 JSON 파일이 있을 때 번들 Resources로 복사, `codesign --force --deep --sign - --entitlements Resources/TimeManager.entitlements` 순서로 실행한다. JSON 복사는 `find Resources -maxdepth 1 -name '*.json' -exec cp {} "$APP/Contents/Resources/" \;`로 구현해 작업 1처럼 JSON이 아직 없는 상태에서도 성공하게 한다. `Tests/PackagingTests/test_bundle.sh`는 번들 실행 파일, 번들 ID, 최소 OS, Apple Events 설명을 `test`와 `/usr/libexec/PlistBuddy`로 검증한다.

실행: `swift test && bash scripts/build-app.sh && bash Tests/PackagingTests/test_bundle.sh`

예상: 모든 XCTest가 통과하고 마지막 줄에 `bundle smoke test passed`가 출력된다.

- [ ] **5단계: 첫 작업을 커밋한다**

```bash
git add Package.swift Sources Resources scripts Tests
git commit -m "feat: scaffold native macOS menu bar app"
```

---

### Task 2: 활동 모델과 수정 가능한 분류 엔진

**파일:**
- 생성: `Sources/TimeManagerCore/Models.swift`
- 생성: `Sources/TimeManagerCore/ClassificationEngine.swift`
- 생성: `Resources/default-rules.json`
- 생성: `Tests/TimeManagerCoreTests/ClassificationEngineTests.swift`

**인터페이스:**
- 제공: `ActivityIdentity(appBundleID:appName:domain:)`
- 제공: `ClassificationEngine.classify(_:userRules:) -> ActivityCategory`
- 제공: `Rule(scope:value:category:source:)`

- [ ] **1단계: 우선순위와 기본값 실패 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class ClassificationEngineTests: XCTestCase {
    let youtube = ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: "youtube.com")

    func testUserDomainRuleOverridesBundledAndAppRules() throws {
        let engine = try ClassificationEngine(defaultRulesData: #"[{"scope":"domain","value":"youtube.com","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!)
        let user = [Rule(scope: .domain, value: "youtube.com", category: .productive, source: .user)]
        XCTAssertEqual(engine.classify(youtube, userRules: user), .productive)
    }

    func testDomainRuleOverridesBrowserAppRule() throws {
        let data = #"[{"scope":"app","value":"com.apple.Safari","category":"neutral","source":"bundled"},{"scope":"domain","value":"youtube.com","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!
        XCTAssertEqual(try ClassificationEngine(defaultRulesData: data).classify(youtube, userRules: []), .unproductive)
    }

    func testUnknownActivityIsNeutral() throws {
        let engine = try ClassificationEngine(defaultRulesData: Data("[]".utf8))
        XCTAssertEqual(engine.classify(.init(appBundleID: "unknown", appName: "Unknown", domain: nil), userRules: []), .neutral)
    }
}
```

- [ ] **2단계: 실패를 확인한다**

실행: `swift test --filter ClassificationEngineTests`

예상: `cannot find 'ClassificationEngine' in scope`로 실패한다.

- [ ] **3단계: 값 타입과 명시적인 규칙 우선순위를 구현한다**

```swift
public enum ActivityCategory: String, Codable, Sendable { case productive, unproductive, neutral }
public enum RuleScope: String, Codable, Sendable { case app, domain }
public enum RuleSource: String, Codable, Sendable { case bundled, user }

public struct ActivityIdentity: Hashable, Sendable {
    public let appBundleID: String
    public let appName: String
    public let domain: String?

    public init(appBundleID: String, appName: String, domain: String?) {
        self.appBundleID = appBundleID
        self.appName = appName
        self.domain = domain
    }
}

public struct Rule: Codable, Equatable, Sendable {
    public let scope: RuleScope
    public let value: String
    public let category: ActivityCategory
    public let source: RuleSource

    public init(scope: RuleScope, value: String, category: ActivityCategory, source: RuleSource) {
        self.scope = scope
        self.value = value
        self.category = category
        self.source = source
    }
}
```

`ClassificationEngine`은 `user domain → user app → bundled domain → bundled app → neutral` 순서로 첫 일치 규칙을 반환한다. 값 비교 전 번들 ID는 그대로, 도메인은 소문자 변환·앞뒤 점 제거·선행 `www.` 제거를 적용한다. `Resources/default-rules.json`에는 Codex·Xcode·Terminal·VS Code 번들 ID와 `github.com`을 생산적으로, `youtube.com`, `netflix.com`, `instagram.com`, `tiktok.com`을 비생산적으로 넣는다.

- [ ] **4단계: 전체 분류 테스트와 형식 검사를 실행한다**

실행: `swift test --filter ClassificationEngineTests && swift test`

예상: 모든 테스트가 통과한다.

- [ ] **5단계: 분류 엔진을 커밋한다**

```bash
git add Sources/TimeManagerCore Resources/default-rules.json Tests/TimeManagerCoreTests
git commit -m "feat: add editable activity classification"
```

---

### Task 3: 자리 비움 보정 활동 구간 상태기계

**파일:**
- 생성: `Sources/TimeManagerCore/ActivitySession.swift`
- 생성: `Tests/TimeManagerCoreTests/ActivitySessionTests.swift`

**인터페이스:**
- 제공: `ActivitySessionMachine.handle(_:at:wallTime:) -> [ActivityInterval]`
- 소비: `ActivityIdentity`
- 제공 이벤트: `.observed(identity:lastInputAgo:)`, `.pause`, `.sleep`, `.dayBoundary`, `.terminate`

- [ ] **1단계: 전환·자리 비움·재개 실패 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class ActivitySessionTests: XCTestCase {
    let codex = ActivityIdentity(appBundleID: "com.openai.codex", appName: "Codex", domain: nil)
    let youtube = ActivityIdentity(appBundleID: "com.apple.Safari", appName: "Safari", domain: "youtube.com")

    func testIdentityChangeClosesExactlyOneInterval() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        XCTAssertTrue(machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: .init(timeIntervalSince1970: 1_000)).isEmpty)
        let closed = machine.handle(.observed(youtube, lastInputAgo: 0), at: 10, wallTime: .init(timeIntervalSince1970: 1_010))
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed[0].identity, codex)
        XCTAssertEqual(closed[0].start, .init(timeIntervalSince1970: 1_000))
        XCTAssertEqual(closed[0].end, .init(timeIntervalSince1970: 1_010))
    }

    func testIdleClosesAtLastInputAndResumeStartsFresh() {
        var machine = ActivitySessionMachine(idleThreshold: 300)
        _ = machine.handle(.observed(codex, lastInputAgo: 0), at: 0, wallTime: .init(timeIntervalSince1970: 2_000))
        let closed = machine.handle(.observed(codex, lastInputAgo: 305), at: 305, wallTime: .init(timeIntervalSince1970: 2_305))
        XCTAssertEqual(closed.first?.duration, 0, accuracy: 0.001)
        XCTAssertTrue(machine.handle(.observed(codex, lastInputAgo: 0), at: 306, wallTime: .init(timeIntervalSince1970: 2_306)).isEmpty)
    }
}
```

- [ ] **2단계: 실패를 확인한다**

실행: `swift test --filter ActivitySessionTests`

예상: 상태기계 타입이 없어 컴파일에 실패한다.

- [ ] **3단계: 단조 증가 시계를 사용하는 상태기계를 구현한다**

`ActivityInterval`은 `UUID`, `ActivityIdentity`, `start`, `end`, 계산 속성 `duration`과 모든 필드를 받는 공개 생성자를 가진다. 상태기계는 열린 구간에 단조 증가 시작값과 실제 시작 시각을 함께 보관한다. `lastInputAgo >= 300`이면 `wallTime - lastInputAgo`에서 구간을 닫되 종료가 시작보다 앞서면 0초 구간으로 닫고 저장 계층이 제거하게 한다. `.pause`, `.sleep`, `.terminate`는 현재 시각에 닫고 열린 상태를 비운다. `.dayBoundary`는 현재 구간을 닫은 뒤 같은 식별자로 새 구간을 연다. 같은 식별자의 반복 관찰은 새 구간을 만들지 않는다.

- [ ] **4단계: 날짜 변경을 포함한 상태기계 테스트를 통과시킨다**

자정 변경 테스트를 추가해 자정 이벤트가 기존 구간을 닫고 같은 활동으로 새 구간을 여는지 검증한다.

실행: `swift test --filter ActivitySessionTests`

예상: 전환, 자리 비움, 일시정지, 잠자기, 종료, 자정 테스트가 모두 통과한다.

- [ ] **5단계: 상태기계를 커밋한다**

```bash
git add Sources/TimeManagerCore/ActivitySession.swift Tests/TimeManagerCoreTests/ActivitySessionTests.swift
git commit -m "feat: track idle-aware activity intervals"
```

---

### Task 4: URL 비보존 도메인 추출과 macOS 시스템 제공기

**파일:**
- 생성: `Sources/TimeManagerCore/Monitoring.swift`
- 생성: `Sources/TimeManagerApp/SystemProviders.swift`
- 생성: `Tests/TimeManagerCoreTests/DomainSanitizerTests.swift`

**인터페이스:**
- 제공: `DomainSanitizer.domain(from:) -> String?`
- 제공 프로토콜: `FrontmostAppProviding`, `IdleTimeProviding`, `BrowserDomainProviding`
- 제공 구현: `WorkspaceFrontmostAppProvider`, `CGEventIdleTimeProvider`, `AppleScriptBrowserDomainProvider`

- [ ] **1단계: URL 폐기와 도메인 정규화 실패 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class DomainSanitizerTests: XCTestCase {
    func testReturnsOnlyNormalizedHost() {
        XCTAssertEqual(DomainSanitizer.domain(from: "https://www.YouTube.com/watch?v=secret"), "youtube.com")
        XCTAssertEqual(DomainSanitizer.domain(from: "https://github.com/openai/private?q=token"), "github.com")
        XCTAssertEqual(DomainSanitizer.domain(from: "https://m.youtube.com/watch?v=secret"), "youtube.com")
        XCTAssertEqual(DomainSanitizer.domain(from: "https://news.bbc.co.uk/story"), "bbc.co.uk")
    }

    func testRejectsNonHTTPAndInvalidValues() {
        XCTAssertNil(DomainSanitizer.domain(from: "file:///Users/neo/private.txt"))
        XCTAssertNil(DomainSanitizer.domain(from: "not a url"))
    }
}
```

- [ ] **2단계: 실패를 확인한다**

실행: `swift test --filter DomainSanitizerTests`

예상: `DomainSanitizer`가 없어 실패한다.

- [ ] **3단계: Core 인터페이스와 정규화를 구현한다**

```swift
public protocol FrontmostAppProviding: Sendable { func currentApp() async -> ActivityIdentity? }
public protocol IdleTimeProviding: Sendable { func secondsSinceLastInput() -> TimeInterval }
public protocol BrowserDomainProviding: Sendable { func activeDomain(for bundleID: String) async -> String? }

public enum DomainSanitizer {
    private static let knownTwoLabelSuffixes: Set<String> = ["co.uk", "com.au", "co.jp", "co.kr"]

    public static func domain(from rawURL: String) -> String? {
        guard let parts = URLComponents(string: rawURL),
              parts.scheme == "http" || parts.scheme == "https",
              var host = parts.host?.lowercased() else { return nil }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard !host.isEmpty else { return nil }
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return host }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if knownTwoLabelSuffixes.contains(lastTwo), labels.count >= 3 {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }
}
```

- [ ] **4단계: macOS 제공기를 구현하고 URL을 즉시 폐기한다**

`WorkspaceFrontmostAppProvider`는 `NSWorkspace.shared.frontmostApplication`에서 번들 ID와 현지화 이름만 반환한다. `CGEventIdleTimeProvider`는 keyboard·mouseMoved·leftMouseDown·rightMouseDown 이벤트별 `CGEventSource.secondsSinceLastEventType` 중 최솟값을 반환한다. `AppleScriptBrowserDomainProvider`는 Safari에 `URL of current tab of front window`, Chrome에 `URL of active tab of front window`를 요청하고 반환 문자열을 즉시 `DomainSanitizer`에 전달한다. 오류에는 전체 URL이나 스크립트 결과를 기록하지 않고 `nil`을 반환한다.

실행: `swift test --filter DomainSanitizerTests && swift build`

예상: 테스트와 빌드가 통과한다.

- [ ] **5단계: 시스템 제공기를 커밋한다**

```bash
git add Sources/TimeManagerCore/Monitoring.swift Sources/TimeManagerApp/SystemProviders.swift Tests/TimeManagerCoreTests/DomainSanitizerTests.swift
git commit -m "feat: read privacy-safe macOS activity context"
```

---

### Task 5: SQLite 활동·규칙 저장소와 제한된 재시도 대기열

**파일:**
- 생성: `Sources/TimeManagerCore/ActivityStore.swift`
- 생성: `Sources/TimeManagerCore/SQLiteActivityStore.swift`
- 생성: `Tests/TimeManagerCoreTests/SQLiteActivityStoreTests.swift`

**인터페이스:**
- 제공: `ActivityStoring.insert(_:)`, `intervals(from:to:)`, `rules()`, `upsert(_:)`, `deleteAllActivity()`
- 제공: `RetryingActivityWriter.enqueue(_:)`, 최대 대기열 100개, FIFO 재시도
- 소비: `ActivityInterval`, `Rule`

- [ ] **1단계: 저장·규칙 갱신·삭제 실패 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class SQLiteActivityStoreTests: XCTestCase {
    func testRoundTripRuleReplacementAndDelete() async throws {
        let store = try SQLiteActivityStore(path: ":memory:")
        let identity = ActivityIdentity(appBundleID: "com.openai.codex", appName: "Codex", domain: nil)
        let interval = ActivityInterval(identity: identity, start: Date(timeIntervalSince1970: 10), end: Date(timeIntervalSince1970: 20))
        try await store.insert(interval)
        XCTAssertEqual(try await store.intervals(from: .distantPast, to: .distantFuture), [interval])

        try await store.upsert(.init(scope: .app, value: identity.appBundleID, category: .productive, source: .user))
        try await store.upsert(.init(scope: .app, value: identity.appBundleID, category: .neutral, source: .user))
        let savedRules = try await store.rules()
        XCTAssertEqual(savedRules.map(\.category), [.neutral])

        try await store.deleteAllActivity()
        XCTAssertTrue(try await store.intervals(from: .distantPast, to: .distantFuture).isEmpty)
        XCTAssertEqual(try await store.rules().count, 1)
    }
}
```

- [ ] **2단계: 실패를 확인한다**

실행: `swift test --filter SQLiteActivityStoreTests`

예상: 저장소 타입이 없어 실패한다.

- [ ] **3단계: 명시적인 SQLite 스키마와 actor 저장소를 구현한다**

스키마는 다음 두 테이블을 한 트랜잭션에서 생성한다.

```sql
CREATE TABLE IF NOT EXISTS activity_intervals (
  id TEXT PRIMARY KEY,
  app_bundle_id TEXT NOT NULL,
  app_name TEXT NOT NULL,
  domain TEXT,
  started_at REAL NOT NULL,
  ended_at REAL NOT NULL,
  CHECK (ended_at >= started_at)
);
CREATE INDEX IF NOT EXISTS activity_time_idx ON activity_intervals(started_at, ended_at);
CREATE TABLE IF NOT EXISTS classification_rules (
  scope TEXT NOT NULL,
  value TEXT NOT NULL,
  category TEXT NOT NULL,
  source TEXT NOT NULL,
  PRIMARY KEY(scope, value)
);
```

`SQLiteActivityStore`를 `actor`로 만들고 모든 prepare/bind/step/finalize 호출을 actor 내부에 둔다. 날짜는 Unix 초, 식별자는 UUID 문자열로 저장한다. 0초 이하 구간은 `insert`에서 무시한다. SQL 오류는 코드와 작업 이름만 포함하는 `ActivityStoreError`로 변환하고 활동 값은 오류 문자열에 넣지 않는다.

- [ ] **4단계: 제한된 FIFO 재시도 동작을 테스트하고 구현한다**

실패 횟수를 제어하는 가짜 `ActivityStoring`을 사용해 101개 입력 시 첫 입력이 폐기되고 100개만 남는 테스트, 복구 후 입력 순서대로 저장되는 테스트를 작성한다. `RetryingActivityWriter`는 100개 제한 배열, `droppedIntervalCount`, 지수 증가 없이 5초 고정 재시도 시계를 주입받는다.

실행: `swift test --filter SQLiteActivityStoreTests && swift test`

예상: 저장, 규칙 교체, 활동만 삭제, 대기열 제한, FIFO 재시도 테스트가 통과한다.

- [ ] **5단계: 저장 계층을 커밋한다**

```bash
git add Sources/TimeManagerCore/ActivityStore.swift Sources/TimeManagerCore/SQLiteActivityStore.swift Tests/TimeManagerCoreTests/SQLiteActivityStoreTests.swift
git commit -m "feat: persist local activity and classification rules"
```

---

### Task 6: 오늘·최근 7일 통계와 규칙 재집계

**파일:**
- 생성: `Sources/TimeManagerCore/StatisticsService.swift`
- 생성: `Tests/TimeManagerCoreTests/StatisticsServiceTests.swift`

**인터페이스:**
- 제공: `StatisticsService.today(now:intervals:rules:) -> DailySummary`
- 제공: `StatisticsService.week(endingAt:intervals:rules:) -> [DailySummary]`
- 소비: `ClassificationEngine`, `ActivityInterval`, `Rule`

- [ ] **1단계: 점수·중립 제외·자정 분할 실패 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class StatisticsServiceTests: XCTestCase {
    func testScoreExcludesNeutralAndSplitsAtLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let defaults = #"[{"scope":"app","value":"productive","category":"productive","source":"bundled"},{"scope":"app","value":"unproductive","category":"unproductive","source":"bundled"}]"#.data(using: .utf8)!
        let service = StatisticsService(calendar: calendar, classifier: try .init(defaultRulesData: defaults))
        let day = Date(timeIntervalSince1970: 86_400)
        let intervals = [
            ActivityInterval(identity: .init(appBundleID: "productive", appName: "Work", domain: nil), start: day, end: day.addingTimeInterval(60)),
            ActivityInterval(identity: .init(appBundleID: "unproductive", appName: "Video", domain: nil), start: day.addingTimeInterval(60), end: day.addingTimeInterval(90)),
            ActivityInterval(identity: .init(appBundleID: "neutral", appName: "Finder", domain: nil), start: day.addingTimeInterval(90), end: day.addingTimeInterval(120))
        ]
        let summary = service.today(now: day.addingTimeInterval(200), intervals: intervals, rules: [])
        XCTAssertEqual(summary.productiveSeconds, 60)
        XCTAssertEqual(summary.unproductiveSeconds, 30)
        XCTAssertEqual(summary.neutralSeconds, 30)
        XCTAssertEqual(summary.productivityScore, 66.666, accuracy: 0.01)
    }
}
```

- [ ] **2단계: 실패를 확인한다**

실행: `swift test --filter StatisticsServiceTests`

예상: 통계 타입이 없어 실패한다.

- [ ] **3단계: 날짜별 분할과 집계를 구현한다**

`DailySummary`는 날짜 시작, 세 분류별 초, 선택적 점수, `[ActivityTotal]`, 시간당 `[TimelineBucket]`을 가진다. 각 활동 구간을 `calendar.startOfDay`와 다음 날짜 시작 사이로 잘라 집계한다. 최근 7일은 오늘부터 6일 전까지 항상 7개 항목을 오래된 날짜 순서로 반환하며 활동이 없는 날도 0초 항목을 포함한다. 규칙은 집계 호출 시마다 전달받아 과거 기록을 현재 규칙으로 다시 분류한다.

- [ ] **4단계: 빈 점수·7일·일광 절약 시간 테스트를 추가해 통과시킨다**

빈 입력과 중립 전용 입력의 `productivityScore`가 `nil`인지, 주간 결과가 정확히 7개인지, `America/Los_Angeles` 달력에서 DST 변경일이 고정 24시간이 아니라 달력 경계로 분할되는지 검증한다.

실행: `swift test --filter StatisticsServiceTests && swift test`

예상: 모든 통계 및 전체 회귀 테스트가 통과한다.

- [ ] **5단계: 통계 서비스를 커밋한다**

```bash
git add Sources/TimeManagerCore/StatisticsService.swift Tests/TimeManagerCoreTests/StatisticsServiceTests.swift
git commit -m "feat: aggregate daily and weekly productivity"
```

---

### Task 7: 실제 추적 오케스트레이터와 수명주기 연결

**파일:**
- 수정: `Sources/TimeManagerCore/Monitoring.swift`
- 생성: `Sources/TimeManagerCore/ActivityMonitor.swift`
- 생성: `Tests/TimeManagerCoreTests/ActivityMonitorTests.swift`
- 생성: `Sources/TimeManagerApp/AppModel.swift`

**인터페이스:**
- 제공: `ActivityMonitor.start()`, `pause()`, `resume()`, `handleSleep()`, `handleWake()`, `stop()`
- 제공: `AppModel.isTracking`, `currentActivity`, `today`, `week`, `browserPermissionLimited`
- 소비: 세 시스템 제공기, 상태기계, 재시도 작성기, 통계 서비스

- [ ] **1단계: 전환·권한 폴백·일시정지 실패 테스트를 작성한다**

가짜 시계, 활성 앱 제공기, 브라우저 제공기, 유휴 제공기, 메모리 저장소를 사용한다. Safari 도메인이 `youtube.com`으로 바뀔 때 구간 하나가 닫히는지, 브라우저 제공기가 `nil`을 반환할 때 Safari 앱 식별자를 유지하는지, 일시정지 후 관찰 결과가 저장되지 않는지 각각 독립된 XCTest로 검증한다.

```swift
let monitor = ActivityMonitor(
    clock: clock,
    frontmostApp: apps,
    idleTime: idle,
    browserDomain: browser,
    writer: writer,
    pollInterval: .seconds(5)
)
await monitor.tick()
XCTAssertEqual(await writer.saved.count, 0)
apps.value = safari
browser.value = "youtube.com"
await monitor.tick()
XCTAssertEqual(await writer.saved.count, 1)
```

- [ ] **2단계: 실패를 확인한다**

실행: `swift test --filter ActivityMonitorTests`

예상: `ActivityMonitor`가 없어 실패한다.

- [ ] **3단계: 취소 가능한 5초 추적 반복 작업을 구현한다**

`ActivityMonitor`는 actor로 구현하고 `start()`에서 하나의 `Task`만 생성한다. 각 `tick()`은 활성 앱, Safari/Chrome 여부, 선택적 도메인, 유휴 초를 읽어 상태기계 이벤트로 변환하고 닫힌 구간을 작성기에 전달한다. 반복 작업 취소와 개별 제공기 오류를 잡되 `CancellationError`는 정상 종료로 처리한다. 로그에는 제공기 이름과 오류 유형만 기록한다.

- [ ] **4단계: AppModel과 macOS 수명주기를 연결한다**

`AppModel.live`는 Application Support 아래 `TimeManager/activity.sqlite3`를 만들고, 기본 규칙 JSON을 읽어 서비스를 조립한다. `NSWorkspace.willSleepNotification`, `didWakeNotification`, `NSApplication.willTerminateNotification`을 구독해 monitor 메서드로 전달한다. 현지 자정까지 남은 시간을 계산하는 작업은 자정에 구간을 닫고 같은 활동을 다음 날짜 구간으로 다시 시작한다. `deinit`에서 관찰자와 Task를 취소한다.

실행: `swift test --filter ActivityMonitorTests && swift test && swift build`

예상: 단일 반복 작업, 앱·도메인 전환, 폴백, 유휴, 일시정지, 잠자기, 재개 테스트가 통과한다.

- [ ] **5단계: 추적 엔진을 커밋한다**

```bash
git add Sources/TimeManagerCore Sources/TimeManagerApp/AppModel.swift Tests/TimeManagerCoreTests/ActivityMonitorTests.swift
git commit -m "feat: connect resilient background activity tracking"
```

---

### Task 8: 카드형 메뉴 막대, 오늘·주간·규칙 화면

**파일:**
- 수정: `Sources/TimeManagerApp/TimeManagerApp.swift`
- 생성: `Sources/TimeManagerApp/MenuBarView.swift`
- 생성: `Sources/TimeManagerApp/DetailView.swift`
- 생성: `Sources/TimeManagerApp/SettingsView.swift`
- 생성: `Tests/TimeManagerCoreTests/AppPresentationTests.swift`

**인터페이스:**
- 소비: `AppModel`의 추적 상태, 오늘·주간 통계, 규칙 변경·삭제 명령
- 제공: 메뉴 막대 팝오버, 상세 `WindowGroup(id: "details")`, 설정 창

- [ ] **1단계: 표시 형식과 점수 없음 상태 실패 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class AppPresentationTests: XCTestCase {
    func testDurationAndUnavailableScoreFormatting() {
        XCTAssertEqual(ActivityFormatting.duration(4 * 3600 + 12 * 60), "4시간 12분")
        XCTAssertEqual(ActivityFormatting.duration(52 * 60), "52분")
        XCTAssertEqual(ActivityFormatting.score(nil), "—")
        XCTAssertEqual(ActivityFormatting.score(82.4), "82점")
    }
}
```

- [ ] **2단계: 실패를 확인하고 순수 포매터를 구현한다**

실행: `swift test --filter AppPresentationTests`

예상: 포매터가 없어 실패한다. `ActivityFormatting`을 `Models.swift`에 추가한 뒤 같은 명령이 통과해야 한다.

- [ ] **3단계: A안 메뉴 막대 화면을 구현한다**

`MenuBarView`는 폭 360포인트의 세로 카드 구성으로 추적 상태, 현재 활동, 생산적·비생산적 시간 카드, 점수, 24시간 압축 타임라인, 상위 5개 활동을 표시한다. 하단에는 `일시정지/재개`, `상세 보기`, `종료`를 둔다. 색상만으로 분류하지 않고 아이콘과 텍스트를 함께 표시하며 VoiceOver 레이블을 지정한다.

- [ ] **4단계: 오늘·주간·규칙·설정 화면을 구현한다**

`DetailView`는 `NavigationSplitView`로 오늘, 주간, 분류 규칙을 전환한다. 오늘은 활동 표와 시간순 타임라인, 주간은 7개 막대와 날짜별 점수, 규칙은 검색 가능한 목록과 세 분류 Picker를 제공한다. `SettingsView`는 실제 로그인 항목 상태, 브라우저 권한 제한 안내, 추적 상태, 전체 기록 삭제 확인 대화상자를 제공한다. 규칙 저장과 전체 삭제 후 `AppModel.refreshStatistics()`를 호출한다.

실행: `swift test && swift build && bash scripts/build-app.sh`

예상: 테스트와 빌드가 통과하고 앱 번들이 생성된다.

- [ ] **5단계: 화면을 커밋한다**

```bash
git add Sources/TimeManagerCore/Models.swift Sources/TimeManagerApp Tests/TimeManagerCoreTests/AppPresentationTests.swift
git commit -m "feat: add daily weekly and rule management UI"
```

---

### Task 9: 로그인 자동 실행, 권한 안내, 전체 삭제

**파일:**
- 생성: `Sources/TimeManagerApp/LoginItemManager.swift`
- 수정: `Sources/TimeManagerApp/AppModel.swift`
- 수정: `Sources/TimeManagerApp/SettingsView.swift`
- 생성: `Tests/TimeManagerCoreTests/PrivacyContractTests.swift`
- 수정: `scripts/build-app.sh`
- 생성: `scripts/run-app.sh`

**인터페이스:**
- 제공: `LoginItemManaging.status`, `setEnabled(_:)`
- 제공: `AppModel.deleteAllActivity()`, `requestBrowserAccess()`

- [ ] **1단계: 개인정보 계약 테스트를 작성한다**

```swift
import XCTest
@testable import TimeManagerCore

final class PrivacyContractTests: XCTestCase {
    func testPersistedIdentityContainsDomainButNoURLFields() {
        let labels = Mirror(reflecting: ActivityIdentity(appBundleID: "a", appName: "b", domain: "youtube.com")).children.compactMap(\.label)
        XCTAssertEqual(Set(labels), Set(["appBundleID", "appName", "domain"]))
        XCTAssertFalse(labels.contains("url"))
        XCTAssertFalse(labels.contains("title"))
    }
}
```

- [ ] **2단계: 로그인 항목 관리자를 구현한다**

`LoginItemManager`는 `SMAppService.mainApp.status`를 읽고 `register()`/`unregister()`를 호출한다. 이미 원하는 상태이면 성공으로 처리하고, 오류는 설정 화면에 한국어 설명과 시스템 설정 열기 버튼으로 표시한다. 첫 정상 실행에서 아직 선택 기록이 없으면 기본값을 활성화로 제안하되 사용자가 거부하면 반복 요청하지 않는다.

- [ ] **3단계: 권한 재시도와 확인 후 전체 삭제를 연결한다**

Safari와 Chrome 각각의 무해한 현재 URL 요청으로 자동화 권한을 유발하되 결과 URL을 보관하지 않는다. 전체 삭제는 `모든 활동 기록을 삭제할까요? 분류 규칙은 유지됩니다.` 확인 뒤 `ActivityStore.deleteAllActivity()`를 호출한다. 추적을 잠시 멈추고 열린 구간을 닫은 후 삭제하며, 완료 뒤 추적을 재개한다.

- [ ] **4단계: 실행 스크립트와 회귀 검증을 완료한다**

`scripts/run-app.sh`는 `set -euo pipefail`, 빌드 스크립트 호출, 기존 `com.neo.timemanager` 프로세스 정상 종료, `open .build/app/TimeManager.app` 순서로 동작한다. 강제 종료는 5초 안에 정상 종료하지 않을 때만 수행한다.

실행: `swift test && bash scripts/build-app.sh && bash Tests/PackagingTests/test_bundle.sh`

예상: 모든 테스트와 번들 검사가 통과한다.

- [ ] **5단계: 권한과 로그인 동작을 커밋한다**

```bash
git add Sources scripts Tests
git commit -m "feat: finish local privacy and startup controls"
```

---

### Task 10: 실제 앱 흐름과 성능 인수 검증

**파일:**
- 생성: `docs/manual-acceptance.md`
- 생성: `README.md`

**인터페이스:**
- 소비: `.build/app/TimeManager.app`
- 제공: 누구나 반복할 수 있는 설치·권한·기능·성능 검증 기록

- [ ] **1단계: 전체 자동 검증을 깨끗한 빌드에서 실행한다**

실행: `swift package clean && swift test && bash scripts/build-app.sh && bash Tests/PackagingTests/test_bundle.sh`

예상: 0이 아닌 경고 없는 종료 코드와 `bundle smoke test passed`를 확인한다. 실패가 있으면 이 작업을 진행하지 않고 실패한 구현 작업으로 돌아간다.

- [ ] **2단계: 실제 사용자 흐름을 검증한다**

`docs/manual-acceptance.md`에 실행 날짜, macOS 버전, 빌드 커밋, 각 단계의 통과 여부를 기록한다. `bash scripts/run-app.sh`로 실행하고 Codex 2분 → Safari YouTube 2분 → Chrome YouTube 2분 → 5분 이상 자리 비움 → 복귀 → 추적 일시정지 1분 → 재개 순서로 확인한다. 브라우저 자동화 권한을 한 번 거부해 앱 단위 폴백을 확인한 뒤 시스템 설정에서 허용해 도메인 추적을 다시 확인한다.

- [ ] **3단계: 통계와 규칙 재집계를 검증한다**

오늘 화면에서 Codex가 생산적, YouTube가 비생산적으로 표시되는지 확인한다. YouTube를 생산적으로 바꿨을 때 오늘과 주간 합계가 즉시 갱신되고, 앱 재실행 뒤에도 규칙이 유지되는지 확인한다. 전체 활동 삭제 후 규칙은 남고 오늘 통계만 비는지 확인한다.

- [ ] **4단계: 성능 기준을 측정한다**

릴리스 앱을 5분 예열한 뒤 `pid=$(pgrep -x TimeManagerApp)`로 PID를 얻는다. 30분 동안 60초마다 `ps -o %cpu=,rss= -p "$pid"`를 기록한다. 평균 CPU가 1% 미만, 모든 RSS 값이 102400KB 미만, 첫 측정과 마지막 측정 차이가 10240KB 미만인지 계산해 문서에 원시 값과 결론을 남긴다.

- [ ] **5단계: README와 검증 결과를 커밋한다**

README에는 지원 OS, 로컬 전용 개인정보 원칙, `swift test`, `bash scripts/build-app.sh`, `bash scripts/run-app.sh`, 브라우저 권한 복구, 데이터 삭제 방법을 한국어로 작성한다.

```bash
git add README.md docs/manual-acceptance.md
git commit -m "docs: add verified setup and acceptance results"
```

- [ ] **6단계: 최종 리뷰 전 상태를 확인한다**

실행: `git status --short && git log --oneline -10`

예상: 작업 트리가 깨끗하고 작업 1~10의 커밋이 순서대로 보인다. 이후 `superpowers:requesting-code-review`로 최종 리뷰를 수행하고 Critical·Important 항목을 모두 해결·재검증한다.
