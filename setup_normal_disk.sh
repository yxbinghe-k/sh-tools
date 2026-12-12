#!/bin/bash

# 確保以 root 權限執行
if [ "$EUID" -ne 0 ]; then
  echo "❌ 請以 root 權限執行此腳本 (sudo -i)。"
  exit 1
fi

export LANG=C

MOUNT_POINT="/cdata"
LINK_DIR="/data"
LINK_NAME="wscms-data"

echo "=========================================================="
echo "          普通磁碟自動識別、掛載與驗證一鍵部署腳本"
echo "=========================================================="

# 1. 自動識別硬碟（排除系統盤，抓取容量約 500GB / 465GiB 的 HDD）
echo "🔍 正在自動偵測目標硬碟..."
ROOT_DEV=$(lsblk -no pkname $(findmnt -n -o SOURCE /))
TARGET_DISK=""

for dev in $(lsblk -dno NAME,SIZE,MODEL | grep -v "$ROOT_DEV" | awk '{print $1}'); do
    size_bytes=$(blockdev --getsize64 "/dev/$dev" 2>/dev/null)
    if [ "$size_bytes" -gt 450000000000 ] && [ "$size_bytes" -lt 520000000000 ]; then
        TARGET_DISK="/dev/$dev"
        break
    fi
done

if [ -z "$TARGET_DISK" ] || [ ! -b "$TARGET_DISK" ]; then
    echo "⚠️ 無法精準自動識別目標硬碟。"
    read -p "請手動輸入要掛載的硬碟路徑 (例如 /dev/sda): " TARGET_DISK
fi

if [ ! -b "$TARGET_DISK" ]; then
    echo "❌ 錯誤：找不到指定的硬碟 $TARGET_DISK"
    exit 1
fi

echo "✅ 成功識別目標硬碟: $TARGET_DISK"
echo "掛載路徑: $MOUNT_POINT"
echo "=========================================================="

# 2. 互動式安全確認
read -p "⚠️ 警告：這將徹底清除 $TARGET_DISK 的所有數據！確定要繼續嗎？(yes/no): " CONFIRM
if [ "$CONFIRM" != "yes" ]; then
    echo "❌ 操作已取消。"
    exit 0
fi

# 3. 安裝必要套件
echo "📦 正在檢查並安裝 parted..."
if [ -f /etc/debian_version ]; then
    apt-get update && apt-get install -y parted
fi

# 4. 解除舊的掛載與清理
echo "🔄 正在清理舊的掛載點..."
umount -f "$MOUNT_POINT" 2>/dev/null

# 5. 磁碟分割 (建立單一 GPT 分割區)
echo "🏗️ 正在對 $TARGET_DISK 進行重新分割 (GPT)..."
parted -s "$TARGET_DISK" mklabel gpt
parted -s -a optimal "$TARGET_DISK" mkpart primary ext4 0% 100%

TARGET_PART="${TARGET_DISK}1"
if [ ! -b "$TARGET_PART" ] && [ -b "${TARGET_DISK}p1" ]; then
    TARGET_PART="${TARGET_DISK}p1"
fi

udevadm settle
sleep 2
if [ ! -b "$TARGET_PART" ]; then
    echo "❌ 分割區建立失敗，未找到 $TARGET_PART"
    exit 1
fi
echo "✅ 分割區建立成功: $TARGET_PART"

# 6. 建立標準 ext4 檔案系統
echo "🛠️ 正在分區上建立 ext4 檔案系統..."
mkfs.ext4 -F "$TARGET_PART"
if [ $? -ne 0 ]; then
    echo "❌ 格式化 ext4 失敗。"
    exit 1
fi

# 7. 獲取分割區 UUID
PART_UUID=$(blkid -o value -s UUID "$TARGET_PART")
if [ -z "$PART_UUID" ]; then
    echo "❌ 獲取 UUID 失敗。"
    exit 1
fi
echo "ℹ️ 分割區 UUID: $PART_UUID"

# 8. 設定開機自動掛載 (/etc/fstab)
echo "📝 正在配置寫入 /etc/fstab..."
mkdir -p "$MOUNT_POINT"
# 清理舊的掛載配置，避免重複
sed -i "\|[^#]*${MOUNT_POINT}|d" /etc/fstab
echo "UUID=$PART_UUID $MOUNT_POINT ext4 defaults 0 2" >> /etc/fstab

# ==========================================================
# 9. 嚴格驗證流程 (Verification Process)
# ==========================================================
echo "=========================================================="
echo "🔍 進入部署驗證程序..."
echo "=========================================================="

echo "🔄 1. 正在模擬解除掛載..."
umount "$MOUNT_POINT" 2>/dev/null
udevadm settle
sleep 1

echo "🚀 2. 測試透過 /etc/fstab 配置進行標準掛載..."
if mount "$MOUNT_POINT"; then
    echo "   [PASS] 磁碟成功透過 UUID 掛載至 $MOUNT_POINT！"
else
    echo "   [FAIL] 驗證失敗：/etc/fstab 掛載測試失敗！"
    exit 1
fi

echo "📝 3. 測試磁碟實際讀寫與權限..."
chown -R root:root "$MOUNT_POINT"
chmod 755 "$MOUNT_POINT"

TEST_FILE="$MOUNT_POINT/.disk_io_test"
echo "DISK_TEST_OK" > "$TEST_FILE"
if [ "$(cat $TEST_FILE 2>/dev/null)" = "DISK_TEST_OK" ]; then
    rm -f "$TEST_FILE"
    echo "   [PASS] 磁碟讀寫測試成功，權限配置正確！"
else
    echo "   [FAIL] 驗證失敗：無法在磁碟上寫入或讀取檔案！"
    exit 1
fi

# ==========================================================
# 10. 恢復軟連結
# ==========================================================
echo "=========================================================="
echo "🔗 正在恢復 wscms-data 軟連結..."
# 確保目標實體目錄存在於新磁碟中
mkdir -p "$MOUNT_POINT/wscms-data"

# 移除可能殘留的舊軟連結，重新建立指向
rm -f "$LINK_DIR/$LINK_NAME"
ln -s "$MOUNT_POINT/wscms-data" "$LINK_DIR/$LINK_NAME"

# 驗證軟連結是否建立成功
if [ -L "$LINK_DIR/$LINK_NAME" ]; then
    echo "✅ 軟連結已成功恢復："
    ls -l "$LINK_DIR/$LINK_NAME"
else
    echo "❌ 軟連結建立失敗，請檢查 /data 目錄權限。"
fi

echo "=========================================================="
echo "🎉 恭喜！所有步驟與安全性驗證皆已全數通過！"
echo "磁碟已就緒，開機將自動完成掛載。"
echo "=========================================================="

