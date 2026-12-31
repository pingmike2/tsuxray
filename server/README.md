# tsubasa-onekey

tsubasa **314.03 专用**服务端（`tsubasa-tun -mode server`）一键安装/管理脚本（含多 VPS Mesh 组网）。
只适配 314.03，不兼容旧核心、旧链接字段和旧配置兼容项。
菜单形式参考 [bigcow666/tsuxray](https://github.com/bigcow666/tsuxray) 的服务端一键脚本（s.sh）；
核心二进制下载官方 [AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) release 并做 sha256 校验。

## 一键安装

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/ryty1/tsuxray/main/server/install.sh)
```

## 功能

菜单 / 子命令：`install | update | status | link | password | port | restart | logs | config | uninstall | mesh`

- 安装/更新：官方 release `tsubasa-314.03-linux-{amd64,arm64}.tar.gz` + `SHA256SUMS-314.03` 校验
  （兼容 `hash  name` / `hash *name` / `hash  ./name` 等格式）
- 更新（菜单 2 / `update`）：先判断是否已安装；未安装转安装流程且只下载一次；
  已安装则保留全部配置、备份旧二进制（`tsubasa-tun.bak.<时间>`）、校验后替换、
  重启并验证 `is-active` + 端口监听，失败自动回滚旧版并以非零状态退出，成功后显示节点链接
- 服务端参数：`-mode server -listen <端口段> -tun-addr 10.9.0.1/24,fd09::1/64
  -gateway -fec [-streams] -multi -transport auto`；伪装形态由客户端决定，服务端自动识别，
  不传 `-obfs`/`-look`/`-obfs-prefix`。`streams` 流模式默认开启，保存在
  `/etc/tsubasa-onekey/config.env` 的 `STREAMS=1`，可在菜单 9 修改配置里设为 `1开/0关`，
  菜单 3/9 会显示 `streams=开/关`；关闭后启动参数不带 `-streams`，314.03 的首次访问
  提前建连/流尾速等依赖 streams 的特性会失效
- 多端口：监听 `FIRST-LAST` 端口段（最多 64 个，核心原生支持）；`-transport auto`
  要求该端口 TCP 也归本服务独占
- 固定使用 `look=quic`（不再提供 obfs=tls 旧模式）。look-name/sni **可留空**：
  客户端按密码 + 服务器地址从 29 个 Akamai HTTP/3 站点里自动选（每条路径各选一个），
  无需在服务端固定域名；脚本新装默认留空、链接不写 `sni=`。菜单 9 修改配置时已有 sni
  回车保留原值，输入 `-` 清除为自动选站；自定义域名必须是合法域名且不能是
  `www.google.com` / `www.youtube.com` / `www.facebook.com`（直接拒绝并改为自动选站，不做旧配置迁移）
- 节点链接只输出 314.03 核心实际解析的字段：
  `tsubasa://密码@IP:端口?transport=faketcp-auto&look=quic[&sni=域名]&hello=browser#节点名`
  - 不再输出 `fec/cc/streams/hop/max-rate/obfs/ip` 等应用侧或旧版干扰参数
  - `paths`/`streams`/`fec`/`cc`/`hop` 由客户端配置控制，不进链接
  - 隧道网段固定默认 `10.9.0.0/24`（服务端 `-tun-addr 10.9.0.1/24`，客户端各自使用唯一地址），
    链接不写 `ip=`
- QUIC look 自动换站/换端口：域名被网络切断时，客户端 1~3 秒内换到服务器另一个
  端口 + 另一个站点恢复。服务端需要 Linux + root/CAP_NET_ADMIN + `nft` 且 `-firewall` 开着
  （脚本沿核心默认开启，会建 `tsubasa_PORT` 表并把本机空闲端口导到服务，在握手应答里把
  备用端口告诉客户端）；云安全组/运营商侧还需放行这些备用 UDP 端口（只放行单一端口时
  备用端口会被云侧拦下，只能等约三分钟自动恢复）
- **多 VPS Mesh 组网（菜单 11 / `mesh` 子命令）**：默认不启用，按需开启（详见下方 Mesh 章节）。
  启用后服务参数自动带 `-mesh <DIR>`（隐含 `-multi`），可选 `-out NAME` 让本机客户端经其他
  成员出网；首台自动 `-can own,server`（全部能力），保存网络密钥 `tsubasa-owner:...`；
  邀请默认 `server` 权限（relay/exit/leave）。脚本支持创建/邀请/加入/查看/共享/设置 -out/关闭
