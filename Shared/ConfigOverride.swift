import Foundation

/// 配置覆写层：订阅 YAML + 模板覆写 + 自定义规则 + 内核开关 -> iOS 扩展可跑形态。
/// 纯文本块处理，不引入 YAML 库。合并优先级：覆写层托管键 > 模板 > 订阅。
/// 自定义规则注入最终 rules 最前面。
///
/// 内存保守（扩展上限约 50–70 MB，提升内存权限下仍保守）：
/// - 剔除 geodata 顶层键，GEOIP/GEOSITE,CN 换 .mrs 规则集，其他 GEO 规则剔除
/// 安全：external-controller 只绑 127.0.0.1 + 随机 secret。
enum ConfigOverride {
    struct Options {
        var controllerPort: Int
        var secret: String
        var mode: ProxyMode
        var settings: AppSettings
    }

    /// 覆写层托管、订阅与模板都不能覆盖的顶层键
    private static let managedKeys: Set<String> = [
        "mode", "log-level", "external-controller", "secret",
        "allow-lan", "mixed-port", "bind-address", "tun",
        "port", "socks-port", "redir-port", "tproxy-port",
        "external-controller-tls", "external-controller-unix", "external-controller-pipe",
        "external-ui", "external-ui-url", "authentication", "skip-auth-prefixes",
        "lan-allowed-ips", "lan-disallowed-ips",
        "geodata-mode", "geodata-loader", "geo-auto-update", "geo-update-interval", "geox-url",
        "ipv6", "find-process-mode", "unified-delay", "tcp-concurrent",
        // 入站类：订阅/模板不得绕过 LAN 开关新开监听（审计高优先 #6）
        "listeners", "external-doh-server", "ss-config", "tuic-server",
        "tunnels", "inbound-tfo", "inbound-mptcp",
    ]

    // MARK: - 模板语法校验（基础：禁 tab、顶层行必须是 key: 或注释）

