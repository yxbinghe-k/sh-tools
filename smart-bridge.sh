#!/bin/bash
# =========================================================
# openEuler 22.03 智能 Bridge + VLAN 配置脚本（NM + legacy）
# 版本：2025-10-31.final
# 作者：Wise_ice
#
# 功能：
#   ✓ 交互式：桥接 VLAN（默认）或直连 VLAN（可选）
#   ✓ 自动识别 NetworkManager / legacy network.service
#   ✓ 自动备份 + 清理旧 ifcfg/NM 连接，防止“forwarding/disabled 循环”
#   ✓ 禁用 STP、IPv6；稳定性检测（operstate + ARP + Ping 重试）
#   ✓ 菜单：配置 / 检查并自愈 / 自愈 / 卸载
#
# 依赖（可选）：arping
# =========================================================
set -euo pipefail

# ---------- 样式 ----------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
ok(){   echo -e "${GREEN}✔ $*${NC}"; }
warn(){ echo -e "${YELLOW}⚠ $*${NC}"; }
err(){  echo -e "${RED}✘ $*${NC}" >&2; }

READY_TIMEOUT="${READY_TIMEOUT:-12}"  # 初始等待链路就绪秒数
PING_RETRY1=2                         # 前两次短重试
PING_DELAY_FINAL=5                    # 最终延迟重试秒数

IFCFG_DIR="/etc/sysconfig/network-scripts"
BACKUP_DIR="/root/ifcfg-backup-$(date +%Y%m%d-%H%M%S)"

# ---------- 公共工具 ----------
is_active(){
  local unit="$1"
  if have systemctl; then systemctl is-active --quiet "$unit"
  elif have service; then service "$unit" status >/dev/null 2>&1
  else return 1
  fi
}
restart_legacy_network(){
  if have systemctl; then systemctl restart network
  elif have service; then service network restart
  else return 1
  fi
}
have(){ command -v "$1" >/dev/null 2>&1; }

cidr_last_usable(){
  local ipcidr="$1"; local ip pre; IFS='/' read -r ip pre <<<"$ipcidr"
  local a b c d; IFS='.' read -r a b c d <<<"$ip"
  local mask=$((0xffffffff << (32 - pre) & 0xffffffff))
  local n=$(( (a<<24) + (b<<16) + (c<<8) + d ))
  local net=$(( n & mask ))
  local bcast=$(( net | (~mask & 0xffffffff) ))
  local gw=$(( bcast - 1 ))
  printf "%d.%d.%d.%d" $(( (gw>>24)&255 )) $(( (gw>>16)&255 )) $(( (gw>>8)&255 )) $(( gw&255 ))
}

wait_until_ready(){
  local iface="$1" ipcidr="$2" gw="$3"
  local sec=0; local got_ip=1
  while (( sec < READY_TIMEOUT )); do
    local st="$(cat /sys/class/net/${iface}/operstate 2>/dev/null || echo unknown)"
    ip addr show "$iface" | grep -q " ${ipcidr%%/*}/" && got_ip=0 || got_ip=1
    if [[ "$st" == "up" && $got_ip -eq 0 ]]; then
      ok "接口 ${iface} 已就绪（state=UP，IP 已配置）"
      break
    fi
    echo -ne "${YELLOW}等待 ${iface} 就绪…（${sec}/${READY_TIMEOUT}s）\r${NC}"
    sleep 1; sec=$((sec+1))
  done
  echo -ne "\r\033[0K"
  # 仍不放心：尝试 ARP 一下
  if have arping; then
    arping -I "$iface" -c 1 -w 2 "$gw" >/dev/null 2>&1 || true
  fi
}

