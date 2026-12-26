import Foundation
import UserNotifications

@MainActor
final class SubscriptionStore: ObservableObject {
    @Published private(set) var subscriptions: [Subscription] = []
    @Published private(set) var manualNodes: [ManualNode] = []
    /// 未连接时选的节点（profileID -> 组名 -> 节点名），连接后下发内核
    @Published private(set) var selections: [String: [String: String]] = [:]
    /// 最近一次配置校验报告（导入/刷新/连接前/恢复），日志页与节点页共用
    @Published private(set) var lastValidationReport: ConfigValidationReport? =
        ConfigValidation.lastReport()
    /// 本次会话新产生的报告才在节点页弹横幅，旧报告只在日志页查
    @Published private(set) var validationReportIsFresh = false
    private var localCache: [UUID: (stamp: String, result: LocalProxies.Result)] = [:]

    func noteValidationReport(_ report: ConfigValidationReport) {
        lastValidationReport = report
        validationReportIsFresh = true
        ConfigValidation.saveLast(report)
    }

    func dismissValidationReport() {
        validationReportIsFresh = false
    }

    /// 连接前/热切换校验由 TunnelManager 落盘，这里同步回来弹横幅
    func refreshValidationReportFromDisk() {
        guard let disk = ConfigValidation.lastReport(),
              disk.id != lastValidationReport?.id else { return }
        lastValidationReport = disk
        validationReportIsFresh = true
    }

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

