#!/bin/bash
# =========================================================
# openEuler 22.03 智能 Bridge + VLAN 配置脚本（final 版）
# 版本：2025-10-31.final   作者：Wise_ice
#
# 功能：
#   ✓ 交互式配置两种模式：
#       1) Direct-VLAN（直连 VLAN，无桥，适合普通服务器）
#       2) Bridge-on-VLAN（桥接在 VLAN 上，适合虚拟机/容器透传）
#   ✓ 自动从桥名提取 VLAN ID（如 br206 → 206）
#   ✓ 从 CIDR 自动计算网关（最后一可用地址）
#   ✓ 备份并清理 /etc/sysconfig/network-scripts/ifcfg-* 旧文件
#   ✓ 删除冲突的 NetworkManager 连接
#   ✓ 禁用 STP（bridge.stp no）、禁用 IPv6（ipv6.method disabled）
#   ✓ 等待链路就绪（operstate + arping + ping 多阶段）
#   ✓ 交互菜单：配置、检查、自愈
#
# 使用：
#   sudo bash smart-bridge-final.sh
#
# 可调参数：
#   READY_TIMEOUT（默认 12s）  首次就绪等待时长
#   PING_RETRY（默认 2 次）    基本重试次数，之后额外延时重试一次
# =========================================================

set -euo pipefail

# ---------- 颜色 ----------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[1;36m'; NC='\033[0m'
ok(){ echo -e "${GREEN}✔ $1${NC}"; }
warn(){ echo -e "${YELLOW}⚠ $1${NC}"; }
err(){ echo -e "${RED}✘ $1${NC}" >&2; }
info(){ echo -e "${CYAN}ℹ $1${NC}"; }

READY_TIMEOUT="${READY_TIMEOUT:-12}"
PING_RETRY="${PING_RETRY:-2}"

# ---------- 小工具 ----------
now_ts(){ date +%Y%m%d-%H%M%S; }

