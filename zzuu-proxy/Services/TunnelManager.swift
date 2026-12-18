import Foundation
import NetworkExtension

@MainActor
final class TunnelManager: ObservableObject {
    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var mode: ProxyMode = .rule
    @Published private(set) var proxies = ProxiesSnapshot()
    @Published private(set) var traffic = TrafficSnapshot()
    @Published var lastError: String?
    @Published private(set) var connectedSince: Date?
    @Published private(set) var activeProfileName: String?

    var isConnected: Bool { status == .connected }

    private var manager: NETunnelProviderManager?
    private var controllerPort = 0
    private var controllerSecret = ""
    private var pollTask: Task<Void, Never>?

    private static let tunnelBundleID = "me.zzuu.zzuu-proxy.tunnel"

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

    func start(subscription: Subscription, settings: AppSettings) async {
        lastError = nil
        do {
            let manager = try await ensureManager()
            let port = Int.random(in: 20000..<40000)
            let secret = UUID().uuidString
            controllerPort = port
            controllerSecret = secret
            let config = ConfigOverride.apply(
                to: subscription.configYAML,
                options: .init(controllerPort: port, secret: secret, mode: mode, settings: settings))

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.tunnelBundleID
            proto.serverAddress = subscription.name
            proto.providerConfiguration = [
                "configYAML": config,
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
            try manager.connection.startVPNTunnel()
        } catch {
            lastError = "启动失败：\(error.localizedDescription)"
        }
    }

    func stop() {
        manager?.connection.stopVPNTunnel()
    }

    /// 连接中切换配置：经 provider 消息让扩展 reload 内核，不断隧道。
    /// 返回 false 表示热切换失败，调用方应提示需重连。
    func reload(subscription: Subscription, settings: AppSettings) async -> Bool {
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
        return true
    }

    private func ensureManager() async throws -> NETunnelProviderManager {
        if let manager { return manager }
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if let existing = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.tunnelBundleID
        }) {
            manager = existing
            return existing
        }
        let created = NETunnelProviderManager()
        manager = created
        return created
    }

    private func loadManager() async {
        let managers = (try? await NETunnelProviderManager.loadAllFromPreferences()) ?? []
        if let existing = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.tunnelBundleID
        }) {
            manager = existing
            handleStatus(existing.connection.status)
        }
    }

    private func handleStatus(_ newStatus: NEVPNStatus) {
        status = newStatus
        if newStatus == .connected {
            if connectedSince == nil { connectedSince = Date() }
            startPolling()
        } else {
            pollTask?.cancel()
            pollTask = nil
            if newStatus == .disconnected || newStatus == .invalid {
                traffic = TrafficSnapshot()
                connectedSince = nil
                if let connection = manager?.connection {
                    connection.fetchLastDisconnectError { [weak self] error in
                        guard let error else { return }
                        Task { @MainActor in
                            self?.lastError = "隧道断开：\(error.localizedDescription)"
                        }
                    }
                }
            }
        }
    }

    // MARK: - provider 消息（cmd 协议，扩展内直调内核 API）

    private func sendCommand(_ command: [String: Any]) async -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession,
              status == .connected || status == .reasserting,
              let data = try? JSONSerialization.data(withJSONObject: command) else { return nil }
        return await withCheckedContinuation { continuation in
            do {
                try session.sendProviderMessage(data) { responseData in
                    continuation.resume(returning: responseData)
                }
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }

    private func commandJSON(_ command: [String: Any]) async -> [String: Any]? {
        guard let data = await sendCommand(command),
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
        // 内核 urltest 无超时参数，App 侧竞速实现超时
        let command: [String: Any] = ["cmd": "urltest", "name": node,
                                      "url": settings.delayTestURL,
                                      "timeout": settings.delayTimeoutSeconds * 1000]
        let root: [String: Any]? = await withTaskGroup(of: [String: Any]?.self) { group in
            group.addTask { await self.commandJSON(command) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(1, settings.delayTimeoutSeconds)) * 1_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let root,
              let delay = (root["delay"] as? NSNumber)?.intValue, delay > 0 else {
            proxies.nodes[node]?.delay = 0
            return nil
        }
        proxies.nodes[node]?.delay = delay
        return delay
    }

    func fetchLogs() async -> String {
        guard let data = await sendCommand(["cmd": "logs"]) else { return "拿不到日志" }
        // ClashRecentLogsJSON 可能是数组、{"logs":[...]} 或纯文本，逐个容错
        if let list = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return list.joined(separator: "\n")
        }
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let list = root["logs"] as? [String] { return list.joined(separator: "\n") }
            if let list = root["logs"] as? [[String: Any]] {
                return list.compactMap { $0["payload"] as? String ?? $0["message"] as? String }
                    .joined(separator: "\n")
            }
            if let text = root["logs"] as? String { return text }
        }
        return String(data: data, encoding: .utf8) ?? "日志解码失败"
    }

    // MARK: - 轮询流量/模式

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.refreshProxies()
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private func pollOnce() async {
        if let root = await commandJSON(["cmd": "traffic"]) {
            // 容错键名：up/down/upTotal/downTotal 或 upload/download/...
            func value(_ keys: [String]) -> Int64 {
                for key in keys {
                    if let number = root[key] as? NSNumber { return number.int64Value }
                }
                return 0
            }
            let upRate = value(["up", "upload", "uploadRate"])
            let downRate = value(["down", "download", "downloadRate"])
            let upTotal = value(["upTotal", "uploadTotal"])
            let downTotal = value(["downTotal", "downloadTotal"])
            traffic = TrafficSnapshot(uploadTotal: upTotal, downloadTotal: downTotal,
                                      uploadRate: upRate, downloadRate: downRate,
                                      connections: traffic.connections)
        }
        if let root = await commandJSON(["cmd": "connections"]) {
            if let list = root["connections"] as? [Any] {
                traffic.connections = list.count
            }
            // connections 里若带总量且 traffic 没给，用它补
            if traffic.uploadTotal == 0, let up = (root["uploadTotal"] as? NSNumber)?.int64Value {
                traffic.uploadTotal = up
            }
            if traffic.downloadTotal == 0, let down = (root["downloadTotal"] as? NSNumber)?.int64Value {
                traffic.downloadTotal = down
            }
        }
        if let root = await commandJSON(["cmd": "status"]),
           let modeRaw = (root["mode"] as? String) ?? (root["Mode"] as? String),
           let parsed = ProxyMode(rawValue: modeRaw.lowercased()) {
            mode = parsed
        }
    }
}
