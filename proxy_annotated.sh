#!/bin/bash
# =====================================================================
# proxy_annotated.sh
# Version: Annotated v1.0 (Based on v4 Original)
# (c) 2025 Zhejiang Newface Digital Technology Co., Ltd. All rights reserved.
#
# Annotated Edition / 注释版（中英双语注释）
# - This file is the annotated edition of your original proxy.sh.
# - 保留原有逻辑和命令，仅加入详细中英双语注释与索引编号。
#
# [Index / 索引]
# 01. Style Definitions / 样式定义
# 02. Defaults / 默认建议
# 03. Basic Tools / 基础工具
# 04. Dependency Checks / 依赖检测与升级
# 05. Port & Process Checks / 端口与进程检测
# 06. Status Extraction / 状态提取与 Banner
# 07. Profile Write/Clean / 代理变量写入/清理
# 08. Stop Proxy / 停止代理
# 09. Start Proxy / 启动代理
# 10. Verify via curl / 通过 curl 验证
# 11. Unset Proxy Vars / 取消代理变量
# 12. Main Menu / 主菜单
# =====================================================================

# ==== [01] Style Definitions / 样式定义 ====
# Color / 颜色变量：用于在终端输出时提高可读性（运行时有效）
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
ok(){ echo -e "${GREEN}✔ $*${NC}"; }       # success message / 成功信息
warn(){ echo -e "${YELLOW}⚠ $*${NC}"; }     # warning message / 警告信息
err(){ echo -e "${RED}✘ $*${NC}" >&2; }     # error message / 错误信息
say(){ echo -e "${CYAN}🧠 $*${NC}"; }       # info message / 信息

# ==== [02] Defaults / 默认建议 ====
# >> Variable: DEFAULT_IP / 默认目标服务器
DEFAULT_IP="10.23.116.58"
# >> Variable: DEFAULT_PORT / 默认远程 SSH 端口优先尝试
DEFAULT_PORT=58022
# >> Variable: DEFAULT_SOCKS_PORT / 默认本地 SOCKS 端口
DEFAULT_SOCKS_PORT=1080
# >> Variable: SSH_USER / SSH 登录用户（可通过环境变量覆盖）
SSH_USER="${SSH_USER:-root}"
# >> Variable: SSH_KEY_PATH_DEFAULT / 默认密钥路径
SSH_KEY_PATH_DEFAULT="${HOME}/.ssh/id_rsa"
# >> Variable: DEPENDENCIES / 脚本依赖工具列表（仅检测/提示，不强制安装）
DEPENDENCIES=("ssh" "curl" "ss" "timeout" "grep" "awk")
# >> Variable: PROXY_PID_FILE / PID 文件，用于更精确的进程管理
PROXY_PID_FILE="/tmp/ssh_proxy.pid"
# >> Variable: PROXY_LOG / 日志文件，脚本会把启动信息写入
PROXY_LOG="/tmp/ssh_proxy.log"
# >> Variable: PROFILE_SNIPPET / 可选持久化代理变量的 profile 文件路径（root 写入）
PROFILE_SNIPPET="/etc/profile.d/ssh_proxy.sh"

# ==== [03] Basic Tools / 基础工具 ====
# [Function-01] check_cmd
# Purpose: Check if a command exists in PATH.
# 用途：检测命令是否可用（返回 0 则存在）
check_cmd(){ command -v "$1" >/dev/null 2>&1; }

# [Function-02] pm_detect
# Purpose: Detect package manager (yum/dnf/apt). Return string.
# 用途：根据系统返回合适的包管理器（仅用于提示或用户确认时执行）
pm_detect(){
  if   check_cmd yum; then echo yum
  elif check_cmd dnf; then echo dnf
  elif check_cmd apt; then echo apt
  else echo none; fi
}

# [Function-03] os_name
# Purpose: Read /etc/os-release to produce pretty OS name.
# 用途：用于 Banner 中显示系统信息（仅读取，不修改系统）
os_name(){ . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown}"; }

