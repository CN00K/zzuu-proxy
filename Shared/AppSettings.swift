import Foundation

// MARK: - 自定义规则

struct CustomRule: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var type: String = "DOMAIN-SUFFIX"   // DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD / IP-CIDR / GEOIP / GEOSITE / PROCESS-NAME / MATCH
    var value: String = ""
    var policy: String = "DIRECT"        // DIRECT / REJECT / 代理组名
    var enabled: Bool = true
    var noResolve: Bool = false

    init() {}
    private enum CodingKeys: String, CodingKey { case id, type, value, policy, enabled, noResolve }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil ?? UUID()
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? nil ?? "DOMAIN-SUFFIX"
        value = (try? c.decodeIfPresent(String.self, forKey: .value)) ?? nil ?? ""
        policy = (try? c.decodeIfPresent(String.self, forKey: .policy)) ?? nil ?? "DIRECT"
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil ?? true
        noResolve = (try? c.decodeIfPresent(Bool.self, forKey: .noResolve)) ?? nil ?? false
    }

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
    // DNS / 模板开关
    var dnsMode: String = "fake-ip"     // fake-ip / redir-host / off（不覆写订阅 dns）
    var fakeIPFilter: String = ""       // 每行一个域名
    // 局域网共享
    var lanEnabled: Bool = false
    var lanPort: Int = 7980
    // 测速
    var delayTestURL: String = "https://www.gstatic.com/generate_204"
    var delayTimeoutSeconds: Int = 5
    var delayConcurrency: Int = 12
    // 订阅自动更新与提醒
    var autoUpdateHours: Int = 0        // 0 = 关；否则间隔小时
    var notifyExpire: Bool = true
    // 覆写
    var customRules: [CustomRule] = []
    var templateYAML: String = ""

    init() {}
    private enum CodingKeys: String, CodingKey {
        case logLevel, ipv6, sniffer, tcpConcurrent, unifiedDelay, processMatch
        case dnsMode, fakeIPFilter, lanEnabled, lanPort
        case delayTestURL, delayTimeoutSeconds, delayConcurrency
        case autoUpdateHours, notifyExpire, customRules, templateYAML
    }
    // 逐字段容错：新版本加字段/单字段损坏不整份回默认丢规则与模板
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? d
        }
        let d = AppSettings()
        logLevel = v(.logLevel, d.logLevel); ipv6 = v(.ipv6, d.ipv6)
        sniffer = v(.sniffer, d.sniffer); tcpConcurrent = v(.tcpConcurrent, d.tcpConcurrent)
        unifiedDelay = v(.unifiedDelay, d.unifiedDelay); processMatch = v(.processMatch, d.processMatch)
        dnsMode = v(.dnsMode, d.dnsMode); fakeIPFilter = v(.fakeIPFilter, d.fakeIPFilter)
        lanEnabled = v(.lanEnabled, d.lanEnabled); lanPort = v(.lanPort, d.lanPort)
        delayTestURL = v(.delayTestURL, d.delayTestURL)
        delayTimeoutSeconds = v(.delayTimeoutSeconds, d.delayTimeoutSeconds)
        delayConcurrency = v(.delayConcurrency, d.delayConcurrency)
        autoUpdateHours = v(.autoUpdateHours, d.autoUpdateHours)
        notifyExpire = v(.notifyExpire, d.notifyExpire)
        customRules = v(.customRules, d.customRules); templateYAML = v(.templateYAML, d.templateYAML)
    }

    /// 加载后钳制/白名单，损坏值不进内核配置
    mutating func sanitize() {
        if !["debug", "info", "warning", "error", "silent"].contains(logLevel) { logLevel = "info" }
        if !["fake-ip", "redir-host", "off"].contains(dnsMode) { dnsMode = "fake-ip" }
        lanPort = min(max(lanPort, 1), 65535)
        delayTimeoutSeconds = min(max(delayTimeoutSeconds, 1), 30)
        delayConcurrency = min(max(delayConcurrency, 1), 32)
        autoUpdateHours = min(max(autoUpdateHours, 0), 24 * 30)
    }

    static let defaultsKey = "appSettings.v1"

    /// 设置文件（含模板 YAML，可能带凭据）存 Application Support +
    /// 文件保护 + 排除备份，不再整份进 UserDefaults 明文 plist。
    /// 保护级别 completeUntilFirstUserAuthentication，锁屏快捷指令可读。
    private static var settingsFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("zzuu-proxy", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)
        return dir.appendingPathComponent("settings.json")
    }

    static func load() -> AppSettings {
        // 新位置优先；旧 UserDefaults 仅作一次性迁移来源，迁完即删明文
        let fileData = try? Data(contentsOf: settingsFileURL)
        if let data = fileData ?? UserDefaults.standard.data(forKey: defaultsKey) {
            if var decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
                // 一次性迁移（标记后不再跑，用户故意设 7890/并发 8 不被反复改回）
                if !UserDefaults.standard.bool(forKey: "settingsMigration.v2") {
                    if decoded.lanPort == 7890 { decoded.lanPort = 7980 }
                    if decoded.delayConcurrency == 8 { decoded.delayConcurrency = 12 }
                    UserDefaults.standard.set(true, forKey: "settingsMigration.v2")
                }
                decoded.sanitize()
                if fileData == nil { decoded.save() }  // 旧明文迁移到受保护文件
                return decoded
            }
            // 解码失败先备份坏数据再回默认，不静默销毁；备份也走受保护文件
            try? data.write(to: settingsFileURL.appendingPathExtension("bak"),
                            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
        // 迁移旧散键
        var settings = AppSettings()
        if let level = UserDefaults.standard.string(forKey: "logLevel") {
            settings.logLevel = level
        }
        return settings
    }

    func save() {
        if let data = try? JSONEncoder().encode(self),
           (try? data.write(to: Self.settingsFileURL,
                            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil {
            // 受保护文件落盘成功后删旧 UserDefaults 明文（含模板）
            UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = Self.settingsFileURL
            try? mutable.setResourceValues(values)
        }
        // 旧键同步，兼容已装版本
        UserDefaults.standard.set(logLevel, forKey: "logLevel")
    }
}