- `-update`（核心自更新）脚本不启用（一次性命令），更新走本脚本菜单 2；`-firewall` 脚本不传参，
  沿核心默认（Linux/nftables 自有表防陌生流量、让 gateway UDP 回包穿过宿主防火墙；
  完全不动宿主防火墙可在服务参数里加 `-firewall=false`，但会失去备用端口）
- 314.03 核心能力：安全修复（旧服务端可被单数据报/伪造报告停止）；首次访问站点提前建连
  （`-streams`）、流尾速提升、iPhone 内存优化、新规则引擎、Mac fake-TCP、Mesh 首个连接修复；
  nftables `-gateway`、防火墙清空链后自动恢复规则、`-routes` 本机服务回包修复
- `-client-to-client` 脚本不启用；如手动启用，被别的客户端连入的 yamabiko 需在其配置里加
  `let-in = true`，且它需有自己的内网地址
- `-control 127.0.0.1:PORT` 只有只读查询（`GET /v1/users|flows`、`POST /v1/reload`），
  完整控制须用 `-control unix:PATH`（脚本不启用 `-control`）
- systemd（Debian/Ubuntu/CentOS 等）+ Alpine OpenRC 双支持
- 配置存 `/etc/tsubasa-onekey/config.env`（600 权限，含密码勿外泄）

## 多 VPS Mesh 组网（多台 VPS / yamabiko 组成私有网络）

Mesh 是 tsubasa 314.03 的私有组网能力：多台 VPS（`tsubasa-tun -mesh DIR`）和
安装了 yamabiko 的电脑/手机可以组成一个没有中心节点的加密网络，彼此用 `机器名.internal`
访问对方端口/内网/设置，或让某台 VPS 的客户端经另一台 VPS 的线路出网。所有成员用同一套
一键脚本即可配置，无需手工改服务文件。

### 菜单操作（推荐）

在 VPS 上运行脚本进入菜单 → **11) Mesh 组网（多 VPS）**：

1. **创建新网络（首台 VPS）**：`11 -> 1`
   - 自动执行 `tsubasa-tun mesh new <DIR> <机器名> -can own,server`，给这台机器全部权限。
   - 屏幕打印一次 **网络密钥** `tsubasa-owner:...`：只显示一次，请离线保存（它是网络根权限，
     平时不要留在 VPS 上或发给别人）。
   - 输入本机公网地址 `公网IP:端口`（默认自动取公网 IP + 主端口，如 `1.2.3.4:15300`）。
   - 脚本写入 `-mesh <DIR>` 到服务并重启，服务端开始监听 Mesh。
2. **生成邀请码（邀请下一台 VPS）**：在首台（或有 `admit` 权限的成员）上 `11 -> 2`
   - 权限默认 `server`（`relay,exit,leave`：可做中转、出口、经别人出口）；想让新机器也能
     邀请/管理填 `own` 或 `server,admit`；需要新机器可被外网直接访问时填它的 `ADDR:PORT`。
   - 输出一行 `tsubasa-join:...`（一次性、24 小时有效）。
3. **其他 VPS 加入**：先在那台 VPS 上用本脚本安装，然后 `11 -> 3` 粘贴邀请码
   - 脚本执行 `tsubasa-tun mesh join <DIR> <邀请码> -name <名字>`，写入 `-mesh` 并重启；
     随后自动尝试写入本机公网地址（之后可用 `11 -> 8` 修改）。
4. **查看成员**：`11 -> 4`（或 `bash install.sh mesh show`）显示名字、Mesh 内网地址（10.x）、
   权限和公网地址。`11 -> 9` 查看完整中文说明。
5. **让本机客户端走另一台 VPS 的线路**：在该 VPS 上 `11 -> 6` 设置 `-out 出口机器名`
   （如 `hk-vps`），或 `中转>出口`（如 `jp>hk`）强制经中转（中转看不到内容）。
   - 出口机器默认 `server` 权限就带 `exit`；本机需有 `leave`。
   - `-out` 只影响本机客户端；其他成员经本机出去仍走本机线路（核心文档语义）。
   - 客户端仍使用原来的 `tsubasa://` 链接，无需改动。
