import Foundation

/// 配置校验报告：订阅导入/刷新/文件导入/连接前/备份恢复时做结构化校验。
/// 坏节点隔离（从 proxies 剔除、组内引用一并摘掉）其余照常可用，
/// 每条问题结构化记录（哪条节点、什么问题），不整份失败、不吞错；
/// 全部节点都坏才明确失败。学 Concord 的「隔离+结构化警告」思路，自研实现。
///
/// 与现有层衔接：校验在 ConfigOverride 覆写/净化之前对订阅原文做，
/// 净化（BOM/CRLF/Tab）复用 ConfigOverride.sanitize，结构自检复用
/// structuralProblems；托管键仍由覆写层与安全兜底剥除，校验层不碰托管键，
/// 也不把任何字段值（密码/token/服务器地址）写进报告。
struct ConfigValidationReport: Codable, Equatable, Identifiable {
    struct Issue: Codable, Equatable, Identifiable {
        enum Level: String, Codable {
            case isolated   // 坏节点/坏组已隔离剔除
            case warning    // 保留但有问题（引用摘除、结构问题等）
        }
        var id: UUID = UUID()
        var level: Level
        /// 出问题的节点/组名；解析不出名字时为 nil（message 里写序号）
        var node: String?
        /// 稳定问题码，便于日志核对
        var code: String
        var message: String
    }

    var id: UUID = UUID()
    var at: Date = Date()
    /// 校验时机：订阅导入 / 订阅刷新 / 文件导入 / 连接前 / 热切换 / 备份恢复
    var source: String
    var profileName: String
    var totalNodes: Int = 0
    var keptNodes: Int = 0
    var isolatedNodes: Int = 0
    var issues: [Issue] = []
    /// 非 nil = 全部不可用，调用方必须明确失败且不覆盖现有配置
    var fatal: String?

    var warningCount: Int { issues.filter { $0.level == .warning }.count }
    var isUsable: Bool { fatal == nil }

    var summary: String {
        if let fatal { return "校验失败：\(fatal)" }
        if totalNodes == 0 {
            return warningCount > 0
                ? "本地无节点（proxy-providers 拉取），\(warningCount) 条警告"
                : "本地无节点（proxy-providers 拉取）"
        }
        var text = "共 \(totalNodes) 个节点，\(keptNodes) 个可用"
        if isolatedNodes > 0 { text += "，隔离 \(isolatedNodes) 个坏节点" }
        if warningCount > 0 { text += "，\(warningCount) 条警告" }
        if isolatedNodes == 0, warningCount == 0 { text += "，校验通过" }
        return text
    }

    /// 日志页/复制日志用的纯文本版（不含任何凭据）
    var plainText: String {
        let stamp = DateFormatter.localizedString(from: at, dateStyle: .medium,
                                                  timeStyle: .medium)
        var lines = ["[\(stamp)] \(source) · \(profileName)：\(summary)"]
        for issue in issues {
            let tag = issue.level == .isolated ? "隔离" : "警告"
            lines.append("- [\(tag)] \(issue.message)")
        }
        return lines.joined(separator: "\n")
    }
}

enum ConfigValidation {
    struct Result {
        /// 校验后可用的 YAML（坏节点已隔离）；fatal 时为净化后原文，调用方不得使用
        var yaml: String
        var report: ConfigValidationReport
    }

    // MARK: - 最近一次报告落盘（日志页可查，含节点名不含凭据，受保护存储）

    private static var reportFileURL: URL {
        SubscriptionStore.storageDir.appendingPathComponent("validation-report.json")
    }

    static func saveLast(_ report: ConfigValidationReport) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(report) else { return }
        try? data.write(to: reportFileURL,
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        SubscriptionStore.protect(reportFileURL)
    }

    static func lastReport() -> ConfigValidationReport? {
        guard let data = try? Data(contentsOf: reportFileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ConfigValidationReport.self, from: data)
    }

    // MARK: - 已知类型（Mihomo 出站；清单放宽，新协议不误杀）

