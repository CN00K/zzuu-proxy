import WidgetKit
import SwiftUI
import NetworkExtension

/// 桌面小组件：显示连接状态与当前配置名。
/// 无 App Group，拿不到实时速率/当前节点，如实只显示能拿到的。
struct ProxyEntry: TimelineEntry {
    let date: Date
    let connected: Bool
    let connecting: Bool
    let profileName: String?
}

struct ProxyProvider: TimelineProvider {
    func placeholder(in context: Context) -> ProxyEntry {
        ProxyEntry(date: Date(), connected: false, connecting: false, profileName: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (ProxyEntry) -> Void) {
        Task { completion(await loadEntry()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ProxyEntry>) -> Void) {
        Task {
            let entry = await loadEntry()
            let next = Date().addingTimeInterval(15 * 60)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    private func loadEntry() async -> ProxyEntry {
        let managers: [NETunnelProviderManager] = await withCheckedContinuation { continuation in
            NETunnelProviderManager.loadAllFromPreferences { managers, _ in
                continuation.resume(returning: managers ?? [])
            }
        }
        // 小组件 ID = 主 App ID + ".widget"，隧道 ID = 主 App ID + ".tunnel"（重签改名也成立）
        let ownID = Bundle.main.bundleIdentifier ?? ""
        let appID = ownID.hasSuffix(".widget") ? String(ownID.dropLast(".widget".count)) : ownID
        let tunnelID = appID + ".tunnel"
        let mine = managers.filter {
            let pid = ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
            return pid == tunnelID || pid == "me.zzuu.zzuu-proxy.tunnel"
        }
        let matched = mine.first(where: {
            [.connected, .connecting, .reasserting].contains($0.connection.status)
        }) ?? mine.first
        guard let manager = matched else {
            return ProxyEntry(date: Date(), connected: false, connecting: false, profileName: nil)
        }
        let status = manager.connection.status
        return ProxyEntry(
            date: Date(),
            connected: status == .connected,
            connecting: status == .connecting || status == .reasserting,
            profileName: manager.localizedDescription)
    }
}

struct ProxyWidgetView: View {
    var entry: ProxyEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    // 与主 App 同一套纸感墨色：浅色纸白/墨/红橙，深色墨绿黑/纸白/浅鼠尾草
    private var ink: Color {
        scheme == .dark
            ? Color(red: 0.949, green: 0.941, blue: 0.914)
            : Color(red: 0x1B / 255, green: 0x1B / 255, blue: 0x1B / 255)
    }
    private var paper: Color {
        scheme == .dark
            ? Color(red: 0.063, green: 0.086, blue: 0.075)
            : Color(red: 0xF8 / 255, green: 0xF7 / 255, blue: 0xF3 / 255)
    }
    private var accent: Color {
        scheme == .dark
            ? Color(red: 0.663, green: 0.776, blue: 0.643)
            : Color(red: 0xFF / 255, green: 0x5A / 255, blue: 0x1F / 255)
    }
    private var secondary: Color { ink.opacity(0.62) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(entry.connected ? accent : secondary.opacity(0.7))
                    .frame(width: 8, height: 8)
                Text("ZZUU-PROXY")
                    .font(.caption2.monospaced().weight(.semibold))
                    .tracking(1.5)
                    .foregroundStyle(secondary)
                Spacer()
            }
            Text(statusText)
                .font(family == .systemSmall ? .title3.weight(.bold) : .title2.weight(.bold))
                .foregroundStyle(ink)
            if let name = entry.profileName, !name.isEmpty {
                Text(name)
                    .font(.subheadline)
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(entry.connected ? "点按打开 App" : "点按打开 App 连接")
                .font(.caption)
                .foregroundStyle(secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(paper, for: .widget)
    }

    private var statusText: String {
        if entry.connected { return "已连接" }
        if entry.connecting { return "连接中…" }
        return "未连接"
    }
}

struct ZzuuProxyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ZzuuProxyWidget", provider: ProxyProvider()) { entry in
            ProxyWidgetView(entry: entry)
        }
        .configurationDisplayName("zzuu-proxy")
        .description("显示代理连接状态与当前配置")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct ZzuuProxyWidgetBundle: WidgetBundle {
    var body: some Widget {
        ZzuuProxyWidget()
    }
}
