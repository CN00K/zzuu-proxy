import SwiftUI

extension Notification.Name {
    static let goNodesTab = Notification.Name("goNodesTab")
}

struct ContentView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var tab = 0
    @State private var lastTab = 0
    @Namespace private var tabPill

    private let tabs: [(icon: String, title: String)] = [
        ("house", "首页"),
        ("point.3.connected.trianglepath.dotted", "节点"),
        ("gearshape", "设置"),
    ]

    /// 方向感过渡：向右切页从右滑入，向左反之，带淡入
    private var pageTransition: AnyTransition {
        let forward = tab >= lastTab
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: forward ? 28 : -28)),
            removal: .opacity.combined(with: .offset(x: forward ? -18 : 18)))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case 1: NodesView().transition(pageTransition)
                case 2: SettingsView().transition(pageTransition)
                default: HomeView().transition(pageTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.34, dampingFraction: 0.88), value: tab)

            HStack(spacing: 4) {
                ForEach(tabs.indices, id: \.self) { index in
                    Button {
                        lastTab = tab
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                            tab = index
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tabs[index].icon)
                                .font(.system(size: 18, weight: .medium))
                            Text(tabs[index].title).font(.caption2)
                        }
                        .foregroundStyle(tab == index
                                         ? Theme.paper
                                         : Theme.foreground(scheme).opacity(0.65))
                        .frame(width: 76, height: 52)
                        .background {
                            if tab == index {
                                Capsule().fill(Theme.ink)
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
            lastTab = tab
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { tab = 1 }
        }
    }
}
