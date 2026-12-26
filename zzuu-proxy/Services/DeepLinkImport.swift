import Foundation

/// 深链导入（学 FlClash 的 clash://install-config?url=，只学交互不拷代码）：
/// 注册 clash://、clashmeta://、zzuu-proxy:// 三个 scheme，统一认
/// install-config?url=<订阅链接>[&name=<名称>]。
/// 安全口径：深链只负责把请求送到确认弹窗，绝不直接导入；解析失败
/// 明确报错（原因 + 原链接），不静默吞掉。快捷指令走 AppIntent，
/// 与深链互不干扰。
enum DeepLinkImport {
    static let schemes: Set<String> = ["clash", "clashmeta", "zzuu-proxy"]

    /// 一次深链请求：可导入（待确认）或非法（待报错），二选一进同一弹窗队列
    enum Request: Identifiable, Equatable {
        case confirm(urlString: String, host: String, name: String?, scheme: String)
        case invalid(message: String, raw: String)

        var id: String {
            switch self {
            case .confirm(let urlString, _, _, let scheme):
                return "confirm-\(scheme)-\(urlString)"
            case .invalid(let message, let raw):
                return "invalid-\(message)-\(raw)"
            }
        }
    }

    static func parse(_ url: URL) -> Request {
        let raw = url.absoluteString
        let scheme = (url.scheme ?? "").lowercased()
        guard schemes.contains(scheme) else {
            return .invalid(message: "不支持的链接类型「\(scheme.isEmpty ? "无 scheme" : scheme)」，"
                            + "只认 clash://、clashmeta://、zzuu-proxy:// 的 install-config 导入链接。",
                            raw: raw)
        }
        // 动作段：clash://install-config?...（host 段）为主，
        // 兼容 zzuu-proxy:///install-config?...（path 段）写法
        let hostAction = (url.host ?? "").lowercased()
        let pathAction = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        let action = hostAction.isEmpty ? pathAction : hostAction
        guard action == "install-config" else {
            return .invalid(message: "不支持的深链动作「\(action.isEmpty ? "（空）" : action)」，"
                            + "只支持 install-config 导入订阅，例如 clash://install-config?url=订阅链接。",
                            raw: raw)
        }
        guard raw.count <= 16384 else {
            return .invalid(message: "深链过长（\(raw.count) 字符），不像是正常的订阅导入链接，已拒绝。",
                            raw: raw)
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems ?? []
        func param(_ name: String) -> String? {
            items.first(where: { $0.name.lowercased() == name })?.value
        }
        guard let rawValue = param("url")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !rawValue.isEmpty else {
            return .invalid(message: "深链里缺少 url 参数，没有可导入的订阅链接。"
                            + "正确格式：\(scheme)://install-config?url=订阅链接（订阅链接需 URL 编码）。",
                            raw: raw)
        }
        // 面板偶发双重编码：解一层后仍是 %3A%2F%2F 形态，再解一层
        var value = rawValue
        if !isHTTPURL(value), let decoded = value.removingPercentEncoding,
           isHTTPURL(decoded) {
            value = decoded
        }
        guard let target = URL(string: value),
              let targetScheme = target.scheme?.lowercased(),
              targetScheme == "http" || targetScheme == "https" else {
            return .invalid(message: "url 参数不是 http/https 订阅链接，已拒绝导入。"
                            + "file://、data: 等非网络链接一律不接受；"
                            + "若订阅链接含 & 等特殊字符，请确认它在深链里做了 URL 编码。",
                            raw: raw)
        }
        guard let host = target.host, !host.isEmpty else {
            return .invalid(message: "订阅链接里没有域名（host），无法确认来源，已拒绝导入。",
                            raw: raw)
        }
        let name = param("name")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .confirm(urlString: value, host: host,
                        name: (name?.isEmpty == false) ? name : nil,
                        scheme: scheme)
    }

    private static func isHTTPURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host != nil
    }
}
