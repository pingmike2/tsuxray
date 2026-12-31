#!/usr/bin/env bash
# tsubasa-onekey — 一键安装/管理 tsubasa 服务端 (tsubasa-tun server)
# 菜单形式参考 bigcow666/tsuxray 的服务端一键脚本；核心二进制来自官方
# AFK-in-RL/tsubasa release，下载后做 sha256 校验。
#
# 314.03 专用脚本（适配 314.03，兼容 310/312/313 服务端与客户端）：
#   - 固定核心 314.03（安全修复：持有密码者可结束服务端/耗尽内存、流编号/网络地址会话攻击修复）。
#   - 服务参数：-mode server -listen <端口> -tun-addr 10.9.0.1/24,fd09::1/64
#     -gateway -fec [-streams] -multi -transport auto；启用 Mesh 时追加
#     -mesh <DIR> 和可选 -out。
#   - 节点链接只输出 314.03 核心实际解析的字段：
#     transport=faketcp-auto、look=quic、可选 sni=、hello=browser、#节点名。
#     不再输出 fec/cc/streams/hop/max-rate/obfs 等应用侧或旧版字段；
#     默认隧道网段 10.9.0.0/24，不写 ip=，多设备各自使用唯一隧道 IP。
#   - look-name 默认留空：314.03 客户端按密码+服务器地址从 29 个 Akamai
#     HTTP/3 站点自动选站（每条路径各选一个），被切断时换站/换端口恢复；
#     自定义域名请勿填 google/youtube/facebook，脚本直接拒绝。
#   - -firewall 不显式传，沿 314.03 默认 true（nftables 规则/备用端口）；
#     云安全组需放行服务端自动挑选的备用 UDP 端口。
#   - -update（核心自更新）不默认启用；更新走菜单 2 / update（备份+回滚）。
#   - paths 由客户端全局设置控制，不进节点链接、服务端不需要。
#   - -client-to-client 不启用；如手动启用，被访问的 yamabiko 需 let-in = true。
set -u
VERSION="314.03"
BIN="${TSUBASA_BIN:-/usr/local/bin/tsubasa-tun}"
DIR="${TSUBASA_DIR:-/etc/tsubasa-onekey}"
CONF="$DIR/config.env"
LOG="${TSUBASA_LOG:-/var/log/tsubasa-onekey.log}"
SERVICE_FILE="${TSUBASA_SERVICE_FILE:-}"   # 测试可覆盖；默认按 init 系统取
INIT_OVERRIDE="${TSUBASA_INIT:-}"          # 测试可覆盖：systemd|openrc
RELEASE_BASE="${TSUBASA_RELEASE_BASE:-https://github.com/AFK-in-RL/tsubasa/releases/download}"
DEFAULT_LOOK_NAME=""   # 留空 = 客户端自动选 29 个 Akamai HTTP/3 站点
STAGED_BIN=""
STAGE_TMP=""
BACKUP_BIN=""

die(){ echo "错误: $*" >&2; exit 1; }
need_root(){ [ "$(id -u)" = 0 ] || die "请用 root 运行 (sudo bash $0)"; }
arch(){ case "$(uname -m)" in x86_64|amd64) echo amd64;; aarch64|arm64) echo arm64;; *) die "不支持架构 $(uname -m)";; esac; }
init_sys(){
  if [ -n "$INIT_OVERRIDE" ]; then echo "$INIT_OVERRIDE"; return; fi
  if command -v systemctl >/dev/null 2>&1; then echo systemd;
  elif command -v rc-service >/dev/null 2>&1; then echo openrc;
  else die "未找到 systemd/OpenRC"; fi
}
service_file(){
  if [ -n "$SERVICE_FILE" ]; then echo "$SERVICE_FILE";
  elif [ "$(init_sys)" = systemd ]; then echo /etc/systemd/system/tsubasa-onekey.service;
  else echo /etc/init.d/tsubasa-onekey; fi
}

# look-name 校验：314.03 只允许留空（自动选 29 个 Akamai 站点）或非黑名单自定义域名。
valid_look_name(){
  case "$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')" in
    ""|www.google.com|google.com|www.youtube.com|youtube.com|www.facebook.com|facebook.com)
      return 1;;
    *[!a-z0-9.-]*|.*|*.) return 1;;
  esac
  return 0
}

