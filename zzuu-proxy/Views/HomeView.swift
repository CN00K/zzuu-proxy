import SwiftUI
import NetworkExtension

/// 首页（定版预览）：粉彩面板（状态气泡+当前节点+延迟+黑胶囊连接按钮）、
/// 速率卡、模式三胶囊、订阅卡。点当前节点区弹半屏快速切换。
struct HomeView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var tunnel: TunnelManager
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var updateChecker: UpdateChecker
    @EnvironmentObject private var announcements: AnnouncementService
    @Environment(\.colorScheme) private var scheme
    @Environment(\.pageActive) private var pageActive
    @State private var busy = false
    @State private var showQuickSwitch = false
    @State private var refreshing = false
    @State private var refreshNote: String?
    @State private var refreshSpin = false
    @AppStorage("homeCardStyle") private var homeCardStyleRaw = HomeCardStyle.pastel.rawValue

    private var cardStyle: HomeCardStyle {
        HomeCardStyle(rawValue: homeCardStyleRaw) ?? .pastel
    }
    /// 卡内前景：极光夜幕浅深都深卡走纸白，其余跟随外观
    private var panelFG: Color {
        cardStyle.forcesLightForeground ? Theme.darkForeground : Theme.panelForeground(scheme)
    }
    private var panelAccent: Color {
        cardStyle.forcesLightForeground ? Theme.sage : Theme.brandAccent(scheme)
    }
    private func panelBubbleColor(strong: Bool = false) -> Color {
        cardStyle.forcesLightForeground
            ? Color.white.opacity(strong ? 0.22 : 0.14)
            : Theme.panelBubble(scheme, strong: strong)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    homeHeader.staggerIn(0)
                    // 公告弹窗优先，横幅在公告关闭后才显示，不打架
                    if announcements.pending == nil,
                       let update = updateChecker.available {
                        updateBanner(update)
                    }
                    pastelPanel.staggerIn(0.03)
                    rateCard.staggerIn(0.05)
                    exitIPRow
                    modeSection
                    if let profile = store.selected { profileCard(profile) }
                    if let error = tunnel.lastError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 156)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .pageBackground()
            .navigationBarHidden(true)
            .onAppear {
                tunnel.homeVisible = true
                if tunnel.isConnected { Task { await tunnel.refreshExitIP() } }
            }
            .onChange(of: tunnel.isConnected) { _, connected in
                if connected { Task { await tunnel.refreshExitIP() } }
            }
            .onChange(of: currentNodeName) { _, _ in
                if tunnel.isConnected { Task { await tunnel.refreshExitIP() } }
            }
            .onChange(of: tunnel.mode) { _, _ in
                if tunnel.isConnected { Task { await tunnel.refreshExitIP() } }
            }
            .onDisappear { tunnel.homeVisible = false }
            .onChange(of: pageActive) { _, active in
                // 保活页不消失，靠激活态门控轮询发布（非首页不刷速率/折线）
                tunnel.homeVisible = active
                if active, tunnel.isConnected { Task { await tunnel.refreshExitIP() } }
            }
            .sheet(isPresented: $showQuickSwitch) {
                QuickSwitchSheet()
                    .environmentObject(store)
                    .environmentObject(tunnel)
                    .environmentObject(settingsStore)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(Theme.background(scheme))
            }
            .overlay {
                if let announcement = announcements.pending {
                    ZStack {
                        Color.black.opacity(0.35)
                            .ignoresSafeArea()
                            .onTapGesture { announcements.dismissPending() }
                        AnnouncementCard(announcement: announcement) {
                            announcements.dismissPending()
                        }
                        .padding(.horizontal, 24)
                        .transition(.scale(scale: 0.94).combined(with: .opacity))
                    }
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.86),
                       value: announcements.pending?.id)
        }
    }


    /// 新版本横幅：点按跳 Release 页下载，右侧关闭后同一版本不再提示
    private func updateBanner(_ update: UpdateChecker.ReleaseInfo) -> some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.onActive(scheme)).frame(width: 7, height: 7)
            Link(destination: update.url) {
                HStack(spacing: 6) {
                    Text(verbatim: "有新版本 \(update.display)，点此下载")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.onActive(scheme))
                }
                .foregroundStyle(Theme.onActive(scheme))
                .contentShape(Rectangle())
            }
            Spacer(minLength: 4)
            Button {
                updateChecker.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.onActive(scheme).opacity(0.7))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PaperPressButtonStyle(scale: 0.90))
            .accessibilityLabel("关闭更新提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Theme.activeFill(scheme),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 页眉（对齐定版预览）

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.2.0"
        return "V\(v)"
    }

    private var homeHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("ZZUU-PROXY  /  HOME")
                    .font(.caption.monospaced()).tracking(2)
                    .foregroundStyle(Theme.foreground(scheme))
                Text("01")
                    .font(.title3.monospaced().weight(.bold))
                    .foregroundStyle(Theme.brandAccent(scheme))
                Spacer()
                Text(appVersion)
                    .font(.caption.monospaced()).tracking(1)
                    .foregroundStyle(Theme.secondaryText(scheme))
            }
            Rectangle().fill(Theme.foreground(scheme).opacity(0.85)).frame(height: 1)
            HStack(alignment: .bottom, spacing: 12) {
                Text("首页")
                    .font(.system(size: 37, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(Theme.foreground(scheme))
                VStack(alignment: .leading, spacing: 2) {
                    Text("PROXY CLIENT")
                    Text("HOME OVERVIEW")
                }
                .font(.caption2.monospaced()).tracking(1.5)
                .foregroundStyle(Theme.secondaryText(scheme))
                .padding(.bottom, 8)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 5) {
                        Circle().fill(tunnel.isConnected ? Theme.brandAccent(scheme) : Theme.secondaryText(scheme))
                            .frame(width: 6, height: 6)
                        Text(tunnel.isConnected ? "稳定运行中" : "未连接")
                            .font(.caption.weight(.semibold))
                    }
                    if tunnel.isConnected, let since = tunnel.connectedSince {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text("UPTIME \(uptimeText(since))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(Theme.secondaryText(scheme))
                        }
                    } else {
                        Text("UPTIME --:--:--")
                            .font(.caption2.monospaced())
                            .foregroundStyle(Theme.secondaryText(scheme))
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - 粉彩面板

    /// 展示快照：连接以内核为准，未连接用本地解析（当前节点照常显示）
    private var effective: (snapshot: ProxiesSnapshot,
                            endpoints: [String: LocalProxies.Endpoint], isLocal: Bool) {
        store.effectiveSnapshot(tunnel: tunnel)
    }

    private var currentNodeName: String {
        if let now = effective.snapshot.globalNow, !now.isEmpty { return now }
        let groups = effective.snapshot.groups
        if let group = groups.first(where: { $0.isSelectable }) ?? groups.first,
           !group.now.isEmpty {
            return group.now
        }
        return store.selected == nil ? "还没有配置" : "未连接"
    }

    private var currentDelay: Int? {
        effective.snapshot.nodes[currentNodeName]?.delay
    }


    private var regionCode: String? { RegionParser.code(forNodeName: currentNodeName) }
    private var regionLabel: String {
        let names = ["sg": "SINGAPORE", "hk": "HONG KONG", "tw": "TAIWAN", "jp": "JAPAN",
                     "us": "UNITED STATES", "kr": "KOREA", "gb": "UNITED KINGDOM",
                     "de": "GERMANY", "fr": "FRANCE", "ca": "CANADA", "au": "AUSTRALIA",
                     "cn": "CHINA", "in": "INDIA", "nl": "NETHERLANDS", "tr": "TURKEY",
                     "ru": "RUSSIA", "th": "THAILAND", "vn": "VIETNAM", "my": "MALAYSIA",
                     "id": "INDONESIA", "ph": "PHILIPPINES", "ae": "UAE", "br": "BRAZIL"]
        if let code = regionCode, let name = names[code] {
            return "\(name)  /  \(code.uppercased())-01"
        }
        return "ZZUU-PROXY  /  NODE"
    }
    private var regionShort: String {
        if let code = regionCode { return "\(code.uppercased()) NODE · LOW LATENCY" }
        return "ZZUU NODE · LOW LATENCY"
    }
    /// 地区代表坐标（经度, 纬度）：定位点与坐标小字共用，粗坐标不冒充城市精确值
    private var regionCoordinate: (lon: Double, lat: Double)? {
        let coords: [String: (Double, Double)] = [
            "sg": (104, 1), "hk": (114, 22), "tw": (121, 24), "jp": (138, 37),
            "us": (-98, 39), "kr": (127.5, 36.5), "gb": (-2, 54), "de": (10, 51),
            "fr": (2, 47), "ca": (-102, 57), "au": (134, -25), "cn": (105, 35),
            "in": (78, 21), "nl": (5, 52), "tr": (35, 39), "ru": (90, 60),
            "th": (101, 16), "vn": (108, 16), "my": (102, 4), "id": (118, -2),
            "ph": (122, 13), "ae": (54, 24), "br": (-52, -10),
        ]
        guard let code = regionCode, let pair = coords[code] else { return nil }
        return (lon: pair.0, lat: pair.1)
    }
    private var coordinateLabel: String {
        guard let coord = regionCoordinate else { return "ZZUU-PROXY\nNODE" }
        let latText = coord.lat >= 0 ? "\(Int(coord.lat))° N" : "\(Int(-coord.lat))° S"
        let lonText = coord.lon >= 0 ? "\(Int(coord.lon))° E" : "\(Int(-coord.lon))° W"
        return "\(latText)\n\(lonText)"
    }
    private var protocolLabel: String {
        if let type = effective.snapshot.nodes[currentNodeName]?.type, !type.isEmpty {
            return "\(type.uppercased()) · ENCRYPTED"
        }
        return "ENCRYPTED"
    }

    private var pastelPanel: some View {
        ZStack(alignment: .topLeading) {
            // 背景四档可选（粉彩/水墨地球/等高线/极光夜幕），静态缓存不随速率重绘
            HomeCardBackgroundView(style: cardStyle,
                                   regionLon: regionCoordinate?.lon,
                                   regionLat: regionCoordinate?.lat,
                                   scheme: scheme)
                .equatable()
                .drawingGroup()
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(tunnel.isConnected ? Color.green : panelAccent)
                            .frame(width: 8, height: 8)
                        Text(statusTitle).font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(panelBubbleColor(strong: true), in: Capsule())
                    Text(protocolLabel)
                        .font(.caption2.monospaced())
                        .tracking(0.5)
                        .foregroundStyle(panelFG.opacity(0.75))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(panelBubbleColor(), in: Capsule())
                    Spacer()
                }
                .foregroundStyle(panelFG)

                // 当前节点区：点按/长按快速切换
                Button {
                    showQuickSwitch = true
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 7) {
                            if store.selected != nil {
                                FlagView(nodeName: currentNodeName, width: 24)
                            }
                            Text(currentNodeName)
                                .font(.system(size: 27, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .truncationMode(.tail)
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(panelAccent)
                                .frame(width: 22, height: 22)
                                .background(panelBubbleColor(strong: true), in: Circle())
                        }
                        HStack(spacing: 5) {
                            Image(systemName: "cellularbars")
                                .font(.caption2)
                                .foregroundStyle(panelAccent)
                            Text(nodeSubtitle)
                                .font(.subheadline.monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundStyle(panelFG.opacity(0.85))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(panelBubbleColor(), in: Capsule())
                        }
                    }
                    .foregroundStyle(panelFG)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PaperPressButtonStyle())
                .onLongPressGesture {
                    showQuickSwitch = true
                }

                Button {
                    Task { await toggle() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "power")
                        Text(connectTitle)
                    }
                    .padding(.horizontal, 8)
                }
                .buttonStyle(PaperCapsuleButtonStyle(
                    primary: true, large: true,
                    fillOverride: cardStyle.forcesLightForeground ? Theme.paper : nil,
                    textOverride: cardStyle.forcesLightForeground ? Theme.ink : nil))
                .disabled(busy || store.selected == nil)
            }
            .padding(.horizontal, 18)
            .padding(.top, 36)
            .padding(.bottom, 34)
            // 四角微字（装饰，地区动态）
            VStack {
                HStack(alignment: .top) {
                    // 顶部只留一行地区标签，与状态/协议胶囊行错开不重叠
                    Text(regionLabel)
                    Spacer()
                    Text("+")
                }
                Spacer()
                HStack(alignment: .bottom) {
                    // 微标签放面板底部空白区（连接按钮下方），两态都不压
                    Text(regionShort)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 8) {
                        Text(coordinateLabel)
                            .multilineTextAlignment(.trailing)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(panelBubbleColor(),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text("+")
                    }
                }
            }
            .font(.caption2.monospaced())
            .tracking(1)
            .foregroundStyle(panelFG.opacity(0.65))
            .padding(14)
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 36, style: .continuous)
                .stroke(Theme.hairline(scheme), lineWidth: 0.8))
    }

    private var nodeSubtitle: String {
        let profile = store.selected?.name ?? "还没有配置"
        if let delay = currentDelay, delay > 0 {
            return "\(profile) · \(delay) ms"
        }
        return tunnel.isConnected ? profile : "\(profile) · 点节点可先选，连接后生效"
    }

    private func uptimeText(_ since: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(since))
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }

    private var connectTitle: String {
        if store.selected == nil { return "先添加订阅" }
        switch tunnel.status {
        case .connected: return "断开连接"
        case .connecting, .reasserting: return "连接中…"
        case .disconnecting: return "断开中…"
        default: return "连接"
        }
    }

    private var statusTitle: String {
        switch tunnel.status {
        case .connected: return "已连接"
        case .connecting, .reasserting: return "连接中…"
        case .disconnecting: return "断开中…"
        default: return "未连接"
        }
    }

    /// 出口 IP 行（速率卡下方，点按手动刷新；未连接不编造）
    private var exitIPRow: some View {
        Button {
            Task { await tunnel.refreshExitIP() }
        } label: {
            PaperCard(padding: 11) {
                HStack(spacing: 8) {
                    Text("EXIT IP").font(.caption2.monospaced()).tracking(1)
                        .foregroundStyle(Theme.secondaryText(scheme))
                    Text("出口 IP").font(.subheadline)
                        .foregroundStyle(Theme.foreground(scheme))
                    Spacer()
                    if tunnel.exitIPLoading {
                        ProgressView().controlSize(.small)
                    }
                    Text(verbatim: tunnel.isConnected
                         ? (tunnel.exitIPText ?? "查询中…")
                         : "未连接")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.foreground(scheme))
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Image(systemName: "arrow.clockwise")
                        .font(.caption).foregroundStyle(Theme.secondaryText(scheme))
                }
            }
        }
        .buttonStyle(PaperPressButtonStyle())
    }

    // MARK: - 速率卡

    private var rateCard: some View {
        PaperCard {
            HStack(spacing: 0) {
                rateColumn(label: "上传 UPLOAD", icon: "arrow.up",
                           value: Format.rate(tunnel.traffic.uploadRate),
                           history: tunnel.uploadHistory)
                dividerV
                rateColumn(label: "下载 DOWNLOAD", icon: "arrow.down",
                           value: Format.rate(tunnel.traffic.downloadRate),
                           history: tunnel.downloadHistory)
                dividerV
                NavigationLink {
                    ConnectionsView()
                        .environmentObject(tunnel)
                } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("连接 CONNECTIONS")
                        .font(.system(size: 9).monospaced())
                        .tracking(0.5)
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    HStack(spacing: 5) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.foreground(scheme))
                        Text("连接")
                            .font(.subheadline.weight(.semibold))
                        Text(verbatim: String(tunnel.traffic.connections))
                            .font(.title2.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(Theme.foreground(scheme))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    Text("ACTIVE ›")
                        .font(.caption2.monospaced()).tracking(1)
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .frame(height: 22, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                }
                .buttonStyle(PaperPressButtonStyle())
            }
        }
    }

    private var dividerV: some View {
        Rectangle().fill(Theme.hairline(scheme))
            .frame(width: 0.8, height: 64)
            .padding(.horizontal, 10)
    }

    private func rateColumn(label: String, icon: String, value: String,
                            history: [Int64]) -> some View {
        // 数字与单位拆开：数字大、单位小（对齐预览）
        let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
        return VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 9).monospaced())
                .tracking(0.5)
                .foregroundStyle(Theme.secondaryText(scheme))
                .lineLimit(1).minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.brandAccent(scheme))
                Text(parts.first ?? value)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .layoutPriority(1)
                if parts.count > 1 {
                    Text(parts[1])
                        .font(.caption.monospaced())
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(Theme.foreground(scheme))
            .lineLimit(1)
            Sparkline(values: history, scheme: scheme).equatable()
                .frame(height: 22)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 模式

    private var modeSection: some View {
        HStack(spacing: 4) {
            ForEach(ProxyMode.allCases) { mode in
                Button {
                    Task { await tunnel.setMode(mode) }
                } label: {
                    HStack(spacing: 6) {
                        Text(mode.title)
                        if mode == .rule {
                            Text("::").font(.caption.monospaced())
                        }
                    }
                    .font(.headline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .foregroundStyle(tunnel.mode == mode
                                     ? Theme.onActive(scheme)
                                     : Theme.foreground(scheme))
                    .background(tunnel.mode == mode
                                ? Theme.activeFill(scheme) : Color.clear,
                                in: Capsule())
                }
                .buttonStyle(PaperPressButtonStyle())
            }
        }
        .padding(4)
        .background(Theme.card(scheme), in: Capsule())
        .overlay(Capsule().stroke(Theme.hairline(scheme), lineWidth: 0.8))
    }

    // MARK: - 当前订阅卡（余量/到期/刷新）

    private func profileCard(_ profile: Subscription) -> some View {
        PaperCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Theme.activeFill(scheme))
                            .frame(width: 42, height: 42)
                        Text(String(profile.name.prefix(1)))
                            .font(.headline.weight(.bold))
                            .foregroundStyle(Theme.onActive(scheme))
                        Circle().fill(Theme.onActive(scheme))
                            .frame(width: 7, height: 7)
                            .offset(x: 15, y: 15)
                    }
                    Text(profile.name).font(.headline)
                        .foregroundStyle(Theme.foreground(scheme))
                    Circle().fill(Theme.brandAccent(scheme)).frame(width: 7, height: 7)
                    Spacer()
                    if profile.urlString != nil {
                        Button {
                            Task { await refresh(profile) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .foregroundStyle(Theme.foreground(scheme))
                                .rotationEffect(.degrees(refreshSpin ? 360 : 0))
                                .animation(refreshing
                                    ? .linear(duration: 0.8).repeatForever(autoreverses: false)
                                    : .default, value: refreshSpin)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PaperPressButtonStyle(scale: 0.90))
                        .disabled(refreshing)
                    }
                }
                if let refreshNote {
                    Text(refreshNote)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(refreshNote.hasPrefix("刷新失败") ? .red : Theme.secondaryText(scheme))
                }
                if profile.kind == .manual {
                    Text(verbatim: "手动节点 \(store.manualNodes.count) 个")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText(scheme))
                } else if profile.total > 0 {
                    Text("剩余 \(Format.bytes(profile.remainingBytes)) / \(Format.bytes(profile.total))")
                        .font(.subheadline.monospacedDigit())
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.grouped(scheme))
                            Capsule()
                                .fill(Theme.brandAccent(scheme))
                                .frame(width: geo.size.width * usedFraction(profile))
                        }
                    }
                    .frame(height: 6)
                    HStack {
                        Text("已用 \(Format.bytes(profile.usedBytes))")
                        Spacer()
                        if let expire = profile.expireDate {
                            Text("到期 \(Format.date(expire))")
                        }
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.secondaryText(scheme))
                } else {
                    HStack {
                        Text("已用 \(Format.bytes(profile.usedBytes))")
                        Spacer()
                        if let expire = profile.expireDate {
                            Text("到期 \(Format.date(expire))")
                        }
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.secondaryText(scheme))
                }
            }
        }
    }

    private func usedFraction(_ profile: Subscription) -> Double {
        guard profile.total > 0 else { return 0 }
        return min(max(Double(profile.usedBytes) / Double(profile.total), 0), 1)
    }

    private func refresh(_ profile: Subscription) async {
        guard !refreshing else { return }
        refreshing = true
        refreshSpin = true
        refreshNote = "正在更新订阅…"
        defer { refreshing = false; refreshSpin = false }
        do {
            try await store.refresh(profile)
            var note = "已更新 \(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short))"
            if let report = store.lastValidationReport, report.isolatedNodes > 0 {
                note += "，隔离 \(report.isolatedNodes) 个坏节点（详情见节点页/日志）"
            }
            if tunnel.isConnected, let updated = store.selected {
                let ok = await tunnel.reload(subscription: updated, settings: settingsStore.settings,
                                             selections: store.savedSelections(profileID: updated.id))
                if !ok { note += "（节点已更新，热切换未生效，断开重连后生效）" }
            }
            refreshNote = note
        } catch {
            refreshNote = "刷新失败：\(error.localizedDescription)"
        }
    }

    private func toggle() async {
        busy = true
        defer { busy = false }
        if tunnel.isConnected || tunnel.status == .connecting {
            tunnel.stop()
        } else if let profile = store.selected {
            await tunnel.start(subscription: profile, settings: settingsStore.settings,
                               selections: store.savedSelections(profileID: profile.id))
        }
    }
}