cidr_last_usable() {
  local ipcidr="$1"
  [[ "$ipcidr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
  IFS='/' read -r ip pre <<<"$ipcidr"
  local -a octets
  IFS='.' read -r -a octets <<<"$ip"
  local o
  for o in "${octets[@]}"; do (( 10#$o <= 255 )) || return 1; done
  (( 10#$pre >= 1 && 10#$pre <= 30 )) || return 1
  local a=$((10#${octets[0]})) b=$((10#${octets[1]})) c=$((10#${octets[2]})) d=$((10#${octets[3]}))
  pre=$((10#$pre))
  local mask=$((0xffffffff << (32 - pre) & 0xffffffff))
  local n=$(( (a<<24) + (b<<16) + (c<<8) + d ))
  local net=$(( n & mask ))
  local bcast=$(( net | (~mask & 0xffffffff) ))
  local gw=$(( bcast - 1 ))
  printf "%d.%d.%d.%d" $(( (gw>>24)&255 )) $(( (gw>>16)&255 )) $(( (gw>>8)&255 )) $(( gw&255 ))
}

normalize_state() {
  local s="${1,,}"
  if grep -q "激活" <<<"$1"; then
    [[ "$1" =~ 激活中 ]] && echo "activating" && return
    echo "activated" && return
  fi
  [[ "$s" =~ activating ]] && { echo "activating"; return; }
  [[ "$s" =~ activated  ]] && { echo "activated";  return; }
  echo "$s"
}

wait_until_ready() {
  local iface="$1" ipcidr="$2" gw="$3"
  local sec=0

  while (( sec < READY_TIMEOUT )); do
    local st="$(cat /sys/class/net/${iface}/operstate 2>/dev/null || echo unknown)"
    local ip_ok=1
    ip addr show "$iface" | grep -q " ${ipcidr%%/*}/" && ip_ok=0
    if [[ "$st" == "up" && $ip_ok -eq 0 ]]; then
      ok "接口 ${iface} 已 UP（${sec}s）"
      break
    fi
    echo -ne "${YELLOW}等待接口 ${iface} 就绪…（${sec}/${READY_TIMEOUT}s）\r${NC}"
    sleep 1; sec=$((sec+1))
  done
  echo -ne "\r\033[0K"
  # 进一步稳态
  sleep 2

  # 即使 operstate 未到 up，也尝试 ARP 探测帮助激活邻居缓存
  if command -v arping >/dev/null 2>&1; then
    arping -I "$iface" -c 2 -w 2 "$gw" >/dev/null 2>&1 || true
  fi
}

ping_with_retry() {
  local iface="$1" gw="$2" tries="$PING_RETRY"
  for i in $(seq 1 "$tries"); do
    echo -e "${YELLOW}Ping 网关 ${gw}（第 ${i}/${tries} 次）...${NC}"
    if ping -I "$iface" -c 3 -W 2 "$gw" >/dev/null 2>&1; then
      ok "Ping ${gw} 成功。"
      return 0
    fi
    sleep 3
  done
  warn "前 ${tries} 次失败，延迟 5s 后再试一次..."
  sleep 5
  if ping -I "$iface" -c 3 -W 2 "$gw" >/dev/null 2>&1; then
    ok "延迟重试成功。"
    return 0
  fi
  err "Ping ${gw} 失败。"
  return 1
}

list_phys_ifaces() {
  ls /sys/class/net \
    | grep -vE '^(lo|br[0-9]*|docker|virbr|vnet|tap|tun|veth|bond|team|ovs|cali|flannel|kube|wg|zt|ham|macvtap|macvlan)$' \
    | sort
}

nm_active_exclusive() {
  command -v nmcli >/dev/null 2>&1 || return 1
  local nm_ok=1
  if command -v systemctl >/dev/null 2>&1; then
    systemctl is-active --quiet NetworkManager && nm_ok=0
    systemctl is-active --quiet systemd-networkd && return 1
    systemctl is-active --quiet network && return 1
  elif command -v service >/dev/null 2>&1; then
    service NetworkManager status >/dev/null 2>&1 && nm_ok=0
    service systemd-networkd status >/dev/null 2>&1 && return 1
    service network status >/dev/null 2>&1 && return 1
  else
    nmcli general status >/dev/null 2>&1 && nm_ok=0
  fi
  (( nm_ok == 0 ))
}

# ---------- 文件备份与清理 ----------
backup_and_clean_ifcfg() {
  local names=("$@")
  local dir="/etc/sysconfig/network-scripts"
  [[ ! -d "$dir" ]] && return 0
  local bk="${dir}/backup-$(now_ts)"
  mkdir -p "$bk"

  for n in "${names[@]}"; do
    for f in "${dir}/ifcfg-${n}"*; do
      [[ -e "$f" ]] || continue
      mv -f "$f" "$bk"/
      echo "  移动 ${f} -> ${bk}/"
    done
  done
  ok "ifcfg 旧文件已备份到：${bk}"
}

delete_nm_conn_if_exists() {
  local name="$1"
  nmcli -t -f NAME con show | grep -Fx "$name" >/dev/null 2>&1 && nmcli con delete "$name" || true
}

# ---------- 状态展示 / 总结 ----------
show_one_conn() {
  local name="$1" iface ip gw
  iface=$(nmcli -t -f GENERAL.DEVICES con show "$name" 2>/dev/null | cut -d':' -f2)
  ip=$(nmcli -t -f IP4.ADDRESS con show "$name" 2>/dev/null | cut -d':' -f2)
  gw=$(nmcli -t -f IP4.GATEWAY con show "$name" 2>/dev/null | cut -d':' -f2)
  [[ -z "$iface" ]] && iface="$name"
  echo "  └─ ${name}    IFACE: ${iface}    IP: ${ip:-"-"}    GW: ${gw:-"-"}"
}

summary_table() {
  echo -e "\n=== 状态总结 ==="
  local bridges vlans gw iface
  bridges=$(nmcli -t -f NAME con show | grep -E '^br[0-9]+$' || true)
  [[ -n "$bridges" ]] && while read -r br; do
    [[ -z "$br" ]] && continue
    echo "Bridge: $br"
    vlans=$(nmcli -t -f NAME con show | grep -E "^${br}\.[0-9]+$" || true)
    [[ -n "$vlans" ]] && while read -r v; do
      [[ -z "$v" ]] && continue
      iface=$(nmcli -t -f GENERAL.DEVICES con show "$v" | cut -d':' -f2)
      gw=$(nmcli -t -f IP4.GATEWAY con show "$v" | cut -d':' -f2)
      iface=${iface:-$v}
      show_one_conn "$v"
      if [[ -n "$gw" ]] && ping -I "$iface" -c 1 -W 1 "$gw" >/dev/null 2>&1; then
        echo "     → ✅ 可达"
      else
        echo "     → ❌ 不可达"
      fi
    done <<< "$vlans"
  done <<< "$bridges"
  return 0
}

# ---------- 交互菜单 ----------
if (( $# > 0 )); then
  err "本脚本不接受命令行参数，请直接运行并在菜单中选择。"
  exit 2
fi
if (( EUID != 0 )); then
  err "请使用 sudo 或 root 运行，以便创建 NetworkManager 连接。"
  exit 1
fi
echo "============================================"
echo " 🧠 Bridge + VLAN 网络管理向导"
echo "============================================"
echo "  [1] 配置 Bridge/VLAN"
echo "  [2] 检查现有 Bridge/VLAN"
echo "  [3] 自愈（重新激活现有连接）"
echo "  [0] 退出"
read -rp "请选择 [0-3]：" ACTION
case "$ACTION" in
  1) ACTION="configure" ;;
  2) ACTION="check" ;;
  3) ACTION="repair" ;;
  0|"") echo "已退出。"; exit 0 ;;
  *) err "无效选择。"; exit 2 ;;
esac

if [[ "$ACTION" == "repair" ]]; then
  echo "============================================"
  echo " 🩺 桥接/VLAN 自愈模式（Auto Repair）"
  echo "============================================"

  nm_active_exclusive || { err "NetworkManager 未独占网络（或未运行）。"; exit 1; }

  bridges=$(nmcli -t -f NAME con show | grep -E '^br[0-9]+$' || true)
  direct_vlans=$(nmcli -t -f NAME,TYPE con show | awk -F: '$2 == "vlan" && $1 !~ /^br[0-9]+\./ {print $1}')
  [[ -z "$bridges" && -z "$direct_vlans" ]] && { err "未检测到可恢复的 Bridge/VLAN 连接。"; exit 1; }

  while read -r br; do
    [[ -z "$br" ]] && continue
    echo -e "\n${CYAN}${br}${NC}"
    nmcli con up "$br" >/dev/null 2>&1 || true

    vlans=$(nmcli -t -f NAME con show | grep -E "^${br}\.[0-9]+$" || true)
    while read -r v; do
      [[ -z "$v" ]] && continue
      echo "  VLAN: $v"
      nmcli con up "$v" >/dev/null 2>&1 || true
      iface=$(nmcli -t -f GENERAL.DEVICES con show "$v" | cut -d':' -f2)
      ip=$(nmcli -t -f IP4.ADDRESS con show "$v" | cut -d':' -f2)
      gw=$(nmcli -t -f IP4.GATEWAY con show "$v" | cut -d':' -f2)
      iface=${iface:-$v}

      [[ -n "$ip" && -n "$gw" ]] && wait_until_ready "$iface" "$ip" "$gw"
      [[ -n "$gw" ]] && ping_with_retry "$iface" "$gw" || true
      nmcli con mod "$v" connection.autoconnect yes >/dev/null 2>&1 || true
    done <<< "$vlans"
  done <<< "$bridges"

  while read -r v; do
    [[ -z "$v" ]] && continue
    echo -e "\n${CYAN}直连 VLAN: ${v}${NC}"
    iface=$(nmcli -g connection.interface-name con show "$v" 2>/dev/null | head -n 1 || true)
    ip=$(nmcli -g ipv4.addresses con show "$v" 2>/dev/null | head -n 1 || true)
    gw=$(nmcli -g ipv4.gateway con show "$v" 2>/dev/null | head -n 1 || true)
    nmcli con up "$v" || { warn "无法激活 $v；保留现有连接配置。"; continue; }
    iface=${iface:-$(nmcli -g GENERAL.DEVICES con show "$v" 2>/dev/null | head -n 1 || true)}
    if [[ -n "$iface" && -d "/sys/class/net/$iface" && -n "$ip" && -n "$gw" ]]; then
      wait_until_ready "$iface" "${ip%%,*}" "$gw"
      ping_with_retry "$iface" "$gw" || warn "网关暂不可达：$gw"
    else
      warn "已重新激活 $v，但无法完整读取接口/IP/网关以验证连通性。"
    fi
    nmcli con mod "$v" connection.autoconnect yes || warn "无法为 $v 启用自动连接。"
  done <<< "$direct_vlans"

  summary_table
  ok "自愈完成。"
  exit 0
fi

# ---------- 检查模式 ----------
if [[ "$ACTION" == "check" ]]; then
  echo "============================================"
  echo " 🔍 系统网络桥/VLAN 状态检查"
  echo "============================================"

  nm_active_exclusive || { err "NetworkManager 未独占网络（或未运行）。"; exit 1; }

  bridges=$(nmcli -t -f NAME con show | grep -E '^br[0-9]+$' || true)
  direct_vlans=$(nmcli -t -f NAME,TYPE con show | awk -F: '$2 == "vlan" && $1 !~ /^br[0-9]+\./ {print $1}')
  if [[ -z "$bridges" ]]; then
    warn "未检测到任何 bridge 连接。"
  else
    while read -r br; do
      [[ -z "$br" ]] && continue
      echo -e "\n${CYAN}Bridge: ${br}${NC}"
      state_raw=$(nmcli -t -f GENERAL.STATE con show "$br" | cut -d':' -f2)
      echo "  状态：${state_raw}"

      vlans=$(nmcli -t -f NAME con show | grep -E "^${br}\.[0-9]+$" || true)
      if [[ -z "$vlans" ]]; then
        warn "  ⚠ 未检测到 ${br} 下的 VLAN 接口。"
        continue
      fi

      while read -r v; do
        [[ -z "$v" ]] && continue
        echo "  └─ VLAN: ${v}"
        iface=$(nmcli -t -f GENERAL.DEVICES con show "$v" | cut -d':' -f2)
        ip=$(nmcli -t -f IP4.ADDRESS con show "$v" | cut -d':' -f2)
        gw=$(nmcli -t -f IP4.GATEWAY con show "$v" | cut -d':' -f2)
        dns=$(nmcli -t -f IP4.DNS con show "$v" | cut -d':' -f2 | tr '\n' ' ')
        iface=${iface:-$v}
        echo "     IFACE：${iface}"
        echo "     IPv4 ：${ip:-"-"}"
        echo "     网关 ：${gw:-"-"}"
        echo "     DNS ：${dns:-"(未设置)"}"
        if [[ -n "$ip" && -n "$gw" ]]; then
          wait_until_ready "$iface" "$ip" "$gw"
          ping_with_retry "$iface" "$gw" || true
        fi
      done <<< "$vlans"
    done <<< "$bridges"
  fi

  if [[ -n "$direct_vlans" ]]; then
    echo -e "\n${CYAN}直连 VLAN 连接${NC}"
    while read -r v; do
      [[ -z "$v" ]] && continue
      iface=$(nmcli -g connection.interface-name con show "$v" 2>/dev/null | head -n 1 || true)
      ip=$(nmcli -g ipv4.addresses con show "$v" 2>/dev/null | head -n 1 || true)
      gw=$(nmcli -g ipv4.gateway con show "$v" 2>/dev/null | head -n 1 || true)
      state_raw=$(nmcli -g GENERAL.STATE con show "$v" 2>/dev/null | head -n 1 || true)
      printf '  %s：状态=%s 接口=%s IPv4=%s 网关=%s\n' "$v" "${state_raw:-未知}" "${iface:-未知}" "${ip:-无}" "${gw:-无}"
    done <<< "$direct_vlans"
  fi

  summary_table
  ok "检查完成。"
  exit 0
fi

# ---------- 交互式配置 ----------
nm_active_exclusive || { err "NetworkManager 未独占网络（或未运行）。"; exit 1; }

echo "============================================"
echo " 🧠 Bridge + VLAN 配置向导"
echo "============================================"

# 选择模式
echo -e "请选择模式：\n  [1] Direct-VLAN（直连，无桥）\n  [2] Bridge-on-VLAN（桥接在 VLAN 上，适合虚拟机）"
read -rp "输入 1 或 2（默认 2）：" MODE_SEL
MODE_SEL=${MODE_SEL:-2}
[[ "$MODE_SEL" == "1" || "$MODE_SEL" == "2" ]] || { err "模式选择无效。"; exit 2; }

# 选择物理网卡
mapfile -t ALL_IFACES < <(list_phys_ifaces)
if [[ ${#ALL_IFACES[@]} -eq 0 ]]; then err "未检测到物理网卡。"; exit 1; fi

echo -e "\n✅ 检测到以下网卡（绿色=UP，黄色=未连接）："
idx=0
for iface in "${ALL_IFACES[@]}"; do
  st=$(cat /sys/class/net/$iface/operstate 2>/dev/null || echo unknown)
  if [[ "$st" == "up" ]]; then
    echo -e "  [${idx}] ${GREEN}${iface}${NC} （UP）"
  elif [[ "$st" == "down" || "$st" == "no-carrier" ]]; then
    echo -e "  [${idx}] ${YELLOW}${iface}${NC} （未连接）"
  else
    echo -e "  [${idx}] ${iface} （${st})"
  fi
  idx=$((idx+1))
done
read -rp "请选择用作主口的网卡编号：" IDX
[[ "$IDX" =~ ^[0-9]+$ ]] || { err "网卡编号无效。"; exit 2; }
PHY="${ALL_IFACES[$IDX]:-}"
[[ -z "$PHY" ]] && { err "无效选择。"; exit 1; }
ok "已选择网卡：${PHY}"

# IP / VLAN / BR 输入
read -rp "请输入 IP 地址/CIDR（例如 10.23.117.124/26）：" IPADDR
if ! DEFAULT_GW="$(cidr_last_usable "$IPADDR")"; then err "IPv4/CIDR 无效；请使用 /1 至 /30 的 IPv4 子网。"; exit 2; fi
read -rp "自动计算网关为 ${DEFAULT_GW}，是否使用该地址？(Y/n): " ANS
if [[ "$ANS" =~ ^[nN]$ ]]; then
  read -rp "请输入自定义网关：" GATEWAY
  [[ "$GATEWAY" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { err "网关格式无效。"; exit 2; }
else GATEWAY="$DEFAULT_GW"; fi
read -rp "请输入 VLAN ID（默认 206）：" VLAN_ID; VLAN_ID=${VLAN_ID:-206}
[[ "$VLAN_ID" =~ ^[0-9]+$ ]] && (( 10#$VLAN_ID >= 1 && 10#$VLAN_ID <= 4094 )) || { err "VLAN ID 必须在 1 到 4094 之间。"; exit 2; }

BR="br${VLAN_ID}"
if [[ "$MODE_SEL" == "2" ]]; then
  read -rp "桥接名称（默认 ${BR}）：" BR_INPUT
  [[ -n "${BR_INPUT:-}" ]] && BR="$BR_INPUT"
fi

read -rp "请输入首选 DNS（默认 10.23.4.149）：" DNS1; DNS1=${DNS1:-10.23.4.149}
read -rp "请输入备用 DNS（默认 10.23.4.150）：" DNS2; DNS2=${DNS2:-10.23.4.150}

echo -e "\n--------------------------------------------"
echo "配置摘要："
if [[ "$MODE_SEL" == "1" ]]; then
  echo "  模式：       Direct-VLAN（直连，无桥）"
else
  echo "  模式：       Bridge-on-VLAN（桥接在 VLAN 上）"
  echo "  桥接名：     $BR"
fi
echo "  物理网卡：   $PHY"
echo "  VLAN ID：    $VLAN_ID"
echo "  IPv4 地址：  $IPADDR"
echo "  网关：       $GATEWAY"
echo "  DNS：        $DNS1, $DNS2"
echo "--------------------------------------------"
read -rp "是否确认执行？(y/n): " confirm
[[ "$confirm" =~ ^[yY]$ ]] || { warn "已取消。"; exit 0; }

# 统一备份 & 清理（避免 ifcfg 干扰）
TARGETS=("$PHY" "${PHY}.${VLAN_ID}")
[[ "$MODE_SEL" == "2" ]] && TARGETS+=("$BR" "${BR}.${VLAN_ID}" "${BR}-port")
backup_and_clean_ifcfg "${TARGETS[@]}"

# 删除冲突 NM 连接
for n in "${TARGETS[@]}"; do delete_nm_conn_if_exists "$n"; done

# 根据模式创建
if [[ "$MODE_SEL" == "1" ]]; then
  # ===== Direct-VLAN =====
  info "创建直连 VLAN：${PHY}.${VLAN_ID}"
  nmcli con add type vlan ifname "${PHY}.${VLAN_ID}" con-name "${PHY}.${VLAN_ID}" dev "${PHY}" id "${VLAN_ID}" >/dev/null 2>&1 || true
  nmcli con mod "${PHY}.${VLAN_ID}" \
     ipv4.addresses "${IPADDR}" ipv4.gateway "${GATEWAY}" \
     ipv4.dns "${DNS1} ${DNS2}" ipv4.method manual \
     ipv6.method disabled connection.autoconnect yes

  nmcli con up "${PHY}.${VLAN_ID}" >/dev/null 2>&1 || true
  wait_until_ready "${PHY}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
  if ping_with_retry "${PHY}.${VLAN_ID}" "${GATEWAY}"; then ok "Direct-VLAN 连通正常"; else err "Direct-VLAN 连通失败"; fi

else
  # ===== Bridge-on-VLAN =====
  info "创建桥接 ${BR} 并在其上建立 VLAN ${VLAN_ID}"
  nmcli con add type bridge ifname "${BR}" con-name "${BR}" >/dev/null 2>&1 || true
  nmcli con mod "${BR}" ipv4.method disabled ipv6.method disabled bridge.stp no connection.autoconnect yes

  nmcli con add type ethernet ifname "${PHY}" master "${BR}" con-name "${BR}-port" >/dev/null 2>&1 || true
  nmcli con mod "${BR}-port" connection.autoconnect yes

  nmcli con add type vlan con-name "${BR}.${VLAN_ID}" dev "${BR}" id "${VLAN_ID}" >/dev/null 2>&1 || true
  nmcli con mod "${BR}.${VLAN_ID}" \
     ipv4.addresses "${IPADDR}" ipv4.gateway "${GATEWAY}" \
     ipv4.dns "${DNS1} ${DNS2}" ipv4.method manual \
     ipv6.method disabled connection.autoconnect yes

  nmcli con up "${BR}"           >/dev/null 2>&1 || true
  nmcli con up "${BR}-port"      >/dev/null 2>&1 || true
  nmcli con up "${BR}.${VLAN_ID}"/>/dev/null 2>&1 || true

  # 等待两个层次都 ready
  wait_until_ready "${BR}" "0.0.0.0/32" "${GATEWAY}"
  wait_until_ready "${BR}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"

  if ping_with_retry "${BR}.${VLAN_ID}" "${GATEWAY}"; then ok "Bridge-on-VLAN 连通正常"; else err "Bridge-on-VLAN 连通失败"; fi
fi

summary_table
ok "完成。"

