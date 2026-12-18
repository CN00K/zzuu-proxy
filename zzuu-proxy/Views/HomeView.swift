import SwiftUI
import NetworkExtension

/// 首页（定版预览）：粉彩面板（状态气泡+当前节点+延迟+黑胶囊连接按钮）、
/// 速率卡、模式三胶囊、订阅卡。点当前节点区弹半屏快速切换。
struct HomeView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var tunnel: TunnelManager
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.colorScheme) private var scheme
    @State private var busy = false
    @State private var showQuickSwitch = false
    @State private var refreshing = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    EditorialHeader(section: "HOME", number: "01", title: "首页")
                    pastelPanel
                    rateCard
                    modeSection
                    if let profile = store.selected { profileCard(profile) }
                    if let error = tunnel.lastError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .pageBackground()
            .navigationBarHidden(true)
            .sheet(isPresented: $showQuickSwitch) {
                QuickSwitchSheet()
                    .environmentObject(store)
                    .environmentObject(tunnel)
                    .environmentObject(settingsStore)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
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

    private var pastelPanel: some View {
        ZStack(alignment: .topLeading) {
            Pastel.gradient
            GridPaper()
            // 点阵地球：小尺寸靠右上裁切，只作装饰不压文字
            DotMatrixGlobe()
                .frame(width: 150, height: 150)
                .offset(x: 205, y: -48)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(tunnel.isConnected ? Color.green : Theme.accentRed)
                            .frame(width: 8, height: 8)
                        Text(statusTitle).font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.85), in: Capsule())
                    if tunnel.isConnected, let since = tunnel.connectedSince {
                        Text("UPTIME \(uptimeText(since))")
                            .font(.caption2.monospaced())
                            .tracking(1)
                            .foregroundStyle(Theme.ink.opacity(0.6))
                    }
                    Spacer()
                }
                .foregroundStyle(Theme.ink)

                // 当前节点区：点按/长按快速切换
                Button {
                    showQuickSwitch = true
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if store.selected != nil {
                                FlagView(nodeName: currentNodeName, width: 30)
                            }
                            Text(currentNodeName)
                                .font(.system(size: 30, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)
                                .truncationMode(.tail)
                            Image(systemName: "arrow.up.right")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(Theme.accentRed)
                        }
                        Text(nodeSubtitle)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Theme.ink.opacity(0.7))
                    }
                    .foregroundStyle(Theme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: true))
                .disabled(busy || store.selected == nil)
            }
            .padding(18)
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

    // MARK: - 速率卡

    private var rateCard: some View {
        PaperCard {
            HStack(spacing: 0) {
                rateColumn(label: "上传 UP", icon: "arrow.up",
                           value: Format.rate(tunnel.traffic.uploadRate))
                dividerV
                rateColumn(label: "下载 DOWN", icon: "arrow.down",
                           value: Format.rate(tunnel.traffic.downloadRate))
                dividerV
                rateColumn(label: "连接 CONN", icon: "point.3.connected.trianglepath.dotted",
                           value: "\(tunnel.traffic.connections)")
            }
        }
    }

    private var dividerV: some View {
        Rectangle().fill(Theme.hairline(scheme))
            .frame(width: 0.8, height: 44)
            .padding(.horizontal, 12)
    }

    private func rateColumn(label: String, icon: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption2.monospaced())
                .tracking(1)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accentRed)
                Text(value)
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(Theme.foreground(scheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 模式

    private var modeSection: some View {
        HStack(spacing: 8) {
            ForEach(ProxyMode.allCases) { mode in
                Button(mode.title) {
                    Task { await tunnel.setMode(mode) }
                }
                .buttonStyle(PaperCapsuleButtonStyle(
                    primary: tunnel.mode == mode, large: true, fillWidth: true))
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - 当前订阅卡（余量/到期/刷新）

    private func profileCard(_ profile: Subscription) -> some View {
        PaperCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(profile.name).font(.headline)
                        .foregroundStyle(Theme.foreground(scheme))
                    Circle().fill(Theme.accentRed).frame(width: 7, height: 7)
                    Spacer()
                    if profile.urlString != nil {
                        Button {
                            Task { await refresh(profile) }
                        } label: {
                            if refreshing {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .foregroundStyle(Theme.foreground(scheme))
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(refreshing)
                    }
                }
                if profile.kind == .manual {
                    Text("手动节点 \(store.manualNodes.count) 个")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if profile.total > 0 {
                    Text("剩余 \(Format.bytes(profile.remainingBytes)) / \(Format.bytes(profile.total))")
                        .font(.subheadline.monospacedDigit())
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.grouped(scheme))
                            Capsule()
                                .fill(Theme.accentRed)
                                .frame(width: geo.size.width * usedFraction(profile))
                        }
                    }
                    .frame(height: 5)
                    HStack {
                        Text("已用 \(Format.bytes(profile.usedBytes))")
                        Spacer()
                        if let expire = profile.expireDate {
                            Text("到期 \(Format.date(expire))")
                        }
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("已用 \(Format.bytes(profile.usedBytes))")
                        Spacer()
                        if let expire = profile.expireDate {
                            Text("到期 \(Format.date(expire))")
                        }
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func usedFraction(_ profile: Subscription) -> Double {
        guard profile.total > 0 else { return 0 }
        return min(max(Double(profile.usedBytes) / Double(profile.total), 0), 1)
    }

    private func refresh(_ profile: Subscription) async {
        refreshing = true
        defer { refreshing = false }
        do {
            try await store.refresh(profile)
            if tunnel.isConnected, let updated = store.selected {
                _ = await tunnel.reload(subscription: updated, settings: settingsStore.settings,
                                        selections: store.savedSelections(profileID: updated.id))
            }
        } catch {
            tunnel.lastError = "刷新失败：\(error.localizedDescription)"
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
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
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
                        VStack(spacing: 0) {
                            ForEach(filteredMembers(group), id: \.self) { member in
                                NodeRow(name: member,
                                        type: effective.snapshot.nodes[member]?.type,
                                        delay: effective.snapshot.nodes[member]?.delay,
                                        selected: group.now == member) {
                                    guard group.isSelectable else { return }
                                    if let profile = store.selected {
                                        store.selectNode(profileID: profile.id,
                                                         group: group.name, node: member)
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
                } else {
                    Text(store.selected == nil ? "先添加订阅" : "暂无节点").foregroundStyle(.secondary)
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
                                Label("测速 \(progress.done)/\(progress.total) · 取消", systemImage: "xmark")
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