/// 迷你折线（真实速率历史采样）
struct Sparkline: View, Equatable {
    static func == (lhs: Sparkline, rhs: Sparkline) -> Bool {
        lhs.values == rhs.values && lhs.scheme == rhs.scheme
    }
    let values: [Int64]
    let scheme: ColorScheme
    var body: some View {
        Canvas { context, size in
            // 无流量：淡灰虚线基线，不画红橙实线冒充进度条
            if values.allSatisfy({ $0 <= 0 }) {
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: size.height - 3))
                baseline.addLine(to: CGPoint(x: size.width, y: size.height - 3))
                context.stroke(baseline,
                               with: .color(Theme.secondaryText(scheme).opacity(0.5)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                return
            }
            let data = values.count >= 2 ? values : [0, 0]
            let peak = max(data.max() ?? 1, 1)
            var path = Path()
            for (index, value) in data.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(data.count - 1)
                let y = size.height - 2 - (size.height - 6) * CGFloat(value) / CGFloat(peak)
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(Theme.brandAccent(scheme).opacity(0.85)), lineWidth: 1.4)
            var fill = path
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .color(Theme.brandAccent(scheme).opacity(0.10)))
        }
    }
}

// MARK: - 半屏快速切换节点

struct QuickSwitchSheet: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var tunnel: TunnelManager
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selectedGroupName: String?
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?

    private var effective: (snapshot: ProxiesSnapshot,
                            endpoints: [String: LocalProxies.Endpoint], isLocal: Bool) {
        store.effectiveSnapshot(tunnel: tunnel)
    }

    private var currentGroup: ProxyGroup? {
        let groups = effective.snapshot.groups
        if let name = selectedGroupName,
           let group = groups.first(where: { $0.name == name }) {
            return group
        }
        return groups.first(where: { $0.isSelectable }) ?? groups.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText(scheme))
                    TextField("搜索节点", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 42)
                .background(Theme.grouped(scheme),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(effective.snapshot.groups) { group in
                            Button(group.name) { selectedGroupName = group.name }
                                .buttonStyle(PaperCapsuleButtonStyle(
                                    primary: currentGroup?.name == group.name, large: false))
                                .lineLimit(1)
                        }
                    }
                }

                if let group = currentGroup {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filteredMembers(group), id: \.self) { member in
                                NodeRow(name: member,
                                        type: effective.snapshot.nodes[member]?.type,
                                        delay: effective.snapshot.nodes[member]?.delay,
                                        record: tunnel.delayRecords[member],
                                        selected: group.now == member) {
                                    guard group.isSelectable else { return }
                                    if let profile = store.selected {
                                        store.selectNode(profileID: profile.id,
                                                         group: group.name, node: member,
                                                         groups: effective.snapshot.groups)
                                    }
                                    Task {
                                        if tunnel.isConnected {
                                            await tunnel.select(group: group.name, node: member)
                                        }
                                        dismiss()
                                    }
                                }
                                Rectangle().fill(Theme.hairline(scheme))
                                    .frame(height: 0.8).padding(.leading, 54)
                            }
                        }
                        .background(Theme.card(scheme),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Theme.hairline(scheme), lineWidth: 0.8))
                    }
                } else if tunnel.isConnected, store.selected != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("正在从内核读取节点…")
                            .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                        NodeListSkeleton(rows: 4)
                        Spacer()
                    }
                } else {
                    Text(store.selected == nil ? "先添加订阅" : "暂无节点").foregroundStyle(Theme.secondaryText(scheme))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                HStack(spacing: 8) {
                    Button {
                        if testing {
                            testTask?.cancel()
                        } else if let group = currentGroup {
                            testTask = Task {
                                testing = true
                                await tunnel.testAll(names: group.members,
                                                     endpoints: effective.endpoints,
                                                     settings: settingsStore.settings)
                                testing = false
                            }
                        }
                    } label: {
                        if testing {
                            if let progress = tunnel.testProgress {
                                Label("测速 \(String(progress.done))/\(String(progress.total)) · 取消", systemImage: "xmark")
                            } else { ProgressView() }
                        } else { Label("全部测速", systemImage: "bolt") }
                    }
                    .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: false, fillWidth: true))
                    .disabled(currentGroup == nil)
                    Button("去节点页") {
                        dismiss()
                        NotificationCenter.default.post(name: .goNodesTab, object: nil)
                    }
                        .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false, fillWidth: true))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .pageBackground()
            .navigationTitle("切换节点")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func filteredMembers(_ group: ProxyGroup) -> [String] {
        guard !search.isEmpty else { return group.members }
        return group.members.filter { $0.localizedCaseInsensitiveContains(search) }
    }
}
