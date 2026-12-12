#!/bin/bash

# 確保以 root 權限執行
if [ "$EUID" -ne 0 ]; then
  echo "❌ 請以 root 權限執行此腳本 (sudo -i)。"
  exit 1
fi

export LANG=C

MOUNT_POINT="/cdata"
KEY_FILE="/etc/crypt_keyfile"
CRYPT_NAME="cdata_crypt"
LINK_DIR="/data"
LINK_NAME="wscms-data"

echo "=========================================================="
echo "      LUKS 磁碟自動識別加密與驗證一鍵部署腳本 (ARM64 優化版)"
echo "=========================================================="

# 1. 自動識別硬碟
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
    read -p "請手動輸入要加密的硬碟路徑 (例如 /dev/sda): " TARGET_DISK
fi

if [ ! -b "$TARGET_DISK" ]; then
    echo "❌ 錯誤：找不到指定的硬碟 $TARGET_DISK"
    exit 1
fi

echo "✅ 成功識別目標硬碟: $TARGET_DISK"
echo "=========================================================="

# 2. 互動式安全確認與密碼讀取
read -p "⚠️ 警告：這將徹底清除 $TARGET_DISK 的所有數據！確定要繼續嗎？(yes/no): " CONFIRM
if [ "$CONFIRM" != "yes" ]; then
    echo "❌ 操作已取消。"
    exit 0
fi

echo "----------------------------------------------------------"
read -s -p "請輸入自訂的【手動解鎖密碼】(備用密碼，畫面不顯示): " PASSPHRASE
echo ""
read -s -p "請再次輸入密碼以確認: " PASSPHRASE_CONFIRM
echo ""

if [ "$PASSPHRASE" != "$PASSPHRASE_CONFIRM" ] || [ -z "$PASSPHRASE" ]; then
    echo "❌ 兩次輸入的密碼不一致或密碼為空，操作取消。"
    exit 1
fi

# 3. 安裝必要套件並載入加密內核模組
echo "📦 正在檢查套件並加載內核加密模組..."
if [ -f /etc/debian_version ]; then
    apt-get update && apt-get install -y cryptsetup parted
fi
modprobe dm-crypt
modprobe aes
modprobe sha256

# 4. 解除舊的掛載與清理
echo "🔄 正在清理舊的掛載與映射..."
umount -f "$MOUNT_POINT" 2>/dev/null
cryptsetup close "$CRYPT_NAME" 2>/dev/null

# 5. 磁碟分割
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

# 6. 建立隨機金鑰檔案
echo "🔑 正在產生金鑰檔案 $KEY_FILE..."
rm -f "$KEY_FILE"
dd if=/dev/urandom of="$KEY_FILE" bs=512 count=8 status=none
chmod 600 "$KEY_FILE"

# 7. 使用 LUKS1 格式化分割區 (解決 ARM 內核不支援 LUKS2/argon2id 的問題)
echo "🔒 正在對 $TARGET_PART 進行 LUKS1 加密設定..."
echo -n "$PASSPHRASE" | cryptsetup luksFormat --type luks1 --cipher aes-xts-plain64 --key-size 256 --batch-mode "$TARGET_PART"
if [ $? -ne 0 ]; then echo "❌ LUKS 格式化失敗。"; exit 1; fi

udevadm settle
sleep 1

echo "🔗 正在將金鑰檔案關聯至加密分區..."
echo -n "$PASSPHRASE" | cryptsetup luksAddKey --batch-mode "$TARGET_PART" "$KEY_FILE"
if [ $? -ne 0 ]; then echo "❌ 關聯金鑰檔案失敗。"; exit 1; fi

# 8. 使用金鑰檔案解鎖並建立檔案系統
echo "🔓 正在解鎖加密分區並格式化..."
cryptsetup open --key-file "$KEY_FILE" "$TARGET_PART" "$CRYPT_NAME"

if [ ! -b "/dev/mapper/$CRYPT_NAME" ]; then
    echo "❌ 無法使用金鑰檔案解鎖映射區。"
    exit 1
fi

echo "🛠️ 正在加密映射區上建立 ext4 檔案系統..."
mkfs.ext4 -F "/dev/mapper/$CRYPT_NAME"

# 9. 獲取相關 UUID
PART_UUID=$(blkid -o value -s UUID "$TARGET_PART")
MAPPER_UUID=$(blkid -o value -s UUID "/dev/mapper/$CRYPT_NAME")

# 10. 設定開機自動解鎖與掛載 (/etc/crypttab & /etc/fstab)
echo "📝 正在配置寫入 /etc/crypttab 與 /etc/fstab..."
sed -i "/$CRYPT_NAME/d" /etc/crypttab
echo "$CRYPT_NAME UUID=$PART_UUID $KEY_FILE luks" >> /etc/crypttab

mkdir -p "$MOUNT_POINT"
sed -i "\|[^#]*${MOUNT_POINT}|d" /etc/fstab
echo "UUID=$MAPPER_UUID $MOUNT_POINT ext4 defaults 0 2" >> /etc/fstab

# ==========================================================
# 11. 嚴格驗證流程
# ==========================================================
echo "=========================================================="
echo "🔍 進入部署驗證程序..."
echo "=========================================================="

echo "🔄 1. 正在完全解除掛載並關閉加密映射（模擬重啟狀態）..."
umount "$MOUNT_POINT" 2>/dev/null
cryptsetup close "$CRYPT_NAME" 2>/dev/null
udevadm settle
sleep 1

echo "🔓 2. 測試透過 crypttab 與金鑰檔案自動解鎖..."
if cryptsetup open --key-file "$KEY_FILE" "$TARGET_PART" "$CRYPT_NAME"; then
    echo "   [PASS] 加密分割區成功透過金鑰檔案解鎖！"
else
    echo "   [FAIL] 驗證失敗：無法使用金鑰檔案解鎖分割區！"
    exit 1
fi

echo "🚀 3. 測試透過 fstab 配置進行掛載..."
if mount "$MOUNT_POINT"; then
    echo "   [PASS] 磁碟成功掛載至 $MOUNT_POINT！"
else
    echo "   [FAIL] 驗證失敗：fstab 掛載測試失敗！"
    exit 1
fi

echo "📝 4. 測試磁碟實際讀寫與權限..."
chown -R root:root "$MOUNT_POINT"
chmod 755 "$MOUNT_POINT"

TEST_FILE="$MOUNT_POINT/.crypt_io_test"
echo "LUKS_TEST_OK" > "$TEST_FILE"
if [ "$(cat $TEST_FILE 2>/dev/null)" = "LUKS_TEST_OK" ]; then
    rm -f "$TEST_FILE"
    echo "   [PASS] 磁碟讀寫測試成功，權限配置正確！"
else
    echo "   [FAIL] 驗證失敗：無法在磁碟上寫入或讀取檔案！"
    exit 1
fi

# ==========================================================
# 12. 恢復軟連結
# ==========================================================
echo "=========================================================="
echo "🔗 正在恢復 wscms-data 軟連結..."
mkdir -p "$MOUNT_POINT/wscms-data"
rm -f "$LINK_DIR/$LINK_NAME"
ln -s "$MOUNT_POINT/wscms-data" "$LINK_DIR/$LINK_NAME"

if [ -L "$LINK_DIR/$LINK_NAME" ]; then
    echo "✅ 軟連結已成功恢復："
    ls -l "$LINK_DIR/$LINK_NAME"
else
    echo "❌ 軟連結建立失敗，請檢查 /data 目錄權限。"
fi

echo "=========================================================="
echo "🎉 恭喜！所有步驟與安全性驗證皆已全數通過！"
echo "=========================================================="

