import Darwin
import Foundation
import Network
import NetworkExtension
import os.log
@preconcurrency import Clash

/// zzuu-proxy 隧道扩展：内嵌 Mihomo 内核（ProjectClash Clash.xcframework）。
/// 配置经 providerConfiguration 传入（不依赖 App Groups），
/// 主 App 经 provider 消息调内核直调 API（ClashProxiesJSON 等），不走 REST。
///
/// 启动序列对齐参照工程 Clash-Client ExtensionProvider 的已知可用形态：
/// 物理路径就绪门 -> ClashSetup（进程内只调一次）-> ClashNewService ->
/// startClassified（outcome nil 视为失败）-> openTun 内应用网络设置后
/// 优先直连系统 utun fd，找不到才走 PacketFlowBridge socketpair 回退。
/// 每步写启动日志并落盘扩展容器 startup.log；失败原因经
/// CustomNSError userInfo 透传到主 App 的 disconnect error。
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let core = ExtensionCore()
    private static let log = Logger(subsystem: "me.zzuu.zzuu-proxy.tunnel", category: "provider")

    override init() {
        super.init()
        // 扩展进程被系统拉起的最早证据：连 init 都没到说明扩展没被启动
        // （签名剥离 appex / providerBundleIdentifier 对不上 / entitlements 被剥）
        core.appendLog("provider init extensionBundleID=\(Bundle.main.bundleIdentifier ?? "?")")
    }

    override func startTunnel(options: [String: NSObject]?) async throws {
        core.appendLog("startTunnel entered extensionBundleID=\(Bundle.main.bundleIdentifier ?? "?")")
        core.provider = self
        let configuration = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
        guard let yaml = configuration?["configYAML"] as? String, !yaml.isEmpty else {
            throw ExtensionCore.CoreError.noConfiguration
        }
        core.controllerPort = (configuration?["controllerPort"] as? NSNumber)?.intValue ?? 0
        core.controllerSecret = configuration?["secret"] as? String ?? ""
        core.allowLan = configuration?["allowLan"] as? Bool ?? false
        core.fallbackYAML = configuration?["fallbackYAML"] as? String
        do {
            try core.start(yaml: yaml)
        } catch {
            core.noteStartFailure(error)
            throw error
        }
        Self.log.info("tunnel started core=\(ClashVersion(), privacy: .public)")
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        core.appendLog("stopTunnel reason=\(reason.rawValue)")
        core.stop()
    }

    override func sleep() async {
        core.service?.pause()
    }

    override func wake() {
        core.service?.wake()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        // 并发处理 + 看门狗竞速：内核 API 若挂死，completion 也必须在限时内
        // 回调（带 error 的 JSON），杜绝主 App 侧「无响应」无信息状态。
        // hello 不碰内核，纯通道探活：hello 不回=通道/会话问题，
        // hello 回而 stats 看门狗=内核 API 挂死，一击区分。
        let cmd = ExtensionCore.commandName(messageData)
        let limit = ExtensionCore.watchdogLimit(for: cmd)
        // 全局并发上限：超限立即回 error 不排队，挂死的内核调用占着名额
        // 直到真返回，看门狗回包不释放名额，线程池不会被堆积耗尽。
        // 主 App 命令本就串行链发送，正常流量远低于上限。
        guard core.acquireMessageSlot() else {
            completionHandler?(core.busyReply(cmd: cmd))
            return
        }
        let gate = ReplyGate()
        let began = Date()
        DispatchQueue.global(qos: .userInitiated).async { [core] in
            defer { core.releaseMessageSlot() }
            let reply = core.handleMessage(messageData)
            core.noteReply(cmd: cmd, elapsedMs: Int(Date().timeIntervalSince(began) * 1000))
            if gate.claim() { completionHandler?(reply) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) { [core] in
            if gate.claim() {
                core.noteWatchdog(cmd: cmd, limitSeconds: limit)
                completionHandler?(core.watchdogReply(cmd: cmd, limitSeconds: limit))
            }
        }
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

    /// 扩展进程身份：诊断区分「进程重启过」（pid/boot 变化而隧道仍显示已连接）
    static let processBoot = Date()
    static var processID: Int32 { getpid() }
    var processTag: String {
        "pid=\(Self.processID) boot=\(ISO8601DateFormatter().string(from: Self.processBoot))"
    }
    // 共享状态锁：start/stop/消息/内核回调多线程读写同一批字段，
    // 全部经 stateLock 存取（锁内只做读写，不调内核 API 防死锁）
    private let stateLock = NSLock()
    /// 启停/重载互斥（递归锁：start 内 openTun 回调同线程重入不死锁）
    private let lifecycleLock = NSRecursiveLock()
    private func locked<T>(_ body: () -> T) -> T {
        stateLock.lock(); defer { stateLock.unlock() }; return body()
    }
    /// 内核版本缓存（start 后写入）：hello 探活不直调内核 API
    private var _cachedCoreVersion = ""
    private var cachedCoreVersion: String {
        get { locked { _cachedCoreVersion } }
        set { locked { _cachedCoreVersion = newValue } }
    }
    // provider 消息全局并发名额（上限 4）
    private var messageSlotsInUse = 0
    func acquireMessageSlot() -> Bool {
        locked {
            guard messageSlotsInUse < 4 else { return false }
            messageSlotsInUse += 1
            return true
        }
    }
    func releaseMessageSlot() {
        locked { messageSlotsInUse = max(0, messageSlotsInUse - 1) }
    }
    func busyReply(cmd: String) -> Data {
        jsonObject(["error": "extension busy: too many concurrent \(cmd) messages",
                    "cmd": cmd, "pid": NSNumber(value: Self.processID)])
    }
    // 最近命令记录（诊断：handleAppMessage 最近命令/耗时/看门狗触发）
    private let cmdLock = NSLock()
    private var lastCmd = ""
    private var lastCmdElapsedMs = -1
    private var lastWatchdogCmd = ""
    private var inFlightKernelCmds: Set<String> = []

    private weak var _provider: PacketTunnelProvider?
    var provider: PacketTunnelProvider? {
        get { locked { _provider } }
        set { locked { _provider = newValue } }
    }
    private var _controllerPort = 0
    var controllerPort: Int {
        get { locked { _controllerPort } }
        set { locked { _controllerPort = newValue } }
    }
    private var _controllerSecret = ""
    var controllerSecret: String {
        get { locked { _controllerSecret } }
        set { locked { _controllerSecret = newValue } }
    }
    /// 最近一次 openTun 实际写入系统的路由清单摘要（诊断核对用）
    private var _lastRouteSummary = "尚无 openTun 记录"
    var lastRouteSummary: String {
        get { locked { _lastRouteSummary } }
        set { locked { _lastRouteSummary = newValue } }
    }
    private var _allowLan = false
    var allowLan: Bool {
        get { locked { _allowLan } }
        set { locked { _allowLan = newValue } }
    }
    /// 覆写配置被内核拒绝时的兜底（剥托管键的安全兜底）
    private var _fallbackYAML: String?
    var fallbackYAML: String? {
        get { locked { _fallbackYAML } }
        set { locked { _fallbackYAML = newValue } }
    }
    private var _service: ClashBoxService?
    var service: ClashBoxService? {
        get { locked { _service } }
        set { locked { _service = newValue } }
    }
    /// 扩展内并发测速器（worker 线程直调 ClashURLTest，结果主 App 轮询读）
    let sweep = URLTestSweep()
    private var _bridge: PacketFlowBridge?
    private var bridge: PacketFlowBridge? {
        get { locked { _bridge } }
        set { locked { _bridge = newValue } }
    }
    /// 长-lived packetFlow 读包装（与参照工程一致，整个扩展进程只建一个，
    /// 避免每次 openTun 新建包装导致 readPackets 完成回调互相顶替）
    private var _packetFlowReads: SharedPacketFlowReads?
    private var packetFlowReads: SharedPacketFlowReads? {
        get { locked { _packetFlowReads } }
        set { locked { _packetFlowReads = newValue } }
    }
    private var _interfaceListener: (any ClashInterfaceUpdateListenerProtocol)?
    private var interfaceListener: (any ClashInterfaceUpdateListenerProtocol)? {
        get { locked { _interfaceListener } }
        set { locked { _interfaceListener = newValue } }
    }

    // 物理路径快照（启动门 + 接口监视 + getInterfaces 共用）
    private let pathLock = NSLock()
    private var pathSnapshot: PhysicalPathSnapshot?
    private var pathMonitor: ApplePhysicalPathMonitor?
    private let pathQueue = DispatchQueue(label: "me.zzuu.zzuu-proxy.path")
    private var ownTunnelAddresses: Set<String> = []

    private lazy var logBatchWriter = LogBatchWriter { [weak self] line in
        self?.appendLog(line)
    }
    private let logLock = NSLock()
    private var logLines: [String] = []
    private var logFileHandle: FileHandle?

    /// ClashSetup 进程内只调一次（重连时扩展进程可能复用，重复 setup 内核可能报错）
    private static var didSetup = false
    /// ClashSetup 完成前禁止调任何内核全局 API（路径监视回调可能先到，Go 侧未初始化会崩）
    private var _coreSetupDone = false
    private var coreSetupDone: Bool {
        get { locked { _coreSetupDone } }
        set { locked { _coreSetupDone = newValue } }
    }
    private static let setupLock = NSLock()

    // MARK: 启停

    func start(yaml: String) throws {
        // 状态机 guard：已有 start/stop/reload 在跑时并发 start 直接拒绝，
        // 不交错写 service/bridge（系统重连会再发 startTunnel）
        guard lifecycleLock.try() else {
            appendLog("start rejected: lifecycle busy")
            throw CoreError.serviceUnavailable("隧道正在启停，稍后再试")
        }
        defer { lifecycleLock.unlock() }
        rotateStartupLogIfNeeded()
        appendLog("start begin yamlBytes=\(yaml.utf8.count) allowLan=\(allowLan)")

        let home = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let working = home.appendingPathComponent("working", isDirectory: true)
        let temp = home.appendingPathComponent("temp", isDirectory: true)
        let persistentCache = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support",
                                  isDirectory: true)
        for dir in [working, temp, persistentCache] {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                appendLog("mkdir failed \(dir.lastPathComponent): \(error.localizedDescription)")
            }
        }
        appendLog("dirs ready base=\(home.path)")

        // 物理路径就绪门：内核启动前先拿到真实物理接口，
        // 否则 startDefaultInterfaceMonitor/getInterfaces 在启动瞬间是空的
        startPathMonitorIfNeeded()
        let snapshot = waitForPhysicalPath(timeout: 5)
        if let snapshot {
            appendLog("physical path ready iface=\(snapshot.interfaceName) index=\(snapshot.interfaceIndex) type=\(snapshot.interfaceType) v4=\(snapshot.supportsIPv4) v6=\(snapshot.supportsIPv6)")
        } else {
            appendLog("physical path not ready within 5s, starting core anyway")
        }

        var error: NSError?
        Self.setupLock.lock()
        let alreadySetup = Self.didSetup
        if !alreadySetup { Self.didSetup = true }
        Self.setupLock.unlock()
        if alreadySetup {
            coreSetupDone = true
            appendLog("ClashSetup skipped (already setup in this process)")
        } else {
            let options = ClashSetupOptions()
            options.basePath = home.path
            options.workingPath = working.path
            options.tempPath = temp.path
            options.persistentCacheDirectory = persistentCache.path
            options.timeZone = TimeZone.current.identifier
            options.logMaxLines = 300
            options.ipQueryMode = "config"
            options.tunIPv6Mode = "config"
            options.runtimeProfile = "iosPacketTunnel"
            options.maxProcs = 2  // 对齐参照工程 iOS 策略；1 时 Go 调度易被阻塞回调饿死
            options.includeAllNetworks = false
            options.systemDNSServerLines = ClashSystemResolverLines()
            appendLog("ClashSetup begin resolvers=\(options.systemDNSServerLines.isEmpty ? "none" : "present")")
            ClashSetup(options, &error)
            if let error {
                appendLog("ClashSetup failed: \(error.localizedDescription)")
                Self.setupLock.lock(); Self.didSetup = false; Self.setupLock.unlock()
                throw error
            }
            coreSetupDone = true
            appendLog("ClashSetup done")
        }

        // 扩展内存上限约 50–70 MB，GC 更积极一点
        let runtimeOptions = ClashRuntimeSetupOptions()
        runtimeOptions.gcPercent = 10
        var runtimeError: NSError?
        ClashReloadSetupOptions(runtimeOptions, &runtimeError)
        if let runtimeError {
            appendLog("gcPercent not applied: \(runtimeError.localizedDescription)")
        }

        ClashSetAllowLanPermitted(allowLan)
        ClashSetLogBatchWriter(logBatchWriter)
        applyRemoteControl()

        guard let service = ClashNewService(self, &error) else {
            let reason = error?.localizedDescription ?? "NewService 返回 nil"
            appendLog("ClashNewService failed: \(reason)")
            throw CoreError.serviceUnavailable("NewService 失败：\(reason)")
        }
        self.service = service
        appendLog("service created, startClassified begin")
        do {
            try startService(service, yaml: yaml)
        } catch {
            // 覆写配置被拒（多为 YAML parse 错误）：换订阅原文兜底重试一次
            guard let fallback = fallbackYAML, !fallback.isEmpty, fallback != yaml else {
                throw error
            }
            appendLog("primary config refused (\(error.localizedDescription)); retrying with fallback subscription YAML bytes=\(fallback.utf8.count)")
            try? service.close()
            var retryError: NSError?
            guard let retryService = ClashNewService(self, &retryError) else {
                appendLog("fallback NewService failed: \(retryError?.localizedDescription ?? "nil")")
                throw error
            }
            self.service = retryService
            do {
                try startService(retryService, yaml: fallback)
                appendLog("fallback config accepted")
            } catch let fallbackError {
                throw CoreError.coreRefused(
                    "覆写配置被拒：\(error.localizedDescription)；订阅原文兜底也被拒：\(fallbackError.localizedDescription)")
            }
        }
        fallbackYAML = nil   // 启动成功后释放第二份全文，省扩展内存
        applyRemoteControl()
        cachedCoreVersion = ClashVersion()
        appendLog("tunnel started core=\(cachedCoreVersion) status=\(self.service?.status() ?? "?") \(processTag)")
    }

    private func startService(_ service: ClashBoxService, yaml: String) throws {
        let outcome = service.startClassified(yaml)
        guard let outcome else {
            appendLog("startClassified returned nil outcome")
            throw CoreError.coreRefused("内核启动无返回（startClassified outcome nil）")
        }
        appendLog("startClassified outcome class=\(outcome.errorClass) message=\(outcome.message)")
        if !outcome.errorClass.isEmpty, outcome.errorClass != ClashCoreOutcomeCommitted {
            throw CoreError.coreRefused(outcome.message.isEmpty
                ? "内核拒绝配置（\(outcome.errorClass)）" : outcome.message)
        }
    }

    /// 内核包装层会剥掉配置里的 external-controller（参照工程靠
    /// ClashApplyRemoteControl 单独开本地 controller）。mode=local 只绑
    /// 127.0.0.1，主 App 经 REST 拿统计/测速/选节点，不依赖 provider 消息。
    func applyRemoteControl() {
        guard controllerPort > 0 else {
            appendLog("remoteControl skipped: no controllerPort in providerConfiguration")
            return
        }
        let settings: [String: Any] = [
            "mode": "local",
            "httpPort": controllerPort,
            "tlsPort": controllerPort + 10000,
            "secret": controllerSecret,
            "certificatePEM": "",
            "privateKeyPEM": "",
            "fingerprint": "",
            "generation": 1,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: settings),
              let json = String(data: data, encoding: .utf8) else { return }
        let status = ClashApplyRemoteControl(json)
        appendLog("remoteControl apply port=\(controllerPort) status=\(status.prefix(240))")
    }

    func stop() {
        // 与 start/reload 串行：等进行中的启动落定再关，最终态必为已停
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        syncLog()
        try? service?.close()
        service = nil
        bridge?.stop()
        bridge = nil
        interfaceListener = nil
        // pathMonitor 保留：重连时物理路径快照还在，启动门不用再等
    }

    /// 启动失败时把原因+最近日志尾巴拼进错误描述，主 App 经
    /// fetchLastDisconnectError 能直接看到，不依赖共享容器
    func noteStartFailure(_ error: Error) {
        appendLog("start failed: \(error.localizedDescription)")
        syncLog()
    }

    func failureSummary(_ headline: String) -> String {
        logLock.lock()
        let tail = logLines.suffix(6).joined(separator: " | ")
        logLock.unlock()
        return tail.isEmpty ? headline : "\(headline)；最近日志：\(tail)"
    }
    // MARK: provider 消息（cmd 协议与 Clash-Client ExtensionProvider 一致的子集）

    static func commandName(_ data: Data) -> String {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["cmd"]
            as? String ?? "?"
    }

    static func watchdogLimit(for cmd: String) -> TimeInterval {
        switch cmd {
        case "urltest": return 7          // 内核固定 5 秒 + 余量
        case "reload": return 15
        default: return 3
        }
    }

    func noteReply(cmd: String, elapsedMs: Int) {
        cmdLock.lock()
        lastCmd = cmd
        lastCmdElapsedMs = elapsedMs
        cmdLock.unlock()
    }

    func noteWatchdog(cmd: String, limitSeconds: TimeInterval) {
        cmdLock.lock()
        lastWatchdogCmd = "\(cmd)@\(Int(limitSeconds))s"
        cmdLock.unlock()
        appendLog("watchdog fired cmd=\(cmd) limit=\(Int(limitSeconds))s \(processTag)")
    }

    func watchdogReply(cmd: String, limitSeconds: TimeInterval) -> Data {
        jsonObject(["error": "extension watchdog: cmd \(cmd) exceeded \(Int(limitSeconds))s (kernel API hang?)",
                    "cmd": cmd, "watchdog": true,
                    "pid": NSNumber(value: Self.processID),
                    "serviceRunning": service != nil])
    }

    private var commandDiagnostic: String {
        cmdLock.lock()
        defer { cmdLock.unlock() }
        return "lastCmd=\(lastCmd.isEmpty ? "无" : lastCmd) elapsedMs=\(lastCmdElapsedMs) "
            + "watchdog=\(lastWatchdogCmd.isEmpty ? "未触发" : lastWatchdogCmd)"
    }

    func handleMessage(_ data: Data) -> Data {
        guard let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmd = request["cmd"] as? String else {
            return jsonError("bad request")
        }
        // 内核 JSON 类命令防堆积：上一条同类还没返回（疑似挂死）就立即回
        // error，不再新开线程进内核，避免扩展线程池被挂死调用耗尽
        // 同类单飞扩到全部碰内核的命令：urltest/reload/select 等上一条
        // 没返回就不再新开（与主 App 超时对齐：看门狗 3/7/15s 均小于
        // 主 App 等待 4/8+/16s，error 回包赶在主 App 放弃之前到）
        let kernelJSONCmds: Set<String> = ["stats", "traffic", "connections", "proxies",
                                           "logs", "status", "setMode", "select",
                                           "urltest", "reload", "closeAll"]
        var guardedCmd: String?
        if kernelJSONCmds.contains(cmd) {
            cmdLock.lock()
            let busy = inFlightKernelCmds.contains(cmd)
            if !busy { inFlightKernelCmds.insert(cmd) }
            cmdLock.unlock()
            if busy {
                return jsonObject(["error": "kernel busy: previous \(cmd) still in flight",
                                   "cmd": cmd, "pid": NSNumber(value: Self.processID)])
            }
            guardedCmd = cmd
        }
        defer {
            if let guardedCmd {
                cmdLock.lock()
                inFlightKernelCmds.remove(guardedCmd)
                cmdLock.unlock()
            }
        }
        switch cmd {
        case "hello":
            // 纯通道探活：不调任何内核 API，只回进程身份与 service 真实状态
            return jsonObject(["coreVersion": cachedCoreVersion, "ok": true,
                               "pid": NSNumber(value: Self.processID),
                               "boot": ISO8601DateFormatter().string(from: Self.processBoot),
                               "serviceRunning": service != nil,
                               "serviceStatus": service?.status() ?? "nil",
                               "routeSummary": lastRouteSummary,
                               "cmdDiag": commandDiagnostic])
        case "status":
            return Data(ClashStatusJSON().utf8)
        case "stats":
            return statsJSON()
        case "traffic":
            return Data(ClashTrafficJSON().utf8)
        case "connections":
            return Data(ClashConnectionsJSON().utf8)
        case "proxies":
            return Data(ClashProxiesJSON().utf8)
        case "logs":
            return Data(ClashRecentLogsJSON().utf8)
        case "appLogs":
            return jsonObject(["ok": true, "logs": startupLogText(),
                               "pid": NSNumber(value: Self.processID),
                               "boot": ISO8601DateFormatter().string(from: Self.processBoot),
                               "serviceRunning": service != nil,
                               "serviceStatus": service?.status() ?? "nil",
                               "cmdDiag": commandDiagnostic])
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
            let began = Date()
            let delay = ClashURLTest(name, request["url"] as? String ?? "")
            let elapsed = Int(Date().timeIntervalSince(began) * 1000)
            return jsonObject(["delay": Int(delay), "elapsedMs": elapsed])
        case "urltestSweep":
            // 扩展内并发测速（参照 Clash-Client 的 sweep 形态）：主 App 只发一条
            // 启动消息 + 轮询读取，避免多条 provider 消息并发互相顶回调/被系统串行化，
            // 旧版 8 条 urltest 消息并发是连接态全超时的首要嫌疑。
            guard let probes = request["probes"] as? [[String: Any]], !probes.isEmpty else {
                return jsonError("missing probes")
            }
            let width = (request["width"] as? NSNumber)?.intValue ?? 8
            let id = sweep.start(probes: probes.compactMap { entry in
                (entry["name"] as? String).map {
                    (name: $0, url: entry["url"] as? String ?? "")
                }
            }, width: width)
            return jsonObject(["sweep": NSNumber(value: id), "count": probes.count])
        case "urltestSweepRead":
            guard let id = (request["sweep"] as? NSNumber)?.uint64Value,
                  let reading = sweep.read(id) else {
                return jsonError("unknown sweep")
            }
            return jsonObject(reading)
        case "urltestSweepStop":
            sweep.stop((request["sweep"] as? NSNumber)?.uint64Value)
            return okJSON()
        case "reload":
            guard let yaml = request["configYAML"] as? String, !yaml.isEmpty else {
                return jsonError("missing configYAML")
            }
            guard let service else { return jsonError("内核未运行") }
            guard lifecycleLock.try() else {
                return jsonError("隧道正在启停，稍后再试")
            }
            defer { lifecycleLock.unlock() }
            ClashSetAllowLanPermitted(allowLan)
            applyRemoteControl()
            let outcome = service.reloadClassified(yaml)
            guard let outcome else { return jsonError("内核重载无返回（reloadClassified outcome nil）") }
            if !outcome.errorClass.isEmpty,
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

    /// 规范化统计：扩展内解析内核 traffic/connections/status，主 App 一条消息拿全，
    /// 避免多条 provider 消息串行等待；附原始键名供诊断（只有键名与数字，无敏感信息）
    private func statsJSON() -> Data {
        func parse(_ text: String) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        }
        func num(_ root: [String: Any], _ keys: [String]) -> Int64 {
            for key in keys {
                if let n = root[key] as? NSNumber { return n.int64Value }
                if let s = root[key] as? String, let v = Int64(s) { return v }
            }
            return 0
        }
        let trafficRaw = ClashTrafficJSON()
        let traffic = parse(trafficRaw)
        let connectionsRoot = parse(ClashConnectionsJSON())
        let statusRoot = parse(ClashStatusJSON())
        var upTotal = num(traffic, ["upTotal", "uploadTotal"])
        var downTotal = num(traffic, ["downTotal", "downloadTotal"])
        if upTotal == 0 { upTotal = num(connectionsRoot, ["uploadTotal", "upTotal"]) }
        if downTotal == 0 { downTotal = num(connectionsRoot, ["downloadTotal", "downTotal"]) }
        let connCount = (connectionsRoot["connections"] as? [Any])?.count ?? 0
        return jsonObject([
            "ok": true,
            "up": num(traffic, ["up", "upload", "uploadRate"]),
            "down": num(traffic, ["down", "download", "downloadRate"]),
            "upTotal": upTotal,
            "downTotal": downTotal,
            "rateFresh": num(traffic, ["rateFresh"]),
            "connections": connCount,
            "mode": (statusRoot["mode"] as? String) ?? (statusRoot["Mode"] as? String) ?? "",
            "trafficKeys": traffic.keys.sorted().joined(separator: ","),
            "connectionsKeys": connectionsRoot.keys.sorted().joined(separator: ","),
            // 原始响应（只有数字键值，脱敏）+ 内核是否在跑，日志诊断段定位用
            "trafficRaw": String(trafficRaw.prefix(240)),
            "serviceRunning": service != nil,
            "serviceStatus": service?.status() ?? "nil",
            "pid": NSNumber(value: Self.processID),
            "boot": ISO8601DateFormatter().string(from: Self.processBoot),
            "cmdDiag": commandDiagnostic,
        ])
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
        provider?.cancelTunnelWithError(
            CoreError.serviceUnavailable(failureSummary("隧道描述符失效：\(reason)")))
    }

    func openTun(_ options: (any ClashTunOptionsProtocol)?,
                 ret0_: UnsafeMutablePointer<Int32>?) throws {
        guard let options else { throw CoreError.serviceUnavailable("OpenTun: nil options") }
        guard let ret0_ else { throw CoreError.serviceUnavailable("OpenTun: nil return pointer") }
        guard let provider else { throw CoreError.serviceUnavailable("provider released") }
        appendLog("openTun entered")

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        let mtu = options.getMTU()
        guard (1280...9000).contains(Int(mtu)) else {
            throw CoreError.serviceUnavailable("OpenTun: 内核返回非法 MTU \(mtu)")
        }
        settings.mtu = NSNumber(value: mtu)
        settings.tunnelOverheadBytes = nil

        let dnsBox = try options.getDNSServerAddress()
        guard !dnsBox.value.isEmpty else {
            throw CoreError.serviceUnavailable("OpenTun: DNS 接管地址为空")
        }
        let dns = NEDNSSettings(servers: [dnsBox.value])
        dns.matchDomains = [""]
        dns.matchDomainsNoSearch = true
        if #available(iOS 26.0, *) { dns.allowFailover = false }
        settings.dnsSettings = dns

        var v4Addresses: [String] = []
        var v4Masks: [String] = []
        guard let v4Iterator = options.getInet4Address() else {
            throw CoreError.serviceUnavailable("OpenTun: Inet4Address 迭代器为空")
        }
        while v4Iterator.hasNext() {
            guard let prefix = v4Iterator.next() else { break }
            v4Addresses.append(prefix.address())
            v4Masks.append(prefix.mask())
        }
        if !v4Addresses.isEmpty {
            let ipv4 = NEIPv4Settings(addresses: v4Addresses, subnetMasks: v4Masks)
            let included = collectV4Routes(options.getInet4RouteAddress())
            ipv4.includedRoutes = included.isEmpty
                ? [NEIPv4Route(destinationAddress: "0.0.0.0", subnetMask: "0.0.0.0")]
                : included
            ipv4.excludedRoutes = collectV4Routes(options.getInet4RouteExcludeAddress())
            settings.ipv4Settings = ipv4
        }

        var v6Addresses: [String] = []
        var v6Prefixes: [NSNumber] = []
        if let v6Iterator = options.getInet6Address() {
            while v6Iterator.hasNext() {
                guard let prefix = v6Iterator.next() else { break }
                v6Addresses.append(prefix.address())
                v6Prefixes.append(NSNumber(value: prefix.prefix()))
            }
        }
        if !v6Addresses.isEmpty {
            let ipv6 = NEIPv6Settings(addresses: v6Addresses, networkPrefixLengths: v6Prefixes)
            let included = collectV6Routes(options.getInet6RouteAddress())
            ipv6.includedRoutes = included.isEmpty
                ? [NEIPv6Route(destinationAddress: "::", networkPrefixLength: 0)]
                : included
            ipv6.excludedRoutes = collectV6Routes(options.getInet6RouteExcludeAddress())
            settings.ipv6Settings = ipv6
        }
        pathLock.lock()
        ownTunnelAddresses = Set(v4Addresses + v6Addresses)
        pathLock.unlock()
        let v4Inc = (settings.ipv4Settings?.includedRoutes ?? [])
            .map { "\($0.destinationAddress)/\(Self.maskPrefixLength($0.destinationSubnetMask))" }
        let v4Exc = (settings.ipv4Settings?.excludedRoutes ?? [])
            .map { "\($0.destinationAddress)/\(Self.maskPrefixLength($0.destinationSubnetMask))" }
        let v6Inc = (settings.ipv6Settings?.includedRoutes ?? [])
            .map { "\($0.destinationAddress)/\($0.destinationNetworkPrefixLength.intValue)" }
        let v6Exc = (settings.ipv6Settings?.excludedRoutes ?? [])
            .map { "\($0.destinationAddress)/\($0.destinationNetworkPrefixLength.intValue)" }
        lastRouteSummary = "v4inc=[\(v4Inc.joined(separator: ","))] "
            + "v4exc=[\(v4Exc.joined(separator: ","))] v6inc=[\(v6Inc.joined(separator: ","))] "
            + "v6exc=[\(v6Exc.joined(separator: ","))]"
        appendLog("openTun settings built mtu=\(mtu) dns=\(dnsBox.value) v4=\(v4Addresses) v6=\(v6Addresses) routes=\(lastRouteSummary)")

        // openTun 是内核同步回调，阻塞等系统应用网络设置
        let semaphore = DispatchSemaphore(value: 0)
        var settingsError: Error?
        provider.setTunnelNetworkSettings(settings) { error in
            settingsError = error
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 20) == .success else {
            appendLog("setTunnelNetworkSettings timed out after 20s")
            throw CoreError.serviceUnavailable(failureSummary("系统应用隧道设置超时（20s）"))
        }
        if let settingsError {
            appendLog("setTunnelNetworkSettings failed: \(settingsError.localizedDescription)")
            throw CoreError.serviceUnavailable(
                failureSummary("系统应用隧道设置失败：\(settingsError.localizedDescription)"))
        }
        appendLog("tunnel network settings applied")

        // 优先直连系统 utun fd（与参照工程一致，readsTheTunnelDirectly）；
        // 找不到才走 PacketFlowBridge socketpair 回退
        if let direct = Self.systemTunnelDescriptor() {
            bridge?.stop()
            bridge = nil
            appendLog("openTun direct utun fd=\(direct)")
            ret0_.pointee = direct
            return
        }
        appendLog("openTun no direct utun fd, falling back to packet bridge")
        if packetFlowReads == nil {
            packetFlowReads = SharedPacketFlowReads(provider.packetFlow)
        }
        bridge?.stop()
        let made = PacketFlowBridge(
            packetFlow: packetFlowReads!,
            configuration: .default,
            logLine: { [weak self] line in self?.appendLog(line) }
        ) { [weak self, weak provider] error in
            self?.appendLog("packet bridge failed: \(error.localizedDescription)")
            provider?.cancelTunnelWithError(
                CoreError.serviceUnavailable(
                    self?.failureSummary("包流桥失效：\(error.localizedDescription)")
                        ?? "包流桥失效：\(error.localizedDescription)"))
        }
        let fd: Int32
        do {
            fd = try made.start()
        } catch {
            appendLog("packet bridge start failed: \(error.localizedDescription)")
            throw CoreError.serviceUnavailable(
                failureSummary("包流桥启动失败：\(error.localizedDescription)"))
        }
        bridge = made
        appendLog("packet bridge started fd=\(fd)")
        ret0_.pointee = fd
    }

    /// 扫描进程 fd 找系统 utun 控制套接字（SYSPROTO_CONTROL + UTUN_OPT_IFNAME）
    static func systemTunnelDescriptor() -> Int32? {
        let controlProtocol: Int32 = 2   // SYSPROTO_CONTROL
        let interfaceNameOption: Int32 = 2  // UTUN_OPT_IFNAME
        var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        for descriptor: Int32 in 0..<1024 {
            var length = socklen_t(name.count)
            guard getsockopt(descriptor, controlProtocol, interfaceNameOption,
                             &name, &length) == 0 else { continue }
            if String(cString: name).hasPrefix("utun") { return descriptor }
        }
        return nil
    }

    func usePlatformAutoDetectControl() -> Bool { false }

    func autoDetectControl(_ fd: Int32) throws {
        // usePlatformAutoDetectControl 为 false 时内核不会调用；留空实现满足协议
    }

    func startDefaultInterfaceMonitor(_ listener: (any ClashInterfaceUpdateListenerProtocol)?) throws {
        guard let listener else { return }
        interfaceListener = listener
        startPathMonitorIfNeeded()
        // 同步发布当前物理路径（参照工程 publishInitialPath）：
        // 内核注册监视的当下就要有默认接口，不能等 NWPathMonitor 异步回调
        if let snapshot = currentSnapshot(), snapshot.isReady {
            publish(snapshot, to: listener)
            appendLog("interface monitor initial publish \(snapshot.interfaceName) index=\(snapshot.interfaceIndex)")
        } else {
            appendLog("interface monitor started without ready path yet")
        }
    }

    func closeDefaultInterfaceMonitor(_ listener: (any ClashInterfaceUpdateListenerProtocol)?) throws {
        interfaceListener = nil
    }

    func getInterfaces() throws -> any ClashNetworkInterfaceIteratorProtocol {
        let snapshot = currentSnapshot()
        pathLock.lock()
        let own = ownTunnelAddresses
        pathLock.unlock()
        let records = PhysicalInterfaceInventory.build(
            raw: PhysicalInterfaceInventory.enumerate(),
            available: snapshot?.availableInterfaces ?? [],
            pathIsExpensive: snapshot?.expensive ?? false,
            defaultInterfaceIndex: snapshot?.interfaceIndex ?? 0,
            ownTunnelAddresses: own)
        appendLog("getInterfaces -> \(records.count) interfaces")
        return InterfaceIterator(records)
    }

    func underNetworkExtension() -> Bool { true }

    // MARK: 物理路径

    private func startPathMonitorIfNeeded() {
        // 检查-创建-赋值同一把锁内，防并发双创建泄漏
        pathLock.lock()
        guard pathMonitor == nil else { pathLock.unlock(); return }
        let monitor = ApplePhysicalPathMonitor(logHandler: { [weak self] line in
            self?.appendLog(line)
        })
        pathMonitor = monitor
        pathLock.unlock()
        monitor.updateHandler = { [weak self] snapshot in
            guard let self else { return }
            self.pathLock.lock()
            self.pathSnapshot = snapshot
            self.pathLock.unlock()
            if snapshot.isReady, let listener = self.interfaceListener {
                self.publish(snapshot, to: listener)
            }
        }
        monitor.start(queue: pathQueue)
    }

    private func currentSnapshot() -> PhysicalPathSnapshot? {
        pathLock.lock()
        defer { pathLock.unlock() }
        return pathSnapshot
    }

    private func waitForPhysicalPath(timeout: TimeInterval) -> PhysicalPathSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let snapshot = currentSnapshot(), snapshot.isReady { return snapshot }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return currentSnapshot()?.isReady == true ? currentSnapshot() : nil
    }

    private func publish(_ snapshot: PhysicalPathSnapshot,
                         to listener: any ClashInterfaceUpdateListenerProtocol) {
        if coreSetupDone {
            let identity = NetworkIdentity(snapshot)
            ClashSetNetworkIdentity(identity.kind, identity.routers, "", "", "")
        }
        listener.updateDefaultInterface(
            snapshot.interfaceName,
            interfaceIndex: Int32(bitPattern: snapshot.interfaceIndex),
            isExpensive: snapshot.expensive,
            isConstrained: snapshot.constrained,
            supportsIPv4: snapshot.supportsIPv4,
            supportsIPv6: snapshot.supportsIPv6)
    }

    // MARK: 辅助

    private static func maskPrefixLength(_ mask: String) -> Int {
        mask.split(separator: ".").compactMap { UInt8($0) }
            .reduce(0) { $0 + $1.nonzeroBitCount }
    }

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

    // MARK: 启动日志（内存 + 落盘扩展容器 startup.log）

    private var startupLogURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("startup.log")
    }

    /// 不再每次启动清空：上次崩溃/被杀前的日志尾巴要留下来定位。
    /// 仅在文件过大时轮转截断。
    private func rotateStartupLogIfNeeded() {
        logLock.lock()
        defer { logLock.unlock() }
        let size = (try? FileManager.default.attributesOfItem(atPath: startupLogURL.path)[.size]
            as? NSNumber)?.intValue ?? 0
        if size > 512 * 1024 {
            try? logFileHandle?.close()
            logFileHandle = nil
            try? "".write(to: startupLogURL, atomically: true, encoding: .utf8)
        }
    }

    /// 惰性打开追加句柄（init 阶段 appendLog 也能落盘）
    private func ensureLogFileHandleLocked() {
        guard logFileHandle == nil else { return }
        if !FileManager.default.fileExists(atPath: startupLogURL.path) {
            _ = FileManager.default.createFile(atPath: startupLogURL.path, contents: nil)
        }
        logFileHandle = try? FileHandle(forWritingTo: startupLogURL)
        _ = try? logFileHandle?.seekToEnd()
    }

    private static let logStampFormatter = ISO8601DateFormatter()

    func appendLog(_ line: String) {
        logLock.lock()
        // formatter 复用（在锁内用，线程安全）；单行截断防刷屏撑爆
        let stamp = Self.logStampFormatter.string(from: Date())
        let entry = "[\(stamp)] \(String(line.prefix(2048)))"
        logLines.append(entry)
        if logLines.count > 1000 { logLines.removeFirst(logLines.count - 1000) }
        ensureLogFileHandleLocked()
        if let data = (entry + "\n").data(using: .utf8) {
            // 不再每行 fsync：内核日志回调同步进这里，fsync 慢时会反压
            // 内核 goroutine；关键节点（启动失败/停止）再 syncLog()
            try? logFileHandle?.write(contentsOf: data)
        }
        logLock.unlock()
    }

    func syncLog() {
        logLock.lock()
        try? logFileHandle?.synchronize()
        logLock.unlock()
    }

    func startupLogText() -> String {
        logLock.lock()
        let memory = logLines.joined(separator: "\n")
        logLock.unlock()
        if !memory.isEmpty { return memory }
        return (try? String(contentsOf: startupLogURL, encoding: .utf8)) ?? ""
    }
}

