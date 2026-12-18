import SwiftUI

struct LogsView: View {
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @State private var logText = ""
    @State private var loading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    EditorialHeader(section: "LOGS", title: "日志",
                                    subtitle: tunnel.isConnected ? nil : "未连接，连接后可查看内核日志")
                    HStack {
                        MonoLabel(text: "Kernel / 内核日志")
                        Spacer()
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
                        .disabled(loading || !tunnel.isConnected)
                    }
                    PaperCard(radius: 20) {
                        Text(logText.isEmpty
                             ? (tunnel.isConnected ? "暂无日志" : "未连接，连接后可查看内核日志")
                             : logText)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.foreground(scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .pageBackground()
            .navigationBarHidden(true)
            .task { await reload() }
        }
    }

    private func reload() async {
        guard tunnel.isConnected else { return }
        loading = true
        defer { loading = false }
        logText = await tunnel.fetchLogs()
    }
}
