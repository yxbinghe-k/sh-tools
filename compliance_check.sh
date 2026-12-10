#!/bin/sh
# =============================================================================
#  Linux 操作系统合规检测脚本
#  基线：等保 2.0 三级（GB/T 22239-2019）Linux 主机安全通用要求
#  适用：RHEL / CentOS / Rocky / AlmaLinux / Fedora / Oracle Linux /
#        Ubuntu / Debian / openSUSE / SLES / 麒麟(Kylin) / 统信(UOS) /
#        openEuler / Anolis / 龙蜥 等主流及国产发行版
#  输出：<主机名>_<日期>.md
#
#  设计原则：
#   1. 只读检测，不修改系统任何配置；
#   2. 优先读取配置文件与 /proc、/sys 伪文件获取事实，命令仅作兜底；
#   3. 不依赖 systemctl / rpm / dpkg 等单一发行版工具，缺失时降级为文件判定；
#   4. 纯 POSIX sh 编写，可在 dash / bash / busybox ash 下运行。
#
#  用法：
#   sh compliance_check.sh                       # 终端交互填写报告信息并选择领域
#   sh compliance_check.sh --non-interactive     # 非交互全量检查
#   sh compliance_check.sh --areas 1,3,8         # 选择身份、审计、数据备份领域
#   sh compliance_check.sh -r /mnt/rootfs        # 离线检测已挂载的系统根目录
#
#  建议以 root 运行（/etc/shadow、/var/log/audit 等需 root 权限）。
# =============================================================================

VERSION="1.8.0"

SYSTEM_NAME=""; ASSET_ID=""; DEPARTMENT=""; OPERATOR=""; REVIEWER=""
REPORT_ID=""; PURPOSE="Linux 主机安全检查"; INTERACTIVE="auto"
LEVEL="3"; LEVEL_SET=0
AREAS="1,2,3,4,5,6,7,8,9"; AREAS_SET=0
WORKFLOW="check"
CREDENTIALS_ONLY=0

usage() {
    cat <<EOF
Linux 操作系统合规检测脚本 v${VERSION}（等保 2.0 三级基线）

用法: sh $0 [选项]

选项:
  -o, --output DIR   报告输出目录（默认：当前目录）
  -r, --root   DIR   待检测系统的根目录（默认：/，可用于离线镜像/救援模式）
      --level N      拟参考等保级别：1-5（默认：3；4/5暂不生成报告）
      --system-name NAME  系统/业务名称
      --asset-id ID       资产编号
      --department NAME   责任部门
      --operator NAME     检测人员
      --reviewer NAME     复核人员
      --report-id ID      报告编号（默认自动生成）
      --purpose TEXT      检查目的/范围说明
      --areas LIST        检查领域编号，如 1,3,8；默认全部 1-9
      --interactive       强制进入检测信息向导
      --non-interactive   不询问，未提供的信息标记为“未提供”
      --show-credentials  打开本机已部署组件凭据查看界面（仅交互 root 终端）
  -h, --help         显示本帮助

说明:
  * 检测与整改工作台均不自动修改被测主机配置；工作台会另生成整改计划文件；
  * 本脚本只具备第三级 Linux 主机检查映射；一级/二级选择仅以第三级口径作差距初筛，不能作为本级测评结论；
  * 第四级须完成第四级逐项映射后方可运行；第五级不在 GB/T 22239-2019 的要求描述范围内；
  * 变更类建议须经适用性核验、审批、备份和回退方案确认后由责任人执行；
  * 请尽量以 root 身份运行，否则涉及 /etc/shadow、审计日志的检测项将标记为“无法检测”。
EOF
}

# ---------------------------------------------------------------------------
# 0. 参数与运行环境
# ---------------------------------------------------------------------------
ROOT=""
OUTDIR="."

while [ $# -gt 0 ]; do
    case "$1" in
        -o|--output)
            [ -z "$2" ] && { printf '错误：%s 需要指定目录\n' "$1" >&2; exit 2; }
            OUTDIR="$2"; shift 2 ;;
        -r|--root)
            [ -z "$2" ] && { printf '错误：%s 需要指定根目录\n' "$1" >&2; exit 2; }
            ROOT="$2";   shift 2 ;;
        --level)
            [ -z "$2" ] && { printf '错误：%s 需要指定级别 1 至 5\n' "$1" >&2; exit 2; }
            LEVEL="$2"; LEVEL_SET=1; shift 2 ;;
        --system-name) [ -z "$2" ] && { printf '错误：%s 需要指定名称\n' "$1" >&2; exit 2; }; SYSTEM_NAME="$2"; shift 2 ;;
        --asset-id) [ -z "$2" ] && { printf '错误：%s 需要指定编号\n' "$1" >&2; exit 2; }; ASSET_ID="$2"; shift 2 ;;
        --department) [ -z "$2" ] && { printf '错误：%s 需要指定部门\n' "$1" >&2; exit 2; }; DEPARTMENT="$2"; shift 2 ;;
        --operator) [ -z "$2" ] && { printf '错误：%s 需要指定检测人员\n' "$1" >&2; exit 2; }; OPERATOR="$2"; shift 2 ;;
        --reviewer) [ -z "$2" ] && { printf '错误：%s 需要指定复核人员\n' "$1" >&2; exit 2; }; REVIEWER="$2"; shift 2 ;;
        --report-id) [ -z "$2" ] && { printf '错误：%s 需要指定编号\n' "$1" >&2; exit 2; }; REPORT_ID="$2"; shift 2 ;;
        --purpose) [ -z "$2" ] && { printf '错误：%s 需要指定说明\n' "$1" >&2; exit 2; }; PURPOSE="$2"; shift 2 ;;
        --areas) [ -z "$2" ] && { printf '错误：%s 需要指定领域编号\n' "$1" >&2; exit 2; }; AREAS="$2"; AREAS_SET=1; shift 2 ;;
        --interactive) INTERACTIVE="yes"; shift ;;
        --non-interactive) INTERACTIVE="no"; shift ;;
        --show-credentials) CREDENTIALS_ONLY=1; shift ;;
        -h|--help)   usage; exit 0 ;;
        *) printf '未知参数：%s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

case "$LEVEL" in 1|2|3|4|5) ;; *) printf '错误：--level 仅接受 1 至 5。\n' >&2; exit 2 ;; esac
case "$LEVEL" in
    4) printf '暂不可运行：当前脚本未完成第四级逐条控制项映射与验证，不生成可能被误读为四级结果的报告。\n' >&2; exit 5 ;;
    5) printf '暂不可运行：第五级采用特殊管理模式，GB/T 22239-2019 未描述第五级安全要求；请按主管部门及适用专门要求开展。\n' >&2; exit 5 ;;
esac

[ -n "$ROOT" ] && ROOT=$(printf '%s' "$ROOT" | sed 's:/*$::')
if [ -n "$ROOT" ] && [ ! -d "$ROOT" ]; then
    printf '错误：指定的根目录不存在：%s\n' "$ROOT" >&2
    exit 3
fi

# 领域菜单选择只影响运行哪些现有章节；未选择的章节不计入检查总数。
normalize_areas() {
    _input=$(printf '%s' "$1" | tr -d '[:space:]')
    [ -z "$_input" ] && return 1
    if [ "$_input" = "all" ] || [ "$_input" = "全部" ]; then
        printf '%s' '1,2,3,4,5,6,7,8,9'
        return 0
    fi
    _out=""; _old_ifs=$IFS; IFS=,
    for _area in $_input; do
        case "$_area" in 1|2|3|4|5|6|7|8|9) ;; *) IFS=$_old_ifs; return 1 ;; esac
        case ",$_out," in *,"$_area",*) ;; *) _out="${_out:+$_out,}$_area" ;; esac
    done
    IFS=$_old_ifs
    [ -n "$_out" ] || return 1
    printf '%s' "$_out"
}

AREAS=$(normalize_areas "$AREAS") || { printf '错误：--areas 仅接受 all 或 1-9 的逗号分隔编号。\n' >&2; exit 2; }

# 已部署组件凭据查看：仅列出明确登记或已知部署路径；明文只输出到交互终端。
credentials_menu() {
    if [ "$(id -u 2>/dev/null)" != 0 ]; then
        printf '凭据查看仅允许 root 用户执行。\n' >&2
        return 1
    fi
    if [ ! -t 0 ] || [ ! -t 1 ]; then
        printf '凭据查看需要本机交互终端；禁止重定向到日志或报告。\n' >&2
        return 1
    fi
    _cred_map="${CREDENTIAL_MAP:-/cdata/.compliance-deploy/credential-files.tsv}"
    _cred_list=$(mktemp "${TMPDIR:-/tmp}/compliance-credentials.XXXXXX") || return 1
    chmod 600 "$_cred_list" 2>/dev/null || { rm -f "$_cred_list"; return 1; }
    _cred_add() {
        _label=$1; _path=$2
        [ -f "$_path" ] && [ ! -L "$_path" ] || return 0
        _resolved=$(readlink -f "$_path" 2>/dev/null) || return 0
        case "$_resolved" in /cdata/*) ;; *) return 0 ;; esac
        printf '%s\t%s\n' "$_label" "$_path" >> "$_cred_list"
    }
    # 已知的产品部署文件位置；具体文件仍以目标机实际部署结果为准。
    _cred_add 'Graylog 管理员密码文件' '/cdata/graylog-stable/secrets/admin_password'
    _cred_add 'SamWaf 初始密码文件' '/cdata/samwaf/data/initial_password.txt'
    # 部署器可登记不同版本/自定义目录，格式：组件名<TAB>凭据文件绝对路径。
    if [ -r "$_cred_map" ] && [ -f "$_cred_map" ] && [ ! -L "$_cred_map" ]; then
        while IFS="$(printf '\t')" read -r _label _path; do
            case "$_path" in /*) ;; *) continue ;; esac
            case "$_path" in *'..'*|*' '*|*'|'*) continue ;; esac
            case "$_label" in *'|'*|*'\n'*) continue ;; esac
            [ -n "$_label" ] && [ -n "$_path" ] && _cred_add "$_label" "$_path"
        done < "$_cred_map"
    fi
    printf '\n=== 已部署组件凭据 ===\n'
    printf '只显示已登记且本机可读的凭据文件；其他部署位置需由部署器登记到 %s。\n' "$_cred_map"
    if [ ! -s "$_cred_list" ]; then
        printf '未找到已知凭据文件。\n'
        rm -f "$_cred_list"
        return 0
    fi
    awk -F '\t' '{printf "  %d) %s (%s)\n", NR, $1, $2}' "$_cred_list"
    printf '选择编号查看，0 返回：'
    IFS= read -r _cred_choice || _cred_choice=0
    case "$_cred_choice" in 0) rm -f "$_cred_list"; return 0 ;; *[!0-9]*|'') printf '无效编号。\n'; rm -f "$_cred_list"; return 2 ;; esac
    _cred_row=$(awk -F '\t' -v n="$_cred_choice" 'NR==n {print $1 "\t" $2; exit}' "$_cred_list")
    rm -f "$_cred_list"
    [ -n "$_cred_row" ] || { printf '未找到该编号。\n'; return 2; }
    _cred_path=${_cred_row#*$(printf '\t')}
    if [ ! -f "$_cred_path" ] || [ -L "$_cred_path" ] || [ ! -r "$_cred_path" ]; then
        printf '凭据文件状态已变化或不可读，拒绝显示。\n' >&2
        return 1
    fi
    _cred_stat=$(stat -c '%u %a' "$_cred_path" 2>/dev/null) || {
        printf '无法读取凭据文件属主和权限，拒绝显示。\n' >&2; return 1;
    }
    set -- $_cred_stat
    _cred_owner=$1; _cred_mode=$2
    if [ "$_cred_owner" != 0 ]; then
        printf '凭据文件属主 UID 不是 root，拒绝显示：UID=%s。\n' "$_cred_owner" >&2
        return 1
    fi
    case "$_cred_mode" in [0-7][0-7][0-7]) ;; *)
        printf '凭据文件权限格式异常（mode %s），拒绝显示。\n' "$_cred_mode" >&2
        return 1 ;;
    esac
    case "$_cred_mode" in *[1-7][0-7]|*[0-7][1-7])
        printf '凭据文件对 group/other 开放（mode %s），拒绝明文显示；请先按部署规范安全修复权限。\n' "$_cred_mode" >&2
        return 1 ;;
    esac
    printf '\n将要在当前终端显示敏感凭据。请确保屏幕无人旁观且终端未录屏。输入 SHOW 确认：'
    IFS= read -r _cred_confirm || _cred_confirm=""
    [ "$_cred_confirm" = SHOW ] || { printf '已取消。\n'; return 0; }
    _cred_label=$(printf '%s\n' "$_cred_row" | awk -F '\t' '{print $1}')
    printf '\n--- %s ---\n' "$_cred_label"
    cat "$_cred_path"
    printf '\n--- 凭据显示结束；请勿复制到工单、报告或聊天记录。---\n'
}

reports_menu() {
    [ -t 0 ] && [ -t 1 ] || { printf '报告浏览需要交互终端。\n' >&2; return 1; }
    _report_index=$(mktemp "${TMPDIR:-/tmp}/compliance-reports.XXXXXX") || return 1
    chmod 600 "$_report_index" 2>/dev/null || { rm -f "$_report_index"; return 1; }
    printf '\n=== 等保检测报告 ===\n'
    printf '  1) 等保合规检测报告（全部）\n  2) 分级检测报告（按拟参考级别筛选）\n  0) 返回\n'
    printf '请选择：'; IFS= read -r _report_kind || _report_kind=0
    case "$_report_kind" in
        0) rm -f "$_report_index"; return 0 ;;
        1) ;;
        2)
            printf '选择等级 1-5：'; IFS= read -r _report_grade || _report_grade=""
            case "$_report_grade" in 1|2|3|4|5) ;; *) printf '等级输入无效。\n'; rm -f "$_report_index"; return 2 ;; esac
            ;;
        *) printf '无效编号。\n'; rm -f "$_report_index"; return 2 ;;
    esac
    if [ "$_report_kind" = 2 ]; then
        if [ "$_report_grade" = 4 ] || [ "$_report_grade" = 5 ]; then
            printf '当前脚本尚未完成第%s级映射，不能生成该级报告；仅查找已有的历史文件。\n' "$_report_grade"
        fi
        find "$OUTDIR" -maxdepth 1 -type f -name '*.md' -print 2>/dev/null | while IFS= read -r _candidate; do
            grep -Fq "| 拟参考等保级别 | 第${_report_grade}级" "$_candidate" && printf '%s\n' "$_candidate"
        done | sort -r > "$_report_index"
    else
        find "$OUTDIR" -maxdepth 1 -type f -name '*.md' -print 2>/dev/null | sort -r > "$_report_index"
    fi
    if [ ! -s "$_report_index" ]; then
        printf '目录 %s 下尚无 Markdown 报告。\n' "$OUTDIR"
        rm -f "$_report_index"
        return 0
    fi
    printf '\n=== 已生成报告（目录：%s）===\n' "$OUTDIR"
    awk '{printf "  %d) %s\n", NR, $0}' "$_report_index"
    printf '输入编号查看，0 返回：'
    IFS= read -r _report_choice || _report_choice=0
    case "$_report_choice" in 0) rm -f "$_report_index"; return 0 ;; *[!0-9]*|'') printf '无效编号。\n'; rm -f "$_report_index"; return 2 ;; esac
    _report_file=$(sed -n "${_report_choice}p" "$_report_index")
    rm -f "$_report_index"
    case "$_report_file" in "$OUTDIR"/*.md) ;; *) printf '编号无效。\n'; return 2 ;; esac
    [ -f "$_report_file" ] || { printf '报告文件已不存在。\n'; return 1; }
    if command -v less >/dev/null 2>&1; then less -R "$_report_file"; else cat "$_report_file"; fi
}

# 现场安装前只做 SSH、Docker、存储和日志配置预检；此流程不安装、不修改主机。
deployment_preflight_menu() {
    [ -t 0 ] && [ -t 1 ] || { printf '部署预检需要交互终端。\n' >&2; return 1; }
    printf '\n=== 安装部署：现场环境预检 ===\n'
    printf '选择拟部署组件：\n'
    printf '  1) 基础组件：Docker Engine/Compose、必要系统工具、PAM 口令质量/失败锁定、auditd、单一防火墙、日志与轮转、时间同步、SELinux/AppArmor\n'
    printf '  2) ClamAV\n  3) SamWaf\n  4) JumpServer（请核实是否对应你提到的 umpServer）\n  5) Graylog\n  6) HFish\n  7) fail2ban（独立部署项）\n  8) 查看已部署组件凭据\n  0) 返回\n'
    printf '组件编号：'
    IFS= read -r _deploy_component || _deploy_component=0
    case "$_deploy_component" in
        0) return 0 ;;
        1) _deploy_name='基础组件：Docker/Compose、PAM、auditd、防火墙、日志/轮转、时间同步、MAC 与基础工具' ;;
        2) _deploy_name='ClamAV' ;;
        3) _deploy_name='SamWaf' ;;
        4) _deploy_name='JumpServer/umpServer（名称待现场确认）' ;;
        5) _deploy_name='Graylog' ;;
        6) _deploy_name='HFish' ;;
        7) _deploy_name='fail2ban' ;;
        8) credentials_menu; return $? ;;
        *) printf '无效编号。\n'; return 2 ;;
    esac
    printf 'SSH 目标（user@host 或 SSH config 别名；本机输入 local）：'
    IFS= read -r _deploy_target || _deploy_target=""
    case "$_deploy_target" in
        local) _deploy_local=1 ;;
        ''|[!A-Za-z0-9]*|*[!A-Za-z0-9_.@:-]*) printf '目标格式无效；请以字母/数字开头；未执行连接。\n' >&2; return 2 ;;
        *) _deploy_local=0 ;;
    esac
    _deploy_port=22
    if [ "$_deploy_local" != 1 ]; then
        printf 'SSH 端口 [22]：'; IFS= read -r _deploy_port_answer || _deploy_port_answer=""
        _deploy_port=${_deploy_port_answer:-22}
        case "$_deploy_port" in *[!0-9]*|'') printf '端口无效。\n' >&2; return 2 ;; esac
        [ "$_deploy_port" -ge 1 ] 2>/dev/null && [ "$_deploy_port" -le 65535 ] 2>/dev/null || { printf '端口范围无效。\n' >&2; return 2; }
    fi
    _deploy_script=$(mktemp "${TMPDIR:-/tmp}/compliance-preflight.XXXXXX") || return 1
    umask 077
    cat > "$_deploy_script" <<'PREFLIGHT'
set +e
printf 'hostname='; hostname -f 2>/dev/null || hostname 2>/dev/null
printf 'kernel='; uname -srmo 2>/dev/null || uname -a
printf 'architecture='; uname -m 2>/dev/null
printf '%s\n' '--- package manager ---'
for _pm in apt-get dnf yum zypper apk; do
    command -v "$_pm" >/dev/null 2>&1 && printf 'package_manager=%s path=%s\n' "$_pm" "$(command -v "$_pm")"
done
if command -v docker >/dev/null 2>&1; then
    docker version --format 'docker_server={{.Server.Version}}' 2>&1
    docker compose version 2>&1
    docker info --format 'docker_default_log_driver={{.LoggingDriver}}' 2>&1
    docker ps --format 'container={{.Names}} status={{.Status}} image={{.Image}}' 2>&1
    for _container_id in $(docker ps -aq 2>/dev/null); do
        docker inspect --format 'container={{.Name}} image={{.Config.Image}} status={{.State.Status}} ports={{json .NetworkSettings.Ports}} environment_keys={{range .Config.Env}}{{index (split . "=") 0}},{{end}} compose_project={{index .Config.Labels "com.docker.compose.project"}} compose_workdir={{index .Config.Labels "com.docker.compose.project.working_dir"}} compose_files={{index .Config.Labels "com.docker.compose.project.config_files"}} service={{index .Config.Labels "com.docker.compose.service"}} restart={{.HostConfig.RestartPolicy.Name}} network={{.HostConfig.NetworkMode}} log_driver={{.HostConfig.LogConfig.Type}} max_size={{index .HostConfig.LogConfig.Config "max-size"}} max_file={{index .HostConfig.LogConfig.Config "max-file"}}' "$_container_id" 2>/dev/null
        docker inspect --format '{{range .Mounts}}mount={{.Source}}=>{{.Destination}};{{end}}' "$_container_id" 2>/dev/null
    done
    printf '%s\n' '--- docker storage ---'
    docker system df 2>&1
else
    echo 'docker=missing'
fi
printf '%s\n' '--- known deployment locations (presence only) ---'
for _app_path in /cdata/graylog-stable /cdata/samwaf /cdata/hfish /cdata/jumpserver /cdata/umpServer /cdata/umpserver /opt/graylog /opt/samwaf /opt/hfish /opt/jumpserver; do
    [ -e "$_app_path" ] && { _app_kind=$( [ -d "$_app_path" ] && printf directory || printf file ); printf 'path=%s type=%s\n' "$_app_path" "$_app_kind"; }
done
printf '%s\n' '--- compose manifests (paths only; bounded scan) ---'
for _scan_root in /cdata /data /opt; do
    [ -d "$_scan_root" ] || continue
    find "$_scan_root" -maxdepth 4 -type f \( -name compose.yml -o -name compose.yaml -o -name docker-compose.yml -o -name docker-compose.yaml \) -print 2>/dev/null | sed -n '1,100p'
done
printf '%s\n' '--- credential-file status only (contents are never read) ---'
for _secret_file in /cdata/graylog-stable/secrets/admin_password /cdata/samwaf/data/initial_password.txt; do
    if [ -f "$_secret_file" ]; then
        _secret_mode=$(stat -c '%a' "$_secret_file" 2>/dev/null || stat -f '%Lp' "$_secret_file" 2>/dev/null || printf unknown)
        _secret_owner=$(stat -c '%u:%g' "$_secret_file" 2>/dev/null || stat -f '%u:%g' "$_secret_file" 2>/dev/null || printf unknown)
        printf 'credential_file=present path=%s mode=%s owner=%s\n' "$_secret_file" "$_secret_mode" "$_secret_owner"
    else
        printf 'credential_file=absent path=%s\n' "$_secret_file"
    fi
done
printf '%s\n' '--- storage ---'
df -P / /cdata 2>&1
printf '%s\n' '--- journal retention (effective config when available) ---'
if command -v systemd-analyze >/dev/null 2>&1; then
    _journald_effective=$(systemd-analyze cat-config systemd/journald.conf 2>/dev/null)
    printf '%s\n' "$_journald_effective" | grep -E '^[[:space:]]*(SystemMaxUse|MaxRetentionSec)=' | tail -n 10
    _journal_max=$(printf '%s\n' "$_journald_effective" | awk -F= '/^[[:space:]]*SystemMaxUse=/ {v=$2} END {if(v=="") v="未显式设置/使用默认值"; print v}')
    _journal_age=$(printf '%s\n' "$_journald_effective" | awk -F= '/^[[:space:]]*MaxRetentionSec=/ {v=$2} END {if(v=="") v="未显式设置/使用默认值"; print v}')
    printf 'effective_SystemMaxUse=%s\neffective_MaxRetentionSec=%s\n' "$_journal_max" "$_journal_age"
else
    echo 'systemd-analyze=unavailable'
fi
command -v journalctl >/dev/null 2>&1 && journalctl --disk-usage 2>&1
printf '%s\n' '--- listening ports ---'
command -v ss >/dev/null 2>&1 && ss -lnt 2>/dev/null | sed -n '1,80p'
PREFLIGHT
    _deploy_output="$OUTDIR/deployment_preflight_$(date '+%Y%m%d_%H%M%S')_$$.md"
    mkdir -p "$OUTDIR" 2>/dev/null || { rm -f "$_deploy_script"; return 1; }
    if [ "$_deploy_local" = 1 ]; then
        sh "$_deploy_script" > "${_deploy_output}.raw" 2>&1
        _deploy_rc=$?
    else
        ssh -p "$_deploy_port" -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ServerAliveCountMax=3 "$_deploy_target" 'sh -s' < "$_deploy_script" > "${_deploy_output}.raw" 2>&1
        _deploy_rc=$?
    fi
    rm -f "$_deploy_script"
    chmod 600 "${_deploy_output}.raw" 2>/dev/null
    {
        printf '# 部署前现场环境预检记录\n\n'
        printf '| 项目 | 内容 |\n| --- | --- |\n'
        printf '| 预备部署组件 | %s |\n' "$_deploy_name"
        printf '| 目标 | %s |\n' "$( [ "$_deploy_local" = 1 ] && printf '本机' || printf '%s:%s' "$(md_cell "$_deploy_target")" "$_deploy_port" )"
        printf '| SSH/命令退出状态 | %s |\n' "$_deploy_rc"
        printf '| 检查时间 | %s |\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
        printf '\n## 现场探测结果\n\n```text\n'
        cat "${_deploy_output}.raw"
        printf '\n```\n\n'
        printf '> 本次仅执行只读预检；没有安装软件、拉取镜像、启动容器或修改系统配置。报告列出的 Docker 环境标签、数据挂载、Compose 文件位置和凭据文件状态用于识别现场部署；凭据内容不会被读取。SSH 连接使用 BatchMode、连接超时和 keepalive 限制。后续部署须根据此目标的操作系统、架构、容器日志轮转、journald 有效上限、端口和存储，逐项对照现场已经批准并验证的日志策略；不把另一台主机的参数自动套用过来。\n'
    } > "$_deploy_output"
    chmod 600 "$_deploy_output" 2>/dev/null
    rm -f "${_deploy_output}.raw"
    printf '\n现场预检完成，记录：%s\n' "$_deploy_output"
    printf '本版本此菜单只完成现场预检，不会自动安装组件。\n'
}

if [ "$CREDENTIALS_ONLY" = 1 ]; then
    credentials_menu
    exit $?
fi

# 主菜单
if { [ "$INTERACTIVE" = "yes" ] || [ "$INTERACTIVE" = "auto" ]; } && [ -t 0 ]; then
    printf '\n=== Linux 主机安全检查工具 ===\n'
    printf '  1) 等保合规检测\n'
    printf '  2) 等保检测报告（浏览已生成报告）\n'
    printf '  3) 系统修复（检测后进入逐项工作台）\n'
    printf '  4) 安装部署（先做现场环境预检）\n'
    printf '  0) 退出\n'
    printf '请选择 [1]: '
    IFS= read -r _workflow_answer || _workflow_answer=""
    case "$_workflow_answer" in
        ""|1) WORKFLOW="check" ;;
        2) reports_menu; exit $? ;;
        3) WORKFLOW="remediate" ;;
        4) deployment_preflight_menu; exit $? ;;
        0) exit 0 ;;
        *) printf '错误：请输入 1、2、3、4 或 0。\n' >&2; exit 2 ;;
    esac
fi

# 选择用户提供的拟参考等级。GB/T 22240 定级结果仍需由责任方确认。
if { [ "$INTERACTIVE" = "yes" ] || [ "$INTERACTIVE" = "auto" ]; } && [ -t 0 ] && [ "$LEVEL_SET" != 1 ]; then
    printf '\n=== 选择拟参考等保级别 ===\n'
    printf '  1) 一级（以三级主机检查项作差距初筛）\n  2) 二级（以三级主机检查项作差距初筛）\n  3) 三级（当前脚本逐条映射口径）\n  4) 四级（映射完成前不可运行）\n  5) 五级（特殊管理；本脚本不可运行）\n'
    printf '请输入拟参考级别 [3]: '
    IFS= read -r _level_answer || _level_answer=""
    [ -n "$_level_answer" ] && LEVEL=$_level_answer
    case "$LEVEL" in 1|2|3|4|5) ;; *) printf '错误：请输入 1 至 5。\n' >&2; exit 2 ;; esac
    case "$LEVEL" in
        4) printf '暂不可运行：当前脚本未完成第四级逐条控制项映射与验证。\n' >&2; exit 5 ;;
        5) printf '暂不可运行：第五级采用特殊管理模式，GB/T 22239-2019 未描述第五级安全要求。\n' >&2; exit 5 ;;
    esac
fi

# 交互向导只收集报告元数据；检测范围和结果判定不因交互模式改变。
if [ "$INTERACTIVE" = "yes" ] || { [ "$INTERACTIVE" = "auto" ] && [ -t 0 ]; }; then
    if [ ! -t 0 ]; then
        printf '错误：交互向导需要终端输入，请改用 --non-interactive 或提供参数。\n' >&2
        exit 2
    fi
    printf '\n=== Linux 主机安全检查：报告信息 ===\n'
    printf '请填写报告元数据；直接回车保留“未提供”。未指定领域时默认运行全部现有检查。\n\n'
    if [ -z "$SYSTEM_NAME" ]; then printf '系统/业务名称 [未提供]: '; IFS= read -r _answer || _answer=""; SYSTEM_NAME=${_answer:-未提供}; fi
    if [ -z "$ASSET_ID" ]; then printf '资产编号 [未提供]: '; IFS= read -r _answer || _answer=""; ASSET_ID=${_answer:-未提供}; fi
    if [ -z "$DEPARTMENT" ]; then printf '责任部门 [未提供]: '; IFS= read -r _answer || _answer=""; DEPARTMENT=${_answer:-未提供}; fi
    if [ -z "$OPERATOR" ]; then printf '检测人员 [未提供]: '; IFS= read -r _answer || _answer=""; OPERATOR=${_answer:-未提供}; fi
    if [ -z "$REVIEWER" ]; then printf '复核人员 [未提供]: '; IFS= read -r _answer || _answer=""; REVIEWER=${_answer:-未提供}; fi
    if [ "$PURPOSE" = "Linux 主机安全检查" ]; then
        printf '检查目的/范围 [%s]: ' "$PURPOSE"; IFS= read -r _answer || _answer=""; PURPOSE=${_answer:-$PURPOSE}
    fi
    if [ "$AREAS_SET" != 1 ]; then
        printf '\n检查领域菜单（输入编号逗号分隔；回车=全选）：\n'
        printf '  1 身份鉴别     2 访问控制     3 安全审计\n'
        printf '  4 入侵防范     5 恶意代码防范 6 系统与内核安全\n'
        printf '  7 补丁与软件管理 8 数据安全与备份恢复 9 特权账号与运维安全\n'
        printf '选择 [全部]: '; IFS= read -r _answer || _answer=""
        if [ -n "$_answer" ]; then
            AREAS=$(normalize_areas "$_answer") || { printf '错误：领域编号无效，请使用 1-9 的逗号分隔编号。\n' >&2; exit 2; }
        fi
    fi
    printf '\n'
fi

area_selected() { case ",$AREAS," in *,$1,*) return 0 ;; *) return 1 ;; esac; }

area_names() {
    _names=""; _old_ifs=$IFS; IFS=,
    for _area in $AREAS; do
        case "$_area" in
            1) _name="身份鉴别" ;; 2) _name="访问控制" ;; 3) _name="安全审计" ;;
            4) _name="入侵防范" ;; 5) _name="恶意代码防范" ;; 6) _name="系统与内核安全" ;;
            7) _name="补丁与软件管理" ;; 8) _name="数据安全与备份恢复" ;; 9) _name="特权账号与运维安全" ;;
        esac
        _names="${_names:+$_names、}$_name"
    done
    IFS=$_old_ifs
    printf '%s' "$_names"
}

# 统一使用 C locale，保证数值、排序、字符类判断不受主机 locale 影响
LC_ALL=C
export LC_ALL

E="$ROOT/etc"
V="$ROOT/var"
U="$ROOT/usr"
B="$ROOT/boot"
if [ -n "$ROOT" ]; then
    PROC="${PROC:-$ROOT/proc}"
    SYS="${ROOT}/sys"
else
    PROC="${PROC:-/proc}"
    SYS="/sys"
fi

if [ ! -r "$E/passwd" ]; then
    printf '错误：%s 不存在或不可读。\n' "$E/passwd" >&2
    printf '请在 Linux 系统上运行，或用 -r 指定已挂载的系统根目录。\n' >&2
    exit 3
fi

TMP=$(mktemp -d 2>/dev/null) \
    || TMP=$(mktemp -d -t lc.XXXXXX 2>/dev/null) \
    || { TMP="/tmp/lc.$$"; mkdir -p "$TMP" || exit 4; }
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

BODY="$TMP/body.md"
HIGH="$TMP/high.md"
FINDINGS="$TMP/findings.md"
FOLLOWUP="$TMP/followup.md"
: > "$BODY"; : > "$HIGH"; : > "$FINDINGS"; : > "$FOLLOWUP"

n_total=0; n_ok=0; n_part=0; n_fail=0; n_na=0; n_manual=0; n_noperm=0

# ---------------------------------------------------------------------------
# 1. 通用辅助函数（全部基于文件读取）
# ---------------------------------------------------------------------------

# 当前是否为 root：读 /proc/self/status，避免依赖 id 命令
IS_ROOT=0
if [ -r "$PROC/self/status" ]; then
    _uid=$(awk '/^Uid:/{print $2; exit}' "$PROC/self/status" 2>/dev/null)
    [ "$_uid" = "0" ] && IS_ROOT=1
else
    [ "$(id -u 2>/dev/null)" = "0" ] && IS_ROOT=1
fi

CAN_SHADOW=0
[ -r "$E/shadow" ] && CAN_SHADOW=1

# 读取 /proc/sys 下的内核参数（点分键名，如 net.ipv4.ip_forward）
pval() {
    _f="$PROC/sys/$(printf '%s' "$1" | tr '.' '/')"
    if [ -r "$_f" ]; then
        read -r _v < "$_f" 2>/dev/null
        printf '%s' "$_v"
    fi
    return 0
}

# 从配置文件取第一个有效键值：conf_val 键 文件...
# 支持 key=value、key value、key = value，忽略注释
conf_val() {
    _k=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    shift
    for _f in "$@"; do
        [ -r "$_f" ] || continue
        _out=$(awk -v k="$_k" '
            { line=$0
              sub(/#.*/,"",line)
              gsub(/=/," ",line)
              gsub(/^[ \t]+/,"",line)
              n=split(line,a,/[ \t]+/)
              if (n>=2 && tolower(a[1])==k) { print a[2]; exit }
            }' "$_f" 2>/dev/null)
        if [ -n "$_out" ]; then
            case "$_out" in
                \"*\"|\'*\') _out=$(printf '%s' "$_out" | tr -d '"' | tr -d "'") ;;
            esac
            printf '%s' "$_out"
            return 0
        fi
    done
    return 1
}

