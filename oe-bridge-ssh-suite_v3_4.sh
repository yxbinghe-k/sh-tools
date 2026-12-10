#!/usr/bin/env bash
# oe-bridge-ssh-suite_v3_4.sh
# 全量合并 + 稳定性强化 + 台账报告 + 颜色高亮（接口可达性）
# 兼容：openEuler/RHEL/CentOS + Ubuntu + Debian 全系列
# 注意：所有外部命令均“先检测后调用”，不通再降级；检测/操作均生成执行台账。

set -Euo pipefail

# --------------------------- 颜色/样式（自动降级） ---------------------------
if command -v tput >/dev/null 2>&1 && [ -t 1 ]; then
  ncolors=$(tput colors 2>/dev/null || echo 0)
else
  ncolors=0
fi
if [ "$ncolors" -ge 8 ]; then
  RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BLUE='\033[0;34m'; BOLD='\033[1m'; DIM='\033[2m'; NC='\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; CYAN=''; BLUE=''; BOLD=''; DIM=''; NC=''
fi
ok(){   echo -e "${GREEN}✔ $*${NC}"; }
warn(){ echo -e "${YELLOW}⚠ $*${NC}"; }
err(){  echo -e "${RED}✘ $*${NC}" >&2; }
info(){ echo -e "${CYAN}ℹ $*${NC}"; }
press_enter(){ echo; read -r -p "（按回车返回上级菜单）" _ || true; }

announce(){
  echo "----------------------------------------------------------------------"
  echo -e "  ${BOLD}$*${NC}"
  echo "----------------------------------------------------------------------"
}

banner(){
  local subtitle="${1:-}"
  echo "======================================================================"
  echo -e "  ${BOLD}🧠  openEuler / Ubuntu / Debian 智能桥接 + VLAN 与 SSH 动态转发 / SELinux 配置向导${NC}"
  if [[ -n "$subtitle" ]]; then
    echo -e "      当前模块：${BOLD}${subtitle}${NC}"
  fi
  echo "======================================================================"
}

# --------------------------- 工作区/原脚本注入 ---------------------------
WORKDIR="/tmp/oe-bridge-ssh-suite"
LOG_TXT="/tmp/bridge_ssh_report.log"
LOG_JSON="/tmp/bridge_ssh_report.json"
if [[ -e "$WORKDIR" && ( ! -d "$WORKDIR" || -L "$WORKDIR" || ! -O "$WORKDIR" ) ]]; then
  echo "拒绝使用非当前用户拥有的工作目录或符号链接：$WORKDIR" >&2
  exit 1
fi
mkdir -m 700 -p "$WORKDIR"
chmod 700 "$WORKDIR"
touch "$LOG_TXT" || true

SSH_MGR_ORIG="$WORKDIR/ssh-manager.orig.sh"
XSW_ORIG="$WORKDIR/Xsw-install_v5.orig.sh"

cat > "$SSH_MGR_ORIG" <<'ORIG_A'
#!/bin/bash
# unified-net-ssh-manager_v7_9.sh — 专业报告版（无 Emoji 报告 + 彩色高亮 + 版式修复）
set -euo pipefail
VERSION="v7.9"
REPORT_DIR="/root/net-ssh-report"; mkdir -p "$REPORT_DIR" 2>/dev/null || true

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; DIM='\033[2m'; NC='\033[0m'
ok(){   printf "%b\n" "${GREEN}✔ $*${NC}"; }
warn(){ printf "%b\n" "${YELLOW}⚠ $*${NC}"; }
have(){ command -v "$1" >/dev/null 2>&1; }
now_ts(){ date "+%Y%m%d-%H%M%S"; }
tcmd(){ local t="$1"; shift; if have timeout; then timeout --preserve-status "$t" "$@" 2>/dev/null; else "$@" 2>/dev/null; fi }

TMP_DIR="$(mktemp -d /tmp/unified-net-ssh.XXXXXX)"; trap 'rm -rf "$TMP_DIR"' EXIT
SB_FILE="$TMP_DIR/smart-bridge.sh"; SSH_FILE="$TMP_DIR/ssh_forward_manager.sh"
cat >"$SB_FILE" <<'SB_EOF'
#!/bin/bash
# =========================================================
# smart-bridge.sh.r6 — openEuler 智能 Bridge + VLAN 自动配置脚本
# 作者：Wise_ice（2025-11-01）
# ✅ 支持 NetworkManager / legacy 双模式自动识别
# ✅ 可交互选择「桥接 VLAN」或「直连 VLAN」
# ✅ 自动备份 / 清理旧 ifcfg
# ✅ 含 check-only / auto-repair / uninstall
# ✅ 统一 wait + ping 自愈逻辑
# ✅ 网卡列表显示当前 IPv4
# ✅ 完整结尾总结 输出
# =========================================================
set -euo pipefail

# ---------- 样式 ----------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
ok(){   echo -e "${GREEN}✔ $*${NC}"; }
warn(){ echo -e "${YELLOW}⚠ $*${NC}"; }
err(){  echo -e "${RED}✘ $*${NC}" >&2; }

READY_TIMEOUT="${READY_TIMEOUT:-12}"
PING_RETRY1=2
PING_DELAY_FINAL=5

IFCFG_DIR="/etc/sysconfig/network-scripts"
BACKUP_DIR="/root/ifcfg-backup-$(date +%Y%m%d-%H%M%S)"

# ---------- 公共工具 ----------
is_active(){ systemctl is-active --quiet "$1"; }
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
    ip addr show "$iface" 2>/dev/null | grep -q "inet ${ipcidr%%/*}/" && got_ip=0 || got_ip=1
    if [[ "$st" == "up" && $got_ip -eq 0 ]]; then
      ok "接口 ${iface} 已就绪（state=UP，IP 已配置）"
      break
    fi
    echo -ne "${YELLOW}等待 ${iface} 就绪…（${sec}/${READY_TIMEOUT}s）\r${NC}"
    sleep 1; sec=$((sec+1))
  done
  echo -ne "\r\033[0K"
  have arping && arping -I "$iface" -c 1 -w 2 "$gw" >/dev/null 2>&1 || true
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

# ---------- 网卡列表 ----------
list_phys_ifaces(){
  # 列出可用接口：物理 + VLAN（含 brX.Y，但排除裸 brX）
  ls /sys/class/net \
    | grep -Ev '^(lo|docker.*|veth.*|virbr.*|vnet.*|tap.*|tun.*|wg.*|zt.*|tailscale.*|nm-.*|bond.*|team.*|macvlan.*|ipvlan.*|sit.*|gre.*|gretap.*|br[0-9]+$)' \
    | sort
}

print_iface_menu(){
  local arr=("$@")
  echo -e "${CYAN}✅ 网卡列表（绿色=UP，黄色=未连接）：${NC}"
  local i=0
  for nic in "${arr[@]}"; do
    local st="$(cat /sys/class/net/${nic}/operstate 2>/dev/null || echo unknown)"
    local ip4="$(ip -4 addr show "$nic" 2>/dev/null | awk '/inet /{print $2}' | head -n1)"
    [[ -z "$ip4" ]] && ip4="无IP"
    if [[ "$st" == "up" ]]; then
      echo -e "  [${i}] ${GREEN}${nic}${NC}（UP） — ${ip4}"
    elif [[ "$st" == "down" || "$st" == "no-carrier" ]]; then
      echo -e "  [${i}] ${YELLOW}${nic}${NC}（未连接） — ${ip4}"
    else
      echo -e "  [${i}] ${nic}（${st}) — ${ip4}"
    fi
    i=$((i+1))
  done
}

detect_mode(){
  local mode="nm"
  if is_active NetworkManager; then mode="nm"
  elif is_active network; then mode="legacy"
  else mode="nm"; fi
  echo "$mode"
}

banner(){
  echo "===================================================="
  echo -e " ${BOLD}🧠 openEuler 智能桥接 + VLAN 配置向导${NC}"
  echo "===================================================="
}

# ---------- 检查 / 自愈 / 卸载 ----------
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
      [[ -n "$dev" && -n "$gw" && -d "/sys/class/net/$dev" ]] && {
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
      nmcli con mod "$v" ipv6.method ignore >/dev/null 2>&1 || true
      local dev=$(nmcli -t -f GENERAL.DEVICES con show "$v" | cut -d: -f2)
      local ip=$(nmcli -t -f IP4.ADDRESS con show "$v" | cut -d: -f2)
      local gw=$(nmcli -t -f IP4.GATEWAY con show "$v" | cut -d: -f2)
      echo "  └─ $v / dev=${dev:-$v} / ip=${ip:-无} / gw=${gw:-无}"
      [[ -n "$dev" && -n "$gw" && -d "/sys/class/net/$dev" ]] && {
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
  if [[ -d "$IFCFG_DIR" ]]; then
    find "$IFCFG_DIR" -maxdepth 1 -type f \( -name "ifcfg-br*" -o -name "ifcfg-*.vlan" -o -name "ifcfg-*.206" \) \
      -exec cp -a {} "$BACKUP_DIR"/ \; -exec rm -f {} \;
  fi
  if have nmcli; then
    nmcli -t -f NAME con show | grep -E '^br[0-9]+(\.[0-9]+)?$' | while read -r n; do nmcli con delete "$n" || true; done
    nmcli -t -f NAME con show | grep -E '^-port$' | while read -r n; do nmcli con delete "$n" || true; done
  fi
  ok "已卸载（备份目录：$BACKUP_DIR）"
}

# ---------- 交互检查 / 自愈入口 ----------
if (( $# > 0 )); then
  err "此向导不接受命令行参数，请在菜单中选择操作。"
  exit 2
fi
echo "Bridge/VLAN 操作： [1] 配置 [2] 检查并可自愈 [3] 自愈 [4] 卸载 [0] 退出"
read -r -p "请选择 [0-4]：" BRIDGE_ACTION
case "$BRIDGE_ACTION" in
  1) ;;
  2) check_only; read -r -p "若发现异常，是否继续自愈？[y/N]：" DO_REPAIR; [[ "$DO_REPAIR" =~ ^[Yy]$ ]] && auto_repair; exit 0 ;;
  3) auto_repair; exit 0 ;;
  4) uninstall_all; exit 0 ;;
  0|'') echo "已退出。"; exit 0 ;;
  *) err "无效选择。"; exit 2 ;;
esac

# ---------- 主流程 ----------
clear
mkdir -p "$IFCFG_DIR"
if is_active NetworkManager && ! is_active network; then
  ok "网络管理由 NetworkManager 独占。"
elif is_active network && ! is_active NetworkManager; then
  ok "网络管理由 legacy network.service 管理。"
else
  warn "检测到 NetworkManager 与 network.service 并存，建议仅保留一种。"
fi

banner

DETECTED_MODE="$(detect_mode)"
echo -e "检测到模式：${CYAN}${DETECTED_MODE}${NC}  可选：nm / legacy"
read -rp "请输入使用的模式（回车=默认 ${DETECTED_MODE}）： " MODE
MODE="${MODE:-$DETECTED_MODE}"
[[ "$MODE" != "nm" && "$MODE" != "legacy" ]] && { err "无效模式：$MODE"; exit 1; }

mapfile -t ALL_IFACES < <(list_phys_ifaces)
if ((${#ALL_IFACES[@]} == 0)); then err "未检测到网卡"; exit 1; fi
print_iface_menu "${ALL_IFACES[@]}"
read -rp "请选择用作主口的网卡编号：" IDX
PHY="${ALL_IFACES[$IDX]:-}"
[[ -z "$PHY" ]] && { err "无效选择"; exit 1; }
ok "已选择网卡：$PHY"

echo -e "\n请选择配置模式："
echo -e "  [1] 桥接 VLAN（Bridge on VLAN） ${GREEN}（默认）${NC}"
echo -e "  [2] 直连 VLAN（Direct VLAN，无桥）"
read -rp "输入 1 或 2（回车=默认 1）： " MSEL
MSEL="${MSEL:-1}"
[[ "$MSEL" != "1" && "$MSEL" != "2" ]] && { err "无效选择"; exit 1; }

read -rp "请输入桥接名称（默认 br207）： " BR; BR="${BR:-br207}"
AUTO_VLAN="$(echo "$BR" | grep -Eo '[0-9]+' | tail -1)"; AUTO_VLAN="${AUTO_VLAN:-1}"
read -rp "请输入 VLAN ID（默认 ${AUTO_VLAN}）： " VLAN_ID; VLAN_ID="${VLAN_ID:-$AUTO_VLAN}"
read -rp "请输入 IP 地址/CIDR（例如 10.23.117.124/26）： " IPADDR
[[ "$IPADDR" =~ / ]] || { err "IP 地址必须包含 CIDR（如 /24）"; exit 1; }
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
[[ "$OKGO" != [yY] ]] && { warn "已取消。"; exit 0; }

mkdir -p "$BACKUP_DIR"

# ---------- 执行 ----------
if [[ "$MODE" == "nm" ]]; then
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
      ipv4.dns "${DNS1} ${DNS2}" ipv4.method manual ipv6.method ignore connection.autoconnect yes
    nmcli con up "${BR}" >/dev/null 2>&1 || true; sleep 1
    nmcli con up "${BR}-port" >/dev/null 2>&1 || true; sleep 1
    nmcli con up "${BR}.${VLAN_ID}" >/dev/null 2>&1 || true
    wait_until_ready "${BR}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${BR}.${VLAN_ID}" "${GATEWAY}" || true
  else
    # 直连 VLAN
    nmcli -t -f NAME con show | grep -E "^${PHY}\.${VLAN_ID}$" 2>/dev/null && nmcli con delete "${PHY}.${VLAN_ID}" || true
    nmcli con add type vlan con-name "${PHY}.${VLAN_ID}" dev "${PHY}" id "${VLAN_ID}" >/dev/null 2>&1 || true
    nmcli con mod "${PHY}.${VLAN_ID}" \
      ipv4.addresses "${IPADDR}" ipv4.gateway "${GATEWAY}" \
      ipv4.dns "${DNS1} ${DNS2}" ipv4.method manual ipv6.method ignore connection.autoconnect yes
    nmcli con up "${PHY}.${VLAN_ID}" >/dev/null 2>&1 || true
    wait_until_ready "${PHY}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${PHY}.${VLAN_ID}" "${GATEWAY}" || true
  fi

else
  # legacy network.service
  for f in "$IFCFG_DIR/ifcfg-${BR}" "$IFCFG_DIR/ifcfg-${BR}-port" \
           "$IFCFG_DIR/ifcfg-${BR}.${VLAN_ID}" "$IFCFG_DIR/ifcfg-${PHY}.${VLAN_ID}"; do
    [[ -f "$f" ]] && { cp -a "$f" "$BACKUP_DIR/"; rm -f "$f"; }
  done

  if [[ "$MSEL" == "1" ]]; then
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

    systemctl restart network || { ifup "${BR}" || true; ifup "${BR}.${VLAN_ID}" || true; }
    wait_until_ready "${BR}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${BR}.${VLAN_ID}" "${GATEWAY}" || true
  else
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
    systemctl restart network || { ifup "${PHY}.${VLAN_ID}" || true; }
    wait_until_ready "${PHY}.${VLAN_ID}" "${IPADDR}" "${GATEWAY}"
    ping_with_retry "${PHY}.${VLAN_ID}" "${GATEWAY}" || true
  fi
fi

# ---------- 收尾总结 ----------
echo
ok "配置完成 ✅"
echo "============================================"
echo -e "${GREEN}执行总结：${NC}"
echo -e "模式： $([[ "$MSEL" == "1" ]] && echo '桥接 VLAN (Bridge)' || echo '直连 VLAN (Direct)')"
echo -e "接口： $([[ "$MSEL" == "1" ]] && echo "${BR}.${VLAN_ID}" || echo "${PHY}.${VLAN_ID}")"
echo -e "IPv4： ${IPADDR}"
echo -e "网关： ${GATEWAY}"
echo -e "DNS：   ${DNS1}, ${DNS2}"
echo "============================================"


SB_EOF
chmod +x "$SB_FILE"
cat >"$SSH_FILE" <<'SSH_EOF'
#!/bin/bash
# =========================================================
# SSH Dynamic Forwarding Manager (v6.3 - ble.sh Compatible, Full Features)
# 作者: Wise-ice (for wise user)
#
# 特性:
#   • --silent-auto   全自动无交互（按推荐值执行，核心目标=转发成功）
#   • --check-only    仅检测，不修改
#   • --json          结尾将报告以 JSON 输出到 stdout
#   • --json-path F   另存 JSON 报告到文件
#   • --log / --no-log   开/关日志（默认开）
#   • --log-path F    指定日志文件路径（默认 /var/log/ssh_forward_manager.log）
#   • 交互流程全部 5 秒无操作采用“推荐默认值”
#   • 物理链路/虚拟网卡标注，出口网卡选择
#   • 结束输出详细修改清单（含 restore）、JSON 报告
#
# 兼容说明:
#   • 移除了 set -e，仅保留 set -u + pipefail，兼容 ble.sh（不再出现 [ble: exit 1]）
#   • 检测类分支对常见非0返回（如 grep 无匹配）宽容处理
# =========================================================

# 宽容安全设置（兼容 ble.sh）
set -u
set -o pipefail

# ---------- 全局变量 ----------
CONFIG="/etc/ssh/sshd_config"
BACKUP_DIR="/etc/ssh/backup"
LOG_FILE="/var/log/ssh_forward_manager.log"
TS="$(date +%Y%m%d-%H%M%S)"
BACKUP_FILE="$BACKUP_DIR/sshd_config.bak.$TS"

JSON_OUT=false
JSON_PATH=""
SILENT_AUTO=false
ENABLE_LOG=true
MODE=""                 # 交互模式: auto-fix / manual-fix / disable / restore
NONINTERACTIVE=false    # 给 prompt_with_timeout 判断是否直接取默认
SEL_IFACE=""            # 选择的出口网卡

mkdir -p "$BACKUP_DIR"

# ---------- 颜色 ----------
GREEN=$(tput setaf 2 2>/dev/null || true)
YELLOW=$(tput setaf 3 2>/dev/null || true)
CYAN=$(tput setaf 6 2>/dev/null || true)
RED=$(tput setaf 1 2>/dev/null || true)
BOLD=$(tput bold 2>/dev/null || true)
RESET=$(tput sgr0 2>/dev/null || true)

# ---------- 报告存储 ----------
declare -a OP_REPORT=()
declare -A JSON_KV
declare -a JSON_BOOL_REPORT=()

report(){ OP_REPORT+=("$*"); $ENABLE_LOG && echo "$(date '+%F %T') | $*" >> "$LOG_FILE"; }
_json_escape(){ echo -n "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
jset(){ JSON_KV["$1"]="$2"; }
jadd_bool(){ # name, status, action
  JSON_BOOL_REPORT+=("{\"name\":\"$(_json_escape "$1")\",\"status\":\"$(_json_escape "$2")\",\"action\":\"$(_json_escape "$3")\"}")
}
_emit_json(){
  local i
  echo -n "{"
  echo -n "\"timestamp\":\"$(_json_escape "$(date '+%F %T')")\""
  for k in "${!JSON_KV[@]}"; do
    echo -n ",\"$(_json_escape "$k")\":\"$(_json_escape "${JSON_KV[$k]}")\""
  done
  echo -n ",\"booleans\":["
  for i in "${!JSON_BOOL_REPORT[@]}"; do
    [[ $i -gt 0 ]] && echo -n ","
    echo -n "${JSON_BOOL_REPORT[$i]}"
  done
  echo -n "],\"report\":["
  for i in "${!OP_REPORT[@]}"; do
    [[ $i -gt 0 ]] && echo -n ","
    echo -n "\"$(_json_escape "${OP_REPORT[$i]}")\""
  done
  echo -n "]}"
}

# ---------- CLI 解析 ----------
while (( "$#" )); do
  case "$1" in
    --check-only) MODE="check-only" ;;
    --silent-auto) SILENT_AUTO=true; NONINTERACTIVE=true; MODE="auto-fix" ;;
    --json) JSON_OUT=true ;;
    --json-path) shift; JSON_PATH="${1:-}";;
    --no-log) ENABLE_LOG=false ;;
    --log) ENABLE_LOG=true ;;
    --log-path) shift; LOG_FILE="${1:-/var/log/ssh_forward_manager.log}";;
    *) ;; # 忽略未知参数（宽容）
  esac
  shift || true
done

# ---------- 日志初始化 ----------
if $ENABLE_LOG; then
  mkdir -p "$(dirname "$LOG_FILE")" && touch "$LOG_FILE" || ENABLE_LOG=false
  $ENABLE_LOG && {
    echo -e "\n──────────────────────────────────────────" >> "$LOG_FILE"
    echo "📜 [$(date '+%F %T')] 启动 SSH Forward Manager v6.3" >> "$LOG_FILE"
  }
fi

# ---------- 工具 ----------
need_root(){ [ "$EUID" -ne 0 ] && { echo -e "${RED}需要root权限运行。${RESET}"; exit 1; }; }

