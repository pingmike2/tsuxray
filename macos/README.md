# TsuBasa macOS（314.03-split1 / build 38，非官方构建）

> **Unofficial build — changed core**：本目录与发布包不是 AFK-in-RL 官方 Yamabiko 构建，核心经过本地修改（`core-patch/`）。
> 上游 yamabiko 按 PolyForm Noncommercial 1.0.0 许可发布：`LICENSE` 与 `NOTICE` 位于本目录，也会随 DMG 根目录及 `TsuBasa.app/Contents/Resources/` 一并分发。

TsuBasa 的 macOS 桌面客户端：SwiftUI 外壳 + yamabiko 314.03 核心（arm64，含本地 socks 分流转发补丁）+ 本地 Go 面板。
源码在本目录，非官方发布包为 `TsuBasa-314.03-macOS-arm64-unofficial-changed-core.dmg`（核心经过修改）。

## 目录

| 路径 | 说明 |
| --- | --- |
| `Yamabiko/` | SwiftUI 源码（窗口、核心进程管理、设置、内嵌 WebView 面板） |
| `Yamabiko/Resources/yamabiko` | yamabiko 314.03 核心（darwin/arm64，官方 v314.03 + `core-patch/` 本地补丁） |
| `core-patch/` | 核心补丁源码（`core.patch` + `socksroute.go`/`socksnodes.go` 及测试）：本地代理模式按 `route.rules` / `route.direct` / `route.domestic` 分流，支持多节点 + `[lanes]`，并让 `/status` 返回多路径 `paths` |
| `Yamabiko/Resources/yamabiko-helper`、`run-core.sh`、`yamabiko.example.toml`、`安装说明.txt`、`AppIcon.icns` | 运行时辅助脚本、示例配置、说明、图标 |
| `panel/` | `yamabiko-panel` Go 源码 + `index.html` + `rules/groups/*.txt`（v13 规则回退，含王者荣耀国际服） |
| `tools/trim_dwarf.py` | 移除 Go 二进制里 `strip(1)` 去不掉的压缩 `__DWARF` 段 |
| `LICENSE`、`NOTICE` | 上游 yamabiko 的许可证（PolyForm Noncommercial 1.0.0）与版权声明；同时复制进 app 包和 DMG 根目录 |
| `Yamabiko.xcodeproj`、`build-dmg.sh` | Xcode 工程与一键构建脚本 |

## 314.03 核心与 Mesh 组网（314.03-split1 / build 38）

- 核心同步上游 **yamabiko 314.03**（tsubasa v1.314.3）：安全修复（持有密码者可结束服务端/耗尽内存、流编号/网络地址会话攻击）、Mac fake-TCP 与其他 VPN 共存、fake-TCP 上传性能大幅提升、控制面 socket 回退修复、新配置字段 `server-ports`（面板已保留读写）。
- `core-patch/core.patch` 基于 314.03 重做，SOCKS 本地代理多节点/策略组/TUN 策略组/DNS 刷新/`route.default-lane` 等本地补丁全部保留；`go test ./internal/yamabiko/` 通过。
- 面板新增「组网」页（Mesh）：调用核心控制面 `GET /mesh`、`POST /mesh/new|join|leave`，支持创建网络、粘贴服务端邀请码/分享码加入、离开网络、查看成员/权限/公网地址，并把带 `exit` 权限的成员设为当前出口（`NAME.internal`）。
- Mesh 仅在 **TUN 全局模式** 下生效（上游限制：Mesh 节点需要适配器）；本地代理 SOCKS 模式不支持，面板会提示。加入后的成员信息保存在配置目录旁 `mesh/`，重启核心仍保持。

## 界面命名与面板更新（314.03-split1 / build 38）

- 应用显示名/窗口标题/菜单栏/面板/提示文案统一为 **TsuBasa**（内部配置目录 `~/Library/Application Support/Yamabiko`、日志目录、helper 名与 `X-Yamabiko-Panel` 请求头保留兼容，不迁移用户配置）。
- 面板侧边栏品牌 logo 改用应用图标上的土拨鼠（128×128 PNG 内嵌进 `panel/index.html`，离线可用）。
- 「代理」页节点卡片不再显示延迟；顶栏 RTT 仅在首页显示；首页保留延迟统计卡、路径 RTT 与节点延迟。
- 应用图标由原图 `1.png` 中心裁切铺满 1024×1024（无补边），生成 `AppIcon.icns` / iOS AppIcon。
- 安装说明同步版本号、配置路径与界面说明。

