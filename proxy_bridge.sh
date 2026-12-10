#!/usr/bin/env bash
# Configure Privoxy as an HTTP bridge to the local SOCKS5 proxy.
set -Eeuo pipefail

SOCKS_HOST="127.0.0.1"
SOCKS_PORT="10808"
HTTP_PORT="2080"
PROBE="https://www.debian.org/"
PRIVOXY_CFG="/etc/privoxy/config"
BACKUP_ROOT="/var/backups/proxy-bridge"

log(){ printf '%s\n' "$*"; }
die(){ printf '❌ %s\n' "$*" >&2; exit 1; }

(( $# == 0 )) || die "不接受命令行参数；请直接运行并在菜单中选择。"
[[ ${EUID} -eq 0 ]] || die "请使用 sudo/root 运行。"
[[ -t 0 ]] || die "需要交互终端确认；请在终端中运行。"
command -v systemctl >/dev/null 2>&1 || die "找不到 systemctl。"

check_bridge() {
  [[ -f "$PRIVOXY_CFG" ]] || return 1
  grep -Fqx "listen-address 127.0.0.1:$HTTP_PORT" "$PRIVOXY_CFG" || return 1
  grep -Fqx "forward-socks5t / $SOCKS_HOST:$SOCKS_PORT ." "$PRIVOXY_CFG" || return 1
  systemctl is-active --quiet privoxy || return 1
  command -v ss >/dev/null 2>&1 && ss -ltnH | grep -Eq "127\\.0\\.0\\.1:${HTTP_PORT}([[:space:]]|$)" || return 1
  command -v curl >/dev/null 2>&1 && curl --silent --show-error --head --fail --connect-timeout 3 --max-time 12 \
    --proxy "http://127.0.0.1:$HTTP_PORT" "$PROBE" >/dev/null 2>&1
}

printf '%s\n' "Privoxy 代理桥接管理：" "  1) 配置或修复代理桥接" "  2) 检查配置、服务、监听和外网连通性" "  0) 退出"
read -r -p '请选择 [0-2]：' action
case "$action" in
  1) ;;
  2)
    if check_bridge; then
      log "✅ 配置、服务、监听端口和代理连通性均正常。"
      exit 0
    fi
    printf '检测到代理桥接状态异常。\n'
    read -r -p '是否按标准配置自愈？[y/N] ' repair
    [[ "$repair" =~ ^[yY]$ ]] || die "未修改系统；可稍后重新运行检查。"
    ;;
  0|'') log "已退出。"; exit 0 ;;
  *) die "无效选择。" ;;
esac

printf '%s\n' \
  "将执行以下操作：" \
  "  • 备份并更新 Privoxy、代理环境变量和 wget 配置" \
  "  • 安装或重启 Privoxy，并设置 SOCKS5 上游为 ${SOCKS_HOST}:${SOCKS_PORT}" \
  "  • 停止、禁用并屏蔽 smart-proxy 相关服务/定时器" \
  "  • 备份后移除已知的旧代理启动脚本" \
  "配置失败时会恢复配置文件；备份保存在 ${BACKUP_ROOT}。"
read -r -p '确认继续？[y/N] ' answer
[[ "$answer" =~ ^[yY]$ ]] || die "用户取消，未执行更改。"

stamp="$(date +%Y%m%d-%H%M%S)-$$"
BACKUP_DIR="${BACKUP_ROOT}/${stamp}"
mkdir -p -- "$BACKUP_DIR/files"
chmod 700 "$BACKUP_ROOT" "$BACKUP_DIR" "$BACKUP_DIR/files"
BACKUP_TARGETS=()
BACKUP_COPIES=()
BACKUP_PRESENT=()
CONFIGS_CHANGED=0

