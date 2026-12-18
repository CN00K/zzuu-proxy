import Foundation
import Network
import NetworkExtension
import os.log
@preconcurrency import Clash

/// zzuu-proxy 隧道扩展：内嵌 Mihomo 内核（ProjectClash Clash.xcframework）。
/// 配置经 providerConfiguration 传入（不依赖 App Groups），
/// 主 App 经 provider 消息调内核直调 API（ClashProxiesJSON 等），不走 REST。
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let core = ExtensionCore()
    private static let log = Logger(subsystem: "me.zzuu.zzuu-proxy.tunnel", category: "provider")

    override func startTunnel(options: [String: NSObject]?) async throws {
        core.provider = self
        let configuration = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
        guard let yaml = configuration?["configYAML"] as? String, !yaml.isEmpty else {
            throw ExtensionCore.CoreError.noConfiguration
        }
        core.hideVPNIcon = configuration?["hideVPNIcon"] as? Bool ?? false
        core.allowLan = configuration?["allowLan"] as? Bool ?? false
        try core.start(yaml: yaml)
        Self.log.info("tunnel started core=\(ClashVersion(), privacy: .public)")
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        core.stop()
    }

    override func sleep() async {
        core.service?.pause()
    }

    override func wake() {
        core.service?.wake()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let reply = core.handleMessage(messageData)
        completionHandler?(reply)
    }
}

// MARK: - 内核宿主

final class ExtensionCore: NSObject, ClashPlatformInterfaceProtocol {
    enum CoreError: LocalizedError {
        case noConfiguration
        case serviceUnavailable(String)
        case coreRefused(String)

        var errorDescription: String? {
            switch self {
            case .noConfiguration: return "没有收到配置"
            case .serviceUnavailable(let reason): return "内核不可用：\(reason)"
            case .coreRefused(let message): return message
            }
        }
    }

    weak var provider: PacketTunnelProvider?
    var hideVPNIcon = false
    var allowLan = false
    private(set) var service: ClashBoxService?
    private var bridge: PacketFlowBridge?
    private var pathMonitor: NWPathMonitor?
    private var interfaceListener: (any ClashInterfaceUpdateListenerProtocol)?

    private lazy var logBatchWriter = LogBatchWriter { [weak self] line in
        self?.appendLog(line)
    }
    private let logLock = NSLock()
    private var logLines: [String] = []

    // MARK: 启停

    func start(yaml: String) throws {
        let home = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let working = home.appendingPathComponent("working", isDirectory: true)
        let temp = home.appendingPathComponent("temp", isDirectory: true)
        for dir in [working, temp] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let options = ClashSetupOptions()
        options.basePath = home.path
        options.workingPath = working.path
        options.tempPath = temp.path
        options.persistentCacheDirectory = NSHomeDirectory() + "/Library/Application Support"
        options.timeZone = TimeZone.current.identifier
        options.logMaxLines = 1000
        options.ipQueryMode = "config"
        options.tunIPv6Mode = "config"
        options.runtimeProfile = "iosPacketTunnel"
        options.maxProcs = 2
        options.includeAllNetworks = false
        options.systemDNSServerLines = ClashSystemResolverLines()

        var error: NSError?
        ClashSetup(options, &error)
        if let error { throw error }

        // 扩展内存上限约 50–70 MB，GC 更积极一点
        let runtimeOptions = ClashRuntimeSetupOptions()
        runtimeOptions.gcPercent = 10
        var runtimeError: NSError?
        ClashReloadSetupOptions(runtimeOptions, &runtimeError)

        ClashSetAllowLanPermitted(allowLan)
        ClashSetLogBatchWriter(logBatchWriter)

        guard let service = ClashNewService(self, &error) else {
            throw error ?? CoreError.serviceUnavailable("NewService 返回 nil")
        }
        self.service = service

        let outcome = service.startClassified(yaml)
        if let outcome, !outcome.errorClass.isEmpty, outcome.errorClass != ClashCoreOutcomeCommitted {
            throw CoreError.coreRefused(outcome.message)
        }
        appendLog("tunnel started core=\(ClashVersion()) status=\(service.status())")
    }

    func stop() {
        try? service?.close()
        service = nil
        bridge?.stop()
        bridge = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        interfaceListener = nil
    }

    // MARK: provider 消息（cmd 协议与 Clash-Client ExtensionProvider 一致的子集）

