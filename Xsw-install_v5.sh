#!/usr/bin/env bash
set -euo pipefail

# =========================================================
# Unified Stack - Advanced v5
# Systemd / Docker + ACME + Nginx Stream SNI + Multi-Inbounds
# Author: your-team
# =========================================================

# ---------- Color ----------
RED="\033[31m"; GREEN="\033[32m"; YELLOW="\033[33m"; CYAN="\033[36m"; PLAIN="\033[0m"
red(){ echo -e "${RED}$*${PLAIN}"; }
green(){ echo -e "${GREEN}$*${PLAIN}"; }
yellow(){ echo -e "${YELLOW}$*${PLAIN}"; }
cyan(){ echo -e "${CYAN}$*${PLAIN}"; }

# ---------- Paths ----------
BASE_DIR="${UNIFIED_STACK_BASE_DIR:-/opt/unified-stack}"
CONF_DIR="${BASE_DIR}/conf"
RUNTIME_DIR="${BASE_DIR}/run"
LOG_DIR="${BASE_DIR}/logs"
NGX_ETC_DIR="${UNIFIED_STACK_NGINX_ETC_DIR:-/etc/nginx}"
NGX_STREAM_CONF="${NGX_ETC_DIR}/stream.d/unified_stream.conf"
NGX_HTTPD_DIR="${NGX_ETC_DIR}/conf.d"
STACK_ENV="${CONF_DIR}/stack.env"

# Cert unify to /root/.acme (per your requirement)
CERT_DIR="${UNIFIED_STACK_CERT_DIR:-/root/.acme}"
CERT_FULLCHAIN="${CERT_DIR}/cert.crt"
CERT_KEY="${CERT_DIR}/private.key"

# ---------- Default Ports (will be scanned and adjusted) ----------
WP_HTTPS_UPSTREAM="127.0.0.1:2096"   # <- YOU asked to use 2096 instead of 8443
XRAY_VLESS_SOCK="127.0.0.1:10003"
XRAY_REALITY_SOCK="127.0.0.1:10004"
XRAY_WS_SOCK="127.0.0.1:10005"
XRAY_GRPC_SOCK="127.0.0.1:10006"
TROJAN_TLS_SOCK="127.0.0.1:10007"
TROJAN_WS_SOCK="127.0.0.1:10008"
TROJAN_GRPC_SOCK="127.0.0.1:10009"
SING_FRONT_SOCK="127.0.0.1:11000"
HY2_PORT="4000"      # UDP
TUIC_PORT="3000"     # UDP
REALITY_ALT_PORT="2000"  # TCP optional
XRAY_CONFIG="${UNIFIED_STACK_XRAY_CONFIG:-/etc/xray/config.json}"
SING_CONFIG="${UNIFIED_STACK_SING_CONFIG:-/etc/sing-box/config.json}"
MANIFEST_FILE="${CONF_DIR}/config.sha256"
SYSTEMD_RUNTIME_DIR="${UNIFIED_STACK_SYSTEMD_RUNTIME_DIR:-/run/systemd/system}"

# ---------- Program detection ----------
OS=""
PKG_MANAGER=""
NGX_SVC="nginx"
BACKUP_DIR=""
PHP_FPM_SERVICE=""
PHP_FPM_SOCKET=""
FASTCGI_INCLUDE=""
FASTCGI_EXTRA=""

confirm(){
  local answer
  read -rp "$1 [y/N]: " answer
  [[ "$answer" =~ ^[Yy]$ ]]
}

require_root(){
  [[ $EUID -eq 0 ]] || { red "该操作需要 root 权限，请使用 sudo 运行。"; return 1; }
}

require_systemd(){
  command -v systemctl >/dev/null 2>&1 && [[ -d "$SYSTEMD_RUNTIME_DIR" ]] || {
    red "当前未检测到正在运行的 systemd。此版本的系统服务后端需要 systemd；不会尝试改用不兼容的服务命令。"
    return 1
  }
}

need_cmd(){
  local cmd="$1" pkg="$1"
  command -v "$cmd" >/dev/null 2>&1 && return 0
  case "$cmd" in
    php-fpm) pkg=php-fpm ;;
    mysql) pkg=mariadb-client ;;
    ss) pkg=iproute2 ;;
    uuidgen) pkg=uuid-runtime ;;
    *) pkg="$cmd" ;;
  esac
  yellow "缺少依赖：$cmd"
  confirm "是否安装依赖包 $pkg？" || return 1
  pkg_install "$pkg"
  command -v "$cmd" >/dev/null 2>&1
}

detect_os(){
  local pretty id_like
  pretty="$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release 2>/dev/null | head -n1 | tr -d '"')"
  id_like="$(sed -n 's/^ID_LIKE=//p' /etc/os-release 2>/dev/null | tr -d '"')"
  if command -v apt-get >/dev/null 2>&1; then OS=debian; PKG_MANAGER=apt-get
  elif command -v dnf >/dev/null 2>&1; then OS=rpm; PKG_MANAGER=dnf
  elif command -v yum >/dev/null 2>&1; then OS=rpm; PKG_MANAGER=yum
  elif command -v zypper >/dev/null 2>&1; then OS=suse; PKG_MANAGER=zypper
  else
    red "未找到受支持的包管理器（apt-get/dnf/yum/zypper）；检测到系统：${pretty:-unknown} ${id_like}"
    return 1
  fi
  cyan "系统检测：${pretty:-unknown}；包管理器：${PKG_MANAGER}；服务后端：systemd（部署时复核）"
}

pkg_update(){
  case "$PKG_MANAGER" in
    apt-get) apt-get update ;;
    dnf) dnf makecache ;;
    yum) yum makecache ;;
    zypper) zypper refresh ;;
    *) red "不支持的软件包管理器：${PKG_MANAGER}"; return 1 ;;
  esac
}

pkg_install(){
  local -a packages=("$@")
  if [[ "$OS" == rpm ]]; then
    local i
    for ((i=0; i<${#packages[@]}; i++)); do
      case "${packages[$i]}" in
        php-mysql) packages[$i]=php-mysqlnd ;;
        docker.io) packages[$i]=docker ;;
        uuid-runtime) packages[$i]=util-linux ;;
      esac
    done
  elif [[ "$OS" == suse ]]; then
    local i
    for ((i=0; i<${#packages[@]}; i++)); do
      case "${packages[$i]}" in
        php-mysql) packages[$i]=php8-mysql ;;
        docker.io) packages[$i]=docker ;;
        uuid-runtime) packages[$i]=util-linux ;;
      esac
    done
  fi
  case "$PKG_MANAGER" in
    apt-get) DEBIAN_FRONTEND=noninteractive apt-get install -y -- "${packages[@]}" ;;
    dnf) dnf install -y -- "${packages[@]}" ;;
    yum) yum install -y -- "${packages[@]}" ;;
    zypper) zypper --non-interactive install -- "${packages[@]}" ;;
    *) red "没有可用包安装后端。"; return 1 ;;
  esac
}

ensure_dirs(){
  mkdir -p "${CONF_DIR}" "${RUNTIME_DIR}" "${LOG_DIR}" "${NGX_ETC_DIR}/stream.d" "${NGX_HTTPD_DIR}"
  chmod 700 "$CONF_DIR" "$RUNTIME_DIR" "$LOG_DIR" 2>/dev/null || true
}

