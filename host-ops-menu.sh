#!/usr/bin/env bash
set -Eeuo pipefail

# Interactive fleet helper for approved packages and journald policy.
readonly FIRST_HOST=100
readonly LAST_HOST=170
readonly NETWORK_PREFIX="10.100.10"
readonly DEFAULT_PACKAGE_IDS="audit pam_quality"
readonly ALL_PACKAGE_IDS="audit pam_quality neofetch tcpdump traceroute arping cron nmap netdiscover"
readonly JOURNAL_SCRIPT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/journald-retention.sh"
readonly SSH_CONNECT_TIMEOUT=6

HOSTS=()
readonly SSH_USER=root
PACKAGE_IDS="$DEFAULT_PACKAGE_IDS"

die() { printf 'ERROR: %s\n' "$*" >&2; }
contains_host() {
    local wanted="$1" item
    for item in "${HOSTS[@]}"; do [[ "$item" == "$wanted" ]] && return 0; done
    return 1
}
host_ip() { printf '%s.%s' "$NETWORK_PREFIX" "$1"; }
ssh_opts=(-o BatchMode=yes -o "ConnectTimeout=${SSH_CONNECT_TIMEOUT}" -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR)

require_tools() {
    for tool in ssh scp; do
        command -v "$tool" >/dev/null 2>&1 || { die "Required local tool not found: $tool"; return 1; }
    done
}

target() { printf '%s@%s' "$SSH_USER" "$(host_ip "$1")"; }

ssh_run() {
    local last="$1"; shift
    ssh "${ssh_opts[@]}" "$(target "$last")" "$@"
}

summarize() {
    local action="$1" success="$2" failed="$3"
    printf '\n%s result: %s succeeded, %s failed/unreachable.\n' "$action" "$success" "$failed"
}

