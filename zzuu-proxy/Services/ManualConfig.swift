import Foundation

/// 手动节点虚拟配置：节点列表 -> Clash YAML（proxies + 手动节点组 + MATCH）。
/// 之后与订阅一样过 ConfigOverride 覆写层。
enum ManualConfig {
    static let groupName = "手动节点"
    /// 虚拟配置的固定 id，配置卡选中状态用
    static let profileID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    static func yaml(nodes: [ManualNode]) -> String {
        var lines: [String] = ["proxies:"]
        if nodes.isEmpty {
            lines.append("  - {name: \"无节点\", type: direct}")
        } else {
            lines += nodes.map { "  - \($0.proxyYAML)" }
        }
        let names = nodes.isEmpty ? ["无节点"] : nodes.map(\.name)
        lines.append("proxy-groups:")
        lines.append("  - name: \(groupName)")
        lines.append("    type: select")
        lines.append("    proxies:")
        lines += names.map { "      - \"\(escape($0))\"" }
        lines.append("rules:")
        lines.append("  - MATCH,\(groupName)")
        return lines.joined(separator: "\n")
    }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
