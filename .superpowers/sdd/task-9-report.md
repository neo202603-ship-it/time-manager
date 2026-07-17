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
