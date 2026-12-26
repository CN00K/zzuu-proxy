import SwiftUI

/// 首页大卡背景四档（2026-12-25 老大定：三套新方案都加，用户自己选）：
/// 粉彩（原有）/ 水墨地球 / 等高线 / 极光夜幕，全部代码绘制不用图片素材，
/// 深浅两版各自适配。Equatable + drawingGroup：只随样式/地区/外观变化重绘，
/// 不随速率刷新重画，不影响 120fps。
enum HomeCardStyle: String, CaseIterable, Identifiable {
    case pastel
    case inkGlobe
    case contour
    case aurora

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pastel: return "粉彩"
        case .inkGlobe: return "水墨地球"
        case .contour: return "等高线"
        case .aurora: return "极光夜幕"
        }
    }

    /// 卡内前景是否走浅色方案（极光夜幕浅深都用深卡）
    var forcesLightForeground: Bool { self == .aurora }
}

struct HomeCardBackgroundView: View, Equatable {
    let style: HomeCardStyle
    var regionLon: Double? = nil
    var regionLat: Double? = nil
    let scheme: ColorScheme
    /// 强调色种子：只影响粉彩档定位点，其余档画作色不变；
    /// 进 Equatable 比较，换种子时大卡重绘
    var seed: AccentSeed = .redOrange

    private var region: (lon: Double, lat: Double)? {
        guard let regionLon, let regionLat else { return nil }
        return (lon: regionLon, lat: regionLat)
    }

    var body: some View {
        ZStack {
            switch style {
            case .pastel: pastel
            case .inkGlobe: inkGlobe
            case .contour: contour
            case .aurora: aurora
            }
        }
        .clipped()
    }

    // MARK: - 粉彩（原有）

    private var pastel: some View {
        ZStack {
            Pastel.gradient(scheme)
            GridPaper(lineColor: Theme.panelForeground(scheme).opacity(0.14), spacing: 26)
            DotMatrixGlobe(region: region, markerColor: seed.accent(scheme))
        }
    }

    // MARK: - 水墨地球

