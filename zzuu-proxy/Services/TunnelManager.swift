import Foundation
import NetworkExtension
import Network
import WidgetKit

@MainActor
final class TunnelManager: ObservableObject {
    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var mode: ProxyMode = .rule
    @Published private(set) var proxies = ProxiesSnapshot()
    @Published private(set) var traffic = TrafficSnapshot()
    @Published private(set) var uploadHistory: [Int64] = []
    @Published private(set) var downloadHistory: [Int64] = []
    @Published var lastError: String?
    /// 出口 IP 显示文本（IP · 国家 城市），nil = 未查/查询中
    @Published private(set) var exitIPText: String?
    @Published private(set) var exitIPLoading = false
    /// 上次隧道断开/启动失败记录（落盘 UserDefaults，未连接时日志页也能看）
    @Published private(set) var lastFailureRecord: String? =
        UserDefaults.standard.string(forKey: "lastTunnelFailure")
    @Published private(set) var connectedSince: Date?
    @Published private(set) var activeProfileName: String?
    /// 未连接 TCP 连通测速结果（节点名 -> ms，0 = 不通/超时）
    @Published private(set) var offlineDelays: [String: Int] = [:]
    /// 统一测速结果（内核 URLTest + TCP 都写这里，界面只认这一份，0 = 超时）
    @Published private(set) var measuredDelays: [String: Int] = [:]
    /// 每节点最近延迟记录（ms/时间/TCP或内核/失败原因），落盘持久化
    struct DelayRecord: Codable, Equatable {
        var ms: Int
        var at: TimeInterval
        var tcp: Bool
        var error: String?
        var isStale: Bool { Date().timeIntervalSince1970 - at > 1800 }
    }
    @Published private(set) var delayRecords: [String: DelayRecord] = {
        guard let data = UserDefaults.standard.data(forKey: "delayRecords.v1"),
              let decoded = try? JSONDecoder().decode([String: DelayRecord].self, from: data)
        else { return [:] }
        return decoded
    }()
    /// 测速进度（已完成/总数），nil = 没在测
    @Published private(set) var testProgress: (done: Int, total: Int)?

    var isConnected: Bool { status == .connected }

    private var manager: NETunnelProviderManager?
    private var controllerPort = 0
    private var controllerSecret = ""
    private var pollTask: Task<Void, Never>?
    /// 首页是否可见：不可见时不轮询统计，省电防卡
    var homeVisible = true
    /// provider 消息串行链：同一时刻只发一条（参照 Clash-Client IPC channel 做法），
    /// 避免并发 sendProviderMessage 互相顶掉回调
    private var commandChain: Task<Data?, Never>?
    /// 上次总量采样（速率差分兜底）
    private var lastTotals: (up: Int64, down: Int64, at: Date)?
    /// 最近一次统计原始响应（脱敏：只有数字与键名），日志页诊断段展示
    @Published private(set) var lastStatsDiagnostic: String? =
        UserDefaults.standard.string(forKey: "lastStatsDiagnostic")
    /// 最近一次测速原始结果（节点+delay+耗时，脱敏），日志页诊断段展示
    @Published private(set) var lastTestDiagnostic: String? =
        UserDefaults.standard.string(forKey: "lastTestDiagnostic")
    /// 最近一次选节点同步结果（同步了哪些手动组/失败组），日志页诊断段展示
    @Published private(set) var lastSelectDiagnostic: String? =
        UserDefaults.standard.string(forKey: "lastSelectDiagnostic")
    /// 连接前选好的节点，隧道连上后下发内核
    private var pendingSelections: [String: String] = [:]
    /// 最近命令结果分类（guard 失败/发送抛错/超时/回包字节/扩展 error 原文），
    /// 杜绝所有失败都塌成「无响应」；stats 与其他命令分开记
    @Published private(set) var lastStatsCommandOutcome: String? =
        UserDefaults.standard.string(forKey: "lastStatsCommandOutcome")
    @Published private(set) var lastCommandOutcome: String? =
        UserDefaults.standard.string(forKey: "lastCommandOutcome")
    /// controller REST 兜底最近结果/错误（端口、HTTP 状态或 URLError 码）
    @Published private(set) var lastRestDiagnostic: String? =
        UserDefaults.standard.string(forKey: "lastRestDiagnostic")
    /// sweep 回退原因（串行单节点诊断不覆盖它）
    private var sweepFallbackReason: String?
    private var suppressTestDiagnostic = false

    /// 动态推导（主 App ID + ".tunnel"），兼容 ESign 重签改名；旧写死值仅作迁移查找
    private static var tunnelBundleID: String { TunnelIdentifiers.tunnelBundleID }

