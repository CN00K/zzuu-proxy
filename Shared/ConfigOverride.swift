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

    // MARK: - 主入口

    static func apply(to yaml: String, options: Options) -> String {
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
                if !finalHasRuleProviders,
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

        // 头部托管键
        var out: [String] = [
            "# zzuu-proxy 覆写层生成，勿手改",
            "mode: \(options.mode.rawValue)",
            "log-level: \(settings.logLevel)",
            "ipv6: \(settings.ipv6)",
            "external-controller: 127.0.0.1:\(options.controllerPort)",
            "secret: \(options.secret)",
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

        // DNS：模板 > 设置模式 > 订阅原样；都没有时补 fake-ip
        let subscriptionHasDNS = subscriptionBlocks.contains { $0.key == "dns" }
        if !templateKeys.contains("dns") {
            if settings.dnsMode == "fake-ip" || settings.dnsMode == "redir-host" {
                out += dnsBlock(settings: settings)
            } else if !subscriptionHasDNS {
                out += dnsBlock(settings: settings, forceFakeIP: true)
            }
        }
        // Sniffer：模板没有时按开关生成
        if settings.sniffer && !templateKeys.contains("sniffer") {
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
        if (needsCNDomain || needsCNIP) && !finalHasRuleProviders {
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
            if block.key == "dns" && settings.dnsMode != "off" { continue }
            if block.key == "sniffer" { continue }   // 上面按开关/模板处理
            out += block.lines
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
