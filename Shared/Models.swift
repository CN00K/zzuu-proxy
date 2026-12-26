import Foundation

// MARK: - 订阅

enum ProfileKind: String, Codable {
    case subscription   // 订阅链接
    case file           // 本地文件
    case manual         // 手动节点（虚拟配置，节点存 ManualNode 列表）
}

struct Subscription: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var urlString: String?          // nil = 本地文件导入
    var configYAML: String          // 原始订阅配置全文
    var upload: Int64 = 0
    var download: Int64 = 0
    var total: Int64 = 0            // 0 = 不限/未知
    var expire: Int64 = 0           // unix 秒，0 = 未知
    var updatedAt: Date = Date()
    var kind: ProfileKind = .subscription
    var autoUpdateHours: Int? = nil // nil = 跟随全局设置

    init(id: UUID = UUID(), name: String, urlString: String?, configYAML: String,
         upload: Int64 = 0, download: Int64 = 0, total: Int64 = 0, expire: Int64 = 0,
         updatedAt: Date = Date(), kind: ProfileKind = .subscription,
         autoUpdateHours: Int? = nil) {
        self.id = id
        self.name = name
        self.urlString = urlString
        self.configYAML = configYAML
        self.upload = upload
        self.download = download
        self.total = total
        self.expire = expire
        self.updatedAt = updatedAt
        self.kind = kind
        self.autoUpdateHours = autoUpdateHours
    }

    // 兼容旧版 JSON（缺 kind/autoUpdateHours）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString)
        configYAML = try c.decode(String.self, forKey: .configYAML)
        upload = try c.decodeIfPresent(Int64.self, forKey: .upload) ?? 0
        download = try c.decodeIfPresent(Int64.self, forKey: .download) ?? 0
        total = try c.decodeIfPresent(Int64.self, forKey: .total) ?? 0
        expire = try c.decodeIfPresent(Int64.self, forKey: .expire) ?? 0
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        kind = try c.decodeIfPresent(ProfileKind.self, forKey: .kind)
            ?? (urlString == nil ? .file : .subscription)
        autoUpdateHours = try c.decodeIfPresent(Int.self, forKey: .autoUpdateHours)
    }

    var usedBytes: Int64 {
        let (sum, overflow) = upload.addingReportingOverflow(download)
        return overflow ? Int64.max : max(sum, 0)
    }
    var remainingBytes: Int64 { total > 0 ? max(total - usedBytes, 0) : 0 }
    var expireDate: Date? { expire > 0 ? Date(timeIntervalSince1970: TimeInterval(expire)) : nil }
}

/// 解析 subscription-userinfo 头：upload=..; download=..; total=..; expire=..
enum SubscriptionUserInfo {
    static func parse(_ header: String?) -> (upload: Int64, download: Int64, total: Int64, expire: Int64) {
        var result: (Int64, Int64, Int64, Int64) = (0, 0, 0, 0)
        guard let header else { return result }
        for part in header.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let key = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = max(Int64(kv[1].trimmingCharacters(in: .whitespaces)) ?? 0, 0)
            switch key {
            case "upload": result.0 = value
            case "download": result.1 = value
            case "total": result.2 = value
            case "expire": result.3 = value > 10_000_000_000 ? value / 1000 : value
            default: break
            }
        }
        return result
    }
}

// MARK: - 代理模式

enum ProxyMode: String, CaseIterable, Identifiable {
    case rule = "rule"
    case global = "global"
    case direct = "direct"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .rule: return "规则"
        case .global: return "全局"
        case .direct: return "直连"
        }
    }
}

// MARK: - controller /proxies 返回

struct ProxyNode: Identifiable, Equatable {
    var name: String
    var type: String
    var delay: Int?                 // ms，nil = 未测/超时
    var id: String { name }
}

struct ProxyGroup: Identifiable, Equatable {
    var name: String
    var type: String                // Selector / URLTest / Fallback / LoadBalance
    var now: String                 // 当前选中
    var members: [String]
    var id: String { name }
    var isSelectable: Bool { type.lowercased() == "selector" }
}

struct ProxiesSnapshot: Equatable {
    var groups: [ProxyGroup] = []
    var nodes: [String: ProxyNode] = [:]
    /// GLOBAL 组当前选中，即首页显示的当前节点
    var globalNow: String? { groups.first(where: { $0.name == "GLOBAL" })?.now }
}

/// 机场信息伪节点（剩余流量/到期/重置提醒等）：不是真节点，不参与测速、不显示超时
enum InfoNode {
    private static let markers = [
        "剩余流量", "套餐到期", "距离下次重置", "下次重置剩余", "流量重置",
        "到期时间", "过期时间", "剩余天数", "官网地址", "订阅地址",
        "remaining traffic", "expire date", "expiration",
    ]
    static func isInfo(_ name: String) -> Bool {
        let lower = name.lowercased()
        return markers.contains { lower.contains($0) }
    }
}

// MARK: - 流量

struct TrafficSnapshot: Equatable {
    var uploadTotal: Int64 = 0
    var downloadTotal: Int64 = 0
    var uploadRate: Int64 = 0       // B/s
    var downloadRate: Int64 = 0
    var connections: Int = 0
}

// MARK: - 格式化

enum Format {
    static func bytes(_ value: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(max(value, 0))
        var i = 0
        while v >= 1024, i < units.count - 1 {
            v /= 1024
            i += 1
        }
        if i == 0 { return "\(value) B" }
        return String(format: v >= 100 ? "%.0f %@" : "%.2f %@", v, units[i])
    }

    static func rate(_ value: Int64) -> String {
        // 速率卡列宽有限：数字最多 4 字符（277 / 27.3 / 8.81），避免截断
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(max(value, 0))
        var i = 0
        while v >= 1024, i < units.count - 1 {
            v /= 1024
            i += 1
        }
        if i == 0 { return "\(value) B/s" }
        let format = v >= 100 ? "%.0f %@/s" : (v >= 10 ? "%.1f %@/s" : "%.2f %@/s")
        return String(format: format, v, units[i])
    }

    static func date(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy年MM月dd日"
        return f.string(from: date)
    }
}
