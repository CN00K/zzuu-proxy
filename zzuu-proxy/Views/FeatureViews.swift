import SwiftUI

// MARK: - 通用设置行

struct SettingRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    let icon: String
    let title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.foreground(scheme))
                .frame(width: 32, height: 32)
                .background(Theme.grouped(scheme),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.foreground(scheme))
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText(scheme))
                }
            }
        }
    }
}

struct SettingsSection<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(text: label)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card(scheme),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Theme.hairline(scheme), lineWidth: 0.8))
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.04), radius: 8, y: 2)
        }
    }
}

struct RowDivider: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    var body: some View {
        Rectangle().fill(Theme.hairline(scheme))
            .frame(height: 0.8)
            .padding(.leading, 60)
    }
}

// MARK: - 自定义规则

struct CustomRulesView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var tunnel: TunnelManager
    @EnvironmentObject private var store: SubscriptionStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @State private var editing: CustomRule?
    @State private var isNew = false
    @State private var sorting = false
    @State private var reloadTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                EditorialHeader(section: "RULES", title: "自定义规则",
                                subtitle: "注入配置 rules 最前面，优先于订阅规则；顺序即匹配优先级")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 4, trailing: 20))
            }
            Section {
                if settingsStore.settings.customRules.isEmpty {
                    Text("还没有自定义规则")
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .listRowBackground(Theme.card(scheme))
                } else {
                    ForEach(settingsStore.settings.customRules) { rule in
                        ruleRow(rule)
                            .listRowBackground(Theme.card(scheme))
                            .listRowSeparatorTint(Theme.hairline(scheme))
                    }
                    // 长按拖拽排序（或点「拖拽排序」出把手）；顺序影响匹配，
                    // 保存后连接中自动热重载（防抖合并连续拖动）
                    .onMove { source, destination in
                        settingsStore.settings.customRules
                            .move(fromOffsets: source, toOffset: destination)
                        scheduleReload()
                    }
                }
            } header: {
                HStack {
                    MonoLabel(text: "Rules / 规则（靠前优先）")
                    Spacer()
                    if settingsStore.settings.customRules.count > 1 {
                        Button(sorting ? "完成" : "拖拽排序") {
                            withAnimation { sorting.toggle() }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.brandAccent(scheme, seed))
                    }
                }
            } footer: {
                Text("长按规则可直接拖拽排序。改完在下次连接生效；连接中保存会自动热重载。")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText(scheme))
            }
            Section {
                Button {
                    editing = CustomRule()
                    isNew = true
                } label: {
                    Label("添加规则", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: true))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 96, trailing: 20))
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(sorting ? .active : .inactive))
        .pageBackground()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { rule in
            RuleEditSheet(rule: rule, policies: policies) { saved in
                if isNew {
                    settingsStore.settings.customRules.append(saved)
                } else if let idx = settingsStore.settings.customRules
                    .firstIndex(where: { $0.id == saved.id }) {
                    settingsStore.settings.customRules[idx] = saved
                }
                editing = nil
                Task { await reloadIfConnected() }
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(Theme.background(scheme))
        }
    }

    private var policies: [String] {
        var list = ["DIRECT", "REJECT"]
        list += tunnel.proxies.groups.map(\.name).filter { $0 != "GLOBAL" }
        return list
    }

    private func ruleRow(_ rule: CustomRule) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.ruleLine)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(rule.enabled ? Theme.foreground(scheme) : Theme.secondaryText(scheme))
                    .lineLimit(2)
                Text(rule.enabled ? "已启用" : "已停用")
                    .font(.caption2).foregroundStyle(Theme.secondaryText(scheme))
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { newValue in
                    if let idx = settingsStore.settings.customRules
                        .firstIndex(where: { $0.id == rule.id }) {
                        settingsStore.settings.customRules[idx].enabled = newValue
                    }
                    Task { await reloadIfConnected() }
                }))
                .labelsHidden()
                .tint(Theme.controlTint(scheme, seed))
            Menu {
                Button { editing = rule; isNew = false } label: {
                    Label("编辑", systemImage: "pencil")
                }
                Button { move(rule, by: -1) } label: {
                    Label("上移", systemImage: "arrow.up")
                }
                Button { move(rule, by: 1) } label: {
                    Label("下移", systemImage: "arrow.down")
                }
                Button(role: .destructive) {
                    settingsStore.settings.customRules.removeAll(where: { $0.id == rule.id })
                    Task { await reloadIfConnected() }
                } label: { Label("删除", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(Theme.secondaryText(scheme))
            }
        }
        .padding(.vertical, 4)
    }

    private func move(_ rule: CustomRule, by offset: Int) {
        var rules = settingsStore.settings.customRules
        guard let idx = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        let target = idx + offset
        guard rules.indices.contains(target) else { return }
        rules.swapAt(idx, target)
        settingsStore.settings.customRules = rules
        scheduleReload()
    }

    /// 拖拽/移动后防抖热重载：连续调整只在停手 0.8 秒后下发一次
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await reloadIfConnected()
        }
    }

    private func reloadIfConnected() async {
        guard tunnel.isConnected, let profile = store.selected else { return }
        _ = await tunnel.reload(subscription: profile, settings: settingsStore.settings)
    }
}

