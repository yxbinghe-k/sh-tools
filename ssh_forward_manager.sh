#!/bin/bash
# =========================================================
# SSH Dynamic Forwarding Manager (v6.3 - ble.sh Compatible, Full Features)
# 支持: Debian / Ubuntu / Rocky / openEuler / CentOS / RHEL / Alpine 等 Linux 分支（按可用服务管理器检测）
# 作者: ChatGPT (for wise user)
#
# 特性:
#   • --silent-auto 功能：按推荐值自动执行（现在对应菜单项 8，仍先确认修改）
#   • --check-only 功能：仅检测、不修改（现在对应菜单项 1）
#   • --json 功能：结尾将报告以 JSON 输出到 stdout（现在在菜单项 7 设置）
#   • --json-path F 功能：另存 JSON 报告到文件（现在在菜单项 7 设置路径）
#   • --log / --no-log 功能：开/关日志（默认开，现在在菜单项 7 设置）
#   • --log-path F 功能：指定日志文件路径（默认 /var/log/ssh_forward_manager.log，现在在菜单项 7 设置）
#   • 以上原命令行入口现改为菜单选择；不接受操作命令行参数，修改前会确认
#   • 交互流程全部 5 秒无操作采用保守默认值；状态修改默认需要明确确认
#   • 物理链路/虚拟网卡标注，出口网卡选择
#   • 结束输出详细修改清单（含 restore）、JSON 报告
#
# 兼容说明:
#   • 移除了 set -e，仅保留 set -u + pipefail，兼容 ble.sh（不再出现 [ble: exit 1]）
#   • 检测类分支对常见非0返回（如 grep 无匹配）宽容处理
# =========================================================

# 宽容安全设置（兼容 ble.sh）
set -u
set -o pipefail

# ---------- 全局变量 ----------
CONFIG="${SSH_FORWARD_CONFIG:-/etc/ssh/sshd_config}"
BACKUP_DIR="${SSH_FORWARD_BACKUP_DIR:-/etc/ssh/backup}"
LOG_FILE="${SSH_FORWARD_LOG_FILE:-/var/log/ssh_forward_manager.log}"
INTENT_FILE="${SSH_FORWARD_INTENT_FILE:-$BACKUP_DIR/forwarding.intent}"
TS="$(date +%Y%m%d-%H%M%S)"
BACKUP_FILE="$BACKUP_DIR/sshd_config.bak.$TS"

JSON_OUT=false
JSON_PATH=""
SILENT_AUTO=false
ENABLE_LOG=true
MODE=""                 # 交互模式: auto-fix / manual-fix / disable / restore
NONINTERACTIVE=false    # 给 prompt_with_timeout 判断是否直接取默认
SEL_IFACE=""            # 选择的出口网卡

# ---------- 颜色 ----------
GREEN=$(tput setaf 2 2>/dev/null || true)
YELLOW=$(tput setaf 3 2>/dev/null || true)
CYAN=$(tput setaf 6 2>/dev/null || true)
RED=$(tput setaf 1 2>/dev/null || true)
BOLD=$(tput bold 2>/dev/null || true)
RESET=$(tput sgr0 2>/dev/null || true)

# ---------- 报告存储 ----------
declare -a OP_REPORT=()
declare -A JSON_KV
declare -a JSON_BOOL_REPORT=()

report(){
  OP_REPORT+=("$*")
  if $ENABLE_LOG; then
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null && printf '%s | %s\n' "$(date '+%F %T')" "$*" >> "$LOG_FILE" 2>/dev/null || ENABLE_LOG=false
  fi
}
_json_escape(){
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//$'\n'/\\n}"
  value="${value//$'\r'/\\r}"
  value="${value//$'\t'/\\t}"
  printf '%s' "$value"
}
jset(){ JSON_KV["$1"]="$2"; }
jadd_bool(){ # name, status, action
  JSON_BOOL_REPORT+=("{\"name\":\"$(_json_escape "$1")\",\"status\":\"$(_json_escape "$2")\",\"action\":\"$(_json_escape "$3")\"}")
}
_emit_json(){
  local i
  echo -n "{"
  echo -n "\"timestamp\":\"$(_json_escape "$(date '+%F %T')")\""
  for k in "${!JSON_KV[@]}"; do
    echo -n ",\"$(_json_escape "$k")\":\"$(_json_escape "${JSON_KV[$k]}")\""
  done
  echo -n ",\"booleans\":["
  for i in "${!JSON_BOOL_REPORT[@]}"; do
    [[ $i -gt 0 ]] && echo -n ","
    echo -n "${JSON_BOOL_REPORT[$i]}"
  done
  echo -n "],\"report\":["
  for i in "${!OP_REPORT[@]}"; do
    [[ $i -gt 0 ]] && echo -n ","
    echo -n "\"$(_json_escape "${OP_REPORT[$i]}")\""
  done
  echo -n "]}"
}

# ---------- CLI 解析 ----------
# 保留原有功能说明；按维护要求，原命令行选项现由交互菜单提供，不执行传入参数。
if (( "$#" )); then
  echo "本脚本不接受操作参数；请使用交互菜单。"
fi

# ---------- 日志初始化 ----------
init_log(){
  if $ENABLE_LOG; then
    mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null && touch "$LOG_FILE" 2>/dev/null || { ENABLE_LOG=false; return 1; }
    printf '\n──────────────────────────────────────────\n📜 [%s] 启动 SSH Forward Manager v6.3\n' "$(date '+%F %T')" >> "$LOG_FILE" 2>/dev/null || ENABLE_LOG=false
  fi
}

