# sh-tools

Reusable shell utilities for Linux administration and operations.

## Scripts

The catalog below covers every `.sh` file currently present in this directory.
Each entry describes its main function, normal invocation, and operational
impact. Scripts that install packages, edit system files, change firewall or
network state, or scan remote targets should be reviewed for the target host
before use.

New or modified network configuration scripts must provide interactive status
detection and a verified, idempotent self-heal path. See [AGENTS.md](./AGENTS.md)
for the maintenance rules applied to future scripts.

### Host checks and reports

| Script | Function | Typical use and impact |
| --- | --- | --- |
| [`compliance_check.sh`](./compliance_check.sh) | Read-only Linux host security checks mapped to GB/T 22239-2019; produces a Markdown report and supports interactive or selected-area runs. | `sh compliance_check.sh --help`; root improves coverage. Writes a report only; it is an aid, not a compliance certification. |
| [`journald-retention.sh`](./journald-retention.sh) | Set bounded journald retention (`SystemMaxUse=4G`, `MaxRetentionSec=90day`). | `sudo bash journald-retention.sh --dry-run` to preview; applying writes a drop-in and restarts journald. |
| [`process.sh`](./process.sh) | Inspect a process by name or PID, including resource use, network sockets, and available cgroup limits. | `bash process.sh <name-or-pid>`; primarily diagnostic and read-only; root may reveal more process details. |
| [`proxy-prot-check.sh`](./proxy-prot-check.sh) | Interactive local, LAN, or custom IPv4 port checks; uses nmap when available, otherwise nc/xargs, and saves logs. | `bash proxy-prot-check.sh`; scan only authorized targets. Limits a target list/CIDR to 4096 addresses and parallelism to 256. |
| [`nmap_multi_scan.sh`](./nmap_multi_scan.sh) | Run TCP port discovery, service-version detection, and selected HTTP discovery scripts for one IP or hostname. | `sudo bash nmap_multi_scan.sh <authorized-IP-or-hostname>`; requires nmap and writes multiple formats under `./nmap_results/`. |
| [`ssh-fail-log.sh`](./ssh-fail-log.sh) | Interactive failed-SSH-login report with recent records, IPv4/IPv6 source ranking, OS/log/tool status, and SSH service detection via systemd, OpenRC, or `service`. | `bash ssh-fail-log.sh`; reads `/var/log/btmp` by default (`SSH_FAIL_LOG_FILE` can select another path). Optional `lastb` installation and missing-log initialization require explicit confirmation; it does not change SSH service or network settings. |
| [`ssh-manager.sh`](./ssh-manager.sh) | Interactive network/SSH administration and reporting wrapper that embeds bridge and SSH-forwarding tools. | `sudo bash ssh-manager.sh`; some menu actions modify host security/network settings. Review each selected action and its report/backup path. |

### Network, bridge, and firewall

