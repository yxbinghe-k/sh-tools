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
report. It supports checking the current Linux host or an offline mounted root:

```sh
sh compliance_check.sh --help
sh compliance_check.sh --output /tmp/compliance-report
sh compliance_check.sh --root /mnt/rootfs --output /tmp/compliance-report
```

Run with sufficient privileges for checks that need protected files. The report
maps checks to GB/T 22239-2019 clauses and marks items that need manual evidence
or applicability review. It is a host-side aid, not a complete MLPS assessment
or a compliance certification. Conditional standards must be assessed against
the system's actual scope.

The current source passed `sh -n` and `dash -n` syntax checks and its help and
offline-root behavior were checked with a synthetic root filesystem. A full
assessment still needs to be run and reviewed on each target host.