# ---------- 工具 ----------
need_root(){ [ "$EUID" -ne 0 ] && { echo -e "${RED}需要root权限运行。${RESET}"; exit 1; }; }

confirm(){
  local answer
  read -r -p "是否继续此更改？(y/N): " answer || return 1
  [[ "$answer" =~ ^([yY]|[yY][eE][sS])$ ]]
}

sshd_bin(){ command -v sshd 2>/dev/null || { [ -x /usr/sbin/sshd ] && echo /usr/sbin/sshd; }; }

sshd_unit(){
  local unit
  if command -v systemctl >/dev/null 2>&1; then
    for unit in sshd ssh; do systemctl cat "$unit" >/dev/null 2>&1 && { echo "$unit"; return 0; }; done
  fi
  return 1
}

ssh_service_active(){
  local unit
  if unit="$(sshd_unit)"; then systemctl is-active --quiet "$unit"
  elif command -v rc-service >/dev/null 2>&1; then rc-service sshd status >/dev/null 2>&1 || rc-service ssh status >/dev/null 2>&1
  elif command -v service >/dev/null 2>&1; then service sshd status >/dev/null 2>&1 || service ssh status >/dev/null 2>&1
  else return 1
  fi
}

prompt_with_timeout(){ # prompt default timeout
  local p="$1" def="$2" t="${3:-5}" a
  if $NONINTERACTIVE; then echo "$def"; return 0; fi
  read -t "$t" -p "$p" a || a="$def"; echo "$a"
}

backup_config(){
  [ -f "$CONFIG" ] || { echo "❌ SSH 配置文件不存在: $CONFIG"; return 1; }
  mkdir -p "$BACKUP_DIR" 2>/dev/null || { echo "❌ 无法创建备份目录: $BACKUP_DIR"; return 1; }
  [ ! -e "$BACKUP_FILE" ] || BACKUP_FILE="$BACKUP_DIR/sshd_config.bak.${TS}.$$"
  cp -a "$CONFIG" "$BACKUP_FILE" 2>/dev/null || { echo "❌ SSH 配置备份失败，未修改文件。"; return 1; }
  echo -e "🗂️  已备份 SSH 配置到: ${BOLD}${BACKUP_FILE}${RESET}"
  report "备份创建: $BACKUP_FILE"
  jset "backup_file" "$BACKUP_FILE"
}

restart_sshd(){
  echo -e "🔄  重启 sshd 服务..."
  local unit
  if unit="$(sshd_unit)"; then
    if systemctl restart "$unit" 2>/dev/null; then report "重启 $unit 成功"; return 0; fi
  elif command -v rc-service >/dev/null 2>&1; then
    if rc-service sshd restart 2>/dev/null || rc-service ssh restart 2>/dev/null; then report "OpenRC SSH 服务重启成功"; return 0; fi
  elif command -v service >/dev/null 2>&1; then
    if service sshd restart 2>/dev/null || service ssh restart 2>/dev/null; then report "SSH service 重启成功"; return 0; fi
  fi
  echo -e "${YELLOW}⚠ SSH 服务重启失败或未检测到受支持的服务管理器。${RESET}"
  report "重启 SSH 服务失败"
  # 宽容：返回非0但保留报告输出，交由调用方执行回滚或报告失败。
  return 1
}

is_virtual_iface(){ [[ "$1" =~ ^(lo|virbr|docker|br|veth|tun|tap) ]]; }

pick_default_interface(){ # silent-auto 选择默认出口
  local dev
  if command -v ip >/dev/null 2>&1; then
    dev=$(ip route get 1.1.1.1 2>/dev/null | awk '/dev/{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1);break}}' | head -n1)
    [ -n "${dev:-}" ] && { echo "$dev"; return 0; }
    ip -o link show 2>/dev/null | awk -F': ' '!/lo/{print $2;exit}'
  elif command -v route >/dev/null 2>&1; then
    route -n 2>/dev/null | awk '$1=="0.0.0.0"{print $8;exit}'
  elif command -v ifconfig >/dev/null 2>&1; then
    ifconfig -a 2>/dev/null | awk '/^[^[:space:]][^:]*:/{n=$1;sub(/:$/, "", n);if(n!="lo"){print n;exit}}'
  fi
}

# ---------- 配置修改 ----------
effective_policy(){
  local bin
  bin="$(sshd_bin)" || return 1
  "$bin" -T -f "$CONFIG" 2>/dev/null
}

verify_policy(){
  local wanted="$1" values allow tunnel
  values="$(effective_policy)" || return 1
  allow="$(printf '%s\n' "$values" | awk 'tolower($1)=="allowtcpforwarding" {print tolower($2); exit}')"
  tunnel="$(printf '%s\n' "$values" | awk 'tolower($1)=="permittunnel" {print tolower($2); exit}')"
  [ "$allow" = "$wanted" ] && [ "$tunnel" = "$wanted" ]
}

effective_policy_snapshot(){
  local bin="$1" file="$2"
  "$bin" -T -f "$file" 2>/dev/null | awk 'tolower($1)=="allowtcpforwarding" || tolower($1)=="permittunnel" {print tolower($1) " " tolower($2)}'
}

