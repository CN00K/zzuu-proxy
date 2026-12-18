import SwiftUI

extension Notification.Name {
    static let goNodesTab = Notification.Name("goNodesTab")
}

struct ContentView: View {
    @Environment(\.colorScheme) private var scheme
    @State private var tab = 0

    private let tabs: [(icon: String, title: String)] = [
        ("house", "首页"),
        ("point.3.connected.trianglepath.dotted", "节点"),
        ("gearshape", "设置"),
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                switch tab {
                case 1: NodesView()
                case 2: SettingsView()
                default: HomeView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 4) {
                ForEach(tabs.indices, id: \.self) { index in
                    Button {
                        tab = index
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
                        .background(tab == index ? Theme.ink : Color.clear,
                                    in: Capsule())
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
            tab = 1
        }
    }
}
