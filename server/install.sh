#!/usr/bin/env bash
# tsubasa-onekey — 一键安装/管理 tsubasa 312.25 服务端 (tsubasa-tun server)
# 自研脚本，核心二进制来自官方 AFK-in-RL/tsubasa release，下载后 sha256 校验。
set -u
VERSION="${TSUBASA_VERSION:-312.25}"
BIN=/usr/local/bin/tsubasa-tun
DIR=/etc/tsubasa-onekey
CONF="$DIR/config.env"
LOG=/var/log/tsubasa-onekey.log
die(){ echo "错误: $*" >&2; exit 1; }
need_root(){ [ "$(id -u)" = 0 ] || die "请用 root 运行 (sudo bash $0)"; }
arch(){ case "$(uname -m)" in x86_64|amd64) echo amd64;; aarch64|arm64) echo arm64;; *) die "不支持架构 $(uname -m)";; esac; }
init_sys(){ if command -v systemctl >/dev/null 2>&1; then echo systemd; elif command -v rc-service >/dev/null 2>&1; then echo openrc; else die "未找到 systemd/OpenRC"; fi; }
load_conf(){ PORT=15300; PORT_END=""; PASSWORD=""; LOOK=""; LOOK_NAME=""; NAME="tsubasa"; PATHS=3
  [ -f "$CONF" ] && . "$CONF"; }
save_conf(){ mkdir -p "$DIR"; umask 077; cat >"$CONF" <<EOF
PORT=$PORT
PORT_END=$PORT_END
PASSWORD='$PASSWORD'
LOOK=$LOOK
LOOK_NAME='$LOOK_NAME'
NAME='$NAME'
PATHS=$PATHS
EOF
}
listen_addr(){ if [ -n "${PORT_END:-}" ]; then echo ":$PORT-$PORT_END"; else echo ":$PORT"; fi; }
flags(){ local f="-mode server -listen $(listen_addr) -tun-addr 10.9.0.1/24,fd09::1/64 -gateway -fec -streams -multi -transport auto"
  if [ -n "${LOOK:-}" ]; then
    f="$f -look $LOOK"
    # 服务端是 -look-site host:port（探活转发到真站）；-look-name 是客户端参数
    [ -n "${LOOK_NAME:-}" ] && f="$f -look-site $LOOK_NAME:443"
  else
    f="$f -obfs -obfs-prefix tls"
  fi
  # warp 网卡 MTU 1400 时降 tun-mtu 防大包 DF 丢弃
  ip link show warp >/dev/null 2>&1 && f="$f -tun-mtu 1280"
  echo "$f"; }
