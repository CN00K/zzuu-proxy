import SwiftUI

struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("hideVPNIcon") private var hideVPNIcon = false
    @AppStorage("logLevel") private var logLevel = "info"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    EditorialHeader(section: "SETTINGS", number: "03", title: "设置")
                    appearanceSection
                    kernelSection
                    aboutSection
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 96)
            }
            .pageBackground()
            .navigationBarHidden(true)
        }
    }

    // MARK: - 分组

    private var appearanceSection: some View {
        section(label: "Appearance / 外观") {
            VStack(alignment: .leading, spacing: 12) {
                row(icon: "circle.lefthalf.filled", title: "外观模式")
                HStack(spacing: 8) {
                    appearanceButton("跟随系统", value: "system")
                    appearanceButton("浅色", value: "light")
                    appearanceButton("深色", value: "dark")
                }
            }
            .padding(16)
        }
    }

    private func appearanceButton(_ title: String, value: String) -> some View {
        Button(title) { appearance = value }
            .buttonStyle(PaperCapsuleButtonStyle(
                primary: appearance == value, large: false, fillWidth: true))
            .frame(maxWidth: .infinity)
    }

    private var kernelSection: some View {
        section(label: "Kernel / 内核") {
            VStack(spacing: 0) {
                HStack {
                    row(icon: "list.bullet.rectangle", title: "日志等级")
                    Spacer()
                    Picker("日志等级", selection: $logLevel) {
                        Text("静默").tag("silent")
                        Text("错误").tag("error")
                        Text("警告").tag("warning")
                        Text("信息").tag("info")
                        Text("调试").tag("debug")
                    }
                    .pickerStyle(.menu)
                    .tint(Theme.foreground(scheme))
                }
                .padding(16)
                divider
                HStack {
                    row(icon: "eye.slash", title: "隐藏 VPN 图标")
                    Spacer()
                    Toggle("", isOn: $hideVPNIcon)
                        .labelsHidden()
                        .tint(Theme.foreground(scheme))
                }
                .padding(16)
                divider
                Text("日志等级与隐藏图标在下次连接时生效")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
    }

    private var aboutSection: some View {
        section(label: "About / 关于") {
            VStack(spacing: 0) {
                HStack {
                    row(icon: "info.circle", title: "版本")
                    Spacer()
                    Text(versionText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                divider
                HStack {
                    row(icon: "cpu", title: "内核")
                    Spacer()
                    Text("Mihomo（ProjectClash）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                divider
                Text("zzuu-proxy 是开源免费的 iOS 代理客户端，GPL-3.0。全部功能免费，无内购无订阅。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
    }

    // MARK: - 行与容器

    private func section<Content: View>(label: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            MonoLabel(text: label)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card(scheme),
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Theme.hairline(scheme), lineWidth: 0.8))
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.04), radius: 8, y: 2)
        }
    }

    /// 墨色单色图标 + 标题。
    private func row(icon: String, title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.foreground(scheme))
                .frame(width: 32, height: 32)
                .background(Theme.grouped(scheme),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(title)
                .foregroundStyle(Theme.foreground(scheme))
        }
    }

    private var divider: some View {
        Rectangle().fill(Theme.hairline(scheme))
            .frame(height: 0.8)
            .padding(.leading, 60)
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }
}
