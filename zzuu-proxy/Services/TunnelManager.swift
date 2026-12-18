import Foundation
import NetworkExtension
import Network

@MainActor
final class TunnelManager: ObservableObject {
    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var mode: ProxyMode = .rule
    @Published private(set) var proxies = ProxiesSnapshot()
    @Published private(set) var traffic = TrafficSnapshot()
    @Published private(set) var uploadHistory: [Int64] = []
    @Published private(set) var downloadHistory: [Int64] = []
    @Published var lastError: String?
    /// 上次隧道断开/启动失败记录（落盘 UserDefaults，未连接时日志页也能看）
    @Published private(set) var lastFailureRecord: String? =
        UserDefaults.standard.string(forKey: "lastTunnelFailure")
    @Published private(set) var connectedSince: Date?
    @Published private(set) var activeProfileName: String?
    /// 未连接 TCP 连通测速结果（节点名 -> ms，0 = 不通/超时）
    @Published private(set) var offlineDelays: [String: Int] = [:]
    /// 统一测速结果（内核 URLTest + TCP 都写这里，界面只认这一份，0 = 超时）
    @Published private(set) var measuredDelays: [String: Int] = [:]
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
    /// 连接前选好的节点，隧道连上后下发内核
    private var pendingSelections: [String: String] = [:]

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
            Task { @MainActor in self?.handleStatus(connection.status) }
        }
        Task { await loadManager() }
    }

    // MARK: - 启停

    func start(subscription: Subscription, settings: AppSettings,
               selections: [String: String] = [:]) async {
        lastError = nil
        do {
            let manager = try await ensureManager()
            let port = Int.random(in: 20000..<40000)
            let secret = UUID().uuidString
            controllerPort = port
            controllerSecret = secret
            let built = ConfigOverride.applyWithDiagnostic(
                to: subscription.configYAML,
                options: .init(controllerPort: port, secret: secret, mode: mode, settings: settings))
            let config = built.yaml
            UserDefaults.standard.set(built.diagnostic, forKey: "lastConfigDiagnostic")

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.tunnelBundleID
            proto.serverAddress = subscription.name
            proto.providerConfiguration = [
                "configYAML": config,
                "fallbackYAML": ConfigOverride.fallbackYAML(from: subscription.configYAML),
                "controllerPort": port,
                "secret": secret,
                "profileName": subscription.name,
                "hideVPNIcon": settings.hideVPNIcon,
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

    /// 连接中切换配置：经 provider 消息让扩展 reload 内核，不断隧道。
    /// 返回 false 表示热切换失败，调用方应提示需重连。
    func reload(subscription: Subscription, settings: AppSettings,
                selections: [String: String] = [:]) async -> Bool {
        guard isConnected else { return false }
        let config = ConfigOverride.apply(
            to: subscription.configYAML,
            options: .init(controllerPort: controllerPort, secret: controllerSecret, mode: mode, settings: settings))
        guard let root = await commandJSON(["cmd": "reload", "configYAML": config]),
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
        return managers.first(where: { id($0) == tunnelBundleID })
            ?? managers.first(where: { TunnelIdentifiers.matches(id($0)) })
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
    private func sendCommandNow(_ command: [String: Any], timeout: TimeInterval = 4) async -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession,
              status == .connected || status == .reasserting,
              let data = try? JSONSerialization.data(withJSONObject: command) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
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
            }
        }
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
        guard let root = await commandJSON(["cmd": "proxies"]) else { return }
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

    func select(group: String, node: String) async {
        _ = await sendCommand(["cmd": "select", "group": group, "name": node])
        await refreshProxies()
    }

    func setMode(_ newMode: ProxyMode) async {
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: "proxyMode")
        guard isConnected else { return }
        _ = await sendCommand(["cmd": "setMode", "mode": newMode.rawValue])
    }

    func testDelay(node: String, settings: AppSettings) async -> Int? {
        // 内核 URLTest：不进串行链（可并发），超时 = 设置值 + 3 秒余量
        let command: [String: Any] = ["cmd": "urltest", "name": node,
                                      "url": settings.delayTestURL,
                                      "timeout": settings.delayTimeoutSeconds * 1000]
        let root = await commandJSON(command,
                                     timeout: TimeInterval(max(1, settings.delayTimeoutSeconds) + 3),
                                     serialized: false)
        guard let root,
              let delay = (root["delay"] as? NSNumber)?.intValue, delay > 0 else {
            measuredDelays[node] = 0
            proxies.nodes[node]?.delay = 0
            return nil
        }
        measuredDelays[node] = delay
        proxies.nodes[node]?.delay = delay
        return delay
    }

    /// 全部测速（连接态内核 URLTest / 未连接 TCP），带进度、可取消（取消外层 Task）
    func testAll(names: [String],
                 endpoints: [String: LocalProxies.Endpoint],
                 settings: AppSettings) async {
        let targets = names.filter { !$0.isEmpty }
        guard !targets.isEmpty else { return }
        testProgress = (0, targets.count)
        defer { testProgress = nil }
        let limit = max(1, min(settings.delayConcurrency, 32))
        let connected = isConnected
        await withTaskGroup(of: (String, Int).self) { group in
            var iterator = targets.makeIterator()
            var done = 0
            func enqueue(_ name: String) {
                group.addTask { [weak self] in
                    guard let self, !Task.isCancelled else { return (name, 0) }
                    if connected {
                        let delay = await self.testDelay(node: name, settings: settings)
                        return (name, delay ?? 0)
                    } else if let endpoint = endpoints[name] {
                        let delay = await Self.tcpConnectDelay(
                            host: endpoint.host, port: endpoint.port,
                            timeoutSeconds: max(1, settings.delayTimeoutSeconds)) ?? 0
                        return (name, delay)
                    }
                    return (name, 0)
                }
            }
            for _ in 0..<limit {
                guard let name = iterator.next() else { break }
                enqueue(name)
            }
            for await (name, delay) in group {
                if !connected { offlineDelays[name] = delay }
                measuredDelays[name] = delay
                done += 1
                testProgress = (done, targets.count)
                if Task.isCancelled { group.cancelAll(); continue }
                if let next = iterator.next() { enqueue(next) }
            }
        }
        if isConnected { await refreshProxies() }
    }

    /// 把未连接时存下的组内选择下发内核（组/节点不存在则跳过）
    func applySelections(_ selections: [String: String]) async {
        guard isConnected, !selections.isEmpty else { return }
        for (group, node) in selections {
            guard let proxyGroup = proxies.groups.first(where: { $0.name == group }),
                  proxyGroup.isSelectable, proxyGroup.members.contains(node) else { continue }
            _ = await sendCommand(["cmd": "select", "group": group, "name": node])
        }
        await refreshProxies()
    }

    // MARK: - 未连接 TCP 连通测速

    /// 对节点服务器做 TCP 连接测速（不经隧道），结果写 offlineDelays
    func testAllTCP(endpoints: [(name: String, endpoint: LocalProxies.Endpoint)],
                    settings: AppSettings) async {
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
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return nil }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let start = Date()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
            let gate = ResumeGate()
            let timeoutWork = DispatchWorkItem {
                if gate.claim() {
                    connection.cancel()
                    continuation.resume(returning: nil)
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
                        continuation.resume(returning: ms)
                    }
                case .failed, .cancelled:
                    if gate.claim() {
                        timeoutWork.cancel()
                        continuation.resume(returning: nil)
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
        let diagnostics = "== 诊断 ==\n\(TunnelIdentifiers.diagnosticText)\n"
            + "当前 VPN 配置 providerBundleIdentifier：\(providerID)\n"
            + "隧道状态：\(status.rawValue)\n"
            + (UserDefaults.standard.string(forKey: "lastConfigDiagnostic") ?? "覆写层：尚无记录") + "\n"
            + (lastStatsDiagnostic ?? "统计：尚无采样（连接后每秒采样一次）")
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
                // 统计优先且仅首页可见时采样；节点刷新不挡速率
                if self?.homeVisible == true {
                    await self?.pollOnce()
                }
                if tick % 10 == 0, self?.homeVisible == true {
                    Task { [weak self] in await self?.refreshProxies() }
                }
                tick += 1
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func pollOnce() async {
        guard let root = await commandJSON(["cmd": "stats"]) else {
            noteStatsDiagnostic("统计：stats 消息无响应（超时或未连接）status=\(status.rawValue)")
            return
        }
        func value(_ keys: [String]) -> Int64 {
            for key in keys {
                if let number = root[key] as? NSNumber { return number.int64Value }
            }
            return 0
        }
        var upRate = value(["up", "upload", "uploadRate"])
        var downRate = value(["down", "download", "downloadRate"])
        let upTotal = value(["upTotal", "uploadTotal"])
        let downTotal = value(["downTotal", "downloadTotal"])
        let rateFresh = value(["rateFresh"])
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
        uploadHistory = Array((uploadHistory + [max(upRate, 0)]).suffix(30))
        downloadHistory = Array((downloadHistory + [max(downRate, 0)]).suffix(30))
        traffic = TrafficSnapshot(uploadTotal: upTotal, downloadTotal: downTotal,
                                  uploadRate: max(upRate, 0), downloadRate: max(downRate, 0),
                                  connections: Int(value(["connections"])))
        if let modeRaw = root["mode"] as? String, !modeRaw.isEmpty,
           let parsed = ProxyMode(rawValue: modeRaw.lowercased()) {
            mode = parsed
        }
        noteStatsDiagnostic(
            "统计：up=\(upRate) down=\(downRate) upTotal=\(upTotal) downTotal=\(downTotal) "
            + "connections=\(traffic.connections) rateFresh=\(rateFresh) "
            + "trafficKeys=[\(root["trafficKeys"] as? String ?? "?")] "
            + "connectionsKeys=[\(root["connectionsKeys"] as? String ?? "?")]")
    }

    private func noteStatsDiagnostic(_ text: String) {
        // 只在变化时落盘，避免每秒写 UserDefaults
        guard lastStatsDiagnostic != text else { return }
        lastStatsDiagnostic = text
        UserDefaults.standard.set(text, forKey: "lastStatsDiagnostic")
    }
}