# ==== [04] Dependency Checks / 依赖检测与升级 ====
# [Function-04] deps_report
# Purpose: Report which dependencies exist, list missing ones, and optionally install them.
# 用途：交互式地提示（非自动）安装缺失依赖；遵循“检测→提示→用户决定”原则
deps_report(){
  echo "======================================================================"
  echo -e "🧠 ${BOLD}环境自检报告 / Environment Self-check${NC}"
  echo "操作系统: $(os_name)"
  echo "将用到的工具：ssh / curl / ss / timeout / grep / awk"
  echo "======================================================================"
  local missing=()
  for c in "${DEPENDENCIES[@]}"; do
    if check_cmd "$c"; then
      ok "依赖已就绪：$c"     # present
    else
      missing+=("$c")
      warn "缺少：$c"          # missing
    fi
  done
  echo
  if ((${#missing[@]})); then
    say "我将要安装缺失组件：${YELLOW}${missing[*]}${NC}"
    # Note: This section asks user and then installs via detected package manager.
    # 注意：此处仅在用户明确同意时才会执行安装（不会自动执行）
    read -p "是否安装？(Y/n): " a
    if [[ ! "$a" =~ ^[nN]$ ]]; then
      case "$(pm_detect)" in
        yum)  yum install -y "${missing[@]}" ;;
        dnf)  dnf install -y "${missing[@]}" ;;
        apt)  apt update && apt install -y "${missing[@]}" ;;
        *)    err "未检测到包管理器，请手动安装：${missing[*]}";;
      esac
    else
      warn "已跳过安装，部分功能可能不可用。"
    fi
  else
    ok "依赖完整。"
  fi
}

# [Function-05] deps_upgrade
# Purpose: Optionally upgrade the listed dependency packages.
# 用途：在用户确认后通过系统包管理器升级这些工具（交互式）
deps_upgrade(){
  say "我将要升级关键组件：${DEPENDENCIES[*]}"
  read -p "是否继续？(Y/n): " a
  [[ "$a" =~ ^[nN]$ ]] && { warn "已取消升级。"; return; }
  case "$(pm_detect)" in
    yum) yum update -y "${DEPENDENCIES[@]}" ;;
    dnf) dnf upgrade -y "${DEPENDENCIES[@]}" ;;
    apt) apt update && apt install --only-upgrade -y "${DEPENDENCIES[@]}" ;;
    *)   err "未检测到包管理器，无法升级。";;
  esac
  ok "升级完成。"
}

# ==== [05] Port & Process Checks / 端口与进程检测 ====
# [Function-06] check_local_port
# Purpose: Check if a TCP/UDP local port is listening.
# 用途：用于判断本地 SOCKS 端口是否被占用，返回 0 表示可用。
check_local_port(){ ss -tuln 2>/dev/null | grep -q ":$1 " && return 1 || return 0; }

# [Function-07] tcp_check
# Purpose: Quick TCP probe using bash /dev/tcp (wrapped with timeout)
# 用途：用于判断远端主机端口是否对本机可达（2 秒超时）
tcp_check(){
  timeout 2 bash -c "cat < /dev/null > /dev/tcp/$1/$2" 2>/dev/null
}

# [Function-08] check_remote_port
# Purpose: Wrapper for tcp_check returning boolean.
check_remote_port(){ tcp_check "$1" "$2"; [[ $? -eq 0 ]]; }

# ==== [06] Status Extraction / 状态提取与 Banner ====
# [Function-09] proxy_running
# Purpose: Determine if the proxy (ssh -N -D ...) is running.
# Method: Check PID file first, then pgrep fallback.
proxy_running(){
  local pid
  if [[ -f "$PROXY_PID_FILE" ]]; then
    pid="$(cat "$PROXY_PID_FILE" 2>/dev/null)"
    [[ -n "$pid" && -d "/proc/$pid" ]] && return 0
  fi
  pgrep -f "ssh -N -D " >/dev/null 2>&1 && return 0
  return 1
}

# [Function-10] current_proxy_info
# Purpose: Extract current proxy info as "server|port|socks|pid"
# Note: Attempts to parse PID file and log to recover server/port; falls back to parsing ps output.
current_proxy_info(){
  local pid server port socks
  if [[ -f "$PROXY_PID_FILE" ]]; then
    pid="$(cat "$PROXY_PID_FILE" 2>/dev/null)"
    if [[ -n "$pid" && -d "/proc/$pid" ]]; then
      # parse -D value from process args (look for token after -D)
      socks="$(ps -o args= -p "$pid" | awk '{for(i=1;i<=NF;i++){if($i=="-D"){print $(i+1)}}}' | awk -F: '{print $2}')"
      # parse cached server/port from first line of log if present: "SERVER=IP PORT=PORT USER=USER"
      if [[ -f "$PROXY_LOG" ]]; then
        read server port < <(head -n1 "$PROXY_LOG" 2>/dev/null | awk '{print $1,$2}' | sed 's/SERVER=//;s/PORT=//')
      fi
      echo "${server:-?}|${port:-?}|${socks:-$DEFAULT_SOCKS_PORT}|${pid}"
      return
    fi
  fi
  pid="$(pgrep -f "ssh -N -D " | head -n1)"
  if [[ -n "$pid" ]]; then
    socks="$(ps -o args= -p "$pid" | awk '{for(i=1;i<=NF;i++){if($i=="-D"){print $(i+1)}}}' | awk -F: '{print $2}')"
    echo "?|?|${socks:-$DEFAULT_SOCKS_PORT}|${pid}"
    return
  fi
  echo "|||"
}

