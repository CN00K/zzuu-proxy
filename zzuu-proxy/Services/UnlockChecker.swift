import Foundation

/// 节点解锁检测：经当前隧道出口发 HTTPS 探测。
/// 判定保守：能确认才报解锁/受限，拿不准一律「未知」，不编造。
struct UnlockResult: Identifiable, Equatable {
    enum State: Equatable {
        case unlocked(region: String?)
        case blocked
        case unknown
        case checking
    }
    var service: String
    var state: State = .checking
    var id: String { service }

    var stateText: String {
        switch state {
        case .unlocked(let region):
            return region.map { "已解锁 · \($0)" } ?? "已解锁"
        case .blocked: return "受限"
        case .unknown: return "未知"
        case .checking: return "检测中…"
        }
    }
}

enum UnlockChecker {
    static let services = ["Netflix", "Disney+", "YouTube", "ChatGPT", "Claude", "TikTok"]

    static func checkAll() async -> [UnlockResult] {
        await withTaskGroup(of: UnlockResult.self) { group in
            for service in services {
                group.addTask { await check(service) }
            }
            var results: [UnlockResult] = []
            for await result in group { results.append(result) }
            return services.compactMap { name in results.first(where: { $0.service == name }) }
        }
    }

    private static func check(_ service: String) async -> UnlockResult {
        switch service {
        case "Netflix":
            // 非自制剧页面：解锁地区 200，受限地区跳 /title 或 404
            let (status, body) = await fetch("https://www.netflix.com/title/81215567")
            if status == 200, body.contains("81215567") { return .init(service: service, state: .unlocked(region: nil)) }
            if status == 404 || status == 403 { return .init(service: service, state: .blocked) }
            return .init(service: service, state: .unknown)
        case "Disney+":
            let (status, body) = await fetch("https://www.disneyplus.com/")
            if status == 200, body.lowercased().contains("disney") {
                return .init(service: service, state: .unlocked(region: nil))
            }
            if status == 403 { return .init(service: service, state: .blocked) }
            return .init(service: service, state: .unknown)
        case "YouTube":
            let (status, body) = await fetch("https://www.youtube.com/premium")
            if status == 200 {
                if let region = capture(#""countryCode":"([A-Z]{2})""#, in: body) {
                    return .init(service: service, state: .unlocked(region: region))
                }
                return .init(service: service, state: .unlocked(region: nil))
            }
            return .init(service: service, state: .unknown)
        case "ChatGPT":
            let (status, body) = await fetch("https://chatgpt.com/cdn-cgi/trace")
            if status == 200, let loc = traceValue("loc", in: body) {
                // 不支持地区清单（部分）：CN/RU/IR/KP/CU/SY
                if ["CN", "RU", "IR", "KP", "CU", "SY"].contains(loc) {
                    return .init(service: service, state: .blocked)
                }
                return .init(service: service, state: .unlocked(region: loc))
            }
            return .init(service: service, state: .unknown)
        case "Claude":
            let (status, body) = await fetch("https://claude.ai/")
            if status == 200, body.lowercased().contains("claude") {
                let region = await exitRegion()
                if let region, ["CN", "RU", "IR", "KP", "CU", "SY", "HK"].contains(region) {
                    return .init(service: service, state: .blocked)
                }
                return .init(service: service, state: .unlocked(region: region))
            }
            if status == 403 { return .init(service: service, state: .blocked) }
            return .init(service: service, state: .unknown)
        case "TikTok":
            let (status, body) = await fetch("https://www.tiktok.com/")
            if status == 200, body.lowercased().contains("tiktok") {
                if let region = capture(#""region":"([A-Z]{2})""#, in: body) {
                    return .init(service: service, state: .unlocked(region: region))
                }
                return .init(service: service, state: .unlocked(region: nil))
            }
            if status == 403 { return .init(service: service, state: .blocked) }
            return .init(service: service, state: .unknown)
        default:
            return .init(service: service, state: .unknown)
        }
    }

    /// 出口地区（Cloudflare trace loc）
    static func exitRegion() async -> String? {
        let (status, body) = await fetch("https://www.cloudflare.com/cdn-cgi/trace")
        guard status == 200 else { return nil }
        return traceValue("loc", in: body)
    }

    private static func fetch(_ urlString: String) async -> (Int, String) {
        guard let url = URL(string: urlString) else { return (-1, "") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            return (status, String(data: data.prefix(512 * 1024), encoding: .utf8) ?? "")
        } catch {
            return (-1, "")
        }
    }

