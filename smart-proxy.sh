#!/usr/bin/env bash
# smart-proxy-manager.sh
# 智能代理管理器（系统级配置版，支持 /etc/proxy 共享配置）
# ------------------------------------------------------------
# 使用：
#   source ./smart-proxy.sh   # 修改当前 shell 的代理环境变量
#   bash ./smart-proxy.sh    # 仅在子 shell 中管理/检查
# ------------------------------------------------------------

# Avoid changing shell options or IFS when this file is sourced.

# ---------- 基础参数 ----------
CONF_DIR="/etc/proxy"
CONF_FILE="${CONF_DIR}/smart-proxy.conf"
USER_FALLBACK_CONF="$HOME/.smart-proxy.conf"
# USER_FALLBACK_CONF="$HOME/.smart-proxy.conf"
PROBE_URL_DEFAULT="https://www.google.com"
PROBE_TIMEOUT_DEFAULT=3

# 默认 SOCKS5 与 HTTP 转换器配置
: "${SMART_PROXY_SOCKS_HOST:=127.0.0.1}"
: "${SMART_PROXY_SOCKS_PORT:=10808}"
: "${SMART_PROXY_SOCKS_SCHEMA:=socks5}"
: "${SMART_PROXY_HTTP_HOST:=127.0.0.1}"
: "${SMART_PROXY_HTTP_PORT:=8118}"
: "${SMART_PROXY_PROBE_URL:=$PROBE_URL_DEFAULT}"
: "${SMART_PROXY_TIMEOUT:=$PROBE_TIMEOUT_DEFAULT}"
: "${SMART_PROXY_ENABLED:=0}"

