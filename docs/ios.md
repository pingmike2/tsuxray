# TsuBasa iOS

TsuBasa 的 iOS 客户端：仅 tsubasa 隧道（已移除 Xray 核心），iOS 15.0+，arm64。
CI 编出来的是**无签名 IPA**，给 TrollStore / 越狱自签安装（未签名包手机不认）。

下载：Releases 里的 `ios-v0.4.6` → `TsuBasa-0.4.7-build89.ipa`（SHA-256 `434cee361fe1a664ed973019ba3e8754a8a408d8ce574832779123cd7b7c40da`）。

非官方构建（Unofficial build，changed core）：本项目不是 AFK-in-RL 官方发布，安装包内的 yamabiko / tsubasa 核心包含本地修改；上游 `LICENSE`（PolyForm Noncommercial 1.0.0）与 `NOTICE` 已放在 `ios/core/yamabiko/` 并随 IPA 内的 `LICENSE`、`NOTICE` 分发。应用显示名为 **TsuBasa**（内部 target/bundle 文件名仍保留 `TsuXray` 以兼容升级）。

当前版本 **0.4.7 / build 89**，隧道核心跟上上游 **yamabiko/tsubasa 314.03**（vendored 在 `ios/core/yamabiko` 与 `ios/core/tsubasa`，本地补丁见下）；在线规则 **v13**（2026-12-29 去重）。build 86 起已移除 Xray 核心、libXray、HevSocks5Tunnel 与 Xray 节点 UI/配置，节点类型只有 `tsubasa`，应用显示名改为 **TsuBasa**，图标改为土拨鼠新 logo（原图 `1.png` 中心裁切铺满）。

## 0.4.7 / build 89（核心 314.03 + Mesh 组网）

- 核心 vendored 同步上游 **tsubasa / yamabiko 314.03**（tsubasa v1.314.3）；本地补丁（paths 上限 4、`route.default-lane`、懒加载 lane、wake 统计、`hello=browser` 探测一致、省电等）全部重放到 314.03。
- 新增「组网」Tab（`App/MeshView.swift`）：通过扩展控制面调用 `GET /mesh`、`POST /mesh/join`、`POST /mesh/new`、`POST /mesh/leave`、`POST /switch?exit=NAME.internal`，支持粘贴服务端邀请码/分享码加入 Mesh、创建网络、离开网络、查看成员/权限/公网地址，并把带 `exit` 权��的成员设为当前出口。
- Mesh 仅在隧道运行（TUN 适配器模式）时可用；成员信息保存在扩展 `Application Support/yamabiko/mesh`，重启隧道仍保持；本地代理 SOCKS 不支持。
- 清理已失效的 Xray 单元测试，`go test ./...` 通过。

## 0.4.6 / build 86（移除 Xray + 改名 TsuBasa）

- 删除 `ios/core/core.go` 中全部 Xray 桥接（StartXray/StopXray/XrayRunning/XrayVersion/SetAssetDir/FreePorts/XrayPing）与 `libxray` 依赖；`ios/project.yml` 移除 `HevSocks5Tunnel.xcframework` 与 `Tunnel/Assets`（geoip/geosite）。
- 删除 `PacketTunnelProvider.swift` 的 Xray 模式分支与 hev 调用，删除 Xray 配置生成器、节点编辑/UI 中的 Xray 字段；链接解析只接受 `tsubasa://`，节点类型只保留 `tsubasa`；移除 Xray 版本行。
- 应用显示名改为 **TsuBasa**，AppIcon 使用 `/Users/serok/Desktop/1.png`（裁切铺满 1024×1024）。

## 0.4.6 / build 87（sni 默认项文案）

- 伪装域名 sni 下拉的默认选项文案从「自动（默认，29 个 Akamai 站点）」简化为「自动」。

## 0.4.6 / build 85（编辑页精简）

- 节点编辑页删除 Copa CC、`hop`、`max-rate`、`via` 输入项（这些不是 314.03 连接必需项；`via` 链接仍可导入保留，但不在编辑页显示）。
- 配置不再写 `[cc]`（314.03 默认关闭 Copa）；保留 `[fec]`、`[streams]`、传输、look 与 sni 下拉。
- 编辑页保留：密码、FEC、Streams、传输（udp/faketcp/faketcp-auto）、伪装 look（quic/tls/关）、伪装域名 sni 下拉（自动/29 个 Akamai 站点/自定义）。

