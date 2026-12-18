import SwiftUI

struct ContentView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var selection = 0

    private let tabs: [(title: String, icon: String)] = [
        ("首页", "house"),
        ("节点", "globe"),
        ("订阅", "doc.text"),
        ("日志", "list.bullet.rectangle"),
        ("设置", "gearshape"),
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selection) {
                HomeView().tag(0)
                    .toolbar(.hidden, for: .tabBar)
                NodesView().tag(1)
                    .toolbar(.hidden, for: .tabBar)
                SubscriptionsView().tag(2)
                    .toolbar(.hidden, for: .tabBar)
                LogsView().tag(3)
                    .toolbar(.hidden, for: .tabBar)
                SettingsView().tag(4)
                    .toolbar(.hidden, for: .tabBar)
            }
            .toolbar(.hidden, for: .tabBar)

            tabBar
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
        }
        .tint(Theme.foreground(scheme))
    }

    /// regularMaterial 胶囊悬浮 tab：选中墨字+浅灰底，未选 secondary。
    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, tab in
                Button {
                    selection = index
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 18, weight: .medium))
                        Text(tab.title).font(.caption2)
                    }
                    .foregroundStyle(selection == index
                                     ? Theme.foreground(scheme) : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(selection == index
                                ? Theme.secondaryFill(scheme) : Color.clear,
                                in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.hairline(scheme), lineWidth: 0.8))
        .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.08), radius: 16, y: 6)
    }
}
