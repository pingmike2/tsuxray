# TsuXray（iOS）

iOS 15.0+ 客户端：**tsubasa 集成 TUN 核心 + Xray 普通节点**。本仓库只保留 iOS 客户端（`ios/`）；安卓客户端与服务端安装脚本在上游 [bigcow666/tsuxray](https://github.com/bigcow666/tsuxray) 维护。

tsubasa 是两台自己机器之间的 UDP 抗丢包隧道：FEC 前向纠错补丢包、多路径、包长躲避，UDP 不通时切 TCP 伪装 TLS。它不是 VLESS/SS 那种代理协议，是传输层隧道，服务端跑 tsubasa-tun 网关模式，客户端连上去整机流量走隧道。

流量路径：tsubasa 节点走集成核心 TUN 直喂（不经 Xray/hev）；普通节点（VLESS/VMess/Trojan/SS/SOCKS）走 Xray + hev TUN。

## 📥 下载 iOS 安装包 (latest)

## https://github.com/pingmike2/tsuxray/releases/latest

无签名包，TrollStore / 越狱自签安装；结构对应、与上游的差异、已知限制见 [docs/ios.md](docs/ios.md)。

CI（`.github/workflows/ios.yml`）在 macOS runner 上编出无签名 IPA 并发到 Releases。

## 功能

- 双模式：tsubasa 集成 TUN 直喂；普通节点 Xray + hev TUN
- 规则：国内 IP + 私有网段直连、其余走隧道，国外黑名单强制隧道；手动分流规则优先于三档与智能 DNS
- 节点导入导出：tsubasa / VLESS / VMess / Trojan / Shadowsocks / SOCKS，粘贴、剪贴板、订阅批量导入
- tsubasa 链接格式：`tsubasa://服务器:端口?password=密码&fec=1&obfs=1&transport=auto&cc=0#备注`
- 每隧道节点独立 FEC / 混淆 obfs / 传输方式（auto / udp / tcp）/ Copa 拥塞控制开关（默认关）
- 多路径 paths：客户端多个源端口连服务端同一端口，主页显示各轨道状态、RTT、丢包
- 主页显示速度、丢包、补回、延迟，及隧道实际 UDP / TCP 回退状态
- IPv6：可设「隧道内 IPv6」让 v6 流量走隧道
- 集成核心可下载替换，校验失败回退内置版
- 本地/WebDAV 备份恢复（含节点密码勿分享）
- 每 30 秒释放内存，隧道长连接保活
- 手动开启自动清旧缓存防旧配置污染，节点/规则/设置保留
- Streams 默认开（TCP 绕 FEC 走 streams 重传，服务端须对齐）

## tsubasa 协议服务端

服务端安装脚本在上游维护：

```bash
curl -fsSL https://raw.githubusercontent.com/bigcow666/tsuxray/main/s.sh | bash
```

官方 tsubasa 入口：https://github.com/AFK-in-RL/tsubasa/releases

## App 使用

1. 从 [releases](https://github.com/pingmike2/tsuxray/releases) 装 IPA（无签名，TrollStore / 自签）
2. 节点页添加 tsubasa 节点：服务器 `IP:20000`（域名也行），密码和服务端一致，FEC、混淆与服务端对齐
3. 主页点启动，日志里出现 `UDP established` 就是通了
4. 链接导入导出也支持：`tsubasa://服务器:端口?password=密码&fec=1&obfs=1&transport=auto#备注`

注意事项：FEC、obfs 两端必须对齐，关一边直接连不上；Copa 默认关，要开服务端也得加 `-cc`；paths 是客户端参数。

## 构建

构建走 GitHub Actions（`.github/workflows/ios.yml`），需要 macOS runner；本地构建需 Xcode + xcodegen。

## 说明

- tsubasa / yamabiko 为 PolyForm Noncommercial 1.0.0，非商业使用
- 自签名侧载，安装时系统提示开发者未验证属正常
