import SwiftUI

extension Notification.Name {
    static let goNodesTab = Notification.Name("goNodesTab")
}

/// 三 tab 悬浮胶囊栏：选中指示器液态滑动+形变（滑动中拉长、落定回弹），
/// 图标/文字颜色同步过渡，页面交叉淡入淡出+方向位移，同一条弹簧曲线。
/// 页面保活（ZStack 三页常驻，只改透明度/位移）：切页不重建列表、
/// 不重算点阵地球 Canvas，120fps 下不掉帧。只学动画手感，不用他人素材；
/// 配色保持 Sharkode 纸感（墨色指示器+玻璃高光）。
struct ContentView: View {
    @Environment(\.colorScheme) private var scheme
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
        .spring(response: 0.42, dampingFraction: 0.82)
    }

    private func select(_ index: Int) {
        guard index != tab else { return }
        lastTab = tab
        withAnimation(pageSpring) { tab = index }
        // 形变：先拉长再回弹，模拟液态玻璃 morph
        pillStretched = true
        withAnimation(.spring(response: 0.38, dampingFraction: 0.62).delay(0.10)) {
            pillStretched = false
        }
    }

    /// 保活页面：选中页不透明无位移，其余按方向淡出偏移
    private func page<Content: View>(_ index: Int,
                                     @ViewBuilder content: () -> Content) -> some View {
        let forward = tab >= lastTab
        let selected = tab == index
        return content()
            .opacity(selected ? 1 : 0)
            .offset(x: selected ? 0 : (forward ? 26 : -26))
            .scaleEffect(selected ? 1 : 0.985)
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
                                         ? Theme.paper
                                         : Theme.foreground(scheme).opacity(0.65))
                        .animation(pageSpring, value: tab)
                        .frame(width: 76, height: 52)
                        .background {
                            if tab == index {
                                Capsule()
                                    .fill(Theme.ink.opacity(0.92))
                                    .overlay(
                                        Capsule().fill(
                                            LinearGradient(
                                                colors: [.white.opacity(0.22),
                                                         .white.opacity(0.02)],
                                                startPoint: .top, endPoint: .bottom)))
                                    .shadow(color: .black.opacity(0.18),
                                            radius: 8, y: 3)
                                    .scaleEffect(x: pillStretched ? 1.22 : 1,
                                                 y: pillStretched ? 0.92 : 1)
                                    .matchedGeometryEffect(id: "tabPill", in: tabPill)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .background(.ultraThinMaterial, in: Capsule())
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
