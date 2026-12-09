#!/usr/bin/env bash
set -Eeuo pipefail

# Configure journald retention limits on Ubuntu/systemd hosts.
# Default mode applies the policy. Use --dry-run to inspect intended changes.

readonly DROPIN_DIR="/etc/systemd/journald.conf.d"
readonly DROPIN_FILE="${DROPIN_DIR}/90-local-retention.conf"
readonly CONFIG_CONTENT=$'[Journal]\nSystemMaxUse=4G\nMaxRetentionSec=90day\n'

usage() {
    cat <<'USAGE'
Usage: journald-retention.sh [--dry-run]

Configure journald with:
  SystemMaxUse=4G
  MaxRetentionSec=90day

Default: back up the existing drop-in (if any), install the policy, restart
systemd-journald, and verify the effective configuration. Existing journal
files are not deleted or vacuumed by this script.
USAGE
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

dry_run=0
case "${1:-}" in
    "") ;;
    --dry-run) dry_run=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

[[ "$(id -u)" -eq 0 ]] || die "Run as root (for example: sudo $0)."
if (( dry_run )); then
    printf 'DRY RUN: would create %s with:\n%s' "$DROPIN_FILE" "$CONFIG_CONTENT"
    printf '\nNo files changed and no services restarted.\n'
    exit 0
fi

command -v systemctl >/dev/null || die "systemctl is required."
command -v systemd-analyze >/dev/null || die "systemd-analyze is required."
systemctl is-active --quiet systemd-journald || die "systemd-journald is not active."

install -d -o root -g root -m 0755 "$DROPIN_DIR"

if [[ -e "$DROPIN_FILE" || -L "$DROPIN_FILE" ]]; then
    backup="${DROPIN_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    cp -a -- "$DROPIN_FILE" "$backup"
    printf 'Backed up existing drop-in to %s\n' "$backup"
fi
had_previous=0
[[ -z "${backup:-}" ]] || had_previous=1

tmp_file=$(mktemp "${DROPIN_DIR}/.90-local-retention.XXXXXX")
cleanup() { [[ -z "${tmp_file:-}" ]] || rm -f -- "$tmp_file"; }
trap cleanup EXIT
printf '%s' "$CONFIG_CONTENT" > "$tmp_file"
chown root:root "$tmp_file"
chmod 0644 "$tmp_file"
mv -f -- "$tmp_file" "$DROPIN_FILE"
tmp_file=""

restore_previous() {
    if (( had_previous )); then
        cp -a -- "$backup" "$DROPIN_FILE"
    else
        rm -f -- "$DROPIN_FILE"
    fi
    systemctl restart systemd-journald || true
}

if ! systemctl restart systemd-journald; then
    restore_previous
    die "Restart failed; the previous drop-in was restored where possible."
fi

if ! systemctl is-active --quiet systemd-journald; then
    restore_previous
    die "journald is not active after restart; the previous drop-in was restored where possible."
fi

effective=$(systemd-analyze cat-config systemd/journald.conf) || {
    restore_previous
    die "Could not read effective journald configuration; the previous drop-in was restored where possible."
}
values=$(awk -F= '
    /^\[Journal\]$/ { in_journal=1; next }
    /^\[/ { in_journal=0 }
    in_journal && $0 !~ /^[[:space:]]*#/ && $0 ~ /^[[:space:]]*(SystemMaxUse|MaxRetentionSec)[[:space:]]*=/ {
        key=$1; value=$2
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
        last[key]=value
    }
    END { printf "%s %s", last["SystemMaxUse"], last["MaxRetentionSec"] }
' <<<"$effective")
if [[ "$values" != "4G 90day" ]]; then
    restore_previous
    die "Effective settings are '$values', expected '4G 90day'; the previous drop-in was restored where possible."
fi

printf '\nEffective retention settings verified:\n'
printf 'SystemMaxUse=4G\nMaxRetentionSec=90day\n'
printf '\nCurrent journal disk usage:\n'
journalctl --disk-usage
printf '\nJournald service status:\n'
systemctl --no-pager --full status systemd-journald | sed -n '1,8p'
printf '\nNote: Existing journal files were not deleted. Limits apply as journald rotates/ages journal files.\n'