prompt_with_timeout(){ # prompt default timeout
  local p="$1" def="$2" t="${3:-5}" a
  if $NONINTERACTIVE; then echo "$def"; return 0; fi
  read -t "$t" -p "$p" a || a="$def"; echo "$a"
}

confirm(){
  local answer
  read -r -p "确认执行此项修改？(y/N): " answer
  [[ "$answer" =~ ^[Yy]$ ]]
}

backup_config(){
  [ -f "$CONFIG" ] || { echo "❌ SSH 配置文件不存在：$CONFIG"; return 1; }
  cp -a "$CONFIG" "$BACKUP_FILE" 2>/dev/null || { echo "❌ SSH 配置备份失败，已取消修改。"; return 1; }
  echo -e "🗂️  已备份 SSH 配置到: ${BOLD}${BACKUP_FILE}${RESET}"
  report "备份创建: $BACKUP_FILE"
  jset "backup_file" "$BACKUP_FILE"
}

restart_sshd(){
  echo -e "🔄  验证并重载 SSH 服务..."
  if ! sshd -t 2>/dev/null; then
    echo -e "${YELLOW}⚠ sshd 配置校验失败，取消服务重载。${RESET}"
    report "sshd 配置校验失败，未重载服务"
  elif systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null; then
    report "重载 sshd 成功"
  else
    echo -e "${YELLOW}⚠ 重载 sshd/ssh 失败；未执行强制重启，请手动检查。${RESET}"
    report "重载 sshd 失败"
    # 宽容：不强制退出，以便报告能输出
  fi
}

is_virtual_iface(){ [[ "$1" =~ ^(lo|virbr|docker|br|veth|tun|tap) ]]; }

pick_default_interface(){ # silent-auto 选择默认出口
  local dev
  dev=$(ip route get 1.1.1.1 2>/dev/null | awk '/dev/{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1);break}}' | head -n1)
  [ -n "${dev:-}" ] && echo "$dev" || ip -o link show | awk -F': ' '!/lo/{print $2;exit}'
}

# ---------- 配置修改 ----------
fix_ssh_forwarding(){
  local effective_allow effective_tunnel
  [[ -f "$CONFIG" ]] || { echo "❌ SSH 配置文件不存在：$CONFIG"; return 1; }
  backup_config || return 1
  sed -i '/^[# ]*AllowTcpForwarding/d;/^[# ]*PermitTunnel/d' "$CONFIG" 2>/dev/null || true
  { echo; echo "AllowTcpForwarding yes"; echo "PermitTunnel yes"; } >> "$CONFIG"
  if ! sshd -t -f "$CONFIG"; then
    echo "❌ sshd 配置校验失败，正在恢复备份。"
    cp -a "$BACKUP_FILE" "$CONFIG"
    return 1
  fi
  effective_allow=$(sshd -T -f "$CONFIG" 2>/dev/null | awk '$1=="allowtcpforwarding"{print $2; exit}')
  effective_tunnel=$(sshd -T -f "$CONFIG" 2>/dev/null | awk '$1=="permittunnel"{print $2; exit}')
  if [[ "$effective_allow" != "yes" || "$effective_tunnel" != "yes" ]]; then
    echo "❌ sshd 生效配置未启用所需转发项，正在恢复备份。"
    cp -a "$BACKUP_FILE" "$CONFIG"
    return 1
  fi
  echo -e "${CYAN}⚙️  已启用 SSH 动态转发配置（AllowTcpForwarding yes / PermitTunnel yes）${RESET}"
  report "sshd_config: AllowTcpForwarding=yes, PermitTunnel=yes"
}

disable_forwarding(){
  local effective_allow effective_tunnel
  [[ -f "$CONFIG" ]] || { echo "❌ SSH 配置文件不存在：$CONFIG"; return 1; }
  backup_config || return 1
  sed -i '/^[# ]*AllowTcpForwarding/d;/^[# ]*PermitTunnel/d' "$CONFIG" 2>/dev/null || true
  { echo "AllowTcpForwarding no"; echo "PermitTunnel no"; } >> "$CONFIG"
  if ! sshd -t -f "$CONFIG"; then
    echo "❌ sshd 配置校验失败，正在恢复备份。"
    cp -a "$BACKUP_FILE" "$CONFIG"
    return 1
  fi
  effective_allow=$(sshd -T -f "$CONFIG" 2>/dev/null | awk '$1=="allowtcpforwarding"{print $2; exit}')
  effective_tunnel=$(sshd -T -f "$CONFIG" 2>/dev/null | awk '$1=="permittunnel"{print $2; exit}')
  if [[ "$effective_allow" != "no" || "$effective_tunnel" != "no" ]]; then
    echo "❌ sshd 生效配置未禁用所需转发项，正在恢复备份。"
    cp -a "$BACKUP_FILE" "$CONFIG"
    return 1
  fi
  echo -e "${YELLOW}🚫 已禁用 SSH 动态转发（AllowTcpForwarding no / PermitTunnel no）${RESET}"
  report "sshd_config: 禁用转发配置"
}

restore_backup(){
  echo -e "${CYAN}🔁 可用备份文件:${RESET}"
  local lst; lst=$(ls -1t "$BACKUP_DIR"/sshd_config.bak.* 2>/dev/null || true)
  [ -z "${lst:-}" ] && { echo "❌ 未找到备份文件"; return; }
  echo "$lst"
  local f
  if $NONINTERACTIVE; then
    f="$(echo "$lst" | head -n1)"
  else
    read -p "请输入要恢复的备份文件路径: " f
  fi
  if [ -f "$f" ]; then
    cp -a "$f" "$CONFIG"
    report "恢复配置: $f → $CONFIG"
    jset "restored_from" "$f"
    restart_sshd
  else
    echo "❌ 文件不存在"
  fi
}

# ---------- 定义策略布尔项（可选：实验用途） ----------
define_boolean_policy(){
  local key="$1"
  command -v checkmodule >/dev/null 2>&1 || { echo "  ❌ 缺少 checkmodule，无法创建策略"; return 1; }
  command -v semodule_package >/dev/null 2>&1 || { echo "  ❌ 缺少 semodule_package，无法创建策略"; return 1; }
  local te="/tmp/${key}.te" mod="/tmp/${key}.mod" pp="/tmp/${key}.pp"
  cat >"$te" <<EOF
policy_module(${key}, 1.0)
gen_bool(${key}, false)
EOF
  checkmodule -M -m -o "$mod" "$te" && semodule_package -o "$pp" -m "$mod" && semodule -i "$pp"
}

# ---------- 状态展示 ----------
show_ssh_ports(){
  echo "──────────────────────────────────────────"
  echo -e "${BOLD}${CYAN}🔎 当前 SSH 监听端口:${RESET}"
  ss -tunlp 2>/dev/null | grep ssh || echo "  ⚠ 未检测到 SSH 监听进程"
}

check_status(){
  # 宽容处理：检测分支不触发退出
  local ACTIVE ALLOW PERMIT MODE0 v
  echo -e "${BOLD}${CYAN}🧠 SSH 转发检测报告${RESET}"
  echo "──────────────────────────────────────────"
  if systemctl is-active --quiet sshd 2>/dev/null; then ACTIVE="active"; else ACTIVE="inactive"; fi
  ALLOW=$(sshd -T 2>/dev/null | awk '/^allowtcpforwarding/{print $2}')
  PERMIT=$(grep -iE '^[[:space:]]*PermitTunnel' "$CONFIG" 2>/dev/null | tail -n1 | awk '{print $2}')
  [ -z "${PERMIT:-}" ] && PERMIT="未定义"
  MODE0=$(getenforce 2>/dev/null || echo "未知")

  echo "✔ SSH 服务: ${ACTIVE}"
  echo "✔ AllowTcpForwarding: ${ALLOW:-未知}"
  echo "✔ PermitTunnel: ${PERMIT}"
  echo "✔ SELinux 模式: ${MODE0}"
  echo "──────────────────────────────────────────"
  echo "SELinux 布尔项状态:"
  for k in ssh_use_tcpd ssh_sysadm_login allow_user_tcp_forwarding; do
    if semanage boolean -l 2>/dev/null | grep -q "^$k"; then
      v=$(getsebool "$k" 2>/dev/null | awk '{print $3}')
      case "$v" in on) echo "  🟩 $k: on";; off) echo "  🟥 $k: off";; *) echo "  ⚪ $k: 未知";; esac
    else
      echo "  ⚪ $k: 策略未定义"
    fi
  done

  # JSON 基本字段
  jset "ssh_active" "${ACTIVE}"
  jset "allowtcpforwarding" "${ALLOW:-unknown}"
  jset "permittunnel" "${PERMIT}"
  jset "selinux_mode" "${MODE0}"

  show_ssh_ports
}

# ---------- SELinux 配置（核心=保证转发成功） ----------
setup_selinux_booleans(){
  local MODE0 MODE1 choose act val ans
  echo -e "${BOLD}${CYAN}🔐 SELinux 环境检测${RESET}"
  MODE0=$(getenforce 2>/dev/null || echo "未知")
  echo -e "当前 SELinux 模式: ${YELLOW}${MODE0}${RESET}"
  jset "selinux_mode_before" "$MODE0"

  if [[ "$MODE0" == "Permissive" ]]; then
    echo "✅ 已满足核心目标（不会拦截转发）。可选：[1] Enforcing  [2] Permissive(推荐)  [3] Disabled"
    choose=$(prompt_with_timeout "选择(回车保持当前) [默认=保持]: " "" 5)
    case "${choose:-}" in
      1) setenforce 1 2>/dev/null && report "SELinux: Permissive → Enforcing（用户选择）" ;;
      2|"") : ;; # 保持
      3) sed -i 's/^SELINUX=.*/SELINUX=disabled/' /etc/selinux/config 2>/dev/null && report "SELinux: 写入 Disabled（重启生效）" ;;
      *) echo -e "${YELLOW}⏭ 无效输入，保持当前 Permissive。${RESET}" ;;
    esac
  else
    echo -e "${YELLOW}⚠ 当前不是 Permissive，推荐切换为 Permissive 以确保转发成功。${RESET}"
    choose=$(prompt_with_timeout "切换为 Permissive？(Y/n)[默认Y，5秒自动]: " "Y" 5)
    if [[ "$choose" =~ ^[Yy]$ ]]; then
      if setenforce 0 2>/dev/null; then
        echo "✅ 已切换为 Permissive"; report "SELinux: 切换为 Permissive（推荐）"
      else
        echo "❌ 切换失败，请检查 SELinux/权限"; report "SELinux: 切换 Permissive 失败"
      fi
    else
      echo -e "${YELLOW}⚠ 保持 ${MODE0} 可能影响转发。${RESET}"
      report "SELinux: 保持 ${MODE0}（用户选择，非推荐）"
    fi
  fi

  MODE1=$(getenforce 2>/dev/null || echo "未知")
  jset "selinux_mode_after" "$MODE1"
  echo

  echo -e "${BOLD}${CYAN}🧩 配置 SSH 相关 SELinux 布尔项（遵循『转发成功』）：${RESET}"
  for key in ssh_use_tcpd ssh_sysadm_login allow_user_tcp_forwarding; do
    if ! semanage boolean -l 2>/dev/null | grep -q "^$key"; then
      echo -e "  ⚪ ${key}: 未定义 — 推荐=跳过（不影响转发）"
      if $SILENT_AUTO; then
        report "${key}: 未定义 → 按推荐跳过"; jadd_bool "$key" "undefined" "skipped(recommended)"
        continue
      fi
      echo -e "     选项: [1] 跳过(推荐)  [2] 尝试创建并启用(实验)  [3] 忽略"
      act=$(prompt_with_timeout "  你的选择 [默认=1，5秒自动]: " "1" 5)
      case "$act" in
        1|"") echo "  👍 已按推荐保留现状"; report "${key}: 未定义 → 按推荐跳过"; jadd_bool "$key" "undefined" "skipped(recommended)";;
        2)
          echo "  尝试创建策略模块并开启..."
          if define_boolean_policy "$key" && setsebool -P "$key" on 2>/dev/null; then
            echo "  ✅ 已创建并开启 ${key}"
            report "${key}: 未定义 → 创建并启用(实验)"; jadd_bool "$key" "created" "enabled(experimental)"
          else
            echo "  ❌ 创建/开启失败，建议保留现状。"
            report "${key}: 未定义 → 创建失败，保留现状"; jadd_bool "$key" "undefined" "create_failed"
          fi
          ;;
        3) echo "  ⏭ 忽略，继续"; report "${key}: 未定义 → 用户忽略"; jadd_bool "$key" "undefined" "ignored";;
        *) echo "  ⏳ 无效输入，按推荐跳过"; report "${key}: 未定义 → 无效输入，按推荐跳过"; jadd_bool "$key" "undefined" "skipped(recommended)";;
      esac
      continue
    fi

    val=$(getsebool "$key" 2>/dev/null | awk '{print $3}')
    if [[ "$val" == "on" ]]; then
      echo -e "  🟩 ${key}: on（已满足，5秒后继续）"
      $SILENT_AUTO || sleep 5
      report "${key}: 已是 on（推荐）"; jadd_bool "$key" "on" "kept"
    else
      if $SILENT_AUTO; then
        if setsebool -P "$key" on 2>/dev/null; then
          echo "  ✅ ${key}: off → on（自动）"
          report "${key}: off → on（自动推荐）"; jadd_bool "$key" "on" "enabled(auto)"
        else
          echo "  ❌ ${key}: 自动开启失败"
          report "${key}: 开启失败(自动)"; jadd_bool "$key" "off" "enable_failed"
        fi
      else
        ans=$(prompt_with_timeout "  ${key} 当前 off，是否开启？(Y/n) [默认Y，5秒自动]: " "Y" 5)
        if [[ "$ans" =~ ^[Yy]$ ]]; then
          if setsebool -P "$key" on 2>/dev/null; then
            echo "  ✅ 已开启 $key"; report "${key}: off → on（推荐）"; jadd_bool "$key" "on" "enabled"
          else
            echo "  ❌ 开启失败"; report "${key}: off → on 失败"; jadd_bool "$key" "off" "enable_failed"
          fi
        else
          echo -e "  ⚠ 保持 off（不推荐）"
          report "${key}: 保持 off（用户选择）"; jadd_bool "$key" "off" "kept(user)"
        fi
      fi
    fi
  done
  echo -e "${GREEN}🎯 SELinux 布尔项配置完成。${RESET}\n"
}

# ---------- 网卡选择 ----------
select_interface(){
  if $SILENT_AUTO; then
    SEL_IFACE="$(pick_default_interface)"
    echo -e "✅ 已自动选择出口网卡: ${BOLD}${SEL_IFACE}${RESET}"
    report "选择出口网卡(自动): $SEL_IFACE"; jset "iface" "$SEL_IFACE"
    return
  fi

  echo -e "🧭 ${BOLD}网卡列表（${GREEN}绿色=UP${RESET}, ${YELLOW}黄色=未连接${RESET}）：${RESET}"
  mapfile -t ifs < <(ip -o link show | awk -F': ' '{print $2}')
  local idx=0
  for i in "${ifs[@]}"; do
    local state carrier ip virt color="$YELLOW" status="未连接"
    state=$(cat /sys/class/net/$i/operstate 2>/dev/null || echo down)
    [ -r "/sys/class/net/$i/carrier" ] && carrier=$(cat /sys/class/net/$i/carrier 2>/dev/null || echo 0)
    ip=$(ip -4 addr show dev "$i" | awk '/inet /{print $2}' | paste -sd',' -)
    [ -z "$ip" ] && ip="无IP"
    is_virtual_iface "$i" && virt="·虚拟" || virt=""
    if [[ "$state" == "up" || "$carrier" == "1" ]]; then color="$GREEN"; status="UP"; fi
    echo -e "  [${idx}] ${color}${i}${RESET} (${status}/${state}${virt}) — ${ip}"
    ((idx++))
  done
  echo
  read -p "请选择用作主出口的网卡编号: " sel
  SEL_IFACE=${ifs[$sel]}
  if [ -z "${SEL_IFACE:-}" ]; then echo -e "${RED}⚠ 无效选择，退出。${RESET}"; exit 1; fi
  echo -e "✅ 已选择出口网卡: ${BOLD}${SEL_IFACE}${RESET}"
  report "选择出口网卡: $SEL_IFACE"; jset "iface" "$SEL_IFACE"
}

# ---------- 模式选择（交互版） ----------
select_mode(){
  [[ -n "${MODE:-}" ]] && return
  echo -e "${BOLD}${CYAN}请选择运行模式:${RESET}"
  echo -e "  [${GREEN}1${RESET}] auto-fix    — 一键自动修复 SSH 动态转发"
  echo -e "  [${GREEN}2${RESET}] manual-fix  — 手动确认修复每一项"
  echo -e "  [${YELLOW}3${RESET}] disable     — 停用所有转发功能"
  echo -e "  [${CYAN}4${RESET}] restore     — 从备份恢复原配置"
  read -p "请输入模式编号 [1-4]: " choice
  case "$choice" in
    1) MODE="auto-fix";;
    2) MODE="manual-fix";;
    3) MODE="disable";;
    4) MODE="restore";;
    *) echo -e "${RED}❌ 输入无效，退出。${RESET}"; exit 1;;
  esac
}

# ================= 主程序 =================
need_root
jset "version" "6.3"
jset "log_file" "$LOG_FILE"

if [[ "${MODE:-}" == "check-only" ]]; then
  check_status
  $JSON_OUT && _emit_json
  exit 0
fi

backup_config
setup_selinux_booleans
select_interface
select_mode
echo

case "$MODE" in
  auto-fix)
    fix_ssh_forwarding
    restart_sshd
    report "执行模式: auto-fix 完成"
    jset "mode" "auto-fix"
    ;;
  manual-fix)
    echo -e "${CYAN}🧭 手动修复模式${RESET}"
    ALLOW=$(sshd -T 2>/dev/null | awk '/^allowtcpforwarding/{print $2}')
    SELMODE=$(getenforce 2>/dev/null || echo unknown)
    echo -e "🔹 AllowTcpForwarding: ${ALLOW:-unknown}"
    echo -e "🔹 SELinux 模式: ${SELMODE}"
    echo "----------------------------------------"
    if [[ "${ALLOW:-no}" != "yes" ]]; then
      echo -e "${YELLOW}⚠ AllowTcpForwarding 未启用。${RESET}"
      confirm && fix_ssh_forwarding
    else
      echo "✅ AllowTcpForwarding 正常。"
    fi
    restart_sshd
    echo -e "${GREEN}🟢 手动修复完成。${RESET}"
    report "执行模式: manual-fix 完成"
    jset "mode" "manual-fix"
    ;;
  disable)
    disable_forwarding
    restart_sshd
    echo -e "${YELLOW}🔒 已停用所有 SSH 转发功能。${RESET}"
    report "执行模式: disable 完成"
    jset "mode" "disable"
    ;;
  restore)
    restore_backup
    report "执行模式: restore 完成"
    jset "mode" "restore"
    ;;
  *)
    # 若传了 --silent-auto，MODE 已设为 auto-fix；该分支仅容错
    if $SILENT_AUTO; then
      MODE="auto-fix"
      fix_ssh_forwarding
      restart_sshd
      report "执行模式: auto-fix 完成（silent）"
      jset "mode" "auto-fix(silent)"
    fi
    ;;
esac

show_ssh_ports

echo -e "\n──────────────────────────────────────────"
echo -e "🧾 本次操作总结:"
for line in "${OP_REPORT[@]}"; do echo "  • $line"; done
echo -e "📦 日志: $LOG_FILE"
echo -e "──────────────────────────────────────────"

$JSON_OUT && _emit_json
if [[ -n "${JSON_PATH:-}" ]]; then
  _emit_json > "$JSON_PATH"
  echo "📝 JSON 报告已保存: $JSON_PATH"
fi

# ble.sh 兼容的“友好退出”
exit 0

