#!/usr/bin/env bash
# Interactive, read-mostly SSH authentication failure report.

set -o pipefail

LOG_FILE="${SSH_FAIL_LOG_FILE:-/var/log/btmp}"

say() { printf '%s\n' "$*"; }
has() { command -v "$1" >/dev/null 2>&1; }

lastb_bin=""
for candidate in lastb /usr/sbin/lastb /sbin/lastb; do
  if has "$candidate" || [ -x "$candidate" ]; then lastb_bin="$candidate"; break; fi
done

detect_package_manager() {
  if has apt-get; then printf apt
  elif has dnf; then printf dnf
  elif has yum; then printf yum
  elif has zypper; then printf zypper
  elif has pacman; then printf pacman
  else printf none
  fi
}

run_lastb() {
  local extra="${1:-}"
  if [ ! -e "$LOG_FILE" ]; then
    say "未找到 $LOG_FILE。可从菜单选择初始化日志文件。"
    return 1
  fi
  if [ -r "$LOG_FILE" ]; then
    if [ -n "$extra" ]; then "$lastb_bin" "$extra" -f "$LOG_FILE"; else "$lastb_bin" -f "$LOG_FILE"; fi
  elif has sudo; then
    if [ -n "$extra" ]; then sudo "$lastb_bin" "$extra" -f "$LOG_FILE"; else sudo "$lastb_bin" -f "$LOG_FILE"; fi
  else
    say "无法读取 $LOG_FILE：请使用有读取权限的账户运行。" >&2
    return 1
  fi
}

show_recent() {
  say "最近 10 条 SSH 登录失败记录："
  if [ -z "$lastb_bin" ]; then say "未找到 lastb。可从菜单安装 util-linux。"; return 1; fi
  run_lastb | head -n 13
}

show_top_ips() {
  say "登录失败来源 IP（Top 10）："
  if [ -z "$lastb_bin" ]; then say "未找到 lastb。可从菜单安装 util-linux。"; return 1; fi
  run_lastb -i | awk 'NR > 2 && $3 != "" { h=$3; if (index(h, ":")) { print h; next } if (split(h, a, ".") == 4) { ok=1; for (i=1; i<=4; i++) if (a[i] !~ /^[0-9]+$/ || a[i] > 255) ok=0; if (ok) print h } }' | sort | uniq -c | sort -nr | head -n 10
}

show_ssh_service() {
  local unit
  say "SSH 服务状态："
  if has systemctl && systemctl --version >/dev/null 2>&1; then
    for unit in sshd ssh; do
      if systemctl cat "$unit" >/dev/null 2>&1; then
        printf 'systemd %s: ' "$unit"
        systemctl is-active "$unit" 2>&1 || true
        return 0
      fi
    done
    say "systemd 中未找到 sshd.service 或 ssh.service。"
  elif has rc-service; then
    for unit in sshd ssh; do
      if rc-service "$unit" status >/dev/null 2>&1; then printf 'OpenRC %s: active\n' "$unit"; return 0; fi
    done
    say "OpenRC 中未发现运行中的 ssh/sshd 服务。"
  elif has service; then
    for unit in sshd ssh; do
      if service "$unit" status >/dev/null 2>&1; then printf 'service %s: active\n' "$unit"; return 0; fi
    done
    say "未检测到活动的 ssh/sshd 服务。"
  else
    say "未检测到 systemd、OpenRC 或 service；无法判断服务状态。"
  fi
}

show_overview() {
  printf '系统：'
  if [ -r /etc/os-release ]; then . /etc/os-release; printf '%s %s\n' "${PRETTY_NAME:-${ID:-Linux}}" "${VERSION_ID:-}"; else say "Linux（发行版信息不可用）"; fi
  printf '日志：%s ' "$LOG_FILE"
  if [ -e "$LOG_FILE" ]; then [ -r "$LOG_FILE" ] && say '(存在，可读)' || say '(存在，需要提权读取)'; else say '(不存在)'; fi
  printf 'lastb：%s\n' "${lastb_bin:-未安装/不在 PATH 中}"
  printf '包管理器：%s\n' "$(detect_package_manager)"
  show_ssh_service
}