## 0.4.6 / build 83（伪装 sni 可选下拉）

- 节点编辑「伪装域名 (sni)」改为下拉选择：
  - 默认「自动（默认，29 个 Akamai 站点）」= 不写 `sni=`，由 314.03 客户端按密码+服务器自动选站；
  - 内置 29 个 Akamai HTTP/3 站点（与服务端 `relay/sites.go` 同步）；
  - 保留「自定义…」可手填其它 HTTP/3 域名；旧节点已填自定义域名会自动显示为自定义项。
- 选中具体站点时导出/连接会带 `sni=该域名`；自动时不带 `sni=`。服务端无需设置 sni，会自动跟随客户端请求的域名。

## 0.4.6 / build 82（314.03 专用参数清理，不向下兼容）

- 分享/导入链接只保留 314.03 核心实际解析的字段：`transport` / `look` / `sni` / `hello` / `via` / `ip` / `also` + `#名字`；不再输出或导入 `fec/cc/streams/hop/max-rate/obfs` 等应用侧旧参数。
- 严格传输/look 校验：只接受 `transport=udp|faketcp|faketcp-auto` 与对应合法 look（`quic` 配 `udp/faketcp-auto`，`tls` 配 `faketcp`）；移除 `x-transport`、`transport=tcp/auto`、`look=tls(udp)` 等旧别名。
- 固定使用 314.03 `hello=browser`（移除 hello 开关）；移除混淆 `obfs` 开关与 `[obfs]` 配置输出；移除每节点旧 `paths` 字段及其迁移逻辑；移除 google/youtube/facebook SNI 旧映射。
- 设置页伪装说明更新为 314.03 / 29 个 Akamai HTTP/3 站点；`fec/cc/streams/hop/max-rate` 仍在客户端设置里按 314.03 配置项生效，但不进节点链接。
- 其余同 build 81（核心 314.03、`PacketFlow.MemoryLeft`、唤醒不再无条件重启核心）。

## 0.4.6 / build 81（核心 314.03）

- 核心 vendored 同步上游 **tsubasa / yamabiko 314.03**（wire protocol 2，与 310/312/313 客户端互通）：
  - 313.44+ 安全修复（旧服务端可被单数据报/伪造报告停止）；iPhone 内存大幅优化（乱序包缓存/队列按块/限额、多下载并发更快、更少被系统 50MB 限制结束）；新规则引擎（port/tcp/udp/device/country/geosite/lua/ask/tree、多出口 lane 等）；QUIC look 1250 字节上限与 29 个 Akamai 自动站点；`via=`/streams 提速、低丢包握手更快、`faketcp-auto` 被限速数秒切换等。
  - iOS 桥接适配：新增 `PacketFlow.MemoryLeft`（`memory_ios.go` 通过 cgo 调 `os_proc_available_memory()`）；`SetMemoryLimit` 改为 `tsubasa/memory.Keep`；保留全部本地补丁（paths 上限 4、`route.default-lane`、懒加载 lane、wake 统计、`hello=browser` 探测一致、`Tracef` 启动追踪）；规则 v13 去重语义与 314.03 规则引擎兼容。
  - 修复日志里反复出现 adapter/lane 重建：`wake()` 不再对锁屏 >30s 无条件触发核心重启；醒来只巡检，数据面真的全死才重启核心；网络接口切换仍由 pathMonitor 触发刷新。
  - 更新依赖：`github.com/AFK-in-RL/tsubasa v1.314.03`、新增 `github.com/yuin/gopher-lua v1.1.2`（规则 Lua 条件）。

## 0.4.6 / build 80（规则 v13 去重）

- 规则源 v13：13 张分组表从 631 条去重到 **479 条**（详见 `rules/README.md`）：删除组内被父级后缀/同组关键词覆盖的重复项、跨组重复项（Antigravity/YouTube 重复的 `142.250.0.0/15`、荣誉组重复的 `GEOIP,CN` 等），保留有意的更具体覆盖（App 净化拦截 `qq.com/baidu.com` 追踪子域、微软更新直连）。
- 运行时兜底：`RuleParser` / `RuleExpander` 按「同类型同值只保留第一条（从上往下先命中先用）」去重；旧缓存/旧配置里的重复规则不会再出现 Xray 与 yamabiko 判定不一致（Xray 首条命中、yamabiko 同后缀后写覆盖）。
- 连接时仍会自动拉取最新远程规则；也可在规则页手动「下载/更新全部规则」。

