# TsuBasa iOS（仓库 tsuxray）

安卓版 Tsuxray 的 iOS 重构：tsubasa 隧道客户端，iOS 15.0+，arm64。0.4.7 起显示名 TsuBasa，Xray 已移除。
CI 编出来的是**无签名 IPA**，给 TrollStore / 越狱自签安装（未签名包手机不认）。

下载：Releases 里的 `ios-v0.4.7` → `TsuBasa.ipa`（包内 App 显示名 TsuBasa，bundle id 仍是 cc.bgb.tsuxray）。

当前版本 **0.4.7 / build 23**，隧道核心跟上上游 **tsubasa / yamabiko 314.03**（`v1.314.3`），**不再打包 Xray**。

## 0.4.7 修订（版本号不升，仍发 ios-v0.4.7）

- 图标换回 0.4.6 那版三层菱形（不用 PR 的 marmot）。
- 去掉「组网」页（s.sh 服务端没有 mesh）。
- CI 产物改名：`TsuBasa.ipa`、artifact `TsuBasa-ipa`、Release 标题 `TsuBasa iOS ios-vX`。
- 主页失败提示：连接中不刷、长轨迹/核心日志只留最后 600 字（原来会把几千字 trace 整坨红字糊在主页）；
  连成功后自动清掉旧提示；连接失败/扩展掉线时的原因仍然照样显示。


0.4.7 把链接字段收紧成 313.71 那套（`transport/look/sni/hello/via/ip/also`），但服务端
`-link` 至今还带 `fec/cc/streams/hop/max-rate/obfs`，核心把它们当未知键忽略、App 却整条拒收。

- 链接解析改成「认识这几个键但忽略它们的值」（和核心 ParseURI 一致），服务端链接能重新导入。
- **节点 transport 迁移**：0.4.6 及更早从链接导进来的节点存的是 `auto`（`tcp` 同理），
  313.71 起核心不认这两档，`tsubasaInvalidReason` 直接在 connect 开头拦下 → 点连接什么都不发生。
  载入/导入时一律归一：`auto → faketcp-auto`、`tcp → faketcp`。
- `problem` 以前只有已连接才显示，connect 提前返回时它只写不显示 → 现在始终显示，
  失败原因（节点校验不过 / 密钥派生失败 / 旧隧道停不下来）能直接看到。
- 断开会清 `problem`，不再留上次失败的红字。

## 0.4.7 跟到 314.03 + 去掉 Xray + 改名 TsuBasa

- 核心升 **tsubasa / yamabiko 314.03**，本地补丁照旧（`route.default-lane` 兜底泳道、
  `hello=browser`、wake stats 之外的 313/314 兼容层）。
- **iOS 移除 Xray**：不再有 libXray / HevSocks5Tunnel / Xray UI 与配置，只剩 yamabiko 一条路；
  CI 也不再下载 tun2socks 与 geoip/geosite 数据。普通 VLESS/VMess 节点不再能建。
- **显示名改 TsuBasa**，换新图标（marmot）。工程名、bundle id（`cc.bgb.tsuxray`）保持不动，
  升级不会变成另一个 App。
- ~~新增 Mesh 页~~：已删（`MeshView.swift` 整个移除，tab 也去掉）。原因：Mesh 要服务端带
  `-mesh` 起，bigcow666 的 `s.sh` 不组网、没有邀请码可拿，页面在现网环境里没有入口。
- 适配 314 的 `mobile.TunnelControl` 返回类型与 `appengine` 移除（`approute` 接口变了）。
- 版本号口径：go.mod 的 `v1.314.3` ↔ 上游 tag `v314.03`，workflow 会把次版本补成两位写进关于页。

## 0.4.6 跟到 313.43 + 在线规则 v13

- 核心升 **tsubasa / yamabiko 313.43**：修 `-gateway` 在 nftables 主机上反复重装防火墙吃 CPU、
  防火墙清空链后自动恢复、`-routes` 下 Linux 本机服务回包、Mesh 首连偶发切断；
  新增首次访问站点提前建连（`names.at-once`，需两端 313.43+）。
- 适配 313 的 `mobile.TunnelControl` 返回类型（`*mobile.Answer`）。
- 在线规则表升 **v13**（去重）：新增「王者荣耀国际服」组（域名 + IP-CIDR + GEOIP,CN），
  排在「全球直连」之前；classical 规则支持行内策略（DIRECT / PROXY / REJECT）。

## 0.4.1 跟上游 312.25

- vendored 的 yamabiko 整体换到 v312.25，`github.com/AFK-in-RL/tsubasa` 升 `v1.312.25`。
  官方数据：1Gbit/s+150ms+5% 丢包下 260→526 Mbit/s，每 GB 服务端 CPU 20.3→14.4s，
  丢包线最慢的 100 个包 86/219/380ms→62ms，Windows 面板内存 30MB→1~3MB。