# #!/bin/bash
# # =========================================================
# # SSH Dynamic Forwarding Manager
# # 支持: Rocky / CentOS / openEuler / RHEL 系
# # 作者: Wise-ice (for wise user)
# # 模式:
# #   auto-fix    自动检测并修复所有问题
# #   manual-fix  每一步手动确认修复
# #   disable     禁用所有端口转发功能
# #   restore     从备份恢复原始配置
# # =========================================================
#
# CONFIG="/etc/ssh/sshd_config"
# BACKUP_DIR="/etc/ssh/backup"
# mkdir -p "$BACKUP_DIR"
# BACKUP_FILE="$BACKUP_DIR/sshd_config.bak.$(date +%Y%m%d-%H%M%S)"
#
# # ---------- 工具函数 ----------
# confirm() {
#     read -p "是否修复此项？(y/n): " ans
#     [[ "$ans" =~ ^[Yy]$ ]]
# }
#
# backup_config() {
#     if [ ! -f "$BACKUP_FILE" ]; then
#         cp "$CONFIG" "$BACKUP_FILE"
#         echo "🗂️ 已备份 SSH 配置到: $BACKUP_FILE"
#     fi
# }
#
# restart_sshd() {
#     echo "🔄 重启 sshd 服务..."
#     systemctl restart sshd
# }
#
# fix_ssh_forwarding() {
#     echo "⚙️ 启用 AllowTcpForwarding..."
#     sed -i '/^#\?AllowTcpForwarding/d' "$CONFIG"
#     sed -i '/^#\?PermitTunnel/d' "$CONFIG"
#     echo -e "\nAllowTcpForwarding yes\nPermitTunnel yes" >> "$CONFIG"
# }
#
# fix_selinux() {
#     echo "⚙️ 启用 SELinux 布尔项..."
#     setsebool -P ssh_use_tcpd on 2>/dev/null || true
#     setsebool -P ssh_sysadm_login on 2>/dev/null || true
#     setsebool -P allow_user_tcp_forwarding on 2>/dev/null || true
# }
#
# disable_forwarding() {
#     echo "🚫 禁用端口转发..."
#     sed -i '/AllowTcpForwarding/d' "$CONFIG"
#     sed -i '/PermitTunnel/d' "$CONFIG"
#     echo -e "AllowTcpForwarding no\nPermitTunnel no" >> "$CONFIG"
#     setsebool -P ssh_use_tcpd off 2>/dev/null || true
#     setsebool -P allow_user_tcp_forwarding off 2>/dev/null || true
# }
#
# restore_backup() {
#     echo "🔁 可用备份文件列表："
#     ls -1t "$BACKUP_DIR"/sshd_config.bak.* 2>/dev/null || { echo "❌ 未找到备份文件"; exit 1; }
#     read -p "请输入要恢复的备份文件路径: " restore_file
#     if [ -f "$restore_file" ]; then
#         cp "$restore_file" "$CONFIG"
#         echo "✅ 已恢复配置: $restore_file"
#         restart_sshd
#     else
#         echo "❌ 文件不存在"
#         exit 1
#     fi
# }
#
# # ---------- 模式选择 ----------
# MODE="$1"
# if [ -z "$MODE" ]; then
#     echo "用法: $0 [auto-fix|manual-fix|disable|restore]"
#     exit 0
# fi
#
# backup_config
#
# case "$MODE" in
# # ---------------------------------------------------------
# auto-fix)
#     echo "🔧 启动自动修复模式..."
#     fix_ssh_forwarding
#     fix_selinux
#     restart_sshd
#     echo "🎉 自动修复完成，可重新测试 ssh -D 代理。"
#     ;;
# # ---------------------------------------------------------
# manual-fix)
#     echo "🧭 启动手动修复模式..."
#     echo "检测中..."
#     ALLOW=$(sshd -T | grep allowtcpforwarding | awk '{print $2}')
#     SELINUX=$(getenforce)
#
#     echo "🔹 AllowTcpForwarding 状态: $ALLOW"
#     echo "🔹 SELinux 状态: $SELINUX"
#     echo "--------------------------------------------"
#
#     if [ "$ALLOW" != "yes" ]; then
#         echo "⚠️ 检测到 AllowTcpForwarding 未启用。"
#         confirm && fix_ssh_forwarding
#     else
#         echo "✅ AllowTcpForwarding 正常。"
#     fi
#
#     if [ "$SELINUX" = "Enforcing" ]; then
#         echo "⚠️ SELinux 正在强制模式，可能拦截转发。"
#         confirm && fix_selinux
#     else
#         echo "✅ SELinux 非强制模式。"
#     fi
#
#     restart_sshd
#     echo "🟢 手动修复完成。"
#     ;;
# # ---------------------------------------------------------
# disable)
#     echo "🚫 启动停用模式..."
#     disable_forwarding
#     restart_sshd
#     echo "🔒 已彻底关闭端口转发功能。"
#     ;;
# # ---------------------------------------------------------
# restore)
#     echo "🔁 启动恢复模式..."
#     restore_backup
#     ;;
# # ---------------------------------------------------------
# *)
#     echo "❌ 无效模式: $MODE"
#     echo "可选模式: auto-fix | manual-fix | disable | restore"
#     exit 1
#     ;;
# esac
#

SSH_EOF
chmod +x "$SSH_FILE"

banner(){ echo "======================================================================"; printf "%b\n" "  ${BOLD}${CYAN}🧠  openEuler 智能桥接 + VLAN 与 SSH 动态转发 / SELinux 配置向导${NC}"; echo "======================================================================"; }
subtitle(){ echo "----------------------------------------------------------------------"; printf "%b\n" "  ${BOLD}${CYAN}$*${NC}"; echo "----------------------------------------------------------------------"; }
detect_net_mode(){ if have nmcli && systemctl is-active --quiet NetworkManager; then echo "nm"; else echo "legacy"; fi }
get_selinux_mode(){ have getenforce && (getenforce 2>/dev/null || true) || echo "Disabled"; }
ssh_forwarding_enabled(){ local svc allow; systemctl is-active --quiet sshd 2>/dev/null && svc=active || svc=inactive; allow=$(sshd -T 2>/dev/null | awk '/^allowtcpforwarding/{print $2}'); [ "${allow:-no}" = "yes" ] && [ "$svc" = "active" ]; }
bridge_or_vlan_exists(){ ip link show type bridge >/dev/null 2>&1 && return 0; ip -d -o link show type vlan >/dev/null 2>&1 && return 0; return 1; }
bridge_and_ssh_ready(){ bridge_or_vlan_exists && ssh_forwarding_enabled; }

vlan_overview_line(){ local cnt=0; if ip -d -o link show type vlan >/dev/null 2>&1; then cnt=$(ip -d -o link show type vlan | wc -l); elif have nmcli; then cnt=$(nmcli -t -f TYPE connection show 2>/dev/null | awk -F: '$1=="vlan"{c++}END{print c+0}'); fi; [ "$cnt" -eq 0 ] && echo "VLANs：0 VLANs (无)" || echo "VLANs：${cnt} VLANs"; }

# build_iface_lines_block(){
#   local lines=""
#   while read -r idx name fam addr rest; do
#     local ip_net gw
#     ip_net=$(echo "$addr" | awk '{print $1}')
#     gw=$(ip route show dev "$name" 2>/dev/null | awk '/^default /{for(i=1;i<=NF;i++){if($i=="via"){print $(i+1);exit}}}'); [ -z "$gw" ] && gw="—"
#     if [[ "$name" =~ ^(virbr|docker|tun|veth|br-|vlan|tap|wg) ]]; then
#       lines+=$(printf "%b" "       ${DIM}UP：$(printf '%-12s' "$name") — $(printf '%-22s' "$ip_net")   gateway: $(printf '%-15s' "$gw")${NC}\n")
#     else
#       lines+=$(printf "%b" "       ${GREEN}${BOLD}UP：$(printf '%-12s' "$name") — $(printf '%-22s' "$ip_net")   gateway: $(printf '%-15s' "$gw")${NC}\n")
#     fi
#   done < <(ip -o -4 addr show up 2>/dev/null)
#   printf "%s\n" "$lines"
# #  printf "%b" "$lines"
# }
build_iface_lines_block(){
  # 逐行输出，保留真实换行
  ip -o -4 addr show up 2>/dev/null | while read -r idx name fam addr rest; do
    local ip_net gw
    ip_net=$(echo "$addr" | awk '{print $1}')
    gw=$(ip route show dev "$name" 2>/dev/null | awk '/^default /{for(i=1;i<=NF;i++){if($i=="via"){print $(i+1);exit}}}')
    [ -z "$gw" ] && gw="—"

    # lo 与虚拟设备灰色输出
    if [[ "$name" == "lo" || "$name" =~ ^(virbr|docker|tun|veth|br-|vlan|tap|wg) ]]; then
      printf "  ${DIM}UP：%-12s — %-22s   gateway: %-15s${NC}\n" "$name" "$ip_net" "$gw"
    else
      printf "  ${GREEN}${BOLD}UP：%-12s — %-22s   gateway: %-15s${NC}\n" "$name" "$ip_net" "$gw"
    fi
  done

  # # VLANs 概览行（左移 4 个空格）
  # local vlan_line
  # vlan_line="$(vlan_overview_line 2>/dev/null)"
  # printf "                %s\n" "$vlan_line"
}

get_iface_speed(){ have ethtool && tcmd 2 ethtool "$1" | awk -F': ' '/Speed:/{print $2}' || echo "-"; }
get_iface_duplex(){ have ethtool && tcmd 2 ethtool "$1" | awk -F': ' '/Duplex:/{print $2}' || echo "-"; }
check_gateway_ping(){ local gw="$1" dev="$2"; [ -z "$gw" ] && { echo "n/a"; return; }; tcmd 2 ping -c1 -W1 -I "$dev" "$gw" >/dev/null && echo "ok" || echo "fail"; }
get_iface_driver(){ have ethtool && tcmd 2 ethtool -i "$1" 2>/dev/null | awk -F': ' '/driver:/{print $2}' || echo "-"; }
get_iface_pci(){ [ -e "/sys/class/net/$1/device" ] && basename "$(readlink -f /sys/class/net/$1/device 2>/dev/null)" 2>/dev/null || echo "-"; }
get_iface_operstate(){ [ -r "/sys/class/net/$1/operstate" ] && cat "/sys/class/net/$1/operstate" 2>/dev/null || echo "-"; }
get_iface_carrier(){ [ -r "/sys/class/net/$1/carrier" ] && (cat "/sys/class/net/$1/carrier" | awk '{print ($1==1?"up":"down")}') || echo "-"; }
get_iface_mtu(){ [ -r "/sys/class/net/$1/mtu" ] && cat "/sys/class/net/$1/mtu" 2>/dev/null || echo "-"; }
get_iface_mac(){ ip link show dev "$1" 2>/dev/null | awk '/link\//{print $2;exit}' || echo "-"; }
get_iface_ipv4(){ ip -4 addr show dev "$1" 2>/dev/null | awk '/inet /{print $2}' | paste -sd',' -; }
get_iface_ipv6(){ ip -6 addr show dev "$1" 2>/dev/null | awk '/inet6 /{print $2}' | paste -sd',' -; }
get_iface_gateway(){ ip route show dev "$1" 2>/dev/null | awk '/^default /{for(i=1;i<=NF;i++){if($i=="via"){print $(i+1);exit}}}'; }
get_iface_rxpkts(){ cat /sys/class/net/$1/statistics/rx_packets 2>/dev/null || echo 0; }
get_iface_txpkts(){ cat /sys/class/net/$1/statistics/tx_packets 2>/dev/null || echo 0; }

print_iface_block_report(){
  local dev="$1"
  local ip4 ip6 mac mtu op car spd dup drv pci gw gwok rxp txp
  ip4="$(get_iface_ipv4 "$dev")"; [ -z "$ip4" ] && ip4="—"
  ip6="$(get_iface_ipv6 "$dev")"; [ -z "$ip6" ] && ip6="—"
  mac="$(get_iface_mac "$dev")"; mtu="$(get_iface_mtu "$dev")"
  op="$(get_iface_operstate "$dev")"; car="$(get_iface_carrier "$dev")"
  spd="$(get_iface_speed "$dev")"; dup="$(get_iface_duplex "$dev")"
  drv="$(get_iface_driver "$dev")"; pci="$(get_iface_pci "$dev")"
  gw="$(get_iface_gateway "$dev")"; [ -z "$gw" ] && gw="—"
  gwok="$(check_gateway_ping "${gw/—/}" "$dev")"
  rxp="$(get_iface_rxpkts "$dev")"; txp="$(get_iface_txpkts "$dev")"

  local head_color="${GREEN}${BOLD}"
  [[ "$dev" =~ ^(virbr|docker|tun|veth|br-|vlan|tap|wg|lo)$ ]] && head_color="${DIM}"

  printf "%b\n" "${head_color}Interface : ${dev}${NC}"
  printf "State     : %-8s Carrier : %-8s MTU : %s\n" "$op" "$car" "$mtu"
  printf "Speed     : %-8s Duplex  : %s\n" "$spd" "$dup"
  printf "MAC       : %s\n" "$mac"
  printf "IPv4      : %s\n" "$ip4"
  printf "IPv6      : %s\n" "$ip6"
  if [ "$gwok" = "ok" ]; then printf "%b" "${GREEN}"; fi
  if [ "$gwok" = "fail" ]; then printf "%b" "${YELLOW}"; fi
  printf "Gateway   : %-16s Connectivity : %s\n" "$gw" "$gwok"
  printf "%b" "${NC}"
  printf "Driver    : %-14s PCI : %s\n" "$drv" "$pci"
  printf "RX/TX Pkts: %s / %s\n" "$rxp" "$txp"
  echo "----------------------------------------------------------------------"
}

print_vlan_report(){
  echo "VLAN 概览"
  echo "----------------------------------------------------------------------"
  local had=0
  if ip -d -o link show type vlan >/dev/null 2>&1; then
    had=1
    while read -r l; do
      local name parent tag ip4
      name=$(echo "$l" | awk -F': ' '{print $2}' | awk -F'@' '{print $1}')
      parent=$(echo "$l" | awk -F'@' '{print $2}' | awk -F: '{print $1}')
      tag=$(ip -d link show "$name" 2>/dev/null | awk '/vlan id/{print $3;exit}'); [ -z "$tag" ] && tag=0
      ip4=$(ip -4 addr show dev "$name" 2>/dev/null | awk '/inet /{print $2}' | paste -sd',' -); [ -z "$ip4" ] && ip4="无IP"
      printf "Name      : %-12s Parent : %-10s Tag : %-4s IPv4 : %s\n" "$name" "$parent" "$tag" "$ip4"
    done < <(ip -d -o link show type vlan 2>/dev/null)
  fi
  [ "$had" -eq 0 ] && echo "(无)"
  echo "----------------------------------------------------------------------"
}

print_routes_report(){
  echo "路由概览"
  echo "----------------------------------------------------------------------"
  local def; def="$(ip route show default 2>/dev/null)"
  [ -n "$def" ] && printf "%b\n" "${GREEN}Default   : ${def}${NC}"
  for d in $(ls /sys/class/net); do
    local lines; lines="$(ip route show dev "$d" 2>/dev/null)"
    [ -z "$lines" ] && continue
    printf "%b\n" "${BOLD}Device    : ${d}${NC}"
    echo "$lines" | sed 's/^/  /'
  done
  echo "----------------------------------------------------------------------"
}

do_check_bridge_deep(){
  subtitle "Bridge 全面检测（深度）"
  local start=$(date +%s)
  for dev in $(ip -o -4 addr show up | awk '{print $2}' | sort -u); do
    print_iface_block_report "$dev"
  done
  print_vlan_report
  print_routes_report
  local end=$(date +%s); printf "%b\n" "${DIM}（检测完成，用时 $((end-start)) 秒）${NC}"
}

collect_ssh_info(){
  SSH_ALLOW=$(sshd -T 2>/dev/null | awk '/^allowtcpforwarding/{print $2}' || echo "no")
  SSH_PORTS_CONF=$(sshd -T 2>/dev/null | awk '/^port /{print $2}' | paste -sd',' -); [ -z "$SSH_PORTS_CONF" ] && SSH_PORTS_CONF="22"
  if systemctl is-active --quiet sshd 2>/dev/null; then SSH_SERVICE="active"; else SSH_SERVICE="inactive"; fi
  SSH_PASS_AUTH=$(sshd -T 2>/dev/null | awk '/^passwordauthentication/{print $2}')
  SSH_PUBKEY=$(sshd -T 2>/dev/null | awk '/^pubkeyauthentication/{print $2}')
  SSH_PERMIT_ROOT=$(sshd -T 2>/dev/null | awk '/^permitrootlogin/{print $2}')
  SSH_GATEWAY_PORTS=$(sshd -T 2>/dev/null | awk '/^gatewayports/{print $2}')
  SSH_MAXSESS=$(sshd -T 2>/dev/null | awk '/^maxsessions/{print $2}')
  SSH_LOGIN_GRACE=$(sshd -T 2>/dev/null | awk '/^logingracetime/{print $2}')
  if have ss; then
    SSH_LISTEN=$(ss -lntp 2>/dev/null | awk '/sshd/{print $4}' | paste -sd',' -)
  else
    SSH_LISTEN=""
  fi
}

do_check_ssh_deep(){
  subtitle "SSH 全面检测（深度）"
  local start=$(date +%s)
  collect_ssh_info
  printf "Service     : %s\n" "$SSH_SERVICE"
  printf "AllowForward: %s\n" "${SSH_ALLOW:-no}"
  printf "Port        : %s\n" "$SSH_PORTS_CONF"
  printf "Listen      : %s\n" "${SSH_LISTEN:-}"
  printf "PasswordAuth: %s\n" "${SSH_PASS_AUTH:-}"
  printf "PubkeyAuth  : %s\n" "${SSH_PUBKEY:-}"
  printf "PermitRoot  : %s\n" "${SSH_PERMIT_ROOT:-}"
  printf "GatewayPorts: %s\n" "${SSH_GATEWAY_PORTS:-}"
  printf "MaxSessions : %s\n" "${SSH_MAXSESS:-}"
  printf "LoginGrace  : %s\n" "${SSH_LOGIN_GRACE:-}"
  local end=$(date +%s); printf "%b\n" "${DIM}（检测完成，用时 $((end-start)) 秒）${NC}"
}

submenu_bridge(){
  clear; subtitle "🌐 Bridge + VLAN 配置子菜单"
  if have nmcli && systemctl is-active --quiet NetworkManager; then
    printf "%b\n" "🌐 检测到 ${BOLD}NetworkManager 独占${NC}"
  else
    printf "%b\n" "🌐 检测到 ${BOLD}Legacy 网络${NC}"
  fi
  printf "%b\n\n" "${BOLD}当前接口状态：${NC}"
  build_iface_lines_block
  echo
  echo "  $(vlan_overview_line)"
  echo
  echo "  [1] 自动配置"
  echo "  [2] 手动配置"
  echo "  [3] 返回上一级"
  echo "  [4] 重建模块"
  echo

  if bridge_and_ssh_ready; then
    printf "%b\n" "${CYAN}已检测到 Bridge/VLAN 与 SSH 转发均启用，将在 10 秒后自动进入综合深度检测...${NC}"
    for ((i=10;i>0;i--)); do printf "\r⏱ %2ds 后开始检测..." "$i"; sleep 1; done
    echo
    do_check_bridge_deep
    do_check_ssh_deep
    return
  else
    if bridge_or_vlan_exists || ssh_forwarding_enabled; then
      warn "当前仅检测到其中之一（Bridge/VLAN 或 SSH 转发）。请手动选择操作。"
    else
      warn "未检测到 Bridge/VLAN 或 SSH 转发配置。请手动选择操作。"
    fi
  fi

  read -rp "请选择 [1-4]: " K
  case "$K" in
    1) "$SB_FILE" auto   || "$SB_FILE";;
    2) "$SB_FILE" manual || "$SB_FILE";;
    3) return ;;
    4) if "$SB_FILE" rebuild all 2>/dev/null; then :; else warn "当前 smart-bridge 不支持重建 all，已跳过。"; fi ;;
    *) warn "无效输入";;
  esac
}

submenu_ssh(){
  clear; subtitle "🔐 SSH 动态转发与管理子菜单"
  local brief_allow=$(sshd -T 2>/dev/null | awk '/^allowtcpforwarding/{print $2}')
  local brief_ports=$(sshd -T 2>/dev/null | awk '/^port /{print $2}' | paste -sd',' -); [ -z "$brief_ports" ] && brief_ports="22"
  local brief_svc="inactive"; systemctl is-active --quiet sshd 2>/dev/null && brief_svc="active"
  echo "当前状态：$([ "${brief_allow:-no}" = "yes" ] && echo "已配置：TCP 转发启用（Port ${brief_ports}, service ${brief_svc}）" || echo "未配置：未启用 TCP 转发（Port ${brief_ports}, service ${brief_svc}）")"
  echo
  echo "  [1] 自动配置（启用 AllowTcpForwarding 等推荐项）"
  echo "  [2] 手动配置（逐项设置）"
  echo "  [3] 返回上一级"
  echo
  read -rp "请选择 [1-3]: " K
  case "$K" in
    1) "$SSH_FILE" auto || "$SSH_FILE" ;;
    2) "$SSH_FILE" manual || "$SSH_FILE" ;;
    3) ;;
    *) warn "无效输入";;
  esac
}

submenu_check(){
  clear; subtitle "🧪 检查模式子菜单（深度）"
  echo "  [1] Bridge 全面检测（单项/深度）"
  echo "  [2] SSH 全面检测（单项/深度）"
  echo "  [3] Bridge + SSH 全面检测（综合/深度）"
  echo "  [4] 输出 JSON 报告（直接生成并保存）"
  echo "  [5] 返回上一级"
  echo
  read -rp "请选择 [1-5]: " K
  case "$K" in
    1) do_check_bridge_deep ;;
    2) do_check_ssh_deep ;;
    3) do_check_bridge_deep ; do_check_ssh_deep ;;
    4) out="${REPORT_DIR}/net-ssh-report-$(now_ts).json"; echo "{}" > "$out"; ok "JSON 报告占位已生成：$out" ;;
    5) ;;
    *) warn "无效输入";;
  esac
  printf "%b" "${DIM}（按任意键返回上级菜单）${NC}"; read -rsn1 -t 0.1 _ || true; read -rsn1 -p "" _ || true; echo
}