backup_file(){
  local target="$1" index copy
  for existing in "${BACKUP_TARGETS[@]}"; do [[ "$existing" != "$target" ]] || return 0; done
  index=${#BACKUP_TARGETS[@]}
  copy="$BACKUP_DIR/files/$index"
  BACKUP_TARGETS+=("$target")
  BACKUP_COPIES+=("$copy")
  if [[ -e "$target" || -L "$target" ]]; then
    cp -a -- "$target" "$copy"
    BACKUP_PRESENT+=(1)
  else
    BACKUP_PRESENT+=(0)
  fi
}

restore_configs(){
  local i target
  for ((i=${#BACKUP_TARGETS[@]}-1; i>=0; i--)); do
    target="${BACKUP_TARGETS[i]}"
    if [[ "${BACKUP_PRESENT[i]}" == 1 ]]; then
      mkdir -p -- "$(dirname -- "$target")"
      cp -a -- "${BACKUP_COPIES[i]}" "$target"
    else
      rm -f -- "$target"
    fi
  done
}

on_exit(){
  local rc=$?
  trap - EXIT
  if [[ $rc -ne 0 && "$CONFIGS_CHANGED" == 1 ]]; then
    printf '⚠️ 配置步骤失败，正在从备份恢复文件……\n' >&2
    restore_configs || printf '❌ 自动恢复失败，备份位于 %s\n' "$BACKUP_DIR" >&2
    systemctl restart privoxy >/dev/null 2>&1 || true
  fi
  if [[ $rc -ne 0 ]]; then
    printf '❌ 脚本失败（状态 %s）。原始备份：%s\n' "$rc" "$BACKUP_DIR" >&2
  fi
  exit "$rc"
}
trap on_exit EXIT

CONFIG_FILES=(
  "$PRIVOXY_CFG" /etc/environment /etc/wgetrc /etc/profile.d/proxy.sh
  /etc/profile.d/smart-proxy.sh /etc/profile.d/proxy_on.sh /etc/profile.d/proxy_off.sh
  /usr/local/bin/proxy
  /etc/zsh/zshenv /etc/zsh/zshrc /etc/zsh/zprofile /etc/zsh/zlogin
  /root/.zshenv /root/.zshrc /root/.zprofile /root/.zlogin
  /etc/profile /etc/bash.bashrc /root/.bashrc /root/.profile
)
for file in "${CONFIG_FILES[@]}"; do backup_file "$file"; done

if ! command -v privoxy >/dev/null 2>&1; then
  command -v apt-get >/dev/null 2>&1 || die "未安装 Privoxy，且找不到 apt-get。"
  log "安装 Privoxy（会沿用当前终端的代理环境变量）……"
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y privoxy
fi

command -v privoxy >/dev/null 2>&1 || die "Privoxy 安装后仍不可用。"
command -v ss >/dev/null 2>&1 || die "找不到 ss，无法验证监听端口。"
command -v curl >/dev/null 2>&1 || die "找不到 curl，无法验证代理连通性。"

CONFIGS_CHANGED=1
mkdir -p -- "$(dirname -- "$PRIVOXY_CFG")" /etc/profile.d
cat > "$PRIVOXY_CFG" <<EOF
listen-address 127.0.0.1:$HTTP_PORT
forward-socks5t / $SOCKS_HOST:$SOCKS_PORT .
toggle 1
EOF

# Remove prior managed blocks before appending, so repeated runs remain idempotent.
profile_file=/etc/profile.d/proxy.sh
touch "$profile_file"
sed -i '/^# BEGIN proxy_bridge managed proxy$/,/^# END proxy_bridge managed proxy$/d' "$profile_file"
cat >> "$profile_file" <<EOF
# BEGIN proxy_bridge managed proxy
export http_proxy=http://127.0.0.1:$HTTP_PORT
export https_proxy=http://127.0.0.1:$HTTP_PORT
export HTTP_PROXY=http://127.0.0.1:$HTTP_PORT
export HTTPS_PROXY=http://127.0.0.1:$HTTP_PORT
unset all_proxy ALL_PROXY
# END proxy_bridge managed proxy
EOF
chmod 644 "$profile_file"

# Remove old assignments from known startup files; originals are in BACKUP_DIR.
for file in /etc/environment /etc/zsh/zshenv /etc/zsh/zshrc /etc/zsh/zprofile /etc/zsh/zlogin \
            /root/.zshenv /root/.zshrc /root/.zprofile /root/.zlogin \
            /etc/profile /etc/bash.bashrc /root/.bashrc /root/.profile; do
  if [[ -f "$file" ]]; then sed -i '/_proxy=/Id' "$file"; fi
done

# Disable known legacy writers only after backing them up.
for file in /etc/profile.d/smart-proxy.sh /etc/profile.d/proxy_on.sh \
            /etc/profile.d/proxy_off.sh /usr/local/bin/proxy; do
  [[ ! -e "$file" && ! -L "$file" ]] || rm -f -- "$file"
done

# wget reads /etc/wgetrc on Debian/Kali; wgetrc.d is not a portable drop-in path.
wgetrc=/etc/wgetrc
touch "$wgetrc"
sed -i '/^# BEGIN proxy_bridge managed proxy$/,/^# END proxy_bridge managed proxy$/d' "$wgetrc"
cat >> "$wgetrc" <<EOF
# BEGIN proxy_bridge managed proxy
use_proxy = on
http_proxy = http://127.0.0.1:$HTTP_PORT
https_proxy = http://127.0.0.1:$HTTP_PORT
# END proxy_bridge managed proxy
EOF

log "重启 Privoxy 并检查本地监听……"
systemctl enable privoxy
systemctl restart privoxy
sleep 1
ss -ltnH | grep -Eq "127\\.0\\.0\\.1:${HTTP_PORT}([[:space:]]|$)" || die "Privoxy 未监听 127.0.0.1:$HTTP_PORT。"

log "通过 SOCKS5 上游进行 HTTP 代理连通性检查……"
curl --silent --show-error --head --fail --connect-timeout 3 --max-time 12 \
  --proxy "http://127.0.0.1:$HTTP_PORT" "$PROBE" >/dev/null || die "代理连通性检查失败。"

log "停用并屏蔽 smart-proxy 相关服务/定时器……"
systemctl stop smart-proxy.service smart-proxy-sync.service smart-proxy-sync.timer 2>/dev/null || true
systemctl disable smart-proxy.service smart-proxy-sync.service smart-proxy-sync.timer 2>/dev/null || true
systemctl mask smart-proxy.service smart-proxy-sync.service smart-proxy-sync.timer 2>/dev/null || true

log "可能残留代理配置的文件路径（仅列路径，不显示内容）："
grep -RIlE '(http|https|all)_proxy|socks5://|proxy on|proxy off' /etc /root 2>/dev/null | head -n 50 || true
CONFIGS_CHANGED=0
trap - EXIT

log "✅ 完成。新终端会加载 HTTP 代理 http://127.0.0.1:$HTTP_PORT。"
log "当前终端若需立即生效，请执行：source /etc/profile.d/proxy.sh"
log "配置备份：$BACKUP_DIR"