# ---------- Port scan & choose ----------
port_busy(){
  local port="$1" proto="${2:-tcp}"
  [[ "$port" =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || return 2
  if command -v ss >/dev/null 2>&1; then
    local filter="-t"
    [[ "$proto" == udp ]] && filter="-u"
    ss -H -l "${filter}"n 2>/dev/null | awk -v p=":${port}" '$4 ~ (p "$" ) || $4 ~ ("\\]" p "$" ) {found=1} END {exit !found}'
  elif command -v lsof >/dev/null 2>&1; then
    if [[ "$proto" == tcp ]]; then
      lsof -nP -iTCP:"$port" -sTCP:LISTEN 2>/dev/null | grep -q .
    else
      lsof -nP -iUDP:"$port" 2>/dev/null | grep -q .
    fi
  else
    red "缺少 ss/lsof，无法安全判断端口占用。"
    return 2
  fi
}
is_port_busy(){ port_busy "$1" tcp; }
next_free_port(){
  # $1: start, $2: proto tcp|udp
  local p="$1" proto="${2:-tcp}" try=0 busy_rc
  [[ "$p" =~ ^[0-9]+$ ]] && ((p >= 1 && p <= 65535)) || return 1
  while true; do
    if port_busy "$p" "$proto"; then busy_rc=0; else busy_rc=$?; fi
    (( busy_rc == 1 )) && { echo "$p"; return 0; }
    (( busy_rc == 2 )) && return 1
    p=$((p+1)); try=$((try+1))
    ((try <= 200 && p <= 65535)) || return 1
  done
}

ensure_port_tools(){
  if ! command -v ss >/dev/null 2>&1 && ! command -v lsof >/dev/null 2>&1; then
    need_cmd ss || return 1
  fi
}

auto_pick_ports(){
  # Only adjust when busy
  ensure_port_tools || return 1
  local wp=${WP_HTTPS_UPSTREAM##*:}
  if is_port_busy "$wp"; then
    local newp; newp=$(next_free_port "$wp" tcp)
    WP_HTTPS_UPSTREAM="127.0.0.1:${newp}"
    yellow "WP_HTTPS_UPSTREAM 端口占用，自动调整为 ${WP_HTTPS_UPSTREAM}"
  fi

  for var in XRAY_VLESS_SOCK XRAY_REALITY_SOCK XRAY_WS_SOCK XRAY_GRPC_SOCK TROJAN_TLS_SOCK TROJAN_WS_SOCK TROJAN_GRPC_SOCK SING_FRONT_SOCK; do
    local hostport="${!var}"
    local port="${hostport##*:}"
    if is_port_busy "$port"; then
      local newp; newp=$(next_free_port "$port" tcp)
      printf -v "$var" '%s' "127.0.0.1:${newp}"
      yellow "$var 端口占用，自动调整为 ${!var}"
    fi
  done

  # UDP ports
  if port_busy "$HY2_PORT" udp; then
    local np; np=$(next_free_port "${HY2_PORT}" udp); HY2_PORT="$np"; yellow "HY2_PORT 调整为 ${HY2_PORT}"
  fi
  if port_busy "$TUIC_PORT" udp; then
    local np; np=$(next_free_port "${TUIC_PORT}" udp); TUIC_PORT="$np"; yellow "TUIC_PORT 调整为 ${TUIC_PORT}"
  fi
  if is_port_busy "${REALITY_ALT_PORT}"; then
    local np; np=$(next_free_port "${REALITY_ALT_PORT}" tcp); REALITY_ALT_PORT="$np"; yellow "REALITY_ALT_PORT 调整为 ${REALITY_ALT_PORT}"
  fi
}

# ---------- Save ENV ----------
save_env(){
  local key value quoted
  umask 077
  {
    echo '# Unified Stack saved configuration. Shell-escaped values; permissions should remain 600.'
    echo '# Domains (SNI)'
    for key in STACK_TLS_MODE DEPLOY_MODE DEPLOYED_COMPONENTS CERT_DIR CERT_FULLCHAIN CERT_KEY PHP_FPM_SERVICE \
      WP_DOMAIN XRAY_VLESS_DOMAIN XRAY_REALITY_DOMAIN XRAY_WS_DOMAIN XRAY_GRPC_DOMAIN \
      TROJAN_DOMAIN TROJAN_WS_DOMAIN TROJAN_GRPC_DOMAIN SING_DOMAIN \
      WP_HTTPS_UPSTREAM XRAY_VLESS_SOCK XRAY_REALITY_SOCK XRAY_WS_SOCK XRAY_GRPC_SOCK \
      TROJAN_TLS_SOCK TROJAN_WS_SOCK TROJAN_GRPC_SOCK SING_FRONT_SOCK \
      HY2_PORT TUIC_PORT REALITY_ALT_PORT WP_DB_NAME WP_DB_USER WP_DB_PASS \
      CF_API_KEY CF_API_TOKEN CF_EMAIL; do
      value="${!key:-}"
      printf -v quoted '%q' "$value"
      printf '%s=%s\n' "$key" "$quoted"
    done
  } > "${STACK_ENV}"
  chmod 600 "${STACK_ENV}"
  chmod 700 "$CONF_DIR" 2>/dev/null || true
  green "配置已保存到 ${STACK_ENV}"
}

load_env_if_exists(){
  [[ -f "${STACK_ENV}" && ! -L "${STACK_ENV}" ]] || { yellow "保存的配置不是普通文件；拒绝读取。"; return 1; }
  local metadata owner mode
  metadata="$(stat -c '%u %a' -- "${STACK_ENV}" 2>/dev/null)" || { yellow "无法验证保存配置的权限；拒绝读取。"; return 1; }
  read -r owner mode <<< "$metadata"
  [[ "$owner" == 0 && "$mode" == 600 ]] || { yellow "保存配置必须由 root 所有且权限为 600；拒绝读取。"; return 1; }
  source "${STACK_ENV}"
}

# ---------- ACME Manager (integrated) ----------
acme_install_prereq(){
  require_root && require_systemd || return 1
  pkg_update
  if [[ "$OS" == rpm || "$OS" == suse ]]; then
    pkg_install curl wget socat openssl lsof cronie
    systemctl enable --now crond
  else
    pkg_install curl wget socat openssl lsof cron
    systemctl enable --now cron
  fi
}

acme_install(){
  require_root || return 1
  confirm "安装/升级 acme.sh 会下载并运行上游安装脚本，继续？" || return 0
  ensure_dirs
  acme_install_prereq
  if ! command -v ~/.acme.sh/acme.sh >/dev/null 2>&1; then
    local email
    read -rp "请输入 ACME 注册邮箱（直接回车将随机生成）: " email
    if [[ -z "${email}" ]]; then
      email="$(date +%s%N | md5sum | cut -c1-12)@gmail.com"
      yellow "未填邮箱，自动使用：${email}"
    fi
    curl https://get.acme.sh | sh -s email="${email}"
    source ~/.bashrc || true
    ~/.acme.sh/acme.sh --upgrade --auto-upgrade
  fi
  green "acme.sh 已安装/就绪。"
}

acme_set_provider(){
  confirm "切换 acme.sh 默认证书颁发机构？" || return 0
  echo -e "选择证书颁发机构：\n 1) Let’s Encrypt(默认)\n 2) BuyPass\n 3) ZeroSSL"
  read -rp "选择 [1-3]： " p
  case "${p:-1}" in
    2) ~/.acme.sh/acme.sh --set-default-ca --server buypass ;;
    3) ~/.acme.sh/acme.sh --set-default-ca --server zerossl ;;
    *) ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt ;;
  esac
}