// MARK: - CoreError 透传（reason 进 userInfo，主 App disconnect error 能看到真实原因）

extension ExtensionCore.CoreError: CustomNSError {
    static var errorDomain: String { "me.zzuu.zzuu-proxy.tunnel" }

    var errorCode: Int {
        switch self {
        case .noConfiguration: return 0
        case .serviceUnavailable: return 1
        case .coreRefused: return 2
        }
    }

    var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: errorDescription ?? "未知错误"]
    }
}

/// getInterfaces 真实枚举迭代器（数据来自 Adapter 的 PhysicalInterfaceInventory）
final class InterfaceIterator: NSObject, ClashNetworkInterfaceIteratorProtocol {
    private var remaining: ArraySlice<PhysicalInterfaceInventory.Record>
    private let count: Int32

    init(_ records: [PhysicalInterfaceInventory.Record]) {
        remaining = records[...]
        count = Int32(clamping: records.count)
    }

    func len() -> Int32 { count }
    func hasNext() -> Bool { !remaining.isEmpty }

    func next() -> ClashNetworkInterface? {
        guard let record = remaining.popFirst() else { return nil }
        let interface = ClashNetworkInterface()
        interface.name = record.name
        interface.index = Int32(bitPattern: record.index)
        interface.mtu = record.mtu
        interface.flags = record.flags.rawValue
        interface.type = record.type.rawValue
        interface.metered = record.metered
        interface.addresses = StringIterator(record.addresses)
        return interface
    }