norm_streams(){ case "$(printf '%s' "${1:-1}" | tr 'A-Z' 'a-z')" in 0|off|n|no|false|关) echo 0;; *) echo 1;; esac; }
load_conf(){
  PORT=15300; PORT_END=""; PASSWORD=""; LOOK_NAME=""; NAME="tsubasa"; STREAMS=1
  MESH_DIR=""; MESH_OUT=""; MESH_NAME=""
  # shellcheck disable=SC1090
  [ -f "$CONF" ] && . "$CONF"
  STREAMS=$(norm_streams "${STREAMS:-1}")
  # 旧配置里的死字段/旧兼容项直接忽略；无效/黑名单 sni 直接清空为自动选站
  unset LOOK CC PATHS SANITIZED_LOOK_NAME 2>/dev/null || true
  [ -n "$LOOK_NAME" ] && ! valid_look_name "$LOOK_NAME" && LOOK_NAME=""
}
save_conf(){
  mkdir -p "$DIR"; umask 077
  cat >"$CONF" <<EOF
PORT=$PORT
PORT_END=$PORT_END
PASSWORD='$PASSWORD'
LOOK_NAME='$LOOK_NAME'
NAME='$NAME'
STREAMS=${STREAMS}
MESH_DIR='$MESH_DIR'
MESH_OUT='$MESH_OUT'
MESH_NAME='$MESH_NAME'
EOF
  chmod 600 "$CONF" 2>/dev/null || true
}
listen_addr(){ if [ -n "${PORT_END:-}" ]; then echo ":$PORT-$PORT_END"; else echo ":$PORT"; fi; }
mesh_dir(){ printf '%s' "${MESH_DIR:-$DIR/mesh}"; }
mesh_enabled(){ [ -n "${MESH_DIR:-}" ]; }

flags(){
  # 314.03 服务端参数：伪装形态由客户端决定，服务端自动识别，不传 -obfs/-look。
  # Mesh 启用后带 -mesh <DIR>（隐含 -multi），可选 -out 指定客户端出口。
  local f="-mode server -listen $(listen_addr) -tun-addr 10.9.0.1/24,fd09::1/64 -gateway -fec"
  [ "${STREAMS:-1}" != 0 ] && f="$f -streams"
  f="$f -multi -transport auto"
  if mesh_enabled; then
    f="$f -mesh '$(mesh_dir)'"
    [ -n "${MESH_OUT:-}" ] && f="$f -out '$MESH_OUT'"
  fi
  # warp 网卡 MTU 1400 时降 tun-mtu 防大包 DF 丢弃
  ip link show warp >/dev/null 2>&1 && f="$f -tun-mtu 1280"
  echo "$f"
}

fetch(){ # fetch URL DEST
  curl -fsSL -o "$2" "$1" 2>/dev/null || wget -qO "$2" "$1" 2>/dev/null
}

