#!/bin/bash
# 自动修复 XFCE genmon Edge IP 显示脚本

set -e

SERVICE_NAME="edge.service"
IFACE="edge0"
SCRIPT_PATH="/usr/local/bin/genmon-edge.sh"
ALT_PATH="/usr/share/xfce4/genmon-scripts/edge-ip.sh"

echo "🔍 检查 genmon-edge.sh 是否存在..."
if [ ! -f "$SCRIPT_PATH" ]; then
    echo "🧩 创建 $SCRIPT_PATH ..."
    sudo mkdir -p /usr/local/bin
    sudo tee "$SCRIPT_PATH" >/dev/null <<'EOF'
#!/bin/bash
SERVICE="edge.service"
IFACE="edge0"

# 检查服务状态
if ! systemctl is-active --quiet "$SERVICE"; then
    echo "🔴 $IFACE: service stopped"
    exit 0
fi

# 检查接口
if ! ip link show "$IFACE" &>/dev/null; then
    echo "⚠️ $IFACE: no interface"
    exit 0
fi

# 读取 IPv4 地址
IP=$(ip -4 addr show "$IFACE" | awk '/inet /{print $2}' | cut -d/ -f1)
if [ -n "$IP" ]; then
    echo "🟢 $IFACE: $IP"
else
    echo "🟠 $IFACE: no IP"
fi
EOF
    sudo chmod +x "$SCRIPT_PATH"
else
    echo "✅ $SCRIPT_PATH 已存在"
fi

echo "🔄 创建兼容路径 $ALT_PATH ..."
sudo mkdir -p "$(dirname "$ALT_PATH")"
sudo ln -sf "$SCRIPT_PATH" "$ALT_PATH"

echo "🔍 检查 XFCE genmon 配置..."
CFG_DIR="$HOME/.config/xfce4/panel"
if grep -Rq "genmon" "$CFG_DIR" 2>/dev/null; then
    FILES=$(grep -Rl "genmon" "$CFG_DIR")
    for f in $FILES; do
        if grep -q "Command=" "$f"; then
            sudo sed -i 's|^Command=.*|Command=/usr/share/xfce4/genmon-scripts/edge-ip.sh|' "$f"
            echo "✅ 更新命令路径: $f"
        fi
    done
else
    echo "⚠️ 未找到 genmon 配置文件，可能未添加到面板。"
fi

echo "🔁 重启 XFCE 面板..."
xfce4-panel -r &>/dev/null &

echo "✅ 修复完成！"
echo "请等待面板刷新后查看右上角，edge0 IP 应该已恢复显示。"
echo
echo "可手动运行测试："
echo "  /usr/local/bin/genmon-edge.sh"