    private var inkGlobe: some View {
        ZStack {
            LinearGradient(
                colors: scheme == .dark
                    ? [Color(red: 0.075, green: 0.106, blue: 0.090),
                       Color(red: 0.106, green: 0.149, blue: 0.118),
                       Color(red: 0.145, green: 0.129, blue: 0.106)]
                    : [Color(red: 0.980, green: 0.973, blue: 0.945),
                       Color(red: 0.898, green: 0.929, blue: 0.867),
                       Color(red: 0.965, green: 0.890, blue: 0.827)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            // 晕染色团（mesh 感）：两团柔光叠加
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack {
                    Ellipse()
                        .fill((scheme == .dark ? Theme.sage : Color(red: 0.62, green: 0.78, blue: 0.62))
                            .opacity(scheme == .dark ? 0.20 : 0.35))
                        .frame(width: w * 0.85, height: h * 0.9)
                        .position(x: w * 0.22, y: h * 1.02)
                        .blur(radius: 42)
                    Ellipse()
                        .fill(Color(red: 0.96, green: 0.72, blue: 0.58)
                            .opacity(scheme == .dark ? 0.14 : 0.30))
                        .frame(width: w * 0.8, height: h * 0.85)
                        .position(x: w * 0.95, y: h * 0.95)
                        .blur(radius: 46)
                }
            }
            PaperGrain(color: Theme.panelForeground(scheme))
            GridPaper(lineColor: Theme.panelForeground(scheme).opacity(0.07), spacing: 26)
            DotMatrixGlobe(
                region: region,
                dotColor: scheme == .dark
                    ? Theme.sage
                    : Color(red: 0.23, green: 0.27, blue: 0.24),
                markerColor: scheme == .dark ? Theme.sage : Theme.accentRed,
                haloColor: scheme == .dark ? Theme.darkBackground : .white,
                alphaScale: 0.85)
            RouteArc(region: region,
                     color: scheme == .dark ? Theme.sage : Theme.accentRed,
                     glow: false)
        }
    }

    // MARK: - 等高线

    private var contour: some View {
        ZStack {
            LinearGradient(
                colors: scheme == .dark
                    ? [Color(red: 0.071, green: 0.098, blue: 0.086),
                       Color(red: 0.090, green: 0.118, blue: 0.098)]
                    : [Color(red: 0.976, green: 0.965, blue: 0.929),
                       Color(red: 0.953, green: 0.937, blue: 0.886)],
                startPoint: .top, endPoint: .bottom)
            ContourLines(region: region, scheme: scheme)
            HalftoneFade(color: Theme.panelForeground(scheme))
        }
    }

    // MARK: - 极光夜幕（浅深都用深卡）

    private var aurora: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.043, green: 0.102, blue: 0.086),
                         Color(red: 0.118, green: 0.125, blue: 0.310),
                         Color(red: 0.302, green: 0.145, blue: 0.271),
                         Color(red: 0.478, green: 0.227, blue: 0.263)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack {
                    Ellipse()
                        .fill(Color(red: 0.25, green: 0.85, blue: 0.55).opacity(0.30))
                        .frame(width: w * 0.55, height: h * 1.15)
                        .rotationEffect(.degrees(24))
                        .position(x: w * 0.34, y: h * 0.30)
                        .blur(radius: 38)
                    Ellipse()
                        .fill(Color(red: 0.45, green: 0.35, blue: 0.95).opacity(0.32))
                        .frame(width: w * 0.75, height: h * 0.9)
                        .position(x: w * 0.78, y: h * 0.18)
                        .blur(radius: 44)
                    Ellipse()
                        .fill(Color(red: 0.98, green: 0.45, blue: 0.55).opacity(0.26))
                        .frame(width: w * 0.85, height: h * 0.8)
                        .position(x: w * 0.82, y: h * 1.02)
                        .blur(radius: 46)
                }
            }
            DotMatrixGlobe(region: region,
                           dotColor: .white,
                           markerColor: .white,
                           haloColor: Color.white.opacity(0.35),
                           alphaScale: 0.9)
            RouteArc(region: region, color: .white, glow: true)
        }
    }
}

// MARK: - 定位点投影（与 DotMatrixGlobe 同一套正射投影参数）

enum GlobeProjection {
    /// 地区定位点在面板内的位置；无地区时给右上默认点
    static func markerPoint(size: CGSize,
                            region: (lon: Double, lat: Double)?) -> CGPoint {
        let cx = size.width * 0.72
        let cy = size.height * 0.46
        let radius = size.height * 0.60
        guard let region else {
            return CGPoint(x: cx, y: cy - radius * 0.18)
        }
        let centerLat = min(max(region.lat, -5), 40)
        let dy = sin((region.lat - centerLat) * .pi / 180)
        return CGPoint(x: cx, y: cy - radius * CGFloat(dy))
    }
}

/// 航线弧：左下出发点连到节点定位点，二次贝塞尔。
struct RouteArc: View {
    var region: (lon: Double, lat: Double)? = nil
    var color: Color
    var glow: Bool = false

    var body: some View {
        Canvas { context, size in
            let end = GlobeProjection.markerPoint(size: size, region: region)
            let start = CGPoint(x: size.width * 0.16, y: size.height * 0.80)
            let control = CGPoint(x: (start.x + end.x) / 2,
                                  y: min(start.y, end.y) - size.height * 0.22)
            var path = Path()
            path.move(to: start)
            path.addQuadCurve(to: end, control: control)
            if glow {
                context.stroke(path, with: .color(color.opacity(0.35)), lineWidth: 3.2)
            }
            context.stroke(path, with: .color(color.opacity(glow ? 0.9 : 0.75)),
                           lineWidth: 1.3)
            // 出发点
            let dot = CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6)
            context.fill(Path(ellipseIn: dot), with: .color(color.opacity(0.9)))
            let halo = CGRect(x: start.x - 7, y: start.y - 7, width: 14, height: 14)
            context.fill(Path(ellipseIn: halo), with: .color(color.opacity(0.18)))
        }
        .allowsHitTesting(false)
    }
}