# 校验 $2 文件与 SHA256SUMS 文件 $1 中 $3 条目是否一致。
# 兼容格式： "<hash>  name" / "<hash> *name" / "<hash>  ./name" / 带目录前缀。
verify_sha256(){
  local sums=$1 file=$2 name=$3 want got
  want=$(awk -v n="$name" '
    { f=$2; sub(/^\*/,"",f); sub(/^\.\//,"",f);
      m=split(f,a,"/"); if (a[m]==n) { print tolower($1); exit } }' "$sums")
  [ -n "$want" ] || { echo "错误: SHA256SUMS 中未找到 $name 条目" >&2; return 1; }
  got=$(sha256sum "$file" | awk '{print tolower($1)}')
  [ "$want" = "$got" ] || { echo "错误: sha256 校验失败 ($name)" >&2; return 1; }
  echo "sha256 校验通过: $name"
}

# 下载并校验核心到暂存区（不直接覆盖现网二进制）。成功后 STAGED_BIN 可用。
download_stage(){
  local a tar sums url
  a=$(arch); tar="tsubasa-$VERSION-linux-$a.tar.gz"; sums="SHA256SUMS-$VERSION"
  url="$RELEASE_BASE/v$VERSION"
  STAGE_TMP=$(mktemp -d) || return 1
  echo "下载 $tar (core $VERSION/$a) ..."
  fetch "$url/$tar"  "$STAGE_TMP/$tar"  || { echo "错误: 下载失败 $tar" >&2; return 1; }
  fetch "$url/$sums" "$STAGE_TMP/$sums" || { echo "错误: 校验文件下载失败 $sums" >&2; return 1; }
  verify_sha256 "$STAGE_TMP/$sums" "$STAGE_TMP/$tar" "$tar" || return 1
  tar -xzf "$STAGE_TMP/$tar" -C "$STAGE_TMP" || { echo "错误: 解压失败" >&2; return 1; }
  STAGED_BIN=$(find "$STAGE_TMP" -name tsubasa-tun -type f | head -1)
  [ -n "$STAGED_BIN" ] || { echo "错误: 包内未找到 tsubasa-tun" >&2; return 1; }
  chmod 755 "$STAGED_BIN"
}
cleanup_stage(){ [ -n "${STAGE_TMP:-}" ] && rm -rf "$STAGE_TMP"; STAGE_TMP=""; STAGED_BIN=""; }

backup_binary(){
  BACKUP_BIN=""
  if [ -f "$BIN" ]; then
    BACKUP_BIN="$BIN.bak.$(date +%Y%m%d%H%M%S)"
    cp -a "$BIN" "$BACKUP_BIN" || return 1
    echo "旧二进制已备份: $BACKUP_BIN"
  fi
}
install_staged(){
  mkdir -p "$(dirname "$BIN")"
  install -m 755 "$STAGED_BIN" "$BIN.new" && mv -f "$BIN.new" "$BIN"
}
restore_backup(){
  [ -n "${BACKUP_BIN:-}" ] && [ -f "$BACKUP_BIN" ] || return 1
  install -m 755 "$BACKUP_BIN" "$BIN.new" && mv -f "$BIN.new" "$BIN"
  echo "已回滚到旧二进制: $BACKUP_BIN" >&2
}

write_service(){
  load_conf
  local sf; sf=$(service_file); mkdir -p "$(dirname "$sf")"
  if [ "$(init_sys)" = systemd ]; then
    cat >"$sf" <<EOF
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
    chmod 600 "$sf"
    systemctl daemon-reload; systemctl enable tsubasa-onekey >/dev/null 2>&1 || true
  else
    cat >"$sf" <<EOF
#!/sbin/openrc-run
name="tsubasa-onekey"
command="$BIN"
command_args="$(flags)"
supervisor=supervise-daemon
respawn_delay=3
respawn_max=0
pidfile="/run/tsubasa-onekey.pid"
output_log="$LOG"
error_log="$LOG"
export TSUBASA_PASSWORD='$PASSWORD'
depend(){ need net; }
EOF
    chmod 700 "$sf"
    rc-update add tsubasa-onekey default >/dev/null 2>&1 || true
  fi
}
svc(){ local act=$1; if [ "$(init_sys)" = systemd ]; then systemctl "$act" tsubasa-onekey; else rc-service tsubasa-onekey "$act"; fi; }
svc_active(){
  if [ "$(init_sys)" = systemd ]; then systemctl is-active --quiet tsubasa-onekey;
  else rc-service tsubasa-onekey status >/dev/null 2>&1; fi
}
# 监听验证：PORT（多端口取首端口）有 UDP 或 TCP 监听即算通。
listen_ok(){
  local port=$1 hex
  if command -v ss >/dev/null 2>&1; then
    ss -lun 2>/dev/null | grep -qE "[:.]$port[[:space:]]" && return 0
    ss -ltn 2>/dev/null | grep -qE "[:.]$port[[:space:]]" && return 0
    return 1
  fi
  hex=$(printf '%04X' "$port")
  grep -qiE "^[[:space:]]*[0-9]+: [0-9A-Fa-f]+:$hex " /proc/net/udp /proc/net/udp6 /proc/net/tcp /proc/net/tcp6 2>/dev/null
}
# 重启后验证：is-active + 监听，最多等约 10 秒。
verify_running(){
  load_conf; local i=0
  while [ $i -lt 10 ]; do
    if svc_active && listen_ok "$PORT"; then
      echo "验证通过: 服务 active，端口 $PORT 已监听"
      return 0
    fi
    i=$((i+1)); sleep 1
  done
  echo "错误: 服务未 active 或端口 $PORT 未监听" >&2
  return 1
}
restart_and_verify(){
  svc restart 2>/dev/null || svc start 2>/dev/null || true
  verify_running
}
# 失败回滚：恢复旧二进制、重写服务、重启；无备份则只报错。始终返回非零。
rollback_and_fail(){
  echo "错误: $1" >&2
  if restore_backup; then
    write_service
    svc restart 2>/dev/null || svc start 2>/dev/null || true
    if verify_running; then echo "回滚后旧版已恢复运行" >&2;
    else echo "警告: 回滚后旧版也未通过验证，请看日志" >&2; fi
  else
    echo "无旧二进制备份可回滚" >&2
  fi
  cleanup_stage
  return 1
}

public_ip(){ curl -fsS4 --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I 2>/dev/null | awk '{print $1}'; }
show_link(){
  load_conf; local ip link; ip=$(public_ip)
  # 314.03 链接只包含核心实际解析的字段：transport/look/sni/hello/#名字。
  # 不写 ip=：默认隧道网段 10.9.0.0/24，多设备各自使用唯一隧道 IP。
  link="tsubasa://$PASSWORD@$ip:$PORT?transport=faketcp-auto&look=quic"
  [ -n "$LOOK_NAME" ] && link="$link&sni=$LOOK_NAME"
  link="$link&hello=browser#$NAME"
  echo "节点链接: $link"
  echo "注: transport=faketcp-auto = UDP 优先/faketcp 回退；look=quic 且无 sni 时客户端自动从 29 个 Akamai HTTP/3 站点选站，并在域名被切断时换站/换端口恢复（需 Linux nftables 防火墙开着且云安全组放行备用 UDP 端口）；hello=browser 为 314.03 浏览器式握手；paths/streams/fec 等参数由客户端配置控制，不进链接；隧道网段固定 10.9.0.0/24，链接不写 ip=。"
}
ask(){ local prompt=$1 def=$2 ans; if [ -n "$def" ]; then read -r -p "$prompt [$def]: " ans; else read -r -p "$prompt (留空=自动): " ans; fi; echo "${ans:-$def}"; }
# look-name/sni：留空 = 客户端自动选 29 个 Akamai 站点；自定义域名必须合法且不能是 google/youtube/facebook。
ask_look_name(){
  local ans
  if [ -n "${LOOK_NAME:-}" ]; then
    read -r -p "look-name/sni (自定义 HTTP/3 域名；回车保留 [$LOOK_NAME]，输入 - 清除=自动选 29 个 Akamai 站点；勿用 google/youtube/facebook): " ans
    case "$ans" in
      "" ) ans="$LOOK_NAME";;
      -) ans="";;
    esac
  else
    read -r -p "look-name/sni (自定义 HTTP/3 域名；留空=自动选 29 个 Akamai 站点；勿用 google/youtube/facebook): " ans
    [ "$ans" = "-" ] && ans=""
  fi
  if [ -n "$ans" ] && ! valid_look_name "$ans"; then
    echo "提示: look-name '$ans' 无效或易被拦截，已改为留空（自动选 29 个 Akamai 站点）" >&2
    ans=""
  fi
  printf '%s' "$ans"
}
is_installed(){ [ -x "$BIN" ] && [ -f "$CONF" ]; }