apply_forwarding_policy(){
  local wanted="$1" candidate intent_tmp
  need_root
  [ "$wanted" = yes ] || [ "$wanted" = no ] || return 2
  [ -f "$CONFIG" ] || { echo "❌ SSH 配置文件不存在: $CONFIG"; return 1; }
  backup_config || return 1
  candidate="$(mktemp "${CONFIG}.tmp.XXXXXX")" || { echo "❌ 无法创建临时配置。"; return 1; }
  {
    printf 'AllowTcpForwarding %s\nPermitTunnel %s\n' "$wanted" "$wanted"
    cat "$CONFIG"
  } > "$candidate" || { rm -f "$candidate"; return 1; }
  chmod 600 "$candidate" || { rm -f "$candidate"; return 1; }
  local bin
  bin="$(sshd_bin)" || { rm -f "$candidate"; echo '❌ 未找到 sshd，无法校验配置。'; return 1; }
  if ! "$bin" -t -f "$candidate" 2>&1; then
    rm -f "$candidate"
    echo '❌ sshd 配置语法校验失败，原配置未修改。'
    report 'sshd 配置校验失败，拒绝写入'
    return 1
  fi
  mv "$candidate" "$CONFIG" || { rm -f "$candidate"; echo '❌ 无法安装新配置。'; return 1; }
  if restart_sshd && verify_policy "$wanted"; then
    mkdir -p "$BACKUP_DIR" "$(dirname "$INTENT_FILE")" || return 1
    intent_tmp="$(mktemp "${INTENT_FILE}.tmp.XXXXXX")" || return 1
    if printf '%s\n' "$wanted" > "$intent_tmp" && chmod 600 "$intent_tmp" && mv "$intent_tmp" "$INTENT_FILE"; then
      report "转发策略已应用并验证: $wanted"
      jset "forwarding_intent" "$wanted"
      return 0
    fi
    rm -f "$intent_tmp"
    echo '❌ 保存转发意图失败，将回滚配置。'
  else
    echo '❌ 重启或有效配置验证失败，将恢复原配置。'
  fi
  cp -a "$BACKUP_FILE" "$CONFIG" && restart_sshd || echo '⚠ 回滚后 SSH 服务未能重新加载，请人工检查备份。'
  report "转发策略 $wanted 应用失败，已尝试回滚"
  return 1
}

fix_ssh_forwarding(){
  apply_forwarding_policy yes || return 1
  echo -e "${CYAN}⚙️  已启用 SSH 动态转发配置（AllowTcpForwarding yes / PermitTunnel yes）${RESET}"
  report "sshd_config: AllowTcpForwarding=yes, PermitTunnel=yes"
}

disable_forwarding(){
  apply_forwarding_policy no || return 1
  echo -e "${YELLOW}🚫 已禁用 SSH 动态转发（AllowTcpForwarding no / PermitTunnel no）${RESET}"
  report "sshd_config: 禁用转发配置"
}

restore_backup(){
  echo -e "${CYAN}🔁 可用备份文件:${RESET}"
  local lst; lst=$(ls -1t "$BACKUP_DIR"/sshd_config.bak.* 2>/dev/null || true)
  [ -z "${lst:-}" ] && { echo "❌ 未找到备份文件"; return 1; }
  echo "$lst"
  local f
  if $NONINTERACTIVE; then
    f="$(echo "$lst" | head -n1)"
  else
    read -p "请输入要恢复的备份文件路径: " f
  fi
  if [ -f "$f" ] && [[ "$f" == "$BACKUP_DIR"/sshd_config.bak.* ]]; then
    local bin rollback
    if ! confirm; then echo '已取消恢复，未更改配置。'; return 0; fi
    bin="$(sshd_bin)" || { echo '❌ 未找到 sshd，无法校验备份。'; return 1; }
    "$bin" -t -f "$f" 2>&1 || { echo '❌ 备份配置校验失败，未恢复。'; return 1; }
    local expected_policy actual_policy
    expected_policy="$(effective_policy_snapshot "$bin" "$f")" || { echo '❌ 无法解析备份配置的有效策略，未恢复。'; return 1; }
    backup_config || return 1
    rollback="$BACKUP_FILE"
    cp -a "$f" "$CONFIG" || { echo '❌ 备份恢复失败。'; return 1; }
    actual_policy="$(effective_policy_snapshot "$bin" "$CONFIG")"
    if "$bin" -t -f "$CONFIG" 2>&1 && [ "$actual_policy" = "$expected_policy" ] && restart_sshd && ssh_service_active; then
      local restored_allow restored_tunnel intent_tmp
      restored_allow="$(printf '%s\n' "$actual_policy" | awk '$1=="allowtcpforwarding"{print $2}')"
      restored_tunnel="$(printf '%s\n' "$actual_policy" | awk '$1=="permittunnel"{print $2}')"
      if [ "$restored_allow" = "$restored_tunnel" ] && { [ "$restored_allow" = yes ] || [ "$restored_allow" = no ]; }; then
        intent_tmp=""
        if mkdir -p "$(dirname "$INTENT_FILE")" && intent_tmp="$(mktemp "${INTENT_FILE}.tmp.XXXXXX")" && printf '%s\n' "$restored_allow" > "$intent_tmp" && chmod 600 "$intent_tmp" && mv "$intent_tmp" "$INTENT_FILE"; then
          :
        else
          [ -z "$intent_tmp" ] || rm -f "$intent_tmp"
          rm -f "$INTENT_FILE"
          echo '⚠ 转发意图未能保存，已移除旧意图，避免后续自愈覆盖恢复结果。'
        fi
      else
        rm -f "$INTENT_FILE"
        echo 'ℹ 恢复后的转发策略为自定义组合，已清除旧的自愈意图以避免覆盖恢复结果。'
      fi
      report "恢复配置: $f → $CONFIG"
      jset "restored_from" "$f"
    else
      cp -a "$rollback" "$CONFIG" && restart_sshd || echo '⚠ 恢复失败且自动回滚/重载未完全成功，请人工检查备份。'
      echo '❌ 恢复后的配置校验、有效策略对照或服务重载失败，已尝试回滚。'
      report "恢复配置失败并尝试回滚: $f"
      return 1
    fi
  else
    echo "❌ 文件不存在或不在备份目录中"
    return 1
  fi
}

