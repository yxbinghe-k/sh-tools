#!/usr/bin/env bash
set -Eeuo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT
MOCK="$TMP/bin"
mkdir -p "$MOCK"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
assert_contains() { grep -Fq -- "$2" "$1" || { cat "$1" >&2; fail "Expected '$2' in $1"; }; }
assert_not_contains() { ! grep -Fq -- "$2" "$1" || fail "Unexpected '$2' in $1"; }

cat >"$MOCK/ssh" <<'MOCKSSH'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$MOCK_LOG"
cmd="${*: -1}"
if [[ "$cmd" == 'bash -s' ]]; then
  script=$(cat)
  script=${script//. \/etc\/os-release/ID=${MOCK_OS:-ubuntu}; PRETTY_NAME=${MOCK_OS:-ubuntu}}
  script=$(printf '%s\n' "$script" | sed 's|\[\[ -d /run/systemd/system \]\]|[[ "${MOCK_SERVICE_MODE:-systemd}" == systemd ]]|' | sed '/^if command -v apt-get/,/^fi$/c\\manager=${MOCK_MANAGER:-apt}')
  function command() {
    if [[ "${1:-}" == -v && "${2:-}" =~ ^(apt-get|dnf|yum|zypper|apk)$ ]]; then
      [[ "${2}" == "${MOCK_MANAGER:-apt}" ]]
      return
    fi
    builtin command "$@"
  }
  export -f command
  bash <<<"$script"
  exit $?
fi
if [[ "$cmd" == *"/etc/os-release"* ]]; then
  cmd=${cmd//. \/etc\/os-release/ID=${MOCK_OS:-ubuntu}; PRETTY_NAME=${MOCK_OS:-ubuntu}}
  cmd=${cmd//\/run\/systemd\/system/$MOCK_SYSTEMD_DIR}
fi
if [[ "$cmd" == *"/tmp/journald-retention-menu-"* ]]; then
  bash "$MOCK_JOURNAL_SCRIPT"
  exit $?
fi
bash -c "$cmd"
MOCKSSH
cat >"$MOCK/scp" <<'MOCKSCP'
#!/usr/bin/env bash
sed "s|/etc/systemd/journald.conf.d|$MOCK_JOURNAL_ROOT/etc/systemd/journald.conf.d|g" "${@: -2:1}" >"$MOCK_JOURNAL_SCRIPT"
MOCKSCP
cat >"$MOCK/ping" <<'MOCKPING'
#!/usr/bin/env bash
exit 0
MOCKPING
cat >"$MOCK/ip" <<'MOCKIP'
#!/usr/bin/env bash
printf '10.100.10.0/24 dev eth0 src 10.100.10.2\n'
MOCKIP
cat >"$MOCK/apt-get" <<'MOCKAPT'
#!/usr/bin/env bash
printf 'apt-get %s\n' "$*" >>"$MOCK_APT_LOG"
MOCKAPT
cat >"$MOCK/dpkg-query" <<'MOCKDPKG'
#!/usr/bin/env bash
printf 'pkg\t1.0\n'
MOCKDPKG
for tool in dnf yum zypper apk rpm; do
  cat >"$MOCK/$tool" <<MOCKPKG
#!/usr/bin/env bash
printf '$tool %s\\n' "\$*" >>"\$MOCK_APT_LOG"
MOCKPKG
done
cat >"$MOCK/rpm" <<'MOCKRPM'
#!/usr/bin/env bash
printf 'rpm %s\n' "$*"
MOCKRPM
cat >"$MOCK/apk" <<'MOCKAPK'
#!/usr/bin/env bash
printf 'apk %s\n' "$*" >>"$MOCK_APT_LOG"
MOCKAPK
cat >"$MOCK/systemctl" <<'MOCKSYSTEMCTL'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >>"$MOCK_LOG"
case "${1:-}" in
  is-active) [[ "${MOCK_SERVICE_ACTIVE:-yes}" == yes ]] ;;
  is-enabled) printf 'enabled\n' ;;
  restart)
    if [[ "${MOCK_RESTART_FAIL_FIRST:-no}" == yes ]]; then
      count=0; [[ -f "$MOCK_RESTART_COUNT" ]] && read -r count <"$MOCK_RESTART_COUNT"
      count=$((count + 1)); printf '%s\n' "$count" >"$MOCK_RESTART_COUNT"
      [[ "$count" -gt 1 ]] || exit 1
    fi
    ;;
  *) exit 0 ;;