do_install(){
  need_root; load_conf
  PORT=$(ask "监听端口" "$PORT")
  PORT_END=$(ask "多端口结束端口(默认8个端口, 输入 - 单端口)" "${PORT_END:-$((PORT+7))}")
  [ "$PORT_END" = "-" ] && PORT_END=""
  [ -z "$PASSWORD" ] && PASSWORD=$(head -c 18 /dev/urandom | base64 | tr -d '/+=' | head -c 24)
  PASSWORD=$(ask "密码" "$PASSWORD")
  LOOK_NAME=$(ask_look_name)
  STREAMS=$(norm_streams "$(ask "streams 流模式 (1开/0关；首访提前建连/流尾速需要)" "${STREAMS}")")
  NAME=$(ask "节点名" "$NAME")
  echo "注: paths 由客户端全局设置控制，不在此提问、不进节点链接。"
  download_stage || { cleanup_stage; return 1; }
  backup_binary || { cleanup_stage; return 1; }
  # 旧 tsubasa 服务可能占着 TUN，先停掉（不存在则忽略）
  if [ "$(init_sys)" = systemd ]; then systemctl disable --now tsubasa >/dev/null 2>&1 || true; fi
  install_staged || { rollback_and_fail "新二进制安装失败"; return 1; }
  save_conf; write_service
  if ! restart_and_verify; then rollback_and_fail "安装后验证失败"; return 1; fi
  cleanup_stage
  do_status; show_link
  echo "防火墙请放行 UDP/TCP $PORT${PORT_END:+-$PORT_END} (云安全组+本机)；-transport auto 要求该端口 TCP 也归本服务独占。"
  echo "QUIC look 换端口容错还需云安全组放行服务端 nftables 自动挑选的备用 UDP 端口（只放单端口时备用端口被云侧拦下，只能等约三分钟恢复）；-firewall 沿核心默认（关：服务参数加 -firewall=false，但会失去备用端口）。"
  echo "多 VPS Mesh 未默认启用，可用菜单 11 创建/加入网络（服务自动加 -mesh，详见菜单 11 -> 9）；未启用 -client-to-client（手动开启时被连入的 yamabiko 需 let-in = true）。"
}

do_update(){
  need_root
  if ! is_installed; then
    echo "未检测到已安装的 tsubasa-onekey（缺二进制或配置），转入安装流程（只下载一次）。"
    do_install
    return $?
  fi
  load_conf   # 保留端口/密码/look-name/节点名/streams/mesh
  echo "更新核心到 ${VERSION}（保留配置: 端口 $(listen_addr) sni=${LOOK_NAME:-自动(29站点)} streams=$([ "${STREAMS}" = 0 ] && echo 关 || echo 开)）..."
  download_stage || { cleanup_stage; echo "错误: 下载/校验失败，旧版未动" >&2; return 1; }
  backup_binary || { cleanup_stage; return 1; }
  install_staged || { rollback_and_fail "新二进制安装失败"; return 1; }
  # 重写为干净的 314.03 配置（去掉旧 LOOK/CC/PATHS 等字段）
  save_conf
  write_service
  if ! restart_and_verify; then rollback_and_fail "更新后验证失败，已回滚旧版"; return 1; fi
  cleanup_stage
  echo "已更新到 core $VERSION"
  do_status; show_link
}