# ---------- 基础检测 ----------
_has() { command -v "$1" >/dev/null 2>&1; }
HAS_NC=$(_has nc && echo 1 || echo 0)
HAS_CURL=$(_has curl && echo 1 || echo 0)
HAS_SS=$(_has ss && echo 1 || echo 0)
HAS_LSOF=$(_has lsof && echo 1 || echo 0)

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
err() { printf '[%s] ERROR: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }

# ---------- 权限准备 ----------
ensure_conf_dir() {
  if [ ! -d "$CONF_DIR" ]; then
    if _has sudo; then
      sudo mkdir -p "$CONF_DIR"
      sudo chmod 755 "$CONF_DIR"
    else
      mkdir -p "$CONF_DIR" || {
        err "无法创建 $CONF_DIR ，使用用户级配置。"
        CONF_FILE="$USER_FALLBACK_CONF"
        mkdir -p "$(dirname "$USER_FALLBACK_CONF")"
      }
    fi
  fi
}

# ---------- 网络检测 ----------
_direct_probe() {
  if [ "$HAS_CURL" = "1" ]; then
    curl -sS --max-time "$SMART_PROXY_TIMEOUT" -I "$SMART_PROXY_PROBE_URL" >/dev/null 2>&1 && return 0 || return 1
  fi
  host=$(echo "$SMART_PROXY_PROBE_URL" | awk -F/ '{print $3}')
  ping -c1 -W "$SMART_PROXY_TIMEOUT" "$host" >/dev/null 2>&1 && return 0 || return 1
}

_check_port() {
  local h="$1" p="$2"
  if [ "$HAS_NC" = "1" ]; then
    nc -z -w 2 "$h" "$p" >/dev/null 2>&1 && return 0 || return 1
  else
    (echo > /dev/tcp/"$h"/"$p") >/dev/null 2>&1 && return 0 || return 1
  fi
}

# ---------- 配置文件管理 ----------
save_config() {
  ensure_conf_dir
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/smart-proxy.XXXXXX")" || { err "无法创建临时配置文件"; return 1; }
  {
    echo "# smart-proxy config generated on $(date -Iseconds)"
    echo "SMART_PROXY_SOCKS_SCHEMA='${SMART_PROXY_SOCKS_SCHEMA}'"
    echo "SMART_PROXY_SOCKS_HOST='${SMART_PROXY_SOCKS_HOST}'"
    echo "SMART_PROXY_SOCKS_PORT='${SMART_PROXY_SOCKS_PORT}'"
    echo "SMART_PROXY_HTTP_HOST='${SMART_PROXY_HTTP_HOST}'"
    echo "SMART_PROXY_HTTP_PORT='${SMART_PROXY_HTTP_PORT}'"
    echo "SMART_PROXY_PROBE_URL='${SMART_PROXY_PROBE_URL}'"
    echo "SMART_PROXY_TIMEOUT='${SMART_PROXY_TIMEOUT}'"
    echo "SMART_PROXY_ENABLED='${SMART_PROXY_ENABLED}'"
  } > "$tmp"

  if [ -w "$(dirname "$CONF_FILE")" ]; then
    mv "$tmp" "$CONF_FILE" && chmod 644 "$CONF_FILE" || { rm -f "$tmp"; err "保存配置失败"; return 1; }
  elif _has sudo; then
    sudo install -m 644 "$tmp" "$CONF_FILE" || { rm -f "$tmp"; err "sudo 保存配置失败"; return 1; }
    rm -f "$tmp"
  else
    rm -f "$tmp"
    err "无权写入 $CONF_FILE；请使用用户级配置"
    CONF_FILE="$USER_FALLBACK_CONF"
    mkdir -p "$(dirname "$CONF_FILE")" || return 1
    printf '%s\n' "SMART_PROXY_SOCKS_SCHEMA='$SMART_PROXY_SOCKS_SCHEMA'" "SMART_PROXY_SOCKS_HOST='$SMART_PROXY_SOCKS_HOST'" "SMART_PROXY_SOCKS_PORT='$SMART_PROXY_SOCKS_PORT'" "SMART_PROXY_HTTP_HOST='$SMART_PROXY_HTTP_HOST'" "SMART_PROXY_HTTP_PORT='$SMART_PROXY_HTTP_PORT'" "SMART_PROXY_PROBE_URL='$SMART_PROXY_PROBE_URL'" "SMART_PROXY_TIMEOUT='$SMART_PROXY_TIMEOUT'" "SMART_PROXY_ENABLED='$SMART_PROXY_ENABLED'" > "$CONF_FILE" || return 1
  fi
  log "配置已保存：$CONF_FILE"
}

load_config() {
  if [ -f "$CONF_FILE" ]; then
    source "$CONF_FILE"
    log "已加载系统配置：$CONF_FILE"
    return 0
  elif [ -f "$USER_FALLBACK_CONF" ]; then
    source "$USER_FALLBACK_CONF"
    CONF_FILE="$USER_FALLBACK_CONF"
    log "加载用户级配置：$CONF_FILE"
    return 0
  fi
  return 1
}

clear_config() {
  unset http_proxy https_proxy all_proxy
  if [ -f "$CONF_FILE" ]; then
    if _has sudo && [ ! -w "$CONF_FILE" ]; then
      sudo rm -f "$CONF_FILE"
    else
      rm -f "$CONF_FILE"
    fi
    log "已删除配置文件：$CONF_FILE"
  else
    log "未发现配置文件"
  fi
}

# ---------- 代理启停 ----------
_enable_proxy_env() {
  if ! _check_port "$SMART_PROXY_SOCKS_HOST" "$SMART_PROXY_SOCKS_PORT"; then
    err "SOCKS5 端口不可达，保留当前代理环境不变"
    return 1
  fi
  local socks_url="${SMART_PROXY_SOCKS_SCHEMA}://${SMART_PROXY_SOCKS_HOST}:${SMART_PROXY_SOCKS_PORT}"
  local http_url="http://${SMART_PROXY_HTTP_HOST}:${SMART_PROXY_HTTP_PORT}"
  export all_proxy="$socks_url"

  if _check_port "$SMART_PROXY_HTTP_HOST" "$SMART_PROXY_HTTP_PORT"; then
    export http_proxy="$http_url"
    export https_proxy="$http_url"
    log "代理已启用: ALL=$socks_url HTTP=$http_url"
  else
    unset http_proxy https_proxy
    log "代理已启用: ALL=$socks_url (HTTP 转换器未检测到)"
  fi
}

_disable_proxy_env() {
  unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
  log "代理环境变量已清除"
}

_env_matches_intent() {
  local wanted_all wanted_http
  if [ "$SMART_PROXY_ENABLED" != "1" ]; then
    [ -z "${all_proxy:-}${http_proxy:-}${https_proxy:-}" ]
    return
  fi
  wanted_all="${SMART_PROXY_SOCKS_SCHEMA}://${SMART_PROXY_SOCKS_HOST}:${SMART_PROXY_SOCKS_PORT}"
  [ "${all_proxy:-}" = "$wanted_all" ] || return 1
  if _check_port "$SMART_PROXY_HTTP_HOST" "$SMART_PROXY_HTTP_PORT"; then
    wanted_http="http://${SMART_PROXY_HTTP_HOST}:${SMART_PROXY_HTTP_PORT}"
    [ "${http_proxy:-}" = "$wanted_http" ] && [ "${https_proxy:-}" = "$wanted_http" ]
  else
    [ -z "${http_proxy:-}${https_proxy:-}" ]
  fi
}

# ---------- 智能检测与配置 ----------
detect_and_build_config() {
  log "检测代理可用性..."
  local sock_ok=0 http_ok=0
  if _check_port "$SMART_PROXY_SOCKS_HOST" "$SMART_PROXY_SOCKS_PORT"; then
    sock_ok=1
    log "SOCKS5 可达：${SMART_PROXY_SOCKS_HOST}:${SMART_PROXY_SOCKS_PORT}"
  else
    log "SOCKS5 不可达：${SMART_PROXY_SOCKS_HOST}:${SMART_PROXY_SOCKS_PORT}"
  fi
  if _check_port "$SMART_PROXY_HTTP_HOST" "$SMART_PROXY_HTTP_PORT"; then
    http_ok=1
    log "HTTP 转换器可达：${SMART_PROXY_HTTP_HOST}:${SMART_PROXY_HTTP_PORT}"
  else
    log "HTTP 转换器未响应：${SMART_PROXY_HTTP_HOST}:${SMART_PROXY_HTTP_PORT}"
  fi
  save_config
  return 0
}

auto_mode() {
  if load_config; then
    if _check_port "$SMART_PROXY_SOCKS_HOST" "$SMART_PROXY_SOCKS_PORT"; then
      log "配置有效，SOCKS5 可达"
    else
      log "已保存配置失效，重新检测..."
      detect_and_build_config
    fi
  else
    log "首次运行，生成新配置..."
    detect_and_build_config
  fi
}

# ---------- 诊断 ----------
diagnose_ports() {
  log "=== 代理端口诊断 ==="
  log "直接访问测试: $SMART_PROXY_PROBE_URL"
  if _direct_probe; then log "→ 直连正常"; else log "→ 直连失败"; fi
  log "检测 SOCKS5：${SMART_PROXY_SOCKS_HOST}:${SMART_PROXY_SOCKS_PORT}"
  if _check_port "$SMART_PROXY_SOCKS_HOST" "$SMART_PROXY_SOCKS_PORT"; then log "→ SOCKS5 reachable"; else log "→ SOCKS5 unreachable"; fi
  log "检测 HTTP 转换器：${SMART_PROXY_HTTP_HOST}:${SMART_PROXY_HTTP_PORT}"
  if _check_port "$SMART_PROXY_HTTP_HOST" "$SMART_PROXY_HTTP_PORT"; then log "→ HTTP reachable"; else log "→ HTTP unreachable"; fi
  log "本机监听端口："
  if [ "$HAS_SS" = "1" ]; then ss -tulnp 2>/dev/null || true; fi
  log "===================="
}

# ---------- 命令处理 ----------
cmd_on()    { load_config || detect_and_build_config; _enable_proxy_env; }
cmd_off()   { _disable_proxy_env; }
cmd_status() {
  echo "---- smart-proxy status ----"
  echo "配置文件：$CONF_FILE"
  [ -f "$CONF_FILE" ] && head -n 20 "$CONF_FILE" || echo "(未生成)"
  echo
  echo "环境变量："
  echo "  all_proxy=${all_proxy:-<未设置>}"
  echo "  http_proxy=${http_proxy:-<未设置>}"
  echo "  https_proxy=${https_proxy:-<未设置>}"
  echo "预期启用状态：$SMART_PROXY_ENABLED"
  if _env_matches_intent; then echo "状态比较：当前 shell 环境变量与已保存意图一致"; else echo "状态比较：发现偏差（代理环境变量与已保存意图不一致）"; fi
  echo
  diagnose_ports
}
cmd_reset() { clear_config; SMART_PROXY_ENABLED=0; detect_and_build_config; save_config; }
cmd_detect_ports() { diagnose_ports; }

_ask_yes_no() {
  local prompt="$1" answer
  read -r -p "$prompt [y/N] " answer || return 1
  [[ "$answer" =~ ^([yY]|[yY][eE][sS])$ ]]
}

_valid_config_values() {
  local url_re='^https?://[A-Za-z0-9._:/?&=%#@+-]+$'
  [[ "$SMART_PROXY_SOCKS_SCHEMA" =~ ^socks5h?$ ]] &&
    [[ "$SMART_PROXY_SOCKS_HOST" =~ ^[A-Za-z0-9._:-]+$ ]] &&
    [[ "$SMART_PROXY_HTTP_HOST" =~ ^[A-Za-z0-9._:-]+$ ]] &&
    [[ "$SMART_PROXY_SOCKS_PORT" =~ ^[0-9]{1,5}$ ]] && (( SMART_PROXY_SOCKS_PORT >= 1 && SMART_PROXY_SOCKS_PORT <= 65535 )) &&
    [[ "$SMART_PROXY_HTTP_PORT" =~ ^[0-9]{1,5}$ ]] && (( SMART_PROXY_HTTP_PORT >= 1 && SMART_PROXY_HTTP_PORT <= 65535 )) &&
    [[ "$SMART_PROXY_TIMEOUT" =~ ^[0-9]{1,3}$ ]] && (( SMART_PROXY_TIMEOUT >= 1 && SMART_PROXY_TIMEOUT <= 300 )) &&
    [[ "$SMART_PROXY_PROBE_URL" =~ $url_re ]]
}

_enable_and_save() {
  local prior_enabled
  load_config || true
  prior_enabled="$SMART_PROXY_ENABLED"
  if ! _check_port "$SMART_PROXY_SOCKS_HOST" "$SMART_PROXY_SOCKS_PORT"; then
    err "SOCKS5 端口不可达，未更改代理环境或保存配置"
    return 1
  fi
  SMART_PROXY_ENABLED=1
  save_config || { SMART_PROXY_ENABLED="$prior_enabled"; return 1; }
  _enable_proxy_env || { SMART_PROXY_ENABLED="$prior_enabled"; save_config || err '代理启用失败，配置状态回滚也失败'; return 1; }
}

_disable_and_save() {
  local prior_enabled="$SMART_PROXY_ENABLED"
  SMART_PROXY_ENABLED=0
  save_config || { SMART_PROXY_ENABLED="$prior_enabled"; return 1; }
  _disable_proxy_env
}

interactive_menu() {
  local choice
  load_config || true
  while :; do
    printf '\n=== Smart Proxy ===\n1) 查看状态/检测端口\n2) 检查并自愈（比较已保存意图）\n3) 启用代理\n4) 关闭代理\n5) 修改代理地址和检测目标\n6) 重置为默认配置\n0) 退出\n'
    read -r -p '请选择: ' choice || break
    case "$choice" in
      1) cmd_status ;;
      2)
        cmd_status
        if ! _env_matches_intent; then
          if [ "$SMART_PROXY_ENABLED" = "1" ]; then
            if ! _check_port "$SMART_PROXY_SOCKS_HOST" "$SMART_PROXY_SOCKS_PORT"; then
              echo 'SOCKS5 端口不可达，无法安全修复；当前代理变量保持不变。'
            elif _ask_yes_no '检测到偏差，按已保存配置修复当前 shell 环境变量？'; then _enable_proxy_env; fi
          else
            if _ask_yes_no '当前代理变量与已保存的关闭状态不一致，清除这些变量？'; then _disable_proxy_env; fi
          fi
          if _env_matches_intent; then echo '修复后验证通过。'; else echo '修复后仍有偏差，请检查端口和当前 shell。'; fi
        else echo '未发现可修复的环境变量偏差。'; fi
        ;;
      3) _enable_and_save ;;
      4) _disable_and_save ;;
      5)
        local value
        read -r -p "SOCKS 地址 [${SMART_PROXY_SOCKS_HOST}]: " value || continue; [ -n "$value" ] && SMART_PROXY_SOCKS_HOST="$value"
        read -r -p "SOCKS 端口 [${SMART_PROXY_SOCKS_PORT}]: " value || continue; [ -n "$value" ] && SMART_PROXY_SOCKS_PORT="$value"
        read -r -p "HTTP 地址 [${SMART_PROXY_HTTP_HOST}]: " value || continue; [ -n "$value" ] && SMART_PROXY_HTTP_HOST="$value"
        read -r -p "HTTP 端口 [${SMART_PROXY_HTTP_PORT}]: " value || continue; [ -n "$value" ] && SMART_PROXY_HTTP_PORT="$value"
        read -r -p "连通性检测 URL [${SMART_PROXY_PROBE_URL}]: " value || continue; [ -n "$value" ] && SMART_PROXY_PROBE_URL="$value"
        if ! _valid_config_values; then err '地址、协议、端口、超时或检测 URL 无效，取消保存'; continue; fi
        if _ask_yes_no '保存以上代理意图？'; then save_config; fi
        ;;
      6) if _ask_yes_no '确认将配置重置为默认值并关闭代理？'; then
          SMART_PROXY_SOCKS_SCHEMA=socks5 SMART_PROXY_SOCKS_HOST=127.0.0.1 SMART_PROXY_SOCKS_PORT=10808 SMART_PROXY_HTTP_HOST=127.0.0.1 SMART_PROXY_HTTP_PORT=8118 SMART_PROXY_PROBE_URL="$PROBE_URL_DEFAULT" SMART_PROXY_TIMEOUT="$PROBE_TIMEOUT_DEFAULT" SMART_PROXY_ENABLED=0
          _disable_proxy_env; save_config
        fi ;;
      0) break ;;
      *) echo '无效选项。' ;;
    esac
  done
}

# Source mode is required to persist environment-variable changes in the caller shell.
if [ "$#" -gt 0 ]; then echo '本脚本不接受操作参数，请不带参数启动交互菜单。'; fi
interactive_menu

# Return to the caller when sourced; exit only for direct execution.
(return 0 2>/dev/null) || exit 0
