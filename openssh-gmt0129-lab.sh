#!/usr/bin/env bash
# Build an isolated OpenSSH baseline for a later GM/T 0129 implementation test.
# This script does NOT implement or enable GM/T 0129.

set -u
umask 077

readonly BASE_DIR=/opt/openssh-gmt0129-lab
readonly RELEASE_KEY_FINGERPRINT=7168B983815A5EEF59A4ADFD2A3F414E736060BA
readonly RELEASE_BASE=https://cdn.openbsd.org/pub/OpenBSD/OpenSSH
WORK_DIR=

cleanup() {
    if [[ -n ${WORK_DIR:-} && -d $WORK_DIR ]]; then
        rm -rf -- "$WORK_DIR"
    fi
}
trap cleanup EXIT HUP INT TERM

pause() { read -r -p '按 Enter 返回菜单…' _; }

detect_platform() {
    if [[ -r /etc/os-release ]]; then
        . /etc/os-release
        printf '发行版：%s %s\n' "${ID:-unknown}" "${VERSION_ID:-unknown}"
    else
        printf '发行版：无法识别（缺少 /etc/os-release）\n'
    fi
    printf '架构：%s\n' "$(uname -m 2>/dev/null || printf unknown)"
    if command -v apt-get >/dev/null 2>&1; then
        printf '包管理器：apt-get（支持）\n'
    else
        printf '包管理器：未检测到 apt-get（当前脚本仅支持 Debian/Ubuntu 系）\n'
    fi
    if command -v systemctl >/dev/null 2>&1; then
        printf '服务管理器：systemd 可用；本阶段不会创建或启动服务\n'
    else
        printf '服务管理器：systemd 不可用；本阶段不依赖服务管理器\n'
    fi
}

check_status() {
    printf '\n=== GM/T 0129 实验环境检查 ===\n'
    detect_platform
    printf '当前 SSH 客户端：%s\n' "$(command -v ssh 2>/dev/null || printf 未安装)"
    printf '当前 SSH 服务端：%s\n' "$(command -v sshd 2>/dev/null || printf 未安装)"
    if command -v sshd >/dev/null 2>&1; then
        sshd -V 2>&1 | head -n 1 || true
    fi
    printf '实验安装目录：%s\n' "$BASE_DIR"
    if [[ -d $BASE_DIR ]]; then
        find "$BASE_DIR" -mindepth 1 -maxdepth 1 -type d -print 2>/dev/null | sort
    else
        printf '尚无实验版本。\n'
    fi
    printf '注意：实验目录只用于隔离构建验证；尚未选定并验证 GM/T 0129 协议实现。\n'
}

install_build_dependencies() {
    if ! command -v apt-get >/dev/null 2>&1; then
        printf '当前仅支持 Debian/Ubuntu 系的 apt-get，未修改系统。\n' >&2
        return 1
    fi
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        printf '安装构建依赖需要 root 权限。请用 sudo 运行本脚本。\n' >&2
        return 1
    fi
    printf '将通过 apt 安装 OpenSSH 构建依赖：build-essential, zlib1g-dev, libssl-dev, libpam0g-dev, pkg-config, curl, gnupg。\n'
    read -r -p '确认继续？输入 yes：' answer
    [[ $answer == yes ]] || { printf '已取消，未安装依赖。\n'; return 1; }
    apt-get update && apt-get install -y build-essential zlib1g-dev libssl-dev libpam0g-dev pkg-config curl gnupg
}

verified_download() {
    local version=$1 archive="openssh-${1}.tar.gz"
    local keyfile
    if command -v curl >/dev/null 2>&1; then
        curl -fL --retry 2 -o "$WORK_DIR/$archive" "$RELEASE_BASE/portable/$archive" || return 1
        curl -fL --retry 2 -o "$WORK_DIR/$archive.asc" "$RELEASE_BASE/portable/$archive.asc" || return 1
        curl -fL --retry 2 -o "$WORK_DIR/RELEASE_KEY.asc" "https://ftp.openbsd.org/pub/OpenBSD/OpenSSH/RELEASE_KEY.asc" || return 1
    elif command -v wget >/dev/null 2>&1; then
        wget -O "$WORK_DIR/$archive" "$RELEASE_BASE/portable/$archive" || return 1
        wget -O "$WORK_DIR/$archive.asc" "$RELEASE_BASE/portable/$archive.asc" || return 1
        wget -O "$WORK_DIR/RELEASE_KEY.asc" "https://ftp.openbsd.org/pub/OpenBSD/OpenSSH/RELEASE_KEY.asc" || return 1
    else
        printf '需要 curl 或 wget 下载源代码。\n' >&2
        return 1
    fi

    keyfile="$WORK_DIR/RELEASE_KEY.asc"
    mkdir -m 700 "$WORK_DIR/gnupg"
    if ! GNUPGHOME="$WORK_DIR/gnupg" gpg --batch --import "$keyfile" >/dev/null 2>&1; then
        printf '导入 OpenSSH 发布密钥失败。\n' >&2
        return 1
    fi
    local fingerprints
    fingerprints=$(GNUPGHOME="$WORK_DIR/gnupg" gpg --batch --with-colons --fingerprint 2>/dev/null | awk -F: '$1 == "fpr" {print toupper($10)}')
    if ! printf '%s\n' "$fingerprints" | grep -Fqx "$RELEASE_KEY_FINGERPRINT"; then
        printf '发布密钥指纹不匹配，拒绝构建。\n' >&2
        return 1
    fi
    if ! GNUPGHOME="$WORK_DIR/gnupg" gpg --batch --verify "$WORK_DIR/$archive.asc" "$WORK_DIR/$archive"; then
        printf '源代码签名校验失败，拒绝构建。\n' >&2
        return 1
    fi
    tar -tzf "$WORK_DIR/$archive" >/dev/null || return 1
    printf '%s\n' "$WORK_DIR/$archive"
}