# ---------- 定义策略布尔项（可选：实验用途） ----------
define_boolean_policy(){
  local key="$1"
  command -v checkmodule >/dev/null 2>&1 || { echo "  ❌ 缺少 checkmodule，无法创建策略"; return 1; }
  command -v semodule_package >/dev/null 2>&1 || { echo "  ❌ 缺少 semodule_package，无法创建策略"; return 1; }
  local te="/tmp/${key}.te" mod="/tmp/${key}.mod" pp="/tmp/${key}.pp"
  cat >"$te" <<EOF
policy_module(${key}, 1.0)
gen_bool(${key}, false)
EOF
  checkmodule -M -m -o "$mod" "$te" && semodule_package -o "$pp" -m "$mod" && semodule -i "$pp"
}

# ---------- 状态展示 ----------
show_ssh_ports(){
  echo "──────────────────────────────────────────"
  echo -e "${BOLD}${CYAN}🔎 当前 SSH 监听端口:${RESET}"
  if command -v ss >/dev/null 2>&1; then
    ss -tunlp 2>/dev/null | grep ssh || echo "  ⚠ 未检测到 SSH 监听进程"
  elif command -v netstat >/dev/null 2>&1; then
    netstat -tunlp 2>/dev/null | grep ssh || echo "  ⚠ 未检测到 SSH 监听进程"
  else
    echo "  ⚠ 未安装 ss/netstat，无法查询监听端口。"
  fi
}

check_status(){
  # 宽容处理：检测分支不触发退出
  local ACTIVE ALLOW PERMIT MODE0 v unit values
  echo -e "${BOLD}${CYAN}🧠 SSH 转发检测报告${RESET}"
  echo "──────────────────────────────────────────"
  if unit="$(sshd_unit)"; then
    if systemctl is-active --quiet "$unit" 2>/dev/null; then ACTIVE="active ($unit)"; else ACTIVE="inactive ($unit)"; fi
  elif command -v rc-service >/dev/null 2>&1; then
    if rc-service sshd status >/dev/null 2>&1 || rc-service ssh status >/dev/null 2>&1; then ACTIVE="active (OpenRC)"; else ACTIVE="inactive/unknown (OpenRC)"; fi
  elif command -v service >/dev/null 2>&1; then
    if service sshd status >/dev/null 2>&1 || service ssh status >/dev/null 2>&1; then ACTIVE="active (service)"; else ACTIVE="inactive/unknown (service)"; fi
  else ACTIVE="未知（未检测到服务管理器）"; fi
  values="$(effective_policy 2>/dev/null || true)"
  ALLOW=$(printf '%s\n' "$values" | awk 'tolower($1)=="allowtcpforwarding"{print tolower($2);exit}')
  PERMIT=$(printf '%s\n' "$values" | awk 'tolower($1)=="permittunnel"{print tolower($2);exit}')
  [ -z "${PERMIT:-}" ] && PERMIT="未知"
  MODE0=$(getenforce 2>/dev/null || echo "未知")

  echo "✔ SSH 服务: ${ACTIVE}"
  echo "✔ AllowTcpForwarding: ${ALLOW:-未知}"
  echo "✔ PermitTunnel: ${PERMIT}"
  echo "ℹ 此处为 sshd 基础有效配置；按用户/来源地址匹配的 Match 规则可能产生不同结果。"
  echo "✔ SELinux 模式: ${MODE0}"
  if [ -r "$INTENT_FILE" ]; then
    local intent
    read -r intent < "$INTENT_FILE"
    echo "✔ 已保存转发意图: ${intent:-无效}"
    if [ "$ALLOW" = "$intent" ] && [ "$PERMIT" = "$intent" ]; then echo '✔ 配置与意图一致。'; else echo '⚠ 当前有效配置与已保存意图不一致。'; fi
  else
    echo 'ℹ 尚无已保存转发意图；此检查只报告当前有效配置。'
  fi
  echo "──────────────────────────────────────────"
  echo "SELinux 布尔项状态:"
  for k in ssh_use_tcpd ssh_sysadm_login allow_user_tcp_forwarding; do
    if semanage boolean -l 2>/dev/null | grep -q "^$k"; then
      v=$(getsebool "$k" 2>/dev/null | awk '{print $3}')
      case "$v" in on) echo "  🟩 $k: on";; off) echo "  🟥 $k: off";; *) echo "  ⚪ $k: 未知";; esac
    else
      echo "  ⚪ $k: 策略未定义"
    fi
  done

  # JSON 基本字段
  jset "ssh_active" "${ACTIVE}"
  jset "allowtcpforwarding" "${ALLOW:-unknown}"
  jset "permittunnel" "${PERMIT}"
  jset "selinux_mode" "${MODE0}"

  show_ssh_ports
}

