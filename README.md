# sh-tools

Reusable shell utilities for Linux administration and operations.

## Scripts

| Script | Purpose |
| --- | --- |
| [`journald-retention.sh`](./journald-retention.sh) | Configure a bounded systemd-journald retention policy (`SystemMaxUse=4G`, `MaxRetentionSec=90day`). |
| [`compliance_check.sh`](./compliance_check.sh) | Read-only Linux host security checks mapped to GB/T 22239-2019; produces a Markdown report. |

Scripts added in the future should be listed here and include clear usage,
requirements, validation, and rollback guidance.

## GitHub SSH transport (optional)

This repository's `origin` already uses SSH. To rewrite GitHub HTTPS URLs to
SSH globally on a machine with GitHub SSH authentication configured, run:

```bash
git config --global url."git@github.com:".insteadOf "https://github.com/"
```

The trailing slash scopes the rewrite to normal GitHub repository URLs. This
global rule affects all matching HTTPS GitHub URLs for the current OS user; it
does not change each repository's stored remote URL. For only one repository,
set its remote directly instead:

```bash
git remote set-url origin git@github.com:OWNER/REPOSITORY.git
```

To remove the global rewrite later:

```bash
git config --global --unset-all url."git@github.com:".insteadOf
```

## journald-retention.sh

A small Bash utility for applying a bounded systemd-journald retention policy
on Ubuntu hosts that use systemd:

- `SystemMaxUse=4G` — limit persistent journal storage to approximately 4 GiB.
- `MaxRetentionSec=90day` — expire journal entries older than 90 days.

The size limit takes precedence when the journal grows quickly. Therefore,
90 days is a maximum age target, not a guarantee that every host will retain a
full 90 days of logs.

## Requirements

- Ubuntu or another systemd-based Linux host
- Bash, `systemctl`, `systemd-analyze`, and `journalctl`
- Root privileges to install the configuration and restart journald

## Use

Copy `journald-retention.sh` to the target host, then preview the action:

```bash
sudo bash journald-retention.sh --dry-run
```

Apply the policy:

```bash
sudo bash journald-retention.sh
```

The script writes `/etc/systemd/journald.conf.d/90-local-retention.conf`,
backs up an existing file at that path, restarts `systemd-journald`, and checks
the effective values and service state. It does not run `journalctl --vacuum`,
delete existing logs, or restart application services.

After applying, it reports current journal disk usage. The policy is persistent
across reboot. Existing journals may be aged out by journald according to the
new retention policy during normal maintenance; the script does not manually
purge them.

## Verification commands

```bash
systemd-analyze cat-config systemd/journald.conf
systemctl is-active systemd-journald
journalctl --disk-usage
```

## Rollback

If a previous `90-local-retention.conf` existed, the script creates a timestamped
`.bak.*` copy beside it. To revert, restore that backup to
`/etc/systemd/journald.conf.d/90-local-retention.conf` (or remove the drop-in if
there was no prior file), then restart journald:

```bash
sudo systemctl restart systemd-journald
```

Do not remove or vacuum journal files as part of rollback unless their retention
and backup requirements have been reviewed.

## compliance_check.sh

This POSIX `sh` script performs read-only host checks and writes a Markdown
report. On a terminal, it opens an interactive wizard for report metadata and
check areas. It supports checking the current Linux host or an offline mounted
root:

```sh
sh compliance_check.sh                         # interactive wizard and area menu
sh compliance_check.sh --non-interactive       # all areas; no prompts
sh compliance_check.sh --areas 1,3,8            # selected areas only
sh compliance_check.sh --root /mnt/rootfs --output /var/tmp/compliance-report
sudo sh compliance_check.sh --show-credentials
sh compliance_check.sh --help
```

The interactive wizard collects system/business name, asset ID, responsible
department, operator, reviewer, purpose, and selected areas. The same metadata
can be passed with `--system-name`, `--asset-id`, `--department`, `--operator`,
`--reviewer`, `--purpose`, and `--report-id`. Area IDs are: 1 identity, 2 access
control, 3 audit, 4 intrusion prevention, 5 malware protection, 6 system/kernel,
7 patch/software, 8 data/backup, and 9 privileged operations. `--areas all`
selects every current area.

Reports include document-control fields, scope and execution details, an
executive summary, high-risk items, a remediation register, manual-evidence
follow-ups, detailed checks, limitations, and review/sign-off fields. Each run
uses a timestamped filename to preserve earlier reports. Output files use mode
`0600` on filesystems that support POSIX permissions.

Run with sufficient privileges for checks that need protected files. The report
maps checks to GB/T 22239-2019 clauses and marks items that need manual evidence
or applicability review. It is a host-side aid, not a complete MLPS assessment
or a compliance certification. Conditional standards must be assessed against
the system's actual scope.

The current source passed `sh -n` and `dash -n` syntax checks. Its interactive
wizard, selected-area counting/report boundary, metadata rendering, invalid
area rejection, and output permissions were checked with a synthetic root
filesystem. A full assessment still needs to be run and reviewed on each target
host.

The interactive main menu also provides a credentials viewer. It only accepts
local root sessions on a terminal, lists recognized credential files, checks
that the selected file is root-owned and has no group/other permissions, and
requires typing `SHOW` before displaying its contents. Known locations include
Graylog's `/cdata/graylog-stable/secrets/admin_password` and SamWaf's
`/cdata/samwaf/data/initial_password.txt`. Custom deployments can register
additional files in `/cdata/.compliance-deploy/credential-files.tsv`, one
`component-name<TAB>/absolute/path/to/secret` entry per line. The viewer does
not add passwords to reports, logs, command arguments, or shell history. These
checks protect against casual disclosure; anyone with root access can still
read local credentials.

The main menu now separates assessment, report browsing, remediation, and
deployment preparation. Report browsing can list all reports or filter by the
recorded reference grade. The deployment menu currently performs a read-only
SSH/Docker/container-log/storage/journald preflight for one selected component
and writes a root-only Markdown record; it does not install software or alter
the target. It records the target's effective log limits for comparison with
that target's approved policy; it does not blindly copy another host's values.
The preflight also records running-container images/status, port mappings,
environment variable names (never values), restart/network/logging policy,
Compose labels and file paths, bind/volume mount paths, bounded
Compose-manifest discovery under
`/cdata`, `/data`, and `/opt`, and
whether known credential files exist plus their owner/mode. It never reads
credential contents during preflight. The target's observed layout is intended
to drive later component-specific deployment instead of assuming one universal
directory or logging policy.

The foundational-components entry groups Docker Engine/Compose, required OS
tools, PAM password quality and lockout support, auditd, one firewall manager,
logging/rotation, time synchronization, and SELinux/AppArmor. fail2ban appears
only once as its own deployment entry. Which package or service is needed must
be detected from the target's OS and existing configuration before any install
or policy change.
