#!/bin/bash
# open_port.sh - 在 openEuler 上开放/关闭/查看指定网段和端口
# 用法:
#   ./open_port.sh open <网段> <端口1> [端口2 ...]
#   ./open_port.sh close <网段> <端口1> [端口2 ...]
#   ./open_port.sh list

usage() {
    echo "用法:"
    echo "  $0 open <网段> <端口1> [端口2 ...]   # 开放端口"
    echo "  $0 close <网段> <端口1> [端口2 ...]  # 关闭端口"
    echo "  $0 list                               # 查看规则"
    exit 1
}

if [ $# -lt 1 ]; then
    usage
fi

ACTION=$1
shift

case "$ACTION" in
    open)
        if [ $# -lt 2 ]; then
            usage
        fi
        NET=$1
        shift
        PORTS=("$@")
        echo ">>> 为网段 $NET 开放端口: ${PORTS[*]}"
        for PORT in "${PORTS[@]}"; do
            firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"$NET\" port protocol=\"tcp\" port=\"$PORT\" accept"
        done
        firewall-cmd --reload
        ;;
    close)
        if [ $# -lt 2 ]; then
            usage
        fi
        NET=$1
        shift
        PORTS=("$@")
        echo ">>> 撤销网段 $NET 对端口: ${PORTS[*]} 的访问权限"
        for PORT in "${PORTS[@]}"; do
            firewall-cmd --permanent --remove-rich-rule="rule family=\"ipv4\" source address=\"$NET\" port protocol=\"tcp\" port=\"$PORT\" accept"
        done
        firewall-cmd --reload
        ;;
    list)
        echo ">>> 当前生效的 rich-rules:"
        firewall-cmd --list-rich-rules
        ;;
    *)
        usage
        ;;
esac

echo ">>> 完成！"