| Script | Function | Typical use and impact |
| --- | --- | --- |
| [`network_config_wizard.sh`](./network_config_wizard.sh) | Interactive NetworkManager IPv4 and Wi-Fi setup for Ethernet or wireless interfaces; supports DHCP/static addressing, safe preview, and checking/reactivating a saved connection when live state drifts. | Run `sudo bash network_config_wizard.sh` with no arguments; choose Configure, Preview, or Check and self-heal. Applying settings can briefly interrupt the selected interface. |
| [`route.sh`](./route.sh) | Interactive route/NAT setup for `n2n0` to `enp111s0` and `10.100.10.0/24`; supports iptables (including nft backend) or native nftables, with rule/forwarding checks and idempotent self-heal. | Run `sudo bash route.sh` with no arguments; choose apply/remove, preview, check, or self-heal. Requires `ip`, `sysctl`, and either `iptables` or `nft`; warns when firewalld is active. Changes are runtime-only and do not persist across reboot. |
| [`port.sh`](./port.sh) | Add, remove, or list firewalld rich rules for TCP ports from a source subnet. | `sudo bash port.sh list`; `open <CIDR> <port...>` or `close <CIDR> <port...>` changes permanent rules and reloads firewalld. |
| [`smart-bridge.sh`](./smart-bridge.sh) | Interactive bridge/VLAN setup with NetworkManager and legacy `ifcfg`/network-service paths; checks and reactivates bridge and direct-VLAN NetworkManager profiles. The NetworkManager path works across supported Linux families; the legacy path targets RHEL/openEuler-style `ifcfg` systems. | `sudo bash smart-bridge.sh`; choose Configure, Check, Repair, Uninstall, or Exit. Network changes can disconnect the host. |
| [`smart-bridge-final.sh`](./smart-bridge-final.sh) | Interactive Bridge/VLAN manager: configure direct VLAN or bridge-on-VLAN, inspect current connections, or reactivate Bridge, bridge VLAN, and direct VLAN profiles. Works on Linux distributions using NetworkManager (`nmcli`), with `systemd` or the `service` command for service detection. | `sudo bash smart-bridge-final.sh`; choose Configure, Check, Repair, or Exit from the menu. Configuration backs up matching legacy ifcfg files and may interrupt networking. |
| [`oe-bridge-ssh-suite_v3_1.sh`](./oe-bridge-ssh-suite_v3_1.sh) | Earlier integrated openEuler/Ubuntu/Debian bridge, VLAN, SSH forwarding, and SELinux management suite. | `sudo bash oe-bridge-ssh-suite_v3_1.sh`; interactive, privileged, and capable of changing network/security configuration. |
| [`oe-bridge-ssh-suite_v3_2.sh`](./oe-bridge-ssh-suite_v3_2.sh) | v3.1 successor with expanded tools menu, deeper checks, JSON reporting, and execution ledger. | `sudo bash oe-bridge-ssh-suite_v3_2.sh`; interactive host management; review every proposed change. |
| [`oe-bridge-ssh-suite_v3_4.sh`](./oe-bridge-ssh-suite_v3_4.sh) | Current integrated suite for bridge/VLAN, SSH forwarding, SELinux, deployment tools, preflight checks, and execution reporting across supported Linux families; its Bridge/VLAN wizard checks and reactivates bridge and direct-VLAN profiles. | `sudo bash oe-bridge-ssh-suite_v3_4.sh`; interactive, privileged, and may alter network or system services depending on the chosen module. |
| [`oe-bridge-ssh.sh`](./oe-bridge-ssh.sh) | Earlier v3 integrated bridge/VLAN, SSH forwarding, and SELinux wizard. | `sudo bash oe-bridge-ssh.sh`; retained as a legacy version; use the newer suite for current changes. |
| [`ipset-rules.sh`](./ipset-rules.sh) | SSH/scanner defense using ipset and iptables, including IPv4/IPv6 rule handling, thresholds, timed bans, and status/recovery actions. | `sudo bash ipset-rules.sh [--status|--recover]`; changes firewall state and can block traffic. Review configured interface, ports, and allowlist first. |
| [`ssh-subnet-auto-ban.sh`](./ssh-subnet-auto-ban.sh) | Aggregate Fail2Ban SSH bans into IPv4 `/24` blocks using ipset/iptables, with a whitelist and a per-run subnet cap. | Run as root after reviewing jail, whitelist, and firewall settings; it can block entire subnets. |

### Proxy tools

| Script | Function | Typical use and impact |
| --- | --- | --- |
| [`auto-proxy.sh`](./auto-proxy.sh) | Bash environment helper that probes SOCKS5 at `127.0.0.1:10808` first, then HTTP at `127.0.0.1:8118`, then direct connectivity. | `source ./auto-proxy.sh` in the current Bash shell; exports or clears proxy variables in that shell. |
| [`proxy.sh`](./proxy.sh) | Minimal proxy environment snippet using `http://127.0.0.1:20172`. | `source ./proxy.sh`; affects only the current shell and assumes a local proxy is listening at that address. |
| [`proxy_annotated.sh`](./proxy_annotated.sh) | Annotated interactive proxy manager with start/stop, dependency/status reporting, and environment cleanup actions. | `bash proxy_annotated.sh`; selected actions may install dependencies or edit proxy configuration. |
| [`smart-proxy.sh`](./smart-proxy.sh) | Interactive proxy manager for SOCKS5/HTTP endpoints. Compares saved proxy intent with current-shell variables, prompts before repairing drift, verifies endpoint reachability, and supports editing endpoints and the probe URL. Supports shared `/etc/proxy/smart-proxy.conf` when writable through `sudo`, otherwise a per-user config. | `source ./smart-proxy.sh` to apply environment changes to the current shell, or `bash ./smart-proxy.sh` for a menu in a child shell; accepts no operational flags. It does not manage proxy services or host networking. |
| [`proxy_bridge.sh`](./proxy_bridge.sh) | Configure Privoxy as an HTTP bridge to local SOCKS5 `127.0.0.1:10808`, set login-shell/wget proxy settings, and check or repair config/service/listener/connectivity drift. | `sudo bash proxy_bridge.sh`; choose configure/repair, check, or exit. Configuration backups and rollback on failure are included. |

