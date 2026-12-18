import Foundation

/// 配置覆写层：把订阅 YAML 改造成能在 iOS 扩展里跑的形态。
/// 纯文本行处理，不引入 YAML 库；只动顶层键和 rules 段，其余原样保留。
///
/// 内存保守（扩展上限约 50–70 MB）：
/// - 剔除 geodata 相关顶层键，GEOIP/GEOSITE 规则换成 .mrs 规则集（CN）或剔除（其他地区）
/// - 关掉本地监听端口（流量只走隧道）、关 LAN 共享（v1）
/// 安全：
/// - external-controller 只绑 127.0.0.1，secret 每次连接随机生成，只经 providerConfiguration 传给扩展
enum ConfigOverride {
    struct Options {
        var controllerPort: Int
        var secret: String
        var mode: ProxyMode
        var logLevel: String
    }

    /// 需要整段剔除的顶层键（标量或块都删）
    private static let dropKeys: Set<String> = [
        "geodata-mode", "geodata-loader", "geo-auto-update", "geo-update-interval",
        "geox-url", "external-ui", "external-ui-url", "external-controller-tls",
        "external-controller-unix", "external-controller-pipe",
        "port", "socks-port", "redir-port", "tproxy-port", "mixed-port",
        "allow-lan", "bind-address", "lan-allowed-ips", "lan-disallowed-ips",
        "authentication", "skip-auth-prefixes",
        "external-controller", "secret", "mode", "log-level",
        "find-process-mode", "unified-delay", "tcp-concurrent",
        // tun 由扩展接管：订阅自带 tun 段（桌面端 auto-route 等）在 iOS 不适用，整段换掉
        "tun",
    ]

    static func apply(to yaml: String, options: Options) -> String {
        var kept: [String] = []
        var inDroppedBlock = false
        var inRules = false
        var needsCNDomainRuleSet = false
        var needsCNIPRuleSet = false
        // 预扫：订阅已有 rule-providers 时不注入 zzuu-* 规则集（顶层键不能重复），
        // CN GEO 规则随其他 GEO 规则一并剔除，避免悬空引用
        let hasRuleProviders = yaml.components(separatedBy: "\n").contains {
            topLevelKey(of: $0) == "rule-providers"
        }
        var hasMatchRule = false

        for rawLine in yaml.components(separatedBy: "\n") {
            let line = rawLine
            if let key = topLevelKey(of: line) {
                inRules = (key == "rules")
                inDroppedBlock = dropKeys.contains(key)
                if inDroppedBlock { continue }
                kept.append(line)
                continue
            }
            if inDroppedBlock {
                // 块内容（缩进或空行）跟着删；顶层键已在上面处理
                if line.isEmpty || line.first == " " || line.first == "\t" || line.hasPrefix("- ") {
                    continue
                }
                inDroppedBlock = false
            }
            if inRules, line.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("- MATCH,") {
                hasMatchRule = true
                kept.append(line)
                continue
            }
            if inRules, !hasRuleProviders, let transformed = transformRule(line,
                                                        needsCNDomain: &needsCNDomainRuleSet,
                                                        needsCNIP: &needsCNIPRuleSet,
                                                        hasMatch: &hasMatchRule) {
                kept.append(transformed)
                continue
            }
            if inRules && isGeoRule(line) {
                continue // 非 CN 的 GEO 规则直接剔除
            }
            kept.append(line)
        }

        var header: [String] = [
            "# zzuu-proxy 覆写层生成，勿手改",
            "mode: \(options.mode.rawValue)",
            "log-level: \(options.logLevel)",
            "external-controller: 127.0.0.1:\(options.controllerPort)",
            "secret: \(options.secret)",
            "allow-lan: false",
            "mixed-port: 0",
            "find-process-mode: off",
            "unified-delay: true",
            "tcp-concurrent: true",
            "tun:",
            "  enable: true",
            "  stack: gvisor",
            "  auto-route: false",
            "  auto-detect-interface: false",
            "  dns-hijack: [any:53]",
        ]
        // 订阅无 dns 段时补 fake-ip 默认，DNS 接管地址才有出处；有则原样保留
        let hasDNS = yaml.components(separatedBy: "\n").contains {
            topLevelKey(of: $0) == "dns"
        }
        if !hasDNS {
            header += [
                "dns:",
                "  enable: true",
                "  listen: 127.0.0.1:1053",
                "  enhanced-mode: fake-ip",
                "  fake-ip-range: 198.18.0.1/16",
                "  nameserver: [223.5.5.5, 119.29.29.29]",
                "  fallback: [8.8.8.8, 1.1.1.1]",
            ]
        }
        if (needsCNDomainRuleSet || needsCNIPRuleSet) && !hasRuleProviders {
            header.append("rule-providers:")
            if needsCNDomainRuleSet {
                header.append("  zzuu-cn-domain: {type: http, behavior: domain, format: mrs, url: \"https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/cn.mrs\", path: ./ruleset/zzuu-cn-domain.mrs, interval: 86400}")
            }
            if needsCNIPRuleSet {
                header.append("  zzuu-cn-ip: {type: http, behavior: ipcidr, format: mrs, url: \"https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geoip/cn.mrs\", path: ./ruleset/zzuu-cn-ip.mrs, interval: 86400}")
            }
        }
        var result = (header + kept).joined(separator: "\n")
        if !hasMatchRule {
            result += "\n# zzuu-proxy: 订阅无 MATCH 兜底时由内核默认 DIRECT 处理\n"
        }
        return result
    }

    // MARK: - 行处理

    /// 顶层键：无缩进、形如 `key:` 或 `key: value`，排除注释与列表项
    private static func topLevelKey(of line: String) -> String? {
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

    private static func isGeoRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- ") else { return false }
        let body = trimmed.dropFirst(2).trimmingCharacters(in: CharacterSet(charactersIn: "'\"")).uppercased()
        return body.hasPrefix("GEOIP,") || body.hasPrefix("GEOSITE,")
    }

    /// GEOIP,CN,<目标>[,no-resolve] -> RULE-SET,zzuu-cn-ip,<目标>[,no-resolve]
    /// GEOSITE,CN,<目标> -> RULE-SET,zzuu-cn-domain,<目标>
    /// 返回 nil 表示不是可转换的 CN GEO 规则（调用方再判 isGeoRule 剔除）
    private static func transformRule(_ line: String,
                                      needsCNDomain: inout Bool,
                                      needsCNIP: inout Bool,
                                      hasMatch: inout Bool) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- ") else { return nil }
        let body = String(trimmed.dropFirst(2)).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
        let parts = body.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let kind = parts.first?.uppercased() else { return nil }
        if kind == "MATCH" { hasMatch = true; return line }
        guard parts.count >= 3, parts[1].uppercased() == "CN" else { return nil }
        let indent = String(line.prefix(while: { $0 == " " }))
        let rest = parts.dropFirst(2).joined(separator: ",")
        switch kind {
        case "GEOIP":
            needsCNIP = true
            return "\(indent)- RULE-SET,zzuu-cn-ip,\(rest)"
        case "GEOSITE":
            needsCNDomain = true
            return "\(indent)- RULE-SET,zzuu-cn-domain,\(rest)"
        default:
            return nil
        }
    }
}
