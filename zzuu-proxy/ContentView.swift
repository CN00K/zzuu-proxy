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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectGeneration = 0
    @State private var tab = 0
    @State private var lastTab = 0
    /// 指示器形变开关：切页瞬间拉长，落定回弹
    @State private var pillStretched = false
    @Namespace private var tabPill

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
                                         ? Theme.onActive(scheme)
                                         : Theme.foreground(scheme).opacity(0.65))
                        .animation(pageSpring, value: tab)
                        .frame(width: 76, height: 52)
                        .background {
                            if tab == index {
                                // 原质感：实色胶囊（不用玻璃材质），只借滑动形变手感
                                Capsule()
                                    .fill(Theme.activeFill(scheme))
                                    .scaleEffect(x: pillStretched ? 1.12 : 1,
                                                 y: pillStretched ? 0.96 : 1)
                                    .matchedGeometryEffect(id: "tabPill", in: tabPill)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .background(Theme.card(scheme).opacity(scheme == .dark ? 0.96 : 0.92), in: Capsule())
            .overlay(Capsule().stroke(Theme.hairline(scheme), lineWidth: 0.8))
            .shadow(color: .black.opacity(0.08), radius: 14, y: 4)
            .padding(.bottom, 10)
        }
        .pageBackground()
        .onReceive(NotificationCenter.default.publisher(for: .goNodesTab)) { _ in
            select(1)
        }
    }
}