check_and_self_heal(){
  local intent policy_ok=true service_ok=true
  check_status
  [ -r "$INTENT_FILE" ] || return 0
  read -r intent < "$INTENT_FILE"
  [[ "$intent" == yes || "$intent" == no ]] || { echo "⚠ 意图文件内容无效，未执行修复。"; return 1; }
  verify_policy "$intent" || policy_ok=false
  ssh_service_active || service_ok=false
  if $policy_ok && $service_ok; then echo '配置和服务状态均符合意图，无需修复。'; return 0; fi
  echo "发现偏差：有效策略符合意图=$policy_ok；SSH 服务运行状态符合=$service_ok。"
  if confirm; then
    [ "$EUID" -eq 0 ] || { echo '❌ 修复需要 root；当前未修改配置。'; return 1; }
    if ! $policy_ok; then
      if [ "$intent" = yes ]; then fix_ssh_forwarding || return 1; else disable_forwarding || return 1; fi
    elif restart_sshd; then
      report '按已保存意图恢复 SSH 服务运行状态'
    else
      echo '❌ 服务修复失败；配置未改动。'
      return 1
    fi
    verify_policy "$intent" && ssh_service_active && echo '✅ 自愈后配置和服务状态验证通过。' || { echo '❌ 自愈后验证仍未通过。'; return 1; }
  else
    echo '已取消修复，未更改任何配置。'
  fi
}

# ---------- SELinux 配置（核心=保证转发成功） ----------
set_selinux_disabled_persistent(){
  local selinux_config=/etc/selinux/config backup candidate
  [ -f "$selinux_config" ] || { echo '❌ 未找到 /etc/selinux/config；未更改 SELinux 启动配置。'; return 1; }
  mkdir -p "$BACKUP_DIR" || return 1
  backup="$BACKUP_DIR/selinux_config.bak.$TS"
  [ ! -e "$backup" ] || backup="$BACKUP_DIR/selinux_config.bak.${TS}.$$"
  cp -a "$selinux_config" "$backup" || { echo '❌ SELinux 配置备份失败，未修改。'; return 1; }
  candidate="$(mktemp "${selinux_config}.tmp.XXXXXX")" || return 1
  awk 'BEGIN{found=0} /^[[:space:]]*#/ {print; next} /^[[:space:]]*SELINUX[[:space:]]*=/ {if (!found) print "SELINUX=disabled"; found=1; next} {print} END{if (!found) print "SELINUX=disabled"}' "$selinux_config" > "$candidate" || { rm -f "$candidate"; return 1; }
  chmod 644 "$candidate" || { rm -f "$candidate"; return 1; }
  if grep -q '^SELINUX=disabled$' "$candidate" && mv "$candidate" "$selinux_config"; then
    report "SELinux 启动配置写入 Disabled；备份: $backup"
    echo "已更新 SELinux 启动配置；备份位于 $backup。此设置重启后生效。"
  else
    rm -f "$candidate"
    echo '❌ SELinux 启动配置验证/写入失败，原文件保留。'
    return 1
  fi
}

setup_selinux_booleans(){
  local MODE0 MODE1 choose act val ans
  echo -e "${BOLD}${CYAN}🔐 SELinux 环境检测${RESET}"
  MODE0=$(getenforce 2>/dev/null || echo "未知")
  echo -e "当前 SELinux 模式: ${YELLOW}${MODE0}${RESET}"
  jset "selinux_mode_before" "$MODE0"

  if [[ "$MODE0" == "Permissive" ]]; then
    echo "✅ 已满足核心目标（不会拦截转发）。可选：[1] Enforcing  [2] Permissive(推荐)  [3] Disabled"
    choose=$(prompt_with_timeout "选择(回车保持当前) [默认=保持]: " "" 5)
    case "${choose:-}" in
      1) if setenforce 1 2>/dev/null; then report "SELinux: Permissive → Enforcing（用户选择）"; else echo '❌ setenforce 失败，SELinux 状态未确认变更。'; fi ;;
      2|"") : ;; # 保持
      3) set_selinux_disabled_persistent ;;
      *) echo -e "${YELLOW}⏭ 无效输入，保持当前 Permissive。${RESET}" ;;
    esac
  else
    echo -e "${YELLOW}⚠ 当前不是 Permissive，SELinux 可能影响转发；保持当前安全策略也是可选项。${RESET}"
    choose=$(prompt_with_timeout "切换为 Permissive？(y/N)[5秒默认N]: " "N" 5)
    if [[ "$choose" =~ ^[Yy]$ ]]; then
      if setenforce 0 2>/dev/null; then
        echo "✅ 已切换为 Permissive"; report "SELinux: 切换为 Permissive（推荐）"
      else
        echo "❌ 切换失败，请检查 SELinux/权限"; report "SELinux: 切换 Permissive 失败"
      fi
    else
      echo -e "${YELLOW}⚠ 保持 ${MODE0} 可能影响转发。${RESET}"
      report "SELinux: 保持 ${MODE0}（用户选择，非推荐）"
    fi
  fi

  MODE1=$(getenforce 2>/dev/null || echo "未知")
  jset "selinux_mode_after" "$MODE1"
  echo

  echo -e "${BOLD}${CYAN}🧩 配置 SSH 相关 SELinux 布尔项（遵循『转发成功』）：${RESET}"
  for key in ssh_use_tcpd ssh_sysadm_login allow_user_tcp_forwarding; do
    if ! semanage boolean -l 2>/dev/null | grep -q "^$key"; then
      echo -e "  ⚪ ${key}: 未定义 — 推荐=跳过（不影响转发）"
      if $SILENT_AUTO; then
        report "${key}: 未定义 → 按推荐跳过"; jadd_bool "$key" "undefined" "skipped(recommended)"
        continue
      fi
      echo -e "     选项: [1] 跳过(推荐)  [2] 尝试创建并启用(实验)  [3] 忽略"
      act=$(prompt_with_timeout "  你的选择 [默认=1，5秒自动]: " "1" 5)
      case "$act" in
        1|"") echo "  👍 已按推荐保留现状"; report "${key}: 未定义 → 按推荐跳过"; jadd_bool "$key" "undefined" "skipped(recommended)";;
        2)
          echo "  尝试创建策略模块并开启..."
          if define_boolean_policy "$key" && setsebool -P "$key" on 2>/dev/null; then
            echo "  ✅ 已创建并开启 ${key}"
            report "${key}: 未定义 → 创建并启用(实验)"; jadd_bool "$key" "created" "enabled(experimental)"
          else
            echo "  ❌ 创建/开启失败，建议保留现状。"
            report "${key}: 未定义 → 创建失败，保留现状"; jadd_bool "$key" "undefined" "create_failed"
          fi
          ;;
        3) echo "  ⏭ 忽略，继续"; report "${key}: 未定义 → 用户忽略"; jadd_bool "$key" "undefined" "ignored";;
        *) echo "  ⏳ 无效输入，按推荐跳过"; report "${key}: 未定义 → 无效输入，按推荐跳过"; jadd_bool "$key" "undefined" "skipped(recommended)";;
      esac
      continue
    fi

    val=$(getsebool "$key" 2>/dev/null | awk '{print $3}')
    if [[ "$val" == "on" ]]; then
      echo -e "  🟩 ${key}: on（已满足，5秒后继续）"
      $SILENT_AUTO || sleep 5
      report "${key}: 已是 on（推荐）"; jadd_bool "$key" "on" "kept"
    else
      if $SILENT_AUTO; then
        if setsebool -P "$key" on 2>/dev/null; then
          echo "  ✅ ${key}: off → on（自动）"
          report "${key}: off → on（自动推荐）"; jadd_bool "$key" "on" "enabled(auto)"
        else
          echo "  ❌ ${key}: 自动开启失败"
          report "${key}: 开启失败(自动)"; jadd_bool "$key" "off" "enable_failed"
        fi
      else
        ans=$(prompt_with_timeout "  ${key} 当前 off，是否开启？(y/N) [5秒默认N]: " "N" 5)
        if [[ "$ans" =~ ^[Yy]$ ]]; then
          if setsebool -P "$key" on 2>/dev/null; then
            echo "  ✅ 已开启 $key"; report "${key}: off → on（推荐）"; jadd_bool "$key" "on" "enabled"
          else
            echo "  ❌ 开启失败"; report "${key}: off → on 失败"; jadd_bool "$key" "off" "enable_failed"
          fi
        else
          echo -e "  ⚠ 保持 off（不推荐）"
          report "${key}: 保持 off（用户选择）"; jadd_bool "$key" "off" "kept(user)"
        fi
      fi
    fi
  done
  echo -e "${GREEN}🎯 SELinux 布尔项配置完成。${RESET}\n"
}

