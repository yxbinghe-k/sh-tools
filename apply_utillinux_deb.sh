#!/usr/bin/env bash
# apply_utillinux_smart_update.sh
# 智能更新 util-linux: 仅写入缺失或损坏的文件，同时完整备份可回滚
set -euo pipefail

DEB="util-linux_2.38.1-5+deb12u1_amd64.deb"
[ ! -f "$DEB" ] && { echo "❌ 找不到 $DEB"; exit 1; }

TS=$(date +"%Y%m%d-%H%M%S")
WORKDIR=$(mktemp -d "/tmp/utillinux_smart_$TS.XXXX")
BACKUP_DIR="/root/backup-util-linux-$TS"
ROOTFS_EXTRACT="$WORKDIR/rootfs"
FILES_LIST="$WORKDIR/files.list"
mkdir -p "$WORKDIR" "$BACKUP_DIR" "$ROOTFS_EXTRACT"

echo "📦 解包 $DEB..."
dpkg-deb -x "$DEB" "$ROOTFS_EXTRACT"
dpkg-deb -e "$DEB" "$WORKDIR/DEBIAN" || true

# 获取文件列表（排除 DEBIAN）
find "$ROOTFS_EXTRACT" -type f,l | sed "s|$ROOTFS_EXTRACT||" > "$FILES_LIST"

echo
echo "🧩 检测系统中缺失的目标文件..."
MISSING_LIST="$WORKDIR/missing.list"
> "$MISSING_LIST"

while IFS= read -r f; do
  tgt="/$f"
  src="$ROOTFS_EXTRACT/$f"
  # 跳过空行
  [ -z "$f" ] && continue

  if [ ! -e "$tgt" ]; then
    echo "🆕 new: $tgt"
    echo "$f" >> "$MISSING_LIST"
  elif [ ! -s "$tgt" ]; then
    echo "⚠️ empty file: $tgt"
    echo "$f" >> "$MISSING_LIST"
  elif [ -x "$src" ] && [ ! -x "$tgt" ]; then
    echo "⚠️ not executable (fix): $tgt"
    echo "$f" >> "$MISSING_LIST"
  else
    echo "✅ skip existing ok file: $tgt"
  fi
done < "$FILES_LIST"

echo
COUNT=$(wc -l < "$MISSING_LIST")
echo "📋 需更新或新增文件数：$COUNT"
[ "$COUNT" -eq 0 ] && { echo "🎉 所有文件均完整，无需更新。"; exit 0; }

read -p "是否继续备份并写入缺失文件？(y/N) " yn
[[ "$yn" =~ ^[Yy]$ ]] || { echo "已取消。"; exit 0; }

echo
echo "📦 备份将要写入的文件..."
while IFS= read -r f; do
  tgt="/$f"
  mkdir -p "$BACKUP_DIR/$(dirname "$f")"
  [ -e "$tgt" ] && cp -a "$tgt" "$BACKUP_DIR/$f" || echo "__NEWFILE__" > "$BACKUP_DIR/$f.__NEW__"
done < "$MISSING_LIST"

echo "✅ 备份完成: $BACKUP_DIR"
du -sh "$BACKUP_DIR" || true

echo
echo "⚙️ 正在写入缺失文件..."
while IFS= read -r f; do
  src="$ROOTFS_EXTRACT/$f"
  tgt="/$f"
  mkdir -p "$(dirname "$tgt")"
  cp -a "$src" "$tgt"
  echo "✔ restored: $tgt"
done < "$MISSING_LIST"

echo
echo "🔧 运行 ldconfig & systemd reload..."
ldconfig || true
systemctl daemon-reload || true

echo
echo "✅ 完成！共更新文件数：$COUNT"
echo "备份位置: $BACKUP_DIR"
echo
cat <<'ROLL'
如需回滚：
rsync -a --delete "/root/backup-util-linux-YYYYMMDD-HHMMSS/" /
ldconfig || true
systemctl daemon-reload || true
ROLL

echo
echo "测试 logger:"
logger "util-linux smart patch applied OK"
echo "请运行 os-prober && update-grub 验证 Windows 启动项。"

