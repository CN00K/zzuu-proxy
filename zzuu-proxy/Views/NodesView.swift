import SwiftUI
import UniformTypeIdentifiers

/// 节点页（定版）：顶部小配置卡横滑（只名称+类型+生效标记），
/// 添加区（链接/扫码/手动节点/文件），分组 chips 紧贴，节点列表占满。
struct NodesView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var tunnel: TunnelManager
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed

    @State private var showAdd = false
    @State private var addTab = 0
    @State private var linkText = ""
    @State private var manualText = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var showScanner = false
    @State private var showFileImporter = false
    @State private var selectedGroupName: String?
    @State private var testingAll = false
    @State private var testNote: String?
    @State private var testTask: Task<Void, Never>?
    @State private var renameTarget: Subscription?
    @State private var renameText = ""
    @State private var editLinkTarget: Subscription?
    @State private var editLinkText = ""
    @State private var detailTarget: Subscription?
    @State private var renameNodeTarget: ManualNode?
    @State private var renameNodeText = ""

    /// 展示快照：连接以内核为准，未连接用本地解析（节点照常显示可选）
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
            VStack(spacing: 10) {
                EditorialHeader(section: "NODES", number: "02", title: "节点")
                    .padding(.horizontal, 20)
                    .staggerIn(0)
                configCards.staggerIn(0.03)
                if store.validationReportIsFresh, let report = store.lastValidationReport {
                    ValidationReportCard(report: report, collapsedLimit: 5) {
                        store.dismissValidationReport()
                    }
                    .padding(.horizontal, 20)
                }
                if showAdd { addArea.padding(.horizontal, 20) }
                if let errorText {
                    Text(errorText).font(.footnote).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                }
                if busy {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("正在下载订阅…")
                            .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                        NodeListSkeleton(rows: 4)
                    }
                    .padding(.horizontal, 20)
                    .frame(maxHeight: .infinity, alignment: .top)
                } else if store.isManualSelected {
                    manualNodeList
                } else {
                    groupChips.padding(.horizontal, 20)
                    nodeArea
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 96)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            .pageBackground()
            .navigationBarHidden(true)
            .animation(.spring(response: 0.32, dampingFraction: 0.88), value: store.selectedID)
            .sheet(isPresented: $showScanner) {
                QRScannerView { code in
                    showScanner = false
                    handleScanned(code)
                }
            }
            .fileImporter(isPresented: $showFileImporter,
                          allowedContentTypes: [.yamlProxyConfig, .text, .data]) { result in
                Task { await importFile(result) }
            }
            .alert("重命名配置", isPresented: Binding(
                get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
                TextField("名称", text: $renameText)
                Button("保存") {
                    if let target = renameTarget { store.rename(id: target.id, to: renameText) }
                    renameTarget = nil
                }
                Button("取消", role: .cancel) { renameTarget = nil }
            }
            .alert("编辑订阅链接", isPresented: Binding(
                get: { editLinkTarget != nil }, set: { if !$0 { editLinkTarget = nil } })) {
                TextField("链接", text: $editLinkText)
                Button("保存并更新") {
                    if let target = editLinkTarget {
                        Task { await editLink(target) }
                    }
                    editLinkTarget = nil
                }
                Button("取消", role: .cancel) { editLinkTarget = nil }
            }
            .alert("重命名节点", isPresented: Binding(
                get: { renameNodeTarget != nil }, set: { if !$0 { renameNodeTarget = nil } })) {
                TextField("名称", text: $renameNodeText)
                Button("保存") {
                    if let target = renameNodeTarget {
                        do { try store.renameManualNode(target, to: renameNodeText) }
                        catch { errorText = error.localizedDescription }
                        Task { await hotSwitchIfConnected() }
                    }
                    renameNodeTarget = nil
                }
                Button("取消", role: .cancel) { renameNodeTarget = nil }
            }
            .sheet(item: $detailTarget) { profile in
                ProfileDetailSheet(profile: profile)
                    .presentationDetents([.medium])
                    .presentationBackground(Theme.background(scheme))
            }
        }
    }

    // MARK: - 小配置卡横滑

    private var configCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(store.subscriptions) { profile in
                    configCard(profile)
                }
                if !store.manualNodes.isEmpty { manualCard }
                addCard
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
    }

    private func cardLabel(typeText: String, name: String, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if active {
                    Circle().fill(Theme.brandAccent(scheme, seed)).frame(width: 6, height: 6)
                }
                Text(typeText)
                    .font(.caption2.monospaced())
                    .tracking(1)
                    .foregroundStyle(active ? Theme.onActive(scheme, seed).opacity(0.65) : Theme.secondaryText(scheme))
            }
            Text(name)
                .font(.headline)
                .lineLimit(1)
                .foregroundStyle(active ? Theme.onActive(scheme, seed) : Theme.foreground(scheme))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minWidth: 104, alignment: .leading)
        .background(active ? Theme.activeFill(scheme, seed) : Theme.card(scheme),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Theme.hairline(scheme), lineWidth: 0.8))
    }

    private func configCard(_ profile: Subscription) -> some View {
        Button {
            Task { await switchProfile(profile) }
        } label: {
            cardLabel(typeText: profile.kind == .file ? "FILE / 文件" : "SUBSCRIPTION / 订阅",
                      name: profile.name, active: store.selectedID == profile.id)
        }
        .buttonStyle(PaperPressButtonStyle())
        // 长按拖拽排序：拖到另一张配置卡上松手即换位并持久化
        .draggable(profile.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let draggedID = UUID(uuidString: raw),
                  draggedID != profile.id else { return false }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                store.moveSubscription(id: draggedID, to: profile.id)
            }
            return true
        }
        .contextMenu {
            Button { detailTarget = profile } label: {
                Label("详情", systemImage: "info.circle")
            }
            Button {
                withAnimation { store.moveSubscription(id: profile.id, by: -1) }
            } label: { Label("左移", systemImage: "arrow.left") }
            Button {
                withAnimation { store.moveSubscription(id: profile.id, by: 1) }
            } label: { Label("右移", systemImage: "arrow.right") }
            if profile.urlString != nil {
                Button { Task { await refresh(profile) } } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                Button {
                    editLinkText = profile.urlString ?? ""
                    editLinkTarget = profile
                } label: { Label("编辑链接", systemImage: "link") }
                Menu {
                    autoUpdateButton(profile, title: "跟随全局", hours: nil)
                    autoUpdateButton(profile, title: "关闭", hours: 0)
                    autoUpdateButton(profile, title: "每 6 小时", hours: 6)
                    autoUpdateButton(profile, title: "每 12 小时", hours: 12)
                    autoUpdateButton(profile, title: "每天", hours: 24)
                } label: { Label("自动更新", systemImage: "clock.arrow.circlepath") }
            }
            Button {
                renameText = profile.name
                renameTarget = profile
            } label: { Label("重命名", systemImage: "pencil") }
            Button(role: .destructive) {
                store.delete(profile)
            } label: { Label("删除", systemImage: "trash") }
        }
    }

    private func autoUpdateButton(_ profile: Subscription, title: String, hours: Int?) -> some View {
        Button {
            store.setAutoUpdate(id: profile.id, hours: hours)
        } label: {
            if profile.autoUpdateHours == hours {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private var manualCard: some View {
        Button {
            Task { await switchProfile(store.manualProfile) }
        } label: {
            cardLabel(typeText: "MANUAL / 手动", name: "手动节点", active: store.isManualSelected)
        }
        .buttonStyle(PaperPressButtonStyle())
    }

    private var addCard: some View {
        Button {
            withAnimation { showAdd.toggle() }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "plus").font(.headline)
                Text("添加").font(.subheadline.weight(.medium))
            }
            .foregroundStyle(Theme.foreground(scheme))
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(minHeight: 58)
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(Theme.secondaryText(scheme).opacity(0.8)))
        }
        .buttonStyle(PaperPressButtonStyle())
    }

    // MARK: - 添加区

    private var addArea: some View {
        PaperCard(radius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("订阅链接") { addTab = 0 }
                        .buttonStyle(PaperCapsuleButtonStyle(primary: addTab == 0, large: false))
                    Button("手动节点") { addTab = 1 }
                        .buttonStyle(PaperCapsuleButtonStyle(primary: addTab == 1, large: false))
                    Spacer()
                    Button { showScanner = true } label: {
                        Label("扫码", systemImage: "qrcode.viewfinder")
                    }
                    .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                    Button { showFileImporter = true } label: {
                        Label("文件", systemImage: "folder")
                    }
                    .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                }
                .fixedSize(horizontal: true, vertical: false)
                }
                if addTab == 0 {
                    HStack(spacing: 8) {
                        TextField("粘贴 Clash 订阅链接", text: $linkText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.subheadline.monospaced())
                            .padding(.horizontal, 12)
                            .frame(minHeight: 42)
                            .background(Theme.grouped(scheme),
                                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        Button("添加") { Task { await importLink() } }
                            .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: false))
                            .disabled(busy || linkText.isEmpty)
                    }
                } else {
                    HStack(spacing: 8) {
                        TextField("粘贴节点链接或 WireGuard 配置（ss/vless/hy2/snell/wg/mierus 等）",
                                  text: $manualText, axis: .vertical)
                            .lineLimit(1...6)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())
                            .padding(.horizontal, 12)
                            .frame(minHeight: 42)
                            .background(Theme.grouped(scheme),
                                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        Button("添加") { addManual() }
                            .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: false))
                            .disabled(manualText.isEmpty)
                    }
                }
                if busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在下载订阅…").font(.footnote)
                            .foregroundStyle(Theme.secondaryText(scheme))
                    }
                }
            }
        }
    }

    // MARK: - 分组 chips + 测速

    private var groupChips: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if effective.snapshot.groups.isEmpty {
                        Text(store.selected == nil ? "先添加订阅" : "这个配置里没有节点")
                            .font(.subheadline).foregroundStyle(Theme.secondaryText(scheme))
                    }
                    ForEach(effective.snapshot.groups) { group in
                        Button(group.name) { selectedGroupName = group.name }
                            .buttonStyle(PaperCapsuleButtonStyle(
                                primary: currentGroup?.name == group.name, large: false))
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
            }
            Button {
                if testingAll {
                    testTask?.cancel()
                } else {
                    testTask = Task { await testCurrentGroup() }
                }
            } label: {
                if testingAll {
                    if let progress = tunnel.testProgress {
                        Label("测速 \(String(progress.done))/\(String(progress.total)) · 取消", systemImage: "xmark")
                    } else {
                        ProgressView()
                    }
                } else { Label("全部测速", systemImage: "bolt") }
            }
            .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: false))
            .disabled(currentGroup == nil)
        }
    }

    /// 连接中走内核 URLTest 真测速；未连接 TCP 连通测速；结果统一回填行上
    private func testCurrentGroup() async {
        guard let group = currentGroup else { return }
        testingAll = true
        defer { testingAll = false }
        errorText = nil
        await tunnel.testAll(names: group.members, endpoints: effective.endpoints,
                             settings: settingsStore.settings)
    }

    /// 只测未测 / 选最快（当前组）
    private func testActionRow(group: ProxyGroup) -> some View {
        HStack(spacing: 8) {
            Button {
                guard !testingAll else { return }
                testTask = Task {
                    testingAll = true
                    await tunnel.testAll(names: group.members,
                                         endpoints: effective.endpoints,
                                         settings: settingsStore.settings,
                                         onlyUntested: true)
                    testingAll = false
                }
            } label: { Label("只测未测", systemImage: "bolt.badge.clock") }
            .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
            .disabled(testingAll)
            Button { selectFastest(group: group) } label: {
                Label("选最快", systemImage: "hare")
            }
            .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
            Spacer()
        }
        .padding(.horizontal, 20)
    }

    /// 一键切当前组延迟最低；与当前差异低于阈值（30ms 与 10% 取大）不乱切防抖
    private func selectFastest(group: ProxyGroup) {
        let candidates = group.members.filter { !InfoNode.isInfo($0) }
            .compactMap { name -> (String, Int)? in
                guard let record = tunnel.delayRecords[name], record.ms > 0
                else { return nil }
                return (name, record.ms)
            }
        guard let fastest = candidates.min(by: { $0.1 < $1.1 }) else {
            testNote = "还没有测速结果，先全部测速"
            return
        }
        if fastest.0 == group.now {
            testNote = "当前已是最快（\(fastest.1) ms）"
            return
        }
        if let current = tunnel.delayRecords[group.now], current.ms > 0 {
            let threshold = max(30, current.ms / 10)
            if current.ms - fastest.1 < threshold {
                testNote = "当前 \(current.ms) ms 与最快 \(fastest.1) ms 差距小，未切换防抖"
                return
            }
        }
        selectNode(group: group, member: fastest.0)
        testNote = "已切到最快：\(fastest.0)（\(fastest.1) ms）"
    }

    // MARK: - 节点列表

    private var nodeArea: some View {
        Group {
            if let group = currentGroup {
                VStack(spacing: 8) {
                    testActionRow(group: group)
                    if let testNote {
                        Text(testNote).font(.footnote)
                            .foregroundStyle(Theme.secondaryText(scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                    }
                    Group {
                        Text(tunnel.isConnected
                             ? "已连接，全部测速走内核真实延迟"
                             : "未连接也能选节点，连接后生效；测速为 TCP 连通延迟")
                            .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(group.members, id: \.self) { member in
                                NodeRow(name: member,
                                        type: effective.snapshot.nodes[member]?.type,
                                        delay: effective.snapshot.nodes[member]?.delay,
                                        record: tunnel.delayRecords[member],
                                        selected: group.now == member) {
                                    selectNode(group: group, member: member)
                                }
                                Rectangle().fill(Theme.hairline(scheme))
                                    .frame(height: 0.8).padding(.leading, 54)
                            }
                        }
                        .background(Theme.card(scheme),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Theme.hairline(scheme), lineWidth: 0.8))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                    }
                    .refreshable {
                        if tunnel.isConnected { await tunnel.refreshProxies() }
                    }
                }
            } else if tunnel.isConnected, store.selected != nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text("正在从内核读取节点…（proxy-providers 拉取可能需要一点时间）")
                        .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                    NodeListSkeleton(rows: 5)
                    Spacer()
                }
                .padding(.horizontal, 20)
            } else if let profile = store.selected,
                      store.localResult(for: profile).providersOnly {
                emptyState("这个配置靠 proxy-providers 拉节点，连接后这里出节点")
            } else if store.selected == nil {
                emptyState("还没有配置，点上面「添加」导入订阅")
            } else {
                emptyState("这个配置里没有解析到节点，长按配置卡刷新试试")
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func selectNode(group: ProxyGroup, member: String) {
        guard group.isSelectable else {
            errorText = "「\(group.name)」是自动组，不能手动选节点"
            return
        }
        errorText = nil
        if let profile = store.selected {
            store.selectNode(profileID: profile.id, group: group.name, node: member,
                             groups: effective.snapshot.groups)
        }
        if tunnel.isConnected {
            Task { await tunnel.select(group: group.name, node: member) }
        }
    }

    private var manualNodeList: some View {
        VStack(spacing: 10) {
            HStack {
                MonoLabel(text: "Manual / 手动节点 \(store.manualNodes.count)")
                Spacer()
                Button {
                    if testingAll {
                        testTask?.cancel()
                    } else {
                        testTask = Task {
                            testingAll = true
                            await tunnel.testAll(
                                names: store.manualNodes.map(\.name),
                                endpoints: store.localResult(for: store.manualProfile).endpoints,
                                settings: settingsStore.settings)
                            testingAll = false
                        }
                    }
                } label: {
                    if testingAll {
                        if let progress = tunnel.testProgress {
                            Label("测速 \(String(progress.done))/\(String(progress.total)) · 取消", systemImage: "xmark")
                        } else { ProgressView() }
                    } else { Label("全部测速", systemImage: "bolt") }
                }
                .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: false))
                .disabled(store.manualNodes.isEmpty)
            }
            .padding(.horizontal, 20)

            if store.manualNodes.isEmpty {
                emptyState("还没有手动节点，点上面「添加」粘贴分享链接")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.manualNodes) { node in
                            NodeRow(name: node.name,
                                    type: effective.snapshot.nodes[node.name]?.type,
                                    delay: effective.snapshot.nodes[node.name]?.delay,
                                    record: tunnel.delayRecords[node.name],
                                    selected: effective.snapshot.groups
                                        .first(where: { $0.name == ManualConfig.groupName })?.now == node.name) {
                                store.selectNode(profileID: ManualConfig.profileID,
                                                 group: ManualConfig.groupName, node: node.name)
                                if tunnel.isConnected {
                                    Task {
                                        await tunnel.select(group: ManualConfig.groupName,
                                                            node: node.name)
                                    }
                                }
                            }
                            .contextMenu {
                                Button {
                                    renameNodeText = node.name
                                    renameNodeTarget = node
                                } label: { Label("重命名", systemImage: "pencil") }
                                Button(role: .destructive) {
                                    store.deleteManualNode(node)
                                    Task { await hotSwitchIfConnected() }
                                } label: { Label("删除", systemImage: "trash") }
                            }
                            Rectangle().fill(Theme.hairline(scheme))
                                .frame(height: 0.8).padding(.leading, 54)
                        }
                    }
                    .background(Theme.card(scheme),
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Theme.hairline(scheme), lineWidth: 0.8))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func emptyState(_ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.secondaryText(scheme))
            Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText(scheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 动作

    private func switchProfile(_ profile: Subscription) async {
        store.selectedID = profile.id
        selectedGroupName = nil
        await hotSwitchIfConnected()
    }

    private func hotSwitchIfConnected() async {
        guard tunnel.isConnected, let profile = store.selected else { return }
        let ok = await tunnel.reload(subscription: profile, settings: settingsStore.settings,
                                     selections: store.savedSelections(profileID: profile.id))
        store.refreshValidationReportFromDisk()
        errorText = ok ? nil
            : (tunnel.lastError ?? "热切换失败，断开重连后新配置生效")
    }

    private func importLink() async {
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            try await store.importFromURL(linkText)
            linkText = ""
            showAdd = false
            await hotSwitchIfConnected()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func addManual() {
        errorText = nil
        do {
            let node = try store.addManualNode(link: manualText)
            manualText = ""
            showAdd = false
            // 未知参数等解析警告明示，不静默丢
            if !node.warnings.isEmpty {
                errorText = "节点已添加，但有警告：" + node.warnings.joined(separator: "；")
            }
            Task { await hotSwitchIfConnected() }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func handleScanned(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            linkText = trimmed
            addTab = 0
            Task { await importLink() }
        } else {
            manualText = trimmed
            addTab = 1
            addManual()
        }
    }

    private func refresh(_ profile: Subscription) async {
        errorText = nil
        do {
            try await store.refresh(profile)
            if store.selectedID == profile.id { await hotSwitchIfConnected() }
        } catch {
            errorText = "刷新失败：\(error.localizedDescription)"
        }
    }

    private func editLink(_ profile: Subscription) async {
        errorText = nil
        do {
            try await store.editLink(profile, newURL: editLinkText)
            await hotSwitchIfConnected()
        } catch {
            errorText = "编辑链接失败：\(error.localizedDescription)"
        }
    }

    private func importFile(_ result: Result<URL, Error>) async {
        errorText = nil
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let yaml = try String(contentsOf: url, encoding: .utf8)
            try store.importFromFile(name: url.deletingPathExtension().lastPathComponent, yaml: yaml)
            showAdd = false
            await hotSwitchIfConnected()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// 配置详情（长按卡片）：流量/到期在这里看
struct ProfileDetailSheet: View {
    let profile: Subscription
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            EditorialHeader(section: "PROFILE", title: profile.name)
            PaperCard {
                VStack(alignment: .leading, spacing: 10) {
                    detailRow("类型", profile.kind == .file ? "本地文件" : "订阅")
                    if profile.total > 0 {
                        detailRow("剩余流量", "\(Format.bytes(profile.remainingBytes)) / \(Format.bytes(profile.total))")
                    }
                    detailRow("已用流量", Format.bytes(profile.usedBytes))
                    if let expire = profile.expireDate {
                        detailRow("到期", Format.date(expire))
                    }
                    detailRow("更新时间", Format.date(profile.updatedAt))
                    if let url = profile.urlString {
                        detailRow("链接", url)
                    }
                }
            }
            Spacer()
        }
        .padding(20)
        .pageBackground()
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.secondaryText(scheme))
            Spacer()
            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.foreground(scheme))
                .multilineTextAlignment(.trailing)
        }
    }
}

extension UTType {
    static var yamlProxyConfig: UTType { UTType(filenameExtension: "yaml") ?? .text }
}