## 0.4.6 / build 79（设置调试开关：详细日志）

- 设置页新增「调试」→「详细日志（调试）」开关，默认关闭，**关闭时保持现有简报日志行为不变**。
- 打开后：
  - tsubasa / yamabiko 核心配置写入 `verbose = true`，输出路径试探（`path N ... trial`）、握手、FEC、重连、会话等详细日志；
  - Xray 普通节点的日志级别设为 `debug`；
  - 日志页本地保留上限从 400 行提高到 4000 行，方便一次复制完整链路日志。
- 连接中切换开关会自动重连隧道使配置生效；会增加日志量、磁盘写入和耗电，排查完建议关闭。
- 日志页仍支持左上角「复制」整页日志，直接粘贴给开发者分析。

## 0.4.6 / build 78（日志页复制按钮）

- 日志详情页左上角新增「复制」按钮，复制当前显示的全部日志；其余同 build 77。

## 0.4.6 / build 77（多设备自动隧道地址）

- 服务端 `-multi` 下每个客户端必须有独立 `tun-addr`，但 iOS 之前固定 `10.9.0.2/24`（IPv6 固定 `fd09::2/64`），和 Mac/另一台 iPhone 同时在线会撞地址，导致服务端警告 `two sessions have the address 10.9.0.2`、回包错发、断流/高丢包/路径只剩 1 条。
- iOS 现在为本机自动生成并持久化隧道地址 `10.9.0.64-250/24`（按 `identifierForVendor` 稳定派生），IPv6 同步派生 `fd09::<末段十六进制>/64`；同一台设备重启/重装前保持稳定，多台设备不再默认共用 `10.9.0.2`。
- 节点链接显式写 `ip=` 时仍优先使用（兼容已手动指定地址的节点）；未写 `ip=` 时自动使用本机地址，无需再手动给每台设备配 `ip=`。

## 0.4.6 / build 76（313.43）

- 核心 vendored 同步 **tsubasa / yamabiko 313.43**：
  - 313.42/313.43 修复：nftables 主机上 `-gateway` 防火墙规则反复重装占满 CPU；防火墙清空链后自动恢复规则；`-routes` 下 Linux 客户端本机服务被外网访问的回包问题；Mesh 刚加入时首个连接偶发被切断。
  - 313.43 新增首次访问站点提前建连（`-streams`，需两端 313.43+）：客户端 DNS 未返回时先给站点一个代表地址（`names/stand.go`），服务端同时解析并建连，首访站点快约 1 个 RTT；页面在 60 字节小包后不再被拖慢（流尾速）；`names.at-once = false` 可关闭提前建连；`[gateway]` 支持仅 nft 的 Linux 路由/OpenWrt 部署。
  - 适配 `mobile.TunnelControl` 新返回类型 `*mobile.Answer`（桥接仍输出 `{"status","body"}`），`mobile.Logs()` 改为增量日志；新增 `names/stand.go`、`standpackets.go`、`standin.go` 等 313.43 源码。
  - 保留全部本地补丁：省电静默阈值 1.5s、空闲多路径停止 5s 轮询、paths 上限 4、逐通道接力、懒加载 lane、`route.default-lane`、wake 统计、`hello=browser` 探测一致、`Tracef` 启动追踪；`lanes.go` 的 `StandIns` 处理与 `route.default-lane` 兼容。
- 在线规则保持 build 73：去掉 Antigravity 分组/规则；保留王者荣耀国际服 v12 规则。
- 服务端一键脚本同步 313.43（见 `server/README.md`）。

## 0.4.5 / build 75（节点链接去掉默认 ip=）

- 隧道网段固定默认 `10.9.0.0/24`（客户端默认 `tun-addr 10.9.0.2/24`，对应服务端 `-tun-addr 10.9.0.1/24`）：导入/导出/核心 URI 不再为每个节点写默认 `ip=10.9.0.0/24`，旧节点里存的默认值导出时也忽略；只有自定义网段才保留 `ip=`。
- 服务端一键脚本 `show_link` 同步不再输出 `ip=10.9.0.0/24`；macOS 面板解析旧链接兼容 `x-transport=auto` 并把默认 `ip` 固化为 `10.9.0.0/24`。