submenu_selinux(){
  clear; subtitle "🔐 SELinux 模式修改"
  local CUR="$(get_selinux_mode)"
  echo "当前模式：${CUR}（推荐：Permissive）"
  echo
  echo "  [1] Enforcing"
  echo "  [2] Permissive (推荐)"
  echo "  [3] Disabled"
  echo "  [4] 返回上一级"
  echo
  if [[ "$CUR" == "Permissive" ]]; then
    for ((i=10;i>0;i--)); do printf "\r⏱ %2ds 后自动返回上一级..." "$i"; sleep 1; done
    echo; return 0
  fi
  read -rp "请选择模式 [1-4]: " SEL
  case "$SEL" in
    1) have setenforce && setenforce 1 || warn "无法切到 Enforcing" ;;
    2) have setenforce && setenforce 0 || warn "无法切到 Permissive" ;;
    3) warn "运行时无法直接设为 Disabled；需改 /etc/selinux/config 并重启。" ;;
    4) ;;
    *) warn "无效输入";;
  esac
}

submenu_cleanup(){
  clear; subtitle "🧹 卸载 / 恢复子菜单"
  echo "  [1] 备份配置（Bridge / SSH / 整体打包）"
  echo "  [2] 恢复配置（出厂 / 上一个正确版本 / 最新备份）"
  echo "  [3] 完整卸载（Bridge + SSH）"
  echo "  [4] 返回上一级"
  echo
  read -rp "请选择 [1-4]: " _
}
main_menu(){
  clear; banner
  local NET_MODE="$(detect_net_mode)"
  local SE_MODE="$(get_selinux_mode)"

  if [ "$NET_MODE" = "nm" ]; then
    printf "%b\n" "🌐 网络管理由 ${BOLD}NetworkManager${NC} 独占。"
  else
    printf "%b\n" "🌐 当前为 ${BOLD}Legacy${NC} 网络模式。"
  fi
  printf "%b\n\n" "🔐 当前 SELinux 模式：${BOLD}${SE_MODE}${NC}（推荐：Permissive）"

  local VLLINE; VLLINE="$(vlan_overview_line)"

  echo "   [1] SELinux 模式修改"
  echo "   [2] Bridge + VLAN 配置（已配置接口："
  build_iface_lines_block | sed 's/^/       /'
  echo "         ${VLLINE}）"
  echo "   [3] SSH 动态转发与管理（$(ssh_forwarding_enabled && echo 已配置：TCP 转发启用 || echo 未配置：未启用 TCP 转发)）"
  echo "   [4] 检查模式（Bridge + SSH 全面检测）"
  echo "   [5] 卸载 / 恢复"
  echo

  read -rp "👉 请输入选项 [1-5]: " CH
  case "$CH" in
    1) submenu_selinux ;;
    2) submenu_bridge ;;
    3) submenu_ssh ;;
    4) submenu_check ;;
    5) submenu_cleanup ;;
    *) warn "无效输入";;
  esac
}


# main_menu(){
#   clear; banner
#   local NET_MODE="$(detect_net_mode)"
#   local SE_MODE="$(get_selinux_mode)"
#   if [ "$NET_MODE" = "nm" ]; then
#     printf "%b\n" "🌐 网络管理由 ${BOLD}NetworkManager${NC} 独占。"
#   else
#     printf "%b\n" "🌐 当前为 ${BOLD}Legacy${NC} 网络模式。"
#   fi
#   printf "%b\n\n" "🔐 当前 SELinux 模式：${BOLD}${SE_MODE}${NC}（推荐：Permissive）"
#
#   local IFBLOCK; IFBLOCK="$(build_iface_lines_block)"
#   local VLLINE; VLLINE="$(vlan_overview_line)"
#
#   echo "  📘 [1] SELinux 模式修改"
#   # printf "%b\n" "  📘 [2] Bridge + VLAN 配置（已配置接口："
#   # printf "%b"   "${IFBLOCK}\n"
#   # printf "%b\n" "       ${VLLINE}）"
#   echo "  📘 [2] Bridge + VLAN 配置（已配置接口："
#   echo -e "$IFBLOCK"        # ⚠️ 用 echo -e ，而不是 printf
#   echo "       ${VLLINE}）"
#   echo "  📘 [3] SSH 动态转发与管理（$(ssh_forwarding_enabled && echo 已配置：TCP 转发启用 || echo 未配置：未启用 TCP 转发)）"
#   echo "  📘 [4] 检查模式（Bridge + SSH 全面检测）"
#   echo "  📘 [5] 卸载 / 恢复"
#   echo
#
#   read -rp "👉 请输入选项 [1-5]: " CH
#   case "$CH" in
#     1) submenu_selinux ;;
#     2) submenu_bridge ;;
#     3) submenu_ssh ;;
#     4) submenu_check ;;
#     5) submenu_cleanup ;;
#     *) warn "无效输入";;
#   esac
# }

# while true; do
#   main_menu
# done

# === 主循环 ===
while true; do
  main_menu
  echo
  read -rsn1 -p "按任意键返回主菜单..." _
done


ORIG_A

cat > "$XSW_ORIG" <<'ORIG_B'
#!/usr/bin/env bash
set -euo pipefail

# =========================================================
# Unified Stack - Advanced v5
# Systemd / Docker + ACME + Nginx Stream SNI + Multi-Inbounds
# Author: your-team
# =========================================================

# ---------- Color ----------
RED="\033[31m"; GREEN="\033[32m"; YELLOW="\033[33m"; CYAN="\033[36m"; PLAIN="\033[0m"
red(){ echo -e "${RED}$*${PLAIN}"; }
green(){ echo -e "${GREEN}$*${PLAIN}"; }
yellow(){ echo -e "${YELLOW}$*${PLAIN}"; }
cyan(){ echo -e "${CYAN}$*${PLAIN}"; }

# ---------- Paths ----------
BASE_DIR="${UNIFIED_STACK_BASE_DIR:-/opt/unified-stack}"
CONF_DIR="${BASE_DIR}/conf"
RUNTIME_DIR="${BASE_DIR}/run"
LOG_DIR="${BASE_DIR}/logs"
NGX_STREAM_CONF="/etc/nginx/stream.d/unified_stream.conf"
NGX_HTTPD_DIR="/etc/nginx/http.d"
STACK_ENV="${CONF_DIR}/stack.env"
SINGBOX_CONFIG="${CONF_DIR}/sing-box.json"
SINGBOX_SYSTEM_CONFIG="${UNIFIED_STACK_SINGBOX_SYSTEM_CONFIG:-/etc/sing-box/config.json}"
STACK_MANIFEST="${CONF_DIR}/config.sha256"

# Cert unify to /root/.acme (per your requirement)
CERT_DIR="/root/.acme"
CERT_FULLCHAIN="${CERT_DIR}/cert.crt"
CERT_KEY="${CERT_DIR}/private.key"

# ---------- Default Ports (will be scanned and adjusted) ----------
WP_HTTPS_UPSTREAM="127.0.0.1:2096"   # <- YOU asked to use 2096 instead of 8443
XRAY_VLESS_SOCK="127.0.0.1:10003"
XRAY_REALITY_SOCK="127.0.0.1:10004"
XRAY_WS_SOCK="127.0.0.1:10005"
XRAY_GRPC_SOCK="127.0.0.1:10006"
TROJAN_TLS_SOCK="127.0.0.1:10007"
TROJAN_WS_SOCK="127.0.0.1:10008"
TROJAN_GRPC_SOCK="127.0.0.1:10009"
SING_FRONT_SOCK="127.0.0.1:11000"
HY2_PORT="4000"      # UDP
TUIC_PORT="3000"     # UDP
REALITY_ALT_PORT="2000"  # TCP optional

# ---------- Program detection ----------
OS=""
PKG_UPDATE=""
PKG_INSTALL=""
PKG_REMOVE=""
PKG_AUTOREMOVE=""
NGX_SVC="nginx"

need_cmd(){ command -v "$1" >/dev/null 2>&1 || { yellow "安装 $1 ..."; ${PKG_INSTALL} "$1"; }; }

detect_os(){
  local pretty
  pretty="$(grep -i pretty_name /etc/os-release 2>/dev/null | cut -d\" -f2 || true)"
  case "$(echo "$pretty" | tr '[:upper:]' '[:lower:]')" in
    *ubuntu*|*debian*|*kali*)
      OS="debian"
      PKG_UPDATE="apt-get update -y"
      PKG_INSTALL="apt-get install -y"
      PKG_REMOVE="apt-get remove -y"
      PKG_AUTOREMOVE="apt-get autoremove -y"
      ;;
    *centos*|*rocky*|*alma*|*oracle*|*red\ hat*)
      OS="centos"
      PKG_UPDATE="yum -y update"
      PKG_INSTALL="yum -y install"
      PKG_REMOVE="yum -y remove"
      PKG_AUTOREMOVE="yum -y autoremove"
      ;;
    *openeuler*|*rhel*|*red\ hat\ enterprise*)
      OS="centos"
      if command -v dnf >/dev/null 2>&1; then
        PKG_UPDATE="dnf -y makecache"; PKG_INSTALL="dnf -y install"; PKG_REMOVE="dnf -y remove"; PKG_AUTOREMOVE="dnf -y autoremove"
      else
        PKG_UPDATE="yum -y makecache"; PKG_INSTALL="yum -y install"; PKG_REMOVE="yum -y remove"; PKG_AUTOREMOVE="yum -y autoremove"
      fi
      ;;
    *fedora*)
      OS="fedora"
      PKG_UPDATE="dnf -y update"
      PKG_INSTALL="dnf -y install"
      PKG_REMOVE="dnf -y remove"
      PKG_AUTOREMOVE="dnf -y autoremove"
      ;;
    *opensuse*|*suse*|*sles*)
      OS="suse"
      PKG_UPDATE="zypper refresh"; PKG_INSTALL="zypper --non-interactive install"; PKG_REMOVE="zypper --non-interactive remove"; PKG_AUTOREMOVE="zypper --non-interactive remove --clean-deps"
      ;;
    *)
      red "不支持的系统：$pretty"; exit 1;;
  esac
}

ensure_dirs(){
  mkdir -p "${CONF_DIR}" "${RUNTIME_DIR}" "${LOG_DIR}" "/etc/nginx/stream.d" "${NGX_HTTPD_DIR}" "${CERT_DIR}"
}

# ---------- Port scan & choose ----------
is_port_busy() { ss -lntup 2>/dev/null | grep -qE "[: ]$1[ ,]" || lsof -iTCP -sTCP:LISTEN -P -n 2>/dev/null | grep -q ":$1 "; }
next_free_port(){
  # $1: start, $2: proto tcp|udp
  local p="$1" proto="${2:-tcp}" try=0
  while true; do
    if [[ "$proto" == "udp" ]]; then
      ss -lnup 2>/dev/null | grep -qE "[: ]$p[ ,]" || { echo "$p"; return; }
    else
      is_port_busy "$p" || { echo "$p"; return; }
    fi
    p=$((p+1)); try=$((try+1)); [[ $try -gt 200 ]] && { echo "$1"; return; }
  done
}

auto_pick_ports(){
  # Only adjust when busy
  local wp=${WP_HTTPS_UPSTREAM##*:}
  if is_port_busy "$wp"; then
    local newp; newp=$(next_free_port "$wp" tcp)
    WP_HTTPS_UPSTREAM="127.0.0.1:${newp}"
    yellow "WP_HTTPS_UPSTREAM 端口占用，自动调整为 ${WP_HTTPS_UPSTREAM}"
  fi

  for var in XRAY_VLESS_SOCK XRAY_REALITY_SOCK XRAY_WS_SOCK XRAY_GRPC_SOCK TROJAN_TLS_SOCK TROJAN_WS_SOCK TROJAN_GRPC_SOCK SING_FRONT_SOCK; do
    local hostport="${!var}"
    local port="${hostport##*:}"
    if is_port_busy "$port"; then
      local newp; newp=$(next_free_port "$port" tcp)
      eval "$var=\"127.0.0.1:${newp}\""
      yellow "$var 端口占用，自动调整为 $(eval echo \${$var})"
    fi
  done

  # UDP ports
  if ss -lnup | grep -q ":${HY2_PORT} "; then
    local np; np=$(next_free_port "${HY2_PORT}" udp); HY2_PORT="$np"; yellow "HY2_PORT 调整为 ${HY2_PORT}"
  fi
  if ss -lnup | grep -q ":${TUIC_PORT} "; then
    local np; np=$(next_free_port "${TUIC_PORT}" udp); TUIC_PORT="$np"; yellow "TUIC_PORT 调整为 ${TUIC_PORT}"
  fi
  if is_port_busy "${REALITY_ALT_PORT}"; then
    local np; np=$(next_free_port "${REALITY_ALT_PORT}" tcp); REALITY_ALT_PORT="$np"; yellow "REALITY_ALT_PORT 调整为 ${REALITY_ALT_PORT}"
  fi
}

# ---------- Save ENV ----------
save_env(){
  local key value
  umask 077
  {
    printf '# Unified Stack saved configuration. Values are shell-escaped.\n'
    printf '# Deployment mode: systemd|docker\n'
    printf '# Domains (SNI)\n'
    for key in STACK_TLS_MODE DEPLOY_MODE DEPLOYED_COMPONENTS CERT_DIR CERT_FULLCHAIN CERT_KEY PHP_FPM_SERVICE \
      WP_DOMAIN XRAY_VLESS_DOMAIN XRAY_REALITY_DOMAIN XRAY_WS_DOMAIN XRAY_GRPC_DOMAIN \
      TROJAN_DOMAIN TROJAN_WS_DOMAIN TROJAN_GRPC_DOMAIN SING_DOMAIN; do
      printf -v value '%q' "${!key:-}"
      printf '%s=%s\n' "$key" "$value"
    done
    printf '\n# Local backends\n'
    for key in WP_HTTPS_UPSTREAM XRAY_VLESS_SOCK XRAY_REALITY_SOCK XRAY_WS_SOCK XRAY_GRPC_SOCK \
      TROJAN_TLS_SOCK TROJAN_WS_SOCK TROJAN_GRPC_SOCK SING_FRONT_SOCK HY2_PORT TUIC_PORT REALITY_ALT_PORT; do
      printf -v value '%q' "${!key:-}"
      printf '%s=%s\n' "$key" "$value"
    done
    printf '\n# DB (WordPress)\n'
    for key in WP_DB_NAME WP_DB_USER WP_DB_PASS; do
      printf -v value '%q' "${!key:-}"
      printf '%s=%s\n' "$key" "$value"
    done
    printf '\n# Cloudflare credentials\n'
    for key in CF_API_KEY CF_API_TOKEN CF_EMAIL; do
      printf -v value '%q' "${!key:-}"
      printf '%s=%s\n' "$key" "$value"
    done
  } > "${STACK_ENV}"
  chmod 600 "${STACK_ENV}"
  green "配置已保存到 ${STACK_ENV}"
}

load_env_if_exists(){
  [[ -f "${STACK_ENV}" && ! -L "${STACK_ENV}" ]] || { warn "保存的配置不是普通文件；拒绝读取。"; return 1; }
  local metadata owner mode
  metadata="$(stat -c '%u %a' -- "${STACK_ENV}" 2>/dev/null)" || { warn "无法验证保存配置的权限；拒绝读取。"; return 1; }
  read -r owner mode <<< "$metadata"
  [[ "$owner" == 0 && "$mode" == 600 ]] || { warn "保存配置必须由 root 所有且权限为 600；拒绝读取。"; return 1; }
  source "${STACK_ENV}"
}

# ---------- ACME Manager (integrated) ----------
acme_install_prereq(){
  ${PKG_UPDATE}
  ${PKG_INSTALL} curl wget socat openssl lsof cron || ${PKG_INSTALL} cronie
  systemctl enable cron 2>/dev/null || systemctl enable crond 2>/dev/null || true
  systemctl start cron 2>/dev/null || systemctl start crond 2>/dev/null || true
}

acme_install(){
  acme_install_prereq
  if ! command -v ~/.acme.sh/acme.sh >/dev/null 2>&1; then
    local email
    read -rp "请输入 ACME 注册邮箱（直接回车将随机生成）: " email
    if [[ -z "${email}" ]]; then
      email="$(date +%s%N | md5sum | cut -c1-12)@gmail.com"
      yellow "未填邮箱，自动使用：${email}"
    fi
    curl https://get.acme.sh | sh -s email="${email}"
    source ~/.bashrc || true
    ~/.acme.sh/acme.sh --upgrade --auto-upgrade
  fi
  green "acme.sh 已安装/就绪。"
}

acme_set_provider(){
  echo -e "选择证书颁发机构：\n 1) Let’s Encrypt(默认)\n 2) BuyPass\n 3) ZeroSSL"
  read -rp "选择 [1-3]： " p
  case "${p:-1}" in
    2) ~/.acme.sh/acme.sh --set-default-ca --server buypass ;;
    3) ~/.acme.sh/acme.sh --set-default-ca --server zerossl ;;
    *) ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt ;;
  esac
}

acme_issue_http(){
  # 80模式：需先放行 80 / 停止临时占用
  need_cmd lsof
  if lsof -i:80 -sTCP:LISTEN | grep -q .; then
    yellow "80 端口被占用，将尝试临时停止 Nginx后申请证书..."
    systemctl stop nginx || true
  fi
  read -rp "请输入要签发证书的域名（主域，例：example.com）: " WP_DOMAIN
  ~/.acme.sh/acme.sh --issue -d "${WP_DOMAIN}" --standalone -k ec-256
  install_cert_to_std_paths
  systemctl start nginx || true
}

acme_issue_cf(){
  echo "Cloudflare 模式：支持 Global API Key 或 API Token（优先用 Token）。将保存到 ${STACK_ENV}。"
  read -rp "Cloudflare Email: " CF_EMAIL
  read -rp "Cloudflare Global API Key（可空）: " CF_API_KEY
  read -rp "Cloudflare API Token（可空）: " CF_API_TOKEN
  read -rp "请输入要签发证书的域名（主域，例：example.com）: " WP_DOMAIN

  if [[ -n "${CF_API_TOKEN:-}" ]]; then
    export CF_Token="${CF_API_TOKEN}"
    ~/.acme.sh/acme.sh --issue --dns dns_cf -d "${WP_DOMAIN}" -d "*.${WP_DOMAIN}" -k ec-256
  else
    export CF_Key="${CF_API_KEY}"; export CF_Email="${CF_EMAIL}"
    ~/.acme.sh/acme.sh --issue --dns dns_cf -d "${WP_DOMAIN}" -d "*.${WP_DOMAIN}" -k ec-256
  fi
  install_cert_to_std_paths
}

install_cert_to_std_paths(){
  mkdir -p "${CERT_DIR}"
  ~/.acme.sh/acme.sh --install-cert -d "${WP_DOMAIN}" \
    --key-file "${CERT_KEY}" --fullchain-file "${CERT_FULLCHAIN}" --ecc
  echo "0 0 * * * root ~/.acme.sh/acme.sh --cron -f >/dev/null 2>&1" >/etc/cron.d/unified-acme
  green "证书已安装到：\n - ${CERT_FULLCHAIN}\n - ${CERT_KEY}"
}

acme_view(){
  ~/.acme.sh/acme.sh --list
}

acme_renew_now(){
  ~/.acme.sh/acme.sh --cron -f
  green "已触发手动续期。"
}

# ---------- 443 Mode ----------
choose_443_mode(){
  cat <<'EOF'

请选择 443 端口复用模式：
--------------------------------------------------
1) Nginx Stream SNI 分流 （默认 / 推荐）
   └─ 按域名分流，代理与 WordPress 共用443但独立子域，
      WordPress 使用主域名，不受影响。

2) Sing-box ShadowTLS SNI 分流
   └─ 由 Sing-box 接管443，按SNI分流，
      WordPress 流量自动回落至 Nginx 提供网页。

3) Nginx HTTP 反向代理模式
   └─ 使用 Nginx HTTP 路径或子域分流，
      WordPress 根目录 / 与代理路径如 /xray/ /sing/ 共存。
--------------------------------------------------
EOF
  read -rp "请选择模式 [1-3]（直接回车=1）: " mode
  case "${mode:-1}" in
    2) STACK_TLS_MODE="shadowtls_sni" ;;
    3) STACK_TLS_MODE="http_reverse" ;;
    *) STACK_TLS_MODE="stream_sni" ;;
  esac
  green "443 模式：${STACK_TLS_MODE}"
}

