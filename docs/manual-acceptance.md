# 실제 앱 인수 검증 기록

## 실행 정보

| 항목 | 값 |
| --- | --- |
| 실행 날짜 | 2026-07-17 (KST) |
| macOS | 26.5.2 (빌드 25F84) |
| 빌드 커밋 | `a9a6b7d207a4227f5d0f2fb8855415a65427cda5` |
| 앱 번들 | `.build/app/TimeManager.app` |
| 종합 상태 | **DONE_WITH_CONCERNS** — 자동 검증·앱 실행·성능은 통과, 사용자 상호작용 수동 흐름은 미검증 |

상태 표기: `PASS`는 이번 검증에서 직접 관찰한 결과, `BLOCKED`는 사용자 상호작용 또는 권한 변경이 필요해 관찰하지 못한 결과를 뜻한다. 자동화 테스트가 대신 통과했더라도 수동 항목을 `PASS`로 간주하지 않는다.

## 1. 깨끗한 자동 검증

상태: **PASS**

2026-07-17 12:16 KST에 Xcode toolchain, `/tmp` 모듈 및 SwiftPM 캐시, `--disable-sandbox`를 사용해 다음을 연속 실행했다.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export CLANG_MODULE_CACHE_PATH=/tmp/time-manager-clang-module-cache
swift package --disable-sandbox --cache-path /tmp/time-manager-spm-cache --scratch-path .build clean
swift test --disable-sandbox --cache-path /tmp/time-manager-spm-cache --scratch-path .build
bash scripts/build-app.sh
bash Tests/PackagingTests/test_bundle.sh
```

확인 결과:

- XCTest 76개 실행, 실패 0개, 예상 밖 실패 0개
- 릴리스 빌드 종료 코드 0
- 임시 서명된 `.build/app/TimeManager.app` 생성
- `bundle smoke test passed`
- SwiftPM 사용자 설정 디렉터리 접근, `pkg-config`, `sqlite3.pc` 관련 경고가 출력됐지만 컴파일, 링크, 테스트 및 번들 검증은 완료됨

## 2. 실제 앱 실행

| 확인 항목 | 상태 | 관찰 근거 |
| --- | --- | --- |
| `bash scripts/run-app.sh`로 릴리스 앱 실행 | PASS | 샌드박스 밖 재시도 종료 코드 0 |
| 실제 프로세스 유지 | PASS | PID `87622`, 실행 10초 시점 CPU `0.0%`, RSS `10368KB` |
| 로컬 SQLite 생성 | PASS | `~/Library/Application Support/TimeManager/activity.sqlite3`, 24,576바이트 |
| Codex 사용 2분 | BLOCKED | 화면 전환과 메뉴 막대 UI를 사용자가 직접 확인해야 하며 이번 실행에서는 관찰하지 않음 |
| Safari YouTube 2분 | BLOCKED | 브라우저 탭을 열거나 기존 브라우저 상태를 변경하지 않음 |
| Chrome YouTube 2분 | BLOCKED | 브라우저 탭을 열거나 기존 브라우저 상태를 변경하지 않음 |
| 5분 이상 자리 비움 후 복귀 | BLOCKED | 물리적 입력 부재와 복귀를 자동으로 가장하지 않음 |
| 추적 일시정지 1분 후 재개 | BLOCKED | 메뉴 막대 UI의 사용자 조작을 관찰하지 않음 |
| 자동화 권한 거부 시 앱 단위 폴백 | BLOCKED | TCC 권한을 재설정하거나 거부 상태로 변경하지 않음 |
| 시스템 설정 허용 후 도메인 추적 | BLOCKED | TCC 권한 변경에는 명시적 사용자 상호작용이 필요함 |

첫 샌드박스 실행은 `pgrep: Cannot get process list`와 LaunchServices `kLSNoExecutableErr`로 실패했다. 동일 스크립트를 macOS GUI 및 프로세스 서비스 접근이 가능한 환경에서 다시 실행하자 종료 코드 0으로 실행됐고 위 PID를 확인했다.

## 3. 통계와 규칙 재집계

| 확인 항목 | 상태 | 이유 |
| --- | --- | --- |
| 오늘 화면에서 Codex가 생산적으로 표시 | BLOCKED | 메뉴 막대/상세 화면을 직접 확인하지 않음 |
| YouTube가 비생산적으로 표시 | BLOCKED | Safari/Chrome YouTube 흐름을 수행하지 않음 |
| YouTube를 생산적으로 변경하면 오늘·주간 즉시 갱신 | BLOCKED | 사용자 규칙과 실제 사용자 데이터에 변경을 가하지 않음 |
| 재실행 후 사용자 규칙 유지 | BLOCKED | 사용자 규칙을 만들지 않았으므로 재실행 지속성을 수동 확인할 수 없음 |
| 전체 활동 삭제 후 규칙 유지, 오늘 통계 비움 | BLOCKED | 복구 불가능한 실제 활동 삭제를 수행하지 않음 |

관련 자동화 회귀 테스트는 통과했지만 위 표는 실제 UI 수동 검증 결과만을 기록한다. 이번 실행 당시 SQLite에는 저장 완료된 활동 0개와 사용자 분류 규칙 0개가 있었으며, 진행 중인 열린 구간은 앱이 전환·일시정지·종료되기 전까지 저장되지 않는 구조다.

## 4. 성능 측정

상태: **PASS**

- 대상 PID: `33898` (`pid=$(pgrep -x TimeManagerApp)`)
- RUN_START: 2026-07-17 12:58:45 KST
- 5분 예열 완료: 2026-07-17 13:03:45 KST — 정확히 300초
- 표본 1: 2026-07-17 13:03:45 KST — 예열 완료와 같은 시각에 즉시 측정
- 표본 30 / RUN_END: 2026-07-17 13:32:47 KST / 2026-07-17 13:32:47 KST
- 방법: 표본 1은 예열 경계에서 즉시 기록하고, 표본 2–30은 각각 `sleep 60` 뒤 기록
- 검증: 매 반복에서 `pgrep -x TimeManagerApp` 결과가 초기 PID와 같은지 확인하고 빈 `ps` 결과를 실패 처리
- 기준: 평균 CPU `< 1%`, 모든 RSS `< 102400KB`, 마지막 RSS와 첫 RSS의 차이 `< 10240KB`

### 실제 실행한 측정 루프

```bash
#!/usr/bin/env bash
set -euo pipefail

