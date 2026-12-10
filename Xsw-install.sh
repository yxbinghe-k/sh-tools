#!/usr/bin/env bash
# install_unified.sh
# All-in-one interactive installer for:
#  - Xray (VLESS+Vision TLS, VLESS+Reality)
#  - sing-box (Hysteria2 / Shadowsocks / ShadowTLS+SNI)
#  - Tuic v5 (independent port)
#  - Hysteria2 (independent port)
#  - WordPress (Nginx + PHP-FPM + MariaDB)
# Support systemd-native OR docker-compose deployment
# Certificate via acme.sh (HTTP-01 or Cloudflare DNS API)
set -euo pipefail

# ===== Colors =====
RED="\033[31m"; GREEN="\033[32m"; YELLOW="\033[33m"; PLAIN='\033[0m'
red(){ echo -e "${RED}\033[01m$1${PLAIN}"; }
green(){ echo -e "${GREEN}\033[01m$1${PLAIN}"; }
yellow(){ echo -e "${YELLOW}\033[01m$1${PLAIN}"; }

# ===== OS Detect & Pkg Manager =====
OS=""; SYSTEM="未知"; PKG_MANAGER=""
if [[ -r /etc/os-release ]]; then . /etc/os-release; SYSTEM="${PRETTY_NAME:-${ID:-未知}}"; fi
if command -v apt-get >/dev/null 2>&1; then OS=debian; PKG_MANAGER=apt-get
elif command -v dnf >/dev/null 2>&1; then OS=rpm; PKG_MANAGER=dnf
elif command -v yum >/dev/null 2>&1; then OS=rpm; PKG_MANAGER=yum
elif command -v zypper >/dev/null 2>&1; then OS=suse; PKG_MANAGER=zypper
fi

if (( $# > 0 )); then red "本脚本只接受交互式菜单，不接受命令行参数。"; exit 2; fi

confirm(){ local answer; read -rp "$1 [y/N]: " answer; [[ "$answer" =~ ^[Yy]$ ]]; }
require_root(){ [[ $EUID -eq 0 ]] || { red "此操作需要 root 权限。"; return 1; }; }
require_systemd(){ command -v systemctl >/dev/null 2>&1 && [[ -d "${UNIFIED_STACK_SYSTEMD_RUNTIME_DIR:-/run/systemd/system}" ]] || { red "此版本需要正在运行的 systemd；不会猜测其它服务管理方式。"; return 1; }; }
pkg_update(){ case "$PKG_MANAGER" in apt-get) apt-get update ;; dnf) dnf makecache ;; yum) yum makecache ;; zypper) zypper refresh ;; *) red "未检测到受支持的包管理器。"; return 1 ;; esac; }
pkg_install(){
  local -a packages=("$@")
  local i
  if [[ "$OS" == rpm ]]; then for ((i=0;i<${#packages[@]};i++)); do case "${packages[$i]}" in php-mysql) packages[$i]=php-mysqlnd ;; docker.io) packages[$i]=docker ;; esac; done
  elif [[ "$OS" == suse ]]; then for ((i=0;i<${#packages[@]};i++)); do case "${packages[$i]}" in php-mysql) packages[$i]=php8-mysql ;; docker.io) packages[$i]=docker ;; esac; done; fi
  case "$PKG_MANAGER" in
    apt-get) DEBIAN_FRONTEND=noninteractive apt-get install -y -- "${packages[@]}" ;;
    dnf) dnf install -y -- "${packages[@]}" ;;
    yum) yum install -y -- "${packages[@]}" ;;
    zypper) zypper --non-interactive install -- "${packages[@]}" ;;
    *) red "未检测到受支持的包管理器。"; return 1 ;;
  esac
}

# ===== Paths, Defaults =====
ROOT_DIR="${UNIFIED_STACK_BASE_DIR:-/opt/unified-stack}"
CONF_DIR="$ROOT_DIR/conf"
LOG_DIR="$ROOT_DIR/logs"
WWW_DIR="$ROOT_DIR/www"
DC_FILE="$ROOT_DIR/docker-compose.yml"
README="$ROOT_DIR/README_v3.md"
INTENT_FILE="$CONF_DIR/deployment.env"
MANIFEST_FILE="$CONF_DIR/config.sha256"
WP_ENV_FILE="$ROOT_DIR/.env"
BACKUP_DIR=""
BACKUP_PATHS=()
STARTED_SERVICES=()
STARTED_CONTAINERS=()
DEPLOYMENT_COMPLETE=0
DEPLOYED_COMPONENTS=""

# Defaults (可回车采用)
DEF_STACK="docker"                # docker | systemd
DEF_DOMAIN_BASE="example.com"
DEF_DOMAIN_MAIN="site.example.com"
DEF_DOMAIN_V="v.${DEF_DOMAIN_BASE}"
DEF_DOMAIN_T="t.${DEF_DOMAIN_BASE}"
DEF_DOMAIN_R="r.${DEF_DOMAIN_BASE}"
DEF_EMAIL="admin@example.com"
DEF_CF_MODE="n"                   # y=Cloudflare DNS, n=HTTP-01
DEF_CF_ID=""
DEF_CF_KEY=""

DEF_TLS_REUSE_CERT="/root/cert.crt"
DEF_TLS_REUSE_KEY="/root/private.key"

# Network defaults
PORT_HTTP=80
PORT_HTTPS=443
PORT_REALITY=2000
PORT_TUIC=3000       # UDP
PORT_HY2=4000        # UDP
PORT_SING_HY2=4001   # sing-box Hysteria2 UDP (separate from standalone Hysteria)
PORT_SSBX=20222      # Shadowsocks 2022 inbound (loopback)
PORT_SHADOWTLS=443   # sing-box shadowtls监听(与SNI复用443)
FASTCGI_ENDPOINT="unix:/run/php-fpm.sock"
WS_PATH="/vws"
TWS_PATH="/tws"
VLESS_GRPC_SVC="vdngrpc"
TROJAN_GRPC_SVC="tdngrpc"

# ===== Helper =====
require_bins(){ # ensure binaries
  local bins=("$@")
  for b in "${bins[@]}"; do
    command -v "$b" >/dev/null 2>&1 && continue
    [[ -n "$PKG_MANAGER" ]] || { red "未检测到受支持的包管理器，无法安装依赖：$b"; return 1; }
    local pkg="$b"
    case "$b" in php) pkg=php-cli ;; php-fpm) pkg=php-fpm ;; mysql) pkg=mariadb-client ;; ss) pkg=iproute2 ;; esac
    confirm "缺少 $b，是否通过 $PKG_MANAGER 安装 $pkg？" || return 1
    pkg_install "$pkg" || return 1
    command -v "$b" >/dev/null 2>&1 || { red "安装后仍未找到 $b"; return 1; }
  done
}

check_port_free(){
  local p=$1
  if command -v ss >/dev/null 2>&1 && ss -H -lntu 2>/dev/null | awk -v p=":$p" '$5 ~ (p "$" ) {found=1} END {exit !found}'; then
    red "端口 $p 已被占用，请调整端口或选择退出。"; return 1
  fi
}

detect_ip(){
  local ipv4 ipv6
  ipv4=$(curl -s4m8 ip.sb || true)
  ipv6=$(curl -s6m8 ip.sb || true)
  [[ -n "$ipv4" ]] && echo "$ipv4" || echo "$ipv6"
}

rand_hex8(){ openssl rand -hex 8; }
gen_uuid(){ cat /proc/sys/kernel/random/uuid; }
gen_b64_32(){ openssl rand -base64 32; }
gen_x25519(){
  command -v xray >/dev/null 2>&1 || { red "缺少 Xray，不能生成有效的 Reality 密钥。"; return 1; }
  xray x25519
}

