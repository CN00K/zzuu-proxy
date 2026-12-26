import SwiftUI
import UIKit

struct LogsView: View {
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @State private var logText = ""
    @State private var loading = false
    @State private var copied = false
    @State private var validationReport: ConfigValidationReport?

    var body: some View {
        ScrollView {
                VStack(spacing: 16) {
                    EditorialHeader(section: "LOGS", title: "日志",
                                    subtitle: tunnel.isConnected
                                        ? nil
                                        : "未连接时显示上次启动/断开记录")
                    PaperCard(radius: 20) {
                        Text(TunnelIdentifiers.diagnosticText)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.foreground(scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    MonoLabel(text: "Config Validation / 最近配置校验")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let validationReport {
                        ValidationReportCard(report: validationReport)
                        Text(verbatim: "校验时间：\(DateFormatter.localizedString(from: validationReport.at, dateStyle: .medium, timeStyle: .medium))")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText(scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        PaperCard(radius: 20) {
                            Text("暂无校验记录。导入/刷新订阅或连接时会自动校验，坏节点隔离与警告会记在这里。")
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText(scheme))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    HStack {
                        MonoLabel(text: tunnel.isConnected ? "Kernel / 内核日志" : "Last Failure / 上次记录")
                        Spacer()
                        Button {
                            UIPasteboard.general.setItems(
                                [[UIPasteboard.typeAutomatic: logText]],
                                options: [.localOnly: true,
                                          .expirationDate: Date().addingTimeInterval(600)])
                            copied = true
                        } label: {
                            Label(copied ? "已复制" : "复制日志",
                                  systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                        .disabled(logText.isEmpty)
                        Button {
                            Task { await reload() }
                        } label: {
                            if loading {
                                ProgressView()
                            } else {
                                Label("刷新", systemImage: "arrow.clockwise")
                            }
                        }
                        .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                        .disabled(loading)
                    }
                    PaperCard(radius: 20) {
                        if loading, logText.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                PaperSkeletonBar(height: 11)
                                PaperSkeletonBar(width: 240, height: 11)
                                PaperSkeletonBar(width: 280, height: 11)
                                PaperSkeletonBar(width: 180, height: 11)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("正在加载日志")
                        } else {
                        Text(logText.isEmpty ? "暂无日志" : logText)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.foreground(scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .pageBackground()
            .navigationBarTitleDisplayMode(.inline)
            .task { await reload() }
            .onChange(of: tunnel.status) { _, _ in
                Task { await reload() }
            }
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        copied = false
        validationReport = ConfigValidation.lastReport()
        logText = await tunnel.fetchLogs()
        validationReport = ConfigValidation.lastReport()
    }
}