install_lastb() {
  local pm
  pm="$(detect_package_manager)"
  if [ -n "$lastb_bin" ]; then say "已检测到 lastb：$lastb_bin"; return 0; fi
  if ! has sudo && [ "$(id -u)" -ne 0 ]; then say "安装需要 root 或 sudo 权限。"; return 1; fi
  case "$pm" in
    apt) say '将安装 util-linux（apt）。' ;;
    dnf) say '将安装 util-linux（dnf）。' ;;
    yum) say '将安装 util-linux（yum）。' ;;
    zypper) say '将安装 util-linux（zypper）。' ;;
    pacman) say '将安装 util-linux（pacman）。' ;;
    *) say '未检测到 apt、dnf、yum、zypper 或 pacman；请手动安装提供 lastb 的 util-linux。'; return 1 ;;
  esac
  local answer
  read -r -p '确认安装？[y/N] ' answer || return 1
  [[ "$answer" =~ ^([yY]|[yY][eE][sS])$ ]] || { say '已取消。'; return 0; }
  if [ "$(id -u)" -eq 0 ]; then
    case "$pm" in apt) apt-get install -y util-linux ;; dnf) dnf install -y util-linux ;; yum) yum install -y util-linux ;; zypper) zypper --non-interactive install util-linux ;; pacman) pacman --noconfirm -S util-linux ;; esac
  else
    case "$pm" in apt) sudo apt-get install -y util-linux ;; dnf) sudo dnf install -y util-linux ;; yum) sudo yum install -y util-linux ;; zypper) sudo zypper --non-interactive install util-linux ;; pacman) sudo pacman --noconfirm -S util-linux ;; esac
  fi || { say '安装失败；未更改 SSH 服务或认证配置。'; return 1; }
  for candidate in lastb /usr/sbin/lastb /sbin/lastb; do if has "$candidate" || [ -x "$candidate" ]; then lastb_bin="$candidate"; break; fi; done
  [ -n "$lastb_bin" ] && say "安装完成：$lastb_bin" || say '安装命令完成，但仍未找到 lastb。'
}

initialize_btmp() {
  local answer
  if [ -e "$LOG_FILE" ]; then say "$LOG_FILE 已存在，不做更改。"; return 0; fi
  read -r -p "确认创建空日志文件 $LOG_FILE 并设为 0600？[y/N] " answer || return 1
  [[ "$answer" =~ ^([yY]|[yY][eE][sS])$ ]] || { say '已取消。'; return 0; }
  if [ "$(id -u)" -eq 0 ]; then install -m 600 /dev/null "$LOG_FILE"
  elif has sudo; then sudo install -m 600 /dev/null "$LOG_FILE"
  else say '创建日志文件需要 root 或 sudo 权限。'; return 1
  fi
  say "已创建 $LOG_FILE（权限 0600）。此操作不会重启或重配 SSH 服务。"
}

menu() {
  local choice
  while :; do
    printf '\n=== SSH 登录失败记录 ===\n1) 系统、日志和 SSH 服务状态\n2) 最近 10 条失败记录\n3) 来源 IP 统计（Top 10）\n4) 查看完整报告\n5) 安装 lastb（util-linux）\n6) 初始化缺失的 btmp 日志\n0) 退出\n'
    read -r -p '请选择: ' choice || break
    case "$choice" in
      1) show_overview ;;
      2) show_recent ;;
      3) show_top_ips ;;
      4) show_overview; show_recent; show_top_ips ;;
      5) install_lastb ;;
      6) initialize_btmp ;;
      0) break ;;
      *) say '无效选项。' ;;
    esac
  done
}

if [ "$#" -gt 0 ]; then say '本脚本不接受操作参数，请不带参数启动交互菜单。'; fi
menu
