# zzuu-proxy

iOS 代理客户端，Clash 订阅开箱即用。全部功能免费，无内购，无订阅。

Swift + SwiftUI、GitHub Actions 构建未签名 IPA、ESign 侧载自用、不上架。最低 iOS 17。

UI 为纸感编辑风：纸白底、墨字、红橙编号点缀、等宽大写页眉与发丝线、大号粗体中文标题、粉彩渐变面板与点阵母题、胶囊按钮、浅灰分组白卡；深色模式纸感墨色（深墨绿黑底、纸白字、浅鼠尾草强调）。风格参照 [challmy/Sharkode](https://github.com/challmy/Sharkode) 的设计规范（仅风格参照，本项目与 Sharkode 无隶属关系，未使用其代码与素材）。

## 功能（2.2.0）

- **首页**：大卡面板（状态/当前节点/延迟/连接按钮，背景四档可选：粉彩/水墨地球/等高线/极光夜幕，设置外观区切换）、上下行速率与连接数、出口 IP（连接/切节点自动查）、规则/全局/直连三模式、当前订阅余量/到期/刷新（刷新有动画与「已更新」提示）；点当前节点弹半屏快速选节点（搜索+分组+全部测速），选节点自动同步所有手动分组，选一次全生效
- **连接观测**：点首页连接数进入，「连接/请求/DNS」三分段实时观测（可暂停）：连接逐条显示域名、节点链路、命中规则、上下行流量与时长，可搜索、关单条/全部；请求按目标域名聚合本次打开页面以来的请求数与流量；DNS 显示内核日志里的 DNS 记录与当前连接域名→目标 IP 映射（fake-ip 明示），查不到如实空状态不编造
- **更新提示与公告**：启动检查 GitHub 最新 Release，有新版首页横幅提示（同版只提示一次），设置页可手动检查更新、回看公告
- **节点页（添加合并）**：顶部小配置卡横滑（订阅/文件/手动节点，生效卡填充强调色，长按拖拽排序并持久化，点卡切换、连接中热切换不断隧道，长按出详情/左右移/刷新/编辑链接/自动更新/重命名/删除），添加区四入口：订阅链接、扫码、手动节点、文件导入；分组 chips + 节点列表占满剩余高度
- **手动节点**：粘贴 ss/vmess/vless/trojan/hysteria2(hy2)/tuic/anytls/socks5(socks)/http/https/snell/wireguard(wg 链接或 [Interface]/[Peer] 配置文本)/mieru(mierus) 分享链接解析为本地「手动节点」组，可选、可测速、可改名、可删除，解析失败明确报错，未知参数保留警告明示已忽略
- **地区旗**：节点行/首页/快速切换裸放 App 自带旗图（flag-icons，MIT，64 个地区），无方框底、不用系统 emoji 旗；解析不出显示地球图标
- **自定义规则**：DOMAIN/DOMAIN-SUFFIX/DOMAIN-KEYWORD/DOMAIN-REGEX/IP-CIDR/IP-CIDR6/GEOIP/GEOSITE/PROCESS-NAME/端口/MATCH，策略 DIRECT/REJECT/代理组，增删改、启停、长按拖拽排序（顺序即匹配优先级，保存后连接中热重载），注入 rules 最前面
- **订阅模板覆写**：YAML 文本编辑器（语法校验报错）+ 常用开关（DNS 模式、fake-ip 过滤、sniffer、IPv6、tcp-concurrent、统一延迟），模板顶层键覆盖订阅同名键
- **局域网共享代理**：allow-lan + mixed-port（默认 7980 可改），显示本机局域网 IP:端口，HTTP/SOCKS5 同端口
- **节点检测**：连接状态下探测 Netflix/Disney+/YouTube/ChatGPT/Claude/TikTok 解锁与地区，并粗检出口 IP 质量（地区/运营商/IP 类型/代理判定，免费接口 ipapi.co + proxycheck.io），拿不准显示未知并写原因
- **延迟测速配置**：测速 URL、超时、并发数可调
- **内核配置**：日志等级（中文说明）、IPv6、嗅探、TCP 并发、统一延迟
- **小组件**：WidgetKit 桌面小组件显示连接状态与当前配置，点按打开 App（无 App Group，不显示实时速率）
- **快捷指令**：开启代理 / 关闭代理 / 切换代理三个 AppIntent
- **深链导入**：clash://install-config?url=订阅链接（兼容 clashmeta://、zzuu-proxy://，可带 name=名称），机场面板一键导入直达确认弹窗（显示来源域名与完整链接，确认才导入，取消不导入；非法链接明确报错）
- **强调色与首页排布**：设置-外观可选强调色种子（红橙默认/鼠尾草/靛蓝/赭石/墨），全 App 点缀与选中色跟随、深浅各适配、切换交叉淡入，延迟/错误等语义色不变；首页速率/出口 IP/模式/订阅卡可在设置-外观-首页排布里拖拽排序与显隐（大卡固定，默认原布局）
- **按压反馈与骨架屏**：按钮/卡片/tab 统一按压缩放约 0.97+高亮，节点/连接/日志加载态纸感骨架占位，深浅外观切换交叉淡入不闪白
- **订阅自动更新**：全局间隔 + 单订阅间隔，打开 App 时检查；到期/流量不足本地通知提醒
- **配置校验报告**：订阅导入/刷新/文件导入/连接前结构化校验，坏节点隔离（缺字段/未知类型/端口非法/重名等逐条列明）其余照常可用，不整份失败；节点页显示导入校验结果，日志页可查最近一次报告；全部节点都坏才明确失败且不覆盖原配置
- **本地备份/恢复**：设置页导出/导入一个 JSON 备份文件（订阅、手动节点、自定义规则、设置、模板），系统分享/文件选择；导出前明示含订阅 token/节点密码；导入先校验格式版本并预览概要，确认后覆盖，覆盖前自动留恢复前快照可一键回滚（无 WebDAV/iCloud）
- **日志**：内核日志（设置页入口）+ 最近配置校验报告
- 内存保守覆写：Geo 大库规则自动换成 .mrs 规则集，适配 iOS 扩展内存上限
- 主 App 经 provider 消息直调内核 API；external-controller 只绑 127.0.0.1 + 每次连接随机 secret

不做：iCloud 同步、HTTPS 重写（MITM）。

协议覆盖随内核：VLESS / Reality、Trojan、VMess、Shadowsocks / SSR、Hysteria2、TUIC 等。

## 构建

GitHub Actions（`.github/workflows/build.yml`）在 macos-26 runner 上：

1. 自编 Mihomo 内核 SDK：克隆 ProjectClash/Clash 固定提交，`make lib_apple` 产 `Clash.xcframework`（带缓存）
2. 拷入 ProjectClash/Clash-Adapter 固定提交源码（GPL-3.0，保留许可证）
3. XcodeGen 按 `project.yml` 生成工程，xcodebuild 未签名构建
4. 打包 `zzuu-proxy-unsigned.ipa` 并校验：PacketTunnel + Widget 两个 appex、bundle id、entitlements 含 packet-tunnel-provider、arm64

本地构建需要 macOS + Xcode + Go + XcodeGen，步骤同 workflow。

## 签名与安装

- 未签名 IPA 用 ESign 等工具以自有证书重签侧载
- 证书必须带 Network Extensions（packet-tunnel-provider）与 Personal VPN（allow-vpn）权限，主 App、PacketTunnel、Widget 三个 bundle 都要签到
- entitlements 含 increased-memory-limit 与 extended-virtual-addressing（证书支持时保留，抬高扩展内存上限）
- 首次连接时系统会弹 VPN 配置授权，允许即可

## 验收清单（真机）

1. ESign 签名安装成功，App 能打开，三 tab（首页/节点/设置）正常
2. 节点页添加订阅链接，配置卡出现；连接成功，首页速率有数，模式切换生效
3. 首页点当前节点弹半屏 sheet，选节点热切换不断隧道
4. 节点页点另一张配置卡，连接中热切换成功（失败会明确提示需重连）
5. 手动节点：粘贴分享链接添加成功并能连接；坏链接明确报错
6. 地区旗裸放显示正常，无方框底
7. 自定义规则/模板覆写保存后连接生效；局域网共享开启后其他设备填 IP:7980 能上网
8. 节点检测出结果（解锁/地区/未知）
9. 小组件添加后显示状态；快捷指令三动作可用；自动更新与到期提醒正常
10. 深链：浏览器/备忘录打开 clash://install-config?url=<编码后的订阅链接>，弹确认窗（域名+完整链接），取消不导入、确认导入并切到节点页；坏链接（缺 url/非 http）明确报错
11. 按压按钮/配置卡/tab 有缩放高亮反馈；连接详情首载、节点导入中见骨架屏；设置切换浅/深色交叉淡入不闪白
12. 配置校验：导入一份混有坏节点（缺密码/端口非法/未知类型/重名）的订阅，节点页出校验报告逐条列明、坏节点被隔离其余可连；全坏订阅导入明确失败且原配置还在；设置→日志能查最近校验报告
13. 本地备份：设置→备份与恢复导出（先弹敏感提示）存到文件，删一份订阅后导入备份先看预览（订阅/节点/规则数）确认恢复，数据回来且可回滚到恢复前快照；导入非备份文件明确报错不丢数据
14. 手动节点补全：分别粘贴 socks5://、http://、https://、snell://、wg://、mierus:// 链接与一段 WireGuard 配置文本，均能添加为手动节点（名称/协议显示正确）；带未知参数的链接添加后有警告提示；缺必填字段（如 wg 缺私钥）明确报错

## 许可证与致谢

GPL-3.0。内核 [Mihomo](https://github.com/MetaCubeX/mihomo)（经 [ProjectClash/Clash](https://github.com/ProjectClash/Clash) 与 [Clash-Adapter](https://github.com/ProjectClash/Clash-Adapter)，GPL-3.0）；地区旗 [flag-icons](https://github.com/lipis/flag-icons)（MIT，许可证在 `ThirdPartyLicenses/`）。