    private static let knownTypes: Set<String> = [
        "direct", "reject", "reject-drop", "compatible", "pass", "dns", "rematch",
        "http", "socks5", "ss", "ssr", "vmess", "vless", "trojan",
        "hysteria", "hysteria2", "tuic", "anytls", "snell", "wireguard",
        "ssh", "mieru", "sudoku", "masque", "trusttunnel", "tailscale",
        "openvpn", "gost-relay", "shadowquic",
    ]
    /// 不需要 server/port 的内置类节点
    private static let noServerTypes: Set<String> = [
        "direct", "reject", "reject-drop", "compatible", "pass", "dns", "rematch",
    ]
    /// 各协议必填字段（任一字段组满足即可，组内为「或」）
    private static let requiredFields: [String: [[String]]] = [
        "ss": [["cipher"], ["password"]],
        "ssr": [["cipher"], ["password"], ["protocol"], ["obfs"]],
        "vmess": [["uuid"]],
        "vless": [["uuid"]],
        "trojan": [["password"]],
        "hysteria": [["auth-str", "auth"]],
        "hysteria2": [["password"]],
        "tuic": [["uuid"], ["password"]],
        "anytls": [["password"]],
        "snell": [["psk"]],
        "wireguard": [["private-key"], ["public-key", "peers"]],
        "mieru": [["username"], ["password"], ["port-range", "port"]],
        "ssh": [["username"], ["password", "private-key"]],
    ]
    private static let builtinNames: Set<String> = [
        "DIRECT", "REJECT", "REJECT-DROP", "COMPATIBLE", "PASS", "GLOBAL",
    ]
    private static let knownGroupTypes: Set<String> = [
        "select", "url-test", "fallback", "load-balance", "relay", "smart",
    ]
    private static let maxIssues = 200

    // MARK: - 主入口