    static func validateTemplate(_ yaml: String) -> String? {
        for (index, line) in yaml.components(separatedBy: "\n").enumerated() {
            if line.contains("\t") {
                return "第 \(index + 1) 行有 Tab，YAML 缩进要用空格"
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if line.first != " " && !trimmed.hasPrefix("- ") && topLevelKey(of: line) == nil {
                return "第 \(index + 1) 行不是合法的顶层键：\(trimmed.prefix(40))"
            }
        }
        return nil
    }

    // MARK: - 输入净化

    /// 订阅原文净化：去 BOM、CRLF 统一、行首 Tab 换空格、去掉文档标记行。
    /// 这些都是机场面板常见脏数据，Go yaml 解析器对其中几样直接报错。
    static func sanitize(_ yaml: String) -> String {
        var text = yaml
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        for rawLine in text.components(separatedBy: "\n") {
            var line = rawLine
            // 行首 Tab 缩进 -> 每 Tab 两空格（YAML 禁 Tab 缩进）
            var prefix = ""
            while line.hasPrefix("\t") || line.hasPrefix(" \t") {
                if line.hasPrefix("\t") { prefix += "  "; line.removeFirst() }
                else { prefix += " "; line.removeFirst() }
            }
            line = prefix + line
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." { continue }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 结构自检

    /// 覆写结果结构校验（无 YAML 库的近似检查）：重复顶层键、
    /// flow 集合括号不配平、顶层坏行、缺 proxies/proxy-groups。
    /// 返回问题列表，空 = 通过。
    static func structuralProblems(_ yaml: String) -> [String] {
        var problems: [String] = []
        var seenKeys: [String: Int] = [:]
        var hasProxies = false
        for (index, line) in yaml.components(separatedBy: "\n").enumerated() {
            if line.hasPrefix("\t") {
                problems.append("第 \(index + 1) 行 Tab 缩进")
            }
            if let key = topLevelKey(of: line) {
                if let first = seenKeys[key] {
                    problems.append("顶层键 \(key) 重复（第 \(first) 行与第 \(index + 1) 行）")
                } else {
                    seenKeys[key] = index + 1
                }
                if key == "proxies" || key == "proxy-providers" { hasProxies = true }
            } else if let first = line.first, first != " ", first != "#", first != "-" {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    problems.append("第 \(index + 1) 行不是合法顶层行：\(trimmed.prefix(40))")
                }
            }
        }
        if !hasProxies { problems.append("缺 proxies/proxy-providers 顶层键") }
        if let flow = flowBalanceProblem(yaml) { problems.append(flow) }
        return problems
    }

    /// 引号/注释感知的 {} [] 配平扫描
    private static func flowBalanceProblem(_ yaml: String) -> String? {
        var stack: [Character] = []
        var inSingle = false
        var inDouble = false
        var previous: Character = "\n"
        var lineNumber = 1
        var iterator = yaml.makeIterator()
        while let ch = iterator.next() {
            if ch == "\n" { lineNumber += 1; inSingle = false; inDouble = false; previous = ch; continue }
            if inSingle {
                if ch == "'" { inSingle = false }
                previous = ch; continue
            }
            if inDouble {
                if ch == "\\" { _ = iterator.next(); continue }
                if ch == "\"" { inDouble = false }
                previous = ch; continue
            }
            switch ch {
            case "'": inSingle = true
            case "\"": inDouble = true
            case "#":
                if previous == " " || previous == "\n" || previous == "\t" {
                    // 注释到行尾
                    while let next = iterator.next(), next != "\n" {}
                    lineNumber += 1
                    previous = "\n"
                    continue
                }
            case "{", "[":
                stack.append(ch)
            case "}", "]":
                let expected: Character = ch == "}" ? "{" : "["
                if stack.last == expected {
                    stack.removeLast()
                } else {
                    return "第 \(lineNumber) 行 flow 括号不配平（多余的 \(ch)）"
                }
            default:
                break
            }
            previous = ch
        }
        if !stack.isEmpty {
            return "flow 括号未闭合（剩 \(stack.count) 个 \(stack.last!)）"
        }
        return nil
    }

    // MARK: - 主入口

    /// 分层覆写 + 自检：完整覆写 -> 校验不过降级极简覆写 -> 还不过回退订阅原文。
    /// diagnostic 记录走了哪层、为什么，供日志页定位。
    static func applyWithDiagnostic(to yaml: String, options: Options) -> (yaml: String, diagnostic: String) {
        let clean = sanitize(yaml)
        let full = buildOverride(to: clean, options: options, minimal: false)
        let fullProblems = structuralProblems(full)
        if fullProblems.isEmpty {
            return (full, "覆写层：完整覆写，自检通过（\(full.utf8.count) 字节）")
        }
        let minimal = buildOverride(to: clean, options: options, minimal: true)
        let minimalProblems = structuralProblems(minimal)
        if minimalProblems.isEmpty {
            return (minimal, "覆写层：完整覆写自检失败[\(fullProblems.joined(separator: "；"))]，已降级极简覆写")
        }
        // 最后一层也不回原文：剥托管键后注入安全托管值（审计高优先 #1），
        // 恶意/被劫持订阅不能借兜底开 LAN 无认证代理或外部 controller
        let safe = fallbackYAML(from: clean, options: options)
        return (safe, "覆写层：覆写自检均失败[完整:\(fullProblems.joined(separator: "；")) 极简:\(minimalProblems.joined(separator: "；"))]，已降级安全兜底（剥托管键+注入托管值）")
    }

    /// 兜底配置：订阅净化后剥掉全部托管键（allow-lan/mixed-port/
    /// external-controller/listeners 等入站与控制面），再注入与完整覆写
    /// 相同的安全托管值；订阅 dns 的 listen 改回环。扩展在覆写配置被
    /// 内核拒绝时重试这份，兜底路不给订阅开 LAN 代理的机会。
    static func fallbackYAML(from yaml: String, options: Options) -> String {
        let clean = sanitize(yaml)
        let blocks = parseBlocks(clean)
        var out = managedHeader(options: options)
        if !blocks.contains(where: { $0.key == "dns" }) {
            out += dnsBlock(settings: options.settings, forceFakeIP: true)
        }
        for block in blocks where !managedKeys.contains(block.key) {
            out += block.key == "dns" ? loopbackDNSListen(block.lines) : block.lines
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// 订阅 dns 的 listen 可能绑 0.0.0.0 开 LAN DNS，统一改回环
    private static func loopbackDNSListen(_ lines: [String]) -> [String] {
        lines.map { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("listen:")
                ? "  listen: 127.0.0.1:1053" : line
        }
    }

    /// 托管键头部：完整/极简覆写与安全兜底共用同一份安全值
    private static func managedHeader(options: Options) -> [String] {
        let settings = options.settings
        return [
            "mode: \(options.mode.rawValue)",
            "log-level: \(settings.logLevel)",
            "ipv6: \(settings.ipv6)",
            "external-controller: 127.0.0.1:\(options.controllerPort)",
            "secret: \"\(options.secret)\"",
            "allow-lan: \(settings.lanEnabled)",
            "mixed-port: \(settings.lanEnabled ? settings.lanPort : 0)",
            "bind-address: \"*\"",
            "find-process-mode: \(settings.processMatch ? "strict" : "off")",
            "unified-delay: \(settings.unifiedDelay)",
            "tcp-concurrent: \(settings.tcpConcurrent)",
            "tun:",
            "  enable: true",
            "  stack: gvisor",
            "  auto-route: false",
            "  auto-detect-interface: false",
            "  dns-hijack: [any:53]",
        ]
    }

    static func apply(to yaml: String, options: Options) -> String {
        applyWithDiagnostic(to: yaml, options: options).yaml
    }

    private static func buildOverride(to yaml: String, options: Options, minimal: Bool) -> String {
        let settings = options.settings
        let subscriptionBlocks = parseBlocks(yaml)
        let templateBlocks = parseBlocks(settings.templateYAML)
            .filter { !managedKeys.contains($0.key) }
        let templateKeys = Set(templateBlocks.map(\.key))

        var needsCNDomain = false
        var needsCNIP = false
        let finalHasRuleProviders = templateKeys.contains("rule-providers")
            || subscriptionBlocks.contains { $0.key == "rule-providers" }
                && !templateKeys.contains("rule-providers")

        // 最终 rules：自定义规则最前 + 模板 rules（模板优先）或订阅 rules（GEO 转换）
        var ruleLines: [String] = settings.customRules
            .filter { $0.enabled && ($0.type == "MATCH" || !$0.value.isEmpty) }
            .map { "  - \($0.ruleLine)" }
        let sourceRules = templateBlocks.first(where: { $0.key == "rules" })
            ?? subscriptionBlocks.first(where: { $0.key == "rules" })
        if let sourceRules {
            for line in sourceRules.lines.dropFirst() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                if !minimal && !finalHasRuleProviders,
                   let transformed = transformRule(line, needsCNDomain: &needsCNDomain,
                                                   needsCNIP: &needsCNIP) {
                    ruleLines.append(transformed)
                } else if isGeoRule(line) {
                    continue
                } else {
                    ruleLines.append(line.hasPrefix(" ") ? line : "  " + line)
                }
            }
        }
        if !ruleLines.contains(where: {
            $0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("- MATCH,")
        }) {
            ruleLines.append("  - MATCH,\(firstGroupName(in: subscriptionBlocks, template: templateBlocks) ?? "DIRECT")")
        }

        // 头部托管键（与安全兜底同一份）
        var out: [String] = managedHeader(options: options)

        // DNS：模板 > 设置模式 > 订阅原样；都没有时补 fake-ip（极简模式不注入，保留订阅 dns）
        let subscriptionHasDNS = subscriptionBlocks.contains { $0.key == "dns" }
        if minimal {
            // 不注入 dns/sniffer/rule-providers，订阅块原样保留（见下方块过滤）
        } else if !templateKeys.contains("dns") {
            if settings.dnsMode == "fake-ip" || settings.dnsMode == "redir-host" {
                out += dnsBlock(settings: settings)
            } else if !subscriptionHasDNS {
                out += dnsBlock(settings: settings, forceFakeIP: true)
            }
        }
        // Sniffer：模板没有时按开关生成
        if !minimal && settings.sniffer && !templateKeys.contains("sniffer") {
            out += [
                "sniffer:",
                "  enable: true",
                "  override-destination: false",
                "  sniff:",
                "    HTTP: {ports: [80, 8080-8880]}",
                "    TLS: {ports: [443, 8443]}",
                "    QUIC: {ports: [443, 8443]}",
            ]
        }
        if !minimal && (needsCNDomain || needsCNIP) && !finalHasRuleProviders {
            out.append("rule-providers:")
            if needsCNDomain {
                out.append("  zzuu-cn-domain: {type: http, behavior: domain, format: mrs, url: \"https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/cn.mrs\", path: ./ruleset/zzuu-cn-domain.mrs, interval: 86400}")
            }
            if needsCNIP {
                out.append("  zzuu-cn-ip: {type: http, behavior: ipcidr, format: mrs, url: \"https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geoip/cn.mrs\", path: ./ruleset/zzuu-cn-ip.mrs, interval: 86400}")
            }
        }

        // 订阅块（去掉托管键、模板已覆盖键、rules、按设置去掉 dns/sniffer）
        for block in subscriptionBlocks {
            if managedKeys.contains(block.key) || templateKeys.contains(block.key) { continue }
            if block.key == "rules" { continue }
            if !minimal && block.key == "dns" && settings.dnsMode != "off" { continue }
            if !minimal && block.key == "sniffer" { continue }   // 上面按开关/模板处理
            out += block.key == "dns" ? loopbackDNSListen(block.lines) : block.lines
        }
        // 模板块（rules 已单独合并）
        for block in templateBlocks where block.key != "rules" {
            out += block.lines
        }
        out.append("rules:")
        out += ruleLines
        return out.joined(separator: "\n") + "\n"
    }

    private static func dnsBlock(settings: AppSettings, forceFakeIP: Bool = false) -> [String] {
        let fakeIP = forceFakeIP || settings.dnsMode == "fake-ip"
        var lines = [
            "dns:",
            "  enable: true",
            "  listen: 127.0.0.1:1053",
            "  ipv6: \(settings.ipv6)",
            "  enhanced-mode: \(fakeIP ? "fake-ip" : "redir-host")",
        ]
        if fakeIP {
            lines.append("  fake-ip-range: 198.18.0.1/16")
            let filters = settings.fakeIPFilter
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if !filters.isEmpty {
                lines.append("  fake-ip-filter:")
                lines += filters.map { "    - \"\($0)\"" }
            }
        }
        lines += [
            "  default-nameserver: [223.5.5.5, 119.29.29.29]",
            "  nameserver: [223.5.5.5, 119.29.29.29]",
            "  fallback: [8.8.8.8, 1.1.1.1]",
        ]
        return lines
    }

    // MARK: - 块解析

    struct Block {
        var key: String
        var lines: [String]
    }

    /// 按顶层键切块；首个键之前的注释丢弃
    static func parseBlocks(_ yaml: String) -> [Block] {
        var blocks: [Block] = []
        for line in yaml.components(separatedBy: "\n") {
            if let key = topLevelKey(of: line) {
                blocks.append(Block(key: key, lines: [line]))
            } else if !blocks.isEmpty {
                blocks[blocks.count - 1].lines.append(line)
            }
        }
        // 去掉块尾空行
        for i in blocks.indices {
            while let last = blocks[i].lines.last,
                  last.trimmingCharacters(in: .whitespaces).isEmpty {
                blocks[i].lines.removeLast()
            }
        }
        return blocks
    }

    static func topLevelKey(of line: String) -> String? {
        guard let first = line.first, first != " ", first != "\t", first != "#", first != "-" else {
            return nil
        }
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return nil
        }
        return key
    }

    /// 从 proxy-groups 块粗取第一个组名（MATCH 兜底用）
    private static func firstGroupName(in subscription: [Block], template: [Block]) -> String? {
        let groups = template.first(where: { $0.key == "proxy-groups" })
            ?? subscription.first(where: { $0.key == "proxy-groups" })
        guard let groups else { return nil }
        for line in groups.lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- name:") {
                return trimmed.dropFirst("- name:".count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            }
            if trimmed.hasPrefix("name:") {
                return trimmed.dropFirst("name:".count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " '\""))
            }
        }
        return nil
    }

    // MARK: - GEO 规则转换

    private static func isGeoRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- ") else { return false }
        let body = trimmed.dropFirst(2).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")).uppercased()
        return body.hasPrefix("GEOIP,") || body.hasPrefix("GEOSITE,")
    }

    private static func transformRule(_ line: String,
                                      needsCNDomain: inout Bool,
                                      needsCNIP: inout Bool) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- ") else { return nil }
        let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        let parts = body.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let kind = parts.first?.uppercased(), parts.count >= 3,
              parts[1].uppercased() == "CN" else { return nil }
        let rest = parts.dropFirst(2).joined(separator: ",")
        switch kind {
        case "GEOIP":
            needsCNIP = true
            return "  - RULE-SET,zzuu-cn-ip,\(rest)"
        case "GEOSITE":
            needsCNDomain = true
            return "  - RULE-SET,zzuu-cn-domain,\(rest)"
        default:
            return nil
        }
    }
}
