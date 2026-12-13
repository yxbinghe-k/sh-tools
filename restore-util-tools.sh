#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

WORKDIR="/tmp/restore-util.$$"
mkdir -p "$WORKDIR"
cd "$WORKDIR"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }

# List of candidate URLs (try in order)
CANDIDATES=(
  "http://archive.debian.org/debian/pool/main/u/util-linux/util-linux_2.38.1-5+deb12u1_amd64.deb"
  "http://security.debian.org/debian-security/pool/updates/main/u/util-linux/util-linux_2.38.1-5+deb12u1_amd64.deb"
  "https://snapshot.debian.org/archive/debian/20231012T032617Z/pool/main/u/util-linux/util-linux_2.38.1-5+deb12u1_amd64.deb"
)

# Binaries to extract
BINS=(usr/bin/getopt usr/bin/last usr/bin/lastb usr/bin/login usr/bin/utmpdump)

download_and_extract() {
  for url in "${CANDIDATES[@]}"; do
    log "尝试下载: $url"
    if wget -q --tries=3 --timeout=15 -O util-linux.deb "$url"; then
      log "下载成功: $url"
      mkdir -p util-extract
      dpkg-deb -x util-linux.deb util-extract
      return 0
    else
      log "下载失败: $url"
    fi
  done
  return 1
}

copy_bins_from_deb() {
  if [ ! -d util-extract ]; then
    log "未找到解包目录 util-extract"
    return 1
  fi
  local copied=0
  for b in "${BINS[@]}"; do
    if [ -f "util-extract/$b" ]; then
      dest="/${b#usr/}"   # convert usr/bin/foo -> /usr/bin/foo
      log "复制 $b -> $dest"
      cp -f "util-extract/$b" "$dest"
      chmod 755 "$dest" || true
      chown root:root "$dest" || true
      copied=$((copied+1))
    else
      log "包中未找到 $b"
    fi
  done
  return $copied
}

# Try option A: download deb & extract
if download_and_extract; then
  log "已解包，尝试复制关键二进制..."
  copy_bins_from_deb || true
  log "清理临时文件..."
  rm -f util-linux.deb
fi

# If critical binary still missing, try scp from a provided host env var SOURCE_HOST or local upload path.
# Usage: export SOURCE_HOST=user@host; export SOURCE_TARBALL_PATH=/tmp/util-linux-tools.tar.gz
if [ ! -x /usr/bin/getopt ] || [ ! -x /usr/bin/lastb ]; then
  if [ -n "${SOURCE_HOST:-}" ] && [ -n "${SOURCE_TARBALL_PATH:-}" ]; then
    log "尝试从远端主机 $SOURCE_HOST 获取工具包 ($SOURCE_TARBALL_PATH)..."
    scp -q "$SOURCE_HOST:$SOURCE_TARBALL_PATH" . || (log "scp 失败"; true)
    if [ -f "$(basename "$SOURCE_TARBALL_PATH")" ]; then
      tar xzf "$(basename "$SOURCE_TARBALL_PATH")"
      for f in getopt last lastb login utmpdump; do
        if [ -f "$f" ]; then
          cp -f "$f" "/usr/bin/$f"
          chmod 755 "/usr/bin/$f"
          chown root:root "/usr/bin/$f"
          log "已恢复 /usr/bin/$f from remote"
        fi
      done
    fi
  else
    log "未设置 SOURCE_HOST/SOURCE_TARBALL_PATH，跳过远端拷贝。"
  fi
fi

# Final checks
log "验证恢复状态..."
printf "getopt: " ; command -v getopt || echo "<missing>"
printf "lastb: " ; command -v lastb || echo "<missing>"
printf "last: " ; command -v last || echo "<missing>"
printf "login: " ; command -v login || echo "<missing>"
printf "utmpdump: " ; command -v utmpdump || echo "<missing>"

log "如果有缺失，请在另一台正常 Debian/Kali 机器上执行："
log "  mkdir -p /tmp/util-bin && cp /usr/bin/getopt /usr/bin/last /usr/bin/lastb /usr/bin/login /usr/bin/utmpdump /tmp/util-bin/"
log "  cd /tmp/util-bin && tar czf util-linux-tools.tar.gz *"
log "然后将 util-linux-tools.tar.gz 传到当前机器并设置环境变量后再次运行本脚本："
log "  export SOURCE_HOST=user@host; export SOURCE_TARBALL_PATH=/tmp/util-bin/util-linux-tools.tar.gz"
log "  bash /root/restore-util-tools.sh"

log "建议将 util-linux 锁定以防 apt 覆盖： apt-mark hold util-linux"
log "完成。"