pause(){ read -rp "按回车继续..." _; }

compose_cmd(){
  if docker compose version >/dev/null 2>&1; then (cd "$ROOT_DIR" && docker compose -f "$DC_FILE" "$@")
  elif command -v docker-compose >/dev/null 2>&1; then (cd "$ROOT_DIR" && docker-compose -f "$DC_FILE" "$@")
  else return 127; fi
}

ensure_wp_env(){
  local root_password app_password
  if [[ -e "$WP_ENV_FILE" ]]; then
    root_password="$(sed -n 's/^MYSQL_ROOT_PASSWORD=//p' "$WP_ENV_FILE" | head -n1)"
    app_password="$(sed -n 's/^MYSQL_WP_PASSWORD=//p' "$WP_ENV_FILE" | head -n1)"
    [[ "$root_password" =~ ^[a-fA-F0-9]{64}$ && "$app_password" =~ ^[a-fA-F0-9]{64}$ ]] || {
      red "现有 Compose .env 中的数据库密码格式无法安全识别；为避免重置数据库凭据，停止部署。"; return 1;
    }
  else
    root_password="$(openssl rand -hex 32)"
    app_password="$(openssl rand -hex 32)"
  fi
  (umask 077; printf 'MYSQL_ROOT_PASSWORD=%s\nMYSQL_WP_PASSWORD=%s\n' "$root_password" "$app_password" > "${WP_ENV_FILE}.tmp")
  chmod 600 "${WP_ENV_FILE}.tmp"
  mv -f "${WP_ENV_FILE}.tmp" "$WP_ENV_FILE"
}

record_stack_state(){
  local path
  umask 077
  { printf 'STACK_MODE=%q\n' "$STACK_MODE"; printf 'DEPLOYED_COMPONENTS=%q\n' "$DEPLOYED_COMPONENTS"; } > "$INTENT_FILE"
  : > "$MANIFEST_FILE"
  for path in "$CONF_DIR/xray.json" "$CONF_DIR/sing-box.json" "$CONF_DIR/tuic.json" "$CONF_DIR/hysteria.yaml" "$CONF_DIR/nginx_stream.conf" "$DC_FILE" "$WP_ENV_FILE" /etc/nginx/nginx.conf \
    /etc/systemd/system/xray.service /etc/systemd/system/sing-box.service /etc/systemd/system/tuic.service /etc/systemd/system/hysteria.service; do
    [[ -f "$path" ]] && sha256sum -- "$path" >> "$MANIFEST_FILE"
  done
  chmod 600 "$INTENT_FILE" "$MANIFEST_FILE"
}

