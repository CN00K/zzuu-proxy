import SwiftUI

/// 强调色种子（学 prism_ui 单种子生成整套主题的思路，只学规格不拷代码）：
/// 一颗种子派生强调/填充/控件三组 token，深浅各一套、纸感色系。
/// 默认红橙与既有定版逐值一致（浅红橙点缀+墨填充，深鼠尾草）；
/// 其余种子浅色强调对纸底对比度 ≥5.5、深色对墨绿黑底 ≥9，
/// 填充上的字对比度 ≥6.7。语义色（延迟绿黄红/错误红）不跟随种子。
enum AccentSeed: String, CaseIterable, Identifiable {
    case redOrange
    case sage
    case indigo
    case ochre
    case ink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .redOrange: return "红橙"
        case .sage: return "鼠尾草"
        case .indigo: return "靛蓝"
        case .ochre: return "赭石"
        case .ink: return "墨"
        }
    }

    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }

    /// 小面积强调：编号、圆点、箭头、选中描边、折线
    func accent(_ scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.redOrange, .light): return Theme.accentRed
        case (.redOrange, .dark): return Theme.sage
        case (.sage, .light): return Self.hex(0x4A6B45)
        case (.sage, .dark): return Theme.sage
        case (.indigo, .light): return Self.hex(0x3B4A8C)
        case (.indigo, .dark): return Self.hex(0xA8B4E8)
        case (.ochre, .light): return Self.hex(0x8A5A14)
        case (.ochre, .dark): return Self.hex(0xE0B36A)
        case (.ink, .light): return Theme.ink
        case (.ink, .dark): return Theme.darkForeground
        @unknown default: return Theme.accentRed
        }
    }

    /// 选中/主按钮填充（胶囊、模式、tab 指示器、配置卡）
    func fill(_ scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.redOrange, .light), (.ink, .light): return Theme.ink
        case (.redOrange, .dark), (.sage, .dark): return Theme.sage
        case (.sage, .light): return Self.hex(0x3E5C3A)
        case (.indigo, .light): return Self.hex(0x2E3A6E)
        case (.indigo, .dark): return Self.hex(0xA8B4E8)
        case (.ochre, .light): return Self.hex(0x7A4E10)
        case (.ochre, .dark): return Self.hex(0xE0B36A)
        case (.ink, .dark): return Theme.darkForeground
        @unknown default: return Theme.ink
        }
    }

    /// fill 上的字：浅色纸白，深色墨绿黑
    func onFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Theme.darkBackground : Theme.paper
    }

    /// 设置页色板圆点（浅/深各一颗）
    var swatchLight: Color { accent(.light) }
    var swatchDark: Color { accent(.dark) }
}

private struct AccentSeedKey: EnvironmentKey {
    static let defaultValue = AccentSeed.redOrange
}

extension EnvironmentValues {
    var accentSeed: AccentSeed {
        get { self[AccentSeedKey.self] }
        set { self[AccentSeedKey.self] = newValue }
    }
}

/// 纸感编辑风（2026-12-19 老大定，风格参照 challmy/Sharkode，只学规范不拷代码素材）：
/// 浅色纸白 #F8F7F3 底、墨 #1B1B1B 字、红橙 #FF5229 小面积点缀；
/// 深色走纸感墨色：深墨绿黑底、纸白字、卡片深一号、墨绿强调转浅鼠尾草，
/// 与浅色同一套语言，不是纯黑蓝。
enum Theme {
    static let paper = Color(red: 0.973, green: 0.969, blue: 0.953)
    static let ink = Color(white: 0.105)
    /// 红橙点缀：编号、圆点、箭头，只小面积用。
    static let accentRed = Color(red: 1.0, green: 0.32, blue: 0.16)