do_status(){
  load_conf; echo "版本目标 $VERSION 端口 $(listen_addr) look=quic sni=${LOOK_NAME:-自动(29站点)} streams=$([ "${STREAMS}" = 0 ] && echo 关 || echo 开) mesh=$(mesh_enabled && echo "启用(-mesh $(mesh_dir)${MESH_OUT:+ -out $MESH_OUT})" || echo 未启用)"
  [ -x "$BIN" ] && echo "二进制: $BIN ($("$BIN" -version 2>&1 | head -1))"
  if [ "$(init_sys)" = systemd ]; then systemctl --no-pager status tsubasa-onekey 2>&1 | head -8;
  else rc-service tsubasa-onekey status; fi
}
do_logs(){ if [ "$(init_sys)" = systemd ]; then journalctl -u tsubasa-onekey -n 50 --no-pager; else tail -n 50 "$LOG"; fi; }
do_password(){ need_root; load_conf; PASSWORD=$(ask "新密码" "$PASSWORD"); save_conf; write_service; restart_and_verify; show_link; }
do_port(){ need_root; load_conf; PORT=$(ask "新端口" "$PORT"); PORT_END=$(ask "多端口结束(留空单)" "${PORT_END:-}"); save_conf; write_service; restart_and_verify; show_link; }
do_config(){
  need_root
  [ -f "$CONF" ] || { echo "尚未安装，先选安装"; do_install; return $?; }
  load_conf
  echo "当前: 端口 $(listen_addr) look=quic sni=${LOOK_NAME:-自动(29站点)} streams=$([ "${STREAMS}" = 0 ] && echo 关 || echo 开) 名=${NAME}（paths 在客户端设置里调）"
  PORT=$(ask "监听端口" "$PORT")
  PORT_END=$(ask "多端口结束(留空单端口, 输入 - 清除)" "${PORT_END:-}")
  [ "$PORT_END" = "-" ] && PORT_END=""
  PASSWORD=$(ask "密码" "$PASSWORD")
  STREAMS=$(norm_streams "$(ask "streams 流模式 (1开/0关；首访提前建连/流尾速需要)" "${STREAMS}")")
  LOOK_NAME=$(ask_look_name)
  NAME=$(ask "节点名" "$NAME")
  save_conf; write_service
  restart_and_verify || return 1
  do_status; show_link
  echo "防火墙请放行 UDP/TCP $PORT${PORT_END:+-$PORT_END}。"
}
# ---------- Mesh（多 VPS 组网） ----------

mesh_require_installed(){ [ -x "$BIN" ] || { echo "尚未安装核心，请先安装（菜单 1 / install）" >&2; return 1; }; }

mesh_public_at_default(){
  local ip; ip=$(public_ip 2>/dev/null || true)
  if [ -n "$ip" ]; then printf '%s:%s' "$ip" "$PORT"; fi
}

do_mesh_help(){
  cat <<'EOF'
========== Mesh 多 VPS 组网使用说明 ==========
前置：每台 VPS 先运行本脚本安装核心 314.03（全部统一 314.03）。
      每台机器的主监听端口（默认 15300 起的端口段）同时用于 Mesh 节点间通信，云安全组/
      本机防火墙需放行对应 UDP/TCP 端口。

1) 首台 VPS（创建网络，成为 owner）
   菜单 11 -> 1（或 ./install.sh mesh new 机器名 公网IP:端口）
   - 自动执行：tsubasa-tun mesh new <DIR> <机器名> -can own,server（拥有全部能力）
   - 屏幕会打印一次“网络密钥”(tsubasa-owner:...)：只显示一次，请离线保存！
     它相当于整个网络的根权限，平时不要放在 VPS 上或发给别人。
   - 填写本机公网地址 ADDR:PORT（默认自动取公网 IP + 主端口），供其他 VPS 连入。
   - 脚本把 -mesh <DIR> 写入服务参数并重启。

2) 邀请其他 VPS 加入
   在任意有 admit 权限的成员上（默认就是首台 owner）：
   菜单 11 -> 2（或 ./install.sh mesh invite）
   - 默认给新机器 server 权限（relay,exit,leave：可做中转、出口、经别人出口）；
     需要新机器也能邀请/管理，权限填 own 或 server,admit。
   - 生成一行 tsubasa-join:... 邀请码（一次性、24 小时有效）。

3) 其他 VPS 加入
   先在那台 VPS 上安装本脚本，然后：
   菜单 11 -> 3（或 ./install.sh mesh join 'tsubasa-join:...' 机器名 [公网IP:端口]）
   - 粘贴邀请码，脚本执行 tsubasa-tun mesh join 并写入 -mesh，重启服务。
   - 加入后自动尝试把本机公网地址写入 Mesh（供其他成员直连）；之后可在
     菜单 11 -> 8 修改。

4) 查看成员 / 排障
   菜单 11 -> 4（./install.sh mesh show）
   - 显示每台机器的名字、Mesh 内网地址(10.x)、权限、是否带公网地址。
   - 日志：菜单 8 / ./install.sh logs。

