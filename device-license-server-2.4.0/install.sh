#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

APP_DIR="/opt/device-license"
SERVICE_USER="device-license"
PYTHON_BIN="${PYTHON_BIN:-python3}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "ERROR: 请使用 root 运行"
  exit 1
fi

if ! command -v "${PYTHON_BIN}" >/dev/null 2>&1; then
  echo "ERROR: 未找到 ${PYTHON_BIN}"
  exit 1
fi

PY_VERSION="$("${PYTHON_BIN}" -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
PY_MAJOR="${PY_VERSION%%.*}"
PY_MINOR="${PY_VERSION##*.}"
if (( PY_MAJOR < 3 || (PY_MAJOR == 3 && PY_MINOR < 8) )); then
  echo "ERROR: 需要 Python 3.8 或更高版本，当前为 ${PY_VERSION}"
  exit 1
fi

if ! id "${SERVICE_USER}" >/dev/null 2>&1; then
  NOLOGIN="$(command -v nologin || true)"
  if [[ -z "${NOLOGIN}" ]]; then
    NOLOGIN="/bin/false"
  fi
  useradd --system --home-dir "${APP_DIR}" --shell "${NOLOGIN}" "${SERVICE_USER}"
fi

install -d -o root -g "${SERVICE_USER}" -m 0750 "${APP_DIR}"
install -d -o root -g "${SERVICE_USER}" -m 0750 "${APP_DIR}/config" "${APP_DIR}/keys" \
  "${APP_DIR}/data" "${APP_DIR}/records" "${APP_DIR}/logs" "${APP_DIR}/backup"

# Initialize the administrator-managed software allowlist only when it does not already exist.
if [[ ! -f "${APP_DIR}/config/software_catalog.json" ]]; then
  SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  install -o root -g "${SERVICE_USER}" -m 0640 \
    "${SOURCE_DIR}/license_server/software_catalog.json" "${APP_DIR}/config/software_catalog.json"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
install -d -o root -g root -m 0755 "${APP_DIR}/src"
cp -a "${SCRIPT_DIR}/license_server" "${APP_DIR}/src/"
rm -rf "${APP_DIR}/src/license_server/__pycache__"
install -m 0644 "${SCRIPT_DIR}/pyproject.toml" "${APP_DIR}/src/pyproject.toml"

"${PYTHON_BIN}" -m venv "${APP_DIR}/venv"
"${APP_DIR}/venv/bin/pip" install --upgrade pip
"${APP_DIR}/venv/bin/pip" install "${APP_DIR}/src"

cat > /usr/local/bin/dls <<EOF
#!/usr/bin/env bash
exec "${APP_DIR}/venv/bin/dls" --root "${APP_DIR}" "\$@"
EOF
chmod 0755 /usr/local/bin/dls

chown -R "${SERVICE_USER}:${SERVICE_USER}" "${APP_DIR}/config" "${APP_DIR}/keys" \
  "${APP_DIR}/data" "${APP_DIR}/records" "${APP_DIR}/logs" "${APP_DIR}/backup"
chmod 0700 "${APP_DIR}/keys" "${APP_DIR}/data" "${APP_DIR}/records" "${APP_DIR}/logs"

cat <<'EOF'
安装完成。

下一步：
  dls init
  dls server-keygen
  dls --help

注意：
- 服务器私钥位于 /opt/device-license/keys/ed25519-private.pem
- 私钥权限应保持 0600，仅授权服务账户/管理员可访问。
- 当前 2.4.0 Preview 12 的菜单返回行为保持不变。Preview 13 的菜单 8 软件管理使用 config/software_catalog.json 动态允许清单；升级时保留已有清单。
- Web 查询必须设置 DLS_WEB_USER / DLS_WEB_PASSWORD，并建议通过 HTTPS 反向代理访问。
- TEE/RPMB 硬件密钥保护、授权启动门禁、离线撤销同步、升级回退及标签打印仍属于后续阶段。
EOF