    // 深色色板（纸感墨色）
    /// 深墨绿黑底 #101613
    static let darkBackground = Color(red: 0.063, green: 0.086, blue: 0.075)
    /// 卡片深一号 #0C100E，靠发丝边框与底分开
    static let darkCard = Color(red: 0.047, green: 0.063, blue: 0.055)
    /// 分组/次级面 #1A211C
    static let darkGrouped = Color(red: 0.102, green: 0.129, blue: 0.110)
    /// 纸白字 #F2F0E9
    static let darkForeground = Color(red: 0.949, green: 0.941, blue: 0.914)
    /// 浅鼠尾草强调 #A9C6A4
    static let sage = Color(red: 0.663, green: 0.776, blue: 0.643)

    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkBackground : paper
    }

    /// 主前景：浅色为墨，深色为纸白。
    static func foreground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkForeground : ink
    }

    /// 次级字：纸白/墨降透。
    static func secondaryText(_ scheme: ColorScheme) -> Color {
        foreground(scheme).opacity(scheme == .dark ? 0.62 : 0.55)
    }

    /// 品牌强调：跟随强调色种子（默认浅色红橙、深色浅鼠尾草，图表同色系）。
    static func brandAccent(_ scheme: ColorScheme, _ seed: AccentSeed) -> Color {
        seed.accent(scheme)
    }

    /// 选中/主按钮填充：跟随种子（默认浅色墨底、深色鼠尾草底）。
    static func activeFill(_ scheme: ColorScheme, _ seed: AccentSeed) -> Color {
        seed.fill(scheme)
    }

    /// activeFill 上的字：浅色纸白，深色墨绿黑。
    static func onActive(_ scheme: ColorScheme, _ seed: AccentSeed) -> Color {
        seed.onFill(scheme)
    }

    /// 开关等控件 tint：跟随种子填充色（默认浅色墨、深色鼠尾草）。
    static func controlTint(_ scheme: ColorScheme, _ seed: AccentSeed) -> Color {
        seed.fill(scheme)
    }

    /// 白卡：浅色纯白，深色深一号墨绿黑。
    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkCard : .white
    }

    /// 分组底：浅色浅灰，深色墨绿灰。
    static func grouped(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? darkGrouped
            : Color(red: 0.937, green: 0.929, blue: 0.910)
    }

    /// 发丝描边：主色 7%–14%。
    static func hairline(_ scheme: ColorScheme) -> Color {
        foreground(scheme).opacity(scheme == .dark ? 0.14 : 0.09)
    }

    /// 次级按钮底：黑 5.5%（深色纸白 10%）。
    static func secondaryFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkForeground.opacity(0.10) : ink.opacity(0.055)
    }

    /// 首页面板文字：浅色墨，深色纸白。
    static func panelForeground(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkForeground : ink
    }

    /// 首页面板胶囊气泡底：浅色白，深色墨绿黑半透。
    static func panelBubble(_ scheme: ColorScheme, strong: Bool = false) -> Color {
        scheme == .dark
            ? darkBackground.opacity(strong ? 0.55 : 0.38)
            : Color.white.opacity(strong ? 0.85 : 0.45)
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
    @Environment(\.accentSeed) private var seed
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
                    .foregroundStyle(Theme.secondaryText(scheme))
                Spacer()
                if let number {
                    Text(number)
                        .font(.caption.monospaced().weight(.semibold))
                        .tracking(2)
                        .foregroundStyle(Theme.brandAccent(scheme, seed))
                } else {
                    Circle().fill(Theme.brandAccent(scheme, seed)).frame(width: 6, height: 6)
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
                    .foregroundStyle(Theme.secondaryText(scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 等宽大写小标签（分组头等）。
struct MonoLabel: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption.monospaced())
            .tracking(2)
            .foregroundStyle(Theme.secondaryText(scheme))
    }
}

// MARK: - 胶囊按钮

/// 统一按压反馈（学 prism_ui press 规格思路，只学参数不拷代码）：
/// 主要按钮/卡片/tab 按压缩放到约 0.97 + 轻高亮，弹簧回弹；
/// 列表行传 scale 0.99 + highlight 整行高亮，小图标传 0.90。
/// 减弱动态效果时不缩放，只保留透明度变化。纸感实色，不上玻璃。
struct PaperPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    var highlight = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        return configuration.label
            .overlay {
                if highlight {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Theme.foreground(scheme).opacity(pressed ? 0.07 : 0))
                }
            }
            .scaleEffect(pressed && !reduceMotion ? scale : 1)
            .opacity(pressed ? 0.86 : 1)
            .brightness(pressed ? (scheme == .dark ? 0.05 : -0.03) : 0)
            .animation(reduceMotion ? .easeOut(duration: 0.12)
                                    : .spring(response: 0.28, dampingFraction: 0.82),
                       value: pressed)
    }
}