5) 使用方式
   • 客户端仍连接各自 VPS 的 tsubasa:// 链接，无需改客户端配置。
   • 想让某台 VPS 的客户端从另一台 VPS 的线路出网：
     在该 VPS 菜单 11 -> 6 设置 -out 出口机器名（如 hk-vps）；
     或填 中转>出口（如 jp>hk）强制经中转（中转看不到内容）。
     出口机器默认 server 权限就带 exit；本机需有 leave 权限。
     -out 只影响本机客户端；别的成员经本机出去仍走本机线路。
   • 用 yamabiko（macOS/iPhone，314.03）访问其他成员：
     - 把首台/成员生成的邀请码粘贴到 yamabiko 的 Machines(/mesh/join)，电脑/手机也成为
       Mesh 一员，可用 机器名.internal 访问其他成员（如 ssh nas.internal）。
     - 或让成员生成分享码（菜单 11 -> 5 / ./install.sh mesh share 机器名:端口），
       对方 yamabiko 粘贴后只获得该端口/该出口（机器名:* 表示经该机上网）。
   • 共享示例：菜单 11 -> 5 填 nas:8096 或 vps-hk:*（把该机线路给朋友的 yamabiko）。

6) 权限与安全
   • 首台自动 -can own,server（relay,exit,open,leave,manage,admit 全部能力）；邀请默认 server（relay,exit,leave）。
   • 只有带 admit 的机器能邀请/改权限/踢人；网络密钥 tsubasa-owner:... 可恢复管理权。
   • Mesh 流量端到端加密（节点间会话只有两端能解密；中转节点看不到内容）。
   • 关闭本机 Mesh：菜单 11 -> 7（保留 <DIR> 数据；要重新加入同一目录需手动清空该目录）。
EOF
}