ping_with_retry(){
  local iface="$1" gw="$2"
  for i in $(seq 1 $PING_RETRY1); do
    echo -e "${YELLOW}Ping ${gw}（第 ${i}/${PING_RETRY1} 次）…${NC}"
    if ping -I "$iface" -c 3 -W 2 "$gw" >/dev/null 2>&1; then ok "Ping 成功"; return 0; fi
    sleep 2
  done
  warn "前两次失败，等待 ${PING_DELAY_FINAL}s 后最终重试…"
  sleep "$PING_DELAY_FINAL"
  if ping -I "$iface" -c 3 -W 2 "$gw" >/dev/null 2>&1; then ok "延迟重试成功"; return 0; fi
  err "Ping 仍失败，请检查交换机 VLAN/SVI 或链路/生成树"
  return 1
}

list_phys_ifaces(){
  # 列出真实物理接口（排除桥、容器、虚拟等）
  ls /sys/class/net \
    | grep -Ev '^(lo|br.*|docker.*|veth.*|virbr.*|vnet.*|tap.*|tun.*|wg.*|zt.*|tailscale.*|nm-.*|bond.*|team.*|macvlan.*|ipvlan.*|sit.*|gre.*|gretap.*|bridge)$' \
    | sort
}

print_iface_menu(){
  local arr=("$@")
  echo -e "${CYAN}✅ 网卡列表（绿色=UP，黄色=未连接）：${NC}"
  local i=0
  for nic in "${arr[@]}"; do
    local st="$(cat /sys/class/net/${nic}/operstate 2>/dev/null || echo unknown)"
    if [[ "$st" == "up" ]]; then
      echo -e "  [${i}] ${GREEN}${nic}${NC}（UP）"
    elif [[ "$st" == "down" || "$st" == "no-carrier" ]]; then
      echo -e "  [${i}] ${YELLOW}${nic}${NC}（未连接）"
    else
      echo -e "  [${i}] ${nic}（${st})"
    fi
    i=$((i+1))
  done
}

detect_mode(){
  local mode="nm"
  if is_active NetworkManager; then
    mode="nm"
  elif is_active network; then
    mode="legacy"
  else
    # 默认用 NM（openEuler 22.03 标配）
    mode="nm"
  fi
  echo "$mode"
}

banner(){
  echo "============================================"
  echo -e " ${BOLD}🧠 openEuler 智能桥接 + VLAN 配置向导${NC}"
  echo "============================================"
}

# ---------- 检查/自愈/卸载 ----------
check_only(){
  echo -e "${YELLOW}🔍 进入检查模式（不会修改配置）${NC}"
  local bridges=$(nmcli -t -f NAME con show 2>/dev/null | grep -E '^br[0-9]+' || true)
  local direct_vlans=$(nmcli -t -f NAME,TYPE con show 2>/dev/null | awk -F: '$2 == "vlan" && $1 !~ /^br[0-9]+\./ {print $1}' || true)
  if [[ -z "${bridges}" && -z "${direct_vlans}" ]]; then warn "未检测到任何 Bridge/VLAN 连接（NetworkManager）"; fi
  for br in $bridges; do
    echo -e "\n${CYAN}桥接：${br}${NC}"
    nmcli -f GENERAL.STATE,GENERAL.DEVICES con show "$br" 2>/dev/null || true
    local vlans=$(nmcli -t -f NAME con show 2>/dev/null | grep -E "^${br}\.[0-9]+" || true)
    for v in $vlans; do
      echo "  └─ VLAN：$v"
      local dev=$(nmcli -t -f GENERAL.DEVICES con show "$v" | cut -d: -f2)
      local ip=$(nmcli -t -f IP4.ADDRESS con show "$v" | cut -d: -f2)
      local gw=$(nmcli -t -f IP4.GATEWAY con show "$v" | cut -d: -f2)
      echo "     设备：${dev:-$v}"
      echo "     IPv4：${ip:-无}"
      echo "     网关：${gw:-无}"
      [[ -n "$dev" && -n "$gw" ]] && {
        wait_until_ready "$dev" "${ip%%,*}" "$gw"
        ping_with_retry "$dev" "$gw" || true
      }
    done
  done
  for v in $direct_vlans; do
    local dev=$(nmcli -g connection.interface-name con show "$v" 2>/dev/null | head -n 1)
    local ip=$(nmcli -t -f IP4.ADDRESS con show "$v" 2>/dev/null | cut -d: -f2)
    local gw=$(nmcli -t -f IP4.GATEWAY con show "$v" 2>/dev/null | cut -d: -f2)
    local state=$(nmcli -t -f GENERAL.STATE con show "$v" 2>/dev/null | cut -d: -f2)
    echo "直连 VLAN：$v / state=${state:-unknown} / dev=${dev:-unknown} / ip=${ip:-无} / gw=${gw:-无}"
    [[ -n "$dev" && -n "$gw" && -d "/sys/class/net/$dev" ]] && ping_with_retry "$dev" "$gw" || true
  done
  ok "检查完成。"
}

