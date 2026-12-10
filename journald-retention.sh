#!/usr/bin/env bash
set -Eeuo pipefail

# Interactive systemd-journald retention check and configuration tool.
readonly DROPIN_DIR="/etc/systemd/journald.conf.d"
readonly DROPIN_FILE="${DROPIN_DIR}/90-local-retention.conf"
readonly CONFIG_CONTENT=$'[Journal]\nSystemMaxUse=4G\nMaxRetentionSec=90day\n'

die() { printf 'ERROR: %s\n' "$*" >&2; }

require_tools() {
    command -v systemctl >/dev/null 2>&1 || { die "systemctl is required."; return 1; }
    command -v systemd-analyze >/dev/null 2>&1 || { die "systemd-analyze is required."; return 1; }
    command -v journalctl >/dev/null 2>&1 || { die "journalctl is required."; return 1; }
}

effective_values() {
    local config
    config=$(systemd-analyze cat-config systemd/journald.conf) || return 1
    awk '
        /^\[Journal\]$/ { in_journal=1; next }
        /^\[/ { in_journal=0 }
        in_journal && $0 !~ /^[[:space:]]*#/ && $0 ~ /^[[:space:]]*(SystemMaxUse|MaxRetentionSec)[[:space:]]*=/ {
            line=$0
            sub(/^[[:space:]]*/, "", line)
            split(line, item, "=")
            key=item[1]; value=item[2]
            gsub(/[[:space:]]/, "", key); gsub(/[[:space:]]/, "", value)
            last[key]=value
        }
        END { printf "%s %s\n", last["SystemMaxUse"], last["MaxRetentionSec"] }
    ' <<<"$config"
}

show_status() {
    require_tools || return 1
    printf '\nHost: %s\n' "$(hostname 2>/dev/null || printf unknown)"
    printf 'systemd-journald: '
    if systemctl is-active --quiet systemd-journald; then printf 'active\n'; else printf 'not active\n'; fi
    printf 'Effective settings: '
    effective_values || { die "Could not read effective journald configuration."; return 1; }
    printf 'Journal disk usage: '
    journalctl --disk-usage || true
    printf 'Managed drop-in: %s\n' "$DROPIN_FILE"
    if [[ -e "$DROPIN_FILE" || -L "$DROPIN_FILE" ]]; then
        sed -n '1,80p' "$DROPIN_FILE"
    else
        printf 'Not present; settings may come from the main config or another drop-in.\n'
    fi
}

preview() {
    require_tools || return 1
    local values
    values=$(effective_values) || { die "Could not read effective journald configuration."; return 1; }
    printf '\nCurrent effective settings: %s\n' "$values"
    printf 'Desired settings: SystemMaxUse=4G MaxRetentionSec=90day\n'
    if [[ "$values" == "4G 90day" ]]; then
        printf 'No change is needed; the desired policy is already effective.\n'
    else
        printf 'Would create/update %s and restart systemd-journald.\n' "$DROPIN_FILE"
        if [[ -e "$DROPIN_FILE" || -L "$DROPIN_FILE" ]]; then
            printf 'An existing managed drop-in will be backed up before replacement.\n'
        fi
    fi
    printf 'Existing journal files will not be deleted or vacuumed.\n'
}

apply_policy() {
    [[ "$(id -u)" -eq 0 ]] || { die "Run this menu as root."; return 1; }
    require_tools || return 1
    systemctl is-active --quiet systemd-journald || { die "systemd-journald is not active; no changes made."; return 1; }

    local values backup="" had_previous=0 tmp_file=""
    values=$(effective_values) || { die "Could not read effective journald configuration; no changes made."; return 1; }
    if [[ "$values" == "4G 90day" ]]; then
        printf 'The desired policy is already effective; no restart needed.\n'
        return 0
    fi

    printf 'This writes %s and restarts systemd-journald.\n' "$DROPIN_FILE"
    printf 'Existing journal files are not deleted. Type APPLY to continue: '
    local answer
    IFS= read -r answer || return 1
    [[ "$answer" == "APPLY" ]] || { printf 'Cancelled; no changes made.\n'; return 0; }

    install -d -o root -g root -m 0755 "$DROPIN_DIR" || { die "Could not create $DROPIN_DIR; no changes made."; return 1; }
    if [[ -e "$DROPIN_FILE" || -L "$DROPIN_FILE" ]]; then
        backup="${DROPIN_FILE}.bak.$(date +%Y%m%d%H%M%S)"
        cp -a -- "$DROPIN_FILE" "$backup" || { die "Could not back up the existing drop-in; no changes made."; return 1; }
        had_previous=1
        printf 'Backed up existing drop-in to %s\n' "$backup"
    fi

    tmp_file=$(mktemp "${DROPIN_DIR}/.90-local-retention.XXXXXX") || { die "Could not create a temporary config file; no changes made."; return 1; }
    if ! printf '%s' "$CONFIG_CONTENT" > "$tmp_file" || ! chown root:root "$tmp_file" || ! chmod 0644 "$tmp_file"; then
        rm -f -- "$tmp_file"
        die "Could not prepare the config file; no changes made."
        return 1
    fi
    if ! mv -f -- "$tmp_file" "$DROPIN_FILE"; then
        rm -f -- "$tmp_file"
        die "Could not install the config file; no changes made."
        return 1
    fi
    tmp_file=""

    restore_previous() {
        if (( had_previous )); then
            cp -a -- "$backup" "$DROPIN_FILE" || return 1
        else
            rm -f -- "$DROPIN_FILE" || return 1
        fi
        systemctl restart systemd-journald && systemctl is-active --quiet systemd-journald
    }

    if ! systemctl restart systemd-journald || ! systemctl is-active --quiet systemd-journald; then
        if restore_previous; then
            die "Restart failed; previous configuration was restored and journald is active."
        else
            die "Restart failed; restore also failed. Review the backup and service state manually."
        fi
        return 1
    fi
    values=$(effective_values) || values=""
    if [[ "$values" != "4G 90day" ]]; then
        if restore_previous; then
            die "Effective settings are '$values', expected '4G 90day'; previous configuration was restored and journald is active."
        else
            die "Effective settings are '$values'; restore failed. Review the backup and service state manually."
        fi
        return 1
    fi
    printf 'Policy applied and verified: SystemMaxUse=4G, MaxRetentionSec=90day.\n'
    journalctl --disk-usage
    printf 'Existing journal files were not deleted or vacuumed.\n'
}

if (( $# != 0 )); then
    die "This script accepts no command-line options; use the interactive menu."
    exit 2
fi

overall_status=0
while true; do
    cat <<'MENU'

journald retention menu
1) Check current status
2) Preview policy
3) Apply policy (4G / 90 days)
0) Exit
MENU
    printf 'Select an option: '
    IFS= read -r choice || exit 0
    case "$choice" in
        1) show_status || overall_status=1 ;;
        2) preview || overall_status=1 ;;
        3) apply_policy || overall_status=1 ;;
        0) exit "$overall_status" ;;
        *) printf 'Invalid selection.\n' ;;
    esac
done