# [Function-11] show_banner
# Purpose: Print top banner with status, server, port, socks, and OS information.
# Note: Banner displays "running" in green or "not connected" in yellow.
show_banner(){
  local status emoji server port socks pid
  IFS='|' read server port socks pid <<<"$(current_proxy_info)"
  if proxy_running; then
    emoji="🌐 运行中"; status="${GREEN}${emoji}${NC}"
  else
    emoji="⚡ 未连接"; status="${YELLOW}${emoji}${NC}"
  fi
  clear
  echo "======================================================================"
  echo -e "  ${BOLD}🧠 智能 SSH 动态代理与系统环境助手：${status}${NC}"
  echo -e "  服务器：${server:-—}\t端口：${port:-—}\tSOCKS：${socks:-—}"
  echo "======================================================================"
  echo "操作系统: $(os_name)"
}
# ==== [07] Profile Write / Clean ====
# [Function-12] write_profile_on / write_profile_off
# Purpose: Persist or remove proxy variables in /etc/profile.d for new shells.
write_profile_on(){
  [[ $EUID -ne 0 ]] && { warn "需要 root 才能写入 ${PROFILE_SNIPPET}"; return; }
  local sp="$1"
  say "我将要把代理变量写入 ${PROFILE_SNIPPET}（所有新 shell 生效）"
  cat >"$PROFILE_SNIPPET" <<EOF_INNER
# Generated by smart-ssh-proxy.sh
export http_proxy="socks5h://127.0.0.1:${sp}"
export https_proxy="socks5h://127.0.0.1:${sp}"
EOF_INNER
  ok "写入完成。新开终端将自动生效。"
}
write_profile_off(){
  [[ $EUID -ne 0 ]] && { warn "需要 root 才能清理 ${PROFILE_SNIPPET}"; return; }
  [[ -f "$PROFILE_SNIPPET" ]] && rm -f "$PROFILE_SNIPPET" && ok "已移除 ${PROFILE_SNIPPET}" || warn "未发现 ${PROFILE_SNIPPET}"
}

# ==== [08] Stop Proxy ====
# [Function-13] stop_proxy
# Purpose: Stop running ssh -N -D processes.
stop_proxy(){
  say "我将要检测并停止正在运行的 SSH 动态代理…"
  if [[ -f "$PROXY_PID_FILE" ]]; then
    local pid="$(cat "$PROXY_PID_FILE" 2>/dev/null)"
    if [[ -n "$pid" && -d "/proc/$pid" ]]; then
      read -p "检测到代理进程 (PID=$pid)，是否停止？(Y/n): " a
      if [[ ! "$a" =~ ^[nN]$ ]]; then
        kill "$pid" && ok "已停止 PID=$pid" || warn "结束 PID=$pid 失败"
        rm -f "$PROXY_PID_FILE"
      else
        warn "已取消停止。"; return
      fi
    else rm -f "$PROXY_PID_FILE"; fi
  fi
  local pids="$(pgrep -f "ssh -N -D " | xargs -r echo)"
  if [[ -n "$pids" ]]; then
    read -p "发现可能的代理进程(PIDs: $pids)，全部停止？(Y/n): " a
    [[ ! "$a" =~ ^[nN]$ ]] && kill $pids && ok "已停止：$pids" || warn "已取消。"
  else warn "未检测到运行中的代理。"; fi
}

