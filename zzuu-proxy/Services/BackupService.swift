import Foundation

/// 本地备份文件格式（JSON）：订阅、手动节点、设置（含自定义规则与
/// 模板覆写）、节点选择、外观与模式。只走系统分享/文件选择，
/// 无 WebDAV/iCloud。备份含订阅链接 token 与节点密码，属敏感文件，
/// 导出前 UI 必须明示；恢复前快照存受保护目录并排除系统备份。
struct BackupPayload: Codable {
    static let formatTag = "zzuu-proxy-backup"
    static let currentVersion = 1

    var format: String = BackupPayload.formatTag
    var version: Int = BackupPayload.currentVersion
    var exportedAt: Date = Date()
    var appVersion: String = ""
    var subscriptions: [Subscription] = []
    var manualNodes: [ManualNode] = []
    var settings: AppSettings = AppSettings()
    var selectedSubscriptionID: String?
    var selections: [String: [String: String]] = [:]
    var appearance: String?
    var homeCardStyle: String?
    var proxyMode: String?
    var accentSeed: String?
    var homeBlockOrder: String?
    var homeBlockHidden: String?

    // 逐字段容错：旧备份缺新字段不整份失败（format/version 单独严格校验）
    init() {}
    private enum CodingKeys: String, CodingKey {
        case format, version, exportedAt, appVersion, subscriptions, manualNodes
        case settings, selectedSubscriptionID, selections, appearance
        case homeCardStyle, proxyMode, accentSeed, homeBlockOrder, homeBlockHidden
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? ""
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 0
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        subscriptions = try c.decodeIfPresent([Subscription].self, forKey: .subscriptions) ?? []
        manualNodes = try c.decodeIfPresent([ManualNode].self, forKey: .manualNodes) ?? []
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        selectedSubscriptionID = try c.decodeIfPresent(String.self, forKey: .selectedSubscriptionID)
        selections = try c.decodeIfPresent([String: [String: String]].self, forKey: .selections) ?? [:]
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance)
        homeCardStyle = try c.decodeIfPresent(String.self, forKey: .homeCardStyle)
        proxyMode = try c.decodeIfPresent(String.self, forKey: .proxyMode)
        accentSeed = try c.decodeIfPresent(String.self, forKey: .accentSeed)
        homeBlockOrder = try c.decodeIfPresent(String.self, forKey: .homeBlockOrder)
        homeBlockHidden = try c.decodeIfPresent(String.self, forKey: .homeBlockHidden)
    }
}

/// 校验通过、可预览可落地的备份：坏订阅已剔除并记警告，
/// 每份订阅配置已过 ConfigValidation 隔离坏节点。
struct PreparedBackup {
    var payload: BackupPayload
    var warnings: [String] = []
    /// 各订阅校验报告（有问题才收），恢复后最近一份进日志页
    var validationReports: [ConfigValidationReport] = []

    var enabledRuleCount: Int { payload.settings.customRules.filter(\.enabled).count }
    var hasTemplate: Bool {
        !payload.settings.templateYAML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum BackupError: LocalizedError {
    case notBackupFile
    case unsupportedVersion(Int)
    case tooLarge
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .notBackupFile:
            return "这不是 zzuu-proxy 备份文件（格式标记不对）"
        case .unsupportedVersion(let version):
            return "备份文件版本 \(version) 比当前 App 支持的 \(BackupPayload.currentVersion) 新，请先更新 App 再恢复"
        case .tooLarge:
            return "备份文件过大（超过 50 MB），拒绝导入"
        case .unreadable(let detail):
            return "备份文件读不了：\(detail)"
        }
    }
}

enum BackupService {
    static let maxFileBytes = 50 * 1024 * 1024

    static var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    // MARK: - 编解码

    static func encode(_ payload: BackupPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }

    /// 解码 + 格式/版本校验 + 内容净化。任何一步失败都抛错，
    /// 调用方此时还没动现有数据。
    static func prepare(_ data: Data) throws -> PreparedBackup {
        guard data.count <= maxFileBytes else { throw BackupError.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let raw: BackupPayload
        do {
            raw = try decoder.decode(BackupPayload.self, from: data)
        } catch {
            throw BackupError.unreadable("JSON 解析失败，可能文件已损坏")
        }
        guard raw.format == BackupPayload.formatTag else { throw BackupError.notBackupFile }
        guard raw.version >= 1, raw.version <= BackupPayload.currentVersion else {
            throw BackupError.unsupportedVersion(raw.version)
        }

        var payload = raw
        var warnings: [String] = []
        var reports: [ConfigValidationReport] = []

        // 订阅：逐份校验隔离坏节点；全坏的整份跳过并警告，不拖垮整包恢复
        var seenIDs: Set<UUID> = []
        var seenURLs: Set<String> = []
        var subscriptions: [Subscription] = []
        for var sub in payload.subscriptions {
            if sub.kind == .manual { continue }  // 手动节点单独存，不进订阅表
            if seenIDs.contains(sub.id) { sub.id = UUID() }
            seenIDs.insert(sub.id)
            if let url = sub.urlString, !url.isEmpty {
                if seenURLs.contains(url) {
                    warnings.append("订阅「\(sub.name)」链接与另一份重复，已跳过")
                    continue
                }
                seenURLs.insert(url)
            }
            let validated = ConfigValidation.validate(
                sub.configYAML, source: "备份恢复", profileName: sub.name)
            if validated.report.isUsable {
                sub.configYAML = validated.yaml
                subscriptions.append(sub)
                if !validated.report.issues.isEmpty { reports.append(validated.report) }
            } else {
                warnings.append("订阅「\(sub.name)」\(validated.report.summary)，恢复时已跳过这份")
                reports.append(validated.report)
            }
        }
        payload.subscriptions = subscriptions

        // 手动节点：同名只留第一个，空链接/空配置剔除
        var seenNames: Set<String> = []
        var manualNodes: [ManualNode] = []
        for node in payload.manualNodes {
            guard !node.name.isEmpty, !node.proxyYAML.isEmpty else {
                warnings.append("有一条手动节点缺名称或配置，已跳过")
                continue
            }
            if seenNames.contains(node.name) {
                warnings.append("手动节点「\(node.name)」重名，已跳过后出现的")
                continue
            }
            seenNames.insert(node.name)
            manualNodes.append(node)
        }
        payload.manualNodes = manualNodes

        // 设置钳制；模板语法有问题只警告不丢弃（模板页可改）
        payload.settings.sanitize()
        if let problem = ConfigOverride.validateTemplate(payload.settings.templateYAML) {
            warnings.append("模板覆写有语法问题（\(problem)），恢复后请到模板页修正")
        }
        // 自定义规则去重 id
        var ruleIDs: Set<UUID> = []
        for index in payload.settings.customRules.indices {
            if ruleIDs.contains(payload.settings.customRules[index].id) {
                payload.settings.customRules[index].id = UUID()
            }
            ruleIDs.insert(payload.settings.customRules[index].id)
        }

        if let appearance = payload.appearance,
           !["system", "light", "dark"].contains(appearance) {
            payload.appearance = nil
        }
        if let mode = payload.proxyMode, ProxyMode(rawValue: mode) == nil {
            payload.proxyMode = nil
        }
        return PreparedBackup(payload: payload, warnings: warnings,
                              validationReports: reports)
    }

    // MARK: - 导出文件（临时目录，分享完由 UI 删除）

    static func exportFileName(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "zzuu-proxy-backup-\(formatter.string(from: date)).json"
    }

    static func writeExportFile(_ payload: BackupPayload) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(exportFileName(date: payload.exportedAt))
        try encode(payload).write(to: url, options: [.atomic])
        return url
    }

    // MARK: - 恢复前快照（覆盖前自动留底，可一键回滚）

    private static var snapshotURL: URL {
        SubscriptionStore.storageDir.appendingPathComponent("pre-restore-backup.json")
    }

    static func savePreRestoreSnapshot(_ payload: BackupPayload) throws {
        try encode(payload).write(
            to: snapshotURL,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        SubscriptionStore.protect(snapshotURL)
    }

    static func preRestoreSnapshot() -> BackupPayload? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(BackupPayload.self, from: data)
    }
}
