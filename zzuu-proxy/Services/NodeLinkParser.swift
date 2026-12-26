import Foundation

/// 手动添加的单个节点：保留原始分享链接，并生成可直接拼进 Mihomo
/// `proxies:` 列表的单行 flow mapping，例如
/// `{name: "x", type: "ss", server: "1.2.3.4", port: 8388, cipher: "aes-256-gcm", password: "...", udp: true}`
struct ManualNode: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var link: String
    var proxyYAML: String
}

/// 节点分享链接解析器：ss / vmess / vless / trojan / hysteria2(hy2) / tuic / anytls。
///
/// - 名称取链接备注（`#name`，vmess 取 JSON 的 `ps`），取不到用服务器主机名。
/// - 解析不了、缺字段、协议或传输方式不支持时抛 `ParseError` 中文报错，不静默丢字段
///   （ss plugin 的未知参数同样报错，避免导入一个连不上的节点还以为成功）。
/// - YAML 输出为单行 flow mapping：字符串双引号并转义，数字/布尔裸写，
///   IPv6 主机去方括号，端口校验 1–65535，base64 兼容 URL-safe 与缺 padding。
enum NodeLinkParser {

    enum ParseError: LocalizedError {
        case emptyLink
        case unsupportedScheme(String)
        case malformed(String)
        case missingField(String)
        case invalidPort(String)
        case invalidBase64(String)
        case unsupportedNetwork(protocolName: String, network: String, supported: String)
        case unsupportedPlugin(String)

        var errorDescription: String? {
            switch self {
            case .emptyLink:
                return "链接为空，请粘贴节点分享链接"
            case .unsupportedScheme(let scheme):
                return "不支持的协议：\(scheme)（支持 ss、vmess、vless、trojan、hysteria2、hy2、tuic、anytls）"
            case .malformed(let detail):
                return "链接格式不对：\(detail)"
            case .missingField(let field):
                return "链接缺少字段：\(field)"
            case .invalidPort(let value):
                return "端口无效：\(value)（应在 1–65535 之间）"
            case .invalidBase64(let context):
                return "链接格式不对：\(context) 不是有效的 base64"
            case .unsupportedNetwork(let protocolName, let network, let supported):
                return "不支持的传输方式：\(protocolName) 的 network=\(network)（支持 \(supported)）"
            case .unsupportedPlugin(let plugin):
                return "不支持的 ss plugin：\(plugin)（仅支持 obfs 与 v2ray-plugin）"
            }
        }
    }

    static func parse(_ link: String) throws -> ManualNode {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ParseError.emptyLink }
        guard let separator = trimmed.range(of: "://") else {
            throw ParseError.malformed("应为 ss://、vmess://、vless:// 等分享链接")
        }
        let scheme = String(trimmed[..<separator.lowerBound]).lowercased()
        let rest = String(trimmed[separator.upperBound...])
        guard !rest.isEmpty else {
            throw ParseError.malformed("\(scheme):// 后面为空")
        }

