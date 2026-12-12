#!/usr/bin/env bash

# Interactive disk utility combining the former encrypted setup, encrypted
# restore, and plain-disk setup workflows. No operational CLI arguments.

set -o pipefail
export LANG=C

MOUNT_POINT=/cdata
KEY_FILE=/etc/crypt_keyfile
CRYPT_NAME=cdata_crypt
LINK_DIR=/data
LINK_NAME=wscms-data
TARGET_DISK=
TARGET_PART=
PACKAGE_MANAGER=

fail() {
    printf '❌ %s\n' "$*" >&2
    return 1
}

require_root() {
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        fail '请使用 sudo 或 root 运行此脚本。'
        return 1
    fi
}

detect_package_manager() {
    if command -v apt-get >/dev/null 2>&1; then
        PACKAGE_MANAGER=apt
    elif command -v dnf >/dev/null 2>&1; then
        PACKAGE_MANAGER=dnf
    elif command -v yum >/dev/null 2>&1; then
        PACKAGE_MANAGER=yum
    elif command -v zypper >/dev/null 2>&1; then
        PACKAGE_MANAGER=zypper
    elif command -v apk >/dev/null 2>&1; then
        PACKAGE_MANAGER=apk
    elif command -v pacman >/dev/null 2>&1; then
        PACKAGE_MANAGER=pacman
    else
        PACKAGE_MANAGER=
    fi
}

install_dependencies() {
    local mode=$1
    local missing=0
    local cmd
    local -a required=(lsblk findmnt blockdev blkid mount umount sed awk grep dd readlink tail xargs cat chmod mkdir rmdir mv rm ln sleep)
    local -a packages=(util-linux e2fsprogs coreutils)

    case "$mode" in
        encrypted-setup)
            required+=(parted cryptsetup mkfs.ext4)
            packages+=(parted cryptsetup)
            ;;
        encrypted-restore)
            required+=(cryptsetup)
            packages+=(cryptsetup)
            ;;
        normal-setup)
            required+=(parted mkfs.ext4)
            packages+=(parted)
            ;;
        *)
            fail "未知工作流：$mode"
            return 1
            ;;
    esac

    for cmd in "${required[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing=1
            break
        fi
    done
    if (( missing == 0 )); then
        return 0
    fi

    detect_package_manager
    if [[ -z $PACKAGE_MANAGER ]]; then
        fail '缺少必要工具，且未检测到支持的软件包管理器（APT、DNF、YUM、Zypper、APK 或 Pacman）。'
        return 1
    fi

    printf '📦 检测到包管理器：%s，正在补齐磁盘工具依赖……\n' "$PACKAGE_MANAGER"
    case "$PACKAGE_MANAGER" in
        apt)
            apt-get update && apt-get install -y "${packages[@]}" || return 1
            ;;
        dnf)
            dnf install -y "${packages[@]}" || return 1
            ;;
        yum)
            yum install -y "${packages[@]}" || return 1
            ;;
        zypper)
            zypper --non-interactive install "${packages[@]}" || return 1
            ;;
        apk)
            apk add --no-progress "${packages[@]}" || return 1
            ;;
        pacman)
            pacman -Sy --noconfirm --needed "${packages[@]}" || return 1
            ;;
    esac

    for cmd in "${required[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            fail "安装后仍缺少命令：$cmd"
            return 1
        fi
    done
}

