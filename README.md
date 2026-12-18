# zzuu-proxy

iOS 代理客户端，Clash 订阅开箱即用。全部功能免费，无内购，无订阅。

Swift + SwiftUI、GitHub Actions 构建未签名 IPA、ESign 侧载自用、不上架。

UI 为纸感编辑风：纸白底、墨字、红橙编号点缀、等宽大写页眉与发丝线、大号粗体中文标题、粉彩渐变面板与点阵母题、胶囊按钮、浅灰分组白卡；深色模式纸墨互换。风格参照 [challmy/Sharkode](https://github.com/challmy/Sharkode) 的设计规范（仅风格参照，本项目与 Sharkode 无隶属关系，未使用其代码与素材）。

## 功能（v1）

- 订阅导入：链接粘贴、扫码、文件；流量剩余与到期显示（subscription-userinfo）
- 首页：连接开关、当前节点、上下行速率、规则 / 全局 / 直连模式
- 节点页：代理组、选节点（热切换不断隧道）、延迟测速
- 日志页：内核日志
- 设置：外观（跟随系统/浅色/深色）、日志等级
- 内存保守覆写：Geo 大库规则自动换成 .mrs 规则集，适配 iOS 扩展内存上限
- 主 App 经 provider 消息直调内核 API；external-controller 只绑 127.0.0.1 + 每次连接随机 secret

协议覆盖随内核：VLESS / Reality、Trojan、VMess、Shadowsocks / SSR、Hysteria2、TUIC 等。

## 构建

GitHub Actions（`.github/workflows/build.yml`）在 macOS runner 上：

1. 克隆固定提交的 ProjectClash/Clash 自编 `Clash.xcframework`（带缓存），Clash-Adapter 源码按固定提交拷入 Vendor/
2. xcodegen 生成工程
3. `xcodebuild` 未签名构建（`CODE_SIGNING_ALLOWED=NO`），entitlements 以 `archived-expanded-entitlements.xcent` 形式进包供重签工具识别
4. 打包 `zzuu-proxy-unsigned.ipa` 上传 artifact

本地构建需要 Xcode + xcodegen + 内核 SDK 放到 `Vendor/`（见 workflow 的准备步骤），然后 `xcodegen generate` 打开工程。真机运行需要带 `packet-tunnel-provider` 权限的签名证书（免费 Apple ID 没有这个权限）。

## 许可证

GPL-3.0，见 [LICENSE](LICENSE)。

## 致谢

- [ProjectClash](https://github.com/ProjectClash) —— 内核 SDK（Clash.xcframework）、Clash-Adapter 包流桥、Clash-Client 参照实现，GPL-3.0
- [MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo) —— 代理内核，GPL-3.0
- [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat) —— CN 规则集