- 行为变化：
  - 伪装（`obfs` / `look`）变成客户端单方决定，服务端不用再写 `-obfs` / `-look`；
    同一服务端可服务多种伪装。App 生成配置的办法不用改。
  - `transport = "tcp"` / `"auto"` 删了，两者都按 `udp` 读；UDP 走不通要写 `faketcp-auto`。
  - `fec.min` 默认 0（写 1 会白送字节）；我们本来就没写这个键。
  - 节点探测 `relay.Probe` 不再收 transport / tls 配置，`tsubasa/streamconn` 包已删除，
    core.go 的探测那一段跟着简化。
- 和旧服务端兼容：官方说 312 的客户端照样能连 310 的服务端。

## 0.4.0 加的优化

- 设置里「拒绝 UDP/443」默认开：Xray 路径加一条 `network=udp, port=443 → block` 规则，
  逼视频类 app 从 QUIC 回落 TCP（隧道里 UDP 走用户态栈、不走 streams 那套重传）。
  yamabiko 适配器路径没有 block 动作，这个开关对 tsubasa 节点不生效。
- `conn-window` 与 `paths` 上限按设备物理内存取档（≥6GB→6M/8 路，≥4GB→3M/4 路，否则 1M/2 路）。
- 心跳里的 `ReleaseMemory` 改成足迹 > 16MB 才做，别长期白耗电。
- 主页加「测速（下载 10 MB）」按钮和「丢包 x%：开 Copa 并重连」提示。
- DNS 缓存沿用已有的：Xray 侧 `serveStale` + `serveExpiredTTL=3600`，
  tsubasa 侧是 yamabiko 的 names 缓存（跨重启保留），没再加一层。

## 与安卓版的结构对应

| 安卓 | iOS |
| --- | --- |
| `TunService` + `libhev-socks5-tunnel.so`（VpnService 的 TUN fd） | `ios/Tunnel/PacketTunnelProvider.swift` 的 Xray 路：必须在 App Extension 里找到系统适配器的 utun fd（`Tunnel/tunfd.c`），再交给 hev-socks5-tunnel |
| `libyamabiko.so`（gojni，`Mobile.startTun(config, fd, protector)`） | `ios/core` 绑的 yamabiko `mobile` 包适配器模式：`StartTunnel(config, stateDir, flow)` 拿到 settings，系统侧 `NEPacketTunnelNetworkSettings` 由 Swift 设 |
| `libxray.so`（子进程） + hev | `ios/core` 里同进程的 libXray（SOCKS 入站只监听回环）+ hev-socks5-tunnel |
| `CoreService`（节点栈切换/重启/保活） | 系统管扩展进程的起停，App 侧 `TunnelManager` 起停 VPN |
| `MainActivity` 的配置生成 `buildRules` / `proxyOutboundJson` / `writeConfig` | `ios/App/ConfigBuilder.swift`（`yamabikoConfig` / `xrayConfig` / `routingRules` / `outbound`） |
| 节点链接解析/导出 | `ios/App/Models.swift`（`LinkCodec`：tsubasa/vless/vmess/trojan/ss/socks，含 base64 订阅内容） |

## 一个进程只能有一个 Go 运行时

Xray 与 yamabiko 各自都是独立编译的 Go 运行时，libXray 的 README 明确写了不能塞进
同一个进程（Go #18976）。所以 `ios/core` 是一个 Go module，同时 import
`github.com/AFK-in-RL/yamabiko/mobile` 与 `github.com/xtls/libxray`，gomobile 一次
编出一个 `TsuxrayCore.xcframework`；iOS 侧只用这一个 framework，两种节点由
`providerConfiguration["mode"]` 分流。**别**把它拆成两个 xcframework 再一起 link。

## 与上游 yamabiko 官方 iOS 版的差别

- 上游 `AFK-in-RL/yamabiko` 的 `mobile/vpn` 只跑 tsubasa；这里加了 Xray 普通节点分支。
- 安卓版写的 TOML 里有 `[android]`、`control-token`、`sni` 这些 bigcow666 fork 私有键，
  上游 `configvalidate` 会报 unknown config key。iOS 这边改用上游认的写法：
  `[route] ipv6 / china-direct / rules`、`tcp-sni`，不写 `sni`、不写 `control`。
- 配置里显式写 `mode = "adapter"`，免得 `socks-listen` 之类的残留键把适配器模式误判成代理模式。
- 上游适配器模式里 `transport` 只认 `udp` / `tcp`（没有 `auto`）：节点是 `auto` 时写成 `udp`。
  （之前试过把 `auto` 折成 `faketcp-auto`，iOS 扩展没有原始 socket 权限，**全部节点连不上**，已回滚。）
- 密码密钥派生（Argon2 要 64 MiB）在 App 进程做，`providerConfiguration["keys"]` 交给扩展；
  扩展里只调 `TsuxrayPrimeTsubasaKeys`。扩展内存上限约 50 MB，Go 运行时压到 32 MB。
- 上游没有的东西：节点列表/导入导出/订阅/手动分流规则/DNS 自定义/分组，同时给两个核心用。

## 适配器模式这一路的细节（踩过的坑）