## 0.4.5 / build 74（313.34）

- 核心 vendored 同步 313.34：tsubasa 恢复自定义路由/直连路由（修复 313.33 误删服务器路由导致经自定义路由的服务器连不上）、突发丢包处理 CPU 降低约 17%；yamabiko 同步 313.34。保留全部本地补丁（省电静默阈值 1.5s、空闲多路径停止 5s 轮询、paths 上限 4、逐通道接力、懒加载 lane、route.default-lane、wake 统计、hello=browser 探测一致）。
- 在线规则保持 build 73：去掉 Antigravity 分组/规则；保留王者荣耀国际服 v12 规则。
- 服务端一键脚本同步 313.34 并新增多 VPS Mesh 组网（菜单 11 / `mesh` 子命令，详见 `server/README.md`）。

## 0.4.4 / build 73（省电修复 + 去掉 Antigravity）

- 去掉在线分组「Antigravity」：不再下载/展开 `tsuxray-antigravity`，旧设置里的 provider、`RULE-SET` 行和同名策略组升级时自动清理；macOS 面板仍保留该组（仓库规则文件未删）。
- 省电修复（针对 313.33 升级后耗电上升）：
  - 313.33 新增 QUIC look 的 `Unheard` 重拨：2 个问题 300ms 未回就换服务器重连，手机网络抖动时会频繁重握手（PQ 密钥派生 + 新 socket），耗电上升。本地补丁改为持续静默 ≥1.5s 才判定 silent，真断线仍约 3s 内切换。
  - 多路径空闲收敛到 1 条保活后，不再每 5s 轮询 `exploreLoop`；有流量时由 `PathNews` 事件唤醒重新打开通道。

## 0.4.4 / build 72（313.33）

- 核心 vendored 同步 313.33：tsubasa `58b7241`、yamabiko `b1fcffb`；保留本地补丁（路径空闲收敛/relay 替换、probeIdle=15s、wake 统计、懒加载 lane、route.default-lane、paths 上限 4、hello=browser 探测一致）。
- 313.33 服务端链接适配：`look=quic` 可省略 `sni`（客户端自动从 16 个 HTTP/3 站点选站并在被拦时换站/换端口）；导入/导出链接改用官方 `transport=faketcp-auto` 格式并带 `ip=`；旧 google/youtube/facebook 伪装域名自动映射为留空自动选站。
- 设置与规则：在线规则 v12 王者荣耀国际服；支持 `let-in` 等 313.33 新字段透传；导出/导入校验放宽 look 无 sni。
- 服务端一键脚本同步 313.33（见 `server/`）。
（`github.com/xtls/libxray` `v1.261222.0`）。

## 0.4.3 / build 71（在线规则 v12：王者荣耀国际服）

- 新增在线分组「王者荣耀国际服」（`honor-of-kings`）：11 条域名 + 2 条 `IP-CIDR,no-resolve` + `GEOIP,CN,DIRECT`，排在 全球直连 之前；分组页可选节点或直连。旧设置升级自动补 provider 与 `RULE-SET` 行。
- 在线 classical 规则支持行内策略（`DIRECT`/`PROXY`/`REJECT`）覆盖分组策略；`GEOIP,CN,DIRECT` 靠此保持非 HoK 的国内 IP 直连（tsubasa 核心忽略 GEOIP，仍由 `domestic=cn` 兜底）。
- 不加 `GEOIP,SG/HK`：内置 Xray `geoip.dat` 只有 CN/PRIVATE/分类共 22 项，没有 SG/HK 等国家数据，写了会让 Xray 加载规则失败；逐国家 GEOIP 也会误伤该地区全部流量。规则详情见 `rules/README.md`。

## 0.4.3 / build 70（313.05）

- 核心 vendored 同步 313.05 并钉 commit：tsubasa `14fe23b`、yamabiko `ae31ce7`
  （module `v1.313.5` 缺 socket-room 修复，不用）。313 与 310/312 同代互通，
  服务端不升也能连；新特性（浏览器式 hello 双钥匙等）需两端都新。
- 本地补丁全部回放：12 组在线规则（源仍 `ryty1/tsuxray`）、paths 上限 4 硬顶、
  逐通道接力、60s 空闲回收到 1、假活跃替换、`cc=auto` 按丢包、lazy lanes、
  `route.default-lane`、wake 计数。`netstack`/`procmatch` 随上游移到 tsubasa 树。