/// 细纸纹：确定性伪随机微点，只做质感不抢眼。
struct PaperGrain: View {
    var color: Color
    var body: some View {
        Canvas { context, size in
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> Double {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                return Double(seed % 10000) / 10000
            }
            let count = Int(size.width * size.height / 900)
            for _ in 0..<count {
                let x = next() * size.width
                let y = next() * size.height
                let r = 0.5 + next() * 0.7
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                             with: .color(color.opacity(0.05 + next() * 0.05)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// 等高线：同心不规则闭合曲线围定位点收紧，定位点红橙光晕。
struct ContourLines: View {
    var region: (lon: Double, lat: Double)? = nil
    let scheme: ColorScheme

    var body: some View {
        Canvas { context, size in
            let latShift = min(max((region?.lat ?? 22) / 160, -0.12), 0.24)
            let center = CGPoint(
                x: size.width * 0.76,
                y: size.height * CGFloat(0.52 - latShift))
            let sage = scheme == .dark
                ? Theme.sage
                : Color(red: 0.42, green: 0.55, blue: 0.42)
            let warm = scheme == .dark
                ? Color(red: 0.72, green: 0.66, blue: 0.55)
                : Color(red: 0.62, green: 0.56, blue: 0.47)
            let rings = 15
            for ring in 0..<rings {
                let base = 14 + CGFloat(ring) * (size.height * 0.052)
                var path = Path()
                let steps = 72
                for step in 0...steps {
                    let angle = Double(step) / Double(steps) * 2 * .pi
                    // 多频正弦扰动：每圈相位不同，线条像地形一样流动
                    let wobble = 1
                        + 0.16 * sin(angle * 3 + Double(ring) * 0.55)
                        + 0.09 * sin(angle * 5 - Double(ring) * 0.35)
                        + 0.05 * sin(angle * 8 + Double(ring) * 0.8)
                    let rx = Double(base) * 1.35 * wobble
                    let ry = Double(base) * 0.92 * wobble
                    let point = CGPoint(x: center.x + CGFloat(rx * cos(angle)),
                                        y: center.y + CGFloat(ry * sin(angle)))
                    if step == 0 { path.move(to: point) }
                    else { path.addLine(to: point) }
                }
                path.closeSubpath()
                let fade = 1 - Double(ring) / Double(rings)
                let color = ring % 3 == 2 ? warm : sage
                context.stroke(path,
                               with: .color(color.opacity(0.10 + 0.38 * fade)),
                               lineWidth: 1)
            }
            // 定位点光晕 + 核心
            let accent = scheme == .dark ? Theme.sage : Theme.accentRed
            for (radius, opacity) in [(26.0, 0.10), (16.0, 0.16), (9.0, 0.28)] {
                let r = CGFloat(radius)
                let rect = CGRect(x: center.x - r, y: center.y - r,
                                  width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect),
                             with: .color(accent.opacity(opacity)))
            }
            let core = CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9)
            context.fill(Path(ellipseIn: core), with: .color(accent))
        }
        .allowsHitTesting(false)
    }
}

/// 底部半调点阵淡出（左下角）。
struct HalftoneFade: View {
    var color: Color
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 11
            var row = 0
            var y = size.height - 6
            while y > size.height * 0.45 {
                var x: CGFloat = 6 + (row % 2 == 0 ? 0 : spacing / 2)
                while x < size.width * 0.55 {
                    let fadeX = 1 - x / (size.width * 0.55)
                    let fadeY = (y - size.height * 0.45) / (size.height * 0.55)
                    let alpha = 0.16 * fadeX * fadeY
                    if alpha > 0.01 {
                        let r = 1.1 * fadeX + 0.4
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - r, y: y - r,
                                                   width: r * 2, height: r * 2)),
                            with: .color(color.opacity(alpha)))
                    }
                    x += spacing
                }
                y -= spacing
                row += 1
            }
        }
        .allowsHitTesting(false)
    }
}
