import Foundation

/// 隧道扩展 bundle ID 动态推导：主 App ID + ".tunnel"。
/// ESign 等重签工具可能改主 App bundle ID（加后缀/换 App ID），
/// 写死 me.zzuu.zzuu-proxy.tunnel 会找不到扩展、系统报内部错误。
/// 查找已有 VPN 配置时同时兼容旧写死值，旧配置会被迁移到动态值。
enum TunnelIdentifiers {
    /// 旧版本写死值，仅用于兼容查找/迁移已有配置
    static let legacyTunnelBundleID = "me.zzuu.zzuu-proxy.tunnel"

    /// 实际运行的主 App bundle ID（重签后以系统为准）
    static var appBundleID: String {
        let raw = Bundle.main.bundleIdentifier ?? "me.zzuu.zzuu-proxy"
        // 若在扩展进程内被调用，Bundle.main 是 appex，去掉后缀还原主 App
        if raw.hasSuffix(".tunnel") { return String(raw.dropLast(".tunnel".count)) }
        if raw.hasSuffix(".widget") { return String(raw.dropLast(".widget".count)) }
        return raw
    }

    /// 推导出的隧道扩展 bundle ID
    static var tunnelBundleID: String { appBundleID + ".tunnel" }

    /// 已知的所有隧道 ID（动态值 + 旧写死值）
    static var knownTunnelBundleIDs: Set<String> {
        [tunnelBundleID, legacyTunnelBundleID]
    }

    static func matches(_ providerBundleIdentifier: String?) -> Bool {
        guard let providerBundleIdentifier else { return false }
        return knownTunnelBundleIDs.contains(providerBundleIdentifier)
    }

    /// 日志/关于页展示用：方便截图核对重签是否改名
    static var diagnosticText: String {
        "主 App bundle ID：\(appBundleID)\n隧道扩展 ID（推导）：\(tunnelBundleID)"
    }
}
