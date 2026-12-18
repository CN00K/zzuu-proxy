import SwiftUI

/// 节点行：左侧裸放地区旗图（无方框 tile），名称 + 协议小字，右侧延迟与选中勾。
struct NodeRow: View {
    @Environment(\.colorScheme) private var scheme
    let name: String
    let type: String?
    let delay: Int?
    let selected: Bool
    var action: (() -> Void)? = nil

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
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let delay {
                    Text(delay > 0 ? "\(delay) ms" : "超时")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Self.delayColor(delay))
                }
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.foreground(scheme) : Color.secondary.opacity(0.5))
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

/// 全部测速（并发按设置）
@MainActor
func testAllDelays(tunnel: TunnelManager, settings: AppSettings,
                   names: [String]? = nil) async {
    let targets = names ?? Array(tunnel.proxies.nodes.keys)
    let limit = max(1, min(settings.delayConcurrency, 32))
    await withTaskGroup(of: Void.self) { group in
        var iterator = targets.makeIterator()
        for _ in 0..<limit {
            guard let name = iterator.next() else { break }
            group.addTask { _ = await tunnel.testDelay(node: name, settings: settings) }
        }
        for await _ in group {
            if let name = iterator.next() {
                group.addTask { _ = await tunnel.testDelay(node: name, settings: settings) }
            }
        }
    }
    await tunnel.refreshProxies()
}
