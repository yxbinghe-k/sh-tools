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
echo "    LUKS 加密磁碟重裝系統專用：資料無損恢復與掛載腳本"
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
    read -p "請手動輸入加密硬碟路徑 (例如 /dev/sda): " TARGET_DISK
fi

if [ ! -b "$TARGET_DISK" ]; then
    echo "❌ 錯誤：找不到指定的硬碟 $TARGET_DISK"
    exit 1
fi

TARGET_PART="${TARGET_DISK}1"
if [ ! -b "$TARGET_PART" ] && [ -b "${TARGET_DISK}p1" ]; then
    TARGET_PART="${TARGET_DISK}p1"
fi

echo "✅ 成功識別目標分割區: $TARGET_PART"
echo "⚠️ 本腳本為安全掛載腳本，【絕不】包含任何格式化或分割指令。"
echo "=========================================================="

# 2. 要求用戶輸入當初設定的備用手動解鎖密碼
read -s -p "🔑 請輸入此磁碟當初設定的【手動解鎖密碼】: " PASSPHRASE
echo ""

if [ -z "$PASSPHRASE" ]; then
    echo "❌ 密碼不能為空，操作取消。"
    exit 1
fi

# 3. 安裝必要套件
echo "📦 正在檢查並安裝 cryptsetup..."
if [ -f /etc/debian_version ]; then
    apt-get update && apt-get install -y cryptsetup parted
fi

# 4. 解除可能殘留的舊掛載點
umount -f "$MOUNT_POINT" 2>/dev/null
cryptsetup close "$CRYPT_NAME" 2>/dev/null

# 5. 測試密碼是否正確，並初次解鎖
echo "🔓 正在嘗試使用您輸入的密碼解鎖 $TARGET_PART..."
echo -n "$PASSPHRASE" | cryptsetup open "$TARGET_PART" "$CRYPT_NAME"

if [ $? -ne 0 ] || [ ! -b "/dev/mapper/$CRYPT_NAME" ]; then
    echo "❌ 解鎖失敗！請確認密碼是否正確，或者該磁碟是否為有效的加密磁碟。"
    exit 1
fi
echo "   [PASS] 密碼驗證通過，成功解鎖加密映射區！"

# 6. 在新系統重新建立隨機金鑰檔案
echo "🔑 正在為新系統產生開機自動解鎖金鑰 $KEY_FILE..."
rm -f "$KEY_FILE"
dd if=/dev/urandom of="$KEY_FILE" bs=512 count=8 status=none
chmod 600 "$KEY_FILE"

# 7. 將新金鑰檔案重新綁定至加密分區
echo "🔗 正在將新金鑰關聯至加密分區的另一個 Key Slot..."
echo -n "$PASSPHRASE" | cryptsetup luksAddKey --batch-mode "$TARGET_PART" "$KEY_FILE"
if [ $? -ne 0 ]; then
    echo "❌ 關聯金鑰檔案失敗，開機將無法自動解鎖。"
    exit 1
fi

# 8. 獲取相關 UUID
PART_UUID=$(blkid -o value -s UUID "$TARGET_PART")
MAPPER_UUID=$(blkid -o value -s UUID "/dev/mapper/$CRYPT_NAME")

# 9. 寫入開機自動解鎖與掛載配置 (/etc/crypttab & /etc/fstab)
echo "📝 正在配置新系統的 /etc/crypttab 與 /etc/fstab..."
sed -i "/$CRYPT_NAME/d" /etc/crypttab
echo "$CRYPT_NAME UUID=$PART_UUID $KEY_FILE luks" >> /etc/crypttab

mkdir -p "$MOUNT_POINT"
sed -i "\|[^#]*${MOUNT_POINT}|d" /etc/fstab
echo "UUID=$MAPPER_UUID $MOUNT_POINT ext4 defaults 0 2" >> /etc/fstab

# 10. 先解除剛才手動開啟的映射，執行嚴格的自動掛載驗證流程
echo "=========================================================="
echo "🔍 進入新系統自動解鎖與掛載驗證..."
echo "=========================================================="
cryptsetup close "$CRYPT_NAME" 2>/dev/null
udevadm settle
sleep 1

echo "🔄 1. 測試新系統透過 crypttab 與新金鑰自動解鎖..."
if cryptsetup open --key-file "$KEY_FILE" "$TARGET_PART" "$CRYPT_NAME"; then
    echo "   [PASS] 成功透過金鑰檔案自動解鎖！"
else
    echo "   [FAIL] 驗證失敗：新金鑰無法自動解鎖！"
    exit 1
fi

echo "🚀 2. 測試新系統透過 fstab 配置進行掛載..."
if mount "$MOUNT_POINT"; then
    echo "   [PASS] 資料盤已成功掛載至 $MOUNT_POINT！"
else
    echo "   [FAIL] 驗證失敗：fstab 掛載測試失敗！"
    exit 1
fi

# 11. 恢復 wscms-data 軟連結
echo "=========================================================="
echo "🔗 正在恢復 wscms-data 軟連結..."
# 這裡不刪除 /cdata/wscms-data，因為裡面有舊系統留下來的真實業務資料
if [ ! -d "$MOUNT_POINT/wscms-data" ]; then
    mkdir -p "$MOUNT_POINT/wscms-data"
fi

# 移除重裝後系統可能存在的同名空目錄或連結
if [ -d "$LINK_DIR/$LINK_NAME" ] && [ ! -L "$LINK_DIR/$LINK_NAME" ]; then
    rmdir "$LINK_DIR/$LINK_NAME" 2>/dev/null || mv "$LINK_DIR/$LINK_NAME" "${LINK_DIR}/${LINK_NAME}_bak"
fi
rm -f "$LINK_DIR/$LINK_NAME"

ln -s "$MOUNT_POINT/wscms-data" "$LINK_DIR/$LINK_NAME"

if [ -L "$LINK_DIR/$LINK_NAME" ]; then
    echo "✅ 軟連結已成功恢復："
    ls -l "$LINK_DIR/$LINK_NAME"
else
    echo "❌ 軟連結建立失敗，請檢查 /data 目錄權限。"
fi

echo "=========================================================="
echo "🎉 恭喜！舊加密磁碟已無損恢復！"
echo "所有資料完美保留，且新系統開機自動解鎖掛載已設定完畢。"
echo "=========================================================="

