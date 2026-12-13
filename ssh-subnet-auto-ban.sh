#!/usr/bin/env bash
# ===============================================
# Fail2Ban 自动聚合封禁 /24 网段 + 归属地显示（ipset+iptables）
# ===============================================

set -o errexit
set -o nounset
set -o pipefail

# 配置区
JAIL="sshd"                                 # Fail2Ban jail
THRESHOLD=3                                 # /24 内被封 IP 数量 >= 阈值才封禁
IPSET_NAME="f2b_subnets"                    # ipset 集合
IPTABLES_CHAIN="INPUT"                      # iptables 链
CACHE_DIR="/var/cache/f2b-subnet-owner"    # 归属地缓存
LOGFILE="/var/log/f2b-subnet-auto-ban.log" # 封禁日志
WHITELIST=("103.30.78.53" "96.9.229.88" "141.98.196.175" "192.168.100.0/24")
MAX_SUBNETS_PER_RUN=5                       # 每次最多封禁网段
TEST_MODE=0                                 # 1=测试模式（只打印），0=正式封禁

# 检查依赖
REQUIRED=(fail2ban-client ipset iptables awk grep cut sort uniq whois geoiplookup)
for cmd in "${REQUIRED[@]}"; do
    if ! command -v "$cmd" &>/dev/null; then
        echo "[ERROR] 缺少命令：$cmd"
        exit 1
    fi
done

# 创建缓存目录
[ ! -d "$CACHE_DIR" ] && mkdir -p "$CACHE_DIR"

# 白名单检查
is_whitelisted() {
    local subnet="$1"
    for w in "${WHITELIST[@]}"; do
        [[ "$w" == "$subnet" ]] && return 0
        if [[ "$w" =~ /16 ]] && [[ "$subnet" =~ /24 ]]; then
            pref_w=$(echo "$w" | cut -d. -f1-2)
            pref_s=$(echo "$subnet" | cut -d. -f1-2)
            [[ "$pref_w" == "$pref_s" ]] && return 0
        fi
    done
    return 1
}

# 获取 /24 的代表 IP
subnet_to_rep_ip() {
    local subnet="$1"
    echo "$subnet" | awk -F'[./]' '{printf "%s.%s.%s.1\n",$1,$2,$3}'
}

# 查询归属地
lookup_subnet_info() {
    local subnet="$1"
    local cache_file="$CACHE_DIR/$(echo "$subnet" | sed 's/\//_/g')"
    if [ -f "$cache_file" ]; then
        cat "$cache_file"
        return
    fi

    local rep_ip
    rep_ip=$(subnet_to_rep_ip "$subnet")
    local geo
    geo=$(geoiplookup "$rep_ip" 2>/dev/null | grep -Eo ': .*' | cut -d: -f2- | head -n1)
    if [ -z "$geo" ]; then
        geo=$(whois "$rep_ip" 2>/dev/null | grep -Ei 'Country|OrgName|descr' | head -n1 | cut -d: -f2- | xargs)
    fi
    [ -z "$geo" ] && geo="未知归属"
    echo "$geo" > "$cache_file"
    echo "$geo"
}

# 获取被封 IP
get_banned_ips() {
    fail2ban-client status "$JAIL" 2>/dev/null | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}' | sort -u
}

BANNED_IPS=$(get_banned_ips)
[ -z "$BANNED_IPS" ] && { echo "未发现被封 IP"; exit 0; }

# 统计 /24 次数
declare -A subnet_count
while read -r ip; do
    [ -z "$ip" ] && continue
    subnet=$(echo "$ip" | awk -F. '{print $1"."$2"."$3".0/24"}')
    subnet_count["$subnet"]=$(( ${subnet_count["$subnet"]:-0} + 1 ))
done <<< "$BANNED_IPS"

# 显示统计及归属
echo "=== Fail2Ban 被封 IP (/24 聚合) ==="
printf "%-18s %-8s %-30s\n" "子网段" "计数" "归属地"
echo "------------------------------------------------------------"
for s in "${!subnet_count[@]}"; do
    count=${subnet_count[$s]}
    geo=$(lookup_subnet_info "$s")
    printf "%-18s %-8s %-30s\n" "$s" "$count" "$geo"
done | sort -k2 -nr

# 确保 ipset 存在
if ! ipset list "$IPSET_NAME" &>/dev/null; then
    echo "创建 ipset 集合 $IPSET_NAME"
    [ "$TEST_MODE" -eq 0 ] && ipset create "$IPSET_NAME" hash:net family inet hashsize 1024 maxelem 65536 || echo "[TEST] ipset create $IPSET_NAME ..."
fi

# 确保 iptables 链存在 ipset 规则
if ! iptables -C "$IPTABLES_CHAIN" -m set --match-set "$IPSET_NAME" src -j DROP &>/dev/null; then
    echo "在 $IPTABLES_CHAIN 链插入 ipset DROP 规则"
    [ "$TEST_MODE" -eq 0 ] && iptables -I "$IPTABLES_CHAIN" 1 -m set --match-set "$IPSET_NAME" src -j DROP || echo "[TEST] iptables -I $IPTABLES_CHAIN ..."
fi

# 封禁符合阈值网段
new_ban_count=0
for s in "${!subnet_count[@]}"; do
    cnt=${subnet_count[$s]}
    [ "$cnt" -lt "$THRESHOLD" ] && continue
    is_whitelisted "$s" && { echo "[WHITELIST] 跳过 $s"; continue; }

    # 已封禁则跳过
    if ipset test "$IPSET_NAME" "$s" &>/dev/null; then
        echo "[ALREADY] $s 已封禁"
        continue
    fi

    # 限制本轮封禁数量
    ((new_ban_count>=MAX_SUBNETS_PER_RUN)) && { echo "[LIMIT] 达到最大封禁 $MAX_SUBNETS_PER_RUN"; break; }

    geo=$(lookup_subnet_info "$s")
    echo "[BAN] 封禁 $s ($geo, count=$cnt)"
    if [ "$TEST_MODE" -eq 0 ]; then
        ipset add "$IPSET_NAME" "$s"
        echo "$(date '+%F %T') ADD $s | $geo | count=$cnt" >> "$LOGFILE"
    else
        echo "[TEST] ipset add $s"
    fi
    ((new_ban_count++))
done

echo "✅ 本轮新增封禁网段：$new_ban_count"
exit 0