## sni 默认项文案（314.03-split1 / build 38）

- 设置页与节点编辑弹窗的 sni 下拉默认项改为「自动」（去掉括号说明）。

## 面板节点编辑（314.03-split1 / build 38）

- 节点卡片新增「编辑」按钮：可修改节点名、服务器、端口、密码、传输（faketcp-auto/udp/faketcp）、伪装 look（quic/tls/关）、伪装域名 sni（自动 / 29 个 Akamai 站点 / 自定义…）。
- 保存时生成干净的 314.03 链接（`transport/look/sni/hello/via/ip/also`），保留原链接的 `via`/`ip`/`also`；改名时同步更新 `active` 与 `[lanes]` 引用；保存后重启核心生效。

## 面板精简（314.03-split1 / build 38）

- 面板设置删除 Copa CC（`cc.mode` / `cc.enabled`）控件，保存时不再写 `[cc]`（314.03 默认关闭）；示例配置同步移除 `[cc]`。
- 保留「伪装 look（look）」与「伪装域名（look-name / sni）」下拉（默认自动，内置 29 个 Akamai 站点，保留当前自定义值）。

## 伪装 sni 可选下拉（314.03-split1 / build 38）

- 面板设置新增「伪装 look（look）」下拉（`quic` / `tls` / 关闭）和「伪装域名（look-name / sni）」下拉：
  - 默认「自动（默认，29 个 Akamai 站点）」= `look-name` 留空，客户端自动选站；
  - 内置 29 个 Akamai HTTP/3 站点；配置里已有的自定义 `look-name` 会作为当前自定义项保留；
  - 保存时写回 `look` / `look-name`，核心重启后生效。

## 314.03 专用参数清理（314.03-split1 / build 38）

- 严格只接受 314.03 canonical 链接字段 `transport/look/sni/hello/via/ip/also`；旧 `x-transport`、`transport=tcp/auto`、`look=tls(udp)`、`obfs` 等别名直接拒绝。
- 面板移除 `obfs` 开关与 `obfs_prefix` 字段；传输选项只保留 `faketcp-auto` / `udp` / `faketcp`；`cc.mode` 标签去掉旧“节点链接 cc= 优先”。
- 删除旧 `macfix` 预处理：314.03 已原生支持 macOS `route.rules` 的 `cidr` 规则，不再删除地址规则，也不再改写已废弃的 `apps.enabled`；`yamabiko-helper` 不再调用 `fix-macos`。
- 移除状态接口旧扁平字段回退（只读 `stats`）；示例配置/安装说明链接改为 `?transport=faketcp-auto&look=quic&hello=browser#名字`，去掉 `fec/cc/streams/hop` 与 `[obfs]` 示例。
- 核心/面板版本 `314.03-split1 / build 38`。

## 314.03 适配（314.03-split1 / build 38）

- 核心同步上游 **yamabiko 314.03**（313.70/314.03）：修复旧服务端/客户端可被伪造报告或单个数据报停止的安全问题；内存占用大幅降低；规则引擎支持 port/tcp/udp/device/country/geosite/lua/ask/tree 与多出口 lane；Mac 原生支持 `transport=faketcp`/`faketcp-auto`（BPF，无需驱动/防火墙规则）；QUIC look 数据报不超过 1250 字节、自动站点改为 29 个 Akamai 站点。
- `core-patch/core.patch` 基于 v314.03 重做：本地代理 `socks-listen` 模式仍支持 `nodes` + `[lanes]` + `route.rules`/`route.direct`/`route.domestic` 分流与多节点；TUN 策略组 `direct`/`block`/`proxy` 改写为规则生效；启动/退出 TUN 刷新 macOS DNS 缓存；`/nodes` 允许 `faketcp-auto + look=quic` 走 UDP 探测；`paths` 面板显示 `selected` 字段。
- 面板适配 314.03 字段模型：不再提交已移除的 `apps_enabled/apps_direct/apps_smart/apps_proxy` 字段（避免核心严格 JSON 解码拒绝保存），仅保留 `apps.smart-dns`；继续保留 `route.default-lane` 支持；内嵌规则回退仍为 v13。
- 面板本地代理/多节点 lanes 测试（`go test ./internal/yamabiko`）通过。