struct RuleEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var rule: CustomRule
    let policies: [String]
    var onSave: (CustomRule) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("类型") {
                    Picker("类型", selection: $rule.type) {
                        ForEach(CustomRule.types, id: \.self) { Text($0).tag($0) }
                    }
                }
                if rule.type != "MATCH" {
                    Section("匹配值") {
                        TextField(placeholder, text: $rule.value)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    }
                }
                Section("策略") {
                    Picker("策略", selection: $rule.policy) {
                        ForEach(policies, id: \.self) { Text($0).tag($0) }
                        if !policies.contains(rule.policy) {
                            Text(rule.policy).tag(rule.policy)
                        }
                    }
                    TextField("或手填策略名（代理组名）", text: $rule.policy)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Toggle("启用", isOn: $rule.enabled)
                    if rule.type.hasPrefix("IP-CIDR") || rule.type == "GEOIP" {
                        Toggle("no-resolve（不解析域名）", isOn: $rule.noResolve)
                    }
                }
                Section("预览") {
                    Text(rule.ruleLine).font(.body.monospaced())
                }
            }
            .navigationTitle("规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(rule) }
                        .disabled(rule.type != "MATCH" && rule.value.isEmpty)
                }
            }
        }
    }

    private var placeholder: String {
        switch rule.type {
        case "DOMAIN": return "example.com"
        case "DOMAIN-SUFFIX": return "google.com"
        case "DOMAIN-KEYWORD": return "youtube"
        case "IP-CIDR": return "192.168.0.0/16"
        case "GEOIP", "GEOSITE": return "CN"
        case "PROCESS-NAME": return "WeChat"
        case "DST-PORT", "SRC-PORT": return "443"
        default: return "匹配值"
        }
    }
}

// MARK: - 订阅模板覆写

