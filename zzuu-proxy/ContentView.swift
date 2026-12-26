import SwiftUI
import UIKit

extension Notification.Name {
    static let goNodesTab = Notification.Name("goNodesTab")
}

/// 当前页是否激活（保活三页靠它暂停非当前页重活/做错峰入场）
private struct PageActiveKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var pageActive: Bool {
        get { self[PageActiveKey.self] }
        set { self[PageActiveKey.self] = newValue }
    }
}

/// 错峰入场：只动 transform/opacity（廉价属性），减弱动态效果时不动
struct StaggerIn: ViewModifier {
    let delay: Double
    @Environment(\.pageActive) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(active || reduceMotion ? 1 : 0)
            .offset(y: active || reduceMotion ? 0 : 8)
            .animation(reduceMotion ? nil
                       : .spring(response: 0.32, dampingFraction: 0.88)
                           .delay(active ? delay : 0),
                       value: active)
    }
}
extension View {
    func staggerIn(_ delay: Double) -> some View { modifier(StaggerIn(delay: delay)) }
}

/// 三 tab 悬浮胶囊栏：选中指示器液态滑动+形变（滑动中拉长、落定回弹），
/// 图标/文字颜色同步过渡，页面交叉淡入淡出+方向位移，同一条弹簧曲线。
/// 页面保活（ZStack 三页常驻，只改透明度/位移）：切页不重建列表、
/// 不重算点阵地球 Canvas，120fps 下不掉帧。只学动画手感，不用他人素材；
/// 配色保持 Sharkode 纸感原质感（浅色纯黑胶囊、深色鼠尾草胶囊，不用玻璃材质）。
struct ContentView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var tunnel: TunnelManager
    @EnvironmentObject private var settingsStore: SettingsStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectGeneration = 0
    @State private var tab = 0
    @State private var lastTab = 0
    /// 深链导入：当前弹窗请求 + 排队请求（弹窗开着时再来深链不互相顶掉）
    @State private var deepLinkRequest: DeepLinkImport.Request?
    @State private var queuedDeepLink: DeepLinkImport.Request?
    @State private var deepLinkImporting = false
    @State private var deepLinkError: String?
    @State private var deepLinkDoneNote: String?
    /// 深浅切换交叉淡入：旧底色遮罩淡出，不闪白
    @State private var schemeFadeColor: Color?
    @State private var schemeFadeOpacity = 0.0
    /// 指示器形变开关：切页瞬间拉长，落定回弹
    @State private var pillStretched = false
    @Namespace private var tabPill
    /// 强调色种子（设置-外观可选，持久化；默认红橙=既有定版）
    @AppStorage("accentSeed") private var accentSeedRaw = AccentSeed.redOrange.rawValue
    private var accentSeed: AccentSeed {
        AccentSeed(rawValue: accentSeedRaw) ?? .redOrange
    }

    private let tabs: [(icon: String, title: String)] = [
        ("house", "首页"),
        ("point.3.connected.trianglepath.dotted", "节点"),
        ("gearshape", "设置"),
    ]

    /// 页面与指示器共用同一条弹簧，动作同步
    private var pageSpring: Animation {
        reduceMotion ? .easeInOut(duration: 0.18)
                     : .spring(response: 0.32, dampingFraction: 0.88)
    }

    private func select(_ index: Int) {
        guard index != tab else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        lastTab = tab
        selectGeneration += 1
        let generation = selectGeneration
        // 弹簧可打断：连点直接改目标值，不排队
        withAnimation(pageSpring) { tab = index }
        guard !reduceMotion else { pillStretched = false; return }
        // 形变收小：轻拉长、落位只回弹一次；连点时旧回弹作废
        pillStretched = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard generation == selectGeneration else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.72)) {
                pillStretched = false
            }
        }
    }

    /// 保活页面：选中页不透明无位移，其余按方向淡出偏移
    private func page<Content: View>(_ index: Int,
                                     @ViewBuilder content: () -> Content) -> some View {
        let selected = tab == index
        // 空间方向：左边的页停在左侧、右边的页停在右侧，滑动方向与 tab 顺序一致
        let restOffset: CGFloat = index < tab ? -24 : 24
        return content()
            .environment(\.pageActive, selected)
            .opacity(selected ? 1 : 0)
            .offset(x: selected || reduceMotion ? 0 : restOffset)
            .scaleEffect(selected || reduceMotion ? 1 : 0.98)
            .allowsHitTesting(selected)
            .accessibilityHidden(!selected)
            .zIndex(selected ? 1 : 0)
            .animation(pageSpring, value: tab)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                page(0) { HomeView() }
                page(1) { NodesView() }
                page(2) { SettingsView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 4) {
                ForEach(tabs.indices, id: \.self) { index in
                    Button {
                        select(index)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tabs[index].icon)
                                .font(.system(size: 18, weight: .medium))
                                .scaleEffect(tab == index ? 1.08 : 1)
                            Text(tabs[index].title).font(.caption2)
                        }
                        .foregroundStyle(tab == index
                                         ? Theme.onActive(scheme, accentSeed)
                                         : Theme.foreground(scheme).opacity(0.65))
                        .animation(pageSpring, value: tab)
                        .frame(width: 76, height: 52)
                        .background {
                            if tab == index {
                                // 原质感：实色胶囊（不用玻璃材质），只借滑动形变手感
                                Capsule()
                                    .fill(Theme.activeFill(scheme, accentSeed))
                                    .scaleEffect(x: pillStretched ? 1.12 : 1,
                                                 y: pillStretched ? 0.96 : 1)
                                    .matchedGeometryEffect(id: "tabPill", in: tabPill)
                            }
                        }
                    }
                    .buttonStyle(PaperPressButtonStyle())
                }
            }
            .padding(5)
            .background(Theme.card(scheme).opacity(scheme == .dark ? 0.96 : 0.92), in: Capsule())
            .overlay(Capsule().stroke(Theme.hairline(scheme), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.08), radius: 14, y: 4)
            .padding(.bottom, 10)

            // 深浅交叉淡入遮罩：切换瞬间盖旧底色再淡出，
            // Canvas 大卡等不可插值的部分也不闪白/硬切
            if let schemeFadeColor {
                schemeFadeColor
                    .opacity(schemeFadeOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .zIndex(2)
            }
        }
        .pageBackground()
        .environment(\.accentSeed, accentSeed)
        // 外观切换时全树颜色交叉淡入（手动三档与系统深浅都走这里）
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: scheme)
        // 换强调色种子同样交叉淡入，不硬切
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: accentSeedRaw)
        .onChange(of: scheme) { oldScheme, _ in
            guard !reduceMotion else { return }
            schemeFadeColor = Theme.background(oldScheme)
            schemeFadeOpacity = 1
            withAnimation(.easeOut(duration: 0.38)) {
                schemeFadeOpacity = 0
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .goNodesTab)) { _ in
            select(1)
        }
        // 深链只弹窗确认/报错，绝不直接导入；快捷指令是 AppIntent 不走这里
        .onOpenURL { url in
            let request = DeepLinkImport.parse(url)
            if deepLinkRequest == nil {
                deepLinkError = nil
                deepLinkDoneNote = nil
                deepLinkRequest = request
            } else {
                queuedDeepLink = request
            }
        }
        .sheet(item: $deepLinkRequest, onDismiss: {
            deepLinkImporting = false
            deepLinkError = nil
            deepLinkDoneNote = nil
            if let queuedDeepLink {
                self.queuedDeepLink = nil
                deepLinkRequest = queuedDeepLink
            }
        }) { request in
            deepLinkSheet(request)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(Theme.background(scheme))
                .interactiveDismissDisabled(deepLinkImporting)
        }
    }

    // MARK: - 深链导入确认弹窗

    @ViewBuilder
    private func deepLinkSheet(_ request: DeepLinkImport.Request) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if case .confirm(let urlString, let host, let name, let linkScheme) = request {
                    EditorialHeader(section: "DEEP LINK", title: "导入订阅？",
                                    subtitle: "外部链接（\(linkScheme)://）请求导入一份订阅")
                    VStack(alignment: .leading, spacing: 4) {
                        MonoLabel(text: "Source / 来源域名")
                        Text(verbatim: host)
                            .font(.headline.monospaced())
                            .foregroundStyle(Theme.foreground(scheme))
                            .textSelection(.enabled)
                    }
                    if let name {
                        VStack(alignment: .leading, spacing: 4) {
                            MonoLabel(text: "Name / 名称")
                            Text(verbatim: name)
                                .font(.subheadline)
                                .foregroundStyle(Theme.foreground(scheme))
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        MonoLabel(text: "URL / 完整订阅链接（长按可复制核对）")
                        Text(verbatim: urlString)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.foreground(scheme))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Theme.grouped(scheme),
                                        in: RoundedRectangle(cornerRadius: 14,
                                                             style: .continuous))
                    }
                    Text("请确认来源可信再导入。导入后将切换到该配置，连接中会热切换；点取消不会导入任何内容。")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText(scheme))
                    if let deepLinkError {
                        Text(deepLinkError).font(.footnote).foregroundStyle(.red)
                    }
                    if let deepLinkDoneNote {
                        Text(deepLinkDoneNote).font(.footnote)
                            .foregroundStyle(Theme.secondaryText(scheme))
                    }
                    HStack(spacing: 10) {
                        Button("取消") { deepLinkRequest = nil }
                            .buttonStyle(PaperCapsuleButtonStyle(
                                primary: false, large: true, fillWidth: true))
                            .disabled(deepLinkImporting)
                        Button {
                            if deepLinkDoneNote != nil {
                                deepLinkRequest = nil
                                select(1)
                            } else {
                                Task { await confirmDeepLinkImport(request) }
                            }
                        } label: {
                            if deepLinkImporting {
                                HStack(spacing: 8) {
                                    ProgressView()
                                    Text("导入中…")
                                }
                            } else {
                                Text(deepLinkDoneNote != nil ? "去节点页" : "导入订阅")
                            }
                        }
                        .buttonStyle(PaperCapsuleButtonStyle(
                            primary: true, large: true, fillWidth: true))
                        .disabled(deepLinkImporting)
                    }
                } else if case .invalid(let message, let raw) = request {
                    EditorialHeader(section: "DEEP LINK", title: "链接无法导入",
                                    subtitle: "这条深链没有被导入")
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.brandAccent(scheme, accentSeed))
                        Text(message)
                            .font(.subheadline)
                            .foregroundStyle(Theme.foreground(scheme))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        MonoLabel(text: "Raw / 原链接（长按可复制）")
                        Text(verbatim: raw)
                            .font(.caption.monospaced())
                            .foregroundStyle(Theme.secondaryText(scheme))
                            .textSelection(.enabled)
                            .lineLimit(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Theme.grouped(scheme),
                                        in: RoundedRectangle(cornerRadius: 14,
                                                             style: .continuous))
                    }
                    Button("知道了") { deepLinkRequest = nil }
                        .buttonStyle(PaperCapsuleButtonStyle(
                            primary: true, large: true, fillWidth: true))
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .pageBackground()
    }

    /// 确认后走现有订阅导入流程（与节点页粘贴链接同一条路），
    /// 失败留在弹窗里明确报错，可重试或取消。
    private func confirmDeepLinkImport(_ request: DeepLinkImport.Request) async {
        guard case .confirm(let urlString, _, let name, _) = request,
              !deepLinkImporting else { return }
        deepLinkImporting = true
        deepLinkError = nil
        defer { deepLinkImporting = false }
        do {
            let existed = store.subscriptions.contains { $0.urlString == urlString }
            let imported = try await store.importFromURL(urlString)
            // 深链带名称且是新订阅时采用；已存在的订阅不覆盖用户改过的名字
            if let name, !existed {
                store.rename(id: imported.id, to: name)
            }
            if tunnel.isConnected, let profile = store.selected {
                let ok = await tunnel.reload(
                    subscription: profile, settings: settingsStore.settings,
                    selections: store.savedSelections(profileID: profile.id))
                if !ok {
                    deepLinkDoneNote = "订阅已导入，但热切换未生效，断开重连后新配置生效。"
                    return
                }
            }
            deepLinkRequest = nil
            select(1)
        } catch {
            deepLinkError = "导入失败：\(error.localizedDescription)"
        }
    }
}
