#!/usr/bin/env bash
# Interactive NetworkManager IPv4/Wi-Fi configuration wizard.
# Supports physical Ethernet and Wi-Fi devices; never changes settings until
# the user confirms the final summary.
set -Eeuo pipefail

PREVIEW=0
ACTION=configure

die() { printf '错误：%s\n' "$*" >&2; exit 2; }
cancel() { printf '\n已取消，未应用配置。\n'; exit 0; }

valid_ipv4() {
    local ip=$1 a b c d extra octet
    IFS=. read -r a b c d extra <<< "$ip"
    [[ -n ${a:-} && -n ${b:-} && -n ${c:-} && -n ${d:-} && -z ${extra:-} ]] || return 1
    for octet in "$a" "$b" "$c" "$d"; do
        [[ $octet =~ ^[0-9]{1,3}$ ]] || return 1
        (( 10#$octet <= 255 )) || return 1
    done
}

valid_cidr() {
    local cidr=$1 address prefix
    [[ $cidr == */* ]] || return 1
    address=${cidr%/*}; prefix=${cidr#*/}
    [[ $prefix =~ ^[0-9]{1,2}$ ]] || return 1
    (( 10#$prefix >= 1 && 10#$prefix <= 32 )) || return 1
    valid_ipv4 "$address"
}

profile_addresses_present() {
    local expected=$1 actual=$2 address
    [[ -n $expected && -n $actual ]] || return 1
    while IFS= read -r address; do
        [[ -z $address ]] && continue
        grep -Fxq "$address" <<< "$actual" || return 1
    done <<< "$expected"
}

ask() {
    local prompt=$1 value
    printf '%s' "$prompt"
    IFS= read -r value || cancel
    [[ $value != q && $value != Q ]] || cancel
    REPLY=$value
}

[[ $# -eq 0 ]] || die '不接受命令行参数；请在菜单中选择操作'
command -v nmcli >/dev/null 2>&1 || die '未找到 nmcli；此设备需要 NetworkManager'
[[ -t 0 && -t 1 ]] || die '请在交互式终端运行此向导'

printf '网络管理向导：\n  1) 配置网卡 IPv4/Wi-Fi\n  2) 预览配置（不修改系统）\n  3) 检查并自愈现有连接\n  0) 退出\n'
ask '请选择 [0-3]：'
case $REPLY in
    1) ACTION=configure ;;
    2) ACTION=configure; PREVIEW=1 ;;
    3) ACTION=repair ;;
    0) cancel ;;
    *) die '请选择 0 到 3' ;;
esac

printf '网络设置向导（只支持物理以太网和 Wi‑Fi；输入 q 可随时取消）\n\n'
DEVICES=()
BLOCKED=()
for netpath in /sys/class/net/*; do
    [[ -e $netpath/device ]] || continue
    IFACE=${netpath##*/}
    DEV_TYPE=$(nmcli -g GENERAL.TYPE device show "$IFACE" 2>/dev/null | head -n 1 || true)
    [[ $DEV_TYPE == ethernet || $DEV_TYPE == wifi ]] || continue
    DEV_STATE=$(nmcli -g GENERAL.STATE device show "$IFACE" 2>/dev/null | head -n 1 || true)
    DEV_CONN=$(nmcli -g GENERAL.CONNECTION device show "$IFACE" 2>/dev/null | head -n 1 || true)
    DEV_MANAGED=$(nmcli -g GENERAL.NM-MANAGED device show "$IFACE" 2>/dev/null | head -n 1 || true)
    MASTER_PATH=''
    if [[ -L /sys/class/net/$IFACE/master ]]; then
        MASTER_PATH=$(readlink -f "/sys/class/net/$IFACE/master" 2>/dev/null || true)
    fi
    MASTER=${MASTER_PATH##*/}
    if [[ -n $MASTER_PATH ]]; then
        BLOCKED+=("$IFACE|$DEV_TYPE|桥接成员：$MASTER")
    elif [[ $DEV_MANAGED != yes ]]; then
        BLOCKED+=("$IFACE|$DEV_TYPE|NetworkManager 未管理")
    else
        DEVICES+=("$IFACE|$DEV_TYPE|$DEV_STATE|$DEV_CONN")
    fi
done
if ((${#BLOCKED[@]} > 0)); then
    printf '当前跳过的物理网卡（避免改动桥接或非 NetworkManager 管理接口）：\n'
    for row in "${BLOCKED[@]}"; do
        IFS='|' read -r dev type reason <<< "$row"
        printf '  - %-10s %-8s %s\n' "$dev" "$type" "$reason"
    done
    printf '\n'
fi
((${#DEVICES[@]} > 0)) || die 'NetworkManager 没有发现可配置的以太网或 Wi-Fi 网卡'

printf '可配置网卡：\n'
for i in "${!DEVICES[@]}"; do
    IFS='|' read -r dev type state conn <<< "${DEVICES[$i]}"
    printf '  %d) %-10s %-8s 状态=%-14s 连接=%s\n' "$((i+1))" "$dev" "$type" "$state" "${conn:---}"
done
ask '选择网卡编号：'
[[ $REPLY =~ ^[0-9]+$ ]] || die '请输入列表中的编号'
(( REPLY >= 1 && REPLY <= ${#DEVICES[@]} )) || die '网卡编号超出范围'
IFS='|' read -r IFACE DEVICE_TYPE DEVICE_STATE DEVICE_CONNECTION <<< "${DEVICES[$((REPLY-1))]}"

if [[ $ACTION == repair ]]; then
    CONNECTION=$DEVICE_CONNECTION
    [[ -n $CONNECTION && $CONNECTION != '--' ]] || die '该网卡没有可恢复的已保存连接配置'
    METHOD=$(nmcli -g ipv4.method connection show "$CONNECTION" 2>/dev/null | head -n 1 || true)
    PROFILE_ADDRS=$(nmcli -g ipv4.addresses connection show "$CONNECTION" 2>/dev/null || true)
    ACTUAL_ADDRS=$(ip -o -4 address show dev "$IFACE" 2>/dev/null | awk '{print $4}' || true)
    printf '\n连接：%s\n设备状态：%s\n配置 IPv4 模式：%s\n配置静态地址：%s\n当前地址：%s\n' \
        "$CONNECTION" "$DEVICE_STATE" "${METHOD:-未知}" "${PROFILE_ADDRS:-DHCP/未配置}" "${ACTUAL_ADDRS:-无 IPv4 地址}"
    HEALTHY=1
    [[ $DEVICE_STATE == *connected* || $DEVICE_STATE == *已连接* ]] || HEALTHY=0
    if [[ $METHOD == manual ]]; then
        profile_addresses_present "$PROFILE_ADDRS" "$ACTUAL_ADDRS" || HEALTHY=0
    else
        [[ -n $ACTUAL_ADDRS ]] || HEALTHY=0
    fi
    if (( HEALTHY )); then
        printf '连接状态与已保存配置一致，无需自愈。\n'
        exit 0
    fi
    printf '检测到连接未激活或地址与已保存配置不一致。自愈将重新激活已保存配置，不会修改配置内容。\n'
    ask '确认重新激活该连接请输入 REPAIR：'
    [[ $REPLY == REPAIR ]] || cancel
    (( EUID == 0 )) || die '自愈需要 root；请使用 sudo 重新运行'
    nmcli connection up "$CONNECTION" ifname "$IFACE" || die '连接重新激活失败；NetworkManager 中保存的配置保持不变'
    sleep 2
    ACTUAL_ADDRS=$(ip -o -4 address show dev "$IFACE" 2>/dev/null | awk '{print $4}' || true)
    if [[ $METHOD == manual ]]; then
        profile_addresses_present "$PROFILE_ADDRS" "$ACTUAL_ADDRS" || die '重连后地址仍与已保存静态配置不一致'
    elif [[ -z $ACTUAL_ADDRS ]]; then
        die '连接已重新激活，但未获得 IPv4 地址；请检查配置或上游网络'
    fi
    if [[ -n $ACTUAL_ADDRS ]]; then
        printf '自愈后已恢复 IPv4 地址：%s\n' "$ACTUAL_ADDRS"
        exit 0
    fi
    die '连接已重新激活，但未获得 IPv4 地址；请检查配置或上游网络'
fi

SSID=''; JOIN_WIFI=0
if [[ $DEVICE_TYPE == wifi ]]; then
    printf '\nWi-Fi 网卡：%s\n' "$IFACE"
    if [[ -n $DEVICE_CONNECTION && $DEVICE_CONNECTION != '--' ]]; then
        printf '  1) 保持当前热点，只调整 IP\n'
        printf '  2) 改连其它热点/AP，并配置 IP\n'
        ask '请选择 1 或 2：'
        case $REPLY in 1) ;; 2) JOIN_WIFI=1 ;; *) die '请输入 1 或 2' ;; esac
    else
        printf '该网卡当前未连接热点/AP，需要建立 Wi-Fi 连接。\n'
        JOIN_WIFI=1
    fi
    if (( JOIN_WIFI )); then
        printf '\n附近热点/AP（SSID、加密方式、信号）：\n'
        nmcli --fields SSID,SECURITY,SIGNAL device wifi list ifname "$IFACE" 2>/dev/null || true
        ask '输入要连接的 SSID（隐藏网络也可直接输入）：'
        SSID=$REPLY
        [[ -n $SSID ]] || die 'SSID 不能为空'
        printf '若热点/AP 需要密码，连接时 NetworkManager 会交互提示密码。\n'
    fi
fi

printf '\n选择 IPv4 获取方式：\n  1) 自动获取（DHCP）\n  2) 手动设置（静态 IPv4）\n'
ask '请选择 1 或 2：'
case $REPLY in
    1) IP_MODE=dhcp ;;
    2)
        IP_MODE=static
        while :; do
            ask '输入 IPv4 地址/前缀（例如 192.168.100.240/26）：'
            ADDRESS=$REPLY
            valid_cidr "$ADDRESS" && break
            printf '地址格式无效，请重新输入。\n'
        done
        while :; do
            ask '输入默认网关 IPv4：'
            GATEWAY=$REPLY
            valid_ipv4 "$GATEWAY" && break
            printf '网关格式无效，请重新输入。\n'
        done
        while :; do
            ask '输入 DNS IPv4（静态配置必填）：'
            DNS1=$REPLY
            valid_ipv4 "$DNS1" && break
            printf 'DNS 格式无效，请重新输入。\n'
        done
        ask '输入第二个 DNS IPv4（可留空）：'
        DNS2=$REPLY
        [[ -z $DNS2 ]] || valid_ipv4 "$DNS2" || die '第二个 DNS 格式无效'
        ;;
    *) die '请输入 1 或 2' ;;
esac

CONNECTION=$(nmcli -g GENERAL.CONNECTION device show "$IFACE" 2>/dev/null | head -n 1 || true)
[[ $CONNECTION == '--' ]] && CONNECTION=''
NEW_PROFILE=0
if (( JOIN_WIFI )); then
    CONNECTION="${SSID} (${IFACE})"
    NEW_PROFILE=1
elif [[ -z $CONNECTION ]]; then
    NEW_PROFILE=1
    CONNECTION="network-wizard-${IFACE}-$(date +%Y%m%d%H%M%S)"
fi

printf '\n========== 变更摘要 ==========\n'
printf '网卡：%s（%s）\n' "$IFACE" "$DEVICE_TYPE"
if (( JOIN_WIFI )); then printf 'Wi-Fi：连接到 SSID "%s"\n' "$SSID"; fi
if [[ $IP_MODE == static ]]; then
    printf 'IPv4：静态 %s\n网关：%s\nDNS：%s' "$ADDRESS" "$GATEWAY" "$DNS1"
    [[ -z $DNS2 ]] || printf '，%s' "$DNS2"
    printf '\n'
else
    printf 'IPv4：DHCP 自动获取\n'
fi
printf 'NetworkManager 连接配置：%s%s\n' "$CONNECTION" "$([[ $NEW_PROFILE == 1 ]] && printf '（将新建）' || true)"
printf '注意：应用时会重新激活该网卡，网卡上的现有连接可能短暂中断。\n'

# Protect a remote SSH management path if it can be identified.
SSH_CLIENT_IP=${SSH_CONNECTION%% *}
SSH_ROUTE_IF=''
if [[ -n ${SSH_CLIENT_IP:-} ]] && command -v ip >/dev/null 2>&1; then
    SSH_ROUTE_IF=$(ip route get "$SSH_CLIENT_IP" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}' || true)
fi

if [[ $IFACE == eth1 || ( -n $SSH_ROUTE_IF && $IFACE == "$SSH_ROUTE_IF" ) ]]; then
    printf '警告：%s 是管理口或当前 SSH 管理路径，修改可能中断远程控制。\n' "$IFACE"
    if (( PREVIEW )); then
        printf '模拟完成：管理口保护提示正常；没有修改配置。\n'
        exit 0
    fi
    ask '确认继续请输入 CHANGE MANAGEMENT：'
    [[ $REPLY == 'CHANGE MANAGEMENT' ]] || cancel
else
    if (( PREVIEW )); then
        printf '模拟完成：变更摘要正常；没有修改配置。\n'
        exit 0
    fi
    ask '确认应用请输入 APPLY；其它输入将取消：'
    [[ $REPLY == APPLY ]] || cancel
fi

(( EUID == 0 )) || die '应用配置需要 root；请使用 sudo 重新运行向导'

if (( JOIN_WIFI )); then
    nmcli --ask device wifi connect "$SSID" ifname "$IFACE" || die 'Wi-Fi 连接失败；未继续修改 IPv4 设置'
    CONNECTION=$(nmcli -g GENERAL.CONNECTION device show "$IFACE" 2>/dev/null | head -n 1)
    [[ -n $CONNECTION && $CONNECTION != '--' ]] || die 'Wi-Fi 已连接但无法读取对应连接配置'
elif (( NEW_PROFILE )); then
    if [[ $DEVICE_TYPE == wifi ]]; then
        nmcli connection add type wifi ifname "$IFACE" con-name "$CONNECTION" ssid "$SSID" >/dev/null
    else
        nmcli connection add type ethernet ifname "$IFACE" con-name "$CONNECTION" >/dev/null
    fi
fi

if [[ $IP_MODE == static ]]; then
    DNS_LIST=$DNS1
    [[ -z $DNS2 ]] || DNS_LIST="$DNS1 $DNS2"
    nmcli connection modify "$CONNECTION" \
        ipv4.method manual ipv4.addresses "$ADDRESS" ipv4.gateway "$GATEWAY" \
        ipv4.dns "$DNS_LIST" ipv4.ignore-auto-dns yes
else
    nmcli connection modify "$CONNECTION" \
        ipv4.method auto ipv4.addresses '' ipv4.gateway '' ipv4.dns '' \
        ipv4.ignore-auto-dns no
fi

nmcli connection up "$CONNECTION" ifname "$IFACE"
sleep 2
ACTUAL_ADDRS=$(ip -o -4 address show dev "$IFACE" 2>/dev/null | awk '{print $4}' || true)
CONFIG_OK=1
if [[ $IP_MODE == static ]]; then
    grep -Fxq "$ADDRESS" <<< "$ACTUAL_ADDRS" || CONFIG_OK=0
elif [[ -z $ACTUAL_ADDRS ]]; then
    CONFIG_OK=0
fi
if (( ! CONFIG_OK )); then
    printf '没有检测到 IPv4 地址。是否尝试重新激活已保存的连接配置？\n' >&2
    ask '确认自愈请输入 REPAIR：'
    [[ $REPLY == REPAIR ]] || die '连接未获得 IPv4 地址；请检查 NetworkManager 配置'
    nmcli connection up "$CONNECTION" ifname "$IFACE" || die '重新激活失败；已保存配置未被清除'
    sleep 2
    ACTUAL_ADDRS=$(ip -o -4 address show dev "$IFACE" 2>/dev/null | awk '{print $4}' || true)
    if [[ $IP_MODE == static ]]; then
        grep -Fxq "$ADDRESS" <<< "$ACTUAL_ADDRS" || die '重试后仍未恢复到请求的静态地址；已保存配置未被清除'
    else
        [[ -n $ACTUAL_ADDRS ]] || die '重试后仍未获得 IPv4 地址；已保存配置未被清除'
    fi
fi
printf '\n配置已应用。当前状态：\n'
nmcli -f DEVICE,TYPE,STATE,CONNECTION device status | awk -v dev="$IFACE" 'NR==1 || $1==dev'
ip -brief -4 address show dev "$IFACE"
