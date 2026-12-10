#!/usr/bin/env bash
# Configure IPv4 forwarding and NAT for traffic from FROM/NEW_NET through TO.
# Interactive route and NAT setup for Linux hosts.
set -Eeuo pipefail

FROM=n2n0
TO=enp111s0
NEW_NET=10.100.10.0/24
MODE=apply
DRY_RUN=false
REPAIR=false
NFT_TABLE=route_sh_managed
OS_NAME=unknown
if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_NAME=${PRETTY_NAME:-${ID:-unknown}}
fi

if (( $# > 0 )); then
  echo "此脚本使用交互菜单，不接受命令参数。请直接运行: sudo bash $0" >&2
  exit 2
fi

for cmd in ip sysctl; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "缺少必要命令: $cmd" >&2; exit 1; }
done
if command -v iptables >/dev/null 2>&1; then
  BACKEND=iptables
elif command -v nft >/dev/null 2>&1; then
  BACKEND=nft
else
  echo "缺少防火墙命令：请安装 iptables（推荐，iptables-nft 也可）或 nftables。" >&2
  exit 1
fi

echo "系统: $OS_NAME；防火墙后端: $BACKEND"
echo "请选择操作："
echo " 1) 应用路由转发和 NAT 规则"
echo " 2) 清理本脚本对应规则（含旧版重复放行规则）"
echo " 3) 预览应用操作，不修改系统"
echo " 4) 预览清理操作，不修改系统"
echo " 5) 检查规则和 IPv4 转发状态（异常时可选择自愈）"
echo " 6) 自愈：幂等补齐本脚本管理的规则并启用 IPv4 转发"
read -r -p "输入选项 [3]: " choice
choice=${choice:-3}
case "$choice" in
  1) MODE=apply ;;
  2) MODE=remove ;;
  3) MODE=apply; DRY_RUN=true ;;
  4) MODE=remove; DRY_RUN=true ;;
  5) MODE=check ;;
  6) MODE=apply; REPAIR=true ;;
  q|Q) echo "已取消。"; exit 0 ;;
  *) echo "选项无效，未执行任何操作。" >&2; exit 2 ;;
esac

read -r -p "流量入口接口 [$FROM]: " input_from
FROM=${input_from:-$FROM}
read -r -p "出口接口 [$TO]: " input_to
TO=${input_to:-$TO}
read -r -p "来源 IPv4 网段 [$NEW_NET]: " input_net
NEW_NET=${input_net:-$NEW_NET}

if [[ ! "$FROM" =~ ^[[:alnum:]_.:-]+$ || ! "$TO" =~ ^[[:alnum:]_.:-]+$ ]]; then
  echo "接口名称格式无效。" >&2
  exit 2
fi
if [[ ! "$NEW_NET" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]|[12][0-9]|3[0-2])$ ]]; then
  echo "IPv4 网段格式无效: $NEW_NET" >&2
  exit 2