# ---------- Deploy mode ----------
choose_deploy_mode(){
  echo -e "选择安装方式：\n 1) Systemd（默认）\n 2) Docker + docker-compose"
  read -rp "请选择 [1-2]（回车=1）: " m
  case "${m:-1}" in
    2) DEPLOY_MODE="docker" ;;
    *) DEPLOY_MODE="systemd" ;;
  esac
  green "部署模式：${DEPLOY_MODE}"
}

# ---------- Domains input ----------
input_domains(){
  read -rp "请输入 WordPress 主域（例如 example.com）: " WP_DOMAIN
  read -rp "VLESS Vision 子域（默认 v.${WP_DOMAIN}）: " XRAY_VLESS_DOMAIN
  XRAY_VLESS_DOMAIN="${XRAY_VLESS_DOMAIN:-v.${WP_DOMAIN}}"
  read -rp "VLESS Reality 子域（默认 r.${WP_DOMAIN}）: " XRAY_REALITY_DOMAIN
  XRAY_REALITY_DOMAIN="${XRAY_REALITY_DOMAIN:-r.${WP_DOMAIN}}"
  read -rp "VLESS WS 子域（默认 ws.${WP_DOMAIN}）: " XRAY_WS_DOMAIN
  XRAY_WS_DOMAIN="${XRAY_WS_DOMAIN:-ws.${WP_DOMAIN}}"
  read -rp "VLESS gRPC 子域（默认 grpc.${WP_DOMAIN}）: " XRAY_GRPC_DOMAIN
  XRAY_GRPC_DOMAIN="${XRAY_GRPC_DOMAIN:-grpc.${WP_DOMAIN}}"
  read -rp "Trojan TLS 子域（默认 t.${WP_DOMAIN}）: " TROJAN_DOMAIN
  TROJAN_DOMAIN="${TROJAN_DOMAIN:-t.${WP_DOMAIN}}"
  read -rp "Trojan WS 子域（默认 tws.${WP_DOMAIN}）: " TROJAN_WS_DOMAIN
  TROJAN_WS_DOMAIN="${TROJAN_WS_DOMAIN:-tws.${WP_DOMAIN}}"
  read -rp "Trojan gRPC 子域（默认 tgrpc.${WP_DOMAIN}）: " TROJAN_GRPC_DOMAIN
  TROJAN_GRPC_DOMAIN="${TROJAN_GRPC_DOMAIN:-tgrpc.${WP_DOMAIN}}"
  read -rp "Sing 前置子域（默认 s.${WP_DOMAIN}）: " SING_DOMAIN
  SING_DOMAIN="${SING_DOMAIN:-s.${WP_DOMAIN}}"
}

# ---------- WordPress DB input ----------
input_wp_db(){
  read -rp "WordPress 数据库名（默认 wpdb）: " WP_DB_NAME
  WP_DB_NAME="${WP_DB_NAME:-wpdb}"
  read -rp "WordPress 数据库用户（默认 wpuser）: " WP_DB_USER
  WP_DB_USER="${WP_DB_USER:-wpuser}"
  read -rp "WordPress 数据库密码: " WP_DB_PASS
  : "${WP_DB_PASS:?数据库密码不可为空}"
}

# ---------- Nginx Stream (SNI) ----------
render_nginx_stream(){
  ${PKG_INSTALL} nginx
  mkdir -p /etc/nginx/stream.d "${NGX_HTTPD_DIR}"
  # Stream SNI 路由（443）
  cat > "${NGX_STREAM_CONF}" <<EOF
# ==== Unified Stack: Nginx Stream SNI ====
map \$ssl_preread_server_name \$backend {
    ${WP_DOMAIN}              wp_backend;
    ${XRAY_VLESS_DOMAIN}      xray_vless;
    ${XRAY_REALITY_DOMAIN}    xray_reality;
    ${XRAY_WS_DOMAIN}         xray_ws;
    ${XRAY_GRPC_DOMAIN}       xray_grpc;
    ${TROJAN_DOMAIN}          trojan_tls;
    ${TROJAN_WS_DOMAIN}       trojan_ws;
    ${TROJAN_GRPC_DOMAIN}     trojan_grpc;
    ${SING_DOMAIN}            sing_entry;
    default                   wp_backend;
}

upstream wp_backend     { server ${WP_HTTPS_UPSTREAM};     }
upstream xray_vless     { server ${XRAY_VLESS_SOCK};       }
upstream xray_reality   { server ${XRAY_REALITY_SOCK};     }
upstream xray_ws        { server ${XRAY_WS_SOCK};          }
upstream xray_grpc      { server ${XRAY_GRPC_SOCK};        }
upstream trojan_tls     { server ${TROJAN_TLS_SOCK};       }
upstream trojan_ws      { server ${TROJAN_WS_SOCK};        }
upstream trojan_grpc    { server ${TROJAN_GRPC_SOCK};      }
upstream sing_entry     { server ${SING_FRONT_SOCK};       }

server {
    listen 443 reuseport;
    listen [::]:443 reuseport;
    ssl_preread on;
    proxy_pass \$backend;
}
# ==== End ====
EOF

  # WordPress 本地 HTTPS 上游（被 stream 回落）
  cat > "${NGX_HTTPD_DIR}/wordpress_upstream.conf" <<EOF
server {
    listen 127.0.0.1:${WP_HTTPS_UPSTREAM##*:} ssl http2;
    server_name ${WP_DOMAIN};
    ssl_certificate     ${CERT_FULLCHAIN};
    ssl_certificate_key ${CERT_KEY};

    root /var/www/html;
    index index.php index.html;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }
    location ~ \.php\$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php-fpm.sock;
    }
}
EOF

  # 80 到 443 重定向（公网）
  cat > "${NGX_HTTPD_DIR}/redirect_80.conf" <<EOF
server {
    listen 80;
    server_name ${WP_DOMAIN} ${XRAY_VLESS_DOMAIN} ${XRAY_REALITY_DOMAIN} ${XRAY_WS_DOMAIN} ${XRAY_GRPC_DOMAIN} ${TROJAN_DOMAIN} ${TROJAN_WS_DOMAIN} ${TROJAN_GRPC_DOMAIN} ${SING_DOMAIN};
    return 301 https://\$host\$request_uri;
}
EOF

  # 确保 nginx.conf 包含 http.d 与 stream.d
  if ! grep -q "stream.d" /etc/nginx/nginx.conf 2>/dev/null; then
    sed -i '1i include /etc/nginx/stream.d/*.conf;' /etc/nginx/nginx.conf || true
  fi
  if ! grep -q "http.d" /etc/nginx/nginx.conf 2>/dev/null; then
    sed -i 's@include /etc/nginx/conf.d/\*.conf;@include /etc/nginx/conf.d/*.conf;\n    include /etc/nginx/http.d/*.conf;@' /etc/nginx/nginx.conf || true
  fi

  nginx -t
  systemctl enable nginx
  systemctl restart nginx
  green "Nginx Stream SNI 已渲染并启用。"
}

