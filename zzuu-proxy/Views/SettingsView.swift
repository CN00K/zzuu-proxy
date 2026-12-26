import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var updateChecker: UpdateChecker
    @EnvironmentObject private var announcements: AnnouncementService
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("homeCardStyle") private var homeCardStyleRaw = HomeCardStyle.pastel.rawValue
    @AppStorage("accentSeed") private var accentSeedRaw = AccentSeed.redOrange.rawValue
    @State private var notifyMessage: String?
    @State private var updateNote: String?
    @State private var checkingUpdate = false
    @State private var showAnnouncement = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    EditorialHeader(section: "SETTINGS", number: "03", title: "设置").staggerIn(0)
                    proxySection.staggerIn(0.03)
                    kernelSection
                    delaySection
                    subscriptionSection
                    backupSection
                    appearanceSection
                    aboutSection
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 96)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .pageBackground()
            .navigationBarHidden(true)
            .sheet(isPresented: $showAnnouncement) {
                if let announcement = announcements.current {
                    AnnouncementCard(announcement: announcement,
                                     dismissText: "关闭") {
                        showAnnouncement = false
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .pageBackground()
                    .presentationDetents([.medium, .large])
                    .presentationBackground(Theme.background(scheme))
                }
            }
        }
    }

    // MARK: - 代理功能

    private var proxySection: some View {
        SettingsSection(label: "Proxy / 代理") {
            VStack(spacing: 0) {
                navRow(icon: "wifi.router", title: "局域网共享代理",
                       subtitle: settingsStore.settings.lanEnabled
                           ? "已开启 · 端口 \(settingsStore.settings.lanPort)" : "已关闭") {
                    LanShareView()
                }
                RowDivider()
                navRow(icon: "list.bullet.rectangle", title: "自定义规则",
                       subtitle: "\(settingsStore.settings.customRules.filter(\.enabled).count) 条启用") {
                    CustomRulesView()
                }
                RowDivider()
                navRow(icon: "doc.text", title: "订阅模板覆写",
                       subtitle: settingsStore.settings.templateYAML.isEmpty ? "未设置" : "已设置") {
                    TemplateView()
                }
                RowDivider()
                navRow(icon: "checkmark.shield", title: "节点检测",
                       subtitle: "流媒体 / AI 解锁 · 出口 IP 质量") {
                    UnlockCheckView()
                }
                RowDivider()
                navRow(icon: "text.alignleft", title: "日志", subtitle: "内核日志") {
                    LogsView()
                }
            }
        }
    }

    private func navRow<Destination: View>(icon: String, title: String,
                                           subtitle: String,
                                           @ViewBuilder destination: @escaping () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            HStack {
                SettingRow(icon: icon, title: title, subtitle: subtitle)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(PaperPressButtonStyle(scale: 0.99, highlight: true))
    }

    // MARK: - 内核配置

    private var kernelSection: some View {
        SettingsSection(label: "Kernel / 内核配置") {
            VStack(spacing: 0) {
                HStack {
                    SettingRow(icon: "text.badge.checkmark", title: "日志等级",
                               subtitle: "推荐 info 正常")
                    Spacer()
                    Picker("日志等级", selection: $settingsStore.settings.logLevel) {
                        ForEach([("debug", "debug 调试"), ("info", "info 正常"),
                                 ("warning", "warning 警告"), ("error", "error 仅错误"),
                                 ("silent", "silent 关闭")], id: \.0) { level in
                            Text(level.1).tag(level.0)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(Theme.controlTint(scheme, seed))
                }
                .padding(16)
                RowDivider()
                toggleRow(icon: "globe", title: "IPv6", subtitle: "允许走 IPv6 地址，关了只用 IPv4", isOn: $settingsStore.settings.ipv6)
                RowDivider()
                toggleRow(icon: "eye", title: "域名嗅探", subtitle: "认出流量真实域名，规则分流更准", isOn: $settingsStore.settings.sniffer)
                RowDivider()
                toggleRow(icon: "bolt", title: "TCP 并发", subtitle: "多路同时拨号，谁先通走谁", isOn: $settingsStore.settings.tcpConcurrent)
                RowDivider()
                toggleRow(icon: "timer", title: "统一延迟", subtitle: "测速去掉握手差异，延迟更可比", isOn: $settingsStore.settings.unifiedDelay)
            }
        }
    }

    private func toggleRow(icon: String, title: String, subtitle: String? = nil,
                           isOn: Binding<Bool>) -> some View {
        HStack {
            SettingRow(icon: icon, title: title, subtitle: subtitle)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Theme.controlTint(scheme, seed))
        }
        .padding(16)
    }

    // MARK: - 延迟测速

    private var delaySection: some View {
        SettingsSection(label: "Delay Test / 延迟测速") {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    SettingRow(icon: "link", title: "测速 URL")
                    TextField("https://www.gstatic.com/generate_204",
                              text: $settingsStore.settings.delayTestURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.subheadline.monospaced())
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Theme.grouped(scheme),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .padding(16)
                RowDivider()
                stepperRow(icon: "hourglass", title: "超时（秒）",
                           value: $settingsStore.settings.delayTimeoutSeconds, range: 1...30)
                RowDivider()
                stepperRow(icon: "square.grid.2x2", title: "并发数",
                           value: $settingsStore.settings.delayConcurrency, range: 1...32)
            }
        }
    }

    private func stepperRow(icon: String, title: String,
                            value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack {
            SettingRow(icon: icon, title: title)
            Spacer()
            Text(verbatim: String(value.wrappedValue))
                .font(.body.monospacedDigit())
                .foregroundStyle(Theme.foreground(scheme))
            Stepper("", value: value, in: range)
                .labelsHidden()
        }
        .padding(16)
    }

    // MARK: - 订阅自动更新

    private var subscriptionSection: some View {
        SettingsSection(label: "Subscription / 订阅") {
            VStack(spacing: 0) {
                HStack {
                    SettingRow(icon: "clock.arrow.circlepath", title: "自动更新",
                               subtitle: "打开 App 时检查到期订阅")
                    Spacer()
                    Picker("自动更新", selection: $settingsStore.settings.autoUpdateHours) {
                        Text("关闭").tag(0)
                        Text("每 6 小时").tag(6)
                        Text("每 12 小时").tag(12)
                        Text("每天").tag(24)
                        Text("每 3 天").tag(72)
                    }
                    .pickerStyle(.menu)
                    .tint(Theme.controlTint(scheme, seed))
                }
                .padding(16)
                RowDivider()
                HStack {
                    SettingRow(icon: "bell", title: "到期/流量提醒",
                               subtitle: notifyMessage ?? "本地通知")
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { settingsStore.settings.notifyExpire },
                        set: { newValue in
                            settingsStore.settings.notifyExpire = newValue
                            if newValue {
                                Task {
                                    let granted = await store.requestNotificationPermission()
                                    notifyMessage = granted ? "已开启" : "通知权限未授予"
                                    if granted {
                                        store.scheduleExpiryNotifications(enabled: true)
                                    }
                                }
                            } else {
                                store.scheduleExpiryNotifications(enabled: false)
                                notifyMessage = nil
                            }
                        }))
                        .labelsHidden()
                        .tint(Theme.controlTint(scheme, seed))
                }
                .padding(16)
            }
        }
    }

    // MARK: - 本地备份

    private var backupSection: some View {
        SettingsSection(label: "Backup / 本地备份") {
            navRow(icon: "externaldrive", title: "备份与恢复",
                   subtitle: "导出/导入备份文件（含订阅与设置）") {
                BackupView()
            }
        }
    }

    // MARK: - 外观 / 关于

    private var appearanceSection: some View {
        SettingsSection(label: "Appearance / 外观") {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    appearanceButton("跟随系统", value: "system")
                    appearanceButton("浅色", value: "light")
                    appearanceButton("深色", value: "dark")
                    Spacer()
                }
                .padding(16)
                RowDivider()
                VStack(alignment: .leading, spacing: 12) {
                    SettingRow(icon: "rectangle.on.rectangle", title: "首页卡片",
                               subtitle: "大卡背景，点选即时生效")
                    HStack(spacing: 10) {
                        ForEach(HomeCardStyle.allCases) { style in
                            cardStyleThumbnail(style)
                        }
                    }
                }
                .padding(16)
                RowDivider()
                VStack(alignment: .leading, spacing: 12) {
                    SettingRow(icon: "paintpalette", title: "强调色",
                               subtitle: "全 App 点缀/选中色跟随，延迟与错误等语义色不变")
                    HStack(spacing: 10) {
                        ForEach(AccentSeed.allCases) { option in
                            accentSeedSwatch(option)
                        }
                    }
                }
                .padding(16)
                RowDivider()
                navRow(icon: "rectangle.3.group", title: "首页排布",
                       subtitle: "速率/出口/模式/订阅卡顺序与显隐") {
                    HomeLayoutView()
                }
            }
        }
    }

    /// 强调色色板：圆点左半浅色强调、右半深色强调，点选交叉淡入全 App
    private func accentSeedSwatch(_ option: AccentSeed) -> some View {
        let selected = accentSeedRaw == option.rawValue
        return Button {
            withAnimation(.easeInOut(duration: 0.35)) {
                accentSeedRaw = option.rawValue
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(option.swatchLight)
                    Circle().fill(option.swatchDark)
                        .clipShape(HalfCircleShape())
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Theme.paper)
                            .shadow(color: .black.opacity(0.35), radius: 2)
                    }
                }
                .frame(width: 40, height: 40)
                .overlay(
                    Circle().stroke(selected ? Theme.foreground(scheme)
                                             : Theme.hairline(scheme),
                                    lineWidth: selected ? 2 : 0.8))
                Text(option.title)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.foreground(scheme)
                                              : Theme.secondaryText(scheme))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PaperPressButtonStyle())
        .accessibilityLabel("强调色 \(option.title)")
    }

    /// 背景缩略图：同一 Canvas 背景视图缩小渲染，不用图片素材
    private func cardStyleThumbnail(_ style: HomeCardStyle) -> some View {
        let selected = homeCardStyleRaw == style.rawValue
        return Button {
            homeCardStyleRaw = style.rawValue
        } label: {
            VStack(spacing: 6) {
                HomeCardBackgroundView(style: style,
                                       regionLon: 138, regionLat: 37,
                                       scheme: scheme, seed: seed)
                    .equatable()
                    .drawingGroup()
                    .frame(height: 54)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(selected ? Theme.brandAccent(scheme, seed)
                                             : Theme.hairline(scheme),
                                    lineWidth: selected ? 2 : 0.8))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(Theme.brandAccent(scheme, seed))
                                .background(Circle().fill(Theme.card(scheme)))
                                .padding(4)
                        }
                    }
                Text(style.title)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.foreground(scheme)
                                              : Theme.secondaryText(scheme))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PaperPressButtonStyle())
        .accessibilityLabel("首页卡片背景 \(style.title)")
    }

    private func appearanceButton(_ title: String, value: String) -> some View {
        // 深浅切换交叉淡入（ContentView 按 scheme 变化做遮罩+颜色过渡）
        Button(title) {
            withAnimation(.easeInOut(duration: 0.35)) { appearance = value }
        }
            .buttonStyle(PaperCapsuleButtonStyle(primary: appearance == value, large: false))
    }

    private var appVersionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? "2.2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version) (\(build))"
    }

    private var aboutSection: some View {
        SettingsSection(label: "About / 关于") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("zzuu-proxy").font(.headline)
                        .foregroundStyle(Theme.foreground(scheme))
                    Spacer()
                    Text(verbatim: appVersionText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Theme.secondaryText(scheme))
                }
                HStack {
                    Text("作者").font(.subheadline)
                        .foregroundStyle(Theme.foreground(scheme))
                    Spacer()
                    Text("ZZUU").font(.subheadline.monospaced())
                        .foregroundStyle(Theme.secondaryText(scheme))
                }
                // 仓库地址：点按跳转，长按复制（textSelection）
                if let repoURL = URL(string: "https://github.com/CN00K/zzuu-proxy") {
                    Link(destination: repoURL) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.right.square")
                            Text(verbatim: "github.com/CN00K/zzuu-proxy")
                                .font(.subheadline.monospaced())
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(Theme.brandAccent(scheme, seed))
                    }
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string =
                                "https://github.com/CN00K/zzuu-proxy"
                        } label: {
                            Label("复制仓库地址", systemImage: "doc.on.doc")
                        }
                    }
                }
                Button {
                    if announcements.current != nil { showAnnouncement = true }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "megaphone")
                            .foregroundStyle(Theme.foreground(scheme))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("公告")
                                .font(.subheadline)
                                .foregroundStyle(Theme.foreground(scheme))
                            Text(verbatim: announcements.current?.title ?? "暂无公告")
                                .font(.caption).foregroundStyle(Theme.secondaryText(scheme))
                                .lineLimit(1)
                        }
                        Spacer()
                        if announcements.current != nil {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Theme.secondaryText(scheme))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PaperPressButtonStyle(scale: 0.99, highlight: true))
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(Theme.foreground(scheme))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("检查更新")
                            .font(.subheadline)
                            .foregroundStyle(Theme.foreground(scheme))
                        Text(verbatim: updateNote ?? "查 GitHub 最新发布版")
                            .font(.caption).foregroundStyle(Theme.secondaryText(scheme))
                            .lineLimit(2)
                    }
                    Spacer()
                    if let update = updateChecker.available {
                        Link("去下载", destination: update.url)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.brandAccent(scheme, seed))
                    }
                    Button(checkingUpdate ? "检查中…" : "检查") {
                        checkingUpdate = true
                        Task {
                            switch await updateChecker.check(manual: true) {
                            case .upToDate:
                                updateNote = "已是最新版本"
                            case .update(let info):
                                updateNote = "有新版本 \(info.display)"
                            case .failed(let reason):
                                updateNote = "检查失败：\(reason)"
                            }
                            checkingUpdate = false
                        }
                    }
                    .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                    .disabled(checkingUpdate)
                }
                Text("本软件以 GPLv3 开源发布，全部功能免费；内核 Mihomo（Clash Meta）。源码与问题反馈见上方仓库。")
                    .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                if let issuesURL = URL(
                    string: "https://github.com/CN00K/zzuu-proxy/issues/new") {
                    Link(destination: issuesURL) {
                        HStack(spacing: 10) {
                            Image(systemName: "bubble.left.and.text.bubble.right")
                                .foregroundStyle(Theme.foreground(scheme))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("意见反馈")
                                    .font(.subheadline)
                                    .foregroundStyle(Theme.foreground(scheme))
                                Text("在 GitHub 提交问题 / 建议")
                                    .font(.caption).foregroundStyle(Theme.secondaryText(scheme))
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Theme.brandAccent(scheme, seed))
                        }
                        .contentShape(Rectangle())
                    }
                }
                Text("快捷指令：开启代理 / 关闭代理 / 切换代理")
                    .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                Text("深链导入：clash://install-config?url=订阅链接（兼容 clashmeta://、zzuu-proxy://，导入前会弹窗确认来源）")
                    .font(.footnote).foregroundStyle(Theme.secondaryText(scheme))
                Text(TunnelIdentifiers.diagnosticText)
                    .font(.caption.monospaced()).foregroundStyle(Theme.secondaryText(scheme))
                    .textSelection(.enabled)
            }
            .padding(16)
        }
    }
}


/// 右半圆裁切（强调色色板浅/深双色圆点用）
struct HalfCircleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY),
                    radius: rect.width / 2,
                    startAngle: .degrees(-90), endAngle: .degrees(90),
                    clockwise: false)
        path.closeSubpath()
        return path
    }
}