fi
IFS='./' read -r -a NET_PARTS <<< "$NEW_NET"
for octet in "${NET_PARTS[@]:0:4}"; do
  (( 10#$octet <= 255 )) || { echo "IPv4 地址段超出范围: $NEW_NET" >&2; exit 2; }
done

if [[ "$DRY_RUN" != true && "$MODE" != check ]]; then
  if (( EUID != 0 )); then
    echo "请使用 root 或 sudo 运行。" >&2
    exit 1
  fi
  ip link show dev "$FROM" >/dev/null 2>&1 || { echo "接口不存在: $FROM" >&2; exit 1; }
  ip link show dev "$TO" >/dev/null 2>&1 || { echo "接口不存在: $TO" >&2; exit 1; }
fi
if [[ "$DRY_RUN" != true && "$MODE" == apply ]] && command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
  echo "提示: firewalld 正在运行；此脚本添加的是运行时规则，firewalld 重载后规则可能消失。"
fi

if [[ "$DRY_RUN" != true && "$MODE" != check ]]; then
  if [[ "$REPAIR" == true ]]; then
    read -r -p "确认按摘要自愈并再次检查？[y/N]: " confirm
  elif [[ "$MODE" == apply ]]; then
    read -r -p "确认应用上述规则并启用 IPv4 转发？[y/N]: " confirm
  else
    read -r -p "确认删除上述匹配规则？全局 IPv4 转发状态不会改变。[y/N]: " confirm
  fi
  if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    echo "已取消，系统未修改。"
    exit 0
  fi
fi

run() {
  if [[ "$DRY_RUN" == true ]]; then
    printf 'DRY-RUN:'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

ensure_iptables_rule() {
  local table=$1 chain=$2; shift 2
  if [[ "$DRY_RUN" == true ]]; then
    if [[ "$table" == filter ]]; then run iptables -A "$chain" "$@"; else run iptables -t nat -A "$chain" "$@"; fi
    return 0
  fi
  if iptables -t "$table" -C "$chain" "$@" >/dev/null 2>&1; then
    echo "已存在，跳过: $chain $*"
  elif [[ "$table" == filter ]]; then
    run iptables -A "$chain" "$@"
  else
    run iptables -t nat -A "$chain" "$@"
  fi
}

remove_iptables_rule_all() {
  local table=$1 chain=$2; shift 2
  if [[ "$DRY_RUN" == true ]]; then
    printf 'DRY-RUN: remove all matching rules: %s %s' "$table" "$chain"
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  while iptables -t "$table" -C "$chain" "$@" >/dev/null 2>&1; do
    if [[ "$table" == filter ]]; then iptables -D "$chain" "$@"; else iptables -t nat -D "$chain" "$@"; fi
  done
}

nft_table_exists() { nft list table inet "$NFT_TABLE" >/dev/null 2>&1; }
nft_ensure_chain() {
  local chain=$1; shift
  nft list chain inet "$NFT_TABLE" "$chain" >/dev/null 2>&1 || run nft add chain inet "$NFT_TABLE" "$chain" "$@"
}
nft_ensure_rule() {
  local chain=$1 marker=$2; shift 2
  if [[ "$DRY_RUN" == true ]] || ! nft list chain inet "$NFT_TABLE" "$chain" 2>/dev/null | grep -Fq "$marker"; then
    run nft add rule inet "$NFT_TABLE" "$chain" "$@" comment "$marker"
  else
    echo "已存在，跳过: $marker"
  fi
}

apply_nft_rules() {
  if nft_table_exists; then
    if ! nft list table inet "$NFT_TABLE" | grep -Fq 'route.sh:'; then
      echo "拒绝使用未标记为本脚本管理的 nft 表: inet $NFT_TABLE" >&2
      return 1
    fi
  else
    run nft add table inet "$NFT_TABLE"
  fi
  nft_ensure_chain forward '{' type filter hook forward priority 0 ';' policy accept ';' '}'
  nft_ensure_chain postrouting '{' type nat hook postrouting priority 100 ';' policy accept ';' '}'
  nft_ensure_rule forward route.sh:established iifname "$TO" oifname "$FROM" ct state established,related accept
  nft_ensure_rule forward route.sh:forward iifname "$FROM" oifname "$TO" ip saddr "$NEW_NET" accept
  nft_ensure_rule postrouting route.sh:masquerade ip saddr "$NEW_NET" oifname "$TO" masquerade
}

check_managed_state() {
  local missing=0
  if [[ "$BACKEND" == iptables ]]; then
    iptables -t filter -C FORWARD -i "$TO" -o "$FROM" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT >/dev/null 2>&1 && echo "✓ 已有回程转发规则" || { echo "✗ 缺少回程转发规则"; missing=1; }
    iptables -t filter -C FORWARD -i "$FROM" -o "$TO" -s "$NEW_NET" -j ACCEPT >/dev/null 2>&1 && echo "✓ 已有来源网段转发规则" || { echo "✗ 缺少来源网段转发规则"; missing=1; }
    iptables -t nat -C POSTROUTING -s "$NEW_NET" -o "$TO" -j MASQUERADE >/dev/null 2>&1 && echo "✓ 已有 NAT 伪装规则" || { echo "✗ 缺少 NAT 伪装规则"; missing=1; }
  elif nft list table inet "$NFT_TABLE" 2>/dev/null | grep -Fq 'route.sh:'; then
    echo "✓ 找到本脚本管理的 nft 规则"
  else
    echo "✗ 缺少本脚本管理的 nft 规则"
    missing=1
  fi
  if [[ $(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0) == 1 ]]; then
    echo "✓ IPv4 转发已启用"
  else
    echo "✗ IPv4 转发未启用"
    missing=1
  fi
  return "$missing"
}

if [[ "$MODE" == check ]]; then
  echo "检查 $FROM → $TO，来源网段 $NEW_NET（后端：$BACKEND）"
  if check_managed_state; then
    echo "状态正常，无需修复。"
    exit 0
  fi
  read -r -p "发现缺失状态，是否现在自愈？[y/N]: " answer
  [[ "$answer" =~ ^[Yy]$ ]] || { echo "未修改系统。"; exit 1; }
  (( EUID == 0 )) || { echo "自愈需要 root 或 sudo。" >&2; exit 1; }
  ip link show dev "$FROM" >/dev/null 2>&1 || { echo "接口不存在: $FROM" >&2; exit 1; }
  ip link show dev "$TO" >/dev/null 2>&1 || { echo "接口不存在: $TO" >&2; exit 1; }
  read -r -p "确认补齐规则并启用 IPv4 转发？[y/N]: " confirm
  [[ "$confirm" =~ ^[Yy]$ ]] || { echo "已取消，系统未修改。"; exit 0; }
  MODE=apply
fi

if [[ "$MODE" == remove ]]; then
  if [[ "$BACKEND" == iptables ]]; then
    remove_iptables_rule_all filter FORWARD -i "$TO" -o "$FROM" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    remove_iptables_rule_all filter FORWARD -i "$FROM" -o "$TO" -s "$NEW_NET" -j ACCEPT
    # Clean up the broader duplicate forward rules created by the original script.
    remove_iptables_rule_all filter FORWARD -i "$FROM" -o "$TO" -j ACCEPT
    remove_iptables_rule_all nat POSTROUTING -s "$NEW_NET" -o "$TO" -j MASQUERADE
  elif [[ "$DRY_RUN" == true ]]; then
    echo "DRY-RUN: nft delete table inet $NFT_TABLE (only the dedicated table is affected)"
  elif nft_table_exists; then
    if nft list table inet "$NFT_TABLE" | grep -Fq 'route.sh:'; then
      nft delete table inet "$NFT_TABLE"
    else
      echo "拒绝删除未标记为本脚本管理的 nft 表: inet $NFT_TABLE" >&2
      exit 1
    fi
  fi
  echo "已清理匹配规则。全局 IPv4 转发状态保持不变。"
  exit 0
fi

if [[ "$BACKEND" == iptables ]]; then
  ensure_iptables_rule filter FORWARD -i "$TO" -o "$FROM" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
  ensure_iptables_rule filter FORWARD -i "$FROM" -o "$TO" -s "$NEW_NET" -j ACCEPT
  ensure_iptables_rule nat POSTROUTING -s "$NEW_NET" -o "$TO" -j MASQUERADE
else
  apply_nft_rules
fi
run sysctl -w net.ipv4.ip_forward=1
if check_managed_state; then
  echo "路由转发和 NAT 状态已配置并通过复检。"
else
  echo "自愈/配置后复检仍未通过；请检查接口、防火墙策略和规则后端。" >&2
  exit 1
fi