auto_repair(){
  echo "============================================"
  echo -e " 🩺 桥接/VLAN 自愈模式（Auto Repair）"
  echo "============================================"
  local bridges=$(nmcli -t -f NAME con show 2>/dev/null | grep -E '^br[0-9]+' || true)
  local direct_vlans=$(nmcli -t -f NAME,TYPE con show 2>/dev/null | awk -F: '$2 == "vlan" && $1 !~ /^br[0-9]+\./ {print $1}' || true)
  [[ -z "$bridges" && -z "$direct_vlans" ]] && { warn "未发现 Bridge/VLAN 连接"; exit 0; }
  for br in $bridges; do
    echo -e "\n${CYAN}桥接：${br}${NC}"
    nmcli con up "$br" >/dev/null 2>&1 || true
    local vlans=$(nmcli -t -f NAME con show | grep -E "^${br}\.[0-9]+" || true)
    for v in $vlans; do
      nmcli con up "$v" >/dev/null 2>&1 || true
      local dev=$(nmcli -t -f GENERAL.DEVICES con show "$v" | cut -d: -f2)
      local ip=$(nmcli -t -f IP4.ADDRESS con show "$v" | cut -d: -f2)
      local gw=$(nmcli -t -f IP4.GATEWAY con show "$v" | cut -d: -f2)
      echo "  └─ $v / dev=${dev:-$v} / ip=${ip:-无} / gw=${gw:-无}"
      [[ -n "$dev" && -n "$gw" ]] && {
        wait_until_ready "$dev" "${ip%%,*}" "$gw"
        ping_with_retry "$dev" "$gw" || true
      }
      nmcli con mod "$v" connection.autoconnect yes >/dev/null 2>&1 || true
    done
  done
  for v in $direct_vlans; do
    local dev=$(nmcli -g connection.interface-name con show "$v" 2>/dev/null | head -n 1)
    local ip=$(nmcli -t -f IP4.ADDRESS con show "$v" 2>/dev/null | cut -d: -f2)
    local gw=$(nmcli -t -f IP4.GATEWAY con show "$v" 2>/dev/null | cut -d: -f2)
    echo "自愈直连 VLAN：$v / dev=${dev:-unknown} / ip=${ip:-无} / gw=${gw:-无}"
    nmcli con up "$v" || { warn "无法重新激活 $v，保留当前配置"; continue; }
    [[ -n "$dev" && -n "$gw" && -d "/sys/class/net/$dev" ]] && {
      wait_until_ready "$dev" "${ip%%,*}" "$gw"
      ping_with_retry "$dev" "$gw" || warn "网关暂不可达：$gw"
    }
    nmcli con mod "$v" connection.autoconnect yes >/dev/null 2>&1 || warn "无法启用 $v 自动连接"
  done
  ok "自愈完成。"
}