        let parsed: (name: String, fields: Fields)
        switch scheme {
        case "ss":
            parsed = try parseShadowsocks(rest)
        case "vmess":
            parsed = try parseVMess(rest)
        case "vless":
            parsed = try parseVLESS(rest)
        case "trojan":
            parsed = try parseTrojan(rest)
        case "hysteria2", "hy2":
            parsed = try parseHysteria2(rest)
        case "tuic":
            parsed = try parseTUIC(rest)
        case "anytls":
            parsed = try parseAnyTLS(rest)
        default:
            throw ParseError.unsupportedScheme(scheme.isEmpty ? "（空）" : scheme)
        }
        return ManualNode(name: parsed.name, link: trimmed, proxyYAML: yamlFlow(parsed.fields))
    }

    // MARK: - ss

    /// 形态一（SIP002）：`ss://base64(method:password)@host:port/?plugin=...#name`
    /// 形态二（明文 userinfo）：`ss://method:password@host:port#name`
    /// 形态三（整段 base64）：`ss://base64(method:password@host:port)#name`
    private static func parseShadowsocks(_ rest: String) throws -> (name: String, fields: Fields) {
        let parts = splitLink(rest)
        var method: String
        var password: String
        var host: String
        var port: Int

        if let at = parts.main.lastIndex(of: "@") {
            // userinfo 可能是标准 base64（含 `/`、`+`），所以先按最后一个 @ 切，
            // 不能先按 `/` 切路径；host:port 后面的 `/` 才是路径分隔符。
            let userinfo = String(parts.main[..<at])
            var hostPort = String(parts.main[parts.main.index(after: at)...])
            if let slash = hostPort.firstIndex(of: "/") {
                hostPort = String(hostPort[..<slash])
            }
            let credentials = try shadowsocksCredentials(userinfo)
            method = credentials.method
            password = credentials.password
            let parsed = try parseHostPort(hostPort, allowPortRange: false)
            host = parsed.host
            port = parsed.port
        } else {
            var decoded = base64DecodeString(parts.main)
            if decoded == nil, parts.main.hasSuffix("/") {
                decoded = base64DecodeString(String(parts.main.dropLast()))
            }
            guard let decoded else {
                throw ParseError.invalidBase64("ss 链接主体")
            }
            guard let at = decoded.lastIndex(of: "@") else {
                throw ParseError.malformed("ss 整段 base64 解码后缺少 @（应为 method:password@host:port）")
            }
            let userinfo = String(decoded[..<at])
            var hostPort = String(decoded[decoded.index(after: at)...])
            if let slash = hostPort.firstIndex(of: "/") {
                hostPort = String(hostPort[..<slash])
            }
            guard let colon = userinfo.firstIndex(of: ":") else {
                throw ParseError.malformed("ss 整段 base64 解码后缺少 method:password")
            }
            method = String(userinfo[..<colon])
            password = String(userinfo[userinfo.index(after: colon)...])
            let parsed = try parseHostPort(hostPort, allowPortRange: false)
            host = parsed.host
            port = parsed.port
        }

        method = method.trimmingCharacters(in: .whitespaces).lowercased()
        guard !method.isEmpty else {
            throw ParseError.missingField("cipher（加密方式）")
        }
        guard !password.isEmpty || method == "none" else {
            throw ParseError.missingField("password（密码）")
        }

        let name = resolveName(fragment: parts.fragmentName, preferred: nil, server: host)
        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("ss")),
            ("server", .string(host)),
            ("port", .int(port)),
            ("cipher", .string(method)),
            ("password", .string(password)),
            ("udp", .bool(true)),
        ]
        fields += try shadowsocksPluginFields(query: parts.query)
        return (name, fields)
    }

    private static func shadowsocksCredentials(_ userinfo: String) throws -> (method: String, password: String) {
        let percentDecoded = percentDecode(userinfo)
        if let colon = percentDecoded.firstIndex(of: ":") {
            // 明文 method:password；password 可含冒号，只按第一个冒号分隔。
            // base64 字母表里没有冒号，所以有冒号必然是明文形态。
            return (String(percentDecoded[..<colon]),
                    String(percentDecoded[percentDecoded.index(after: colon)...]))
        }
        guard let decoded = base64DecodeString(userinfo) else {
            throw ParseError.invalidBase64("ss 的 userinfo（应为 base64(method:password)）")
        }
        guard let colon = decoded.firstIndex(of: ":") else {
            throw ParseError.malformed("ss userinfo 解码后缺少 method:password")
        }
        return (String(decoded[..<colon]),
                String(decoded[decoded.index(after: colon)...]))
    }

    /// SIP002 plugin 参数：`plugin=obfs-local;obfs=http;obfs-host=...` 或
    /// `plugin=v2ray-plugin;mode=websocket;host=...;path=...;tls`。
    /// 未知 plugin 或未知参数直接报错，不丢弃。
    private static func shadowsocksPluginFields(query: [String: String]) throws -> Fields {
        guard var plugin = nonEmpty(query["plugin"]) else {
            if nonEmpty(query["plugin-opts"]) != nil {
                throw ParseError.malformed("ss 链接有 plugin-opts 但缺少 plugin")
            }
            return []
        }
        if let extra = nonEmpty(query["plugin-opts"]) {
            plugin += ";" + extra
        }

        let segments = plugin.split(separator: ";", omittingEmptySubsequences: true).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        guard let pluginName = segments.first?.lowercased(), !pluginName.isEmpty else {
            return []
        }
        var options: [String: String] = [:]
        var flags: Set<String> = []
        for segment in segments.dropFirst() {
            if let equal = segment.firstIndex(of: "=") {
                let key = String(segment[..<equal]).lowercased().trimmingCharacters(in: .whitespaces)
                options[key] = String(segment[segment.index(after: equal)...])
            } else {
                flags.insert(segment.lowercased())
            }
        }

        switch pluginName {
        case "obfs-local", "simple-obfs", "obfs":
            let knownKeys: Set<String> = ["obfs", "obfs-host", "host"]
            for key in options.keys where !knownKeys.contains(key) {
                throw ParseError.malformed("ss plugin obfs 的参数 \(key) 不支持，无法完整导入")
            }
            for flag in flags {
                throw ParseError.malformed("ss plugin obfs 的参数 \(flag) 不支持，无法完整导入")
            }
            let mode = (nonEmpty(options["obfs"]) ?? "http").lowercased()
            guard mode == "http" || mode == "tls" else {
                throw ParseError.malformed("ss plugin obfs 的模式 \(mode) 不支持（仅 http/tls）")
            }
            var opts: Fields = [("mode", .string(mode))]
            if let host = nonEmpty(options["obfs-host"]) ?? nonEmpty(options["host"]) {
                opts.append(("host", .string(host)))
            }
            return [("plugin", .string("obfs")), ("plugin-opts", .mapping(opts))]

        case "v2ray-plugin":
            let knownKeys: Set<String> = ["mode", "host", "path", "tls", "skip-cert-verify", "skipcertverify", "mux"]
            for key in options.keys where !knownKeys.contains(key) {
                throw ParseError.malformed("ss plugin v2ray-plugin 的参数 \(key) 不支持，无法完整导入")
            }
            let knownFlags: Set<String> = ["tls", "mux"]
            for flag in flags where !knownFlags.contains(flag) {
                throw ParseError.malformed("ss plugin v2ray-plugin 的参数 \(flag) 不支持，无法完整导入")
            }
            let mode = (nonEmpty(options["mode"]) ?? "websocket").lowercased()
            guard mode == "websocket" || mode == "quic" else {
                throw ParseError.malformed("ss plugin v2ray-plugin 的模式 \(mode) 不支持（仅 websocket/quic）")
            }
            var opts: Fields = [("mode", .string(mode))]
            if let host = nonEmpty(options["host"]) {
                opts.append(("host", .string(host)))
            }
            if let path = nonEmpty(options["path"]) {
                opts.append(("path", .string(path)))
            }
            var tls = flags.contains("tls")
            if let rawTLS = options["tls"] {
                tls = try parseBoolValue(rawTLS, field: "v2ray-plugin 的 tls")
            }
            if tls {
                opts.append(("tls", .bool(true)))
            }
            if let rawSkip = options["skip-cert-verify"] ?? options["skipcertverify"] {
                let skip = try parseBoolValue(rawSkip, field: "v2ray-plugin 的 skip-cert-verify")
                opts.append(("skip-cert-verify", .bool(skip)))
            }
            var mux = flags.contains("mux")
            if let rawMux = options["mux"] {
                mux = try parseBoolValue(rawMux, field: "v2ray-plugin 的 mux")
            }
            if mux {
                opts.append(("mux", .bool(true)))
            }
            return [("plugin", .string("v2ray-plugin")), ("plugin-opts", .mapping(opts))]

        default:
            throw ParseError.unsupportedPlugin(pluginName)
        }
    }

    // MARK: - vmess

    /// 主形态 base64 JSON；也兼容 `vmess://uuid@host:port?query#name` 的 URI 形态。
    private static func parseVMess(_ rest: String) throws -> (name: String, fields: Fields) {
        let parts = splitLink(rest)
        if parts.main.contains("@") {
            return try parseVMessURI(parts)
        }

        var data = base64DecodeData(parts.main)
        if data == nil, parts.main.hasSuffix("/") {
            data = base64DecodeData(String(parts.main.dropLast()))
        }
        guard let data else {
            throw ParseError.invalidBase64("vmess 链接主体")
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let json = object as? [String: Any] else {
            throw ParseError.malformed("vmess base64 解码后不是 JSON 对象")
        }

        guard let server = nonEmpty(jsonString(json, "add")) else {
            throw ParseError.missingField("add（服务器地址）")
        }
        let serverHost = stripIPv6Brackets(server)
        guard !serverHost.contains(where: { $0.isWhitespace }) else {
            throw ParseError.malformed("vmess 的 add 服务器地址格式不对：\(server)")
        }
        guard let portRaw = jsonString(json, "port") else {
            throw ParseError.missingField("port（端口）")
        }
        guard let port = Int(portRaw.trimmingCharacters(in: .whitespaces)),
              (1...65535).contains(port) else {
            throw ParseError.invalidPort(portRaw)
        }
        guard let uuid = nonEmpty(jsonString(json, "id")) else {
            throw ParseError.missingField("id（UUID）")
        }

        var alterID = 0
        if let aidText = nonEmpty(jsonString(json, "aid")) {
            guard let aid = Int(aidText), aid >= 0 else {
                throw ParseError.malformed("vmess 的 aid=\(aidText) 不是非负整数")
            }
            alterID = aid
        }
        let cipher = (nonEmpty(jsonString(json, "scy")) ?? "auto").lowercased()

        let tlsRaw = (nonEmpty(jsonString(json, "tls")) ?? "").lowercased()
        let tls: Bool
        switch tlsRaw {
        case "", "none", "false", "0":
            tls = false
        case "tls", "true", "1":
            tls = true
        default:
            throw ParseError.malformed("vmess 的 tls=\(tlsRaw) 不支持（应为 tls 或空）")
        }
        let skipCertVerify = try jsonBool(json,
                                          keys: ["allowInsecure", "allow-insecure", "skip-cert-verify", "skipCertVerify"],
                                          field: "vmess 的 allowInsecure") ?? false

        let host = nonEmpty(jsonString(json, "host"))
        let name = resolveName(fragment: parts.fragmentName,
                               preferred: jsonString(json, "ps"),
                               server: serverHost)
        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("vmess")),
            ("server", .string(serverHost)),
            ("port", .int(port)),
            ("uuid", .string(uuid)),
            ("alterId", .int(alterID)),
            ("cipher", .string(cipher)),
            ("udp", .bool(true)),
            ("tls", .bool(tls)),
            ("skip-cert-verify", .bool(skipCertVerify)),
        ]
        var servername = nonEmpty(jsonString(json, "sni"))
        if servername == nil, let host {
            servername = nonEmpty(host.split(separator: ",").first.map { String($0) })
        }
        if tls, let servername {
            fields.append(("servername", .string(servername)))
        }
        if let fingerprint = nonEmpty(jsonString(json, "fp")) {
            fields.append(("client-fingerprint", .string(fingerprint)))
        }
        let alpn = alpnList(jsonString(json, "alpn"))
        if !alpn.isEmpty {
            fields.append(("alpn", .array(alpn.map { YAMLValue.string($0) })))
        }
        fields += try transportFields(protocolName: "vmess",
                                      network: jsonString(json, "net"),
                                      host: host,
                                      path: jsonString(json, "path"),
                                      serviceName: nil,
                                      headerType: jsonString(json, "type"),
                                      allowedNetworks: ["tcp", "ws", "grpc", "http", "h2", "httpupgrade"])
        return (name, fields)
    }

    private static func parseVMessURI(_ parts: LinkParts) throws -> (name: String, fields: Fields) {
        let authority = try parseAuthority(parts.main, allowPortRange: false)
        guard let userinfo = authority.userinfo,
              let uuid = nonEmpty(percentDecode(userinfo)) else {
            throw ParseError.missingField("id（UUID）")
        }
        let query = parts.query
        let security = try parseSecurity(queryValue(query, ["security"]), protocolName: "vmess")
        guard !security.reality else {
            throw ParseError.malformed("vmess 不支持 security=reality")
        }

        var alterID = 0
        if let aidText = queryValue(query, ["aid", "alterid", "alter-id"]) {
            guard let aid = Int(aidText), aid >= 0 else {
                throw ParseError.malformed("vmess 的 aid=\(aidText) 不是非负整数")
            }
            alterID = aid
        }
        let cipher = (queryValue(query, ["encryption", "scy", "cipher"]) ?? "auto").lowercased()
        let skipCertVerify = try boolQueryValue(query,
                                                ["allowinsecure", "allow-insecure", "insecure"],
                                                field: "allowInsecure") ?? false
        let host = queryValue(query, ["host"])
        let name = resolveName(fragment: parts.fragmentName, preferred: nil, server: authority.host)
        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("vmess")),
            ("server", .string(authority.host)),
            ("port", .int(authority.port)),
            ("uuid", .string(uuid)),
            ("alterId", .int(alterID)),
            ("cipher", .string(cipher)),
            ("udp", .bool(true)),
            ("tls", .bool(security.tls)),
            ("skip-cert-verify", .bool(skipCertVerify)),
        ]
        if security.tls, let servername = queryValue(query, ["sni", "servername"]) ?? host {
            fields.append(("servername", .string(servername)))
        }
        if let fingerprint = queryValue(query, ["fp", "fingerprint"]) {
            fields.append(("client-fingerprint", .string(fingerprint)))
        }
        let alpn = alpnList(queryValue(query, ["alpn"]))
        if !alpn.isEmpty {
            fields.append(("alpn", .array(alpn.map { YAMLValue.string($0) })))
        }
        fields += try transportFields(protocolName: "vmess",
                                      network: queryValue(query, ["type", "network"]),
                                      host: host,
                                      path: queryValue(query, ["path"]) ?? authority.urlPath,
                                      serviceName: queryValue(query, ["servicename", "service_name", "service-name"]),
                                      headerType: queryValue(query, ["headertype", "header-type"]),
                                      allowedNetworks: ["tcp", "ws", "grpc", "http", "h2", "httpupgrade"])
        return (name, fields)
    }

    // MARK: - vless

    private static func parseVLESS(_ rest: String) throws -> (name: String, fields: Fields) {
        let parts = splitLink(rest)
        let authority = try parseAuthority(parts.main, allowPortRange: false)
        guard let userinfo = authority.userinfo,
              let uuid = nonEmpty(percentDecode(userinfo)) else {
            throw ParseError.missingField("uuid")
        }
        let query = parts.query
        let security = try parseSecurity(queryValue(query, ["security"]), protocolName: "vless")
        let host = queryValue(query, ["host"])
        let name = resolveName(fragment: parts.fragmentName, preferred: nil, server: authority.host)

        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("vless")),
            ("server", .string(authority.host)),
            ("port", .int(authority.port)),
            ("uuid", .string(uuid)),
        ]
        if let flow = queryValue(query, ["flow"]) {
            fields.append(("flow", .string(flow)))
        }
        if let encryption = queryValue(query, ["encryption"]) {
            fields.append(("encryption", .string(encryption)))
        }
        fields.append(("udp", .bool(true)))
        fields.append(("tls", .bool(security.tls)))

        if security.tls {
            let skipCertVerify = try boolQueryValue(query,
                                                    ["allowinsecure", "allow-insecure", "insecure"],
                                                    field: "allowInsecure") ?? false
            fields.append(("skip-cert-verify", .bool(skipCertVerify)))
            if let servername = queryValue(query, ["sni", "servername", "peer"]) ?? host {
                fields.append(("servername", .string(servername)))
            }
            // Reality 链接通常带 fp；没带时按惯例补 chrome，内核需要一个指纹
            let fingerprint = queryValue(query, ["fp", "fingerprint"])
                ?? (security.reality ? "chrome" : nil)
            if let fingerprint {
                fields.append(("client-fingerprint", .string(fingerprint)))
            }
            if !security.reality {
                let alpn = alpnList(queryValue(query, ["alpn"]))
                if !alpn.isEmpty {
                    fields.append(("alpn", .array(alpn.map { YAMLValue.string($0) })))
                }
            }
        }

        if security.reality {
            guard let publicKey = queryValue(query, ["pbk", "publickey", "public-key"]) else {
                throw ParseError.missingField("pbk（Reality public-key）")
            }
            var realityOpts: Fields = [("public-key", .string(publicKey))]
            if let shortID = queryValue(query, ["sid", "shortid", "short-id"]) {
                realityOpts.append(("short-id", .string(shortID)))
            }
            if let spiderX = queryValue(query, ["spx", "spiderx", "spider-x"]) {
                realityOpts.append(("spider-x", .string(spiderX)))
            }
            fields.append(("reality-opts", .mapping(realityOpts)))
        }

        fields += try transportFields(protocolName: "vless",
                                      network: queryValue(query, ["type", "network"]),
                                      host: host,
                                      path: queryValue(query, ["path"]) ?? authority.urlPath,
                                      serviceName: queryValue(query, ["servicename", "service_name", "service-name"]),
                                      headerType: queryValue(query, ["headertype", "header-type"]),
                                      allowedNetworks: ["tcp", "ws", "grpc", "http", "h2", "httpupgrade"])
        return (name, fields)
    }

    // MARK: - trojan

    private static func parseTrojan(_ rest: String) throws -> (name: String, fields: Fields) {
        let parts = splitLink(rest)
        let authority = try parseAuthority(parts.main, allowPortRange: false)
        guard let userinfo = authority.userinfo else {
            throw ParseError.missingField("password（密码）")
        }
        // 整个 userinfo 就是密码（可含冒号），只做 percent 解码
        let password = percentDecode(userinfo)
        guard !password.isEmpty else {
            throw ParseError.missingField("password（密码）")
        }
        let query = parts.query
        let name = resolveName(fragment: parts.fragmentName, preferred: nil, server: authority.host)

        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("trojan")),
            ("server", .string(authority.host)),
            ("port", .int(authority.port)),
            ("password", .string(password)),
            ("udp", .bool(true)),
        ]
        if let sni = queryValue(query, ["sni", "peer", "servername"]) {
            fields.append(("sni", .string(sni)))
        }
        let skipCertVerify = try boolQueryValue(query,
                                                ["allowinsecure", "allow-insecure", "insecure"],
                                                field: "allowInsecure") ?? false
        fields.append(("skip-cert-verify", .bool(skipCertVerify)))
        if let fingerprint = queryValue(query, ["fp", "fingerprint"]) {
            fields.append(("client-fingerprint", .string(fingerprint)))
        }
        let alpn = alpnList(queryValue(query, ["alpn"]))
        if !alpn.isEmpty {
            fields.append(("alpn", .array(alpn.map { YAMLValue.string($0) })))
        }
        fields += try transportFields(protocolName: "trojan",
                                      network: queryValue(query, ["type", "network"]),
                                      host: queryValue(query, ["host"]),
                                      path: queryValue(query, ["path"]) ?? authority.urlPath,
                                      serviceName: queryValue(query, ["servicename", "service_name", "service-name"]),
                                      headerType: queryValue(query, ["headertype", "header-type"]),
                                      allowedNetworks: ["tcp", "ws", "grpc", "httpupgrade"])
        return (name, fields)
    }

    // MARK: - hysteria2

    private static func parseHysteria2(_ rest: String) throws -> (name: String, fields: Fields) {
        let parts = splitLink(rest)
        // 允许 host:443,20000-30000 这类端口跳跃写法
        let authority = try parseAuthority(parts.main, allowPortRange: true)
        let query = parts.query

        var auth: String?
        if let userinfo = authority.userinfo {
            auth = percentDecode(userinfo)
        }
        if auth == nil || auth?.isEmpty == true {
            auth = query["auth"] ?? query["password"]
        }
        guard let auth, !auth.isEmpty else {
            throw ParseError.missingField("auth（认证密码）")
        }

        let name = resolveName(fragment: parts.fragmentName, preferred: nil, server: authority.host)
        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("hysteria2")),
            ("server", .string(authority.host)),
            ("port", .int(authority.port)),
            ("password", .string(auth)),
        ]

        if let ports = authority.ports ?? queryValue(query, ["mport", "ports", "port-hopping"]) {
            // 校验格式（单端口/端口段/逗号组合），不合法直接报错
            _ = try parsePortPart(ports, allowPortRange: true)
            fields.append(("ports", .string(ports)))
        }
        if let hopText = queryValue(query, ["hopinterval", "hop-interval", "hop_interval"]) {
            guard let hopInterval = Int(hopText), hopInterval > 0 else {
                throw ParseError.malformed("hysteria2 的 hop-interval=\(hopText) 不是正整数（秒）")
            }
            fields.append(("hop-interval", .int(hopInterval)))
        }
        if let upRaw = queryValue(query, ["up", "upmbps", "up-mbps", "up_mbps"]) {
            fields.append(("up", .string(try bandwidthValue(upRaw, field: "up"))))
        }
        if let downRaw = queryValue(query, ["down", "downmbps", "down-mbps", "down_mbps"]) {
            fields.append(("down", .string(try bandwidthValue(downRaw, field: "down"))))
        }

        let obfsPassword = query["obfs-password"] ?? query["obfspassword"] ?? query["obfs_password"]
        var obfs = queryValue(query, ["obfs"])?.lowercased()
        if obfs == nil, let obfsPassword, !obfsPassword.isEmpty {
            // 只给了 obfs-password 时按惯例是 salamander
            obfs = "salamander"
        }
        if let obfs {
            guard let obfsPassword, !obfsPassword.isEmpty else {
                throw ParseError.missingField("obfs-password（混淆密码）")
            }
            fields.append(("obfs", .string(obfs)))
            fields.append(("obfs-password", .string(obfsPassword)))
        }

        if let sni = queryValue(query, ["sni", "peer", "servername"]) {
            fields.append(("sni", .string(sni)))
        }
        let skipCertVerify = try boolQueryValue(query,
                                                ["insecure", "allowinsecure", "allow-insecure"],
                                                field: "insecure") ?? false
        fields.append(("skip-cert-verify", .bool(skipCertVerify)))
        let alpn = alpnList(queryValue(query, ["alpn"]))
        if !alpn.isEmpty {
            fields.append(("alpn", .array(alpn.map { YAMLValue.string($0) })))
        }
        if let fingerprint = queryValue(query, ["pinsha256", "pin-sha256", "fingerprint"]) {
            fields.append(("fingerprint", .string(fingerprint)))
        }
        return (name, fields)
    }

    /// 链接里 up/down 可能是纯数字（Mbps）或带单位的字符串；
    /// Mihomo hysteria2 的 up/down 是带单位字符串，如 "50 Mbps"。
    private static func bandwidthValue(_ raw: String, field: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if let mbps = Int(value) {
            guard mbps > 0 else {
                throw ParseError.malformed("hysteria2 的 \(field)=\(raw) 不是有效带宽")
            }
            return "\(mbps) Mbps"
        }
        if value.rangeOfCharacter(from: .letters) != nil {
            return value
        }
        throw ParseError.malformed("hysteria2 的 \(field)=\(raw) 不是有效带宽")
    }

    // MARK: - tuic

    private static func parseTUIC(_ rest: String) throws -> (name: String, fields: Fields) {
        let parts = splitLink(rest)
        let authority = try parseAuthority(parts.main, allowPortRange: false)
        guard let userinfo = authority.userinfo else {
            throw ParseError.missingField("uuid:password")
        }
        let decoded = percentDecode(userinfo)
        let query = parts.query
        let name = resolveName(fragment: parts.fragmentName, preferred: nil, server: authority.host)

        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("tuic")),
            ("server", .string(authority.host)),
            ("port", .int(authority.port)),
        ]
        if let colon = decoded.firstIndex(of: ":") {
            // uuid:password，password 可含冒号，只按第一个冒号分隔
            let uuid = String(decoded[..<colon]).trimmingCharacters(in: .whitespaces)
            let password = String(decoded[decoded.index(after: colon)...])
            guard !uuid.isEmpty else {
                throw ParseError.missingField("uuid")
            }
            guard !password.isEmpty else {
                throw ParseError.missingField("password（密码）")
            }
            fields.append(("uuid", .string(uuid)))
            fields.append(("password", .string(password)))
        } else {
            // 无冒号视为 TUIC v4 的 token 形态
            guard !decoded.isEmpty else {
                throw ParseError.missingField("uuid:password")
            }
            fields.append(("token", .string(decoded)))
        }

        if let congestion = queryValue(query, ["congestion_control", "congestion-controller", "congestioncontroller"]) {
            fields.append(("congestion-controller", .string(congestion)))
        }
        if let udpRelayMode = queryValue(query, ["udp_relay_mode", "udp-relay-mode", "udprelaymode"]) {
            fields.append(("udp-relay-mode", .string(udpRelayMode)))
        }
        let alpn = alpnList(queryValue(query, ["alpn"]))
        if !alpn.isEmpty {
            fields.append(("alpn", .array(alpn.map { YAMLValue.string($0) })))
        }
        if let sni = queryValue(query, ["sni", "peer", "servername"]) {
            fields.append(("sni", .string(sni)))
        }
        let skipCertVerify = try boolQueryValue(query,
                                                ["allow_insecure", "allowinsecure", "allow-insecure", "insecure"],
                                                field: "allow_insecure") ?? false
        fields.append(("skip-cert-verify", .bool(skipCertVerify)))

        if let disableSNI = try boolQueryValue(query, ["disable_sni", "disable-sni", "disablesni"],
                                               field: "disable_sni") {
            fields.append(("disable-sni", .bool(disableSNI)))
        }
        if let reduceRTT = try boolQueryValue(query, ["reduce_rtt", "reduce-rtt", "reducertt"],
                                              field: "reduce_rtt") {
            fields.append(("reduce-rtt", .bool(reduceRTT)))
        }
        if let fastOpen = try boolQueryValue(query, ["fast_open", "fast-open", "fastopen"],
                                             field: "fast_open") {
            fields.append(("fast-open", .bool(fastOpen)))
        }
        if let heartbeat = queryValue(query, ["heartbeat_interval", "heartbeat-interval", "heartbeatinterval"]) {
            fields.append(("heartbeat-interval",
                           .int(try millisecondsValue(heartbeat, field: "heartbeat_interval"))))
        }
        if let requestTimeout = queryValue(query, ["request_timeout", "request-timeout", "requesttimeout"]) {
            fields.append(("request-timeout",
                           .int(try millisecondsValue(requestTimeout, field: "request_timeout"))))
        }
        if let maxStreamsText = queryValue(query, ["max_open_streams", "max-open-streams", "maxopenstreams"]) {
            guard let maxStreams = Int(maxStreamsText), maxStreams > 0 else {
                throw ParseError.malformed("tuic 的 max_open_streams=\(maxStreamsText) 不是正整数")
            }
            fields.append(("max-open-streams", .int(maxStreams)))
        }
        return (name, fields)
    }

    // MARK: - anytls

    /// anytls://password@host:port/?sni=...&insecure=1&alpn=h2#name
    /// Mihomo 字段：password / sni / alpn / skip-cert-verify /
    /// client-fingerprint / fingerprint / udp / idle-session-* / min-idle-session。
    private static func parseAnyTLS(_ rest: String) throws -> (name: String, fields: Fields) {
        let parts = splitLink(rest)
        let authority = try parseAuthority(parts.main, allowPortRange: false)
        let query = parts.query
        var password: String?
        if let userinfo = authority.userinfo {
            password = percentDecode(userinfo)
        }
        if password == nil || password?.isEmpty == true {
            password = query["password"] ?? query["auth"]
        }
        guard let password, !password.isEmpty else {
            throw ParseError.missingField("password（密码）")
        }
        let name = resolveName(fragment: parts.fragmentName, preferred: nil, server: authority.host)
        var fields: Fields = [
            ("name", .string(name)),
            ("type", .string("anytls")),
            ("server", .string(authority.host)),
            ("port", .int(authority.port)),
            ("password", .string(password)),
            ("udp", .bool(try boolQueryValue(query, ["udp"], field: "udp") ?? true)),
        ]
        if let sni = queryValue(query, ["sni", "peer", "servername"]) {
            fields.append(("sni", .string(sni)))
        }
        let skipCertVerify = try boolQueryValue(query,
                                                ["insecure", "allowinsecure", "allow-insecure", "skip-cert-verify"],
                                                field: "insecure") ?? false
        fields.append(("skip-cert-verify", .bool(skipCertVerify)))
        let alpn = alpnList(queryValue(query, ["alpn"]))
        if !alpn.isEmpty {
            fields.append(("alpn", .array(alpn.map { YAMLValue.string($0) })))
        }
        if let fingerprint = queryValue(query, ["fp", "client-fingerprint", "clientfingerprint"]) {
            fields.append(("client-fingerprint", .string(fingerprint)))
        }
        if let certFingerprint = queryValue(query, ["fingerprint", "pinsha256", "pin-sha256"]) {
            fields.append(("fingerprint", .string(certFingerprint)))
        }
        for (keys, field) in [(["idle-session-check-interval", "idle_session_check_interval"], "idle-session-check-interval"),
                              (["idle-session-timeout", "idle_session_timeout"], "idle-session-timeout"),
                              (["min-idle-session", "min_idle_session"], "min-idle-session")] {
            if let raw = queryValue(query, keys) {
                guard let value = Int(raw), value >= 0 else {
                    throw ParseError.malformed("anytls 的 \(field)=\(raw) 不是非负整数")
                }
                fields.append((field, .int(value)))
            }
        }
        return (name, fields)
    }

    /// tuic 的时间参数链接里可能是毫秒数、"10000ms" 或 "10s"；Mihomo 字段是毫秒整数。
    private static func millisecondsValue(_ raw: String, field: String) throws -> Int {
        let value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let milliseconds: Int?
        if value.hasSuffix("ms") {
            milliseconds = Int(value.dropLast(2))
        } else if value.hasSuffix("s") {
            if let seconds = Double(value.dropLast()),
               seconds.isFinite, seconds > 0, seconds <= 86_400 {
                milliseconds = Int(seconds * 1000)
            } else {
                milliseconds = nil
            }
        } else {
            milliseconds = Int(value)
        }
        guard let milliseconds, milliseconds > 0 else {
            throw ParseError.malformed("tuic 的 \(field)=\(raw) 不是有效时长")
        }
        return milliseconds
    }

    // MARK: - 传输层（ws / grpc / http / h2）

    private static func transportFields(protocolName: String,
                                        network rawNetwork: String?,
                                        host: String?,
                                        path: String?,
                                        serviceName: String?,
                                        headerType: String?,
                                        allowedNetworks: Set<String>) throws -> Fields {
        var network = (nonEmpty(rawNetwork) ?? "tcp").lowercased()
        if network == "websocket" {
            network = "ws"
        }
        let header = (nonEmpty(headerType) ?? "none").lowercased()
        if network == "tcp", header == "http" {
            // tcp + http 头伪装在 Mihomo 里对应 network: http
            network = "http"
        }
        guard allowedNetworks.contains(network) else {
            let supported = allowedNetworks.sorted().joined(separator: "、")
            throw ParseError.unsupportedNetwork(protocolName: protocolName,
                                                network: network,
                                                supported: supported)
        }

        switch network {
        case "tcp":
            guard header == "none" || header == "http" else {
                throw ParseError.malformed("\(protocolName) 的 headerType=\(header) 不支持（仅 none/http）")
            }
            return [("network", .string("tcp"))]

        case "ws", "httpupgrade":
            let wsPath = parseWebSocketPath(nonEmpty(path) ?? "/")
            var opts: Fields = [("path", .string(wsPath.path))]
            if let host = nonEmpty(host) {
                opts.append(("headers", .mapping([("Host", .string(host))])))
            }
            if let earlyData = wsPath.earlyData {
                opts.append(("max-early-data", .int(earlyData)))
                opts.append(("early-data-header-name", .string("Sec-WebSocket-Protocol")))
            }
            if network == "httpupgrade" {
                opts.append(("v2ray-http-upgrade", .bool(true)))
            }
            return [("network", .string("ws")), ("ws-opts", .mapping(opts))]

        case "grpc":
            var service = nonEmpty(serviceName) ?? nonEmpty(path) ?? ""
            while service.hasPrefix("/") {
                service.removeFirst()
            }
            return [("network", .string("grpc")),
                    ("grpc-opts", .mapping([("grpc-service-name", .string(service))]))]

        case "http":
            var opts: Fields = [
                ("method", .string("GET")),
                ("path", .array([.string(nonEmpty(path) ?? "/")])),
            ]
            if let host = nonEmpty(host) {
                let hosts = hostList(host)
                if !hosts.isEmpty {
                    opts.append(("headers",
                                 .mapping([("Host", .array(hosts.map { YAMLValue.string($0) }))])))
                }
            }
            return [("network", .string("http")), ("http-opts", .mapping(opts))]

        case "h2":
            var opts: Fields = []
            if let host = nonEmpty(host) {
                let hosts = hostList(host)
                if !hosts.isEmpty {
                    opts.append(("host", .array(hosts.map { YAMLValue.string($0) })))
                }
            }
            opts.append(("path", .string(nonEmpty(path) ?? "/")))
            return [("network", .string("h2")), ("h2-opts", .mapping(opts))]

        default:
            // allowedNetworks 已校验，理论上到不了；仍明确报错不静默
            let supported = allowedNetworks.sorted().joined(separator: "、")
            throw ParseError.unsupportedNetwork(protocolName: protocolName,
                                                network: network,
                                                supported: supported)
        }
    }

    /// ws path 里可能带 `?ed=2048` 的 early data 参数，拆成 Mihomo 的
    /// max-early-data / early-data-header-name，其余 query 原样留在 path 里。
    private static func parseWebSocketPath(_ rawPath: String) -> (path: String, earlyData: Int?) {
        guard let question = rawPath.firstIndex(of: "?") else {
            return (rawPath, nil)
        }
        let base = String(rawPath[..<question])
        let queryString = String(rawPath[rawPath.index(after: question)...])
        var kept: [String] = []
        var earlyData: Int?
        for pair in queryString.split(separator: "&", omittingEmptySubsequences: true) {
            let pairParts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pairParts.count == 2,
               String(pairParts[0]).lowercased() == "ed",
               let value = Int(pairParts[1]), value > 0 {
                earlyData = value
            } else {
                kept.append(String(pair))
            }
        }
        let path: String
        if kept.isEmpty {
            path = base.isEmpty ? "/" : base
        } else {
            path = base + "?" + kept.joined(separator: "&")
        }
        return (path, earlyData)
    }

    private static func hostList(_ host: String) -> [String] {
        host.split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: - 链接拆分与 authority

    private struct LinkParts {
        var main: String
        /// query 键已统一小写（serviceName → servicename），值已 percent 解码；
        /// `+` 不当空格，避免损坏密码类参数。
        var query: [String: String]
        var fragmentName: String?
    }

    private static func splitLink(_ rest: String) -> LinkParts {
        var mainAndQuery = rest
        var fragmentName: String?
        if let hash = rest.firstIndex(of: "#") {
            let rawFragment = String(rest[rest.index(after: hash)...])
            fragmentName = nonEmpty(percentDecode(rawFragment))
            mainAndQuery = String(rest[..<hash])
        }

        var main = mainAndQuery
        var query: [String: String] = [:]
        if let question = mainAndQuery.firstIndex(of: "?") {
            main = String(mainAndQuery[..<question])
            let queryString = String(mainAndQuery[mainAndQuery.index(after: question)...])
            for pair in queryString.split(separator: "&", omittingEmptySubsequences: true) {
                if let equal = pair.firstIndex(of: "=") {
                    let key = percentDecode(String(pair[..<equal]))
                        .lowercased()
                        .trimmingCharacters(in: .whitespaces)
                    let value = percentDecode(String(pair[pair.index(after: equal)...]))
                    if !key.isEmpty {
                        query[key] = value
                    }
                } else {
                    let key = percentDecode(String(pair))
                        .lowercased()
                        .trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty {
                        query[key] = ""
                    }
                }
            }
        }
        return LinkParts(main: main, query: query, fragmentName: fragmentName)
    }

    private struct AuthorityParts {
        var userinfo: String?
        var host: String
        var port: Int
        /// hysteria2 端口跳跃范围，如 "20000-30000"
        var ports: String?
        /// authority 后面的 URL 路径（ws 链接偶尔把 path 写在这里）
        var urlPath: String?
    }

    private static func parseAuthority(_ main: String, allowPortRange: Bool) throws -> AuthorityParts {
        var authority = main
        var urlPath: String?
        if let slash = main.firstIndex(of: "/") {
            authority = String(main[..<slash])
            let rawPath = String(main[slash...])
            urlPath = rawPath == "/" ? nil : percentDecode(rawPath)
        }
        var userinfo: String?
        var hostPort = authority
        if let at = authority.lastIndex(of: "@") {
            userinfo = String(authority[..<at])
            hostPort = String(authority[authority.index(after: at)...])
        }
        let parsed = try parseHostPort(hostPort, allowPortRange: allowPortRange)
        return AuthorityParts(userinfo: userinfo,
                              host: parsed.host,
                              port: parsed.port,
                              ports: parsed.ports,
                              urlPath: urlPath)
    }

    private static func parseHostPort(_ raw: String,
                                      allowPortRange: Bool) throws -> (host: String, port: Int, ports: String?) {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else {
            throw ParseError.missingField("server（服务器地址）")
        }

        var host: String
        var portPart: String?
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else {
                throw ParseError.malformed("IPv6 地址缺少右方括号：\(value)")
            }
            host = String(value[value.index(after: value.startIndex)..<close])
            let remainder = String(value[value.index(after: close)...])
            if remainder.isEmpty {
                portPart = nil
            } else if remainder.hasPrefix(":") {
                portPart = String(remainder.dropFirst())
            } else {
                throw ParseError.malformed("服务器地址格式不对：\(value)")
            }
        } else if let colon = value.lastIndex(of: ":") {
            // 裸 IPv6（无方括号）时最后一个冒号后是端口，其余冒号属于地址
            host = String(value[..<colon])
            portPart = String(value[value.index(after: colon)...])
        } else {
            host = value
            portPart = nil
        }

        host = percentDecode(host).trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else {
            throw ParseError.missingField("server（服务器地址）")
        }
        if host.contains(where: { $0.isWhitespace })
            || host.contains("/") || host.contains("@")
            || host.contains("[") || host.contains("]") {
            throw ParseError.malformed("服务器地址格式不对：\(host)")
        }
        guard let portPart, !portPart.isEmpty else {
            throw ParseError.missingField("port（端口）")
        }
        let parsedPort = try parsePortPart(portPart, allowPortRange: allowPortRange)
        return (host: host, port: parsedPort.port, ports: parsedPort.ports)
    }

    /// 单端口 "443"；hysteria2 允许 "443,20000-30000" 或纯范围 "20000-30000"
    /// （纯范围时 port 取范围起始端口，ports 保留整串）。
    private static func parsePortPart(_ raw: String,
                                      allowPortRange: Bool) throws -> (port: Int, ports: String?) {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if value.contains(",") || value.contains("-") {
            guard allowPortRange else {
                throw ParseError.invalidPort(raw)
            }
            var firstPort: Int?
            for segment in value.split(separator: ",", omittingEmptySubsequences: false) {
                let part = String(segment).trimmingCharacters(in: .whitespaces)
                if part.contains("-") {
                    let bounds = part.split(separator: "-", omittingEmptySubsequences: false)
                    guard bounds.count == 2,
                          let start = Int(bounds[0]),
                          let end = Int(bounds[1]),
                          (1...65535).contains(start),
                          (1...65535).contains(end),
                          start <= end else {
                        throw ParseError.invalidPort(raw)
                    }
                    if firstPort == nil {
                        firstPort = start
                    }
                } else {
                    guard let port = Int(part), (1...65535).contains(port) else {
                        throw ParseError.invalidPort(raw)
                    }
                    if firstPort == nil {
                        firstPort = port
                    }
                }
            }
            guard let firstPort else {
                throw ParseError.invalidPort(raw)
            }
            let segments = value.split(separator: ",").map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            let portsValue: String
            if let first = segments.first, !first.contains("-"), segments.count > 1 {
                portsValue = segments.dropFirst().joined(separator: ",")
            } else {
                portsValue = segments.joined(separator: ",")
            }
            return (port: firstPort, ports: portsValue)
        }

        guard let port = Int(value), (1...65535).contains(port) else {
            throw ParseError.invalidPort(raw)
        }
        return (port: port, ports: nil)
    }

    private static func stripIPv6Brackets(_ host: String) -> String {
        if host.hasPrefix("["), host.hasSuffix("]"), host.count > 2 {
            return String(host.dropFirst().dropLast())
        }
        return host
    }

    // MARK: - 通用小工具

    private static func percentDecode(_ value: String) -> String {
        value.removingPercentEncoding ?? value
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// query 键已小写，keys 传小写形式；返回第一个非空值（已去首尾空白）
    private static func queryValue(_ query: [String: String], _ keys: [String]) -> String? {
        for key in keys {
            if let value = nonEmpty(query[key]) {
                return value
            }
        }
        return nil
    }

    private static func resolveName(fragment: String?, preferred: String?, server: String) -> String {
        let candidate = nonEmpty(fragment) ?? nonEmpty(preferred) ?? server
        let cleaned = String(candidate.map { character -> Character in
            (character.isNewline || character.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }) ? " " : character
        }).trimmingCharacters(in: .whitespaces)
        let name = cleaned.isEmpty ? server : cleaned
        // 保留名与组名/内置项冲突，加后缀避开
        return ["手动节点", "DIRECT", "REJECT", "无节点", "GLOBAL"].contains(name)
            ? name + "·节点" : name
    }

    private static func parseBoolValue(_ raw: String, field: String) throws -> Bool {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "true", "yes", "on":
            return true
        case "0", "false", "no", "off", "":
            return false
        default:
            throw ParseError.malformed("\(field) 的值 \(raw) 不是布尔值（应为 1/0 或 true/false）")
        }
    }

    private static func boolQueryValue(_ query: [String: String],
                                       _ keys: [String],
                                       field: String) throws -> Bool? {
        for key in keys {
            if let raw = query[key] {
                return try parseBoolValue(raw, field: field)
            }
        }
        return nil
    }

    private static func parseSecurity(_ raw: String?,
                                      protocolName: String) throws -> (tls: Bool, reality: Bool) {
        switch (nonEmpty(raw) ?? "none").lowercased() {
        case "none":
            return (tls: false, reality: false)
        case "tls":
            return (tls: true, reality: false)
        case "reality":
            return (tls: true, reality: true)
        default:
            throw ParseError.malformed("\(protocolName) 的 security=\(raw ?? "") 不支持（仅 none/tls/reality）")
        }
    }

    private static func alpnList(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw.split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// base64 解码：兼容 URL-safe（-、_）与缺 padding，也容忍空白与 percent 编码
    private static func base64DecodeData(_ raw: String) -> Data? {
        var value = percentDecode(raw)
        value = String(value.filter { !$0.isWhitespace })
        value = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while value.hasSuffix("=") {
            value.removeLast()
        }
        guard !value.isEmpty, !value.contains("=") else { return nil }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let remainder = value.count % 4
        guard remainder != 1 else { return nil }
        if remainder > 0 {
            value += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: value)
    }

    private static func base64DecodeString(_ raw: String) -> String? {
        guard let data = base64DecodeData(raw) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// vmess JSON 字段可能是字符串也可能是数字（port/aid 常见两种写法）
    private static func jsonString(_ json: [String: Any], _ key: String) -> String? {
        guard let value = json[key] else { return nil }
        if let string = value as? String {
            return string
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    private static func jsonBool(_ json: [String: Any],
                                 keys: [String],
                                 field: String) throws -> Bool? {
        for key in keys {
            guard let value = json[key] else { continue }
            if let string = value as? String {
                return try parseBoolValue(string, field: field)
            }
            if let number = value as? NSNumber {
                return number.boolValue
            }
            throw ParseError.malformed("\(field) 不是布尔值")
        }
        return nil
    }

    // MARK: - YAML flow mapping 输出

    private typealias Fields = [(String, YAMLValue)]

    private indirect enum YAMLValue {
        case string(String)
        case int(Int)
        case bool(Bool)
        case array([YAMLValue])
        case mapping(Fields)
    }

    private static func yamlFlow(_ fields: Fields) -> String {
        return "{" + fields.map { "\($0.0): \(yamlValue($0.1))" }.joined(separator: ", ") + "}"
    }

    private static func yamlValue(_ value: YAMLValue) -> String {
        switch value {
        case .string(let string):
            return yamlQuoted(string)
        case .int(let int):
            return String(int)
        case .bool(let bool):
            return bool ? "true" : "false"
        case .array(let items):
            return "[" + items.map { yamlValue($0) }.joined(separator: ", ") + "]"
        case .mapping(let fields):
            return yamlFlow(fields)
        }
    }

    /// 双引号字符串：转义反斜杠、双引号与控制字符，保证单行输出
    private static func yamlQuoted(_ string: String) -> String {
        var result = "\""
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: // "
                result += "\\\""
            case 0x5C: // \
                result += "\\\\"
            case 0x0A:
                result += "\\n"
            case 0x0D:
                result += "\\r"
            case 0x09:
                result += "\\t"
            case ..<0x20, 0x7F:
                result += String(format: "\\u%04X", Int(scalar.value))
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        result += "\""
        return result
    }
}
