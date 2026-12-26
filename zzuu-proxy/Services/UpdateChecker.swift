import Foundation

/// 新版本检查：查 GitHub Release（公开仓，无 token）。
/// tag 格式 v<版本>-<build>，如 v2.0.0-32；也容忍无 build 的 v2.0.0。
/// 比较先比版本号（逐段数字），相同再比 build 号；
/// 与当前包同版或更旧都不提示。自动检查失败静默，手动检查才报原因。
@MainActor
final class UpdateChecker: ObservableObject {
    struct ReleaseInfo: Equatable {
        var tag: String
        var version: String
        var build: Int
        var url: URL
        var display: String { build > 0 ? "\(version) (\(build))" : version }
    }

    enum CheckResult {
        case upToDate
        case update(ReleaseInfo)
        case failed(String)
    }

    /// 有新版且未被忽略时非 nil，首页横幅据此显示
    @Published private(set) var available: ReleaseInfo?

    private static let ignoredTagKey = "ignoredUpdateTag"
    private var checkedThisLaunch = false

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.2.0"
    }

    static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    /// App 启动查一次（失败静默）；同一版本被关掉后不再提示
    func checkOnLaunch() async {
        guard !checkedThisLaunch else { return }
        checkedThisLaunch = true
        _ = await check(manual: false)
    }

    func dismissBanner() {
        if let tag = available?.tag {
            UserDefaults.standard.set(tag, forKey: Self.ignoredTagKey)
        }
        available = nil
    }

    func check(manual: Bool) async -> CheckResult {
        guard let url = URL(
            string: "https://api.github.com/repos/CN00K/zzuu-proxy/releases/latest")
        else { return .failed("检查地址无效") }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("zzuu-proxy/\(Self.currentVersion)",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json",
                         forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        do {
            let (data, response) = try await URLSession(configuration: config)
                .data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            if code == 404 { return .failed("还没有发布版本") }
            guard code == 200 else { return .failed("GitHub 返回 HTTP \(code)") }
            guard let root = try? JSONSerialization.jsonObject(with: data)
                    as? [String: Any],
                  let tag = root["tag_name"] as? String,
                  let html = root["html_url"] as? String,
                  let pageURL = URL(string: html),
                  pageURL.scheme == "https", pageURL.host == "github.com",
                  let parsed = Self.parseTag(tag)
            else { return .failed("发布信息解析失败") }
            let info = ReleaseInfo(tag: tag, version: parsed.version,
                                   build: parsed.build, url: pageURL)
            guard Self.isNewer(version: parsed.version, build: parsed.build,
                               thanVersion: Self.currentVersion,
                               build: Self.currentBuild)
            else {
                available = nil
                return .upToDate
            }
            // 自动检查时，同一版本关过一次就不再弹横幅；手动检查照常报
            let ignored = UserDefaults.standard.string(forKey: Self.ignoredTagKey)
            if manual || ignored != tag {
                available = info
            }
            return .update(info)
        } catch {
            return .failed("网络请求失败：\(error.localizedDescription)")
        }
    }

    /// 解析 v2.0.0-32 / 2.0.0-32 / v2.0.0，解析不了返回 nil
    static func parseTag(_ tag: String) -> (version: String, build: Int)? {
        var text = tag.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        var build = 0
        if let dash = text.lastIndex(of: "-") {
            let tail = text[text.index(after: dash)...]
            guard let parsedBuild = Int(tail) else { return nil }
            build = parsedBuild
            text = String(text[..<dash])
        }
        let parts = text.split(separator: ".")
        guard !parts.isEmpty, parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return (text, build)
    }

    static func isNewer(version: String, build: Int,
                        thanVersion currentVersion: String,
                        build currentBuild: Int) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }
        let b = currentVersion.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        // 本地/非 CI 构建 build 异常小，只比版本号不比 build
        return currentBuild > 1 && build > currentBuild
    }
}