    final class StringIterator: NSObject, ClashStringIteratorProtocol {
        private var remaining: ArraySlice<String>
        private let count: Int32

        init(_ values: [String]) {
            remaining = values[...]
            count = Int32(clamping: values.count)
        }

        func len() -> Int32 { count }
        func hasNext() -> Bool { !remaining.isEmpty }
        func next() -> String { remaining.popFirst() ?? "" }
    }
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

/// 扩展内并发测速：width 个 worker 线程逐个直调 ClashURLTest（内核固定 5 秒超时、
/// 失败返回 -1），结果按下标存好，主 App 经 urltestSweepRead 轮询读取。
/// 形态对齐参照 Clash-Client 的 ClashURLTestSweep（其 iOS 主 App 亦不并发发
/// 多条 provider 消息测速）。新 sweep 启动即作废旧的；stop 后 worker 不再取新探针。
final class URLTestSweep: @unchecked Sendable {
    private let lock = NSLock()
    private var sweepID: UInt64 = 0
    private var probes: [(name: String, url: String)] = []
    private var delays: [Int?] = []
    private var elapsedMs: [Int?] = []
    private var next = 0
    private var workers = 0
    private var stopped = true

    func start(probes: [(name: String, url: String)], width: Int) -> UInt64 {
        lock.lock()
        sweepID &+= 1
        let id = sweepID
        self.probes = probes
        delays = Array(repeating: nil, count: probes.count)
        elapsedMs = Array(repeating: nil, count: probes.count)
        next = 0
        stopped = false
        let count = min(max(width, 1), 10, probes.count)
        workers = count
        lock.unlock()
        for _ in 0..<count {
            let thread = Thread { [weak self] in self?.work(id) }
            thread.name = "zzuu.urltest.sweep"
            thread.start()
        }
        return id
    }

