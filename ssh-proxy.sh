#!/bin/bash
# =========================================================
# ssh-proxy.sh — v7.4 Pro+ 智能交互完整版
# 智能 SSH 动态代理与系统环境助手（Lite / Pro 双模式）
# - 智能检测 id_ed25519 / id_rsa / id_ecdsa（优先 ed25519）
# - BatchMode → 密码认证回退，支持自动 ssh-copy-id
# - Y/n 逐项确认（显示“可达✅/不可达❌/可用✅/占用❌”）
# - Pro: systemd @ 模板 + watchdog 双层检测（进程 + 代理可用性）
# - 状态栏：操作系统 与 本机IP 合并到同一行，图标化显示
# - 完全兼容 ble.sh（不使用 set -u/pipefail）
# =========================================================

set -e

CONFIG_DIR="${SSH_PROXY_CONFIG_DIR:-/etc/ssh-proxy}"
LOG_DIR="${SSH_PROXY_LOG_DIR:-/var/log/ssh-proxy}"
SYSTEMD_DIR="${SSH_PROXY_SYSTEMD_DIR:-/etc/systemd/system}"
WATCHDOG_BIN="${SSH_PROXY_WATCHDOG_BIN:-/usr/local/bin/ssh-proxy-watchdog.sh}"

# ---------- 样式 ----------
GREEN="\033[0;32m"; YELLOW="\033[1;33m"; CYAN="\033[0;36m"; RED="\033[0;31m"
BOLD="\033[1m"; RESET="\033[0m"

ok(){ echo -e "${GREEN}✔ $*${RESET}"; }
warn(){ echo -e "${YELLOW}⚠ $*${RESET}"; }
err(){ echo -e "${RED}✘ $*${RESET}"; }
prompt(){ read -rp "$1" _ans; echo "${_ans:-}"; }
has(){ command -v "$1" >/dev/null 2>&1; }

# ---------- 依赖检测与安装 ----------
pkg_install(){
  local cmd="$1" pkg="$1"
  case "$cmd" in
    ssh|ssh-keygen|ssh-copy-id) if has apt; then pkg=openssh-client; else pkg=openssh-clients; fi ;;
    ip) pkg=iproute2 ;;
    ss) pkg=iproute ;;
  esac
  if has dnf; then dnf install "$pkg"
  elif has yum; then yum install "$pkg"
  elif has apt; then apt update && apt install "$pkg"
  elif has zypper; then zypper install "$pkg"
  elif has pacman; then pacman -S --needed "$pkg"
  elif has apk; then apk add "$pkg"
  else
    err "未找到可用包管理器安装 $pkg"
    return 1
  fi
}

ensure_deps(){
  local need=(ssh ssh-keygen curl)
  # ss / netstat / ip 三选二兜底
  if ! has ss && ! has netstat; then need+=(ip); fi
  for c in "${need[@]}"; do
    if ! has "$c"; then
      warn "缺少依赖: $c"
      local a; a=$(prompt "是否安装 $c？(y/n): ")
      if [[ "$a" =~ ^[Yy]$ ]]; then
        if (( EUID != 0 )); then warn "安装依赖需要 root 权限，请使用 sudo 重新运行"; continue; fi
        pkg_install "$c" && ok "$c 已安装"
      fi
    fi
  done
}