## 314.03 适配

- 核心控制接口：`control = "127.0.0.1:9301"` 时 TCP 仅提供只读状态，完整 API 在配置文件旁的
  unix socket（`yamabiko.sock`；或 `control = "unix:..."` 指定的路径）。面板从 `-config` 推导
  socket 路径，所有操作走 unix socket；核心未运行时面板直接离线读写配置文件（字段模型与
  314.03 `/config/fields` 对齐，写出的 TOML 通过 `yamabiko -check`）。
- Swift 外壳通过面板 `/api/status` 读取状态（兼容嵌套 `stats` 与 offline），停止核心走面板
  `/api/quit` → unix `/quit`。
- 节点/链接：隧道网段固定默认 `10.9.0.0/24`（客户端 `tun-addr 10.9.0.2/24`），节点链接不再逐个写 `ip=`（自定义网段才保留）；只接受 314.03 canonical 链接字段（拒绝旧 `x-transport`/`tcp`/`auto` 别名）；支持 `look=quic` 无 `sni`（自动从 29 个 Akamai 站点选站）；面板添加/订阅/切换/规则/模式/默认 v13
  分组恢复（含王者荣耀国际服、苹果服务默认直连、保留现有策略组选择与自定义规则）。
- 本地代理（SOCKS）模式：Swift 外壳生成的 `yamabiko-socks.toml` 保留主配置的 `nodes` / `active` /
  `[lanes]` / `route.rules`（只去掉 TUN 专用键并强制 `route.ipv6=block`），控制 socket 与主配置共用
  `yamabiko.sock`；面板在本地代理下仍读写主配置，切换节点/策略组保存后重启核心生效。
- 本地代理分流 + 多节点 lanes（`core-patch/`）：上游 313.33-314.03 的 socks 模式忽略
  `route.rules`/`route.direct`/`route.domestic` 且不支持 `nodes`/`[lanes]`。补丁让 SOCKS5/HTTP 入口按同一套
  规则分流，并为默认节点和每个策略组指向的节点分别建立独立会话（各自 netstack/stream 客户端）：
  策略组值可为节点名、`direct`（直连）、`block`/`reject`（拒绝）、`proxy`（当前默认节点）；未知节点拒绝。
  默认节点同步启动，其余节点后台启动（未就绪的 lane 暂时拒绝，和 TUN 模式一致）；TUN 模式不受影响。
- 节点探测：`/nodes` 允许 `transport=faketcp-auto&look=quic` 走 UDP 探测（UDP 优先），本地代理和 TUN 模式下
  面板都会显示所有节点的有效状态与延迟，不再只有一个节点显示有效。
- 多路径显示：本地代理的 `/status` 通过 socksPool.Paths() 返回默认节点会话的 `paths`，面板首页的多路径卡片
  与 TUN 模式一致显示活跃路径数、流量占比、RTT 和丢包。`/status` 的每条路径新增 `selected`（真正被选为承载），
  面板只把 `selected` 路径算作活跃轨道并按 1..N 编号，不再把核心额外打开的备用/试探通道（最多 2*paths+2，上限 16）
  或 3 秒内刚用过数据的路径算进去，避免出现 `9/8 条活跃`、`轨道 14`。流量占比也按同一批 selected 路径归一化。
- 面板说明文字修正：节点页/策略组/设置页的“立即生效”说明区分 TUN 与本地代理（本地代理保存后需重启核心）；
  策略组说明不再声称与 IPA 同步 Antigravity（iOS IPA v13 起已移除，macOS 面板保留）。
