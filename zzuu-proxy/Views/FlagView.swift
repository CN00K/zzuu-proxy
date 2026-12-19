import SwiftUI
import UIKit

/// 节点地区旗：裸放旗图（4:3，极小圆角裁切），无方框底、无灰 tile。
/// 解析不出地区、或该地区没有旗图资源时，显示墨色地球（SF Symbol globe），尺寸一致。
/// 旗图来源 lipis/flag-icons（MIT），见 ThirdPartyLicenses/flag-icons-LICENSE.txt。
struct FlagView: View {
    let nodeName: String
    var width: CGFloat = 26

    @Environment(\.colorScheme) private var scheme

    private var height: CGFloat { width * 0.75 }

    /// 地区解析缓存：列表滚动时不重复跑解析/查图
    private static var codeCache: [String: String] = [:]
    private var flagCode: String? {
        if let cached = Self.codeCache[nodeName] {
            return cached.isEmpty ? nil : cached
        }
        let code = RegionParser.code(forNodeName: nodeName)
            .flatMap { UIImage(named: "flag-\($0)") != nil ? $0 : nil }
        Self.codeCache[nodeName] = code ?? ""
        return code
    }

    var body: some View {
        Group {
            if let flagCode {
                Image("flag-\(flagCode)")
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    // hairline 边框：日本等白底旗在白卡上也能看出轮廓
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(Theme.hairline(scheme), lineWidth: 0.8))
            } else {
                Image(systemName: "globe")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(Theme.foreground(scheme))
                    .frame(width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}