- **IPv6 全兜底**：`PacketTunnelProvider.ipv6Route(in:)` —— 只要 `route.ipv6 != "direct"`，
  就配 `NEIPv6Settings` + `::/0`；没有 v6 段时用占位 `fd79:616d:6162::2`。否则系统侧
  只给 IPv4 路由，v6 就漏出去/直连了。
- **tun-mtu = 1280**（`ConfigBuilder` 与 `settings.mtu` 两处必须一致）。默认的 1380 在
  走 warp 的机器上会碎：warp 网卡 MTU 1400，1380 + WireGuard ~60 = 1440 > 1400，带 DF
  的大包被丢 —— 网页等小请求正常，视频/大文件断流。实测 warp PMTU 1400（1372 通、
  1400 不通）。服务端也要 `-tun-mtu 1280`（已向上游 s.sh 提 PR）。
- **文件保护**：共享目录写文件设 `.completeUntilFirstUserAuthentication`
  （`SharedDirectory.protect`）；别用 `.complete`，锁屏时扩展自己读不到。
- **内存**：`memoryLimitMB = 18`、GOGC 25、`reorder-depth = 64`、`conn-window = 3M`、
  FEC `gen = 8`、并发 8；`TsuxrayReleaseMemory()` 在心跳里定期调（30 秒 / 15 拍）。
- **长连接/重连**：`NWPathMonitor` 连续 90 秒拿不到候选就主动断开重连；`stopTunnel`
  5 秒超时；切节点时验证没落地就强制重启隧道（状态加时间戳，防过期状态）。

## 已知限制（诚实清单）

- **真机已跑通**：TrollStore 与个人证书自签两种装法都装过、能连上节点；Go 核心另有
  本机测试（`ios/core/*_test.go`，真 relay 服务器 + 真 SOCKS 请求）、CI 出 IPA。
- 无签名包只适合 TrollStore / 越狱设备；正常签名的 IPA 需要你自己的开发者证书
  （两个 target 都要 Network Extensions capability，扩展 bundle id 必须是主 App 的 `.tunnel`）。
- `transport=auto` 在 iOS 单节点写法下仍被折叠成 `udp`。
- yamabiko 适配器模式下 `IP-CIDR` 规则只能指 `direct`，`/switch` 对 cidr 需要重启；
  yamabiko 不支持 `geosite` / `geoip`；Xray 无热切。
- 安卓那套「智能 DNS」「IPv6 改写 v4rewrite」「UDP443 拒绝」「分应用」、核心热替换、
  WebDAV 备份，iOS 版没做（本地备份也没有）。
- Xray 路的 DNS：设备侧解到 `1.1.1.1`，由 Xray 的 dns 段按 geosite 分国内/国外解析；
  IPv6 默认 block（设置里可改成允许）。
- 「全局直连」模式下不启动 VPN（App 侧直接不连）。

## 本地做什么能验证

Go 核心（本机就能跑，不需要 Mac）：

```bash
cd ios/core
go test ./...                              # 起停 tsubasa 隧道 + Xray 起停 + SOCKS 请求
XRAY_GEO_DIR=/path/to/geo go test ./...    # 额外验证 Swift 生成的 Xray JSON 能起（需要 geoip.dat/geosite.dat）
```

`validate_test.go` 里的两份配置是**照 Swift 的 `ConfigBuilder` 逐字抄的**，改
`ConfigBuilder` 的输出时请同步改它，否则核心报 unknown key 只能在 CI 里发现。
各 PR 带来的上游测试里读仓库根示例配置的 `TestExampleConfigsValidate` 已删（iOS fork 没有那个文件）。

Swift 侧只能在 CI 编（`macos-15-intel`，`xcodegen` + `xcodebuild CODE_SIGNING_ALLOWED=NO`，
`ldid_macosx_x86_64` 签名），`Frameworks/TsuxrayCore.xcframework` 由 `gomobile bind` 现编，
hev-socks5-tunnel 用 Tun2SocksKit 5.20.0 的 `HevSocks5Tunnel.xcframework`（纯 C，没有 Go 运行时）。
arm64 的 `macos-15` runner 试过，抢不到机器，退回 intel 档。

## 分组（Clash 策略组）

「分组」页可以建策略组：起个名字、勾几个节点、指定当前用哪个。规则最后一栏写组名即可，
例如 `DOMAIN-SUFFIX,youtube.com,视频` + 组「视频」选节点 A，`DOMAIN-SUFFIX,netflix.com,奈飞`
+ 组「奈飞」选节点 B，就是 Clash 的分组分流（规则从上到下先命中先用）。

- Xray 路径：每个被引用的分组各生成一个 outbound，路由规则直接指到它。
- tsubasa 路径：用 yamabiko 的 `nodes = ["tsubasa://…"]` + `active` + `[lanes]`，
  分组就是 lane；每个节点自带密码/传输/混淆，FEC/CC/streams 沿用当前节点，
  且适配器模式下 `IP-CIDR` 规则只能指 `direct`（和之前一样）。
- 组名不存在或组里没选节点时按 `PROXY` 走，主页黄字提示。