log=/tmp/time-manager-perf-rerun.csv
: > "$log"

run_start=$(date '+%Y-%m-%d %H:%M:%S %Z')
printf 'RUN_START,%s\n' "$run_start" | tee -a "$log"

pid=$(pgrep -x TimeManagerApp)
if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
  printf 'PID_ACQUISITION_FAILED,%s\n' "$pid" | tee -a "$log"
  exit 2
fi
printf 'EXPECTED_PID,%s\n' "$pid" | tee -a "$log"

sleep 300
printf 'WARMUP_DONE,%s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" | tee -a "$log"

for sample in $(seq 1 30); do
  if (( sample > 1 )); then
    sleep 60
  fi

  set +e
  current_pid=$(pgrep -x TimeManagerApp)
  pgrep_status=$?
  set -e
  if (( pgrep_status != 0 )) || [[ "$current_pid" != "$pid" ]]; then
    printf 'PID_CHANGED_OR_MISSING,%02d,%s,expected=%s,actual=%s,status=%s\n' \
      "$sample" "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$pid" "$current_pid" "$pgrep_status" | tee -a "$log"
    exit 3
  fi

  metrics=$(ps -o %cpu=,rss= -p "$pid" | awk 'NF {print $1 "," $2}')
  if [[ -z "$metrics" ]]; then
    printf 'PS_EMPTY,%02d,%s,%s\n' \
      "$sample" "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$pid" | tee -a "$log"
    exit 4
  fi

  printf '%02d,%s,%s,%s\n' \
    "$sample" "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$pid" "$metrics" | tee -a "$log"
done

