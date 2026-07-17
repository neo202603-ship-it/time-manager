# Task 9 실행 보고서

## 결과

- `LoginItemManaging`과 `LoginItemManager`를 추가해 `SMAppService.mainApp.status`를 실제 상태로 표시하고, 동일 상태 요청은 등록/해제 호출 없이 성공 처리한다.
- 첫 실행 자동 실행 제안의 선택을 `UserDefaults`에 기록한다. 거절도 명시적으로 저장해 다시 묻지 않는다.
- 브라우저 권한 재시도는 Safari와 Chrome의 현재 URL AppleScript를 각각 실행하되 결과 descriptor를 즉시 폐기한다. URL과 원시 오류는 모델, 로그, 화면에 전달하지 않는다.
- 로그인 항목/자동화 오류는 민감한 원시 경로 없이 한국어 고정 문구와 해당 시스템 설정 링크로 안내한다.
- 전체 삭제는 기존 `AppModel.deleteAllActivity()` 안전 흐름(추적 상태 확인, pause/flush, 삭제, 통계 갱신, 조건부 resume)을 그대로 사용한다.
- `scripts/run-app.sh`는 빌드 후 기존 앱에 TERM을 보내고 최대 5초 기다린 다음, 남은 프로세스에만 KILL을 보내고 앱을 연다.

## RED

1. 개인정보 계약 테스트와 로그인/브라우저 모델 테스트를 먼저 추가했다.
2. Xcode 도구체인으로 재실행했을 때 `LoginItemManaging`, `LoginItemPreferenceStoring`, `BrowserAccessRequesting`, 새 `AppModel` API가 없어 컴파일 실패하는 것을 확인했다.
3. 첫 실행에서 기본 Command Line Tools는 SDK/컴파일러 불일치와 홈 모듈 캐시 권한 오류가 발생해, 검증 명령과 빌드 스크립트를 Xcode + `/tmp` 캐시로 고정했다.

## GREEN

- focused: 개인정보/로그인/브라우저 테스트 5개 통과.
- full: XCTest 70개, 실패 0개.
- release build: `bash scripts/build-app.sh` 통과.
- bundle smoke: `bash Tests/PackagingTests/test_bundle.sh` 통과.
- scripts: `bash -n scripts/run-app.sh scripts/build-app.sh` 통과.
- signing/privacy: `codesign --verify --deep --strict` 통과, 번들의 `NSAppleEventsUsageDescription`과 automation entitlement `true` 확인.

## 변경 파일

- `Sources/TimeManagerApp/LoginItemManager.swift`
- `Sources/TimeManagerApp/AppModel.swift`
- `Sources/TimeManagerApp/SettingsView.swift`
- `Sources/TimeManagerApp/MenuBarView.swift`
- `Tests/TimeManagerCoreTests/PrivacyContractTests.swift`
- `Tests/TimeManagerAppTests/AppModelTests.swift`
- `scripts/build-app.sh`
- `scripts/run-app.sh`

## 자체 검토

- 시스템 서비스는 `LoginItemManaging`, `MainAppServiceProviding`, `BrowserAccessRequesting`, `LoginItemPreferenceStoring` 경계 뒤에 두었다.
- XCTest는 가짜 구현만 사용하므로 실제 로그인 항목 등록이나 자동화 권한 요청을 발생시키지 않는다.
- `SMAppService`와 AppleScript 오류의 `localizedDescription`을 UI에 노출하지 않는다.
- AppleScript 반환값에 `.stringValue`를 호출하지 않고 즉시 `_ =`로 폐기한다.
- 삭제 로직을 복제하지 않고 기존 안전 삭제 메서드에 화면 확인만 연결했다.
- 실행 스크립트는 5초 대기 후 재조회한 PID가 있을 때만 KILL을 수행한다.

## 남은 우려

- 의도적으로 실제 로그인 항목 등록과 macOS 자동화 프롬프트는 자동 테스트하지 않았다. 서명된 앱에서의 최종 수동 확인은 사용자 선택과 OS 권한 상태를 변경하므로 제외했다.
- 환경의 SwiftPM은 사용자 홈 캐시 접근 경고와 `sqlite3.pc` 탐색 경고를 출력하지만, Xcode 도구체인 빌드와 전체 테스트 결과에는 영향을 주지 않았다.

## 리뷰 수정: PID 경합, MainActor 비차단, 첫 실행 선택

### RED

- `Tests/PackagingTests/test_run_app.sh`를 먼저 추가했다. TERM 대상 PID가 `pgrep` 직후 사라져 fake `kill -TERM`이 1을 반환하는 경우 기존 `set -e` 스크립트가 `open` 전에 종료되는 것을 확인했다.
- 차단형 fake AppleScript executor, 로그인 항목 초기 활성화, 상태 매핑/멱등성, UserDefaults 재생성 테스트를 먼저 추가했다. `AppleScriptExecuting` 및 executor 주입 초기화가 없어 focused 빌드가 컴파일 실패하는 것을 확인했다.

### GREEN

