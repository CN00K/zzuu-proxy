import SwiftUI
import NetworkExtension

struct HomeView: View {
    @EnvironmentObject private var store: SubscriptionStore
    @EnvironmentObject private var tunnel: TunnelManager
    @Environment(\.colorScheme) private var scheme
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    EditorialHeader(
                        section: "HOME", number: "01", title: "首页",
                        subtitle: store.selected?.name ?? "还没有订阅，先去订阅页导入")
                    pastelPanel
                    connectButton
                    modeSection
                    if let sub = store.selected { subscriptionCard(sub) }
                    if let error = tunnel.lastError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .pageBackground()
            .navigationBarHidden(true)
        }
    }

    // MARK: - 粉彩渐变面板 + 细网格 + 点阵地球 + 白色状态气泡

    private var pastelPanel: some View {
        ZStack(alignment: .bottomLeading) {
            Pastel.gradient
            GridPaper()
            DotMatrixGlobe()
                .frame(width: 210, height: 210)
                .offset(x: 128, y: -58)
            statusBubble
                .padding(16)
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 36, style: .continuous)
                .stroke(Theme.hairline(scheme), lineWidth: 0.8))
    }

    private var statusBubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(tunnel.isConnected ? Color.green : Theme.accentRed)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.headline)
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text("\(tunnel.traffic.connections) 连接")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: "globe").font(.subheadline)
                Text(tunnel.proxies.globalNow ?? "—")
                    .font(.subheadline).lineLimit(1)
            }
            .foregroundStyle(Theme.ink)
            HStack(spacing: 16) {
                Label(Format.rate(tunnel.traffic.downloadRate), systemImage: "arrow.down")
                Label(Format.rate(tunnel.traffic.uploadRate), systemImage: "arrow.up")
            }
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(Theme.ink.opacity(0.75))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.92),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: - 黑色胶囊大按钮

    private var connectButton: some View {
        Button {
            Task { await toggle() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "power")
                Text(connectTitle)
                Image(systemName: "arrow.up.right")
                    .foregroundStyle(Theme.accentRed)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: true))
        .disabled(busy || store.selected == nil)
    }

    private var connectTitle: String {
        if store.selected == nil { return "先导入订阅" }
        switch tunnel.status {
        case .connected: return "断开"
        case .connecting, .reasserting: return "连接中…"
        case .disconnecting: return "断开中…"
        default: return "连接"
        }
    }

    private var statusTitle: String {
        switch tunnel.status {
        case .connected: return "已连接"
        case .connecting, .reasserting: return "连接中…"
        case .disconnecting: return "断开中…"
        default: return store.selected == nil ? "先导入订阅" : "未连接"
        }
    }

    // MARK: - 模式胶囊组

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(text: "Mode / 代理模式")
            HStack(spacing: 8) {
                ForEach(ProxyMode.allCases) { mode in
                    Button(mode.title) {
                        Task { await tunnel.setMode(mode) }
                    }
                    .buttonStyle(PaperCapsuleButtonStyle(
                        primary: tunnel.mode == mode, large: false, fillWidth: true))
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: - 订阅白卡

    private func subscriptionCard(_ sub: Subscription) -> some View {
        PaperCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(sub.name).font(.headline)
                        .foregroundStyle(Theme.foreground(scheme))
                    Spacer()
                    if let expire = sub.expireDate {
                        Text("到期 \(Format.date(expire))")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if sub.total > 0 {
                    HStack(alignment: .firstTextBaseline) {
                        Text("剩余 \(Format.bytes(sub.remainingBytes)) / \(Format.bytes(sub.total))")
                            .font(.subheadline.monospacedDigit())
                        Spacer()
                        Text(percentText(sub))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.grouped(scheme))
                            Capsule()
                                .fill(Theme.foreground(scheme))
                                .frame(width: geo.size.width * usedFraction(sub))
                        }
                    }
                    .frame(height: 4)
                } else {
                    Text("已用 \(Format.bytes(sub.usedBytes))")
                        .font(.subheadline.monospacedDigit())
                }
            }
        }
    }

    private func usedFraction(_ sub: Subscription) -> Double {
        guard sub.total > 0 else { return 0 }
        return min(max(Double(sub.usedBytes) / Double(sub.total), 0), 1)
    }

    private func percentText(_ sub: Subscription) -> String {
        String(format: "%.0f%%", usedFraction(sub) * 100)
    }

    private func toggle() async {
        busy = true
        defer { busy = false }
        if tunnel.isConnected || tunnel.status == .connecting {
            tunnel.stop()
        } else if let sub = store.selected {
            await tunnel.start(subscription: sub)
        }
    }
}