# 在目录内递归搜索（返回匹配行，带文件名；自动排除整行注释）
# 使用 -R 跟随软链接：RHEL/CentOS 8+ 的 /etc/pam.d 下 PAM 文件多为 authselect 软链接
grep_etc() {
    _pat="$1"; shift
    for _p in "$@"; do
        [ -e "$_p" ] || continue
        grep -REs "$_pat" "$_p" 2>/dev/null | grep -vE ':[[:space:]]*#'
    done
}

# login.defs 取值
ldef() {
    [ -r "$E/login.defs" ] || return 0
    awk -v k="$1" '$1==k {print $2; exit}' "$E/login.defs" 2>/dev/null
}

# 从 PAM 配置行中取参数值：pam_arg "配置行" 参数名
pam_arg() {
    printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | tail -1
}

# sshd 配置：在线优先用 sshd -T 解析；离线时仅解析无 Include/Match 的简单主配置
sshd_get() {
    _kw=$1
    _has_match=0
    for _f in "$E"/ssh/sshd_config.d/*.conf "$SSHD"; do
        [ -r "$_f" ] || continue
        grep -qE '^[[:space:]]*Match[[:space:]]' "$_f" 2>/dev/null && _has_match=1
    done
    if [ "$_has_match" = 0 ] && [ -z "$ROOT" ] && command -v sshd >/dev/null 2>&1; then
        _v=$(sshd -T -f "$SSHD" 2>/dev/null | awk -v k="$_kw" '
            tolower($1)==tolower(k) { $1=""; sub(/^[ \t]+/,""); print; exit }')
        if [ -n "$_v" ]; then printf '%s' "$_v"; return 0; fi
    fi
    [ "$_has_match" = 0 ] || return 1
    grep -qE '^[[:space:]]*Include[[:space:]]' "$SSHD" 2>/dev/null && return 1
    [ -r "$SSHD" ] || return 1
    awk -v k="$_kw" '
        { line=$0
          sub(/#.*/,"",line)
          gsub(/=/," ",line)
          gsub(/^[ \t]+/,"",line)
          n=split(line,a,/[ \t]+/)
          if (n>=2 && tolower(a[1])==tolower(k)) { print a[2]; exit }
        }' "$SSHD" 2>/dev/null
}

# /etc/shadow 字段（1=用户 2=口令 3=最后修改 4=最短 5=最长 6=警告 7=失效 8=过期）
shadow_field() {
    [ "$CAN_SHADOW" = 1 ] || return 0
    awk -F: -v u="$1" -v i="$2" '$1==u {print $i; exit}' "$E/shadow" 2>/dev/null
}

# 用户是否在 /etc/shadow 中存在（NIS/LDAP 用户在本地 shadow 中可能没有条目）
shadow_has() {
    [ "$CAN_SHADOW" = 1 ] || return 1
    awk -F: -v u="$1" '$1==u {f=1} END {exit !f}' "$E/shadow" 2>/dev/null
}

# 是否为可登录 shell
is_login_shell() {
    case "$1" in
        ""|*/nologin|*/false|*/sync|*/shutdown|*/halt|*/suspend) return 1 ;;
    esac
    return 0
}

# 人类用户（UID 0 或 >=500，且拥有可登录 shell）
human_users() {
    awk -F: '($3==0 || ($3>=500 && $3<65534)) && $7!="" && $7 !~ /(nologin|false|sync|shutdown|halt|suspend)$/ {print $1}' \
        "$E/passwd" 2>/dev/null
}

# 所有非系统账户（含无登录 shell 的，用于口令类检查）
all_local_users() {
    awk -F: '$3!=65534 {print $1}' "$E/passwd" 2>/dev/null
}

# 八进制权限 -> 十进制
oct2dec() {
    awk -v s="$1" 'BEGIN { n=0; for (i=1;i<=length(s);i++) n=n*8+substr(s,i,1); print n }'
}

# 权限位是否包含写权限：who = g | o
perm_writable() {
    _mode="$1"; _who="$2"
    _d=$(printf '%s' "$_mode" | awk -v w="$_who" '
        { if (w=="o") c=substr($0,length($0),1); else c=substr($0,length($0)-1,1); print c }')
    case "$_d" in 2|3|6|7) return 0 ;; esac
    return 1
}

# 取文件权限（GNU/BusyBox/BSD stat 兼容），统一补齐为 3/4 位八进制
file_mode() {
    _m=$(stat -c '%a' "$1" 2>/dev/null)
    if [ -z "$_m" ]; then
        _m=$(stat -f '%Lp' "$1" 2>/dev/null)
    fi
    case "$_m" in
        [0-7])       _m="00$_m" ;;
        [0-7][0-7])  _m="0$_m" ;;
    esac
    printf '%s' "$_m"
}

# 取文件属主
file_user() {
    _u=$(stat -c '%U' "$1" 2>/dev/null)
    [ -z "$_u" ] && _u=$(stat -f '%Su' "$1" 2>/dev/null)
    printf '%s' "$_u"
}

# 十六进制转十进制（端口）
hex2dec() {
    awk -v h="$1" 'BEGIN {
        n=0; h=tolower(h)
        for (i=1;i<=length(h);i++) {
            c=index("0123456789abcdef", substr(h,i,1))-1
            if (c<0) c=0
            n=n*16+c
        }
        print n
    }'
}

# 监听端口列表（读 /proc/net/tcp[6]，状态 0A = LISTEN）
listen_ports() {
    for _f in "$PROC/net/tcp" "$PROC/net/tcp6"; do
        [ -r "$_f" ] || continue
        awk 'NR>1 && $4=="0A" { n=split($2,a,":"); print a[n] }' "$_f" 2>/dev/null
    done | sort -u
}

# 端口号对应的服务名
port_name() {
    case "$1" in
        21) echo "FTP" ;;          23) echo "Telnet" ;;
        25) echo "SMTP" ;;         69) echo "TFTP" ;;
        111) echo "rpcbind" ;;     135) echo "MS-RPC" ;;
        137|138|139) echo "NetBIOS" ;; 445) echo "SMB" ;;
        512) echo "rexec" ;;       513) echo "rlogin" ;;
        514) echo "rsh" ;;         873) echo "rsync" ;;
        2049) echo "NFS" ;;        2375|2376) echo "Docker API" ;;
        3306) echo "MySQL" ;;      3389) echo "RDP" ;;
        5432) echo "PostgreSQL" ;; 5900) echo "VNC" ;;
        6379) echo "Redis" ;;      9200) echo "Elasticsearch" ;;
        11211) echo "Memcached" ;; 27017) echo "MongoDB" ;;
        *) echo "未知服务" ;;
    esac
}

# 进程快照：一次性读取 /proc，避免反复扫描
PROCS=" "
CMDS=" "
for _d in "$PROC"/[0-9]*; do
    [ -d "$_d" ] || continue
    if [ -r "$_d/comm" ]; then
        read -r _n < "$_d/comm" 2>/dev/null
        [ -n "$_n" ] && PROCS="$PROCS$_n "
    fi
    if [ -r "$_d/cmdline" ]; then
        _c=$(tr '\0' ' ' < "$_d/cmdline" 2>/dev/null | cut -c1-200)
        [ -n "$_c" ] && CMDS="$CMDS$_c | "
    fi
done

proc_running() {
    case "$PROCS" in *" $1 "*) return 0 ;; esac
    return 1
}

cmd_running() {
    case "$CMDS" in *"$1"*) return 0 ;; esac
    return 1
}

# 服务是否开机自启（systemd wants 链接 / SysV rc*.d 链接）
svc_enabled() {
    _unit="$1"; _sysv="$2"
    for _base in "$E/systemd/system" "$U/lib/systemd/system" "$ROOT/lib/systemd/system"; do
        [ -d "$_base" ] || continue
        for _w in "$_base"/*.wants/"$_unit" "$_base"/*.requires/"$_unit"; do
            if [ -e "$_w" ] || [ -L "$_w" ]; then return 0; fi
        done
    done
    if [ -n "$_sysv" ]; then
        for _r in "$E"/rc[0-6S].d/S[0-9][0-9]"$_sysv"; do
            [ -e "$_r" ] && return 0
        done
    fi
    return 1
}

# 服务综合状态字符串
svc_state() {
    _s=""
    proc_running "$1" && _s="运行中" || _s="未运行"
    if svc_enabled "$2" "$3"; then _s="$_s，已开机自启"; else _s="$_s，未开机自启"; fi
    printf '%s' "$_s"
}

# 状态标签
st_label() {
    case "$1" in
        OK)     printf '✅ 主机侧通过' ;;
        PART)   printf '⚠️ 部分合规' ;;
        FAIL)   printf '❌ 不合规' ;;
        NA)     printf '➖ 不适用' ;;
        MANUAL) printf '❓ 待人工确认' ;;
        NOPERM) printf '🔒 无法检测' ;;
        *)      printf '%s' "$1" ;;
    esac
}

# 检查项与 GB/T 22239-2019 控制点的映射。映射表示关联的标准控制点，
# 不表示单项主机检查足以证明该控制点整体符合；自定阈值和强化项会明确标注。
control_ref() {
    if [ "$LEVEL" != 3 ]; then
        printf '第三级参考映射；未完成第%s级逐条条款映射，本项结果不得作为第%s级符合/不符合判定' "$LEVEL" "$LEVEL"
        return 0
    fi
    case "$1" in
        1.1) printf '%s' 'GB/T 22239-2019 8.1.4.1(a)' ;;
        1.2|1.3|1.4|1.5|1.6|1.7|1.8) printf '%s' 'GB/T 22239-2019 8.1.4.1(a)；长度/类别/周期/历史次数为本脚本检查配置，非该条原文数值' ;;
        1.9) printf '%s' 'GB/T 22239-2019 8.1.4.1(a)、8.1.4.2(a)(c)' ;;
        1.10|1.11) printf '%s' 'GB/T 22239-2019 8.1.4.1(b)' ;;
        1.12) printf '%s' 'GB/T 22239-2019 8.1.4.1(c)；远程通道保护的主机侧证据' ;;
        1.13) printf '%s' 'GB/T 22239-2019 8.1.4.4(b)' ;;
        1.14) printf '%s' 'GB/T 22239-2019 8.1.4.1(d)' ;;
        1.15) printf '%s' 'GB/T 22239-2019 8.1.4.1(c)；具体算法清单属补充加固口径' ;;
        1.16) printf '%s' '补充主机加固项；与 GB/T 22239-2019 8.1.4.2(c) 共享账号控制相关，标准未直接规定禁止 root 远程登录' ;;
        2.1) printf '%s' 'GB/T 22239-2019 8.1.4.2(a)(d)；完整授权关系需结合台账人工核验' ;;
        2.2) printf '%s' 'GB/T 22239-2019 8.1.4.2(b)' ;;
        2.3) printf '%s' 'GB/T 22239-2019 8.1.4.2(c)' ;;
        2.4) printf '%s' 'GB/T 22239-2019 8.1.4.2(d)、8.1.5.1/8.1.5.3、8.1.7.1(c)；需结合职责与授权人工核验' ;;
        2.5|2.6) printf '%s' 'GB/T 22239-2019 8.1.4.2(a)(d)；sudo/su 配置是主机侧辅助证据' ;;
        2.7|2.8|2.9|2.10) printf '%s' 'GB/T 22239-2019 8.1.4.2(e)(f)；文件权限基线为主机侧实现证据' ;;
        2.11|2.12) printf '%s' 'GB/T 22239-2019 8.1.4.2(g)；检测到 MAC 机制不等于已验证安全标记策略有效' ;;
        3.*) printf '%s' 'GB/T 22239-2019 8.1.4.3、8.1.5.2；规则、字段、留存及集中分析须结合实际审计链路核验' ;;
        4.1|4.2|4.3|4.4) printf '%s' 'GB/T 22239-2019 8.1.4.4(a)(b)' ;;
        4.7) printf '%s' 'GB/T 22239-2019 8.1.4.4(e)、8.1.5.4(e)；补丁及漏洞处置仍需台账/评估证据' ;;
        4.8|4.9) printf '%s' 'GB/T 22239-2019 8.1.4.4(f)、8.1.5.4(f)；主机探针不能单独证明集中检测/告警有效' ;;
        4.5|4.6|4.10) printf '%s' 'GB/T 22239-2019 8.1.3.1、8.1.4.1(c)；主机规则不能单独证明网络边界策略有效' ;;
        4.11) printf '%s' 'GB/T 22239-2019 8.1.4.4(d)；本项需确认业务输入校验覆盖范围' ;;
        5.1|5.2|5.3) printf '%s' 'GB/T 22239-2019 8.1.4.5；软件存在/进程运行不等于防护和更新有效' ;;
        5.4|5.5) printf '%s' 'GB/T 22239-2019 8.1.4.6；需核验证明链、策略、报警及结果留存' ;;
        6.*) printf '%s' '主机加固扩展项；辅助支撑 GB/T 22239-2019 8.1.4.2/8.1.4.4/8.1.4.6，不作为独立等保符合结论' ;;
        7.1) printf '%s' 'GB/T 22239-2019 8.1.4.4(e)、8.1.5.4(e)；补丁时限为运维策略，需结合漏洞风险/测试评估' ;;
        7.4|7.5) printf '%s' '补充运维风险检查；用于支持 GB/T 22239-2019 8.1.4.4(e) 漏洞处置，EOL/组件风险须按厂商公告及资产范围复核' ;;
        7.2) printf '%s' '补充软件供应链检查；仓库签名配置不单独证明软件来源可信' ;;
        7.3) printf '%s' 'GB/T 22239-2019 8.1.4.4(a)(b)' ;;
        8.1) printf '%s' 'GB/T 22239-2019 8.1.4.10；swap 配置不能证明运行时加密或介质擦除' ;;
        8.2) printf '%s' 'GB/T 22239-2019 8.1.4.7；主机完整性工具不能替代业务数据完整性核验' ;;
        8.3) printf '%s' 'GB/T 22239-2019 8.1.4.8；如涉及个人信息还需核验 8.1.4.11；存储/传输范围需结合数据分类与实际链路核验' ;;
        8.4) printf '%s' 'GB/T 22239-2019 8.1.4.9(c)；仅检查主机组件不能证明关键系统已实现热冗余' ;;
        8.5) printf '%s' 'GB/T 22239-2019 8.1.4.9(a)；备份成功性与恢复演练须人工/平台侧核验' ;;
        8.6) printf '%s' 'GB/T 22239-2019 8.1.4.9(b)；三级对象还应结合 9.1.4.9(d) 核验异地灾备与业务切换' ;;
        9.1|9.2) printf '%s' 'GB/T 22239-2019 8.1.4.2(d)、8.1.5.1/8.1.5.3、8.1.7.1(c)；授权合理性需对照岗位职责核验' ;;
        9.3) printf '%s' 'GB/T 22239-2019 8.1.4.3、8.1.5.2' ;;
        9.4|9.5) printf '%s' 'GB/T 22239-2019 8.1.4.2(c)；root 远程登录阈值/账号生命周期细则属补充策略' ;;
        *) printf '%s' '补充主机检查；需结合定级对象、标准全文和测评单元确认适用性' ;;
    esac
}

# 去掉 --root 前缀，用于报告展示
disp() {
    printf '%s' "$1" | sed "s|^$ROOT||"
}

# 将用户输入或检测详情安全地压成 Markdown 表格单元格
md_cell() {
    printf '%s' "$1" | tr '\n\r\t' '   ' | sed 's/|/\\|/g; s/  */ /g; s/^ *//; s/ *$//'
}

# 输出一行检测结果
# add_row 编号 检测项 风险等级 状态 详情
add_row() {
    _id="$1"; _name="$2"; _lvl="$3"; _st="$4"; _detail="$5"
    _ref=$(control_ref "$_id")
    _detail=$(md_cell "$_detail")
    _name_md=$(md_cell "$_name")
    _ref_md=$(md_cell "$_ref")
    _len=$(printf '%s' "$_detail" | wc -c | tr -d ' ')
    if [ "${_len:-0}" -gt 2000 ]; then
        _detail=$(printf '%s' "$_detail" | cut -c1-2000)"…"
    fi
    printf '| %s | %s | %s | %s | %s | %s |\n' \
        "$_id" "$_name_md" "$_lvl" "$(st_label "$_st")" "$_ref_md" "$_detail" >> "$BODY"
    n_total=$((n_total + 1))
    case "$_st" in
        OK)     n_ok=$((n_ok + 1)) ;;
        PART)   n_part=$((n_part + 1)) ;;
        FAIL)   n_fail=$((n_fail + 1)) ;;
        NA)     n_na=$((n_na + 1)) ;;
        MANUAL) n_manual=$((n_manual + 1)) ;;
        NOPERM) n_noperm=$((n_noperm + 1)) ;;
    esac
    if [ "$_st" = "FAIL" ] || [ "$_st" = "PART" ]; then
        printf '| F-%s | %s | %s | %s | %s | 待指定 | 待填写 | 待补充整改/复核证据 |\n' \
            "$_id" "$_name_md" "$_lvl" "$(st_label "$_st")" "$_detail" >> "$FINDINGS"
    fi
    if [ "$_st" = "FAIL" ] && [ "$_lvl" = "高" ]; then
        printf '| F-%s | %s | %s | %s | %s |\n' \
            "$_id" "$_name_md" "$_lvl" "$(st_label "$_st")" "$_detail" >> "$HIGH"
    fi
    if [ "$_st" = "MANUAL" ] || [ "$_st" = "NOPERM" ]; then
        printf '| %s | %s | %s | %s | %s |\n' \
            "$_id" "$_name_md" "$_lvl" "$(st_label "$_st")" "$_detail" >> "$FOLLOWUP"
    fi
}

# 输出章节标题
section() {
    printf '\n### %s\n\n| 编号 | 检测项 | 等级 | 结果 | 标准/映射口径 | 检测详情 |\n| --- | --- | :---: | :---: | --- | --- |\n' "$1" >> "$BODY"
}

# 在多个配置文件中查找最后一条命令输出的第一行（用于 pam 等）
first_line() {
    sed -n '1p'
}

# ---------------------------------------------------------------------------
# 2. 系统基础信息（全部来自文件）
# ---------------------------------------------------------------------------
os_get() {
    awk -F= -v k="$1" '$1==k {v=$2; gsub(/^"|"$/,"",v); print v; exit}' "$2" 2>/dev/null
}

OS_ID=""; OS_VER=""; OS_PRETTY=""; OS_FILE=""
for _f in "$E/os-release" "$U/lib/os-release" "$E/kylin-release" "$E/uos-release" \
          "$E/openEuler-release" "$E/anolis-release" "$E/centos-release" \
          "$E/redhat-release" "$E/system-release" "$E/SuSE-release"; do
    [ -r "$_f" ] || continue
    _id=$(os_get ID "$_f"); _ver=$(os_get VERSION_ID "$_f"); _pretty=$(os_get PRETTY_NAME "$_f")
    if [ -z "$_pretty" ]; then _pretty=$(sed -n '1p' "$_f" 2>/dev/null); fi
    if [ -n "$_pretty" ] || [ -n "$_id" ]; then
        OS_ID="${_id:-unknown}"; OS_VER="$_ver"; OS_PRETTY="${_pretty:-unknown}"; OS_FILE="$_f"
        break
    fi
done
[ -z "$OS_ID" ] && [ -r "$E/debian_version" ] && { OS_ID="debian"; OS_VER=$(sed -n '1p' "$E/debian_version"); OS_PRETTY="Debian $OS_VER"; }

KERNEL=""
[ -r "$PROC/sys/kernel/osrelease" ] && read -r KERNEL < "$PROC/sys/kernel/osrelease"
[ -z "$KERNEL" ] && KERNEL="未知"

HOST=""
[ -r "$PROC/sys/kernel/hostname" ] && read -r HOST < "$PROC/sys/kernel/hostname"
[ -z "$HOST" ] && [ -r "$E/hostname" ] && read -r HOST < "$E/hostname"
[ -z "$HOST" ] && HOST="unknown-host"

NOW=$(date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null)
[ -z "$NOW" ] && NOW="未知"
DATE_TAG=$(date '+%Y%m%d' 2>/dev/null)
[ -z "$DATE_TAG" ] && DATE_TAG="unknown-date"
TIME_TAG=$(date '+%H%M%S' 2>/dev/null)
[ -z "$TIME_TAG" ] && TIME_TAG="unknown-time"

# 本机 IP：解析 /proc/net/fib_trie 中带 "32 host LOCAL" 的地址
IPS=""
if [ -r "$PROC/net/fib_trie" ]; then
    IPS=$(awk '
        /^[ \t]*\|-- /{ ip=$2 }
        /32 host LOCAL/ { if (ip != "") print ip; ip="" }
    ' "$PROC/net/fib_trie" 2>/dev/null | grep -v '^127\.' | sort -u | tr '\n' ' ' | sed 's/ *$//')
fi
[ -z "$IPS" ] && IPS="未获取"

CPU_NUM=$(grep -c '^processor' "$PROC/cpuinfo" 2>/dev/null)
[ -z "$CPU_NUM" ] && CPU_NUM="未知"
MEM_TOTAL=""
if [ -r "$PROC/meminfo" ]; then
    MEM_TOTAL=$(awk '/^MemTotal:/{printf "%.1f GB", $2/1024/1024}' "$PROC/meminfo" 2>/dev/null)
fi
[ -z "$MEM_TOTAL" ] && MEM_TOTAL="未知"

UP_DAYS=""
if [ -r "$PROC/uptime" ]; then
    UP_DAYS=$(awk '{printf "%d", $1/86400}' "$PROC/uptime" 2>/dev/null)
fi
[ -z "$UP_DAYS" ] && UP_DAYS="未知"

# 输出文件名：主机名_日期.md
SAFE_HOST=$(printf '%s' "$HOST" | tr -c 'A-Za-z0-9._-' '_')
[ -z "$SYSTEM_NAME" ] && SYSTEM_NAME="未提供"
[ -z "$ASSET_ID" ] && ASSET_ID="未提供"
[ -z "$DEPARTMENT" ] && DEPARTMENT="未提供"
[ -z "$OPERATOR" ] && OPERATOR="未提供"
[ -z "$REVIEWER" ] && REVIEWER="未提供"
[ -z "$REPORT_ID" ] && REPORT_ID="LC-${SAFE_HOST}-${DATE_TAG}-${TIME_TAG}-$$"
REPORT="$OUTDIR/${SAFE_HOST}_${DATE_TAG}_${TIME_TAG}_$$.md"
_meta_missing=0
for _meta_value in "$SYSTEM_NAME" "$ASSET_ID" "$DEPARTMENT" "$OPERATOR" "$REVIEWER"; do
    [ "$_meta_value" = "未提供" ] && _meta_missing=$((_meta_missing + 1))
done

mkdir -p "$OUTDIR" 2>/dev/null || { printf '错误：无法创建输出目录 %s\n' "$OUTDIR" >&2; exit 4; }
umask 077

# ---------------------------------------------------------------------------
# 3. 常用配置文件路径
# ---------------------------------------------------------------------------
PASSWD="$E/passwd"
SHADOW="$E/shadow"
GROUP="$E/group"
GSHADOW="$E/gshadow"
LOGIN_DEFS="$E/login.defs"
SSHD="$E/ssh/sshd_config"
PAM="$E/pam.d"

# ---------------------------------------------------------------------------
# 一、身份鉴别
# ---------------------------------------------------------------------------
if area_selected 1; then
section "1. 身份鉴别"

# 1.1 用户身份标识唯一性
chk_1_1() {
    _dup=$(awk -F: '($3==0 || ($3>=500 && $3<65534)) {
                u[$3] = u[$3] " " $1; c[$3]++
            }
            END {
                for (k in c) if (c[k] > 1) {
                    n=split(u[k], a, " "); s=""
                    for (i=1;i<=n;i++) s = s (i>1?",":"") a[i]
                    printf "UID %s -> %s；", k, s
                }
            }' "$PASSWD" 2>/dev/null)
    if [ -z "$_dup" ]; then
        add_row "1.1" "用户身份标识唯一性" "高" OK \
            "可登录账户中未发现不同用户名共用同一 UID（检查 /etc/passwd，范围 UID 0 及 ≥500）"
    else
        add_row "1.1" "用户身份标识唯一性" "高" FAIL \
            "存在共用 UID 的账户：${_dup}建议为每个用户分配唯一 UID，避免审计无法定位到人"
    fi
}

# 1.2 密码复杂度策略
chk_1_2() {
    _pwq="$E/security/pwquality.conf"
    _files=""
    for _f in "$E"/security/pwquality.conf.d/*.conf; do
        [ -r "$_f" ] && _files="$_f $_files"
    done
    _files="$_pwq $_files"
    _minlen=$(conf_val minlen $_files)
    _minclass=$(conf_val minclass $_files)
    _dcredit=$(conf_val dcredit $_files)
    _ucredit=$(conf_val ucredit $_files)
    _lcredit=$(conf_val lcredit $_files)
    _ocredit=$(conf_val ocredit $_files)

    _pam=$(grep_etc 'pam_(pwquality|cracklib)\.so' "$PAM" | head -1)
    if [ -n "$_pam" ]; then
        _pamv=$(pam_arg "$_pam" minlen); [ -n "$_pamv" ] && _minlen=$_pamv
        _pamv=$(pam_arg "$_pam" dcredit); [ -n "$_pamv" ] && _dcredit=$_pamv
        _pamv=$(pam_arg "$_pam" ucredit); [ -n "$_pamv" ] && _ucredit=$_pamv
        _pamv=$(pam_arg "$_pam" lcredit); [ -n "$_pamv" ] && _lcredit=$_pamv
        _pamv=$(pam_arg "$_pam" ocredit); [ -n "$_pamv" ] && _ocredit=$_pamv
        _pamv=$(pam_arg "$_pam" minclass); [ -n "$_pamv" ] && _minclass=$_pamv
    fi

    _len=${_minlen:-0}
    _classes=0
    [ -n "$_dcredit" ] && [ "$_dcredit" -lt 0 ] 2>/dev/null && _classes=$((_classes + 1))
    [ -n "$_ucredit" ] && [ "$_ucredit" -lt 0 ] 2>/dev/null && _classes=$((_classes + 1))
    [ -n "$_lcredit" ] && [ "$_lcredit" -lt 0 ] 2>/dev/null && _classes=$((_classes + 1))
    [ -n "$_ocredit" ] && [ "$_ocredit" -lt 0 ] 2>/dev/null && _classes=$((_classes + 1))

    _mc=0
    [ -n "$_minclass" ] && [ "$_minclass" -ge 3 ] 2>/dev/null && _mc=1

    if [ -z "$_pam" ] && [ -z "$_minlen" ]; then
        add_row "1.2" "密码复杂度策略" "高" FAIL \
            "未发现 pam_pwquality/pam_cracklib 配置，也未发现 pwquality.conf，系统未启用密码复杂度校验"
    elif [ -z "$_pam" ]; then
        add_row "1.2" "密码复杂度策略" "高" PART \
            "已配置密码复杂度参数（minlen=${_minlen}），但 PAM 未引用 pam_pwquality/pam_cracklib，策略不会实际生效"
    elif [ -z "$_minlen" ]; then
        add_row "1.2" "密码复杂度策略" "高" PART \
            "已启用 $(printf '%s' "$_pam" | sed 's/.*\(pam_[a-z]*\.so\).*/\1/')，但未显式设置 minlen（模块默认通常为 9）；建议显式配置 minlen=8 及 minclass=3"
    elif [ "$_len" -ge 8 ] 2>/dev/null && { [ "$_mc" = 1 ] || [ "$_classes" -ge 3 ]; }; then
        add_row "1.2" "密码复杂度策略" "高" OK \
            "最小长度=${_len}；字符类别约束：minclass=${_minclass:-未设}，dcredit=${_dcredit:-0} ucredit=${_ucredit:-0} lcredit=${_lcredit:-0} ocredit=${_ocredit:-0}（满足长度≥8且≥3类字符）"
    elif [ "$_len" -ge 8 ] 2>/dev/null; then
        add_row "1.2" "密码复杂度策略" "高" PART \
            "最小长度=${_len}，但未强制字符类别（minclass=${_minclass:-未设}，credit 约束仅 ${_classes} 类），建议要求大小写字母、数字、特殊字符至少 3 类"
    else
        add_row "1.2" "密码复杂度策略" "高" FAIL \
            "密码最小长度=${_len:-未设置}（要求≥8），复杂度约束不足，建议在 ${_pwq} 中设置 minlen=8 及 minclass=3"
    fi
}

# 1.3 密码有效期
chk_1_3() {
    _maxd=$(ldef PASS_MAX_DAYS)
    _bad=""
    _cnt=0
    _root_exception=""
    if [ "$CAN_SHADOW" = 1 ]; then
        for _u in $(human_users); do
            shadow_has "$_u" || continue
            _m=$(shadow_field "$_u" 5)
            _uid=$(awk -F: -v u="$_u" '$1==u {print $3; exit}' "$PASSWD" 2>/dev/null)
            # 90 天是本脚本的强化阈值，不是 GB/T 22239-2019 对所有账户的统一数值。
            # UID 0 凭据单独呈现为需审批的策略例外，不静默判为通过或不符合。
            if [ "$_uid" = 0 ]; then
                case "$_m" in
                    ""|-1) _root_exception="UID=0 账户 ${_u} 未设置有限的口令最长使用期限"; continue ;;
                    *)
                        if [ "$_m" -gt 90 ] 2>/dev/null; then
                            _root_exception="UID=0 账户 ${_u} 的最长使用期限为 ${_m} 天，超过脚本强化阈值 90 天"; continue
                        fi ;;
                esac
            fi
            case "$_m" in
                ""|-1)
                    _bad="$_bad $_u(未设置)"; _cnt=$((_cnt + 1)) ;;
                *)
                    if [ "$_m" -gt 90 ] 2>/dev/null; then
                        _bad="$_bad $_u(${_m}天)"; _cnt=$((_cnt + 1))
                    fi ;;
            esac
        done
    fi
    _note=""
    [ "$CAN_SHADOW" != 1 ] && _note="（未以 root 运行，未能逐用户校验 shadow）"
    if [ -z "$_maxd" ] && [ "$_cnt" = 0 ] && [ "$CAN_SHADOW" = 1 ]; then
        add_row "1.3" "密码有效期与更换周期" "高" FAIL \
            "/etc/login.defs 未设置 PASS_MAX_DAYS（新建账户缺少默认期限）；当前非 UID=0 可登录账户未发现超期；${_root_exception:+特权账户策略待审批：$_root_exception；}应按组织口令更新制度补充新账户默认策略并复核新建账户"
    elif [ -n "$_maxd" ] && [ "$_maxd" -le 90 ] 2>/dev/null && [ "$_cnt" = 0 ] && [ "$CAN_SHADOW" = 1 ] && [ -z "$_root_exception" ]; then
        add_row "1.3" "密码有效期与更换周期" "高" OK \
            "PASS_MAX_DAYS=${_maxd}（≤90 天，脚本强化阈值），可登录账户口令最长使用期限均符合该阈值${_note}"
    elif [ -n "$_maxd" ] && [ "$_maxd" -le 90 ] 2>/dev/null && [ "$_cnt" = 0 ] && [ "$CAN_SHADOW" = 1 ] && [ -n "$_root_exception" ]; then
        add_row "1.3" "密码有效期与更换周期" "高" PART \
            "普通可登录账户符合本脚本 90 天强化阈值；${_root_exception}。请依据组织口令更新制度审批特权账户策略/例外，并提供轮换、MFA、保险箱或堡垒机等控制证据；不可据此直接判定整体合规"
    elif [ "$CAN_SHADOW" != 1 ]; then
        add_row "1.3" "密码有效期与更换周期" "高" NOPERM \
            "PASS_MAX_DAYS=${_maxd:-未设置}；未能读取 /etc/shadow 逐用户校验现有账户的口令期限，不能据默认值判定合规"
    else
        add_row "1.3" "密码有效期与更换周期" "高" FAIL \
            "PASS_MAX_DAYS=${_maxd:-未设置}；${_cnt} 个非 UID=0 可登录账户口令有效期超过脚本 90 天强化阈值或未设置：${_bad}；${_root_exception:+另有特权账户策略待审批：$_root_exception；}请依组织口令更新制度确定策略，90 天不是 GB/T 22239-2019 对所有账户规定的统一数值"
    fi
}

