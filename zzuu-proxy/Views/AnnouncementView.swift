import SwiftUI

/// 公告卡（对齐预览图）：纸感白卡大圆角、NOTICE 等宽页眉+红橙点与编号、
/// 发丝线、大标题、正文、日期、底部双胶囊。
struct AnnouncementCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    let announcement: AnnouncementService.Announcement
    /// 左按钮文案（弹窗「稍后再说」/ 回看「关闭」）
    var dismissText = "稍后再说"
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Theme.brandAccent(scheme, seed)).frame(width: 7, height: 7)
                Text("NOTICE / 公告")
                    .font(.caption.monospaced()).tracking(2)
                    .foregroundStyle(Theme.foreground(scheme))
                Spacer()
                Text("01")
                    .font(.title3.monospaced().weight(.bold))
                    .foregroundStyle(Theme.brandAccent(scheme, seed))
            }
            Rectangle().fill(Theme.foreground(scheme).opacity(0.85)).frame(height: 1)
            Text(announcement.title)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(Theme.foreground(scheme))
                .fixedSize(horizontal: false, vertical: true)
            Text(announcement.body)
                .font(.body)
                .foregroundStyle(Theme.foreground(scheme).opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            if let date = announcement.date, !date.isEmpty {
                Text(date)
                    .font(.caption.monospaced()).tracking(1)
                    .foregroundStyle(Theme.secondaryText(scheme))
            }
            HStack(spacing: 10) {
                Button(dismissText) { onDismiss() }
                    .buttonStyle(PaperCapsuleButtonStyle(primary: false, large: true,
                                                         fillWidth: true))
                if let url = announcement.linkURL {
                    Link(destination: url) {
                        HStack(spacing: 5) {
                            Text(announcement.buttonText ?? "查看")
                            Image(systemName: "arrow.up.right")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Theme.onActive(scheme, seed))
                        }
                    }
                    .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: true,
                                                         fillWidth: true))
                    .simultaneousGesture(TapGesture().onEnded { onDismiss() })
                } else {
                    Button(announcement.buttonText ?? "知道了") { onDismiss() }
                        .buttonStyle(PaperCapsuleButtonStyle(primary: true, large: true,
                                                             fillWidth: true))
                }
            }
            .padding(.top, 2)
        }
        .padding(22)
        .frame(maxWidth: 420)
        .background(Theme.card(scheme),
                    in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
            .stroke(Theme.hairline(scheme), lineWidth: 0.8))
        .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.12),
                radius: 24, y: 8)
    }
}