uninstall_all(){
  echo -e "${YELLOW}⚠ 执行卸载：删除脚本创建的 NM 连接与 ifcfg 文件（已备份）${NC}"
  mkdir -p "$BACKUP_DIR"
  # 备份并删 ifcfg
  if [[ -d "$IFCFG_DIR" ]]; then
    find "$IFCFG_DIR" -maxdepth 1 -type f -name "ifcfg-br*" -o -name "ifcfg-*.vlan" -o -name "ifcfg-*.206" 2>/dev/null \
      | while read -r f; do cp -a "$f" "$BACKUP_DIR/"; rm -f "$f"; done
  fi
  # 删除所有 brX / brX.Y NM 连接
  if have nmcli; then
    nmcli -t -f NAME con show | grep -E '^br[0-9]+(\.[0-9]+)?$' | while read -r n; do nmcli con delete "$n" || true; done
    nmcli -t -f NAME con show | grep -E '^-port$' | while read -r n; do nmcli con delete "$n" || true; done
  fi
  ok "已卸载（备份目录：$BACKUP_DIR）"
}

# ---------- 交互操作入口 ----------
if (( $# > 0 )); then err "此脚本不接受命令行参数，请在菜单中选择操作。"; exit 2; fi
(( EUID == 0 )) || { err "请使用 root 或 sudo 运行。"; exit 1; }
echo "Bridge/VLAN 操作： [1] 配置 [2] 检查并可自愈 [3] 自愈 [4] 卸载 [0] 退出"
read -r -p "请选择 [0-4]：" BRIDGE_ACTION
case "$BRIDGE_ACTION" in
  1) ;;
  2) check_only; read -r -p "如发现异常，是否继续自愈？[y/N]：" DO_REPAIR; [[ "$DO_REPAIR" =~ ^[Yy]$ ]] && auto_repair; exit 0 ;;
  3) auto_repair; exit 0 ;;
  4) read -r -p "卸载将删除脚本匹配的 Bridge/VLAN 连接和 ifcfg 文件，输入 UNINSTALL 确认：" UNINSTALL_CONFIRM; [[ "$UNINSTALL_CONFIRM" == UNINSTALL ]] || { warn "已取消卸载。"; exit 0; }; uninstall_all; exit 0 ;;
  0|'') echo "已退出。"; exit 0 ;;
  *) err "无效选择。"; exit 2 ;;
esac

# ---------- 主流程 ----------
clear
if is_active NetworkManager && ! is_active network; then
  ok "网络管理由 NetworkManager 独占。"
elif is_active network && ! is_active NetworkManager; then
  ok "网络管理由 legacy network.service 管理。"
else
  warn "检测到 NetworkManager 与 network.service 可能并存。建议选择一种模式使用。"
fi

banner

# 1) 选择网络栈模式
DETECTED_MODE="$(detect_mode)"
echo -e "检测到模式：${CYAN}${DETECTED_MODE}${NC}  可选：nm / legacy"
read -rp "请输入使用的模式（回车=默认 ${DETECTED_MODE}）： " MODE
MODE="${MODE:-$DETECTED_MODE}"
[[ "$MODE" != "nm" && "$MODE" != "legacy" ]] && { err "无效模式：$MODE"; exit 1; }