# ---------- 网络/系统检测 ----------
os_name(){ grep ^PRETTY_NAME /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"' || echo "Unknown"; }

detect_local_ip(){
  # 通过默认路由推断“与网关通信”的出口IP
  if has ip; then
    local result; result="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '/src/{print $7;exit}')"
    [[ -n "$result" ]] && { echo "$result"; return; }
    ip -4 addr show 2>/dev/null | awk '/inet /{print $2}' | head -n1 | cut -d/ -f1
  elif has hostname; then hostname -I 2>/dev/null | awk '{print $1}'
  else echo "未知"
  fi
}

ss_listen_on(){
  local port="$1"
  if has ss; then ss -tuln 2>/dev/null | grep -q ":$port "
  elif has netstat; then netstat -tuln 2>/dev/null | grep -q ":$port "
  else return 1
  fi
}

tcp_check(){
  local host="$1" port="$2"
  [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || return 1
  [[ "$host" =~ ^[a-zA-Z0-9.-]+$ ]] || return 1
  timeout 2 bash -c 'cat < /dev/null > "/dev/tcp/$1/$2"' _ "$host" "$port" 2>/dev/null
}

curl_socks_probe(){
  local port="$1"
  curl -sS --max-time 6 -x "socks5h://127.0.0.1:${port}" http://httpbin.org/ip >/dev/null 2>&1
}

# ---------- 智能默认检测 ----------
detect_socks_port(){
  for p in 1080 1081 1082 1083 1090 1100; do
    if ! ss_listen_on "$p"; then echo "$p"; return; fi
  done
  echo "1080"
}

detect_ssh_server(){
  # 优先历史 conf
  local last_conf
  last_conf=$(ls -1t "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1 || true)
  if [[ -n "$last_conf" ]]; then
    local saved_server; saved_server="$(sed -n 's/^SSH_SERVER=//p' "$last_conf" 2>/dev/null | head -n1)"
    [[ -n "$saved_server" ]] && { echo "$saved_server"; return; }
  fi
  echo "10.23.116.58"
}

detect_ssh_port(){
  local host="$1"
  if tcp_check "$host" 58022; then echo 58022; return; fi
  if tcp_check "$host" 22; then echo 22; return; fi
  echo 58022
}

detect_user(){ echo "${SUDO_USER:-root}"; }

detect_key(){
  for k in ~/.ssh/id_ed25519 ~/.ssh/id_rsa ~/.ssh/id_ecdsa; do
    [[ -f "$k" ]] && echo "$k" && return
  done
  echo ""
}

test_key_auth(){
  local key="$1" user="$2" host="$3" port="$4"
  ssh -o BatchMode=yes -o ConnectTimeout=3 -i "$key" -p "$port" "$user@$host" 'exit' >/dev/null 2>&1
}

password_auth_probe(){
  local key="$1" user="$2" host="$3" port="$4"
  # 允许密码输入，若登录成功回显 OK
  ssh -o BatchMode=no -o ConnectTimeout=6 -i "$key" -p "$port" "$user@$host" 'echo OK' 2>/dev/null | grep -q OK
}

copy_id(){
  local pub="$1" user="$2" host="$3" port="$4"
  if [[ -f "$pub" ]]; then
    ssh-copy-id -i "$pub" -p "$port" "$user@$host"
  else
    warn "未找到公钥 $pub，跳过 ssh-copy-id"
  fi
}

# ---------- 保存配置 ----------
write_conf(){
  local conf="$1"
  mkdir -p "$CONFIG_DIR" "$LOG_DIR"
  chmod 700 "$CONFIG_DIR" 2>/dev/null || true
  [[ "$SOCKS_PORT" =~ ^[0-9]+$ ]] && (( SOCKS_PORT >= 1 && SOCKS_PORT <= 65535 )) || { err "SOCKS 端口无效"; return 1; }
  [[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || { err "SSH 端口无效"; return 1; }
  [[ "$SSH_SERVER" =~ ^[a-zA-Z0-9.-]+$ ]] || { err "服务器地址无效"; return 1; }
  [[ "$SSH_USER" =~ ^[a-zA-Z0-9_.-]+$ ]] || { err "SSH 用户名无效"; return 1; }
  [[ "$SSH_KEY" != *$'\n'* && "$SSH_KEY" != *$'\r'* ]] || { err "私钥路径无效"; return 1; }
  cat >"$conf" <<EOF
SOCKS_PORT=$SOCKS_PORT
SSH_SERVER=$SSH_SERVER
SSH_PORT=$SSH_PORT
SSH_USER=$SSH_USER
SSH_KEY=$SSH_KEY
USE_BATCHMODE=$USE_BATCHMODE
SSH_OPTS="-o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes"
EOF
  ok "已保存配置：$conf"
}

# ---------- 状态栏 ----------
show_banner(){
  local conf="$1" state="⚡ 未运行" auto="⛔ 未自启" guard="⛔ 无守护"
  local srv="--" prt="--" socks="--"
  [[ -f "$conf" ]] && { source "$conf"; srv="$SSH_SERVER"; prt="$SSH_PORT"; socks="$SOCKS_PORT"; }
  # 运行判定：进程或 SOCKS 可用
  if [[ -n "${SOCKS_PORT:-}" ]] && { pgrep -f "ssh -N -D ${SOCKS_PORT}([[:space:]]|$)" >/dev/null 2>&1 || ss_listen_on "$SOCKS_PORT"; }; then
    state="🌐 运行中"
  fi
  # systemd 状态
  if [[ -n "${SOCKS_PORT:-}" ]] && has systemctl && systemctl list-units --type=service 2>/dev/null | grep -q "ssh-proxy@${SOCKS_PORT}.service"; then
    systemctl is-enabled "ssh-proxy@${SOCKS_PORT}.service" >/dev/null 2>&1 && auto="✅ 已自启"
  fi
  if [[ -n "${SOCKS_PORT:-}" ]] && has systemctl && systemctl list-units --type=timer 2>/dev/null | grep -q "ssh-proxy-watchdog@${SOCKS_PORT}.timer"; then
    systemctl is-enabled "ssh-proxy-watchdog@${SOCKS_PORT}.timer" >/dev/null 2>&1 && guard="✅ 守护中"
  fi

  local ip="$(detect_local_ip)"
  local os="$(os_name)"
  echo "======================================================================"
  printf "操作系统: %s     🖥️  本机IP：%s\n" "$os" "$ip"
  echo "======================================================================"
  echo -e " 🧠 智能 SSH 动态代理与系统环境助手：${state} | ${auto} | ${guard}"
  echo -e " 🌍 服务器：${srv}   端口：${prt}     SOCKS：${socks}"
  echo "======================================================================"
}

# ---------- Interactive status check and conservative self-heal ----------
check_repair(){
  local conf="$CONF_FILE" running=0 service_active=0 timer_active=0 answer
  if [[ -z "$conf" || ! -f "$conf" ]]; then
    conf="$(ls -1t "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1 || true)"
  fi
  if [[ -z "$conf" || ! -f "$conf" ]]; then
    warn "没有已保存的连接配置；请先使用启动向导创建配置。"; return 0
  fi
  CONF_FILE="$conf"
  source "$conf"
  echo "检查配置：$conf"
  if [[ "$SOCKS_PORT" =~ ^[0-9]+$ ]] && pgrep -f "ssh -N -D ${SOCKS_PORT}([[:space:]]|$)" >/dev/null 2>&1; then
    running=1; ok "SSH 隧道进程存在（端口 $SOCKS_PORT）"
  else
    warn "SSH 隧道进程不存在（端口 ${SOCKS_PORT:-未知}）"
  fi
  if has systemctl; then
    systemctl is-active --quiet "ssh-proxy@${SOCKS_PORT}.service" && service_active=1 || true
    systemctl is-active --quiet "ssh-proxy-watchdog@${SOCKS_PORT}.timer" && timer_active=1 || true
    (( service_active )) && ok "Pro 服务运行中" || warn "Pro 服务未运行"
    (( timer_active )) && ok "watchdog 定时器运行中" || warn "watchdog 定时器未运行"
  else
    warn "未检测到 systemd；Pro 守护不受支持，Lite 模式仍可使用。"
  fi
  if (( service_active && ! running )); then
    answer="$(prompt "systemd 服务显示运行中，但未找到对应 SSH 隧道进程。是否重启 Pro 服务并复查？(y/n): ")"
    if [[ "$answer" =~ ^[Yy]$ ]]; then
      systemctl restart "ssh-proxy@${SOCKS_PORT}.service"
      sleep 2
      if systemctl is-active --quiet "ssh-proxy@${SOCKS_PORT}.service" && pgrep -f "ssh -N -D ${SOCKS_PORT}([[:space:]]|$)" >/dev/null 2>&1; then
        ok "Pro 服务重启后已验证隧道进程"; return 0
      fi
      err "重启后的服务/隧道验证失败，请查看 systemd 日志；没有执行其他修复。"; return 1
    fi
    warn "未更改任何状态"; return 0
  fi
  if (( service_active && ! timer_active )); then
    answer="$(prompt "Pro 服务正在运行，但 watchdog 定时器未运行。是否启用并启动定时器？(y/n): ")"
    if [[ "$answer" =~ ^[Yy]$ ]]; then
      local timer_was_enabled=0
      systemctl is-enabled --quiet "ssh-proxy-watchdog@${SOCKS_PORT}.timer" && timer_was_enabled=1 || true
      if systemctl enable --now "ssh-proxy-watchdog@${SOCKS_PORT}.timer" && systemctl is-active --quiet "ssh-proxy-watchdog@${SOCKS_PORT}.timer"; then
        ok "watchdog 定时器已启动并验证"; return 0
      fi
      (( timer_was_enabled )) || systemctl disable --now "ssh-proxy-watchdog@${SOCKS_PORT}.timer" >/dev/null 2>&1 || true
      err "watchdog 定时器启动验证失败；服务保持原状。"; return 1
    fi
    warn "未更改任何状态"; return 0
  fi
  if (( running || service_active )); then
    ok "当前配置的代理启动状态正常；外网连通性需从 Lite 的代理探测功能单独验证。"
    return 0
  fi
  answer="$(prompt "发现代理未运行。是否按此配置修复（启动 Lite 隧道）？(y/n): ")"
  [[ "$answer" =~ ^[Yy]$ ]] || { warn "未更改任何状态"; return 0; }
  if (( service_active == 0 )) && has systemctl && [[ -f "${SYSTEMD_DIR}/ssh-proxy@.service" ]]; then
    answer="$(prompt "是否启用并启动对应 Pro 服务？这会更改系统服务状态。(y/n): ")"
    if [[ "$answer" =~ ^[Yy]$ ]]; then
      local was_enabled=0
      systemctl is-enabled --quiet "ssh-proxy@${SOCKS_PORT}.service" && was_enabled=1 || true
      if systemctl enable --now "ssh-proxy@${SOCKS_PORT}.service" && systemctl is-active --quiet "ssh-proxy@${SOCKS_PORT}.service"; then
        ok "Pro 服务已启动并验证"; return 0
      fi
      (( was_enabled )) || systemctl disable --now "ssh-proxy@${SOCKS_PORT}.service" >/dev/null 2>&1 || true
      err "Pro 服务启动验证失败；未执行其他修复。"; return 1
    fi
  fi
  lite_start
}

# ---------- 首次向导（Y/n 确认 + 智能验证） ----------
first_run_wizard(){
  echo -e "${CYAN}🔎 智能检测默认值...${RESET}"
  SOCKS_PORT="${SOCKS_PORT:-$(detect_socks_port)}"
  SSH_SERVER="${SSH_SERVER:-$(detect_ssh_server)}"
  SSH_PORT="${SSH_PORT:-$(detect_ssh_port "$SSH_SERVER")}"
  SSH_USER="${SSH_USER:-$(detect_user)}"
  SSH_KEY="${SSH_KEY:-$(detect_key)}"
  USE_BATCHMODE="yes"

  # SOCKS 端口
  local port_hint="✅可用"; ss_listen_on "$SOCKS_PORT" && port_hint="❌占用"
  read -r -p "SOCKS 本地端口（默认 $SOCKS_PORT，${port_hint}）Y/n: " yn
  if [[ "$yn" =~ ^[Nn]$ ]]; then
    read -rp "请输入新端口: " SOCKS_PORT
  fi

  # 服务器
  local reach="❌"; tcp_check "$SSH_SERVER" "$SSH_PORT" && reach="✅"
  read -r -p "SSH 服务器地址（自动检测：$SSH_SERVER 可达${reach}）Y/n: " yn
  if [[ "$yn" =~ ^[Nn]$ ]]; then
    read -rp "请输入服务器IP或域名: " SSH_SERVER
  fi

  # 端口
  if tcp_check "$SSH_SERVER" 58022; then
    read -r -p "SSH 端口（推荐 58022，可达✅）Y/n: " yn
    [[ "$yn" =~ ^[Nn]$ ]] && read -rp "请输入端口: " SSH_PORT || SSH_PORT=58022
  elif tcp_check "$SSH_SERVER" 22; then
    read -r -p "SSH 端口（检测 22 可达✅）Y/n: " yn
    [[ "$yn" =~ ^[Nn]$ ]] && read -rp "请输入端口: " SSH_PORT || SSH_PORT=22
  else
    read -rp "SSH 端口（未探测到可达端口，默认 $SSH_PORT）: " tmp
    [[ -n "$tmp" ]] && SSH_PORT="$tmp"
  fi

  # 用户
  read -r -p "SSH 用户（默认 $SSH_USER）Y/n: " yn
  [[ "$yn" =~ ^[Nn]$ ]] && read -rp "请输入用户名: " SSH_USER

  # 私钥
  if [[ -n "$SSH_KEY" ]]; then
    local keyname; keyname=$(basename "$SSH_KEY")
    read -r -p "私钥路径（检测到 $keyname ✅）Y/n: " yn
    [[ "$yn" =~ ^[Nn]$ ]] && read -rp "请输入私钥路径: " SSH_KEY
  else
    read -rp "未检测到默认私钥，请输入路径: " SSH_KEY
  fi

  echo -e "${CYAN}验证密钥认证中...${RESET}"
  if test_key_auth "$SSH_KEY" "$SSH_USER" "$SSH_SERVER" "$SSH_PORT"; then
    ok "密钥认证成功 ✅"
    USE_BATCHMODE="yes"
  else
    warn "私钥认证失败 ❌"
    local go_pwd; go_pwd=$(prompt "是否尝试密码登录？(y/n): ")
    if [[ "$go_pwd" =~ ^[Yy]$ ]]; then
      if password_auth_probe "$SSH_KEY" "$SSH_USER" "$SSH_SERVER" "$SSH_PORT"; then
        ok "密码认证成功 ✅"
        local do_copy; do_copy=$(prompt "是否执行 ssh-copy-id 启用免密？(y/n): ")
        if [[ "$do_copy" =~ ^[Yy]$ ]]; then
          copy_id "${SSH_KEY}.pub" "$SSH_USER" "$SSH_SERVER" "$SSH_PORT"
          # 再测一次密钥
          if test_key_auth "$SSH_KEY" "$SSH_USER" "$SSH_SERVER" "$SSH_PORT"; then
            ok "免密登录已生效 ✅"
            USE_BATCHMODE="yes"
          else
            warn "免密仍未生效，将保持可交互密码模式"
            USE_BATCHMODE="no"
          fi
        else
          USE_BATCHMODE="no"
        fi
      else
        err "密码认证失败，保留当前配置但可能无法自动连接。"
        USE_BATCHMODE="no"
      fi
    else
      USE_BATCHMODE="no"
    fi
  fi

  CONF_FILE="${CONFIG_DIR}/${SOCKS_PORT}.conf"
  write_conf "$CONF_FILE"
}

# ---------- Lite 模式启动/停止 ----------
lite_start(){
  # 自动复用最近 conf
  if [[ -z "$CONF_FILE" || ! -f "$CONF_FILE" ]]; then
    local conf_guess
    conf_guess="$(ls -1t "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1 || true)"
    [[ -n "$conf_guess" ]] && CONF_FILE="$conf_guess"
  fi
  [[ -z "$CONF_FILE" || ! -f "$CONF_FILE" ]] && first_run_wizard
  source "$CONF_FILE"

  echo -e "${CYAN}🧠 将要启动 SSH 动态代理:${RESET}"
  [[ "$SOCKS_PORT" =~ ^[0-9]+$ ]] && (( SOCKS_PORT >= 1 && SOCKS_PORT <= 65535 )) || { err "SOCKS 端口无效"; return 1; }
  [[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( SSH_PORT >= 1 && SSH_PORT <= 65535 )) || { err "SSH 端口无效"; return 1; }
  [[ "$SSH_SERVER" =~ ^[a-zA-Z0-9.-]+$ && "$SSH_USER" =~ ^[a-zA-Z0-9_.-]+$ ]] || { err "服务器或用户名格式无效"; return 1; }
  mkdir -p "$LOG_DIR"
  local -a ssh_args=(ssh -N -D "$SOCKS_PORT" -i "$SSH_KEY")
  [[ "$USE_BATCHMODE" == "yes" ]] && ssh_args+=(-o BatchMode=yes)
  ssh_args+=(-o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes -p "$SSH_PORT" "${SSH_USER}@${SSH_SERVER}")
  printf 'ssh'; printf ' %q' "${ssh_args[@]:1}"; printf '\n'
  nohup "${ssh_args[@]}" >>"${LOG_DIR}/ssh-proxy-${SOCKS_PORT}.log" 2>&1 &
  local tunnel_pid=$!
  printf '%s\n' "$tunnel_pid" >"${LOG_DIR}/ssh-proxy-${SOCKS_PORT}.pid"
  sleep 2
  if curl_socks_probe "$SOCKS_PORT" || pgrep -f "ssh -N -D ${SOCKS_PORT}" >/dev/null; then
    ok "SSH 动态代理已启动 ✅"
  else
    kill "$tunnel_pid" >/dev/null 2>&1 || true
    rm -f "${LOG_DIR}/ssh-proxy-${SOCKS_PORT}.pid"
    err "启动失败，请检查认证/网络。"
  fi
}

lite_stop(){
  if [[ -z "$CONF_FILE" || ! -f "$CONF_FILE" ]]; then
    warn "未选择配置，无法安全定位要停止的代理"; return 1
  fi
  source "$CONF_FILE"
  if [[ "$SOCKS_PORT" =~ ^[0-9]+$ ]] && pgrep -f "ssh -N -D ${SOCKS_PORT}([[:space:]]|$)" >/dev/null; then
    pkill -f "ssh -N -D ${SOCKS_PORT}([[:space:]]|$)" && ok "已停止 SOCKS 端口 ${SOCKS_PORT} 的 SSH 动态代理"
  else
    warn "未检测到运行中的代理"
  fi
}

# ---------- Pro: systemd + watchdog（双层检测） ----------
install_systemd_units(){
  if (( EUID != 0 )); then err "安装 systemd 模板需要 root 权限"; return 1; fi
  mkdir -p "$CONFIG_DIR" "$LOG_DIR" "$SYSTEMD_DIR" "$(dirname "$WATCHDOG_BIN")"
  local ssh_bin; ssh_bin="$(command -v ssh)" || { err "未找到 ssh 客户端"; return 1; }
  local service_file="${SYSTEMD_DIR}/ssh-proxy@.service"
  local watchdog_service_file="${SYSTEMD_DIR}/ssh-proxy-watchdog@.service"
  local watchdog_timer_file="${SYSTEMD_DIR}/ssh-proxy-watchdog@.timer"
  local escaped
  sed_escape(){ printf '%s' "$1" | sed 's/[\\&|]/\\&/g'; }
  # @.service 模板
  cat >"$service_file" <<'SERVICE'
[Unit]
Description=SSH SOCKS Proxy (%i)
After=network-online.target
Wants=network-online.target

[Service]
EnvironmentFile=@CONFIG_DIR@/%i.conf
ExecStart=@SSH_BIN@ -N -D ${SOCKS_PORT} -i ${SSH_KEY} -o BatchMode=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o ExitOnForwardFailure=yes ${SSH_USER}@${SSH_SERVER} -p ${SSH_PORT}
Restart=always
RestartSec=5
StandardOutput=append:@LOG_DIR@/ssh-proxy-%i.log
StandardError=append:@LOG_DIR@/ssh-proxy-%i.err
ProtectSystem=full
ProtectHome=read-only
NoNewPrivileges=true
PrivateTmp=true
CapabilityBoundingSet=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
SERVICE
  for escaped in "CONFIG_DIR:$CONFIG_DIR" "SSH_BIN:$ssh_bin" "LOG_DIR:$LOG_DIR"; do
    local name="${escaped%%:*}" value="${escaped#*:}"; value="$(sed_escape "$value")"
    sed -i "s|@${name}@|${value}|g" "$service_file"
  done

  # watchdog 脚本（双层检测：进程 + 代理可用性）
  cat >"$WATCHDOG_BIN" <<'WD'
#!/bin/bash
PORT="$1"
LOG="@LOG_DIR@/watchdog-${PORT}.log"
[[ -z "$PORT" ]] && exit 0

ts(){ date '+%F %T'; }

ssh_alive=false
proxy_alive=false

# 第一层：ssh 进程是否存在
if pgrep -f "ssh -N -D ${PORT}" >/dev/null 2>&1; then
  ssh_alive=true
fi

# 第二层：SOCKS 代理是否可用
if curl -sS --max-time 6 -x "socks5h://127.0.0.1:${PORT}" http://httpbin.org/ip >/dev/null 2>&1; then
  proxy_alive=true
fi

if [[ "$ssh_alive" = false ]]; then
  echo "[$(ts)] ❌ SSH process missing. Restarting..." >>"$LOG"
  systemctl restart "ssh-proxy@${PORT}.service"
elif [[ "$proxy_alive" = false ]]; then
  echo "[$(ts)] ⚠️ Proxy process alive but unreachable. Restarting..." >>"$LOG"
  systemctl restart "ssh-proxy@${PORT}.service"
else
  echo "[$(ts)] ✅ SSH+SOCKS OK" >>"$LOG"
fi
WD
  local escaped_log; escaped_log="$(sed_escape "$LOG_DIR")"
  sed -i "s|@LOG_DIR@|${escaped_log}|g" "$WATCHDOG_BIN"
  chmod +x "$WATCHDOG_BIN"

  # watchdog @.service
  cat >"$watchdog_service_file" <<'WDSVC'
[Unit]
Description=SSH SOCKS Proxy Watchdog (%i)
After=ssh-proxy@%i.service

[Service]
Type=oneshot
ExecStart=@WATCHDOG_BIN@ %i
WDSVC
  local escaped_watchdog; escaped_watchdog="$(sed_escape "$WATCHDOG_BIN")"
  sed -i "s|@WATCHDOG_BIN@|${escaped_watchdog}|g" "$watchdog_service_file"

  # watchdog @.timer（60s）
  cat >"$watchdog_timer_file" <<'WDTIMER'
[Unit]
Description=Run Watchdog for SSH SOCKS Proxy (%i) every 60s

[Timer]
OnUnitActiveSec=60
Unit=ssh-proxy-watchdog@%i.service

[Install]
WantedBy=timers.target
WDTIMER

  systemctl daemon-reload
  ok "已安装 systemd 服务模板与 watchdog（双层检测版）"
}

pro_enable(){
  # 自动复用最近 conf
  if [[ -z "$CONF_FILE" || ! -f "$CONF_FILE" ]]; then
    local conf_guess
    conf_guess="$(ls -1t "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1 || true)"
    [[ -n "$conf_guess" ]] && CONF_FILE="$conf_guess"
  fi
  [[ -z "$CONF_FILE" || ! -f "$CONF_FILE" ]] && first_run_wizard
  source "$CONF_FILE"

  if ! has systemctl; then err "当前系统未提供 systemd，Pro 守护不可用；可继续使用 Lite 模式。"; return 1; fi
  if ! test_key_auth "$SSH_KEY" "$SSH_USER" "$SSH_SERVER" "$SSH_PORT"; then
    err "Pro 服务需要可用的密钥免密认证（BatchMode）；请先用 Lite 模式完成密钥认证。"; return 1
  fi
  local answer; answer="$(prompt "将写入 systemd 模板、启动 SSH 代理，并启用每分钟自动检查/故障重启的 watchdog。确认继续？(y/n): ")"
  [[ "$answer" =~ ^[Yy]$ ]] || { warn "已取消，未更改系统服务"; return 0; }
  install_systemd_units
  systemctl enable --now "ssh-proxy@${SOCKS_PORT}.service"
  systemctl enable --now "ssh-proxy-watchdog@${SOCKS_PORT}.timer"
  ok "Pro 守护已启用（服务与定时器已启动）"
}

pro_disable(){
  has systemctl || { warn "未检测到 systemd；没有服务状态需要更改。"; return 0; }
  local answer; answer="$(prompt "将停止并禁用所选配置的 Pro 服务和 watchdog。确认继续？(y/n): ")"
  [[ "$answer" =~ ^[Yy]$ ]] || { warn "已取消，未更改系统服务"; return 0; }
  # 尝试从现有 conf 推断端口
  local conf="${CONF_FILE:-}"
  [[ -f "$conf" ]] || conf="$(ls -1 "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1)"
  if [[ -n "$conf" ]]; then
    source "$conf"
    systemctl disable --now "ssh-proxy-watchdog@${SOCKS_PORT}.timer" 2>/dev/null || true
    systemctl disable --now "ssh-proxy@${SOCKS_PORT}.service" 2>/dev/null || true
  fi
  ok "已停止并禁用 Pro 守护（如存在）。"
}

pro_status(){
  if ! has systemctl; then warn "当前系统未检测到 systemd；Pro 状态不可用。"; return 0; fi
  local conf="$(ls -1 "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1)"
  [[ -n "$conf" ]] && source "$conf"
  show_banner "${conf:-/dev/null}"
  [[ -n "$SOCKS_PORT" ]] && {
    systemctl status "ssh-proxy@${SOCKS_PORT}.service" --no-pager 2>/dev/null | sed -n '1,20p'
    echo "------------------------------------------------------------------"
    systemctl status "ssh-proxy-watchdog@${SOCKS_PORT}.timer" --no-pager 2>/dev/null | sed -n '1,20p'
  }
}

# ---------- 菜单（Lite） ----------
lite_menu(){
  while true; do
    clear
    local conf_guess
    conf_guess="$(ls -1 "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1 || true)"
    [[ -n "$conf_guess" ]] && CONF_FILE="$conf_guess"
    show_banner "${CONF_FILE:-/dev/null}"
    echo "[1] 启动 SSH 动态代理"
    echo "[2] 停止 SSH 动态代理"
    echo "[3] 当前会话取消代理变量"
    echo "[4] 检查状态 / 交互式自愈"
    echo "[5] 检查/安装 缺失依赖"
    echo "[6] 升级关键组件"
    echo "[7] 退出"
    echo "======================================================================"
    read -rp "请输入选项 [1-7]: " op
    case "$op" in
      1) ensure_deps; lite_start ;;
      2) lite_stop ;;
      3) unset http_proxy https_proxy; ok "已取消当前会话代理变量" ;;
      4) check_repair ;;
      5) ensure_deps ;;
      6) local answer; answer="$(prompt "升级 SSH/curl 会更改系统软件包。确认继续？(y/n): ")"
         if [[ "$answer" =~ ^[Yy]$ ]]; then
         if has dnf; then dnf upgrade openssh-clients curl || true
         elif has yum; then yum update openssh-clients curl || true
         elif has apt; then apt update && apt install --only-upgrade openssh-client curl || true
         elif has zypper; then zypper update openssh curl || true
         elif has pacman; then pacman -Syu openssh curl || true
         elif has apk; then apk upgrade openssh-client curl || true
         fi
         ok "升级操作完成（如有可用）。"; else warn "已取消升级"; fi ;;
      7) exit 0 ;;
      *) warn "无效选项" ;;
    esac
    read -rp "按回车返回主菜单..." _
  done
}

