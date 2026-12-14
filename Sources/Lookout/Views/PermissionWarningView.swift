import LookoutCore
import SwiftUI

extension PermissionIssue {
    var feature: String {
        switch self {
        case .login: L10n.text("로그인 시 자동 실행")
        case .windowBackground, .accessibility: L10n.text("창 배치 자동 복원")
        case .screenRecording: L10n.text("창 배치 미리보기")
        case .fanBackground: L10n.text("팬 제어")
        case .notifications, .banners: L10n.text("알림")
        }
    }

    var requirement: String {
        switch self {
        case .login: L10n.text("로그인 항목에서 Lookout을 허용하세요.")
        case .windowBackground: L10n.text("Lookout Window Helper의 백그라운드 실행을 허용하세요.")
        case .accessibility: L10n.text("손쉬운 사용에서 Lookout Window Helper를 허용하세요.")
        case .screenRecording: L10n.text("Lookout Window Helper의 화면 기록을 허용하세요.")
        case .fanBackground: L10n.text("Lookout의 백그라운드 실행을 허용하세요.")
        case .notifications: L10n.text("Lookout의 알림을 허용하세요.")
        case .banners: L10n.text("Lookout의 알림 스타일을 배너 또는 알림으로 설정하세요.")
        }
    }
}

struct PermissionWarningView: View {
    let issues: [PermissionIssue]
    let openSettings: (PermissionIssue) -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(L10n.text("다음 기능에 권한이 필요합니다"), systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.primary, .orange)
            ForEach(issues, id: \.self) { issue in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(issue.feature).fontWeight(.medium)
                        Text(issue.requirement).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button(L10n.text("설정 열기")) { openSettings(issue) }
                        .fixedSize()
                        .controlSize(.small)
                        .accessibilityLabel(L10n.text("\(issue.feature) 설정 열기"))
                }
            }
            Divider()
            HStack {
                Spacer()
                Button(L10n.text("나중에"), action: dismiss).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}