- TERM/KILL은 예상 가능한 PID 소멸 오류를 허용하고 매번 `pgrep`로 생존 PID를 다시 확인한다. 셸 회귀 테스트에서 TERM 대상 소멸 후에도 `open` 호출, KILL은 최종 생존 PID `202`만 대상으로 함을 확인했다.
- `BrowserAccessRequesting`의 MainActor 격리를 제거하고 `SerialAppleScriptExecutor` 전용 직렬 DispatchQueue에서 AppleScript를 실행한다. 반환 descriptor와 오류 dictionary는 즉시 폐기하며 기록하거나 전달하지 않는다.
- 차단형 executor 테스트에서 첫 실행이 대기 중이어도 MainActor probe가 실행되고, Safari와 Chrome 두 번째 실행을 해제하기 전에는 요청이 완료되지 않음을 확인했다.
- 첫 관찰 상태가 `.enabled`이고 선택 기록이 없으면 암묵적 수락 `true`를 저장한다. 이후 외부에서 비활성화된 상태로 모델을 재생성해도 첫 실행 제안을 다시 표시하지 않는 테스트가 통과했다.
- `LoginItemManager`의 enabled/requiresApproval/notFound/notRegistered 매핑, 이미 활성/비활성인 경우 register/unregister 생략, UserDefaults store 재생성 후 `false` 유지 테스트가 통과했다.

### 최종 검증

- focused Swift: 5개 테스트, 실패 0.
- shell regression: `run-app race regression passed`.
- full XCTest: 75개 테스트, 실패 0.
- release build 및 bundle smoke 통과.
- `bash -n`으로 build/run/shell regression 스크립트 문법 통과.
- `codesign --verify --deep --strict` 및 `git diff --check` 통과.

### 리뷰 후 자체 검토

- 테스트의 fake kill 경로만 `TIME_MANAGER_KILL_COMMAND`로 주입하며 실제 기본값은 shell `kill`이다.
- TERM/KILL의 경합 오류만 무시하고 빌드 실패와 최종 `open` 실패는 계속 `set -e`로 전파한다.
- AppleScript 명령은 Safari/Chrome 순서로 직렬 실행되어 권한 귀속이 각 bundle ID에 유지된다.
- 비동기 실행기는 URL 문자열이나 `NSDictionary` 내용을 외부로 반환하지 않으며 로그 호출도 없다.
- 실제 자동화 승인이나 로그인 항목 변경은 테스트에서 수행하지 않았다.

## 리뷰 수정: 공식 Apple Event 권한 API

### RED

- 주입형 permission checker와 executor를 요구하도록 브라우저 테스트를 먼저 변경했다.
- `AutomationPermissionChecking`, `AutomationPermissionExecuting`, `AutomationPermissionStatus`, `AppleEventBrowserAccessRequester`가 없어 focused 빌드가 컴파일 실패하는 것을 확인했다.
- `noErr`, `errAEEventNotPermitted`, `procNotFound`의 `OSStatus` 타입 경계도 테스트 컴파일에서 확인했다.

### GREEN

- 권한 재시도 구현에서 `NSAppleScript` 생성과 실행을 완전히 제거했다.
- `NSAppleEventDescriptor(bundleIdentifier:)` 대상과 `AEDeterminePermissionToAutomateTarget`의 `kAECoreSuite`/`kAEGetData`, `askUserIfNeeded: true`만 사용한다. URL Apple Event를 생성하거나 전송하지 않는다.
- 공식 API 호출은 `SerialAutomationPermissionExecutor`의 전용 직렬 DispatchQueue에서 실행해 MainActor를 차단하지 않는다.
- checker가 반환한 상태는 `.allowed`, `.denied`, `.targetUnavailable`, `.failed`로 즉시 축약하며 원시 응답 데이터는 없다.
- 주입형 checker 테스트에서 `noErr`, `errAEEventNotPermitted`, `procNotFound` 매핑을 검증했다.
- 차단형 executor 테스트는 Safari 후 Chrome 직렬 순서, MainActor 응답성, 두 대상 완료 전 요청 미완료를 계속 검증한다.

### 최종 검증

- focused: LoginItem/AppModel 관련 8개 테스트, 실패 0.
- full XCTest: 76개 테스트, 실패 0.
- release build, bundle smoke, run-app shell regression, `bash -n`, codesign, `git diff --check` 모두 통과.
- `LoginItemManager.swift`에서 `NSAppleScript`, current/active tab, URL 요청 문자열 부재 검사가 통과했다.

### 리뷰 후 자체 검토

- TCC 요청 주체는 별도 프로세스가 아니라 현재 앱이며, dedicated queue는 동일 프로세스 내 실행 컨텍스트만 분리한다.
- 대상 descriptor에는 Safari/Chrome bundle ID만 전달한다.
- 권한 preflight는 실제 탭 URL, descriptor 결과, 브라우저 제목을 읽거나 저장하거나 로그로 남기지 않는다.
- 기존 `SystemProviders.swift`의 실제 도메인 추적 구현과 권한 재시도 구현은 분리되어 있으며, 이번 수정은 권한 재시도 경로에서만 `NSAppleScript`를 제거했다.
