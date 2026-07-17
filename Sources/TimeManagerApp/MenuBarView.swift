import AppKit
import SwiftUI
import TimeManagerCore

struct MenuBarView: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.onboardingCompleted { dashboard }
            else { PrivacyOnboardingView(model: model) }
        }
    }

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.terminationWarning != nil {
                terminationWarningBanner
            }
            trackingHeader
            currentActivityCard

            HStack(spacing: 10) {
                MetricCard(
                    title: "생산적",
                    value: ActivityFormatting.duration(model.today.productiveSeconds),
                    category: .productive
                )
                MetricCard(
                    title: "비생산적",
                    value: ActivityFormatting.duration(model.today.unproductiveSeconds),
                    category: .unproductive
                )
            }

            scoreRow
            CompactTimeline(buckets: model.today.timelineBuckets)
            topActivities
            Divider()
            actionRow
        }
        .padding(16)
        .frame(width: 360)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("로그인할 때 시간관리를 자동으로 실행할까요?", isPresented: suggestionBinding) {
            Button("자동 실행 사용") { model.recordLoginItemSuggestionChoice(enabled: true) }
            Button("사용 안 함", role: .cancel) { model.recordLoginItemSuggestionChoice(enabled: false) }
        } message: {
            Text("나중에 설정에서 언제든 변경할 수 있습니다.")
        }
    }

    private var terminationWarningBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("이전 실행이 정상적으로 종료되지 않았습니다.")
                    .font(.subheadline.bold())
                Text("강제 종료, 크래시 또는 전원 중단일 수 있습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
    }

    private var suggestionBinding: Binding<Bool> {
        Binding(
            get: { model.onboardingCompleted && model.shouldSuggestLoginItem },
            set: { if !$0 && model.shouldSuggestLoginItem { model.recordLoginItemSuggestionChoice(enabled: false) } }
        )
    }

    private var trackingHeader: some View {
        HStack {
            Label(
                model.isTracking ? "추적 중" : "추적 일시정지",
                systemImage: model.isTracking ? "record.circle.fill" : "pause.circle.fill"
            )
            .font(.headline)
            .foregroundStyle(model.isTracking ? .primary : .secondary)
            Spacer()
            Text("오늘")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.isTracking ? "현재 활동 추적 중" : "현재 활동 추적 일시정지")
    }

    private var currentActivityCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("현재 활동")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(model.currentActivity?.appName ?? "활동 없음")
                .font(.title3.weight(.semibold))
                .lineLimit(1)
            if let domain = model.currentActivity?.domain {
                Text(domain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var scoreRow: some View {
        HStack {
            Label("생산성 점수", systemImage: "gauge.with.dots.needle.50percent")
                .font(.subheadline.weight(.medium))
            Spacer()
            Text(ActivityFormatting.score(model.today.productivityScore))
                .font(.title3.monospacedDigit().weight(.bold))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("생산성 점수 \(ActivityFormatting.score(model.today.productivityScore))")
    }

    private var topActivities: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("상위 활동")
                .font(.subheadline.weight(.semibold))
            if model.today.activityTotals.isEmpty {
                Text("아직 기록된 활동이 없습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(ActivityPresentation.topActivities(model.today.activityTotals), id: \.identity) { activity in
                    HStack(spacing: 7) {
                        Image(systemName: ActivityPresentation.categorySymbol(activity.category))
                            .foregroundStyle(categoryColor(activity.category))
                        Text(activity.identity.appName)
                            .lineLimit(1)
                        Spacer()
                        Text(ActivityFormatting.duration(activity.seconds))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(activity.identity.appName), \(ActivityPresentation.categoryTitle(activity.category)), \(ActivityFormatting.duration(activity.seconds))")
                }
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button(model.isTracking ? "일시정지" : "재개") {
                model.isTracking ? model.pause() : model.resume()
            }
            .keyboardShortcut(.space, modifiers: [])

            Button("상세 보기") { openWindow(id: "details") }
                .keyboardShortcut("d", modifiers: .command)

            Spacer()
            Button("종료") { model.requestQuit() }
                .keyboardShortcut("q", modifiers: .command)
        }
        .buttonStyle(.bordered)
    }
}

private struct PrivacyOnboardingView: View {
    @ObservedObject var model: AppModel
    @State private var enableLoginItem = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("개인정보 보호 안내", systemImage: "hand.raised.fill").font(.title3.bold())
            Text("시간관리는 활동 시간을 Mac 안에만 저장합니다.")
            Text("저장: 앱 이름·번들 식별자, 웹사이트 도메인, 분류, 시작·종료 시각")
            Text("저장하지 않음: 페이지 내용·제목, 전체 주소, 키 입력, 화면 캡처, 입력한 텍스트")
                .foregroundStyle(.secondary)
            Text("브라우저 권한을 허용하지 않아도 Safari·Chrome을 앱 단위로 안전하게 기록할 수 있습니다.")
                .font(.caption)
            Toggle("로그인할 때 자동 실행", isOn: $enableLoginItem)
            Button("브라우저 권한 확인 후 시작") {
                Task { await model.completeOnboarding(enableLoginItem: enableLoginItem, requestBrowserPermission: true) }
            }.buttonStyle(.borderedProminent)
            Button("권한 없이 앱 단위로 시작") {
                Task { await model.completeOnboarding(enableLoginItem: enableLoginItem, requestBrowserPermission: false) }
            }
            Text("선택은 나중에 설정에서 변경할 수 있습니다.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 390)
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let category: ActivityCategory

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: ActivityPresentation.categorySymbol(category))
                .font(.caption.weight(.medium))
                .foregroundStyle(categoryColor(category))
            Text(value)
                .font(.title3.monospacedDigit().weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) 시간 \(value)")
    }
}

private struct CompactTimeline: View {
    let buckets: [TimelineBucket]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("24시간 타임라인")
                .font(.caption.weight(.medium))
            HStack(spacing: 2) {
                ForEach(Array(buckets.enumerated()), id: \.offset) { _, bucket in
                    Rectangle()
                        .fill(color(for: bucket))
                        .frame(maxWidth: .infinity, minHeight: 13)
                        .accessibilityLabel(ActivityPresentation.timelineAccessibilityLabel(bucket))
                }
                if buckets.isEmpty {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.15))
                        .frame(maxWidth: .infinity, minHeight: 13)
                        .accessibilityLabel("기록된 시간대 없음")
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack {
                Text("자정")
                Spacer()
                Text("정오")
                Spacer()
                Text("자정")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func color(for bucket: TimelineBucket) -> Color {
        let values: [(ActivityCategory, TimeInterval)] = [
            (.productive, bucket.productiveSeconds),
            (.unproductive, bucket.unproductiveSeconds),
            (.neutral, bucket.neutralSeconds)
        ]
        guard let largest = values.max(by: { $0.1 < $1.1 }), largest.1 > 0 else {
            return .secondary.opacity(0.15)
        }
        return categoryColor(largest.0)
    }
}

func categoryColor(_ category: ActivityCategory) -> Color {
    switch category {
    case .productive: .green
    case .unproductive: .orange
    case .neutral: .secondary
    }
}