build_baseline() {
    local version target archive source_dir
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        printf '写入独立安装目录需要 root 权限。请用 sudo 运行本脚本。\n' >&2
        return 1
    fi
    if ! command -v apt-get >/dev/null 2>&1; then
        printf '当前仅支持 Debian/Ubuntu 系。\n' >&2
        return 1
    fi
    for dependency in make gcc tar gpg awk grep; do
        command -v "$dependency" >/dev/null 2>&1 || { printf '缺少命令：%s。\n' "$dependency"; return 1; }
    done
    command -v pkg-config >/dev/null 2>&1 || { printf '缺少 pkg-config；先从菜单安装依赖。\n'; return 1; }
    if ! pkg-config --exists openssl zlib; then
        printf '未检测到 OpenSSL/zlib 开发文件；先从菜单安装依赖。\n'
        return 1
    fi

    read -r -p '输入 OpenSSH portable 版本号（示例：9.9p2）：' version
    if [[ ! $version =~ ^[0-9]+\.[0-9]+p[0-9]+$ ]]; then
        printf '版本格式无效。\n' >&2
        return 1
    fi
    target="$BASE_DIR/openssh-$version"
    if [[ -e $target ]]; then
        printf '目标已存在，为保护现有实验文件而停止：%s\n' "$target" >&2
        return 1
    fi
    printf '\n即将下载、验证签名并构建上游 OpenSSH %s。\n' "$version"
    printf '仅安装到 %s；不覆盖 /usr/bin/ssh、/usr/sbin/sshd，不改配置、防火墙或服务。\n' "$target"
    printf '此步骤只建立上游 OpenSSH 基线，不包含 GM/T 0129。\n'
    read -r -p '确认继续？输入 yes：' answer
    [[ $answer == yes ]] || { printf '已取消。\n'; return 1; }

    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/openssh-gmt0129-lab.XXXXXX") || return 1
    archive=$(verified_download "$version") || return 1
    tar -xzf "$archive" -C "$WORK_DIR" || return 1
    source_dir="$WORK_DIR/openssh-$version"
    mkdir -p "$target/empty"
    if ! (cd "$source_dir" && ./configure --prefix="$target" --sysconfdir="$target/etc" --with-pam --with-privsep-path="$target/empty" && make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf 1)" && make install); then
        rm -rf -- "$target"
        printf '构建或安装失败；已清理本次目标目录。\n' >&2
        return 1
    fi
    if [[ ! -x $target/bin/ssh || ! -x $target/sbin/sshd ]]; then
        rm -rf -- "$target"
        printf '构建产物检查失败；已清理本次目标目录。\n' >&2
        return 1
    fi
    printf '\n构建成功：%s\n' "$target"
    "$target/bin/ssh" -V 2>&1 || true
    printf '下一步应先核实 GM/T 0129 实现来源，再建立独立测试服务和匹配客户端。\n'
}

main_menu() {
    while true; do
        printf '\n=== GM/T 0129 SSH 实验脚本（阶段 1：隔离构建基线）===\n'
        printf '1) 检查系统和实验安装状态\n'
        printf '2) 安装构建依赖（Debian/Ubuntu）\n'
        printf '3) 下载校验并隔离构建上游 OpenSSH 基线\n'
        printf '0) 退出\n'
        read -r -p '请选择：' choice
        case $choice in
            1) check_status; pause ;;
            2) install_build_dependencies; pause ;;
            3) build_baseline; pause ;;
            0) return 0 ;;
            *) printf '无效选项。\n' ;;
        esac
    done
}

main_menu