acme_issue_http(){
  # 80模式：需先放行 80 / 停止临时占用
  require_root && require_systemd || return 1
  need_cmd lsof || return 1
  confirm "将通过 HTTP-01 签发证书；若 Nginx 占用 80 端口，会暂时停止并随后恢复。继续？" || return 0
  read -rp "请输入要签发证书的域名（主域，例：example.com）: " WP_DOMAIN
  [[ "$WP_DOMAIN" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || { red "域名格式无效。"; return 1; }
  local nginx_was_active=0
  systemctl is-active --quiet nginx && nginx_was_active=1 || true
  if lsof -iTCP:80 -sTCP:LISTEN -P -n | grep -q .; then
    yellow "80 端口被占用，将尝试临时停止 Nginx后申请证书..."
    if systemctl is-active --quiet nginx; then
      systemctl stop nginx || { red "Nginx 停止失败，取消证书申请。"; return 1; }
    else
      yellow "80 端口由其他进程占用；不会停止该进程，HTTP-01 申请取消。"
      return 1
    fi
  fi
  if ~/.acme.sh/acme.sh --issue -d "$WP_DOMAIN" --standalone -k ec-256; then
    if ! install_cert_to_std_paths; then
      red "证书安装步骤失败。"
      (( nginx_was_active )) && systemctl start nginx || true
      return 1
    fi
  else
    red "HTTP-01 签发失败；没有安装证书。"
    (( nginx_was_active )) && systemctl start nginx || true
    return 1
  fi
  (( nginx_was_active )) && systemctl start nginx || true
}

acme_issue_cf(){
  require_root || return 1
  confirm "将向 Cloudflare 提交 DNS-01 请求并把凭据以 600 权限保存到 ${STACK_ENV}，继续？" || return 0
  ensure_dirs
  echo "Cloudflare 模式：支持 Global API Key 或 API Token（优先用 Token）。将保存到 ${STACK_ENV}。"
  read -rp "Cloudflare Email: " CF_EMAIL
  read -rp "Cloudflare Global API Key（可空）: " CF_API_KEY
  read -rp "Cloudflare API Token（可空）: " CF_API_TOKEN
  read -rp "请输入要签发证书的域名（主域，例：example.com）: " WP_DOMAIN
  [[ "$WP_DOMAIN" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || { red "域名格式无效。"; return 1; }

  if [[ -n "${CF_API_TOKEN:-}" ]]; then
    export CF_Token="${CF_API_TOKEN}"
    ~/.acme.sh/acme.sh --issue --dns dns_cf -d "${WP_DOMAIN}" -d "*.${WP_DOMAIN}" -k ec-256
  else
    export CF_Key="${CF_API_KEY}"; export CF_Email="${CF_EMAIL}"
    ~/.acme.sh/acme.sh --issue --dns dns_cf -d "${WP_DOMAIN}" -d "*.${WP_DOMAIN}" -k ec-256
  fi
  install_cert_to_std_paths
  save_env
}

install_cert_to_std_paths(){
  mkdir -p "${CERT_DIR}"
  ~/.acme.sh/acme.sh --install-cert -d "${WP_DOMAIN}" \
    --key-file "${CERT_KEY}" --fullchain-file "${CERT_FULLCHAIN}" --ecc
  printf '%s\n' '0 0 * * * root /root/.acme.sh/acme.sh --cron -f >/dev/null 2>&1' >/etc/cron.d/unified-acme.tmp
  chmod 644 /etc/cron.d/unified-acme.tmp
  mv /etc/cron.d/unified-acme.tmp /etc/cron.d/unified-acme
  green "证书已安装到：\n - ${CERT_FULLCHAIN}\n - ${CERT_KEY}"
}

acme_view(){
  [[ -x "$HOME/.acme.sh/acme.sh" ]] || { yellow "当前用户尚未安装 acme.sh。"; return 0; }
  "$HOME/.acme.sh/acme.sh" --list
}

acme_renew_now(){
  confirm "现在运行 acme.sh 续期检查？可能会向 CA 发起请求。" || return 0
  [[ -x "$HOME/.acme.sh/acme.sh" ]] || { red "当前用户尚未安装 acme.sh。"; return 1; }
  "$HOME/.acme.sh/acme.sh" --cron -f
  green "已触发手动续期。"
}

# ---------- 443 Mode ----------
choose_443_mode(){
  cat <<'EOF'

请选择 443 端口复用模式：
--------------------------------------------------
1) Nginx Stream SNI 分流 （默认 / 推荐）
   └─ 按域名分流，代理与 WordPress 共用443但独立子域，
      WordPress 使用主域名，不受影响。

2) Sing-box ShadowTLS SNI 分流
   └─ 由 Sing-box 接管443，按SNI分流，
      WordPress 流量自动回落至 Nginx 提供网页。

3) Nginx HTTP 反向代理模式
   └─ 使用 Nginx HTTP 路径或子域分流，
      WordPress 根目录 / 与代理路径如 /xray/ /sing/ 共存。
--------------------------------------------------
EOF
  read -rp "请选择模式 [1-3]（直接回车=1）: " mode
  case "${mode:-1}" in
    2) STACK_TLS_MODE="shadowtls_sni" ;;
    3) STACK_TLS_MODE="http_reverse" ;;
    *) STACK_TLS_MODE="stream_sni" ;;
  esac
  green "443 模式：${STACK_TLS_MODE}"
}

# ---------- Deploy mode ----------
choose_deploy_mode(){
  echo -e "选择部署后端：\n 1) Systemd 服务（默认）\n 2) 混合模式：systemd 服务 + Docker Compose（仅 TUIC/Hysteria2 使用容器）"
  read -rp "请选择 [1-2]（回车=1）: " m
  case "${m:-1}" in
    2) DEPLOY_MODE="docker" ;;
    *) DEPLOY_MODE="systemd" ;;
  esac
  green "部署模式：${DEPLOY_MODE}"
}