# 1.4 密码最短使用周期
chk_1_4() {
    _mind=$(ldef PASS_MIN_DAYS)
    _bad=""
    _cnt=0
    if [ "$CAN_SHADOW" = 1 ]; then
        for _u in $(human_users); do
            shadow_has "$_u" || continue
            _m=$(shadow_field "$_u" 4)
            case "$_m" in
                ""|0) _bad="$_bad $_u"; _cnt=$((_cnt + 1)) ;;
            esac
        done
    fi
    _note=""
    [ "$CAN_SHADOW" != 1 ] && _note="（未以 root 运行，未能逐用户校验 shadow）"
    if [ -n "$_mind" ] && [ "$_mind" -ge 1 ] 2>/dev/null && [ "$_cnt" = 0 ]; then
        add_row "1.4" "密码最短使用周期" "中" OK \
            "PASS_MIN_DAYS=${_mind}（≥1 天），可登录账户最短使用期均≥1 天，可防止立即改回原口令${_note}"
    elif [ "$CAN_SHADOW" != 1 ]; then
        add_row "1.4" "密码最短使用周期" "中" FAIL \
            "PASS_MIN_DAYS=${_mind:-未设置}，小于 1 天；未以 root 运行，未能逐用户校验 shadow"
    else
        add_row "1.4" "密码最短使用周期" "中" FAIL \
            "PASS_MIN_DAYS=${_mind:-未设置}；${_cnt} 个账户最短使用期为 0：${_bad}；建议设置为 1 天以上并配合禁止重复使用策略"
    fi
}

# 1.5 密码到期提醒
chk_1_5() {
    _warn=$(ldef PASS_WARN_AGE)
    _bad=""
    _cnt=0
    if [ "$CAN_SHADOW" = 1 ]; then
        for _u in $(human_users); do
            shadow_has "$_u" || continue
            _w=$(shadow_field "$_u" 6)
            case "$_w" in
                ""|0) _bad="$_bad $_u"; _cnt=$((_cnt + 1)) ;;
            esac
        done
    fi
    _note=""
    [ "$CAN_SHADOW" != 1 ] && _note="（未以 root 运行，未能逐用户校验 shadow）"
    if [ -n "$_warn" ] && [ "$_warn" -ge 7 ] 2>/dev/null && [ "$_cnt" = 0 ]; then
        add_row "1.5" "密码到期提醒" "低" OK \
            "PASS_WARN_AGE=${_warn}（≥7 天），到期前可提前告警${_note}"
    elif [ "$CAN_SHADOW" != 1 ]; then
        add_row "1.5" "密码到期提醒" "低" FAIL \
            "PASS_WARN_AGE=${_warn:-未设置}，小于 7 天；未以 root 运行，未能逐用户校验 shadow"
    else
        add_row "1.5" "密码到期提醒" "低" FAIL \
            "PASS_WARN_AGE=${_warn:-未设置}；${_cnt} 个账户无到期提醒：${_bad}；建议≥7 天"
    fi
}

# 1.6 禁止密码重复使用
chk_1_6() {
    _rem=$(grep_etc 'pam_(pwhistory|unix)\.so' "$PAM" \
            | sed -n 's/.*remember=\([0-9][0-9]*\).*/\1/p' | sort -n | tail -1)
    [ -z "$_rem" ] && _rem=$(conf_val remember "$E/security/pwhistory.conf")
    if [ -n "$_rem" ] && [ "$_rem" -ge 5 ] 2>/dev/null; then
        add_row "1.6" "禁止密码重复使用" "中" OK "PAM 已配置 remember=${_rem}（≥5 次），可防止近期口令复用"
    elif [ -n "$_rem" ]; then
        add_row "1.6" "禁止密码重复使用" "中" FAIL "remember=${_rem}，小于 5 次，建议在 pam_pwhistory/pam_unix 中设置 remember=5 以上"
    else
        add_row "1.6" "禁止密码重复使用" "中" FAIL "未配置 pam_pwhistory 或 remember 参数，允许立即复用历史口令"
    fi
}

# 1.7 空口令账户
chk_1_7() {
    if [ "$CAN_SHADOW" != 1 ]; then
        add_row "1.7" "空口令账户检查" "高" NOPERM \
            "/etc/shadow 不可读（当前非 root 或权限不足），无法判定空口令账户；请以 root 运行"
        return
    fi
    _empty=""
    _cnt=0
    while IFS=: read -r _u _h _rest; do
        [ -z "$_u" ] && continue
        if [ -z "$_h" ]; then
            _cnt=$((_cnt + 1))
            [ "$_cnt" -le 8 ] && _empty="$_empty $_u"
        fi
    done < "$SHADOW"
    # 兼容极老系统：口令字段直接写在 /etc/passwd
    _pwe=""
    for _pu in $(awk -F: '$2=="" {print $1}' "$PASSWD" 2>/dev/null); do
        if shadow_has "$_pu" && [ -z "$(shadow_field "$_pu" 2)" ]; then
            continue
        fi
        _pwe="$_pwe $_pu"
    done
    if [ -n "$_pwe" ]; then
        _pwen=$(printf '%s\n' "$_pwe" | wc -w | tr -d ' ')
        _cnt=$((_cnt + _pwen))
        _empty="$_empty $(printf '%s' "$_pwe" | tr '\n' ' ')"
    fi
    if [ "$_cnt" -eq 0 ]; then
        add_row "1.7" "空口令账户检查" "高" OK "未发现口令字段为空的账户（已检查 /etc/shadow 及 /etc/passwd）"
    else
        add_row "1.7" "空口令账户检查" "高" FAIL "发现 ${_cnt} 个空口令账户：${_empty}$( [ "$_cnt" -gt 8 ] && echo ' 等' )；应立即为其设置强口令或锁定账户"
    fi
}

# 1.8 弱口令账户（内置小字典抽样，仅本地离线比对）
chk_1_8() {
    if [ "$CAN_SHADOW" != 1 ]; then
        add_row "1.8" "弱口令账户检查" "高" NOPERM \
            "/etc/shadow 不可读，无法进行弱口令比对；请以 root 运行或使用专业弱口令扫描工具"
        return
    fi
    if ! command -v perl >/dev/null 2>&1; then
        add_row "1.8" "弱口令账户检查" "高" MANUAL \
            "系统缺少 perl，未启用字典比对；建议使用专业弱口令扫描工具核查"
        return
    fi
    _wl="123456,12345678,123456789,password,Password123,Passw0rd,p@ssw0rd,admin,Admin123,Admin@123,root,root123,qwerty,qwerty123,abc123,111111,000000,888888,666666,123123,1qaz2wsx,1q2w3e4r,zxcvbnm,asdfgh,letmein,welcome,monkey,dragon,iloveyou,test123,changeme,P@ssword1"
    _res=$(perl -e '
        my @pw = grep { length($_) } split(/,/, $ARGV[0]);
        my %seen; @pw = grep { !$seen{$_}++ } @pw;
        open(my $pf, "<", $ARGV[2]) or exit 3;
        my %uid;
        while (my $l = <$pf>) {
            chomp $l;
            my @p = split(/:/, $l, -1);
            next if @p < 4;
            $uid{$p[0]} = $p[2];
        }
        close($pf);
        open(my $fh, "<", $ARGV[1]) or exit 2;
        my @bad; my $unsup = 0; my $n = 0;
        while (my $l = <$fh>) {
            chomp $l;
            my @f = split(/:/, $l, -1);
            next if @f < 2;
            my $u = $f[0];
            next unless defined $uid{$u};
            next unless ($uid{$u} == 0 || ($uid{$u} >= 500 && $uid{$u} < 65534));
            my $h = $f[1];
            next if $h eq "" || $h =~ /^[!*]/;
            next unless $h =~ /^\$/;
            $n++;
            my @try = (@pw, $u, $u."123", $u."2024", $u."2025", $u."2026", ucfirst($u)."123");
            my $hit = ""; my $supported = 0;
            for my $p (@try) {
                my $c = crypt($p, $h);
                next unless defined $c && length($c) && $c ne "*0";
                $supported = 1;
                if ($c eq $h) { $hit = $p; last; }
            }
            if (!$supported) { $unsup++; next; }
            push @bad, $u if $hit ne "";
        }
        print "BAD:", join(",", @bad), "\n";
        print "UNSUP:$unsup\n";
        print "TOTAL:$n\n";
    ' "$_wl" "$SHADOW" "$PASSWD" 2>/dev/null)

    _bad=$(printf '%s\n' "$_res" | sed -n 's/^BAD://p')
    _unsup=$(printf '%s\n' "$_res" | sed -n 's/^UNSUP://p')
    _tot=$(printf '%s\n' "$_res" | sed -n 's/^TOTAL://p')
    if [ -z "$_tot" ]; then
        add_row "1.8" "弱口令账户检查" "高" MANUAL \
            "perl crypt 不可用，未能完成字典比对（可读 /etc/shadow，但无法校验哈希）；建议使用专业弱口令扫描工具"
        return
    fi
    if [ -n "$_bad" ]; then
        add_row "1.8" "弱口令账户检查" "高" FAIL \
            "以下账户口令命中内置弱口令字典：${_bad}（共校验 ${_tot} 个账户）；建议立即强制修改并使用强口令策略"
    elif [ -n "$_unsup" ] && [ "$_unsup" != "0" ]; then
        add_row "1.8" "弱口令账户检查" "高" PART \
            "内置弱口令字典未发现命中，但有 ${_unsup} 个账户使用当前 crypt 不支持的哈希算法（如 yescrypt），未能校验；建议使用专业工具复测"
    else
        add_row "1.8" "弱口令账户检查" "高" OK \
            "对 ${_tot} 个可登录账户使用内置弱口令字典（含用户名变体）比对，未发现弱口令（抽样检测，建议定期用专业工具复扫）"
    fi
}

# 1.9 UID=0 账户唯一性
chk_1_9() {
    _z=$(awk -F: '$3==0 {printf " %s", $1}' "$PASSWD" 2>/dev/null)
    _n=0
    _last=""
    for _u in $_z; do _n=$((_n + 1)); _last="$_u"; done
    if [ "$_n" -eq 1 ]; then
        add_row "1.9" "UID=0 账户唯一性检查" "高" OK \
            "UID 为 0 的账户共 1 个（${_last}），满足唯一性要求"
    elif [ "$_n" -eq 0 ]; then
        add_row "1.9" "UID=0 账户唯一性检查" "高" FAIL \
            "未发现 UID=0 的管理账户，/etc/passwd 配置异常，请人工核查"
    else
        add_row "1.9" "UID=0 账户唯一性检查" "高" FAIL \
            "发现 ${_n} 个 UID=0 的账户：${_z}；除 root 外的 UID=0 账户应删除或改为普通 UID"
    fi
}

# 1.10 登录失败处理与账户锁定
chk_1_10() {
    _pam=$(grep_etc 'pam_(faillock|tally2)\.so' "$PAM")
    _deny=$(printf '%s\n' "$_pam" | sed -n 's/.*deny=\([0-9][0-9]*\).*/\1/p' | sort -n | tail -1)
    _unlock=$(printf '%s\n' "$_pam" | sed -n 's/.*unlock_time=\([0-9][0-9]*\).*/\1/p' | sort -n | tail -1)
    [ -z "$_deny" ] && _deny=$(conf_val deny "$E/security/faillock.conf")
    [ -z "$_unlock" ] && _unlock=$(conf_val unlock_time "$E/security/faillock.conf")
    case "$_pam" in
        *pam_faillock*)
            [ -z "$_deny" ] && _deny=3
            [ -z "$_unlock" ] && _unlock=600 ;;
    esac
    if [ -z "$_pam" ]; then
        add_row "1.10" "登录失败处理与账户锁定" "高" FAIL \
            "未发现 pam_faillock/pam_tally2 配置，口令暴力破解无锁定保护"
    elif [ -n "$_deny" ] && [ "$_deny" -ge 1 ] 2>/dev/null && [ "$_deny" -le 5 ] 2>/dev/null \
         && [ -n "$_unlock" ] && [ "$_unlock" -ge 300 ] 2>/dev/null; then
        add_row "1.10" "登录失败处理与账户锁定" "高" OK \
            "已启用失败锁定：deny=${_deny}（≤5 次），unlock_time=${_unlock} 秒（≥300 秒）"
    else
        add_row "1.10" "登录失败处理与账户锁定" "高" PART \
            "已启用 pam_faillock/pam_tally2，deny=${_deny:-未设置}，unlock_time=${_unlock:-未设置}；建议 deny≤5、unlock_time≥300"
    fi
}

# 1.11 登录连接超时自动退出
chk_1_11() {
    _tm=$(grep -rhE 'TMOUT=' "$E/profile" "$E/bashrc" "$E/bash.bashrc" "$E/profile.d" 2>/dev/null \
            | grep -vE '^[[:space:]]*#' \
            | sed -n 's/.*TMOUT=["'\'']*\([0-9][0-9]*\).*/\1/p' | sort -n | head -1)
    _cai=$(sshd_get ClientAliveInterval)
    _cac=$(sshd_get ClientAliveCountMax)
    if [ -n "$_tm" ] && [ "$_tm" -le 600 ] 2>/dev/null && [ "$_tm" -gt 0 ]; then
        add_row "1.11" "登录连接超时自动退出" "中" OK \
            "已设置 TMOUT=${_tm} 秒（≤600 秒）；SSH 保活：ClientAliveInterval=${_cai:-未配置}，ClientAliveCountMax=${_cac:-未配置}"
    elif [ -n "$_cai" ] && [ "$_cai" -gt 0 ] 2>/dev/null && [ -n "$_cac" ] && [ "$_cac" -le 3 ] 2>/dev/null; then
        add_row "1.11" "登录连接超时自动退出" "中" PART \
            "未设置 shell TMOUT，但 SSH 已配置 ClientAliveInterval=${_cai}、ClientAliveCountMax=${_cac}（约 $((_cai * _cac)) 秒无响应断开）；本地控制台会话仍不会超时"
    else
        add_row "1.11" "登录连接超时自动退出" "中" FAIL \
            "未设置 TMOUT，SSH 也未配置 ClientAliveInterval/ClientAliveCountMax，登录会话可长期空闲保持"
    fi
}

# 1.12 远程管理加密传输
chk_1_12() {
    _sshd_run=0
    proc_running sshd && _sshd_run=1
    _ssh22=0
    for _p in $(listen_ports); do
        [ "$_p" = "22" ] && _ssh22=1
    done
    [ "$_ssh22" = 1 ] && _sshd_run=1
    _plain=""
    for _p in $(listen_ports); do
        case "$_p" in
            23) _plain="$_plain Telnet(23)";;
            513) _plain="$_plain rlogin(513)";;
            514) _plain="$_plain rsh(514)";;
            512) _plain="$_plain rexec(512)";;
            5900|5901) _plain="$_plain VNC(${_p})";;
        esac
    done
    if [ "$_sshd_run" = 1 ] && [ -z "$_plain" ]; then
        add_row "1.12" "远程管理加密传输" "高" OK "SSH 服务运行中，未发现 Telnet/rlogin/rsh 等明文远程管理服务监听"
    elif [ "$_sshd_run" = 1 ]; then
        add_row "1.12" "远程管理加密传输" "高" PART "SSH 已启用，但仍存在明文远程管理服务：${_plain}；应关闭"
    else
        add_row "1.12" "远程管理加密传输" "高" FAIL "未检测到 sshd 运行，且明文管理通道：${_plain:-未知}；远程管理缺少加密保护"
    fi
}

# 1.13 禁止 Telnet 等明文服务
chk_1_13() {
    _srv=""
    for _b in "$U/sbin/in.telnetd" "$U/sbin/telnetd" "$U/sbin/in.rlogind" \
              "$U/sbin/in.rshd" "$U/sbin/in.rexecd" "$U/sbin/in.tftpd"; do
        [ -e "$_b" ] && _srv="$_srv ${_b##*/}"
    done
    _cli=""
    for _b in "$U/bin/telnet" "$U/bin/rsh" "$U/bin/rlogin" "$U/bin/tftp"; do
        [ -e "$_b" ] && _cli="$_cli ${_b##*/}"
    done
    _cfg=""
    for _s in telnet rlogin rsh rexec tftp finger; do
        _f="$E/xinetd.d/$_s"
        [ -r "$_f" ] || continue
        if grep -qE '^[[:space:]]*disable[[:space:]]*=[[:space:]]*no' "$_f" 2>/dev/null; then
            _cfg="$_cfg $_s"
        fi
    done
    if [ -z "$_cfg" ] && [ -r "$E/inetd.conf" ]; then
        _cfg=$(grep -vE '^[[:space:]]*(#|$)' "$E/inetd.conf" 2>/dev/null \
                | grep -E '(telnet|rlogin|rsh|rexec|tftp|finger)' | sed 's/^[[:space:]]*//' | cut -c1-80 | tr '\n' ' ')
    fi
    _listen=""
    for _p in $(listen_ports); do
        case "$_p" in 23) _listen=" Telnet(23)";; 69) _listen="$_listen TFTP(69)";; esac
    done
    if [ -z "$_srv" ] && [ -z "$_cfg" ] && [ -z "$_listen" ] && [ -z "$_cli" ]; then
        add_row "1.13" "禁止 Telnet 等明文服务" "高" OK "未发现 telnet/rlogin/rsh/tftp 服务端程序、xinetd 配置及对应端口监听"
    elif [ -z "$_srv" ] && [ -z "$_cfg" ] && [ -z "$_listen" ]; then
        add_row "1.13" "禁止 Telnet 等明文服务" "高" PART \
            "未发现明文服务端在运行，但安装了明文客户端：${_cli}；建议卸载以避免明文传输使用"
    else
        add_row "1.13" "禁止 Telnet 等明文服务" "高" FAIL \
            "发现明文服务残留——服务端：${_srv:-无}；配置：${_cfg:-无}；监听：${_listen:-无}；应卸载或禁用"
    fi
}

# 1.14 双因素鉴别
chk_1_14() {
    _mfa=$(grep_etc 'pam_(google_authenticator|u2f|oath|yubico|radius|pkcs11)\.so' "$PAM" 2>/dev/null)
    _sshd_mfa=$(sshd_get AuthenticationMethods)
    if [ -n "$_mfa" ] && printf '%s' "$_mfa" | grep -q 'sshd'; then
        add_row "1.14" "双因素鉴别" "高" OK \
            "SSH 已接入第二因素 PAM 模块：$(printf '%s' "$_mfa" | grep 'sshd' | sed 's/^[^:]*://' | cut -c1-160)"
    elif [ -n "$_mfa" ]; then
        add_row "1.14" "双因素鉴别" "高" PART \
            "系统已安装二次鉴别模块，但未确认在 SSH 登录链路启用（AuthenticationMethods=${_sshd_mfa:-未配置}）；需人工确认是否对远程运维强制执行"
    elif [ -n "$_sshd_mfa" ] && printf '%s' "$_sshd_mfa" | grep -q ','; then
        add_row "1.14" "双因素鉴别" "高" PART \
            "SSH 配置 AuthenticationMethods=${_sshd_mfa}，需人工确认两种鉴别因素是否相互独立（口令+证书/令牌）"
    else
        add_row "1.14" "双因素鉴别" "高" FAIL \
            "未发现 pam_google_authenticator/u2f/oath/yubico/radius 等二次鉴别配置，远程管理仅单因素口令鉴别"
    fi
}

# 1.15 SSH 协议版本与加密算法
chk_1_15() {
    if [ ! -e "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "1.15" "SSH 协议版本与加密算法安全" "高" NA "未安装 OpenSSH 服务端（无 sshd_config）"
        return
    fi
    if [ ! -r "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "1.15" "SSH 协议版本与加密算法安全" "高" NOPERM "sshd_config 存在但不可读，无法判定 SSH 算法配置"
        return
    fi
    _proto=$(sshd_get Protocol)
    _ciph=$(sshd_get Ciphers)
    _macs=$(sshd_get MACs)
    _kex=$(sshd_get KexAlgorithms)
    _hka=$(sshd_get HostKeyAlgorithms)
    _weak=""
    printf '%s' "$_ciph" | grep -qiE '(^|,)(arcfour|3des-cbc|blowfish-cbc|cast128-cbc|aes(128|192|256)-cbc|rijndael-cbc)' \
        && _weak="$_weak Ciphers[$_ciph]"
    printf '%s' "$_macs" | grep -qiE '(^|,)(hmac-md5|hmac-sha1|umac-64)' \
        && _weak="$_weak MACs[$_macs]"
    printf '%s' "$_kex" | grep -qiE '(^|,)(diffie-hellman-group1-sha1|diffie-hellman-group14-sha1|diffie-hellman-group-exchange-sha1)' \
        && _weak="$_weak Kex[$_kex]"
    printf '%s' "$_hka" | grep -qiE '(^|,)(ssh-rsa|ssh-dss)(,|$)' \
        && _weak="$_weak HostKey[$_hka]"
    if [ -n "$_weak" ]; then
        add_row "1.15" "SSH 协议版本与加密算法安全" "高" FAIL \
            "SSH 算法配置包含弱算法：${_weak}；应禁用 3DES/RC4/Blowfish/CBC/HMAC-MD5/SHA1 及 group1 密钥交换"
    elif [ -n "$_ciph" ] && [ -n "$_macs" ] && [ -n "$_kex" ]; then
        add_row "1.15" "SSH 协议版本与加密算法安全" "高" OK \
            "SSHv2；解析到的 Ciphers/MACs/KexAlgorithms 未包含已知弱算法"
    else
        add_row "1.15" "SSH 协议版本与加密算法安全" "高" PART \
            "协议为 SSHv2，但 Ciphers/MACs/KexAlgorithms 未显式配置（使用 OpenSSH 默认值）；建议显式禁用 CBC、HMAC-SHA1、group1 等弱算法"
    fi
}

# 1.16 root 远程登录限制
chk_1_16() {
    if [ ! -e "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "1.16" "root 远程登录限制" "高" NA "未安装 OpenSSH 服务端（无 sshd_config）"
        return
    fi
    if [ ! -r "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "1.16" "root 远程登录限制" "高" NOPERM "sshd_config 存在但不可读，无法判定 root 登录策略"
        return
    fi
    _prl=$(sshd_get PermitRootLogin)
    _prll=$(printf '%s' "$_prl" | tr 'A-Z' 'a-z')
    case "$_prll" in
        no)
            add_row "1.16" "root 远程登录限制" "高" OK "PermitRootLogin=no，禁止 root 直接远程登录"
            ;;
        prohibit-password|without-password|forced-commands-only)
            add_row "1.16" "root 远程登录限制" "高" PART \
                "PermitRootLogin=${_prl}，root 仍可通过密钥远程登录；建议改为 no，运维使用普通账户+sudo"
            ;;
        yes)
            add_row "1.16" "root 远程登录限制" "高" FAIL "PermitRootLogin=yes，root 可直接远程登录，风险极高；建议改为 no"
            ;;
        *)
            add_row "1.16" "root 远程登录限制" "高" PART \
                "sshd_config 未显式配置 PermitRootLogin（OpenSSH 默认 prohibit-password）；建议显式设置为 no"
            ;;
    esac
}

chk_1_1; chk_1_2; chk_1_3; chk_1_4; chk_1_5; chk_1_6
chk_1_7; chk_1_8; chk_1_9; chk_1_10; chk_1_11; chk_1_12
chk_1_13; chk_1_14; chk_1_15; chk_1_16
fi

# ---------------------------------------------------------------------------
# 二、访问控制
# ---------------------------------------------------------------------------
if area_selected 2; then
section "2. 访问控制"

# 2.1 账户与权限分配
chk_2_1() {
    _hu=$(human_users | wc -l | tr -d ' ')
    _z=$(awk -F: '$3==0 {printf "%s ", $1}' "$PASSWD" 2>/dev/null)
    _sg=$(awk -F: '$1=="sudo"||$1=="wheel" {printf "%s:[%s] ", $1, $4}' "$GROUP" 2>/dev/null)
    _rootsh=$(awk -F: '$1=="root" {print $7}' "$PASSWD" 2>/dev/null)
    add_row "2.1" "账户与权限分配" "高" MANUAL \
        "可登录账户 ${_hu} 个；UID=0 账户：${_z:-无}；特权组：${_sg:-无}；root shell=${_rootsh:-未知}。需结合岗位授权矩阵人工核对账户与权限是否按最小权限分配、是否存在越权"
}

