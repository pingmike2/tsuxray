# TsuXray

支持 tsubasa 隧道与 Xray 核心的 iOS 客户端，并提供服务端一键安装脚本。

## iOS 客户端

  源码见 [`ios/`](ios/) 目录。

## 服务端一键安装

菜单形式参考 [bigcow666/tsuxray](https://github.com/bigcow666/tsuxray) 的服务端一键脚本（s.sh）。详细说明见 [`server/README.md`](server/README.md)。

自己的一键安装项目：tsubasa 312.25 服务端（`tsubasa-tun -mode server`）安装/管理脚本。
核心二进制下载官方
[AFK-in-RL/tsubasa](https://github.com/AFK-in-RL/tsubasa) release 并做 sha256 校验。

## 一键安装

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/ryty1/tsuxray/main/server/install.sh)
```

（仓库建好后把上面地址换成自己的；也可以下载本项目后 `sudo bash install.sh`）

## 功能

菜单 / 子命令：`install | update | status | link | password | port | restart | logs | uninstall`

- 安装/更新：官方 release `tsubasa-312.25-linux-{amd64,arm64}.tar.gz` + `SHA256SUMS-312.25` 校验
- 服务端参数：`-gateway -fec -streams -multi -transport auto`（312 已移除 tcp 通道，
  auto = UDP + faketcp 双听；客户端 `x-transport=auto` 映射 `faketcp-auto`）
- 多端口：监听 `FIRST-LAST` 端口段（最多 64 个，核心原生支持）
- look quic 伪装可选（`-look quic -look-name 域名`）
- 节点链接：优先核心自带 `-link` 生成，兼容 Yamabiko / TsuXray 导入
- systemd（Debian/Ubuntu/CentOS 等）+ Alpine OpenRC 双支持
- 配置存 `/etc/tsubasa-onekey/config.env`（600 权限，含密码勿外泄）

## 注意

- 需 root；云服务器安全组 + 本机防火墙放行所选 UDP/TCP 端口（段）
- 312 客户端与服务端建议同代；旧服务器连不上先升服务端
- 指定版本：`TSUBASA_VERSION=312.25 sudo -E bash install.sh install`
- 未在真机 VPS 实测：首次安装后看 `bash install.sh status` 与 `logs`，
  日志应出现 streams 相关字样（`the exit takes streams` 类），再导入链接测连接