# ---------- Xray / Sing-box / Tuic / HY2 渲染（Systemd示意，Docker时会生成 compose） ----------
install_php_wp_mariadb(){
  ${PKG_INSTALL} nginx php-fpm php-mysql mariadb-server unzip curl wget
  systemctl enable php-fpm mariadb
  systemctl start mariadb

  mysql -uroot -e "CREATE DATABASE IF NOT EXISTS \`${WP_DB_NAME}\` DEFAULT CHARACTER SET utf8mb4;"
  mysql -uroot -e "CREATE USER IF NOT EXISTS '${WP_DB_USER}'@'localhost' IDENTIFIED BY '${WP_DB_PASS}';"
  mysql -uroot -e "GRANT ALL PRIVILEGES ON \`${WP_DB_NAME}\`.* TO '${WP_DB_USER}'@'localhost'; FLUSH PRIVILEGES;"

  mkdir -p /var/www/html && cd /var/www/html
  if [[ ! -f index.php ]]; then
    curl -sL https://wordpress.org/latest.zip -o wp.zip
    unzip -q wp.zip && mv wordpress/* . && rmdir wordpress && rm -f wp.zip
    cp wp-config-sample.php wp-config.php
    sed -i "s/database_name_here/${WP_DB_NAME}/" wp-config.php
    sed -i "s/username_here/${WP_DB_USER}/" wp-config.php
    sed -i "s/password_here/${WP_DB_PASS}/" wp-config.php
  fi

  systemctl restart php-fpm
  green "WordPress + Nginx + MariaDB 已部署。"
}

render_xray_systemd_min(){
  ${PKG_INSTALL} wget
  bash <(curl -fsSL https://raw.githubusercontent.com/XTLS/Xray-install/main/install-release.sh) >/dev/null
  mkdir -p /etc/xray
  # 仅示意：Vision/Reality/WS/GRPC/Trojan TLS/WS/GRPC 多入站（监听本地套接字/端口）
  cat > /etc/xray/config.json <<EOF
{
  "inbounds": [
    { "listen": "${XRAY_VLESS_SOCK%:*}", "port": ${XRAY_VLESS_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)","flow":"xtls-rprx-vision"}],"decryption":"none"},
      "streamSettings": {"network":"tcp","security":"tls",
        "tlsSettings":{"certificates":[{"certificateFile":"${CERT_FULLCHAIN}","keyFile":"${CERT_KEY}"}]}}
    },
    { "listen": "${XRAY_REALITY_SOCK%:*}", "port": ${XRAY_REALITY_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)","flow":"xtls-rprx-vision"}],"decryption":"none"},
      "streamSettings": {"network":"tcp","security":"reality",
        "realitySettings":{"dest":"${WP_DOMAIN}:443","serverNames":["${XRAY_REALITY_DOMAIN}"],"privateKey":"$(xray x25519 2>/dev/null | awk '/Private/{print $3;exit}')"}}
    },
    { "listen": "${XRAY_WS_SOCK%:*}", "port": ${XRAY_WS_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)"}],"decryption":"none"},
      "streamSettings": {"network":"ws","wsSettings":{"path":"/vws"}}
    },
    { "listen": "${XRAY_GRPC_SOCK%:*}", "port": ${XRAY_GRPC_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)"}],"decryption":"none"},
      "streamSettings": {"network":"grpc","grpcSettings":{"serviceName":"vdngrpc"}}
    },
    { "listen": "${TROJAN_TLS_SOCK%:*}", "port": ${TROJAN_TLS_SOCK##*:}, "protocol": "trojan",
      "settings": {"clients":[{"password":"$(openssl rand -hex 16)"}]},
      "streamSettings": {"network":"tcp","security":"tls",
        "tlsSettings":{"certificates":[{"certificateFile":"${CERT_FULLCHAIN}","keyFile":"${CERT_KEY}"}]}}
    },
    { "listen": "${TROJAN_WS_SOCK%:*}", "port": ${TROJAN_WS_SOCK##*:}, "protocol": "trojan",
      "settings": {"clients":[{"password":"$(openssl rand -hex 16)"}]},
      "streamSettings": {"network":"ws","wsSettings":{"path":"/tws"}}
    },
    { "listen": "${TROJAN_GRPC_SOCK%:*}", "port": ${TROJAN_GRPC_SOCK##*:}, "protocol": "trojan",
      "settings": {"clients":[{"password":"$(openssl rand -hex 16)"}]},
      "streamSettings": {"network":"grpc","grpcSettings":{"serviceName":"tdngrpc"}}
    }
  ],
  "outbounds":[{"protocol":"freedom"}]
}
EOF
  systemctl enable xray && systemctl restart xray
  green "Xray 多入站（本地端口）已启用。"
}

render_singbox_systemd_min(){
  # 官方发布包：按包管理器与 CPU 架构选择，未知平台安全退出。
  if ! command -v sing-box >/dev/null 2>&1; then
    local machine arch suffix version package_file
    machine="$(uname -m)"
    case "$machine" in x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) err "sing-box 暂不支持架构：$machine"; return 1 ;; esac
    case "$OS" in debian) suffix=deb ;; centos|fedora|suse) suffix=rpm ;; *) err "sing-box 自动安装仅支持 Debian/Ubuntu、RPM 与 SUSE 系。"; return 1 ;; esac
    have curl && have jq || { err "安装 sing-box 需要 curl 和 jq。"; return 1; }
    version="$(curl -fsSL https://api.github.com/repos/SagerNet/sing-box/releases/latest | jq -er '.tag_name')" || return 1
    package_file="${RUNTIME_DIR}/sing-box_${version#v}_linux_${arch}.${suffix}"
    curl -fL --retry 2 -o "$package_file" "https://github.com/SagerNet/sing-box/releases/download/${version}/sing-box_${version#v}_linux_${arch}.${suffix}" || return 1
    case "$suffix" in
      deb) dpkg -i "$package_file" || { ${PKG_INSTALL} -f; dpkg -i "$package_file"; } ;;
      rpm) if command -v dnf >/dev/null 2>&1; then dnf install -y "$package_file"; elif command -v yum >/dev/null 2>&1; then yum install -y "$package_file"; elif command -v zypper >/dev/null 2>&1; then zypper --non-interactive install "$package_file"; else return 1; fi ;;
    esac || return 1
    command -v sing-box >/dev/null 2>&1 || { err "sing-box 安装后仍不可用。"; return 1; }
  fi
  mkdir -p "$(dirname "$SINGBOX_SYSTEM_CONFIG")"
  local config_backup="${RUNTIME_DIR}/sing-box-config.$$.bak" system_config_backup="${RUNTIME_DIR}/sing-box-system-config.$$.bak" had_config=0 had_system_config=0
  if [[ -e "$SINGBOX_CONFIG" || -e "$SINGBOX_SYSTEM_CONFIG" ]]; then
    confirm "将重新生成 sing-box 配置并备份现有文件，继续？" || { info "已取消，未修改配置或服务。"; return 0; }
  fi
  if [[ -e "$SINGBOX_CONFIG" ]]; then cp -a "$SINGBOX_CONFIG" "$config_backup" || return 1; had_config=1; fi
  if [[ -e "$SINGBOX_SYSTEM_CONFIG" ]]; then cp -a "$SINGBOX_SYSTEM_CONFIG" "$system_config_backup" || return 1; had_system_config=1; fi
  cat > "$SINGBOX_CONFIG" <<EOF
{
  "inbounds": [
    { "type":"shadowtls", "tag":"st-in", "listen":"${SING_FRONT_SOCK%:*}", "listen_port": ${SING_FRONT_SOCK##*:}, "version":3,
      "users":[{"name":"u","password":"$(openssl rand -base64 32)"}],
      "handshake":{"server":"www.apple.com","server_port":443},
      "handshake_for_server_name":{
        "${XRAY_REALITY_DOMAIN}":{"server":"${XRAY_REALITY_SOCK%:*}","server_port":${XRAY_REALITY_SOCK##*:}},
        "${WP_DOMAIN}":{"server":"${WP_HTTPS_UPSTREAM%:*}","server_port":${WP_HTTPS_UPSTREAM##*:}}
      },
      "strict_mode":true,
      "detour":"ss-in"
    },
    { "type":"shadowsocks","tag":"ss-in","listen":"127.0.0.1","method":"2022-blake3-chacha20-poly1305","password":"$(openssl rand -base64 32)"},
    { "type":"hysteria2","tag":"hy2-in","listen":"::","listen_port": ${HY2_PORT},
      "up_mbps": 100, "down_mbps": 100, "tls":{"enabled":true,"certificate_path":"${CERT_FULLCHAIN}","key_path":"${CERT_KEY}"},
      "users":[{"name":"h2","password":"$(openssl rand -hex 16)"}]
    }
  ],
  "outbounds":[{"type":"direct"}]
}
EOF
  if ! sing-box check -c "$SINGBOX_CONFIG"; then
    (( had_config )) && cp -a "$config_backup" "$SINGBOX_CONFIG" || rm -f "$SINGBOX_CONFIG"
    (( had_system_config )) && cp -a "$system_config_backup" "$SINGBOX_SYSTEM_CONFIG" || rm -f "$SINGBOX_SYSTEM_CONFIG"
    err "sing-box 配置校验失败，已恢复原配置。"; return 1
  fi
  install -m 0644 "$SINGBOX_CONFIG" "$SINGBOX_SYSTEM_CONFIG" || {
    (( had_config )) && cp -a "$config_backup" "$SINGBOX_CONFIG" || rm -f "$SINGBOX_CONFIG"
    (( had_system_config )) && cp -a "$system_config_backup" "$SINGBOX_SYSTEM_CONFIG" || rm -f "$SINGBOX_SYSTEM_CONFIG"
    return 1
  }
  sha256sum "$SINGBOX_CONFIG" "$SINGBOX_SYSTEM_CONFIG" > "$STACK_MANIFEST"
  chmod 600 "$STACK_MANIFEST"
  systemctl enable sing-box && systemctl restart sing-box && systemctl is-active --quiet sing-box || {
    (( had_config )) && cp -a "$config_backup" "$SINGBOX_CONFIG" || rm -f "$SINGBOX_CONFIG"
    (( had_system_config )) && cp -a "$system_config_backup" "$SINGBOX_SYSTEM_CONFIG" || rm -f "$SINGBOX_SYSTEM_CONFIG"
    err "sing-box 启动/验证失败，已尝试恢复原配置。"; return 1;
  }
  rm -f "$config_backup" "$system_config_backup"
  green "sing-box（ShadowTLS+SNI / HY2 / SS）已启用。"
}

render_tuic_systemd_min(){
  # 以 docker 版本为佳，这里给 systemd 样例
  ${PKG_INSTALL} docker.io docker-compose-plugin || true
  mkdir -p ${BASE_DIR}/docker/tuic
  cat > ${BASE_DIR}/docker/tuic/config.json <<EOF
{
  "server": "[::]:${TUIC_PORT}",
  "users": {"$(uuidgen)": "password"},
  "certificate": "${CERT_FULLCHAIN}",
  "private_key": "${CERT_KEY}",
  "congestion_control":"bbr","alpn":["h3"],"dual_stack":true
}
EOF
  cat > ${BASE_DIR}/docker/docker-compose.yml <<'EOF'
services:
  tuic:
    image: monkeyray/tuic
    network_mode: host
    restart: always
    volumes:
      - ./tuic/config.json:/etc/tuic/config.json
      - /root/.acme:/root/.acme:ro
EOF
  (cd ${BASE_DIR}/docker && docker compose up -d)
  green "Tuic v5（Docker）已启用。"
}

render_hy2_docker(){
  mkdir -p ${BASE_DIR}/docker/hy2
  cat > ${BASE_DIR}/docker/hy2/server.yaml <<EOF
listen: :${HY2_PORT}
tls:
  cert: ${CERT_FULLCHAIN}
  key: ${CERT_KEY}
auth:
  type: password
  password: $(openssl rand -hex 12)
EOF
  # 追加到 compose
  awk '
    /services:/ && !p {print; print "  hysteria:\n    image: teddysun/hysteria\n    network_mode: host\n    restart: always\n    volumes:\n      - ./hy2:/etc/hysteria\n      - /root/.acme:/root/.acme:ro"; p=1; next}1
  ' ${BASE_DIR}/docker/docker-compose.yml > ${BASE_DIR}/docker/docker-compose.yml.new || true
  mv -f ${BASE_DIR}/docker/docker-compose.yml.new ${BASE_DIR}/docker/docker-compose.yml || true
  (cd ${BASE_DIR}/docker && docker compose up -d)
  green "Hysteria2（Docker）已启用。"
}

# ---------- Menus ----------
default_one_click(){
  cyan "一键默认安装：Nginx Stream SNI + Systemd + ACME + Xray + Sing-box + WordPress"
  need_cmd jq
  need_cmd curl
  need_cmd wget
  need_cmd lsof
  need_cmd unzip
  choose_443_mode   # 默认 stream_sni
  choose_deploy_mode # 默认 systemd
  input_domains
  input_wp_db

  auto_pick_ports
  save_env

  acme_install
  echo -e "选择 ACME 模式：\n 1) HTTP 80\n 2) Cloudflare（推荐）"
  read -rp "选择 [1-2]（默认2）：" ac
  if [[ "${ac:-2}" == "1" ]]; then acme_issue_http; else acme_issue_cf; fi

  render_nginx_stream

  install_php_wp_mariadb
  render_xray_systemd_min
  render_singbox_systemd_min
  render_tuic_systemd_min
  render_hy2_docker

  green "✅ 一键安装完成。"
}

cert_manager_menu(){
  while true; do
    echo -e "\n证书管理：\n 1) 安装/升级 acme.sh\n 2) 切换颁发机构\n 3) 80 模式签发\n 4) Cloudflare 模式签发\n 5) 查看证书\n 6) 手动续期\n 0) 返回主菜单"
    read -rp "选择：" c
    case "$c" in
      1) acme_install ;;
      2) acme_set_provider ;;
      3) acme_issue_http ;;
      4) acme_issue_cf ;;
      5) acme_view ;;
      6) acme_renew_now ;;
      0) break ;;
    esac
  done
}

status_view(){
  local repair_sing=0 config_ok=0
  if [[ -f "$STACK_ENV" ]]; then load_env_if_exists || return 0; fi
  systemctl is-active nginx && echo "Nginx: active" || echo "Nginx: inactive"
  systemctl is-active xray && echo "Xray: active" || echo "Xray: inactive"
  systemctl is-active sing-box && echo "Sing-box: active" || { echo "Sing-box: inactive"; repair_sing=1; }
  if [[ -s "$SINGBOX_CONFIG" && -s "$STACK_MANIFEST" ]] && (cd / && sha256sum -c "$STACK_MANIFEST" >/dev/null 2>&1) && sing-box check -c "$SINGBOX_CONFIG" >/dev/null 2>&1; then
    config_ok=1
  else
    warn "sing-box 配置与已保存校验值不一致或无法验证；为保护手工修改，不自动覆盖/重启。"
  fi
  if (( repair_sing && config_ok )); then
    read -r -p "配置校验通过。是否启动 sing-box 并验证？[y/N]: " repair_answer
    if [[ "$repair_answer" =~ ^[Yy]$ ]]; then
      if systemctl start sing-box && systemctl is-active --quiet sing-box; then ok "sing-box 已启动并验证。"; else systemctl stop sing-box >/dev/null 2>&1 || true; err "sing-box 启动失败；已尝试停止本次启动的服务，保留配置，请人工检查 journalctl。"; fi
    else
      info "未改变服务状态。"
    fi
  fi
  docker ps --format 'table {{.Names}}\t{{.Status}}' 2>/dev/null | sed '1s/^/Docker 容器：\n/'
}

deployed_info(){
  load_env_if_exists
  echo "=== 已部署参数 ==="
  cat "${STACK_ENV}"
}

whiptail_manual_menu(){
  need_cmd whiptail
  local choices
  choices=$(whiptail --title "手动部署（空格选择，多选）" \
    --checklist "请选择需要安装/渲染的组件：" 20 70 10 \
      "ACME" "证书签发/续期模块" ON \
      "NGINX_STREAM" "Nginx Stream SNI 路由" ON \
      "WORDPRESS" "WordPress + PHP-FPM + MariaDB" ON \
      "XRAY" "Xray 多入站（本地端口）" ON \
      "SING" "sing-box (ShadowTLS/HY2/SS)" ON \
      "TUIC" "Tuic v5 (Docker)" OFF \
      "HY2" "Hysteria2 (Docker)" OFF \
      3>&1 1>&2 2>&3)
  local exitcode=$?
  [[ $exitcode -ne 0 ]] && return 0

  input_domains
  input_wp_db
  auto_pick_ports
  save_env

  if [[ "$choices" == *"ACME"* ]]; then
    acme_install
    # 询问签发方式
    echo -e "ACME 签发：\n 1) HTTP 80\n 2) Cloudflare"
    read -rp "选择 [1-2]（默认 2）：" m
    if [[ "${m:-2}" == "1" ]]; then acme_issue_http; else acme_issue_cf; fi
  fi
  if [[ "$choices" == *"NGINX_STREAM"* ]]; then render_nginx_stream; fi
  if [[ "$choices" == *"WORDPRESS"* ]]; then install_php_wp_mariadb; fi
  if [[ "$choices" == *"XRAY"* ]]; then render_xray_systemd_min; fi
  if [[ "$choices" == *"SING"* ]]; then render_singbox_systemd_min; fi
  if [[ "$choices" == *"TUIC"* ]]; then render_tuic_systemd_min; fi
  if [[ "$choices" == *"HY2"* ]]; then render_hy2_docker; fi

  green "手动部署完成。"
}

main_menu(){
  echo
  echo "请选择操作（回车=1 一键安装）："
  echo "1) 一键安装/手动部署（默认一键安装 Xray/Sing-box/WordPress）"
  echo "2) 仅管理证书 (查看/续期/签发/切换域名)"
  echo "3) 查看系统状态 (Xray/Sing-box/WordPress)"
  echo "4) 查看已部署信息 (域名、端口、UUID、公钥等)"
  echo "5) 退出"
  read -rp "选择 [1-5]：" sel
  case "${sel:-1}" in
    1)
      echo -e "选择：\n 1) 一键安装（默认）\n 2) 手动部署（whiptail 多选）"
      read -rp "选择 [1-2]（回车=1）：" s2
      if [[ "${s2:-1}" == "2" ]]; then whiptail_manual_menu; else default_one_click; fi
      ;;
    2) cert_manager_menu ;;
    3) status_view ;;
    4) deployed_info ;;
    5) exit 0 ;;
    *) default_one_click ;;
  esac
}

# ---------- Bootstrap ----------
[[ $EUID -ne 0 ]] && { red "请使用 root 运行"; exit 1; }
detect_os
ensure_dirs

main_menu


ORIG_B

chmod +x "$SSH_MGR_ORIG" "$XSW_ORIG" 2>/dev/null || true

# Bridge/VLAN belongs to the embedded SSH/bridge suite (which launches SB_FILE).
# XSW_ORIG is the separate service installer and must never be used as its fallback.
HAS_VLAN_IN_SSH=1; HAS_VLAN_IN_XSW=0

# --------------------------- 台账记录 ---------------------------
EXEC_LOG=() # 每项: 模块|mode|commands|outputs
log_exec(){
  local module="$1"; local mode="$2"; local commands="$3"; local outputs="${4:-}"
  EXEC_LOG+=("${module}|${mode}|${commands}|${outputs}")
}
json_quote(){
  local value="$1"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=${value//$'\n'/\\n}
  value=${value//$'\r'/\\r}
  value=${value//$'\t'/\\t}
  printf '"%s"' "$value"
}
write_json_log(){
  local ts system
  ts=$(date -Iseconds)
  system=$( . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-${ID:-unknown}}" )
  {
    echo "{"
    printf '  "timestamp": %s,\n' "$(json_quote "$ts")"
    printf '  "system": %s,\n' "$(json_quote "$system")"
    printf '  "pm": %s,\n' "$(json_quote "$PM")"
    printf '  "firewall": %s,\n' "$(json_quote "$FIREWALL")"
    printf '  "net_stack": %s,\n' "$(json_quote "$NET_STACK")"
    printf '  "selinux": %s,\n' "$(json_quote "$(detect_selinux)")"
    echo "  \"execution_log\": ["
    local first=1
    for item in "${EXEC_LOG[@]}"; do
      local module mode commands outputs rest
      module="${item%%|*}"; rest="${item#*|}"
      mode="${rest%%|*}"; rest="${rest#*|}"
      commands="${rest%%|*}"; outputs="${rest#*|}"
      [[ $first -eq 0 ]] && echo ","
      first=0
      printf '    {"module": %s, "mode": %s, "commands": %s, "outputs": %s}' \
        "$(json_quote "$module")" "$(json_quote "$mode")" \
        "$(json_quote "$commands")" "$(json_quote "$outputs")"
    done
    echo
    echo "  ]"
    echo "}"
  } > "$LOG_JSON"
}

# --------------------------- 系统检测 ---------------------------
OS_ID=""; OS_VER=""; PM="unknown"; FIREWALL="none"; NET_STACK="unknown"
NETWORK_BACKUP_DIR="/root/oe-bridge-backups"
ensure_root(){ if [[ $EUID -ne 0 ]]; then err "请以 root 运行。"; exit 1; fi; }
have_cmd(){ command -v "$1" >/dev/null 2>&1; }

backup_network_file(){
  local source="$1" stamp target
  [[ -e "$source" ]] || { printf ''; return 0; }
  mkdir -p "$NETWORK_BACKUP_DIR" || return 1
  chmod 700 "$NETWORK_BACKUP_DIR" || return 1
  stamp="$(date +%Y%m%d-%H%M%S)-$$"
  target="$NETWORK_BACKUP_DIR/$(basename "$source").$stamp"
  cp -a -- "$source" "$target" || return 1
  printf '%s' "$target"
}

restore_network_file(){
  local target="$1" backup="$2"
  if [[ -n "$backup" ]]; then cp -a -- "$backup" "$target"
  else rm -f -- "$target"
  fi
}

valid_net_name(){ [[ "$1" =~ ^[a-zA-Z0-9_.:-]{1,15}$ ]]; }
valid_vlan_id(){ [[ "$1" =~ ^[0-9]{1,4}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 4094 )); }
valid_ipv4_cidr(){
  local value="$1" address prefix octet
  [[ "$value" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]] || return 1
  address="${value%/*}"; prefix="${value#*/}"
  IFS='.' read -r -a octets <<< "$address"
  for octet in "${octets[@]}"; do (( 10#$octet <= 255 )) || return 1; done
  (( 10#$prefix <= 32 ))
}

confirm_network_apply(){
  local summary="$1" answer=""
  echo "即将应用网络变更：$summary"
  read -r -p "已确认备份并理解网络可能短暂中断，继续？[y/N]: " answer
  [[ "$answer" =~ ^[yY]$ ]]
}

prefix_to_netmask(){
  local prefix="$1" bits consumed octet
  (( 10#$prefix >= 0 && 10#$prefix <= 32 )) || return 1
  for bits in 24 16 8 0; do
    consumed=$(( 24 - bits ))
    if (( 10#$prefix >= consumed + 8 )); then octet=255
    elif (( 10#$prefix <= consumed )); then octet=0
    else octet=$(( 256 - (1 << (8 - (10#$prefix - consumed))) )); fi
    printf '%s%s' "$octet" "$([[ $bits -eq 0 ]] || printf '.')"
  done
}

apply_netplan_safely(){
  local target="$1" backup="$2"
  if ! netplan generate; then
    warn "netplan generate 校验失败，恢复原配置。"
    restore_network_file "$target" "$backup"
    return 1
  fi
  if ! netplan try --timeout 120; then
    warn "netplan try 未确认或应用失败，恢复原配置。"
    restore_network_file "$target" "$backup"
    if ! netplan generate || ! netplan apply; then
      err "旧网络配置恢复后重新应用失败，请从备份目录检查：$NETWORK_BACKUP_DIR"
    fi
    return 1
  fi
}

detect_system(){
  if [[ -f /etc/os-release ]]; then . /etc/os-release; OS_ID="${ID:-}"; OS_VER="${VERSION_ID:-}"; fi
  if have_cmd dnf; then PM="dnf"
  elif have_cmd yum; then PM="yum"
  elif have_cmd apt; then PM="apt"
  else PM="unknown"; fi

  if systemctl list-unit-files 2>/dev/null | grep -q '^firewalld\.service'; then FIREWALL="firewalld"
  elif have_cmd ufw; then FIREWALL="ufw"
  else FIREWALL="none"; fi

  if have_cmd nmcli && systemctl is-active --quiet NetworkManager 2>/dev/null; then NET_STACK="nmcli"
  elif [[ -d /etc/netplan ]]; then NET_STACK="netplan"
  elif [[ -f /etc/network/interfaces ]]; then NET_STACK="ifupdown"
  elif [[ -d /etc/systemd/network ]]; then NET_STACK="systemd-networkd"
  else NET_STACK="unknown"; fi
}

ask_system_when_unknown(){
  if [[ "$PM" == "unknown" || "$NET_STACK" == "unknown" ]]; then
    warn "未能完全识别当前系统/网络栈。"
    echo "  1) openEuler / RHEL / CentOS (dnf/yum + NetworkManager)"
    echo "  2) Ubuntu (apt + netplan)"
    echo "  3) Debian (apt + ifupdown 或 netplan)"
    echo "  4) 跳过"
    read -r -p "👉  请选择 [1-4]: " sel
    case "$sel" in
      1) PM=$(have_cmd dnf && echo dnf || echo yum); NET_STACK="nmcli";;
      2) PM="apt"; NET_STACK="netplan";;
      3) PM="apt"; NET_STACK=$( [[ -d /etc/netplan ]] && echo netplan || echo ifupdown );;
      *) :;;
    esac
  fi
}

detect_nm_mode(){
  case "$NET_STACK" in
    nmcli) echo -e "🌐 网络管理由 NetworkManager 独占。";;
    netplan) echo -e "🌐 当前使用 netplan（Ubuntu/Debian 常见）。";;
    ifupdown) echo -e "🌐 当前使用 ifupdown（/etc/network/interfaces）。";;
    systemd-networkd) echo -e "🌐 当前使用 systemd-networkd。";;
    *) echo -e "🌐 未检测到主流网络栈。";;
  esac
}

# --------------------------- 依赖预检 ---------------------------
pkg_install(){
  local pkgs=("$@")
  [[ ${#pkgs[@]} -eq 0 ]] && return 0
  if [[ "$PM" == "dnf" ]]; then dnf -y install "${pkgs[@]}" || true
  elif [[ "$PM" == "yum" ]]; then yum -y install "${pkgs[@]}" || true
  elif [[ "$PM" == "apt" ]]; then apt update || true; DEBIAN_FRONTEND=noninteractive apt -y install "${pkgs[@]}" || true
  else warn "未知包管理器，无法自动安装：${pkgs[*]}"; fi
}

offer_upgrade_check(){
  echo
  read -r -p "是否检查可升级组件？（不会强制升级）[y/N]: " yn
  if [[ "$yn" =~ ^[yY]$ ]]; then
    if [[ "$PM" == "apt" ]]; then
      apt update || true
      echo "可升级列表（前 20 行）:"
      apt list --upgradable 2>/dev/null | sed -n '1,20p' || true
    elif [[ "$PM" == "dnf" || "$PM" == "yum" ]]; then
      echo "可升级列表（前 40 行）:"
      (dnf check-update || true) 2>/dev/null | sed -n '1,40p' || true
    fi
  fi
}

smart_preflight(){
  # $1 标题；$2 必需命令（空格分隔）；$3 建议包（空格分隔）；$4+ 描述
  local title="$1"; shift
  local cmds_line="${1:-}"; shift || true
  local pkgs_line="${1:-}"; shift || true
  local extra="$*"
  IFS=' ' read -r -a CMDS <<< "$cmds_line"
  IFS=' ' read -r -a PKGS <<< "$pkgs_line"

  local missing=()
  for c in "${CMDS[@]}"; do have_cmd "$c" || missing+=("$c"); done

  banner "$title"
  echo -e "🧠  将要执行：${extra}"
  echo "--------------------------------------------------------------"
  echo "环境：PM=$PM  FW=$FIREWALL  NET_STACK=$NET_STACK"
  echo "需要命令：${CMDS[*]:-无}"
  if ((${#missing[@]}==0)); then ok "所有必需命令均已安装。"; else warn "缺失：${missing[*]}"; fi
  echo "--------------------------------------------------------------"
  if ((${#missing[@]})); then
    read -r -p "是否安装缺失依赖？[y/N]: " ins
    if [[ "$ins" =~ ^[yY]$ ]]; then pkg_install "${PKGS[@]}"; fi
  fi
  offer_upgrade_check
  echo "--------------------------------------------------------------"
  read -r -p "🧠 将要执行上述任务，是否继续？[Y/n]: " go
  [[ "$go" =~ ^[Nn]$ ]] && return 1 || return 0
}

# --------------------------- 接口摘要（可达性高亮） ---------------------------
gateway_reachable(){
  local gw="$1"
  [[ -z "$gw" || "$gw" == "—" ]] && return 2
  ping -c1 -W1 "$gw" >/dev/null 2>&1 && return 0 || return 1
}

get_iface_gw(){
  local ifc="$1" gw=""
  if have_cmd nmcli; then
    gw=$(nmcli -g IP4.GATEWAY device show "$ifc" 2>/dev/null | head -n1)
  fi
  if [[ -z "$gw" ]]; then
    gw=$(ip route show dev "$ifc" 2>/dev/null | awk '/^default /{for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}')
  fi
  if [[ -z "$gw" ]]; then
    gw=$(ip route 2>/dev/null | awk -v d="$ifc" '/^default / && $0 ~ " dev "d{for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}')
  fi
  echo "$gw"
}

print_iface_row(){
  local name="$1"; local ipcidr="$2"; local gw="$3"; local reach="$4"
  local prefix="        "
  local gwtxt="gateway:  $gw"
  if [[ "$reach" == "ok" ]]; then
    echo -e "${prefix}${GREEN}UP：$(printf '%-15s' "$name") — $(printf '%-23s' "$ipcidr") ${gwtxt}${NC}"
  elif [[ "$reach" == "warn" ]]; then
    echo -e "${prefix}${YELLOW}UP：$(printf '%-15s' "$name") — $(printf '%-23s' "$ipcidr") ${gwtxt}${NC}"
  else
    echo -e "${prefix}UP：$(printf '%-15s' "$name") — $(printf '%-23s' "$ipcidr") ${gwtxt}"
  fi
}

show_iface_summary(){
  print_iface_row "lo" "127.0.0.1/8" "—" "none"
  ip -o -4 addr show up 2>/dev/null | awk '$2!="lo"{print $2" "$4}' | while read -r name ipnet; do
    gw=$(get_iface_gw "$name")
    [[ -z "$gw" ]] && gw="—"
    if gateway_reachable "$gw"; then print_iface_row "$name" "$ipnet" "$gw" "ok"
    else rc=$?; if [[ $rc -eq 1 ]]; then print_iface_row "$name" "$ipnet" "$gw" "warn"; else print_iface_row "$name" "$ipnet" "$gw" "none"; fi
    fi
  done
}

# --------------------------- Bridge + VLAN 菜单 ---------------------------
bridge_vlan_menu(){
  clear; banner "Bridge + VLAN 配置"
  echo -e "🕸️  Bridge + VLAN 配置"
  echo "--------------------------------------------------------------"
  echo "  1) 使用快速配置单一 VLAN（自动依据网络栈选择 nmcli/netplan/ifupdown/systemd-networkd）"
  echo "  2) 批量 VLAN 规划与创建 (多个 VID、静态IP、可选路由模板)"
  if [[ "$HAS_VLAN_IN_XSW" -eq 1 || "$HAS_VLAN_IN_SSH" -eq 1 ]]; then
    echo "  3) 调用原脚本中的 VLAN/Bridge 功能（自动判断在哪个脚本里）"
    echo "  4) 查看接口摘要"
    echo "  5) 返回上一级"
  else
    echo "  3) 查看接口摘要"
    echo "  4) 返回上一级"
  fi
  echo "--------------------------------------------------------------"
  read -r -p "👉  请选择: " b
  if [[ "$HAS_VLAN_IN_XSW" -eq 1 || "$HAS_VLAN_IN_SSH" -eq 1 ]]; then
    case "$b" in
      1) vlan_single_quick ;;
      2) vlan_batch_wizard ;;
      3) compat_run_vlan_from_original ;;
      4) show_iface_summary; press_enter ;;
      *) : ;;
    esac
  else
    case "$b" in
      1) vlan_single_quick ;;
      2) vlan_batch_wizard ;;
      3) show_iface_summary; press_enter ;;
      *) : ;;
    esac
  fi
}

compat_run_vlan_from_original(){
  log_exec "兼容入口：VLAN/Bridge（桥接向导）" "write" "bash $SSH_MGR_ORIG" "由原桥接向导处理"
  if [[ -s "$SSH_MGR_ORIG" ]]; then
    bash "$SSH_MGR_ORIG"
  else
    err "嵌入式桥接向导不存在，未启动其他安装器。"
    press_enter
  fi
}

# ---- nmcli/netplan/ifupdown/systemd-networkd: 单 VLAN / 批量 VLAN ----
vlan_single_quick(){
  ensure_root
  smart_preflight "单 VLAN 快速配置" "ip route sed awk" "iproute iproute2" "依据网络栈（$NET_STACK）选择实现路径" || return 0
  case "$NET_STACK" in
    nmcli) nmcli_single_vlan ;;
    netplan) netplan_single_vlan ;;
    ifupdown) ifupdown_single_vlan ;;
    systemd-networkd) sysdnet_single_vlan ;;
    *) err "未知网络栈，无法自动配置。"; press_enter ;;
  esac
}
vlan_batch_wizard(){
  ensure_root
  smart_preflight "批量 VLAN 规划与创建" "ip route sed awk" "iproute iproute2" "一次创建 br0 与多个 br0.VID，并可批量分配地址" || return 0
  case "$NET_STACK" in
    nmcli) nmcli_batch_vlan ;;
    netplan) netplan_batch_vlan ;;
    ifupdown) ifupdown_batch_vlan ;;
    systemd-networkd) sysdnet_batch_vlan ;;
    *) err "未知网络栈，无法自动配置。"; press_enter ;;
  esac
}