# 2.2 默认账户重命名、禁用或修改默认口令
chk_2_2() {
    _bad=""
    for _u in adm bin daemon lp sync shutdown halt mail news uucp operator games gopher ftp nobody; do
        _line=$(awk -F: -v u="$_u" '$1==u {print $7}' "$PASSWD" 2>/dev/null)
        [ -z "$_line" ] && continue
        if is_login_shell "$_line"; then
            _bad="$_bad $_u(shell=${_line})"
            continue
        fi
        if [ "$CAN_SHADOW" = 1 ] && shadow_has "$_u"; then
            _h=$(shadow_field "$_u" 2)
            [ -z "$_h" ] && _bad="$_bad $_u(空口令)"
        fi
    done
    _note=""
    [ "$CAN_SHADOW" != 1 ] && _note="（未以 root 运行，未校验默认账户口令是否为空）"
    if [ -z "$_bad" ]; then
        add_row "2.2" "默认账户重命名、禁用或修改默认口令" "高" OK \
            "系统内置默认账户（adm/bin/daemon/lp/sync/shutdown/halt/mail/news/uucp/operator/games/gopher/ftp/nobody）均已锁定或使用 nologin，未发现可登录的默认账户${_note}"
    else
        add_row "2.2" "默认账户重命名、禁用或修改默认口令" "高" FAIL \
            "发现可直接登录或空口令的默认账户：${_bad}；应锁定、删除或修改默认口令"
    fi
}

# 2.3 多余、过期、共享账户清理
chk_2_3() {
    if [ "$CAN_SHADOW" != 1 ]; then
        add_row "2.3" "多余、过期、共享账户清理" "中" NOPERM \
            "/etc/shadow 不可读，无法判定账户过期状态；请以 root 运行"
        return
    fi
    _now=$(date +%s 2>/dev/null)
    [ -z "$_now" ] && _now=0
    _today=$(( _now / 86400 ))
    _exp=""
    for _u in $(human_users); do
        shadow_has "$_u" || continue
        _h=$(shadow_field "$_u" 2)
        case "$_h" in ""|"!"*|"*"*) continue ;; esac
        _e=$(shadow_field "$_u" 8)
        if [ -n "$_e" ] && [ "$_e" -ge 0 ] 2>/dev/null && [ "$_e" -lt "$_today" ] 2>/dev/null; then
            _exp="$_exp $_u"
        fi
    done
    _susp=$(awk -F: '$1 ~ /^(test|guest|temp|share|public|demo|user[0-9]*|admin[0-9]*)$/ {printf " %s", $1}' "$PASSWD" 2>/dev/null)
    if [ -n "$_exp" ]; then
        add_row "2.3" "多余、过期、共享账户清理" "中" FAIL \
            "存在已过期但仍保留的账户：${_exp}；疑似共享/测试账户：${_susp:-无}；应及时清理或锁定"
    elif [ -n "$_susp" ]; then
        add_row "2.3" "多余、过期、共享账户清理" "中" PART \
            "未发现已过期账户，但存在疑似共享/测试账户：${_susp}；需人工确认是否为共享账户并清理"
    else
        add_row "2.3" "多余、过期、共享账户清理" "中" OK \
            "未发现过期账户及常见命名的共享/测试账户（建议结合人员离职清单定期复核）"
    fi
}

# 2.4 管理员、审计员、安全员等角色分离
chk_2_4() {
    _aud=$(awk -F: '$1 ~ /^(audit|auditor|shenji)/ {printf " %s", $1}' "$PASSWD" 2>/dev/null)
    _sec=$(awk -F: '$1 ~ /^(security|secadmin|anquan)/ {printf " %s", $1}' "$PASSWD" 2>/dev/null)
    _sudo=$(awk -F: '$1=="sudo"||$1=="wheel" {print $4}' "$GROUP" 2>/dev/null)
    add_row "2.4" "管理员、审计员、安全员等角色分离" "中" MANUAL \
        "检测到审计类账户：${_aud:-无}；安全管理类账户：${_sec:-无}；特权组成员：${_sudo:-无}。角色分离属管理措施，需人工核对三员是否由不同人员担任、是否存在三权集于 root 的情况"
}

# 2.5 sudo 最小权限控制
chk_2_5() {
    _files="$E/sudoers"
    for _f in "$E"/sudoers.d/*; do
        [ -r "$_f" ] && _files="$_files $_f"
    done
    if [ ! -r "$E/sudoers" ] && [ ! -d "$E/sudoers.d" ]; then
        add_row "2.5" "sudo 最小权限控制" "中" NA "系统未安装/未配置 sudo"
        return
    fi
    _all=$(grep -hE '^[^#]*ALL[[:space:]]*=[[:space:]]*\([[:space:]]*ALL' $_files 2>/dev/null)
    # 仅统计"命令部分为 ALL"的全权限规则，排除 NOPASSWD: /bin/xxx 这类受限授权
    _full=$(printf '%s\n' "$_all" | grep -E '\)[[:space:]]*(NOPASSWD:[[:space:]]*)?ALL([[:space:],]|$)' 2>/dev/null)
    _nopwlines=$(printf '%s\n' "$_full" | grep -E 'NOPASSWD:[[:space:]]*ALL([[:space:]]|$)')
    _nopw=0
    [ -n "$_nopwlines" ] && _nopw=$(printf '%s\n' "$_nopwlines" | grep -c .)
    _cnt=0
    [ -n "$_full" ] && _cnt=$(printf '%s\n' "$_full" | grep -c .)
    if [ "${_nopw:-0}" -gt 0 ]; then
        add_row "2.5" "sudo 最小权限控制" "中" FAIL \
            "存在 ${_nopw} 条 NOPASSWD 全权限 sudo 规则：$(printf '%s' "$_nopwlines" | tr '\n' ';' | cut -c1-260)；应取消免密并限定命令范围"
    elif [ "${_cnt:-0}" -gt 0 ]; then
        add_row "2.5" "sudo 最小权限控制" "中" PART \
            "存在 ${_cnt} 条 sudo ALL=(ALL) ALL 全权限规则：$(printf '%s' "$_full" | tr '\n' ';' | cut -c1-240)；建议按运维角色限定可执行命令（最小权限）"
    else
        add_row "2.5" "sudo 最小权限控制" "中" OK "sudoers 中未发现全权限/免密授权规则（受限命令授权不计入）"
    fi
}

# 2.6 su 命令访问限制
chk_2_6() {
    _su=$(grep -E 'pam_wheel\.so' "$PAM/su" 2>/dev/null | grep -vE '^[[:space:]]*#')
    if [ -n "$_su" ]; then
        _g=$(pam_arg "$_su" group)
        if printf '%s' "$_su" | grep -q 'trust'; then
            add_row "2.6" "su 命令访问限制" "中" PART "pam_wheel.so 使用了 trust 参数（组内成员免密），建议去掉 trust 并限制仅 wheel/sudo 组可用 su"
        else
            add_row "2.6" "su 命令访问限制" "中" OK "已通过 pam_wheel.so 限制 su 使用范围（group=${_g:-wheel}）"
        fi
    else
        add_row "2.6" "su 命令访问限制" "中" FAIL "未配置 pam_wheel.so，任意用户知道 root 口令即可通过 su 切换为 root；建议在 /etc/pam.d/su 中启用 pam_wheel.so（group=wheel 或 group=sudo）"
    fi
}

# 2.7 文件与目录权限控制
chk_2_7() {
    find "$E" -xdev -type f -perm -0002 2>/dev/null > "$TMP/ww" || true
    _n=$(wc -l < "$TMP/ww" 2>/dev/null | tr -d ' ')
    _n=${_n:-0}
    _sample=$(sed -n '1,5p' "$TMP/ww" 2>/dev/null | tr '\n' ' ')
    _tmpbad=""
    _dfound=0
    _dmiss=""
    for _d in "$ROOT/tmp" "$ROOT/var/tmp" "$ROOT/dev/shm"; do
        if [ ! -d "$_d" ]; then
            _dmiss="$_dmiss ${_d#${ROOT}}"
            continue
        fi
        _dfound=$((_dfound + 1))
        _m=$(file_mode "$_d")
        case "$_m" in
            1???|3???|5???|7???) ;;
            *) _tmpbad="$_tmpbad ${_d#${ROOT}}(权限=${_m})" ;;
        esac
    done
    if [ "$_n" -eq 0 ] && [ -z "$_tmpbad" ] && [ "$_dfound" -gt 0 ]; then
        add_row "2.7" "文件与目录权限控制" "中" OK "/etc 下未发现全局可写文件，/tmp、/var/tmp、/dev/shm 均已设置粘滞位"
    elif [ "$_n" -eq 0 ] && [ -z "$_tmpbad" ]; then
        add_row "2.7" "文件与目录权限控制" "中" PART "/etc 下未发现全局可写文件，但未发现共享目录：${_dmiss}（可能尚未挂载或使用其他路径）"
    elif [ "$_n" -eq 0 ]; then
        add_row "2.7" "文件与目录权限控制" "中" PART "/etc 下未发现全局可写文件，但共享目录缺少粘滞位：${_tmpbad}"
    else
        add_row "2.7" "文件与目录权限控制" "中" FAIL \
            "/etc 下存在 ${_n} 个全局可写文件，例如：${_sample}；共享目录问题：${_tmpbad:-无}"
    fi
}

# 2.8 用户 umask 设置
chk_2_8() {
    _vals=""
    for _v in $(ldef UMASK) \
              $(grep -rhE '^[[:space:]]*(umask|UMASK)[[:space:]]+[0-7]{3,4}' \
                    "$E/profile" "$E/bashrc" "$E/bash.bashrc" "$E/profile.d" "$E/csh.cshrc" 2>/dev/null \
                | sed 's/.*[[:space:]]\([0-7]\{3,4\}\).*/\1/'); do
        _vals="$_vals $_v"
    done
    _vals=$(printf '%s\n' "$_vals" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
    if [ -z "$_vals" ]; then
        add_row "2.8" "用户 umask 设置" "中" FAIL "未在 /etc/login.defs、/etc/profile、/etc/bashrc 中发现显式 umask 设置（系统默认通常为 022，新建文件对其他用户可读）"
        return
    fi
    _bad=""
    for _v in $_vals; do
        _d=$(oct2dec "$_v")
        _o=$((_d % 8)); _g=$(( (_d / 8) % 8 ))
        if [ "$_o" -ne 7 ] || [ "$_g" -lt 2 ] || [ "$_g" -eq 4 ] || [ "$_g" -eq 5 ]; then
            _bad="$_bad $_v"
        fi
    done
    if [ -z "$_bad" ]; then
        add_row "2.8" "用户 umask 设置" "中" OK "检测到 umask 取值：${_vals}，新建文件对同组不可写、对其他用户无权限"
    else
        add_row "2.8" "用户 umask 设置" "中" FAIL "umask 取值 ${_bad} 过于宽松；建议设置为 027 或更严格（如 077）"
    fi
}

# 2.9 用户主目录权限控制
chk_2_9() {
    _bad=""
    _seen=" "
    for _u in $(human_users); do
        _h=$(awk -F: -v u="$_u" '$1==u {print $6}' "$PASSWD" 2>/dev/null)
        case "$_h" in ""|"/"|"/nonexistent") continue ;; esac
        case "$_seen" in *" $_h "*) continue ;; esac
        _seen="$_seen$_h "
        _path="$ROOT$_h"
        [ -d "$_path" ] || continue
        _m=$(file_mode "$_path")
        _ow=$(file_user "$_path")
        if [ "$_ow" != "$_u" ]; then
            _bad="$_bad ${_h}(属主=${_ow})"
        elif perm_writable "$_m" g || perm_writable "$_m" o; then
            _bad="$_bad ${_h}(权限=${_m})"
        fi
    done
    if [ -z "$_bad" ]; then
        add_row "2.9" "用户主目录权限控制" "中" OK "各可登录用户主目录属主正确，且未对同组/其他用户开放写权限"
    else
        add_row "2.9" "用户主目录权限控制" "中" FAIL "以下主目录属主错误或同组/其他用户可写：${_bad}；建议 chmod 750 或 700 并 chown 对应用户"
    fi
}

# 2.10 关键系统文件权限与属主
chk_2_10() {
    _bad=""
    _okc=0
    while IFS='|' read -r _path _modes _owner; do
        [ -z "$_path" ] && continue
        _p="$ROOT$_path"
        [ -e "$_p" ] || continue
        _m=$(file_mode "$_p")
        _ow=$(file_user "$_p")
        _okc=$((_okc + 1))
        case ",$_modes," in
            *",$_m,"*) _mok=1 ;;
            *) _mok=0 ;;
        esac
        if [ "$_mok" = 0 ] || { [ -n "$_owner" ] && [ "$_ow" != "$_owner" ]; }; then
            _bad="$_bad ${_path}(权限=${_m},属主=${_ow})"
        fi
    done <<EOF
/etc/passwd|644|root
/etc/shadow|000,400,600,640|root
/etc/group|644|root
/etc/gshadow|000,400,600,640|root
/etc/sudoers|440,400|root
/etc/login.defs|644|root
/etc/ssh/sshd_config|600,640|root
/etc/security/opasswd|600,000|root
/etc/audit/auditd.conf|640,600|root
/boot/grub2/grub.cfg|400,600|root
/boot/grub/grub.cfg|400,600|root
/boot/grub/grub.conf|400,600|root
/boot/grub/menu.lst|400,600|root
EOF
    if [ -z "$_bad" ]; then
        add_row "2.10" "关键系统文件权限与属主检查" "高" OK "已检查 ${_okc} 个关键文件（passwd/shadow/group/gshadow/sudoers/sshd_config/auditd.conf/grub.cfg 等），权限与属主均符合基线"
    else
        add_row "2.10" "关键系统文件权限与属主检查" "高" FAIL "以下关键文件权限或属主不符合要求：${_bad}"
    fi
}

# 2.11 安全标记与强制访问控制
chk_2_11() {
    _se=$(conf_val SELINUX "$E/selinux/config")
    _sel=$(printf '%s' "$_se" | tr 'A-Z' 'a-z')
    _aa=""
    if [ -r "$SYS/module/apparmor/parameters/enabled" ]; then
        read -r _aa < "$SYS/module/apparmor/parameters/enabled" 2>/dev/null
    fi
    _ky=""
    if [ -e "$SYS/kernel/security/kysec" ] || [ -d "$E/kysec" ]; then _ky="KySec"; fi
    if [ "$_sel" = "disabled" ] && [ "$_aa" != "Y" ] && [ "$_aa" != "y" ] && [ -z "$_ky" ]; then
        add_row "2.11" "安全标记与强制访问控制" "高" FAIL \
            "SELinux 已配置为 disabled，且未启用其他强制访问控制机制，访问控制仅依赖自主访问控制（DAC）"
    elif [ "$_sel" = "enforcing" ] || [ "$_aa" = "Y" ] || [ "$_aa" = "y" ] || [ -n "$_ky" ]; then
        _aastr="未启用"
        { [ "$_aa" = "Y" ] || [ "$_aa" = "y" ]; } && _aastr="已启用"
        add_row "2.11" "安全标记与强制访问控制" "高" OK \
            "已部署强制访问控制：SELinux=${_se:-未配置}，AppArmor=${_aastr}${_ky:+，${_ky}}；主体/客体安全标记由 MAC 策略强制"
    elif [ -n "$_se" ]; then
        add_row "2.11" "安全标记与强制访问控制" "高" PART \
            "SELinux 已配置但当前为 ${_se}，未强制执行访问控制策略"
    elif [ -n "$_aa" ]; then
        add_row "2.11" "安全标记与强制访问控制" "高" PART "AppArmor 存在但当前状态=${_aa}，未处于强制模式"
    else
        add_row "2.11" "安全标记与强制访问控制" "高" FAIL "未部署 SELinux/AppArmor 等强制访问控制机制，访问控制仅依赖自主访问控制（DAC）"
    fi
}

# 2.12 SELinux / AppArmor 状态与策略
chk_2_12() {
    _se=$(conf_val SELINUX "$E/selinux/config" "$E/sysconfig/selinux")
    _sel=$(printf '%s' "$_se" | tr 'A-Z' 'a-z')
    _enf=""
    [ -r "$SYS/fs/selinux/enforce" ] && read -r _enf < "$SYS/fs/selinux/enforce" 2>/dev/null
    _mode=""
    case "$_enf" in 1) _mode="enforcing";; 0) _mode="permissive";; esac
    _aa_en=""
    [ -r "$SYS/module/apparmor/parameters/enabled" ] && read -r _aa_en < "$SYS/module/apparmor/parameters/enabled" 2>/dev/null
    _aastr="未启用"
    { [ "$_aa_en" = "Y" ] || [ "$_aa_en" = "y" ]; } && _aastr="已启用"
    _aa_n=0
    [ -r "$SYS/kernel/security/apparmor/profiles" ] && _aa_n=$(grep -c . "$SYS/kernel/security/apparmor/profiles" 2>/dev/null)
    _ky=""
    if [ -e "$SYS/kernel/security/kysec" ] || [ -d "$E/kysec" ]; then _ky="KySec"; fi
    if [ "$_mode" = "enforcing" ]; then
        add_row "2.12" "SELinux / AppArmor 状态与策略" "高" OK "SELinux 运行模式=enforcing（配置文件 SELINUX=${_se:-未配置}），策略已加载并强制执行"
    elif [ "$_aa_en" = "Y" ] || [ "$_aa_en" = "y" ]; then
        if [ "${_aa_n:-0}" -gt 0 ]; then
            add_row "2.12" "SELinux / AppArmor 状态与策略" "高" OK "AppArmor 已启用，加载 profile ${_aa_n} 个"
        else
            add_row "2.12" "SELinux / AppArmor 状态与策略" "高" PART "AppArmor 已启用但未加载任何 profile，策略未实际约束进程"
        fi
    elif [ "$_ky" != "" ]; then
        add_row "2.12" "SELinux / AppArmor 状态与策略" "高" OK "检测到麒麟 KySec 安全机制（/sys/kernel/security/kysec 或 /etc/kysec），执行控制策略已启用"
    elif [ "$_sel" = "disabled" ] && [ "$_aa_en" != "Y" ] && [ "$_aa_en" != "y" ]; then
        add_row "2.12" "SELinux / AppArmor 状态与策略" "高" FAIL "SELinux 配置为 disabled 且 AppArmor 未启用，系统无强制访问控制策略"
    elif [ -n "$_se" ] || [ -n "$_aa_en" ]; then
        add_row "2.12" "SELinux / AppArmor 状态与策略" "高" PART "SELinux 配置=${_se:-未配置}、运行模式=${_mode:-未启用}；AppArmor=${_aastr}，未处于强制模式"
    else
        add_row "2.12" "SELinux / AppArmor 状态与策略" "高" FAIL "未发现 SELinux/AppArmor 配置，系统无强制访问控制策略"
    fi
}

chk_2_1; chk_2_2; chk_2_3; chk_2_4; chk_2_5; chk_2_6
chk_2_7; chk_2_8; chk_2_9; chk_2_10; chk_2_11; chk_2_12
fi

# ---------------------------------------------------------------------------
# 三、安全审计
# ---------------------------------------------------------------------------
if area_selected 3; then
section "3. 安全审计"