    static func validate(_ yaml: String, source: String, profileName: String) -> Result {
        let clean = ConfigOverride.sanitize(yaml)
        var report = ConfigValidationReport(source: source, profileName: profileName)
        var issues: [ConfigValidationReport.Issue] = []
        func add(_ level: ConfigValidationReport.Issue.Level, node: String?,
                 code: String, message: String) {
            guard issues.count < maxIssues else { return }
            issues.append(.init(level: level, node: node, code: code, message: message))
        }

        let blocks = ConfigOverride.parseBlocks(clean)
        let hasProviders = blocks.contains { $0.key == "proxy-providers" }

        // 结构自检问题作为警告并入（缺 proxies 由下方专门处理，不重复报）
        for problem in ConfigOverride.structuralProblems(clean)
        where !problem.hasPrefix("缺 proxies") {
            add(.warning, node: nil, code: "structural", message: "结构问题：\(problem)")
        }

        // ---- proxies 逐节点校验 ----
        var keptNames: Set<String> = []
        var isolatedNames: Set<String> = []
        var hasAnchorNodes = false
        var changed = false
        var newBlocks = blocks

        if let proxiesIndex = blocks.firstIndex(where: { $0.key == "proxies" }) {
            let block = blocks[proxiesIndex]
            let inline = inlineListItems(headerLine: block.lines.first ?? "")
            if let inline {
                // proxies: [{...}, {...}] 单行 flow 列表
                var keptRaw: [String] = []
                for (offset, raw) in inline.enumerated() {
                    report.totalNodes += 1
                    let fields = flowItemFields(raw)
                    if fields == nil { hasAnchorNodes = true }
                    if let problem = nodeProblem(fields: fields, index: offset + 1,
                                                 keptNames: keptNames) {
                        report.isolatedNodes += 1
                        if let name = fields?["name"] { isolatedNames.insert(name) }
                        add(.isolated, node: fields?["name"], code: problem.code,
                            message: problem.message)
                        changed = true
                    } else {
                        if let name = fields?["name"] { keptNames.insert(name) }
                        keptRaw.append(raw)
                    }
                }
                report.keptNodes = keptRaw.count
                if changed {
                    newBlocks[proxiesIndex].lines =
                        ["proxies: [\(keptRaw.joined(separator: ", "))]"]
                }
            } else {
                let items = splitItems(block.lines)
                var removeRanges: [Range<Int>] = []
                for (offset, item) in items.enumerated() {
                    report.totalNodes += 1
                    let fields = itemFields(item, lines: block.lines)
                    if fields == nil { hasAnchorNodes = true }
                    if let problem = nodeProblem(fields: fields, index: offset + 1,
                                                 keptNames: keptNames) {
                        report.isolatedNodes += 1
                        if let name = fields?["name"] { isolatedNames.insert(name) }
                        add(.isolated, node: fields?["name"], code: problem.code,
                            message: problem.message)
                        removeRanges.append(item.range)
                        changed = true
                    } else if let name = fields?["name"] {
                        keptNames.insert(name)
                    }
                }
                report.keptNodes = report.totalNodes - report.isolatedNodes
                if !removeRanges.isEmpty {
                    var lines = block.lines
                    for range in removeRanges.sorted(by: { $0.lowerBound > $1.lowerBound }) {
                        lines.removeSubrange(range)
                    }
                    if report.keptNodes == 0, hasProviders {
                        lines = ["proxies: []"]
                    }
                    newBlocks[proxiesIndex].lines = lines
                }
            }
        }

        if report.totalNodes == 0 {
            if hasProviders {
                add(.warning, node: nil, code: "providers-only",
                    message: "节点由 proxy-providers 拉取，本地无法逐个校验，连接后以内核为准")
            } else {
                report.fatal = "配置里没有可用节点（缺 proxies 或节点列表为空）"
            }
        } else if report.keptNodes == 0, !hasProviders {
            report.fatal = "全部 \(report.totalNodes) 个节点都有问题，已全部隔离，没有可用节点"
        } else if report.keptNodes == 0, hasProviders {
            add(.warning, node: nil, code: "providers-fallback",
                message: "本地节点已全部隔离，仅剩 proxy-providers 拉取的节点")
        }
        if hasAnchorNodes, report.fatal == nil {
            add(.warning, node: nil, code: "anchor-node",
                message: "有锚点引用节点（*anchor）无法本地校验，已原样保留")
        }

        // ---- proxy-groups 校验 + 引用清理 ----
        // 有 providers/锚点节点时，未知引用可能来自外部拉取，只摘已隔离的；
        // 否则未知引用必然让内核报错，一并摘除并警告。
        let stripUnknown = !hasProviders && !hasAnchorNodes
        var keptGroupNames: Set<String> = []
        var isolatedGroupNames: Set<String> = []
        if report.fatal == nil,
           let groupsIndex = newBlocks.firstIndex(where: { $0.key == "proxy-groups" }) {
            let block = newBlocks[groupsIndex]
            if inlineListItems(headerLine: block.lines.first ?? "") != nil {
                add(.warning, node: nil, code: "groups-inline",
                    message: "proxy-groups 为单行写法，未做组内引用清理")
            } else {
                let items = splitItems(block.lines)
                // 第一遍：逐组定去留（同名只留第一个可用组）
                var groupInfo: [(item: RawItem, name: String?, keep: Bool)] = []
                for (offset, item) in items.enumerated() {
                    let fields = itemFields(item, lines: block.lines)
                    let name = fields?["name"]
                    var keep = false
                    if let fields, let name, !name.isEmpty {
                        let type = (fields["type"] ?? "").lowercased()
                        if keptGroupNames.contains(name) {
                            add(.isolated, node: name, code: "group-duplicate",
                                message: "代理组「\(name)」重名，后出现的同名组已隔离")
                        } else if !type.isEmpty, !knownGroupTypes.contains(type) {
                            isolatedGroupNames.insert(name)
                            add(.isolated, node: name, code: "group-unknown-type",
                                message: "代理组「\(name)」类型 \(fields["type"] ?? "") 内核不支持，已隔离该组")
                        } else {
                            keptGroupNames.insert(name)
                            keep = true
                        }
                    } else {
                        add(.isolated, node: nil, code: "group-missing-name",
                            message: "第 \(offset + 1) 个代理组缺 name，已隔离该组")
                    }
                    groupInfo.append((item, name, keep))
                }
                // 同名坏节点被隔离、好节点保留时名字仍活着，引用不能摘
                isolatedNames.subtract(keptNames)
                isolatedGroupNames.subtract(keptGroupNames)
                // 第二遍：清理成员引用、空组补 DIRECT、摘除隔离组
                var lines = block.lines
                var edits: [(range: Range<Int>, replacement: [String])] = []
                for info in groupInfo {
                    let itemLines = Array(block.lines[info.item.range])
                    guard info.keep, let name = info.name else {
                        edits.append((info.item.range, []))
                        changed = true
                        continue
                    }
                    let cleaned = cleanGroupMembers(
                        itemLines: itemLines, groupName: name,
                        keptNames: keptNames, keptGroupNames: keptGroupNames,
                        isolatedNames: isolatedNames.union(isolatedGroupNames),
                        stripUnknown: stripUnknown, add: add)
                    if cleaned != itemLines {
                        edits.append((info.item.range, cleaned))
                        changed = true
                    }
                }
                for edit in edits.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
                    lines.replaceSubrange(edit.range, with: edit.replacement)
                }
                newBlocks[groupsIndex].lines = lines
            }
        }

