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

    private var flagCode: String? {
        guard let code = RegionParser.code(forNodeName: nodeName),
              UIImage(named: "flag-\(code)") != nil else {
            return nil
        }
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
