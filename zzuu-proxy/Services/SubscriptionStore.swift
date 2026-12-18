import Foundation
import UserNotifications

@MainActor
final class SubscriptionStore: ObservableObject {
    @Published private(set) var subscriptions: [Subscription] = []
    @Published private(set) var manualNodes: [ManualNode] = []
    @Published var selectedID: UUID? {
        didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: "selectedSubscriptionID") }
    }

    /// 当前生效配置（含手动节点虚拟配置）
    var selected: Subscription? {
        if selectedID == ManualConfig.profileID { return manualProfile }
        return subscriptions.first(where: { $0.id == selectedID }) ?? subscriptions.first
    }

    var isManualSelected: Bool { selectedID == ManualConfig.profileID }

    /// 手动节点虚拟配置卡
    var manualProfile: Subscription {
        Subscription(id: ManualConfig.profileID, name: "手动节点", urlString: nil,
                     configYAML: ManualConfig.yaml(nodes: manualNodes), kind: .manual)
    }

    private func fileURL(_ name: String) -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent(name)
    }

    init() {
        if let data = try? Data(contentsOf: fileURL("subscriptions.json")),
           let list = try? JSONDecoder().decode([Subscription].self, from: data) {
            subscriptions = list
        }
        if let data = try? Data(contentsOf: fileURL("manual-nodes.json")),
           let list = try? JSONDecoder().decode([ManualNode].self, from: data) {
            manualNodes = list
        }
        if let raw = UserDefaults.standard.string(forKey: "selectedSubscriptionID") {
            selectedID = UUID(uuidString: raw)
        }
        if selectedID == nil { selectedID = subscriptions.first?.id }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(subscriptions) {
            try? data.write(to: fileURL("subscriptions.json"), options: .atomic)
        }
    }

    private func persistManual() {
        if let data = try? JSONEncoder().encode(manualNodes) {
            try? data.write(to: fileURL("manual-nodes.json"), options: .atomic)
        }
    }

    // MARK: - 订阅导入/管理

    /// 从订阅链接下载。UA 用 ClashMeta 标识，机场据此返回 Clash YAML 与流量头。
    @discardableResult
    func importFromURL(_ urlString: String) async throws -> Subscription {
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
        return upsert(Subscription(name: name, urlString: trimmed, configYAML: yaml,
                                   upload: info.upload, download: info.download,
                                   total: info.total, expire: info.expire,
                                   kind: .subscription))
    }

    func importFromFile(name: String, yaml: String) throws {
        guard Self.looksLikeClashConfig(yaml) else { throw StoreError.notClashConfig }
        upsert(Subscription(name: name, urlString: nil, configYAML: yaml, kind: .file))
    }

    func refresh(_ sub: Subscription) async throws {
        guard let urlString = sub.urlString else { return }
        let updated = try await importFromURL(urlString)
        if updated.name != sub.name {
            rename(id: updated.id, to: sub.name)
        }
    }

    func delete(_ sub: Subscription) {
        subscriptions.removeAll(where: { $0.id == sub.id })
        if selectedID == sub.id { selectedID = subscriptions.first?.id }
        persist()
    }

    func rename(id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[idx].name = trimmed
        persist()
    }

    func setAutoUpdate(id: UUID, hours: Int?) {
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[idx].autoUpdateHours = hours
        persist()
    }

    /// 编辑链接：换链接并重新下载，保留名字
    func editLink(_ sub: Subscription, newURL: String) async throws {
        let trimmed = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != sub.urlString else { return }
        let oldName = sub.name
        let updated = try await importFromURL(trimmed)
        if updated.id != sub.id {
            subscriptions.removeAll(where: { $0.id == sub.id })
            persist()
        }
        rename(id: updated.id, to: oldName)
        selectedID = updated.id
    }

    @discardableResult
    private func upsert(_ sub: Subscription) -> Subscription {
        if let idx = subscriptions.firstIndex(where: { $0.urlString != nil && $0.urlString == sub.urlString }) {
            var merged = sub
            merged.id = subscriptions[idx].id
            merged.autoUpdateHours = subscriptions[idx].autoUpdateHours
            subscriptions[idx] = merged
            selectedID = merged.id
            persist()
            return merged
        }
        subscriptions.append(sub)
        selectedID = sub.id
        persist()
        return sub
    }

    // MARK: - 手动节点

    func addManualNode(link: String) throws {
        let node = try NodeLinkParser.parse(link)
        if let idx = manualNodes.firstIndex(where: { $0.name == node.name }) {
            var replaced = node
            replaced.id = manualNodes[idx].id
            manualNodes[idx] = replaced
        } else {
            manualNodes.append(node)
        }
        persistManual()
        selectedID = ManualConfig.profileID
    }

    func deleteManualNode(_ node: ManualNode) {
        manualNodes.removeAll(where: { $0.id == node.id })
        persistManual()
    }

    func renameManualNode(_ node: ManualNode, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let idx = manualNodes.firstIndex(where: { $0.id == node.id }) else { return }
        var reparsed = try NodeLinkParser.parse(manualNodes[idx].link)
        reparsed.id = node.id
        reparsed.name = trimmed
        reparsed.proxyYAML = Self.replacingName(in: reparsed.proxyYAML, with: trimmed)
        manualNodes[idx] = reparsed
        persistManual()
    }

    private static func replacingName(in yaml: String, with name: String) -> String {
        guard let range = yaml.range(of: "name:") else { return yaml }
        let rest = yaml[range.upperBound...]
        let escaped = name.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        if let comma = rest.firstIndex(of: ",") {
            return String(yaml[..<range.upperBound]) + " \"\(escaped)\"" + String(rest[comma...])
        }
        return yaml
    }

    // MARK: - 自动更新与到期提醒

    func autoUpdateIfNeeded(settings: AppSettings) async {
        for sub in subscriptions where sub.urlString != nil {
            let hours = sub.autoUpdateHours ?? settings.autoUpdateHours
            guard hours > 0 else { continue }
            if Date().timeIntervalSince(sub.updatedAt) >= Double(hours) * 3600 {
                try? await refresh(sub)
            }
        }
        if settings.notifyExpire {
            await scheduleExpireNotifications()
        }
    }

    @discardableResult
    func requestNotificationPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .badge, .sound])) ?? false
    }

    func scheduleExpiryNotifications(enabled: Bool) {
        if enabled {
            Task { await scheduleExpireNotifications() }
        } else {
            let ids = subscriptions.flatMap {
                ["expire-\($0.id.uuidString)", "traffic-\($0.id.uuidString)"]
            }
            UNUserNotificationCenter.current()
                .removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    private func scheduleExpireNotifications() async {
        let center = UNUserNotificationCenter.current()
        let auth = await center.notificationSettings()
        guard auth.authorizationStatus == .authorized else { return }
        for sub in subscriptions {
            if let expire = sub.expireDate {
                let fireDate = expire.addingTimeInterval(-3 * 24 * 3600)
                if fireDate > Date() {
                    let content = UNMutableNotificationContent()
                    content.title = "订阅快到期"
                    content.body = "\(sub.name) 将于 \(Format.date(expire)) 到期"
                    let comps = Calendar.current.dateComponents(
                        [.year, .month, .day, .hour, .minute], from: fireDate)
                    let request = UNNotificationRequest(
                        identifier: "expire-\(sub.id.uuidString)", content: content,
                        trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
                    try? await center.add(request)
                }
            }
            if sub.total > 0, Double(sub.remainingBytes) / Double(sub.total) < 0.1 {
                let content = UNMutableNotificationContent()
                content.title = "订阅流量不足"
                content.body = "\(sub.name) 剩余 \(Format.bytes(sub.remainingBytes))"
                let request = UNNotificationRequest(
                    identifier: "traffic-\(sub.id.uuidString)", content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false))
                try? await center.add(request)
            }
        }
    }

    // MARK: - 辅助

    static func looksLikeClashConfig(_ yaml: String) -> Bool {
        yaml.contains("proxies:") || yaml.contains("proxy-providers:") || yaml.contains("proxy-groups:")
    }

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
