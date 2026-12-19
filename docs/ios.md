# TsuXray iOS

安卓版 TsuXray 的 iOS 重构：同一个客户端软件，两种节点，iOS 15.0+，arm64。
CI 编出来的是**无签名 IPA**，给 TrollStore / 越狱自签安装（未签名包手机不认）。

下载：Releases 里的 `ios-v0.1.9` → `TsuXray.ipa`。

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
- 上游适配器模式里 `transport` 只认 `udp` / `tcp`（没有 `auto`）：节点是 `auto` 时写成 `udp`。
- 密码密钥派生（Argon2 要 64 MiB）在 App 进程做，`providerConfiguration["keys"]` 交给扩展；
  扩展里只调 `TsuxrayPrimeTsubasaKeys`。扩展内存上限约 50 MB，Go 运行时压到 32 MB。
- 上游没有的东西：节点列表/导入导出/订阅/手动分流规则/DNS 自定义，同时给两个核心用。

## 已知限制（诚实清单）

- 没有在真机上跑过，只验证到：Go 核心在本机跑通（见 `ios/core/*_test.go`，真 relay 服务器
  + 真 SOCKS 请求）、CI 编出 IPA、`ldid` 给主二进制和扩展各签上了带
  `packet-tunnel-provider` 的 entitlements。
- 无签名包只适合 TrollStore / 越狱设备；正常签名的 IPA 需要你自己的开发者证书
  （两个 target 都要 Network Extensions capability，扩展 bundle id 必须是主 App 的 `.tunnel`）。
- 安卓那套「智能 DNS」「IPv6 改写 v4rewrite」「UDP443 拒绝」「分应用」，以及核心热替换、
  WebDAV 备份，iOS 版没做。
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

Swift 侧只能在 CI 编（`macos-15-intel`，`xcodegen` + `xcodebuild CODE_SIGNING_ALLOWED=NO`），
`Frameworks/TsuxrayCore.xcframework` 由 `gomobile bind` 现编，hev-socks5-tunnel 用
Tun2SocksKit 5.20.0 的 `HevSocks5Tunnel.xcframework`（纯 C，没有 Go 运行时）。

## 分组（Clash 策略组）

「分组」页可以建策略组：起个名字、勾几个节点、指定当前用哪个。规则最后一栏写组名即可，
例如 `DOMAIN-SUFFIX,youtube.com,视频` + 组「视频」选节点 A，`DOMAIN-SUFFIX,netflix.com,奈飞`
+ 组「奈飞」选节点 B，就是 Clash 的分组分流（规则从上到下先命中先用）。

- Xray 路径：每个被引用的分组各生成一个 outbound，路由规则直接指到它。
- tsubasa 路径：用 yamabiko 的 `nodes = ["tsubasa://…"]` + `active` + `[lanes]`，
  分组就是 lane；每个节点自带密码/传输/混淆，FEC/CC/streams 沿用当前节点，
  且适配器模式下 `IP-CIDR` 规则只能指 `direct`（和之前一样）。
- 组名不存在或组里没选节点时按 `PROXY` 走，主页黄字提示。
