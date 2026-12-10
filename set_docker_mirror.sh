#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
readonly DAEMON_JSON_PATH=/etc/docker/daemon.json
readonly DEFAULT_MIRRORS=(https://hub.geekery.cn https://ghcr.geekery.cn https://quay.geekery.cn https://gcr.geekery.cn)

if (( $# )); then echo "此脚本为交互式工具，不接受参数。请直接运行 sudo bash $0" >&2; exit 2; fi
if [[ ! -t 0 ]]; then echo "请在交互式终端运行此脚本。" >&2; exit 2; fi
if (( EUID != 0 )); then echo "请使用 root 或 sudo 运行。" >&2; exit 1; fi
command -v dockerd >/dev/null 2>&1 || { echo "缺少 dockerd，请先安装 Docker。" >&2; exit 1; }

if command -v python3 >/dev/null 2>&1; then JSON_BACKEND=python3
elif command -v jq >/dev/null 2>&1; then JSON_BACKEND=jq
else echo "需要 python3 或 jq 来处理 JSON，请安装其中之一后重试。" >&2; exit 1
fi

OS_NAME=unknown
if [[ -r /etc/os-release ]]; then
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_NAME=${PRETTY_NAME:-${ID:-unknown}}
fi
if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then SERVICE_MANAGER=systemd
elif command -v rc-service >/dev/null 2>&1; then SERVICE_MANAGER=openrc
elif command -v service >/dev/null 2>&1; then SERVICE_MANAGER=service
else echo "未找到 systemd、OpenRC 或 service，无法重启 Docker。" >&2; exit 1
fi

echo "Docker 镜像源配置助手"
echo "系统: $OS_NAME；服务管理器: $SERVICE_MANAGER；JSON 工具: $JSON_BACKEND"
CURRENT_MIRRORS=()
if [[ -e "$DAEMON_JSON_PATH" ]]; then
  if [[ "$JSON_BACKEND" == python3 ]]; then
    if ! CURRENT_MIRROR_TEXT=$(python3 - "$DAEMON_JSON_PATH" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as stream:
    config = json.load(stream)
if not isinstance(config, dict):
    raise SystemExit("daemon.json 顶层必须是 JSON 对象")
mirrors = config.get("registry-mirrors", [])
if not isinstance(mirrors, list) or any(not isinstance(value, str) or "\n" in value or "\r" in value for value in mirrors):
    raise SystemExit("registry-mirrors 必须是单行字符串数组")
for value in mirrors:
    print(value)
PY
    ); then echo "无法读取或校验 daemon.json，未作修改。" >&2; exit 1; fi
  else
    jq -e 'type == "object" and ((has("registry-mirrors") | not) or (.["registry-mirrors"] | type == "array" and all(.[]; type == "string" and (contains("\n") | not) and (contains("\r") | not))))' "$DAEMON_JSON_PATH" >/dev/null || { echo "daemon.json 无效或 registry-mirrors 格式错误。" >&2; exit 1; }
    CURRENT_MIRROR_TEXT=$(jq -r '."registry-mirrors" // [] | .[]' "$DAEMON_JSON_PATH")
  fi
  if [[ -n "$CURRENT_MIRROR_TEXT" ]]; then mapfile -t CURRENT_MIRRORS <<< "$CURRENT_MIRROR_TEXT"; fi
fi

echo "当前配置的镜像源："
if (( ${#CURRENT_MIRRORS[@]} == 0 )); then
  echo "  （无）"
else
  for i in "${!CURRENT_MIRRORS[@]}"; do printf '  %d) %q\n' "$((i+1))" "${CURRENT_MIRRORS[$i]}"; done
fi
echo "1) 添加内置镜像源"
echo "2) 自定义补充镜像源"
echo "3) 按编号删除失效/不需要的镜像源"
echo "4) 检查 Docker 当前生效镜像源，并在漂移时自愈"
echo "q) 退出"
read -r -p "请选择 [1]: " choice
choice=${choice:-1}
OPERATION=add
case "$choice" in
  1) MIRRORS=("${DEFAULT_MIRRORS[@]}") ;;
  2) read -r -p "输入一个或多个 http(s) 地址，以逗号分隔: " mirror_input; IFS=',' read -r -a MIRRORS <<< "$mirror_input" ;;
  3)
    if (( ${#CURRENT_MIRRORS[@]} == 0 )); then echo "当前没有可删除的镜像源。"; exit 0; fi
    OPERATION=remove
    read -r -p "输入要删除的编号（逗号分隔，或输入 all 删除全部）: " remove_input
    if [[ "$remove_input" == all ]]; then
      MIRRORS=("${CURRENT_MIRRORS[@]}")
    else
      IFS=',' read -r -a remove_indexes <<< "$remove_input"
      MIRRORS=()
      declare -A SEEN_INDEXES=()
      for raw_index in "${remove_indexes[@]}"; do
        raw_index="${raw_index//[[:space:]]/}"
        [[ "$raw_index" =~ ^[0-9]+$ ]] || { echo "编号无效: $raw_index" >&2; exit 2; }
        index=$((10#$raw_index))
        (( index >= 1 && index <= ${#CURRENT_MIRRORS[@]} )) || { echo "编号超出范围: $raw_index" >&2; exit 2; }
        if [[ -z "${SEEN_INDEXES[$index]+x}" ]]; then
          MIRRORS+=("${CURRENT_MIRRORS[$((index-1))]}")
          SEEN_INDEXES[$index]=1
        fi
      done
    fi
    ;;
  4)
    OPERATION=repair
    MIRRORS=("${CURRENT_MIRRORS[@]}")
    if command -v docker >/dev/null 2>&1; then
      if ACTIVE_MIRROR_TEXT=$(docker info --format '{{range .RegistryConfig.Mirrors}}{{println .}}{{end}}' 2>/dev/null); then
        EXPECTED_MIRROR_TEXT="$(printf '%s\n' "${CURRENT_MIRRORS[@]}")"
        if [[ "$ACTIVE_MIRROR_TEXT" == "$EXPECTED_MIRROR_TEXT" ]]; then
          echo "daemon.json 与 Docker 当前生效的镜像源一致，无需自愈。"
          exit 0
        fi
        echo "检测到 Docker 当前生效配置与 daemon.json 不一致。"
      else
        echo "Docker daemon 当前不可查询；将尝试重新应用配置并启动服务。"
      fi
    else
      echo "未找到 docker 客户端，无法读取 daemon 当前状态；只能校验配置文件并重新启动服务。"
    fi
    read -r -p "自愈会重启 Docker，可能短暂中断容器。确认请输入 REPAIR：" repair_confirm
    [[ "$repair_confirm" == REPAIR ]] || { echo "已取消自愈，系统未修改。"; exit 0; }
    ;;
  q|Q) echo "已退出。"; exit 0 ;;
  *) echo "选项无效，未修改系统。" >&2; exit 2 ;;
esac
if [[ "$OPERATION" != repair ]]; then (( ${#MIRRORS[@]} )) || { echo "没有提供镜像地址。" >&2; exit 2; }; fi
if [[ "$OPERATION" == add ]]; then
  for i in "${!MIRRORS[@]}"; do
    mirror=${MIRRORS[$i]}
    mirror="${mirror#"${mirror%%[![:space:]]*}"}"
    mirror="${mirror%"${mirror##*[![:space:]]}"}"
    [[ "$mirror" =~ ^https?://[[:alnum:]._-]+(:[0-9]{1,5})?(/[^[:space:]]*)?$ ]] || { echo "镜像地址格式无效: $mirror" >&2; exit 2; }
    MIRRORS[$i]=$mirror
  done
  unique_mirrors=()
  declare -A SEEN_MIRRORS=()
  for mirror in "${MIRRORS[@]}"; do
    if [[ -z "${SEEN_MIRRORS[$mirror]+x}" ]]; then unique_mirrors+=("$mirror"); SEEN_MIRRORS[$mirror]=1; fi
  done
  MIRRORS=("${unique_mirrors[@]}")
  missing=()
  for mirror in "${MIRRORS[@]}"; do
    present=false
    for current_mirror in "${CURRENT_MIRRORS[@]}"; do
      if [[ "$current_mirror" == "$mirror" ]]; then present=true; break; fi
    done
    [[ "$present" == true ]] || missing+=("$mirror")
  done
  if (( ${#missing[@]} == 0 )); then echo "所选镜像源已全部存在，无需修改。"; exit 0; fi
  MIRRORS=("${missing[@]}")
fi

case "$OPERATION" in
  add) echo "将添加以下镜像源：" ;;
  remove) echo "将删除以下镜像源：" ;;
  repair) echo "将保留 daemon.json 中的全部镜像源并重新应用：" ;;
esac
for mirror in "${MIRRORS[@]}"; do echo "  - $mirror"; done
echo "配置文件: $DAEMON_JSON_PATH"
echo "重启 Docker 时，运行中的容器可能短暂中断。"
if [[ "$OPERATION" != repair ]]; then
  read -r -p "继续并备份现有配置？[y/N]: " confirm
  [[ "$confirm" =~ ^[Yy]$ ]] || { echo "已取消，系统未修改。"; exit 0; }
fi

CONFIG_DIR=${DAEMON_JSON_PATH%/*}
mkdir -p "$CONFIG_DIR"
TMP_FILE=$(mktemp "$CONFIG_DIR/.daemon.json.XXXXXX")
BACKUP_FILE=
HAD_CONFIG=false
cleanup() { [[ -z "${TMP_FILE:-}" ]] || rm -f -- "$TMP_FILE"; }
trap cleanup EXIT
if [[ -e "$DAEMON_JSON_PATH" ]]; then
  [[ -f "$DAEMON_JSON_PATH" ]] || { echo "配置路径不是普通文件。" >&2; exit 1; }
  HAD_CONFIG=true
fi

if [[ "$JSON_BACKEND" == python3 ]]; then
  if ! python3 - "$DAEMON_JSON_PATH" "$TMP_FILE" "$OPERATION" "${MIRRORS[@]}" <<'PY'
import json, os, sys
source, destination, operation, *selected = sys.argv[1:]
if os.path.exists(source):
    with open(source, encoding="utf-8") as stream:
        config = json.load(stream)
else:
    config = {}
if not isinstance(config, dict):
    raise SystemExit("daemon.json 顶层必须是 JSON 对象")
current = config.get("registry-mirrors", [])
if not isinstance(current, list) or any(not isinstance(value, str) for value in current):
    raise SystemExit("registry-mirrors 必须是字符串数组")
if operation == "add":
    updated = list(dict.fromkeys(current + selected))
elif operation == "repair":
    updated = current
else:
    updated = [value for value in current if value not in selected]
if updated:
    config["registry-mirrors"] = updated
else:
    config.pop("registry-mirrors", None)
with open(destination, "w", encoding="utf-8") as stream:
    json.dump(config, stream, ensure_ascii=False, indent=2)
    stream.write("\n")
PY
  then echo "daemon.json 校验或更新失败，原配置未替换。" >&2; exit 1; fi
else
  SELECTED_JSON=$(printf '%s\n' "${MIRRORS[@]}" | jq -R . | jq -s .)
  if [[ "$HAD_CONFIG" == true ]]; then
    jq -e 'type == "object" and ((has("registry-mirrors") | not) or (.["registry-mirrors"] | type == "array" and all(.[]; type == "string")))' "$DAEMON_JSON_PATH" >/dev/null || { echo "daemon.json 无效或 registry-mirrors 不是字符串数组。" >&2; exit 1; }
    jq --arg operation "$OPERATION" --argjson selected "$SELECTED_JSON" '
      . as $config | ($config["registry-mirrors"] // []) as $current |
      (if $operation == "add" then ($current + $selected | unique)
       elif $operation == "repair" then $current
       else [$current[] | select(. as $value | ($selected | index($value)) == null)] end) as $updated |
      if ($updated | length) == 0 then del(."registry-mirrors") else .["registry-mirrors"] = $updated end
    ' "$DAEMON_JSON_PATH" > "$TMP_FILE"
  else
    if [[ "$OPERATION" == repair ]]; then printf '{}\n' > "$TMP_FILE"
    else jq -n --argjson selected "$SELECTED_JSON" '{"registry-mirrors": $selected}' > "$TMP_FILE"; fi
  fi
fi

if [[ "$HAD_CONFIG" == true ]] && cmp -s "$DAEMON_JSON_PATH" "$TMP_FILE" && [[ "$OPERATION" != repair ]]; then echo "镜像源已存在，配置未变化，无需重启 Docker。"; exit 0; fi
if dockerd --help 2>&1 | grep -q -- '--validate'; then
  dockerd --validate --config-file "$TMP_FILE" || { echo "dockerd 拒绝配置，原文件未修改。" >&2; exit 1; }
else echo "dockerd 不支持配置预检；已完成 JSON 格式检查。"; fi

if [[ "$HAD_CONFIG" == true ]]; then
  BACKUP_FILE=$(mktemp "${DAEMON_JSON_PATH}.backup.XXXXXX")
  cp -p -- "$DAEMON_JSON_PATH" "$BACKUP_FILE"
fi
mv -f -- "$TMP_FILE" "$DAEMON_JSON_PATH"
TMP_FILE=
restart_docker() {
  case "$SERVICE_MANAGER" in
    systemd) systemctl restart docker ;;
    openrc) rc-service docker restart ;;
    service) service docker restart ;;
  esac
}
verify_docker_mirrors() {
  command -v docker >/dev/null 2>&1 || return 0
  local actual expected
  actual=$(docker info --format '{{range .RegistryConfig.Mirrors}}{{println .}}{{end}}' 2>/dev/null) || return 1
  if [[ "$JSON_BACKEND" == python3 ]]; then
    expected="$(python3 - "$DAEMON_JSON_PATH" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as stream:
    config = json.load(stream)
for mirror in config.get("registry-mirrors", []):
    print(mirror)
PY
    )"
  else
    expected=$(jq -r '."registry-mirrors" // [] | .[]' "$DAEMON_JSON_PATH")
  fi
  [[ "$actual" == "$expected" ]]
}
if ! restart_docker; then
  echo "Docker 重启失败，正在恢复原配置。" >&2
  if [[ "$HAD_CONFIG" == true ]]; then cp -p -- "$BACKUP_FILE" "$DAEMON_JSON_PATH"; else rm -f -- "$DAEMON_JSON_PATH"; fi
  if restart_docker; then echo "原配置已恢复，Docker 已重新启动。" >&2; else echo "原配置已恢复，但 Docker 仍未能启动，请检查服务日志。" >&2; fi
  exit 1
fi
if ! verify_docker_mirrors; then
  echo "Docker 已重启，但当前生效的镜像源与 daemon.json 不一致；正在恢复原配置。" >&2
  if [[ "$HAD_CONFIG" == true ]]; then cp -p -- "$BACKUP_FILE" "$DAEMON_JSON_PATH"; else rm -f -- "$DAEMON_JSON_PATH"; fi
  restart_docker || echo "原配置已恢复，但 Docker 重启失败，请检查服务日志。" >&2
  exit 1
fi
[[ -z "$BACKUP_FILE" ]] || echo "原配置备份: $BACKUP_FILE"
if [[ "$OPERATION" == repair ]]; then echo "Docker 镜像源自愈完成，服务与配置已复检。"; else echo "Docker 镜像源已更新，服务重启并复检成功。"; fi