# 汇总 audit 规则（audit.rules + rules.d/*.rules，去掉注释与空行）
audit_rules() {
    {
        [ -r "$E/audit/audit.rules" ] && cat "$E/audit/audit.rules"
        for _f in "$E"/audit/rules.d/*.rules; do
            [ -r "$_f" ] && cat "$_f"
        done
    } 2>/dev/null | grep -vE '^[[:space:]]*(#|$)'
}

# 3.1 启用安全审计功能
chk_3_1() {
    _run=0; proc_running auditd && _run=1
    _rules=$(audit_rules)
    _file_n=0
    if [ -n "$_rules" ]; then
        _file_n=$(printf '%s\n' "$_rules" | grep -cE '^[[:space:]]*-(w|a|A)[[:space:]]')
    fi
    _act=-1
    if [ "$IS_ROOT" = 1 ] && command -v auditctl >/dev/null 2>&1; then
        _act=$(auditctl -l 2>/dev/null | grep -cE '^(-a|-w|-A) ')
    fi
    if [ "$_run" != 1 ]; then
        add_row "3.1" "启用安全审计功能" "高" FAIL "auditd 未运行，系统未启用内核审计，无法追溯安全事件"
    elif [ "${_act:-0}" -gt 0 ] 2>/dev/null; then
        add_row "3.1" "启用安全审计功能" "高" OK "auditd 运行中，已加载 ${_act} 条审计规则"
    elif [ "$_act" = 0 ]; then
        add_row "3.1" "启用安全审计功能" "高" PART \
            "auditd 运行中，但 auditctl 显示 0 条活动规则（规则文件配置 ${_file_n} 条），审计规则可能未加载或仅有控制参数"
    elif [ "$_file_n" -gt 0 ]; then
        add_row "3.1" "启用安全审计功能" "高" OK "auditd 运行中，规则文件配置审计规则 ${_file_n} 条（未能读取运行时状态）"
    else
        add_row "3.1" "启用安全审计功能" "高" PART "auditd 运行中，但未配置实际审计规则（仅有 -D/-b/-f 等控制参数）"
    fi
}

# 3.2 auditd 服务启用
chk_3_2() {
    _st=$(svc_state auditd auditd.service auditd)
    case "$_st" in
        *运行中*已开机自启*) add_row "3.2" "auditd 服务启用" "高" OK "auditd 服务${_st}" ;;
        *运行中*) add_row "3.2" "auditd 服务启用" "高" PART "auditd ${_st}；重启后可能不再启动，建议 systemctl enable auditd" ;;
        *) add_row "3.2" "auditd 服务启用" "高" FAIL "auditd ${_st}" ;;
    esac
}

# 3.3 rsyslog / syslog-ng 服务启用
chk_3_3() {
    _rs=$(svc_state rsyslogd rsyslog.service rsyslog)
    _sn=$(svc_state syslog-ng syslog-ng.service syslog-ng)
    _has=0
    [ -r "$E/rsyslog.conf" ] && _has=1
    [ -r "$E/syslog-ng/syslog-ng.conf" ] && _has=1
    [ -r "$E/syslog-ng.conf" ] && _has=1
    proc_running rsyslogd && _has=1
    proc_running syslog-ng && _has=1
    if [ "$_has" = 0 ]; then
        add_row "3.3" "rsyslog / syslog-ng 服务启用" "高" FAIL "未发现 rsyslog/syslog-ng 服务及配置，系统日志可能仅保存在内存（journald）中"
    elif proc_running rsyslogd; then
        case "$_rs" in
            *已开机自启*) add_row "3.3" "rsyslog / syslog-ng 服务启用" "高" OK "rsyslog ${_rs}" ;;
            *) add_row "3.3" "rsyslog / syslog-ng 服务启用" "高" PART "rsyslog ${_rs}" ;;
        esac
    elif proc_running syslog-ng; then
        case "$_sn" in
            *已开机自启*) add_row "3.3" "rsyslog / syslog-ng 服务启用" "高" OK "syslog-ng ${_sn}" ;;
            *) add_row "3.3" "rsyslog / syslog-ng 服务启用" "高" PART "syslog-ng ${_sn}" ;;
        esac
    else
        add_row "3.3" "rsyslog / syslog-ng 服务启用" "高" FAIL "存在日志服务配置但进程未运行：rsyslog=${_rs}；syslog-ng=${_sn}"
    fi
}

# 3.4 审计覆盖到每个用户
chk_3_4() {
    _r=$(audit_rules)
    _exec=$(printf '%s\n' "$_r" | grep -E 'execve' | grep -E 'auid|uid|euid')
    _execany=$(printf '%s\n' "$_r" | grep -E 'execve')
    if [ -n "$_exec" ]; then
        add_row "3.4" "审计覆盖到每个用户" "高" OK \
            "审计规则已对用户会话（auid/uid）的 execve 系统调用进行记录，可追溯每个用户执行的操作：$(printf '%s' "$_exec" | head -1 | cut -c1-150)"
    elif [ -n "$_execany" ]; then
        add_row "3.4" "审计覆盖到每个用户" "高" PART "存在 execve 审计规则，但未按 auid/uid 过滤，无法确保覆盖到每个登录用户"
    else
        add_row "3.4" "审计覆盖到每个用户" "高" FAIL "审计规则中未发现 execve 类规则，用户命令执行行为未被记录"
    fi
}

# 3.5 重要用户行为与安全事件审计
chk_3_5() {
    _r=$(audit_rules)
    _keys=$(printf '%s\n' "$_r" | grep -c -- '-k ')
    _sudo=$(printf '%s\n' "$_r" | grep -cE 'sudoers|/usr/bin/sudo|/bin/su')
    _ssh=$(printf '%s\n' "$_r" | grep -cE 'sshd_config|/var/log/secure|/etc/ssh')
    if [ "${_keys:-0}" -gt 0 ] && { [ "${_sudo:-0}" -gt 0 ] || [ "${_ssh:-0}" -gt 0 ]; }; then
        add_row "3.5" "重要用户行为与安全事件审计" "高" OK \
            "审计规则含 ${_keys} 个 -k 标记，覆盖 sudo/su 规则 ${_sudo} 条、SSH 相关 ${_ssh} 条"
    elif [ "${_keys:-0}" -gt 0 ]; then
        add_row "3.5" "重要用户行为与安全事件审计" "高" PART \
            "存在 ${_keys} 条带 -k 标记的审计规则，但未覆盖 sudo/su、SSH 等关键行为"
    else
        add_row "3.5" "重要用户行为与安全事件审计" "高" FAIL "审计规则缺少 -k 关键标记，重要用户行为难以检索与关联分析"
    fi
}

# 3.6 审计记录字段完整性
chk_3_6() {
    if [ ! -r "$E/audit/auditd.conf" ]; then
        add_row "3.6" "审计记录字段完整性" "中" FAIL "未找到 /etc/audit/auditd.conf，无法确认审计记录格式"
        return
    fi
    _fmt=$(conf_val log_format "$E/audit/auditd.conf")
    _name=$(conf_val name_format "$E/audit/auditd.conf")
    _disp=$(conf_val dispatcher "$E/audit/auditd.conf")
    case "$_fmt" in
        RAW|raw|ENRICHED|enriched)
            add_row "3.6" "审计记录字段完整性" "中" OK \
                "log_format=${_fmt}，name_format=${_name:-未设置}，dispatcher=${_disp:-未设置}；记录包含时间、用户、进程、系统调用、结果等完整字段" ;;
        "")
            add_row "3.6" "审计记录字段完整性" "中" PART "auditd.conf 未显式设置 log_format（默认 RAW），建议显式配置并保留 name_format" ;;
        *)
            add_row "3.6" "审计记录字段完整性" "中" FAIL "log_format=${_fmt}，非标准格式，可能丢失关键字段" ;;
    esac
}

# 3.7 日志留存周期与备份
chk_3_7() {
    _num=$(conf_val num_logs "$E/audit/auditd.conf")
    _max=$(conf_val max_log_file "$E/audit/auditd.conf")
    _lr=$(grep -hE '^[[:space:]]*rotate[[:space:]]+[0-9]+' \
            "$E/logrotate.conf" "$E"/logrotate.d/* 2>/dev/null \
            | awk '{print $2}' | sort -n | tail -1)
    _remote=$(grep -hE '^[^#]*@' "$E/rsyslog.conf" "$E"/rsyslog.d/*.conf 2>/dev/null \
                | grep -E '@[0-9A-Za-z]' | head -1)
    _jb=$(conf_val SystemMaxUse "$E/systemd/journald.conf")
    if [ -n "$_remote" ]; then
        add_row "3.7" "日志留存周期与备份" "中" OK \
            "日志已外发至远程日志服务器：$(printf '%s' "$_remote" | cut -c1-120)；本地 audit：num_logs=${_num:-默认}、max_log_file=${_max:-默认}MB"
    elif [ -n "$_num" ] && [ "${_num:-0}" -ge 5 ] 2>/dev/null; then
        add_row "3.7" "日志留存周期与备份" "中" PART \
            "本地审计日志轮转：num_logs=${_num}、max_log_file=${_max:-8}MB，logrotate rotate=${_lr:-未设置}，journald ${_jb:-默认}；未发现远程备份，难以满足≥6 个月留存要求，建议外发日志服务器"
    else
        add_row "3.7" "日志留存周期与备份" "中" FAIL \
            "auditd 日志留存参数未配置（num_logs=${_num:-未设置}、max_log_file=${_max:-未设置}），且未发现远程日志备份，日志易被覆盖"
    fi
}

# 3.8 审计记录保护
chk_3_8() {
    if [ ! -d "$V/log/audit" ]; then
        add_row "3.8" "审计记录保护" "中" PART \
            "未发现 /var/log/audit 目录，审计日志尚未落盘或使用了非默认路径（log_file=$(conf_val log_file "$E/audit/auditd.conf")）；无法确认审计记录保护措施"
        return
    fi
    _bad=""
    for _d in "$V/log/audit" "$V/log"; do
        [ -d "$_d" ] || continue
        _m=$(file_mode "$_d")
        _last=$(printf '%s' "$_m" | awk '{print substr($0,length($0),1)}')
        if [ "$_d" = "$V/log/audit" ]; then
            [ "$_last" != "0" ] && _bad="$_bad ${_d#${ROOT}}(权限=${_m})"
        else
            case "$_last" in
                2|3|6|7) _bad="$_bad ${_d#${ROOT}}(权限=${_m})" ;;
            esac
        fi
    done
    _ww=0
    [ -d "$V/log/audit" ] && _ww=$(find "$V/log/audit" -type f -perm -0004 2>/dev/null | wc -l | tr -d ' ')
    _lg=$(conf_val log_group "$E/audit/auditd.conf")
    if [ -z "$_bad" ] && [ "${_ww:-0}" -eq 0 ]; then
        add_row "3.8" "审计记录保护" "中" OK \
            "审计日志目录权限受限（/var/log/audit 其他用户无权限），日志文件不可被普通用户读取；log_group=${_lg:-root}"
    else
        add_row "3.8" "审计记录保护" "中" FAIL \
            "审计日志保护不足：目录权限异常${_bad:-无}；${_ww:-0} 个日志文件可被其他用户读取；建议 chmod 700 /var/log/audit 并设置 log_group"
    fi
}

# 3.9 审计进程保护
chk_3_9() {
    _r=$(audit_rules)
    _imm=$(printf '%s\n' "$_r" | grep -E '^[[:space:]]*-e[[:space:]]+2')
    _cmd=""
    [ -r "$PROC/cmdline" ] && _cmd=$(tr '\0' ' ' < "$PROC/cmdline" 2>/dev/null)
    _a0=""
    printf '%s' "$_cmd" | grep -q 'audit=0' && _a0="1"
    _run=0; proc_running auditd && _run=1
    if [ -n "$_imm" ] && [ "$_run" = 1 ] && [ -z "$_a0" ]; then
        add_row "3.9" "审计进程保护" "高" OK \
            "审计规则已设置 -e 2（不可变模式），auditd 运行中且内核未禁用审计；规则需重启才能修改，可防止审计进程被非法终止/篡改"
    elif [ "$_run" = 1 ] && [ -z "$_a0" ]; then
        add_row "3.9" "审计进程保护" "高" PART "auditd 运行中，但未设置 -e 2 不可变模式，管理员可随时停止审计或修改规则"
    else
        add_row "3.9" "审计进程保护" "高" FAIL \
            "auditd 未运行${_a0:+，且内核引导参数含 audit=0}；审计进程可被轻易终止，审计记录存在被规避风险"
    fi
}

# 3.10 文件删除、sudoers 变更、账户变更等关键事件审计
chk_3_10() {
    _r=$(audit_rules)
    if [ -z "$_r" ]; then
        add_row "3.10" "关键事件审计（删除/sudoers/账户变更）" "高" FAIL "未发现任何审计规则，关键事件无审计"
        return
    fi
    _miss=""
    _n=0
    for _p in /etc/passwd /etc/shadow /etc/group /etc/gshadow /etc/sudoers /etc/ssh/sshd_config /etc/pam.d; do
        _n=$((_n + 1))
        printf '%s\n' "$_r" | grep -q -- "$_p" || _miss="$_miss $_p"
    done
    _del=$(printf '%s\n' "$_r" | grep -cE 'unlink|unlinkat|rename|rmdir')
    _w=$(printf '%s\n' "$_r" | grep -cE -- '-w[[:space:]]+/etc/(passwd|shadow|group|sudoers)')
    if [ -z "$_miss" ] && [ "${_del:-0}" -gt 0 ]; then
        add_row "3.10" "关键事件审计（删除/sudoers/账户变更）" "高" OK \
            "审计规则覆盖 ${_n} 个关键文件/目录，并包含 unlink/rename 等删除类系统调用审计（${_del} 条）"
    elif [ -n "$_w" ] && [ "${_w:-0}" -gt 0 ]; then
        add_row "3.10" "关键事件审计（删除/sudoers/账户变更）" "高" PART \
            "已审计关键文件写操作（${_w} 条），但覆盖不全：缺少${_miss:-无}；删除类系统调用规则 ${_del:-0} 条"
    else
        add_row "3.10" "关键事件审计（删除/sudoers/账户变更）" "高" FAIL \
            "关键文件/删除行为审计缺失：未覆盖${_miss:-全部}；删除类规则 ${_del:-0} 条"
    fi
}

chk_3_1; chk_3_2; chk_3_3; chk_3_4; chk_3_5
chk_3_6; chk_3_7; chk_3_8; chk_3_9; chk_3_10
fi

# ---------------------------------------------------------------------------
# 四、入侵防范
# ---------------------------------------------------------------------------
if area_selected 4; then
section "4. 入侵防范"

# 所有监听端口及绑定地址（hex），用于判定是否对外暴露
listen_all() {
    for _f in "$PROC/net/tcp" "$PROC/net/tcp6"; do
        [ -r "$_f" ] || continue
        awk 'NR>1 && $4=="0A" { n=split($2,a,":"); print a[n] " " a[1] }' "$_f" 2>/dev/null
    done
}

# 4.1 最小化安装
chk_4_1() {
    _pkg=""
    if [ -r "$V/lib/dpkg/status" ]; then
        _pkg=$(grep -c '^Package:' "$V/lib/dpkg/status" 2>/dev/null)
    elif command -v rpm >/dev/null 2>&1; then
        _pkg=$(rpm -qa 2>/dev/null | wc -l | tr -d ' ')
    fi
    _gui=""
    for _b in "$U/bin/Xorg" "$U/bin/gnome-shell" "$U/sbin/gdm" "$U/sbin/gdm3" \
              "$U/bin/startkde" "$U/bin/lightdm" "$U/bin/sddm"; do
        [ -e "$_b" ] && _gui="$_gui $(disp "$_b")"
    done
    if [ -n "$_gui" ]; then
        add_row "4.1" "最小化安装" "中" PART \
            "已安装软件包 ${_pkg:-未知} 个；检测到图形界面组件：${_gui}；若为服务器角色建议卸载 X11/桌面环境及相关服务"
    else
        add_row "4.1" "最小化安装" "中" MANUAL \
            "已安装软件包 ${_pkg:-未知} 个；未检测到 X11/桌面组件。需结合业务需求人工核对是否仅安装必需组件（建议对照最小化安装清单）"
    fi
}

# 4.2 关闭不必要系统服务
chk_4_2() {
    _hit=""
    _ports=$(listen_ports | tr '\n' ' ')
    _check_svc() {
        _name=$1; _pat=$2; _port=$3
        if proc_running "$_pat" || cmd_running "$_pat"; then
            _hit="$_hit ${_name}(运行中)"
        elif [ -n "$_port" ] && printf ' %s ' "$_ports" | grep -q " $_port "; then
            _hit="$_hit ${_name}(端口${_port})"
        elif svc_enabled "$_pat.service" "$_pat"; then
            _hit="$_hit ${_name}(开机自启)"
        fi
    }
    _check_svc avahi-daemon avahi-daemon 5353
    _check_svc cups cupsd 631
    _check_svc bluetooth bluetoothd ""
    _check_svc rpcbind rpcbind 111
    _check_svc xinetd xinetd ""
    _check_svc nfs-server nfsd 2049
    _check_svc rsh rshd 514
    _check_svc telnet telnetd 23
    _check_svc ftp vsftpd 21
    _xt=$(grep -rlE '^[[:space:]]*disable[[:space:]]*=[[:space:]]*no' "$E/xinetd.d" 2>/dev/null | head -3 | sed "s|^$ROOT||" | tr '\n' ' ')
    [ -n "$_xt" ] && _hit="$_hit xinetd启用项(${_xt})"
    if [ -z "$_hit" ]; then
        add_row "4.2" "关闭不必要系统服务" "中" OK "未发现 avahi/cups/bluetooth/rpcbind/xinetd/nfs/rsh/telnet 等非必要服务运行或开机自启"
    else
        add_row "4.2" "关闭不必要系统服务" "中" PART "发现以下非必要服务：${_hit}；请按业务必要性确认后关闭并禁止自启"
    fi
}

# 4.3 关闭默认共享
chk_4_3() {
    _exp=""
    [ -r "$E/exports" ] && _exp=$(grep -vE '^[[:space:]]*(#|$)' "$E/exports" 2>/dev/null)
    _smb=""
    [ -r "$E/samba/smb.conf" ] && _smb=$(grep -E '^\[[^]]+\]' "$E/samba/smb.conf" 2>/dev/null | grep -viE '^\[(global|homes|printers|print\$|ipc\$)\]')
    _guest=""
    [ -r "$E/samba/smb.conf" ] && _guest=$(grep -iE '^[[:space:]]*(guest ok|public)[[:space:]]*=[[:space:]]*yes' "$E/samba/smb.conf" 2>/dev/null)
    _run=""
    proc_running smbd && _run="$_run smbd"
    proc_running nfsd && _run="$_run nfsd"
    if [ -z "$_exp" ] && [ -z "$_smb" ] && [ -z "$_run" ]; then
        add_row "4.3" "关闭默认共享" "中" OK "未配置 NFS 导出与 Samba 共享，且 smbd/nfsd 未运行"
    elif [ -z "$_exp" ] && [ -z "$_smb" ]; then
        add_row "4.3" "关闭默认共享" "中" PART \
            "检测到共享服务进程运行（${_run# }），但未发现 NFS 导出或 Samba 共享配置；需人工确认共享是否由其他目录/配置提供"
    elif [ -n "$_exp" ] && printf '%s' "$_exp" | grep -qE '\*|no_root_squash|insecure'; then
        add_row "4.3" "关闭默认共享" "中" FAIL \
            "NFS 存在宽松导出配置（*、no_root_squash 或 insecure）：$(printf '%s' "$_exp" | tr '\n' ';' | cut -c1-220)"
    elif [ -n "$_guest" ]; then
        add_row "4.3" "关闭默认共享" "中" FAIL "Samba 存在匿名/公共共享（guest ok = yes）：$(printf '%s' "$_guest" | tr '\n' ';' | cut -c1-200)"
    else
        add_row "4.3" "关闭默认共享" "中" PART \
            "存在文件共享：NFS[$(printf '%s' "$_exp" | tr '\n' ',' | cut -c1-120)] Samba[$(printf '%s' "$_smb" | tr '\n' ',' | cut -c1-120)]；需人工确认共享范围与访问控制为业务必需"
    fi
}

# 4.4 关闭高危端口
chk_4_4() {
    listen_all > "$TMP/listen" 2>/dev/null
    _hit=""
    while read -r _hp _ha; do
        [ -z "$_hp" ] && continue
        _p=$(hex2dec "$_hp")
        case "$_ha" in
            0100007F|00000000000000000000000001000000) continue ;;
        esac
        case "$_p" in
            21|23|69|111|135|137|138|139|445|512|513|514|873|2049|2375|2376|3306|3389|5432|5900|6379|9200|11211|27017|2181)
                _hit="$_hit ${_p}($(port_name "$_p"))" ;;
        esac
    done < "$TMP/listen"
    _hit=$(printf '%s\n' "$_hit" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
    if [ -z "$_hit" ]; then
        add_row "4.4" "关闭高危端口" "高" OK "未发现 FTP/Telnet/SMB/RPC/数据库/缓存等高风险端口对外开放（仅本机监听）"
    else
        add_row "4.4" "关闭高危端口" "高" FAIL "以下高危端口对外开放（非仅 127.0.0.1）：${_hit}；应关闭或限制监听地址/防火墙策略"
    fi
}

# 4.5 管理终端接入方式或来源地址限制
chk_4_5() {
    if [ ! -e "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "4.5" "管理终端接入方式或来源地址限制" "高" NA "未安装 OpenSSH 服务端，无 SSH 接入限制可检查"
        return
    fi
    if [ ! -r "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "4.5" "管理终端接入方式或来源地址限制" "高" NOPERM "sshd_config 不可读，无法判定 SSH 接入限制"
        return
    fi
    _au=$(sshd_get AllowUsers)
    _ag=$(sshd_get AllowGroups)
    _la=$(sshd_get ListenAddress)
    _match=$(grep -E '^[[:space:]]*Match[[:space:]]+Address' "$SSHD" 2>/dev/null | head -1)
    _hosts=$(grep -vE '^[[:space:]]*(#|$)' "$E/hosts.allow" 2>/dev/null | grep -i sshd | head -1)
    _fw22=$(grep -rhE '(--dport 22|dport 22)' "$E/sysconfig/iptables" "$E/iptables/rules.v4" "$E/nftables.conf" 2>/dev/null \
             | grep -E '(-s[[:space:]]|--source[[:space:]]|saddr)' | head -1)
    if [ -n "$_au" ] || [ -n "$_ag" ] || [ -n "$_hosts" ]; then
        add_row "4.5" "管理终端接入方式或来源地址限制" "高" OK \
            "SSH 已限制接入来源/账户：AllowUsers=${_au:-无} AllowGroups=${_ag:-无} hosts.allow=${_hosts:+已配置}"
    elif [ -n "$_match" ] || [ -n "$_la" ]; then
        add_row "4.5" "管理终端接入方式或来源地址限制" "高" PART \
            "SSH 仅按地址段/监听地址限制：${_match:-ListenAddress=$_la}；建议使用 AllowUsers/AllowGroups 或防火墙限定运维源 IP"
    elif [ -n "$_fw22" ]; then
        add_row "4.5" "管理终端接入方式或来源地址限制" "高" PART "SSH 本身未限制来源，但防火墙存在 22 端口访问控制规则，需人工确认规则是否限定运维网段"
    else
        add_row "4.5" "管理终端接入方式或来源地址限制" "高" FAIL "sshd 未配置 AllowUsers/AllowGroups/ListenAddress/Match，任何可路由地址均可尝试连接管理端口"
    fi
}

# 4.6 防火墙策略启用
chk_4_6() {
    _active=""; _deny=""; _ipt_stale=0; _nft_stale=0; _deny_verified=0
    # 运行时 iptables 状态（仅 root 可读）；用于判断配置文件是否真正生效
    _rt_deny=-1
    if [ "$IS_ROOT" = 1 ] && command -v iptables >/dev/null 2>&1; then
        _rt_deny=0
        if iptables -S 2>/dev/null | grep -qE '^-P INPUT[[:space:]]+(DROP|REJECT)|^-A INPUT[[:space:]]+-j[[:space:]]+(DROP|REJECT)'; then
            _rt_deny=1
            _deny_verified=1
        fi
    fi
    if proc_running firewalld || cmd_running firewalld; then
        _active="firewalld"
        _dz=$(conf_val DefaultZone "$E/firewalld/firewalld.conf")
        _dz=${_dz:-public}
        if grep -qE 'target="ACCEPT"' "$E/firewalld/zones/${_dz}.xml" 2>/dev/null; then
            _deny=""
        else
            _deny="1"
        fi
    fi
    _ufw=$(conf_val ENABLED "$E/ufw/ufw.conf")
    if [ "$_ufw" = "yes" ]; then
        _active="$_active ufw"
        _dp=$(conf_val DEFAULT_INPUT_POLICY "$E/default/ufw")
        case "$_dp" in DROP|REJECT) _deny="1" ;; esac
    fi
    _ipt_cfg=0; _ipt_cfg_deny=0
    if [ -r "$E/sysconfig/iptables" ]; then
        _ipt=$(grep -cE '^(-A|-I)' "$E/sysconfig/iptables" 2>/dev/null)
        if [ "${_ipt:-0}" -gt 0 ]; then _active="$_active iptables"; _ipt_cfg=1; fi
        if grep -qE '^:INPUT[[:space:]]+(DROP|REJECT)|^-A INPUT[[:space:]]+-j[[:space:]]+(DROP|REJECT)' "$E/sysconfig/iptables" 2>/dev/null; then
            _ipt_cfg_deny=1
        fi
    fi
    if [ -r "$E/iptables/rules.v4" ]; then
        _ipt=$(grep -cE '^(-A|-I)' "$E/iptables/rules.v4" 2>/dev/null)
        if [ "${_ipt:-0}" -gt 0 ]; then _active="$_active iptables(rules.v4)"; _ipt_cfg=1; fi
        if grep -qE '^:INPUT[[:space:]]+(DROP|REJECT)|^-A INPUT[[:space:]]+-j[[:space:]]+(DROP|REJECT)' "$E/iptables/rules.v4" 2>/dev/null; then
            _ipt_cfg_deny=1
        fi
    fi
    nft_input_drop() {
        awk '
            {
                line=$0; sub(/#.*/, "", line)
                if (line ~ /^[ \t]*chain[ \t]+[^ \t]+[ \t]*[{]/) {
                    in_chain=1; has_input=0; has_drop=0
                }
                if (in_chain && line ~ /hook[ \t]+input([ \t;]|$)/) has_input=1
                if (in_chain && line ~ /policy[ \t]+drop([ \t;]|$)/) has_drop=1
                if (in_chain && line ~ /[}]/) {
                    if (has_input && has_drop) found=1
                    in_chain=0
                }
            }
            END { if (found) exit 0; else exit 1 }
        ' "$1"
    }
    _nft_cfg=0; _nft_cfg_deny=0
    if [ -r "$E/nftables.conf" ]; then
        grep -qE 'hook[[:space:]]+input' "$E/nftables.conf" 2>/dev/null && _nft_cfg=1
        nft_input_drop "$E/nftables.conf" && { _nft_cfg=1; _nft_cfg_deny=1; }
    fi
    _nft_rt=-1
    if [ "$IS_ROOT" = 1 ] && command -v nft >/dev/null 2>&1; then
        _nft_rt=0
        if nft list ruleset 2>/dev/null | nft_input_drop /dev/stdin; then
            _nft_rt=1
            _deny_verified=1
        fi
    fi
    if [ -r "$E/sysconfig/SuSEfirewall2" ] && grep -qE '^FW_DEV_EXT=' "$E/sysconfig/SuSEfirewall2" 2>/dev/null; then
        _active="$_active SuSEfirewall2"
        _deny="1"
    fi
    # 配置文件有默认拒绝但运行时没有对应策略 -> 视为未生效
    if [ "$_ipt_cfg" = 1 ] && [ "$_ipt_cfg_deny" = 1 ]; then
        case "$_rt_deny" in
            1) _deny="1" ;;
            0) _ipt_stale=1 ;;
            *) _deny="1" ;;
        esac
    fi
    # 运行时已有默认拒绝但无持久化文件
    if [ "$_rt_deny" = 1 ] && [ "$_ipt_cfg" = 0 ] && [ -z "$_deny" ]; then
        _active="$_active iptables(runtime)"
        _deny="1"
    fi
    if [ "$_nft_cfg" = 1 ] && [ "$_nft_cfg_deny" = 1 ]; then
        case "$_nft_rt" in
            1) _active="$_active nftables"; _deny="1" ;;
            0) _active="$_active nftables(未生效)"; _nft_stale=1 ;;
            *) _active="$_active nftables"; _deny="1" ;;
        esac
    fi
    if [ "$_nft_rt" = 1 ]; then
        case " $_active " in *"nftables"*) ;; *) _active="$_active nftables(runtime)" ;; esac
        [ -z "$_deny" ] && _deny="1"
    fi
    _active=$(printf '%s\n' "$_active" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/^ *//; s/ *$//')
    if [ -z "$_active" ] && [ "$_rt_deny" != 1 ] && [ "$_nft_rt" != 1 ]; then
        add_row "4.6" "防火墙策略启用" "高" FAIL "未检测到 firewalld/ufw/iptables/nftables/SuSEfirewall2 任何启用的主机防火墙"
    elif [ -n "$_deny" ] && [ "$_deny_verified" = 1 ]; then
        add_row "4.6" "防火墙策略启用" "高" OK "已启用主机防火墙：${_active}；入站默认策略为丢弃/拒绝"
    elif [ "$_ipt_stale" = 1 ]; then
        add_row "4.6" "防火墙策略启用" "高" PART \
            "检测到 iptables 配置文件（含默认拒绝规则），但运行时 INPUT 策略未生效（iptables 服务可能未启用或规则未加载）"
    elif [ "$_nft_stale" = 1 ]; then
        add_row "4.6" "防火墙策略启用" "高" PART \
            "检测到 nftables 配置文件（含默认拒绝策略），但运行时规则未生效（nftables 服务可能未启用或规则未加载）"
    else
        add_row "4.6" "防火墙策略启用" "高" PART "已检测到防火墙配置：${_active}；但未识别到入站默认拒绝策略，需人工确认规则集是否为白名单模式"
    fi
}

# 4.7 已知漏洞发现与修补
chk_4_7() {
    _last=0
    for _f in "$V/log/dnf.log" "$V/log/yum.log" "$V/log/apt/history.log" \
              "$V/log/unattended-upgrades/unattended-upgrades.log" \
              "$V/log/zypper.log" "$V/log/pacman.log"; do
        [ -r "$_f" ] || continue
        _t=$(stat -c %Y "$_f" 2>/dev/null)
        [ -n "$_t" ] && [ "$_t" -gt "$_last" ] && _last=$_t
    done
    _oday=$(date +%s 2>/dev/null)
    _scan=""
    for _b in "$U/bin/nessus" "$U/bin/openvas" "$U/bin/gvm-cli" "$U/bin/oscap" \
              "$U/bin/xray" "$U/bin/awvs" "$U/bin/lynis"; do
        [ -e "$_b" ] && _scan="$_scan ${_b}"
    done
    if [ "$_last" -gt 0 ] && [ -n "$_oday" ]; then
        _days=$(( (_oday - _last) / 86400 ))
        if [ "$_days" -le 30 ]; then
            add_row "4.7" "已知漏洞发现与修补" "高" OK \
                "最近一次补丁操作距今 ${_days} 天（≤30 天）；漏洞扫描工具：${_scan:-未发现}"
        elif [ "$_days" -le 90 ]; then
            add_row "4.7" "已知漏洞发现与修补" "高" PART "最近一次补丁操作距今 ${_days} 天（>30 天）；建议缩短补丁窗口并定期开展漏洞扫描"
        else
            add_row "4.7" "已知漏洞发现与修补" "高" FAIL "最近一次补丁操作距今 ${_days} 天（>90 天），存在已知漏洞未修补风险"
        fi
    else
        add_row "4.7" "已知漏洞发现与修补" "高" MANUAL \
            "未找到软件包更新日志，无法判定补丁时间；漏洞扫描工具：${_scan:-未发现}；建议人工核查补丁台账与漏洞扫描报告"
    fi
}

# 4.8 入侵行为检测
chk_4_8() {
    _ids=""
    for _b in "$U/bin/snort" "$U/bin/suricata" "$U/bin/falco" "$U/bin/ossec-control" \
              "$U/sbin/ossec-control" "$U/bin/wazuh-control" "$U/bin/wazuh-agentd" \
              "$ROOT/usr/local/aegis" "$ROOT/opt/qingteng" "$ROOT/usr/local/qingteng"; do
        [ -e "$_b" ] && _ids="$_ids ${_b##*/}"
    done
    _fim=""
    for _b in "$U/bin/aide" "$U/sbin/aide" "$U/bin/tripwire" "$U/sbin/tripwire" \
              "$U/bin/rkhunter" "$U/bin/chkrootkit" "$U/sbin/samhain"; do
        [ -e "$_b" ] && _fim="$_fim ${_b##*/}"
    done
    _run=""
    for _p in wazuh-agent ossec-agent snort suricata falco; do
        proc_running "$_p" && _run="$_run $_p"
    done
    if [ -n "$_ids" ] || [ -n "$_run" ]; then
        add_row "4.8" "入侵行为检测" "高" OK "已部署入侵检测/主机防护组件：${_ids}${_run:+（运行中：${_run}）}"
    elif [ -n "$_fim" ]; then
        add_row "4.8" "入侵行为检测" "高" PART \
            "仅发现文件完整性/rootkit 检查工具：${_fim}；可发现文件篡改，但不能实时检测入侵行为，建议补充 HIDS/IDS"
    else
        add_row "4.8" "入侵行为检测" "高" FAIL "未发现 IDS/HIDS 组件（snort/suricata/wazuh/ossec/falco 等），无法检测入侵行为"
    fi
}

# 4.9 严重入侵事件报警
chk_4_9() {
    _remote=$(grep -hE '^[^#]*@' "$E/rsyslog.conf" "$E"/rsyslog.d/*.conf 2>/dev/null | grep -E '@[0-9A-Za-z]' | head -1)
    _mail=$(grep -hE '^[[:space:]]*(space_left_action|admin_space_left_action)[[:space:]]*=[[:space:]]*(email|exec)' \
                "$E/audit/auditd.conf" 2>/dev/null | head -3)
    _alias=$(grep -E '^[[:space:]]*root:' "$E/aliases" 2>/dev/null | head -1)
    _snmp=$(grep -hE '^[[:space:]]*trapsink|trap2sink' "$E/snmp/snmpd.conf" 2>/dev/null | head -1)
    if [ -n "$_remote" ] && { [ -n "$_mail" ] || [ -n "$_snmp" ]; }; then
        add_row "4.9" "严重入侵事件报警" "高" OK "日志已外发（$(printf '%s' "$_remote" | cut -c1-90)），且配置了审计告警动作/SNMP Trap"
    elif [ -n "$_remote" ]; then
        add_row "4.9" "严重入侵事件报警" "高" PART "已配置远程日志外发，但未发现邮件/SNMP 等主动告警动作，需人工确认告警链路"
    else
        add_row "4.9" "严重入侵事件报警" "高" FAIL "未发现日志外发或告警配置（rsyslog 远程转发、auditd 邮件告警、SNMP Trap），严重事件无法及时告警"
    fi
}

# 4.10 SSH 访问来源限制
chk_4_10() {
    if [ ! -e "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "4.10" "SSH 访问来源限制" "高" NA "未安装 OpenSSH 服务端，无 SSH 来源限制可检查"
        return
    fi
    if [ ! -r "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "4.10" "SSH 访问来源限制" "高" NOPERM "sshd_config 不可读，无法判定 SSH 来源限制"
        return
    fi
    _au=$(sshd_get AllowUsers)
    _ag=$(sshd_get AllowGroups)
    _la=$(sshd_get ListenAddress)
    _fwr=$(grep -rhE '(--dport 22|dport 22)' "$E/sysconfig/iptables" "$E/iptables/rules.v4" "$E/nftables.conf" 2>/dev/null \
            | grep -E '(-s[[:space:]]|--source[[:space:]]|saddr)' | head -1)
    if [ -n "$_au" ] || [ -n "$_ag" ]; then
        add_row "4.10" "SSH 访问来源限制" "高" OK "SSH 通过 AllowUsers/AllowGroups 限制可登录账户（AllowUsers=${_au:-无}，AllowGroups=${_ag:-无}）"
    elif [ -n "$_la" ]; then
        add_row "4.10" "SSH 访问来源限制" "高" PART "SSH 仅监听指定地址（ListenAddress=${_la}），但未限制来源网段；建议叠加防火墙源地址白名单"
    elif [ -n "$_fwr" ]; then
        add_row "4.10" "SSH 访问来源限制" "高" PART "sshd 未限制来源，防火墙存在 22 端口规则（$(printf '%s' "$_fwr" | cut -c1-120)），需人工确认是否限定运维网段"
    else
        add_row "4.10" "SSH 访问来源限制" "高" FAIL "SSH 未限制登录账户与来源地址，任何 IP 均可访问 22 端口"
    fi
}

# 4.11 数据有效性检验
chk_4_11() {
    add_row "4.11" "数据有效性检验" "中" MANUAL \
        "该检测项属应用层控制，主机侧无法自动判定。建议核查业务系统是否对输入数据开展格式、长度、范围校验及防注入处理（可结合 WAF/代码审计报告）"
}

chk_4_1; chk_4_2; chk_4_3; chk_4_4; chk_4_5; chk_4_6
chk_4_7; chk_4_8; chk_4_9; chk_4_10; chk_4_11
fi

# ---------------------------------------------------------------------------
# 五、恶意代码防范
# ---------------------------------------------------------------------------
if area_selected 5; then
section "5. 恶意代码防范"

# 5.1 防恶意代码软件部署
chk_5_1() {
    _av=""
    for _b in "$U/bin/clamscan" "$U/sbin/clamd" "$U/bin/clamdscan" "$U/bin/freshclam" \
              "$U/bin/savscan" "$U/bin/kesl" "$U/bin/ds_agent" "$U/bin/avscan" "$U/bin/tdademo" \
              "$ROOT/opt/360/tqclient" "$ROOT/opt/qianxin" "$ROOT/opt/qaxsafe" "$ROOT/opt/sangfor"; do
        [ -e "$_b" ] && _av="$_av ${_b##*/}"
    done
    _run=0
    for _p in clamd savd kesl ds_agent; do
        proc_running "$_p" && _run=1
    done
    if [ -n "$_av" ] && [ "$_run" = 1 ]; then
        add_row "5.1" "防恶意代码软件部署" "高" OK "已部署防恶意代码软件：${_av}，实时防护进程运行中"
    elif [ -n "$_av" ]; then
        add_row "5.1" "防恶意代码软件部署" "高" PART "已安装防恶意代码软件：${_av}；但实时防护进程未运行（可能仅定时扫描），需确认防护是否生效"
    else
        add_row "5.1" "防恶意代码软件部署" "高" FAIL "未发现 ClamAV/Sophos/Kaspersky/Trend 等防恶意代码软件，主机无恶意代码防护"
    fi
}

# 5.2 病毒库定期更新
chk_5_2() {
    _ts=0; _lib=""
    for _f in "$V"/lib/clamav/*.cvd "$V"/lib/clamav/*.cld; do
        [ -r "$_f" ] || continue
        _lib="${_f##*/}"; _t=$(stat -c %Y "$_f" 2>/dev/null)
        [ -n "$_t" ] && [ "$_t" -gt "$_ts" ] && _ts=$_t
    done
    if [ "$_ts" = 0 ]; then
        add_row "5.2" "病毒库定期更新" "高" NA "未发现 ClamAV 病毒库（/var/lib/clamav），无防病毒组件可更新"
        return
    fi
    _now=$(date +%s 2>/dev/null)
    _days=$(( (_now - _ts) / 86400 ))
    if [ "$_days" -le 7 ]; then
        add_row "5.2" "病毒库定期更新" "高" OK "最新病毒库 ${_lib} 更新于 ${_days} 天前（≤7 天）"
    elif [ "$_days" -le 30 ]; then
        add_row "5.2" "病毒库定期更新" "高" PART "最新病毒库 ${_lib} 更新于 ${_days} 天前（>7 天），建议配置 freshclam 定时自动更新"
    else
        add_row "5.2" "病毒库定期更新" "高" FAIL "病毒库 ${_lib} 已 ${_days} 天未更新，无法识别新型恶意代码"
    fi
}

# 5.3 恶意代码识别与阻断
chk_5_3() {
    _conf="$E/clamd.conf"
    [ -r "$E/clamav/clamd.conf" ] && _conf="$E/clamav/clamd.conf"
    if [ ! -r "$_conf" ]; then
        add_row "5.3" "恶意代码识别与阻断" "高" NA "未发现 clamd.conf，无防恶意代码引擎配置"
        return
    fi
    _onacc=$(conf_val ScanOnAccess "$_conf")
    _path=$(conf_val OnAccessIncludePath "$_conf")
    _run=0; proc_running clamd && _run=1
    if [ "$_onacc" = "yes" ] || [ "$_onacc" = "true" ]; then
        add_row "5.3" "恶意代码识别与阻断" "高" OK "已启用实时访问扫描（ScanOnAccess=yes，监控路径=${_path:-未指定}），可实时阻断恶意文件落地"
    elif [ "$_run" = 1 ]; then
        add_row "5.3" "恶意代码识别与阻断" "高" PART "clamd 运行中，但未启用实时访问扫描（ScanOnAccess 未开启），仅能按计划扫描，无法实时阻断"
    else
        add_row "5.3" "恶意代码识别与阻断" "高" FAIL "clamd 未运行且未配置实时扫描，恶意代码无法被识别与阻断"
    fi
}

# 5.4 可信验证机制
chk_5_4() {
    _ima=""; _tpm=""; _sb=""
    if [ -e "$SYS/kernel/security/ima/policy" ] || [ -e "$SYS/kernel/security/ima/ascii_runtime_measurements" ]; then
        _ima="IMA"
    fi
    [ -d "$SYS/class/tpm/tpm0" ] && _tpm="TPM"
    ls "$SYS/firmware/efi/efivars/"SecureBoot-* >/dev/null 2>&1 && _sb="SecureBoot"
    _boot=$(pval kernel.kexec_load_disabled)
    _cap=$(printf '%s %s %s' "$_ima" "$_tpm" "$_sb" | sed 's/  */ /g; s/^ //; s/ *$//')
    if [ -n "$_ima" ] && [ -n "$_tpm" ]; then
        add_row "5.4" "可信验证机制" "高" OK "已启用 IMA 度量与 TPM 可信根（${_cap}）"
    elif [ -n "$_ima" ] || [ -n "$_tpm" ] || [ -n "$_sb" ]; then
        add_row "5.4" "可信验证机制" "高" PART "检测到可信能力：${_cap}；需人工确认是否基于可信根对引导程序/系统程序进行完整度量与验证"
    else
        add_row "5.4" "可信验证机制" "高" FAIL "未发现 IMA/TPM/安全启动等可信验证机制，无法验证系统引导与程序完整性"
    fi
}