    func handleMessage(_ data: Data) -> Data {
        guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmd = request["cmd"] as? String else {
            return jsonError("bad request")
        }
        switch cmd {
        case "hello":
            return jsonObject(["coreVersion": ClashVersion(), "ok": true])
        case "status":
            return Data(ClashStatusJSON().utf8)
        case "traffic":
            return Data(ClashTrafficJSON().utf8)
        case "connections":
            return Data(ClashConnectionsJSON().utf8)
        case "proxies":
            return Data(ClashProxiesJSON().utf8)
        case "logs":
            return Data(ClashRecentLogsJSON().utf8)
        case "appLogs":
            logLock.lock()
            let text = logLines.joined(separator: "\n")
            logLock.unlock()
            return jsonObject(["ok": true, "logs": text])
        case "setMode":
            guard let mode = request["mode"] as? String else { return jsonError("missing mode") }
            do {
                try service?.setMode(mode)
                ClashCloseAllConnections()
                return okJSON()
            } catch {
                return jsonError(error.localizedDescription)
            }
        case "select":
            guard let group = request["group"] as? String,
                  let name = request["name"] as? String else {
                return jsonError("missing group/name")
            }
            var selectError: NSError?
            ClashSelectProxy(group, name, &selectError)
            if let selectError { return jsonError(selectError.localizedDescription) }
            return okJSON()
        case "urltest":
            guard let name = request["name"] as? String else { return jsonError("missing name") }
            let delay = ClashURLTest(name, request["url"] as? String ?? "")
            return Data("{\"delay\":\(delay)}".utf8)
        case "reload":
            guard let yaml = request["configYAML"] as? String, !yaml.isEmpty else {
                return jsonError("missing configYAML")
            }
            guard let service else { return jsonError("内核未运行") }
            ClashSetAllowLanPermitted(allowLan)
            let outcome = service.reloadClassified(yaml)
            if let outcome, !outcome.errorClass.isEmpty,
               outcome.errorClass != ClashCoreOutcomeCommitted {
                return jsonError(outcome.message)
            }
            appendLog("config reloaded status=\(service.status())")
            return okJSON()
        case "closeAll":
            ClashCloseAllConnections()
            return okJSON()
        default:
            return jsonError("unknown cmd \(cmd)")
        }
    }

    private func okJSON() -> Data { Data("{\"ok\":true}".utf8) }

    private func jsonObject(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? jsonError("encode response")
    }