# ---------- 菜单（Pro） ----------
pro_menu(){
  while true; do
    clear
    local conf_guess
    conf_guess="$(ls -1 "$CONFIG_DIR"/*.conf 2>/dev/null | head -n1 || true)"
    [[ -n "$conf_guess" ]] && CONF_FILE="$conf_guess"
    show_banner "${CONF_FILE:-/dev/null}"
    echo "[1] 一键启用 Pro 守护（安装模板 + 启动服务 + 定时器）"
    echo "[2] 停用 Pro 守护（服务与定时器）"
    echo "[3] 查看 Pro 状态"
    echo "[4] 检查状态 / 交互式自愈"
    echo "[5] 进入 Lite 菜单（前/后台运行）"
    echo "[6] 检查/安装 缺失依赖"
    echo "[7] 退出"
    echo "======================================================================"
    read -rp "请输入选项 [1-7]: " op
    case "$op" in
      1) ensure_deps; pro_enable ;;
      2) pro_disable ;;
      3) pro_status; read -rp "按回车继续..." _ ;;
      4) check_repair; read -rp "按回车继续..." _ ;;
      5) lite_menu ;;
      6) ensure_deps ;;
      7) exit 0 ;;
      *) warn "无效选项" ;;
    esac
  done
}

# ---------- 启动入口 ----------
ensure_deps
clear
echo "======================================================================"
echo " 🧠 请选择运行模式："
  echo " [1] Lite 模式 —— 交互式菜单与前/后台 SSH 动态代理"
echo " [2] Pro  模式 —— systemd/watchdog（60s 双层守护）"
echo "======================================================================"
read -rp "请输入选项 [1-2]（回车=1 默认 Lite）: " MODE
[[ -z "$MODE" ]] && MODE=1

case "$MODE" in
  1) lite_menu ;;
  2) pro_menu ;;
  *) lite_menu ;;
esac