### Installers and application setup

| Script | Function | Typical use and impact |
| --- | --- | --- |
| [`LLM-installer.sh`](./LLM-installer.sh) | Install AnythingLLM Desktop from its Linux AppImage and create an AppArmor profile where applicable. | `sh LLM-installer.sh`; requires the AppImage and system package/AppArmor tools; installs application/profile files. |
| [`Xsw-install.sh`](./Xsw-install.sh) | Interactive unified installer for Xray, sing-box, TUIC, Hysteria2, and WordPress; supports systemd or Docker Compose and ACME certificates. | `sudo bash Xsw-install.sh`; requires domains/ports and possibly Cloudflare credentials; installs services and web/database components. |
| [`Xsw-install_v5.sh`](./Xsw-install_v5.sh) | Advanced v5 unified proxy stack installer with systemd/Docker deployment, ACME, Nginx SNI routing, and multi-inbound options. | `sudo bash Xsw-install_v5.sh`; interactive and makes broad service/configuration changes. |
| [`wordpress.sh`](./wordpress.sh) | Legacy one-click WordPress setup integrated with V2Ray/Xray-related components and a web stack. | `sudo bash wordpress.sh`; installs/configures services and should be treated as a legacy installer. |
| [`acme.sh`](./acme.sh) | Interactive acme.sh certificate helper for installing/updating acme.sh, issuing single-domain or wildcard certificates, and choosing a CA. | `bash acme.sh`; HTTP validation needs reachable port 80; Cloudflare DNS mode needs API credentials. |
| [`docker.sh`](./docker.sh) | Install Docker CE from a Tsinghua-mirrored CentOS/Yum repository and enable/restart Docker. | Run as root on a compatible Yum host; replaces the Docker repo file and changes package/service state. |
| [`get-docker.sh`](./get-docker.sh) | Docker upstream convenience installer that detects a supported distribution, configures repositories, and installs Docker Engine. | `sudo sh get-docker.sh --dry-run` to inspect; normal execution installs packages and starts Docker. Review upstream script caveats first. |
| [`install-docker-compose.sh`](./install-docker-compose.sh) | Download and install Docker Compose v2.26.0 for x86_64/aarch64 into `/usr/local/bin/docker-compose`. | `bash install-docker-compose.sh`; requires curl and sudo/root; writes a system binary. |
| [`set_docker_mirror.sh`](./set_docker_mirror.sh) | Interactive Docker registry mirror manager; adds built-in/custom addresses, removes selected entries, or compares Docker's active mirror list with `daemon.json` and reapplies on drift. Preserves other settings, validates config, backs up the old file, and restores it if restart or verification fails. | Run `sudo bash set_docker_mirror.sh` with no arguments. Supports systemd, OpenRC, or `service` with Docker and Python 3 or jq. Self-heal/reconfiguration requires confirmation because it restarts Docker; does not install packages. |
| [`ollama_pull.sh`](./ollama_pull.sh) | Check Ollama service/model state and pull/run the configured model with retry and timeout handling (currently `qwen2.5:14b`). | `bash ollama_pull.sh`; requires Ollama installed/running and sufficient disk, memory, and network capacity. |
| [`http_server_nc.sh`](./http_server_nc.sh) | Continuously serve a minimal static HTTP response over netcat on TCP 443. | `sudo bash http_server_nc.sh`; requires nc and an unused privileged port; this is plain HTTP, not HTTPS/TLS. |

### Database, Docker, and system repair utilities