# 5.5 文件完整性检查
chk_5_5() {
    _tool=""
    for _b in "$U/bin/aide" "$U/sbin/aide" "$U/bin/tripwire" "$U/sbin/tripwire"; do
        [ -e "$_b" ] && _tool="$_tool ${_b##*/}"
    done
    _db=""
    for _f in "$V/lib/aide/aide.db" "$V/lib/aide/aide.db.gz" "$V/lib/tripwire"; do
        [ -e "$_f" ] && _db="$_db $(disp "$_f")"
    done
    _cron=$(grep -rhE 'aide|tripwire' "$E/cron.d" "$E/crontab" "$V/spool/cron" 2>/dev/null | grep -v '^#' | head -2)
    if [ -n "$_tool" ] && [ -n "$_db" ]; then
        add_row "5.5" "文件完整性检查" "高" OK "已部署文件完整性工具${_tool}，基线数据库存在${_db}；定时任务：${_cron:-未发现}"
    elif [ -n "$_tool" ]; then
        add_row "5.5" "文件完整性检查" "高" PART "已安装${_tool}，但未发现基线数据库，尚未完成初始化；需人工确认完整性检查是否实际运行"
    else
        add_row "5.5" "文件完整性检查" "高" FAIL "未部署 aide/tripwire 等文件完整性检查工具，关键文件被篡改无法发现"
    fi
}

chk_5_1; chk_5_2; chk_5_3; chk_5_4; chk_5_5
fi

# ---------------------------------------------------------------------------
# 六、系统与内核安全
# ---------------------------------------------------------------------------
if area_selected 6; then
section "6. 系统与内核安全"

# 6.1 内核参数安全配置
chk_6_1() {
    _ok=0; _bad=""; _miss=""; _tot=0
    _chk_eq() {
        _tot=$((_tot + 1))
        _v=$(pval "$1")
        if [ -z "$_v" ]; then
            _miss="$_miss $1"
        elif [ "$_v" = "$2" ]; then
            _ok=$((_ok + 1))
        else
            _bad="$_bad $1=$_v(期望$2)"
        fi
    }
    _chk_ge() {
        _tot=$((_tot + 1))
        _v=$(pval "$1")
        if [ -z "$_v" ]; then
            _miss="$_miss $1"
        elif [ "$_v" -ge "$2" ] 2>/dev/null; then
            _ok=$((_ok + 1))
        else
            _bad="$_bad $1=$_v(期望≥$2)"
        fi
    }
    _chk_eq net.ipv4.ip_forward 0
    _chk_eq net.ipv4.conf.all.accept_redirects 0
    _chk_eq net.ipv4.conf.default.accept_redirects 0
    _chk_eq net.ipv4.conf.all.send_redirects 0
    _chk_eq net.ipv4.conf.all.accept_source_route 0
    _chk_eq net.ipv4.conf.all.log_martians 1
    _chk_eq net.ipv4.conf.all.rp_filter 1
    _chk_eq net.ipv4.icmp_echo_ignore_broadcasts 1
    _chk_eq net.ipv4.icmp_ignore_bogus_error_responses 1
    _chk_eq net.ipv4.tcp_syncookies 1
    _chk_eq kernel.randomize_va_space 2
    _chk_eq fs.suid_dumpable 0
    _chk_eq kernel.dmesg_restrict 1
    _chk_ge kernel.kptr_restrict 1
    _chk_ge kernel.yama.ptrace_scope 1
    _chk_eq net.ipv6.conf.all.forwarding 0
    _msg=""
    [ -n "$_bad" ] && _msg="不符合：${_bad}"
    [ -n "$_miss" ] && _msg="${_msg}${_msg:+；}未获取：${_miss}"
    if [ "$_ok" = "$_tot" ]; then
        add_row "6.1" "内核参数安全配置" "高" OK "已核查 ${_tot} 项关键内核参数（IP 转发/重定向/源路由/SYN Cookie/ASLR/ptrace 等），全部符合安全基线"
    elif [ "$((_ok * 100 / _tot))" -ge 80 ]; then
        add_row "6.1" "内核参数安全配置" "高" PART "共 ${_tot} 项，合规 ${_ok} 项；${_msg}"
    else
        add_row "6.1" "内核参数安全配置" "高" FAIL "共 ${_tot} 项，仅合规 ${_ok} 项；${_msg}"
    fi
}

# 6.2 文件系统挂载安全
chk_6_2() {
    if [ ! -r "$PROC/mounts" ]; then
        add_row "6.2" "文件系统挂载安全" "中" NOPERM "无法读取 /proc/mounts，不能判定挂载选项"
        return
    fi
    _mnts=""
    for _m in /tmp /var/tmp /dev/shm; do
        _o=""
        [ -r "$PROC/mounts" ] && _o=$(awk -v m="$_m" '$2==m {print $4; exit}' "$PROC/mounts" 2>/dev/null)
        if [ -z "$_o" ]; then
            _mnts="$_mnts $_m(未独立挂载)"
        else
            _miss=""
            for _opt in noexec nosuid nodev; do
                printf '%s' "$_o" | grep -q "$_opt" || _miss="$_miss,$_opt"
            done
            [ -n "$_miss" ] && _mnts="$_mnts $_m(缺少${_miss#,})"
        fi
    done
    _home=$(awk '$2=="/home" {print $4; exit}' "$PROC/mounts" 2>/dev/null)
    [ -n "$_home" ] && ! printf '%s' "$_home" | grep -q nosuid && _mnts="$_mnts /home(缺少nosuid)"
    if [ -z "$_mnts" ]; then
        add_row "6.2" "文件系统挂载安全" "中" OK "/tmp、/var/tmp、/dev/shm 均独立挂载并启用 noexec,nosuid,nodev；/home 启用 nosuid"
    else
        add_row "6.2" "文件系统挂载安全" "中" FAIL "以下挂载点安全选项不足：${_mnts}；建议为临时目录增加 noexec,nosuid,nodev"
    fi
}

# 6.3 SUID / SGID 文件检查
chk_6_3() {
    _list="$TMP/suid"
    find "$ROOT/" -xdev \
        \( -path "$PROC" -o -path "$SYS" -o -path "$ROOT/dev" \
           -o -path "$ROOT/var/lib/docker" -o -path "$ROOT/var/lib/containers" \
           -o -path "$ROOT/var/lib/containerd" -o -path "$ROOT/var/lib/isulad" \
           -o -path "$ROOT/var/lib/crio" -o -path "$ROOT/snap" \) -prune -o \
        -type f \( -perm -4000 -o -perm -2000 \) -print 2>/dev/null > "$_list" || true
    _n=$(wc -l < "$_list" 2>/dev/null | tr -d ' ')
    _n=${_n:-0}
    _unk=""
    _nunk=0
    while read -r _f; do
        [ -z "$_f" ] && continue
        if [ -n "$ROOT" ]; then
            _rel=${_f#"$ROOT"}
        else
            _rel=$_f
        fi
        case "$_rel" in
            /usr/bin/su|/bin/su|/usr/bin/sudo|/usr/bin/passwd|/bin/passwd|/usr/bin/chsh|/usr/bin/chfn|\
            /usr/bin/gpasswd|/usr/bin/newgrp|/bin/mount|/usr/bin/mount|/bin/umount|/usr/bin/umount|\
            /usr/bin/crontab|/usr/bin/at|/usr/bin/pkexec|/usr/bin/fusermount*|/usr/bin/sudoedit|\
            /usr/libexec/dbus-daemon-launch-helper|/usr/lib/dbus-1.0/dbus-daemon-launch-helper|\
            /usr/sbin/unix_chkpwd|/usr/lib/openssh/ssh-keysign|/usr/libexec/openssh/ssh-keysign|\
            /usr/bin/ping|/bin/ping|/usr/bin/ping6|/bin/ping6|/usr/bin/traceroute*|/usr/sbin/pam_timestamp_check|\
            /usr/bin/wall|/usr/bin/write|/usr/bin/locate|/usr/bin/mlocate|/usr/bin/expiry|/usr/sbin/suexec|\
            /usr/lib/polkit-1/polkit-agent-helper-1|/usr/libexec/polkit-agent-helper-1|\
            /usr/bin/chage|/usr/sbin/grub2-set-bootflag|/usr/sbin/userhelper|/usr/sbin/lockdev|\
            /usr/sbin/mount.nfs|/usr/sbin/mtr-packet|/usr/libexec/dbus-1/dbus-daemon-launch-helper|\
            /usr/libexec/utempter/utempter|/usr/libexec/gstreamer-1.0/gst-ptp-helper|\
            /usr/libexec/qemu-bridge-helper|/usr/libexec/cockpit-session|/usr/libexec/sssd/*|\
            /usr/libexec/spice-gtk-*/spice-client-glib-usb-acl-helper|/usr/libexec/Xorg.wrap|\
            /usr/bin/newuidmap|/usr/bin/newgidmap|/usr/bin/cgclassify|/usr/bin/cgexec|/usr/bin/staprun|\
            /usr/lib/snapd/snap-confine|/usr/lib/xorg/Xorg.wrap|/usr/lib/xorg/Xorg|\
            /usr/lib/eject/dmcrypt-get-device|/usr/lib/x86_64-linux-gnu/eject/dmcrypt-get-device|\
            /usr/bin/ssh-agent|/usr/bin/ntfs-3g|/usr/bin/sudo.ws|/usr/sbin/pam_extrausers_chkpwd|\
            /usr/lib/cargo/bin/sudo|/usr/lib/cargo/bin/su|\
            /usr/libexec/Xorg)
                ;;
            /tmp/*|/var/tmp/*|/home/*|/dev/shm/*)
                _unk="$_unk ${_rel}(高危路径)"; _nunk=$((_nunk + 1)) ;;
            *)
                _unk="$_unk ${_rel}"; _nunk=$((_nunk + 1)) ;;
        esac
    done < "$_list"
    _badpath=$(printf '%s' "$_unk" | grep -o '高危路径' | wc -l | tr -d ' ')
    if [ "$_n" -eq 0 ]; then
        add_row "6.3" "SUID / SGID 文件检查" "中" OK "未在根文件系统发现 SUID/SGID 文件（已排除 /proc、/sys、/dev 及容器存储目录）"
    elif [ "${_badpath:-0}" -gt 0 ]; then
        add_row "6.3" "SUID / SGID 文件检查" "中" FAIL \
            "共 ${_n} 个 SUID/SGID 文件，其中存在位于可写目录的高危文件：$(printf '%s' "$_unk" | cut -c1-300)"
    elif [ -n "$_unk" ]; then
        add_row "6.3" "SUID / SGID 文件检查" "中" PART \
            "共 ${_n} 个 SUID/SGID 文件，其中 ${_nunk} 个不在常见白名单内，需人工核查来源与必要性：$(printf '%s' "$_unk" | cut -c1-320)"
    else
        add_row "6.3" "SUID / SGID 文件检查" "中" OK "共 ${_n} 个 SUID/SGID 文件，均属系统标准组件（su/sudo/passwd/mount 等），未发现异常"
    fi
}

# 6.4 IP 转发控制
chk_6_4() {
    _v4=$(pval net.ipv4.ip_forward)
    _v6=$(pval net.ipv6.conf.all.forwarding)
    if [ "$_v4" = "0" ] && [ "$_v6" = "0" ]; then
        add_row "6.4" "IP 转发控制" "高" OK "IPv4 转发=${_v4}、IPv6 转发=${_v6}，主机未启用路由转发"
    elif [ "$_v4" = "0" ] && [ -z "$_v6" ]; then
        add_row "6.4" "IP 转发控制" "高" OK "IPv4 转发=0；系统未启用 IPv6（无相关内核参数）"
    else
        add_row "6.4" "IP 转发控制" "高" FAIL "IPv4 转发=${_v4:-未获取}、IPv6 转发=${_v6:-未获取}；非路由设备不应开启转发，建议 net.ipv4.ip_forward=0"
    fi
}

# 6.5 SYN Cookie 启用
chk_6_5() {
    _v=$(pval net.ipv4.tcp_syncookies)
    if [ "$_v" = "1" ]; then
        add_row "6.5" "SYN Cookie 启用" "中" OK "net.ipv4.tcp_syncookies=1，可抵御 SYN Flood 半连接攻击"
    else
        add_row "6.5" "SYN Cookie 启用" "中" FAIL "net.ipv4.tcp_syncookies=${_v:-未获取}，未启用 SYN Cookie 防护"
    fi
}

# 6.6 核心转储限制
chk_6_6() {
    _sd=$(pval fs.suid_dumpable)
    _cp=$(pval kernel.core_pattern)
    _lim=$(grep -rhE '^[[:space:]]*\*[[:space:]]+(hard|-)[[:space:]]+core[[:space:]]+0' \
             "$E/security/limits.conf" "$E/security/limits.d" 2>/dev/null | head -1)
    _sysd=$(conf_val Storage "$E/systemd/coredump.conf")
    if [ "$_sd" = "0" ] && [ -n "$_lim" ]; then
        add_row "6.6" "核心转储限制" "中" OK "fs.suid_dumpable=0 且 limits.conf 已限制 core=0；core_pattern=${_cp:-未获取}，systemd coredump Storage=${_sysd:-默认}"
    elif [ "$_sd" = "0" ]; then
        add_row "6.6" "核心转储限制" "中" PART "fs.suid_dumpable=0，但 limits.conf 未限制 core 大小，普通用户进程崩溃仍可能产生核心转储（core_pattern=${_cp:-未知}）"
    else
        add_row "6.6" "核心转储限制" "中" FAIL "fs.suid_dumpable=${_sd:-未获取}，未限制 SUID 进程核心转储，可能造成敏感内存信息泄露"
    fi
}

# 6.7 地址空间布局随机化
chk_6_7() {
    _v=$(pval kernel.randomize_va_space)
    if [ "$_v" = "2" ]; then
        add_row "6.7" "地址空间布局随机化" "中" OK "kernel.randomize_va_space=2（完全随机化），可提高内存漏洞利用难度"
    elif [ "$_v" = "1" ]; then
        add_row "6.7" "地址空间布局随机化" "中" PART "randomize_va_space=1（部分随机化），建议设置为 2"
    else
        add_row "6.7" "地址空间布局随机化" "中" FAIL "randomize_va_space=${_v:-未获取}，未启用 ASLR"
    fi
}

# 6.8 ptrace 限制
chk_6_8() {
    _v=$(pval kernel.yama.ptrace_scope)
    if [ -z "$_v" ]; then
        add_row "6.8" "ptrace 限制" "中" FAIL "未加载 Yama 模块（无 kernel.yama.ptrace_scope），任意同用户进程可 ptrace 调试其他进程、读取内存"
    elif [ "$_v" -ge 1 ] 2>/dev/null; then
        add_row "6.8" "ptrace 限制" "中" OK "kernel.yama.ptrace_scope=${_v}（≥1），限制非父子进程的 ptrace 调试"
    else
        add_row "6.8" "ptrace 限制" "中" FAIL "ptrace_scope=${_v}，允许任意进程 ptrace 附加，存在内存读取与注入风险"
    fi
}

# 6.9 引导加载程序密码保护
chk_6_9() {
    _cfg=""
    for _f in "$B/grub2/grub.cfg" "$B/grub/grub.cfg" "$B/grub/grub.conf" \
              "$B/grub/menu.lst" "$B/grub2/user.cfg" "$E/grub.d/40_custom"; do
        [ -r "$_f" ] && _cfg="$_cfg $_f"
    done
    if [ -z "$_cfg" ]; then
        add_row "6.9" "引导加载程序密码保护" "中" NOPERM "未找到可读的 GRUB 配置文件（可能权限不足或非 GRUB 引导）"
        return
    fi
    _pw=""
    for _f in $_cfg; do
        if grep -vE '^[[:space:]]*#' "$_f" 2>/dev/null \
            | grep -qE 'password_pbkdf2|password[[:space:]]+--md5|set[[:space:]]+superusers'; then
            _pw="$_pw $(disp "$_f")"
        fi
    done
    if [ -n "$_pw" ]; then
        add_row "6.9" "引导加载程序密码保护" "中" OK "GRUB 已配置超级用户与口令（password_pbkdf2/superusers），来源：${_pw}"
    else
        add_row "6.9" "引导加载程序密码保护" "中" FAIL "未发现 GRUB 口令配置，攻击者可在引导时进入单用户/编辑内核参数获取 root 权限"
    fi
}

# 6.10 USB 存储设备管控
chk_6_10() {
    _bl=$(grep -rhE 'install[[:space:]]+usb-storage|blacklist[[:space:]]+usb-storage' \
            "$E/modprobe.d" 2>/dev/null | grep -vE '^[[:space:]]*#' | head -2)
    _udev=$(grep -rhlE 'usb-storage|ENV\{ID_BUS\}==.usb' "$E/udev/rules.d" 2>/dev/null | head -2)
    if [ -n "$_bl" ]; then
        add_row "6.10" "USB 存储设备管控" "中" OK "已通过 modprobe 禁用 USB 存储设备：$(printf '%s' "$_bl" | tr '\n' ';' | cut -c1-200)"
    elif [ -n "$_udev" ]; then
        add_row "6.10" "USB 存储设备管控" "中" PART "存在 USB 设备 udev 规则：${_udev}；需人工确认规则是否实际禁用或限制 USB 存储"
    else
        add_row "6.10" "USB 存储设备管控" "中" FAIL "未发现 USB 存储设备管控配置（modprobe 黑名单或 udev 规则），任意 USB 设备可接入拷取数据"
    fi
}

# 6.11 GRUB 引导安全
chk_6_11() {
    _cfg="$B/grub2/grub.cfg"
    [ -r "$_cfg" ] || _cfg="$B/grub/grub.cfg"
    [ -r "$_cfg" ] || _cfg="$B/grub/grub.conf"
    _grub_args=""
    for _gf in "$E/default/grub" "$E"/default/grub.d/*.cfg; do
        [ -r "$_gf" ] || continue
        for _k in GRUB_CMDLINE_LINUX GRUB_CMDLINE_LINUX_DEFAULT; do
            _v=$(sed -n "s/^[[:space:]]*${_k}[[:space:]]*=[[:space:]]*//p" "$_gf" 2>/dev/null | head -1)
            _v=$(printf '%s' "$_v" | sed 's/^"//; s/"$//')
            _grub_args="$_grub_args $_v"
        done
    done
    _cfg_args=$(printf '%s' "$_grub_args" | sed 's/^ *//; s/ *$//')
    _running=""
    [ -r "$PROC/cmdline" ] && _running=$(tr '\0' ' ' < "$PROC/cmdline" 2>/dev/null)
    _cmdline="$_cfg_args"
    [ -n "$_running" ] && _cmdline="$_running"
    if [ -z "$_cmdline" ]; then
        _cmdline=$(grep -hE '^[[:space:]]*kernel' "$B/grub/grub.conf" 2>/dev/null | head -1)
    fi
    _perm=""; _m=""
    if [ -r "$_cfg" ]; then
        _m=$(file_mode "$_cfg")
        _perm="$(disp "$_cfg") 权限=${_m}"
    fi
    _audit=0; _selinux=0
    { printf '%s' "$_cfg_args"; printf ' %s' "$_running"; } | grep -q 'audit=1' && _audit=1
    { printf '%s' "$_cfg_args"; printf ' %s' "$_running"; } | grep -qE 'selinux=1|security=' && _selinux=1
    _extra=""
    [ "$_selinux" = 1 ] && _extra="，且引导参数启用 SELinux/安全模块"
    if [ -n "$_m" ] && { [ "$_m" = "600" ] || [ "$_m" = "400" ]; } && [ "$_audit" = 1 ]; then
        add_row "6.11" "GRUB 引导安全" "中" OK "GRUB 配置权限=${_m}（≤600），内核引导参数包含 audit=1${_extra}"
    elif [ -n "$_m" ] && { [ "$_m" = "600" ] || [ "$_m" = "400" ]; }; then
        add_row "6.11" "GRUB 引导安全" "中" PART "GRUB 配置权限=${_m}，但内核引导参数未显式包含 audit=1（引导参数=\"${_cmdline}\"）"
    else
        _audmsg="引导参数未包含 audit=1"
        [ "$_audit" = 1 ] && _audmsg="引导参数已包含 audit=1"
        add_row "6.11" "GRUB 引导安全" "中" FAIL "GRUB 配置权限=${_m:-不可读}（应为 600 或 400）；${_audmsg}；${_perm}"
    fi
}

chk_6_1; chk_6_2; chk_6_3; chk_6_4; chk_6_5; chk_6_6
chk_6_7; chk_6_8; chk_6_9; chk_6_10; chk_6_11
fi

# ---------------------------------------------------------------------------
# 七、补丁与软件管理
# ---------------------------------------------------------------------------
if area_selected 7; then
section "7. 补丁与软件管理"

# 7.1 安全补丁及时更新
chk_7_1() {
    _last=0
    for _f in "$V/log/dnf.log" "$V/log/yum.log" "$V/log/apt/history.log" \
              "$V/log/unattended-upgrades/unattended-upgrades.log" \
              "$V/log/zypper.log" "$V/log/pacman.log"; do
        [ -r "$_f" ] || continue
        _t=$(stat -c %Y "$_f" 2>/dev/null)
        [ -n "$_t" ] && [ "$_t" -gt "$_last" ] && _last=$_t
    done
    _now=$(date +%s 2>/dev/null)
    _days=""
    [ "$_last" -gt 0 ] && [ -n "$_now" ] && _days=$(( (_now - _last) / 86400 ))
    _newk=""
    _newkln=$(ls -1 "$B"/vmlinuz-* 2>/dev/null | grep -v 'rescue' | sort -V 2>/dev/null | tail -1)
    [ -z "$_newkln" ] && _newkln=$(ls -1 "$B"/vmlinuz-* 2>/dev/null | grep -v 'rescue' | sort | tail -1)
    [ -n "$_newkln" ] && _newk="${_newkln##*/vmlinuz-}"
    _kpend=""
    if [ -n "$_newk" ] && [ "$_newk" != "$KERNEL" ]; then
        _kpend="；当前运行内核 ${KERNEL} 与已安装最新内核 ${_newk} 不一致，可能存在待重启生效的补丁"
    fi
    if [ -n "$_days" ] && [ "$_days" -le 30 ]; then
        add_row "7.1" "安全补丁及时更新" "高" OK "最近一次补丁操作距今 ${_days} 天（≤30 天）${_kpend}"
    elif [ -n "$_days" ]; then
        add_row "7.1" "安全补丁及时更新" "高" PART "最近一次补丁操作距今 ${_days} 天，建议缩短补丁窗口${_kpend}"
    else
        add_row "7.1" "安全补丁及时更新" "高" MANUAL "未找到软件包更新日志，无法判定补丁及时性；建议核查补丁管理台账${_kpend}"
    fi
}