        // ---- rules 里指向已隔离组/节点的策略改 DIRECT（只认精确命中）----
        isolatedNames.subtract(keptNames)
        isolatedGroupNames.subtract(keptGroupNames)
        let deadPolicies = isolatedNames.union(isolatedGroupNames)
        if report.fatal == nil, !deadPolicies.isEmpty,
           let rulesIndex = newBlocks.firstIndex(where: { $0.key == "rules" }) {
            var lines = newBlocks[rulesIndex].lines
            for index in lines.indices {
                let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("- ") else { continue }
                let body = String(trimmed.dropFirst(2))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                var parts = body.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let policyIndex = parts.first?.uppercased() == "MATCH" ? 1 : 2
                guard parts.count > policyIndex,
                      deadPolicies.contains(parts[policyIndex]) else { continue }
                let dead = parts[policyIndex]
                parts[policyIndex] = "DIRECT"
                let indent = String(lines[index].prefix(while: { $0 == " " }))
                lines[index] = "\(indent)- \(parts.joined(separator: ","))"
                changed = true
                add(.warning, node: dead, code: "rule-policy-dead",
                    message: "规则指向已隔离的「\(dead)」，该规则策略已改 DIRECT")
            }
            newBlocks[rulesIndex].lines = lines
        }

        if issues.count >= maxIssues {
            issues.append(.init(level: .warning, node: nil, code: "truncated",
                                message: "问题过多，报告只列前 \(maxIssues) 条"))
        }
        report.issues = issues