# ---------- 网卡选择 ----------
select_interface(){
  if $SILENT_AUTO; then
    SEL_IFACE="$(pick_default_interface)"
    echo -e "✅ 已自动选择出口网卡: ${BOLD}${SEL_IFACE}${RESET}"
    report "选择出口网卡(自动): $SEL_IFACE"; jset "iface" "$SEL_IFACE"
    return
  fi

  echo -e "🧭 ${BOLD}网卡列表（${GREEN}绿色=UP${RESET}, ${YELLOW}黄色=未连接${RESET}）：${RESET}"
  local -a ifs=()
  if command -v ip >/dev/null 2>&1; then
    mapfile -t ifs < <(ip -o link show 2>/dev/null | awk -F': ' '{print $2}')
  elif command -v ifconfig >/dev/null 2>&1; then
    mapfile -t ifs < <(ifconfig -a 2>/dev/null | awk '/^[^[:space:]][^:]*:/{n=$1;sub(/:$/, "", n);print n}')
  else
    echo '❌ 缺少 ip 和 ifconfig，无法列出网卡；未执行更改。'
    return 1
  fi
  local idx=0
  for i in "${ifs[@]}"; do
    local state=down carrier=0 ip="" virt="" color="$YELLOW" status="未连接"
    state=$(cat "/sys/class/net/$i/operstate" 2>/dev/null || echo down)
    [ -r "/sys/class/net/$i/carrier" ] && carrier=$(cat /sys/class/net/$i/carrier 2>/dev/null || echo 0)
    if command -v ip >/dev/null 2>&1; then
      ip=$(ip -4 addr show dev "$i" 2>/dev/null | awk '/inet /{print $2}' | paste -sd',' -)
    elif command -v ifconfig >/dev/null 2>&1; then
      ip=$(ifconfig "$i" 2>/dev/null | awk '/inet /{print $2}' | paste -sd',' -)
    fi
    [ -z "$ip" ] && ip="无IP"
    is_virtual_iface "$i" && virt="·虚拟" || virt=""
    if [[ "$state" == "up" || "$carrier" == "1" ]]; then color="$GREEN"; status="UP"; fi
    echo -e "  [${idx}] ${color}${i}${RESET} (${status}/${state}${virt}) — ${ip}"
    ((idx++))
  done
  echo
  local sel
  read -r -p "请选择用作主出口的网卡编号: " sel || return 1
  if [[ ! "$sel" =~ ^[0-9]+$ ]] || (( sel < 0 || sel >= ${#ifs[@]} )); then echo -e "${RED}⚠ 无效选择，取消操作。${RESET}"; return 1; fi
  SEL_IFACE="${ifs[$sel]}"
  echo -e "✅ 已选择出口网卡: ${BOLD}${SEL_IFACE}${RESET}"
  report "选择出口网卡: $SEL_IFACE"; jset "iface" "$SEL_IFACE"
}

# ---------- 模式选择（交互版） ----------
select_mode(){
  local choice
  MODE=""
  echo -e "${BOLD}${CYAN}请选择运行模式:${RESET}"
  echo -e "  [1] 仅检查状态（原 check-only，只读）"
  echo -e "  [2] 检查状态并按已保存意图自愈"
  echo -e "  [3] 启用 SSH 动态转发（推荐自动流程）"
  echo -e "  [4] 启用 SSH 动态转发（逐项确认）"
  echo -e "  [5] 停用所有转发功能"
  echo -e "  [6] 从备份恢复原配置"
  echo -e "  [7] JSON 报告与日志设置"
  echo -e "  [8] 自动推荐流程（silent-auto 菜单版，仍需确认）"
  echo -e "  [0] 退出"
  read -r -p "请输入模式编号 [0-8]: " choice || { MODE=exit; return; }
  case "$choice" in
    1) MODE="check-only";;
    2) MODE="check-repair";;
    3) MODE="auto-fix";;
    4) MODE="manual-fix";;
    5) MODE="disable";;
    6) MODE="restore";;
    7) MODE="options";;
    # Former --silent-auto behavior is kept here; the outer confirmation remains required.
    8) MODE="auto-fix"; SILENT_AUTO=true; NONINTERACTIVE=true;;
    0) MODE="exit";;
    *) echo -e "${RED}❌ 输入无效，请重新选择。${RESET}"; MODE="menu";;
  esac
}

