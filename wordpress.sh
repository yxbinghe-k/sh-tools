#!/usr/bin/env bash
# Interactive WordPress installer. Uses configured distribution repositories and
# never overwrites existing sites, databases, proxy configurations, or runtimes.
set -Eeuo pipefail
IFS=$'\n\t'
umask 077
readonly STATE_DIR=/etc/wordpress-installer WEB_ROOT=/var/www
readonly RED='\033[31m' GREEN='\033[32m' YELLOW='\033[33m' BLUE='\033[36m' RESET='\033[0m'
say() { printf '%b%s%b\n' "$1" "$2" "$RESET"; }
die() { say "$RED" "$*" >&2; exit 1; }
confirm() { local answer; read -r -p "$1 [y/N] " answer; [[ "$answer" =~ ^[Yy]$ ]]; }
(( EUID == 0 )) || die '请以 root 运行。'
(( $# == 0 )) || die '本脚本仅提供交互式菜单，不接受操作参数。'
[[ -r /etc/os-release ]] || die '无法识别发行版。'
# shellcheck disable=SC1091
. /etc/os-release
OS_ID=${ID:-unknown}
if command -v apt-get >/dev/null 2>&1; then PM=apt
elif command -v dnf >/dev/null 2>&1; then PM=dnf
elif command -v yum >/dev/null 2>&1; then PM=yum
elif command -v zypper >/dev/null 2>&1; then PM=zypper
elif command -v apk >/dev/null 2>&1; then PM=apk
else die "不支持 $OS_ID：需要 APT、DNF/YUM、Zypper 或 APK。"; fi
if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then SM=systemd
elif command -v rc-service >/dev/null 2>&1; then SM=openrc
else die '需要 systemd 或 OpenRC 服务管理器。'; fi

pkg_install() {
    case "$PM" in
      apt) DEBIAN_FRONTEND=noninteractive apt-get update; DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$@";;
      dnf) dnf install -y "$@";; yum) yum install -y "$@";;
      zypper) zypper --non-interactive install "$@";; apk) apk add "$@";;
    esac
}
package_group() {
    case "$PM:$1" in
      apt:base) echo 'nginx php-fpm php-cli php-curl php-gd php-mbstring php-xml php-zip php-intl php-mysql php-pgsql curl ca-certificates tar jq';;
      apt:mariadb) echo 'mariadb-server';; apt:mysql) [[ "$OS_ID" == ubuntu || "$OS_ID" == linuxmint ]] || die '此 APT 发行版的默认 MySQL 包实际指向 MariaDB；请选择 MariaDB。'; echo 'mysql-server';; apt:postgres) echo 'postgresql postgresql-contrib';;
      dnf:base|yum:base) echo 'nginx php-fpm php-cli php-curl php-gd php-mbstring php-xml php-zip php-intl php-mysqlnd php-pgsql curl ca-certificates tar jq';;
      dnf:mariadb|yum:mariadb) echo 'mariadb-server';; dnf:mysql|yum:mysql) echo 'community-mysql-server';; dnf:postgres|yum:postgres) echo 'postgresql-server postgresql-contrib';;
      zypper:base) echo 'nginx php8-fpm php8-cli php8-curl php8-gd php8-mbstring php8-xmlreader php8-zip php8-intl php8-mysql php8-pgsql curl ca-certificates tar jq';;
      zypper:mariadb) echo 'mariadb';; zypper:mysql) echo 'mysql-community-server';; zypper:postgres) echo 'postgresql-server postgresql-contrib';;
      apk:base)
        local apk_php
        apk_php=$(apk search -q 'php*-fpm' 2>/dev/null | sed -E 's/-fpm$//' | grep -E '^php[0-9]{2}$' | sort -V | tail -n1)
        [[ "$apk_php" =~ ^php[0-9]{2}$ ]] || die '未能从当前 APK 仓库发现 PHP-FPM 版本。'
        echo "nginx $apk_php ${apk_php}-fpm ${apk_php}-cli ${apk_php}-curl ${apk_php}-gd ${apk_php}-mbstring ${apk_php}-xml ${apk_php}-zip ${apk_php}-intl ${apk_php}-mysqli ${apk_php}-pdo_mysql ${apk_php}-pgsql curl ca-certificates tar jq";;
      apk:mariadb) echo 'mariadb mariadb-client';; apk:mysql) die 'APK 后端请选 MariaDB。';; apk:postgres) echo 'postgresql postgresql-contrib';;
      *) die "未映射的软件包组 $PM/$1";;
    esac
}
service_action() {
    local action=$1 unit=$2
    if [[ "$SM" == systemd ]]; then systemctl "$action" "$unit"
    else case "$action" in enable) rc-update add "$unit" default;; start|stop|restart|reload) rc-service "$unit" "$action";; esac; fi
}
service_active() { if [[ "$SM" == systemd ]]; then systemctl is-active --quiet "$1"; else rc-service "$1" status >/dev/null 2>&1; fi; }
find_fpm_unit() {
    if [[ "$SM" == systemd ]]; then systemctl list-unit-files --type=service --no-legend 2>/dev/null | awk '$1 ~ /php.*fpm.*service$/ {print $1; exit}'
    else for unit in php-fpm php-fpm86 php-fpm85 php-fpm84 php-fpm83 php-fpm82 php-fpm81; do [[ -x "/etc/init.d/$unit" ]] && { echo "$unit"; return; }; done; fi
}
find_fpm_socket() {
    local sock
    for sock in /run/php/php*-fpm.sock /var/run/php-fpm/www.sock /run/php-fpm/www.sock /run/php*/php-fpm.sock /run/php-fpm*.sock; do [[ -S "$sock" ]] && { echo "$sock"; return; }; done
    return 1
}