root_disk_name() {
    local source name
    source=$(findmnt -n -o SOURCE / 2>/dev/null) || return 0
    source=${source%%\[*}
    [[ -b $source ]] || source=$(readlink -f "$source" 2>/dev/null)
    [[ -b $source ]] || return 0
    name=$(lsblk -s -n -o NAME "$source" 2>/dev/null | tail -n 1)
    printf '%s' "$name"
}

choose_disk() {
    local root_name default_disk='' choice path type bytes size model
    local -a candidates=()

    root_name=$(root_disk_name)
    while read -r path _; do
        [[ -b $path ]] || continue
        type=$(lsblk -dn -o TYPE "$path" 2>/dev/null)
        [[ $type == disk ]] || continue
        [[ ${path##*/} != "$root_name" ]] || continue
        bytes=$(blockdev --getsize64 "$path" 2>/dev/null) || continue
        if (( bytes > 450000000000 && bytes < 520000000000 )); then
            candidates+=("$path")
        fi
    done < <(lsblk -dpno NAME,SIZE 2>/dev/null)

    if ((${#candidates[@]})); then
        default_disk=${candidates[0]}
        printf '\n自动识别的默认磁盘：%s\n' "$default_disk"
        if ((${#candidates[@]} > 1)); then
            printf '发现多个约 500GB 磁盘候选：\n'
            for path in "${candidates[@]}"; do
                printf '  %s  %s  %s\n' "$path" \
                    "$(lsblk -dn -o SIZE "$path" 2>/dev/null | xargs)" \
                    "$(lsblk -dn -o MODEL "$path" 2>/dev/null | xargs)"
            done
        fi
    else
        printf '\n没有找到符合默认容量范围（450–520 GB）的非系统磁盘。\n'
    fi

    if [[ -n $default_disk ]]; then
        read -r -p "回车使用默认磁盘；输入 m 手动指定其他磁盘 [$default_disk]: " choice
        if [[ -z $choice ]]; then
            TARGET_DISK=$default_disk
        elif [[ $choice == m || $choice == M ]]; then
            read -r -p '请输入完整磁盘设备路径（例如 /dev/sda 或 /dev/nvme1n1）: ' TARGET_DISK
        else
            TARGET_DISK=$choice
        fi
    else
        read -r -p '请输入完整磁盘设备路径（例如 /dev/sda 或 /dev/mmcblk1）: ' TARGET_DISK
    fi

    [[ -b $TARGET_DISK ]] || { fail "不是有效块设备：$TARGET_DISK"; return 1; }
    TARGET_DISK=$(readlink -f "$TARGET_DISK" 2>/dev/null || printf '%s' "$TARGET_DISK")
    type=$(lsblk -dn -o TYPE "$TARGET_DISK" 2>/dev/null)
    [[ $type == disk ]] || { fail "请选择整块磁盘，当前设备类型为：${type:-未知}"; return 1; }
    if [[ ${TARGET_DISK##*/} =~ [0-9]$ ]]; then
        TARGET_PART=${TARGET_DISK}p1
    else
        TARGET_PART=${TARGET_DISK}1
    fi

    size=$(lsblk -dn -o SIZE "$TARGET_DISK" 2>/dev/null | xargs)
    model=$(lsblk -dn -o MODEL "$TARGET_DISK" 2>/dev/null | xargs)
    printf '已选择：%s  %s  %s\n' "$TARGET_DISK" "$size" "$model"
}

confirm_destructive() {
    local confirm
    printf '⚠️ 此操作会重建 %s 的分区/文件系统并清除其原数据。\n' "$TARGET_DISK"
    read -r -p '确认继续请输入 yes：' confirm
    [[ $confirm == yes ]] || { printf '已取消。\n'; return 1; }
}

settle_devices() {
    if command -v udevadm >/dev/null 2>&1; then
        udevadm settle || return 1
    elif command -v partprobe >/dev/null 2>&1; then
        partprobe "$TARGET_DISK" || return 1
    fi
    sleep 1
}

partition_disk() {
    parted -s "$TARGET_DISK" mklabel gpt || { fail '创建 GPT 分区表失败。'; return 1; }
    parted -s -a optimal "$TARGET_DISK" mkpart primary ext4 0% 100% || { fail '创建分区失败。'; return 1; }
    settle_devices || { fail '等待内核识别新分区失败。'; return 1; }
    [[ -b $TARGET_PART ]] || { fail "找不到新分区：$TARGET_PART"; return 1; }
}

write_mount_config() {
    local filesystem_uuid=$1
    mkdir -p "$MOUNT_POINT" "$LINK_DIR" || return 1
    touch /etc/fstab || return 1
    sed -i "\\|[^#]*${MOUNT_POINT}|d" /etc/fstab || return 1
    printf 'UUID=%s %s ext4 defaults 0 2\n' "$filesystem_uuid" "$MOUNT_POINT" >> /etc/fstab
}

write_encrypted_config() {
    local partition_uuid=$1 filesystem_uuid=$2
    touch /etc/crypttab /etc/fstab || return 1
    sed -i "/$CRYPT_NAME/d" /etc/crypttab || return 1
    printf '%s UUID=%s %s luks\n' "$CRYPT_NAME" "$partition_uuid" "$KEY_FILE" >> /etc/crypttab
    write_mount_config "$filesystem_uuid"
}

restore_link() {
    local destination="$LINK_DIR/$LINK_NAME"
    mkdir -p "$MOUNT_POINT/wscms-data" "$LINK_DIR" || return 1
    if [[ -d $destination && ! -L $destination ]]; then
        rmdir "$destination" 2>/dev/null || mv "$destination" "${destination}_bak" || return 1
    fi
    rm -f "$destination" || return 1
    ln -s "$MOUNT_POINT/wscms-data" "$destination" || return 1
    [[ -L $destination ]]
}

setup_encrypted_disk() {
    local passphrase passphrase_confirm part_uuid filesystem_uuid
    choose_disk || return 1
    confirm_destructive || return 0
    read -r -s -p '请输入备用手动解锁密码：' passphrase; printf '\n'
    read -r -s -p '再次输入密码确认：' passphrase_confirm; printf '\n'
    [[ -n $passphrase && $passphrase == "$passphrase_confirm" ]] || { fail '密码为空或两次输入不一致。'; return 1; }
    install_dependencies encrypted-setup || return 1

    umount -f "$MOUNT_POINT" 2>/dev/null || true
    cryptsetup close "$CRYPT_NAME" 2>/dev/null || true
    partition_disk || return 1

    dd if=/dev/urandom of="$KEY_FILE" bs=512 count=8 status=none || { fail '生成密钥文件失败。'; return 1; }
    chmod 600 "$KEY_FILE" || return 1
    printf '%s' "$passphrase" | cryptsetup luksFormat --type luks1 --cipher aes-xts-plain64 --key-size 256 --batch-mode "$TARGET_PART" || { fail 'LUKS1 格式化失败。'; return 1; }
    printf '%s' "$passphrase" | cryptsetup luksAddKey --batch-mode "$TARGET_PART" "$KEY_FILE" || { fail '将密钥文件加入 LUKS key slot 失败。'; return 1; }
    cryptsetup open --key-file "$KEY_FILE" "$TARGET_PART" "$CRYPT_NAME" || { fail '使用密钥文件解锁失败。'; return 1; }
    [[ -b /dev/mapper/$CRYPT_NAME ]] || { fail '未找到加密映射设备。'; return 1; }

    printf '正在创建 ext4 文件系统……\n'
    if ! mkfs.ext4 -F "/dev/mapper/$CRYPT_NAME"; then
        fail 'mkfs.ext4 创建文件系统失败；停止后续配置。'
        return 1
    fi
    part_uuid=$(blkid -o value -s UUID "$TARGET_PART") || return 1
    filesystem_uuid=$(blkid -o value -s UUID "/dev/mapper/$CRYPT_NAME") || return 1
    [[ -n $part_uuid && -n $filesystem_uuid ]] || { fail '无法读取 LUKS 分区或 ext4 文件系统 UUID。'; return 1; }
    write_encrypted_config "$part_uuid" "$filesystem_uuid" || { fail '写入 crypttab/fstab 失败。'; return 1; }

    umount "$MOUNT_POINT" 2>/dev/null || true
    cryptsetup close "$CRYPT_NAME" 2>/dev/null || true
    settle_devices || return 1
    cryptsetup open --key-file "$KEY_FILE" "$TARGET_PART" "$CRYPT_NAME" || { fail '密钥文件解锁复验失败。'; return 1; }
    mount "$MOUNT_POINT" || { fail '通过 fstab 挂载复验失败。'; return 1; }
    chown -R root:root "$MOUNT_POINT" && chmod 755 "$MOUNT_POINT" || return 1
    printf 'LUKS_TEST_OK\n' > "$MOUNT_POINT/.crypt_io_test" || { fail 'ext4 写入测试失败。'; return 1; }
    [[ $(cat "$MOUNT_POINT/.crypt_io_test" 2>/dev/null) == LUKS_TEST_OK ]] || { fail 'ext4 读回测试失败。'; return 1; }
    rm -f "$MOUNT_POINT/.crypt_io_test"
    restore_link || { fail '恢复 /data/wscms-data 软链接失败。'; return 1; }
    printf '✅ 加密磁盘安装及挂载验证完成。\n'
}

restore_encrypted_disk() {
    local passphrase part_uuid filesystem_uuid
    choose_disk || return 1
    read -r -s -p '请输入该 LUKS 磁盘的手动解锁密码：' passphrase; printf '\n'
    [[ -n $passphrase ]] || { fail '密码不能为空。'; return 1; }
    install_dependencies encrypted-restore || return 1
    [[ -b $TARGET_PART ]] || { fail "找不到加密分区：$TARGET_PART"; return 1; }

    umount -f "$MOUNT_POINT" 2>/dev/null || true
    cryptsetup close "$CRYPT_NAME" 2>/dev/null || true
    printf '%s' "$passphrase" | cryptsetup open "$TARGET_PART" "$CRYPT_NAME" || { fail '解锁失败，请检查密码和分区。'; return 1; }
    [[ -b /dev/mapper/$CRYPT_NAME ]] || { fail '未找到加密映射设备。'; return 1; }

    dd if=/dev/urandom of="$KEY_FILE" bs=512 count=8 status=none || { fail '生成密钥文件失败。'; return 1; }
    chmod 600 "$KEY_FILE" || return 1
    printf '%s' "$passphrase" | cryptsetup luksAddKey --batch-mode "$TARGET_PART" "$KEY_FILE" || { fail '将密钥文件加入 LUKS key slot 失败。'; return 1; }
    part_uuid=$(blkid -o value -s UUID "$TARGET_PART") || return 1
    filesystem_uuid=$(blkid -o value -s UUID "/dev/mapper/$CRYPT_NAME") || return 1
    [[ -n $part_uuid && -n $filesystem_uuid ]] || { fail '无法读取 UUID。'; return 1; }
    write_encrypted_config "$part_uuid" "$filesystem_uuid" || { fail '写入 crypttab/fstab 失败。'; return 1; }

    cryptsetup close "$CRYPT_NAME" 2>/dev/null || true
    settle_devices || return 1
    cryptsetup open --key-file "$KEY_FILE" "$TARGET_PART" "$CRYPT_NAME" || { fail '密钥文件解锁复验失败。'; return 1; }
    mount "$MOUNT_POINT" || { fail '通过 fstab 挂载复验失败。'; return 1; }
    restore_link || { fail '恢复 /data/wscms-data 软链接失败。'; return 1; }
    printf '✅ 加密磁盘恢复及挂载验证完成。\n'
}

setup_normal_disk() {
    local filesystem_uuid
    choose_disk || return 1
    confirm_destructive || return 0
    install_dependencies normal-setup || return 1

    umount -f "$MOUNT_POINT" 2>/dev/null || true
    partition_disk || return 1
    printf '正在创建 ext4 文件系统……\n'
    if ! mkfs.ext4 -F "$TARGET_PART"; then
        fail 'mkfs.ext4 创建文件系统失败；停止后续配置。'
        return 1
    fi
    filesystem_uuid=$(blkid -o value -s UUID "$TARGET_PART") || return 1
    [[ -n $filesystem_uuid ]] || { fail '无法读取 ext4 文件系统 UUID。'; return 1; }
    write_mount_config "$filesystem_uuid" || { fail '写入 fstab 失败。'; return 1; }

    umount "$MOUNT_POINT" 2>/dev/null || true
    settle_devices || return 1
    mount "$MOUNT_POINT" || { fail '通过 fstab 挂载复验失败。'; return 1; }
    chown -R root:root "$MOUNT_POINT" && chmod 755 "$MOUNT_POINT" || return 1
    printf 'DISK_TEST_OK\n' > "$MOUNT_POINT/.disk_io_test" || { fail 'ext4 写入测试失败。'; return 1; }
    [[ $(cat "$MOUNT_POINT/.disk_io_test" 2>/dev/null) == DISK_TEST_OK ]] || { fail 'ext4 读回测试失败。'; return 1; }
    rm -f "$MOUNT_POINT/.disk_io_test"
    restore_link || { fail '恢复 /data/wscms-data 软链接失败。'; return 1; }
    printf '✅ 普通磁盘安装及挂载验证完成。\n'
}

main() {
    local choice
    (($# == 0)) || { fail '本脚本使用交互菜单，不接受操作参数。'; return 2; }
    require_root || return 1
    [[ -t 0 ]] || { fail '请在交互式终端中运行。'; return 1; }

    while true; do
        printf '\n========== 磁盘工具菜单 ==========\n'
        printf '1) 新建 LUKS1 加密磁盘\n'
        printf '2) 恢复已有 LUKS 加密磁盘\n'
        printf '3) 新建普通 ext4 磁盘\n'
        printf '0) 退出\n'
        read -r -p '请选择：' choice
        case "$choice" in
            1) setup_encrypted_disk || true ;;
            2) restore_encrypted_disk || true ;;
            3) setup_normal_disk || true ;;
            0) return 0 ;;
            *) printf '无效选项，请重试。\n' ;;
        esac
    done
}

main "$@"
