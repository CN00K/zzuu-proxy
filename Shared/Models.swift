import Foundation

// MARK: - 订阅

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

    var usedBytes: Int64 { upload + download }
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
            let value = Int64(kv[1].trimmingCharacters(in: .whitespaces)) ?? 0
            switch key {
            case "upload": result.0 = value
            case "download": result.1 = value
            case "total": result.2 = value
            case "expire": result.3 = value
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

    static func rate(_ value: Int64) -> String { bytes(value) + "/s" }

    static func date(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy年MM月dd日"
        return f.string(from: date)
    }
}