struct TemplateView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var tunnel: TunnelManager
    @EnvironmentObject private var store: SubscriptionStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @State private var draft = ""
    @State private var errorText: String?
    @State private var saved = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                EditorialHeader(section: "TEMPLATE", title: "订阅模板覆写",
                                subtitle: "模板顶层键覆盖订阅同名键；托管键（模式/端口/隧道）不可覆写")
                switchSection
                SettingsSection(label: "YAML / 模板文本") {
                    VStack(alignment: .leading, spacing: 12) {
                        TextEditor(text: $draft)
                            .font(.caption.monospaced())
                            .frame(minHeight: 220)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .background(Theme.grouped(scheme),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        if let errorText {
                            Text(errorText).font(.footnote).foregroundStyle(.red)
                        }
                        if saved {
                            Text("已保存").font(.footnote).foregroundStyle(.green)
                        }
                        HStack(spacing: 8) {
                            Button("保存模板") { save() }
                                .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: false))
                            Button("填入示例") { draft = Self.example }
                                .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                            Button("清空") { draft = "" }
                                .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                        }
                    }
                    .padding(16)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
        .pageBackground()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { draft = settingsStore.settings.templateYAML }
    }

    private var switchSection: some View {
        SettingsSection(label: "Switches / 常用开关") {
            VStack(spacing: 0) {
                HStack {
                    SettingRow(icon: "network", title: "DNS 模式")
                    Spacer()
                    Picker("DNS 模式", selection: $settingsStore.settings.dnsMode) {
                        Text("fake-ip").tag("fake-ip")
                        Text("redir-host").tag("redir-host")
                        Text("不覆写").tag("off")
                    }
                    .pickerStyle(.menu)
                    .tint(Theme.controlTint(scheme, seed))
                }
                .padding(16)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    SettingRow(icon: "list.bullet", title: "fake-ip 过滤",
                               subtitle: "每行一个域名，走真实 IP 解析")
                    TextEditor(text: $settingsStore.settings.fakeIPFilter)
                        .font(.caption.monospaced())
                        .frame(minHeight: 64)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(Theme.grouped(scheme),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(16)
                RowDivider()
                toggleRow(icon: "eye", title: "域名嗅探 sniffer",
                          isOn: $settingsStore.settings.sniffer)
                RowDivider()
                toggleRow(icon: "globe", title: "IPv6", isOn: $settingsStore.settings.ipv6)
                RowDivider()
                toggleRow(icon: "bolt", title: "TCP 并发", isOn: $settingsStore.settings.tcpConcurrent)
                RowDivider()
                toggleRow(icon: "timer", title: "统一延迟", isOn: $settingsStore.settings.unifiedDelay)
            }
        }
    }

    private func toggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            SettingRow(icon: icon, title: title)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Theme.controlTint(scheme, seed))
        }
        .padding(16)
    }

    private func save() {
        if let error = ConfigOverride.validateTemplate(draft) {
            errorText = error
            saved = false
            return
        }
        errorText = nil
        settingsStore.settings.templateYAML = draft
        saved = true
        Task {
            if tunnel.isConnected, let profile = store.selected {
                _ = await tunnel.reload(subscription: profile, settings: settingsStore.settings)
            }
        }
    }

    static let example = """
    # 示例：覆写 DNS 与嗅探，订阅同名键被替换
    dns:
      enable: true
      enhanced-mode: fake-ip
      fake-ip-range: 198.18.0.1/16
      nameserver: [223.5.5.5, 8.8.8.8]
    sniffer:
      enable: true
      sniff:
        TLS: {ports: [443, 8443]}
    """
}

// MARK: - 局域网共享代理

