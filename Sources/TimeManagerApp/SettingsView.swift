import SwiftUI
import TimeManagerCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var confirmsDeletion = false
    @State private var confirmsDiagnosticDeletion = false

    var body: some View {
        Form {
            Section("일반") {
                Toggle("로그인 시 실행", isOn: Binding(
                    get: { model.loginItemStatus == .enabled },
                    set: { _ = model.setLoginItemEnabled($0) }
                ))
                LabeledContent("현재 상태") {
                    Label(loginItemStatus, systemImage: loginItemSymbol)
                }
                Link("로그인 항목 시스템 설정 열기", destination: Self.loginItemsSettingsURL)
                    .font(.caption)
            }

            Section("추적") {
                LabeledContent("활동 추적") {
                    Label(model.isTracking ? "추적 중" : "일시정지", systemImage: model.isTracking ? "record.circle.fill" : "pause.circle.fill")
                }
                if !model.domainTrackingEnabled {
                    Label("브라우저 도메인 추적이 꺼져 있어 Safari·Chrome을 앱 단위로 기록합니다.", systemImage: "hand.raised")
                        .foregroundStyle(.secondary)
                } else if model.browserPermissionState == .limited {
                    Label("브라우저 주소 접근 권한이 제한되어 도메인 대신 앱 단위로 기록합니다.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityLabel("브라우저 권한 제한. 도메인 대신 앱 단위로 기록합니다.")
                } else if model.browserPermissionState == .allowed {
                    Label("브라우저 도메인 추적 사용 가능", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("브라우저 권한 상태를 아직 확인하지 않았습니다.", systemImage: "questionmark.circle")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("브라우저 권한 다시 확인") {
                        Task { await model.requestBrowserAccess() }
                    }
                    Link("자동화 시스템 설정 열기", destination: Self.automationSettingsURL)
                }
                .font(.caption)
            }

            Section("종료 진단") {
                LabeledContent("저장 상태") {
                    Label(
                        Self.diagnosticStorageStatus(message: model.sessionDiagnosticMessage),
                        systemImage: model.sessionDiagnosticMessage == nil
                            ? "checkmark.circle.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(model.sessionDiagnosticMessage == nil ? .green : .orange)
                }
                if let message = model.sessionDiagnosticMessage {
                    Text(message)
                        .foregroundStyle(.orange)
                        .accessibilityLabel("종료 진단 알림: \(message)")
                }

                if completedSessions.isEmpty {
                    Text("종료 기록이 없습니다.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(completedSessions) { session in
                        if session.endedAt != nil, let reason = session.terminationReason {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(AppSessionPresentation.title(for: reason))
                                        .font(.body.weight(.medium))
                                    Spacer()
                                }
                                Text(Self.sessionStartText(for: session))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(Self.sessionEndText(for: session))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("버전 \(session.appVersion) (\(session.buildVersion))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(Self.sessionAccessibilityLabel(for: session))
                        }
                    }
                }

                Button("종료 진단 기록 삭제", role: .destructive) {
                    confirmsDiagnosticDeletion = true
                }
                Text("최근 30일 또는 100건까지 Mac에만 보관합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("데이터") {
                Button("전체 활동 기록 삭제", role: .destructive) { confirmsDeletion = true }
                Text("분류 규칙은 유지하고 활동 기록만 삭제합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error = model.operationErrorMessage {
                    Text(error).foregroundStyle(.red).accessibilityLabel("오류: \(error)")
                }
            }
        }
        .formStyle(.grouped)
        .padding(16)
        .frame(width: 520, height: 560)
        .onAppear { model.refreshLoginItemStatus() }
        .alert("로그인할 때 시간관리를 자동으로 실행할까요?", isPresented: suggestionBinding) {
            Button("자동 실행 사용") { model.recordLoginItemSuggestionChoice(enabled: true) }
            Button("사용 안 함", role: .cancel) { model.recordLoginItemSuggestionChoice(enabled: false) }
        } message: {
            Text("나중에 설정에서 언제든 변경할 수 있습니다.")
        }
        .confirmationDialog("모든 활동 기록을 삭제할까요? 분류 규칙은 유지됩니다.", isPresented: $confirmsDeletion) {
            Button("전체 기록 삭제", role: .destructive) {
                Task { await model.deleteAllActivity() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("삭제한 활동 기록은 복구할 수 없습니다. 분류 규칙은 유지됩니다.")
        }
        .confirmationDialog("종료 진단 기록을 삭제할까요?", isPresented: $confirmsDiagnosticDeletion) {
            Button("종료 진단 기록 삭제", role: .destructive) {
                Task { await model.deleteSessionDiagnostics() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("삭제한 종료 진단 기록은 복구할 수 없습니다. 활동 기록은 유지됩니다.")
        }
    }

    private var completedSessions: [AppSessionRecord] {
        model.sessionHistory
            .filter { $0.endedAt != nil && $0.terminationReason != nil }
            .sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }
    }

    static func diagnosticStorageStatus(message: String?) -> String {
        message == nil ? "정상" : "제한됨"
    }

    static func sessionStartText(for session: AppSessionRecord) -> String {
        "시작 \(session.startedAt.formatted(date: .numeric, time: .shortened))"
    }

    static func sessionEndText(for session: AppSessionRecord) -> String {
        guard let endedAt = session.endedAt else { return "종료 시각 없음" }
        return "종료 \(endedAt.formatted(date: .numeric, time: .shortened))"
    }

    static func sessionAccessibilityLabel(for session: AppSessionRecord) -> String {
        guard let endedAt = session.endedAt, let reason = session.terminationReason else {
            return "진행 중인 종료 진단 세션"
        }
        return "\(AppSessionPresentation.accessibilityLabel(for: reason)), "
            + "시작 \(session.startedAt.formatted(date: .long, time: .shortened)), "
            + "종료 \(endedAt.formatted(date: .long, time: .shortened)), "
            + "버전 \(session.appVersion), 빌드 \(session.buildVersion)"
    }

    private var loginItemStatus: String {
        switch model.loginItemStatus {
        case .enabled: "켜짐"
        case .requiresApproval: "승인 필요"
        case .notFound: "사용할 수 없음"
        case .notRegistered: "꺼짐"
        case .unknown: "확인할 수 없음"
        }
    }

    private var loginItemSymbol: String {
        model.loginItemStatus == .enabled ? "checkmark.circle.fill" : "circle"
    }

    private var suggestionBinding: Binding<Bool> {
        Binding(
            get: { model.shouldSuggestLoginItem },
            set: { if !$0 && model.shouldSuggestLoginItem { model.recordLoginItemSuggestionChoice(enabled: false) } }
        )
    }

    private static let loginItemsSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
    )!
    private static let automationSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
    )!
}