do_mesh_new(){
  need_root; load_conf; mesh_require_installed || return 1
  local md name key at defat; md=$(mesh_dir)
  if [ -f "$md/network" ]; then
    echo "本机已在 Mesh 网络中（$md/network 已存在）。如需重建请先关闭 Mesh 并清理 $md" >&2
    return 1
  fi
  if [ $# -ge 1 ] && [ -n "$1" ]; then name=$1; else
    name=$(ask "本机在 Mesh 中的名字 (字母/数字/短横线)" "${MESH_NAME:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo vps1)}")
  fi
  [ -n "$name" ] || { echo "名字不能为空" >&2; return 1; }
  key=$("$BIN" mesh new "$md" "$name" -can own,server) || { echo "创建 Mesh 网络失败" >&2; return 1; }
  echo "Mesh 网络已创建，本机名: $name"
  echo "网络密钥(只显示一次，请离线保存；丢失后无法找回管理权): $key"
  MESH_DIR="$md"; MESH_NAME="$name"
  defat=$(mesh_public_at_default)
  if [ $# -ge 2 ]; then at=$2; else
    at=$(ask "本机 Mesh 公网地址 ADDR:PORT (其他 VPS 用它连本机；留空跳过)" "$defat")
  fi
  if [ -n "$at" ] && [ "$at" != "-" ]; then
    "$BIN" mesh change "$md" "$name" -at "$at" || echo "提示: 设置公网地址失败，可稍后在菜单 11 -> 8 重试" >&2
  fi
  save_conf; write_service
  restart_and_verify || { echo "服务启动失败，请查看日志（菜单 8）" >&2; return 1; }
  echo "Mesh 已启用（服务参数带 -mesh ${md}）。下一步：菜单 11 -> 2 生成邀请码，在另一台 VPS 上选 11 -> 3 加入。"
}

do_mesh_invite(){
  need_root; load_conf; mesh_require_installed || return 1
  local md can at line; md=$(mesh_dir)
  [ -f "$md/network" ] || { echo "本机尚未加入 Mesh 网络（先创建 11->1 或加入 11->3）" >&2; return 1; }
  if [ $# -ge 1 ] && [ -n "$1" ]; then can=$1; else
    can=$(ask "新 VPS 权限 (默认 server=relay,exit,leave；own=也可管理/邀请；可逗号分隔)" "server")
  fi
  if [ $# -ge 2 ]; then at=$2; else
    at=$(ask "新 VPS 若可被外网访问可填 ADDR:PORT (可选；留空=用现有成员公网地址)" "")
  fi
  local args=()
  [ -n "$can" ] && [ "$can" != "-" ] && args+=(-can "$can")
  [ -n "$at" ] && [ "$at" != "-" ] && args+=(-at "$at")
  line=$("$BIN" mesh invite "$md" ${args[@]+"${args[@]}"}) || { echo "生成邀请码失败：需要 admit 权限（首台请用 -can own,server 创建），且网络里至少有一台成员有公网地址（11->8 设置）" >&2; return 1; }
  echo "邀请码(一次性，24 小时内有效；在另一台 VPS 上安装后 菜单 11 -> 3 粘贴):"
  echo "$line"
}

do_mesh_join(){
  need_root; load_conf; mesh_require_installed || return 1
  local md line name at defat; md=$(mesh_dir)
  if [ -f "$md/network" ]; then
    echo "本机已在 Mesh 网络中（$md/network 已存在）。如需重来请先关闭 Mesh 并清理 $md" >&2
    return 1
  fi
  if [ $# -ge 1 ] && [ -n "$1" ]; then line=$1; else line=$(ask "粘贴邀请码 (tsubasa-join:...)" ""); fi
  [ -n "$line" ] || { echo "邀请码不能为空" >&2; return 1; }
  if [ $# -ge 2 ] && [ -n "$2" ]; then name=$2; else
    name=$(ask "本机在 Mesh 中的名字" "${MESH_NAME:-$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo vps2)}")
  fi
  "$BIN" mesh join "$md" "$line" -name "$name" || { echo "加入失败（邀请码过期/已使用/格式不对，或本机已有网络）" >&2; return 1; }
  MESH_DIR="$md"; MESH_NAME="$name"
  save_conf; write_service
  restart_and_verify || { echo "服务启动失败，请查看日志（菜单 8）" >&2; return 1; }
  defat=$(mesh_public_at_default)
  if [ $# -ge 3 ]; then at=$3; else
    at=$(ask "本机 Mesh 公网地址 ADDR:PORT (供其他 VPS 连本机；可留空)" "$defat")
  fi
  if [ -n "$at" ] && [ "$at" != "-" ]; then
    "$BIN" mesh change "$md" "$name" -at "$at" 2>/dev/null || echo "提示: 公网地址暂未写入（等 Mesh 连上后可在菜单 11 -> 8 设置）" >&2
  fi
  echo "已加入 Mesh 网络并启用 -mesh $md"
  "$BIN" mesh show "$md" || true
}

do_mesh_show(){
  need_root; load_conf; mesh_require_installed || return 1
  local md; md=$(mesh_dir)
  [ -f "$md/network" ] || { echo "本机尚未加入 Mesh 网络（菜单 11 -> 1 创建 / 11 -> 3 加入）" >&2; return 1; }
  "$BIN" mesh show "$md"
}

do_mesh_share(){
  need_root; load_conf; mesh_require_installed || return 1
  local md thing line; md=$(mesh_dir)
  [ -f "$md/network" ] || { echo "本机尚未加入 Mesh 网络" >&2; return 1; }
  if [ $# -ge 1 ] && [ -n "$1" ]; then thing=$1; else
    thing=$(ask "要共享的内容 (如 本机名:15300 或 本机名:* 表示经本机出口上网，逗号分隔)" "")
  fi
  [ -n "$thing" ] || { echo "内容不能为空" >&2; return 1; }
  line=$("$BIN" mesh share "$md" "$thing") || { echo "生成分享码失败：本机需有 open 权限（首台 -can own,server 自带），且网络已有可被外网访问的成员" >&2; return 1; }
  echo "分享码(给对方的 yamabiko 粘贴，一次性 24h 有效):"
  echo "$line"
}

do_mesh_out(){
  need_root; load_conf; mesh_require_installed || return 1
  local md out old; md=$(mesh_dir)
  [ -f "$md/network" ] || { echo "本机尚未加入 Mesh 网络" >&2; return 1; }
  echo "当前 -out: ${MESH_OUT:-无（本机客户端流量走本机线路）}"
  echo "网络成员:"; "$BIN" mesh show "$md" 2>/dev/null || true
  if [ $# -ge 1 ]; then out=$1; else
    out=$(ask "本机客户端出口机器名 (留空/- = 本机线路；NAME = 经该机器；BY>NAME = 强制经 BY 到 NAME)" "${MESH_OUT:-}")
  fi
  [ "$out" = "-" ] && out=""
  old="$MESH_OUT"; MESH_OUT="$out"
  save_conf; write_service
  if ! restart_and_verify; then
    MESH_OUT="$old"; save_conf; write_service
    restart_and_verify >/dev/null 2>&1 || true
    echo "设置 -out 失败（机器名不存在或无 exit/leave 权限？），已恢复原设置" >&2
    return 1
  fi
  echo "已设置 -out ${MESH_OUT:-无}。本机客户端流量出口已更新。"
}

do_mesh_off(){
  need_root; load_conf; mesh_require_installed || return 1
  local ans md; md=$(mesh_dir)
  if [ $# -ge 1 ]; then ans=$1; else
    ans=$(ask "确认关闭本机 Mesh？(y/N；数据保留在 $md)" "n")
  fi
  case "$ans" in y|Y|yes) ;; *) echo "已取消"; return 0;; esac
  MESH_DIR=""; MESH_OUT=""
  save_conf; write_service
  restart_and_verify || return 1
  echo "已关闭本机 Mesh（服务不再带 -mesh；数据保留在 ${md}，重新加入前如需重来请手动删除该目录）"
}

do_mesh_change_at(){
  need_root; load_conf; mesh_require_installed || return 1
  local md name at defat; md=$(mesh_dir)
  [ -f "$md/network" ] || { echo "本机尚未加入 Mesh 网络" >&2; return 1; }
  name="${MESH_NAME:-}"
  if [ -z "$name" ]; then
    if [ $# -ge 2 ] && [ -n "$2" ]; then name=$2; else name=$(ask "本机在 Mesh 中的名字" ""); fi
  fi
  [ -n "$name" ] || { echo "缺少机器名" >&2; return 1; }
  defat=$(mesh_public_at_default)
  if [ $# -ge 1 ] && [ -n "$1" ]; then at=$1; else
    at=$(ask "本机 Mesh 公网地址 ADDR:PORT (其他 VPS 连这里)" "$defat")
  fi
  [ -n "$at" ] || { echo "地址不能为空" >&2; return 1; }
  "$BIN" mesh change "$md" "$name" -at "$at" || { echo "设置失败（可先在首台 VPS 上邀请，或检查机器名）" >&2; return 1; }
  MESH_NAME="$name"; save_conf
  echo "已设置 $name 的 Mesh 公网地址: $at"
}

mesh_menu(){
  local c
  while true; do
    load_conf
    echo "========== Mesh 组网（多 VPS） =========="
    if mesh_enabled; then echo "  状态: 已启用 -mesh $(mesh_dir)${MESH_OUT:+ -out $MESH_OUT}"; else echo "  状态: 未启用"; fi
    echo "  1) 创建新网络（首台 VPS，输出网络密钥）"
    echo "  2) 生成邀请码（邀请另一台 VPS）"
    echo "  3) 加入现有网络（粘贴邀请码）"
    echo "  4) 查看网络成员"
    echo "  5) 共享端口/出口给朋友的 yamabiko（share）"
    echo "  6) 设置客户端出口 -out（经其他 VPS 上网）"
    echo "  7) 关闭本机 Mesh（保留数据）"
    echo "  8) 设置本机 Mesh 公网地址"
    echo "  9) 使用说明"
    echo "  0) 返回"
    echo "--------------------------------------"
    read -r -p "选择: " c || return 0
    case $c in
      1) do_mesh_new;; 2) do_mesh_invite;; 3) do_mesh_join;; 4) do_mesh_show;;
      5) do_mesh_share;; 6) do_mesh_out;; 7) do_mesh_off;; 8) do_mesh_change_at;;
      9) do_mesh_help;; 0) return 0;; *) echo "无效";;
    esac
  done
}