printf 'RUN_END,%s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')" | tee -a "$log"
```

### 원시 표본

아래 행은 `/tmp/time-manager-perf-rerun.csv`에서 자동 생성했으며 시각과 값을 수동 보정하지 않았다.

| # | 시각 (KST) | PID | CPU (%) | RSS (KB) |
| ---: | --- | ---: | ---: | ---: |
| 01 | 2026-07-17 13:03:45 KST | 33898 | 0.0 | 74640 |
| 02 | 2026-07-17 13:04:45 KST | 33898 | 0.0 | 74640 |
| 03 | 2026-07-17 13:05:45 KST | 33898 | 0.0 | 74640 |
| 04 | 2026-07-17 13:06:45 KST | 33898 | 0.0 | 74640 |
| 05 | 2026-07-17 13:07:45 KST | 33898 | 0.0 | 74640 |
| 06 | 2026-07-17 13:08:45 KST | 33898 | 0.0 | 74640 |
| 07 | 2026-07-17 13:09:45 KST | 33898 | 0.0 | 74640 |
| 08 | 2026-07-17 13:10:45 KST | 33898 | 0.0 | 74640 |
| 09 | 2026-07-17 13:11:45 KST | 33898 | 0.0 | 74640 |
| 10 | 2026-07-17 13:12:45 KST | 33898 | 0.0 | 74640 |
| 11 | 2026-07-17 13:13:46 KST | 33898 | 0.0 | 74640 |
| 12 | 2026-07-17 13:14:46 KST | 33898 | 0.0 | 74640 |
| 13 | 2026-07-17 13:15:46 KST | 33898 | 0.0 | 74640 |
| 14 | 2026-07-17 13:16:46 KST | 33898 | 0.0 | 74640 |
| 15 | 2026-07-17 13:17:46 KST | 33898 | 0.0 | 74640 |
| 16 | 2026-07-17 13:18:46 KST | 33898 | 0.0 | 74640 |
| 17 | 2026-07-17 13:19:46 KST | 33898 | 0.0 | 74640 |
| 18 | 2026-07-17 13:20:46 KST | 33898 | 0.0 | 74640 |
| 19 | 2026-07-17 13:21:46 KST | 33898 | 0.0 | 74640 |
| 20 | 2026-07-17 13:22:46 KST | 33898 | 0.0 | 74640 |
| 21 | 2026-07-17 13:23:46 KST | 33898 | 0.0 | 74640 |
| 22 | 2026-07-17 13:24:46 KST | 33898 | 0.1 | 74640 |
| 23 | 2026-07-17 13:25:46 KST | 33898 | 0.0 | 74640 |
| 24 | 2026-07-17 13:26:46 KST | 33898 | 0.0 | 74672 |
| 25 | 2026-07-17 13:27:46 KST | 33898 | 0.1 | 74672 |
| 26 | 2026-07-17 13:28:46 KST | 33898 | 0.0 | 74672 |
| 27 | 2026-07-17 13:29:46 KST | 33898 | 0.0 | 74672 |
| 28 | 2026-07-17 13:30:46 KST | 33898 | 0.0 | 74672 |
| 29 | 2026-07-17 13:31:46 KST | 33898 | 0.0 | 74672 |
| 30 | 2026-07-17 13:32:47 KST | 33898 | 0.1 | 74672 |

### 실제 실행한 계산 명령

```bash
awk -F, '
/^[0-9][0-9],/ {
  cpu = $4 + 0
  rss = $5 + 0
  if (n == 0) {
    expected_pid = $3
    first_rss = rss
    min_rss = rss
    max_rss = rss
    max_cpu = cpu
  }
  if ($3 != expected_pid) pid_mismatch = 1
  sum_cpu += cpu
  sum_rss += rss
  if (cpu > max_cpu) max_cpu = cpu
  if (rss < min_rss) min_rss = rss
  if (rss > max_rss) max_rss = rss
  last_rss = rss
  n++
}
END {
  growth = last_rss - first_rss
  printf "samples=%d pid=%s avg_cpu=%.4f max_cpu=%.1f avg_rss=%.1f min_rss=%d max_rss=%d first_rss=%d last_rss=%d growth=%d pid_mismatch=%d\n", n, expected_pid, sum_cpu / n, max_cpu, sum_rss / n, min_rss, max_rss, first_rss, last_rss, growth, pid_mismatch
  exit !(n == 30 && !pid_mismatch && sum_cpu / n < 1 && max_rss < 102400 && growth < 10240)
}' /tmp/time-manager-perf-rerun.csv
```

출력:

```text
samples=30 pid=33898 avg_cpu=0.0100 max_cpu=0.1 avg_rss=74647.5 min_rss=74640 max_rss=74672 first_rss=74640 last_rss=74672 growth=32 pid_mismatch=0
```

### 계산 결과

| 지표 | 결과 | 기준 | 판정 |
| --- | ---: | ---: | --- |
| 표본 수 | 30개 | 30개 | PASS |
| PID 불일치 | 0개 | 0개 | PASS |
| 평균 CPU | 0.0100% | < 1% | PASS |
| 최대 CPU | 0.1% | 참고 | PASS |
| 평균 RSS | 74647.5KB | 참고 | PASS |
| 최소 RSS | 74640KB | 참고 | PASS |
| 최대 RSS | 74672KB | < 102400KB | PASS |
| 첫 RSS | 74640KB | 참고 | PASS |
| 마지막 RSS | 74672KB | 참고 | PASS |
| RSS 증가량 | 32KB | < 10240KB | PASS |

30개 표본 모두 PID `33898`에서 수집됐고 프로세스 누락·변경이나 빈 `ps` 결과는 없었다. 측정 구간은 2026-07-17 13:03:45 KST–2026-07-17 13:32:47 KST이며, 표본 1 이후 표본 30까지 실제 경과 시간은 1742초다.

## 5. 남은 사용자 인수 절차

위 `BLOCKED` 항목은 실제 사용자 세션에서 다음 순서로 수행해야 한다.

1. Codex 2분 → Safari YouTube 2분 → Chrome YouTube 2분을 사용하고 현재 활동과 도메인을 확인한다.
2. 입력 없이 5분 이상 기다린 뒤 복귀해 유휴 시간이 활동 통계에 더해지지 않았는지 확인한다.
3. 추적을 1분 일시정지하고 재개해 일시정지 구간이 기록되지 않았는지 확인한다.
4. 자동화 권한을 거부한 상태에서 앱 단위 폴백을 확인하고, 시스템 설정에서 허용한 뒤 도메인 추적 복구를 확인한다.
5. YouTube 규칙을 생산적으로 바꾸고 오늘·주간 합계의 즉시 변경과 재실행 후 지속성을 확인한다.
6. 보존할 활동 데이터가 없는 테스트 계정에서만 전체 활동 기록 삭제를 확인한다. 규칙은 남고 오늘 통계는 비어야 한다.