6. **共享端口/出口给朋友的 yamabiko**：`11 -> 5` 填 `机器名:端口`（如 `nas:8096`）或
   `机器名:*`（经该机上网）；把生成的 `tsubasa-share:...` 粘贴到对方 yamabiko 的
   Machines / `/mesh/join`。
7. **关闭本机 Mesh**：`11 -> 7`（保留 `<DIR>` 数据；要重新加入同一目录需手动清空该目录）。

### 命令行（可脚本化）

```bash
bash install.sh mesh help
bash install.sh mesh new vps-hk 203.0.113.10:15300      # 首台：创建网络并输出网络密钥
bash install.sh mesh invite server                       # 生成邀请码（首台/有 admit 权限的成员）
bash install.sh mesh join 'tsubasa-join:...' vps-jp 198.51.100.7:15300  # 另一台 VPS 加入
bash install.sh mesh show                                # 查看成员
bash install.sh mesh out vps-hk                          # 本机客户端经 vps-hk 出口
bash install.sh mesh out 'vps-jp>vps-hk'                 # 强制经 vps-jp 中转
bash install.sh mesh share 'vps-hk:15300'                # 生成分享码
bash install.sh mesh at 203.0.113.10:15300               # 设置/修改本机 Mesh 公网地址
bash install.sh mesh off                                 # 关闭本机 Mesh（保留数据）
```

### yamabiko（macOS）作为 Mesh 成员

- yamabiko 314.03 核心的 unix 控制接口支持 `GET /mesh`、`POST /mesh/new`、`POST /mesh/join`
  （粘贴 `tsubasa-join:...` 邀请码或 `tsubasa-share:...` 分享码）、`POST /mesh/leave`。
  macOS 版在 **TUN 全局模式** 下可用（Mesh 需要虚拟网卡；本地代理模式不支持）。
- 加入后在终端调用本机核心的 unix socket（字段名首字母大写）：

```bash
SOCK="$HOME/Library/Application Support/Yamabiko/yamabiko.sock"
curl --unix-socket "$SOCK" http://localhost/mesh
curl --unix-socket "$SOCK" -X POST http://localhost/mesh/join \
  -d '{"Line":"tsubasa-join:...","Name":"mac"}'
# 分享码同样走 /mesh/join（Line 为 tsubasa-share:...）
curl --unix-socket "$SOCK" -X POST http://localhost/mesh/leave -d '{}'
```

- 加入后可用 `机器名.internal` 访问其他成员（如 `ssh nas.internal`）。需要 314.03 核心；
  Mesh 节点之间使用主监听端口（默认 15300 段）通信，云安全组和本机防火墙需放行对应 UDP/TCP 端口。

### 说明与排障

- 配置文件在 `/etc/tsubasa-onekey/config.env`（新增 `MESH_DIR`/`MESH_OUT`/`MESH_NAME`），
  Mesh 数据目录默认 `/etc/tsubasa-onekey/mesh`（root 700；含 `key`/`network`/`map`）。
- `-mesh` 隐含 `-multi`；脚本其余参数不变（`-gateway -fec -streams -transport auto` 等）。
- 生成邀请码提示 "no machine ... reached from outside"：先 `11 -> 8` 给本机设置公网
  `ADDR:PORT`（首台创建时已自动设置）；提示 "may not say who is in"：该机器没有 `admit` 权限，
  在首台（`-can own,server`）生成邀请码。
- 邀请码/分享码过期（24h）或已用：重新生成；更换机器名/权限/踢人目前用
  `tsubasa-tun mesh change|out <DIR> ...`（见 `tsubasa-tun mesh` 帮助）。
- 排障看 `bash install.sh logs` 或 `journalctl -u tsubasa-onekey -n 50`。

## 注意

- 需 root；云服务器安全组 + 本机防火墙放行所选 UDP/TCP 端口（段）；要用 QUIC look
  换端口容错，还需放行服务端自动挑选的备用 UDP 端口
- 只支持 314.03 客户端/服务端（hello=browser、QUIC look 自动选站/换端口、Mesh 等均要求 314.03）
- 脚本固定下载 314.03，不再提供旧版本覆盖开关
- 未在真机 VPS 实测：首次安装后看 `bash install.sh status` 与 `logs`，
  日志应出现 streams 相关字样（`the exit takes streams` 类），再导入链接测连接
