import SwiftUI

/// 纸感编辑风（2026-12-19 老大定，风格参照 challmy/Sharkode，只学规范不拷代码素材）：
/// 纸白 #F8F7F3 底、墨 #1B1B1B 字、红橙小面积点缀；深色模式纸墨互换。
enum Theme {
    static let paper = Color(red: 0.973, green: 0.969, blue: 0.953)
    static let ink = Color(white: 0.105)
    /// 红橙点缀：编号、圆点、箭头，只小面积用。
    static let accentRed = Color(red: 1.0, green: 0.32, blue: 0.16)

    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? ink : paper
    }

    /// 主前景：浅色为墨，深色为纸。
    static func foreground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? paper : ink
    }

    /// 白卡：浅色纯白，深色纸色 7% 浮起。
    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : .white
    }

    /// 浅灰分组底。
    static func grouped(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.05)
            : Color(red: 0.937, green: 0.929, blue: 0.910)
    }

    /// 发丝描边：主色 7%–12%。
    static func hairline(_ scheme: ColorScheme) -> Color {
        foreground(scheme).opacity(scheme == .dark ? 0.14 : 0.09)
    }

    /// 次级按钮底：黑 5.5%（深色反转为纸 10%）。
    static func secondaryFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? paper.opacity(0.10) : ink.opacity(0.055)
    }

    // 兼容旧调用名
    static func accent(_ scheme: ColorScheme) -> Color { foreground(scheme) }
    static func onAccent(_ scheme: ColorScheme) -> Color { background(scheme) }
    static func cardBorder(_ scheme: ColorScheme) -> Color { hairline(scheme) }
}

// MARK: - 编辑式页眉

/// 顶部等宽大写标签「ZZUU-PROXY / HOME」+ 右侧红橙编号 + 发丝线 + 大号粗体中文标题。
struct EditorialHeader: View {
    @Environment(\.colorScheme) private var scheme
    let section: String
    var number: String? = nil
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("ZZUU-PROXY / \(section)")
                    .font(.caption.monospaced())
                    .tracking(2)
                    .foregroundStyle(.secondary)
                Spacer()
                if let number {
                    Text(number)
                        .font(.caption.monospaced().weight(.semibold))
                        .tracking(2)
                        .foregroundStyle(Theme.accentRed)
                } else {
                    Circle().fill(Theme.accentRed).frame(width: 6, height: 6)
                }
            }
            Rectangle()
                .fill(Theme.foreground(scheme).opacity(0.85))
                .frame(height: 1)
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Theme.foreground(scheme))
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 等宽大写小标签（分组头等）。
struct MonoLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption.monospaced())
            .tracking(2)
            .foregroundStyle(.secondary)
    }
}

// MARK: - 胶囊按钮

/// 胶囊按钮：primary 墨底纸字，secondary 浅灰底墨字；按下 opacity 0.74，禁用 0.4。
struct PaperCapsuleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    var primary = true
    var large = false
    var fillWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .font(large ? .headline.weight(.medium) : .subheadline.weight(.medium))
            .padding(.horizontal, primary ? 21 : 12)
            .frame(minHeight: large ? 50 : 40)
            .foregroundStyle(primary ? Theme.background(scheme) : Theme.foreground(scheme))
            .background(primary ? Theme.foreground(scheme) : Theme.secondaryFill(scheme),
                        in: Capsule())
            .opacity(configuration.isPressed ? 0.74 : (isEnabled ? 1 : 0.4))
    }
}

// MARK: - 卡片

/// 白卡：连续圆角、发丝描边、极轻阴影。
struct PaperCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card(scheme),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Theme.hairline(scheme), lineWidth: 0.8))
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.04), radius: 8, y: 2)
    }
}

/// 旧名兼容，内部即 PaperCard。
struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View { PaperCard { content } }
}

// MARK: - 点阵母题与细网格（自有绘制）

/// 点阵地球：规则点阵落在圆内，点径随经线带变化，右下一点红橙。
struct DotMatrixGlobe: View {
    var dotColor: Color = Theme.ink
    var body: some View {
        Canvas { context, size in
            let cols = 22
            let rows = 22
            let cx = size.width / 2
            let cy = size.height / 2
            let radius = min(size.width, size.height) / 2
            for row in 0..<rows {
                for col in 0..<cols {
                    let nx = (Double(col) / Double(cols - 1)) * 2 - 1
                    let ny = (Double(row) / Double(rows - 1)) * 2 - 1
                    let d2 = nx * nx + ny * ny
                    guard d2 <= 1 else { continue }
                    let band = 0.55 + 0.45 * cos(nx * .pi / 2)
                    let edge = 1 - d2 * 0.35
                    let r = max(0.8, radius / Double(cols) * 0.62 * band * edge)
                    let x = cx + nx * radius
                    let y = cy + ny * radius
                    let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: rect),
                                 with: .color(dotColor.opacity(0.10 + 0.26 * band)))
                }
            }
            let mx = cx + radius * 0.52
            let my = cy + radius * 0.38
            let mr = max(3.0, radius * 0.045)
            context.fill(Path(ellipseIn: CGRect(x: mx - mr, y: my - mr,
                                                width: mr * 2, height: mr * 2)),
                         with: .color(Theme.accentRed))
        }
    }
}

/// 细网格纸纹理。
struct GridPaper: View {
    var lineColor: Color = .white.opacity(0.35)
    var spacing: CGFloat = 24
    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = spacing
            while x < size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += spacing
            }
            var y: CGFloat = spacing
            while y < size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }
            context.stroke(path, with: .color(lineColor), lineWidth: 0.6)
        }
    }
}

/// 粉彩渐变（蓝→粉→紫），首页面板用。
enum Pastel {
    static let gradient = LinearGradient(
        colors: [
            Color(red: 0.66, green: 0.78, blue: 0.94),
            Color(red: 0.95, green: 0.78, blue: 0.85),
            Color(red: 0.80, green: 0.75, blue: 0.95),
        ],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

// MARK: - 页面底

struct PageBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(Theme.background(scheme).ignoresSafeArea())
    }
}

extension View {
    func pageBackground() -> some View { modifier(PageBackground()) }
}