    private func jsonError(_ message: String) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data("{\"error\":\"?\"}".utf8)
    }

    // MARK: ClashPlatformInterfaceProtocol

    func writeLog(_ message: String?) {
        guard let message else { return }
        appendLog(message)
    }

    func tunFailed(_ reason: String?) {
        let reason = reason ?? "no reason given"
        appendLog("tunnel descriptor failed: \(reason)")
        provider?.cancelTunnelWithError(CoreError.serviceUnavailable("隧道描述符失效：\(reason)"))
    }

    func openTun(_ options: (any ClashTunOptionsProtocol)?,
                 ret0_: UnsafeMutablePointer<Int32>?) throws {
        guard let options else { throw CoreError.serviceUnavailable("OpenTun: nil options") }
        guard let ret0_ else { throw CoreError.serviceUnavailable("OpenTun: nil return pointer") }
        guard let provider else { throw CoreError.serviceUnavailable("provider released") }

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let mtu = options.getMTU()
        settings.mtu = NSNumber(value: (1280...9000).contains(Int(mtu)) ? mtu : 1500)

        let dnsBox = try options.getDNSServerAddress()
        if !dnsBox.value.isEmpty {
            let dns = NEDNSSettings(servers: [dnsBox.value])
            dns.matchDomains = [""]
            dns.matchDomainsNoSearch = true
            settings.dnsSettings = dns
        }

        var v4Addresses: [String] = []
        var v4Masks: [String] = []
        if let iterator = options.getInet4Address() {
            while iterator.hasNext() {
                guard let prefix = iterator.next() else { break }
                v4Addresses.append(prefix.address())
                v4Masks.append(prefix.mask())
            }
        }
        if !v4Addresses.isEmpty {
            let ipv4 = NEIPv4Settings(addresses: v4Addresses, subnetMasks: v4Masks)
            let included = collectV4Routes(options.getInet4RouteAddress())
            // 隐藏 VPN 图标：不用默认路由，拆成两个 /1 覆盖全网，
            // iOS 不再判定为全隧道，状态栏不显示 VPN 图标
            ipv4.includedRoutes = included.isEmpty
                ? (hideVPNIcon
                    ? [NEIPv4Route(destinationAddress: "0.0.0.0", subnetMask: "128.0.0.0"),
                       NEIPv4Route(destinationAddress: "128.0.0.0", subnetMask: "128.0.0.0")]
                    : [NEIPv4Route(destinationAddress: "0.0.0.0", subnetMask: "0.0.0.0")])
                : included
            ipv4.excludedRoutes = collectV4Routes(options.getInet4RouteExcludeAddress())
            settings.ipv4Settings = ipv4
        }

        var v6Addresses: [String] = []
        var v6Prefixes: [NSNumber] = []
        if let iterator = options.getInet6Address() {
            while iterator.hasNext() {
                guard let prefix = iterator.next() else { break }
                v6Addresses.append(prefix.address())
                v6Prefixes.append(NSNumber(value: prefix.prefix()))
            }
        }
        if !v6Addresses.isEmpty {
            let ipv6 = NEIPv6Settings(addresses: v6Addresses, networkPrefixLengths: v6Prefixes)
            let included = collectV6Routes(options.getInet6RouteAddress())
            ipv6.includedRoutes = included.isEmpty
                ? (hideVPNIcon
                    ? [NEIPv6Route(destinationAddress: "::", networkPrefixLength: 1),
                       NEIPv6Route(destinationAddress: "8000::", networkPrefixLength: 1)]
                    : [NEIPv6Route(destinationAddress: "::", networkPrefixLength: 0)])
                : included
            ipv6.excludedRoutes = collectV6Routes(options.getInet6RouteExcludeAddress())
            settings.ipv6Settings = ipv6
        }

        // openTun 是内核同步回调，阻塞等系统应用网络设置
        let semaphore = DispatchSemaphore(value: 0)
        var settingsError: Error?
        provider.setTunnelNetworkSettings(settings) { error in
            settingsError = error
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 20) == .success else {
            throw CoreError.serviceUnavailable("系统应用隧道设置超时")
        }
        if let settingsError { throw settingsError }

        bridge?.stop()
        let made = PacketFlowBridge(
            packetFlow: SharedPacketFlowReads(provider.packetFlow),
            configuration: .default,
            logLine: { [weak self] line in self?.appendLog(line) }
        ) { [weak provider] error in
            provider?.cancelTunnelWithError(error)
        }
        let fd = try made.start()
        bridge = made
        appendLog("packet bridge started fd=\(fd)")
        ret0_.pointee = fd
    }

    func usePlatformAutoDetectControl() -> Bool { false }

    func autoDetectControl(_ fd: Int32) throws {
        // usePlatformAutoDetectControl 为 false 时内核不会调用；留空实现满足协议
    }

    func startDefaultInterfaceMonitor(_ listener: (any ClashInterfaceUpdateListenerProtocol)?) throws {
        guard let listener else { return }
        interfaceListener = listener
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, let listener = self.interfaceListener else { return }
            let physical = path.availableInterfaces.first {
                $0.type == .wifi || $0.type == .cellular || $0.type == .wiredEthernet
            }
            guard let physical else { return }
            let kind: String
            switch physical.type {
            case .wifi: kind = "WIFI"
            case .cellular: kind = "CELLULAR"
            case .wiredEthernet: kind = "WIRED"
            default: kind = ""
            }
            ClashSetNetworkIdentity(kind, "", "", "", "")
            listener.updateDefaultInterface(
                physical.name,
                interfaceIndex: Int32(bitPattern: if_nametoindex(physical.name)),
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained,
                supportsIPv4: path.supportsIPv4,
                supportsIPv6: path.supportsIPv6)
        }
        monitor.start(queue: DispatchQueue(label: "me.zzuu.zzuu-proxy.path"))
    }

    func closeDefaultInterfaceMonitor(_ listener: (any ClashInterfaceUpdateListenerProtocol)?) throws {
        pathMonitor?.cancel()
        pathMonitor = nil
        interfaceListener = nil
    }

    func getInterfaces() throws -> any ClashNetworkInterfaceIteratorProtocol {
        EmptyInterfaceIterator()
    }

    func underNetworkExtension() -> Bool { true }

    // MARK: 辅助

    private func collectV4Routes(_ iterator: (any ClashRoutePrefixIteratorProtocol)?) -> [NEIPv4Route] {
        guard let iterator else { return [] }
        var routes: [NEIPv4Route] = []
        while iterator.hasNext() {
            guard let prefix = iterator.next() else { break }
            routes.append(NEIPv4Route(destinationAddress: prefix.address(),
                                      subnetMask: prefix.mask()))
        }
        return routes
    }

    private func collectV6Routes(_ iterator: (any ClashRoutePrefixIteratorProtocol)?) -> [NEIPv6Route] {
        guard let iterator else { return [] }
        var routes: [NEIPv6Route] = []
        while iterator.hasNext() {
            guard let prefix = iterator.next() else { break }
            routes.append(NEIPv6Route(destinationAddress: prefix.address(),
                                      networkPrefixLength: NSNumber(value: prefix.prefix())))
        }
        return routes
    }

    private func appendLog(_ line: String) {
        logLock.lock()
        logLines.append(line)
        if logLines.count > 1000 { logLines.removeFirst(logLines.count - 1000) }
        logLock.unlock()
    }
}

/// v1 不枚举物理接口给内核（auto-detect-interface 已关），返回空迭代器
final class EmptyInterfaceIterator: NSObject, ClashNetworkInterfaceIteratorProtocol {
    func len() -> Int32 { 0 }
    func hasNext() -> Bool { false }
    func next() -> ClashNetworkInterface? { nil }
}


/// 内核批量日志回调（ClashSetLogBatchWriter 注册，linesJSON 为 JSON 字符串数组）
final class LogBatchWriter: NSObject, ClashLogBatchWriterProtocol {
    private let sink: (String) -> Void
    init(sink: @escaping (String) -> Void) { self.sink = sink }

    func writeLogBatch(_ linesJSON: String?) {
        guard let linesJSON,
              let lines = (try? JSONSerialization.jsonObject(with: Data(linesJSON.utf8))) as? [String]
        else { return }
        for line in lines { sink(line) }
    }
}