# ==== [09] Start Proxy ====
# [Function-14] start_proxy
# Purpose: Handle interactive start of SSH dynamic proxy.
start_proxy(){
  say "我将要进行环境/依赖检查…"; deps_report; echo
  read -p "请输入服务器IP（默认 ${DEFAULT_IP}）: " SERVER_IP
  SERVER_IP="${SERVER_IP:-$DEFAULT_IP}"
  local key_opt=""
  if [[ -f "$SSH_KEY_PATH_DEFAULT" ]]; then
    read -p "检测到默认密钥 ${SSH_KEY_PATH_DEFAULT}，是否使用？(Y/n): " k
    if [[ ! "$k" =~ ^[nN]$ ]]; then key_opt="-i ${SSH_KEY_PATH_DEFAULT}"; fi
  else
    read -p "是否指定自定义私钥路径？(y/N): " k2
    if [[ "$k2" =~ ^[yY]$ ]]; then
      read -p "请输入密钥完整路径: " keyp
      [[ -f "$keyp" ]] && key_opt="-i ${keyp}" || warn "未找到该路径，将改用口令认证。"
    fi
  fi
  say "我将要检测远端 SSH 端口 (优先 58022 → 22)…"
  local DETECTED_PORT
  if check_remote_port "$SERVER_IP" 58022; then DETECTED_PORT=58022; ok "检测到 58022 可达。"
  elif check_remote_port "$SERVER_IP" 22; then DETECTED_PORT=22; ok "检测到 22 可达。"
  else
    warn "未检测到可达端口。"; read -p "请输入 SSH 端口（默认 ${DEFAULT_PORT}）: " DETECTED_PORT
    DETECTED_PORT="${DETECTED_PORT:-$DEFAULT_PORT}"
  fi
  read -p "是否使用端口 ${DETECTED_PORT}？(Y/n): " ans
  [[ "$ans" =~ ^[nN]$ ]] && read -p "请输入自定义端口: " DETECTED_PORT
  local SOCKS_PORT="$DEFAULT_SOCKS_PORT"
  if ! check_local_port "$SOCKS_PORT"; then
    warn "本地端口 $SOCKS_PORT 已占用，尝试自动寻找空闲端口…"
    for p in {1081..1100}; do if check_local_port "$p"; then SOCKS_PORT="$p"; ok "改用 $SOCKS_PORT"; break; fi; done
  fi
  if proxy_running; then
    say "检测到已有运行中的代理，将尝试复用或重启。"
    IFS='|' read _ _ exist_socks _ <<<"$(current_proxy_info)"
    if [[ -n "$exist_socks" ]]; then
      read -p "继续使用已运行的 SOCKS 端口 ${exist_socks}？(Y/n): " r
      if [[ ! "$r" =~ ^[nN]$ ]]; then
        export http_proxy="socks5h://127.0.0.1:${exist_socks}"
        export https_proxy="socks5h://127.0.0.1:${exist_socks}"
        ok "已复用现有代理：127.0.0.1:${exist_socks}"
        verify_via_curl "${exist_socks}"; return
      else stop_proxy; fi
    fi
  fi
  local SSH_CMD="ssh -N -D ${SOCKS_PORT} ${key_opt} ${SSH_USER}@${SERVER_IP} -p ${DETECTED_PORT}"
  echo "SERVER=${SERVER_IP} PORT=${DETECTED_PORT} USER=${SSH_USER}" >"$PROXY_LOG"
  say "我将要启动 SSH 动态代理隧道…"
  nohup bash -c "$SSH_CMD" >>"$PROXY_LOG" 2>&1 & echo $! > "$PROXY_PID_FILE"; sleep 1
  if proxy_running; then
    ok "代理已启动：SOCKS 127.0.0.1:${SOCKS_PORT}（PID=$(cat "$PROXY_PID_FILE")）"
    export http_proxy="socks5h://127.0.0.1:${SOCKS_PORT}"
    export https_proxy="socks5h://127.0.0.1:${SOCKS_PORT}"
    say "我将要验证代理连通性（ipinfo.io）…"; verify_via_curl "${SOCKS_PORT}"
    read -p "是否将代理变量写入 ${PROFILE_SNIPPET} 供新终端自动生效？(y/N): " w
    [[ "$w" =~ ^[yY]$ ]] && write_profile_on "${SOCKS_PORT}"
  else err "SSH 隧道建立失败，请检查认证/网络。"; rm -f "$PROXY_PID_FILE"; fi
}

# ==== [10] Verify via curl ====
verify_via_curl(){
  local sp="$1"
  curl -s -x "socks5h://127.0.0.1:${sp}" https://ipinfo.io || warn "curl 验证失败。"; echo
}

# ==== [11] Unset Proxy Vars ====
unset_proxy_vars(){
  say "我将要在当前会话取消代理变量（不影响已写入的 profile 文件）"
  unset http_proxy https_proxy; ok "当前会话已取消代理变量。"
  read -p "是否同时移除 ${PROFILE_SNIPPET}（需要root）？(y/N): " c
  [[ "$c" =~ ^[yY]$ ]] && write_profile_off
}

# ==== [12] Main Menu ====
main_menu(){
  while true; do
    show_banner; echo
    echo "[1] 启动 SSH 动态代理"
    echo "[2] 停止 SSH 动态代理"
    echo "[3] 检查/安装 缺失依赖"
    echo "[4] 升级 关键组件"
    echo "[5] 当前会话取消代理变量"
    echo "[6] 退出"
    echo "======================================================================"
    read -p "请输入选项 [1-6]: " c
    case "$c" in
      1) start_proxy ;;
      2) stop_proxy ;;
      3) deps_report ;;
      4) deps_upgrade ;;
      5) unset_proxy_vars ;;
      6) echo "👋 再见！"; exit 0 ;;
      *) warn "无效选项，请重新输入。" ;;
    esac
    read -p "按回车键返回主菜单..." _
  done
}

# ==== [Entry] Script Entry Point ====
deps_report
main_menu