do_uninstall(){
  need_root; svc stop || true
  local sf; sf=$(service_file)
  if [ "$(init_sys)" = systemd ]; then systemctl disable tsubasa-onekey >/dev/null 2>&1; rm -f "$sf"; systemctl daemon-reload;
  else rc-update del tsubasa-onekey default >/dev/null 2>&1; rm -f "$sf"; fi
  rm -f "$BIN"; echo "已卸载(二进制+服务)，配置保留在 ${DIR}，手动删: rm -rf $DIR"
}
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
  echo "  9) 修改配置"
  echo " 10) 卸载"
  echo " 11) Mesh 组网（多 VPS）"
  echo "  0) 退出"
  echo "--------------------------------------"
  read -r -p "选择: " c
  case $c in
    1) do_install;; 2) do_update;; 3) do_status;; 4) show_link;; 5) do_password;;
    6) do_port;; 7) need_root; svc restart;; 8) do_logs;; 9) do_config;; 10) do_uninstall;;
    11) mesh_menu;;
    0) exit 0;; *) echo "无效";;
  esac
}

# 被 source 时只加载函数（便于本地 mock 测试），不执行菜单/子命令。
if [ "${BASH_SOURCE[0]:-$0}" != "$0" ]; then return 0 2>/dev/null || true; fi

case "${1:-menu}" in
  install) do_install; exit $?;;
  update)  do_update;  exit $?;;
  status) do_status;; link) show_link;;
  password) do_password;; port) do_port;; restart) need_root; svc restart;;
  logs) do_logs;; config) do_config; exit $?;; uninstall) do_uninstall;;
  mesh)
    sub="${2:-help}"; [ $# -ge 2 ] && shift 2
    case "$sub" in
      new) do_mesh_new "$@";; invite) do_mesh_invite "$@";; join) do_mesh_join "$@";;
      show) do_mesh_show;; share) do_mesh_share "$@";; out) do_mesh_out "$@";;
      off|disable) do_mesh_off "$@";; at|change-at) do_mesh_change_at "$@";;
      help|-h|--help) do_mesh_help;;
      *) echo "用法: $0 mesh [new [NAME] [AT] | invite [RIGHTS] [AT] | join LINE [NAME] [AT] | show | share THING | out [NAME|BY>NAME] | at [ADDR:PORT] [NAME] | off | help]"; exit 1;;
    esac
    exit $?;;
  menu) while true; do menu; done;;
  *) echo "用法: $0 [install|update|status|link|password|port|restart|logs|config|uninstall|mesh]"; exit 1;;
esac