# 7.2 软件包来源校验
chk_7_2() {
    _repos=""
    for _f in "$E"/yum.repos.d/*.repo "$E"/dnf/repos.d/*.repo; do
        [ -r "$_f" ] && _repos="$_repos $_f"
    done
    _g0=0; _g1=0
    for _f in $_repos; do
        _c=$(awk '
            function flush() {
                if (sect != "" && en == 1) {
                    if (gpg == 0) z++
                    else if (gpg == 1) o++
                }
            }
            /^[ \t]*\[/ { flush(); sect=$0; en=1; gpg=0; next }
            /^[ \t]*enabled[ \t]*=/ { v=$0; sub(/^[^=]*=[ \t]*/, "", v); en=v+0; next }
            /^[ \t]*gpgcheck[ \t]*=/ { v=$0; sub(/^[^=]*=[ \t]*/, "", v); gpg=v+0; next }
            END { flush(); printf "%d %d\n", z+0, o+0 }
        ' "$_f" 2>/dev/null)
        [ -z "$_c" ] && continue
        _g0=$((_g0 + ${_c% *}))
        _g1=$((_g1 + ${_c#* }))
    done
    _apt_bad=0; _apt_ok=0; _apt_n=0
    for _f in "$E/apt/sources.list" "$E"/apt/sources.list.d/*; do
        [ -r "$_f" ] || continue
        case "$_f" in *.save|*.bak|*.list.distUpgrade) continue ;; esac
        _apt_n=$((_apt_n + 1))
        _b=$(grep -viE '^[[:space:]]*(#|$)' "$_f" 2>/dev/null | grep -ciE 'trusted[[:space:]]*[:=][[:space:]]*yes')
        _apt_bad=$((_apt_bad + _b))
        _o=$(grep -viE '^[[:space:]]*(#|$)' "$_f" 2>/dev/null | grep -ciE 'signed-by[[:space:]]*[:=]')
        _apt_ok=$((_apt_ok + _o))
    done
    _keys=0
    for _d in "$E/apt/trusted.gpg.d" "$E/apt/keyrings" "$U/share/keyrings" "$E/pki/rpm-gpg"; do
        [ -d "$_d" ] && _keys=$((_keys + $(ls "$_d" 2>/dev/null | wc -l | tr -d ' ')))
    done
    if [ "$_g0" -gt 0 ] || [ "$_apt_bad" -gt 0 ]; then
        add_row "7.2" "软件包来源校验" "中" FAIL "存在关闭签名校验的仓库配置（gpgcheck=0 共 ${_g0} 处，apt trusted=yes 共 ${_apt_bad} 处），可被植入恶意软件包"
    elif [ -n "$_repos" ] && [ "$_g1" -gt 0 ]; then
        add_row "7.2" "软件包来源校验" "中" OK "YUM/DNF 仓库均启用 gpgcheck=1（${_g1} 处），已导入 GPG 公钥 ${_keys} 个"
    elif [ "$_apt_n" -gt 0 ] && { [ "$_apt_ok" -gt 0 ] || [ "$_keys" -gt 0 ]; }; then
        add_row "7.2" "软件包来源校验" "中" OK "APT 源未发现 trusted=yes，且已配置签名校验（signed-by ${_apt_ok} 处 / 公钥 ${_keys} 个）"
    else
        add_row "7.2" "软件包来源校验" "中" MANUAL "未找到明确的仓库签名校验配置，需人工核查软件源与 GPG 公钥可信性"
    fi
}

# 7.3 不必要软件卸载
chk_7_3() {
    _found=""
    for _b in telnet rsh rlogin rexec tftp talk finger ntalk ypbind \
              chargen daytime discard uucp; do
        for _d in "$U/bin" "$U/sbin" "$ROOT/bin" "$ROOT/sbin"; do
            [ -e "$_d/$_b" ] && _found="$_found $_b"
        done
    done
    _found=$(printf '%s\n' "$_found" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
    if [ -z "$_found" ]; then
        add_row "7.3" "不必要软件卸载" "中" OK "未发现 telnet/rsh/rlogin/rexec/tftp/talk/finger/ypbind 等不安全或非必要组件"
    else
        add_row "7.3" "不必要软件卸载" "中" PART "发现以下不安全/非必要组件：${_found}；应卸载或禁用（Telnet/rsh 类必须移除）"
    fi
}

# 7.4 操作系统版本支持状态
chk_7_4() {
    _osid=$(printf '%s' "$OS_ID" | tr 'A-Z' 'a-z')
    _major=${OS_VER%%.*}
    _eol=""
    case "$_osid" in
        rhel|redhat|ol|oracle)
            case "$_major" in 6) _eol=202011 ;; 7) _eol=202406 ;; 8) _eol=202905 ;; 9) _eol=203205 ;; esac ;;
        centos)
            case "$_major" in 6) _eol=202011 ;; 7) _eol=202406 ;; 8) _eol=202112 ;; esac ;;
        rocky|almalinux)
            case "$_major" in 8) _eol=202905 ;; 9) _eol=203205 ;; esac ;;
        ubuntu)
            case "$_major" in 16) _eol=202104 ;; 18) _eol=202305 ;; 20) _eol=202505 ;; 22) _eol=202704 ;; 24) _eol=202904 ;; 26) _eol=203104 ;; esac ;;
        debian)
            case "$_major" in 9) _eol=202206 ;; 10) _eol=202406 ;; 11) _eol=202608 ;; 12) _eol=202806 ;; 13) _eol=203006 ;; esac ;;
        sles|sled)
            case "$_major" in 12) _eol=202710 ;; 15) _eol=203107 ;; esac ;;
        opensuse-leap|opensuse)
            case "$_major" in 15) _eol=202512 ;; esac ;;
    esac
    _nowym=$(date '+%Y%m' 2>/dev/null)
    if [ -z "$_eol" ]; then
        add_row "7.4" "操作系统版本支持状态" "中" MANUAL \
            "无法自动判定 ${OS_PRETTY}（ID=${_osid}，VERSION_ID=${OS_VER:-未知}）的支持周期；请对照厂商支持矩阵确认是否仍在维保期"
    elif [ -n "$_nowym" ] && [ "$_eol" -lt "$_nowym" ] 2>/dev/null; then
        add_row "7.4" "操作系统版本支持状态" "中" FAIL \
            "${OS_PRETTY} 已超出官方支持期（EOL：${_eol}），不再获得安全补丁，建议升级或购买扩展支持"
    else
        add_row "7.4" "操作系统版本支持状态" "中" OK "${OS_PRETTY} 仍在官方支持期内（EOL：${_eol}）"
    fi
}

# 7.5 风险组件移除
chk_7_5() {
    _risk=""
    _ossl=""
    _bash=""
    _warn=""
    if [ -z "$ROOT" ]; then
        command -v openssl >/dev/null 2>&1 && _ossl=$(openssl version 2>/dev/null | sed 's/[[:space:]]*$//')
        case "$_ossl" in
            *"OpenSSL 1.0."*|*"OpenSSL 0.9."*) _risk="$_risk 低版本OpenSSL($_ossl)" ;;
        esac
        command -v bash >/dev/null 2>&1 && _bash=$(bash --version 2>/dev/null | head -1 | sed 's/[[:space:]]*$//')
        case "$_bash" in
            *"version 3."*|*"version 4.0"*|*"version 4.1"*|*"version 4.2"*) _risk="$_risk 低版本Bash($_bash)" ;;
        esac
    else
        _warn="离线模式未核验被测系统 OpenSSL 和 Bash 版本"
    fi
    _log4j=$(find "$U/share" "$U/local" "$ROOT/opt" -maxdepth 4 -name 'log4j-core-2*.jar' 2>/dev/null | head -3 | sed "s|^$ROOT||")
    if [ -n "$_log4j" ]; then
        [ -n "$_warn" ] && _warn="$_warn；"
        _warn="$_warn存在 log4j2 组件（$(printf '%s' "$_log4j" | tr '\n' ',')），需确认版本不低于 2.17.1"
    fi
    if [ -n "$_risk" ]; then
        add_row "7.5" "风险组件移除" "中" FAIL \
            "发现已知高风险组件：${_risk}${_warn:+；${_warn}}；应升级或移除"
    elif [ -n "$_warn" ]; then
        add_row "7.5" "风险组件移除" "中" PART "$_warn；建议核实并升级到安全版本"
    else
        add_row "7.5" "风险组件移除" "中" MANUAL \
            "未发现 OpenSSL 1.0/低版本 Bash/log4j2 等明显风险组件（OpenSSL=${_ossl:-未安装}）；需结合漏洞扫描报告人工确认业务组件（Java/中间件/第三方库）是否存在已知漏洞"
    fi
}

chk_7_1; chk_7_2; chk_7_3; chk_7_4; chk_7_5
fi

# ---------------------------------------------------------------------------
# 八、数据安全与备份恢复
# ---------------------------------------------------------------------------
if area_selected 8; then
section "8. 数据安全与备份恢复"

# 8.1 剩余信息保护
chk_8_1() {
    _swapc=$(grep -vE '^[[:space:]]*(#|$)' "$E/crypttab" 2>/dev/null | grep -ci 'swap')
    _tmpfs=$(awk '$3=="tmpfs" {print $2}' "$PROC/mounts" 2>/dev/null | tr '\n' ' ')
    _shred=""
    command -v shred >/dev/null 2>&1 && _shred="shred"
    _srm=""
    command -v srm >/dev/null 2>&1 && _srm="srm"
    if [ "${_swapc:-0}" -gt 0 ]; then
        add_row "8.1" "剩余信息保护" "中" OK "交换分区已加密（/etc/crypttab 中 ${_swapc} 项 swap），可防止内存换出数据残留；擦除工具：${_shred}${_srm:+ / $_srm}"
    else
        add_row "8.1" "剩余信息保护" "中" MANUAL \
            "未发现加密交换分区（swap 明文落盘）；tmpfs 挂载点：${_tmpfs:-无}；可用擦除工具：${_shred:-无}${_srm:+ / $_srm}。需人工确认是否对存储介质回收/重用前进行数据擦除"
    fi
}

# 8.2 重要数据完整性保护
chk_8_2() {
    _ima=""; _aide=""
    if [ -e "$SYS/kernel/security/ima/policy" ] || [ -e "$SYS/kernel/security/ima/ascii_runtime_measurements" ]; then
        _ima="IMA"
    fi
    [ -e "$U/bin/aide" ] && _aide="aide"
    [ -e "$U/bin/tripwire" ] && _aide="$_aide tripwire"
    _cap=$(printf '%s %s' "$_ima" "$_aide" | sed 's/  */ /g; s/^ //; s/ $//')
    if [ -n "$_ima" ] || [ -n "$_aide" ]; then
        add_row "8.2" "重要数据完整性保护" "中" PART "已具备完整性校验能力（${_cap}）；需人工确认关键业务数据是否纳入完整性度量/校验范围"
    else
        add_row "8.2" "重要数据完整性保护" "中" MANUAL "未发现 IMA/aide/tripwire 等完整性保护机制；需人工确认业务层（数据库校验、传输摘要等）是否保障重要数据完整性"
    fi
}

# 8.3 重要数据保密性保护
chk_8_3() {
    _luks=0
    if [ -r "$E/crypttab" ]; then
        _luks=$(grep -vE '^[[:space:]]*(#|$)' "$E/crypttab" 2>/dev/null | grep -c .)
    fi
    _tls=$(grep -rlE 'ssl_protocols|SSLProtocol|TLSv1\.2|TLSv1\.3' \
            "$E/nginx" "$E/httpd" "$E/apache2" "$E/tomcat" 2>/dev/null | head -3)
    if [ "${_luks:-0}" -gt 0 ]; then
        add_row "8.3" "重要数据保密性保护" "中" PART "存在 LUKS 加密卷（/etc/crypttab ${_luks} 项）；需人工确认重要数据存储与传输加密覆盖范围（TLS 配置：${_tls:-未发现}）"
    else
        add_row "8.3" "重要数据保密性保护" "中" MANUAL "未发现磁盘加密卷；需人工确认重要数据是否采用加密存储/传输（TLS 配置：${_tls:-未发现}）"
    fi
}

# 8.4 重要系统热冗余
chk_8_4() {
    _md=""
    [ -r "$PROC/mdstat" ] && _md=$(grep -cE '^md[0-9]+' "$PROC/mdstat" 2>/dev/null)
    _cl=""
    for _p in corosync pacemaker pcsd keepalived; do
        proc_running "$_p" && _cl="$_cl $_p"
    done
    _mp=""
    [ -d "$E/multipath" ] && _mp="multipath"
    if [ "${_md:-0}" -gt 0 ] || [ -n "$_cl" ]; then
        add_row "8.4" "重要系统热冗余" "高" PART "检测到冗余机制（软 RAID ${_md:-0} 组${_cl:+，集群：${_cl}}${_mp:+，${_mp}}）；需人工确认是否覆盖关键业务系统并定期演练切换"
    else
        add_row "8.4" "重要系统热冗余" "高" MANUAL "未检测到本地 RAID/高可用集群组件；需人工确认重要系统是否通过双机热备、负载均衡或虚拟化 HA 实现热冗余"
    fi
}

# 8.5 数据备份与恢复
chk_8_5() {
    _tools=""
    for _b in rsync borg restic duplicity rsnapshot dump xfsdump bacula-fd; do
        for _d in "$U/bin" "$U/sbin"; do
            if [ -e "$_d/$_b" ]; then
                _tools="$_tools $_b"
                break
            fi
        done
    done
    _cron=$(grep -rhE 'rsync|borg|restic|duplicity|dump|tar[[:space:]]' \
              "$E/cron.d" "$E/crontab" "$V/spool/cron" 2>/dev/null | grep -v '^#' | head -3)
    _bakdir=""
    for _d in "$ROOT/backup" "$ROOT/data/backup" "$V/backups" "$ROOT/bak"; do
        [ -d "$_d" ] && _bakdir="$_bakdir $_d"
    done
    if [ -n "$_cron" ]; then
        add_row "8.5" "数据备份与恢复" "高" PART "发现备份相关定时任务：$(printf '%s' "$_cron" | tr '\n' ';' | cut -c1-220)；需人工确认备份策略、保留周期及恢复演练记录"
    elif [ -n "$_tools" ]; then
        add_row "8.5" "数据备份与恢复" "高" MANUAL "已安装备份工具：${_tools}${_bakdir:+，存在备份目录：${_bakdir}}；但未发现定时备份任务，需人工确认备份策略与恢复演练"
    else
        add_row "8.5" "数据备份与恢复" "高" MANUAL "未发现备份工具与定时备份任务；需人工确认是否由集中备份平台（NBU/Commvault/云备份）承担"
    fi
}

# 8.6 异地备份保护
chk_8_6() {
    _rclone=""
    [ -e "$E/rclone/rclone.conf" ] && _rclone="rclone"
    _nfs=$(grep -vE '^[[:space:]]*(#|$)' "$E/fstab" 2>/dev/null | grep -cE 'nfs|cifs')
    add_row "8.6" "异地备份保护" "高" MANUAL \
        "主机侧无法判定异地备份：检测到远程挂载 ${_nfs:-0} 项${_rclone:+，rclone 远程存储配置已存在}；需人工核查异地/离线备份介质、复制策略与恢复验证记录"
}

chk_8_1; chk_8_2; chk_8_3; chk_8_4; chk_8_5; chk_8_6
fi

# ---------------------------------------------------------------------------
# 九、特权账号与运维安全
# ---------------------------------------------------------------------------
if area_selected 9; then
section "9. 特权账号与运维安全"

# 9.1 特权账号识别
chk_9_1() {
    _z=$(awk -F: '$3==0 {printf "%s ", $1}' "$PASSWD" 2>/dev/null)
    _grp=$(awk -F: '$1=="sudo"||$1=="wheel" {printf "%s:[%s] ", $1, $4}' "$GROUP" 2>/dev/null)
    _susers=$(grep -hE '^[^#].*ALL[[:space:]]*=' "$E/sudoers" "$E"/sudoers.d/* 2>/dev/null \
                | awk '{print $1}' | sort -u | tr '\n' ' ')
    add_row "9.1" "特权账号识别" "高" MANUAL \
        "UID=0：${_z:-无}；特权组：${_grp:-无}；sudoers 授权主体：${_susers:-无}。需人工核对特权账号清单是否完整、是否与《特权账号台账》一致（含数据库、中间件、带外管理账号）"
}

# 9.2 特权账号最小权限
chk_9_2() {
    _files="$E/sudoers"
    for _f in "$E"/sudoers.d/*; do
        [ -r "$_f" ] && _files="$_files $_f"
    done
    _all=$(grep -hE '^[^#]*ALL[[:space:]]*=[[:space:]]*\([[:space:]]*ALL' $_files 2>/dev/null)
    _full=$(printf '%s\n' "$_all" | grep -E '\)[[:space:]]*(NOPASSWD:[[:space:]]*)?ALL([[:space:],]|$)' 2>/dev/null)
    _nopw=$(printf '%s\n' "$_full" | grep -E 'NOPASSWD:[[:space:]]*ALL([[:space:]]|$)' 2>/dev/null)
    _n=0
    [ -n "$_full" ] && _n=$(printf '%s\n' "$_full" | grep -c .)
    if [ -n "$_nopw" ]; then
        add_row "9.2" "特权账号最小权限" "高" FAIL \
            "存在 NOPASSWD 特权授权，$(printf '%s' "$_nopw" | head -1 | cut -c1-180)；应取消免密 sudo 并按角色限定命令"
    elif [ "${_n:-0}" -gt 0 ]; then
        add_row "9.2" "特权账号最小权限" "高" PART "存在 ${_n} 条 ALL=(ALL) 全权限授权；建议按运维角色拆分 sudo 命令白名单，落实最小权限"
    else
        add_row "9.2" "特权账号最小权限" "高" OK "sudoers 中未发现全权限/免密授权，特权操作已按命令粒度限制"
    fi
}

# 9.3 特权账号操作审计
chk_9_3() {
    _r=$(audit_rules | grep -cE 'sudo|/bin/su|/usr/bin/su')
    _log=""
    [ -r "$V/log/secure" ] && _log="secure"
    [ -r "$V/log/auth.log" ] && _log="auth.log"
    if [ "${_r:-0}" -gt 0 ] && [ -n "$_log" ]; then
        add_row "9.3" "特权账号操作审计" "高" OK "审计规则覆盖 sudo/su（${_r} 条），且认证日志 /var/log/${_log} 存在"
    elif [ -n "$_log" ]; then
        add_row "9.3" "特权账号操作审计" "高" PART "存在认证日志 /var/log/${_log}，但审计规则未专门覆盖 sudo/su 提权行为，建议补充 execve + auid 规则"
    else
        add_row "9.3" "特权账号操作审计" "高" FAIL "未发现 sudo/su 审计规则及认证日志，特权账号操作无法追溯"
    fi
}

# 9.4 共享特权账号清理
chk_9_4() {
    if [ ! -e "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "9.4" "共享特权账号清理" "高" NA "未安装 OpenSSH 服务端，无远程 root 登录策略可检查"
        return
    fi
    if [ ! -r "$SSHD" ] && ! ls "$E"/ssh/sshd_config.d/*.conf >/dev/null 2>&1; then
        add_row "9.4" "共享特权账号清理" "高" NOPERM "sshd_config 不可读，无法判定 root 远程登录策略"
        return
    fi
    _prl=$(sshd_get PermitRootLogin)
    _prll=$(printf '%s' "$_prl" | tr 'A-Z' 'a-z')
    _shared=""
    for _u in admin administrator operator sa dba oracle; do
        _sh=$(awk -F: -v u="$_u" '$1==u {print $7}' "$PASSWD" 2>/dev/null)
        [ -z "$_sh" ] && continue
        is_login_shell "$_sh" || continue
        _shared="$_shared $_u"
    done
    case "$_prll" in
        no)
            if [ -z "$_shared" ]; then
                add_row "9.4" "共享特权账号清理" "高" OK "PermitRootLogin=no，且未发现 admin/operator 等典型共享特权账号"
            else
                add_row "9.4" "共享特权账号清理" "高" PART \
                    "已禁止 root 远程登录，但存在通用命名特权账号：${_shared}；需确认是否由多人共用"
            fi
            ;;
        prohibit-password|without-password|forced-commands-only)
            add_row "9.4" "共享特权账号清理" "高" PART \
                "PermitRootLogin=${_prl}，root 仍可通过密钥远程登录，存在账号共享风险${_shared:+；另存在通用命名特权账号：${_shared}}"
            ;;
        *)
            add_row "9.4" "共享特权账号清理" "高" FAIL \
                "root 可远程登录（PermitRootLogin=${_prl:-默认}），存在多人共用 root 的风险；应急共享账号：${_shared:-无}"
            ;;
    esac
}

# 9.5 运维账号生命周期管理
chk_9_5() {
    if [ "$CAN_SHADOW" != 1 ]; then
        add_row "9.5" "运维账号生命周期管理" "中" NOPERM "/etc/shadow 不可读，无法检查账号有效期"
        return
    fi
    _noexp=""
    _cnt=0
    for _u in $(human_users); do
        shadow_has "$_u" || continue
        _m=$(shadow_field "$_u" 5)
        _e=$(shadow_field "$_u" 8)
        case "$_m" in ""|99999|-1)
            if [ -z "$_e" ] || [ "$_e" = "" ]; then
                _noexp="$_noexp $_u"; _cnt=$((_cnt + 1))
            fi ;;
        esac
    done
    if [ "$_cnt" -eq 0 ]; then
        add_row "9.5" "运维账号生命周期管理" "中" OK "可登录账户均设置了口令有效期或账号过期时间，具备生命周期约束"
    else
        add_row "9.5" "运维账号生命周期管理" "中" PART \
            "${_cnt} 个账户既无口令最长使用期限也无账号过期时间：${_noexp}；建议设置有效期并与人员在职状态联动"
    fi
}

chk_9_1; chk_9_2; chk_9_3; chk_9_4; chk_9_5
fi

# 每项整改的恢复级别采用保守口径：A=精确保存状态后可逐项回退；
# B=需同版本克隆/系统镜像验证；C=需业务、集中平台或管理证据。
# 分类表示推荐的验证/恢复方法，不表示可以直接在生产主机变更。
recovery_class() {
    case "$1" in
        1.3|1.4|1.5|2.8|6.5|6.7)
            printf '%s' 'A｜配置/运行值备份后可精确回退' ;;
        2.1|2.4|3.5|3.6|3.7|4.8|4.9|4.11|5.1|5.2|5.3|5.4|5.5|7.4|7.5|8.2|8.4|8.5|8.6|9.1|9.3|9.5)
            printf '%s' 'C｜业务/平台/管理证据验证' ;;
        1.1|1.2|1.6|1.7|1.8|1.9|1.10|1.11|1.12|1.13|1.14|1.15|1.16|2.2|2.3|2.5|2.6|2.7|2.9|2.10|2.11|2.12|3.1|3.2|3.3|3.4|3.8|3.9|3.10|4.1|4.2|4.3|4.4|4.5|4.6|4.7|4.10|6.1|6.2|6.3|6.4|6.6|6.8|6.9|6.10|6.11|7.1|7.2|7.3|8.1|8.3|9.2|9.4)
            printf '%s' 'B｜同版本克隆/系统镜像验证' ;;
        *) return 1 ;;
    esac
}

recovery_guidance() {
    case "$1" in
        A*) printf '%s' '验证前导出该项相关配置、权限/ACL及运行态原值；只做单项变更，复测后立即恢复并再次核对原值。若需重启服务、影响登录/网络或无法完整保存状态，升级为 B 类。' ;;
        B*) printf '%s' '先在同版本隔离克隆/系统镜像上验证，并确认快照可恢复；涵盖账号/数据/包/服务/引导或内核状态。当前工作台不执行这些变更。' ;;
        C*) printf '%s' '在业务测试环境或对应集中平台验证，留存覆盖范围、测试事件/工单及复核证据；若同时改主机配置，再按其影响评估为 A 或 B。' ;;
        *) return 1 ;;
    esac
}

# 每项整改卡：主机侧处理方向 + 可选替代方向。具体变更仍按变更审批执行。
remediation_card() {
    case "$1" in
        1.1) printf '%s\n' '主机路径：核对重复 UID 的身份归属、文件属主和 ACL，先为非特权账户分配唯一 UID，再按清单迁移属主；不要直接对 root 改 UID。替代路径：通过统一身份源/目录服务集中分配唯一标识。' ;;
        1.2) printf '%s\n' '主机路径：确认 PAM 栈顺序与发行版管理方式后配置长度、字符类别及失败策略，并用测试账户验证。替代路径：由 AD/LDAP/IdP 集中执行口令策略，保留主机侧 PAM 接入证据。' ;;
        1.3) printf '%s\n' '主机路径：分别评估新建账户默认值（login.defs/useradd）和现有账户逐户期限（chage）；设置 90 天属于本脚本策略阈值，不是 GB/T 22239-2019 的统一数值。root 可按正式审批登记例外、责任人、补偿措施和复核期限；新用户需纳入默认策略并逐户抽查。替代路径：集中身份平台策略。' ;;
        1.4) printf '%s\n' '主机路径：按组织口令策略设置 PASS_MIN_DAYS/chage 最短间隔，避免与应急重置流程冲突。替代路径：由目录服务统一控制并留存策略截图/配置导出。' ;;
        1.5) printf '%s\n' '主机路径：设置 PASS_WARN_AGE 与逐户口令到期提醒，核验本地账户和集中账户范围。替代路径：身份平台/工单平台到期通知，提供投递及处置记录。' ;;
        1.6) printf '%s\n' '主机路径：根据 PAM 实现启用 pam_pwhistory 或发行版等效模块，确认 root 是否受控、旧密码库权限与 PAM 顺序。替代路径：集中身份源密码历史策略。' ;;
        1.7) printf '%s\n' '主机路径：先确认空口令账户用途；立即设置强口令或锁定登录，再核验 SSH/PAM 是否允许空口令。替代路径：集中身份认证禁用空口令，主机账户同步清理。' ;;
        1.8) printf '%s\n' '主机路径：通过受控重置流程强制命中账户更改口令，避免在报告/工单记录明文口令；检查哈希算法兼容及 MFA。替代路径：集中弱口令检测与密码重置服务，留存扫描范围和完成状态。' ;;
        1.9) printf '%s\n' '主机路径：除 root 外的 UID 0 账户逐个核实进程/文件属主依赖，先迁移属主并改为普通 UID 或停用，再复核 sudo 授权。替代路径：使用受控特权访问管理（PAM/PIM）而非额外 UID 0 账号。' ;;
        1.10) printf '%s\n' '主机路径：依据发行版配置 pam_faillock 等等效模块，设定失败阈值、解锁窗口及 root 策略并先做控制台测试，避免锁死运维。替代路径：IdP/堡垒机登录防爆破策略，同时保留本地应急账户控制。' ;;
        1.11) printf '%s\n' '主机路径：配置 TMOUT 和 SSH ClientAlive 参数前确认长任务、跳板机及会话复用影响。替代路径：堡垒机/终端管理平台统一空闲超时。验证正常运维任务不被意外中断。' ;;
        1.12) printf '%s\n' '主机路径：确认管理通道均使用 SSH/TLS 等批准协议，禁用明文管理协议并检查证书/主机密钥。替代路径：通过堡垒机或 VPN 加密隧道统一接入。' ;;
        1.13) printf '%s\n' '主机路径：核对业务依赖后停止并卸载 Telnet/rsh/FTP 等明文服务及客户端，防火墙同步封禁端口。替代路径：无法立即卸载时限源地址、隔离网段并设置退役期限。' ;;
        1.14) printf '%s\n' '主机路径：为远程管理接入 PAM MFA（TOTP/FIDO2/证书等），先保留可用应急通道并测试失效恢复。替代路径：堡垒机/IdP 强制 MFA，证明覆盖所有管理入口。' ;;
        1.15) printf '%s\n' '主机路径：以 sshd -T/发行版支持清单确认协商结果后禁用已批准清单外算法，保留新会话验证后再关闭旧会话。替代路径：由网关/堡垒机终止 SSH 并统一算法策略。' ;;
        1.16) printf '%s\n' '主机路径：确认普通管理员 sudo 与控制台应急流程可用后限制 PermitRootLogin，验证密钥及配置片段的最终生效值。替代路径：堡垒机进行实名 root 代理并强制命令审计；root 远程禁用是补充加固策略，需登记例外时限。' ;;
        2.1) printf '%s\n' '主机路径：将账户、UID、组、sudo 与岗位授权矩阵逐项比对，按最小权限调整。替代路径：目录服务/RBAC/IAM 集中授权；需提交审批单及定期复核记录。' ;;
        2.2) printf '%s\n' '主机路径：识别发行版默认账户和服务依赖，先锁定/改 shell/改凭据，再按业务确认卸载或删除。替代路径：镜像基线或配置管理确保新装系统不保留默认可登录账户。' ;;
        2.3) printf '%s\n' '主机路径：把账户与人员在职、责任人、登录/进程、文件属主及业务依赖核对；优先停用并观察，再经审批删除。删除前备份账户数据库，默认保留 home/数据，不直接 userdel -r。替代路径：集中 IAM 自动离职停权并保留复核和数据移交记录。' ;;
        2.4) printf '%s\n' '主机路径：将系统管理员、安全管理员、审计员映射到不同实名人员和独立账户，核查 sudo/组权限交叉。替代路径：堡垒机/PAM 与职责分离审批；提供角色矩阵、授权审批、定期复核证据。' ;;
        2.5) printf '%s\n' '主机路径：逐条审查 sudoers（visudo -c），移除 NOPASSWD/ALL 过宽授权并按命令、主机、身份拆分。替代路径：集中特权访问管理/命令代理，保留会话录像与审批链。' ;;
        2.6) printf '%s\n' '主机路径：按发行版 PAM 配置限制 su 到受控管理组，验证 root/应急账户不会被误锁。替代路径：通过 sudo/堡垒机替代 su，并审计提权行为。' ;;
        2.7) printf '%s\n' '主机路径：先识别可写文件是否为业务生成/共享文件，确认 ACL、属主和服务依赖后按最小权限修正；不对整个 /etc 批量 chmod。替代路径：配置管理持续检测漂移并提供例外台账。' ;;
        2.8) printf '%s\n' '主机路径：核查 login.defs、profile、shell 初始化及服务账户 umask 继承，按业务设置并用新会话验证。替代路径：配置管理/容器运行时统一设置默认 umask。' ;;
        2.9) printf '%s\n' '主机路径：核实 home 属主、ACL、挂载和应用共享需求后逐目录收紧权限；先检查服务是否依赖共享读写。替代路径：集中目录/网络文件系统 ACL 与身份组策略。' ;;
        2.10) printf '%s\n' '主机路径：按发行版基线分别校正 passwd/shadow/sudoers/sshd/audit 等关键文件属主与权限，变更前备份并验证服务配置。替代路径：AIDE/配置管理持续检测权限漂移并告警。' ;;
        2.11) printf '%s\n' '主机路径：确认 SELinux/AppArmor 的有效模式、策略加载和拒绝日志，先在测试环境启用/修正规则再 enforcing。替代路径：由容器/主机安全平台提供等效强制隔离时，提交覆盖范围和策略有效性证据。' ;;
        2.12) printf '%s\n' '主机路径：选择并启用与发行版兼容的 SELinux 或 AppArmor，禁止只安装不加载策略；处理冲突规则并验证业务。替代路径：经风险评估的其他强制访问控制机制，须证明策略覆盖与审计。' ;;
        3.1) printf '%s\n' '主机路径：启用 auditd 并按安全策略加载规则，检查队列、磁盘空间和丢弃计数。替代路径：经批准的主机审计代理/集中平台，证明本机关键事件完整采集。' ;;
        3.2) printf '%s\n' '主机路径：按发行版启用 auditd、设置开机自启及故障策略，验证重启后规则加载。替代路径：受管审计代理；须证明代理覆盖该资产且离线缓存可用。' ;;
        3.3) printf '%s\n' '主机路径：配置 rsyslog/syslog-ng 本地接收、轮转和远程 TLS 转发，验证队列/断链缓冲。替代路径：统一日志代理替代系统 syslog，但须确保应用与审计日志均被采集。' ;;
        3.4) printf '%s\n' '主机路径：按架构添加 auid/uid execve 审计规则，兼顾 32/64 位并验证非特权账户事件。替代路径：EDR/堡垒机命令审计须覆盖所有用户和本地/远程入口。' ;;
        3.5) printf '%s\n' '主机路径：为关键规则设置统一 key，按身份、时间、主机、动作关联并测试检索。替代路径：集中 SIEM 规范化字段/标签并保存规则映射。' ;;
        3.6) printf '%s\n' '主机路径：检查日志时间、主机标识、用户、进程、对象、结果等字段及 NTP 同步。替代路径：日志平台在采集端补齐字段，提交样例事件和解析验证结果。' ;;
        3.7) printf '%s\n' '主机路径：根据法定/组织留存期限核算容量，配置轮转、归档、备份和满盘告警并演练恢复。替代路径：集中日志/对象存储按保留策略归档，提供生命周期和恢复演练证据。' ;;
        3.8) printf '%s\n' '主机路径：限制日志目录/文件权限，启用完整性保护并阻止普通管理员篡改。替代路径：远程只追加存储/WORM/SIEM，验证传输完整性、访问审计和防删能力。' ;;
        3.9) printf '%s\n' '主机路径：评估 auditd immutable（-e 2）适用性，在变更窗口加载并确认需要重启才能修改规则的运维流程。替代路径：集中策略锁定/双人审批及不可篡改审计。' ;;
        3.10) printf '%s\n' '主机路径：按威胁模型覆盖账户/组/sudoers/PAM/关键文件变更和删除系统调用，验证事件触发、key 与日志留存。替代路径：FIM/EDR/SIEM 对同类事件集中采集，提交测试事件证据。' ;;
        4.1) printf '%s\n' '主机路径：根据服务器角色清单卸载不必要桌面、编译器及服务，逐项验证依赖。替代路径：重建经批准的最小化标准镜像，避免在线卸载影响生产。' ;;
        4.2) printf '%s\n' '主机路径：将监听服务与业务/资产清单比对，先停用非必要项并观察，再禁止自启和卸载。替代路径：网络隔离/防火墙临时封禁并设置责任人与移除期限。' ;;
        4.3) printf '%s\n' '主机路径：检查 NFS/Samba/FTP 等共享的用途、客户端和挂载依赖后关闭默认共享或限权。替代路径：专用文件服务及网络分区控制，保留授权清单与访问日志。' ;;
        4.4) printf '%s\n' '主机路径：将开放端口映射到进程、容器和业务后逐个停用或改监听地址/防火墙；保留管理回连通道。替代路径：网络 ACL/安全组限制来源与目的，提供策略命中证据。' ;;
        4.5) printf '%s\n' '主机路径：配置 AllowUsers/AllowGroups、ListenAddress 或防火墙来源白名单；先验证当前管理源地址，避免锁死 SSH。替代路径：堡垒机/VPN 固定出口统一限制并记录审批。' ;;
        4.6) printf '%s\n' '主机路径：确认 nftables/firewalld/iptables 唯一权威管理者，建立默认拒绝及必要放行，保存回滚规则并做带外验证。替代路径：云安全组/网络防火墙集中策略，提交入站默认策略与测试结果。' ;;
        4.7) printf '%s\n' '主机路径：核对资产版本、漏洞公告、暴露面与补丁依赖，测试后分批修补或采取厂商缓解措施。替代路径：虚拟补丁/隔离/访问限制，登记风险接受期限并持续跟踪。' ;;
        4.8) printf '%s\n' '主机路径：部署兼容的 HIDS/EDR/审计探针，验证策略启用、心跳、事件上报和资源占用。替代路径：网络 IDS/NDR 与集中 EDR 联动须证明本主机受覆盖。' ;;
        4.9) printf '%s\n' '主机路径：配置安全告警接收人、阈值、抑制及升级路径，执行模拟事件验证送达。替代路径：SIEM/SOC 工单告警，提供事件到工单闭环样例和 SLA。' ;;
        4.10) printf '%s\n' '主机路径：按管理网段配置 SSH 用户/来源限制与防火墙白名单，并保留受控应急入口。替代路径：堡垒机强制接入并在网络层拒绝直连。' ;;
        4.11) printf '%s\n' '主机路径：在实际应用入口实施服务端白名单/格式/范围校验，测试异常、边界值与绕过用例。替代路径：API 网关/WAF 校验只能作为补充，仍需应用端校验及测试报告。' ;;
        5.1) printf '%s\n' '主机路径：按业务与性能评估部署经批准的防恶意代码产品，确认实时防护/扫描策略及隔离流程。替代路径：EDR/云端检测加隔离控制，须证明对该操作系统与文件路径的覆盖。' ;;
        5.2) printf '%s\n' '主机路径：配置病毒库自动更新、失败重试和过期告警，验证离线环境更新介质签名。替代路径：集中管理平台分发更新，提交版本与成功率报表。' ;;
        5.3) printf '%s\n' '主机路径：启用实时监控、恶意样本隔离和告警处置，使用厂商测试文件/安全演练验证，不投放真实恶意代码。替代路径：EDR/Sandbox 联动，提供模拟事件闭环。' ;;
        5.4) printf '%s\n' '主机路径：核实 TPM/IMA/安全启动的硬件、引导链、度量策略和远程证明验证端，检查告警闭环。替代路径：可信云/平台证明服务须覆盖主机并留存测量结果。' ;;
        5.5) printf '%s\n' '主机路径：建立关键文件基线、签名/哈希、定期扫描和告警响应，并保护基线数据库。替代路径：EDR/FIM/SIEM 集中完整性监测，提供变更模拟证据。' ;;
        6.1) printf '%s\n' '主机路径：逐个参数评估路由/容器/集群角色后通过 sysctl 持久配置；先运行时验证，再安排重启验证。替代路径：配置管理/容器平台下发，登记业务例外与补偿措施。' ;;
        6.2) printf '%s\n' '主机路径：核对分区用途、启动依赖和容器挂载后设置 nodev/nosuid/noexec 等适用选项，先测试启动及业务。替代路径：存储/容器策略限制执行与设备访问，附挂载清单。' ;;
        6.3) printf '%s\n' '主机路径：对 SUID/SGID 清单核实包归属与业务用途，先按包管理器卸载不必要组件或去除位；严禁批量清零。替代路径：FIM/EDR 监控新增特权位并告警。' ;;
        6.4) printf '%s\n' '主机路径：先确认是否为路由器、容器宿主或转发节点；非路由角色关闭转发，必要角色以防火墙/路由 ACL 限定。替代路径：网络隔离与上游 ACL 并行控制。' ;;
        6.5) printf '%s\n' '主机路径：按发行版 sysctl 设置 tcp_syncookies 并验证运行态和持久配置。替代路径：上游抗 DDoS/负载均衡缓解，同时评估主机 SYN 队列和告警。' ;;
        6.6) printf '%s\n' '主机路径：结合故障诊断需求配置 core_pattern、suid_dumpable 和 limits，限制敏感转储权限与保留周期。替代路径：受控崩溃转储平台加密收集并限制访问。' ;;
        6.7) printf '%s\n' '主机路径：启用 kernel.randomize_va_space 并验证运行态；确认应用兼容与启动脚本无覆盖。替代路径：在容器/运行时策略强化并提供进程级验证。' ;;
        6.8) printf '%s\n' '主机路径：按内核支持设置 Yama ptrace_scope，验证调试、监控和故障工具不受业务影响。替代路径：SELinux/AppArmor 或容器隔离限制 ptrace，并以测试证明覆盖。' ;;
        6.9) printf '%s\n' '主机路径：在带外控制台可用、密钥安全托管且升级流程验证后设置 GRUB 管理密码，确认自动化启动不受阻。替代路径：机房/云控制台访问控制与启动链加固共同实施。' ;;
        6.10) printf '%s\n' '主机路径：按业务需要配置 USB 存储模块禁用/设备授权规则，保留键盘等必要 USB 功能并验证恢复介质。替代路径：端点管控/DLP 设备白名单和审计。' ;;
        6.11) printf '%s\n' '主机路径：核对 Secure Boot、GRUB 配置权限、启动项和恢复密钥后加固引导链，确认升级/救援流程。替代路径：云平台可信启动/虚拟固件策略，提供证明记录。' ;;
        7.1) printf '%s\n' '主机路径：按风险和业务窗口测试安全更新，优先处理已利用/暴露漏洞，保存仓库、包版本及重启状态。替代路径：不可立即更新时隔离/虚拟补丁并设限期风险接受。' ;;
        7.2) printf '%s\n' '主机路径：启用受信仓库签名校验、固定密钥来源并拒绝未签名包，核验软件来源和校验结果。替代路径：内部制品库签名/审批与软件物料清单。' ;;
        7.3) printf '%s\n' '主机路径：依据包归属与服务依赖逐项卸载，先在同版本测试机验证，不手工删除包文件。替代路径：重建最小化镜像并迁移服务。' ;;
        7.4) printf '%s\n' '主机路径：核对发行版厂商生命周期公告、订阅支持与延长支持范围，制定升级迁移计划。替代路径：隔离旧系统、限制访问并实施补偿控制，同时设明确退役期限。' ;;
        7.5) printf '%s\n' '主机路径：核对高风险组件版本、业务依赖和厂商公告，升级/卸载或限制服务暴露。替代路径：虚拟补丁、网络隔离和运行时检测，记录剩余风险与复查日期。' ;;
        8.1) printf '%s\n' '主机路径：识别 swap、临时目录、转储和退役介质的数据残留，按数据级别加密、清除或安全覆盖。替代路径：使用加密交换/托管存储及介质销毁证明。' ;;
        8.2) printf '%s\n' '主机路径：对重要业务数据建立校验和/签名、版本控制、权限分离及异常告警，并验证恢复后完整性。替代路径：数据库/对象存储原生完整性与不可变备份。' ;;
        8.3) printf '%s\n' '主机路径：按数据分类识别静态、传输、备份副本并配置批准的加密、密钥托管和最小授权。替代路径：存储/数据库/网关加密服务，提交密钥生命周期与覆盖范围证据。' ;;
        8.4) printf '%s\n' '主机路径：识别关键组件单点，按架构实现主备/集群、健康检查和自动/人工切换演练。替代路径：云可用区/托管 HA 服务，提交 SLA、故障切换演练与恢复时间证据。' ;;
        8.5) printf '%s\n' '主机路径：定义备份范围、频率、保留、加密、隔离和恢复目标，执行抽样恢复而非只看任务成功。替代路径：集中备份平台不可变副本及定期恢复演练报告。' ;;
        8.6) printf '%s\n' '主机路径：将备份复制到异地/异域并限制同账号删除，验证链路加密、保留策略和灾难恢复切换。替代路径：云跨区域备份与独立密钥/账号，提供恢复演练证据。' ;;
        9.1) printf '%s\n' '主机路径：根据账户数据库、sudoers、特权组、计划任务和服务配置生成特权账号清单并由责任人确认。替代路径：PAM/PIM/IAM 自动发现，核验扫描范围和漏报处理。' ;;
        9.2) printf '%s\n' '主机路径：逐个特权账号核对命令授权、有效期、来源限制和应急权限，移除无业务依据的广泛特权。替代路径：JIT 临时授权/堡垒机命令控制与审批。' ;;
        9.3) printf '%s\n' '主机路径：开启 sudo/SSH/审计事件采集，确保实名主体、命令、时间和结果可关联并防篡改。替代路径：堡垒机录像与 SIEM 集中留存；用一次受控提权验证端到端链路。' ;;
        9.4) printf '%s\n' '主机路径：将共享特权账号迁移为实名个人账号或受控密码保险箱借用，轮换凭据并保留紧急账号双人审批。替代路径：PAM 代理账号注入及会话录像，逐用户可追溯。' ;;
        9.5) printf '%s\n' '主机路径：为运维账户绑定责任人、用途、到期日、复核周期和离职停权流程；新账户创建时套用默认期限并对例外逐户审批。替代路径：IAM/工单自动开通、到期回收与复核报表。' ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# 十、生成 Markdown 报告
# ---------------------------------------------------------------------------
_auto=$((n_ok + n_part + n_fail))
_coverage=0
[ "$n_total" -gt 0 ] && _coverage=$((_auto * 100 / n_total))
_hf=0
[ -s "$HIGH" ] && _hf=$(grep -c . "$HIGH" 2>/dev/null)
_hf=${_hf:-0}
GENERATED_AT=$(date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null)
[ -z "$GENERATED_AT" ] && GENERATED_AT="未知"
_system_name_md=$(md_cell "$SYSTEM_NAME")
_asset_id_md=$(md_cell "$ASSET_ID")
_department_md=$(md_cell "$DEPARTMENT")
_operator_md=$(md_cell "$OPERATOR")
_reviewer_md=$(md_cell "$REVIEWER")
_report_id_md=$(md_cell "$REPORT_ID")
_purpose_md=$(md_cell "$PURPOSE")
_areas_md=$(md_cell "$(area_names)")
_root_display="/"
[ -n "$ROOT" ] && _root_display=$(md_cell "$ROOT")
_mode="在线本机"
[ -n "$ROOT" ] && _mode="离线根目录"

if [ "$_hf" -gt 0 ]; then
    _concl="❌ 主机侧自动检查发现 ${_hf} 项高风险不符合；仍需完成其他不符合项及人工/不可检测项核验"
elif [ "$n_fail" -gt 0 ]; then
    _concl="⚠️ 主机侧自动检查发现 ${n_fail} 项不符合；需整改并完成人工/不可检测项核验"
elif [ "$n_part" -gt 0 ] || [ "$n_manual" -gt 0 ] || [ "$n_noperm" -gt 0 ]; then
    _concl="⚠️ 尚不能判断整体符合：部分合规 ${n_part} 项、待人工确认 ${n_manual} 项、无法检测 ${n_noperm} 项；需逐项核验"
else
    _concl="⚠️ 本次范围内未发现自动判定不符合项；本结果仅反映主机侧检查，不构成整体等保符合结论"
fi
if [ "$AREAS" != "1,2,3,4,5,6,7,8,9" ]; then
    _concl="$_concl；本报告仅覆盖已选择领域：$(area_names)"
fi
if [ "$LEVEL" != 3 ]; then
    _concl="⚠️ 第${LEVEL}级差距初筛；当前判定仍按第三级主机口径，未完成第${LEVEL}级逐项映射，不能据此判定本级符合性"
fi

{
    printf '# Linux 主机安全检查报告\n\n'
    printf '> **报告编号：** %s　|　**版本：** 1.0　|　**报告状态：** 检查结果报告\n' "$_report_id_md"
    printf '> **资料属性：** 报告包含主机标识、地址和安全配置，建议按组织制度控制分发与保存。\n\n'

    printf '## 1. 报告控制信息\n\n'
    printf '| 字段 | 内容 | 字段 | 内容 |\n| --- | --- | --- | --- |\n'
    printf '| 系统/业务名称 | %s | 资产编号 | %s |\n' "$_system_name_md" "$_asset_id_md"
    printf '| 责任部门 | %s | 检查目的/范围 | %s |\n' "$_department_md" "$_purpose_md"
    printf '| 检测人员 | %s | 复核人员 | %s |\n' "$_operator_md" "$_reviewer_md"
    printf '| 检查领域 | %s | 检查模式 | %s |\n' "$_areas_md" "$_mode"
    printf '| 拟参考等保级别 | 第%s级（用户提供，需按定级备案确认） | 检查项口径 | %s |\n' "$LEVEL" "$( [ "$LEVEL" = 3 ] && echo '第三级主机检查映射' || echo '第三级参考差距初筛，待级别映射' )"
    printf '| 必填信息缺失项 | %s 项 | 审批状态 | 待复核/签署 |\n' "$_meta_missing"
    printf '| 目标根目录 | %s | 检测开始时间 | %s |\n' "$_root_display" "$NOW"
    printf '| 报告生成时间 | %s | 脚本版本 | compliance_check.sh v%s |\n' "$GENERATED_AT" "$VERSION"
    printf '| 检测主机 | %s | 输出文件 | %s |\n' "$(md_cell "$HOST")" "$(md_cell "${REPORT##*/}")"
    printf '\n'
    if [ "$_meta_missing" -gt 0 ]; then
        printf '> **提交前需补全报告信息：** 系统/业务名称、资产编号、责任部门、检测人员、复核人员中有 %s 项未提供；请补录后复核签署。\n\n' "$_meta_missing"
    fi

    printf '## 2. 结论摘要\n\n'
    printf '**结论：%s。**\n\n' "$_concl"
    if [ "$LEVEL" != 3 ]; then
    printf '> **级别适用性提示：** 本次脚本的 81 项判定与条款映射仍按第三级主机检查口径。选择第%s级仅记录拟参考等级；在完成该级逐项适用性和条款映射复核前，下表统计不得解释为第%s级合规结论。\n\n' "$LEVEL" "$LEVEL"
    fi
    printf '| 指标 | 数量/比例 |\n| --- | ---: |\n'
    printf '| 本次范围内检查项 | %s |\n' "$n_total"
    printf '| 主机侧通过 | %s |\n' "$n_ok"
    printf '| 部分符合/需核验 | %s |\n' "$n_part"
    printf '| 主机侧发现不符合 | %s |\n' "$n_fail"
    printf '| 待人工确认 | %s |\n' "$n_manual"
    printf '| 不适用 | %s |\n' "$n_na"
    printf '| 无法检测 | %s |\n' "$n_noperm"
    printf '| 自动判定覆盖率（通过/部分/不符合 ÷ 本次检查项） | %s%% |\n' "$_coverage"
    printf '| 高风险不符合项 | %s |\n' "$_hf"
    printf '\n> 覆盖率仅描述本次所选检查项中可由主机脚本自动判定的比例，不是合规率或测评分数。人工确认、无法检测及不适用项均不能据此视为通过。\n\n'

    printf '## 3. 高风险问题\n\n'
    if [ -s "$HIGH" ]; then
        printf '| 问题编号 | 检查项 | 风险等级 | 判定 | 检测发现/处置提示 |\n| --- | --- | :---: | :---: | --- |\n'
        cat "$HIGH"
    else
        printf '本次范围内未发现由脚本自动判定的高风险不符合项。该结果不覆盖待人工确认或无法检测项目。\n'
    fi
    printf '\n'

    printf '## 4. 整改跟踪台账\n\n'
    if [ -s "$FINDINGS" ]; then
        printf '| 问题编号 | 检查项 | 风险等级 | 判定 | 检测发现/建议 | 整改责任人 | 计划完成日期 | 整改结果及复核证据 |\n| --- | --- | :---: | :---: | --- | --- | --- | --- |\n'
        cat "$FINDINGS"
    else
        printf '本次未生成自动判定为“部分符合”或“不符合”的整改记录。\n'
    fi
    printf '\n'

    printf '## 5. 待核验事项与证据清单\n\n'
    if [ -s "$FOLLOWUP" ]; then
        printf '| 编号 | 检查项 | 风险等级 | 状态 | 需补充核验的事实/证据 |\n| --- | --- | :---: | :---: | --- |\n'
        cat "$FOLLOWUP"
    else
        printf '本次范围内未生成待人工确认或无法检测项。\n'
    fi
    printf '\n'

    printf '## 6. 检测对象与环境\n\n'
    printf '| 项目 | 内容 |\n| --- | --- |\n'
    printf '| 主机名 | %s |\n' "$(md_cell "$HOST")"
    printf '| 操作系统 | %s |\n' "$(md_cell "$OS_PRETTY")"
    printf '| 发行版标识 | ID=%s，VERSION_ID=%s |\n' "$(md_cell "${OS_ID:-未知}")" "$(md_cell "${OS_VER:-未知}")"
    printf '| 内核版本 | %s |\n' "$(md_cell "$KERNEL")"
    printf '| CPU 核数 / 内存 | %s / %s |\n' "$(md_cell "$CPU_NUM")" "$(md_cell "$MEM_TOTAL")"
    printf '| 运行时长 | %s 天 |\n' "$(md_cell "$UP_DAYS")"
    printf '| 本机 IP | %s |\n' "$(md_cell "$IPS")"
    printf '| 执行身份 | %s |\n' "$( [ "$IS_ROOT" = 1 ] && echo 'UID=0（root）' || echo '非 root；部分检查可能受限' )"
    printf '| 目标系统根目录 | %s |\n' "$_root_display"
    printf '\n'
    if [ "$IS_ROOT" != 1 ]; then
        printf '> **检测权限提示：** 本次未以 root 运行，/etc/shadow、审计数据、SUID 扫描等项目可能无法完整读取。\n\n'
    fi

    printf '## 7. 检测依据与方法\n\n'
    printf '本脚本以 GB/T 22239-2019 Linux 主机相关控制点作为映射基线。该标准规定第一级至第四级的安全通用要求和安全扩展要求；安全要求须依据定级结果并结合对象技术/应用场景选择。第五级对象有特殊管理模式和安全要求，不在该标准中描述。当前脚本 81 项逐条映射口径为第三级；一级/二级仅以第三级主机检查项进行差距初筛，第四级和第五级不生成报告；任何主机脚本结果均不能替代整体等级测评。拟参考等级应依据 GB/T 22240-2020 及主管部门确认的定级结果。配套依据包括 GB/T 25058-2019、GB/T 25070-2019、GB/T 28448-2019、GB/T 28449-2018、GB/T 36627-2018；这些标准的适用性和现行状态需结合对象、行业及正式文本逐项核验，不代表本脚本逐项完成测评。\n\n'
    printf '### 7.1 等保 2.0 框架覆盖矩阵\n\n'
    printf '下表按“一个中心、三重防护”组织技术覆盖，并另列技术体系、管理体系和运营环境。这里的“覆盖”仅表示脚本可提供的主机侧线索，不代表相应控制点或体系通过。GB/T 22239-2019 的正式控制点还包括安全物理环境、安全管理制度、机构、人员、建设管理和运维管理等，须结合系统整体证据测评。\n\n'
    printf '| 框架维度 | 本脚本覆盖状态 | 应补充的系统级证据/测评范围 |\n| --- | --- | --- |\n'
    printf '| 一个中心：安全管理中心 | 部分主机线索；不验证中心平台整体 | 系统/审计/安全管理角色分离、集中管控、安全管理区域、安全传输链路、设备状态集中监测、审计集中收集分析与留存等证据 |\n'
    printf '| 三重防护：安全通信网络 | 主机网络配置与本机通信的有限线索 | 网络拓扑、链路冗余/容量、通信保护、网络设备配置、可信验证及实际链路测试 |\n'
    printf '| 三重防护：安全区域边界 | 本机防火墙、监听端口等有限线索 | 安全域划分、边界设备策略、访问控制、入侵防范、外联/无线接入控制、边界审计与流量验证 |\n'
    printf '| 三重防护：安全计算环境 | 本脚本主要覆盖对象：Linux 主机 81 项检查 | 还需核验应用、数据库、中间件、虚拟化/云平台、终端、物理环境及数据保护场景 |\n'
    printf '| 技术体系 | 仅 Linux 主机技术控制的部分自动化证据 | 网络、边界、计算环境、中心平台及适用的云/移动/物联网/工控扩展要求 |\n'
    printf '| 管理体系 | 不覆盖制度与组织有效性 | 制度、岗位职责、人员管理、建设审批、供应链、风险评估、培训、应急和审计记录 |\n'
    printf '| 运营环境/运营体系 | 仅少量主机运行时状态线索 | 机房物理环境、运维流程、变更/事件/备份演练、监控值守、外包管理及现场访谈/记录 |\n'
    printf '\n'
    printf '### 7.2 等级、保护名称与测评频率提示\n\n'
    printf '定级应依据定级指南和对象受侵害客体及侵害程度分析，不能只凭单位类型或下表示例直接定级。周期也要区分法规/管理办法要求、一般建议和行业特别规定；以主管部门要求及适用的现行法律法规、行业规范为准。\n\n'
    printf '| 等级 | 等级划分准则术语（GB 17859-1999）/常用监管称谓 | 本脚本状态 | 测评/自查周期提示（非本脚本判定项） |\n| --- | --- | --- | --- |\n'
    printf '| 一级 | 用户自主保护级 / 自主保护级 | 不提供一级逐条映射；仅可用三级主机口径做差距初筛 | 按对象适用要求及主管部门安排；不得由本表推导免测 |\n'
    printf '| 二级 | 系统审计保护级 / 指导保护级 | 不提供二级逐条映射；仅可用三级主机口径做差距初筛 | “建议每两年一次”属于常见建议口径，不是 GB/T 22239-2019 的统一强制周期；行业规定可能另有要求 |\n'
    printf '| 三级 | 安全标记保护级 / 监督保护级 | 当前 81 项逐条映射对象为第三级 Linux 主机 | 《信息安全等级保护管理办法》规定第三级至少每年开展一次等级测评和自查 |\n'
    printf '| 四级 | 结构化保护级 / 强制保护级 | 未完成四级逐条映射，脚本拒绝生成四级报告 | 《信息安全等级保护管理办法》规定第四级至少每半年开展一次等级测评和自查 |\n'
    printf '| 五级 | 访问验证保护级 / 专控保护级 | GB/T 22239-2019 未描述第五级要求；本脚本拒绝生成报告 | 依特殊安全需求及主管部门要求；不套用一至四级的自动判定口径 |\n'
    printf '\n注：定级正式结论以 GB/T 22240-2020 的等级保护对象受侵害客体及侵害程度判定为依据；以上双名称仅为不同标准/行业材料中的术语对应，不宜仅据称谓或示例行业决定等级。GB/T 22239-2019 明确规定第五级对象不在该标准描述范围内。\n\n'
    printf '\n'
    printf '“网络日志不少于六个月”是《网络安全法》对网络运营者相关网络日志的留存义务；报告应核验日志范围、责任主体、保存完整性和行业特别规定，不能简单等同于所有日志统一保留 180 天或由安全管理中心单独满足。安全管理中心的审计留存还须满足适用法律法规要求。\n\n'
    printf '标准状态与条文范围请以国家标准委正式记录和正式文本为准：[GB/T 22239-2019](https://openstd.samr.gov.cn/bzgk/std/newGbInfo?hcno=BAFB47E8874764186BDB7865E8344DAF)、[GB/T 22240-2020](https://openstd.samr.gov.cn/bzgk/std/newGbInfo?hcno=63B89FFF7CC97EBBBED8A403396F0F00)、[GB/T 28448-2019](https://openstd.samr.gov.cn/bzgk/std/newGbInfo?hcno=7E736CDF4502B6FF1258DD250AA3EC8C)。周期依据另见[《信息安全等级保护管理办法》第十四条](https://www.miit.gov.cn/jgsj/xxjsfzs/xxgk/art/2020/art_a981907528694176a61b5b52c2d19895.html)；二级两年周期列为建议参考，不视为上述条文的强制要求。\n\n'
    printf '数据与法规事项应按系统业务场景另行核验，包括《网络安全法》《数据安全法》《个人信息保护法》《网络数据安全管理条例》；可按场景参考 GB/T 43697-2024、GB/T 35273-2020。密码应用、工业控制、物联网等条件适用事项应按范围核验 GB/T 39786-2021、GB/T 40813-2021、GB/T 37980-2019、GB/T 37093-2018。\n\n'
    printf '本次采用主机侧只读检查，主要读取配置文件及 /proc、/sys 信息；不修改被测系统配置。离线检查仅能反映所提供根目录中的文件证据，不能证明运行时服务状态或外部平台状态。\n\n'

    printf '## 8. 判定口径、限制与使用说明\n\n'
    printf '| 状态 | 含义 |\n| --- | --- |\n'
    printf '| 主机侧通过 | 本脚本检查到的主机证据满足该项脚本判定条件，不等同于控制点整体通过。 |\n'
    printf '| 部分符合 | 发现部分措施或仍需确认其覆盖范围/有效性；应按整改台账处理。 |\n'
    printf '| 不符合 | 脚本发现不满足其主机侧判定条件的证据；应复核后整改。 |\n'
    printf '| 待人工确认 | 需结合管理制度、业务上下文、集中平台或现场证据判定。 |\n'
    printf '| 无法检测 | 受权限、数据源或环境限制，脚本未能取得充分证据；不得当作通过。 |\n'
    printf '| 不适用 | 本脚本依据当前可见条件判为不适用；最终适用性仍由责任方确认。 |\n\n'
    printf '本报告仅是 Linux 主机安全检查记录，不是测评机构出具的等级保护测评报告、备案材料或系统整体合规证明。它不覆盖物理环境、网络边界全貌、管理制度、业务应用、集中安全管理、密码测评及数据处理合法性等完整评价内容。配置变更、补丁安装或整改后，应重新检查并保存新报告。\n\n'

    printf '## 9. 复核与签署\n\n'
    printf '| 角色 | 姓名/意见 | 签字 | 日期 |\n| --- | --- | --- | --- |\n'
    printf '| 检测人员 | %s |  |  |\n' "$_operator_md"
    printf '| 复核人员 | %s |  |  |\n' "$_reviewer_md"
    printf '| 系统责任人确认 | %s |  |  |\n' "$_department_md"
    printf '| 审批意见 |  |  |  |\n'
    printf '\n'
    printf '> 作为正式提交材料前，请确认报告编号、资产与责任信息完整，复核整改台账及待核验事项，并按组织要求完成签字/审批。报告文件权限在支持 POSIX 权限的文件系统上设为 0600。\n\n'
    printf '%s\n\n' '---'
    printf '生成时间：%s　|　报告编号：%s　|　脚本版本：v%s\n' "$GENERATED_AT" "$_report_id_md" "$VERSION"
} > "$REPORT"

printf '\n检测完成：共 %s 项，主机侧通过 %s 项，部分合规 %s 项，不合规 %s 项，待人工确认 %s 项，不适用 %s 项，无法检测 %s 项。\n' \
    "$n_total" "$n_ok" "$n_part" "$n_fail" "$n_manual" "$n_na" "$n_noperm"
printf '报告已生成：%s\n' "$REPORT"

remediation_workbench() {
    _plan="${REPORT%.md}_remediation.md"
    umask 077
    {
        printf '# 主机安全整改工作台记录\n\n'
        printf '> 本记录是逐项整改方案选择与跟踪台账；脚本不会自动修改主机。任何变更须先核验适用性、审批、备份并安排回退。\n\n'
        printf '| 检查项编号 | 检查项 | 当前结果 | 本次选择 | 验证/恢复级别 | 责任人/日期/复核证据 |\n| --- | --- | --- | --- | --- | --- |\n'
    } > "$_plan" || { printf '错误：无法创建整改工作台记录：%s\n' "$_plan" >&2; return 1; }

    printf '\n=== 问题整改工作台 ===\n'
    printf '核准清单（当前脚本编号共 81 个；下列为本次所选范围内全部检查结果）：\n'
    awk -F'|' '$2 ~ /^[[:space:]]*[1-9][0-9]*[.][0-9]+[[:space:]]*$/ {for(i=2;i<=6;i++){gsub(/^[[:space:]]+|[[:space:]]+$/, "", $i)}; printf "  %-5s %-34s %-14s\n", $2, $3, $5}' "$BODY"
    printf '\n输入检查项编号查看多路径处置方案；输入 all 逐项浏览本次范围；输入 0 结束。\n'
    printf '每项均可选择“忽略/暂缓”；该选择不会改变原判定，原因和复查日期会保留在台账中。\n'
    while :; do
        printf '检查项编号 [0 结束]: '
        IFS= read -r _rid || _rid=0
        [ "$_rid" = 0 ] && break
        if [ "$_rid" = all ]; then
            _ids=$(awk -F'|' '$2 ~ /^[[:space:]]*[1-9][0-9]*[.][0-9]+[[:space:]]*$/ {gsub(/[[:space:]]/, "", $2); print $2}' "$BODY")
        else
            _ids=$_rid
        fi
        for _item in $_ids; do
            case "$_item" in *[!0-9.]*|.*|*.) printf '跳过无效编号：%s\n' "$_item"; continue ;; esac
            _row=$(awk -F'|' -v id="$_item" '{key=$2; gsub(/^[[:space:]]+|[[:space:]]+$/, "", key); if (key==id) {print $0; exit}}' "$BODY")
            if [ -z "$_row" ]; then printf '未找到本次范围内的检查项：%s\n' "$_item"; continue; fi
            _name=$(printf '%s\n' "$_row" | awk -F'|' '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $3); print $3}')
            _state=$(printf '%s\n' "$_row" | awk -F'|' '{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $5); print $5}')
            printf '\n--- %s %s（%s）---\n' "$_item" "$_name" "$_state"
            _card=$(remediation_card "$_item") || { printf '整改卡缺失：%s；请先补齐并核验目录覆盖。\n' "$_item"; continue; }
            _recovery=$(recovery_class "$_item") || { printf '恢复级别缺失：%s；请先补齐分类并核验目录覆盖。\n' "$_item"; continue; }
            _recovery_note=$(recovery_guidance "$_recovery") || { printf '恢复指引缺失：%s。\n' "$_item"; continue; }
            printf '%s\n' "$_card"
            printf '\n验证/恢复级别：%s\n%s\n' "$_recovery" "$_recovery_note"
            printf '\n共同控制要求：变更前复核适用范围、业务依赖、审批和备份；优先在同版本测试环境验证；以变更窗口执行；保留变更前后配置/命令输出、业务验证结果和责任人签字。失败时恢复备份并复测。需要管理制度、集中平台或现场证据的，主机检查通过不能替代该证据。\n'
            printf '选择：1 主机技术路径；2 平台/替代控制路径；3 忽略/暂缓并登记；0 返回不记录。选择: '
            IFS= read -r _choice || _choice=0
            case "$_choice" in
                1) _selected="主机技术路径"; _reason=""; _review="" ;;
                2) _selected="平台/替代控制路径"; _reason=""; _review="" ;;
                3)
                    printf '忽略/暂缓原因（可先填“待确认”）: '; IFS= read -r _reason || _reason="待确认"
                    [ -n "$_reason" ] || _reason="待确认"
                    printf '复查日期 YYYY-MM-DD（可回车记为待定）: '; IFS= read -r _review || _review=""
                    [ -n "$_review" ] || _review="待定"
                    _reason=$(md_cell "$_reason"); _review=$(md_cell "$_review")
                    _selected="忽略/暂缓（不代表通过）：$_reason；复查日期：$_review" ;;
                0) continue ;;
                *) printf '无效选择，本项未记录。\n'; continue ;;
            esac
            printf '| %s | %s | %s | %s | %s | 待填写 |\n' \
                "$_item" "$(md_cell "$_name")" "$(md_cell "$_state")" "$(md_cell "$_selected")" "$(md_cell "$_recovery")" >> "$_plan"
            {
                printf '\n## %s %s\n\n' "$_item" "$(md_cell "$_name")"
                printf '**本次检测结果：** %s　**选择的处置方向：** %s\n\n' "$(md_cell "$_state")" "$(md_cell "$_selected")"
                printf '**验证/恢复级别：** %s\n\n%s\n\n' "$(md_cell "$_recovery")" "$_recovery_note"
                printf '%s\n\n' "$_card"
                printf '**变更前适用性核验：** 对照资产角色、定级对象范围、业务依赖、厂商支持矩阵和组织制度，确认该发现真实且处置路径适用；不适用或采用替代控制时，记录依据、覆盖范围、责任人和复核期限。\n\n'
                printf '**变更控制：** 先留存变更前配置/状态，完成审批和备份；在同版本测试环境验证，生产环境安排变更窗口并准备带外回退。不得将示例建议直接批量应用到所有主机。\n\n'
                printf '**复核证据：** 变更后重新运行对应检查项，核验配置生效值、服务/业务功能和集中平台覆盖；记录主机/资产、时间、执行人、命令输出或受控截图、配置差异、异常与复核人。\n\n'
                printf '**回退要求：** 如服务异常或控制失效，按变更单恢复备份/原策略，验证业务和安全状态，记录回退原因，并重新评估风险；不能回退的变更不得在未批准条件下执行。\n\n'
            } >> "$_plan"
        done
    done
    printf '\n整改工作台记录已生成：%s\n' "$_plan"
}

if [ "$WORKFLOW" = "remediate" ] && [ -t 0 ]; then
    remediation_workbench
fi

exit 0