# 2) 列出物理网卡
mapfile -t ALL_IFACES < <(list_phys_ifaces)
if ((${#ALL_IFACES[@]} == 0)); then err "未检测到物理网卡"; exit 1; fi
print_iface_menu "${ALL_IFACES[@]}"
read -rp "请选择用作主口的网卡编号：" IDX
PHY="${ALL_IFACES[$IDX]:-}"
[[ -z "$PHY" ]] && { err "无效选择"; exit 1; }
ok "已选择网卡：$PHY"

# 3) 选择配置模式（桥接/直连）
echo -e "\n请选择配置模式："
echo -e "  [1] 桥接 VLAN（Bridge on VLAN） ${GREEN}（默认）${NC}"
echo -e "  [2] 直连 VLAN（Direct VLAN，无桥）"
read -rp "输入 1 或 2（回车=默认 1）： " MSEL
MSEL="${MSEL:-1}"
[[ "$MSEL" != "1" && "$MSEL" != "2" ]] && { err "无效选择"; exit 1; }

# 4) 基本参数
read -rp "请输入桥接名称（默认 br207）： " BR; BR="${BR:-br207}"
AUTO_VLAN="$(echo "$BR" | grep -Eo '[0-9]+' | tail -1)"; AUTO_VLAN="${AUTO_VLAN:-1}"
read -rp "请输入 VLAN ID（默认 ${AUTO_VLAN}）： " VLAN_ID; VLAN_ID="${VLAN_ID:-$AUTO_VLAN}"
read -rp "请输入 IP 地址/CIDR（例如 10.23.117.124/26）： " IPADDR
DEFAULT_GW="$(cidr_last_usable "$IPADDR")"
read -rp "自动计算网关为 ${DEFAULT_GW}，是否使用该地址？(Y/n): " ANS
if [[ "$ANS" =~ ^[nN]$ ]]; then read -rp "请输入自定义网关： " GATEWAY; else GATEWAY="$DEFAULT_GW"; fi
read -rp "请输入首选 DNS（默认 10.23.4.149）： " DNS1; DNS1="${DNS1:-10.23.4.149}"
read -rp "请输入备用 DNS（默认 10.23.4.150）： " DNS2; DNS2="${DNS2:-10.23.4.150}"

echo -e "\n${BOLD}配置摘要：${NC}
  模式：      ${MODE} / $([[ "$MSEL" == "1" ]] && echo '桥接 VLAN' || echo '直连 VLAN')
  网卡：      ${PHY}
  桥接名：    ${BR}
  VLAN ID：   ${VLAN_ID}
  IPv4：      ${IPADDR}
  网关：      ${GATEWAY}
  DNS：       ${DNS1}, ${DNS2}
"
read -rp "确认执行？(y/n): " OKGO
[[ "$OKGO" != "y" && "$OKGO" != "Y" ]] && { warn "已取消。"; exit 0; }

# 5) 执行：按模式分别处理
mkdir -p "$BACKUP_DIR"
if [[ "$MODE" == "nm" ]]; then
  # -------- NetworkManager 路径 --------
  # 清理旧连接
  nmcli -t -f NAME con show | grep -E "^${BR}(\.${VLAN_ID})?$" 2>/dev/null | while read -r n; do nmcli con delete "$n" || true; done
  nmcli -t -f NAME con show | grep -E "^${BR}-port$" 2>/dev/null | while read -r n; do nmcli con delete "$n" || true; done

  if [[ "$MSEL" == "1" ]]; then
    # 桥接 VLAN
    nmcli con add type bridge ifname "${BR}" con-name "${BR}" >/dev/null 2>&1 || true
    nmcli con mod "${BR}" bridge.stp no ipv4.method disabled ipv6.method ignore connection.autoconnect yes
    nmcli con add type ethernet ifname "${PHY}" master "${BR}" con-name "${BR}-port" >/dev/null 2>&1 || true
    nmcli con mod "${BR}-port" connection.autoconnect yes
    nmcli con add type vlan con-name "${BR}.${VLAN_ID}" dev "${BR}" id "${VLAN_ID}" >/dev/null 2>&1 || true
    nmcli con mod "${BR}.${VLAN_ID}" \
      ipv4.addresses "${IPADDR}" ipv4.gateway "${GATEWAY}" \
      ipv4.dns "${DNS1} ${DNS2}" ipv4.method manual \
      ipv6.method ignore connection.autoconnect yes
    nmcli con up "${BR}" >/dev/null 2>&1 || true
    nmcli con up "${BR}-port" >/dev/null 2>&1 || true
    nmcli con up "${BR}.${VLAN_ID}" >/dev/null 2>&1 || true

    wait_until_ready "${BR}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${BR}.${VLAN_ID}" "${GATEWAY}" || true

  else
    # 直连 VLAN（不建桥）
    nmcli -t -f NAME con show | grep -E "^${PHY}\.${VLAN_ID}$" 2>/dev/null && nmcli con delete "${PHY}.${VLAN_ID}" || true
    nmcli con add type vlan con-name "${PHY}.${VLAN_ID}" dev "${PHY}" id "${VLAN_ID}" >/dev/null 2>&1 || true
    nmcli con mod "${PHY}.${VLAN_ID}" \
      ipv4.addresses "${IPADDR}" ipv4.gateway "${GATEWAY}" \
      ipv4.dns "${DNS1} ${DNS2}" ipv4.method manual \
      ipv6.method ignore connection.autoconnect yes
    nmcli con up "${PHY}.${VLAN_ID}" >/dev/null 2>&1 || true

    wait_until_ready "${PHY}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${PHY}.${VLAN_ID}" "${GATEWAY}" || true
  fi

else
  # -------- legacy network.service 路径（ifcfg）--------
  # 备份并清理旧文件（只清理相关名）
  for f in "$IFCFG_DIR/ifcfg-${BR}" "$IFCFG_DIR/ifcfg-${BR}-port" \
           "$IFCFG_DIR/ifcfg-${BR}.${VLAN_ID}" "$IFCFG_DIR/ifcfg-${PHY}.${VLAN_ID}"; do
    [[ -f "$f" ]] && { cp -a "$f" "$BACKUP_DIR/"; rm -f "$f"; }
  done

  if [[ "$MSEL" == "1" ]]; then
    # 桥接 VLAN：br + port + br.VID
    cat >"$IFCFG_DIR/ifcfg-${BR}" <<EOF
TYPE=Bridge
NAME=${BR}
DEVICE=${BR}
ONBOOT=yes
BOOTPROTO=none
STP=off
DELAY=0
IPV6INIT=no
EOF

    cat >"$IFCFG_DIR/ifcfg-${BR}-port" <<EOF
TYPE=Ethernet
NAME=${BR}-port
DEVICE=${PHY}
ONBOOT=yes
BOOTPROTO=none
BRIDGE=${BR}
IPV6INIT=no
EOF

    cat >"$IFCFG_DIR/ifcfg-${BR}.${VLAN_ID}" <<EOF
TYPE=Vlan
NAME=${BR}.${VLAN_ID}
DEVICE=${BR}.${VLAN_ID}
PHYSDEV=${BR}
VLAN=yes
ONBOOT=yes
BOOTPROTO=none
IPADDR=${IPADDR%%/*}
PREFIX=${IPADDR##*/}
GATEWAY=${GATEWAY}
DNS1=${DNS1}
DNS2=${DNS2}
IPV6INIT=no
EOF

    restart_legacy_network || { ifup "${BR}" || true; ifup "${BR}.${VLAN_ID}" || true; }

    wait_until_ready "${BR}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${BR}.${VLAN_ID}" "${GATEWAY}" || true

  else
    # 直连 VLAN：PHY.VID
    cat >"$IFCFG_DIR/ifcfg-${PHY}.${VLAN_ID}" <<EOF
TYPE=Vlan
NAME=${PHY}.${VLAN_ID}
DEVICE=${PHY}.${VLAN_ID}
PHYSDEV=${PHY}
VLAN=yes
ONBOOT=yes
BOOTPROTO=none
IPADDR=${IPADDR%%/*}
PREFIX=${IPADDR##*/}
GATEWAY=${GATEWAY}
DNS1=${DNS1}
DNS2=${DNS2}
IPV6INIT=no
EOF

    restart_legacy_network || { ifup "${PHY}.${VLAN_ID}" || true; }

    wait_until_ready "${PHY}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${PHY}.${VLAN_ID}" "${GATEWAY}" || true
  fi
fi

echo
ok "完成。建议测试："
if [[ "$MSEL" == "1" ]]; then
  echo "  ping -I ${BR}.${VLAN_ID} ${GATEWAY}"
else
  echo "  ping -I ${PHY}.${VLAN_ID} ${GATEWAY}"
fi
echo "（若偶发第一次失败，脚本已加入延迟重试，通常 3~5 秒后稳定）"

# #!/bin/bash
# # =========================================================
# # openEuler 智能 Bridge + VLAN 配置脚本 (r3, 2025-10-31)
# # 作者：Wise_ice
# # 功能：
# #   ✓ 交互式选择模式（直连 VLAN / 桥接在 VLAN 上）
# #   ✓ 自动清理旧 ifcfg 文件与 NM 冲突连接
# #   ✓ 自动禁用 IPv6、STP
# #   ✓ 从 CIDR 自动计算网关（最后一可用）
# #   ✓ 自动检测接口 UP 状态 + Ping 检查
# # =========================================================
#
# set -euo pipefail
# RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
# ok(){ echo -e "${GREEN}✔ $1${NC}"; }
# warn(){ echo -e "${YELLOW}⚠ $1${NC}"; }
# err(){ echo -e "${RED}✘ $1${NC}" >&2; }
#
# READY_TIMEOUT=10
#
# cidr_last_usable() {
#   local ipcidr="$1"; IFS='/' read -r ip pre <<<"$ipcidr"
#   IFS='.' read -r a b c d <<<"$ip"
#   local mask=$((0xffffffff << (32 - pre) & 0xffffffff))
#   local n=$(( (a<<24) + (b<<16) + (c<<8) + d ))
#   local net=$(( n & mask )); local bcast=$(( net | (~mask & 0xffffffff) ))
#   local gw=$(( bcast - 1 ))
#   printf "%d.%d.%d.%d" $(( (gw>>24)&255 )) $(( (gw>>16)&255 )) $(( (gw>>8)&255 )) $(( gw&255 ))
# }
#
# ping_with_retry(){
#   local iface="$1" gw="$2"
#   for i in {1..3}; do
#     echo -e "${YELLOW}Ping ${gw} via ${iface} (try $i)...${NC}"
#     if ping -I "$iface" -c 2 -W 2 "$gw" >/dev/null 2>&1; then ok "Ping 成功"; return 0; fi
#     sleep 2
#   done
#   err "Ping ${gw} 失败"; return 1
# }
#
# wait_until_ready(){
#   local iface="$1"
#   for i in $(seq 1 $READY_TIMEOUT); do
#     [[ "$(cat /sys/class/net/${iface}/operstate 2>/dev/null || true)" == "up" ]] && return 0
#     echo -ne "${YELLOW}等待 ${iface} up...（${i}/${READY_TIMEOUT}s）\r${NC}"
#     sleep 1
#   done
#   echo; err "${iface} 未能在 ${READY_TIMEOUT}s 内就绪"; return 1
# }
#
# # ---------- 主体 ----------
# echo "============================================"
# echo " 🧠 openEuler 智能 Bridge + VLAN 配置向导"
# echo "============================================"
#
# # 检查 NetworkManager
# if ! systemctl is-active --quiet NetworkManager; then
#   warn "NetworkManager 未运行，正在启动..."
#   systemctl enable --now NetworkManager >/dev/null 2>&1
# fi
# ok "NetworkManager 正常运行"
#
# # 检测物理网卡
# mapfile -t IFACES < <(ls /sys/class/net | grep -Ev '^(lo|br|veth|docker|virbr|tap|tun|wg)')
# echo "✅ 网卡列表："
# for i in "${!IFACES[@]}"; do
#   state=$(cat /sys/class/net/${IFACES[$i]}/operstate 2>/dev/null)
#   [[ "$state" == "up" ]] && color=$GREEN || color=$YELLOW
#   echo -e "  [$i] ${color}${IFACES[$i]}${NC} (${state})"
# done
# read -p "请选择主网卡编号：" IDX
# PHY=${IFACES[$IDX]:-}
# [[ -z "$PHY" ]] && { err "无效选择"; exit 1; }
#
# # 模式选择
# echo -e "\n${YELLOW}请选择模式：${NC}"
# echo "  [1] Bridge-on-VLAN（桥接在 VLAN 上，供虚拟机使用）"
# echo "  [2] Direct-VLAN（物理口直连 VLAN，无桥接）"
# read -p "输入模式编号 [1/2, 默认1]：" MODE; MODE=${MODE:-1}
#
# read -p "请输入 VLAN ID（默认 206）：" VLAN_ID; VLAN_ID=${VLAN_ID:-206}
# read -p "请输入 IP 地址/CIDR（如 10.23.117.124/26）：" IPADDR
# DEFAULT_GW="$(cidr_last_usable "$IPADDR")"
# read -p "自动计算网关为 ${DEFAULT_GW}，是否使用该地址？(Y/n): " ANS
# [[ "$ANS" =~ ^[nN]$ ]] && read -p "请输入自定义网关：" GATEWAY || GATEWAY="$DEFAULT_GW"
# read -p "请输入 DNS（默认 10.23.4.149）：" DNS1; DNS1=${DNS1:-10.23.4.149}
#
# # 清理旧配置
# echo -e "\n${YELLOW}=== 清理旧配置 ===${NC}"
# NET_DIR=/etc/sysconfig/network-scripts
# mkdir -p "$NET_DIR/backup-smartbridge"
# for f in "$NET_DIR"/ifcfg-*; do
#   [[ -f "$f" ]] && grep -Eq "$PHY|br" "$f" && mv "$f" "$NET_DIR/backup-smartbridge/"
# done
# for c in $(nmcli -t -f NAME con show | grep -E "$PHY|br"); do nmcli con delete "$c" >/dev/null 2>&1 || true; done
# ok "旧配置已清理"
#
# # 禁 IPv6 + STP
# sysctl -w net.ipv6.conf.all.disable_ipv6=1 >/dev/null 2>&1
# sysctl -w net.ipv6.conf.default.disable_ipv6=1 >/dev/null 2>&1
#
# # ========= 模式 1：Bridge-on-VLAN =========
# if [[ "$MODE" == "1" ]]; then
#   BR="br${VLAN_ID}"
#   echo -e "\n${YELLOW}=== 创建 Bridge-on-VLAN 模式 ===${NC}"
#   nmcli con add type bridge ifname "$BR" con-name "$BR" >/dev/null
#   nmcli con mod "$BR" ipv4.method disabled bridge.stp no connection.autoconnect yes
#   nmcli con add type ethernet ifname "$PHY" master "$BR" con-name "${BR}-port" >/dev/null
#   nmcli con mod "${BR}-port" connection.autoconnect yes
#   nmcli con add type vlan con-name "${BR}.${VLAN_ID}" dev "$BR" id "$VLAN_ID" >/dev/null
#   nmcli con mod "${BR}.${VLAN_ID}" ipv4.method manual ipv4.addresses "$IPADDR" \
#     ipv4.gateway "$GATEWAY" ipv4.dns "$DNS1" connection.autoconnect yes
#
#   nmcli con up "$BR" >/dev/null; nmcli con up "${BR}-port" >/dev/null; nmcli con up "${BR}.${VLAN_ID}" >/dev/null
#   wait_until_ready "${BR}.${VLAN_ID}"
#   ping_with_retry "${BR}.${VLAN_ID}" "$GATEWAY"
#
#   ok "Bridge-on-VLAN 模式完成。接口：${BR}.${VLAN_ID}"
#
# # ========= 模式 2：Direct-VLAN =========
# elif [[ "$MODE" == "2" ]]; then
#   echo -e "\n${YELLOW}=== 创建 Direct-VLAN 模式 ===${NC}"
#   nmcli con add type vlan con-name "${PHY}.${VLAN_ID}" dev "$PHY" id "$VLAN_ID" >/dev/null
#   nmcli con mod "${PHY}.${VLAN_ID}" ipv4.method manual ipv4.addresses "$IPADDR" \
#     ipv4.gateway "$GATEWAY" ipv4.dns "$DNS1" connection.autoconnect yes
#   nmcli con up "${PHY}.${VLAN_ID}" >/dev/null
#   wait_until_ready "${PHY}.${VLAN_ID}"
#   ping_with_retry "${PHY}.${VLAN_ID}" "$GATEWAY"
#   ok "Direct-VLAN 模式完成。接口：${PHY}.${VLAN_ID}"
#
# else
#   err "未知模式：$MODE"
#   exit 1
# fi
#
# echo -e "\n${GREEN}🎯 配置完成。${NC}"
# echo "============================================"