/// 胶囊按钮：primary 墨底纸字，secondary 浅灰底墨字；
/// 按下缩放 0.97 + opacity 0.82（与 PaperPress 同规格），禁用 0.4。
struct PaperCapsuleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var primary = true
    var large = false
    var fillWidth = false
    /// 卡片背景特殊前景（如极光夜幕白胶囊墨字）时覆盖填充/字色
    var fillOverride: Color? = nil
    var textOverride: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .font(large ? .headline.weight(.medium) : .subheadline.weight(.medium))
            .padding(.horizontal, primary ? 21 : 12)
            .frame(minHeight: large ? 50 : 40)
            .foregroundStyle(textOverride
                ?? (primary ? Theme.onActive(scheme, seed) : Theme.foreground(scheme)))
            .background(fillOverride
                ?? (primary ? Theme.activeFill(scheme, seed) : Theme.secondaryFill(scheme)),
                        in: Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : (isEnabled ? 1 : 0.4))
            .animation(reduceMotion ? .easeOut(duration: 0.12)
                                    : .spring(response: 0.28, dampingFraction: 0.82),
                       value: configuration.isPressed)
    }
}

// MARK: - 骨架屏（纸感）

/// 骨架条：分组底色圆角条，缓慢呼吸（1.1 秒往返）不闪烁；
/// 减弱动态效果时静止。只占位示意结构，不编造数据。
struct PaperSkeletonBar: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var width: CGFloat? = nil
    var height: CGFloat = 12
    @State private var breathing = false

    var body: some View {
        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
            .fill(Theme.foreground(scheme).opacity(scheme == .dark ? 0.16 : 0.10))
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .opacity(reduceMotion ? 0.75 : (breathing ? 0.55 : 1))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    breathing = true
                }
            }
    }
}

/// 节点列表骨架：与真实节点卡同形（旗位 + 名称/协议两行 + 右侧延迟位），
/// 连接后内核快照未回来、订阅导入下载中时占位。
struct NodeListSkeleton: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    var rows = 5

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rows, id: \.self) { index in
                HStack(spacing: 12) {
                    PaperSkeletonBar(width: 28, height: 20)
                    VStack(alignment: .leading, spacing: 6) {
                        PaperSkeletonBar(width: [150, 118, 168, 132, 144][index % 5],
                                         height: 13)
                        PaperSkeletonBar(width: 52, height: 9)
                    }
                    Spacer()
                    PaperSkeletonBar(width: 46, height: 11)
                    PaperSkeletonBar(width: 20, height: 20)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                if index < rows - 1 {
                    Rectangle().fill(Theme.hairline(scheme))
                        .frame(height: 0.8).padding(.leading, 54)
                }
            }
        }
        .background(Theme.card(scheme),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .stroke(Theme.hairline(scheme), lineWidth: 0.8))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载节点")
    }
}

/// 连接详情骨架：与真实连接卡同形（目标行 + 链路行 + 流量行）。
struct ConnectionListSkeleton: View {
    var rows = 4