report_options_menu(){
  local choice value
  while :; do
    echo "JSON 输出: $JSON_OUT | JSON 文件: ${JSON_PATH:-未设置}"
    echo "日志: $ENABLE_LOG | 日志文件: $LOG_FILE"
    echo "1) 切换 JSON 输出到屏幕  2) 设置 JSON 文件路径  3) 切换日志"
    echo "4) 设置日志路径  0) 返回主菜单"
    read -r -p '选择: ' choice || return
    case "$choice" in
      1) if $JSON_OUT; then JSON_OUT=false; else JSON_OUT=true; fi ;;
      2) read -r -p 'JSON 文件路径（空值取消）: ' value || continue; [ -n "$value" ] && JSON_PATH="$value" ;;
      3) if $ENABLE_LOG; then ENABLE_LOG=false; else ENABLE_LOG=true; fi ;;
      4) read -r -p '日志文件路径（空值取消）: ' value || continue; [ -n "$value" ] && LOG_FILE="$value" ;;
      0) return ;;
      *) echo '无效选项。' ;;
    esac
  done
}

# ================= 主程序 =================
jset "version" "6.3"
jset "log_file" "$LOG_FILE"
while :; do
  select_mode
  case "$MODE" in
    menu) continue ;;
    options) report_options_menu; continue ;;
    exit) break ;;
  esac

  init_log || echo "⚠ 日志不可写，继续运行但不记录到文件。"
  if [[ "$MODE" == check-only || "$MODE" == check-repair ]]; then
    if [[ "$MODE" == check-only ]]; then check_status; else check_and_self_heal; fi
  else
    need_root
    if ! confirm; then echo '已取消操作，未更改系统配置。'; continue; fi
    case "$MODE" in
      auto-fix|manual-fix)
        if ! $SILENT_AUTO && ! select_interface; then echo '网卡选择取消；未执行配置更改。'; continue; fi
        if $SILENT_AUTO; then SEL_IFACE="$(pick_default_interface)"; fi
        setup_selinux_booleans
        if [[ "$MODE" == manual-fix ]]; then
          echo -e "${CYAN}🧭 手动修复模式${RESET}"
          local_values="$(effective_policy 2>/dev/null || true)"
          ALLOW="$(printf '%s\n' "$local_values" | awk 'tolower($1)=="allowtcpforwarding"{print tolower($2);exit}')"
          PERMIT="$(printf '%s\n' "$local_values" | awk 'tolower($1)=="permittunnel"{print tolower($2);exit}')"
          echo -e "🔹 AllowTcpForwarding: ${ALLOW:-unknown}"
          echo -e "🔹 PermitTunnel: ${PERMIT:-unknown}"
          if [[ "${ALLOW:-no}" != yes || "${PERMIT:-no}" != yes ]]; then
            if confirm; then
              if fix_ssh_forwarding; then report '执行模式: manual-fix 完成'; jset 'mode' 'manual-fix'; else echo '修复未完成。'; jset 'mode' 'manual-fix_failed'; fi
            else echo '保留当前配置。'; jset 'mode' 'manual-fix_kept'; fi
          else echo '✅ 当前有效配置已满足转发策略。'; report '执行模式: manual-fix 已满足'; jset 'mode' 'manual-fix'; fi
        else
          if fix_ssh_forwarding; then report '执行模式: auto-fix 完成'; jset 'mode' 'auto-fix'; else echo '自动修复未完成。'; jset 'mode' 'auto-fix_failed'; fi
        fi
        ;;
      disable)
        if disable_forwarding; then
          echo -e "${YELLOW}🔒 SSH 转发已停用并验证。${RESET}"
          report "执行模式: disable 完成"
          jset "mode" "disable"
        else
          echo '❌ 停用策略未完成；已尝试回滚。'
          jset "mode" "disable_failed"
        fi
        ;;
      restore)
        if restore_backup; then report "执行模式: restore 完成"; jset "mode" "restore"; else report '执行模式: restore 失败或已取消'; jset 'mode' 'restore_failed'; fi
        ;;
    esac
  fi

  show_ssh_ports
  echo -e "\n──────────────────────────────────────────"
  echo -e "🧾 本次操作总结:"
  for line in "${OP_REPORT[@]}"; do echo "  • $line"; done
  echo -e "📦 日志: $LOG_FILE"
  echo -e "──────────────────────────────────────────"
  if $JSON_OUT; then _emit_json; printf '\n'; fi
  if [[ -n "${JSON_PATH:-}" ]]; then
    if _emit_json > "$JSON_PATH"; then echo "📝 JSON 报告已保存: $JSON_PATH"; else echo "❌ JSON 报告保存失败: $JSON_PATH"; fi
  fi
  break
