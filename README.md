# sh-tools / Linux 管理工具集

Reusable shell utilities for Linux administration and operations.
用于 Linux 系统管理与运维的可复用 Shell 工具集。

## Scripts / 脚本目录

The catalog below covers every `.sh` file currently present in this directory.
Each entry describes its main function, normal invocation, and operational
impact. Scripts that install packages, edit system files, change firewall or
network state, or scan remote targets should be reviewed for the target host
before use.
下表列出本目录中的 Shell 脚本，并说明其功能、常见用法及运行影响。安装软件、修改系统文件、防火墙或网络状态，以及扫描远程目标的脚本，使用前应结合目标主机情况审查。

New or modified network configuration scripts must provide interactive status
detection and a verified, idempotent self-heal path. See [AGENTS.md](./AGENTS.md)
for the maintenance rules applied to future scripts.
新增或修改网络配置脚本时，必须提供交互式状态检查及经过验证、可重复执行的自愈流程。未来脚本的维护规则见 [AGENTS.md](./AGENTS.md)。

| Script / 脚本 | Function / 功能 | Typical use and impact / 典型用法与影响 |
| --- | --- | --- |
| **Host checks and reports / 主机检查与报告** |  |  |
| [`compliance_check.sh`](./compliance_check.sh) | Read-only Linux host security checks mapped to GB/T 22239-2019; produces a Markdown report and supports interactive or selected-area runs.<br><strong>中文：</strong>只读执行 Linux 主机安全检查，按 GB/T 22239-2019 条款映射并生成 Markdown 报告；支持交互式选择检查范围。 | `sh compliance_check.sh --help`; root improves coverage. Writes a report only; it is an aid, not a compliance certification.<br><strong>中文：</strong>`sh compliance_check.sh --help`；root 权限可提高检查覆盖率。只写入报告；结果仅供参考，不构成合规认证。 |
| [`journald-retention.sh`](./journald-retention.sh) | Interactive status, preview, and apply menu for bounded journald retention (`SystemMaxUse=4G`, `MaxRetentionSec=90day`).<br><strong>中文：</strong>通过交互菜单检查、预览和应用 journald 日志保留上限（`SystemMaxUse=4G`、`MaxRetentionSec=90day`）。 | `sudo bash journald-retention.sh`; applying backs up an existing managed drop-in, restarts journald, and verifies the result. No operational CLI flags; no journal vacuum/deletion.<br><strong>中文：</strong>运行 `sudo bash journald-retention.sh`；应用时备份已有受管配置、重启 journald 并验证结果。不接受操作参数，不清理或删除日志。 |
| [`host-ops-menu.sh`](./host-ops-menu.sh) | Interactive SSH fleet menu for connectivity and host status, selectable package previews/installs (auditd/libraries, PAM pwquality, neofetch, tcpdump, traceroute, arping, cron, nmap, netdiscover), and journald retention. Package managers are detected at runtime (APT, DNF, YUM, Zypper, APK); unsupported distro/package combinations stop before installation. Auditd service startup is detected across systemd, OpenRC, and SysV. No system-wide upgrade is performed.<br><strong>中文：</strong>通过 SSH 交互管理主机连通性和状态，选择预览/安装 auditd/审计库、PAM 密码质量模块、neofetch、tcpdump、traceroute、arping、cron、nmap、netdiscover，并预览/应用 journald 保留策略。运行时检测 APT、DNF、YUM、Zypper、APK；发行版或包名映射不受支持时会在安装前停止。auditd 服务兼容检测 systemd、OpenRC、SysV；不会执行全系统升级。 | `bash host-ops-menu.sh` with no operational flags; choose all `10.100.10.100–170`, ping responders, recorded completed hosts, or a custom subset. Select one or more package groups interactively, preview first, then type `INSTALL` before any host changes. Root key-based SSH is required. Network checks report unsafe repairs without changing routes.<br><strong>中文：</strong>运行 `bash host-ops-menu.sh`，不带操作参数；可选 `10.100.10.100–170` 全段、ping 响应主机、记录中已完成主机或自定义子集。可交互选择一个或多个软件组，先预览，执行时还需输入 `INSTALL` 确认。需要 root SSH 密钥登录。网络检查会报告无法安全修复的项目，不会修改路由。 |
| [`process.sh`](./process.sh) | Inspect a process by name or PID, including resource use, network sockets, and available cgroup limits.<br><strong>中文：</strong>按进程名或 PID 检查进程，包括资源使用、网络套接字及可用的 cgroup 限制。 | `bash process.sh <name-or-pid>`; primarily diagnostic and read-only; root may reveal more process details.<br><strong>中文：</strong>使用 `bash process.sh <name-or-pid>`；主要用于诊断和只读检查；root 权限可能显示更多进程信息。 |
| [`proxy-prot-check.sh`](./proxy-prot-check.sh) | Interactive local, LAN, or custom IPv4 port checks; uses nmap when available, otherwise nc/xargs, and saves logs.<br><strong>中文：</strong>交互式检查本机、局域网或自定义 IPv4 端口；优先使用 nmap，否则使用 nc/xargs，并保存日志。 | `bash proxy-prot-check.sh`; scan only authorized targets. Limits a target list/CIDR to 4096 addresses and parallelism to 256.<br><strong>中文：</strong>使用 `bash proxy-prot-check.sh`；仅扫描获准目标。目标列表/CIDR 最多 4096 个地址，并发数最多 256。 |
| [`nmap_multi_scan.sh`](./nmap_multi_scan.sh) | Run TCP port discovery, service-version detection, and selected HTTP discovery scripts for one IP or hostname.<br><strong>中文：</strong>对单个 IP 或主机名进行 TCP 端口发现、服务版本检测及选定的 HTTP 探测。 | `sudo bash nmap_multi_scan.sh <authorized-IP-or-hostname>`; requires nmap and writes multiple formats under `./nmap_results/`.<br><strong>中文：</strong>使用 `sudo bash nmap_multi_scan.sh <authorized-IP-or-hostname>`；需要 nmap，并在 `./nmap_results/` 写入多种格式的结果。 |
| [`ssh-fail-log.sh`](./ssh-fail-log.sh) | Interactive failed-SSH-login report with recent records, IPv4/IPv6 source ranking, OS/log/tool status, and SSH service detection via systemd, OpenRC, or `service`.<br><strong>中文：</strong>交互式生成 SSH 失败登录报告，包括近期记录、IPv4/IPv6 来源排行、系统/日志/工具状态，并通过 systemd、OpenRC 或 `service` 检测 SSH 服务。 | `bash ssh-fail-log.sh`; reads `/var/log/btmp` by default (`SSH_FAIL_LOG_FILE` can select another path). Optional `lastb` installation and missing-log initialization require explicit confirmation; it does not change SSH service or network settings.<br><strong>中文：</strong>使用 `bash ssh-fail-log.sh`；默认读取 `/var/log/btmp`，可用 `SSH_FAIL_LOG_FILE` 指定路径。安装 `lastb` 或初始化缺失日志前会要求确认；不会修改 SSH 服务或网络设置。 |
| [`openssh-gmt0129-lab.sh`](./openssh-gmt0129-lab.sh) | Interactive Debian/Ubuntu lab bootstrap that checks host state, optionally installs build dependencies, verifies an upstream OpenSSH release signature, and installs a vanilla baseline under `/opt/openssh-gmt0129-lab` without replacing system SSH or creating a service.<br><strong>中文：</strong>Debian/Ubuntu 交互式实验环境脚本，可检查状态、经确认安装构建依赖、验证上游 OpenSSH 签名，并将原版基线隔离安装到 `/opt/openssh-gmt0129-lab`；不会替换系统 SSH 或创建服务。 | Run `sudo bash openssh-gmt0129-lab.sh` with no arguments. This is only an isolated build baseline and does not implement or enable GM/T 0129; identify and review a compatible protocol implementation before proceeding to a GM SSH server/client test.<br><strong>中文：</strong>使用 `sudo bash openssh-gmt0129-lab.sh`，不带参数。此脚本只构建隔离的上游基线，不实现或启用 GM/T 0129；继续进行国密 SSH 客户端/服务端测试前，必须先确定并审查兼容的协议实现。 |
| [`ssh-manager.sh`](./ssh-manager.sh) | Interactive network/SSH administration and reporting wrapper that embeds bridge and SSH-forwarding tools.<br><strong>中文：</strong>交互式网络/SSH 管理与报告入口，集成网桥和 SSH 转发工具。 | `sudo bash ssh-manager.sh`; some menu actions modify host security/network settings. Review each selected action and its report/backup path.<br><strong>中文：</strong>使用 `sudo bash ssh-manager.sh`；部分菜单操作会修改主机安全或网络设置。请先检查所选操作及报告/备份路径。 |
| **Network, bridge, and firewall / 网络、网桥与防火墙** |  |  |
| [`network_config_wizard.sh`](./network_config_wizard.sh) | Interactive NetworkManager IPv4 and Wi-Fi setup for Ethernet or wireless interfaces; supports DHCP/static addressing, safe preview, and checking/reactivating a saved connection when live state drifts.<br><strong>中文：</strong>交互式配置 NetworkManager 管理的以太网或无线网卡 IPv4/Wi-Fi；支持 DHCP/静态地址、安全预览，以及检测实时状态漂移后重新激活已保存连接。 | Run `sudo bash network_config_wizard.sh` with no arguments; choose Configure, Preview, or Check and self-heal. Applying settings can briefly interrupt the selected interface.<br><strong>中文：</strong>使用 `sudo bash network_config_wizard.sh` 且不带参数；从菜单选择配置、预览、检查或自愈。应用设置可能短暂中断所选网卡。 |
| [`route.sh`](./route.sh) | Interactive route/NAT setup for `n2n0` to `enp111s0` and `10.100.10.0/24`; supports iptables (including nft backend) or native nftables, with rule/forwarding checks and idempotent self-heal.<br><strong>中文：</strong>交互式设置 `n2n0` 到 `enp111s0` 及 `10.100.10.0/24` 的路由/NAT；支持 iptables（含 nft 后端）或原生 nftables，并检查规则/转发状态及幂等自愈。 | Run `sudo bash route.sh` with no arguments; choose apply/remove, preview, check, or self-heal. Requires `ip`, `sysctl`, and either `iptables` or `nft`; warns when firewalld is active. Changes are runtime-only and do not persist across reboot.<br><strong>中文：</strong>使用 `sudo bash route.sh` 且不带参数；从菜单选择应用/移除、预览、检查或自愈。需要 `ip`、`sysctl` 及 `iptables` 或 `nft`；firewalld 运行时会提示。规则仅在当前运行期生效，不跨重启保留。 |
| [`port.sh`](./port.sh) | Add, remove, or list firewalld rich rules for TCP ports from a source subnet.<br><strong>中文：</strong>添加、删除或列出来源子网限定的 firewalld TCP 端口 rich rule。 | `sudo bash port.sh list`; `open <CIDR> <port...>` or `close <CIDR> <port...>` changes permanent rules and reloads firewalld.<br><strong>中文：</strong>使用 `sudo bash port.sh list` 列出规则；`open <CIDR> <port...>` 或 `close <CIDR> <port...>` 会修改永久规则并重载 firewalld。 |
| [`smart-bridge.sh`](./smart-bridge.sh) | Interactive bridge/VLAN setup with NetworkManager and legacy `ifcfg`/network-service paths; checks and reactivates bridge and direct-VLAN NetworkManager profiles. The NetworkManager path works across supported Linux families; the legacy path targets RHEL/openEuler-style `ifcfg` systems.<br><strong>中文：</strong>交互式配置 NetworkManager 或传统 `ifcfg`/network-service 网桥与 VLAN；可检查并重新激活网桥和直连 VLAN 的 NetworkManager 配置。NetworkManager 方式适用于支持该工具的 Linux 系统，传统方式面向 RHEL/openEuler 类 `ifcfg` 系统。 | `sudo bash smart-bridge.sh`; choose Configure, Check, Repair, Uninstall, or Exit. Network changes can disconnect the host.<br><strong>中文：</strong>使用 `sudo bash smart-bridge.sh`；菜单提供配置、检查、修复、卸载和退出。网络变更可能导致主机断连。 |
| [`smart-bridge-final.sh`](./smart-bridge-final.sh) | Interactive Bridge/VLAN manager: configure direct VLAN or bridge-on-VLAN, inspect current connections, or reactivate Bridge, bridge VLAN, and direct VLAN profiles. Works on Linux distributions using NetworkManager (`nmcli`), with `systemd` or the `service` command for service detection.<br><strong>中文：</strong>交互式网桥/VLAN 管理：配置直连 VLAN 或 VLAN 上的网桥、查看现有连接，或重新激活网桥及 VLAN 配置。适用于使用 NetworkManager (`nmcli`) 的 Linux 系统，并通过 systemd 或 `service` 检测服务。 | `sudo bash smart-bridge-final.sh`; choose Configure, Check, Repair, or Exit from the menu. Configuration backs up matching legacy ifcfg files and may interrupt networking.<br><strong>中文：</strong>使用 `sudo bash smart-bridge-final.sh`；从菜单选择配置、检查、修复或退出。会备份匹配的传统 ifcfg 文件，网络配置变更可能中断连接。 |
| [`oe-bridge-ssh-suite_v3_4.sh`](./oe-bridge-ssh-suite_v3_4.sh) | Current integrated suite for bridge/VLAN, SSH forwarding, SELinux, deployment tools, preflight checks, and execution reporting. The sing-box installer selects official Debian/RPM assets by architecture, validates and backs up configuration, and its status menu prompts before restarting only when the saved checksum matches. Saved shell configuration is read only from a root-owned mode-600 regular file; failed service verification triggers a stop attempt.<br><strong>中文：</strong>集成网桥/VLAN、SSH 转发、SELinux、部署工具、预检和执行报告。sing-box 安装器按架构选择官方 Debian/RPM 包，校验并备份配置；仅在已保存校验值匹配时，状态菜单才询问是否重启服务。只从 root 所有、权限为 600 的普通文件读取保存配置；服务验证失败时会尝试停止本次启动的服务。 | `sudo bash oe-bridge-ssh-suite_v3_4.sh`; interactive, privileged, and may alter network or system services depending on the chosen module. Older v3.1/v3.2 copies were removed.<br><strong>中文：</strong>使用 `sudo bash oe-bridge-ssh-suite_v3_4.sh`；交互式运行，需要特权，具体菜单操作可能修改网络或系统服务。旧版 v3.1/v3.2 副本已清理。 |
| [`ipset-rules.sh`](./ipset-rules.sh) | SSH/scanner defense using ipset and iptables, including IPv4/IPv6 rule handling, thresholds, timed bans, and status/recovery actions.<br><strong>中文：</strong>使用 ipset 和 iptables 防护 SSH/扫描器流量，包含 IPv4/IPv6 规则、阈值、定时封禁及状态/恢复操作。 | `sudo bash ipset-rules.sh [--status&#124;--recover]`; changes firewall state and can block traffic. Review configured interface, ports, and allowlist first.<br><strong>中文：</strong>使用 `sudo bash ipset-rules.sh [--status&#124;--recover]`；会修改防火墙，可能阻断流量。操作前检查接口、端口和白名单。 |
| [`ssh-subnet-auto-ban.sh`](./ssh-subnet-auto-ban.sh) | Aggregate Fail2Ban SSH bans into IPv4 `/24` blocks using ipset/iptables, with a whitelist and a per-run subnet cap.<br><strong>中文：</strong>将 Fail2Ban 的 SSH 封禁汇总为 IPv4 `/24` 网段封禁，使用白名单并限制每次处理的网段数量。 | Run as root after reviewing jail, whitelist, and firewall settings; it can block entire subnets.<br><strong>中文：</strong>以 root 运行前先检查 jail、白名单和防火墙设置；脚本可能封锁整个子网。 |
| **Proxy tools / 代理工具** |  |  |
| [`auto-proxy.sh`](./auto-proxy.sh) | Bash environment helper that probes SOCKS5 at `127.0.0.1:10808` first, then HTTP at `127.0.0.1:8118`, then direct connectivity.<br><strong>中文：</strong>Bash 代理环境辅助脚本，依次探测 SOCKS5 `127.0.0.1:10808`、HTTP `127.0.0.1:8118` 和直连。 | `source ./auto-proxy.sh` in the current Bash shell; exports or clears proxy variables in that shell.<br><strong>中文：</strong>在当前 Bash shell 中运行 `source ./auto-proxy.sh`；会在当前 shell 设置或清除代理环境变量。 |
| [`proxy.sh`](./proxy.sh) | Minimal proxy environment snippet using `http://127.0.0.1:20172`.<br><strong>中文：</strong>简易代理环境片段，使用 `http://127.0.0.1:20172`。 | `source ./proxy.sh`; affects only the current shell and assumes a local proxy is listening at that address.<br><strong>中文：</strong>运行 `source ./proxy.sh`；只影响当前 shell，并假设本地该地址已有代理监听。 |
| [`proxy_annotated.sh`](./proxy_annotated.sh) | Annotated interactive proxy manager with start/stop, dependency/status reporting, and environment cleanup actions.<br><strong>中文：</strong>带注释的交互式代理管理器，支持启停、依赖/状态报告及清理环境变量。 | `bash proxy_annotated.sh`; selected actions may install dependencies or edit proxy configuration.<br><strong>中文：</strong>使用 `bash proxy_annotated.sh`；所选操作可能安装依赖或修改代理配置。 |
| [`smart-proxy.sh`](./smart-proxy.sh) | Interactive proxy manager for SOCKS5/HTTP endpoints. Compares saved proxy intent with current-shell variables, prompts before repairing drift, verifies endpoint reachability, and supports editing endpoints and the probe URL. Supports shared `/etc/proxy/smart-proxy.conf` when writable through `sudo`, otherwise a per-user config.<br><strong>中文：</strong>交互式 SOCKS5/HTTP 代理管理器。比较已保存意图与当前 shell 变量，确认后修复漂移、验证端点连通性，并支持编辑端点和探测 URL。可共享使用 `/etc/proxy/smart-proxy.conf`，否则使用用户配置。 | `source ./smart-proxy.sh` to apply environment changes to the current shell, or `bash ./smart-proxy.sh` for a menu in a child shell; accepts no operational flags. It does not manage proxy services or host networking.<br><strong>中文：</strong>使用 `source ./smart-proxy.sh` 将环境更改应用于当前 shell，或使用 `bash ./smart-proxy.sh` 在子 shell 打开菜单；不接受操作参数。不管理代理服务或主机网络。 |
| [`proxy_bridge.sh`](./proxy_bridge.sh) | Configure Privoxy as an HTTP bridge to local SOCKS5 `127.0.0.1:10808`, set login-shell/wget proxy settings, and check or repair config/service/listener/connectivity drift.<br><strong>中文：</strong>将 Privoxy 配置为到本地 SOCKS5 `127.0.0.1:10808` 的 HTTP 桥接，设置登录 shell/wget 代理，并检查或修复配置、服务、监听及连通性漂移。 | `sudo bash proxy_bridge.sh`; choose configure/repair, check, or exit. Configuration backups and rollback on failure are included.<br><strong>中文：</strong>使用 `sudo bash proxy_bridge.sh`；从菜单选择配置/修复、检查或退出。包含配置备份和失败回滚。 |
| **Installers and application setup / 安装器与应用配置** |  |  |
| [`LLM-installer.sh`](./LLM-installer.sh) | Install AnythingLLM Desktop from its Linux AppImage and create an AppArmor profile where applicable.<br><strong>中文：</strong>从 Linux AppImage 安装 AnythingLLM Desktop，并在适用系统上创建 AppArmor 配置。 | `sh LLM-installer.sh`; requires the AppImage and system package/AppArmor tools; installs application/profile files.<br><strong>中文：</strong>使用 `sh LLM-installer.sh`；需要 AppImage 及系统包/AppArmor 工具，会写入应用和配置文件。 |
| [`Xsw-install.sh`](./Xsw-install.sh) | Interactive unified installer for Xray, sing-box, TUIC, Hysteria2, and WordPress; supports systemd or Docker Compose and ACME certificates. Checks Xray/sing-box/Compose configuration before launch, verifies each selected service/container, and rolls back newly started components on failure. Status accepts deployment intent only from a root-owned mode-600 regular file and rejects unknown component names.<br><strong>中文：</strong>交互式统一安装 Xray、sing-box、TUIC、Hysteria2 和 WordPress；支持 systemd、Docker Compose 及 ACME 证书。部署前检查 Xray/sing-box/Compose 配置，逐项验证所选服务/容器，失败时回滚本次启动的组件。状态检查只读取 root 所有、权限为 600 的普通部署意图文件，并拒绝未知组件名。 | `sudo bash Xsw-install.sh`; interactive Linux installer; supports APT, DNF, YUM, and Zypper where package names are mapped; requires domains/ports and possibly Cloudflare credentials. See [Chinese guide](./README.zh-CN.md#xsw-installsh).<br><strong>中文：</strong>使用 `sudo bash Xsw-install.sh`；交互式 Linux 安装器，运行时探测 APT、DNF、YUM、Zypper 并映射已知包名；需要域名/端口，部分证书模式需要 Cloudflare 凭据。详见[中文指南](./README.zh-CN.md#xsw-installsh)。 |
| [`Xsw-install_v5.sh`](./Xsw-install_v5.sh) | Advanced v5 unified proxy stack installer with interactive status/self-heal, ACME, Nginx SNI routing, Xray/sing-box multi-inbounds, WordPress, and TUIC/Hysteria2 Docker Compose. Saves intended components and a checksum manifest; prompts before starting drifted services and avoids overwriting changed generated config. Saved shell configuration is read only from a root-owned mode-600 regular file; failed service verification triggers a stop attempt.<br><strong>中文：</strong>高级 v5 统一代理栈安装器，支持交互式状态检查/自愈、ACME、Nginx SNI 路由、Xray/sing-box 多入站、WordPress、TUIC/Hysteria2 Docker Compose。保存部署意图与校验清单；启动漂移服务前会询问，并避免覆盖已修改的生成配置。只从 root 所有、权限为 600 的普通文件读取保存配置；服务验证失败时会尝试停止本次启动的服务。 | `sudo bash Xsw-install_v5.sh`; interactive, Linux package manager detected at runtime; system service deployment requires systemd. sing-box package auto-install supports Debian/RPM families on x86_64/aarch64; see the [Chinese guide](./README.zh-CN.md#xsw-install_v5sh).<br><strong>中文：</strong>使用 `sudo bash Xsw-install_v5.sh`；交互式运行，系统包管理器运行时检测；系统服务部署要求 systemd。sing-box 自动安装支持 x86_64/aarch64 的 Debian/RPM 系，详见[中文指南](./README.zh-CN.md#xsw-install_v5sh)。 |
| [`wordpress.sh`](./wordpress.sh) | Interactive WordPress installer with standalone/full-stack menus, runtime APT/DNF/YUM/Zypper/APK and systemd/OpenRC detection, repository-current PHP (refuses PHP below 8.3), MariaDB/MySQL (refuses versions below WordPress's recommended baseline), experimental PostgreSQL with the pinned PG4WP v3 adapter, and optional sing-box/Mihomo packages. PG4WP upstream lists tests only through WordPress 6.5.3/6.4.3; current WordPress compatibility is unverified. It refuses to overwrite existing site/config files, limits database users to localhost, protects `wp-config.php`, validates Nginx config before reload, and records managed config checksums. Existing loopback-only V2Ray/Xray WebSocket can share HTTPS by path without rewriting its config; sing-box/Mihomo do not get public inbounds automatically.<br><strong>中文：</strong>交互式 WordPress 安装器，提供独立/完整安装菜单，运行时检测 APT/DNF/YUM/Zypper/APK 与 systemd/OpenRC，使用软件源当前 PHP（低于 8.3 时拒绝部署）、MariaDB/MySQL（低于 WordPress 推荐版本时拒绝部署）、固定 PG4WP v3 适配器的实验性 PostgreSQL 接入及可选 sing-box/Mihomo 软件包。PG4WP 上游仅列出 WordPress 6.5.3/6.4.3 测试结果，当前 WordPress 兼容性未验证。脚本拒绝覆盖既有站点/配置，数据库用户仅限本机，保护 `wp-config.php`，Nginx 重载前校验配置并记录受管配置指纹。现有仅监听回环地址的 V2Ray/Xray WebSocket 可按路径复用 HTTPS，且不改写原配置；sing-box/Mihomo 不会自动创建公网入站。 | `sudo bash wordpress.sh` with no operational flags. Proxy packages are installed only from configured repositories. HTTPS requires an existing certificate/key. PostgreSQL uses PG4WP v3 from its upstream tag and is experimental; upstream documents tests only through WordPress 6.5.3/6.4.3, so compatibility with current WordPress is unverified. No uninstall action deletes site or database data.<br><strong>中文：</strong>使用 `sudo bash wordpress.sh`，不带操作参数。代理软件仅从已配置软件源安装。HTTPS 需要已有证书和私钥。PostgreSQL 使用上游固定标签 PG4WP v3，属于实验选项；上游仅记录到 WordPress 6.5.3/6.4.3 的测试，当前 WordPress 兼容性未验证。脚本没有删除站点或数据库数据的卸载操作。 |
| [`acme.sh`](./acme.sh) | Interactive acme.sh certificate helper for installing/updating acme.sh, issuing single-domain or wildcard certificates, and choosing a CA.<br><strong>中文：</strong>交互式 acme.sh 证书工具，可安装/更新 acme.sh、签发单域名或泛域名证书并选择 CA。 | `bash acme.sh`; HTTP validation needs reachable port 80; Cloudflare DNS mode needs API credentials.<br><strong>中文：</strong>使用 `bash acme.sh`；HTTP 验证需要公网可访问的 80 端口，Cloudflare DNS 模式需要 API 凭据。 |
| [`docker.sh`](./docker.sh) | Install Docker CE from a Tsinghua-mirrored CentOS/Yum repository and enable/restart Docker.<br><strong>中文：</strong>从清华镜像的 CentOS/Yum 仓库安装 Docker CE，并启用/重启 Docker 服务。 | Run as root on a compatible Yum host; replaces the Docker repo file and changes package/service state.<br><strong>中文：</strong>在兼容的 Yum 系主机上以 root 运行；会替换 Docker 仓库文件并修改软件包/服务状态。 |
| [`get-docker.sh`](./get-docker.sh) | Docker upstream convenience installer that detects a supported distribution, configures repositories, and installs Docker Engine.<br><strong>中文：</strong>Docker 上游便捷安装器，可检测支持的发行版、配置软件源并安装 Docker Engine。 | `sudo sh get-docker.sh --dry-run` to inspect; normal execution installs packages and starts Docker. Review upstream script caveats first.<br><strong>中文：</strong>使用 `sudo sh get-docker.sh --dry-run` 预览；正常运行会安装软件包并启动服务。请先审阅上游脚本说明。 |
| [`install-docker-compose.sh`](./install-docker-compose.sh) | Download and install Docker Compose v2.26.0 for x86_64/aarch64 into `/usr/local/bin/docker-compose`.<br><strong>中文：</strong>下载并安装 Docker Compose v2.26.0（x86_64/aarch64）到 `/usr/local/bin/docker-compose`。 | `bash install-docker-compose.sh`; requires curl and sudo/root; writes a system binary.<br><strong>中文：</strong>使用 `bash install-docker-compose.sh`；需要 curl 和 sudo/root 权限，会写入系统二进制文件。 |
| [`set_docker_mirror.sh`](./set_docker_mirror.sh) | Interactive Docker registry mirror manager; adds built-in/custom addresses, removes selected entries, or compares Docker's active mirror list with `daemon.json` and reapplies on drift. Preserves other settings, validates config, backs up the old file, and restores it if restart or verification fails.<br><strong>中文：</strong>交互式管理 Docker 镜像源：添加内置/自定义地址、删除地址，或比较 Docker 生效配置与 `daemon.json` 并修复漂移。保留其他设置，校验配置，备份旧文件，并在重启或验证失败时恢复。 | Run `sudo bash set_docker_mirror.sh` with no arguments. Supports systemd, OpenRC, or `service` with Docker and Python 3 or jq. Self-heal/reconfiguration requires confirmation because it restarts Docker; does not install packages.<br><strong>中文：</strong>使用 `sudo bash set_docker_mirror.sh` 且不带参数。支持 systemd、OpenRC 或 `service`，并需要 Docker 及 Python 3 或 jq。自愈/重配置需要确认，因为会重启 Docker；不会安装软件包。 |
| [`ollama_pull.sh`](./ollama_pull.sh) | Check Ollama service/model state and pull/run the configured model with retry and timeout handling (currently `qwen2.5:14b`).<br><strong>中文：</strong>检查 Ollama 服务/模型状态，并通过重试和超时机制拉取或运行配置的模型（当前为 `qwen2.5:14b`）。 | `bash ollama_pull.sh`; requires Ollama installed/running and sufficient disk, memory, and network capacity.<br><strong>中文：</strong>使用 `bash ollama_pull.sh`；要求已安装并运行 Ollama，且有足够的磁盘、内存和网络容量。 |
| [`http_server_nc.sh`](./http_server_nc.sh) | Continuously serve a minimal static HTTP response over netcat on TCP 443.<br><strong>中文：</strong>通过 netcat 在 TCP 443 上持续提供最简静态 HTTP 响应。 | `sudo bash http_server_nc.sh`; requires nc and an unused privileged port; this is plain HTTP, not HTTPS/TLS.<br><strong>中文：</strong>使用 `sudo bash http_server_nc.sh`；需要 nc 和未被占用的特权端口。提供的是明文 HTTP，不是 HTTPS/TLS。 |
| **Disk and storage tools / 磁盘与存储工具** |  |  |
| [`disk-setup-menu.sh`](./disk-setup-menu.sh) | Interactive menu combining the three disk workflows: encrypted LUKS1 setup, recovery of an existing encrypted disk, and plain ext4 disk setup. Shows an automatically detected default disk, allows manual device selection, handles `/dev/sdX`, NVMe, and MMC partition names, checks `mkfs.ext4`, and detects APT, DNF/YUM, Zypper, APK, or Pacman for dependencies.<br><strong>中文：</strong>交互菜单整合三个磁盘流程：LUKS1 加密盘初始化、已有加密盘恢复和普通 ext4 磁盘初始化。显示自动识别的默认磁盘并允许手动选择，兼容 `/dev/sdX`、NVMe 和 MMC 分区命名，检查 `mkfs.ext4` 结果，并检测 APT、DNF/YUM、Zypper、APK 或 Pacman 安装依赖。 | `sudo bash disk-setup-menu.sh` with no arguments. Formatting workflows erase the selected disk; review the selected device before confirming. Automatic unlock relies on the host's crypttab and initramfs integration.<br><strong>中文：</strong>运行 `sudo bash disk-setup-menu.sh`，不带操作参数。初始化流程会清除所选磁盘数据，确认前请核对设备；自动解锁依赖系统的 crypttab/initramfs 集成。 |
| **Database, Docker, and system repair utilities / 数据库、Docker 与系统修复工具** |  |  |
| [`mysql-backup-restore.sh`](./mysql-backup-restore.sh) | Interactive MySQL/MariaDB full-database or selected-database backup and restore.<br><strong>中文：</strong>交互式备份或恢复 MySQL/MariaDB 全部数据库或选定数据库。 | `bash mysql-backup-restore.sh`; requires database client/dump tools and credentials; restore overwrites database contents.<br><strong>中文：</strong>使用 `bash mysql-backup-restore.sh`；需要数据库客户端/转储工具和凭据；恢复操作会覆盖数据库内容。 |
| [`docker-remove-ghost-containers-1.sh`](./docker-remove-ghost-containers-1.sh) | Find Docker container records that appear in `docker ps -a` but cannot be inspected; audit-only by default, with an explicit delete/quarantine mode.<br><strong>中文：</strong>查找 `docker ps -a` 中存在但无法检查的 Docker 容器记录；默认仅审计，可明确选择删除/隔离模式。 | `sudo bash docker-remove-ghost-containers-1.sh` to audit; `--delete` changes Docker metadata and may require daemon recovery.<br><strong>中文：</strong>使用 `sudo bash docker-remove-ghost-containers-1.sh` 进行审计；`--delete` 会更改 Docker 元数据，并可能需要修复 daemon。 |
| [`apply_utillinux_deb.sh`](./apply_utillinux_deb.sh) | Apply selected files from a bundled Debian 12 util-linux package, backing up existing files for recovery.<br><strong>中文：</strong>从随附的 Debian 12 util-linux 软件包中应用选定文件，并备份现有文件以便恢复。 | Run as root from the directory containing the exact `.deb`; architecture/version must match the host.<br><strong>中文：</strong>在包含指定 `.deb` 的目录中以 root 运行；软件包架构和版本必须匹配主机。 |
| [`fake-util-fix.sh`](./fake-util-fix.sh) | Offline dpkg workaround for a util-linux/util-linux-extra package conflict using a locally constructed compatibility package.<br><strong>中文：</strong>针对 util-linux/util-linux-extra 软件包冲突的离线 dpkg 临时修复工具，使用本地构建的兼容软件包。 | Debian-family root-only repair; changes dpkg package state and can leave package metadata inconsistent. Use only for the specific diagnosed conflict.<br><strong>中文：</strong>仅供 Debian 系诊断确认后的 root 修复；会更改 dpkg 状态，可能导致包元数据不一致。 |
| [`fix-util.sh`](./fix-util.sh) | Older offline fake-package workaround for util-linux dependency conflicts.<br><strong>中文：</strong>较旧的 util-linux 依赖冲突离线伪包修复工具。 | Root-only, destructive package-database repair; prefer package-manager recovery and use only after reviewing the exact host state.<br><strong>中文：</strong>仅限 root，可能破坏软件包数据库；优先使用包管理器恢复，仅在审阅主机状态并确认对应冲突后使用。 |
| [`restore-util-tools.sh`](./restore-util-tools.sh) | Restore selected util-linux executables by downloading/extracting a Debian package or copying a supplied remote tarball.<br><strong>中文：</strong>通过下载/解包 Debian 软件包或复制提供的远程 tarball，恢复选定的 util-linux 可执行文件。 | Run as root only on a compatible Debian-family system; writes binaries under `/usr/bin` and requires verifying package provenance/architecture.<br><strong>中文：</strong>仅在兼容 Debian 系主机上以 root 运行；会写入 `/usr/bin`，需核对软件包来源和架构。 |
| [`restore_lastb.sh`](./restore_lastb.sh) | Attempt to restore `last`/`lastb`, reinstall util-linux, and back up/recreate `/var/log/btmp`; may install accounting tools.<br><strong>中文：</strong>尝试恢复 `last`/`lastb`、重装 util-linux，并备份/重建 `/var/log/btmp`；可能安装 accounting 工具。 | Debian 13-oriented root repair; modifies package state and authentication accounting logs. Keep the generated btmp backup.<br><strong>中文：</strong>面向 Debian 13 的 root 修复；会更改软件包状态和认证记账日志。请保留生成的 btmp 备份。 |
| [`fix_fcitx5.sh`](./fix_fcitx5.sh) | Install Fcitx5 packages and write input-method environment variables to the user's `~/.xprofile`.<br><strong>中文：</strong>安装 Fcitx5 软件包，并将输入法环境变量写入用户的 `~/.xprofile`。 | `bash fix_fcitx5.sh`; uses apt/sudo and replaces `.xprofile`, so preserve any custom content first.<br><strong>中文：</strong>使用 `bash fix_fcitx5.sh`；会使用 apt/sudo 并替换 `.xprofile`，请先备份自定义内容。 |
| [`fix_genmon_edge.sh`](./fix_genmon_edge.sh) | Create/update an XFCE Genmon helper to display the `edge0` address and adjust the related desktop/service integration.<br><strong>中文：</strong>创建/更新 XFCE Genmon 辅助程序以显示 `edge0` 地址，并调整相关桌面/服务集成。 | Run in the XFCE host with sudo; writes under `/usr/local/bin` or `/usr/share` and interacts with `edge.service`.<br><strong>中文：</strong>在 XFCE 主机上使用 sudo 运行；会写入 `/usr/local/bin` 或 `/usr/share`，并与 `edge.service` 交互。 |
| **SSH and network helpers / SSH 与网络辅助工具** |  |  |
| [`ssh_forward_manager.sh`](./ssh_forward_manager.sh) | Interactive SSH forwarding manager with read-only check, saved-intent comparison and confirmed self-heal, enable/disable, validated restore, SELinux options, interface reporting, logs, and JSON output. Supports systemd, OpenRC, and `service`; backs up `sshd_config`, validates it with `sshd -t`, and attempts rollback if restart or verification fails.<br><strong>中文：</strong>交互式 SSH 转发管理器，支持只读检查、已保存意图比对和确认后自愈、启用/停用、校验后恢复、SELinux 选项、接口报告、日志和 JSON 输出。支持 systemd、OpenRC、`service`；备份 `sshd_config`，用 `sshd -t` 校验，并在重启/验证失败时尝试回滚。 | Run `bash ssh_forward_manager.sh` with no arguments; choose an action from the menu. Changes require confirmation and may restart SSH or alter optional SELinux settings. The forwarding intent is stored as `forwarding.intent` under the backup directory; without an intent, checks report status but do not self-heal. Test with mocked commands before host use.<br><strong>中文：</strong>使用 `bash ssh_forward_manager.sh` 且不带参数，从菜单选择操作。修改前需要确认，可能重启 SSH 或调整可选 SELinux 设置。转发意图保存在备份目录下的 `forwarding.intent`；没有意图时只报告状态，不自愈。建议先用 mock 命令模拟。 |
| [`ssh-proxy.sh`](./ssh-proxy.sh) | Interactive Lite/Pro SSH SOCKS proxy manager. Preserves key detection, BatchMode/password fallback, optional `ssh-copy-id`, background tunnel management, systemd template/watchdog, environment cleanup, and package maintenance. Adds a per-configuration status check and confirmed repair; Lite uses portable OpenSSH client tools, while Pro requires systemd and key based noninteractive SSH authentication. The opted in watchdog checks the tunnel and SOCKS connectivity every minute and restarts a failed Pro service.<br><strong>中文：</strong>交互式 Lite/Pro SSH SOCKS 代理管理器，保留密钥检测、BatchMode/密码回退、可选 `ssh-copy-id`、后台隧道、systemd 模板/看护程序、环境清理和软件包维护。新增按配置检查和确认后修复；Lite 使用通用 OpenSSH 客户端工具，Pro 需要 systemd 和密钥式非交互 SSH。启用后看护程序每分钟检查隧道/SOCKS 连通性，并重启失效的 Pro 服务。 | Run `bash ssh-proxy.sh` with no operational flags. The status check compares the selected configuration's tunnel process and, when available, its Pro service/timer. It does not change the host during menu refresh. Review Pro's generated units before enabling; safe simulation can use `SSH_PROXY_CONFIG_DIR`, `SSH_PROXY_LOG_DIR`, `SSH_PROXY_SYSTEMD_DIR`, and `SSH_PROXY_WATCHDOG_BIN` overrides.<br><strong>中文：</strong>运行 `bash ssh-proxy.sh`，不带操作参数。状态检查比较所选配置的隧道进程及可用的 Pro 服务/定时器；菜单刷新不会修改主机。启用前检查生成的 Pro 单元；可用 `SSH_PROXY_CONFIG_DIR`、`SSH_PROXY_LOG_DIR`、`SSH_PROXY_SYSTEMD_DIR`、`SSH_PROXY_WATCHDOG_BIN` 做隔离模拟。 |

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

Copy `journald-retention.sh` to the target host, then use the interactive menu:

```bash
sudo bash journald-retention.sh
```

Choose status, preview, or apply from the menu. Applying requires typing
`APPLY` at the confirmation prompt and restarts `systemd-journald` only when
the effective settings differ from the desired policy.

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

For PostgreSQL deployments, `wordpress.sh` offers WordPress 6.5.3 and 6.4.3
(the versions PG4WP v3 lists as tested) plus the current WordPress release.
The two historical versions require an extra confirmation and are intended only
for isolated compatibility testing; use the current release for production,
though PG4WP has not verified that version upstream.

## Focused shell tests / Shell 脚本专项测试

Run `bash tests/host-ops-menu.test.sh` to exercise the fleet menu with local
mock commands. It covers Debian/Ubuntu APT previews, Fedora rejection, package
preview mappings for APT/DNF/YUM/Zypper/APK (including nmap and netdiscover),
systemd/OpenRC/SysV auditd paths, journald preview, successful apply, backup,
and rollback after a simulated restart failure. The test does not connect to
or modify real hosts.

## GM/T 0129 SSH interoperability lab

[`openssh-gmt0129-lab/`](./openssh-gmt0129-lab/) contains a pinned, interactive
build kit for the OpenSSH ShangMi patch and gmputty. It keeps both builds under
the lab directory and provides a loopback-only interoperability and forced
rekey test. The current result is an experimental interoperability prototype,
not a GM/T 0129 conformance claim; no device or ARM64 validation has been done.
See its [README](./openssh-gmt0129-lab/README.md) before running the build menu.

运行 `bash tests/host-ops-menu.test.sh`，通过本地模拟命令测试主机运维菜单。覆盖 Debian/Ubuntu APT 预览、拒绝 Fedora、APT/DNF/YUM/Zypper/APK 软件包预览映射（含 nmap、netdiscover）、systemd/OpenRC/SysV 的 auditd 路径、journald 预览、成功应用、备份及模拟重启失败后的回滚；不会连接或修改真实主机。
