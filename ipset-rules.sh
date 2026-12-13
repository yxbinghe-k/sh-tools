#!/usr/bin/env bash
# ============================================================
# SSH 安全守护脚本 V3.1（IPv6 自适应增强版）
# ============================================================

set -euo pipefail

# ========== 基本配置 ==========
BAN_THRESHOLD=5
BAN_DURATION=3600
SCAN_PORTS=(22 80 443 2087 27501 39444 39446 50766 55766)
DEV="eth0"
TEST_MODE=0
LOG_FILE="/var/log/ipset-rules.log"
CACHE_DIR="/var/cache/ipset-rules"
IPSET_NAME="f2b_subnets"
WHITELIST=("127.0.0.1" "192.168.0.0/16" "10.0.0.0/8")

mkdir -p "$CACHE_DIR"

# ========== 工具函数 ==========
log() { echo "[$(date '+%F %T')] $*" | tee -a "$LOG_FILE"; }

create_ipset() {
  local name=$1; shift
  local args=("$@")
  if ! ipset list "$name" &>/dev/null; then
    [[ $TEST_MODE -eq 0 ]] && ipset create "$name" "${args[@]}" || log "[TEST] ipset create $name ${args[*]}"
    log "[OK] 创建 ipset 集合：$name"
  fi
}
lookup_ip_owner() {
  local ip="$1"
  local cache_file="$CACHE_DIR/$ip.txt"
  if [ -f "$cache_file" ]; then
    cat "$cache_file"
    return
  fi

  local geo
  geo=$(geoiplookup "$ip" 2>/dev/null | grep -Eo ': .*' | cut -d: -f2- | head -n1 | xargs)
  [ -z "$geo" ] && geo=$(whois "$ip" 2>/dev/null | grep -Ei 'Country|OrgName|descr' | head -n1 | cut -d: -f2- | xargs)
  [ -z "$geo" ] && geo="未知归属"
  echo "$geo" > "$cache_file"
  echo "$geo"
}
cleanup_rules() {
  local chain=$1
  iptables -D INPUT -i "$DEV" -p tcp --syn -m set ! --match-set scan-ports dst -j "$chain" 2>/dev/null || true
  iptables -D INPUT -i "$DEV" -p tcp --syn -m set ! --update-counters --match-set scan-scanners src --packets-gt 6 -j DROP 2>/dev/null || true
  iptables -F "$chain" 2>/dev/null || true
}

create_trap_chain() {
  local chain="trap-scan"
  iptables -N "$chain" 2>/dev/null || true
  iptables -F "$chain"
  iptables -A "$chain" -m set --match-set scan-scanners src -j DROP
  iptables -A "$chain" -j SET --add-set scan-scanners src
  iptables -A "$chain" -j DROP
}

setup_portscan_defense() {
  log "初始化端口扫描防御 (IPv4)"
  create_ipset scan-ports bitmap:port range 0-65535
  create_ipset scan-scanners hash:ip timeout 600 counters

  for p in "${SCAN_PORTS[@]}"; do
    ipset test scan-ports "$p" &>/dev/null || ipset add scan-ports "$p"
  done

  create_trap_chain
  cleanup_rules trap-scan

  iptables -I INPUT -i "$DEV" -p tcp --syn -m set ! --match-set scan-ports dst -j trap-scan
  iptables -I INPUT -i "$DEV" -p tcp --syn -m set --match-set scan-scanners src --packets-gt 6 -j DROP
}

setup_ipv6_defense() {
  if ! command -v ip6tables &>/dev/null; then
    log "[IPv6] ip6tables 未安装，跳过 IPv6 防御"
    return
  fi
  if [[ $(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 1) -eq 1 ]]; then
    log "[IPv6] 系统 IPv6 已禁用，跳过"
    return
  fi
  if ! ip -6 addr show dev "$DEV" scope global | grep -q inet6; then
    log "[IPv6] 无全局 IPv6 地址，跳过"
    return
  fi

  local ports_csv
  ports_csv=$(IFS=,; echo "${SCAN_PORTS[*]}")

  ip6tables -N trap-scan6 2>/dev/null || true
  ip6tables -F trap-scan6
  ip6tables -I INPUT -i "$DEV" -p tcp -m tcp --tcp-flags FIN,SYN,RST,ACK SYN -m multiport ! --dports ${ports_csv} -j trap-scan6
  ip6tables -A trap-scan6 -j DROP
  log "[IPv6] trap-scan6 防御链已启用"
}

