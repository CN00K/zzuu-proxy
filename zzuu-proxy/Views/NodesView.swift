import SwiftUI

struct NodesView: View {
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @State private var testingAll = false
    @State private var selectedGroupName: String?

    private var currentGroup: ProxyGroup? {
        if let name = selectedGroupName,
           let group = tunnel.proxies.groups.first(where: { $0.name == name }) {
            return group
        }
        return tunnel.proxies.groups.first(where: { $0.isSelectable })
            ?? tunnel.proxies.groups.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    EditorialHeader(section: "NODES", number: "02", title: "节点",
                                    subtitle: tunnel.isConnected ? nil : "连接后这里显示代理组和节点")
                    if !tunnel.isConnected {
                        emptyCard(icon: "globe", text: "未连接")
                    } else if tunnel.proxies.groups.isEmpty {
                        PaperCard {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text("加载节点…").foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        groupChips
                        if let group = currentGroup {
                            groupHeader(group)
                            nodeList(group)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .pageBackground()
            .navigationBarHidden(true)
            .refreshable { await tunnel.refreshProxies() }
        }
    }

    private func emptyCard(icon: String, text: String) -> some View {
        PaperCard {
            VStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(.secondary)
                Text(text).font(.headline)
                    .foregroundStyle(Theme.foreground(scheme))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    // MARK: - 分组 chips + 测速

    private var groupChips: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(tunnel.proxies.groups) { group in
                        Button(group.name) { selectedGroupName = group.name }
                            .buttonStyle(PaperCapsuleButtonStyle(
                                primary: currentGroup?.name == group.name, large: false))
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
            }
            Button {
                Task { await testAll() }
            } label: {
                if testingAll {
                    ProgressView()
                } else {
                    Label("测速", systemImage: "gauge.with.needle")
                }
            }
            .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: false))
            .disabled(testingAll)
        }
    }

    private func groupHeader(_ group: ProxyGroup) -> some View {
        HStack(alignment: .firstTextBaseline) {
            MonoLabel(text: group.name)
            Spacer()
            Text(group.type.uppercased())
                .font(.caption2.monospaced())
                .tracking(1)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 节点白卡行

    private func nodeList(_ group: ProxyGroup) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(group.members.enumerated()), id: \.offset) { index, member in
                if index > 0 {
                    Rectangle().fill(Theme.hairline(scheme))
                        .frame(height: 0.8)
                        .padding(.leading, 60)
                }
                nodeRow(group: group, member: member)
            }
        }
        .background(Theme.card(scheme),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Theme.hairline(scheme), lineWidth: 0.8))
        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.04), radius: 8, y: 2)
    }

    private func nodeRow(group: ProxyGroup, member: String) -> some View {
        let node = tunnel.proxies.nodes[member]
        let selected = group.now == member
        return Button {
            guard group.isSelectable else { return }
            Task { await tunnel.select(group: group.name, node: member) }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(Theme.grouped(scheme))
                    Text(String(member.prefix(1)))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.foreground(scheme))
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 3) {
                    Text(member)
                        .foregroundStyle(Theme.foreground(scheme))
                        .lineLimit(1)
                    if let node {
                        Text(node.type.uppercased())
                            .font(.caption2.monospaced())
                            .tracking(1)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.secondaryFill(scheme), in: Capsule())
                    }
                }
                Spacer()
                if let delay = node?.delay {
                    Text(delay > 0 ? "\(delay) ms" : "超时")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(delayColor(delay))
                }
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.foreground(scheme))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func delayColor(_ delay: Int) -> Color {
        if delay <= 0 { return .red }
        if delay < 200 { return .green }
        if delay < 500 { return .orange }
        return .red
    }

    private func testAll() async {
        testingAll = true
        defer { testingAll = false }
        let names = Array(tunnel.proxies.nodes.keys)
        await withTaskGroup(of: Void.self) { group in
            var iterator = names.makeIterator()
            // 并发上限 8，避免扩展被测速请求打满
            for _ in 0..<8 {
                guard let name = iterator.next() else { break }
                group.addTask { _ = await tunnel.testDelay(node: name) }
            }
            for await _ in group {
                if let name = iterator.next() {
                    group.addTask { _ = await tunnel.testDelay(node: name) }
                }
            }
        }
        await tunnel.refreshProxies()
    }
}