    private static func traceValue(_ key: String, in body: String) -> String? {
        for line in body.components(separatedBy: "\n") where line.hasPrefix("\(key)=") {
            return String(line.dropFirst(key.count + 1))
                .trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func capture(_ pattern: String, in body: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: body) else { return nil }
        return String(body[range])
    }
}

// MARK: - 出口 IP 质量粗检

/// 出口 IP 质量（学 FlClash ip_quality 思路）：经当前隧道出口查询
/// 免费接口，拼 IP/地区/运营商/类型/代理判定。全部粗检口径：
/// 查不到的字段一律「未知」并写失败原因，绝不编造。
struct IPQualityReport: Equatable {
    enum State: Equatable {
        case idle
        case checking
        case done
        case failed(String)
    }
    var state: State = .idle
    var ip: String?
    var place: String?
    var org: String?
    var asn: String?
    /// 住宅宽带 / 机房托管 / 移动网络 / 未知（ASN 关键词粗检）
    var ipType: String?
    var ipTypeBasis: String?
    /// 代理/VPN 判定（proxycheck.io），nil = 未知
    var proxyVerdict: String?
    var proxyNote: String?
    var checkedAt: Date?
}

enum IPQualityChecker {
    static func check() async -> IPQualityReport {
        var report = IPQualityReport(state: .checking)
        // 1) 出口 IP 与归属（ipapi.co 免费接口，HTTPS）
        let (status, body, error) = await fetchJSON("https://ipapi.co/json/")
        guard status == 200, let root = body,
              let ip = root["ip"] as? String, !ip.isEmpty else {
            report.state = .failed(failureReason(status: status, error: error,
                                                 source: "ipapi.co"))
            return report
        }
        report.ip = ip
        let country = root["country_name"] as? String ?? ""
        let region = root["region"] as? String ?? ""
        let city = root["city"] as? String ?? ""
        let place = [country, region, city].filter { !$0.isEmpty }
            .joined(separator: " · ")
        report.place = place.isEmpty ? nil : place
        report.org = (root["org"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        report.asn = (root["asn"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        // 2) 类型粗检：ASN/运营商关键词（机房/移动），认不出就是未知
        let haystack = "\(report.org ?? "") \(report.asn ?? "")".lowercased()
        let hostingKeys = ["amazon", "google", "microsoft", "azure", "cloudflare",
                           "ovh", "hetzner", "digitalocean", "vultr", "linode",
                           "akamai", "oracle", "alibaba", "tencent", "hosting",
                           "datacenter", "data center", "server", "cloud",
                           "m247", "datacamp", "choopa", "leaseweb", "contabo",
                           "gcore", "cdn77", "psychz", "quadranet", "colocrossing"]
        let mobileKeys = ["mobile", "cellular", "wireless", "t-mobile",
                          "verizon wireless", "at&t mobility", "china mobile",
                          "china unicom", "china telecom"]
        if let hit = hostingKeys.first(where: { haystack.contains($0) }) {
            report.ipType = "机房/托管（粗检）"
            report.ipTypeBasis = "运营商含「\(hit)」"
        } else if let hit = mobileKeys.first(where: { haystack.contains($0) }) {
            report.ipType = "移动网络（粗检）"
            report.ipTypeBasis = "运营商含「\(hit)」"
        } else if report.org != nil {
            report.ipType = "未知"
            report.ipTypeBasis = "运营商名称看不出类型，不猜住宅"
        }

        // 3) 代理/VPN 判定（proxycheck.io 免费无 key 接口，有日限额）
        let encoded = ip.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed) ?? ip
        let (pStatus, pBody, pError) = await fetchJSON(
            "https://proxycheck.io/v2/\(encoded)?vpn=1&asn=1&risk=1")
        if pStatus == 200, let root = pBody,
           let entry = root[ip] as? [String: Any] {
            let proxy = (entry["proxy"] as? String)?.lowercased()
            let type = entry["type"] as? String ?? ""
            let risk = (entry["risk"] as? NSNumber)?.intValue
            switch proxy {
            case "yes":
                report.proxyVerdict = type.isEmpty
                    ? "被判定为代理/VPN" : "被判定为代理/VPN（\(type)）"
            case "no":
                report.proxyVerdict = "未被判定为代理/VPN"
            default:
                report.proxyVerdict = nil
                report.proxyNote = "proxycheck.io 返回无判定字段"
            }
            if let risk {
                let riskText = "风险分 \(risk)/100（proxycheck.io 口径）"
                report.proxyNote = [report.proxyNote, riskText]
                    .compactMap { $0 }.joined(separator: " · ")
            }
            // proxycheck 的 type 可补类型粗检（仅在前面未知时）
            if report.ipType == nil || report.ipType == "未知",
               ["VPN", "TOR", "PUB", "WEB", "SES"].contains(type.uppercased()) {
                report.ipType = "代理出口（\(type)）"
                report.ipTypeBasis = "proxycheck.io 类型字段"
            }
        } else {
            report.proxyVerdict = nil
            report.proxyNote = failureReason(status: pStatus, error: pError,
                                             source: "proxycheck.io")
        }

        report.state = .done
        report.checkedAt = Date()
        return report
    }

    private static func failureReason(status: Int, error: String?,
                                      source: String) -> String {
        if let error { return "\(source) 查询失败：\(error)" }
        if status == 429 { return "\(source) 免费额度/频率受限（HTTP 429）" }
        if status > 0 { return "\(source) 查询失败（HTTP \(status)）" }
        return "\(source) 查询失败（无响应）"
    }

    private static func fetchJSON(_ urlString: String)
        async -> (status: Int, json: [String: Any]?, error: String?) {
        guard let url = URL(string: urlString) else { return (-1, nil, "地址无效") }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("zzuu-proxy", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            let json = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any]
            return (status, json, nil)
        } catch {
            return (-1, nil, error.localizedDescription)
        }
    }
}