- 313 适配：不再写 obfs `prefix="tls"`（UDP 以 TLS 记录头开头是指纹，留空按
  线路选；旧链接 `obfs=tls` 只表示混淆开）；QUIC look 的 sni 若是
  www.google.com / www.youtube.com / www.facebook.com，连接时自动换
  www.fastly.com；链接 `hello=browser` 透传（服务端已 313 的标记）；
  `streams.udp` 保持关（出口 ≤312.25 时 QUIC-on-stream 约 1/10 速，节点全升
  313 后再考虑按节点开）。
- 上游 pingmike2 已吸收 PR #8（build 20、规则自托管、去 vendor），本树不整体
  rebase（会丢本地补丁与 ryty1 规则源）；其 Command/CommandReply 字段修复
  本树已有，核对无缺。
- 未真机验证（IPA 由用户跑 build-ipa.sh 后测）。
- 2026-12-28：构建优化（`-trimpath`、仅 arm64、`strip -x`、关闭 dSYM、DerivedData 移出源码树），IPA 约 33.6 MB；首页状态项固定显示不闪动，连接前按配置固定显示待命通道（未连接为灰色），日志改为最新在上倒序。

## 0.4.1 / build 26（312.25）

- yamabiko 与 tsubasa 整树 vendor 到 312.25：312 没有 TCP 通道，`transport=tcp/auto`
  按上游映射走 udp；上游 idle 已重构（Alarm 驱动 tend、rest/KeepOpen、FEC calm），
  build25 的 ack/FEC 定时器与 idle path collapse 不再重复叠加。
- 回放 build25 省电修复：智能巡检（事件驱动+退避、快照只写变化/40s 心跳）、kqueue
  utun 读、probeIdle 15s、keepalive 60s、lazy lanes（30 分钟无流量拆 lane 客户端）、
  IPv6 自动档=direct（按设置执行）、ReleaseMemory 只在足迹 >16MB、paths 上限 8、
  扩展自愈 + On-Demand 流量唤醒、省电模式默认关。wake 计数在 `/status` 的 `wake`。
- 本地补丁（vendored 树内标 `TsuXray local patch`）：tsubasa `link/paths.go`
  probeIdle、`relay/tend.go`+`relay/wakestats.go` wake 计数、`version` 钉 312.25；
  yamabiko `liveclient.go` lazy lanes、`control.go` wake、`tunnel.go` Tracef。
  发 PR 前需说明或剥离。服务端仍按自己的间隔探活，入站唤醒只降一部分。
- 电池/解锁唤醒未真机验证，不要当已修复。

## 0.4.0 加的优化

- `conn-window` 与 `paths` 上限按设备物理内存取档（≥6GB→6M/8 路，≥4GB→3M/4 路，否则 1M/2 路）。
- 心跳里的 `ReleaseMemory` 改成足迹 > 16MB 才做，别长期白耗电。
- 主页加「测速（下载 10 MB）」按钮和「丢包 x%：开 Copa 并重连」提示。
- DNS 缓存沿用已有的：Xray 侧 `serveStale` + `serveExpiredTTL=3600`，
  tsubasa 侧是 yamabiko 的 names 缓存（跨重启保留），没再加一层。

## 与安卓版的结构对应

| 安卓 | iOS |
| --- | --- |
| `TunService` + `libhev-socks5-tunnel.so`（VpnService 的 TUN fd） | 已移除（build 86 起不再使用 HevSocks5Tunnel） |
| `libyamabiko.so`（gojni，`Mobile.startTun(config, fd, protector)`） | `ios/core` 绑的 yamabiko `mobile` 包适配器模式：`StartTunnel(config, stateDir, flow)` 拿到 settings，系统侧 `NEPacketTunnelNetworkSettings` 由 Swift 设 |
| `libxray.so`（子进程） + hev | 已移除（build 86 起不再包含 libXray / Xray 核心） |
| `CoreService`（节点栈切换/重启/保活） | 系统管扩展进程的起停，App 侧 `TunnelManager` 起停 VPN |
| `MainActivity` 的配置生成 `buildRules` / `proxyOutboundJson` / `writeConfig` | `ios/App/ConfigBuilder.swift`（`yamabikoConfig` / `routingRules`） |
| 节点链接解析/导出 | `ios/App/Models.swift`（`LinkCodec`：仅 `tsubasa://`，含 base64 订阅内容） |

