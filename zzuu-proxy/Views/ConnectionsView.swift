import SwiftUI

/// 单条活跃连接（内核 /connections 一条记录的规范化形态）
struct ConnectionInfo: Identifiable, Equatable {
    let id: String
    var host: String
    var destinationIP: String
    var destinationPort: String
    var network: String
    var type: String
    var sourceIP: String = ""
    var sourcePort: String = ""
    var sniffHost: String = ""
    var dnsMode: String = ""
    var chains: [String]
    var rule: String
    var rulePayload: String
    var upload: Int64
    var download: Int64
    var start: Date?

    var target: String {
        let name = host.isEmpty ? destinationIP : host
        return destinationPort.isEmpty ? name : "\(name):\(destinationPort)"
    }

    /// 请求聚合键：域名优先（嗅探域名次之），没有域名用目标 IP
    var requestKey: String {
        if !host.isEmpty { return host }
        if !sniffHost.isEmpty { return sniffHost }
        return destinationIP
    }
}

/// 请求视图一条：同一目标域名在本次打开页面期间的累计观测。
/// 连接数=观测到的不同连接 id 数，流量=每条连接见过的最大值求和，
/// 全部来自 /connections 快照累积，不编造未观测到的数据。
struct RequestAggregate: Identifiable {
    var host: String
    var connectionIDs: Set<String> = []
    var activeCount = 0
    var upload: Int64 = 0
    var download: Int64 = 0
    var chains: [String] = []
    var rule = ""
    var rulePayload = ""
    var ports: Set<String> = []
    var networks: Set<String> = []
    var firstSeen = Date()
    var lastSeen = Date()
    var id: String { host }
}

/// 连接详情页：首页速率卡「连接 N」点进来。「连接/请求/DNS」三分段
/// （学 FlClash 实时观测分开看的思路）：连接=内核活跃连接明细；
/// 请求=按目标域名聚合的累计观测；DNS=内核日志里的 DNS 记录 +
/// 当前连接的域名→目标 IP 映射。数据走 REST /connections + provider
/// 日志命令，每 1.5 秒刷新（DNS 日志每约 6 秒拉一次），可暂停，
/// 离开页面自动停（.task 随视图消失取消）。查不到如实空状态。
struct ConnectionsView: View {
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed

    enum Segment: String, CaseIterable, Identifiable {
        case connections = "连接"
        case requests = "请求"
        case dns = "DNS"
        var id: String { rawValue }
    }

    @State private var segment: Segment = .connections
    @State private var items: [ConnectionInfo] = []
    @State private var totalUp: Int64 = 0
    @State private var totalDown: Int64 = 0
    @State private var loaded = false
    @State private var search = ""
    @State private var now = Date()
    @State private var paused = false
    /// 请求聚合：host -> 累计；perConnectionMax 防同一连接重复计数
    @State private var aggregates: [String: RequestAggregate] = [:]
    @State private var perConnectionMax: [String: (host: String, up: Int64, down: Int64)] = [:]
    /// DNS 日志行（内核日志过滤）与拉取状态
    @State private var dnsLogLines: [String] = []
    @State private var dnsLogLoaded = false
    @State private var dnsLogFailed = false
    @State private var tick = 0