backup_deployment_state(){
  local path index
  mkdir -p "$ROOT_DIR/backups"
  BACKUP_DIR="$ROOT_DIR/backups/install-$(date +%Y%m%d-%H%M%S)-$$"
  mkdir -m 700 -p "$BACKUP_DIR"
  BACKUP_PATHS=("$CONF_DIR/xray.json" "$CONF_DIR/sing-box.json" "$CONF_DIR/tuic.json" "$CONF_DIR/hysteria.yaml" \
    "$CONF_DIR/nginx_stream.conf" "$CONF_DIR/secrets.env" "$DC_FILE" "$WP_ENV_FILE" "$INTENT_FILE" "$MANIFEST_FILE" \
    /etc/nginx/nginx.conf /etc/systemd/system/xray.service /etc/systemd/system/sing-box.service \
    /etc/systemd/system/tuic.service /etc/systemd/system/hysteria.service)
  : > "$BACKUP_DIR/paths"
  for index in "${!BACKUP_PATHS[@]}"; do
    path="${BACKUP_PATHS[$index]}"
    printf '%s\n' "$path" >> "$BACKUP_DIR/paths"
    if [[ -e "$path" ]]; then cp -a "$path" "$BACKUP_DIR/$index"; : > "$BACKUP_DIR/$index.present"; fi
  done
  chmod 600 "$BACKUP_DIR/paths" "$BACKUP_DIR"/* 2>/dev/null || true
}

restore_deployment_state(){
  local path index=0
  [[ -n "$BACKUP_DIR" && -f "$BACKUP_DIR/paths" ]] || return 0
  while IFS= read -r path; do
    if [[ -f "$BACKUP_DIR/$index.present" ]]; then
      mkdir -p "$(dirname "$path")"
      cp -a "$BACKUP_DIR/$index" "$path" || true
    else
      rm -f "$path" || true
    fi
    index=$((index+1))
  done < "$BACKUP_DIR/paths"
  command -v systemctl >/dev/null 2>&1 && systemctl daemon-reload >/dev/null 2>&1 || true
  if command -v nginx >/dev/null 2>&1 && [[ -f /etc/nginx/nginx.conf ]]; then nginx -t >/dev/null 2>&1 || true; fi
  yellow "本次配置已尽量恢复；备份保留在：$BACKUP_DIR"
}

abort_install(){
  red "$1"
  restore_deployment_state
  exit 1
}

install_nginx_config(){
  local backup="$BACKUP_DIR/10"
  install -m 644 "$CONF_DIR/nginx_stream.conf" /etc/nginx/nginx.conf
  if ! nginx -t; then
    if [[ -f "$BACKUP_DIR/10.present" ]]; then cp -a "$backup" /etc/nginx/nginx.conf; else rm -f /etc/nginx/nginx.conf; fi
    nginx -t || true
    return 1
  fi
}

docker_service_running(){
  local service="$1"
  command -v docker >/dev/null 2>&1 && docker ps --filter "label=com.docker.compose.service=${service}" --format '{{.ID}}' 2>/dev/null | grep -q .
}

validate_deployment_configs(){
  if [[ "$STACK_MODE" == systemd ]]; then
    command -v xray >/dev/null 2>&1 && xray run -test -config "$CONF_DIR/xray.json" || return 1
    command -v sing-box >/dev/null 2>&1 && sing-box check -c "$CONF_DIR/sing-box.json" || return 1
    command -v nginx >/dev/null 2>&1 && nginx -t -c "$CONF_DIR/nginx_stream.conf" || return 1
  else
    docker run --rm --entrypoint xray -v "$CONF_DIR/xray.json:/etc/xray/config.json:ro" teddysun/xray run -test -config /etc/xray/config.json || return 1
    docker run --rm --entrypoint sing-box -v "$CONF_DIR/sing-box.json:/etc/sing-box/config.json:ro" ghcr.io/sagernet/sing-box check -c /etc/sing-box/config.json || return 1
    docker run --rm -v "$CONF_DIR/nginx_stream.conf:/etc/nginx/nginx.conf:ro" nginx:stable nginx -t -c /etc/nginx/nginx.conf || return 1
  fi
}

status_and_repair(){
  [[ -s "$INTENT_FILE" ]] || { yellow "没有已保存的部署意图；只显示当前状态，不会猜测修复目标。"; return 0; }
  local metadata owner mode
  [[ -f "$INTENT_FILE" && ! -L "$INTENT_FILE" ]] || { yellow "部署意图不是普通文件；为安全起见不读取或修复。"; return 0; }
  metadata="$(stat -c '%u %a' -- "$INTENT_FILE" 2>/dev/null)" || { yellow "无法验证部署意图的权限；不读取或修复。"; return 0; }
  read -r owner mode <<< "$metadata"
  [[ "$owner" == 0 && "$mode" == 600 ]] || { yellow "部署意图必须由 root 所有且权限为 600；不读取或修复。"; return 0; }
  # This file is shell-escaped by record_stack_state and only sourced after trust checks.
  source "$INTENT_FILE"
  case "$STACK_MODE" in systemd|docker) ;; *) yellow "部署意图中的模式无效；不执行自愈。"; return 0 ;; esac
  local allowed_components=" xray singbox nginx tuic hysteria mariadb php "
  for component in $DEPLOYED_COMPONENTS; do
    [[ "$allowed_components" == *" $component "* ]] || { yellow "部署意图包含未知组件；不执行自愈。"; return 0; }
  done
  local component service
  local config_ok=1
  local -a missing=() started=() docker_missing=() docker_started=()
  if [[ ! -s "$MANIFEST_FILE" ]] || ! sha256sum -c "$MANIFEST_FILE"; then
    red "生成配置缺少完整校验清单或已被修改；为避免覆盖人工配置，只报告状态，不自愈。"
    config_ok=0
  fi
  if [[ "$STACK_MODE" == systemd ]]; then
    if ! command -v systemctl >/dev/null 2>&1 || [[ ! -d "${UNIFIED_STACK_SYSTEMD_RUNTIME_DIR:-/run/systemd/system}" ]]; then
      yellow "systemd 不可用；无法检查或启动该部署的系统服务。"
      return 0
    fi
    for component in $DEPLOYED_COMPONENTS; do
      case "$component" in
        xray) service=xray ;; singbox) service=sing-box ;; nginx) service=nginx ;; tuic) service=tuic ;; hysteria) service=hysteria ;; mariadb) service=mariadb ;; php) service="$(systemctl list-unit-files --type=service --no-legend | awk '$1 ~ /^php.*-fpm\.service$/ {sub(/\.service$/, "", $1); print $1; exit}')" ;;
        *) continue ;;
      esac
      [[ -n "$service" ]] || { yellow "未找到 $component 对应的服务单元；保留现状。"; continue; }
      if systemctl is-active --quiet "$service"; then green "$component ($service): active"; else yellow "$component ($service): inactive"; missing+=("$service"); fi
    done
  else
    if ! command -v docker >/dev/null 2>&1; then yellow "Docker 不可用；无法检查容器状态。"; return 0; fi
    for component in $DEPLOYED_COMPONENTS; do
      if docker_service_running "$component"; then green "Docker $component: running"; else yellow "Docker $component: stopped"; docker_missing+=("$component"); fi
    done
  fi
  ((${#missing[@]} + ${#docker_missing[@]} > 0)) || { green "已记录的组件均处于运行状态。"; return 0; }
  ((config_ok)) || return 0
  require_root || return 0
  confirm "是否只启动这些已记录且配置校验通过的组件？" || { yellow "未更改服务或网络状态。"; return 0; }
  if [[ "$STACK_MODE" == systemd ]]; then
    require_systemd || return 0
    for service in "${missing[@]}"; do
      if systemctl start "$service" && systemctl is-active --quiet "$service"; then started+=("$service"); green "已启动并验证 $service";
      else
        red "$service 启动或验证失败，回滚本次启动的服务。"
        systemctl stop "$service" >/dev/null 2>&1 || true
        for component in "${started[@]}"; do systemctl stop "$component" || true; done
        return 1
      fi
    done
  else
    local failed=0
    for component in "${docker_missing[@]}"; do
      if compose_cmd up -d "$component" && docker_service_running "$component"; then docker_started+=("$component"); green "已启动并验证容器 $component";
      else
        red "容器 $component 启动/验证失败，回滚本次启动的容器。"
        compose_cmd stop "$component" >/dev/null 2>&1 || true
        for service in "${docker_started[@]}"; do compose_cmd stop "$service" >/dev/null 2>&1 || true; done
        failed=1; break
      fi
    done
    ((failed == 0)) || return 1
  fi
}

interactive_entry(){
  echo "系统：${SYSTEM}；包管理器：${PKG_MANAGER:-未检测到}"
  echo "1) 安装/配置（保留现有功能）"
  echo "2) 查看状态并交互式自愈"
  echo "0) 退出"
  read -rp "请选择 [0-2]: " action
  case "$action" in
    2) status_and_repair; exit 0 ;;
    0|'') exit 0 ;;
    1) ;;
    *) red "无效选择，退出。"; exit 2 ;;
  esac
  confirm "将安装软件、生成配置并可能修改服务及网络监听，继续？" || exit 0
  require_root && require_systemd || exit 1
  [[ -n "$PKG_MANAGER" ]] || { red "不支持的 Linux 包管理器；支持 APT、DNF、YUM、Zypper。"; exit 1; }
  mkdir -p "$CONF_DIR" "$LOG_DIR" "$WWW_DIR"
  chmod 700 "$CONF_DIR"
}

# ===== acme.sh Manager (embedded) =====
install_acme(){
  pkg_update || return 1
  if [[ "$OS" == rpm || "$OS" == suse ]]; then pkg_install curl wget socat openssl cronie || return 1; local cron_service=crond
  else pkg_install curl wget socat openssl cron || return 1; local cron_service=cron; fi
  systemctl enable --now "$cron_service" || return 1
  curl -fsSL https://get.acme.sh | sh -s email="$EMAIL" || return 1
  source ~/.bashrc || true
  ~/.acme.sh/acme.sh --upgrade --auto-upgrade || return 1
  ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt || return 1
}

issue_cert_http(){
  # HTTP-01 never kills a port owner. Stop and restore only an active Nginx service.
  require_root && require_systemd && require_bins lsof || return 1
  local nginx_was_active=0 rc=0
  if lsof -nP -iTCP:80 -sTCP:LISTEN 2>/dev/null | grep -q .; then
    systemctl is-active --quiet nginx || { red "80 端口由非 Nginx 服务占用；为避免中断该服务，取消 HTTP-01。"; return 1; }
    nginx_was_active=1
    confirm "HTTP-01 需要释放 80 端口；是否暂时停止 Nginx 并在完成后恢复？" || return 0
    systemctl stop nginx || { red "Nginx 停止失败，取消证书申请。"; return 1; }
  fi
  local vps_ip=$(detect_ip)
  green "VPS 公网 IP: $vps_ip"
  yellow "请确保 ${DOMAIN_MAIN} 已解析到该 IP"
  read -rp "确认已完成解析，继续签发？[Y/n] " ok
  [[ -z "$ok" || "$ok" =~ ^[Yy]$ ]] || { red "已取消"; rc=1; }
  if ((rc == 0)); then
    ~/.acme.sh/acme.sh --issue -d "${DOMAIN_MAIN}" --standalone -k ec-256 --insecure || rc=$?
    ((rc != 0)) || ~/.acme.sh/acme.sh --install-cert -d "${DOMAIN_MAIN}" \
      --key-file "${DEF_TLS_REUSE_KEY}" --fullchain-file "${DEF_TLS_REUSE_CERT}" --ecc || rc=$?
    ((rc != 0)) || setup_acme_cron || rc=$?
  fi
  if ((nginx_was_active)); then systemctl start nginx || { red "证书流程结束后无法恢复 Nginx；请立即检查 systemctl status nginx。"; return 1; }; fi
  return "$rc"
}

issue_cert_cf(){
  [[ -n "${CF_GLOBAL_KEY}${CF_TOKEN}" ]] || { red "未提供 Cloudflare 凭据"; return 1; }
  if [[ -n "$CF_TOKEN" ]]; then
    export CF_Token="$CF_TOKEN"
    export CF_Account_ID="$CF_ACCOUNT_ID"
  else
    export CF_Key="$CF_GLOBAL_KEY"
    export CF_Email="$EMAIL"
  fi
  ~/.acme.sh/acme.sh --issue --dns dns_cf -d "*.${DOMAIN_BASE}" -d "${DOMAIN_BASE}" -k ec-256 --insecure
  ~/.acme.sh/acme.sh --install-cert -d "*.${DOMAIN_BASE}" \
    --key-file "${DEF_TLS_REUSE_KEY}" --fullchain-file "${DEF_TLS_REUSE_CERT}" --ecc
  setup_acme_cron
}

setup_acme_cron(){
  local cron_file=/etc/cron.d/unified-stack-acme cron_tmp="/etc/cron.d/unified-stack-acme.tmp"
  mkdir -p /etc/cron.d
  [[ ! -e "$cron_file" ]] || cp -a "$cron_file" "${cron_file}.bak.$(date +%Y%m%d%H%M%S)"
  printf '%s\n' '0 0 * * * root /root/.acme.sh/acme.sh --cron -f >/dev/null 2>&1' > "$cron_tmp"
  chmod 644 "$cron_tmp"
  mv -f "$cron_tmp" "$cron_file"
  green "证书已安装：${DEF_TLS_REUSE_CERT} / ${DEF_TLS_REUSE_KEY}（自动续期已启用）"
}

# ===== Config Generators =====
write_readme(){
cat > "$README" <<EOF
# Unified Stack 使用说明

部署模式：$STACK_MODE
域名：
- 站点：$DOMAIN_MAIN
- VLESS：$DOMAIN_V
- Trojan：$DOMAIN_T
- Reality：$DOMAIN_R

共用 443 模式：$MUX_MODE
证书：$DEF_TLS_REUSE_CERT / $DEF_TLS_REUSE_KEY

启用组件：
- Xray：VLESS Vision TLS / VLESS Reality（Reality 公钥/shortId 已写入配置）
- sing-box：Hysteria2 / Shadowsocks / ShadowTLS(+SNI 分流)
- Tuic v5：端口 $PORT_TUIC/udp
- Hysteria2（独立）：端口 $PORT_HY2/udp
- WordPress：Nginx + PHP-FPM + MariaDB（可选）

WS/GRPC/Trojan 路径与服务名：
- VLESS WS Path: $WS_PATH
- Trojan WS Path: $TWS_PATH
- VLESS gRPC: $VLESS_GRPC_SVC
- Trojan gRPC: $TROJAN_GRPC_SVC

Docker 路径：
- docker-compose: $DC_FILE

Systemd 单元（原生模式时）：
- xray.service / sing-box.service / tuic.service / hysteria.service / nginx.service / php-fpm / mariadb

客户端提示：
- VLESS Vision：wss/grpc 走 $DOMAIN_V；Reality 使用 $DOMAIN_R（SNI=$REALITY_SNI，pubkey/short_id 见 server 输出）
- Trojan：tws/grpc 走 $DOMAIN_T
- ShadowTLS + SNI：直连 443，根据 SNI 分流到网站 / Reality / 指定端口
- Hysteria2/Tuic：独立端口（上述端口），证书同上

更多参数与示例请参考脚本内注释及自动生成的配置文件：$CONF_DIR
EOF
}

gen_nginx_stream_conf(){
  # Nginx stream SNI muxing 443
  local nginx_user=nginx nginx_tmp="${CONF_DIR}/nginx_stream.conf.tmp" web_root="$WWW_DIR" fastcgi_pass="$FASTCGI_ENDPOINT" fastcgi_root='$document_root'
  if [[ "$STACK_MODE" == docker ]]; then web_root=/usr/share/nginx/html; fastcgi_pass=127.0.0.1:9000; fastcgi_root=/var/www/html; fi
  if [[ "$STACK_MODE" == systemd ]] && ! getent passwd nginx >/dev/null 2>&1; then nginx_user=www-data; fi
  cat > "$CONF_DIR/nginx_stream.conf" <<NGX
user ${nginx_user};
worker_processes auto;
error_log /var/log/nginx/error.log notice;
pid /run/nginx.pid;

events { worker_connections 1024; }

stream {
  map \$ssl_preread_server_name \$backend_name {
    $DOMAIN_V      vless;
    $DOMAIN_T      trojan;
    $DOMAIN_R      reality;
    $DOMAIN_MAIN   web;
    default        web;
  }

  upstream vless { server 127.0.0.1:14443; }    # Xray VLESS Vision TLS (proxy_protocol)
  upstream trojan { server 127.0.0.1:15443; }   # Xray Trojan TLS (proxy_protocol)
  upstream reality { server 127.0.0.1:$PORT_REALITY; } # Xray Reality (tcp)
  upstream web { server 127.0.0.1:10443; }      # Nginx HTTPs site (proxy_protocol)

  server {
    listen 443 reuseport;
    listen [::]:443 reuseport;
    proxy_pass  \$backend_name;
    ssl_preread on;
    proxy_protocol on;
  }
}

http {
  include       mime.types;
  default_type  application/octet-stream;
  access_log  /var/log/nginx/access.log;

  server {
    listen 80;
    listen [::]:80;
    return 301 https://$DOMAIN_MAIN\$request_uri;
  }

  # web(https) behind stream via unix sock or tcp 10443
  server {
    listen 10443 ssl proxy_protocol http2;
    set_real_ip_from 127.0.0.1;
    real_ip_header proxy_protocol;

    server_name $DOMAIN_MAIN $DOMAIN_V $DOMAIN_T;

    ssl_certificate $DEF_TLS_REUSE_CERT;
    ssl_certificate_key $DEF_TLS_REUSE_KEY;

    add_header Strict-Transport-Security "max-age=31536000; includeSubDomains; preload" always;

    root $web_root;
    index index.php index.html;

    location / {
      try_files \$uri \$uri/ /index.php?$args;
    }

    location ~ \.php\$ {
      include fastcgi_params;
      fastcgi_pass $fastcgi_pass;
      fastcgi_param SCRIPT_FILENAME $fastcgi_root\$fastcgi_script_name;
    }

    # grpc reverse proxies (if used with Vision over TLS-terminated nginx)
    location /$VLESS_GRPC_SVC {
      grpc_pass grpc://127.0.0.1:19091;
    }
    location /$TROJAN_GRPC_SVC {
      grpc_pass grpc://127.0.0.1:19092;
    }
  }
}
NGX
  if [[ "$MUX_MODE" == shadowtls ]]; then
    awk '
      BEGIN { skip=0; depth=0 }
      !skip && /^[[:space:]]*stream[[:space:]]*\{/ { skip=1; depth=1; next }
      skip { opens=gsub(/\{/, "&"); closes=gsub(/\}/, "&"); depth+=opens-closes; if (depth<=0) skip=0; next }
      { print }
      END { if (skip) exit 2 }
    ' "$CONF_DIR/nginx_stream.conf" > "$nginx_tmp" || { rm -f "$nginx_tmp"; red "无法生成 ShadowTLS 模式下的 Nginx HTTP 配置。"; return 1; }
    mv -f "$nginx_tmp" "$CONF_DIR/nginx_stream.conf"
  fi
}

gen_xray_config_systemd(){
  # Ports: 14443 (Vision TLS), 15443 (Trojan TLS), PORT_REALITY (Reality TCP)
  local UUID_VLESS="$UUID_VLESS"
  local TROJAN_PWD="$TROJAN_PWD"
  local REALITY_PRIV="$REALITY_PRIV"
  local REALITY_PUB="$REALITY_PUB"
  local REALITY_SHORT="$REALITY_SHORT"
  cat > "$CONF_DIR/xray.json" <<XR
{
  "log": { "loglevel": "warning", "error": "$LOG_DIR/xray_error.log", "access": "$LOG_DIR/xray_access.log" },
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": 14443,
      "protocol": "vless",
      "settings": {
        "clients": [{ "id": "$UUID_VLESS", "flow": "xtls-rprx-vision" }],
        "decryption": "none",
        "fallbacks": [
          { "alpn": "h2", "dest": "h2c", "xver": 2 },
          { "dest": "h1", "xver": 2 },
          { "path": "$WS_PATH", "dest": "@vless-ws", "xver": 2 }
        ]
      },
      "streamSettings": {
        "network": "tcp",
        "security": "tls",
        "tlsSettings": {
          "alpn": ["h2","http/1.1"],
          "certificates": [{ "certificateFile": "$DEF_TLS_REUSE_CERT", "keyFile": "$DEF_TLS_REUSE_KEY" }]
        },
        "tcpSettings": { "acceptProxyProtocol": true }
      },
      "sniffing": { "enabled": true, "destOverride": ["http","tls"] }
    },
    {
      "listen": "@vless-ws",
      "protocol": "vless",
      "settings": { "clients": [{ "id": "$UUID_VLESS" }], "decryption": "none" },
      "streamSettings": { "network": "ws", "security": "none", "wsSettings": {"path": "$WS_PATH", "acceptProxyProtocol": true} },
      "sniffing": { "enabled": true, "destOverride": ["http","tls"] }
    },

    {
      "listen": "0.0.0.0",
      "port": 15443,
      "protocol": "trojan",
      "settings": {
        "clients": [{ "password": "$TROJAN_PWD" }],
        "fallbacks": [
          { "alpn": "h2", "dest": "h2c", "xver": 2 },
          { "dest": "h1", "xver": 2 },
          { "path": "$TWS_PATH", "dest": "@trojan-ws", "xver": 2 }
        ]
      },
      "streamSettings": {
        "network": "tcp",
        "security": "tls",
        "tlsSettings": {
          "alpn": ["h2","http/1.1"],
          "certificates": [{ "certificateFile": "$DEF_TLS_REUSE_CERT", "keyFile": "$DEF_TLS_REUSE_KEY" }]
        },
        "tcpSettings": { "acceptProxyProtocol": true }
      },
      "sniffing": { "enabled": true, "destOverride": ["http","tls"] }
    },
    {
      "listen": "@trojan-ws",
      "protocol": "trojan",
      "settings": { "clients": [{ "password": "$TROJAN_PWD" }], "decryption": "none" },
      "streamSettings": { "network": "ws", "security": "none", "wsSettings": {"path": "$TWS_PATH", "acceptProxyProtocol": true} },
      "sniffing": { "enabled": true, "destOverride": ["http","tls"] }
    },

    {
      "listen": "0.0.0.0",
      "port": $PORT_REALITY,
      "protocol": "vless",
      "settings": {
        "clients": [{ "id": "$UUID_VLESS", "flow": "xtls-rprx-vision" }],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$REALITY_SNI:443",
          "xver": 0,
          "serverNames": ["$REALITY_SNI"],
          "privateKey": "$REALITY_PRIV",
          "shortIds": ["$REALITY_SHORT"]
        }
      },
      "sniffing": { "enabled": true, "destOverride": ["http","tls"] }
    }
  ],
  "outbounds":[{ "protocol": "freedom" }]
}
XR
}

gen_singbox_systemd(){
local shadowtls_inbound=""
if [[ "$MUX_MODE" == shadowtls ]]; then
  shadowtls_inbound=$(cat <<EOF
    {
      "type": "shadowtls", "tag": "st-in", "listen": "::", "listen_port": $PORT_SHADOWTLS,
      "version": 3,
      "users": [{ "name": "sni-user", "password": "$SHADOWTLS_PWD" }],
      "handshake": { "server": "www.apple.com", "server_port": 443 },
      "handshake_for_server_name": {
        "$DOMAIN_MAIN": {"server": "127.0.0.1", "server_port": 10443},
        "$REALITY_SNI": {"server": "127.0.0.1", "server_port": $PORT_REALITY}
      },
      "strict_mode": true,
      "detour": "ss-in"
    },
EOF
)
fi
cat > "$CONF_DIR/sing-box.json" <<SBX
{
  "log": { "disabled": false, "level": "info", "timestamp": true },
  "inbounds": [
${shadowtls_inbound}
    {
      "type": "shadowsocks",
      "tag": "ss-in",
      "listen": "127.0.0.1",
      "listen_port": $PORT_SSBX,
      "network": "tcp",
      "method": "2022-blake3-chacha20-poly1305",
      "password": "$SS2022_PWD"
    },

    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": $PORT_SING_HY2,
      "up_mbps": 100,
      "down_mbps": 100,
      "obfs": { "type": "salamander", "password": "$HY2_OBFS" },
      "ignore_client_bandwidth": false,
      "tls": {
        "enabled": true,
        "server_name": "$DOMAIN_MAIN",
        "certificate_path": "$DEF_TLS_REUSE_CERT",
        "key_path": "$DEF_TLS_REUSE_KEY"
      }
    }
  ],
  "outbounds":[ { "type": "direct", "tag": "direct" }, { "type": "block", "tag": "block" } ]
}
SBX
}

gen_tuic_systemd(){
cat > "$CONF_DIR/tuic.json" <<TUC
{
  "server": "[::]:$PORT_TUIC",
  "users": { "$UUID_VLESS": "$TROJAN_PWD" },
  "certificate": "$DEF_TLS_REUSE_CERT",
  "private_key": "$DEF_TLS_REUSE_KEY",
  "congestion_control": "bbr",
  "alpn": ["h3"],
  "dual_stack": true,
  "max_idle_time": "300s",
  "auth_timeout": "3s",
  "log_level": "info"
}
TUC
}

gen_services_systemd(){
  # xray
cat > /etc/systemd/system/xray.service <<SX
[Unit]
Description=Xray Service
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/xray -c $CONF_DIR/xray.json
Restart=on-failure
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
SX

  # sing-box
cat > /etc/systemd/system/sing-box.service <<SS
[Unit]
Description=sing-box Service
After=network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/sing-box run -c $CONF_DIR/sing-box.json
Restart=on-failure
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
SS

  # tuic
cat > /etc/systemd/system/tuic.service <<ST
[Unit]
Description=Tuic v5 Service
After=network-online.target

[Service]
ExecStart=/usr/local/bin/tuic-server -c $CONF_DIR/tuic.json
Restart=on-failure

[Install]
WantedBy=multi-user.target
ST

  # hysteria standalone (optional separate)
cat > /etc/systemd/system/hysteria.service <<SH
[Unit]
Description=Hysteria2 Service
After=network-online.target

[Service]
ExecStart=/usr/local/bin/hysteria server -c $CONF_DIR/hysteria.yaml
Restart=on-failure

[Install]
WantedBy=multi-user.target
SH
}

gen_hysteria_yaml(){
cat > "$CONF_DIR/hysteria.yaml" <<HY
listen: :$PORT_HY2
tls:
  cert: $DEF_TLS_REUSE_CERT
  key:  $DEF_TLS_REUSE_KEY
auth:
  type: password
  password: "$TROJAN_PWD"
HY
}

gen_docker_compose(){
cat > "$DC_FILE" <<DC
version: "3.8"
services:
  nginx:
    image: nginx:stable
    network_mode: host
    restart: always
    volumes:
      - $CONF_DIR/nginx_stream.conf:/etc/nginx/nginx.conf:ro
      - $WWW_DIR:/usr/share/nginx/html:ro
      - /run/php-fpm.sock:/run/php-fpm.sock
      - $DEF_TLS_REUSE_CERT:$DEF_TLS_REUSE_CERT:ro
      - $DEF_TLS_REUSE_KEY:$DEF_TLS_REUSE_KEY:ro
      - $LOG_DIR:/var/log/nginx

  xray:
    image: teddysun/xray
    network_mode: host
    restart: always
    volumes:
      - $CONF_DIR/xray.json:/etc/xray/config.json:ro
      - $LOG_DIR:/var/log/xray
      - $DEF_TLS_REUSE_CERT:$DEF_TLS_REUSE_CERT:ro
      - $DEF_TLS_REUSE_KEY:$DEF_TLS_REUSE_KEY:ro

  singbox:
    image: ghcr.io/sagernet/sing-box
    network_mode: host
    restart: always
    volumes:
      - $CONF_DIR/sing-box.json:/etc/sing-box/config.json:ro
      - $DEF_TLS_REUSE_CERT:$DEF_TLS_REUSE_CERT:ro
      - $DEF_TLS_REUSE_KEY:$DEF_TLS_REUSE_KEY:ro

  tuic:
    image: ghcr.io/eaok/tuic-server
    network_mode: host
    restart: always
    volumes:
      - $CONF_DIR/tuic.json:/etc/tuic.json:ro
      - $DEF_TLS_REUSE_CERT:$DEF_TLS_REUSE_CERT:ro
      - $DEF_TLS_REUSE_KEY:$DEF_TLS_REUSE_KEY:ro
    command: ["-c", "/etc/tuic.json"]

  hysteria:
    image: teddysun/hysteria
    network_mode: host
    restart: always
    volumes:
      - $CONF_DIR:/etc/hysteria:ro
      - $DEF_TLS_REUSE_CERT:$DEF_TLS_REUSE_CERT:ro
      - $DEF_TLS_REUSE_KEY:$DEF_TLS_REUSE_KEY:ro
    command: ["server","-c","/etc/hysteria/hysteria.yaml"]

  mariadb:
    image: mariadb:11
    restart: always
    environment:
      - MARIADB_ROOT_PASSWORD=\${MYSQL_ROOT_PASSWORD:?missing root password in .env}
      - MARIADB_DATABASE=wp
      - MARIADB_USER=wp
      - MARIADB_PASSWORD=\${MYSQL_WP_PASSWORD:?missing application password in .env}
    volumes:
      - $ROOT_DIR/db:/var/lib/mysql

  php:
    image: php:8.2-fpm
    restart: always
    volumes:
      - $WWW_DIR:/var/www/html

  wp-init:
    image: curlimages/curl
    depends_on: [mariadb]
    command: ["sh","-c","if [ ! -s /usr/share/nginx/html/index.php ]; then curl -fsSL https://wordpress.org/latest.tar.gz | tar -xz -C /usr/share/nginx/html --strip 1; fi"]
    volumes:
      - $WWW_DIR:/usr/share/nginx/html
DC
}

install_binaries_systemd(){
  pkg_update
  pkg_install curl wget unzip tar lsof jq socat openssl nginx php-fpm mariadb-server
  local pool_listen
  pool_listen="$(find /etc/php* /etc/php-fpm.d -type f -name www.conf -exec awk -F= '/^[[:space:]]*listen[[:space:]]*=/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit}' {} \; 2>/dev/null | head -n1)"
  if [[ "$ENABLE_WP" =~ ^[Yy]$ ]]; then
    [[ -n "$pool_listen" ]] || { red "未找到 PHP-FPM 的 www.conf 监听地址；停止部署 WordPress。"; return 1; }
    if [[ "$pool_listen" == /* ]]; then FASTCGI_ENDPOINT="unix:${pool_listen}"; else FASTCGI_ENDPOINT="$pool_listen"; fi
  fi
  # xray
  if ! command -v xray >/dev/null 2>&1; then
    local machine xray_asset xray_ver xray_zip xray_tmp
    case "$(uname -m)" in x86_64) machine=64 ;; aarch64|arm64) machine=arm64-v8a ;; *) red "Xray 暂不支持此架构：$(uname -m)"; return 1 ;; esac
    xray_ver="$(curl -fsSL https://api.github.com/repos/XTLS/Xray-core/releases/latest | jq -er '.tag_name')" || return 1
    xray_asset="Xray-linux-${machine}.zip"
    xray_zip="$ROOT_DIR/run/${xray_asset}"
    mkdir -p "$(dirname "$xray_zip")"
    curl -fL --retry 2 -o "$xray_zip" "https://github.com/XTLS/Xray-core/releases/download/${xray_ver}/${xray_asset}" || return 1
    xray_tmp="${ROOT_DIR}/run/xray.new"
    unzip -p "$xray_zip" xray > "$xray_tmp" || return 1
    chmod 755 "$xray_tmp" && install -m 755 "$xray_tmp" /usr/local/bin/xray
    rm -f "$xray_zip" "$xray_tmp"
  fi
  # sing-box
  if ! command -v sing-box >/dev/null 2>&1; then
    local machine arch suffix sb_ver sb_package
    machine="$(uname -m)"
    case "$OS" in
      debian) suffix=deb; case "$machine" in x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) red "sing-box 暂不支持此架构：$machine"; return 1 ;; esac ;;
      rpm|suse) suffix=rpm; case "$machine" in x86_64|aarch64) arch="$machine" ;; arm64) arch=aarch64 ;; *) red "sing-box 暂不支持此架构：$machine"; return 1 ;; esac ;;
      *) red "sing-box 自动安装不支持当前软件包后端。"; return 1 ;;
    esac
    sb_ver="$(curl -fsSL https://api.github.com/repos/SagerNet/sing-box/releases/latest | jq -er '.tag_name')" || return 1
    sb_package="${RUNTIME_DIR:-$ROOT_DIR/run}/sing-box_${sb_ver#v}_linux_${arch}.${suffix}"
    mkdir -p "$(dirname "$sb_package")"
    curl -fL --retry 2 -o "$sb_package" "https://github.com/SagerNet/sing-box/releases/download/${sb_ver}/sing-box_${sb_ver#v}_linux_${arch}.${suffix}" || return 1
    pkg_install "$sb_package" || return 1
    rm -f "$sb_package"
    command -v sing-box >/dev/null 2>&1 || { red "sing-box 安装失败。"; return 1; }
  fi
  # tuic
  if ! command -v tuic-server >/dev/null 2>&1; then
    curl -L -o /usr/local/bin/tuic-server https://github.com/EAimTY/tuic/releases/latest/download/tuic-server-linux-amd64
    chmod +x /usr/local/bin/tuic-server
  fi
  # hysteria
  if ! command -v hysteria >/dev/null 2>&1; then
    HY_VER="v2.5.0"
    curl -L -o /usr/local/bin/hysteria https://github.com/apernet/hysteria/releases/download/${HY_VER}/hysteria-linux-amd64
    chmod +x /usr/local/bin/hysteria
  fi
}

install_docker_backend(){
  if ! command -v docker >/dev/null 2>&1; then
    confirm "Docker 未安装；是否运行 Docker 官方安装脚本？它会添加软件源并安装/启动 Docker。" || return 1
    curl -fsSL https://get.docker.com | sh || return 1
  fi
  if ! docker compose version >/dev/null 2>&1 && ! command -v docker-compose >/dev/null 2>&1; then
    confirm "缺少 Docker Compose；是否安装 docker-compose-plugin？" || return 1
    pkg_install docker-compose-plugin || return 1
  fi
  systemctl enable --now docker || return 1
  docker info >/dev/null 2>&1 || { red "Docker daemon 未就绪。"; return 1; }
}

# ===== Interactive Wizard =====
interactive_entry
echo ""
green "Unified Stack 一键安装"
yellow "支持：Xray(VLESS+Reality)、sing-box(HY2/SS/ShadowTLS+SNI)、Tuic v5、Hysteria2 独立、WordPress、443 复用(Nginx Stream 或 ShadowTLS SNI)"

read -rp "是否使用【一键默认安装】(推荐)？回车=是 / n=否: " QUICK
if [[ -z "$QUICK" || "$QUICK" =~ ^[Yy]$ ]]; then
  STACK_MODE="$DEF_STACK"
  DOMAIN_BASE="$DEF_DOMAIN_BASE"
  DOMAIN_MAIN="$DEF_DOMAIN_MAIN"
  DOMAIN_V="$DEF_DOMAIN_V"
  DOMAIN_T="$DEF_DOMAIN_T"
  DOMAIN_R="$DEF_DOMAIN_R"
  EMAIL="$DEF_EMAIL"
  CERT_MODE="http"    # default http-01
  CF_GLOBAL_KEY=""; CF_TOKEN=""; CF_ACCOUNT_ID=""
  MUX_MODE="nginx"    # nginx stream
  ENABLE_WP="y"; ENABLE_TUIC="y"; ENABLE_HY2="y"
else
  read -rp "选择部署模式 [docker/systemd] (默认: $DEF_STACK): " STACK_MODE
  STACK_MODE=${STACK_MODE:-$DEF_STACK}

  read -rp "基础主域名(用于泛域，CF建议): (默认: $DEF_DOMAIN_BASE): " DOMAIN_BASE
  DOMAIN_BASE=${DOMAIN_BASE:-$DEF_DOMAIN_BASE}

  read -rp "站点域名(网站/反代): (默认: $DEF_DOMAIN_MAIN): " DOMAIN_MAIN
  DOMAIN_MAIN=${DOMAIN_MAIN:-$DEF_DOMAIN_MAIN}

  read -rp "VLESS 域名: (默认: $DEF_DOMAIN_V): " DOMAIN_V
  DOMAIN_V=${DOMAIN_V:-$DEF_DOMAIN_V}

  read -rp "Trojan 域名: (默认: $DEF_DOMAIN_T): " DOMAIN_T
  DOMAIN_T=${DOMAIN_T:-$DEF_DOMAIN_T}

  read -rp "Reality 伪装SNI域名(目标站，如 www.lovelive-anime.jp): (默认: www.lovelive-anime.jp): " REALITY_SNI
  REALITY_SNI=${REALITY_SNI:-www.lovelive-anime.jp}

  read -rp "邮箱(给 acme.sh 用): (默认: $DEF_EMAIL): " EMAIL
  EMAIL=${EMAIL:-$DEF_EMAIL}

  read -rp "证书模式 [http/cf] (默认: http): " CERT_MODE
  CERT_MODE=${CERT_MODE:-http}
  if [[ "$CERT_MODE" == "cf" ]]; then
    echo "Cloudflare 模式：可输入 Global API Key 或 API Token（优先 Token）"
    read -rp "Cloudflare API Token(留空则用 Global Key): " CF_TOKEN
    if [[ -z "$CF_TOKEN" ]]; then
      read -rp "Cloudflare Global API Key: " CF_GLOBAL_KEY
      read -rp "Cloudflare 账号邮箱(用于 Global Key): " EMAIL
    else
      read -rp "Cloudflare Account ID(部分DNS提供器要求，留空可不填): " CF_ACCOUNT_ID
    fi
  fi

  read -rp "443 复用模式 [nginx/shadowtls] (默认: nginx): " MUX_MODE
  MUX_MODE=${MUX_MODE:-nginx}

  read -rp "是否安装 WordPress [y/N] (默认: y): " ENABLE_WP
  ENABLE_WP=${ENABLE_WP:-y}
  read -rp "启用 Tuic v5 [y/N] (默认: y): " ENABLE_TUIC
  ENABLE_TUIC=${ENABLE_TUIC:-y}
  read -rp "启用 Hysteria2 独立端口 [y/N] (默认: y): " ENABLE_HY2
  ENABLE_HY2=${ENABLE_HY2:-y}
fi

# Derived defaults if unset in quick
REALITY_SNI=${REALITY_SNI:-www.lovelive-anime.jp}
DOMAIN_V=${DOMAIN_V:-"v.$DOMAIN_BASE"}
DOMAIN_T=${DOMAIN_T:-"t.$DOMAIN_BASE"}
DOMAIN_R=${DOMAIN_R:-"r.$DOMAIN_BASE"}

# Check ports if systemd (docker uses host too, still check)
require_bins ss
for P in 443 $PORT_REALITY 14443 15443 $PORT_SSBX $PORT_SING_HY2 10443; do
  check_port_free "$P" || { red "端口预检未通过；没有部署配置被写入。请释放端口后重试。"; exit 1; }
done
if [[ "$ENABLE_TUIC" =~ ^[Yy]$ ]]; then check_port_free "$PORT_TUIC" || { red "TUIC 端口预检失败；未执行部署。"; exit 1; }; fi
if [[ "$ENABLE_HY2" =~ ^[Yy]$ ]]; then check_port_free "$PORT_HY2" || { red "Hysteria2 端口预检失败；未执行部署。"; exit 1; }; fi

# Dependencies
require_bins curl wget openssl socat jq

# acme
if [[ ! -f "$DEF_TLS_REUSE_CERT" || ! -s "$DEF_TLS_REUSE_CERT" ]]; then
  yellow "开始安装/签发证书（acme.sh）..."
  install_acme
  if [[ "$CERT_MODE" == "cf" ]]; then
    issue_cert_cf
  else
    # 使用站点域名签发单域名证书；如需泛域可改为 CF 模式
    issue_cert_http
  fi
else
  green "检测到现有证书：$DEF_TLS_REUSE_CERT"
  setup_acme_cron
fi

if [[ "$STACK_MODE" == systemd ]]; then
  install_binaries_systemd
else
  install_docker_backend
fi
backup_deployment_state
if [[ "$STACK_MODE" == docker ]]; then ensure_wp_env || abort_install "Docker 数据库凭据未准备好。"; fi

# Credentials & IDs
UUID_VLESS=$(gen_uuid)
TROJAN_PWD=$(gen_b64_32)
SHADOWTLS_PWD=$(gen_b64_32)
SS2022_PWD=$(gen_b64_32)
HY2_OBFS=$(rand_hex8)
if command -v xray >/dev/null 2>&1; then
  X25519_OUTPUT="$(xray x25519 2>/dev/null)" || abort_install "Xray 无法生成 Reality 密钥。"
else
  X25519_OUTPUT="$(docker run --rm --entrypoint xray teddysun/xray x25519 2>/dev/null)" || abort_install "Docker Xray 容器无法生成 Reality 密钥。"
fi
REALITY_PRIV="$(awk -F': *' '/^Private(Key| key):/{print $2; exit}' <<<"$X25519_OUTPUT")"
REALITY_PUB="$(awk -F': *' '/^(Public key|Password( \(PublicKey\))?):/{print $2; exit}' <<<"$X25519_OUTPUT")"
[[ -n "$REALITY_PRIV" && -n "$REALITY_PUB" ]] || abort_install "无法从 Xray 输出解析对应的 Reality 私钥/公钥，停止部署。"
REALITY_SHORT=$(rand_hex8)

# Save a summary to file
umask 077
cat > "$CONF_DIR/secrets.env" <<ENV
UUID_VLESS="$UUID_VLESS"
TROJAN_PWD="$TROJAN_PWD"
SHADOWTLS_PWD="$SHADOWTLS_PWD"
SS2022_PWD="$SS2022_PWD"
HY2_OBFS="$HY2_OBFS"
REALITY_PRIV="$REALITY_PRIV"
REALITY_PUB="$REALITY_PUB"
REALITY_SHORT="$REALITY_SHORT"
ENV
chmod 600 "$CONF_DIR/secrets.env"

# Generate configs
gen_xray_config_systemd
gen_singbox_systemd
gen_tuic_systemd
gen_hysteria_yaml

# Nginx stream (for web + grpc reverse)
gen_nginx_stream_conf

# Install stack
if [[ "$STACK_MODE" == "systemd" ]]; then
  green "安装原生二进制与 systemd 单元..."
  validate_deployment_configs || abort_install "Xray、sing-box 或 Nginx 配置检测失败。"
  install_nginx_config || abort_install "Nginx 配置检测失败。"
  gen_services_systemd
  if [[ "$ENABLE_WP" =~ ^[Yy]$ ]]; then
    pkg_install php-cli php-mysql mariadb-client || abort_install "WordPress 依赖安装失败。"
    if [[ ! -f "$WWW_DIR/index.php" ]]; then
      local_wp_tmp=$(mktemp -d "$ROOT_DIR/run/wordpress.XXXXXX") || abort_install "无法建立 WordPress 临时目录。"
      curl -fsSL https://wordpress.org/latest.tar.gz -o "$local_wp_tmp/latest.tar.gz" || abort_install "WordPress 下载失败。"
      tar -xzf "$local_wp_tmp/latest.tar.gz" -C "$local_wp_tmp" --strip-components=1 || abort_install "WordPress 解包失败。"
      cp -an "$local_wp_tmp"/. "$WWW_DIR"/ || abort_install "WordPress 文件安装失败。"
      rm -rf "$local_wp_tmp"
    fi
  fi
  systemctl daemon-reload || abort_install "systemd daemon-reload 失败。"
  DEPLOYED_COMPONENTS="xray singbox nginx"
  [[ "$ENABLE_TUIC" =~ ^[Yy]$ ]] && DEPLOYED_COMPONENTS+=" tuic"
  [[ "$ENABLE_HY2" =~ ^[Yy]$ ]] && DEPLOYED_COMPONENTS+=" hysteria"
  if [[ "$ENABLE_WP" =~ ^[Yy]$ ]]; then
    DEPLOYED_COMPONENTS+=" mariadb"
    php_unit=$(systemctl list-unit-files --type=service --no-legend 2>/dev/null | awk '$1 ~ /^php.*-fpm\.service$/ {sub(/\.service$/, "", $1); print $1; exit}')
    [[ -z "$php_unit" ]] || DEPLOYED_COMPONENTS+=" php"
  fi
  read -r -a systemd_services <<<"$DEPLOYED_COMPONENTS"
  for service in "${systemd_services[@]}"; do
    case "$service" in singbox) service=sing-box ;; esac
    if systemctl enable "$service" && systemctl restart "$service" && systemctl is-active --quiet "$service"; then
      STARTED_SERVICES+=("$service")
    else
      for rollback_service in "${STARTED_SERVICES[@]}"; do systemctl stop "$rollback_service" || true; done
      abort_install "$service 启动或验证失败。"
    fi
  done

else
  green "准备 Docker Compose 部署..."
  gen_docker_compose
  validate_deployment_configs || abort_install "容器内 Xray、sing-box 或 Nginx 配置检测失败。"
  compose_cmd config -q || abort_install "Docker Compose 配置检测失败。"
  local_compose_services=(nginx xray singbox)
  [[ "$ENABLE_TUIC" =~ ^[Yy]$ ]] && local_compose_services+=(tuic)
  [[ "$ENABLE_HY2" =~ ^[Yy]$ ]] && local_compose_services+=(hysteria)
  DEPLOYED_COMPONENTS="xray singbox nginx"
  [[ "$ENABLE_TUIC" =~ ^[Yy]$ ]] && DEPLOYED_COMPONENTS+=" tuic"
  [[ "$ENABLE_HY2" =~ ^[Yy]$ ]] && DEPLOYED_COMPONENTS+=" hysteria"
  if [[ "$ENABLE_WP" =~ ^[Yy]$ ]]; then local_compose_services+=(mariadb php); DEPLOYED_COMPONENTS+=" mariadb php"; fi
  for service in "${local_compose_services[@]}"; do
    if compose_cmd up -d "$service" && { [[ "$service" == wp-init ]] || docker_service_running "$service"; }; then
      STARTED_CONTAINERS+=("$service")
    else
      for rollback_service in "${STARTED_CONTAINERS[@]}"; do compose_cmd stop "$rollback_service" >/dev/null 2>&1 || true; done
      abort_install "$service 容器启动或验证失败。"
    fi
  done
  if [[ "$ENABLE_WP" =~ ^[Yy]$ ]]; then
    compose_cmd up -d wp-init || abort_install "WordPress 初始化容器失败。"
    green "WordPress 将由 wp-init 容器自动拉取至 $WWW_DIR"
  fi
fi

record_stack_state

# README
write_readme

# Output
green "安装完成！"
echo "================= 摘要 ================="
echo "部署模式：$STACK_MODE"
echo "证书：$DEF_TLS_REUSE_CERT / $DEF_TLS_REUSE_KEY"
echo "443 复用：$MUX_MODE"
echo "域名：web=$DOMAIN_MAIN, vless=$DOMAIN_V, trojan=$DOMAIN_T, reality_sni=$REALITY_SNI"
echo "VLESS UUID: $UUID_VLESS"
echo "Trojan 密码: $TROJAN_PWD"
echo "Reality 公钥: $REALITY_PUB"
echo "Reality short_id: $REALITY_SHORT"
echo "ShadowTLS 密码: $SHADOWTLS_PWD"
echo "Shadowsocks(2022) 密码: $SS2022_PWD"
echo "HY2 obfs: $HY2_OBFS"
echo "配置目录：$CONF_DIR"
echo "docker-compose: $DC_FILE"
echo "README: $README"
echo "========================================"
echo ""
yellow "客户端示例（要点）："
echo "- VLESS Vision TLS: 连接 $DOMAIN_V:443，WS 路径 $WS_PATH；或 gRPC service=$VLESS_GRPC_SVC"
echo "- VLESS Reality: 连接 $DOMAIN_R:$PORT_REALITY, SNI=$REALITY_SNI, pubkey=$REALITY_PUB, short_id=$REALITY_SHORT, flow=xtls-rprx-vision"
echo "- Trojan TLS: 连接 $DOMAIN_T:443，WS 路径 $TWS_PATH；或 gRPC service=$TROJAN_GRPC_SVC"
echo "- ShadowTLS+SNI: 直连 443，根据 SNI 分流网站/Reality"
echo "- HY2 独立：$PORT_HY2/udp, 密码=$TROJAN_PWD"
echo "- Tuic v5：$PORT_TUIC/udp, uuid=$UUID_VLESS, password=$TROJAN_PWD"
echo ""
green "如需切换 443 复用（nginx <-> shadowtls），修改：$CONF_DIR/nginx_stream.conf 与 $CONF_DIR/sing-box.json，然后重启 nginx/sing-box。"