## 单 Go 运行时

`ios/core` 是一个 Go module，只 import `github.com/AFK-in-RL/yamabiko/mobile`（以及
vendored `tsubasa`/`yamabiko`），gomobile 编出一个 `TsuxrayCore.xcframework`；
build 86 起已移除 `libxray` 与 `HevSocks5Tunnel.xcframework`，节点类型只剩 `tsubasa`。

## 与上游 yamabiko 官方 iOS 版的差别

- 上游 `AFK-in-RL/yamabiko` 的 `mobile/vpn` 只跑 tsubasa；这里同样只保留 tsubasa（Xray 已移除）。
- 安卓版写的 TOML 里有 `[android]`、`control-token`、`sni` 这些 bigcow666 fork 私有键，
  上游 `configvalidate` 会报 unknown config key。iOS 这边改用上游认的写法：
  `[route] ipv6 / china-direct / rules`、`tcp-sni`，不写 `sni`、不写 `control`。
- 配置里显式写 `mode = "adapter"`，免得 `socks-listen` 之类的残留键把适配器模式误判成代理模式。
- 312 适配器模式里 `transport` 认 `udp` / `faketcp` / `faketcp-auto`，`tcp`/`auto` 映射成 `udp`。
  （之前试过把 `auto` 折成 `faketcp-auto`，iOS 扩展没有原始 socket 权限，**全部节点连不上**，已回滚。）
- 密码密钥派生（Argon2 要 64 MiB）在 App 进程做，`providerConfiguration["keys"]` 交给扩展；
  扩展里只调 `TsuxrayPrimeTsubasaKeys`。扩展内存上限约 50 MB，Go 运行时压到 32 MB。
- 上游没有的东西：节点列表/导入导出/订阅/手动分流规则/DNS 自定义/分组（全部基于 tsubasa 核心）。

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
  yamabiko 不支持 `geosite` / `geoip`。
- 安卓那套「智能 DNS」「IPv6 改写 v4rewrite」「分应用」、核心热替换、
  WebDAV 备份，iOS 版没做（本地备份也没有）。
- DNS 由 tsubasa/yamabiko 核心 names 缓存与 `route.domestic=cn` 处理；IPv6 默认 block（设置里可改成允许）。
- 「全局直连」模式下不启动 VPN（App 侧直接不连）。

## 本地做什么能验证

Go 核心（本机就能跑，不需要 Mac）：

```bash
cd ios/core
go test ./...                              # 起停 tsubasa 隧道 + SOCKS 请求
```

`validate_test.go` 里的两份配置是**照 Swift 的 `ConfigBuilder` 逐字抄的**，改
`ConfigBuilder` 的输出时请同步改它，否则核心报 unknown key 只能在 CI 里发现。
各 PR 带来的上游测试里读仓库根示例配置的 `TestExampleConfigsValidate` 已删（iOS fork 没有那个文件）。

Swift 侧只能在 CI 编（`macos-15-intel`，`xcodegen` + `xcodebuild CODE_SIGNING_ALLOWED=NO`，
`ldid_macosx_x86_64` 签名），`Frameworks/TsuxrayCore.xcframework` 由 `gomobile bind` 现编；
build 86 起不再嵌入 `HevSocks5Tunnel.xcframework` 与 geoip/geosite 数据。
arm64 的 `macos-15` runner 试过，抢不到机器，退回 intel 档。

## 分组（Clash 策略组）

「分组」页可以建策略组：起个名字、勾几个节点、指定当前用哪个。规则最后一栏写组名即可，
例如 `DOMAIN-SUFFIX,youtube.com,视频` + 组「视频」选节点 A，`DOMAIN-SUFFIX,netflix.com,奈飞`
+ 组「奈飞」选节点 B，就是 Clash 的分组分流（规则从上到下先命中先用）。

- tsubasa 路径：用 yamabiko 的 `nodes = ["tsubasa://…"]` + `active` + `[lanes]`，
  分组就是 lane；每个节点自带密码/传输/混淆，FEC/CC/streams 沿用当前节点，
  且适配器模式下 `IP-CIDR` 规则只能指 `direct`（和之前一样）。
- 组名不存在或组里没选节点时按 `PROXY` 走，主页黄字提示。
