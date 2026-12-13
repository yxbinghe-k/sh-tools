#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

echo "=== fake-util-linux.sh: 离线伪装 util-linux 修复脚本 ==="

# 检查 dpkg 和 dpkg-deb
if ! command -v dpkg >/dev/null 2>&1 || ! command -v dpkg-deb >/dev/null 2>&1; then
  echo "ERROR: dpkg/dpkg-deb 未找到，请在 Debian/Ubuntu/Kali 环境以 root 运行此脚本."
  exit 1
fi

echo "[1/5] 备份当前 dpkg 列表到 /root/dpkg-selections-before.txt ..."
dpkg --get-selections > /root/dpkg-selections-before.txt || true

echo "[2/5] 尝试移除冲突包 util-linux-extra（若存在）..."
dpkg -r --force-depends util-linux-extra >/dev/null 2>&1 || true

echo "[3/5] 构建最小 fake util-linux 包（版本 99.99.99-fake）..."
WORKDIR="/tmp/fake-util-linux.$$"
mkdir -p "$WORKDIR/DEBIAN"
cat > "$WORKDIR/DEBIAN/control" <<CTL
Package: util-linux
Version: 99.99.99-fake
Section: misc
Priority: optional
Architecture: amd64
Maintainer: System Fix <root@localhost>
Description: Fake util-linux package to satisfy dependency conflicts
 This is an empty package used to bypass dependency issues caused by mismatched util-linux-extra.
CTL

echo "[4/5] 生成 deb 并安装..."
dpkg-deb --build "$WORKDIR" >/dev/null 2>&1 || { echo "ERROR: dpkg-deb 构建失败"; exit 1; }
DEBFILE="${WORKDIR}.deb"
if [ -f "$DEBFILE" ]; then
  dpkg -i "$DEBFILE" || true
else
  echo "ERROR: 构建的 deb 文件未找到: $DEBFILE"
  exit 1
fi

echo "[5/5] 运行 apt-get -f install 以修复依赖并刷新状态..."
apt-get -f install -y || true

echo "清理临时文件..."
rm -rf "$WORKDIR"

echo "完成：查看当前 util-linux 相关状态："
dpkg -l | grep util-linux || true

echo
echo "下一步建议："
echo "  apt-get update && apt-get install -y equivs debhelper"
echo
echo "恢复（若需要）示例："
echo "  dpkg -r util-linux"
echo "  apt-get install util-linux"
echo
echo "脚本及备份： /root/fake-util-linux.sh  /root/dpkg-selections-before.txt"

