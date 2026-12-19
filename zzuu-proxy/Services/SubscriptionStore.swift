import Foundation
import UserNotifications

@MainActor
final class SubscriptionStore: ObservableObject {
    @Published private(set) var subscriptions: [Subscription] = []
    @Published private(set) var manualNodes: [ManualNode] = []
    /// 未连接时选的节点（profileID -> 组名 -> 节点名），连接后下发内核
    @Published private(set) var selections: [String: [String: String]] = [:]
    private var localCache: [UUID: (hash: Int, result: LocalProxies.Result)] = [:]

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
        // 空手动节点不显示卡片：选中它时自动切回第一个订阅，别留空页
        if selectedID == ManualConfig.profileID, manualNodes.isEmpty {
            selectedID = subscriptions.first?.id
        }
        if let data = UserDefaults.standard.data(forKey: "nodeSelections"),
           let saved = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            selections = saved
        }
    }

    // MARK: - 节点选择（未连接先存，连接后生效）

    /// 记录选择；非内置节点同步扩散到所有含它的手动组（离线预选连接时一并应用）
    func selectNode(profileID: UUID, group: String, node: String,
                    groups: [ProxyGroup] = []) {
        selections[profileID.uuidString, default: [:]][group] = node
        if !TunnelManager.isBuiltin(node) {
            for proxyGroup in groups
            where proxyGroup.isSelectable && proxyGroup.members.contains(node) {
                selections[profileID.uuidString, default: [:]][proxyGroup.name] = node
            }
        }
        if let data = try? JSONEncoder().encode(selections) {
            UserDefaults.standard.set(data, forKey: "nodeSelections")
        }
    }

    func savedSelections(profileID: UUID) -> [String: String] {
        selections[profileID.uuidString] ?? [:]
    }

    /// 本地解析当前配置的节点/组（带缓存）
    func localResult(for profile: Subscription) -> LocalProxies.Result {
        let hash = profile.configYAML.hashValue
        if let cached = localCache[profile.id], cached.hash == hash {
            return cached.result
        }
        let result = LocalProxies.parse(profile.configYAML)
        localCache[profile.id] = (hash, result)
        return result
    }

    /// 展示用快照：连接且内核有数据以内核为准；否则本地解析 + 已存选择 + TCP 测速延迟
    func effectiveSnapshot(tunnel: TunnelManager)
        -> (snapshot: ProxiesSnapshot, endpoints: [String: LocalProxies.Endpoint], isLocal: Bool) {
        guard let profile = selected else { return (ProxiesSnapshot(), [:], true) }
        let local = localResult(for: profile)
        if tunnel.isConnected, !tunnel.proxies.groups.isEmpty {
            var snapshot = tunnel.proxies
            for (name, delay) in tunnel.measuredDelays where snapshot.nodes[name] != nil {
                snapshot.nodes[name]?.delay = delay
            }
            return (snapshot, local.endpoints, false)
        }
        var snapshot = local.snapshot
        let saved = savedSelections(profileID: profile.id)
        for index in snapshot.groups.indices {
            if let node = saved[snapshot.groups[index].name],
               snapshot.groups[index].members.contains(node) {
                snapshot.groups[index].now = node
            }
        }
        for (name, delay) in tunnel.offlineDelays where snapshot.nodes[name] != nil {
            snapshot.nodes[name]?.delay = delay
        }
        for (name, delay) in tunnel.measuredDelays where snapshot.nodes[name] != nil {
            snapshot.nodes[name]?.delay = delay
        }
        // 已连接但内核快照还没回来时用本地列表，isLocal 仍为 false（文案按连接态）
        return (snapshot, local.endpoints, !tunnel.isConnected)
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

    /// 从订阅链接下载。UA 用 clash-verge 标识：不少机场面板按 UA 分发格式，
    /// Clash 系 UA 才返回 Clash YAML + subscription-userinfo，自家 UA 会拿到
    /// base64 节点列表（那种也能认，见 normalizeSubscriptionContent）。
    @discardableResult
    func importFromURL(_ urlString: String) async throws -> Subscription {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true else {
            throw StoreError.badURL
        }
        var request = URLRequest(url: url)
        request.setValue("clash-verge/v2.0.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StoreError.downloadFailed((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let text = String(data: data, encoding: .utf8),
              let yaml = Self.normalizeSubscriptionContent(text) else {
            throw StoreError.notClashConfig
        }
        let info = SubscriptionUserInfo.parse(http.value(forHTTPHeaderField: "subscription-userinfo"))
        let name = Self.contentDispositionName(from: http)
            ?? Self.profileTitle(from: http) ?? url.host ?? "订阅"
        return upsert(Subscription(name: name, urlString: trimmed, configYAML: yaml,
                                   upload: info.upload, download: info.download,
                                   total: info.total, expire: info.expire,
                                   kind: .subscription))
    }

    func importFromFile(name: String, yaml: String) throws {
        guard let normalized = Self.normalizeSubscriptionContent(yaml) else {
            throw StoreError.notClashConfig
        }
        upsert(Subscription(name: name, urlString: nil, configYAML: normalized, kind: .file))
    }

    func refresh(_ sub: Subscription) async throws {
        guard let urlString = sub.urlString else { return }
        let updated = try await importFromURL(urlString)
        // 旧名只是域名（旧版没取到文件名）时采用新名；用户改过的名字保留
        let host = URL(string: urlString)?.host
        if updated.name != sub.name, sub.name != host {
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
        if manualNodes.isEmpty, selectedID == ManualConfig.profileID {
            selectedID = subscriptions.first?.id
        }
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

    /// 订阅内容归一化：Clash YAML 原样；base64 节点列表或明文链接列表
    /// 解码逐行走手动节点解析，拼成 Clash YAML（节点选择组 + MATCH）。
    /// 两种格式都认，不依赖机场按 UA 分发的运气。
    static func normalizeSubscriptionContent(_ text: String) -> String? {
        if looksLikeClashConfig(text) { return text }
        var lines = linkLines(in: text)
        if lines.isEmpty {
            let compact = text.filter { !$0.isWhitespace }
            if let data = base64Data(compact),
               let decoded = String(data: data, encoding: .utf8) {
                if looksLikeClashConfig(decoded) { return decoded }
                lines = linkLines(in: decoded)
            }
        }
        guard !lines.isEmpty else { return nil }
        var nodes: [ManualNode] = []
        var usedNames: Set<String> = []
        for line in lines {
            guard var node = try? NodeLinkParser.parse(line) else { continue }
            if usedNames.contains(node.name) {
                var suffix = 2
                while usedNames.contains("\(node.name) \(suffix)") { suffix += 1 }
                let newName = "\(node.name) \(suffix)"
                node.proxyYAML = replacingName(in: node.proxyYAML, with: newName)
                node.name = newName
            }
            usedNames.insert(node.name)
            nodes.append(node)
        }
        guard !nodes.isEmpty else { return nil }
        var out: [String] = ["proxies:"]
        out += nodes.map { "  - \($0.proxyYAML)" }
        out.append("proxy-groups:")
        out.append("  - name: 节点选择")
        out.append("    type: select")
        out.append("    proxies:")
        out += nodes.map { "      - \"\(escapeYAML($0.name))\"" }
        out.append("rules:")
        out.append("  - MATCH,节点选择")
        return out.joined(separator: "\n")
    }

    private static func linkLines(in text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains("://") }
    }

    private static func base64Data(_ value: String) -> Data? {
        var normalized = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while normalized.count % 4 != 0 { normalized += "=" }
        return Data(base64Encoded: normalized)
    }

    private static func escapeYAML(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Content-Disposition 文件名（如「三毛机场」），支持 filename*=UTF-8'' 与 filename=
    private static func contentDispositionName(from http: HTTPURLResponse) -> String? {
        guard let header = http.value(forHTTPHeaderField: "Content-Disposition") else {
            return nil
        }
        var filename: String?
        for part in header.split(separator: ";") {
            let piece = part.trimmingCharacters(in: .whitespaces)
            let lower = piece.lowercased()
            if lower.hasPrefix("filename*=") {
                var value = String(piece.dropFirst("filename*=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                // charset'lang'value
                let segments = value.split(separator: "'", maxSplits: 2,
                                           omittingEmptySubsequences: false)
                if segments.count == 3 { value = String(segments[2]) }
                filename = value.removingPercentEncoding ?? value
            } else if lower.hasPrefix("filename="), filename == nil {
                let value = String(piece.dropFirst("filename=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \""))
                filename = value.removingPercentEncoding ?? value
            }
        }
        guard var name = filename?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty else { return nil }
        for ext in [".yaml", ".yml", ".txt", ".conf"] where name.lowercased().hasSuffix(ext) {
            name = String(name.dropLast(ext.count))
        }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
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
