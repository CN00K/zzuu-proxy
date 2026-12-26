import Foundation

/// 公告：仓库根 announcement.json，改文件推送即发布，撤公告把 enabled 关掉。
/// App 启动拉一次（短超时、失败静默）；新公告（id 未看过、未过期、enabled）
/// 首页弹一次，看过记 id 不再弹；设置页可回看当前公告。
@MainActor
final class AnnouncementService: ObservableObject {
    struct Announcement: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var body: String
        var date: String?
        var expiresAt: String?
        var buttonText: String?
        var buttonURL: String?
        var enabled: Bool?

        var isEnabled: Bool { enabled ?? true }
        var linkURL: URL? {
            guard let buttonURL, !buttonURL.isEmpty,
                  let url = URL(string: buttonURL),
                  url.scheme == "https", url.host != nil else { return nil }
            return url
        }
        var isExpired: Bool {
            guard let expiresAt else { return false }
            // 解析失败按已过期处理，避免坏日期变永不过期
            guard let expiry = Self.dayFormatter.date(from: expiresAt)
            else { return true }
            // 过期日当天仍展示，次日失效
            return Date() > expiry.addingTimeInterval(24 * 3600)
        }
        var isActive: Bool { isEnabled && !isExpired && !title.isEmpty && title.count <= 200 && body.count <= 4000 }

        private static let dayFormatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.dateFormat = "yyyy-MM-dd"
            f.timeZone = TimeZone(identifier: "Asia/Shanghai")
            return f
        }()
    }

    /// 当前有效公告（设置页回看用）
    @Published private(set) var current: Announcement?
    /// 待弹公告（首页弹窗据此显示，关闭后清空）
    @Published var pending: Announcement?

    private static let seenIDKey = "seenAnnouncementID"
    private static let cacheKey = "cachedAnnouncement"
    private var fetchedThisLaunch = false

    init() {
        // 先用缓存兜底（离线也能在设置页回看），启动拉取后覆盖
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode(Announcement.self, from: data),
           cached.isActive {
            current = cached
        }
    }

    func fetchOnLaunch() async {
        guard !fetchedThisLaunch else { return }
        fetchedThisLaunch = true
        guard let url = URL(string:
            "https://raw.githubusercontent.com/CN00K/zzuu-proxy/main/announcement.json")
        else { return }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("zzuu-proxy/\(UpdateChecker.currentVersion)",
                         forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        guard let (data, response) = try? await URLSession(configuration: config)
                .data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let announcement = try? JSONDecoder().decode(Announcement.self, from: data)
        else { return }
        if let encoded = try? JSONEncoder().encode(announcement) {
            UserDefaults.standard.set(encoded, forKey: Self.cacheKey)
        }
        current = announcement.isActive ? announcement : nil
        let seen = UserDefaults.standard.string(forKey: Self.seenIDKey)
        if announcement.isActive, seen != announcement.id {
            pending = announcement
        }
    }

    /// 关闭弹窗并记已看，同 id 不再弹
    func dismissPending() {
        if let id = pending?.id {
            UserDefaults.standard.set(id, forKey: Self.seenIDKey)
        }
        pending = nil
    }
}
