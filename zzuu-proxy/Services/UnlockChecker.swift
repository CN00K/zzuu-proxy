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
