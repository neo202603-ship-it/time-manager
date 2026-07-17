import SwiftUI
import TimeManagerCore

struct DetailView: View {
    enum Section: String, CaseIterable, Identifiable {
        case today = "오늘"
        case week = "주간"
        case rules = "분류 규칙"

        var id: Self { self }
        var symbol: String {
            switch self {
            case .today: "clock"
            case .week: "calendar"
            case .rules: "slider.horizontal.3"
            }
        }
    }

    @ObservedObject var model: AppModel
    @State private var selection: Section? = .today

    var body: some View {
        NavigationSplitView {
            List(Section.allCases, selection: $selection) { section in
                Label(section.rawValue, systemImage: section.symbol)
                    .tag(section)
            }
            .navigationTitle("시간관리")
            .navigationSplitViewColumnWidth(min: 150, ideal: 180)
        } detail: {
            switch selection ?? .today {
            case .today: TodayDetailView(summary: model.today)
            case .week: WeekDetailView(summaries: model.week)
            case .rules: RulesDetailView(model: model)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }
}

private struct TodayDetailView: View {
    let summary: DailySummary

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    SummaryTile(title: "생산적", seconds: summary.productiveSeconds, category: .productive)
                    SummaryTile(title: "비생산적", seconds: summary.unproductiveSeconds, category: .unproductive)
                    VStack(alignment: .leading) {
                        Text("생산성 점수").font(.caption).foregroundStyle(.secondary)
                        Text(ActivityFormatting.score(summary.productivityScore))
                            .font(.title2.monospacedDigit().weight(.bold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }

                Text("시간순 타임라인").font(.title3.weight(.semibold))
                TimelineList(buckets: summary.timelineBuckets)

                Text("활동별 사용 시간").font(.title3.weight(.semibold))
                VStack(spacing: 0) {
                    ForEach(summary.activityTotals, id: \.identity) { activity in
                        HStack {
                            Label(activity.identity.appName, systemImage: ActivityPresentation.categorySymbol(activity.category))
                                .foregroundStyle(categoryColor(activity.category))
                            if let domain = activity.identity.domain {
                                Text(domain).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(ActivityPresentation.categoryTitle(activity.category)).foregroundStyle(.secondary)
                            Text(ActivityFormatting.duration(activity.seconds)).monospacedDigit()
                        }
                        .padding(.vertical, 8)
                        .accessibilityElement(children: .combine)
                        Divider()
                    }
                    if summary.activityTotals.isEmpty {
                        ContentUnavailableView("활동 기록 없음", systemImage: "clock.badge.questionmark", description: Text("추적을 시작하면 활동이 여기에 표시됩니다."))
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("오늘")
    }
}

private struct SummaryTile: View {
    let title: String
    let seconds: TimeInterval
    let category: ActivityCategory

    var body: some View {
        VStack(alignment: .leading) {
            Label(title, systemImage: ActivityPresentation.categorySymbol(category))
                .font(.caption)
                .foregroundStyle(categoryColor(category))
            Text(ActivityFormatting.duration(seconds)).font(.title2.monospacedDigit().weight(.bold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

private struct TimelineList: View {
    let buckets: [TimelineBucket]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(buckets.enumerated()), id: \.offset) { _, bucket in
                HStack(spacing: 10) {
                    Text(bucket.start, format: .dateTime.hour())
                        .frame(width: 55, alignment: .trailing)
                        .foregroundStyle(.secondary)
                    timelineBar(seconds: bucket.productiveSeconds, category: .productive)
                    timelineBar(seconds: bucket.unproductiveSeconds, category: .unproductive)
                    timelineBar(seconds: bucket.neutralSeconds, category: .neutral)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ActivityPresentation.timelineAccessibilityLabel(bucket))
            }
            if buckets.isEmpty {
                Text("표시할 타임라인이 없습니다.").foregroundStyle(.secondary)
            }
        }
    }

    private func timelineBar(seconds: TimeInterval, category: ActivityCategory) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(categoryColor(category).opacity(seconds > 0 ? 0.85 : 0.08))
            .frame(maxWidth: .infinity, minHeight: 12)
    }
}

private struct WeekDetailView: View {
    let summaries: [DailySummary]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("최근 7일").font(.title2.weight(.bold))
                HStack(alignment: .bottom, spacing: 14) {
                    ForEach(Array(summaries.enumerated()), id: \.offset) { _, summary in
                        VStack(spacing: 7) {
                            Text(ActivityFormatting.score(summary.productivityScore))
                                .font(.caption.monospacedDigit())
                            GeometryReader { proxy in
                                VStack(spacing: 2) {
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(categoryColor(.productive))
                                        .frame(height: barHeight(summary.productiveSeconds, available: proxy.size.height))
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(categoryColor(.unproductive))
                                        .frame(height: barHeight(summary.unproductiveSeconds, available: proxy.size.height))
                                }
                            }
                            .frame(height: 260)
                            Text(summary.date, format: .dateTime.weekday(.abbreviated))
                                .font(.caption)
                            Text("합계 \(ActivityFormatting.duration(summary.productiveSeconds + summary.unproductiveSeconds + summary.neutralSeconds))")
                                .font(.caption2).foregroundStyle(.secondary)
                            if let top = summary.activityTotals.first {
                                Text(top.identity.domain ?? top.identity.appName)
                                    .font(.caption2).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(summary.date.formatted(.dateTime.month().day().weekday())), 생산적 \(ActivityFormatting.duration(summary.productiveSeconds)), 비생산적 \(ActivityFormatting.duration(summary.unproductiveSeconds)), 점수 \(ActivityFormatting.score(summary.productivityScore))")
                    }
                }
                if summaries.isEmpty {
                    ContentUnavailableView("주간 기록 없음", systemImage: "calendar", description: Text("활동을 추적하면 최근 7일 통계가 표시됩니다."))
                }
                HStack {
                    Label("생산적", systemImage: ActivityPresentation.categorySymbol(.productive)).foregroundStyle(categoryColor(.productive))
                    Label("비생산적", systemImage: ActivityPresentation.categorySymbol(.unproductive)).foregroundStyle(categoryColor(.unproductive))
                    Label("중립", systemImage: ActivityPresentation.categorySymbol(.neutral)).foregroundStyle(categoryColor(.neutral))
                }
                .font(.caption)
            }
            .padding(24)
        }
        .navigationTitle("주간")
    }

    private var maximumSeconds: TimeInterval {
        max(1, summaries.map { $0.productiveSeconds + $0.unproductiveSeconds }.max() ?? 1)
    }

    private func barHeight(_ seconds: TimeInterval, available: CGFloat) -> CGFloat {
        max(seconds > 0 ? 3 : 0, available * CGFloat(seconds / maximumSeconds))
    }
}

private struct RulesDetailView: View {
    @ObservedObject var model: AppModel
    @State private var searchText = ""

    private var candidates: [RuleCandidate] {
        RulePresentation.candidates(
            rules: model.rules,
            activities: model.week.flatMap(\.activityTotals),
            appCategories: model.appCategories
        )
            .filter { searchText.isEmpty || $0.displayName.localizedCaseInsensitiveContains(searchText) || $0.value.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        List(candidates) { candidate in
            RuleRow(candidate: candidate, model: model)
        }
        .overlay {
            if candidates.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, prompt: "앱 또는 도메인 검색")
        .navigationTitle("분류 규칙")
    }
}

private struct RuleRow: View {
    let candidate: RuleCandidate
    @ObservedObject var model: AppModel
    @StateObject private var rowModel: RuleRowModel

    init(candidate: RuleCandidate, model: AppModel) {
        self.candidate = candidate
        self.model = model
        _rowModel = StateObject(
            wrappedValue: RuleRowModel(candidate: candidate) { category in
                await model.saveRule(
                    .init(
                        scope: candidate.scope,
                        value: candidate.value,
                        category: category,
                        source: .user
                    )
                )
            }
        )
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(candidate.displayName).font(.body.weight(.medium))
                Text(candidate.scope == .app ? "앱 · \(candidate.value)" : "도메인 · \(candidate.value)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker(
                "분류",
                selection: Binding(
                    get: { rowModel.category },
                    set: { category in Task { await rowModel.select(category) } }
                )
            ) {
                Label("생산적", systemImage: ActivityPresentation.categorySymbol(.productive)).tag(ActivityCategory.productive)
                Label("중립", systemImage: ActivityPresentation.categorySymbol(.neutral)).tag(ActivityCategory.neutral)
                Label("비생산적", systemImage: ActivityPresentation.categorySymbol(.unproductive)).tag(ActivityCategory.unproductive)
            }
            .frame(width: 145)
            if candidate.isSaved {
                Button("규칙 삭제", systemImage: "trash") {
                    Task { await model.removeRule(scope: candidate.scope, value: candidate.value) }
                }
                .labelStyle(.iconOnly)
                .help("사용자 규칙 삭제")
            }
        }
        .padding(.vertical, 4)
        .onChange(of: candidate) { _, refreshed in
            rowModel.update(refreshed)
        }
    }
}

@MainActor
final class RuleRowModel: ObservableObject {
    typealias Save = @MainActor (ActivityCategory) async -> Bool

    @Published private(set) var category: ActivityCategory
    private var candidate: RuleCandidate
    private let save: Save
    private var selectionID = UUID()

    init(candidate: RuleCandidate, save: @escaping Save) {
        self.candidate = candidate
        self.category = candidate.category
        self.save = save
    }

    func update(_ candidate: RuleCandidate) {
        self.candidate = candidate
        category = candidate.category
        selectionID = UUID()
    }

    func select(_ newCategory: ActivityCategory) async {
        guard newCategory != category else { return }
        let id = UUID()
        selectionID = id
        category = newCategory
        let accepted = await save(newCategory)
        guard selectionID == id else { return }
        if !accepted { category = candidate.category }
    }
}