# ---------- Domains input ----------
input_domains(){
  read -rp "请输入 WordPress 主域（例如 example.com）: " WP_DOMAIN
  read -rp "VLESS Vision 子域（默认 v.${WP_DOMAIN}）: " XRAY_VLESS_DOMAIN
  XRAY_VLESS_DOMAIN="${XRAY_VLESS_DOMAIN:-v.${WP_DOMAIN}}"
  read -rp "VLESS Reality 子域（默认 r.${WP_DOMAIN}）: " XRAY_REALITY_DOMAIN
  XRAY_REALITY_DOMAIN="${XRAY_REALITY_DOMAIN:-r.${WP_DOMAIN}}"
  read -rp "VLESS WS 子域（默认 ws.${WP_DOMAIN}）: " XRAY_WS_DOMAIN
  XRAY_WS_DOMAIN="${XRAY_WS_DOMAIN:-ws.${WP_DOMAIN}}"
  read -rp "VLESS gRPC 子域（默认 grpc.${WP_DOMAIN}）: " XRAY_GRPC_DOMAIN
  XRAY_GRPC_DOMAIN="${XRAY_GRPC_DOMAIN:-grpc.${WP_DOMAIN}}"
  read -rp "Trojan TLS 子域（默认 t.${WP_DOMAIN}）: " TROJAN_DOMAIN
  TROJAN_DOMAIN="${TROJAN_DOMAIN:-t.${WP_DOMAIN}}"
  read -rp "Trojan WS 子域（默认 tws.${WP_DOMAIN}）: " TROJAN_WS_DOMAIN
  TROJAN_WS_DOMAIN="${TROJAN_WS_DOMAIN:-tws.${WP_DOMAIN}}"
  read -rp "Trojan gRPC 子域（默认 tgrpc.${WP_DOMAIN}）: " TROJAN_GRPC_DOMAIN
  TROJAN_GRPC_DOMAIN="${TROJAN_GRPC_DOMAIN:-tgrpc.${WP_DOMAIN}}"
  read -rp "Sing 前置子域（默认 s.${WP_DOMAIN}）: " SING_DOMAIN
  SING_DOMAIN="${SING_DOMAIN:-s.${WP_DOMAIN}}"
  local name
  for name in WP_DOMAIN XRAY_VLESS_DOMAIN XRAY_REALITY_DOMAIN XRAY_WS_DOMAIN XRAY_GRPC_DOMAIN TROJAN_DOMAIN TROJAN_WS_DOMAIN TROJAN_GRPC_DOMAIN SING_DOMAIN; do
    [[ "${!name}" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]] || {
      red "域名格式无效：${name}=${!name}"; return 1;
    }
  done
}

# ---------- WordPress DB input ----------
input_wp_db(){
  read -rp "WordPress 数据库名（默认 wpdb）: " WP_DB_NAME
  WP_DB_NAME="${WP_DB_NAME:-wpdb}"
  read -rp "WordPress 数据库用户（默认 wpuser）: " WP_DB_USER
  WP_DB_USER="${WP_DB_USER:-wpuser}"
  read -rp "WordPress 数据库密码: " WP_DB_PASS
  : "${WP_DB_PASS:?数据库密码不可为空}"
  [[ "$WP_DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ && "$WP_DB_USER" =~ ^[A-Za-z0-9_]{1,64}$ ]] || {
    red "数据库名和用户名只允许字母、数字、下划线，长度最多 64。"; return 1;
  }
  [[ "$WP_DB_PASS" =~ ^[A-Za-z0-9_.!@#%+=:-]{12,128}$ ]] || {
    red "数据库密码需为 12-128 位，并只使用字母、数字或 ._!@#%+=:-。"; return 1;
  }
}

# ---------- Nginx Stream (SNI) ----------
backup_nginx_config(){
  mkdir -p "${BASE_DIR}/backups"
  BACKUP_DIR="${BASE_DIR}/backups/nginx-$(date +%Y%m%d-%H%M%S)-$$"
  mkdir -m 700 -p "$BACKUP_DIR"
  local path slot
  for slot in main stream wordpress redirect; do
    case "$slot" in
      main) path="${NGX_ETC_DIR}/nginx.conf" ;;
      stream) path="$NGX_STREAM_CONF" ;;
      wordpress) path="${NGX_HTTPD_DIR}/wordpress_upstream.conf" ;;
      redirect) path="${NGX_HTTPD_DIR}/redirect_80.conf" ;;
    esac
    if [[ -e "$path" ]]; then cp -a "$path" "${BACKUP_DIR}/${slot}.conf"; : >"${BACKUP_DIR}/${slot}.present"; fi
  done
}

restore_nginx_config(){
  local path slot
  [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]] || return 1
  for slot in main stream wordpress redirect; do
    case "$slot" in
      main) path="${NGX_ETC_DIR}/nginx.conf" ;;
      stream) path="$NGX_STREAM_CONF" ;;
      wordpress) path="${NGX_HTTPD_DIR}/wordpress_upstream.conf" ;;
      redirect) path="${NGX_HTTPD_DIR}/redirect_80.conf" ;;
    esac
    if [[ -f "${BACKUP_DIR}/${slot}.present" ]]; then
      cp -a "${BACKUP_DIR}/${slot}.conf" "$path"
    else
      rm -f "$path"
    fi
  done
}

render_nginx_stream(){
  require_root && require_systemd || return 1
  [[ "${DEPLOYED_COMPONENTS:-}" == *wordpress* ]] || {
    red "Nginx Stream SNI 的当前配置需要 WordPress 作为默认 TLS 回落后端；请同时选择 WordPress。"
    return 1
  }
  ensure_dirs
  pkg_install nginx
  backup_nginx_config
  mkdir -p "${NGX_ETC_DIR}/stream.d" "${NGX_HTTPD_DIR}"
  # Stream SNI 路由（443）
  cat > "${NGX_STREAM_CONF}" <<EOF
# ==== Unified Stack: Nginx Stream SNI ====
map \$ssl_preread_server_name \$backend {
    ${WP_DOMAIN}              wp_backend;
    ${XRAY_VLESS_DOMAIN}      xray_vless;
    ${XRAY_REALITY_DOMAIN}    xray_reality;
    ${XRAY_WS_DOMAIN}         xray_ws;
    ${XRAY_GRPC_DOMAIN}       xray_grpc;
    ${TROJAN_DOMAIN}          trojan_tls;
    ${TROJAN_WS_DOMAIN}       trojan_ws;
    ${TROJAN_GRPC_DOMAIN}     trojan_grpc;
    ${SING_DOMAIN}            sing_entry;
    default                   wp_backend;
}

upstream wp_backend     { server ${WP_HTTPS_UPSTREAM};     }
upstream xray_vless     { server ${XRAY_VLESS_SOCK};       }
upstream xray_reality   { server ${XRAY_REALITY_SOCK};     }
upstream xray_ws        { server ${XRAY_WS_SOCK};          }
upstream xray_grpc      { server ${XRAY_GRPC_SOCK};        }
upstream trojan_tls     { server ${TROJAN_TLS_SOCK};       }
upstream trojan_ws      { server ${TROJAN_WS_SOCK};        }
upstream trojan_grpc    { server ${TROJAN_GRPC_SOCK};      }
upstream sing_entry     { server ${SING_FRONT_SOCK};       }

server {
    listen 443 reuseport;
    listen [::]:443 reuseport;
    ssl_preread on;
    proxy_pass \$backend;
}
# ==== End ====
EOF

  # WordPress 本地 HTTPS 上游（被 stream 回落）
  cat > "${NGX_HTTPD_DIR}/wordpress_upstream.conf" <<EOF
server {
    listen 127.0.0.1:${WP_HTTPS_UPSTREAM##*:} ssl http2;
    server_name ${WP_DOMAIN};
    ssl_certificate     ${CERT_FULLCHAIN};
    ssl_certificate_key ${CERT_KEY};

    root /var/www/html;
    index index.php index.html;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }
    location ~ \.php\$ {
        include ${FASTCGI_INCLUDE};
        fastcgi_pass unix:${PHP_FPM_SOCKET};
        ${FASTCGI_EXTRA}
    }
}
EOF

  # 80 到 443 重定向（公网）
  cat > "${NGX_HTTPD_DIR}/redirect_80.conf" <<EOF
server {
    listen 80;
    server_name ${WP_DOMAIN} ${XRAY_VLESS_DOMAIN} ${XRAY_REALITY_DOMAIN} ${XRAY_WS_DOMAIN} ${XRAY_GRPC_DOMAIN} ${TROJAN_DOMAIN} ${TROJAN_WS_DOMAIN} ${TROJAN_GRPC_DOMAIN} ${SING_DOMAIN};
    return 301 https://\$host\$request_uri;
}
EOF

  if [[ ! -f "${NGX_ETC_DIR}/nginx.conf" ]] || ! grep -Eq '^[[:space:]]*include[[:space:]]+[^;]*/conf\.d/\*\.conf;' "${NGX_ETC_DIR}/nginx.conf"; then
    red "Nginx 配置中未发现标准 conf.d include，无法安全部署；正在恢复。"
    restore_nginx_config; return 1
  fi
  if ! grep -Fq "${NGX_ETC_DIR}/stream.d/*.conf" "${NGX_ETC_DIR}/nginx.conf"; then
    if grep -Eq '^[[:space:]]*events[[:space:]]*\{' "${NGX_ETC_DIR}/nginx.conf"; then
      sed -i "/^[[:space:]]*events[[:space:]]*{/i include ${NGX_ETC_DIR}/stream.d/*.conf;" "${NGX_ETC_DIR}/nginx.conf"
    else
      red "无法定位 Nginx main-context 插入点，正在恢复。"
      restore_nginx_config; return 1
    fi
  fi
  if ! nginx -t; then
    red "Nginx 配置校验失败，正在恢复备份。"
    restore_nginx_config
    nginx -t || red "恢复后的配置仍无法通过校验；备份：${BACKUP_DIR}"
    return 1
  fi
  if ! systemctl restart nginx || ! systemctl is-active --quiet nginx; then
    red "Nginx 重启/运行验证失败，正在恢复之前的配置。"
    restore_nginx_config
    nginx -t && systemctl restart nginx || red "自动恢复 Nginx 失败；备份：${BACKUP_DIR}"
    return 1
  fi
  systemctl enable nginx || yellow "Nginx 已运行，但设置开机启动失败。"
  green "Nginx Stream SNI 已验证并启用；原配置备份：${BACKUP_DIR}"
}

