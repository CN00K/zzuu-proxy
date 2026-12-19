import SwiftUI

/// 节点行：左侧裸放地区旗图（无方框 tile），名称 + 协议小字，右侧延迟与选中勾。
struct NodeRow: View, Equatable {
    @Environment(\.colorScheme) private var scheme
    let name: String
    let type: String?
    let delay: Int?
    let selected: Bool
    var action: (() -> Void)? = nil
    static func == (lhs: NodeRow, rhs: NodeRow) -> Bool {
        lhs.name == rhs.name && lhs.type == rhs.type && lhs.delay == rhs.delay && lhs.selected == rhs.selected
    }

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 12) {
                FlagView(nodeName: name, width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .foregroundStyle(Theme.foreground(scheme))
                        .lineLimit(1)
                    if let type, !type.isEmpty {
                        Text(type.uppercased())
                            .font(.caption2.monospaced())
                            .tracking(1)
                            .foregroundStyle(Theme.secondaryText(scheme))
                    }
                }
                Spacer()
                if InfoNode.isInfo(name) {
                    Text("—")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText(scheme))
                } else if let delay {
                    Text(verbatim: delay > 0 ? "\(delay) ms" : "超时")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Self.delayColor(delay))
                }
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.foreground(scheme) : Theme.secondaryText(scheme).opacity(0.7))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func delayColor(_ delay: Int) -> Color {
        if delay <= 0 { return .red }
        if delay < 200 { return .green }
        if delay < 500 { return .orange }
        return .red
    }
}

/// 全部测速（并发按设置，进度在 tunnel.testProgress，取消外层 Task 即停）
@MainActor
func testAllDelays(tunnel: TunnelManager, settings: AppSettings,
                   names: [String]? = nil,
                   endpoints: [String: LocalProxies.Endpoint] = [:]) async {
    let targets = names ?? Array(tunnel.proxies.nodes.keys)
    await tunnel.testAll(names: targets, endpoints: endpoints, settings: settings)
}
