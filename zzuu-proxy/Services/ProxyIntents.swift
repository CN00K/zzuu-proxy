import AppIntents
import Foundation
import NetworkExtension

/// 快捷指令：开 / 关 / 切换代理。直接操作 NETunnelProviderManager，
/// 配置从 App 容器里的订阅与设置重建，与主 App 同一条覆写管线。
enum ProxyIntentRunner {
    static var tunnelBundleID: String { TunnelIdentifiers.tunnelBundleID }

    static func manager() async -> NETunnelProviderManager? {
        let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        let id: (NETunnelProviderManager) -> String? = {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
        }
        let mine = managers.filter { TunnelIdentifiers.matches(id($0)) }
        return mine.first(where: {
            [.connected, .connecting, .reasserting].contains($0.connection.status)
        }) ?? mine.first(where: { id($0) == tunnelBundleID }) ?? mine.first
    }

    static func isConnected() async -> Bool {
        await manager()?.connection.status == .connected
    }

    static func start() async throws -> String {
        // 已连接/连接中不覆写配置，避免 secret/port 与运行中内核脱同步
        if let existing = await manager(),
           [.connected, .connecting, .reasserting].contains(existing.connection.status) {
            return "代理已开启"
        }
        if await manager()?.connection.status == .disconnecting {
            return "代理正在断开，稍后再试"
        }
        let store = await MainActor.run { SubscriptionStore() }
        let settings = AppSettings.load()
        guard let profile = await MainActor.run(body: { store.selected }) else {
            return "还没有订阅，先在 App 里导入"
        }
        let manager = await manager() ?? NETunnelProviderManager()
        let port = Int.random(in: 20000..<40000)
        let secret = UUID().uuidString
        let modeRaw = UserDefaults.standard.string(forKey: "proxyMode") ?? ProxyMode.rule.rawValue
        let mode = ProxyMode(rawValue: modeRaw) ?? .rule
        let config = ConfigOverride.apply(
            to: profile.configYAML,
            options: .init(controllerPort: port, secret: secret, mode: mode, settings: settings))
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = tunnelBundleID
        proto.serverAddress = profile.name
        proto.providerConfiguration = [
            "configYAML": config,
            "fallbackYAML": ConfigOverride.fallbackYAML(from: profile.configYAML,
                options: .init(controllerPort: port, secret: secret, mode: mode, settings: settings)),
            "controllerPort": port,
            "secret": secret,
            "profileName": profile.name,
            "allowLan": settings.lanEnabled,
        ]
        proto.excludeLocalNetworks = true
        manager.protocolConfiguration = proto
        manager.localizedDescription = "zzuu-proxy"
        manager.isEnabled = true
        try await manager.saveToPreferences()
        try await manager.loadFromPreferences()
        try manager.connection.startVPNTunnel()
        return "已开启代理（\(profile.name)）"
    }

    static func stop() async -> String {
        guard let manager = await manager(),
              manager.connection.status != .disconnected,
              manager.connection.status != .invalid else {
            return "代理未开启"
        }
        manager.connection.stopVPNTunnel()
        return "已关闭代理"
    }

    static func toggle() async throws -> String {
        switch await manager()?.connection.status {
        case .connected, .connecting, .reasserting:
            return await stop()
        case .disconnecting:
            return "代理正在断开，稍后再试"
        default:
            return try await start()
        }
    }
}

struct StartProxyIntent: AppIntent {
    static var title: LocalizedStringResource = "开启代理"
    static var description = IntentDescription("用当前配置开启 zzuu-proxy 隧道")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await ProxyIntentRunner.start())
    }
}

struct StopProxyIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭代理"
    static var description = IntentDescription("关闭 zzuu-proxy 隧道")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: await ProxyIntentRunner.stop())
    }
}

struct ToggleProxyIntent: AppIntent {
    static var title: LocalizedStringResource = "切换代理"
    static var description = IntentDescription("开着就关，关着就开")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await ProxyIntentRunner.toggle())
    }
}

struct ZzuuProxyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleProxyIntent(),
                    phrases: ["切换 \(.applicationName) 代理", "开关 \(.applicationName)"],
                    shortTitle: "切换代理", systemImageName: "globe")
        AppShortcut(intent: StartProxyIntent(),
                    phrases: ["开启 \(.applicationName) 代理"],
                    shortTitle: "开启代理", systemImageName: "power")
        AppShortcut(intent: StopProxyIntent(),
                    phrases: ["关闭 \(.applicationName) 代理"],
                    shortTitle: "关闭代理", systemImageName: "power")
    }
}