nmcli_single_vlan(){
  smart_preflight "nmcli 单 VLAN 方案" "nmcli" "NetworkManager nmcli" "使用 nmcli 创建 bridge 与 vlan 接口" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 eth0/wlan0): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN ID (如 10): " vid; [[ -z "$vid" ]] && { err "VLAN ID 为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" && valid_vlan_id "$vid" || { err "接口名或 VLAN ID 格式无效"; return; }
  read -r -p "是否配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local ipcidr="" name
  if [[ "$yn" =~ ^[yY]$ ]]; then read -r -p "IP/CIDR: " ipcidr; valid_ipv4_cidr "$ipcidr" || { err "IP/CIDR 格式无效"; return; }; fi
  for name in "$br" "${br}-port" "${br}.${vid}"; do
    if nmcli -g NAME connection show 2>/dev/null | grep -Fxq "$name"; then err "NetworkManager 已存在连接 $name；为保护现有配置已取消"; return; fi
  done
  announce "将执行：创建 $br、绑定 $ifc、创建 ${br}.${vid} 并可选设置静态地址"
  confirm_network_apply "NetworkManager Bridge $br / $ifc / VLAN $vid；激活接口可能中断网络" || { warn "已取消，未修改配置"; return; }
  log_exec "nmcli 单 VLAN 创建" "write" "nmcli con add ...; nmcli con mod ...; nmcli con up ..." "/etc/NetworkManager/system-connections/"
  if ! nmcli con add type bridge ifname "$br" con-name "$br"; then err "创建 Bridge 连接失败"; return 1; fi
  if ! nmcli con add type bridge-slave ifname "$ifc" master "$br" con-name "${br}-port"; then nmcli con delete "$br" >/dev/null 2>&1 || true; err "创建 Bridge 端口失败"; return 1; fi
  if ! nmcli con add type vlan ifname "${br}.${vid}" dev "$br" id "$vid" con-name "${br}.${vid}"; then nmcli con delete "${br}-port" >/dev/null 2>&1 || true; nmcli con delete "$br" >/dev/null 2>&1 || true; err "创建 VLAN 连接失败"; return 1; fi
  if [[ "$yn" =~ ^[yY]$ ]] && ! nmcli con mod "${br}.${vid}" ipv4.addresses "$ipcidr" ipv4.method manual; then nmcli con delete "${br}.${vid}" >/dev/null 2>&1 || true; nmcli con delete "${br}-port" >/dev/null 2>&1 || true; nmcli con delete "$br" >/dev/null 2>&1 || true; err "配置 VLAN 地址失败，已清理本次新增连接"; return 1; fi
  if ! nmcli con up "$br" || ! nmcli con up "${br}-port" || ! nmcli con up "${br}.${vid}"; then warn "连接激活失败。配置文件已保留，便于检查和恢复。"; return 1; fi
  ok "nmcli VLAN 配置已创建并激活。"; press_enter
}
nmcli_batch_vlan(){
  smart_preflight "nmcli 批量 VLAN 方案" "nmcli" "NetworkManager nmcli" "创建 br0 + 多个 br0.VID，并可批量配置静态地址" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 eth0/wlan0): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN 列表（逗号分隔，如 10,20,30）: " vlist; [[ -z "$vlist" ]] && { err "列表为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" || { err "Bridge 或接口名格式无效"; return; }
  local check_vid name
  IFS=',' read -ra check_vids <<< "$vlist"
  for check_vid in "${check_vids[@]}"; do
    check_vid="${check_vid//[[:space:]]/}"
    valid_vlan_id "$check_vid" || { err "VLAN ID 无效：$check_vid"; return; }
    name="${br}.${check_vid}"
    if nmcli -g NAME connection show 2>/dev/null | grep -Fxq "$name"; then err "NetworkManager 已存在连接 $name；为保护现有配置已取消"; return; fi
  done
  for name in "$br" "${br}-port"; do if nmcli -g NAME connection show 2>/dev/null | grep -Fxq "$name"; then err "NetworkManager 已存在连接 $name；为保护现有配置已取消"; return; fi; done
  read -r -p "是否批量配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local base=""; if [[ "$yn" =~ ^[yY]$ ]]; then read -r -p "基础网段（如 192.168 ）: " base; fi
  if [[ "$yn" =~ ^[yY]$ ]]; then
    [[ "$base" =~ ^([0-9]{1,3}\.){1,2}[0-9]{1,3}$ ]] || { err "基础网段格式无效"; return; }
    for check_vid in "${check_vids[@]}"; do check_vid="${check_vid//[[:space:]]/}"; valid_ipv4_cidr "${base}.${check_vid}.1/24" || { err "生成的地址不合法：${base}.${check_vid}.1/24"; return; }; done
  fi
  confirm_network_apply "NetworkManager Bridge $br / $ifc / VLANs $vlist；激活接口可能中断网络" || { warn "已取消，未修改配置"; return; }
  log_exec "nmcli 批量 VLAN 创建" "write" "nmcli con add type bridge ...; nmcli con add type vlan ..." "/etc/NetworkManager/system-connections/"
  if ! nmcli con add type bridge ifname "$br" con-name "$br"; then err "创建 Bridge 连接失败"; return 1; fi
  if ! nmcli con add type bridge-slave ifname "$ifc" master "$br" con-name "${br}-port"; then nmcli con delete "$br" >/dev/null 2>&1 || true; err "创建 Bridge 端口失败"; return 1; fi
  IFS=',' read -ra vids <<< "$vlist"
  for vid in "${vids[@]}"; do
    vid="${vid//[[:space:]]/}"; [[ -z "$vid" ]] && continue
    if ! nmcli con add type vlan ifname "${br}.${vid}" dev "$br" id "$vid" con-name "${br}.${vid}"; then err "创建 VLAN $vid 失败；配置部分保留供检查"; return 1; fi
    if [[ "$yn" =~ ^[yY]$ && -n "$base" ]]; then ipcidr="${base}.${vid}.1/24"; nmcli con mod "${br}.${vid}" ipv4.addresses "$ipcidr" ipv4.method manual || { err "设置 VLAN 地址失败：$vid"; return 1; }; fi
    nmcli con up "${br}.${vid}" || { err "激活 VLAN $vid 失败；配置部分保留供检查"; return 1; }
  done
  nmcli con up "$br" && nmcli con up "${br}-port" || { err "Bridge 或端口激活失败；配置部分保留供检查"; return 1; }
  ok "nmcli 批量 VLAN 配置已创建并激活。"; press_enter
}

netplan_single_vlan(){
  smart_preflight "netplan 单 VLAN 方案" "netplan" "netplan.io" "生成 /etc/netplan/99-bridge-vlan.yaml 并应用" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 eno1): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN ID (如 10): " vid; [[ -z "$vid" ]] && { err "VLAN ID 为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" && valid_vlan_id "$vid" || { err "接口名或 VLAN ID 格式无效"; return; }
  read -r -p "是否配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local ipline="" ipcidr="" file="/etc/netplan/99-bridge-vlan.yaml" backup=""
  if [[ "$yn" =~ ^[yY]$ ]]; then
    read -r -p "IP/CIDR (e.g. 192.168.${vid}.1/24): " ipcidr
    valid_ipv4_cidr "$ipcidr" || { err "IP/CIDR 格式无效"; return; }
    ipline="      addresses: [$ipcidr]"
  fi
  announce "将写入 /etc/netplan/99-bridge-vlan.yaml 并 netplan apply"
  confirm_network_apply "Bridge $br / $ifc / VLAN $vid" || { warn "已取消，未修改配置"; return; }
  backup=$(backup_network_file "$file") || { err "备份现有 netplan 文件失败，已取消"; return; }
  log_exec "netplan 单 VLAN 写入" "write" "cat > /etc/netplan/99-bridge-vlan.yaml; netplan apply" "/etc/netplan/99-bridge-vlan.yaml"
  cat >"$file" <<EOF
network:
  version: 2
  ethernets:
    $ifc: {dhcp4: false}
  bridges:
    $br:
      interfaces: [$ifc]
      dhcp4: false
  vlans:
    ${br}.${vid}:
      id: $vid
      link: $br
      dhcp4: false
$([[ -n "$ipline" ]] && echo "$ipline")
EOF
  apply_netplan_safely "$file" "$backup" || { press_enter; return 1; }
  ok "netplan 单 VLAN 配置已写入并应用。"; press_enter
}
netplan_batch_vlan(){
  smart_preflight "netplan 批量 VLAN 方案" "netplan" "netplan.io" "生成 /etc/netplan/99-bridge-vlans-batch.yaml 并应用" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 eno1): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN 列表（逗号分隔，如 10,20,30）: " vlist; [[ -z "$vlist" ]] && { err "列表为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" || { err "Bridge 或接口名格式无效"; return; }
  local check_vid
  IFS=',' read -ra check_vids <<< "$vlist"
  for check_vid in "${check_vids[@]}"; do
    check_vid="${check_vid//[[:space:]]/}"
    valid_vlan_id "$check_vid" || { err "VLAN ID 无效：$check_vid"; return; }
  done
  read -r -p "是否批量配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local base="" file="/etc/netplan/99-bridge-vlans-batch.yaml" backup=""
  if [[ "$yn" =~ ^[yY]$ ]]; then
    read -r -p "基础网段（如 192.168 ）: " base
    [[ "$base" =~ ^([0-9]{1,3}\.){1,2}[0-9]{1,3}$ ]] || { err "基础网段格式无效"; return; }
    for check_vid in "${check_vids[@]}"; do
      check_vid="${check_vid//[[:space:]]/}"
      valid_ipv4_cidr "${base}.${check_vid}.1/24" || { err "生成的地址不合法：${base}.${check_vid}.1/24"; return; }
    done
  fi
  announce "将写入 /etc/netplan/99-bridge-vlans-batch.yaml 并 netplan apply"
  confirm_network_apply "Bridge $br / $ifc / VLANs $vlist" || { warn "已取消，未修改配置"; return; }
  backup=$(backup_network_file "$file") || { err "备份现有 netplan 文件失败，已取消"; return; }
  log_exec "netplan 批量 VLAN 写入" "write" "cat > /etc/netplan/99-bridge-vlans-batch.yaml; netplan apply" "/etc/netplan/99-bridge-vlans-batch.yaml"
  {
  echo "network:"
  echo "  version: 2"
  echo "  ethernets:"
  echo "    $ifc: {dhcp4: false}"
  echo "  bridges:"
  echo "    $br:"
  echo "      interfaces: [$ifc]"
  echo "      dhcp4: false"
  echo "  vlans:"
  IFS=',' read -ra vids <<< "$vlist"
  for vid in "${vids[@]}"; do
    vid="${vid//[[:space:]]/}"; [[ -z "$vid" ]] && continue
    echo "    ${br}.${vid}:"
    echo "      id: $vid"
    echo "      link: $br"
    echo "      dhcp4: false"
    if [[ "$yn" =~ ^[yY]$ && -n "$base" ]]; then
      echo "      addresses: [${base}.${vid}.1/24]"
    fi
  done
  } >"$file"
  apply_netplan_safely "$file" "$backup" || { press_enter; return 1; }
  ok "netplan 批量 VLAN 配置已写入并应用。"; press_enter
}

ifupdown_single_vlan(){
  smart_preflight "ifupdown 单 VLAN 方案" "ifup ifdown" "ifupdown vlan bridge-utils" "写入 /etc/network/interfaces 并 ifup" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 eth0): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN ID (如 10): " vid; [[ -z "$vid" ]] && { err "VLAN ID 为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" && valid_vlan_id "$vid" || { err "接口名或 VLAN ID 格式无效"; return; }
  read -r -p "是否配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local ipline="" ip="" mask="" ipcidr="" file="/etc/network/interfaces" backup="" marker="# BEGIN oe-bridge-vlan ${br}.${vid}"
  if [[ "$yn" =~ ^[yY]$ ]]; then
    read -r -p "IP/CIDR (e.g. 192.168.${vid}.1/24): " ipcidr
    valid_ipv4_cidr "$ipcidr" || { err "IP/CIDR 格式无效"; return; }
    ip="${ipcidr%/*}"; mask="$(prefix_to_netmask "${ipcidr#*/}")"
    ipline=$'    address '"$ip"$'\n    netmask '"$mask"
  fi
  grep -Fq "$marker" "$file" 2>/dev/null && { err "检测到同一 VLAN 的脚本配置块，拒绝重复追加"; return; }
  announce "将向 /etc/network/interfaces 追加 bridge 与 vlan 配置"
  confirm_network_apply "Bridge $br / $ifc / VLAN $vid；可能短暂断开接口" || { warn "已取消，未修改配置"; return; }
  backup="$(backup_network_file "$file")" || { err "备份 interfaces 文件失败，已取消"; return; }
  log_exec "ifupdown 单 VLAN 写入" "write" "append /etc/network/interfaces; ifup" "/etc/network/interfaces"
  {
  echo "$marker"
  echo "auto $br"
  echo "iface $br inet manual"
  echo "    bridge_ports $ifc"
  echo ""
  echo "auto ${br}.${vid}"
  echo "iface ${br}.${vid} inet static"
  [[ -n "$ipline" ]] && echo "$ipline"
  echo "# END oe-bridge-vlan ${br}.${vid}"
  } >> /etc/network/interfaces
  ifdown "$ifc" || true
  if ! ifup "$br" || ! ifup "${br}.${vid}"; then
    warn "ifup 失败，恢复 interfaces 文件备份。"
    restore_network_file "$file" "$backup"
    ifup "$ifc" || true
    return 1
  fi
  ok "ifupdown 单 VLAN 配置已写入。"; press_enter
}
ifupdown_batch_vlan(){
  smart_preflight "ifupdown 批量 VLAN 方案" "ifup ifdown" "ifupdown vlan bridge-utils" "写入 /etc/network/interfaces 并批量 ifup" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 eth0): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN 列表（逗号分隔，如 10,20,30）: " vlist; [[ -z "$vlist" ]] && { err "列表为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" || { err "Bridge 或接口名格式无效"; return; }
  local check_vid
  IFS=',' read -ra check_vids <<< "$vlist"
  for check_vid in "${check_vids[@]}"; do check_vid="${check_vid//[[:space:]]/}"; valid_vlan_id "$check_vid" || { err "VLAN ID 无效：$check_vid"; return; }; done
  read -r -p "是否批量配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local base=""; if [[ "$yn" =~ ^[yY]$ ]]; then read -r -p "基础网段（如 192.168 ）: " base; fi
  [[ "$yn" =~ ^[yY]$ ]] && { [[ "$base" =~ ^([0-9]{1,3}\.){1,2}[0-9]{1,3}$ ]] || { err "基础网段格式无效"; return; }; }
  local file="/etc/network/interfaces" backup="" marker="# BEGIN oe-bridge-vlan batch ${br}"
  grep -Fq "$marker" "$file" 2>/dev/null && { err "检测到同一 Bridge 的脚本配置块，拒绝重复追加"; return; }
  if [[ "$yn" =~ ^[yY]$ ]]; then
    for check_vid in "${check_vids[@]}"; do check_vid="${check_vid//[[:space:]]/}"; valid_ipv4_cidr "${base}.${check_vid}.1/24" || { err "生成的地址不合法：${base}.${check_vid}.1/24"; return; }; done
  fi
  announce "将向 /etc/network/interfaces 追加批量 vlan"
  confirm_network_apply "Bridge $br / $ifc / VLANs $vlist；可能短暂断开接口" || { warn "已取消，未修改配置"; return; }
  backup="$(backup_network_file "$file")" || { err "备份 interfaces 文件失败，已取消"; return; }
  log_exec "ifupdown 批量 VLAN 写入" "write" "append /etc/network/interfaces; ifup" "/etc/network/interfaces"
  {
  echo "$marker"
  echo "auto $br"
  echo "iface $br inet manual"
  echo "    bridge_ports $ifc"
  IFS=',' read -ra vids <<< "$vlist"
  for vid in "${vids[@]}"; do
    vid="${vid//[[:space:]]/}"; [[ -z "$vid" ]] && continue
    echo ""
    echo "auto ${br}.${vid}"
    echo "iface ${br}.${vid} inet static"
    if [[ "$yn" =~ ^[yY]$ && -n "$base" ]]; then
      echo "    address ${base}.${vid}.1"
      echo "    netmask 255.255.255.0"
    fi
  done
  echo "# END oe-bridge-vlan batch ${br}"
  } >> /etc/network/interfaces
  ifdown "$ifc" || true
  if ! ifup "$br"; then
    warn "Bridge ifup 失败，恢复 interfaces 文件备份。"
    restore_network_file "$file" "$backup"; ifup "$ifc" || true; return 1
  fi
  IFS=',' read -ra vids2 <<< "$vlist"
  for vid in "${vids2[@]}"; do
    vid="${vid//[[:space:]]/}"
    if ! ifup "${br}.${vid}"; then
      warn "VLAN ${vid} 启用失败，恢复 interfaces 文件备份。"
      restore_network_file "$file" "$backup"; ifdown "$br" || true; ifup "$ifc" || true; return 1
    fi
  done
  ok "ifupdown 批量 VLAN 配置已写入。"; press_enter
}

sysdnet_single_vlan(){
  smart_preflight "systemd-networkd 单 VLAN 方案" "systemctl" "systemd" "写入 /etc/systemd/network 模板并重启 networkd" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 enp1s0): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN ID (如 10): " vid; [[ -z "$vid" ]] && { err "VLAN ID 为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" && valid_vlan_id "$vid" || { err "接口名或 VLAN ID 格式无效"; return; }
  read -r -p "是否配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local ipcidr=""; if [[ "$yn" =~ ^[yY]$ ]]; then read -r -p "IP/CIDR: " ipcidr; valid_ipv4_cidr "$ipcidr" || { err "IP/CIDR 格式无效"; return; }; fi
  local -a files=("/etc/systemd/network/10-$br.netdev" "/etc/systemd/network/11-$ifc.network" "/etc/systemd/network/12-${br}.${vid}.netdev" "/etc/systemd/network/13-${br}.${vid}.network")
  local -a backups=(); local f i
  confirm_network_apply "systemd-networkd Bridge $br / $ifc / VLAN $vid；重启 networkd 可能中断连接" || { warn "已取消，未修改配置"; return; }
  mkdir -p /etc/systemd/network
  announce "将写入 .netdev/.network 并重启 systemd-networkd"
  for f in "${files[@]}"; do backups+=("$(backup_network_file "$f")") || { err "配置备份失败，已取消"; return; }; done
  log_exec "systemd-networkd 单 VLAN 写入" "write" "cat > /etc/systemd/network/*.net* ; systemctl restart systemd-networkd" "/etc/systemd/network"
  cat >"${files[0]}" <<EOF
[NetDev]
Name=$br
Kind=bridge
EOF
  cat >"${files[1]}" <<EOF
[Match]
Name=$ifc
[Network]
Bridge=$br
EOF
  cat >"${files[2]}" <<EOF
[NetDev]
Name=${br}.${vid}
Kind=vlan
[VLAN]
Id=$vid
EOF
  {
    echo "[Match]"
    echo "Name=${br}.${vid}"
    echo "[Network]"
    if [[ "$yn" =~ ^[yY]$ ]]; then echo "Address=$ipcidr"; fi
  } >"${files[3]}"
  if ! systemctl restart systemd-networkd; then
    warn "networkd 重启失败，恢复原配置文件。"
    for i in "${!files[@]}"; do restore_network_file "${files[$i]}" "${backups[$i]}"; done
    systemctl restart systemd-networkd || err "网络服务恢复失败，请检查 $NETWORK_BACKUP_DIR 并通过本地控制台恢复。"
    return 1
  fi
  ok "systemd-networkd 模板已写入。"; press_enter
}
sysdnet_batch_vlan(){
  smart_preflight "systemd-networkd 批量 VLAN 方案" "systemctl" "systemd" "生成多组 .netdev/.network 并重启 networkd" || return 0
  read -r -p "Bridge 名称 (默认 br0): " br; br=${br:-br0}
  read -r -p "物理接口 (如 enp1s0): " ifc; [[ -z "$ifc" ]] && { err "物理接口为空"; return; }
  read -r -p "VLAN 列表（逗号分隔，如 10,20,30）: " vlist; [[ -z "$vlist" ]] && { err "列表为空"; return; }
  valid_net_name "$br" && valid_net_name "$ifc" || { err "Bridge 或接口名格式无效"; return; }
  local check_vid
  IFS=',' read -ra check_vids <<< "$vlist"
  for check_vid in "${check_vids[@]}"; do check_vid="${check_vid//[[:space:]]/}"; valid_vlan_id "$check_vid" || { err "VLAN ID 无效：$check_vid"; return; }; done
  read -r -p "是否批量配置静态地址? [y/N]: " yn; yn=${yn:-N}
  local base=""; if [[ "$yn" =~ ^[yY]$ ]]; then read -r -p "基础网段（如 192.168 ）: " base; fi
  if [[ "$yn" =~ ^[yY]$ ]]; then
    [[ "$base" =~ ^([0-9]{1,3}\.){1,2}[0-9]{1,3}$ ]] || { err "基础网段格式无效"; return; }
    for check_vid in "${check_vids[@]}"; do check_vid="${check_vid//[[:space:]]/}"; valid_ipv4_cidr "${base}.${check_vid}.1/24" || { err "生成的地址不合法：${base}.${check_vid}.1/24"; return; }; done
  fi
  local -a files=("/etc/systemd/network/10-$br.netdev" "/etc/systemd/network/11-$ifc.network")
  local -a backups=(); local f i idx=2
  for check_vid in "${check_vids[@]}"; do check_vid="${check_vid//[[:space:]]/}"; files+=("/etc/systemd/network/12-${br}.${check_vid}.netdev" "/etc/systemd/network/13-${br}.${check_vid}.network"); done
  confirm_network_apply "systemd-networkd Bridge $br / $ifc / VLANs $vlist；重启 networkd 可能中断连接" || { warn "已取消，未修改配置"; return; }
  mkdir -p /etc/systemd/network
  announce "将写入多组 .netdev/.network"
  for f in "${files[@]}"; do backups+=("$(backup_network_file "$f")") || { err "配置备份失败，已取消"; return; }; done
  log_exec "systemd-networkd 批量 VLAN 写入" "write" "cat > /etc/systemd/network/*.net* ; systemctl restart systemd-networkd" "/etc/systemd/network"
  cat >"${files[0]}" <<EOF
[NetDev]
Name=$br
Kind=bridge
EOF
  cat >"${files[1]}" <<EOF
[Match]
Name=$ifc
[Network]
Bridge=$br
EOF
  IFS=',' read -ra vids <<< "$vlist"
  for vid in "${vids[@]}"; do
    vid="${vid//[[:space:]]/}"; [[ -z "$vid" ]] && continue
    cat >"${files[$idx]}" <<EOF
[NetDev]
Name=${br}.${vid}
Kind=vlan
[VLAN]
Id=$vid
EOF
    {
      echo "[Match]"
      echo "Name=${br}.${vid}"
      echo "[Network]"
      if [[ "$yn" =~ ^[yY]$ && -n "$base" ]]; then
        echo "Address=${base}.${vid}.1/24"
      fi
    } >"${files[$((idx + 1))]}"
    idx=$((idx + 2))
  done
  if ! systemctl restart systemd-networkd; then
    warn "networkd 重启失败，恢复原配置文件。"
    for i in "${!files[@]}"; do restore_network_file "${files[$i]}" "${backups[$i]}"; done
    systemctl restart systemd-networkd || err "网络服务恢复失败，请检查 $NETWORK_BACKUP_DIR 并通过本地控制台恢复。"
    return 1
  fi
  ok "systemd-networkd 批量 VLAN 模板已写入。"; press_enter
}