download(){
  local a tar sums url tmp
  a=$(arch); tar="tsubasa-$VERSION-linux-$a.tar.gz"; sums="SHA256SUMS-$VERSION"
  url="https://github.com/AFK-in-RL/tsubasa/releases/download/v$VERSION"
  tmp=$(mktemp -d)
  echo "下载 $tar ..."
  curl -fsSL -o "$tmp/$tar" "$url/$tar" || wget -qO "$tmp/$tar" "$url/$tar" || die "下载失败"
  curl -fsSL -o "$tmp/$sums" "$url/$sums" || wget -qO "$tmp/$sums" "$url/$sums" || die "校验文件下载失败"
  (cd "$tmp" && grep " \*$tar\$" "$sums" | sha256sum -c -) || die "sha256 校验失败，已中止"
  tar -xzf "$tmp/$tar" -C "$tmp" || die "解压失败"
  local found; found=$(find "$tmp" -name tsubasa-tun -type f | head -1)
  [ -n "$found" ] || die "包内未找到 tsubasa-tun"
  install -m 755 "$found" "$BIN"
  echo "已安装 $($BIN -h 2>&1 | head -1) ($VERSION/$a)"
}
write_service(){
  load_conf
  if [ "$(init_sys)" = systemd ]; then
    cat >/etc/systemd/system/tsubasa-onekey.service <<EOF
[Unit]
Description=tsubasa-tun server (onekey)
After=network-online.target
Wants=network-online.target
[Service]
Environment=TSUBASA_PASSWORD=$PASSWORD
ExecStart=$BIN $(flags)
Restart=on-failure
RestartSec=3
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW
[Install]
WantedBy=multi-user.target
EOF
    chmod 600 /etc/systemd/system/tsubasa-onekey.service
    systemctl daemon-reload; systemctl enable tsubasa-onekey >/dev/null 2>&1
  else
    cat >/etc/init.d/tsubasa-onekey <<EOF
#!/sbin/openrc-run
name="tsubasa-onekey"
command="$BIN"
command_args="$(flags)"
command_background=true
pidfile="/run/tsubasa-onekey.pid"
output_log="$LOG"
error_log="$LOG"
export TSUBASA_PASSWORD='$PASSWORD'
depend(){ need net; }
EOF
    chmod 700 /etc/init.d/tsubasa-onekey
    rc-update add tsubasa-onekey default >/dev/null 2>&1 || true
  fi
}
svc(){ local act=$1; if [ "$(init_sys)" = systemd ]; then systemctl "$act" tsubasa-onekey; else rc-service tsubasa-onekey "$act"; fi; }
public_ip(){ curl -fsS4 --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}'; }
show_link(){
  load_conf; local ip; ip=$(public_ip)
  # 优先用核心自带 -link 生成（与客户端完全兼容），失败则手工拼
  local link
  link=""
  if [ -z "$link" ]; then
    link="tsubasa://$PASSWORD@$ip:$PORT?x-transport=auto"
    [ -z "$LOOK" ] && link="$link&obfs=tls"
    [ -n "$LOOK" ] && link="$link&look=$LOOK"
    [ -n "$LOOK_NAME" ] && link="$link&sni=$LOOK_NAME"
    link="$link&fec=1&cc=0&streams=1&hop=10m"
    link="$link#$NAME"
  fi
  echo "节点链接: $link"
  echo "注: x-transport=auto 在 312 客户端映射 faketcp-auto (UDP优先/faketcp回退)；服务端 -transport auto 双听。"
}
ask(){ local prompt=$1 def=$2 ans; read -r -p "$prompt [$def]: " ans; echo "${ans:-$def}"; }
do_install(){
  need_root; load_conf
  PORT=$(ask "监听端口" "$PORT")
  PORT_END=$(ask "多端口结束端口(默认8个端口, 留空单端口)" "${PORT_END:-$((PORT+7))}")
  [ -z "$PASSWORD" ] && PASSWORD=$(head -c 18 /dev/urandom | base64 | tr -d '/+=' | head -c 24)
  PASSWORD=$(ask "密码" "$PASSWORD")
  local lk; lk=$(ask "look quic 伪装? y/N" "n")
  if [ "$lk" = y ] || [ "$lk" = Y ]; then LOOK=quic; LOOK_NAME=$(ask "look-name (支持HTTP/3的域名)" "${LOOK_NAME:-www.google.com}"); else LOOK=""; LOOK_NAME=""; fi
  NAME=$(ask "节点名" "$NAME")
  download; save_conf; write_service; svc restart || svc start
  sleep 1; do_status; show_link
  echo "防火墙请放行 UDP/TCP $PORT${PORT_END:+-$PORT_END} (云安全组+本机)。"
}
do_update(){ need_root; download; if [ -f "$CONF" ]; then write_service; svc restart || svc start; do_status; else echo "尚未安装配置，继续安装流程"; do_install; fi; }
do_status(){ load_conf; echo "版本目标 $VERSION 端口 $(listen_addr) look=${LOOK:-无}"
  if [ "$(init_sys)" = systemd ]; then systemctl --no-pager status tsubasa-onekey | head -8; else rc-service tsubasa-onekey status; fi; }
do_logs(){ if [ "$(init_sys)" = systemd ]; then journalctl -u tsubasa-onekey -n 50 --no-pager; else tail -n 50 "$LOG"; fi; }
do_password(){ need_root; load_conf; PASSWORD=$(ask "新密码" "$PASSWORD"); save_conf; write_service; svc restart; show_link; }
do_port(){ need_root; load_conf; PORT=$(ask "新端口" "$PORT"); PORT_END=$(ask "多端口结束(留空单)" "${PORT_END:-}"); save_conf; write_service; svc restart; show_link; }
do_uninstall(){ need_root; svc stop || true
  if [ "$(init_sys)" = systemd ]; then systemctl disable tsubasa-onekey >/dev/null 2>&1; rm -f /etc/systemd/system/tsubasa-onekey.service; systemctl daemon-reload
  else rc-update del tsubasa-onekey default >/dev/null 2>&1; rm -f /etc/init.d/tsubasa-onekey; fi
  rm -f "$BIN"; echo "已卸载(二进制+服务)，配置保留在 $DIR，手动删: rm -rf $DIR"; }
menu(){
  echo "======================================"
  echo "  tsubasa-onekey  (core $VERSION)"
  echo "======================================"
  echo "  1) 安装/重装"
  echo "  2) 更新核心"
  echo "  3) 状态"
  echo "  4) 节点链接"
  echo "  5) 改密码"
  echo "  6) 改端口"
  echo "  7) 重启"
  echo "  8) 日志"
  echo "  9) 卸载"
  echo "  0) 退出"
  echo "--------------------------------------"
  read -r -p "选择: " c
  case $c in 1) do_install;; 2) do_update;; 3) do_status;; 4) show_link;; 5) do_password;;
    6) do_port;; 7) need_root; svc restart;; 8) do_logs;; 9) do_uninstall;; 0) exit 0;; *) echo "无效";; esac
}
case "${1:-menu}" in
  install) do_install;; update) do_update;; status) do_status;; link) show_link;;
  password) do_password;; port) do_port;; restart) need_root; svc restart;;
  logs) do_logs;; uninstall) do_uninstall;; menu) while true; do menu; done;;
  *) echo "用法: $0 [install|update|status|link|password|port|restart|logs|uninstall]"; exit 1;;
esac