        guard changed, report.fatal == nil else {
            return Result(yaml: clean, report: report)
        }
        // 重组：保留首个顶层键之前的注释行，块间空行归一
        var out: [String] = []
        for line in clean.components(separatedBy: "\n") {
            if ConfigOverride.topLevelKey(of: line) != nil { break }
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { out.append(line) }
        }
        for block in newBlocks where !block.lines.isEmpty {
            out += block.lines
        }
        return Result(yaml: out.joined(separator: "\n") + "\n", report: report)
    }

    // MARK: - 单节点问题判定（nil = 可用）

    private static func nodeProblem(fields: [String: String]?, index: Int,
                                    keptNames: Set<String>)
        -> (code: String, message: String)? {
        guard let fields else { return nil }  // 锚点引用：保留，另有警告
        let name = fields["name"]?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty else {
            return ("missing-name", "第 \(index) 个节点缺 name，已隔离")
        }
        if builtinNames.contains(name) {
            return ("builtin-name", "节点「\(name)」与内置策略重名，已隔离")
        }
        if keptNames.contains(name) {
            return ("duplicate-name", "节点「\(name)」重名，后出现的同名节点已隔离")
        }
        let rawType = fields["type"]?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !rawType.isEmpty else {
            return ("missing-type", "节点「\(name)」缺 type，已隔离")
        }
        let type = rawType.lowercased()
        guard knownTypes.contains(type) else {
            return ("unknown-type", "节点「\(name)」类型 \(rawType) 内核不支持，已隔离")
        }
        // wireguard 多 peer 形态 server/port 在 peers 里，顶层可缺
        let peersForm = type == "wireguard" && fields["peers"] != nil
        if !noServerTypes.contains(type), !peersForm {
            let server = fields["server"]?.trimmingCharacters(in: .whitespaces) ?? ""
            if server.isEmpty {
                return ("missing-server", "节点「\(name)」缺 server，已隔离")
            }
            if server.contains(" ") || server.contains("\t") {
                return ("bad-server", "节点「\(name)」server 含空格不合法，已隔离")
            }
            // mieru 用 port-range 代替 port
            if !(type == "mieru" && !(fields["port-range"] ?? "").isEmpty) {
                let portText = fields["port"]?.trimmingCharacters(in: .whitespaces) ?? ""
                if portText.isEmpty {
                    return ("missing-port", "节点「\(name)」缺 port，已隔离")
                }
                guard let port = Int(portText), (1...65535).contains(port) else {
                    return ("bad-port",
                            "节点「\(name)」port \(portText) 不合法（应在 1–65535），已隔离")
                }
            }
        }
        for group in requiredFields[type] ?? [] {
            let satisfied = group.contains {
                !(fields[$0]?.trimmingCharacters(in: .whitespaces) ?? "").isEmpty
                    || fields[$0] != nil && $0 == "peers"
            }
            if !satisfied {
                return ("missing-field",
                        "节点「\(name)」缺 \(group.joined(separator: "/")) 字段，已隔离")
            }
        }
        return nil
    }

    // MARK: - 组内成员清理

    private static func cleanGroupMembers(
        itemLines: [String], groupName: String,
        keptNames: Set<String>, keptGroupNames: Set<String>,
        isolatedNames: Set<String>, stripUnknown: Bool,
        add: (ConfigValidationReport.Issue.Level, String?, String, String) -> Void
    ) -> [String] {
        func memberProblem(_ member: String) -> String? {
            if isolatedNames.contains(member) {
                return "代理组「\(groupName)」引用了已隔离的「\(member)」，已摘除该引用"
            }
            if stripUnknown, !keptNames.contains(member),
               !keptGroupNames.contains(member), !builtinNames.contains(member) {
                return "代理组「\(groupName)」引用了不存在的「\(member)」，已摘除该引用"
            }
            return nil
        }

        let first = itemLines.first ?? ""
        let firstContent = first.trimmingCharacters(in: .whitespaces)
            .dropFirst(firstContentHasDash(first) ? 2 : 0)
            .trimmingCharacters(in: .whitespaces)
        let itemIndent = first.prefix(while: { $0 == " " }).count
        let fieldPad = String(repeating: " ", count: itemIndent + 2)

        // flow 组：- {name: x, type: select, proxies: [a, b]}
        if firstContent.hasPrefix("{") {
            guard let members = flowMembers(in: firstContent) else { return itemLines }
            var kept: [String] = []
            for member in members {
                if let problem = memberProblem(member) {
                    add(.warning, groupName, "group-member-removed", problem)
                } else {
                    kept.append(member)
                }
            }
            let hasUse = firstContent.contains("use:")
            if kept.isEmpty, !hasUse {
                kept = ["DIRECT"]
                add(.warning, groupName, "group-empty",
                    "代理组「\(groupName)」成员已全部摘除，暂以 DIRECT 兜底")
            }
            if kept == members { return itemLines }
            let rewritten = rewriteFlowMembers(in: first, kept: kept)
            return [rewritten] + Array(itemLines.dropFirst())
        }

        // block 组：找 proxies: 字段（inline 数组或 block 列表）与 use:
        var hasUse = false
        var proxiesLineIndex: Int?
        var inlineMembers: [String]?
        var memberLineIndices: [Int] = []
        var memberNames: [Int: String] = [:]
        var inProxies = false
        var proxiesIndent = 0
        for (index, line) in itemLines.enumerated() {
            let indent = line.prefix(while: { $0 == " " }).count
            var trimmed = line.trimmingCharacters(in: .whitespaces)
            if index == 0, trimmed.hasPrefix("- ") { trimmed = String(trimmed.dropFirst(2)) }
            if let kv = keyValue(trimmed) {
                if kv.key == "use" { hasUse = true }
                if kv.key == "proxies" {
                    proxiesLineIndex = index
                    proxiesIndent = indent
                    if kv.value.hasPrefix("[") {
                        inlineMembers = splitTopLevel(
                            String(kv.value.dropFirst().dropLast(kv.value.hasSuffix("]") ? 1 : 0)))
                            .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
                            .filter { !$0.isEmpty }
                        inProxies = false
                    } else {
                        inProxies = true
                    }
                    continue
                }
            }
            if inProxies {
                if trimmed == "-" || trimmed.hasPrefix("- ") {
                    let member = unquote(String(trimmed.dropFirst(trimmed == "-" ? 1 : 2))
                        .trimmingCharacters(in: .whitespaces))
                    memberLineIndices.append(index)
                    memberNames[index] = member
                } else if indent <= proxiesIndent, !trimmed.isEmpty {
                    inProxies = false
                }
            }
        }

        if let inlineMembers, let proxiesLineIndex {
            var kept: [String] = []
            for member in inlineMembers {
                if let problem = memberProblem(member) {
                    add(.warning, groupName, "group-member-removed", problem)
                } else {
                    kept.append(member)
                }
            }
            if kept.isEmpty, !hasUse {
                kept = ["DIRECT"]
                add(.warning, groupName, "group-empty",
                    "代理组「\(groupName)」成员已全部摘除，暂以 DIRECT 兜底")
            }
            if kept == inlineMembers { return itemLines }
            var lines = itemLines
            let pad = String(itemLines[proxiesLineIndex].prefix(while: { $0 == " " }))
            let prefix = proxiesLineIndex == 0 ? "- " : ""
            lines[proxiesLineIndex] =
                "\(pad)\(prefix)proxies: [\(kept.map(quoteYAML).joined(separator: ", "))]"
            return lines
        }

        if proxiesLineIndex != nil {
            var remove = Set<Int>()
            var keptCount = 0
            for index in memberLineIndices {
                let member = memberNames[index] ?? ""
                if let problem = memberProblem(member) {
                    add(.warning, groupName, "group-member-removed", problem)
                    remove.insert(index)
                } else {
                    keptCount += 1
                }
            }
            var lines = itemLines.enumerated()
                .filter { !remove.contains($0.offset) }
                .map(\.element)
            if keptCount == 0, !hasUse {
                // 在 proxies: 行后补 DIRECT 成员
                if let at = lines.firstIndex(where: {
                    $0.trimmingCharacters(in: .whitespaces).hasPrefix("proxies:")
                        || $0.trimmingCharacters(in: .whitespaces).hasPrefix("- proxies:")
                }) {
                    lines.insert("\(fieldPad)  - DIRECT", at: at + 1)
                } else {
                    lines.append("\(fieldPad)proxies: [DIRECT]")
                }
                add(.warning, groupName, "group-empty",
                    "代理组「\(groupName)」成员已全部摘除，暂以 DIRECT 兜底")
            }
            return lines
        }

        // 没有 proxies 字段：有 use 靠 provider；都没有则补 DIRECT 防内核报错
        if !hasUse {
            add(.warning, groupName, "group-empty",
                "代理组「\(groupName)」没有成员，暂以 DIRECT 兜底")
            return itemLines + ["\(fieldPad)proxies: [DIRECT]"]
        }
        return itemLines
    }

    private static func firstContentHasDash(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed == "-" || trimmed.hasPrefix("- ")
    }

    /// flow 组行里 proxies: [...] 的成员
    private static func flowMembers(in content: String) -> [String]? {
        guard let range = content.range(of: "proxies:") else { return nil }
        let tail = content[range.upperBound...]
        guard let open = tail.firstIndex(of: "["),
              let close = matchingBracket(in: tail, open: open) else { return nil }
        let inner = String(tail[tail.index(after: open)..<close])
        return splitTopLevel(inner)
            .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }

    private static func rewriteFlowMembers(in line: String, kept: [String]) -> String {
        guard let range = line.range(of: "proxies:") else { return line }
        let tail = line[range.upperBound...]
        guard let open = tail.firstIndex(of: "["),
              let close = matchingBracket(in: tail, open: open) else { return line }
        let replacement = "[\(kept.map(quoteYAML).joined(separator: ", "))]"
        return String(line[..<open]) + replacement + String(line[line.index(after: close)...])
    }

    private static func matchingBracket(in text: Substring, open: String.Index) -> String.Index? {
        var depth = 0
        var inSingle = false
        var inDouble = false
        var index = open
        while index < text.endIndex {
            let ch = text[index]
            switch ch {
            case "'" where !inDouble: inSingle.toggle()
            case "\"" where !inSingle: inDouble.toggle()
            case "[" where !inSingle && !inDouble: depth += 1
            case "]" where !inSingle && !inDouble:
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func quoteYAML(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: - 列表项切分与字段提取（纯文本，与 LocalProxies 同路子）

    struct RawItem {
        var range: Range<Int>       // 在 block.lines 中的行范围
        var firstContent: String    // 首行去掉 "- " 后的内容
    }

    private static func splitItems(_ blockLines: [String]) -> [RawItem] {
        var itemIndent: Int?
        for line in blockLines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed == "-" || trimmed.hasPrefix("- ") else { continue }
            let indent = line.prefix(while: { $0 == " " }).count
            itemIndent = min(itemIndent ?? indent, indent)
        }
        guard let level = itemIndent else { return [] }
        var starts: [Int] = []
        for (index, line) in blockLines.enumerated() where index > 0 {
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if indent == level, trimmed == "-" || trimmed.hasPrefix("- ") {
                starts.append(index)
            }
        }
        return starts.enumerated().map { offset, start in
            let end = offset + 1 < starts.count ? starts[offset + 1] : blockLines.count
            let trimmed = blockLines[start].trimmingCharacters(in: .whitespaces)
            let content = trimmed == "-" ? "" : String(trimmed.dropFirst(2))
            return RawItem(range: start..<end, firstContent: content)
        }
    }

    /// 顶层键 header 的 inline flow 列表：`proxies: [{...}, *anchor]`
    /// 非 inline 写法返回 nil；空列表返回 []
    private static func inlineListItems(headerLine: String) -> [String]? {
        guard let colon = headerLine.firstIndex(of: ":") else { return nil }
        let value = String(headerLine[headerLine.index(after: colon)...])
            .trimmingCharacters(in: .whitespaces)
        guard value.hasPrefix("[") else { return nil }
        var inner = String(value.dropFirst())
        if inner.hasSuffix("]") { inner = String(inner.dropLast()) }
        if inner.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        return splitTopLevel(inner).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// flow item 字段；非 {...}（锚点引用等）返回 nil 表示无法校验
    private static func flowItemFields(_ raw: String) -> [String: String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{") else { return nil }
        var inner = String(trimmed.dropFirst())
        if inner.hasSuffix("}") { inner = String(inner.dropLast()) }
        var fields: [String: String] = [:]
        for part in splitTopLevel(inner) {
            if let kv = keyValue(part.trimmingCharacters(in: .whitespaces)) {
                // 嵌套值记空串表示「字段存在」（如 peers: [{...}]）
                fields[kv.key] = (kv.value.hasPrefix("{") || kv.value.hasPrefix("["))
                    ? "" : kv.value
            }
        }
        return fields
    }

    /// block/flow item 顶层字段；锚点引用（- *anchor）返回 nil
    private static func itemFields(_ item: RawItem, lines: [String]) -> [String: String]? {
        let first = item.firstContent.trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("*") { return nil }
        if first.hasPrefix("{") { return flowItemFields(first) }
        var fields: [String: String] = [:]
        if let kv = keyValue(first) { fields[kv.key] = kv.value }
        let rest = Array(lines[item.range].dropFirst())
        let fieldIndent = rest
            .filter {
                let trimmed = $0.trimmingCharacters(in: .whitespaces)
                return !trimmed.isEmpty && !trimmed.hasPrefix("#")
            }
            .map { $0.prefix(while: { $0 == " " }).count }
            .min()
        for line in rest {
            let indent = line.prefix(while: { $0 == " " }).count
            guard indent == fieldIndent else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") || trimmed == "-" { continue }
            if let kv = keyValue(trimmed), fields[kv.key] == nil {
                fields[kv.key] = kv.value
            }
        }
        return fields
    }

    private static func keyValue(_ line: String) -> (key: String, value: String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty,
              key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return nil
        }
        var value = String(line[line.index(after: colon)...])
            .trimmingCharacters(in: .whitespaces)
        if !value.hasPrefix("\""), !value.hasPrefix("'"),
           let hash = value.range(of: " #") {
            value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return (key, unquote(value))
    }

    private static func unquote(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespaces)
        if result.count >= 2, result.hasPrefix("\""), result.hasSuffix("\"") {
            result = String(result.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        } else if result.count >= 2, result.hasPrefix("'"), result.hasSuffix("'") {
            result = String(result.dropFirst().dropLast())
                .replacingOccurrences(of: "''", with: "'")
        }
        return result
    }

    /// 按顶层逗号切分，尊重引号与 []/{} 嵌套
    private static func splitTopLevel(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        var inSingle = false
        var inDouble = false
        var escaped = false
        for character in text {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            switch character {
            case "\\" where inDouble:
                current.append(character)
                escaped = true
            case "\"" where !inSingle:
                inDouble.toggle()
                current.append(character)
            case "'" where !inDouble:
                inSingle.toggle()
                current.append(character)
            case "[", "{" where !inSingle && !inDouble:
                depth += 1
                current.append(character)
            case "]", "}" where !inSingle && !inDouble:
                depth = max(depth - 1, 0)
                current.append(character)
            case "," where depth == 0 && !inSingle && !inDouble:
                parts.append(current)
                current = ""
            default:
                current.append(character)
            }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append(current)
        }
        return parts
    }
}
