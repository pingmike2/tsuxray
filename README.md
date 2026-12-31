# TsuBasa · tsubasa 服务端一键脚本

> **非官方构建（Unofficial build，核心经过修改 / changed core）**
>
> 本项目不是 [AFK-in-RL](https://github.com/AFK-in-RL) 官方发布。macOS（TsuBasa）与 iOS（TsuBasa）
> 安装包内的 `yamabiko` / `tsubasa` 核心包含本地修改（见 [`macos/core-patch/`](macos/core-patch/) 与
> [`ios/core/`](ios/core/)）。上游代码按 **PolyForm Noncommercial 1.0.0** 许可发布，附带
> `NOTICE`（Required Notice: Copyright 2026 AFK-in-RL）。`LICENSE` 与 `NOTICE` 已放入
> [`ios/core/yamabiko/`](ios/core/yamabiko/)、[`macos/`](macos/) 源码目录，并随
> `TsuBasa-*.dmg` 与 `TsuBasa-*.ipa` 安装包一并分发。

本项目包含三部分：

| 组件 | 说明 | 当前版本 | 发布文件 |
| --- | --- | --- | --- |
| **iOS 客户端 TsuBasa** | tsubasa 隧道（已移除 Xray 核心/HevSocks5Tunnel） | `0.4.7 / build 89` | `TsuBasa-0.4.7-build89.ipa` |
| **macOS 客户端 TsuBasa** | SwiftUI 外壳 + yamabiko 314.03 核心（含本地修改）+ 本地 Go 面板 | `314.03-split1 / build 38` | `TsuBasa-314.03-macOS-arm64-unofficial-changed-core.dmg` |
| **服务端一键脚本** | `tsubasa-tun -mode server` 安装/管理/更新 + 多 VPS Mesh（314.03 专用） | 核心 `314.03` | [`server/install.sh`](server/install.sh) |

- 发布页：<https://github.com/ryty1/tsuxray/releases/tag/ios-v0.4.6>
- 上游项目：[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) · [AFK-in-RL/yamabiko](https://github.com/AFK-in-RL/yamabiko)

---

## 目录

- [快速下载与校验](#快速下载与校验)
- [核心 314.03 能力与兼容性](#核心-31390-能力与兼容性)
- [iOS TsuBasa](#ios-tsubasa)
- [macOS TsuBasa](#macos-tsubasa)
- [服务端一键脚本](#服务端一键脚本)
- [节点链接与隧道地址](#节点链接与隧道地址)
- [分流规则与策略组](#分流规则与策略组)
- [常见问题与排查](#常见问题与排查)
- [从源码构建](#从源码构建)
- [版本演进记录](#版本演进记录)
- [许可证与声明](#许可证与声明)

---

## 快速下载与校验

### iOS IPA

- 文件：`TsuBasa-0.4.7-build89.ipa`（无签名，适用于 TrollStore / 越狱自签 / 自签工具）
- 版本：`0.4.7 / build 89`，核心 `314.03`，在线规则 v13，iOS 15.0+，arm64
- SHA-256：`434cee361fe1a664ed973019ba3e8754a8a408d8ce574832779123cd7b7c40da`
- 详细说明：[`docs/ios.md`](docs/ios.md)

### macOS DMG

- 文件：`TsuBasa-314.03-macOS-arm64-unofficial-changed-core.dmg`
  （**非官方构建，核心经过修改**）
- 应用版本：`314.03-split1 / build 38`，核心 `yamabiko 314.03`，arm64，面板内嵌 v13 规则
- SHA-256：`30d1c1032e5ec61220559f31ffc8f33e8c1594a5afa3386937a8a796faf2b5ff`
- 包内包含 `LICENSE` / `NOTICE`（DMG 根目录与 `TsuBasa.app/Contents/Resources/`）
- 详细说明与构建方法：[`macos/README.md`](macos/README.md)
- 首次打开提示“已损坏”：
  ```bash
  xattr -cr /Applications/TsuBasa.app
  ```

### 服务端

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/ryty1/tsuxray/main/server/install.sh)
```

- 固定核心 `314.03`（314.03 专用，不兼容旧核心/旧链接字段），下载官方 `tsubasa-314.03-linux-{amd64,arm64}.tar.gz` 并用 `SHA256SUMS-314.03` 校验
- **安全更新**：313.44+ 修复 313.43 及更早服务端可被持有密码者/单个数据报/伪造报告停止的问题，旧服务端请尽快升级
- 节点链接只输出 314.03 核心实际解析的字段：`transport=faketcp-auto&look=quic[&sni=域名]&hello=browser#节点名`；不再输出 `fec/cc/streams/hop/obfs/ip` 等旧版或应用侧干扰参数
- 详细说明：[`server/README.md`](server/README.md)

> 需要 root；云安全组和本机防火墙需放行所选 UDP/TCP 端口（段），使用 QUIC look 换端口容错时建议放行完整端口段及 nftables 备用端口。

---

## 核心 314.03 能力与兼容性

当前 iOS 与 macOS 核心同步上游 **tsubasa / yamabiko 314.03**（wire protocol 2），与 310 / 312 / 313 客户端可互通。

- **安全修复（务必更新服务端）**：313.44+ 修复 312.25–313.43 服务端可被持有密码者用单个短数据报/伪造报告停止的问题；`-out` 越权、fake-TCP 无会话段、`-carry-listen` + `-mesh` 等问题一并修复。
- **iPhone 内存大幅优化**：313.70/314.03 减少乱序包缓存与队列占用，按系统可用内存动态限流；多下载并发更快、更不容易被系统因 50MB 限制结束 VPN（iOS 已接入 `os_proc_available_memory` → `PacketFlow.MemoryLeft`）。
- **规则引擎扩展**：`route.rules` 支持 `port/tcp/udp/device/country/geosite/lua`、`ask` 询问、`tree`、脚本、多出口 lane（最近者）等；名称/网络规则仍按最接近匹配；我们的 iOS/macOS 面板继续使用原有域名/CIDR/lane 配置并保持兼容。
- **传输与性能**：QUIC look 数据报不超过浏览器长度（1250），默认站点换为 29 个 Akamai 站点；Mac 支持 `transport=faketcp`/`faketcp-auto`（BPF，无需驱动）；`via=`/`-streams` 上传下载提速、低丢包握手更快、`-streams` 尾包问题修复。
- **修复**：UDP 被限速时 `faketcp-auto` 数秒内切换；丢包后乱序队列不再翻倍占内存；规则关于程序/网络的首个连接正确生效；服务重启后旧连接立即重置；Mac/Windows/Linux 多项稳定性修复。
- **兼容性**：新增特性需两端 314.03+（部分 313.70+）；Mesh 需 313.34+ 全成员，建议全部统一到 314.03。

---

## iOS TsuBasa

源码：[`ios/`](ios/)；完整说明与历史：[`docs/ios.md`](docs/ios.md)。

### 功能

- 仅 **tsubasa 隧道**（yamabiko 核心直接驱动系统适配器）；build 86 起已移除 Xray 核心、libXray、HevSocks5Tunnel 与 Xray 节点 UI/配置，节点类型只有 `tsubasa`
- **Mesh 组网（0.4.7 / build 89 新增）**：在「组网」页粘贴服务端 `./install.sh mesh invite` 的邀请码或 `mesh share` 分享码即可加入自有机器/多 VPS 网络；可查看成员、把带 exit 权限的机器设为当前出口，成员名（如 `nas.internal`）由核心自动分流；需 TUN 模式且隧道运行中
- 应用显示名统一 **TsuBasa**，使用土拨鼠新图标；节点编辑只保留密码 / FEC / Streams / 传输 / 伪装 look / 伪装域名 sni 下拉
- 在线分组分流：连接/更新时拉取远程分组规则并缓存，失败使用上次缓存；当前规则 v13（2026-12-29 去重）；分组页可为每组单独选择节点或直连
- 多路径、`route.default-lane`、懒加载 lane、`cc=auto` 按实测丢包自动开关 Copa、`hello=browser`、`look=quic`、`streams.tcp`
- 分流诊断（本地规则判定 + `/names` / `/names/try`）、测速、日志详情页一键复制全部日志
- **设置 → 调试 → 详细日志**：默认关闭保持现有简报日志；打开后 tsubasa/yamabiko 核心写入 `verbose = true` 详细日志（路径试探、握手、FEC、重连等），日志页保留上限提升到 4000 行；连接中切换自动重启生效，关闭恢复原状
- **build 77 起自动隧道地址**：按设备 `identifierForVendor` 稳定派生并持久化 `10.9.0.64-250/24`，IPv6 同步派生 `fd09::<末段十六进制>/64`，不再默认与 Mac/另一台设备共用 `10.9.0.2`；节点链接显式 `ip=` 仍优先
- 去掉 Antigravity（iOS v13 起）；保留「王者荣耀国际服」规则（v13 去重）

### 安装与使用

1. 用 TrollStore 或自签工具安装 IPA。
2. 导入 `tsubasa://` 节点链接（或订阅），选择节点并连接。
3. 首次连接按提示允许 VPN 配置；日志页支持左上角「复制」整页日志。
4. 多设备共用服务端 `-multi` 时，**不要**在每台设备上写同一个 `ip=`；留空让 App 自动分配，或为每台手动指定不同的 `10.9.0.x/24`。

---

## macOS TsuBasa

源码：[`macos/`](macos/)；完整说明、构建、许可与补丁清单：[`macos/README.md`](macos/README.md)。

### 功能

- SwiftUI 桌面外壳 + 菜单栏常驻 + 内嵌 WebView 面板（Go 实现，`yamabiko-panel`）
- **TUN 全局模式**：系统 utun 接管全部流量，内置分流规则、域名/DNS 名称分流、策略组 `[lanes]`
  - 策略组支持节点、`direct` 直连、`block`/`reject` 拒绝、`proxy` 跟随当前节点
  - 启动时刷新 macOS DNS 缓存（重启 mDNSResponder / mDNSResponderHelper），确保切到 TUN 后域名规则立即生效
- **本地代理模式**：SOCKS5 / HTTP 共用 `127.0.0.1:1080`，免 root；通过本地补丁支持 `nodes`、`[lanes]`、`route.rules` / `route.direct` / `route.domestic`
- 节点探测（`/nodes`）：`faketcp-auto + look=quic` 走 UDP 探测，全部节点可显示延迟与有效性
- 多路径卡片：显示真实被选为承载的 `selected` 路径，流量占比按 selected 路径归一化
- 面板字段模型保留 `names.at-once` 与 `route.default-lane`
- **Mesh 组网（314.03-split1 新增）**：面板新增「组网」页，可创建网络、粘贴邀请码/分享码加入、离开网络、查看成员与公网地址，并把带 exit 权限的成员设为当前出口；需 TUN 全局模式（本地代理 SOCKS 不支持 Mesh）
- 面板/窗口/菜单统一显示 **TsuBasa**，面板侧边栏使用土拨鼠应用图标 logo；「代理」页节点卡片不显示延迟（首页保留延迟统计、路径 RTT 与节点延迟）
- 面板保留 314.03 新字段 `renew-flows`（同会话续流）与 `route.default-lane`；sni 下拉默认「自动」
- 非官方 DMG 文件名含 `unofficial-changed-core`；应用与 DMG 内含上游 `LICENSE` / `NOTICE`

### 注意

- 不要与 Loon / Clash / FlowZ 等其他 TUN/VPN 同时运行；`198.19.0.0/16` 同时被上游 314.03 用作 DNS 代表地址段，会被其他 TUN 占用冲突。
- `transport=faketcp-auto` 在 macOS 313.70+ 已支持 fake-TCP（BPF 抓包，无需驱动/防火墙规则）；仍以 UDP 优先，UDP 被限速时自动切换。
- 主配置中 `verbose = true` 会记录每条代理连接，建议长期使用时关闭以降低日志量。
- 多设备同时连接同一 `-multi` 服务端时，Mac 默认 `10.9.0.2/24,fd09::2/64`，iOS 自动落在 `.64-.250`；不要手工把多台设备设成同一个地址。

---

## 服务端一键脚本

源码：[`server/install.sh`](server/install.sh)；完整文档：[`server/README.md`](server/README.md)。

### 安装、更新与常用菜单

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/ryty1/tsuxray/main/server/install.sh)
```

支持子命令：`install | update | status | link | password | port | restart | logs | config | uninstall | mesh`

- 1) 安装/重装　2) 更新核心　3) 状态　4) 节点链接　5) 改密码　6) 改端口　7) 重启　8) 日志　9) 修改配置　10) 卸载　11) Mesh 组网
- 更新核心保留端口/密码/look-name/节点名/streams/Mesh 配置并自动校验、失败回滚；自动把 `config.env` 重写为干净的 314.03 配置
- 默认服务端参数：
  `-mode server -listen :端口[-端口] -tun-addr 10.9.0.1/24,fd09::1/64 -gateway -fec -streams -multi -transport auto`
- `config.env` 中 `STREAMS=1/0` 可开关流模式（默认开）；菜单 9 提示 `streams 流模式 (1开/0关)`；菜单 3 显示 `streams=开/关`；关闭后启动参数不带 `-streams`（`streams` 是服务端参数，不进链接）
- `look-name/sni`：固定 `look=quic`，sni 默认留空（自动 29 个 Akamai HTTP/3 站点）；菜单 9 已有值回车保留，输入 `-` 清除为自动选站；自定义域名直接校验，google/youtube/facebook 会被拒绝并改为自动选站
  - 网络对自动站点不稳定时建议设固定 `www.fastly.com`
- **多 VPS Mesh 组网**：`mesh new/invite/join/show/share/out/at/off/help`，服务端自动加 `-mesh <DIR>`（隐含 `-multi`），首台 `-can own,server` 保存网络密钥，支持 `-out NAME` / `BY>NAME` 出口
- `-client-to-client` 脚本默认不启用；手动启用时被连入的客户端需配置 `let-in = true`

### 防火墙与端口

- UDP/TCP 端口（段）需在云安全组 + 本机放行
- `-gateway` 需要 `nft` 或 `iptables`；314.03 起 `[gateway]` 支持仅 nft
- 使用 QUIC look 自动换站/换端口时，需要 Linux nftables 防火墙开启（脚本默认传 `-firewall`，可手动加 `-firewall=false` 关闭但会失去备用端口）且云安全组放行备用 UDP 端口

---

## 节点链接与隧道地址

### 节点链接格式

与官方 314.03 `tsubasa-tun -link` 对齐：

```text
tsubasa://密码@服务器:端口?transport=faketcp-auto&look=quic&hello=browser#节点名
```

- **314.03 专用**：链接只包含核心实际解析的字段 `transport` / `look` / `sni` / `hello` / `via` / `ip` / `also` + `#节点名`
- 不再输出或解析 `fec/cc/streams/hop/max-rate/obfs` 等应用侧旧参数，也不接受 `x-transport`、`transport=tcp/auto`、`look=tls(udp)` 等旧别名
- `look=quic` 时 `sni` 可留空（客户端自动从 29 个 Akamai HTTP/3 站点选站）；建议在自动选站不稳的网络固定 `www.fastly.com`
- 需要指定伪装域名时加 `&sni=你的域名`（不要用 google/youtube/facebook）
- `paths`/`fec`/`cc`/`streams`/`hop` 由客户端配置控制，**不进节点链接**
- 默认隧道网段固定 `10.9.0.0/24`（服务端 `10.9.0.1/24`，客户端默认 `10.9.0.2/24`），链接不写 `ip=`；只有自定义地址才带 `ip=`
- `ip=` 也可指定网段（如 `ip=10.9.0.0/24`，客户端取段内 +2）或具体主机地址（如 `ip=10.9.0.3/24`）

### 多设备地址规则（重要）

服务端 `-multi` 下每个客户端必须有**不同的隧道内地址**：

| 设备 | 隧道地址 |
| --- | --- |
| macOS TsuBasa | `10.9.0.2/24,fd09::2/64`（主配置 `tun-addr`） |
| iOS TsuBasa build77+ | 自动 `10.9.0.64-250/24` + `fd09::<末段十六进制>/64`，按设备持久化 |
| 手工指定 | 节点链接加 `ip=10.9.0.x/24`（每台唯一；显式 `ip=` 优先） |

> 两端共用 `10.9.0.2` 时服务端会警告 `two sessions have the address 10.9.0.2 in the tunnel ... no answers to DNS or any other UDP`：回包错发、断流、高丢包、多路径只剩一条。遇到时：重启各 VPS 服务清掉旧会话，并让每台设备使用不同地址。

---

## 分流规则与策略组

规则源与说明：[`rules/README.md`](rules/README.md)。

- 在线规则 **v13**（iOS 与 macOS 面板共用规则源；2026-12-29 去重，分组表 631 → 479 条）：
  全球拦截 → 应用净化 → 王者荣耀国际服（`honor-of-kings`）→ 全球直连 → 微软服务 → 苹果服务 → 电报信息 → OpenAI → Antigravity → 油管视频 → 奈飞视频 → TikTok → 国外媒体
- 规则去重：删除组内被父级 `DOMAIN-SUFFIX` / 同组 `DOMAIN-KEYWORD` 覆盖的重复项、跨组重复项（如 Antigravity/YouTube 的 `142.250.0.0/15`、重复的 `GEOIP,CN`），保留有意的更具体覆盖（App净化在 `qq.com/baidu.com` 中拦截追踪子域、微软更新直连等）；详见 `rules/README.md`
- 苹果服务默认直连；分组页可为每组选节点 / 直连；未命中规则走首页当前节点
- `route.rules` 名称规则、`cidr` 规则、`route.direct` / `route.domestic` 在 TUN 与本地代理补丁中均生效
- DNS 规则判定：`verdict`（direct/proxy/block/domestic/foreign）、`by`（命中的规则）、`asked`（解析器）可在诊断页/控台 `/names` 查看

---

## 常见问题与排查

<details>
<summary><b>1. 多路径只剩 1 条 / 丢包很高 / 断流</b></summary>

- 先看服务端日志是否出现 `two sessions have the address 10.9.0.2`：这是多设备同地址冲突，按上文分配独立隧道 IP 并重启所有 VPS 服务。
- 再看客户端日志中 `paths (* carries traffic)`：带 `*` 的路径才是承载路径；大量不带 `*` 的路径高丢包且不断 `not taken up ... on trial`，通常是当前 VPS 线路/端口丢包，可换节点或检查 VPS 网络、安全组端口。
- 本地代理模式日志出现 `socks route ...` 表示按域名/规则匹配正常（如 `google.com` → 指定 lane）。

</details>

<details>
<summary><b>2. TUN 模式下域名分流不生效</b></summary>

- macOS 必须在启动 TUN 时刷新 DNS 缓存（当前 split1 已自动重启 mDNSResponder / mDNSResponderHelper）；仍异常可退出浏览器重开清掉浏览器自身 DNS/连接缓存。
- 不要与其他 TUN/VPN（Loon、Clash、FlowZ 等）同时运行，否则路由和 `198.19.0.0/16` 冲突。
- 策略组值为 `direct`/`block`/`proxy` 在 TUN 下由 `core-patch` 转为对应规则生效；未知节点名会被关闭并拒绝连接。

</details>

<details>
<summary><b>3. 日志太多 / 想看某域名走了哪条规则</b></summary>

- 主配置 `verbose = true` 会记录每条连接，长期运行可改为 `false`。
- iOS：日志详情页左上角「复制」一键复制当前全部日志。
- 诊断页：输入域名查询本地规则判定；或「手动拉取最近域名」查看核心 `/names` 的 verdict / by / asked。

</details>

<details>
<summary><b>4. 服务端 streams / 首访提前建连</b></summary>

- 服务端 `-streams`（脚本默认带；`config.env` `STREAMS=1`），客户端 `[streams] tcp = true`（默认），客户端日志应出现 `the exit takes streams`。
- 首访提前建连需两端 314.03 且 `names.at-once` 未关闭；默认开启。

</details>

<details>
<summary><b>5. Mesh 用法速查</b></summary>

```bash
bash install.sh mesh help
bash install.sh mesh new vps-hk 203.0.113.10:15300   # 首台，输出网络密钥（只显示一次）
bash install.sh mesh invite server                    # 生成一次性邀请码（24h）
bash install.sh mesh join 'tsubasa-join:...' vps-jp 198.51.100.7:15300
bash install.sh mesh show
bash install.sh mesh out vps-hk                       # 本机客户端经 vps-hk 出口
bash install.sh mesh out 'vps-jp>vps-hk'              # 强制经中转
bash install.sh mesh share 'vps-hk:15300'
bash install.sh mesh at 203.0.113.10:15300
bash install.sh mesh off
```

</details>

---

## 从源码构建

### iOS

- 目录：[`ios/`](ios/)，XcodeGen 工程描述：`ios/project.yml`，核心 vendored：`ios/core/{tsubasa,yamabiko}`
- 依赖：macOS + Xcode（iOS SDK）、Go 1.27.5、XcodeGen 2.49.1、`gomobile`/`gobind`、`ldid`（不再依赖 HevSocks5Tunnel 与 Xray geo 数据）
- CI：`.github/workflows/ios.yml`（push 到 `main` 且 `ios/**` 变化时验证构建；手动 `workflow_dispatch` 发布 IPA 到 Releases）
- 本地构建脚本参考 `build-ipa.sh` 流程：`xcodegen generate` → `xcodebuild`（Release，不签名）→ `strip -x` → `ldid` 伪签名 → 打包为 `TsuBasa-0.4.7-build89.ipa`（应用显示名 TsuBasa）

### macOS

- 目录：[`macos/`](macos/)，见 [`macos/README.md`](macos/README.md)
- 一键构建（需要 macOS arm64、Xcode、Go 1.27+、Python 3）：
  ```bash
  cd macos
  bash build-dmg.sh
  # 输出：~/Desktop/TsuBasa-314.03-macOS-arm64-unofficial-changed-core.dmg
  ```
- 脚本会重建 `yamabiko-panel`、编译并裁剪 `TsuBasa.app`、复制 `LICENSE`/`NOTICE` 进 app 与 DMG 根目录、ad-hoc 签名并校验

### 服务端脚本

```bash
bash -n server/install.sh
```

- 更新核心通过官方 release tarball + `SHA256SUMS-<VERSION>` 校验，失败自动回滚
---

## 314.03 / TsuBasa 说明

- 核心同步 tsubasa / yamabiko **314.03**：修复持有密码者可结束服务端/耗尽内存、流编号与网络地址会话攻击；Mac fake-TCP 可与其他 VPN 共存；fake-TCP 上传性能大幅提升；面板控制 socket 回退修复；`server-ports` 新字段。
- iOS/macOS 客户端新增 Mesh 组网支持（加入/创建/离开、成员与出口管理、切换 Mesh 出口，需 TUN 模式）。
- IPA 已移除 Xray 核心、libXray、HevSocks5Tunnel 与相关节点 UI/配置，仅保留 tsubasa 隧道。
- IPA 与 DMG 应用统一改名 **TsuBasa**，统一使用新图标（源图 `~/Desktop/1.png`）；DMG 产物为 `TsuBasa-314.03-macOS-arm64-unofficial-changed-core.dmg`。

## 版本演进记录

### iOS

| 版本 | 主要内容 |
| --- | --- |
| **0.4.7 / build 89** | 核心同步 tsubasa/yamabiko **314.03**；新增「组网」Mesh 页面：加入/创建/离开网络、查看成员与出口、切换 Mesh 出口（TUN 模式）；修复 314.03 服务端安全与 fake-TCP 性能问题 |
| **0.4.6 / build 87** | sni 下拉默认项文案简化为「自动」（去掉括号说明）；macOS 面板同步 |
| **0.4.6 / build 86** | IPA 移除 Xray 核心、libXray、HevSocks5Tunnel 与 Xray 节点 UI/配置，仅保留 tsubasa 隧道；应用显示名改 TsuBasa，新图标 |
| **0.4.6 / build 85** | 节点编辑页精简：删除 Copa CC、hop、max-rate、via 输入项；不再写 `[cc]`（核心默认关），只保留密码/FEC/Streams/传输/look/sni 下拉 |
| **0.4.6 / build 83** | 伪装域名 sni 改为可选下拉：默认「自动（29 个 Akamai 站点）」，内置 29 个 Akamai HTTP/3 站点，保留「自定义…」输入；链接仍只在非自动时带 `sni=` |
| **0.4.6 / build 82** | 314.03 专用清理：分享/导入链接只保留 314.03 核心字段（`transport/look/sni/hello/via/ip/also`），移除 `x-transport`、`tcp/auto` 传输别名、`fec/cc/streams/hop/max-rate/obfs` 链接参数、google/youtube/facebook SNI 旧映射、混淆开关、每节点 `paths` 旧字段；固定 `hello=browser`；服务端脚本同步清理 |
| **0.4.6 / build 81** | 核心同步 tsubasa / yamabiko **314.03**（安全修复、iPhone 内存优化、新规则引擎/多出口 lane 适配）；接入 `PacketFlow.MemoryLeft`（`os_proc_available_memory`）；修复锁屏唤醒>30s 无条件重启核心导致每次亮屏重握手/断流 |
| **0.4.6 / build 80** | 在线规则 v13 去重（631→479 条）；`RuleParser` / `RuleExpander` 同类型同值只保留第一条，消除旧缓存/旧配置跨组重复导致的 Xray/yamabiko 判定不一致 |
| **0.4.6 / build 79** | 设置新增「调试 → 详细日志」开关：打开后核心输出 `verbose` 详细日志、日志页多留行数，关闭保持原状；连接中切换自动重连生效 |
| **0.4.6 / build 78** | 日志详情页左上角新增「复制」按钮，一键复制当前全部日志 |
| **0.4.6 / build 77** | 多设备自动隧道地址：`10.9.0.64-250/24` + `fd09::N/64`，避免多设备共用 `10.9.0.2`；与 build76 同核心 |
| **0.4.6 / build 76** | 核心同步 tsubasa / yamabiko 313.43；首访提前建连/流尾速/防火墙修复；适配 `mobile.TunnelControl` / 增量日志；保留全部本地补丁；`look=quic` 可省略 sni；去掉 Antigravity |
| 0.4.5 / build 75 | 节点链接去掉默认 `ip=10.9.0.0/24`；服务端脚本同步 |
| 0.4.5 / build 74 | 核心 313.34（恢复自定义/直连路由、CPU 优化）；服务端 Mesh 组网；规则 v12 |
| 0.4.4 / build 73、72 | 去掉 Antigravity；省电修复（QUIC look 静默 1.5s、空闲多路径停 5s 轮询）；核心 313.33（look 空 sni、`hello=browser`、自动选站） |
| 0.4.3 / build 71、70 | 规则 v12 王者荣耀国际服；核心 313.05；本地补丁回放 |
| 更早版本 | 见下方「早期版本详情」与 [`docs/ios.md`](docs/ios.md) |

### macOS TsuBasa

| 版本 | 主要内容 |
| --- | --- |
| **314.03-split1 / build 38** | 稳定性：面板进程异常退出时自动重启；新增 `~/Library/Logs/Yamabiko/app.log` 记录启动/退出/面板事件；菜单栏「停止核心（断开代理）」移至「重启核心」下方并明确文案，减少误触 |
| **314.03-split5 / build 36** | 文档全面更新：README / iOS / macOS 说明 / 安装说明统一 TsuBasa 命名，补充 314.03、移除 Xray、新图标、面板更新说明 |
| **314.03-split4 / build 35** | 面板侧边栏改用土拨鼠应用图标 logo（128×128 内嵌，离线可用） |
| **314.03-split4 / build 34** | 面板/窗口/菜单/提示统一改名 TsuBasa；「代理」页不再显示延迟（顶栏 RTT 仅首页显示，首页保留延迟统计与节点延迟）；安装说明同步 |
| **314.03-split3 / build 33** | 图标改为原图中心裁切铺满 1024×1024（去除深蓝补边） |
| **313.90-split2 / build 32** | 核心同步 313.90；IPA 移除 Xray/HevSocks5Tunnel；IPA/DMG 应用统一显示名 TsuBasa，新图标，非官方 DMG 名含 `unofficial-changed-core` |
| **313.90-split1 / build 31** | sni 下拉默认项文案简化为「自动」（设置页与节点编辑弹窗同步）；节点卡片编辑/设置精简/伪装 look+sni 下拉/313.90 字段与补丁适配 |
| **313.43-split5 / build 25** | 面板内嵌规则升级 v13 去重（631→479 条）；「更新远程规则」/ 默认规则写入按同类型同值首条优先，旧配置过期重复项不再覆盖现行规则 |
| **313.43-split4 / build 24** | 非官方 DMG 改名 `...-unofficial-changed-core.dmg`；源码/安装包补齐 `LICENSE`/`NOTICE`；TUN 启动刷新 DNS 缓存（修复 TUN 域名规则失效） |
| 313.43-split2 / build 22 | TUN 策略组 `direct`/`block`/`reject`/`proxy` 正确生效（修复 TUN 分流无效）；本地代理/多路径显示 |
| 313.43-split1 / build 21 | 核心同步 313.43；`core.patch` 重做；面板字段 `names.at-once`、`route.default-lane` |
| 313.34-split18 ~ split1 | 多路径按 `selected` 路径显示与流量占比、`/nodes` UDP 探测、本地代理多节点 lanes、初版 313.34 适配等，详见 [`macos/README.md`](macos/README.md) 与 Releases |

### 服务端脚本

| 版本 | 主要内容 |
| --- | --- |
| **314.03（专用）** | 固定核心 314.03（安全修复 313.44+：旧服务端可被单数据报/伪造报告停止；内存优化、新规则引擎、Mac fake-TCP 等）；节点链接只保留 `transport=faketcp-auto&look=quic[&sni=]&hello=browser#名字`，去掉 `fec/cc/streams/hop/obfs` 等旧干扰参数；固定 look=quic；`STREAMS=1/0` 可调；look-name 校验拒绝 google/youtube/facebook；`config.env` 去掉 `LOOK/CC/PATHS` 旧字段；多 VPS Mesh（菜单 11 / `mesh` 子命令） |
| 313.43 | 默认核心 313.43；nftables `-gateway` 修复、防火墙重载恢复、首访提前建连 |
| 313.34 | 核心 313.34；恢复路由修复；Mesh 首次加入；默认隧道网段 `10.9.0.0/24`、链接不写默认 `ip=` |
| 313.33 | `look=quic` 空 sni 自动选站/换端口、`hello=browser`、`look-name` 黑名单迁移 |

---

## 早期版本详情（0.4.2 / 0.4.3）

<details>
<summary><b>0.4.2（build 68）与 0.4.3（build 70）</b></summary>

0.4.2 与 0.4.3 均为 0.4.1 build 42 之后多轮修复的汇总发布，支持 iOS 15+，无签名/ldid 签名包，适用于 TrollStore / 自签安装，已真机验证。0.4.3 在 0.4.2 基础上的共同更新与新增内容：

- 在线分组分流规则：连接时自动拉取本仓库 `rules/groups/` 分组规则，失败时使用本地缓存，不阻断连接。
- 新增分组：全球直连、全球拦截、应用净化、微软服务、苹果服务、电报信息、OpenAI、Antigravity、油管视频、奈飞视频、TikTok、国外媒体；分组页可为每组单独选择节点或直连。
- TikTok 单独建组并补充域名规则；原有内置直连规则、原默认在线规则（Apple/iCloud/LAN/CN 等）合并进同名分组并去重。
- 分组规则补充 IP-CIDR 规则（电报、油管、TikTok、奈飞、微软、苹果等），全球直连含 GEOIP,CN。
- 多通道上限改为 4，活跃通道不超过设置值；空闲通道自动回收，首页不再显示待命通道。
- 假活跃修复：有上行无下行时逐通道接力替换坏通道，其余通道继续承载，不再整核重启；接力失败才兜底重启。
- 长时间锁屏后解锁自动恢复网络，无需进入 App；数据面死亡时自动释放网络，避免整机无网只能重启。
- 分流诊断改为本地按规则直接判定，可查 tiktok.com 等域名命中分组；最近域名改为手动拉取。
- 去掉节点选择、IP检测分组与漏网之鱼兜底组，未命中规则走首页选中节点；分流诊断探针显示改为「检查出口」。
- 设置「规则模式」第一档更名为「自动分流」。
- 去掉谷歌FCM分组（iOS 推送走 APNs）。
- 分组页连接数改为按组真实计数，不再各组显示共用节点总数。
- 核心更新至 313.05（钉 tsubasa 14fe23b / yamabiko ae31ce7），与 310/312 服务端互通；`cc=auto` 按实测丢包自动选择 Copa。
- 313 适配：去掉 obfs TLS 前缀指纹、QUIC look 三个被拦域名自动换 www.fastly.com、`hello=browser` 透传；节点编辑页新增浏览器 hello 开关，分享链接保留，连接与探测统一按浏览器式 hello 握手；`streams.udp` 保持关（旧服务端上更慢）。
- 0.4.3 / 2026-12-28 优化：
  - iOS IPA：`-trimpath`、仅 arm64、`strip -x`、关闭 dSYM、DerivedData 移出源码树，体积约 33.6 MB。
  - iOS 首页：状态项固定显示不随采样闪动；连接前按配置固定显示待命通道（未连接为灰色）；日志改为最新在上倒序。
  - macOS 桌面端（Yamabiko 313.05-split11 / build 11，arm64）：去掉主窗口顶部提示横幅；修复首页第一行统计卡布局；修复启动代理时快捷切换区域乱跳、选中节点启动瞬间跳到第一个的问题；多路径卡片绿条改为累计流量占比（按各线路累计包量分摊全局累计字节，空载时均分，实际流量经过的线路持续增大），去掉数字列，悬停行可看累计流量、占比与收/发包数；DMG 无损优化（核心/面板移除符号与 Go `__DWARF`，嵌入面板与源码一致，重新 ad-hoc 签名并校验）。
  - 源码：iOS 与 macOS（`ios/`、`macos/`）同步到 `main`；CI 在 push 时只验证构建，手动 `workflow_dispatch` 才更新 Release 的 IPA，不删除同版本其它资源。

</details>

## 许可证与声明

- 上游 yamabiko / tsubasa 代码采用 **PolyForm Noncommercial License 1.0.0**：
  - `LICENSE`：`ios/core/tsubasa/LICENSE`、`ios/core/yamabiko/LICENSE`、`ios/App/LICENSE`、`macos/LICENSE`
  - `NOTICE`：`ios/core/tsubasa/NOTICE`、`ios/core/yamabiko/NOTICE`、`ios/App/NOTICE`、`macos/NOTICE`
  - 安装包内：DMG 根目录与 `TsuBasa.app/Contents/Resources/`；IPA 内应用包（显示名 TsuBasa）
- **非官方构建声明**：本仓库不是 AFK-in-RL 官方仓库；TsuBasa macOS 与 TsuBasa iOS 安装包中的核心经过本地修改，仓库内的 `core-patch/`、`ios/core/` 保留完整补丁与改动说明。商业使用/再分发请遵守 PolyForm Noncommercial 1.0.0 与上游 `NOTICE`。
- 相关文档：[`docs/ios.md`](docs/ios.md) · [`macos/README.md`](macos/README.md) · [`server/README.md`](server/README.md) · [`rules/README.md`](rules/README.md)
