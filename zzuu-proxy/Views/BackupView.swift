import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 本地备份/恢复：导出一个 JSON 备份文件走系统分享，导入先校验
/// 格式版本并预览概要，确认后覆盖；覆盖前自动留恢复前快照可回滚。
/// 无 WebDAV/iCloud。备份含订阅 token/节点密码，导出前明示敏感。
struct BackupView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("homeCardStyle") private var homeCardStyleRaw = HomeCardStyle.pastel.rawValue
    @AppStorage("accentSeed") private var accentSeedRaw = AccentSeed.redOrange.rawValue
    @AppStorage(HomeBlock.orderKey) private var homeBlockOrderRaw = HomeBlock.defaultOrderText
    @AppStorage(HomeBlock.hiddenKey) private var homeBlockHiddenRaw = ""

    @State private var showExportConfirm = false
    @State private var exportItem: ExportItem?
    @State private var lastExportURL: URL?
    @State private var showImporter = false
    @State private var previewItem: PreviewItem?
    @State private var busy = false
    @State private var errorText: String?
    @State private var resultNote: String?
    @State private var snapshot: BackupPayload?

    private struct ExportItem: Identifiable {
        let id = UUID()
        let url: URL
    }

    private struct PreviewItem: Identifiable {
        let id = UUID()
        let prepared: PreparedBackup
        let isRollback: Bool
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                EditorialHeader(section: "BACKUP", title: "本地备份",
                                subtitle: "订阅、手动节点、自定义规则、设置与模板打包成一个文件")
                warningCard
                actionSection
                if let snapshot {
                    snapshotSection(snapshot)
                }
                if let resultNote {
                    Text(resultNote).font(.footnote)
                        .foregroundStyle(Theme.secondaryText(scheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let errorText {
                    Text(errorText).font(.footnote).foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 96)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .pageBackground()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { snapshot = BackupService.preRestoreSnapshot() }
        .alert("导出备份？", isPresented: $showExportConfirm) {
            Button("取消", role: .cancel) {}
            Button("导出") { exportBackup() }
        } message: {
            Text("备份文件包含订阅链接（含 token）、节点密码、手动节点与模板等敏感信息。拿到文件的人就能用你的订阅，请只存到自己可信的位置，不要发给别人。")
        }
        .sheet(item: $exportItem, onDismiss: {
            // 分享结束删临时导出文件，不在沙盒留明文副本
            if let url = lastExportURL { try? FileManager.default.removeItem(at: url) }
            lastExportURL = nil
        }) { item in
            ActivityView(items: [item.url])
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.json, .data]) { result in
            Task { await importFile(result) }
        }
        .sheet(item: $previewItem) { item in
            previewSheet(item)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Theme.background(scheme))
                .interactiveDismissDisabled(busy)
        }
    }

    // MARK: - 页面区块

    private var warningCard: some View {
        PaperCard(radius: 18) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(Theme.brandAccent(scheme, seed))
                VStack(alignment: .leading, spacing: 4) {
                    Text("备份含敏感信息")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.foreground(scheme))
                    Text("文件里有订阅链接 token、节点密码和模板内容，未加密。只走本机文件分享，不上云；请存到自己可信的位置。恢复会覆盖当前数据，覆盖前会自动留一份恢复前快照，可一键回滚。")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText(scheme))
                }
            }
        }
    }

    private var actionSection: some View {
        SettingsSection(label: "Backup / 备份与恢复") {
            VStack(spacing: 0) {
                Button {
                    errorText = nil
                    resultNote = nil
                    showExportConfirm = true
                } label: {
                    HStack {
                        SettingRow(icon: "square.and.arrow.up", title: "导出备份",
                                   subtitle: "\(store.subscriptions.count) 份订阅 · \(store.manualNodes.count) 个手动节点")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PaperPressButtonStyle(scale: 0.99, highlight: true))
                RowDivider()
                Button {
                    errorText = nil
                    resultNote = nil
                    showImporter = true
                } label: {
                    HStack {
                        SettingRow(icon: "square.and.arrow.down", title: "导入备份",
                                   subtitle: "先校验并预览，确认后才覆盖")
                        Spacer()
                        if busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PaperPressButtonStyle(scale: 0.99, highlight: true))
                .disabled(busy)
            }
        }
    }

    private func snapshotSection(_ snapshot: BackupPayload) -> some View {
        SettingsSection(label: "Snapshot / 恢复前快照") {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "上次恢复前的数据（\(DateFormatter.localizedString(from: snapshot.exportedAt, dateStyle: .medium, timeStyle: .short))）：\(snapshot.subscriptions.count) 份订阅 · \(snapshot.manualNodes.count) 个手动节点")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText(scheme))
                Button("回滚到恢复前快照") {
                    previewRollback(snapshot)
                }
                .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
                .disabled(busy)
            }
            .padding(16)
        }
    }

    // MARK: - 预览确认

    private func previewSheet(_ item: PreviewItem) -> some View {
        let prepared = item.prepared
        let payload = prepared.payload
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                EditorialHeader(
                    section: "RESTORE",
                    title: item.isRollback ? "回滚到快照？" : "恢复这份备份？",
                    subtitle: "确认后将覆盖当前全部数据（覆盖前自动留快照）")
                PaperCard(radius: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        previewRow("备份时间",
                                   DateFormatter.localizedString(
                                       from: payload.exportedAt,
                                       dateStyle: .medium, timeStyle: .short))
                        if !payload.appVersion.isEmpty {
                            previewRow("导出版本", payload.appVersion)
                        }
                        previewRow("订阅", "\(payload.subscriptions.count) 份")
                        ForEach(payload.subscriptions) { sub in
                            Text(verbatim: "· \(sub.name)")
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText(scheme))
                                .lineLimit(1)
                        }
                        previewRow("手动节点", "\(payload.manualNodes.count) 个")
                        previewRow("自定义规则",
                                   "\(payload.settings.customRules.count) 条（\(prepared.enabledRuleCount) 条启用）")
                        previewRow("模板覆写", prepared.hasTemplate ? "已设置" : "未设置")
                        previewRow("DNS 模式", payload.settings.dnsMode)
                        previewRow("局域网共享",
                                   payload.settings.lanEnabled
                                       ? "开启 · 端口 \(payload.settings.lanPort)" : "关闭")
                        previewRow("订阅自动更新",
                                   payload.settings.autoUpdateHours > 0
                                       ? "每 \(payload.settings.autoUpdateHours) 小时" : "关闭")
                    }
                }
                if !prepared.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        MonoLabel(text: "Warnings / 恢复警告")
                        ForEach(prepared.warnings, id: \.self) { warning in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption)
                                    .foregroundStyle(Theme.brandAccent(scheme, seed))
                                Text(verbatim: warning)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.foreground(scheme))
                            }
                        }
                    }
                }
                Text("当前 \(store.subscriptions.count) 份订阅、\(store.manualNodes.count) 个手动节点与全部设置将被覆盖。覆盖前的数据会存为恢复前快照，恢复后可在本页回滚。")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText(scheme))
                HStack(spacing: 10) {
                    Button("取消") { previewItem = nil }
                        .buttonStyle(PaperCapsuleButtonStyle(
                            primary: false, large: true, fillWidth: true))
                        .disabled(busy)
                    Button {
                        Task { await confirmRestore(item) }
                    } label: {
                        if busy {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("恢复中…")
                            }
                        } else {
                            Text(item.isRollback ? "确认回滚" : "确认恢复")
                        }
                    }
                    .buttonStyle(PaperCapsuleButtonStyle(
                        primary: true, large: true, fillWidth: true))
                    .disabled(busy)
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .pageBackground()
    }

    private func previewRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.subheadline)
                .foregroundStyle(Theme.secondaryText(scheme))
            Spacer()
            Text(verbatim: value).font(.subheadline.monospacedDigit())
                .foregroundStyle(Theme.foreground(scheme))
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - 动作

    private func currentPayload() -> BackupPayload {
        store.makeBackupPayload(settings: settingsStore.settings,
                                appearance: appearance,
                                homeCardStyle: homeCardStyleRaw,
                                proxyMode: tunnel.mode.rawValue,
                                accentSeed: accentSeedRaw,
                                homeBlockOrder: homeBlockOrderRaw,
                                homeBlockHidden: homeBlockHiddenRaw)
    }

    private func exportBackup() {
        errorText = nil
        do {
            if let old = lastExportURL { try? FileManager.default.removeItem(at: old) }
            let url = try BackupService.writeExportFile(currentPayload())
            lastExportURL = url
            exportItem = ExportItem(url: url)
        } catch {
            errorText = "导出失败：\(error.localizedDescription)"
        }
    }

    private func importFile(_ result: Result<URL, Error>) async {
        errorText = nil
        resultNote = nil
        busy = true
        defer { busy = false }
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > BackupService.maxFileBytes {
                throw BackupError.tooLarge
            }
            let data = try Data(contentsOf: url)
            let prepared = try BackupService.prepare(data)
            previewItem = PreviewItem(prepared: prepared, isRollback: false)
        } catch {
            errorText = "导入失败：\(error.localizedDescription)。现有数据未被改动。"
        }
    }

    private func previewRollback(_ snapshot: BackupPayload) {
        errorText = nil
        resultNote = nil
        do {
            let prepared = try BackupService.prepare(BackupService.encode(snapshot))
            previewItem = PreviewItem(prepared: prepared, isRollback: true)
        } catch {
            errorText = "快照读不了：\(error.localizedDescription)"
        }
    }

    private func confirmRestore(_ item: PreviewItem) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        errorText = nil
        do {
            // 先留现数据快照再覆盖；applyBackup 内部任一步失败都不动现有数据
            try store.applyBackup(item.prepared, snapshot: currentPayload())
            let payload = item.prepared.payload
            settingsStore.replace(with: payload.settings)
            if let restoredAppearance = payload.appearance {
                appearance = restoredAppearance
            }
            if let style = payload.homeCardStyle,
               HomeCardStyle(rawValue: style) != nil {
                homeCardStyleRaw = style
            }
            if let modeRaw = payload.proxyMode, let mode = ProxyMode(rawValue: modeRaw) {
                tunnel.applyRestoredMode(mode)
            }
            if let seedRaw = payload.accentSeed,
               AccentSeed(rawValue: seedRaw) != nil {
                accentSeedRaw = seedRaw
            }
            if let order = payload.homeBlockOrder {
                homeBlockOrderRaw = HomeBlock.parseOrder(order)
                    .map(\.rawValue).joined(separator: ",")
            }
            if let hidden = payload.homeBlockHidden {
                homeBlockHiddenRaw = HomeBlock.allCases
                    .filter { HomeBlock.parseHidden(hidden).contains($0) }
                    .map(\.rawValue).joined(separator: ",")
            }
            snapshot = BackupService.preRestoreSnapshot()
            previewItem = nil
            var note = "恢复完成：\(payload.subscriptions.count) 份订阅、\(payload.manualNodes.count) 个手动节点、规则与设置已覆盖。恢复前数据已留快照，可在本页回滚。"
            if tunnel.isConnected {
                if let profile = store.selected {
                    let ok = await tunnel.reload(
                        subscription: profile, settings: settingsStore.settings,
                        selections: store.savedSelections(profileID: profile.id))
                    store.refreshValidationReportFromDisk()
                    note += ok ? "已热切换到恢复后的配置。"
                        : "热切换未生效，断开重连后恢复的配置生效。"
                } else {
                    note += "当前连接仍在跑旧配置，断开后按恢复的数据重新连接。"
                }
            }
            resultNote = note
        } catch {
            errorText = "恢复失败：\(error.localizedDescription)。现有数据未被覆盖。"
            previewItem = nil
        }
    }
}

/// 系统分享面板（导出备份文件）
private struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