done

# ble.sh 兼容的“友好退出”
exit 0

# #!/bin/bash
# # =========================================================
# # SSH Dynamic Forwarding Manager
# # 支持: Rocky / CentOS / openEuler / RHEL 系
# # 作者: ChatGPT (for wise user)
# # 模式:
# #   auto-fix    自动检测并修复所有问题
# #   manual-fix  每一步手动确认修复
# #   disable     禁用所有端口转发功能
# #   restore     从备份恢复原始配置
# # =========================================================
#
# CONFIG="/etc/ssh/sshd_config"
# BACKUP_DIR="/etc/ssh/backup"
# mkdir -p "$BACKUP_DIR"
# BACKUP_FILE="$BACKUP_DIR/sshd_config.bak.$(date +%Y%m%d-%H%M%S)"
#
# # ---------- 工具函数 ----------
# confirm() {
#     read -p "是否修复此项？(y/n): " ans
#     [[ "$ans" =~ ^[Yy]$ ]]
# }
#
# backup_config() {
#     if [ ! -f "$BACKUP_FILE" ]; then
#         cp "$CONFIG" "$BACKUP_FILE"
#         echo "🗂️ 已备份 SSH 配置到: $BACKUP_FILE"
#     fi
# }
#
# restart_sshd() {
#     echo "🔄 重启 sshd 服务..."
#     systemctl restart sshd
# }
#
# fix_ssh_forwarding() {
#     echo "⚙️ 启用 AllowTcpForwarding..."
#     sed -i '/^#\?AllowTcpForwarding/d' "$CONFIG"
#     sed -i '/^#\?PermitTunnel/d' "$CONFIG"
#     echo -e "\nAllowTcpForwarding yes\nPermitTunnel yes" >> "$CONFIG"
# }
#
# fix_selinux() {
#     echo "⚙️ 启用 SELinux 布尔项..."
#     setsebool -P ssh_use_tcpd on 2>/dev/null || true
#     setsebool -P ssh_sysadm_login on 2>/dev/null || true
#     setsebool -P allow_user_tcp_forwarding on 2>/dev/null || true
# }
#
# disable_forwarding() {
#     echo "🚫 禁用端口转发..."
#     sed -i '/AllowTcpForwarding/d' "$CONFIG"
#     sed -i '/PermitTunnel/d' "$CONFIG"
#     echo -e "AllowTcpForwarding no\nPermitTunnel no" >> "$CONFIG"
#     setsebool -P ssh_use_tcpd off 2>/dev/null || true
#     setsebool -P allow_user_tcp_forwarding off 2>/dev/null || true
# }
#
# restore_backup() {
#     echo "🔁 可用备份文件列表："
#     ls -1t "$BACKUP_DIR"/sshd_config.bak.* 2>/dev/null || { echo "❌ 未找到备份文件"; exit 1; }
#     read -p "请输入要恢复的备份文件路径: " restore_file
#     if [ -f "$restore_file" ]; then
#         cp "$restore_file" "$CONFIG"
#         echo "✅ 已恢复配置: $restore_file"
#         restart_sshd
#     else
#         echo "❌ 文件不存在"
#         exit 1
#     fi
# }
#
# # ---------- 模式选择 ----------
# MODE="$1"
# if [ -z "$MODE" ]; then
#     echo "用法: $0 [auto-fix|manual-fix|disable|restore]"
#     exit 0
# fi
#
# backup_config
#
# case "$MODE" in
# # ---------------------------------------------------------
# auto-fix)
#     echo "🔧 启动自动修复模式..."
#     fix_ssh_forwarding
#     fix_selinux
#     restart_sshd
#     echo "🎉 自动修复完成，可重新测试 ssh -D 代理。"
#     ;;
# # ---------------------------------------------------------
# manual-fix)
#     echo "🧭 启动手动修复模式..."
#     echo "检测中..."
#     ALLOW=$(sshd -T | grep allowtcpforwarding | awk '{print $2}')
#     SELINUX=$(getenforce)
#
#     echo "🔹 AllowTcpForwarding 状态: $ALLOW"
#     echo "🔹 SELinux 状态: $SELINUX"
#     echo "--------------------------------------------"
#
#     if [ "$ALLOW" != "yes" ]; then
#         echo "⚠️ 检测到 AllowTcpForwarding 未启用。"
#         confirm && fix_ssh_forwarding
#     else
#         echo "✅ AllowTcpForwarding 正常。"
#     fi
#
#     if [ "$SELINUX" = "Enforcing" ]; then
#         echo "⚠️ SELinux 正在强制模式，可能拦截转发。"
#         confirm && fix_selinux
#     else
#         echo "✅ SELinux 非强制模式。"
#     fi
#
#     restart_sshd
#     echo "🟢 手动修复完成。"
#     ;;
# # ---------------------------------------------------------
# disable)
#     echo "🚫 启动停用模式..."
#     disable_forwarding
#     restart_sshd
#     echo "🔒 已彻底关闭端口转发功能。"
#     ;;
# # ---------------------------------------------------------
# restore)
#     echo "🔁 启动恢复模式..."
#     restore_backup
#     ;;
# # ---------------------------------------------------------
# *)
#     echo "❌ 无效模式: $MODE"
#     echo "可选模式: auto-fix | manual-fix | disable | restore"
#     exit 1
#     ;;
# esac
#