install_wordpress() {
    local mode=$1 domain root dbtype proxy_items dbname dbuser dbpass fpm_unit socket web_user stage conf conf_dir tls_cert tls_key db_unit item proxy_location proxy_config proxy_data proxy_port proxy_path proxy_listen proxy_upstream wp_version wp_url
    local -a selected_proxy=()
    proxy_items='' proxy_location='' proxy_config='' proxy_data='' proxy_port='' proxy_path='' proxy_listen='' proxy_upstream='' stage=''
    read -r -p '站点域名：' domain
    [[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ && "$domain" != *..* ]] || die '域名无效。'
    root="$WEB_ROOT/$domain"; [[ ! -e "$root" ]] || die "站点目录已存在，拒绝覆盖：$root"
    printf '\n数据库：1) MariaDB  2) MySQL  3) PostgreSQL（实验性，需社区适配层）\n'
    read -r -p '选择数据库 [1-3]：' dbtype
    case "$dbtype" in
      1) dbtype=mariadb;; 2) dbtype=mysql;;
      3)
        dbtype=postgres
        say "$YELLOW" 'PostgreSQL 通过 PG4WP v3 社区适配层接入。上游测试记录为 WordPress 6.5.3/6.4.3；当前最新版兼容性未验证。'
        confirm '继续使用实验性的 PostgreSQL + PG4WP 接入？' || return 0
        printf '\nWordPress 版本：1) 6.5.3（PG4WP 测试版本）  2) 6.4.3（PG4WP 测试版本）  3) 当前最新版（推荐）\n'
        read -r -p '选择版本 [1-3]：' wp_version
        case "$wp_version" in
          1) wp_version=6.5.3; wp_url=https://wordpress.org/wordpress-6.5.3.tar.gz;;
          2) wp_version=6.4.3; wp_url=https://wordpress.org/wordpress-6.4.3.tar.gz;;
          3) wp_version=latest; wp_url=https://wordpress.org/latest.tar.gz;;
          *) die '无效 WordPress 版本选项。';;
        esac
        if [[ "$wp_version" != latest ]]; then
          say "$RED" "WordPress $wp_version 是旧版，安全更新已由后续分支版本提供；此选项仅建议隔离兼容性测试，不能直接用于公网生产。"
          confirm "确认继续安装旧版 WordPress $wp_version？" || return 0
        fi
        ;;
      *) die '无效数据库选择。';;
    esac
    [[ "$dbtype" == postgres ]] || { wp_version=latest; wp_url=https://wordpress.org/latest.tar.gz; }
    proxy_items=''
    if [[ "$mode" == full ]]; then
      printf '\n代理组件（可多选）：1)复用现有 V2Ray/Xray WebSocket 入站并共享 HTTPS 端口 2)安装 sing-box 3)安装 Mihomo\n'
      read -r -p '选择（空格分隔）：' proxy_items
      say "$BLUE" '共享端口方案：Nginx :443 TLS 为唯一公网入口，代理后端应只监听 127.0.0.1 并由路径转发；本版不改写既有代理配置。'
    fi
    read -r -p 'HTTPS 证书完整路径（留空则仅 HTTP）：' tls_cert; tls_key=''
    if [[ -n "$tls_cert" ]]; then
      [[ "$tls_cert" != *[$'\n\r\t ']* && -f "$tls_cert" ]] || die '证书路径无效或文件不存在。'
      read -r -p '证书私钥完整路径：' tls_key
      [[ "$tls_key" != *[$'\n\r\t ']* && -f "$tls_key" ]] || die '私钥路径无效或文件不存在。'
    fi
    if [[ "$mode" == full && -n "$proxy_items" ]]; then
      IFS=' ' read -r -a selected_proxy <<< "$proxy_items"
      for item in "${selected_proxy[@]}"; do [[ "$item" =~ ^[123]$ ]] || die "无效代理选项：$item"; done
      [[ " $proxy_items " != *' 1 '* || -n "$tls_cert" ]] || die '复用 V2Ray/Xray WebSocket 必须启用 HTTPS。'
    fi
    say "$YELLOW" "将使用 $PM 已配置软件源中的当前候选版本，不固定旧 PHP 版本、不降级、不添加第三方软件源。"
    confirm '继续安装？' || return 0
    local -a base_pkgs db_pkgs
    IFS=' ' read -r -a base_pkgs <<< "$(package_group base)"; IFS=' ' read -r -a db_pkgs <<< "$(package_group "$dbtype")"
    pkg_install "${base_pkgs[@]}" "${db_pkgs[@]}"
    conf_dir=/etc/nginx/conf.d; [[ -d "$conf_dir" ]] || conf_dir=/etc/nginx/http.d
    conf="$conf_dir/wordpress-${domain}.conf"
    [[ ! -e "$root" && ! -L "$root" ]] || die "站点目录已存在，拒绝覆盖：$root"
    [[ ! -e "$conf" && ! -L "$conf" ]] || die "Nginx 配置已存在，拒绝覆盖：$conf"
    if [[ "$mode" == full && " $proxy_items " == *' 1 '* ]]; then
      if [[ -f /usr/local/etc/xray/config.json ]]; then proxy_config=/usr/local/etc/xray/config.json
      elif [[ -f /etc/v2ray/config.json ]]; then proxy_config=/etc/v2ray/config.json
      else die '未找到现有 Xray/V2Ray 配置。'; fi
        proxy_data=$(jq -r '[.inbounds[]? | select(.streamSettings.network == "ws") | select(.listen == "127.0.0.1" or .listen == "::1") | [.port, .streamSettings.wsSettings.path, .listen] | @tsv][0] // empty' "$proxy_config")
      [[ -n "$proxy_data" ]] || die '未找到仅监听回环地址的 WebSocket 入站；不会暴露现有代理端口。'
        IFS=$'\t' read -r proxy_port proxy_path proxy_listen <<< "$proxy_data"
      [[ "$proxy_port" =~ ^[0-9]{1,5}$ ]] && (( proxy_port > 0 && proxy_port < 65536 )) || die '代理入站端口无效。'
      [[ "$proxy_path" =~ ^/[A-Za-z0-9._~/-]+$ && "$proxy_path" != *..* ]] || die '代理 WebSocket path 不符合安全格式。'
        proxy_upstream=127.0.0.1; [[ "$proxy_listen" == ::1 ]] && proxy_upstream='[::1]'
      proxy_location=$(cat <<NGINX
    location = $proxy_path {
        proxy_pass http://$proxy_upstream:$proxy_port;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }
NGINX
)
    fi
    fpm_unit=$(find_fpm_unit); [[ -n "$fpm_unit" ]] || die '找不到 PHP-FPM 服务单元；未继续写入站点。'
    web_user=www-data; [[ "$PM" == dnf || "$PM" == yum || "$PM" == zypper ]] && web_user=nginx
    service_action enable "$fpm_unit" || true; service_action start "$fpm_unit"
    php -r 'exit(version_compare(PHP_VERSION, "8.3.0", ">=") ? 0 : 1);' || die '当前软件源的 PHP 低于 WordPress 推荐安全基线 8.3；未部署站点。升级发行版或启用可信的新版软件源后重试。'
    if [[ "$dbtype" == postgres ]]; then
      db_unit=postgresql
      if [[ "$PM" == dnf || "$PM" == yum || "$PM" == zypper ]]; then
        if command -v postgresql-setup >/dev/null 2>&1 && [[ ! -s /var/lib/pgsql/data/PG_VERSION ]]; then postgresql-setup --initdb; fi
      elif [[ "$PM" == apk && ! -s /var/lib/postgresql/data/PG_VERSION ]]; then
        install -d -o postgres -g postgres /var/lib/postgresql/data
        su postgres -s /bin/sh -c 'initdb -D /var/lib/postgresql/data'
      fi
      service_action enable "$db_unit" || true; service_action start "$db_unit"
      command -v psql >/dev/null 2>&1 || die 'PostgreSQL 客户端未安装。'
      dbuser="wp$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"; dbname="$dbuser"; dbpass=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
      runuser -u postgres -- psql -v ON_ERROR_STOP=1 -v role_name="$dbuser" -v db_name="$dbname" -v role_password="$dbpass" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'role_name', :'role_password') \gexec
SELECT format('CREATE DATABASE %I OWNER %I ENCODING %L TEMPLATE template0', :'db_name', :'role_name', 'UTF8') \gexec
SQL
      curl --fail --location --proto '=https' --tlsv1.2 --retry 3 -o "$stage/pg4wp.tar.gz" https://github.com/PostgreSQL-For-Wordpress/postgresql-for-wordpress/archive/refs/tags/v3.tar.gz
      tar -tzf "$stage/pg4wp.tar.gz" >/dev/null || die 'PG4WP 下载包校验失败。'
      if tar -tzf "$stage/pg4wp.tar.gz" | awk '/^\// || /(^|\/)\.\.(\/|$)/ { bad=1 } END { exit bad }'; then :; else die 'PG4WP 包含不安全路径。'; fi
      mkdir -p "$stage/pg4wp-src"; tar -xzf "$stage/pg4wp.tar.gz" -C "$stage/pg4wp-src"
      pg4wp_dir=$(find "$stage/pg4wp-src" -type f -path '*/pg4wp/core.php' -print -quit | sed 's#/core.php$##')
      [[ -n "$pg4wp_dir" && -f "$pg4wp_dir/db.php" ]] || die 'PG4WP v3 包结构不符合预期。'
    else
      [[ "$dbtype" == mariadb ]] && db_unit=mariadb || db_unit=mysql
      if [[ "$PM" == apk && ! -d /var/lib/mysql/mysql ]]; then mariadb-install-db --user=mysql --datadir=/var/lib/mysql; fi
      service_action enable "$db_unit" || true; service_action start "$db_unit"
      db_version=$(mysql -Nse 'SELECT VERSION()' | sed 's/-.*//')
      if [[ "$dbtype" == mariadb ]]; then required_db_version=10.11.0; else required_db_version=8.4.0; fi
      CHECK_DB_VERSION=$db_version REQUIRED_DB_VERSION=$required_db_version php -r 'exit(version_compare(getenv("CHECK_DB_VERSION"), getenv("REQUIRED_DB_VERSION"), ">=") ? 0 : 1);' || die "当前数据库版本 $db_version 低于安全推荐值 $required_db_version；未部署站点。"
    fi
    service_action enable nginx || true; service_action start nginx
    socket=$(find_fpm_socket) || die 'PHP-FPM 未创建可识别的 Unix socket。'
    [[ ! -L "$STATE_DIR" ]] || die '状态目录是符号链接，拒绝写入。'
    mkdir -p "$STATE_DIR" "$WEB_ROOT"; chown root:root "$STATE_DIR"; chmod 700 "$STATE_DIR"
    if [[ -e "$STATE_DIR/managed-sites" || -L "$STATE_DIR/managed-sites" ]]; then
      [[ -f "$STATE_DIR/managed-sites" && ! -L "$STATE_DIR/managed-sites" && -O "$STATE_DIR/managed-sites" && "$(stat -c '%a' "$STATE_DIR/managed-sites")" == 600 ]] || die '已有状态清单权限/类型不安全，拒绝修改。'
    else install -o root -g root -m 600 /dev/null "$STATE_DIR/managed-sites"; fi
    stage=$(mktemp -d "$WEB_ROOT/.wordpress-stage.XXXXXX")
    trap '[[ -n "$stage" && -d "$stage" ]] && rm -rf -- "$stage"' EXIT
    curl --fail --location --proto '=https' --tlsv1.2 --retry 3 -o "$stage/wp.tar.gz" "$wp_url"
    tar -tzf "$stage/wp.tar.gz" >/dev/null || die 'WordPress 压缩包校验失败。'
    if tar -tzf "$stage/wp.tar.gz" | awk '/^\// || /(^|\/)\.\.(\/|$)/ { bad=1 } END { exit bad }'; then :; else die 'WordPress 压缩包包含不安全路径。'; fi
    tar -xzf "$stage/wp.tar.gz" -C "$stage"; [[ -f "$stage/wordpress/wp-config-sample.php" ]] || die 'WordPress 包结构异常。'
    if find "$stage/wordpress" -type l -print -quit | grep -q .; then die 'WordPress 包包含符号链接，拒绝按默认权限部署。'; fi
    if [[ "$dbtype" != postgres ]]; then
    dbuser="wp$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"; dbname="$dbuser"; dbpass=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
    mysqladmin ping >/dev/null 2>&1 || die '数据库服务未就绪。'
    mysql -uroot <<SQL
CREATE DATABASE IF NOT EXISTS \`$dbname\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '$dbuser'@'localhost' IDENTIFIED BY '$dbpass';
GRANT ALL PRIVILEGES ON \`$dbname\`.* TO '$dbuser'@'localhost';
FLUSH PRIVILEGES;
SQL
    else
      mkdir -p "$stage/wordpress/wp-content/pg4wp"
      cp -a "$pg4wp_dir/." "$stage/wordpress/wp-content/pg4wp/"
      install -m 644 "$pg4wp_dir/db.php" "$stage/wordpress/wp-content/db.php"
    fi
    mkdir -p "$stage/site"; cp -a "$stage/wordpress/." "$stage/site/"; cp "$stage/site/wp-config-sample.php" "$stage/site/wp-config.php"
    DB_NAME_VALUE=$dbname DB_USER_VALUE=$dbuser DB_PASS_VALUE=$dbpass DB_HOST_VALUE=$([[ "$dbtype" == postgres ]] && echo 127.0.0.1 || echo localhost) php -r '
      $f=$argv[1]; $s=file_get_contents($f);
      foreach (["database_name_here"=>getenv("DB_NAME_VALUE"),"username_here"=>getenv("DB_USER_VALUE"),"password_here"=>getenv("DB_PASS_VALUE"),"localhost"=>getenv("DB_HOST_VALUE")] as $a=>$b) $s=str_replace("\x27$a\x27", var_export($b,true),$s);
      $s=str_replace("\x27utf8\x27", "\x27utf8mb4\x27", $s);
      foreach (["AUTH_KEY","SECURE_AUTH_KEY","LOGGED_IN_KEY","NONCE_KEY","AUTH_SALT","SECURE_AUTH_SALT","LOGGED_IN_SALT","NONCE_SALT"] as $key) {
        $salt=bin2hex(random_bytes(48));
        $s=preg_replace("/(define\\(\\s*\x27".$key."\x27\\s*,\\s*)\x27[^\x27]*\x27/", "$1".var_export($salt,true), $s, 1);
      }
      if (file_put_contents($f,$s)===false) exit(1);
    ' "$stage/site/wp-config.php" || die '写入 WordPress 配置失败。'
    mv "$stage/site" "$root"; stage=''; trap - EXIT
    chown -R root:"$web_user" "$root"
    find "$root" -type d -exec chmod 755 {} +; find "$root" -type f -exec chmod 644 {} +
    chown -R "$web_user":"$web_user" "$root/wp-content"; chmod 755 "$root/wp-content"
    chmod 640 "$root/wp-config.php"
    mkdir -p "$conf_dir"
    if [[ -n "$tls_cert" ]]; then
      cat > "$conf" <<NGINX
server { listen 80; server_name $domain; return 301 https://\$host\$request_uri; }
server {
    listen 443 ssl http2; server_name $domain; ssl_certificate $tls_cert; ssl_certificate_key $tls_key;
    root $root; index index.php;
$proxy_location
    location / { try_files \$uri \$uri/ /index.php?\$args; }
    location ~ \.php\$ { try_files \$uri =404; include fastcgi_params; fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name; fastcgi_pass unix:$socket; }
    location ~* /(\.git|wp-config\.php) { deny all; }
}
NGINX
    else
      cat > "$conf" <<NGINX
server {
    listen 80; server_name $domain; root $root; index index.php;
$proxy_location
    location / { try_files \$uri \$uri/ /index.php?\$args; }
    location ~ \.php\$ { try_files \$uri =404; include fastcgi_params; fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name; fastcgi_pass unix:$socket; }
    location ~* /(\.git|wp-config\.php) { deny all; }
}
NGINX
    fi
    if ! nginx -t; then rm -f "$conf"; die 'Nginx 配置校验失败，已移除本次新增配置。'; fi
    if ! service_action reload nginx; then rm -f "$conf"; nginx -t || true; die 'Nginx 重载失败，已移除新增配置。'; fi
    sha=$(sha256sum "$conf" | awk '{print $1}'); printf '%s|%s\n' "$conf" "$sha" >> "$STATE_DIR/managed-sites"
    if [[ -n "$proxy_config" ]]; then proxy_sha=$(sha256sum "$proxy_config" | awk '{print $1}'); printf '%s|%s\n' "$proxy_config" "$proxy_sha" >> "$STATE_DIR/managed-sites"; fi
    chmod 600 "$STATE_DIR/managed-sites"
    say "$GREEN" "WordPress 已部署：$domain；凭据在受限权限的 wp-config.php。"
    [[ -n "$tls_cert" ]] || say "$YELLOW" '当前仅启用 HTTP；正式公网使用前请配置有效 HTTPS。'
    if [[ "$mode" == full && -n "$proxy_items" ]]; then
      local -a proxy_packages=()
      for item in "${selected_proxy[@]}"; do
        case "$item" in
          1) say "$BLUE" '保留现有 V2Ray/Xray 配置。';;
          2) proxy_packages+=(sing-box);;
          3) proxy_packages+=(mihomo);;
          *) die "无效代理选项：$item";;
        esac
      done
      if ((${#proxy_packages[@]})); then
        say "$YELLOW" '代理组件只使用当前发行版软件源，不添加第三方软件源；若源中没有对应包，脚本会保留已完成的 WordPress 安装并报告。'
        for item in "${proxy_packages[@]}"; do
          if ! pkg_install "$item"; then say "$YELLOW" "$item 未能从当前软件源安装，请按上游文档单独审查安装方式。"; fi
        done
      fi
      say "$YELLOW" '现有 V2Ray/Xray WebSocket 仅按已校验路径接入 Nginx；sing-box/Mihomo 只完成软件包安装，未生成新入站或公网路径。'
    fi
}

status_check() {
    local manifest="$STATE_DIR/managed-sites" conf expected actual drift=0
    if [[ -L "$manifest" ]]; then
      say "$YELLOW" '状态清单是符号链接，拒绝读取。'; drift=1
    elif [[ -f "$manifest" && -O "$manifest" && "$(stat -c '%a' "$manifest" 2>/dev/null)" == 600 ]]; then
      while IFS='|' read -r conf expected; do
        [[ -n "$conf" ]] || continue; actual=missing; [[ -f "$conf" ]] && actual=$(sha256sum "$conf" | awk '{print $1}')
        if [[ "$actual" == "$expected" ]]; then printf '配置匹配：%s\n' "$conf"; else printf '配置漂移：%s\n' "$conf"; drift=1; fi
      done < "$manifest"
    elif [[ -e "$manifest" ]]; then say "$YELLOW" '状态清单权限或所有者不安全，拒绝读取。'; drift=1
    else say "$YELLOW" '没有保存的站点意图，只执行只读检查。'; fi
    if command -v nginx >/dev/null 2>&1; then nginx -t 2>&1 || drift=1; fi
    service_active nginx && echo 'Nginx: active' || echo 'Nginx: inactive'
    if (( drift )); then say "$YELLOW" '检测到漂移；为避免覆盖人工改动，只报告并要求人工审阅。'
    elif confirm 'Nginx 停止时是否尝试启动（仅配置校验通过时）？'; then
      if nginx -t && ! service_active nginx; then service_action start nginx && service_active nginx && say "$GREEN" 'Nginx 启动并验证成功。' || say "$RED" '启动或验证失败，请检查服务日志。'; fi
    fi
}
help_text() {
    cat <<'HELP'
兼容包管理器：APT、DNF/YUM、Zypper、APK；服务管理器：systemd、OpenRC。
PHP 使用当前配置软件源中的候选版本，不钉死旧版本、不降级、不静默添加第三方源；部署会拒绝低于 PHP 8.3、MariaDB 10.11 或 MySQL 8.4 的版本。
MariaDB/MySQL 是原生支持数据库；PostgreSQL 通过 PG4WP v3 接入时可选上游测试过的 WordPress 6.5.3、6.4.3 或当前最新版。旧版仅建议隔离测试，不应直接用于公网生产；最新版兼容性尚未获上游验证。
Nginx :443 是共享 HTTPS 入口设计；本版不会改写现有 V2Ray/Xray/sing-box 入站配置。Mihomo 不会配置成公网服务。
脚本不会删除既有站点、数据库或代理配置。仅现有回环监听的 V2Ray/Xray WebSocket 可自动按路径接入 Nginx；新装 sing-box/Mihomo 不会自动生成公网入站。
HELP
}
while true; do
  printf '\n=== WordPress 安装与维护 ===\n系统：%s (%s) | 包管理：%s | 服务管理：%s\n' "${PRETTY_NAME:-$OS_ID}" "$OS_ID" "$PM" "$SM"
  printf ' 1) 仅安装 WordPress\n 2) 完整安装（WordPress + 可选代理组合）\n 3) 状态检查 / 安全修复\n 4) 兼容性与安全说明\n 0) 退出\n'
  read -r -p '请选择：' action
  case "$action" in 1) install_wordpress wordpress;; 2) install_wordpress full;; 3) status_check;; 4) help_text;; 0) exit 0;; *) say "$RED" '无效选择。';; esac
done