    private var filtered: [ConnectionInfo] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.host.lowercased().contains(q)
                || $0.destinationIP.contains(q)
                || $0.chains.joined(separator: " ").lowercased().contains(q)
        }
    }

    private var sortedAggregates: [RequestAggregate] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return aggregates.values
            .filter { q.isEmpty || $0.host.lowercased().contains(q) }
            .sorted { $0.upload + $0.download > $1.upload + $1.download }
    }

    /// 当前连接的域名→目标 IP 映射（来自连接数据，非 DNS 查询记录）
    private var domainMappings: [(host: String, ip: String, fakeIP: Bool)] {
        var seen: [String: (ip: String, fakeIP: Bool)] = [:]
        for item in items where !item.host.isEmpty && !item.destinationIP.isEmpty {
            if seen[item.host] == nil {
                seen[item.host] = (item.destinationIP,
                                   Self.isFakeIP(item.destinationIP)
                                       || item.dnsMode == "fake-ip")
            }
        }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return seen
            .filter { q.isEmpty || $0.key.lowercased().contains(q) }
            .map { (host: $0.key, ip: $0.value.ip, fakeIP: $0.value.fakeIP) }
            .sorted { $0.host < $1.host }
    }

    private var filteredDNSLines: [String] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return dnsLogLines }
        return dnsLogLines.filter { $0.lowercased().contains(q) }
    }

    /// fake-ip 段 198.18.0.0/15
    private static func isFakeIP(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 198 && (parts[1] == 18 || parts[1] == 19)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                EditorialHeader(section: "CONNECTIONS", title: "连接详情",
                                subtitle: headerSubtitle)
                segmentBar
                summaryCard
                searchField
                segmentContent
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 96)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .pageBackground()
        .navigationTitle("连接详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            while !Task.isCancelled {
                if !paused {
                    await refresh()
                    // DNS 日志拉取克制：只在 DNS 分段、每 4 个 tick（约 6 秒）
                    if segment == .dns, tick % 4 == 0 {
                        await refreshDNSLogs()
                    }
                    tick += 1
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        .onChange(of: segment) { _, newSegment in
            // 切到 DNS 立即拉一次日志，不等下一个 6 秒周期
            if newSegment == .dns, !paused {
                Task { await refreshDNSLogs() }
            }
        }
    }

    private var headerSubtitle: String {
        if paused { return "已暂停刷新 · 数据停在暂停时刻" }
        switch segment {
        case .connections: return "实时连接 · 每 1.5 秒刷新"
        case .requests: return "按域名聚合 · 本次打开页面以来累计观测"
        case .dns: return "内核日志 DNS 记录 + 当前域名映射"
        }
    }

    // MARK: - 分段 + 暂停

    private var segmentBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(Segment.allCases) { option in
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                            segment = option
                        }
                    } label: {
                        Text(option.rawValue)
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .foregroundStyle(segment == option
                                             ? Theme.onActive(scheme, seed)
                                             : Theme.foreground(scheme))
                            .background(segment == option
                                        ? Theme.activeFill(scheme, seed) : Color.clear,
                                        in: Capsule())
                    }
                    .buttonStyle(PaperPressButtonStyle())
                }
            }
            .padding(4)
            .background(Theme.card(scheme), in: Capsule())
            .overlay(Capsule().stroke(Theme.hairline(scheme), lineWidth: 0.8))

            Button {
                paused.toggle()
                if !paused {
                    Task {
                        await refresh()
                        if segment == .dns { await refreshDNSLogs() }
                    }
                }
            } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(paused ? Theme.onActive(scheme, seed)
                                            : Theme.foreground(scheme))
                    .frame(width: 46, height: 46)
                    .background(paused ? Theme.activeFill(scheme, seed)
                                       : Theme.card(scheme),
                                in: Circle())
                    .overlay(Circle().stroke(Theme.hairline(scheme), lineWidth: 0.8))
            }
            .buttonStyle(PaperPressButtonStyle(scale: 0.92))
            .accessibilityLabel(paused ? "继续刷新" : "暂停刷新")
        }
    }

    @ViewBuilder
    private var segmentContent: some View {
        switch segment {
        case .connections: connectionsContent
        case .requests: requestsContent
        case .dns: dnsContent
        }
    }

    // MARK: - 连接分段

    @ViewBuilder
    private var connectionsContent: some View {
        if !loaded, tunnel.isConnected {
            ConnectionListSkeleton(rows: 4)
        } else if filtered.isEmpty {
            emptyState(icon: "point.3.connected.trianglepath.dotted",
                       text: connectionsEmptyText)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(filtered) { item in
                    ConnectionRow(info: item, now: now, seed: seed) {
                        close(item)
                    }
                    .equatable()
                }
            }
        }
    }

    private var connectionsEmptyText: String {
        if !tunnel.isConnected { return "未连接\n连接后这里显示每条实时连接" }
        if !search.isEmpty { return "没有匹配「\(search)」的连接" }
        return loaded ? "当前没有活跃连接" : "正在读取连接…"
    }

    // MARK: - 请求分段

    @ViewBuilder
    private var requestsContent: some View {
        if sortedAggregates.isEmpty {
            emptyState(icon: "arrow.up.arrow.down.circle",
                       text: requestsEmptyText)
        } else {
            LazyVStack(spacing: 8) {
                ForEach(sortedAggregates) { aggregate in
                    RequestRow(aggregate: aggregate, now: now)
                }
            }
            Text("请求数与流量为本次打开本页期间从内核连接快照累积观测；关掉页面即清零，不代表历史总量。")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText(scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var requestsEmptyText: String {
        if !tunnel.isConnected { return "未连接\n连接后这里按域名聚合请求" }
        if !search.isEmpty { return "没有匹配「\(search)」的请求" }
        return "暂未观测到请求\n打开任意 App 产生流量后这里会出现"
    }

    // MARK: - DNS 分段

    @ViewBuilder
    private var dnsContent: some View {
        if !tunnel.isConnected {
            emptyState(icon: "network",
                       text: "未连接\n连接后这里显示内核 DNS 记录")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                dnsLogSection
                mappingSection
            }
        }
    }

    @ViewBuilder
    private var dnsLogSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonoLabel(text: "Kernel DNS Log / 内核日志 DNS 记录")
            if !dnsLogLoaded {
                PaperCard(radius: 16, padding: 12) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取内核日志…")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText(scheme))
                    }
                }
            } else if filteredDNSLines.isEmpty {
                PaperCard(radius: 16, padding: 12) {
                    Text(dnsLogEmptyText)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(Array(filteredDNSLines.enumerated()), id: \.offset) { _, line in
                        PaperCard(radius: 16, padding: 12) {
                            Text(verbatim: line)
                                .font(.caption.monospaced())
                                .foregroundStyle(Theme.foreground(scheme))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private var dnsLogEmptyText: String {
        if dnsLogFailed {
            return "内核日志读取失败（provider 通道无回包），暂时拿不到 DNS 记录；日志页可看通道诊断。"
        }
        if !search.isEmpty { return "没有匹配「\(search)」的 DNS 记录" }
        return "内核最近日志里暂无 DNS 记录。fake-ip 模式与 info 日志等级通常不逐条记录解析；在设置里把日志等级调到 debug 后断开重连，能看到更多内核日志。"
    }

    @ViewBuilder
    private var mappingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonoLabel(text: "Domain Mapping / 当前连接域名映射")
            if domainMappings.isEmpty {
                PaperCard(radius: 16, padding: 12) {
                    Text("当前连接里暂无带域名的目标")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(domainMappings, id: \.host) { mapping in
                        HStack(spacing: 8) {
                            Text(verbatim: mapping.host)
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(Theme.foreground(scheme))
                                .lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 4)
                            if mapping.fakeIP {
                                Text("fake-ip")
                                    .font(.caption2.monospaced().weight(.bold))
                                    .foregroundStyle(Theme.brandAccent(scheme, seed))
                            }
                            Text(verbatim: mapping.ip)
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(Theme.secondaryText(scheme))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        Rectangle().fill(Theme.hairline(scheme))
                            .frame(height: 0.8).padding(.leading, 14)
                    }
                }
                .background(Theme.card(scheme),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Theme.hairline(scheme), lineWidth: 0.8))
                Text("映射来自当前连接的目标地址，不是 DNS 查询历史；标 fake-ip 的是内核分配的虚拟 IP，真实解析在代理节点侧完成。")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText(scheme))
            }
        }
    }

    // MARK: - 汇总卡 / 搜索 / 空状态

    private var summaryCard: some View {
        PaperCard(padding: 14) {
            HStack(spacing: 0) {
                summaryColumn(label: "连接 TOTAL",
                              value: loaded ? String(items.count) : "—")
                summaryColumn(label: "累计上传 UP",
                              value: Format.bytes(totalUp))
                summaryColumn(label: "累计下载 DOWN",
                              value: Format.bytes(totalDown))
                Button("关闭全部") {
                    Task {
                        _ = await tunnel.closeAllConnections()
                        await refresh()
                    }
                }
                .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                .disabled(items.isEmpty)
                .opacity(items.isEmpty ? 0.4 : 1)
            }
        }
    }

    private func summaryColumn(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 9).monospaced()).tracking(0.5)
                .foregroundStyle(Theme.secondaryText(scheme))
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(verbatim: value)
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(Theme.foreground(scheme))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline).foregroundStyle(Theme.secondaryText(scheme))
            TextField(searchPlaceholder, text: $search)
                .font(.subheadline)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.secondaryText(scheme))
                }
                .buttonStyle(PaperPressButtonStyle(scale: 0.90))
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
        .background(Theme.secondaryFill(scheme),
                    in: RoundedRectangle(cornerRadius: 21, style: .continuous))
    }

    private var searchPlaceholder: String {
        switch segment {
        case .connections: return "搜索域名 / IP / 节点"
        case .requests: return "搜索域名"
        case .dns: return "搜索 DNS 记录 / 域名"
        }
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title2).foregroundStyle(Theme.secondaryText(scheme))
            Text(text)
                .font(.subheadline).foregroundStyle(Theme.secondaryText(scheme))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: - 数据刷新

    private func refresh() async {
        guard tunnel.isConnected else {
            items = []
            loaded = true
            return
        }
        if let result = await tunnel.fetchConnectionsDetail() {
            items = result.items
            totalUp = result.totalUp
            totalDown = result.totalDown
            accumulateRequests(result.items)
        }
        now = Date()
        loaded = true
    }

    /// 请求聚合累积：新连接 id 计一次请求，流量取每条连接见过的最大值，
    /// 活跃数按当前快照重算；域名数封顶防长开页面内存涨。
    private func accumulateRequests(_ snapshot: [ConnectionInfo]) {
        let stamp = Date()
        var activeByHost: [String: Int] = [:]
        for item in snapshot {
            let key = item.requestKey
            guard !key.isEmpty else { continue }
            activeByHost[key, default: 0] += 1
            var aggregate = aggregates[key] ?? RequestAggregate(host: key,
                                                                firstSeen: stamp)
            aggregate.connectionIDs.insert(item.id)
            aggregate.lastSeen = stamp
            if !item.chains.isEmpty { aggregate.chains = item.chains }
            if !item.rule.isEmpty {
                aggregate.rule = item.rule
                aggregate.rulePayload = item.rulePayload
            }
            if !item.destinationPort.isEmpty {
                aggregate.ports.insert(item.destinationPort)
            }
            if !item.network.isEmpty { aggregate.networks.insert(item.network) }
            // 流量增量：只加这条连接比上次见过最大值多出的部分
            let previous = perConnectionMax[item.id]
            let upDelta = max(0, item.upload - (previous?.up ?? 0))
            let downDelta = max(0, item.download - (previous?.down ?? 0))
            aggregate.upload += upDelta
            aggregate.download += downDelta
            perConnectionMax[item.id] = (key, max(item.upload, previous?.up ?? 0),
                                         max(item.download, previous?.down ?? 0))
            aggregates[key] = aggregate
        }
        for key in aggregates.keys {
            aggregates[key]?.activeCount = activeByHost[key] ?? 0
        }
        // 封顶：域名超 300 个时丢最久没活跃的（其连接最大值记录一并清）
        if aggregates.count > 300 {
            let stale = aggregates.values
                .sorted { $0.lastSeen < $1.lastSeen }
                .prefix(aggregates.count - 300)
            for aggregate in stale {
                aggregates.removeValue(forKey: aggregate.host)
                for id in aggregate.connectionIDs {
                    perConnectionMax.removeValue(forKey: id)
                }
            }
        }
    }

    private func refreshDNSLogs() async {
        guard tunnel.isConnected else {
            dnsLogLines = []
            dnsLogLoaded = true
            return
        }
        if let lines = await tunnel.fetchKernelLogLines() {
            // 只留 DNS 相关行，最近的在前，封顶 100 条
            dnsLogLines = Array(lines
                .filter { $0.lowercased().contains("dns") }
                .suffix(100)
                .reversed())
            dnsLogFailed = false
        } else {
            dnsLogFailed = true
        }
        dnsLogLoaded = true
    }

    private func close(_ item: ConnectionInfo) {
        items.removeAll { $0.id == item.id }
        Task {
            _ = await tunnel.closeConnection(id: item.id)
            await refresh()
        }
    }
}