select_targets() {
    local choice input part octet tmpdir
    printf '\nTarget selection\n1) All addresses (%s.100–%s.170)\n2) Current ping responders\n3) Previously completed hosts (21 recorded)\n4) Enter a custom list\n0) Cancel\n' "$NETWORK_PREFIX" "$NETWORK_PREFIX"
    printf 'Select: '
    IFS= read -r choice || return 1
    HOSTS=()
    case "$choice" in
        1)
            for ((octet=FIRST_HOST; octet<=LAST_HOST; octet++)); do HOSTS+=("$octet"); done
            ;;
        2)
            command -v ping >/dev/null 2>&1 || { die "ping is required for responder discovery."; return 1; }
            tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/host-ops-ping.XXXXXX") || return 1
            for ((octet=FIRST_HOST; octet<=LAST_HOST; octet++)); do
                (ping -n -c 1 -W 1 "$(host_ip "$octet")" >/dev/null 2>&1 && : >"$tmpdir/$octet") &
            done
            wait || true
            for ((octet=FIRST_HOST; octet<=LAST_HOST; octet++)); do [[ -f "$tmpdir/$octet" ]] && HOSTS+=("$octet"); done
            rm -f -- "$tmpdir"/*
            rmdir "$tmpdir" 2>/dev/null || true
            printf 'ICMP responders: %s (hosts that block ping may still accept SSH).\n' "${#HOSTS[@]}"
            ;;
        3)
            HOSTS=(101 102 127 128 136 142 144 145 146 149 150 151 152 155 156 161 162 163 164 166 167)
            ;;
        4)
            printf 'Enter last octets or full IPs separated by spaces/commas: '
            IFS= read -r input || return 1
            input=${input//,/ }
            for part in $input; do
                if [[ "$part" =~ ^${NETWORK_PREFIX//./\\.}\.([0-9]{1,3})$ ]]; then
                    octet=${BASH_REMATCH[1]}
                elif [[ "$part" =~ ^[0-9]{1,3}$ ]]; then
                    octet=$part
                else
                    die "Invalid target: $part"
                    HOSTS=()
                    return 1
                fi
                (( 10#$octet >= FIRST_HOST && 10#$octet <= LAST_HOST )) || { die "Target outside allowed range: $part"; HOSTS=(); return 1; }
                contains_host "$((10#$octet))" || HOSTS+=("$((10#$octet))")
            done
            ;;
        0) return 1 ;;
        *) die "Invalid selection."; return 1 ;;
    esac
    ((${#HOSTS[@]} > 0)) || { printf 'No targets selected.\n'; return 1; }
    printf 'Selected %s host(s): ' "${#HOSTS[@]}"
    printf '%s ' "${HOSTS[@]}"
    printf '\n'
}

select_package_group() {
    local choice token normalized="" id
    printf '\nPackage selection (comma-separated numbers; 11 selects all)\n1) All audit and PAM packages\n2) auditd and audit libraries\n3) PAM password-quality module\n4) neofetch\n5) tcpdump\n6) traceroute\n7) arping\n8) cron\n9) nmap\n10) netdiscover\n11) All listed packages\n0) Cancel\nCurrent IDs: %s\nSelect: ' "$PACKAGE_IDS"
    IFS= read -r choice || return 1
    if [[ -z "$choice" ]]; then printf 'Keeping current package selection.\n'; return 0; fi
    [[ "$choice" != 0 ]] || return 1
    choice=${choice//,/ }
    for token in $choice; do
        case "$token" in
            1) normalized="audit pam_quality"; continue ;;
            2) id=audit ;;
            3) id=pam_quality ;;
            4) id=neofetch ;;
            5) id=tcpdump ;;
            6) id=traceroute ;;
            7) id=arping ;;
            8) id=cron ;;
            9) id=nmap ;;
            10) id=netdiscover ;;
            11) normalized="$ALL_PACKAGE_IDS"; break ;;
            *) die "Invalid package selection: $token"; return 1 ;;
        esac
        case " $normalized " in *" $id "*) ;; *) normalized="${normalized:+$normalized }$id" ;; esac
    done
    [[ -n "$normalized" ]] || { die "No packages selected."; return 1; }
    PACKAGE_IDS="$normalized"
    printf 'Selected package groups: %s\n' "$PACKAGE_IDS"
}

package_remote_script() {
    local action="$1" selected
    selected=${PACKAGE_IDS// /$'\n'}
    cat <<REMOTE
set -eu
selected_ids=$(printf '%q' "$selected")
. /etc/os-release
if command -v apt-get >/dev/null 2>&1; then manager=apt
elif command -v dnf >/dev/null 2>&1; then manager=dnf
elif command -v yum >/dev/null 2>&1; then manager=yum
elif command -v zypper >/dev/null 2>&1; then manager=zypper
elif command -v apk >/dev/null 2>&1; then manager=apk
else echo 'No supported package manager found.' >&2; exit 40
fi
case "\$manager:\${ID:-}" in
  apt:debian|apt:ubuntu|apt:linuxmint|apt:raspbian|dnf:*|yum:*|zypper:*|apk:alpine) ;;
  *) echo "Unsupported package manager/distribution: \$manager / \${PRETTY_NAME:-\${ID:-unknown}}" >&2; exit 41 ;;
esac
packages=()
needs_auditd=no
needs_arping=no
while IFS= read -r id; do
  [[ -n "\$id" ]] || continue
  case "\$id" in
    audit)
      needs_auditd=yes
      case "\$manager" in
        apt) packages+=(auditd libaudit1 libaudit-common libauparse0) ;;
        dnf|yum|zypper) packages+=(audit audit-libs) ;;
        apk) echo 'No validated Alpine mapping for audit package set.' >&2; exit 42 ;;
      esac ;;
    pam_quality)
      case "\$manager" in
        apt) packages+=(libpam-pwquality) ;;
        dnf|yum) packages+=(libpwquality) ;;
        zypper) packages+=(pam_pwquality) ;;
        apk) echo 'No validated Alpine mapping for PAM password-quality package.' >&2; exit 43 ;;
      esac ;;
    neofetch) packages+=(neofetch) ;;
    tcpdump) packages+=(tcpdump) ;;
    traceroute) packages+=(traceroute) ;;
    nmap) packages+=(nmap) ;;
    netdiscover) packages+=(netdiscover) ;;
    arping)
      needs_arping=yes
      case "\$manager" in apt) packages+=(iputils-arping) ;; *) packages+=(iputils) ;; esac ;;
    cron)
      case "\$manager" in
        apt) packages+=(cron) ;;
        dnf|yum) packages+=(cronie) ;;
        zypper) packages+=(cron) ;;
        apk) packages+=(dcron) ;;
      esac ;;
    *) echo "Unknown package catalog ID: \$id" >&2; exit 44 ;;
  esac
done <<< "\$selected_ids"
if ((\${#packages[@]} == 0)); then echo 'No mapped packages.' >&2; exit 45; fi
printf 'Resolved package list (%s):\\n' "\$manager"
printf '  %s\\n' "\${packages[@]}"
REMOTE
    if [[ "$action" == preview ]]; then
        cat <<'REMOTE'
case "$manager" in
  apt) apt-get -s install "${packages[@]}" ;;
  dnf) dnf --assumeno install "${packages[@]}" ;;
  yum) yum --assumeno install "${packages[@]}" ;;
  zypper) zypper --non-interactive install --dry-run "${packages[@]}" ;;
  apk) apk add --simulate "${packages[@]}" ;;
esac
REMOTE
    else
        cat <<'REMOTE'
case "$manager" in
  apt) DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}" ;;
  dnf) dnf install -y "${packages[@]}" ;;
  yum) yum install -y "${packages[@]}" ;;
  zypper) zypper --non-interactive refresh && zypper --non-interactive install "${packages[@]}" ;;
  apk) apk update && apk add "${packages[@]}" ;;
esac
if [[ "$needs_arping" == yes ]] && ! command -v arping >/dev/null 2>&1; then
  echo 'Install completed, but arping binary was not found; verify package contents.' >&2; exit 46
fi
if [[ "$needs_auditd" == yes ]]; then
  if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
    systemctl enable --now auditd
    systemctl is-active auditd
    systemctl is-enabled auditd
  elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; then
    rc-update add auditd default
    rc-service auditd start
    rc-service auditd status
  elif command -v service >/dev/null 2>&1; then
    if command -v chkconfig >/dev/null 2>&1; then chkconfig auditd on
    elif command -v update-rc.d >/dev/null 2>&1; then update-rc.d auditd defaults
    else echo 'No SysV enable helper found for auditd.' >&2; exit 47; fi
    service auditd start
    service auditd status
  else echo 'No supported service manager found for auditd.' >&2; exit 48
  fi
fi
printf 'Installed package verification (%s):\n' "$manager"
case "$manager" in
  apt) dpkg-query -W -f='${binary:Package}\t${Version}\n' "${packages[@]}" ;;
  dnf|yum|zypper) rpm -q "${packages[@]}" ;;
  apk) for package in "${packages[@]}"; do apk info -e "$package"; done ;;
esac
for binary in neofetch tcpdump traceroute nmap netdiscover; do
  if printf '%s\n' "$selected_ids" | grep -qx "$binary"; then
    command -v "$binary" >/dev/null 2>&1 || { echo "Expected binary missing after install: $binary" >&2; exit 49; }
  fi
done
REMOTE
    fi
}

network_check() {
    require_tools || return 1
    command -v ip >/dev/null 2>&1 || { die "iproute2 'ip' tool is required for route checks."; return 1; }
    local last ip route ping_state ssh_state success=0 failed=0
    printf '\nDeclared target network: %s.0/24; no gateway or interface is configured by this tool.\n' "$NETWORK_PREFIX"
    for last in "${HOSTS[@]}"; do
        ip=$(host_ip "$last")
        printf '\n[%s] route: ' "$ip"
        if route=$(ip -4 route get "$ip" 2>&1); then printf '%s\n' "$route"; else printf '%s\n' "$route"; fi
        if command -v ping >/dev/null 2>&1 && ping -n -c 1 -W 1 "$ip" >/dev/null 2>&1; then ping_state=responds; else ping_state=no-reply; fi
        if ssh "${ssh_opts[@]}" "${SSH_USER}@${ip}" 'true' >/dev/null 2>&1; then ssh_state=reachable; success=$((success+1)); else ssh_state=unreachable; failed=$((failed+1)); fi
        printf 'ICMP=%s SSH=%s\n' "$ping_state" "$ssh_state"
        if [[ "$ssh_state" == unreachable ]]; then
            if [[ "$route" == *"Network is unreachable"* || "$route" == *"unreachable"* ]]; then
                printf '  Self-heal assessment: cannot safely repair. The intended gateway/interface is not declared; route left unchanged.\n'
            else
                printf '  Self-heal assessment: no route repair indicated. Route exists; check host availability, SSH policy, or credentials.\n'
            fi
        fi
    done
    summarize "Network/SSH check" "$success" "$failed"
}

status_check() {
    require_tools || return 1
    local last success=0 failed=0
    for last in "${HOSTS[@]}"; do
        printf '\n===== %s =====\n' "$(host_ip "$last")"
        if ssh_run "$last" 'printf "OS: "; . /etc/os-release 2>/dev/null; printf "%s\n" "${PRETTY_NAME:-unknown}"; printf "Packages:\n"; if command -v dpkg-query >/dev/null 2>&1; then dpkg-query -W auditd libaudit1 libaudit-common libauparse0 libpam-pwquality neofetch tcpdump traceroute iputils-arping cron 2>&1 || true; elif command -v rpm >/dev/null 2>&1; then rpm -q audit audit-libs libpwquality neofetch tcpdump traceroute iputils cronie 2>&1 || true; elif command -v apk >/dev/null 2>&1; then apk info -v audit audit-libs libpwquality neofetch tcpdump traceroute iputils dcron 2>&1 || true; else echo "No package query tool found."; fi; printf "Services:\n"; if command -v systemctl >/dev/null 2>&1; then for unit in auditd systemd-journald; do printf "%s: " "$unit"; systemctl is-active "$unit" 2>&1 || true; done; printf "Audit enabled: "; systemctl is-enabled auditd 2>&1 || true; elif command -v rc-service >/dev/null 2>&1; then rc-service auditd status 2>&1 || true; else service auditd status 2>&1 || true; fi; printf "Journal policy:\n"; if command -v systemd-analyze >/dev/null 2>&1; then systemd-analyze cat-config systemd/journald.conf 2>/dev/null | grep -E "^(SystemMaxUse|MaxRetentionSec)=" || true; fi; if command -v journalctl >/dev/null 2>&1; then journalctl --disk-usage 2>&1; fi; df -h / | tail -1'; then
            success=$((success+1))
        else
            printf 'SSH failed or host is unavailable.\n'
            failed=$((failed+1))
        fi
    done
    summarize "Status check" "$success" "$failed"
}

preview_packages() {
    require_tools || return 1
    local last success=0 failed=0 remote_command
    for last in "${HOSTS[@]}"; do
        printf '\n===== %s package preview =====\n' "$(host_ip "$last")"
        remote_command=$(package_remote_script preview)
        if ssh_run "$last" 'bash -s' <<<"$remote_command"; then
            success=$((success+1))
        else
            failed=$((failed+1))
        fi
    done
    summarize "Package preview" "$success" "$failed"
}

confirm() {
    local expected="$1" answer
    printf 'This action changes remote hosts. Type %s to continue: ' "$expected"
    IFS= read -r answer || return 1
    [[ "$answer" == "$expected" ]]
}

install_packages() {
    require_tools || return 1
    local last success=0 failed=0 remote_command
    printf 'Package groups selected: %s\n' "$PACKAGE_IDS"
    confirm INSTALL || { printf 'Cancelled.\n'; return 0; }
    for last in "${HOSTS[@]}"; do
        printf '\n===== %s install =====\n' "$(host_ip "$last")"
        remote_command=$(package_remote_script install)
        if ssh_run "$last" 'bash -s' <<<"$remote_command"; then
            success=$((success+1))
        else
            printf 'Install failed or host is unavailable; see output above.\n'
            failed=$((failed+1))
        fi
    done
    summarize "Package installation" "$success" "$failed"
}

journald_action() {
    local mode="$1" last remote_script success=0 failed=0 choice sequence
    require_tools || return 1
    [[ -f "$JOURNAL_SCRIPT" ]] || { die "Sibling script not found: $JOURNAL_SCRIPT"; return 1; }
    if [[ "$mode" == apply ]]; then
        confirm APPLY || { printf 'Cancelled.\n'; return 0; }
        sequence=$'3\nAPPLY\n0\n'
    else
        sequence=$'2\n0\n'
    fi
    for last in "${HOSTS[@]}"; do
        remote_script="/tmp/journald-retention-menu-${BASHPID}-${last}.sh"
        printf '\n===== %s journald %s =====\n' "$(host_ip "$last")" "$mode"
        if scp "${ssh_opts[@]}" "$JOURNAL_SCRIPT" "$(target "$last"):${remote_script}" && \
            printf '%s' "$sequence" | ssh "${ssh_opts[@]}" "$(target "$last")" "chmod 700 '${remote_script}' && bash '${remote_script}'; result=\$?; rm -f '${remote_script}'; exit \$result"; then
            success=$((success+1))
        else
            ssh "${ssh_opts[@]}" "$(target "$last")" "rm -f '${remote_script}'" >/dev/null 2>&1 || true
            printf 'Journald action failed or host is unavailable.\n'
            failed=$((failed+1))
        fi
    done
    summarize "Journald $mode" "$success" "$failed"
}

show_menu() {
    cat <<'MENU'

Host operations menu
1) Select targets
2) Check network route, ICMP, and SSH; assess safe self-heal (no blind network changes)
3) Check packages, services, journald policy, and disk usage
4) Select packages and preview installation (APT/DNF/YUM/Zypper/APK)
5) Select packages, install, and enable auditd when included
6) Preview journald retention policy
7) Apply journald retention policy (4G / 90 days)
0) Exit
MENU
}

if (( $# != 0 )); then
    die "This script accepts no command-line options; use the interactive menu."
    exit 2
fi
require_tools || exit 1

while true; do
    printf '\nCurrent SSH user: %s\n' "$SSH_USER"
    if ((${#HOSTS[@]})); then printf 'Selected hosts (%s): ' "${#HOSTS[@]}"; printf '%s ' "${HOSTS[@]}"; printf '\n'; else printf 'No targets selected.\n'; fi
    printf 'Selected package groups: %s\n' "$PACKAGE_IDS"
    show_menu
    printf 'Select an option: '
    IFS= read -r option || exit 0
    case "$option" in
        1) select_targets || true ;;
        2) if ((${#HOSTS[@]})); then network_check || true; else printf 'Select targets first.\n'; fi ;;
        3) if ((${#HOSTS[@]})); then status_check || true; else printf 'Select targets first.\n'; fi ;;
        4) if ((${#HOSTS[@]})); then if select_package_group; then preview_packages || true; fi; else printf 'Select targets first.\n'; fi ;;
        5) if ((${#HOSTS[@]})); then if select_package_group; then install_packages || true; fi; else printf 'Select targets first.\n'; fi ;;
        6) if ((${#HOSTS[@]})); then journald_action preview || true; else printf 'Select targets first.\n'; fi ;;
        7) if ((${#HOSTS[@]})); then journald_action apply || true; else printf 'Select targets first.\n'; fi ;;
        0) exit 0 ;;
        *) printf 'Invalid selection.\n' ;;
    esac
done