struct LanShareView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @State private var portText = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                EditorialHeader(section: "LAN SHARE", title: "局域网共享代理",
                                subtitle: "同 Wi-Fi 设备可经本机走代理")
                SettingsSection(label: "Share / 共享") {
                    VStack(spacing: 0) {
                        HStack {
                            SettingRow(icon: "wifi.router", title: "开启共享")
                            Spacer()
                            Toggle("", isOn: $settingsStore.settings.lanEnabled)
                                .labelsHidden()
                                .tint(Theme.controlTint(scheme, seed))
                        }
                        .padding(16)
                        RowDivider()
                        HStack {
                            SettingRow(icon: "number", title: "端口")
                            Spacer()
                            TextField("7980", text: $portText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .font(.body.monospacedDigit())
                                .frame(width: 90)
                                .onSubmit { commitPort() }
                        }
                        .padding(16)
                    }
                }
                PaperCard {
                    VStack(alignment: .leading, spacing: 10) {
                        MonoLabel(text: "Address / 其他设备这样填")
                        if let ip = LocalNetwork.lanIPv4() {
                            Text(verbatim: "\(ip):\(settingsStore.settings.lanPort)")
                                .font(.title3.weight(.bold).monospacedDigit())
                                .textSelection(.enabled)
                        } else {
                            Text("没拿到局域网 IP，确认已连 Wi-Fi")
                                .foregroundStyle(Theme.secondaryText(scheme))
                        }
                        Text("HTTP 代理与 SOCKS5 同一个混合端口。其他设备 Wi-Fi 设置里把代理服务器填上面地址、端口填 \(String(settingsStore.settings.lanPort))，无需账号密码。")
                            .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                        Text(tunnel.isConnected
                             ? "隧道运行中，共享已随连接生效（改开关/端口后重连生效）"
                             : "先连接隧道，共享才会开始监听")
                            .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
        .pageBackground()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { portText = "\(settingsStore.settings.lanPort)" }
        .onDisappear { commitPort() }
    }

    private func commitPort() {
        if let port = Int(portText), (1...65535).contains(port) {
            settingsStore.settings.lanPort = port
        }
        portText = "\(settingsStore.settings.lanPort)"
    }
}

// MARK: - 节点检测（解锁）

struct UnlockCheckView: View {
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @State private var results: [UnlockResult] = UnlockChecker.services
        .map { UnlockResult(service: $0, state: .unknown) }
    @State private var checking = false
    @State private var ipQuality = IPQualityReport()

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                EditorialHeader(section: "UNLOCK", title: "节点检测",
                                subtitle: tunnel.isConnected
                                    ? "当前节点：\(tunnel.proxies.globalNow ?? "—")"
                                    : "先连接隧道，再检测当前出口")
                ipQualityCard
                VStack(spacing: 0) {
                    ForEach(results) { result in
                        HStack(spacing: 12) {
                            SettingRow(icon: "play.rectangle", title: result.service)
                            Spacer()
                            if result.state == .checking {
                                ProgressView()
                            } else {
                                Text(result.stateText)
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(color(for: result.state))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        RowDivider()
                    }
                }
                .background(Theme.card(scheme),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Theme.hairline(scheme), lineWidth: 0.8))
                Button {
                    Task { await run() }
                } label: {
                    Label(checking ? "检测中…" : "开始检测", systemImage: "checkmark.shield")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: true))
                .disabled(checking || !tunnel.isConnected)
                Text("经当前隧道出口探测；IP 质量为免费接口粗检，拿不准的显示未知，不编造结果")
                    .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 96)
        }
        .pageBackground()
        .navigationBarTitleDisplayMode(.inline)
    }

    private func color(for state: UnlockResult.State) -> Color {
        switch state {
        case .unlocked: return .green
        case .blocked: return .red
        default: return Theme.secondaryText(scheme)
        }
    }

    private func run() async {
        checking = true
        results = UnlockChecker.services.map { UnlockResult(service: $0, state: .checking) }
        ipQuality = IPQualityReport(state: .checking)
        async let unlock = UnlockChecker.checkAll()
        async let quality = IPQualityChecker.check()
        results = await unlock
        ipQuality = await quality
        checking = false
    }

    // MARK: - 出口 IP 质量卡

    private var ipQualityCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(text: "IP Quality / 出口 IP 质量（粗检）")
            PaperCard {
                VStack(alignment: .leading, spacing: 8) {
                    switch ipQuality.state {
                    case .idle:
                        Text(tunnel.isConnected
                             ? "点下方「开始检测」一并查出口 IP 类型与代理判定"
                             : "未连接，连接后可查出口 IP 质量")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText(scheme))
                    case .checking:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在查询出口 IP…")
                                .font(.subheadline)
                                .foregroundStyle(Theme.secondaryText(scheme))
                        }
                    case .failed(let reason):
                        Label(reason, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.red)
                    case .done:
                        qualityRow("出口 IP", ipQuality.ip)
                        qualityRow("地区", ipQuality.place)
                        qualityRow("运营商", [ipQuality.org, ipQuality.asn]
                            .compactMap { $0 }.joined(separator: " · "))
                        qualityRow("IP 类型", ipQuality.ipType,
                                   note: ipQuality.ipTypeBasis)
                        qualityRow("代理判定", ipQuality.proxyVerdict,
                                   note: ipQuality.proxyNote)
                        if let checkedAt = ipQuality.checkedAt {
                            Text("检测于 \(checkedAt.formatted(date: .omitted, time: .standard)) · 来源 ipapi.co + proxycheck.io 免费接口")
                                .font(.caption2)
                                .foregroundStyle(Theme.secondaryText(scheme))
                        }
                    }
                }
            }
        }
    }

    private func qualityRow(_ label: String, _ value: String?,
                            note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText(scheme))
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: (value?.isEmpty == false) ? value! : "未知")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle((value?.isEmpty == false)
                                     ? Theme.foreground(scheme)
                                     : Theme.secondaryText(scheme))
                    .textSelection(.enabled)
                if let note, !note.isEmpty {
                    Text(note).font(.caption2)
                        .foregroundStyle(Theme.secondaryText(scheme))
                }
            }
            Spacer(minLength: 0)
        }
    }
}