esac
MOCKSYSTEMCTL
cat >"$MOCK/systemd-analyze" <<'MOCKANALYZE'
#!/usr/bin/env bash
if [[ -f "$MOCK_DROPIN" ]]; then cat "$MOCK_DROPIN"; else printf '[Journal]\nSystemMaxUse=1G\nMaxRetentionSec=30day\n'; fi
MOCKANALYZE
cat >"$MOCK/journalctl" <<'MOCKJOURNAL'
#!/usr/bin/env bash
printf 'Archived and active journals take up 1G.\n'
MOCKJOURNAL
cat >"$MOCK/id" <<'MOCKID'
#!/usr/bin/env bash
printf '0\n'
MOCKID
chmod +x "$MOCK"/*
export PATH="$MOCK:$PATH" MOCK_LOG="$TMP/log" MOCK_APT_LOG="$TMP/apt-log" MOCK_SYSTEMD_DIR="$TMP/systemd" MOCK_RESTART_COUNT="$TMP/restart-count"
mkdir -p "$MOCK_SYSTEMD_DIR"

# Interactive entrypoint and range validation.
if bash "$ROOT/host-ops-menu.sh" --help >"$TMP/flags" 2>&1; then fail 'CLI flags should be rejected'; fi
assert_contains "$TMP/flags" 'accepts no command-line options'
printf '1\n4\n10.100.10.200\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/range" 2>&1
assert_contains "$TMP/range" 'Target outside allowed range'
printf '1\n4\n155\n2\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/network" 2>&1
assert_contains "$TMP/network" 'ICMP=responds SSH=reachable'
assert_contains "$TMP/network" 'no gateway or interface is configured'

# APT preview and supported OS gate.
printf '1\n4\n155\n4\n3\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/preview" 2>&1
assert_contains "$TMP/preview" 'libpam-pwquality'
assert_contains "$MOCK_APT_LOG" 'apt-get -s install libpam-pwquality'
: >"$MOCK_APT_LOG"
export MOCK_OS=debian
printf '1\n4\n155\n4\n3\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/debian" 2>&1
assert_contains "$MOCK_APT_LOG" 'apt-get -s install libpam-pwquality'
: >"$MOCK_LOG"
: >"$MOCK_APT_LOG"
export MOCK_OS=fedora
printf '1\n4\n155\n4\n2\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/os" 2>&1
assert_contains "$TMP/os" 'Unsupported package manager/distribution'
assert_not_contains "$MOCK_APT_LOG" 'apt-get -s'
export MOCK_OS=ubuntu

# Auditd installation branches for systemd, OpenRC, and SysV.
for manager in systemd openrc sysv; do
  : >"$MOCK_LOG"
  export MOCK_SERVICE_MODE="$manager"
  case "$manager" in
    systemd) mkdir -p "$MOCK_SYSTEMD_DIR" ;;
    openrc)
      rm -rf "$MOCK_SYSTEMD_DIR"
      for t in rc-service rc-update; do
        cat >"$MOCK/$t" <<'MOCKSERVICE'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$MOCK_LOG"
MOCKSERVICE
        chmod +x "$MOCK/$t"
      done ;;
    sysv)
      rm -rf "$MOCK_SYSTEMD_DIR" "$MOCK/rc-service" "$MOCK/rc-update"
      for t in service update-rc.d; do
        cat >"$MOCK/$t" <<'MOCKSERVICE'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$MOCK_LOG"
MOCKSERVICE
        chmod +x "$MOCK/$t"
      done ;;
  esac
  printf '1\n4\n155\n5\n2\nINSTALL\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/out-$manager" 2>&1
  assert_contains "$MOCK_APT_LOG" 'apt-get update'
  case "$manager" in
    systemd) assert_contains "$MOCK_LOG" 'systemctl enable --now auditd' ;;
    openrc) assert_contains "$MOCK_LOG" 'rc-update add auditd default'; assert_contains "$MOCK_LOG" 'rc-service auditd start' ;;
    sysv) assert_contains "$MOCK_LOG" 'update-rc.d auditd defaults'; assert_contains "$MOCK_LOG" 'service auditd start' ;;
  esac
done

# Package-name compatibility simulations. These execute only mocked package
# managers and never contact a host or repository.
for backend in apt dnf yum zypper apk; do
  : >"$MOCK_APT_LOG"
  export MOCK_MANAGER="$backend"
  case "$backend" in apk) export MOCK_OS=alpine ;; *) export MOCK_OS=ubuntu ;; esac
  printf '1\n4\n155\n4\n9,10\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/backend-$backend" 2>&1
  assert_contains "$TMP/backend-$backend" 'Resolved package list'
  case "$backend" in
    apt) assert_contains "$MOCK_APT_LOG" 'apt-get -s install nmap netdiscover' ;;
    dnf) assert_contains "$MOCK_APT_LOG" 'dnf --assumeno install nmap netdiscover' ;;
    yum) assert_contains "$MOCK_APT_LOG" 'yum --assumeno install nmap netdiscover' ;;
    zypper) assert_contains "$MOCK_APT_LOG" 'zypper --non-interactive install --dry-run nmap netdiscover' ;;
    apk) assert_contains "$MOCK_APT_LOG" 'apk add --simulate nmap netdiscover' ;;
  esac
  if [[ "$backend" != apk ]]; then
    : >"$MOCK_APT_LOG"
    printf '1\n4\n155\n4\n2,3\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/audit-pam-$backend" 2>&1
    case "$backend" in
      apt) assert_contains "$MOCK_APT_LOG" 'apt-get -s install auditd libaudit1 libaudit-common libauparse0 libpam-pwquality' ;;
      dnf) assert_contains "$MOCK_APT_LOG" 'dnf --assumeno install audit audit-libs libpwquality' ;;
      yum) assert_contains "$MOCK_APT_LOG" 'yum --assumeno install audit audit-libs libpwquality' ;;
      zypper) assert_contains "$MOCK_APT_LOG" 'zypper --non-interactive install --dry-run audit audit-libs pam_pwquality' ;;
    esac
  fi
done
export MOCK_MANAGER=apk MOCK_OS=alpine
: >"$MOCK_APT_LOG"
printf '1\n4\n155\n4\n3\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/pam-alpine" 2>&1
assert_contains "$TMP/pam-alpine" 'No validated Alpine mapping'
assert_not_contains "$MOCK_APT_LOG" 'apk update'
export MOCK_MANAGER=apt MOCK_OS=ubuntu

# Journald preview must not restart; apply verifies and preserves the old file on failure.
MOCK_JOURNAL_ROOT="$TMP/remote"
export MOCK_JOURNAL_ROOT
mkdir -p "$MOCK_JOURNAL_ROOT/etc/systemd/journald.conf.d"
MOCK_DROPIN="$MOCK_JOURNAL_ROOT/etc/systemd/journald.conf.d/90-local-retention.conf"
export MOCK_DROPIN MOCK_JOURNAL_SCRIPT="$TMP/remote-journald.sh"
: >"$MOCK_LOG"
printf '1\n4\n155\n6\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/journal-preview" 2>&1
assert_contains "$TMP/journal-preview" 'Would create/update'
assert_not_contains "$MOCK_LOG" 'restart systemd-journald'

printf '[Journal]\nSystemMaxUse=1G\nMaxRetentionSec=30day\n' >"$MOCK_DROPIN"
cp "$MOCK_DROPIN" "$TMP/original"
export MOCK_RESTART_FAIL_FIRST=yes
printf '1\n4\n155\n7\nAPPLY\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/rollback" 2>&1
assert_contains "$TMP/rollback" 'previous configuration was restored'
assert_contains "$TMP/rollback" 'Journald apply result: 0 succeeded, 1 failed/unreachable.'
cmp -s "$TMP/original" "$MOCK_DROPIN" || fail 'journald rollback did not restore prior file'

# Successful apply backs up an existing file and verifies the requested policy.
unset MOCK_RESTART_FAIL_FIRST
printf '1\n4\n155\n7\nAPPLY\n0\n' | bash "$ROOT/host-ops-menu.sh" >"$TMP/apply" 2>&1
assert_contains "$TMP/apply" 'Policy applied and verified'
assert_contains "$MOCK_DROPIN" 'SystemMaxUse=4G'
assert_contains "$MOCK_DROPIN" 'MaxRetentionSec=90day'
backup_count=$(find "$(dirname -- "$MOCK_DROPIN")" -name '90-local-retention.conf.bak.*' | wc -l)
[[ "$backup_count" -ge 1 ]] || fail 'existing journald config was not backed up'
assert_not_contains "$MOCK_LOG" 'vacuum'

printf 'All host operations compatibility tests passed.\n'
