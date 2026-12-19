# TsuXray

安卓 arm64 客户端：**tsubasa 集成 TUN 核心 + Xray 普通节点**。

tsubasa 是两台自己机器之间的 UDP 抗丢包隧道：FEC 前向纠错补丢包、多路径、包长躲避，UDP 不通时切 TCP 伪装 TLS。它不是 VLESS/SS 那种代理协议，是传输层隧道，服务端跑 tsubasa-tun 网关模式，客户端连上去整机流量走隧道。

流量路径：tsubasa 节点走集成核心 TUN 直喂（不经 Xray/hev）；普通节点（VLESS/VMess/Trojan/SS/SOCKS）走 Xray + hev TUN。官方没有安卓端，这是第三方客户端，代码 AI 辅助，真机实测可用。

当前版本 0.1.9.7，内置隧道核心为上游 v1.0.0-rc.2.5。

## 安卓客户端下载（本仓库）

<p align="center"><a href="docs/preview.webp"><img src="docs/preview.webp" width="720" alt="TsuXray 界面预览（主页 / 节点 / 设置）"></a></p>

# 📥 下载安卓 App 安装包 (latest)

## https://github.com/bigcow666/tsuxray/releases/latest

- 官方桌面客户端 yamabiko（Windows / macOS / Linux）：https://github.com/AFK-in-RL/yamabiko

## iOS 客户端（本仓库 ios/）

iOS 15.0+ 重构版，与安卓同一套节点与分流：tsubasa 隧道（yamabiko 核心适配器模式直喂系统适配器）
与普通节点（Xray-core 进程内 SOCKS 入站 + hev-socks5-tunnel）。CI（`.github/workflows/ios.yml`）
在 macOS runner 上编出无签名 IPA 并发到 Releases：

## 📥 下载 iOS 安装包 (latest)

## https://github.com/pingmike2/tsuxray/releases/latest

无签名包，TrollStore / 越狱自签安装；结构对应、与上游的差异、已知限制见 [docs/ios.md](docs/ios.md)。

## 功能

- 双模式：tsubasa 集成 TUN 直喂；普通节点 Xray + hev TUN，TUN 开关只管普通节点
- 规则：国内 IP + 私有网段直连、其余走隧道，国外黑名单强制隧道，UDP443 拒绝逼 TCP；手动分流规则优先于三档与智能 DNS（智能 DNS 默认关）；分应用全部 / 白名单 / 绕过
- 节点导入导出：tsubasa / VLESS / VMess / Trojan / Shadowsocks / SOCKS，粘贴、剪贴板、订阅批量导入，长按节点复制分享链接，菜单导出全部
- tsubasa 链接格式：`tsubasa://服务器:端口?password=密码&fec=1&obfs=1&transport=auto&cc=0#备注`
- 每隧道节点独立 FEC / 混淆 obfs / 传输方式（auto / udp / tcp）/ Copa 拥塞控制开关（默认关）
- 多路径 paths=4：客户端 4 个源端口连服务端同一端口，主页显示各轨道状态、RTT、丢包
- 主页显示速度、下行丢包、已补回、上行丢包、残余丢包、延迟，及隧道实际 UDP / TCP 回退状态
- IPv6 隧道内拒绝逼回 IPv4
- 集成核心可下载替换，校验失败回退内置版；所有更新（核心/App/geodata/订阅）走临时 SOCKS
- 本地/WebDAV 备份恢复（设置→备份与恢复，含节点密码勿分享）
- 保活：前台服务、核心异常自动重启、开机自启（默认关）
- App 更新提示，跳浏览器下载 APK
- 切节点并行预启动新栈，只杀 TUN 子进程重建，断流短
- 手动开启自动清旧缓存防旧配置污染，节点/规则/设置保留
- Streams 默认开（TCP 绕 FEC 走 streams 重传，服务端须对齐）

## tsubasa 协议服务端安装教程

这是官方 tsubasa 的服务端程序，不是 TsuXray 的。TsuXray 只是安卓客户端，连的就是这个服务端。一台能开 TUN 的 VPS 就行，容器机大概率不行。安全组放行 UDP + TCP 20000（UDP 为主，TCP 为兜底）。

### 一键脚本（推荐）

```bash
curl -fsSL https://raw.githubusercontent.com/bigcow666/tsuxray/main/s.sh | bash
```

菜单式管理：安装/更新、查看状态与导入链接、换密码、换端口、重启、日志、卸载。安装时随机生成强密码（更新沿用旧密码/端口），装完直接打印 `tsubasa://` 导入链接，复制到 App 导入即可。systemd / Alpine 自动识别，服务带自动重启保活（systemd `Restart=always`，Alpine supervise-daemon 托管），并自动把自己装成快捷命令 `ts`，以后敲 `ts` 打开菜单。小内存机器自动加 swap 兜底、开 BBR。

官方 tsubasa 入口：https://github.com/AFK-in-RL/tsubasa/releases

一键脚本拉取的是本仓库 fork 固定的旧版本，实际效果不代表 tsubasa 的最新表现，版本也不保证为最新。

## App 使用

1. 从 [releases](https://github.com/bigcow666/tsuxray/releases) 装 APK（arm64，自签名侧载，系统报开发者未验证正常）
2. 节点页添加 tsubasa 节点：服务器 `IP:20000`（域名也行，灰云 DNS），密码和服务端一致，FEC、混淆保持开，传输 auto
3. 主页点启动，日志里出现 `UDP established` 就是通了
4. 链接导入导出也支持：`tsubasa://服务器:端口?password=密码&fec=1&obfs=1&transport=auto#备注`

注意事项：FEC、obfs 两端必须对齐，关一边直接连不上；Copa 默认关，要开服务端也得加 `-cc`；paths 是客户端参数，服务端不用改，服务端只有一个端口。

## 构建

仓库不放大二进制核心和 geodata，构建脚本自动下载：

- 隧道核心：集成 gomobile 核心（本仓库 fork 固定版本）
- Xray 核心与 geoip.dat / geosite.dat：[XTLS/Xray-core](https://github.com/XTLS/Xray-core) 官方安卓 arm64 版
- hev-socks5-tunnel 库：heiher/hev-socks5-tunnel release

需要 JDK 17+、Android SDK build-tools 34、platform android-34：

```bash
export ANDROID_HOME=/path/to/android-sdk
bash scripts/build-apk.sh
```

产物 `tsuxray.apk`（arm64-v8a，minSdk 26）。签名默认生成 debug keystore，可用 `KEYSTORE` / `KEYSTORE_PASS` 环境变量指定自己的。

## 说明

- tsubasa / yamabiko 为 PolyForm Noncommercial 1.0.0，非商业使用
- 自签名侧载，安装时系统提示开发者未验证属正常