    init() {
        if let raw = UserDefaults.standard.string(forKey: "proxyMode"),
           let saved = ProxyMode(rawValue: raw) {
            mode = saved
        }
        NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: nil, queue: .main
        ) { [weak self] note in
            guard let connection = note.object as? NEVPNConnection else { return }
            Task { @MainActor in
                guard let self else { return }
                // 只认自家 manager 的状态，其他 VPN/残留配置不驱动本 App
                if let own = self.manager?.connection, connection !== own { return }
                self.handleStatus(connection.status)
            }
        }
        Task { await loadManager() }
    }

    // MARK: - 启停

    /// 启动进行中闸：连点/并发 start 只放行一个，disconnecting 时不抢启
    private var isStarting = false

    func start(subscription: Subscription, settings: AppSettings,
               selections: [String: String] = [:]) async {
        guard !isStarting else { return }
        switch status {
        case .connecting, .connected, .reasserting, .disconnecting:
            return
        default:
            break
        }
        isStarting = true
        defer { isStarting = false }
        lastError = nil
        // 连接前结构化校验：坏节点隔离后其余照常连，全部坏才明确失败不启动
        let validated = ConfigValidation.validate(
            subscription.configYAML, source: "连接前", profileName: subscription.name)
        ConfigValidation.saveLast(validated.report)
        guard validated.report.isUsable else {
            recordFailure("配置校验失败，未启动：\(validated.report.summary)。详情见日志页最近校验报告")
            return
        }
        do {
            let manager = try await ensureManager()
            let port = Int.random(in: 20000..<40000)
            let secret = UUID().uuidString
            controllerPort = port
            controllerSecret = secret
            let built = ConfigOverride.applyWithDiagnostic(
                to: validated.yaml,
                options: .init(controllerPort: port, secret: secret, mode: mode, settings: settings))
            let config = built.yaml
            UserDefaults.standard.set(
                "校验：\(validated.report.summary)\n\(built.diagnostic)",
                forKey: "lastConfigDiagnostic")
            // 记录本次启动实际下发的内核配置（诊断段核对开关是否真进内核，
            // 不是读 UI 当前状态——连接后改开关未重连时两者会不一致）
            let kernelLine = "内核配置（本次启动实际下发）：ipv6=\(settings.ipv6) "
                + "sniffer=\(settings.sniffer) tcp-concurrent=\(settings.tcpConcurrent) "
                + "unified-delay=\(settings.unifiedDelay) "
                + "log-level=\(settings.logLevel)"
            UserDefaults.standard.set(kernelLine, forKey: "lastKernelConfig")

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.tunnelBundleID
            proto.serverAddress = subscription.name
            proto.providerConfiguration = [
                "configYAML": config,
                "fallbackYAML": ConfigOverride.fallbackYAML(from: validated.yaml,
                    options: .init(controllerPort: port, secret: secret, mode: mode, settings: settings)),
                "controllerPort": port,
                "secret": secret,
                "profileName": subscription.name,
                "allowLan": settings.lanEnabled,
            ]
            proto.includeAllNetworks = false
            proto.excludeLocalNetworks = true
            proto.enforceRoutes = false
            manager.protocolConfiguration = proto
            manager.localizedDescription = subscription.name
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            self.manager = manager
            activeProfileName = subscription.name
            pendingSelections = selections
            try manager.connection.startVPNTunnel()
        } catch {
            recordFailure("启动失败：\(Self.describe(error))\n\(TunnelIdentifiers.diagnosticText)")
        }
    }

    func stop() {
        manager?.connection.stopVPNTunnel()
    }

    /// 查询出口 IP：App 流量经隧道出去，境外查询端点多路兜底，
    /// 规则模式下境外域名一般走代理组；失败显示可重试，不编造。
    private var exitIPGeneration = 0
    func refreshExitIP() async {
        guard isConnected else { exitIPText = nil; return }
        // 切节点/模式后旧地区立即作废，显示查询中，不拿旧值误导；
        // 代次计数让新查询能顶掉进行中的旧查询
        exitIPGeneration += 1
        let generation = exitIPGeneration
        exitIPText = nil
        exitIPLoading = true
        defer { if generation == exitIPGeneration { exitIPLoading = false } }
        // 给切节点/切模式后的路由一点生效时间
        try? await Task.sleep(nanoseconds: 600_000_000)
        let endpoints = [
            "https://ipapi.co/json/",
            "https://ipinfo.io/json",
            "https://www.cloudflare.com/cdn-cgi/trace",
        ]
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url, timeoutInterval: 6)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6
            guard let (data, response) = try? await URLSession(configuration: config)
                    .data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ip = root["ip"] as? String, !ip.isEmpty {
                let country = (root["country_name"] as? String)
                    ?? (root["country"] as? String) ?? ""
                let city = root["city"] as? String ?? ""
                let place = [country, city].filter { !$0.isEmpty }
                    .joined(separator: " ")
                guard generation == exitIPGeneration else { return }
                exitIPText = place.isEmpty ? ip : "\(ip) · \(place)"
                return
            }
            // cloudflare trace 纯文本：ip= / loc=
            let text = String(data: data, encoding: .utf8) ?? ""
            var fields: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let kv = line.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { fields[String(kv[0])] = String(kv[1]) }
            }
            if let ip = fields["ip"], !ip.isEmpty {
                let loc = fields["loc"] ?? ""
                guard generation == exitIPGeneration else { return }
                exitIPText = loc.isEmpty ? ip : "\(ip) · \(loc)"
                return
            }
        }
        if generation == exitIPGeneration { exitIPText = "查询失败，点按重试" }
    }

    /// 连接中切换配置：经 provider 消息让扩展 reload 内核，不断隧道。
    /// 返回 false 表示热切换失败，调用方应提示需重连。
    func reload(subscription: Subscription, settings: AppSettings,
                selections: [String: String] = [:]) async -> Bool {
        guard isConnected else { return false }
        // 热切换前同样校验隔离；全坏不下发，保留内核现配置并明确报错
        let validated = ConfigValidation.validate(
            subscription.configYAML, source: "热切换", profileName: subscription.name)
        ConfigValidation.saveLast(validated.report)
        guard validated.report.isUsable else {
            lastError = "配置校验失败，未热切换：\(validated.report.summary)。详情见日志页最近校验报告"
            return false
        }
        let config = ConfigOverride.apply(
            to: validated.yaml,
            options: .init(controllerPort: controllerPort, secret: controllerSecret, mode: mode, settings: settings))
        guard let root = await commandJSON(["cmd": "reload", "configYAML": config], timeout: 16),
              root["ok"] as? Bool == true else {
            return false
        }
        activeProfileName = subscription.name
        await refreshProxies()
        await applySelections(selections)
        return true
    }

    private func ensureManager() async throws -> NETunnelProviderManager {
        if let manager { return manager }
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if let existing = Self.pickManager(from: managers) {
            manager = existing
            return existing
        }
        let created = NETunnelProviderManager()
        manager = created
        return created
    }

    /// 优先动态推导 ID，其次旧写死 ID（迁移旧配置）
    private static func pickManager(from managers: [NETunnelProviderManager]) -> NETunnelProviderManager? {
        let id: (NETunnelProviderManager) -> String? = {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
        }
        // 优先已连接的那个：多份配置并存时对未连接 session 发
        // sendProviderMessage 会被系统立即以空数据回调（0ms 回空）
        let matching = managers.filter {
            id($0) == tunnelBundleID || TunnelIdentifiers.matches(id($0))
        }
        return matching.first(where: {
            $0.connection.status == .connected || $0.connection.status == .reasserting
        }) ?? matching.first
    }

    /// 全量错误记录：domain/code/userInfo 原文，不只本地化一句
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var parts = ["\(ns.localizedDescription) [domain=\(ns.domain) code=\(ns.code)]"]
        let info = ns.userInfo.filter { $0.key != NSLocalizedDescriptionKey }
        if !info.isEmpty {
            let rendered = info.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
            parts.append("userInfo: \(rendered)")
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("underlying: [domain=\(underlying.domain) code=\(underlying.code)] \(underlying.localizedDescription)")
        }
        return parts.joined(separator: "\n")
    }

    private func loadManager() async {
        let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        if let existing = Self.pickManager(from: managers) {
            manager = existing
            handleStatus(existing.connection.status)
        }
    }

    private func handleStatus(_ newStatus: NEVPNStatus) {
        status = newStatus
        WidgetCenter.shared.reloadAllTimelines()
        if newStatus == .connected {
            if connectedSince == nil { connectedSince = Date() }
            startPolling()
            if !pendingSelections.isEmpty {
                let selections = pendingSelections
                pendingSelections = [:]
                Task {
                    // 等内核起来再下发未连接时选好的节点
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    await self.refreshProxies()
                    await self.applySelections(selections)
                }
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
            if newStatus == .disconnected || newStatus == .invalid {
                pendingSelections = [:]
                exitIPGeneration += 1   // 作废在途出口查询，断开后不直连查 IP
                exitIPText = nil
                traffic = TrafficSnapshot()
                uploadHistory = []
                downloadHistory = []
                connectedSince = nil
                if let connection = manager?.connection {
                    connection.fetchLastDisconnectError { [weak self] error in
                        guard let error else { return }
                        Task { @MainActor in
                            self?.recordFailure("隧道断开：\(Self.describe(error))\n\(TunnelIdentifiers.diagnosticText)")
                        }
                    }
                }
            }
        }
    }

    // MARK: - provider 消息（cmd 协议，扩展内直调内核 API）

    private func sendCommand(_ command: [String: Any], timeout: TimeInterval = 4,
                             serialized: Bool = true) async -> Data? {
        if !serialized { return await sendCommandNow(command, timeout: timeout) }
        let previous = commandChain
        let task = Task<Data?, Never> { [weak self] in
            _ = await previous?.value
            guard let self else { return nil }
            return await self.sendCommandNow(command, timeout: timeout)
        }
        commandChain = task
        return await task.value
    }

    /// 单条发送，4 秒超时：扩展不回也不能把轮询永久卡死（旧版无超时，
    /// 第一条 proxies 消息不回，速率轮询就永远不启动）
    private func noteCommandOutcome(cmd: String, _ outcome: String) {
        let text = "命令 \(cmd)：\(outcome)"
        if cmd == "stats" {
            guard lastStatsCommandOutcome != text else { return }
            lastStatsCommandOutcome = text
            UserDefaults.standard.set(text, forKey: "lastStatsCommandOutcome")
        } else {
            lastCommandOutcome = text
            UserDefaults.standard.set(text, forKey: "lastCommandOutcome")
        }
    }

    private func sendCommandNow(_ command: [String: Any], timeout: TimeInterval = 4) async -> Data? {
        let cmd = command["cmd"] as? String ?? "?"
        guard let manager else {
            noteCommandOutcome(cmd: cmd, "未发送（manager 为空）status=\(status.rawValue)")
            return nil
        }
        guard let session = manager.connection as? NETunnelProviderSession else {
            noteCommandOutcome(cmd: cmd, "未发送（connection 非 NETunnelProviderSession）status=\(status.rawValue)")
            return nil
        }
        guard status == .connected || status == .reasserting else {
            noteCommandOutcome(cmd: cmd, "未发送（status=\(status.rawValue) 非已连接）")
            return nil
        }
        guard let data = try? JSONSerialization.data(withJSONObject: command) else {
            noteCommandOutcome(cmd: cmd, "未发送（请求 JSON 编码失败）")
            return nil
        }
        let began = Date()
        let result: Data? = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let gate = ResumeGate()
            let timeoutWork = DispatchWorkItem {
                if gate.claim() { continuation.resume(returning: nil) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
            do {
                try session.sendProviderMessage(data) { responseData in
                    timeoutWork.cancel()
                    if gate.claim() { continuation.resume(returning: responseData) }
                }
            } catch {
                timeoutWork.cancel()
                if gate.claim() { continuation.resume(returning: nil) }
                Task { @MainActor [weak self] in
                    self?.noteCommandOutcome(cmd: cmd,
                        "sendProviderMessage 抛错 \(Self.describe(error))")
                }
            }
        }
        let elapsedMs = Int(Date().timeIntervalSince(began) * 1000)
        if let result {
            var detail = "回包 \(result.count) 字节 耗时\(elapsedMs)ms"
            if let root = try? JSONSerialization.jsonObject(with: result) as? [String: Any],
               let error = root["error"] as? String {
                detail += " error=\(error)"
            }
            noteCommandOutcome(cmd: cmd, detail)
        } else if elapsedMs >= Int(timeout * 1000) - 50 {
            noteCommandOutcome(cmd: cmd, "超时 \(Int(timeout))s 无回包（扩展未回调 completion）")
        } else {
            noteCommandOutcome(cmd: cmd, "回包为空 耗时\(elapsedMs)ms")
        }
        return result
    }

    private func commandJSON(_ command: [String: Any], timeout: TimeInterval = 4,
                             serialized: Bool = true) async -> [String: Any]? {
        guard let data = await sendCommand(command, timeout: timeout, serialized: serialized),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return root
    }

    // MARK: - 节点 / 模式 / 测速

    func refreshProxies() async {
        // REST 主通道（provider 消息真机回空），失败再走 provider
        var root = await restJSON(path: "/proxies")
        if root == nil { root = await commandJSON(["cmd": "proxies"]) }
        guard let root else { return }
        // ClashProxiesJSON 与 controller /proxies 同构：{"proxies": {name: {...}}}
        // 容错：也接受顶层直接是 proxies 字典
        let dict = (root["proxies"] as? [String: [String: Any]]) ?? root as? [String: [String: Any]] ?? [:]

        var snapshot = ProxiesSnapshot()
        for (name, info) in dict {
            let type = info["type"] as? String ?? ""
            if let members = info["all"] as? [String] {
                snapshot.groups.append(ProxyGroup(
                    name: name, type: type,
                    now: info["now"] as? String ?? "",
                    members: members))
            } else {
                var delay: Int?
                if let history = info["history"] as? [[String: Any]],
                   let last = history.last,
                   let value = (last["delay"] as? NSNumber)?.intValue {
                    delay = value
                } else if let value = (info["delay"] as? NSNumber)?.intValue {
                    delay = value
                }
                snapshot.nodes[name] = ProxyNode(name: name, type: type, delay: delay)
            }
        }
        for group in snapshot.groups where snapshot.nodes[group.name] == nil {
            snapshot.nodes[group.name] = ProxyNode(name: group.name, type: group.type, delay: nil)
        }
        snapshot.groups.sort { lhs, rhs in
            if lhs.name == "GLOBAL" { return true }
            if rhs.name == "GLOBAL" { return false }
            return lhs.name < rhs.name
        }
        proxies = snapshot
    }

    /// 内置项不扩散：选 DIRECT/REJECT 只切当前组，避免把规则组也切成直连
    static func isBuiltin(_ node: String) -> Bool {
        ["DIRECT", "REJECT"].contains(node.uppercased())
    }

    /// 选节点同步所有手动组：含该节点的 Selector 组（含 GLOBAL）一并切换，
    /// 自动组（url-test/fallback/load-balance）不动；个别组失败不阻断整体。
    func select(group: String, node: String) async {
        var targets = [group]
        if !Self.isBuiltin(node) {
            for proxyGroup in proxies.groups
            where proxyGroup.isSelectable && proxyGroup.name != group
                && proxyGroup.members.contains(node) {
                targets.append(proxyGroup.name)
            }
        }
        var failed: [String] = []
        for target in targets {
            if await !putSelect(group: target, node: node) { failed.append(target) }
        }
        let text = "选节点：\(node) 同步组[\(targets.joined(separator: "、"))]"
            + (failed.isEmpty ? " 全部成功" : " 失败[\(failed.joined(separator: "、"))]")
        lastSelectDiagnostic = text
        UserDefaults.standard.set(text, forKey: "lastSelectDiagnostic")
        await refreshProxies()
        if isConnected { Task { await refreshExitIP() } }
    }

    /// 路径段编码：urlPathAllowed 不编码 /，组名/节点名含斜杠会拆段 404
    nonisolated static func pathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func putSelect(group: String, node: String) async -> Bool {
        if await restWrite(path: "/proxies/\(Self.pathSegment(group))",
                           method: "PUT", body: ["name": node]) {
            return true
        }
        // provider 兜底必须解析 error 字段，回包非 nil 不等于成功（防假成功）
        let root = await commandJSON(["cmd": "select", "group": group, "name": node])
        return root != nil && root?["error"] == nil
    }

    /// 备份恢复模式：只改本地状态与持久化；连接中由随后的 reload
    /// 把新模式写进下发配置，不单独发 setMode 避免两条路打架
    func applyRestoredMode(_ restored: ProxyMode) {
        mode = restored
        UserDefaults.standard.set(restored.rawValue, forKey: "proxyMode")
    }

    func setMode(_ newMode: ProxyMode) async {
        let oldMode = mode
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: "proxyMode")
        guard isConnected else { return }
        if await restWrite(path: "/configs", method: "PATCH", body: ["mode": newMode.rawValue]) {
            return
        }
        let root = await commandJSON(["cmd": "setMode", "mode": newMode.rawValue])
        if root == nil || root?["error"] != nil {
            // 下发失败回滚，不让界面与内核长期不一致
            mode = oldMode
            UserDefaults.standard.set(oldMode.rawValue, forKey: "proxyMode")
            lastError = "模式切换失败，已保持\(oldMode.title)"
        }
    }

    /// 单节点内核测速（串行链单条消息）。内核 ClashURLTest 固定 5 秒超时、
    /// 失败返回 -1（对照内核 bind/clash/control.go）；app 侧等待取设置值与
    /// 内核 5 秒的较大者 +3 秒余量，不先于内核判超时。
    func testDelay(node: String, settings: AppSettings) async -> Int? {
        let (ms, error) = await probeTwice(node: node, endpoint: nil, settings: settings)
        recordDelay(name: node, ms: ms, tcp: false, error: error)
        if !suppressTestDiagnostic {
            noteTestDiagnostic("测速：单节点 \(node) 中位=\(ms)ms 失败=\(error ?? "无") url=\(settings.delayTestURL)")
        }
        return ms > 0 ? ms : nil
    }


    /// 记录一次测速结果：统一回填 measured/offline/proxies + 持久化最近记录
    private func recordDelay(name: String, ms: Int, tcp: Bool, error: String?) {
        measuredDelays[name] = ms
        if tcp { offlineDelays[name] = ms }
        proxies.nodes[name]?.delay = ms
        delayRecords[name] = DelayRecord(ms: ms, at: Date().timeIntervalSince1970,
                                         tcp: tcp, error: error)
        if delayRecords.count > 600 {
            let sorted = delayRecords.sorted { $0.value.at > $1.value.at }
            delayRecords = Dictionary(uniqueKeysWithValues: Array(sorted.prefix(600)))
        }
        if let data = try? JSONEncoder().encode(delayRecords) {
            UserDefaults.standard.set(data, forKey: "delayRecords.v1")
        }
    }

    /// 失败原因分类（行内直写：超时/被拒/DNS失败/失败）
    nonisolated static func classifyFailure(_ message: String) -> String {
        let m = message.lowercased()
        if m.contains("timeout") || m.contains("deadline") || m.contains("timed out") { return "超时" }
        if m.contains("refused") { return "被拒" }
        if m.contains("no such host") || m.contains("dns") || m.contains("resolve")
            || m.contains("name or service") { return "DNS失败" }
        return "失败"
    }

    /// 内核单次探针：REST delay（带失败原因），控制器不可达时 provider 兜底
    private func probeKernelOnce(node: String, settings: AppSettings) async -> (Int?, String?) {
        let timeoutMs = max(5, settings.delayTimeoutSeconds) * 1000
        let (port, secret) = controllerEndpoint()
        var components = URLComponents()
        components.scheme = "http"; components.host = "127.0.0.1"; components.port = port
        components.percentEncodedPath = "/proxies/\(Self.pathSegment(node))/delay"
        components.queryItems = [URLQueryItem(name: "url", value: settings.delayTestURL),
                                 URLQueryItem(name: "timeout", value: "\(timeoutMs)")]
        if port > 0, let url = components.url {
            var request = URLRequest(url: url, timeoutInterval: Double(timeoutMs) / 1000 + 2)
            if !secret.isEmpty {
                request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
            }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = Double(timeoutMs) / 1000 + 2
            do {
                let (data, response) = try await URLSession(configuration: config).data(for: request)
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                if let delay = (root?["delay"] as? NSNumber)?.intValue, delay > 0 {
                    return (delay, nil)
                }
                let message = (root?["message"] as? String) ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)"
                return (nil, Self.classifyFailure(message))
            } catch let error as URLError where error.code == .timedOut {
                return (nil, "超时")
            } catch {
                return (nil, Self.classifyFailure(error.localizedDescription))
            }
        }
        // provider 兜底
        let wait = TimeInterval(max(5, settings.delayTimeoutSeconds) + 3)
        let root = await commandJSON(["cmd": "urltest", "name": node,
                                      "url": settings.delayTestURL], timeout: wait)
        if let delay = (root?["delay"] as? NSNumber)?.intValue, delay > 0 {
            return (delay, nil)
        }
        if let message = root?["error"] as? String {
            return (nil, Self.classifyFailure(message))
        }
        return (nil, "超时")
    }

    /// 热身一次不计 + 测两次取中位（两次都成取中位=均值下取整，一成一败取成功值）
    private func probeTwice(node: String, endpoint: LocalProxies.Endpoint?,
                            settings: AppSettings) async -> (Int, String?) {
        let tcp = !isConnected
        func once() async -> (Int?, String?) {
            if tcp {
                guard let endpoint else { return (nil, "失败") }
                return await Self.tcpConnectDelayDetailed(
                    host: endpoint.host, port: endpoint.port,
                    timeoutSeconds: max(1, settings.delayTimeoutSeconds))
            }
            return await probeKernelOnce(node: node, settings: settings)
        }
        _ = await once()  // 热身不计（建连/DNS 缓存预热）
        if Task.isCancelled { return (0, "已取消") }
        var successes: [Int] = []
        var lastError: String? = "超时"
        for _ in 0..<2 {
            let (ms, error) = await once()
            if let ms, ms > 0, ms <= max(1, settings.delayTimeoutSeconds) * 1000 {
                successes.append(ms)
            } else if let error {
                lastError = error
            }
            if Task.isCancelled { break }
        }
        guard !successes.isEmpty else { return (0, lastError) }
        successes.sort()
        let median = successes.count == 2
            ? (successes[0] + successes[1]) / 2 : successes[successes.count / 2]
        return (median, nil)
    }

    private func noteTestDiagnostic(_ text: String) {
        lastTestDiagnostic = text
        UserDefaults.standard.set(text, forKey: "lastTestDiagnostic")
    }

    /// 全部测速：当前分组流水线并发（边测边出、可取消保留已出结果），
    /// 信息伪节点跳过不占并发；onlyUntested 只测无记录的。
    /// 并发自适应：默认 12，按目标数收放（少则不空转、多则上限 16）。
    func testAll(names: [String],
                 endpoints: [String: LocalProxies.Endpoint],
                 settings: AppSettings,
                 onlyUntested: Bool = false) async {
        let groupNames = Set(proxies.groups.map(\.name))
        var targets = names.filter {
            !$0.isEmpty && !InfoNode.isInfo($0) && !Self.isBuiltin($0) && !groupNames.contains($0)
        }
        if onlyUntested {
            targets = targets.filter {
                guard let record = delayRecords[$0] else { return true }
                return record.ms <= 0 || record.isStale
            }
        }
        guard !targets.isEmpty else {
            noteTestDiagnostic(onlyUntested ? "测速：当前组都测过了" : "测速：无可测节点")
            return
        }
        let tcp = !isConnected
        let width = max(1, min(settings.delayConcurrency, 16, max(4, targets.count)))
        testProgress = (0, targets.count)
        defer { testProgress = nil }
        await withTaskGroup(of: (String, Int, String?).self) { group in
            var iterator = targets.makeIterator()
            var done = 0
            func enqueue(_ name: String) {
                group.addTask { [weak self] in
                    guard let self, !Task.isCancelled else { return (name, 0, "已取消") }
                    let (ms, error) = await self.probeTwice(
                        node: name, endpoint: endpoints[name], settings: settings)
                    return (name, ms, error)
                }
            }
            for _ in 0..<width {
                guard let name = iterator.next() else { break }
                enqueue(name)
            }
            for await (name, ms, error) in group {
                done += 1
                testProgress = (done, targets.count)
                if Task.isCancelled {
                    group.cancelAll()
                    continue  // 取消后到达的结果不落盘，已出结果保留
                }
                recordDelay(name: name, ms: ms, tcp: tcp, error: error)
                if let next = iterator.next() { enqueue(next) }
            }
        }
        if isConnected { await refreshProxies() }
        let okCount = targets.filter { (measuredDelays[$0] ?? 0) > 0 }.count
        noteTestDiagnostic("测速：\(tcp ? "TCP" : "内核") 共 \(targets.count) 个 width=\(width) 成功 \(okCount) 个（热身+两次中位）")
    }

    /// 把未连接时存下的组内选择下发内核（组/节点不存在则跳过）
    func applySelections(_ selections: [String: String]) async {
        guard isConnected, !selections.isEmpty else { return }
        // 离线预选同步意图：非内置节点扩散到所有含它的手动组（旧记录只有一组也补齐）
        var expanded = selections
        for (_, node) in selections where !Self.isBuiltin(node) {
            for proxyGroup in proxies.groups
            where proxyGroup.isSelectable && proxyGroup.members.contains(node)
                && expanded[proxyGroup.name] == nil {
                // 扩散不覆盖显式选择（某组选了 DIRECT 就保持 DIRECT）
                expanded[proxyGroup.name] = node
            }
        }
        var failed: [String] = []
        for (group, node) in expanded {
            guard let proxyGroup = proxies.groups.first(where: { $0.name == group }),
                  proxyGroup.isSelectable, proxyGroup.members.contains(node) else { continue }
            if await !putSelect(group: group, node: node) { failed.append(group) }
        }
        let text = "选节点（连接应用）：同步组[\(expanded.keys.sorted().joined(separator: "、"))]"
            + (failed.isEmpty ? " 全部成功" : " 失败[\(failed.joined(separator: "、"))]")
        lastSelectDiagnostic = text
        UserDefaults.standard.set(text, forKey: "lastSelectDiagnostic")
        await refreshProxies()
    }

    // MARK: - 未连接 TCP 连通测速

    /// 对节点服务器做 TCP 连接测速（不经隧道），结果写 offlineDelays
    func testAllTCP(endpoints rawEndpoints: [(name: String, endpoint: LocalProxies.Endpoint)],
                    settings: AppSettings) async {
        let endpoints = rawEndpoints.filter { !InfoNode.isInfo($0.name) }
        let limit = max(1, min(settings.delayConcurrency, 32))
        let timeout = max(1, settings.delayTimeoutSeconds)
        await withTaskGroup(of: (String, Int).self) { group in
            var iterator = endpoints.makeIterator()
            for _ in 0..<limit {
                guard let item = iterator.next() else { break }
                group.addTask {
                    (item.name, await Self.tcpConnectDelay(host: item.endpoint.host,
                                                           port: item.endpoint.port,
                                                           timeoutSeconds: timeout) ?? 0)
                }
            }
            for await (name, delay) in group {
                offlineDelays[name] = delay
                measuredDelays[name] = delay
                if let item = iterator.next() {
                    group.addTask {
                        (item.name, await Self.tcpConnectDelay(host: item.endpoint.host,
                                                               port: item.endpoint.port,
                                                               timeoutSeconds: timeout) ?? 0)
                    }
                }
            }
        }
    }

    private static func tcpConnectDelay(host: String, port: Int,
                                        timeoutSeconds: Int) async -> Int? {
        await tcpConnectDelayDetailed(host: host, port: port,
                                      timeoutSeconds: timeoutSeconds).0
    }

    /// TCP 探针带失败原因：超时/被拒/DNS失败
    private static func tcpConnectDelayDetailed(host: String, port: Int,
                                                timeoutSeconds: Int) async -> (Int?, String?) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return (nil, "失败") }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let start = Date()
        return await withCheckedContinuation { (continuation: CheckedContinuation<(Int?, String?), Never>) in
            let gate = ResumeGate()
            let timeoutWork = DispatchWorkItem {
                if gate.claim() {
                    connection.cancel()
                    continuation.resume(returning: (nil, "超时"))
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeoutSeconds),
                                              execute: timeoutWork)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.claim() {
                        timeoutWork.cancel()
                        let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                        connection.cancel()
                        continuation.resume(returning: (ms, nil))
                    }
                case .failed(let error):
                    if gate.claim() {
                        timeoutWork.cancel()
                        let reason: String
                        switch error {
                        case .dns: reason = "DNS失败"
                        case .posix(let code) where code == .ECONNREFUSED: reason = "被拒"
                        case .posix(let code) where code == .ETIMEDOUT: reason = "超时"
                        default: reason = classifyFailure(error.debugDescription)
                        }
                        continuation.resume(returning: (nil, reason))
                    }
                case .cancelled:
                    if gate.claim() {
                        timeoutWork.cancel()
                        continuation.resume(returning: (nil, "超时"))
                    }
                default:
                    break
                }
            }
            connection.start(queue: .global())
        }
    }

    /// continuation 只 resume 一次的闸门
    private final class ResumeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    private func recordFailure(_ message: String) {
        lastError = message
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .medium)
        let record = "[\(stamp)] \(message)"
        lastFailureRecord = record
        UserDefaults.standard.set(record, forKey: "lastTunnelFailure")
    }

    func fetchLogs() async -> String {
        let providerID = (manager?.protocolConfiguration as? NETunnelProviderProtocol)?
            .providerBundleIdentifier ?? "（尚无 VPN 配置）"
        var helloLine = "通道探活 hello：未连接未探"
        var routeLine = "实际路由：未连接，无扩展记录"
        if isConnected {
            // hello 不碰内核：回=通道通（带扩展 pid/boot/service 真实状态），
            // 不回=sendProviderMessage 通道/会话问题，与内核无关
            if let hello = await commandJSON(["cmd": "hello"]) {
                helloLine = "通道探活 hello：通 pid=\((hello["pid"] as? NSNumber)?.intValue ?? -1) "
                    + "boot=\(hello["boot"] as? String ?? "?") "
                    + "serviceRunning=\(hello["serviceRunning"] as? Bool ?? false) "
                    + "serviceStatus=\(hello["serviceStatus"] as? String ?? "?") "
                    + "\(hello["cmdDiag"] as? String ?? "")"
                routeLine = "实际路由：\(hello["routeSummary"] as? String ?? "扩展未回（旧版扩展）")"
            } else {
                helloLine = "通道探活 hello：无回包（通道/会话层问题，非内核）"
            }
        }
        let allManagers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        let managersSummary = allManagers.map { m -> String in
            let pid = (m.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier ?? "?"
            return "[\(m.localizedDescription ?? "?") \(pid) status=\(m.connection.status.rawValue)]"
        }.joined(separator: " ")
        let sessionStatus = (manager?.connection as? NETunnelProviderSession)?.status.rawValue ?? -1
        let diagnostics = "== 诊断 ==\n\(TunnelIdentifiers.diagnosticText)\n"
            + "VPN 配置数：\(allManagers.count) \(managersSummary)\n"
            + "当前 session 状态：\(sessionStatus)\n"
            + "路由模式：默认路由\n"
            + routeLine + "\n"
            + (UserDefaults.standard.string(forKey: "lastKernelConfig") ?? "内核配置：尚无启动记录") + "\n"
            + "当前 VPN 配置 providerBundleIdentifier：\(providerID)\n"
            + "隧道状态：\(status.rawValue)\n"
            + (UserDefaults.standard.string(forKey: "lastConfigDiagnostic") ?? "覆写层：尚无记录") + "\n"
            + "最近配置校验：\n\(ConfigValidation.lastReport()?.plainText ?? "尚无校验记录")" + "\n"
            + helloLine + "\n"
            + (lastStatsCommandOutcome ?? "命令 stats：尚无记录") + "\n"
            + (lastCommandOutcome ?? "命令（其他）：尚无记录") + "\n"
            + (lastRestDiagnostic ?? "REST 兜底：尚无记录") + "\n"
            + (lastStatsDiagnostic ?? "统计：尚无采样（连接后每秒采样一次）") + "\n"
            + (lastTestDiagnostic ?? "测速：尚无记录") + "\n"
            + (lastSelectDiagnostic ?? "选节点：尚无记录")
        if !isConnected {
            var parts: [String] = [diagnostics]
            if let lastFailureRecord {
                parts.append("上次启动/断开记录：\n\(lastFailureRecord)")
            }
            if let lastError, lastFailureRecord?.contains(lastError) != true {
                parts.append(lastError)
            }
            if parts.count == 1 {
                parts.append("暂无失败记录。连接失败后这里会显示扩展透传的真实原因和最近启动日志。")
            }
            return parts.joined(separator: "\n\n")
        }
        var sections: [String] = [diagnostics]
        if let appData = await sendCommand(["cmd": "appLogs"]),
           let root = try? JSONSerialization.jsonObject(with: appData) as? [String: Any],
           let text = root["logs"] as? String, !text.isEmpty {
            sections.append("== 启动日志 ==\n\(text)")
        }
        guard let data = await sendCommand(["cmd": "logs"]) else {
            return sections.isEmpty ? "拿不到日志" : sections.joined(separator: "\n\n")
        }
        // ClashRecentLogsJSON 可能是数组、{"logs":[...]} 或纯文本，逐个容错
        if let list = try? JSONSerialization.jsonObject(with: data) as? [String] {
            sections.append("== 内核日志 ==\n" + list.joined(separator: "\n"))
            return sections.joined(separator: "\n\n")
        }
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let list = root["logs"] as? [String] {
                sections.append("== 内核日志 ==\n" + list.joined(separator: "\n"))
                return sections.joined(separator: "\n\n")
            }
            if let list = root["logs"] as? [[String: Any]] {
                sections.append("== 内核日志 ==\n" + list.compactMap {
                    $0["payload"] as? String ?? $0["message"] as? String
                }.joined(separator: "\n"))
                return sections.joined(separator: "\n\n")
            }
            if let text = root["logs"] as? String {
                sections.append("== 内核日志 ==\n\(text)")
                return sections.joined(separator: "\n\n")
            }
        }
        sections.append("== 内核日志 ==\n" + (String(data: data, encoding: .utf8) ?? "日志解码失败"))
        return sections.joined(separator: "\n\n")
    }

    // MARK: - 轮询流量/模式

    private func startPolling() {
        pollTask?.cancel()
        lastTotals = nil
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                // 连接期间每秒采样，不再用首页可见性当门（onDisappear 误判会
                // 把轮询永久停掉，速率恒 0）；节点刷新 10 秒一次不挡速率
                await self?.pollOnce()
                if tick % 10 == 0 {
                    Task { [weak self] in await self?.refreshProxies() }
                }
                tick += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /// controller REST 兜底：stats 消息拿不到非零值时直连扩展的
    /// external-controller /connections（总量+连接列表），两条路互为备份。
    /// 端口/secret 优先内存值，App 重启后从 providerConfiguration 恢复。
    private func noteRestDiagnostic(_ text: String) {
        guard lastRestDiagnostic != text else { return }
        lastRestDiagnostic = text
        UserDefaults.standard.set(text, forKey: "lastRestDiagnostic")
    }

    /// controller 端口/secret：优先内存值，App 重启后从 providerConfiguration 恢复
    private func controllerEndpoint() -> (port: Int, secret: String) {
        if controllerPort > 0 { return (controllerPort, controllerSecret) }
        if let config = (manager?.protocolConfiguration as? NETunnelProviderProtocol)?
            .providerConfiguration {
            let port = (config["controllerPort"] as? NSNumber)?.intValue ?? 0
            let secret = config["secret"] as? String ?? ""
            if port > 0 { controllerPort = port; controllerSecret = secret }
            return (port, secret)
        }
        return (0, "")
    }

    /// REST 请求统一入口：失败原因（URLError 码/HTTP 状态）写进诊断，
    /// -1004=端口没人监听（controller 未起），超时=被路由截走
    private func restJSON(path: String, timeout: TimeInterval = 2) async -> [String: Any]? {
        let (port, secret) = controllerEndpoint()
        guard port > 0 else {
            noteRestDiagnostic("REST 兜底：无 controller 端口（providerConfiguration 无记录）")
            return nil
        }
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        do {
            let (data, response) = try await URLSession(configuration: config)
                .data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard code == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                noteRestDiagnostic("REST 兜底：127.0.0.1:\(port)\(path) HTTP \(code)")
                return nil
            }
            noteRestDiagnostic("REST 兜底：127.0.0.1:\(port)\(path) HTTP 200")
            return root
        } catch {
            let ns = error as NSError
            noteRestDiagnostic("REST 兜底：127.0.0.1:\(port)\(path) 失败 "
                + "[\(ns.domain) \(ns.code)] \(ns.localizedDescription)")
            return nil
        }
    }

    /// REST 写请求（PUT/PATCH）：选节点/切模式主通道，provider 消息兜底
    private func restWrite(path: String, method: String, body: [String: Any]) async -> Bool {
        let (port, secret) = controllerEndpoint()
        guard port > 0, let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return false }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        guard let (_, response) = try? await URLSession(configuration: config).data(for: request),
              let code = (response as? HTTPURLResponse)?.statusCode,
              (200..<300).contains(code) else { return false }
        return true
    }

    private func restConnections() async
        -> (upTotal: Int64, downTotal: Int64, connections: Int)? {
        guard let root = await restJSON(path: "/connections") else { return nil }
        func num(_ key: String) -> Int64 {
            if let n = root[key] as? NSNumber { return n.int64Value }
            if let s = root[key] as? String { return Int64(s) ?? 0 }
            return 0
        }
        return (num("uploadTotal"), num("downloadTotal"),
                (root["connections"] as? [Any])?.count ?? 0)
    }

    /// 连接详情页数据：GET /connections 全量解析（复用 restJSON 主通道），
    /// 按上下行总量降序，活跃的大流量连接排前面
    func fetchConnectionsDetail() async
        -> (totalUp: Int64, totalDown: Int64, items: [ConnectionInfo])? {
        guard let root = await restJSON(path: "/connections") else { return nil }
        func num(_ dict: [String: Any], _ key: String) -> Int64 {
            if let n = dict[key] as? NSNumber { return n.int64Value }
            if let s = dict[key] as? String { return Int64(s) ?? 0 }
            return 0
        }
        func str(_ dict: [String: Any], _ key: String) -> String {
            if let s = dict[key] as? String { return s }
            if let n = dict[key] as? NSNumber { return n.stringValue }
            return ""
        }
        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        let raw = root["connections"] as? [[String: Any]] ?? []
        let items = raw.map { entry -> ConnectionInfo in
            let meta = entry["metadata"] as? [String: Any] ?? [:]
            let startText = str(entry, "start")
            return ConnectionInfo(
                id: str(entry, "id"),
                host: str(meta, "host"),
                destinationIP: str(meta, "destinationIP"),
                destinationPort: str(meta, "destinationPort"),
                network: str(meta, "network"),
                type: str(meta, "type"),
                sourceIP: str(meta, "sourceIP"),
                sourcePort: str(meta, "sourcePort"),
                sniffHost: str(meta, "sniffHost"),
                dnsMode: str(meta, "dnsMode"),
                chains: entry["chains"] as? [String] ?? [],
                rule: str(entry, "rule"),
                rulePayload: str(entry, "rulePayload"),
                upload: num(entry, "upload"),
                download: num(entry, "download"),
                start: isoFractional.date(from: startText)
                    ?? isoPlain.date(from: startText))
        }
        .filter { !$0.id.isEmpty }
        .sorted { $0.upload + $0.download > $1.upload + $1.download }
        return (num(root, "uploadTotal"), num(root, "downloadTotal"), items)
    }

    /// 关闭单条连接：DELETE /connections/{id}
    func closeConnection(id: String) async -> Bool {
        let encoded = id.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed) ?? id
        return await restDelete(path: "/connections/\(encoded)")
    }

    /// 关闭全部连接：DELETE /connections
    func closeAllConnections() async -> Bool {
        await restDelete(path: "/connections")
    }

    /// 内核最近日志行（连接详情 DNS 分段用）：复用 provider "logs" 命令，
    /// 解析口径与 fetchLogs 一致；拿不到返回 nil，调用方如实空状态不编造。
    func fetchKernelLogLines() async -> [String]? {
        guard isConnected, let data = await sendCommand(["cmd": "logs"])
        else { return nil }
        if let list = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return list
        }
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let list = root["logs"] as? [String] { return list }
            if let list = root["logs"] as? [[String: Any]] {
                return list.compactMap {
                    $0["payload"] as? String ?? $0["message"] as? String
                }
            }
            if let text = root["logs"] as? String {
                return text.components(separatedBy: "\n")
            }
        }
        if let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return text.components(separatedBy: "\n")
        }
        return nil
    }

    /// REST DELETE：与 restWrite 同一套 endpoint/secret，只差方法无 body
    private func restDelete(path: String) async -> Bool {
        let (port, secret) = controllerEndpoint()
        guard port > 0, let url = URL(string: "http://127.0.0.1:\(port)\(path)")
        else { return false }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "DELETE"
        if !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        guard let (_, response) = try? await URLSession(configuration: config)
                .data(for: request),
              let code = (response as? HTTPURLResponse)?.statusCode,
              (200..<300).contains(code) else { return false }
        return true
    }

    /// REST 单节点延迟（provider 通道无响应时兜底）：/proxies/{name}/delay
    private func restDelay(node: String, settings: AppSettings) async -> Int? {
        let encoded = node.addingPercentEncoding(
            withAllowedCharacters: .urlPathAllowed) ?? node
        let urlEncoded = settings.delayTestURL.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? settings.delayTestURL
        let timeoutMs = max(5, settings.delayTimeoutSeconds) * 1000
        guard let root = await restJSON(
            path: "/proxies/\(encoded)/delay?url=\(urlEncoded)&timeout=\(timeoutMs)",
            timeout: TimeInterval(timeoutMs) / 1000 + 2),
              let delay = (root["delay"] as? NSNumber)?.intValue, delay > 0
        else { return nil }
        return delay
    }

    private func pollOnce() async {
        // REST 主通道：/connections 总量+连接数，速率靠总量差分；
        // provider stats 仅在 REST 不通时兜底（真机 provider 回空）
        if let rest = await restConnections() {
            let now = Date()
            var upRate: Int64 = 0
            var downRate: Int64 = 0
            if let last = lastTotals {
                let dt = now.timeIntervalSince(last.at)
                if dt > 0.2 {
                    if rest.upTotal > last.up { upRate = Int64(Double(rest.upTotal - last.up) / dt) }
                    if rest.downTotal > last.down { downRate = Int64(Double(rest.downTotal - last.down) / dt) }
                }
            }
            lastTotals = (rest.upTotal, rest.downTotal, now)
            // 非首页：只维护总量基线，不发布速率/不追加折线/不写诊断，
            // 切页与其它页滚动不被每秒重绘打扰；回首页下一秒即恢复真实速率
            guard homeVisible else { return }
            traffic = TrafficSnapshot(uploadTotal: rest.upTotal, downloadTotal: rest.downTotal,
                                      uploadRate: upRate, downloadRate: downRate,
                                      connections: rest.connections)
            uploadHistory = Array((uploadHistory + [upRate]).suffix(30))
            downloadHistory = Array((downloadHistory + [downRate]).suffix(30))
            let diag = "统计：来源=REST up=\(upRate) down=\(downRate) upTotal=\(rest.upTotal) "
                + "downTotal=\(rest.downTotal) connections=\(rest.connections) status=\(status.rawValue)"
            if lastStatsDiagnostic != diag {
                lastStatsDiagnostic = diag
                UserDefaults.standard.set(diag, forKey: "lastStatsDiagnostic")
            }
            return
        }
        let root = await commandJSON(["cmd": "stats"])
        func value(_ keys: [String]) -> Int64 {
            for key in keys {
                if let number = root?[key] as? NSNumber { return number.int64Value }
                if let text = root?[key] as? String, let v = Int64(text) { return v }
            }
            return 0
        }
        var upRate = value(["up", "upload", "uploadRate"])
        var downRate = value(["down", "download", "downloadRate"])
        var upTotal = value(["upTotal", "uploadTotal"])
        var downTotal = value(["downTotal", "downloadTotal"])
        var connections = Int(value(["connections"]))
        let rateFresh = value(["rateFresh"])
        var source = root == nil ? "stats无响应"
            : ((root?["error"] as? String) != nil ? "stats扩展error" : "stats")
        // stats 全零/无响应时走 controller REST 兜底，取非零的一边
        if upTotal == 0, downTotal == 0, connections == 0 {
            if let rest = await restConnections() {
                if rest.upTotal > 0 || rest.downTotal > 0 || rest.connections > 0 {
                    upTotal = rest.upTotal
                    downTotal = rest.downTotal
                    connections = rest.connections
                    source = "REST兜底"
                } else {
                    source += "+REST亦零"
                }
            } else {
                source += "+REST失败(见REST诊断)"
            }
        }
        // 内核瞬时速率可能为 0/不新鲜：用总量差分兜底
        let now = Date()
        if let last = lastTotals {
            let dt = now.timeIntervalSince(last.at)
            if dt > 0.2 {
                if upRate == 0, upTotal > last.up {
                    upRate = Int64(Double(upTotal - last.up) / dt)
                }
                if downRate == 0, downTotal > last.down {
                    downRate = Int64(Double(downTotal - last.down) / dt)
                }
            }
        }
        if upTotal > 0 || downTotal > 0 {
            lastTotals = (upTotal, downTotal, now)
        }
        guard homeVisible else { return }
        uploadHistory = Array((uploadHistory + [max(upRate, 0)]).suffix(30))
        downloadHistory = Array((downloadHistory + [max(downRate, 0)]).suffix(30))
        traffic = TrafficSnapshot(uploadTotal: upTotal, downloadTotal: downTotal,
                                  uploadRate: max(upRate, 0), downloadRate: max(downRate, 0),
                                  connections: connections)
        if let modeRaw = root?["mode"] as? String, !modeRaw.isEmpty,
           let parsed = ProxyMode(rawValue: modeRaw.lowercased()) {
            mode = parsed
        }
        let serviceText = root.flatMap { $0["serviceRunning"] as? Bool }
            .map { "\($0)" } ?? "未知(无回包)"
        noteStatsDiagnostic(
            "统计：来源=\(source) up=\(upRate) down=\(downRate) upTotal=\(upTotal) "
            + "downTotal=\(downTotal) connections=\(connections) rateFresh=\(rateFresh) "
            + "serviceRunning=\(serviceText) "
            + "extPid=\((root?["pid"] as? NSNumber)?.intValue ?? -1) "
            + "trafficRaw=\(root?["trafficRaw"] as? String ?? "无") "
            + "connectionsKeys=[\(root?["connectionsKeys"] as? String ?? "?")] "
            + "status=\(status.rawValue)")
    }

    private func noteStatsDiagnostic(_ text: String) {
        // 只在变化时落盘，避免每秒写 UserDefaults
        guard lastStatsDiagnostic != text else { return }
        lastStatsDiagnostic = text
        UserDefaults.standard.set(text, forKey: "lastStatsDiagnostic")
    }
}