| Script | Function | Typical use and impact |
| --- | --- | --- |
| [`mysql-backup-restore.sh`](./mysql-backup-restore.sh) | Interactive MySQL/MariaDB full-database or selected-database backup and restore. | `bash mysql-backup-restore.sh`; requires database client/dump tools and credentials; restore overwrites database contents. |
| [`docker-remove-ghost-containers-1.sh`](./docker-remove-ghost-containers-1.sh) | Find Docker container records that appear in `docker ps -a` but cannot be inspected; audit-only by default, with an explicit delete/quarantine mode. | `sudo bash docker-remove-ghost-containers-1.sh` to audit; `--delete` changes Docker metadata and may require daemon recovery. |
| [`apply_utillinux_deb.sh`](./apply_utillinux_deb.sh) | Apply selected files from a bundled Debian 12 util-linux package, backing up existing files for recovery. | Run as root from the directory containing the exact `.deb`; architecture/version must match the host. |
| [`fake-util-fix.sh`](./fake-util-fix.sh) | Offline dpkg workaround for a util-linux/util-linux-extra package conflict using a locally constructed compatibility package. | Debian-family root-only repair; changes dpkg package state and can leave package metadata inconsistent. Use only for the specific diagnosed conflict. |
| [`fix-util.sh`](./fix-util.sh) | Older offline fake-package workaround for util-linux dependency conflicts. | Root-only, destructive package-database repair; prefer package-manager recovery and use only after reviewing the exact host state. |
| [`restore-util-tools.sh`](./restore-util-tools.sh) | Restore selected util-linux executables by downloading/extracting a Debian package or copying a supplied remote tarball. | Run as root only on a compatible Debian-family system; writes binaries under `/usr/bin` and requires verifying package provenance/architecture. |
| [`restore_lastb.sh`](./restore_lastb.sh) | Attempt to restore `last`/`lastb`, reinstall util-linux, and back up/recreate `/var/log/btmp`; may install accounting tools. | Debian 13-oriented root repair; modifies package state and authentication accounting logs. Keep the generated btmp backup. |
| [`fix_fcitx5.sh`](./fix_fcitx5.sh) | Install Fcitx5 packages and write input-method environment variables to the user's `~/.xprofile`. | `bash fix_fcitx5.sh`; uses apt/sudo and replaces `.xprofile`, so preserve any custom content first. |
| [`fix_genmon_edge.sh`](./fix_genmon_edge.sh) | Create/update an XFCE Genmon helper to display the `edge0` address and adjust the related desktop/service integration. | Run in the XFCE host with sudo; writes under `/usr/local/bin` or `/usr/share` and interacts with `edge.service`. |

### SSH and network helpers

| Script | Function | Typical use and impact |
| --- | --- | --- |
| [`ssh_forward_manager.sh`](./ssh_forward_manager.sh) | Interactive SSH forwarding manager with read-only check, saved-intent comparison and confirmed self-heal, enable/disable, validated restore, SELinux options, interface reporting, logs, and JSON output. Supports systemd, OpenRC, and `service`; backs up `sshd_config`, validates it with `sshd -t`, and attempts rollback if restart or verification fails. | Run `bash ssh_forward_manager.sh` with no arguments; choose an action from the menu. Changes require confirmation and may restart SSH or alter optional SELinux settings. The forwarding intent is stored as `forwarding.intent` under the backup directory; without an intent, checks report status but do not self-heal. Test with mocked commands before host use. |
| [`ssh-proxy.sh`](./ssh-proxy.sh) | Interactive Lite/Pro SSH SOCKS proxy manager. Preserves key detection, BatchMode/password fallback, optional `ssh-copy-id`, background tunnel management, systemd template/watchdog, environment cleanup, and package maintenance. Adds a per-configuration status check and confirmed repair; Lite uses portable OpenSSH client tools, while Pro requires systemd and key based noninteractive SSH authentication. The opted in watchdog checks the tunnel and SOCKS connectivity every minute and restarts a failed Pro service. | Run `bash ssh-proxy.sh` with no operational flags. The status check compares the selected configuration's tunnel process and, when available, its Pro service/timer. It does not change the host during menu refresh. Review Pro's generated units before enabling; safe simulation can use `SSH_PROXY_CONFIG_DIR`, `SSH_PROXY_LOG_DIR`, `SSH_PROXY_SYSTEMD_DIR`, and `SSH_PROXY_WATCHDOG_BIN` overrides. |

When adding a script, update this catalog with its purpose, invocation,
dependencies, files/services/network state it can change, validation, and
rollback guidance. Versioned scripts are kept as separate entries because
their behavior and compatibility may differ.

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