    var body: some View {
        VStack(spacing: 8) {
            ForEach(0..<rows, id: \.self) { index in
                PaperCard(radius: 16, padding: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            PaperSkeletonBar(width: [190, 150, 210, 165][index % 4],
                                             height: 13)
                            Spacer()
                            PaperSkeletonBar(width: 34, height: 11)
                        }
                        PaperSkeletonBar(width: 130, height: 10)
                        PaperSkeletonBar(width: 170, height: 10)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在加载连接")
    }
}

// MARK: - 卡片

/// 白卡：连续圆角、发丝描边、极轻阴影。
struct PaperCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    var radius: CGFloat = 20
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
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

/// 点阵地球（正射投影）：以当前节点地区为中心经度，大陆轮廓为自备粗多边形，
/// 网格采样点预计算一次；球体靠面板右侧并裁到右边缘，左侧点淡出不压文字，
/// 红橙定位点按地区代表坐标投影落在地图上。
struct DotMatrixGlobe: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    /// 地区代表坐标（经度, 纬度）；nil 时以亚洲为中心且不画定位点
    var region: (lon: Double, lat: Double)? = nil
    /// 背景方案覆盖色（水墨/极光）；nil 时用默认粉彩配色
    var dotColor: Color? = nil
    var markerColor: Color? = nil
    var haloColor: Color? = nil
    var alphaScale: Double = 1

    private static let polygons: [[(Double, Double)]] = [
        [(-168,66),(-166,61),(-161,58),(-156,57),(-152,59),(-146,60),(-140,60),(-139,66),
        (-136,69),(-130,70),(-122,70),(-114,68),(-106,68),(-98,69),(-92,66),(-88,64),
        (-85,66),(-82,62),(-79,62),(-78,58),(-77,55),(-72,58),(-68,58),(-65,60),(-62,58),
        (-60,52),(-64,49),(-66,45),(-69,44),(-71,41),(-74,40),(-76,37),(-76,35),(-79,33),
        (-81,31),(-81,26),(-82,28),(-84,30),(-87,30),(-89,29),(-92,29),(-95,29),(-97,27),
        (-97,24),(-96,20),(-94,18),(-91,19),(-90,21),(-88,21),(-88,17),(-86,16),(-83,15),
        (-83,10),(-79,9),(-77,8),(-80,8),(-83,9),(-86,12),(-90,14),(-94,16),(-97,16),
        (-102,18),(-105,20),(-108,23),(-110,24),(-112,29),(-114,31),(-117,33),(-121,35),
        (-123,38),(-124,42),(-124,47),(-127,50),(-131,55),(-135,58),(-140,60),(-146,61),
        (-152,58),(-158,56),(-162,59),(-166,60),(-168,66)],
        [(-58,64),(-53,66),(-55,70),(-58,73),(-62,76),(-68,78),(-60,80),(-45,80),(-32,82),
        (-22,80),(-20,76),(-22,72),(-28,70),(-32,68),(-40,64),(-48,61),(-53,60),(-56,62),(-58,64)],
        [(-77,7),(-75,10),(-72,12),(-68,11),(-64,10),(-60,9),(-55,6),(-52,5),(-50,1),
        (-44,-2),(-38,-5),(-35,-8),(-38,-13),(-39,-17),(-41,-23),(-47,-25),(-50,-29),
        (-53,-33),(-57,-38),(-62,-39),(-65,-41),(-65,-45),(-67,-49),(-68,-52),(-68,-55),
        (-71,-54),(-73,-50),(-73,-44),(-72,-38),(-71,-32),(-70,-25),(-70,-18),(-75,-15),
        (-77,-12),(-80,-6),(-80,-1),(-77,3),(-77,7)],
        [(-6,35),(0,36),(10,37),(11,34),(15,32),(20,32),(25,32),(30,31),(32,31),(34,28),
        (35,24),(37,22),(38,20),(40,16),(43,12),(46,11),(48,11),(51,12),(51,10),(48,6),
        (42,-1),(40,-6),(40,-11),(39,-16),(36,-20),(35,-24),(33,-27),(29,-31),(26,-34),
        (20,-35),(17,-33),(15,-28),(13,-23),(12,-18),(13,-13),(13,-8),(9,-1),(9,4),
        (4,6),(-2,5),(-7,4),(-12,8),(-16,12),(-17,16),(-17,20),(-16,24),(-14,27),
        (-10,31),(-6,35)],
        [(-9,43),(-9,37),(-6,36),(-2,37),(0,39),(3,42),(6,43),(8,44),(10,44),(12,44),
        (14,45),(18,41),(16,40),(16,38),(18,40),(20,40),(23,37),(24,38),(26,38),(27,37),
        (30,36),(36,36),(36,33),(35,31),(34,28),(38,21),(40,16),(43,12),(45,12),(49,14),
        (53,16),(55,17),(58,20),(59,22),(57,26),(52,26),(50,27),(48,29),(50,25),(54,24),
        (56,26),(57,27),(61,25),(64,25),(67,24),(69,22),(72,20),(73,16),(75,12),(77,8),
        (80,10),(80,13),(82,16),(85,19),(88,22),(91,22),(92,20),(92,16),(94,17),(96,16),
        (98,13),(99,8),(100,6),(101,3),(103,1),(104,2),(103,5),(101,8),(100,12),(99,15),
        (98,16),(97,20),(95,23),(94,24),(92,26),(89,27),(86,28),(82,30),(79,31),(76,34),
        (74,37),(71,38),(68,38),(65,39),(60,41),(55,42),(52,44),(50,46),(48,47),(44,47),
        (40,47),(38,46),(35,45),(32,46),(29,45),(28,43),(24,43),(21,44),(19,45),(16,45),
        (14,46),(12,47),(10,47),(7,48),(5,48),(2,49),(0,49),(-2,49),(-2,47),(-1,46),
        (-2,44),(-5,44),(-8,44),(-9,43)],
        [(-5,50),(0,51),(2,53),(5,53),(7,54),(8,55),(8,57),(6,58),(5,59),(5,61),(7,63),
        (10,65),(13,67),(16,68),(19,69),(24,71),(30,70),(35,68),(40,66),(45,68),(50,69),
        (55,68),(60,69),(66,69),(72,72),(78,72),(85,73),(92,75),(100,77),(108,74),
        (113,73),(120,73),(128,72),(136,72),(144,72),(152,70),(158,70),(163,69),(169,67),
        (176,65),(178,66),(173,64),(168,64),(162,60),(160,55),(157,51),(155,53),(151,59),
        (147,60),(143,55),(141,52),(142,50),(140,46),(138,44),(135,43),(132,43),(130,42),
        (128,39),(127,40),(126,41),(124,40),(122,39),(121,38),(120,35),(121,32),(120,29),
        (118,25),(115,23),(112,22),(110,20),(108,18),(108,15),(109,12),(107,9),(105,9),
        (104,8),(103,5),(101,8),(100,12),(99,15),(98,16),(97,20),(95,23),(94,24),(92,26),
        (89,27),(86,28),(82,30),(79,31),(76,34),(74,37),(71,38),(68,38),(65,39),(60,41),
        (55,42),(52,44),(50,46),(48,47),(44,47),(40,47),(38,46),(35,45),(32,46),(29,45),
        (28,43),(24,43),(21,44),(19,45),(16,45),(14,46),(12,47),(10,47),(7,48),(5,48),
        (2,49),(0,49),(-2,49),(-5,50)],
        [(-5,50),(-3,53),(-5,55),(-3,57),(-1,56),(0,53),(1,51),(-1,50),(-4,50),(-5,50)],
        [(126.3,34.7),(127.5,34.6),(128.2,35.1),(129.2,35.2),(129.4,36.8),(128.6,38.3),
        (128.2,39.5),(127.4,39.8),(126.6,38.8),(126.2,37.7),(126.4,36.8),(126.1,35.8),(126.3,34.7)],
        [(130,31),(132,33),(134,34),(137,35),(139,36),(140,37),(141,39),(141,41),(142,43),
        (143,43),(144,44),(142,45),(141,44),(140,42),(140,39),(139,37),(136,35),(133,34),
        (131,33),(130,32),(130,31)],
        [(109,1),(110,3),(113,4),(117,6),(119,2),(118,-2),(116,-3),(112,-3),(110,-1),(109,1)],
        [(95,5),(98,3),(101,0),(104,-3),(106,-6),(104,-5),(101,-2),(98,1),(96,4),(95,5)],
        [(131,-1),(135,-2),(140,-3),(145,-5),(148,-8),(150,-10),(147,-9),(143,-8),(138,-7),
        (134,-4),(131,-2),(131,-1)],
        [(113,-22),(114,-28),(115,-34),(118,-35),(122,-34),(126,-32),(130,-32),(133,-32),
        (136,-35),(138,-36),(140,-38),(144,-38),(147,-38),(150,-37),(153,-31),(153,-27),
        (151,-24),(149,-20),(146,-19),(144,-15),(142,-11),(142,-14),(141,-17),(140,-18),
        (136,-16),(136,-12),(133,-12),(130,-13),(127,-14),(124,-16),(121,-18),(117,-20),
        (114,-22),(113,-22)],
        [(167,-45),(169,-44),(171,-42),(173,-40),(174,-38),(176,-37),(178,-37),(176,-39),
        (175,-41),(173,-42),(171,-44),(168,-46),(167,-45)],
        [(120,18),(121,16),(122,14),(122,12),(121,10),(122,8),(124,8),(125,9),(124,11),
        (122,13),(121,15),(120,17),(120,18)],
        [(44,-16),(47,-15),(50,-17),(49,-20),(47,-24),(45,-25),(44,-22),(43,-19),(44,-16)],
    ]

    /// 陆地采样点（经度, 纬度），进程内只算一次
    private static let landPoints: [(Double, Double)] = {
        var points: [(Double, Double)] = []
        var lat = -58.0
        while lat <= 84 {
            let lonStep = 1.7 / max(cos(lat * .pi / 180), 0.35)
            var lon = -180.0
            while lon <= 180 {
                if polygons.contains(where: { inside(lon: lon, lat: lat, polygon: $0) }) {
                    points.append((lon, lat))
                }
                lon += lonStep
            }
            lat += 1.7
        }
        return points
    }()

    private static func inside(lon: Double, lat: Double,
                               polygon: [(Double, Double)]) -> Bool {
        var result = false
        for i in polygon.indices {
            let (x1, y1) = polygon[i]
            let (x2, y2) = polygon[(i + 1) % polygon.count]
            if (y1 > lat) != (y2 > lat) {
                let x = x1 + (lat - y1) * (x2 - x1) / (y2 - y1)
                if lon < x { result.toggle() }
            }
        }
        return result
    }

    var body: some View {
        Canvas { context, size in
            let centerLon = region?.lon ?? 105
            let centerLat = min(max(region?.lat ?? 22, -5), 40)
            let lo0 = centerLon * .pi / 180
            let la0 = centerLat * .pi / 180
            // 中心别太靠右：旧版 0.80+大半径把地区定位点推到右缘稀疏海域，
            // 看着像落在太平洋；0.72 让地区陆地在面板内看得见
            let cx = size.width * 0.72
            let cy = size.height * 0.46
            let radius = size.height * 0.60
            let dotR = min(max(radius / 95, 1.0), 1.7)
            let dotColor = dotColor ?? (scheme == .dark
                ? Color(red: 0.66, green: 0.78, blue: 0.64)
                : Color(red: 0.16, green: 0.18, blue: 0.55))
            func project(lon: Double, lat: Double) -> (CGPoint, Double) {
                let lo = lon * .pi / 180
                let la = lat * .pi / 180
                let cosc = sin(la0) * sin(la)
                    + cos(la0) * cos(la) * cos(lo - lo0)
                let x = cx + radius * cos(la) * sin(lo - lo0)
                let y = cy - radius * (cos(la0) * sin(la)
                    - sin(la0) * cos(la) * cos(lo - lo0))
                return (CGPoint(x: x, y: y), cosc)
            }
            for (lon, lat) in Self.landPoints {
                let (point, cosc) = project(lon: lon, lat: lat)
                guard cosc > 0.02,
                      point.x > -4, point.x < size.width + 4,
                      point.y > -4, point.y < size.height + 4 else { continue }
                // 左侧文字区淡出，球缘淡出，避免条纹感
                let leftFade = min(max((point.x / size.width - 0.34) / 0.42, 0), 1)
                let limbFade = min(max(cosc / 0.28, 0), 1)
                let alpha = (0.05 + 0.50 * leftFade) * limbFade * alphaScale
                guard alpha > 0.02 else { continue }
                let rect = CGRect(x: point.x - dotR, y: point.y - dotR,
                                  width: dotR * 2, height: dotR * 2)
                context.fill(Path(ellipseIn: rect),
                             with: .color(dotColor.opacity(alpha)))
            }
            if let region {
                let (point, cosc) = project(lon: region.lon, lat: region.lat)
                if cosc > 0.05 {
                    let halo = CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
                    context.fill(Path(ellipseIn: halo),
                                 with: .color(haloColor
                                     ?? (scheme == .dark ? Theme.darkBackground : Color.white).opacity(0.85)))
                    let core = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: core),
                                 with: .color(markerColor ?? Theme.brandAccent(scheme, seed)))
                }
            }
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

/// 粉彩渐变（蓝→粉→紫），首页面板用；深色压暗同色系（降饱和变深，不刺眼）。
enum Pastel {
    static func gradient(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(
            colors: scheme == .dark
                ? [
                    Color(red: 0.16, green: 0.22, blue: 0.30),
                    Color(red: 0.23, green: 0.20, blue: 0.32),
                    Color(red: 0.32, green: 0.20, blue: 0.26),
                    Color(red: 0.30, green: 0.23, blue: 0.20),
                ]
                : [
                    Color(red: 0.62, green: 0.76, blue: 0.95),
                    Color(red: 0.72, green: 0.72, blue: 0.96),
                    Color(red: 0.94, green: 0.76, blue: 0.86),
                    Color(red: 0.96, green: 0.82, blue: 0.82),
                ],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - 页面底

struct PageBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accentSeed) private var seed
    func body(content: Content) -> some View {
        content.background(Theme.background(scheme).ignoresSafeArea())
    }
}

extension View {
    func pageBackground() -> some View { modifier(PageBackground()) }
}