    /// 凭据文件（订阅 token/节点密码）存 Application Support 并排除备份，
    /// 不再明文放 Documents（文件共享/备份可见）。保护级别用
    /// completeUntilFirstUserAuthentication：锁屏快捷指令（首次解锁后）
    /// 能读，重启未解锁时读不到也不崩（返回空表）。
    nonisolated static var storageDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("zzuu-proxy", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)
        return dir
    }

    private func fileURL(_ name: String) -> URL {
        Self.storageDir.appendingPathComponent(name)
    }

    /// 存量迁移：旧 Documents 里的凭据文件（含 .corrupt 隔离件）搬到
    /// Application Support 并上文件保护，旧位置不留明文副本
    private static func migrateLegacyFiles() {
        let legacy = FileManager.default.urls(for: .documentDirectory,
                                              in: .userDomainMask)[0]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: legacy.path)) ?? []
        for name in names
        where name.hasPrefix("subscriptions.json") || name.hasPrefix("manual-nodes.json") {
            let from = legacy.appendingPathComponent(name)
            let to = storageDir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: to.path) {
                try? FileManager.default.removeItem(at: from)
            } else {
                try? FileManager.default.moveItem(at: from, to: to)
            }
            protect(to)
        }
    }

    nonisolated static func protect(_ url: URL) {
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    private func writeProtected(_ data: Data, to url: URL) {
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        Self.protect(url)
    }

    init() {
        Self.migrateLegacyFiles()
        subscriptions = Self.loadList(fileURL("subscriptions.json"))
        manualNodes = Self.loadList(fileURL("manual-nodes.json"))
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

    /// 解码失败把原文件隔离保留（.corrupt），下次 persist 不销毁可恢复数据
    private static func loadList<T: Decodable>(_ url: URL) -> [T] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let list = try? JSONDecoder().decode([T].self, from: data) { return list }
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.moveItem(
            at: url, to: url.appendingPathExtension("corrupt-\(stamp)"))
        return []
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
        // 缓存键用字节数+更新时间，避免每次 body 对整份 YAML 哈希
        let stamp = "\(profile.configYAML.utf8.count)-\(profile.updatedAt.timeIntervalSince1970)"
        if let cached = localCache[profile.id], cached.stamp == stamp {
            return cached.result
        }
        let result = LocalProxies.parse(profile.configYAML)
        localCache[profile.id] = (stamp, result)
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
            writeProtected(data, to: fileURL("subscriptions.json"))
        }
    }

    private func persistManual() {
        if let data = try? JSONEncoder().encode(manualNodes) {
            writeProtected(data, to: fileURL("manual-nodes.json"))
        }
    }

    // MARK: - 订阅导入/管理

    /// 从订阅链接下载。UA 用 clash-verge 标识：不少机场面板按 UA 分发格式，
    /// Clash 系 UA 才返回 Clash YAML + subscription-userinfo，自家 UA 会拿到
    /// base64 节点列表（那种也能认，见 normalizeSubscriptionContent）。
    @discardableResult
    func importFromURL(_ urlString: String, preserveSelection: Bool = false,
                       source: String = "订阅导入") async throws -> Subscription {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme ?? ""), url.host != nil else {
            throw StoreError.badURL
        }
        var request = URLRequest(url: url)
        request.setValue("clash-verge/v2.0.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard data.count <= 20 * 1024 * 1024 else { throw StoreError.notClashConfig }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StoreError.downloadFailed((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw StoreError.notClashConfig
        }
        let info = SubscriptionUserInfo.parse(http.value(forHTTPHeaderField: "subscription-userinfo"))
        let name = Self.contentDispositionName(from: http)
            ?? Self.profileTitle(from: http) ?? url.host ?? "订阅"
        let yaml = try validatedYAML(from: text, source: source, profileName: name)
        return upsert(Subscription(name: name, urlString: trimmed, configYAML: yaml,
                                   upload: info.upload, download: info.download,
                                   total: info.total, expire: info.expire,
                                   kind: .subscription), preserveSelection: preserveSelection)
    }

    func importFromFile(name: String, yaml: String) throws {
        let validated = try validatedYAML(from: yaml, source: "文件导入", profileName: name)
        upsert(Subscription(name: name, urlString: nil, configYAML: validated, kind: .file))
    }

    /// 归一化 + 结构化校验：坏节点隔离后存可用部分并留报告；
    /// 全部不可用时抛错且不触碰已存配置（刷新失败保留旧订阅）。
    private func validatedYAML(from text: String, source: String,
                               profileName: String) throws -> String {
        switch Self.normalizeSubscriptionContent(text) {
        case .notConfig:
            throw StoreError.notClashConfig
        case .allLinksInvalid(let linkIssues):
            var report = ConfigValidationReport(source: source, profileName: profileName)
            report.totalNodes = linkIssues.count
            report.isolatedNodes = linkIssues.count
            report.issues = linkIssues
            report.fatal = "全部 \(linkIssues.count) 条节点链接都解析不了，没有可用节点"
            noteValidationReport(report)
            throw StoreError.allNodesInvalid(report.summary)
        case .config(let yaml, let linkIssues):
            let validated = ConfigValidation.validate(
                yaml, source: source, profileName: profileName)
            var report = validated.report
            if !linkIssues.isEmpty {
                // 链接列表里解析失败/重名改名的条目并入同一份报告，不吞错
                report.issues = linkIssues + report.issues
                let failed = linkIssues.filter { $0.level == .isolated }.count
                report.totalNodes += failed
                report.isolatedNodes += failed
            }
            noteValidationReport(report)
            guard report.isUsable else {
                throw StoreError.allNodesInvalid(report.summary)
            }
            return validated.yaml
        }
    }

    func refresh(_ sub: Subscription) async throws {
        guard let urlString = sub.urlString else { return }
        let updated = try await importFromURL(urlString, preserveSelection: true,
                                              source: "订阅刷新")
        // 旧名只是域名（旧版没取到文件名）时采用新名；用户改过的名字保留
        let host = URL(string: urlString)?.host
        if updated.name != sub.name, sub.name != host {
            rename(id: updated.id, to: sub.name)
        }
    }

    func delete(_ sub: Subscription) {
        subscriptions.removeAll(where: { $0.id == sub.id })
        if selectedID == sub.id { selectedID = subscriptions.first?.id }
        selections[sub.id.uuidString] = nil
        if let data = try? JSONEncoder().encode(selections) {
            UserDefaults.standard.set(data, forKey: "nodeSelections")
        }
        localCache[sub.id] = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(
            withIdentifiers: ["expire-\(sub.id.uuidString)", "traffic-\(sub.id.uuidString)"])
        persist()
    }

    /// 配置卡拖拽排序：把 id 移到 targetID 所在位置，立即持久化。
    /// 顺序只影响节点页卡片排列，不影响当前选中与连接。
    func moveSubscription(id: UUID, to targetID: UUID) {
        guard id != targetID,
              let from = subscriptions.firstIndex(where: { $0.id == id }),
              let to = subscriptions.firstIndex(where: { $0.id == targetID })
        else { return }
        let item = subscriptions.remove(at: from)
        subscriptions.insert(item, at: to)
        persist()
    }

    /// 配置卡左右移一格（拖拽的无障碍兜底）
    func moveSubscription(id: UUID, by offset: Int) {
        guard let from = subscriptions.firstIndex(where: { $0.id == id })
        else { return }
        let to = from + offset
        guard subscriptions.indices.contains(to) else { return }
        subscriptions.swapAt(from, to)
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
    private func upsert(_ sub: Subscription, preserveSelection: Bool = false) -> Subscription {
        if let idx = subscriptions.firstIndex(where: { $0.urlString != nil && $0.urlString == sub.urlString }) {
            var merged = sub
            merged.id = subscriptions[idx].id
            merged.autoUpdateHours = subscriptions[idx].autoUpdateHours
            // 面板偶发不带 subscription-userinfo 时保留旧流量/到期，不清零
            if merged.total == 0, subscriptions[idx].total > 0 {
                merged.upload = subscriptions[idx].upload
                merged.download = subscriptions[idx].download
                merged.total = subscriptions[idx].total
                merged.expire = subscriptions[idx].expire
            }
            subscriptions[idx] = merged
            if !preserveSelection { selectedID = merged.id }
            persist()
            return merged
        }
        subscriptions.append(sub)
        selectedID = sub.id
        persist()
        return sub
    }

    // MARK: - 手动节点

    @discardableResult
    func addManualNode(link: String) throws -> ManualNode {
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
        return node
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

    // MARK: - 本地备份/恢复

    /// 组装当前全部数据为备份载荷（含订阅 token/节点密码，敏感）
    func makeBackupPayload(settings: AppSettings, appearance: String?,
                           homeCardStyle: String?, proxyMode: String?,
                           accentSeed: String? = nil,
                           homeBlockOrder: String? = nil,
                           homeBlockHidden: String? = nil) -> BackupPayload {
        var payload = BackupPayload()
        payload.exportedAt = Date()
        payload.appVersion = BackupService.appVersionText
        payload.subscriptions = subscriptions
        payload.manualNodes = manualNodes
        payload.settings = settings
        payload.selectedSubscriptionID = selectedID?.uuidString
        payload.selections = selections
        payload.appearance = appearance
        payload.homeCardStyle = homeCardStyle
        payload.proxyMode = proxyMode
        payload.accentSeed = accentSeed
        payload.homeBlockOrder = homeBlockOrder
        payload.homeBlockHidden = homeBlockHidden
        return payload
    }

    /// 落地已校验的备份：先把现数据存恢复前快照，再原子写订阅/手动
    /// 节点文件，最后才换内存状态；任一步抛错现有数据保持原样
    /// （快照在手可回滚）。设置/外观/模式由调用方随后应用。
    func applyBackup(_ prepared: PreparedBackup, snapshot: BackupPayload) throws {
        try BackupService.savePreRestoreSnapshot(snapshot)
        let payload = prepared.payload
        let subscriptionsData = try JSONEncoder().encode(payload.subscriptions)
        let manualData = try JSONEncoder().encode(payload.manualNodes)
        try subscriptionsData.write(
            to: fileURL("subscriptions.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        Self.protect(fileURL("subscriptions.json"))
        try manualData.write(
            to: fileURL("manual-nodes.json"),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        Self.protect(fileURL("manual-nodes.json"))

        subscriptions = payload.subscriptions
        manualNodes = payload.manualNodes
        selections = payload.selections
        if let data = try? JSONEncoder().encode(selections) {
            UserDefaults.standard.set(data, forKey: "nodeSelections")
        }
        localCache.removeAll()
        // 选中项：备份里的选择若仍存在则恢复，否则退到第一个订阅/手动节点
        let restoredID = payload.selectedSubscriptionID.flatMap(UUID.init(uuidString:))
        if let restoredID, restoredID == ManualConfig.profileID, !manualNodes.isEmpty {
            selectedID = restoredID
        } else if let restoredID, subscriptions.contains(where: { $0.id == restoredID }) {
            selectedID = restoredID
        } else {
            selectedID = subscriptions.first?.id
                ?? (manualNodes.isEmpty ? nil : ManualConfig.profileID)
        }
        if let report = prepared.validationReports.last {
            noteValidationReport(report)
        }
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
                if expire > Date() {
                    // 距到期已不足 3 天：近时提醒，不再永不提醒
                    let effectiveFire = max(fireDate, Date().addingTimeInterval(60))
                    let content = UNMutableNotificationContent()
                    content.title = "订阅快到期"
                    content.body = "\(sub.name) 将于 \(Format.date(expire)) 到期"
                    let comps = Calendar.current.dateComponents(
                        [.year, .month, .day, .hour, .minute, .second], from: effectiveFire)
                    let request = UNNotificationRequest(
                        identifier: "expire-\(sub.id.uuidString)", content: content,
                        trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
                    try? await center.add(request)
                }
            }
            // 流量不足 24 小时内同订阅只提醒一次，不每次打开都排
            let trafficKey = "trafficNotified-\(sub.id.uuidString)"
            let lastTraffic = UserDefaults.standard.double(forKey: trafficKey)
            if sub.total > 0, Double(sub.remainingBytes) / Double(sub.total) < 0.1,
               Date().timeIntervalSince1970 - lastTraffic > 24 * 3600 {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: trafficKey)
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

    enum NormalizeResult {
        case config(yaml: String, linkIssues: [ConfigValidationReport.Issue])
        case allLinksInvalid([ConfigValidationReport.Issue])
        case notConfig
    }

    /// 订阅内容归一化：Clash YAML 原样；base64 节点列表或明文链接列表
    /// 解码逐行走手动节点解析，拼成 Clash YAML（节点选择组 + MATCH）。
    /// 两种格式都认，不依赖机场按 UA 分发的运气。链接解析失败/重名
    /// 改名都记入 linkIssues 随校验报告展示，不静默丢弃。
    static func normalizeSubscriptionContent(_ text: String) -> NormalizeResult {
        if looksLikeClashConfig(text) { return .config(yaml: text, linkIssues: []) }
        var lines = linkLines(in: text)
        if lines.isEmpty {
            let compact = text.filter { !$0.isWhitespace }
            if let data = base64Data(compact),
               let decoded = String(data: data, encoding: .utf8) {
                if looksLikeClashConfig(decoded) {
                    return .config(yaml: decoded, linkIssues: [])
                }
                lines = linkLines(in: decoded)
            }
        }
        guard !lines.isEmpty else { return .notConfig }
        var nodes: [ManualNode] = []
        var usedNames: Set<String> = []
        var linkIssues: [ConfigValidationReport.Issue] = []
        for (index, line) in lines.enumerated() {
            var node: ManualNode
            do {
                node = try NodeLinkParser.parse(line)
            } catch {
                linkIssues.append(.init(
                    level: .isolated, node: nil, code: "link-parse-failed",
                    message: "第 \(index + 1) 条节点链接解析失败，已隔离：\(error.localizedDescription)"))
                continue
            }
            if usedNames.contains(node.name) {
                var suffix = 2
                while usedNames.contains("\(node.name) \(suffix)") { suffix += 1 }
                let newName = "\(node.name) \(suffix)"
                linkIssues.append(.init(
                    level: .warning, node: node.name, code: "link-duplicate-name",
                    message: "节点「\(node.name)」重名，已改名为「\(newName)」"))
                node.proxyYAML = replacingName(in: node.proxyYAML, with: newName)
                node.name = newName
            }
            for warning in node.warnings {
                linkIssues.append(.init(
                    level: .warning, node: node.name, code: "link-unknown-param",
                    message: "节点「\(node.name)」\(warning)"))
            }
            usedNames.insert(node.name)
            nodes.append(node)
        }
        guard !nodes.isEmpty else { return .allLinksInvalid(linkIssues) }
        var out: [String] = ["proxies:"]
        out += nodes.map { "  - \($0.proxyYAML)" }
        out.append("proxy-groups:")
        out.append("  - name: 节点选择")
        out.append("    type: select")
        out.append("    proxies:")
        out += nodes.map { "      - \"\(escapeYAML($0.name))\"" }
        out.append("rules:")
        out.append("  - MATCH,节点选择")
        return .config(yaml: out.joined(separator: "\n"), linkIssues: linkIssues)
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
        case allNodesInvalid(String)

        var errorDescription: String? {
            switch self {
            case .badURL: return "链接格式不对"
            case .downloadFailed(let code): return "订阅下载失败（HTTP \(code)）"
            case .notClashConfig: return "下载到的不是 Clash 配置，确认链接是 Clash 订阅"
            case .allNodesInvalid(let summary):
                return "\(summary)。原有配置未被覆盖，详情见日志页最近校验报告"
            }
        }
    }
}
