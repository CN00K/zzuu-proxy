import SwiftUI

/// 单条活跃连接（内核 /connections 一条记录的规范化形态）
struct ConnectionInfo: Identifiable, Equatable {
    let id: String
    var host: String
    var destinationIP: String
    var destinationPort: String
    var network: String
    var type: String
    var chains: [String]
    var rule: String
    var rulePayload: String
    var upload: Int64
    var download: Int64
    var start: Date?

    var target: String {
        let name = host.isEmpty ? destinationIP : host
        return destinationPort.isEmpty ? name : "\(name):\(destinationPort)"
    }
}

/// 连接详情页：首页速率卡「连接 N」点进来。数据走 REST /connections，
/// 每 1.5 秒刷新，离开页面自动停（.task 随视图消失取消）。
struct ConnectionsView: View {
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @State private var items: [ConnectionInfo] = []
    @State private var totalUp: Int64 = 0
    @State private var totalDown: Int64 = 0
    @State private var loaded = false
    @State private var search = ""
    @State private var now = Date()

    private var filtered: [ConnectionInfo] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.host.lowercased().contains(q)
                || $0.destinationIP.contains(q)
                || $0.chains.joined(separator: " ").lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                EditorialHeader(section: "CONNECTIONS", title: "连接详情",
                                subtitle: "实时连接 · 每 1.5 秒刷新")
                summaryCard
                searchField
                if !loaded, tunnel.isConnected {
                    ConnectionListSkeleton(rows: 4)
                } else if filtered.isEmpty {
                    emptyState
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(filtered) { item in
                            ConnectionRow(info: item, now: now) {
                                close(item)
                            }
                            .equatable()
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 96)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .pageBackground()
        .navigationTitle("连接详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private var summaryCard: some View {
        PaperCard(padding: 14) {
            HStack(spacing: 0) {
                summaryColumn(label: "连接 TOTAL",
                              value: loaded ? String(items.count) : "—")
                summaryColumn(label: "累计上传 UP",
                              value: Format.bytes(totalUp))
                summaryColumn(label: "累计下载 DOWN",
                              value: Format.bytes(totalDown))
                Button("关闭全部") {
                    Task {
                        _ = await tunnel.closeAllConnections()
                        await refresh()
                    }
                }
                .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                .disabled(items.isEmpty)
                .opacity(items.isEmpty ? 0.4 : 1)
            }
        }
    }

    private func summaryColumn(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 9).monospaced()).tracking(0.5)
                .foregroundStyle(Theme.secondaryText(scheme))
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(verbatim: value)
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.foreground(scheme))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline).foregroundStyle(Theme.secondaryText(scheme))
            TextField("搜索域名 / IP / 节点", text: $search)
                .font(.subheadline)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.secondaryText(scheme))
                }
                .buttonStyle(PaperPressButtonStyle(scale: 0.90))
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
        .background(Theme.secondaryFill(scheme),
                    in: RoundedRectangle(cornerRadius: 21, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.title2).foregroundStyle(Theme.secondaryText(scheme))
            Text(emptyText)
                .font(.subheadline).foregroundStyle(Theme.secondaryText(scheme))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var emptyText: String {
        if !tunnel.isConnected { return "未连接\n连接后这里显示每条实时连接" }
        if !search.isEmpty { return "没有匹配「\(search)」的连接" }
        return loaded ? "当前没有活跃连接" : "正在读取连接…"
    }

    private func refresh() async {
        guard tunnel.isConnected else {
            items = []
            loaded = true
            return
        }
        if let result = await tunnel.fetchConnectionsDetail() {
            items = result.items
            totalUp = result.totalUp
            totalDown = result.totalDown
        }
        now = Date()
        loaded = true
    }

    private func close(_ item: ConnectionInfo) {
        items.removeAll { $0.id == item.id }
        Task {
            _ = await tunnel.closeConnection(id: item.id)
            await refresh()
        }
    }
}

private struct ConnectionRow: View, Equatable {
    @Environment(\.colorScheme) private var scheme
    let info: ConnectionInfo
    let now: Date
    let onClose: () -> Void

    static func == (lhs: ConnectionRow, rhs: ConnectionRow) -> Bool {
        lhs.info == rhs.info
            && Int(lhs.now.timeIntervalSince1970) == Int(rhs.now.timeIntervalSince1970)
    }

    var body: some View {
        PaperCard(radius: 16, padding: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: info.target)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.foreground(scheme))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(verbatim: info.network.uppercased())
                        .font(.caption2.monospaced().weight(.bold))
                        .foregroundStyle(Theme.brandAccent(scheme))
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle")
                            .font(.body).foregroundStyle(Theme.secondaryText(scheme))
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PaperPressButtonStyle(scale: 0.90))
                    .accessibilityLabel("关闭这条连接")
                }
                if !info.chains.isEmpty {
                    Label {
                        Text(verbatim: info.chains.joined(separator: " › "))
                            .lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "arrow.triangle.branch")
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText(scheme))
                }
                HStack(spacing: 10) {
                    Text(verbatim: "↑ \(Format.bytes(info.upload))")
                    Text(verbatim: "↓ \(Format.bytes(info.download))")
                    if let start = info.start {
                        Text(verbatim: durationText(from: start))
                    }
                    if !info.type.isEmpty {
                        Text(verbatim: info.type)
                            .lineLimit(1)
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.secondaryText(scheme))
                if !info.rule.isEmpty {
                    Text(verbatim: ruleText)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private var ruleText: String {
        info.rulePayload.isEmpty
            ? "RULE \(info.rule)"
            : "RULE \(info.rule) · \(info.rulePayload)"
    }

    private func durationText(from start: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds / 3600) 时 \((seconds % 3600) / 60) 分"
    }
}
