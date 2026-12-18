import Foundation

@MainActor
final class SubscriptionStore: ObservableObject {
    @Published private(set) var subscriptions: [Subscription] = []
    @Published var selectedID: UUID? {
        didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: "selectedSubscriptionID") }
    }

    var selected: Subscription? {
        subscriptions.first(where: { $0.id == selectedID }) ?? subscriptions.first
    }

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("subscriptions.json")
    }

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let list = try? JSONDecoder().decode([Subscription].self, from: data) {
            subscriptions = list
        }
        if let raw = UserDefaults.standard.string(forKey: "selectedSubscriptionID") {
            selectedID = UUID(uuidString: raw)
        }
        if selectedID == nil { selectedID = subscriptions.first?.id }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(subscriptions) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: - 导入

    /// 从订阅链接下载。UA 用 ClashMeta 标识，机场据此返回 Clash YAML 与流量头。
    func importFromURL(_ urlString: String) async throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true else {
            throw StoreError.badURL
        }
        var request = URLRequest(url: url)
        request.setValue("clash.meta/1.19.35 zzuu-proxy", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StoreError.downloadFailed((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let yaml = String(data: data, encoding: .utf8), Self.looksLikeClashConfig(yaml) else {
            throw StoreError.notClashConfig
        }
        let info = SubscriptionUserInfo.parse(http.value(forHTTPHeaderField: "subscription-userinfo"))
        let name = Self.profileTitle(from: http) ?? url.host ?? "订阅"
        upsert(Subscription(name: name, urlString: trimmed, configYAML: yaml,
                            upload: info.upload, download: info.download,
                            total: info.total, expire: info.expire))
    }

    func importFromFile(name: String, yaml: String) throws {
        guard Self.looksLikeClashConfig(yaml) else { throw StoreError.notClashConfig }
        upsert(Subscription(name: name, urlString: nil, configYAML: yaml))
    }

    func refresh(_ sub: Subscription) async throws {
        guard let urlString = sub.urlString else { return }
        try await importFromURL(urlString)
    }

    func delete(_ sub: Subscription) {
        subscriptions.removeAll(where: { $0.id == sub.id })
        if selectedID == sub.id { selectedID = subscriptions.first?.id }
        persist()
    }

    private func upsert(_ sub: Subscription) {
        if let idx = subscriptions.firstIndex(where: { $0.urlString != nil && $0.urlString == sub.urlString }) {
            var merged = sub
            merged.id = subscriptions[idx].id
            subscriptions[idx] = merged
            selectedID = merged.id
        } else {
            subscriptions.append(sub)
            selectedID = sub.id
        }
        persist()
    }

    // MARK: - 辅助

    static func looksLikeClashConfig(_ yaml: String) -> Bool {
        yaml.contains("proxies:") || yaml.contains("proxy-providers:") || yaml.contains("proxy-groups:")
    }

    /// profile-title 头可能是 base64: 前缀编码
    private static func profileTitle(from http: HTTPURLResponse) -> String? {
        guard var title = http.value(forHTTPHeaderField: "profile-title") else { return nil }
        if title.hasPrefix("base64:") {
            let b64 = String(title.dropFirst("base64:".count))
            if let data = Data(base64Encoded: b64), let decoded = String(data: data, encoding: .utf8) {
                title = decoded
            }
        }
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    enum StoreError: LocalizedError {
        case badURL
        case downloadFailed(Int)
        case notClashConfig

        var errorDescription: String? {
            switch self {
            case .badURL: return "链接格式不对"
            case .downloadFailed(let code): return "订阅下载失败（HTTP \(code)）"
            case .notClashConfig: return "下载到的不是 Clash 配置，确认链接是 Clash 订阅"
            }
        }
    }
}