# ---------- Xray / Sing-box / Tuic / HY2 渲染（Systemd示意，Docker时会生成 compose） ----------
install_php_wp_mariadb(){
  require_root && require_systemd || return 1
  pkg_install nginx php-fpm php-mysql mariadb-server unzip curl wget
  local php_version
  php_version="$(php -r 'echo PHP_MAJOR_VERSION,".",PHP_MINOR_VERSION;' 2>/dev/null)" || {
    red "无法检测 PHP 版本；停止 WordPress 部署。"; return 1;
  }
  if [[ "$OS" == debian ]]; then
    PHP_FPM_SERVICE="php${php_version}-fpm"
    PHP_FPM_SOCKET="/run/php/php${php_version}-fpm.sock"
    FASTCGI_INCLUDE="snippets/fastcgi-php.conf"
  else
    PHP_FPM_SERVICE="php-fpm"
    PHP_FPM_SOCKET="/run/php-fpm/www.sock"
    FASTCGI_INCLUDE="fastcgi_params"
    FASTCGI_EXTRA='fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;'
  fi
  systemctl enable --now mariadb "$PHP_FPM_SERVICE"
  mysql -uroot <<SQL
CREATE DATABASE IF NOT EXISTS \`${WP_DB_NAME}\` DEFAULT CHARACTER SET utf8mb4;
CREATE USER IF NOT EXISTS '${WP_DB_USER}'@'localhost' IDENTIFIED BY '${WP_DB_PASS}';
GRANT ALL PRIVILEGES ON \`${WP_DB_NAME}\`.* TO '${WP_DB_USER}'@'localhost';
FLUSH PRIVILEGES;
SQL

  mkdir -p /var/www/html && cd /var/www/html
  if [[ ! -f index.php ]]; then
    curl -sL https://wordpress.org/latest.zip -o wp.zip
    unzip -q wp.zip && mv wordpress/* . && rmdir wordpress && rm -f wp.zip
    cp wp-config-sample.php wp-config.php
    sed -i "s/database_name_here/${WP_DB_NAME}/" wp-config.php
    sed -i "s/username_here/${WP_DB_USER}/" wp-config.php
    sed -i "s/password_here/${WP_DB_PASS}/" wp-config.php
  fi

  systemctl restart "$PHP_FPM_SERVICE"
  green "WordPress + Nginx + MariaDB 已部署。"
}

render_xray_systemd_min(){
  require_root && require_systemd || return 1
  need_cmd uuidgen || return 1
  pkg_install wget
  bash <(curl -fsSL https://raw.githubusercontent.com/XTLS/Xray-install/main/install-release.sh) >/dev/null
  mkdir -p "$(dirname "$XRAY_CONFIG")"
  local xray_backup="${XRAY_CONFIG}.bak.$(date +%Y%m%d%H%M%S)"
  [[ ! -e "$XRAY_CONFIG" ]] || cp -a "$XRAY_CONFIG" "$xray_backup"
  # 仅示意：Vision/Reality/WS/GRPC/Trojan TLS/WS/GRPC 多入站（监听本地套接字/端口）
  cat > "$XRAY_CONFIG" <<EOF
{
  "inbounds": [
    { "listen": "${XRAY_VLESS_SOCK%:*}", "port": ${XRAY_VLESS_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)","flow":"xtls-rprx-vision"}],"decryption":"none"},
      "streamSettings": {"network":"tcp","security":"tls",
        "tlsSettings":{"certificates":[{"certificateFile":"${CERT_FULLCHAIN}","keyFile":"${CERT_KEY}"}]}}
    },
    { "listen": "${XRAY_REALITY_SOCK%:*}", "port": ${XRAY_REALITY_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)","flow":"xtls-rprx-vision"}],"decryption":"none"},
      "streamSettings": {"network":"tcp","security":"reality",
        "realitySettings":{"dest":"${WP_DOMAIN}:443","serverNames":["${XRAY_REALITY_DOMAIN}"],"privateKey":"$(xray x25519 2>/dev/null | awk '/Private/{print $3;exit}')"}}
    },
    { "listen": "${XRAY_WS_SOCK%:*}", "port": ${XRAY_WS_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)"}],"decryption":"none"},
      "streamSettings": {"network":"ws","wsSettings":{"path":"/vws"}}
    },
    { "listen": "${XRAY_GRPC_SOCK%:*}", "port": ${XRAY_GRPC_SOCK##*:}, "protocol": "vless",
      "settings": {"clients":[{"id":"$(uuidgen)"}],"decryption":"none"},
      "streamSettings": {"network":"grpc","grpcSettings":{"serviceName":"vdngrpc"}}
    },
    { "listen": "${TROJAN_TLS_SOCK%:*}", "port": ${TROJAN_TLS_SOCK##*:}, "protocol": "trojan",
      "settings": {"clients":[{"password":"$(openssl rand -hex 16)"}]},
      "streamSettings": {"network":"tcp","security":"tls",
        "tlsSettings":{"certificates":[{"certificateFile":"${CERT_FULLCHAIN}","keyFile":"${CERT_KEY}"}]}}
    },
    { "listen": "${TROJAN_WS_SOCK%:*}", "port": ${TROJAN_WS_SOCK##*:}, "protocol": "trojan",
      "settings": {"clients":[{"password":"$(openssl rand -hex 16)"}]},
      "streamSettings": {"network":"ws","wsSettings":{"path":"/tws"}}
    },
    { "listen": "${TROJAN_GRPC_SOCK%:*}", "port": ${TROJAN_GRPC_SOCK##*:}, "protocol": "trojan",
      "settings": {"clients":[{"password":"$(openssl rand -hex 16)"}]},
      "streamSettings": {"network":"grpc","grpcSettings":{"serviceName":"tdngrpc"}}
    }
  ],
  "outbounds":[{"protocol":"freedom"}]
}
EOF
  if ! xray run -test -config "$XRAY_CONFIG"; then
    [[ ! -e "$xray_backup" ]] && rm -f "$XRAY_CONFIG" || cp -a "$xray_backup" "$XRAY_CONFIG"
    red "Xray 配置校验失败；已恢复旧配置。"; return 1
  fi
  if ! systemctl enable xray || ! systemctl restart xray || ! systemctl is-active --quiet xray; then
    [[ ! -e "$xray_backup" ]] && rm -f "$XRAY_CONFIG" || cp -a "$xray_backup" "$XRAY_CONFIG"
    systemctl restart xray || true
    red "Xray 启动/验证失败；已恢复旧配置。"; return 1
  fi
  green "Xray 多入站（本地端口）已启用。"
}

render_singbox_systemd_min(){
  require_root && require_systemd || return 1
  # 按官方发行包格式安装；仅支持已识别的 Debian/RPM 系列与 amd64/arm64。
  if ! command -v sing-box >/dev/null 2>&1; then
    need_cmd jq || return 1
    local arch machine ver package suffix
    machine="$(uname -m)"
    case "$OS" in
      debian)
        suffix=deb
        case "$machine" in x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) red "sing-box 暂不支持此架构：$machine"; return 1 ;; esac
        ;;
      rpm|suse)
        suffix=rpm
        case "$machine" in x86_64|aarch64) arch="$machine" ;; arm64) arch=aarch64 ;; *) red "sing-box 暂不支持此架构：$machine"; return 1 ;; esac
        ;;
      *) red "sing-box 自动安装不支持当前系统后端：${OS}"; return 1 ;;
    esac
    ver="$(curl -fsSL https://api.github.com/repos/SagerNet/sing-box/releases/latest | jq -er '.tag_name')" || return 1
    package="${RUNTIME_DIR}/sing-box_${ver#v}_linux_${arch}.${suffix}"
    curl -fL --retry 2 -o "$package" "https://github.com/SagerNet/sing-box/releases/download/${ver}/sing-box_${ver#v}_linux_${arch}.${suffix}" || return 1
    pkg_install "$package"
    rm -f "$package"
  fi
  mkdir -p "$(dirname "$SING_CONFIG")"
  local sing_backup="${SING_CONFIG}.bak.$(date +%Y%m%d%H%M%S)"
  [[ ! -e "$SING_CONFIG" ]] || cp -a "$SING_CONFIG" "$sing_backup"
  cat > "$SING_CONFIG" <<EOF
{
  "inbounds": [
    { "type":"shadowtls", "tag":"st-in", "listen":"${SING_FRONT_SOCK%:*}", "listen_port": ${SING_FRONT_SOCK##*:}, "version":3,
      "users":[{"name":"u","password":"$(openssl rand -base64 32)"}],
      "handshake":{"server":"www.apple.com","server_port":443},
      "handshake_for_server_name":{
        "${XRAY_REALITY_DOMAIN}":{"server":"${XRAY_REALITY_SOCK%:*}","server_port":${XRAY_REALITY_SOCK##*:}},
        "${WP_DOMAIN}":{"server":"${WP_HTTPS_UPSTREAM%:*}","server_port":${WP_HTTPS_UPSTREAM##*:}}
      },
      "strict_mode":true,
      "detour":"ss-in"
    },
    { "type":"shadowsocks","tag":"ss-in","listen":"127.0.0.1","method":"2022-blake3-chacha20-poly1305","password":"$(openssl rand -base64 32)"},
    { "type":"hysteria2","tag":"hy2-in","listen":"::","listen_port": ${HY2_PORT},
      "up_mbps": 100, "down_mbps": 100, "tls":{"enabled":true,"certificate_path":"${CERT_FULLCHAIN}","key_path":"${CERT_KEY}"},
      "users":[{"name":"h2","password":"$(openssl rand -hex 16)"}]
    }
  ],
  "outbounds":[{"type":"direct"}]
}
EOF
  if ! sing-box check -c "$SING_CONFIG"; then
    [[ ! -e "$sing_backup" ]] && rm -f "$SING_CONFIG" || cp -a "$sing_backup" "$SING_CONFIG"
    red "sing-box 配置校验失败；已恢复旧配置。"; return 1
  fi
  if ! systemctl enable sing-box || ! systemctl restart sing-box || ! systemctl is-active --quiet sing-box; then
    [[ ! -e "$sing_backup" ]] && rm -f "$SING_CONFIG" || cp -a "$sing_backup" "$SING_CONFIG"
    systemctl restart sing-box || true
    red "sing-box 启动/验证失败；已恢复旧配置。"; return 1
  fi
  green "sing-box（ShadowTLS+SNI / HY2 / SS）已启用。"
}

render_tuic_systemd_min(){
  # 以 docker 版本为佳，这里给 systemd 样例
  require_root && require_systemd || return 1
  pkg_install docker.io docker-compose-plugin
  systemctl enable --now docker
  mkdir -p "${BASE_DIR}/docker/tuic" "${BASE_DIR}/backups"
  cat > ${BASE_DIR}/docker/tuic/config.json <<EOF
{
  "server": "[::]:${TUIC_PORT}",
  "users": {"$(uuidgen)": "password"},
  "certificate": "${CERT_FULLCHAIN}",
  "private_key": "${CERT_KEY}",
  "congestion_control":"bbr","alpn":["h3"],"dual_stack":true
}
EOF
  local compose="${BASE_DIR}/docker/docker-compose.yml"
  mkdir -p "$(dirname "$compose")"
  [[ ! -f "$compose" ]] && printf 'services:\n' > "$compose"
  grep -q '^  tuic:' "$compose" || cat >> "$compose" <<EOF
  tuic:
    image: monkeyray/tuic
    network_mode: host
    restart: always
    volumes:
      - ./tuic/config.json:/etc/tuic/config.json
      - ${CERT_DIR}:${CERT_DIR}:ro
EOF
  docker compose -f "$compose" -p unified-stack config -q || { red "TUIC Compose 配置无效。"; return 1; }
  (cd "${BASE_DIR}/docker" && docker compose -p unified-stack up -d tuic) || return 1
  green "Tuic v5（Docker）已启用。"
}

render_hy2_docker(){
  require_root && require_systemd || return 1
  command -v docker >/dev/null 2>&1 || { red "未安装 Docker；不会自动运行未知安装器。"; return 1; }
  mkdir -p "${BASE_DIR}/docker/hy2" "${BASE_DIR}/backups"
  cat > ${BASE_DIR}/docker/hy2/server.yaml <<EOF
listen: :${HY2_PORT}
tls:
  cert: ${CERT_FULLCHAIN}
  key: ${CERT_KEY}
auth:
  type: password
  password: $(openssl rand -hex 12)
EOF
  # Idempotently add Hysteria without replacing TUIC or other Compose services.
  local compose="${BASE_DIR}/docker/docker-compose.yml" tmp
  mkdir -p "$(dirname "$compose")"
  [[ -f "$compose" ]] || printf 'services:\n' > "$compose"
  if ! grep -q '^  hysteria:' "$compose"; then
    tmp="$(mktemp "${compose}.XXXXXX")"
    awk -v cert="$CERT_DIR" '
      /^services:[[:space:]]*$/ && !p {print; print "  hysteria:\n    image: teddysun/hysteria\n    network_mode: host\n    restart: always\n    volumes:\n      - ./hy2:/etc/hysteria\n      - " cert ":" cert ":ro"; p=1; next}1
      END {if (!p) exit 2}
    ' "$compose" > "$tmp" || { rm -f "$tmp"; red "无法安全更新 Compose 文件。"; return 1; }
    cp -a "$compose" "${BASE_DIR}/backups/docker-compose-$(date +%Y%m%d%H%M%S).yml"
    mv -f "$tmp" "$compose"
  fi
  docker compose -f "$compose" -p unified-stack config -q || { red "Hysteria2 Compose 配置无效。"; return 1; }
  (cd "${BASE_DIR}/docker" && docker compose -p unified-stack up -d hysteria) || return 1
  green "Hysteria2（Docker）已启用。"
}

# ---------- Menus ----------
default_one_click(){
  confirm "将安装/配置 Nginx、WordPress/MariaDB、Xray、sing-box、TUIC/Hysteria2 和 ACME，并修改系统服务及 80/443 监听。继续？" || return 0
  require_root && require_systemd || return 1
  ensure_dirs
  pkg_update
  pkg_install jq curl wget lsof unzip
  DEPLOYED_COMPONENTS="nginx wordpress xray sing-box tuic hysteria"
  cyan "一键默认安装：Nginx Stream SNI + Systemd + ACME + Xray + Sing-box + WordPress"
  choose_443_mode   # 默认 stream_sni
  choose_deploy_mode # 默认 systemd
  input_domains
  input_wp_db

  auto_pick_ports
  save_env

  acme_install
  echo -e "选择 ACME 模式：\n 1) HTTP 80\n 2) Cloudflare（推荐）"
  read -rp "选择 [1-2]（默认2）：" ac
  if [[ "${ac:-2}" == "1" ]]; then acme_issue_http; else acme_issue_cf; fi

  install_php_wp_mariadb
  render_nginx_stream
  render_xray_systemd_min
  render_singbox_systemd_min
  render_tuic_systemd_min
  render_hy2_docker
  save_env
  save_config_manifest

  green "✅ 一键安装完成。"
}

cert_manager_menu(){
  while true; do
    echo -e "\n证书管理：\n 1) 安装/升级 acme.sh\n 2) 切换颁发机构\n 3) 80 模式签发\n 4) Cloudflare 模式签发\n 5) 查看证书\n 6) 手动续期\n 0) 返回主菜单"
    read -rp "选择：" c
    case "$c" in
      1) acme_install ;;
      2) acme_set_provider ;;
      3) acme_issue_http ;;
      4) acme_issue_cf ;;
      5) acme_view ;;
      6) acme_renew_now ;;
      0) break ;;
    esac
  done
}

deployed_info(){
  if [[ ! -f "$STACK_ENV" ]]; then yellow "尚无已保存的部署配置。"; return 0; fi
  load_env_if_exists || return 0
  echo "=== 已部署参数（密钥已隐藏）==="
  sed -E 's/^(WP_DB_PASS|CF_API_KEY|CF_API_TOKEN)=.*/\1=<已隐藏>/' "$STACK_ENV"
}

save_config_manifest(){
  : >"$MANIFEST_FILE"
  local path component
  local -A seen=()
  local -a paths=()
  for component in $DEPLOYED_COMPONENTS; do
    case "$component" in
      nginx) paths+=("$NGX_STREAM_CONF" "${NGX_HTTPD_DIR}/wordpress_upstream.conf" "${NGX_HTTPD_DIR}/redirect_80.conf") ;;
      xray) paths+=("$XRAY_CONFIG") ;;
      sing-box) paths+=("$SING_CONFIG") ;;
      tuic) paths+=("${BASE_DIR}/docker/docker-compose.yml" "${BASE_DIR}/docker/tuic/config.json") ;;
      hysteria) paths+=("${BASE_DIR}/docker/docker-compose.yml" "${BASE_DIR}/docker/hy2/server.yaml") ;;
    esac
  done
  for path in "${paths[@]}"; do
    [[ -n "${seen[$path]:-}" ]] && continue
    seen[$path]=1
    [[ -f "$path" ]] && sha256sum -- "$path" >>"$MANIFEST_FILE"
  done
  chmod 600 "$MANIFEST_FILE"
  [[ -s "$MANIFEST_FILE" ]] || yellow "没有可纳入校验清单的生成配置。"
}

find_php_fpm_service(){
  if [[ -n "${PHP_FPM_SERVICE:-}" ]]; then printf '%s\n' "$PHP_FPM_SERVICE"; return 0; fi
  systemctl list-unit-files --type=service --no-legend 2>/dev/null \
    | awk '$1 ~ /^php.*-fpm\.service$/ {sub(/\.service$/, "", $1); print $1; exit}'
}

container_running(){
  local service="$1"
  command -v docker >/dev/null 2>&1 || return 1
  docker ps --filter "label=com.docker.compose.service=${service}" --format '{{.ID}}' 2>/dev/null | grep -q .
}

check_config_manifest(){
  if [[ ! -s "$MANIFEST_FILE" ]]; then
    yellow "没有配置完整性清单（旧部署或尚未完成部署）；只做状态检查，不自动修复配置。"
    return 2
  fi
  if sha256sum -c "$MANIFEST_FILE"; then return 0; fi
  red "生成配置与上次成功部署时的校验值不一致；为避免覆盖人工更改，不自动修复配置。"
  return 1
}

status_view(){
  if [[ ! -f "$STACK_ENV" ]]; then yellow "尚无已保存配置；没有自愈目标。"; return 0; fi
  load_env_if_exists || return 0
  echo "期望组件：${DEPLOYED_COMPONENTS:-未记录}"
  if command -v systemctl >/dev/null 2>&1; then
    local service
    for service in nginx mariadb xray sing-box "$(find_php_fpm_service)"; do
      [[ -n "$service" ]] || continue
      if systemctl is-active --quiet "$service"; then green "${service}: active"; else yellow "${service}: inactive"; fi
    done
  else
    yellow "当前没有 systemctl；系统服务状态不可检查。"
  fi
  if command -v docker >/dev/null 2>&1; then
    docker ps --format 'table {{.Names}}\t{{.Status}}' 2>/dev/null | sed '1s/^/Docker 容器：\n/' || true
  fi
  check_repair
}

check_repair(){
  [[ -f "$STACK_ENV" ]] || { yellow "没有已保存的配置意图；不会自愈。"; return 0; }
  load_env_if_exists || return 0
  local intended="${DEPLOYED_COMPONENTS:-}" service component
  [[ -n "$intended" ]] || { yellow "没有 DEPLOYED_COMPONENTS 意图记录；不会猜测要启动什么。"; return 0; }
  check_config_manifest || return 0
  local -a missing_services=() missing_containers=() started_services=() started_containers=()
  local systemd_available=0
  if command -v systemctl >/dev/null 2>&1 && [[ -d "$SYSTEMD_RUNTIME_DIR" ]]; then
    systemd_available=1
    for component in $intended; do
      case "$component" in
        nginx) service=nginx ;;
        wordpress)
          for service in mariadb "$(find_php_fpm_service)"; do
            [[ -n "$service" ]] || continue
            systemctl is-active --quiet "$service" || missing_services+=("$service")
          done
          continue ;;
        xray) service=xray ;;
        sing-box) service=sing-box ;;
        *) service="" ;;
      esac
      if [[ -n "$service" ]] && ! systemctl is-active --quiet "$service"; then
        missing_services+=("$service")
      fi
    done
  else
    yellow "systemd 不可用；不会尝试以其它命令猜测或启动系统服务。"
  fi
  ((systemd_available)) || return 0
  for component in $intended; do
    case "$component" in tuic|hysteria)
      container_running "$component" || missing_containers+=("$component") ;;
    esac
  done
  if ((${#missing_services[@]} == 0 && ${#missing_containers[@]} == 0)); then
    green "已记录的服务/容器均在运行。"; return 0
  fi
  ((${#missing_services[@]} == 0)) || yellow "未运行的 systemd 服务：${missing_services[*]}"
  ((${#missing_containers[@]} == 0)) || yellow "未运行的容器组件：${missing_containers[*]}"
  require_root || { yellow "请以 root 重新运行后再选择自愈；本次未更改状态。"; return 0; }
  confirm "是否只启动这些已记录组件？不会重写配置文件。" || { yellow "未更改服务或网络状态。"; return 0; }
  if ((${#missing_services[@]} > 0)); then
    for service in "${missing_services[@]}"; do
      if systemctl start "$service" && systemctl is-active --quiet "$service"; then
        started_services+=("$service"); green "已启动并验证：$service"
      else
        red "启动/验证失败：$service；回滚本次已启动的 systemd 服务。"
        local rollback
        systemctl stop "$service" >/dev/null 2>&1 || true
        for rollback in "${started_services[@]}"; do systemctl stop "$rollback" || true; done
        return 1
      fi
    done
  fi
  for component in "${missing_containers[@]}"; do
    if [[ -f "${BASE_DIR}/docker/docker-compose.yml" ]] && docker compose -f "${BASE_DIR}/docker/docker-compose.yml" up -d "$component" && container_running "$component"; then
      started_containers+=("$component"); green "已启动并验证容器组件：$component"
    else
      red "容器组件 ${component} 无法安全启动/验证；请检查 Docker Compose。"
      local rollback
      docker compose -f "${BASE_DIR}/docker/docker-compose.yml" stop "$component" >/dev/null 2>&1 || true
      for rollback in "${started_containers[@]}"; do
        docker compose -f "${BASE_DIR}/docker/docker-compose.yml" stop "$rollback" >/dev/null 2>&1 || true
      done
      return 1
    fi
  done
  green "自愈完成。"
}

whiptail_manual_menu(){
  need_cmd whiptail
  local choices
  choices=$(whiptail --title "手动部署（空格选择，多选）" \
    --checklist "请选择需要安装/渲染的组件：" 20 70 10 \
      "ACME" "证书签发/续期模块" ON \
      "NGINX_STREAM" "Nginx Stream SNI 路由" ON \
      "WORDPRESS" "WordPress + PHP-FPM + MariaDB" ON \
      "XRAY" "Xray 多入站（本地端口）" ON \
      "SING" "sing-box (ShadowTLS/HY2/SS)" ON \
      "TUIC" "Tuic v5 (Docker)" OFF \
      "HY2" "Hysteria2 (Docker)" OFF \
      3>&1 1>&2 2>&3)
  local exitcode=$?
  [[ $exitcode -ne 0 ]] && return 0

  [[ -n "$choices" ]] || { yellow "未选择组件。"; return 0; }
  if [[ "$choices" == *"NGINX_STREAM"* && "$choices" != *"WORDPRESS"* ]]; then
    red "当前 Nginx SNI 配置需要 WordPress 作为默认回落站点；请同时选择 WORDPRESS。"
    return 1
  fi
  confirm "将安装所选组件并修改系统配置/服务，继续？" || return 0
  require_root && require_systemd || return 1
  ensure_dirs
  pkg_update
  pkg_install jq curl wget lsof unzip

  DEPLOYED_COMPONENTS=""
  [[ "$choices" == *"NGINX_STREAM"* ]] && DEPLOYED_COMPONENTS+=" nginx"
  [[ "$choices" == *"WORDPRESS"* ]] && DEPLOYED_COMPONENTS+=" wordpress"
  [[ "$choices" == *"XRAY"* ]] && DEPLOYED_COMPONENTS+=" xray"
  [[ "$choices" == *"SING"* ]] && DEPLOYED_COMPONENTS+=" sing-box"
  [[ "$choices" == *"TUIC"* ]] && DEPLOYED_COMPONENTS+=" tuic"
  [[ "$choices" == *"HY2"* ]] && DEPLOYED_COMPONENTS+=" hysteria"
  [[ "$choices" == *"ACME"* ]] && DEPLOYED_COMPONENTS+=" acme"

  input_domains
  input_wp_db
  auto_pick_ports
  save_env

  if [[ "$choices" == *"ACME"* ]]; then
    acme_install
    # 询问签发方式
    echo -e "ACME 签发：\n 1) HTTP 80\n 2) Cloudflare"
    read -rp "选择 [1-2]（默认 2）：" m
    if [[ "${m:-2}" == "1" ]]; then acme_issue_http; else acme_issue_cf; fi
  fi
  if [[ "$choices" == *"WORDPRESS"* ]]; then install_php_wp_mariadb; fi
  if [[ "$choices" == *"NGINX_STREAM"* ]]; then render_nginx_stream; fi
  if [[ "$choices" == *"XRAY"* ]]; then render_xray_systemd_min; fi
  if [[ "$choices" == *"SING"* ]]; then render_singbox_systemd_min; fi
  if [[ "$choices" == *"TUIC"* ]]; then render_tuic_systemd_min; fi
  if [[ "$choices" == *"HY2"* ]]; then render_hy2_docker; fi

  save_env
  save_config_manifest
  green "手动部署完成。"
}

main_menu(){
  echo
  echo "请选择操作（回车=1 一键安装）："
  echo "1) 一键安装/手动部署（默认一键安装 Xray/Sing-box/WordPress）"
  echo "2) 仅管理证书 (查看/续期/签发/切换域名)"
  echo "3) 检查状态并交互式自愈（仅启动已记录组件）"
  echo "4) 查看已部署信息 (域名、端口、UUID、公钥等)"
  echo "5) 退出"
  read -rp "选择 [1-5]：" sel
  case "${sel:-1}" in
    1)
      echo -e "选择：\n 1) 一键安装（默认）\n 2) 手动部署（whiptail 多选）"
      read -rp "选择 [1-2]（回车=1）：" s2
      if [[ "${s2:-1}" == "2" ]]; then whiptail_manual_menu; else default_one_click; fi
      ;;
    2) cert_manager_menu ;;
    3) status_view ;;
    4) deployed_info ;;
    5) exit 0 ;;
    *) default_one_click ;;
  esac
}

# ---------- Bootstrap ----------
detect_os || yellow "未检测到受支持的软件包管理器；仍可查看状态/信息或退出，部署功能不可用。"
main_menu