    func read(_ id: UInt64) -> [String: Any]? {
        lock.lock()
        defer { lock.unlock() }
        guard id == sweepID else { return nil }
        return [
            "sweep": NSNumber(value: id),
            "done": stopped || workers == 0,
            "stopped": stopped,
            "delays": delays.map { $0.map { NSNumber(value: $0) as Any } ?? NSNull() },
            "elapsedMs": elapsedMs.map { $0.map { NSNumber(value: $0) as Any } ?? NSNull() },
        ]
    }

    func stop(_ id: UInt64?) {
        lock.lock()
        if id == nil || id == sweepID { stopped = true }
        lock.unlock()
    }

    private func work(_ id: UInt64) {
        while true {
            lock.lock()
            guard id == sweepID, !stopped, next < probes.count else {
                if id == sweepID { workers -= 1 }
                lock.unlock()
                return
            }
            let index = next
            next += 1
            let probe = probes[index]
            lock.unlock()
            let began = Date()
            let delay = ClashURLTest(probe.name, probe.url)
            let elapsed = Int(Date().timeIntervalSince(began) * 1000)
            lock.lock()
            if id == sweepID {
                delays[index] = Int(delay)
                elapsedMs[index] = elapsed
            }
            lock.unlock()
        }
    }
}


/// completionHandler 只回调一次的闸门（正常回复与看门狗竞速）
final class ReplyGate: @unchecked Sendable {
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
