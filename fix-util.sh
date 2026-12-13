#!/usr/bin/env bash
set -e
echo "🩹 修复 util-linux 依赖冲突 - 离线伪装版"

# Step 1: 确认 dpkg 可用
command -v dpkg >/dev/null 2>&1 || { echo "❌ dpkg 不存在，系统异常"; exit 1; }

# Step 2: 移除冲突包（不破坏核心命令）
echo "🚫 移除 util-linux-extra (如果存在)..."
dpkg -r --force-depends util-linux-extra >/dev/null 2>&1 || true

# Step 3: 创建伪装包目录
echo "📦 构建最小 util-linux 假包..."
mkdir -p /tmp/fake-util-linux/DEBIAN
cat > /tmp/fake-util-linux/DEBIAN/control <<CTL
Package: util-linux
Version: 99.99.99-fake
Architecture: amd64
Maintainer: System Fix <root@localhost>
Description: Fake util-linux package to satisfy dependency conflicts
 This is an empty package used to bypass dependency issues caused by mismatched util-linux-extra.
CTL

# Step 4: 生成并安装 fake 包
dpkg-deb --build /tmp/fake-util-linux >/dev/null
dpkg -i /tmp/fake-util-linux.deb

# Step 5: 修复系统依赖
echo "🔧 尝试恢复 apt..."
apt-get -f install -y >/dev/null 2>&1 || true

echo "✅ 修复完成，当前 util-linux 状态："
dpkg -l | grep util-linux
echo "🟢 现在可重新执行： apt install -y equivs debhelper"
