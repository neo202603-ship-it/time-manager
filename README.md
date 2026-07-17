# 시간관리

시간관리는 현재 사용 중인 macOS 앱과 지원 브라우저의 도메인별 사용 시간을 기록하고, 오늘과 최근 7일의 생산성 통계를 보여 주는 메뉴 막대 앱입니다.

## 지원 환경

- macOS 14 Sonoma 이상
- Apple Silicon 또는 해당 Swift/Xcode 도구 체인에서 빌드 가능한 macOS 환경
- 전체 빌드에는 Xcode가 필요합니다. 이 저장소의 스크립트는 기본적으로 `/Applications/Xcode.app/Contents/Developer`를 사용합니다.

다른 위치의 Xcode를 사용할 때는 먼저 `DEVELOPER_DIR`를 지정하세요.

```bash
export DEVELOPER_DIR="/원하는/Xcode.app/Contents/Developer"
```

## 개인정보 보호

- 활동 기록과 사용자 분류 규칙은 이 Mac의 `~/Library/Application Support/TimeManager/activity.sqlite3`에만 저장됩니다.
- 브라우저에서는 전체 URL, 검색어, 경로, 페이지 제목을 저장하지 않고 정규화된 도메인만 기록합니다.
- 앱에는 계정, 동기화, 분석 전송 또는 서버 업로드 기능이 없습니다.
- 브라우저 자동화 권한이 없으면 추적을 중단하지 않고 Safari 또는 Chrome 앱 단위 기록으로 전환합니다.

### 앱 종료 진단

- 앱은 이전 실행이 비정상적으로 종료된 것으로 추론되면 메뉴 막대에 안내 배너를 표시하고, 설정에서 최근 종료 기록을 보여 줍니다. 이 결과는 운영체제가 제공한 확정 원인이 아니라 이전 세션에 정상 종료 기록이 없다는 사실로부터 추론한 값입니다.
- 종료 진단 JSONL 파일은 이 Mac의 `~/Library/Application Support/TimeManager/diagnostics/session-termination.jsonl`에만 저장되며 서버로 업로드되지 않습니다.
- JSONL에는 세션 ID(`id`), 시작 시각(`startedAt`), 종료 시각(`endedAt`), 종료 사유(`terminationReason`), 앱 버전(`appVersion`), 빌드 버전(`buildVersion`)만 기록합니다. 앱 이름, 도메인, URL, 파일 경로, 페이지 제목, 검색어와 입력 내용은 기록하지 않습니다.
- 종료 진단은 최대 30일, 최대 100개까지만 보관하며 두 한도 중 먼저 도달한 기준에 따라 오래된 기록을 삭제합니다.

## 빌드와 테스트

저장소 루트에서 실행하세요.

```bash
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/time-manager-clang-module-cache}"

swift test \
  --disable-sandbox \
  --cache-path /tmp/time-manager-spm-cache \
  --scratch-path .build

bash scripts/build-app.sh
bash Tests/PackagingTests/test_bundle.sh
```

릴리스 앱 번들은 `.build/app/TimeManager.app`에 생성됩니다.

## 실행

```bash
bash scripts/run-app.sh
```

스크립트는 릴리스 앱을 다시 빌드하고 이미 실행 중인 동일 번들을 종료한 뒤 새 번들을 엽니다. 실행 후 메뉴 막대의 시간관리 아이콘에서 추적 상태, 현재 활동, 오늘 통계를 확인할 수 있습니다.

## 브라우저 권한 복구

Safari와 Chrome의 도메인을 읽으려면 macOS 자동화 권한이 필요합니다. 권한을 거부했거나 도메인 대신 앱 단위로 기록된다면 다음 순서로 복구하세요.

1. 시간관리의 `설정`을 엽니다.
2. `추적`에서 `자동화 시스템 설정 열기`를 선택합니다.
3. `개인정보 보호 및 보안 > 자동화`에서 시간관리가 Safari와 Google Chrome을 제어하도록 허용합니다.
4. 시간관리로 돌아와 `브라우저 권한 다시 확인`을 선택합니다.
5. 메뉴 막대의 현재 활동에 도메인만 표시되는지 확인합니다.

권한이 계속 제한되면 시간관리와 대상 브라우저를 종료했다가 다시 실행한 뒤 4단계를 반복하세요. 앱은 전체 URL이 아니라 도메인만 보관합니다.

## 활동 기록 삭제

1. 시간관리의 `설정`을 엽니다.
2. `데이터 > 전체 활동 기록 삭제`를 선택합니다.
3. 확인 창에서 `전체 기록 삭제`를 선택합니다.

삭제한 활동 기록은 복구할 수 없습니다. 사용자 분류 규칙은 유지되며, 추적 중이었다면 삭제 후 추적을 재개합니다. 분류 규칙은 상세 보기의 `분류 규칙`에서 각각 변경할 수 있습니다.