- TUN 模式策略组修复：上游 yamabiko 314.03 的 TUN `[lanes]` 只认节点名，策略组设为 `direct`/`block`/`reject`/`proxy`
  会被当成未知节点关闭并拒绝连接（日志 `lane "apple" is set to "direct" ... it is closed`），而本地代理补丁和面板
  支持这些目标，导致“本地代理有效、TUN 分流无效”。`core.patch` 现在在 TUN 模式下把指向这些策略组的规则改写为
  对应的 `direct`/`block`/`proxy` 规则并跳过客户端启动：`direct` 走直连/国内 DNS、`block` 拒绝、`proxy` 跟随当前节点，
  节点策略组行为不变；`lanes_control_test.go` 覆盖该行为。
- TUN 模式 DNS 学习修复：TUN 启动接管系统 DNS 时刷新 macOS 解析缓存（`dscacheutil -flushcache` + 重启
  mDNSResponder），避免切到 TUN 前缓存的域名/IP 绕过核心，导致按域名/策略组的分流规则失效（需重启 TUN 核心生效）。
- 314.03 核心适配：面板字段模型新增 `names.at-once`（`names_at_once`）与 `route.default-lane`（`route_default_lane`），
  离线读写/保存配置时不再丢失这两个字段；核心自带首次访问站点提前建连（`-streams`，需服务端 313.43+）、
  流尾速提升、防火墙重载后恢复规则、`-gateway` nftables 修复等，TUN 模式直接生效；本地代理模式继续使用同一套
  socks 分流/多节点补丁（已重新基于 314.03 生成 `core-patch/core.patch`，`go test ./internal/yamabiko` 通过）。

## 构建 DMG

需要 macOS arm64、Xcode（含命令行工具）、Go 1.27+ 和 Python 3：

```bash
cd macos
bash build-dmg.sh
# 默认输出：~/Desktop/TsuBasa-314.03-macOS-arm64-unofficial-changed-core.dmg
# 也可以指定路径：bash build-dmg.sh /path/to/out.dmg
```

脚本会：

1. 用 Go 从 `panel/` 构建 arm64 `yamabiko-panel`（内嵌 `panel/index.html` 与 v13 规则回退）；
2. 在临时目录里 `xcodebuild`（Release，不污染源码树），`strip -x` 主程序、核心与面板；
3. 用 `tools/trim_dwarf.py` 移除核心的 Go 压缩 `__zdebug_*` / `__DWARF` 段（官方核心已无 DWARF）；
4. 先签内嵌工具、最后签 app bundle（ad-hoc），校验签名/版本/嵌入 HTML；
5. 把 `LICENSE`/`NOTICE` 复制进 `TsuBasa.app/Contents/Resources/` 与 DMG 根目录，生成压缩 DMG、挂载校验后原子替换目标文件。

脚本只做 ad-hoc 签名，没有 Developer ID 与公证。首次打开如提示已损坏，可执行：

```bash
xattr -cr /Applications/TsuBasa.app
```

## 面板修改说明

- 面板页面在 `panel/index.html`，每 2 秒轮询 `/api/status`；后端在 `panel/main.go`、`panel/fields.go`。
- 规则去重（v13）：内嵌 `rules/groups/*.txt` 已清理组内父子后缀/关键词重复与跨组重复；面板「更新远程规则」写入配置时按「同类型同值只留第一条」去重，旧配置里的过期重复规则（如旧的 ai/streaming/social 与现行组重叠项）不会覆盖现行分组规则；有意的更具体覆盖（app-purify 子域拦截、delivery.mp.microsoft.com 直连）保留。
- 多路径卡片：绿条为**累计流量占比**（按各线路累计 `sent+received` 包量分摊全局累计 `bytes_up+bytes_down`，核心没有单线路字节计数），悬停行可看估算累计流量与收/发包数。
- 修改面板后重新运行 `build-dmg.sh` 即可，不再需要定长嵌入补丁。

## 版本

- 应用版本：`314.03-split1`，build `38`
- 核心：`yamabiko 314.03 (wire protocol 2; go1.27.5 darwin/arm64; fec amx)`（313.70/314.03：修复服务端被单数据报/伪造报告停止、内存大幅优化、规则引擎扩展与 macOS fake-TCP 等）
- 面板：`yamabiko-panel 314.03-split1`
