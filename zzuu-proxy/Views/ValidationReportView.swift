import SwiftUI

/// 配置校验报告卡：节点页导入结果横幅与日志页最近报告共用。
/// 坏节点隔离/警告逐条列明（哪条节点、什么问题），不吞错。
struct ValidationReportCard: View {
    let report: ConfigValidationReport
    /// 节点页横幅先收起长列表；日志页传 nil 全展开
    var collapsedLimit: Int? = nil
    var onDismiss: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @State private var expanded = false

    private var hasProblems: Bool { !report.issues.isEmpty || report.fatal != nil }

    private var visibleIssues: [ConfigValidationReport.Issue] {
        guard let collapsedLimit, !expanded else { return report.issues }
        return Array(report.issues.prefix(collapsedLimit))
    }

    var body: some View {
        PaperCard(radius: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: report.fatal != nil
                          ? "xmark.octagon.fill"
                          : (hasProblems ? "exclamationmark.triangle.fill"
                                         : "checkmark.circle.fill"))
                        .foregroundStyle(hasProblems
                                         ? Theme.brandAccent(scheme, seed)
                                         : Theme.foreground(scheme))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("配置校验 · \(report.source)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.foreground(scheme))
                        Text(verbatim: "\(report.profileName) · \(report.summary)")
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText(scheme))
                    }
                    Spacer()
                    if let onDismiss {
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.secondaryText(scheme))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PaperPressButtonStyle(scale: 0.90))
                        .accessibilityLabel("关闭校验报告")
                    }
                }
                if !visibleIssues.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(visibleIssues) { issue in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(issue.level == .isolated ? "隔离" : "警告")
                                    .font(.caption2.weight(.semibold).monospaced())
                                    .foregroundStyle(issue.level == .isolated
                                                     ? Theme.brandAccent(scheme, seed)
                                                     : Theme.secondaryText(scheme))
                                    .frame(width: 30, alignment: .leading)
                                Text(verbatim: issue.message)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.foreground(scheme))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                if let collapsedLimit, report.issues.count > collapsedLimit {
                    Button(expanded ? "收起" : "展开全部 \(report.issues.count) 条") {
                        withAnimation { expanded.toggle() }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.brandAccent(scheme, seed))
                    .buttonStyle(PaperPressButtonStyle())
                }
                if report.isolatedNodes > 0, report.fatal == nil {
                    Text("坏节点已隔离，其余节点可正常使用；完整报告在设置 → 日志里可查。")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText(scheme))
                }
            }
        }
    }
}