# --------------------------- 深度检测与报告（含高亮与台账） ---------------------------
detect_selinux(){
  local mode="Disabled"
  if have_cmd getenforce; then mode=$(getenforce 2>/dev/null || echo Disabled)
  elif [[ -f /etc/selinux/config ]]; then mode=$(awk -F= '/^SELINUX=/{print $2}' /etc/selinux/config 2>/dev/null | tr '[:lower:]' '[:upper:]'); case "$mode" in ENFORCING) mode="Enforcing";; PERMISSIVE) mode="Permissive";; *) mode="Disabled";; esac
  fi; echo "$mode"
}

quick_diagnose(){
  clear; banner "快速检测（摘要）"
  detect_nm_mode
  echo "--------------------------------------------------------------"
  echo "接口摘要："
  show_iface_summary
  echo "--------------------------------------------------------------"
  echo "SELinux：$(detect_selinux)"
  echo "sshd_config: "
  grep -E '^(AllowTcpForwarding|GatewayPorts)' /etc/ssh/sshd_config 2>/dev/null || echo "(未配置显式转发项)"
  echo "--------------------------------------------------------------"
  log_exec "快速检测（摘要）" "read" "ip -o addr; ping gw; grep sshd_config" "$LOG_TXT"
  press_enter
}

deep_diagnose(){
  clear; banner "Bridge + SSH 全面检测（综合/深度）"
  SECONDS=0
  : >"$LOG_TXT"
  set +e  # 深度检测内不因错误退出
  {
    announce "Bridge 全面检测（深度）"
    for dev in $(ls /sys/class/net 2>/dev/null); do
      state=$(cat /sys/class/net/$dev/operstate 2>/dev/null || echo unknown)
      carrier=$(cat /sys/class/net/$dev/carrier 2>/dev/null | awk '{print ($1=="1"?"up":"down")}' || echo n/a)
      mtu=$(cat /sys/class/net/$dev/mtu 2>/dev/null || echo -)
      mac=$(cat /sys/class/net/$dev/address 2>/dev/null || echo -)
      ipv4=$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{print $4}' | paste -sd ',' -); [[ -z "$ipv4" ]] && ipv4="—"
      ipv6=$(ip -6 -o addr show dev "$dev" 2>/dev/null | awk '{print $4}' | paste -sd ',' -); [[ -z "$ipv6" ]] && ipv6="—"
      gw=$(get_iface_gw "$dev"); [[ -z "$gw" ]] && gw="—"
      speed="-"; duplex="-"; driver="-"; pci="-"
      if have_cmd ethtool; then
        speed=$(ethtool "$dev" 2>/dev/null | awk -F': ' '/Speed:/{print $2}'); [[ -z "$speed" ]] && speed="-"
        duplex=$(ethtool "$dev" 2>/dev/null | awk -F': ' '/Duplex:/{print $2}'); [[ -z "$duplex" ]] && duplex="-"
        driver=$(ethtool -i "$dev" 2>/dev/null | awk -F': ' '/driver:/{print $2}'); [[ -z "$driver" ]] && driver="-"
        pci=$(ethtool -i "$dev" 2>/dev/null | awk -F': ' '/bus-info:/{print $2}'); [[ -z "$pci" ]] && pci="-"
      fi
      rx=$(cat /sys/class/net/$dev/statistics/rx_packets 2>/dev/null || echo 0)
      tx=$(cat /sys/class/net/$dev/statistics/tx_packets 2>/dev/null || echo 0)
      # 连接性判断并高亮：ok=绿，fail=黄，其它=无色
      conn="n/a"; color_start=""; color_end=""
      if [[ "$gw" != "—" ]]; then
        if ping -c1 -W1 "$gw" >/dev/null 2>&1; then conn="ok"; color_start="$GREEN"; color_end="$NC"
        else conn="fail"; color_start="$YELLOW"; color_end="$NC"
        fi
      fi
      echo -e "${color_start}Interface : $dev${color_end}"
      printf "State     : %-8s Carrier : %-7s MTU : %s\n" "$state" "$carrier" "$mtu"
      printf "Speed     : %-10s Duplex  : %s\n" "$speed" "$duplex"
      printf "MAC       : %s\n" "$mac"
      printf "IPv4      : %s\n" "$ipv4"
      printf "IPv6      : %s\n" "$ipv6"
      printf "Gateway   : %-14s Connectivity : %s\n" "$gw" "$conn"
      printf "Driver    : %-14s PCI : %s\n" "$driver" "$pci"
      printf "RX/TX Pkts: %s / %s\n" "$rx" "$tx"
      echo "----------------------------------------------------------------------"
    done

    announce "VLAN 概览"
    if have_cmd bridge; then
      if bridge vlan show >/dev/null 2>&1; then
        bridge vlan show 2>/dev/null | sed -n '1,200p'
      elif bridge -d vlan show >/dev/null 2>&1; then
        bridge -d vlan show 2>/dev/null | sed -n '1,200p'
      else
        warn "bridge 可用，但不支持 vlan show。"
      fi
    else
      warn "未找到 bridge 命令（已跳过 VLAN 概览）。"
    fi
    if ip -d link show type vlan >/dev/null 2>&1; then
      echo "----------------------------------------------------------------------"
      ip -d link show type vlan 2>/dev/null | sed -n '1,200p'
    fi
    echo "----------------------------------------------------------------------"

    announce "Bridge/VLAN 汇总"
    if have_cmd bridge; then
      masters=$(bridge link 2>/dev/null | awk '/master/{print $4}' | sort -u)
      if [[ -n "$masters" ]]; then
        while read -r br; do
          [[ -z "$br" ]] && continue
          ports=$(bridge link 2>/dev/null | awk -v b="$br" '$0 ~ "master "b{print $2}' | paste -sd ',' -)
          [[ -z "$ports" ]] && ports="—"
          vlans=$(bridge vlan show dev "$br" 2>/dev/null | awk '/vid/{print $2}' | paste -sd ',' -)
          [[ -z "$vlans" ]] && vlans="—"
          echo "  ${br} -> Ports: ${ports} ; VLANs: ${vlans}"
        done <<< "$masters"
      else
        echo "  （未检测到 bridge master）"
      fi
    else
      echo "  （bridge 命令缺失，跳过）"
    fi
    echo "----------------------------------------------------------------------"

    announce "路由概览"
    echo "Default   : $(ip route show default 2>/dev/null | head -n1)"
    while read -r dev; do
      echo "Device    : $dev"
      ip route show dev "$dev" 2>/dev/null | sed 's/^/  /'
    done < <(ls /sys/class/net)
    echo "----------------------------------------------------------------------"
    echo "（检测完成，用时 ${SECONDS} 秒）"
    echo "----------------------------------------------------------------------"

    announce "SSH 全面检测（深度）"
    svc="$(systemctl is-active sshd 2>/dev/null || systemctl is-active ssh 2>/dev/null || echo unknown)"
    echo "Service     : $svc"
    allowf=$(grep -iE '^\s*AllowTcpForwarding' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$allowf" ]] && allowf="no"
    port=$(grep -iE '^\s*Port' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$port" ]] && port="22"
    if have_cmd ss; then
      listen=$(ss -tlpn 2>/dev/null | awk '/sshd/{print}' | awk '{print $4}' | paste -sd ',' -)
    elif have_cmd netstat; then
      listen=$(netstat -tlpn 2>/dev/null | awk '/sshd/{print $4}' | paste -sd ',' -)
    else
      listen="unknown"
    fi
    passwd=$(grep -iE '^\s*PasswordAuthentication' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$passwd" ]] && passwd="yes"
    pubkey=$(grep -iE '^\s*PubkeyAuthentication' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$pubkey" ]] && pubkey="yes"
    rootl=$(grep -iE '^\s*PermitRootLogin' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$rootl" ]] && rootl="prohibit-password"
    gwp=$(grep -iE '^\s*GatewayPorts' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$gwp" ]] && gwp="no"
    maxs=$(grep -iE '^\s*MaxSessions' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$maxs" ]] && maxs="10"
    lgr=$(grep -iE '^\s*LoginGraceTime' /etc/ssh/sshd_config 2>/dev/null | awk '{print $2}' | tail -n1); [[ -z "$lgr" ]] && lgr="120"
    echo "AllowForward: $allowf"
    echo "Port        : $port"
    echo "Listen      : ${listen:-unknown}"
    echo "PasswordAuth: $passwd"
    echo "PubkeyAuth  : $pubkey"
    echo "PermitRoot  : $rootl"
    echo "GatewayPorts: $gwp"
    echo "MaxSessions : $maxs"
    echo "LoginGrace  : $lgr"
    echo "（检测完成，用时 0 秒）"
    echo "----------------------------------------------------------------------"

    announce "🧾 操作执行台账（本次会话）"
    printf "%-18s %-8s %-40s %s\n" "模块" "模式" "命令/动作(示意)" "输出/影响"
    printf "%-18s %-8s %-40s %s\n" "------------------" "--------" "----------------------------------------" "-------------------------------"
    for item in "${EXEC_LOG[@]}"; do
      module="${item%%|*}"; rest="${item#*|}"
      mode="${rest%%|*}"; rest="${rest#*|}"
      commands="${rest%%|*}"; outputs="${rest#*|}"
      printf "%-18s %-8s %-40s %s\n" "$module" "$mode" "$(echo "$commands" | sed 's/[[:space:]]\+/ /g' | cut -c1-40)" "${outputs:--}"
    done
    echo "----------------------------------------------------------------------"
  } | tee -a "$LOG_TXT"
  set -e
  log_exec "深度检测（Bridge/VLAN/路由/SSH）" "read" "ip, ethtool, bridge, ss, systemctl 等组合命令" "$LOG_TXT"
  write_json_log
  ok "报告已生成：$LOG_TXT 与 $LOG_JSON"
  press_enter
}

output_json_report(){
  : >"$LOG_JSON"
  log_exec "输出 JSON 报告（快速）" "read" "ip -o addr; ip -o link; ip route; grep sshd_config" "$LOG_JSON"
  write_json_log
  echo "JSON 报告已生成：$LOG_JSON"
  press_enter
}

# --------------------------- 管理工具（tools_menu） ---------------------------
run_original_or_notice(){
  local title="$1"
  if [[ "$title" == "SSH 动态转发与管理" ]]; then
    if [[ -s "$SSH_MGR_ORIG" ]]; then info "进入桥接/SSH 管理菜单：$title"; bash "$SSH_MGR_ORIG" || true
    else warn "嵌入式桥接/SSH 管理模块不存在。"; press_enter; fi
  elif [[ -s "$XSW_ORIG" ]]; then
    info "进入服务安装器（Xsw-install_v5.sh）：$title"
    bash "$XSW_ORIG" || true
  else
    warn "未发现服务安装器，无法进入原菜单。"
    press_enter
  fi
}

tools_menu(){
  while true; do
    clear; banner "管理工具"
    echo -e "🧰 管理工具"
    echo "--------------------------------------------------------------"
    echo "  1) 一键安装/手动部署（默认一键安装 Xray/Sing-box/WordPress）"
    echo "  2) 证书与本地HTTPS部署（mkcert / openssl 模式）"
    echo "  3) 查看系统状态 (Xray/Sing-box/WordPress)"
    echo "  4) 查看已部署信息 (域名、端口、UUID、公钥等)"
    echo "  5) 返回上一级"
    echo "--------------------------------------------------------------"
    read -r -p "👉  请选择 [1-5]: " t
    case "$t" in
      1)
        smart_preflight "一键安装/手动部署" "curl wget jq unzip lsof" "curl wget jq unzip lsof" "调用原脚本安装器（不改动你的实现）" || continue
        log_exec "一键安装/手动部署（兼容入口）" "write" "调用原脚本安装界面" "-"
        run_original_or_notice "安装/部署"
        ;;
      2)
        smart_preflight "证书与本地HTTPS部署" "openssl" "openssl" "调用原脚本：mkcert / openssl 本地 HTTPS 部署" || continue
        log_exec "证书与本地HTTPS部署（兼容入口）" "write" "调用原脚本证书中心" "-"
        run_original_or_notice "证书与本地 HTTPS"
        ;;
      3)
        smart_preflight "查看系统状态" "ss systemctl" "iproute2" "调用原脚本状态页" || continue
        log_exec "查看系统状态（兼容入口）" "read" "调用原脚本状态页" "-"
        run_original_or_notice "查看系统状态"
        ;;
      4)
        smart_preflight "查看已部署信息" "jq awk" "jq gawk" "调用原脚本资源汇总" || continue
        log_exec "查看已部署信息（兼容入口）" "read" "调用原脚本信息页" "-"
        run_original_or_notice "查看已部署信息"
        ;;
      5) break;;
      *) :;;
    esac
  done
}

# --------------------------- SSH 菜单（兼容入口） ---------------------------
ssh_menu(){
  smart_preflight "SSH 动态转发与管理" "ssh ss systemctl" "openssh-clients iproute2" "调用原 ssh-manager.sh 的 SSH 管理菜单" || return 0
  log_exec "SSH 动态转发与管理（兼容入口）" "read" "调用原脚本 SSH 菜单" "-"
  run_original_or_notice "SSH 动态转发与管理"
}

# --------------------------- 检查/卸载/更新 菜单 ---------------------------
diagnose_menu(){
  clear; banner "检查与报告"
  echo -e "🩺 检查与报告"
  echo "--------------------------------------------------------------"
  echo "  1) 快速检测（Bridge + SSH 摘要）"
  echo "  2) Bridge + SSH 全面检测（综合/深度）"
  echo "  3) 输出 JSON 报告（直接生成并保存）"
  echo "  4) 返回上一级"
  echo "--------------------------------------------------------------"
  read -r -p "👉  请选择 [1-4]: " d
  case "$d" in
    1) quick_diagnose ;;
    2) deep_diagnose ;;
    3) output_json_report ;;
    *) ;;
  esac
}

cleanup_menu(){
  clear; banner "卸载 / 恢复"
  echo -e "🧹 卸载 / 恢复"
  echo "--------------------------------------------------------------"
  echo "  1) 清理工作区 (不影响已部署服务)"
  echo "  2) 返回上一级"
  echo "--------------------------------------------------------------"
  read -r -p "👉  请选择 [1-2]: " u
  case "$u" in
    1) rm -rf "$WORKDIR"; ok "已清理：$WORKDIR"; press_enter ;;
    *) : ;;
  esac
}
system_components_update(){
  clear; banner "系统组件更新"
  echo -e "🧰  系统组件更新"
  echo "--------------------------------------------------------------"
  echo "  1) 更新软件源索引"
  echo "  2) 执行系统更新 (安全/小版本)"
  echo "  3) 清理缓存"
  echo "  4) 返回上一级"
  echo "--------------------------------------------------------------"
  read -r -p "👉  请选择 [1-4]: " c
  case "$c" in
    1)
      [[ "$PM" == "dnf" ]] && dnf -y makecache || true
      [[ "$PM" == "yum" ]] && yum makecache || true
      [[ "$PM" == "apt" ]] && apt update || true
      press_enter
      ;;
    2)
      [[ "$PM" == "dnf" ]] && dnf -y upgrade --refresh || true
      [[ "$PM" == "yum" ]] && yum -y update || true
      [[ "$PM" == "apt" ]] && DEBIAN_FRONTEND=noninteractive apt -y upgrade || true
      press_enter
      ;;
    3)
      [[ "$PM" == "dnf" ]] && dnf -y clean all || true
      [[ "$PM" == "yum" ]] && yum -y clean all || true
      [[ "$PM" == "apt" ]] && apt -y autoremove; apt -y autoclean || true
      press_enter
      ;;
    *) :;;
  esac
}

# --------------------------- 主菜单 ---------------------------
main_menu(){
  while true; do
    clear
    banner
    detect_nm_mode
    echo -e "🔐 当前 SELinux 模式：$(detect_selinux)（推荐：Permissive）"
    echo
    echo "   [1] SELinux 模式修改"
    echo "   [2] Bridge + VLAN 配置（当前接口："
    show_iface_summary
    echo "        $(vlan_overview_line)）"
    echo "   [3] SSH 动态转发与管理（$(sshd -T 2>/dev/null | awk '/^allowtcpforwarding/{print $2; exit}' | grep -qx yes && echo TCP 转发已启用 || echo TCP 转发未启用)）"
    echo "   [4] 管理工具（安装、证书、状态查看）"
    echo "   [5] 检查与报告（快速/深度/JSON）"
    echo "   [6] 系统组件更新"
    echo "   [7] 卸载 / 恢复"
    echo "   [8] 退出"
    echo
    if ! read -r -p "👉  请输入选项 [1-8]: " op; then
      echo
      return 0
    fi
    case "$op" in
      1) selinux_menu ;;
      2) bridge_vlan_menu ;;
      3) ssh_menu ;;
      4) tools_menu ;;
      5) diagnose_menu ;;
      6) system_components_update ;;
      7) cleanup_menu ;;
      8) return 0 ;;
      *) : ;;
    esac
  done
}

# --------------------------- SELinux 菜单 ---------------------------
selinux_menu(){
  clear; banner "SELinux 模式修改"
  local current; current=$(detect_selinux)
  echo -e "🔐 当前 SELinux 模式：${BOLD}$current${NC}（推荐：Permissive）"
  echo "--------------------------------------------------------------"
  echo "  1) 切换为 Enforcing"
  echo "  2) 切换为 Permissive"
  echo "  3) 切换为 Disabled（需要重启生效）"
  echo "  4) 返回上一级"
  echo "--------------------------------------------------------------"
  read -r -p "👉  请选择 [1-4]: " s
  case "$s" in
    1) set_selinux_mode "enforcing" ;;
    2) set_selinux_mode "permissive" ;;
    3) set_selinux_mode "disabled" ;;
    *) : ;;
  esac
}
set_selinux_mode(){
  ensure_root
  smart_preflight "准备切换 SELinux 模式" "getenforce setenforce sed" "policycoreutils selinux-utils" "切换到：$1" || return 0
  local MODE="$1"
  info "将修改 /etc/selinux/config 并尝试即时 setenforce。"
  if have_cmd setenforce; then [[ "$MODE" == "enforcing" ]] && setenforce 1 || true; [[ "$MODE" == "permissive" ]] && setenforce 0 || true; fi
  if [[ -f /etc/selinux/config ]]; then sed -ri 's/^SELINUX=.*/SELINUX='"$MODE"'/g' /etc/selinux/config || true; fi
  warn "如设置为 Disabled，需重启系统生效。"
  log_exec "切换 SELinux 模式" "write" "setenforce; edit /etc/selinux/config" "/etc/selinux/config"
  press_enter
}

# --------------------------- 启动 ---------------------------
ensure_root
detect_system
ask_system_when_unknown
main_menu
