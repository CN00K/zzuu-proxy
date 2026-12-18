import Foundation

// MARK: - 自定义规则

struct CustomRule: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var type: String = "DOMAIN-SUFFIX"   // DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD / IP-CIDR / GEOIP / GEOSITE / PROCESS-NAME / MATCH
    var value: String = ""
    var policy: String = "DIRECT"        // DIRECT / REJECT / 代理组名
    var enabled: Bool = true
    var noResolve: Bool = false

    static let types = ["DOMAIN", "DOMAIN-SUFFIX", "DOMAIN-KEYWORD", "DOMAIN-REGEX",
                        "IP-CIDR", "IP-CIDR6", "GEOIP", "GEOSITE",
                        "PROCESS-NAME", "DST-PORT", "SRC-PORT", "MATCH"]

    /// 生成 Mihomo rule 行内容（不含 "- " 前缀）；MATCH 无 value
    var ruleLine: String {
        if type == "MATCH" { return "MATCH,\(policy)" }
        var line = "\(type),\(value),\(policy)"
        if noResolve && (type.hasPrefix("IP-CIDR") || type == "GEOIP") {
            line += ",no-resolve"
        }
        return line
    }
}

// MARK: - 全局设置（本地持久化，UserDefaults JSON）

struct AppSettings: Codable, Equatable {
    // 内核
    var logLevel: String = "info"
    var ipv6: Bool = true
    var sniffer: Bool = true
    var tcpConcurrent: Bool = true
    var unifiedDelay: Bool = true
    var processMatch: Bool = false      // find-process-mode: strict / off
    var hideVPNIcon: Bool = false
    // DNS / 模板开关
    var dnsMode: String = "fake-ip"     // fake-ip / redir-host / off（不覆写订阅 dns）
    var fakeIPFilter: String = ""       // 每行一个域名
    // 局域网共享
    var lanEnabled: Bool = false
    var lanPort: Int = 7890
    // 测速
    var delayTestURL: String = "https://www.gstatic.com/generate_204"
    var delayTimeoutSeconds: Int = 5
    var delayConcurrency: Int = 8
    // 订阅自动更新与提醒
    var autoUpdateHours: Int = 0        // 0 = 关；否则间隔小时
    var notifyExpire: Bool = true
    // 覆写
    var customRules: [CustomRule] = []
    var templateYAML: String = ""

    static let defaultsKey = "appSettings.v1"

    static func load() -> AppSettings {
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return decoded
        }
        // 迁移旧散键
        var settings = AppSettings()
        if let level = UserDefaults.standard.string(forKey: "logLevel") {
            settings.logLevel = level
        }
        settings.hideVPNIcon = UserDefaults.standard.bool(forKey: "hideVPNIcon")
        return settings
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
        // 旧键同步，兼容已装版本
        UserDefaults.standard.set(logLevel, forKey: "logLevel")
        UserDefaults.standard.set(hideVPNIcon, forKey: "hideVPNIcon")
    }
}