// MARK: - 请求行

private struct RequestRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    let aggregate: RequestAggregate
    let now: Date

    var body: some View {
        PaperCard(radius: 16, padding: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: aggregate.host)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.foreground(scheme))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if aggregate.activeCount > 0 {
                        Circle().fill(Theme.brandAccent(scheme, seed))
                            .frame(width: 7, height: 7)
                        Text(verbatim: "活跃 \(aggregate.activeCount)")
                            .font(.caption2.monospaced().weight(.bold))
                            .foregroundStyle(Theme.brandAccent(scheme, seed))
                    } else {
                        Text("已结束")
                            .font(.caption2.monospaced())
                            .foregroundStyle(Theme.secondaryText(scheme))
                    }
                }
                if !aggregate.chains.isEmpty {
                    Label {
                        Text(verbatim: aggregate.chains.joined(separator: " › "))
                            .lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "arrow.triangle.branch")
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText(scheme))
                }
                HStack(spacing: 10) {
                    Text(verbatim: "请求 \(aggregate.connectionIDs.count) 次")
                    Text(verbatim: "↑ \(Format.bytes(aggregate.upload))")
                    Text(verbatim: "↓ \(Format.bytes(aggregate.download))")
                    if !aggregate.ports.isEmpty {
                        Text(verbatim: ":\(aggregate.ports.sorted().joined(separator: "/"))")
                            .lineLimit(1)
                    }
                    if !aggregate.networks.isEmpty {
                        Text(verbatim: aggregate.networks
                            .map { $0.uppercased() }.sorted().joined(separator: "/"))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.secondaryText(scheme))
                if !aggregate.rule.isEmpty {
                    Text(verbatim: aggregate.rulePayload.isEmpty
                         ? "RULE \(aggregate.rule)"
                         : "RULE \(aggregate.rule) · \(aggregate.rulePayload)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

// MARK: - 连接行

private struct ConnectionRow: View, Equatable {
    @Environment(\.colorScheme) private var scheme
    let info: ConnectionInfo
    let now: Date
    var seed: AccentSeed = .redOrange
    let onClose: () -> Void

    static func == (lhs: ConnectionRow, rhs: ConnectionRow) -> Bool {
        lhs.info == rhs.info && lhs.seed == rhs.seed
            && Int(lhs.now.timeIntervalSince1970) == Int(rhs.now.timeIntervalSince1970)
    }

    var body: some View {
        PaperCard(radius: 16, padding: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: info.target)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.foreground(scheme))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(verbatim: info.network.uppercased())
                        .font(.caption2.monospaced().weight(.bold))
                        .foregroundStyle(Theme.brandAccent(scheme, seed))
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle")
                            .font(.body).foregroundStyle(Theme.secondaryText(scheme))
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PaperPressButtonStyle(scale: 0.90))
                    .accessibilityLabel("关闭这条连接")
                }
                if !info.chains.isEmpty {
                    Label {
                        Text(verbatim: info.chains.joined(separator: " › "))
                            .lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "arrow.triangle.branch")
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText(scheme))
                }
                HStack(spacing: 10) {
                    Text(verbatim: "↑ \(Format.bytes(info.upload))")
                    Text(verbatim: "↓ \(Format.bytes(info.download))")
                    if let start = info.start {
                        Text(verbatim: durationText(from: start))
                    }
                    if !info.type.isEmpty {
                        Text(verbatim: info.type)
                            .lineLimit(1)
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.secondaryText(scheme))
                if !info.rule.isEmpty {
                    Text(verbatim: ruleText)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    private var ruleText: String {
        info.rulePayload.isEmpty
            ? "RULE \(info.rule)"
            : "RULE \(info.rule) · \(info.rulePayload)"
    }

    private func durationText(from start: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds) 秒" }
        if seconds < 3600 { return "\(seconds / 60) 分 \(seconds % 60) 秒" }
        return "\(seconds / 3600) 时 \((seconds % 3600) / 60) 分"
    }
}