auto_ban_failures() {
  local recent_fail
  recent_fail=$(lastb -F | grep "$(date '+%b %e')" || true)
  [[ -z "$recent_fail" ]] && return

  echo "$recent_fail" | awk '{print $3}' | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | sort | uniq -c | sort -nr |
  while read -r count ip; do
    [[ -z "$ip" ]] && continue
#     if (( count >= BAN_THRESHOLD )); then
#       iptables -I INPUT -s "$ip" -j DROP
#       log "封禁 IP：$ip（失败 $count 次）"
# ## geo=$(geoiplookup "$ip" 2>/dev/null | grep -Eo ': .*' | cut -d: -f2- | head -n1 | xargs)
# ## [ -z "$geo" ] && geo=$(whois "$ip" 2>/dev/null | grep -Ei 'Country|OrgName|descr' | head -n1 | cut -d: -f2- | xargs)
# ## [ -z "$geo" ] && geo="未知归属"
# ## iptables -I INPUT -s "$ip" -j DROP
# ## log "封禁 IP：$ip（失败 $count 次，归属：$geo）"
#     fi
### if ((count >= BAN_THRESHOLD)); then
###     geo=$(lookup_ip_owner "$ip")
###     iptables -I INPUT -s "$ip" -j DROP
###     log "封禁 IP：$ip（失败 $count 次，归属：$geo）"
### fi
if ((count >= BAN_THRESHOLD)); then
    geo=$(lookup_ip_owner "$ip")
    if [[ "$ip" == *:* ]]; then
        ip6tables -I INPUT -s "$ip" -j DROP
    else
        # iptables -I INPUT -s "$ip" -j DROP
	fail2ban-client set sshd banip "$ip" >/dev/null 2>&1 || iptables -I INPUT -s "$ip" -j DROP
    fi
    log "封禁 IP：$ip（失败 $count 次，归属：$geo）"
fi

  done
}


ban_f2b_subnets() {
  local banned_ips
  banned_ips=$(fail2ban-client status sshd 2>/dev/null | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' || true)
  [[ -z "$banned_ips" ]] && return

  declare -A subnet_count
  for ip in $banned_ips; do
    subnet=$(echo "$ip" | awk -F. '{print $1"."$2"."$3".0/24"}')
    subnet_count["$subnet"]=$(( ${subnet_count["$subnet"]:-0} + 1 ))
  done

  create_ipset "$IPSET_NAME" hash:net
  iptables -C INPUT -m set --match-set "$IPSET_NAME" src -j DROP 2>/dev/null || \
    iptables -I INPUT -m set --match-set "$IPSET_NAME" src -j DROP

  for s in "${!subnet_count[@]}"; do
    if (( ${subnet_count[$s]} >= 3 )); then
      ipset test "$IPSET_NAME" "$s" &>/dev/null || {
        ipset add "$IPSET_NAME" "$s"
        log "聚合封禁网段：$s"
      }
    fi
  done
}

show_status() {
  echo "=== 当前防御状态 ==="
  echo "[IPv4 封禁 IP]"
  iptables -L INPUT -n | grep DROP || echo "无"
  echo
  echo "[IPv6 trap-scan 链]"
  ip6tables -L trap-scan6 -n 2>/dev/null || echo "未启用"
  echo
  echo "[ipset 列表]"
  ipset list 2>/dev/null | grep 'Name:' || echo "无集合"
}

recover_system() {
  echo "⚠️ 执行紧急恢复..."
  iptables -F || true
  iptables -P INPUT ACCEPT
  ipset flush || true
  if command -v ip6tables &>/dev/null; then
    ip6tables -F || true
    ip6tables -P INPUT ACCEPT
  fi
  log "[恢复] 所有规则已清空，SSH 通信已恢复"
  exit 0
}

main_loop() {
  log "SSH Guardian 安全守护启动完成"
  setup_portscan_defense
  setup_ipv6_defense
  while true; do
    auto_ban_failures
    ban_f2b_subnets
    sleep 300
  done
}

# ========== 主控制入口 ==========
case "${1:-}" in
  --recover) recover_system ;;
  --status)  show_status ;;
  *)         main_loop ;;
esac

