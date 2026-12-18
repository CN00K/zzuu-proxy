import Foundation

/// 未连接时从本地已存订阅 YAML 解析节点与代理组，供节点页/快速切换直接渲染。
/// 纯文本解析（与 ConfigOverride 同路子，不引入 YAML 库）：
/// - proxies：flow mapping 单行与 block mapping 两种写法都认
/// - proxy-groups：name/type/proxies（inline 数组或 block 列表）
/// - use: proxy-providers 的组本地拿不到成员，成员为空时不展示该组
enum LocalProxies {
    struct Endpoint: Equatable {
        var host: String
        var port: Int
    }

    struct Result: Equatable {
        var snapshot = ProxiesSnapshot()
        var endpoints: [String: Endpoint] = [:]
        /// 配置只靠 proxy-providers 拉节点，本地无节点可显示
        var providersOnly = false
    }

    static func parse(_ yaml: String) -> Result {
        var result = Result()
        let blocks = ConfigOverride.parseBlocks(yaml)
        var nodeOrder: [String] = []

        if let proxies = blocks.first(where: { $0.key == "proxies" }) {
            for item in listItems(in: proxies.lines) {
                let fields = itemFields(item)
                guard let name = fields["name"], !name.isEmpty else { continue }
                let type = fields["type"] ?? ""
                if result.snapshot.nodes[name] == nil { nodeOrder.append(name) }
                result.snapshot.nodes[name] = ProxyNode(name: name, type: type, delay: nil)
                if let server = fields["server"], !server.isEmpty,
                   let portText = fields["port"], let port = Int(portText),
                   (1...65535).contains(port) {
                    result.endpoints[name] = Endpoint(host: server, port: port)
                }
            }
        }

        var groups: [ProxyGroup] = []
        if let groupBlock = blocks.first(where: { $0.key == "proxy-groups" }) {
            for item in listItems(in: groupBlock.lines) {
                let fields = itemFields(item)
                guard let name = fields["name"], !name.isEmpty else { continue }
                var members = itemMembers(item)
                // 成员里混入 DIRECT/REJECT 等内置策略时保留，行渲染照常
                members = members.filter { !$0.isEmpty }
                guard !members.isEmpty else { continue }
                let type = fields["type"] ?? "select"
                groups.append(ProxyGroup(name: name,
                                         type: displayGroupType(type),
                                         now: members.first ?? "",
                                         members: members))
            }
        }

        if groups.isEmpty, !nodeOrder.isEmpty {
            groups = [ProxyGroup(name: "节点选择", type: "Selector",
                                 now: nodeOrder.first ?? "", members: nodeOrder)]
        }
        result.snapshot.groups = groups
        result.providersOnly = nodeOrder.isEmpty
            && blocks.contains(where: { $0.key == "proxy-providers" })
        return result
    }

    private static func displayGroupType(_ raw: String) -> String {
        switch raw.lowercased() {
        case "select": return "Selector"
        case "url-test": return "URLTest"
        case "fallback": return "Fallback"
        case "load-balance": return "LoadBalance"
        case "relay": return "Relay"
        default: return raw
        }
    }

    // MARK: - 列表项切分

    /// 一个列表项的原始行（首行已去掉 "- " 前缀，其余为后续缩进行）
    private struct Item {
        var firstLine: String
        var restLines: [String]
        var indent: Int
    }

    private static func listItems(in blockLines: [String]) -> [Item] {
        // 找最小缩进的 "- " 行作为列表项层级
        var itemIndent: Int?
        for line in blockLines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed == "-" || trimmed.hasPrefix("- ") else { continue }
            let indent = line.prefix(while: { $0 == " " }).count
            itemIndent = min(itemIndent ?? indent, indent)
        }
        guard let level = itemIndent else { return [] }

        var items: [Item] = []
        for line in blockLines.dropFirst() {
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if indent == level, trimmed == "-" || trimmed.hasPrefix("- ") {
                let content = trimmed == "-" ? "" : String(trimmed.dropFirst(2))
                items.append(Item(firstLine: content, restLines: [], indent: level))
            } else if !items.isEmpty {
                items[items.count - 1].restLines.append(line)
            }
        }
        return items
    }

    /// 取列表项的顶层键值（name/type/server/port 等），嵌套块忽略
    private static func itemFields(_ item: Item) -> [String: String] {
        var fields: [String: String] = [:]
        let first = item.firstLine.trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("{") {
            return flowFields(first)
        }
        if let kv = keyValue(first) { fields[kv.key] = kv.value }
        // 后续行中缩进最浅的键值层即字段层
        let fieldIndent = item.restLines
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.prefix(while: { $0 == " " }).count }
            .min()
        for line in item.restLines {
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

    /// proxy-groups 项的成员：proxies: [a, b] 或 proxies: 下的 block 列表
    private static func itemMembers(_ item: Item) -> [String] {
        let first = item.firstLine.trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("{") {
            // flow 写法：{name: x, type: select, proxies: [a, b]}
            if let range = first.range(of: "proxies:") {
                let tail = String(first[range.upperBound...])
                if let open = tail.firstIndex(of: "["),
                   let close = tail[open...].firstIndex(of: "]") {
                    let inner = String(tail[tail.index(after: open)..<close])
                    return splitFlowList(inner)
                }
            }
            return []
        }
        var members: [String] = []
        var inProxies = false
        var proxiesIndent = 0
        let lines = [item.firstLine] + item.restLines
        for line in lines {
            let indent = line.prefix(while: { $0 == " " }).count
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let kv = keyValue(trimmed), kv.key == "proxies" {
                if kv.value.hasPrefix("[") {
                    let inner = kv.value.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                    return splitFlowList(inner)
                }
                inProxies = true
                proxiesIndent = indent
                continue
            }
            if inProxies {
                if trimmed == "-" || trimmed.hasPrefix("- ") {
                    let member = trimmed == "-" ? "" : String(trimmed.dropFirst(2))
                    members.append(unquote(member.trimmingCharacters(in: .whitespaces)))
                } else if indent <= proxiesIndent, !trimmed.isEmpty {
                    inProxies = false
                }
            }
        }
        return members
    }

    // MARK: - 标量处理

    private static func keyValue(_ line: String) -> (key: String, value: String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty,
              key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return nil
        }
        var value = String(line[line.index(after: colon)...])
            .trimmingCharacters(in: .whitespaces)
        // 去掉行尾注释（值未加引号时）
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

    /// flow mapping {name: "x", type: ss, server: 1.2.3.4, port: 443, ...}
    /// 只取顶层标量键值，嵌套 {}/[] 跳过
    private static func flowFields(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        var inner = text.trimmingCharacters(in: .whitespaces)
        if inner.hasPrefix("{") { inner = String(inner.dropFirst()) }
        if inner.hasSuffix("}") { inner = String(inner.dropLast()) }
        for part in splitTopLevel(inner) {
            if let kv = keyValue(part.trimmingCharacters(in: .whitespaces)),
               !kv.value.hasPrefix("{"), !kv.value.hasPrefix("[") {
                fields[kv.key] = kv.value
            }
        }
        return fields
    }

    private static func splitFlowList(_ inner: String) -> [String] {
        splitTopLevel(inner)
            .map { unquote($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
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
