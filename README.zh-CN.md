# sh-tools 中文文档

本文为 [sh-tools 脚本目录](./README.md)中近期维护的统一代理部署脚本和集成套件提供中文说明。目录脚本总览、其他工具的功能和影响范围见英文索引 [README.md](./README.md)。

## 脚本索引

| 脚本 | 功能 | 用法与影响 |
| --- | --- | --- |
| [Xsw-install_v5.sh](./Xsw-install_v5.sh) | 交互式部署 Xray、sing-box、TUIC、Hysteria2、WordPress 与 ACME，并提供状态检查和自愈菜单。 | `sudo bash Xsw-install_v5.sh`；部署会安装软件、写入配置并启动所选服务。详见下文。 |
| [Xsw-install.sh](./Xsw-install.sh) | 交互式统一部署 Xray、sing-box、TUIC、Hysteria2、WordPress 与 ACME，支持 systemd 或 Docker Compose。 | `sudo bash Xsw-install.sh`；部署会修改系统配置、服务和监听端口。详见下文。 |
| [oe-bridge-ssh-suite_v3_4.sh](./oe-bridge-ssh-suite_v3_4.sh) | 集成桥接/VLAN、SSH 转发、SELinux、部署辅助与状态报告；包含 sing-box 部署菜单。 | `sudo bash oe-bridge-ssh-suite_v3_4.sh`；具体操作按菜单选择，网络和服务操作可能影响主机。详见下文。 |
| [wordpress.sh](./wordpress.sh) | WordPress 独立/完整安装菜单，支持多包管理器、数据库选项和可选代理软件包。 | `sudo bash wordpress.sh`；安装前会显示数据库、域名和 HTTPS 证书选项。会安装软件并写入站点/Nginx 配置；不覆盖既有站点或代理配置。详见下文。 |
| [journald-retention.sh](./journald-retention.sh) | 交互式检查、预览和应用 journald 保留策略（4G/90 天）。 | `sudo bash journald-retention.sh`；应用前要求输入 `APPLY`，必要时备份配置、重启 journald 并验证；不清理或删除现有日志。 |
| [host-ops-menu.sh](./host-ops-menu.sh) | 通过 SSH 交互管理主机连通性与状态，预览/安装 audit/PAM 软件包，并预览/应用 journald 保留策略。 | `bash host-ops-menu.sh`，不带操作参数；可选 `10.100.10.100–170` 全段、ping 响应主机、记录中已完成主机或自定义子集。软件安装支持 Debian/Ubuntu APT，并运行时检测 systemd/OpenRC/SysV 管理 auditd；需要 root SSH 密钥登录。网络检查不自动改路由；缺少明确网关/接口时会提示无法安全自愈并保持现状。 |
| [openssh-gmt0129-lab.sh](./openssh-gmt0129-lab.sh) | Debian/Ubuntu 交互式国密 SSH 实验准备脚本：检查系统状态、经确认安装编译依赖、验证上游 OpenSSH 发布签名，并将原版基线隔离安装到 `/opt/openssh-gmt0129-lab`。 | `sudo bash openssh-gmt0129-lab.sh`，不带参数。当前只构建隔离的上游基线，不实现或启用 GM/T 0129；选定并审查协议实现后，才能进入国密 SSH 服务端/客户端测试。不会替换系统 SSH、创建服务或修改防火墙。 |
| [disk-setup-menu.sh](./disk-setup-menu.sh) | 交互菜单整合三个流程：LUKS1 加密磁盘初始化、加密磁盘恢复和普通 ext4 磁盘初始化；默认磁盘可确认或手动改选，兼容常见 Linux 包管理器及 SATA/NVMe/MMC 分区名，并检查 `mkfs.ext4` 结果。 | `sudo bash disk-setup-menu.sh`，不带参数。格式化会清除所选磁盘数据；确认前检查设备。自动解锁依赖系统的 crypttab/initramfs 集成。 |

## wordpress.sh

### 安装选项与安全行为

- 选择仅安装 WordPress，或完整安装并从已配置的软件源选择 sing-box、Mihomo；现有 V2Ray/Xray 配置保持不变。
- Nginx 作为共享 HTTPS 入口，WordPress 使用同一域名和端口。选用已有 V2Ray/Xray 时，脚本检查其配置中存在仅绑定回环地址的 WebSocket 入站，再按该 path 添加 Nginx 转发；不修改原代理配置。sing-box/Mihomo 目前只提供可选软件包安装，不自动创建入站或开放公网端口。
- MariaDB/MySQL 会检查 WordPress 推荐版本线（MariaDB 10.11、MySQL 8.4）；不满足时停止站点部署。PostgreSQL 通过固定的 PG4WP v3 上游标签接入，并提供 WordPress 6.5.3、6.4.3（PG4WP 上游测试版本）及当前最新版三个选项。两个旧版需额外确认，仅建议隔离兼容性测试，不建议公网生产；当前最新版兼容性尚未获 PG4WP 上游验证。脚本会创建本机数据库和独立账号，并写入 `wp-content/pg4wp` 与 `wp-content/db.php`。
- PHP 使用当前系统配置软件源提供的包，不固定旧 PHP 版本、不降级已装组件，也不静默添加第三方软件源；低于 PHP 8.3 时停止站点部署。旧版发行版仓库可能需要升级系统或配置可信的新源。
- 安装拒绝覆盖同名站点目录和 Nginx 配置；数据库用户只允许 localhost。Nginx 配置通过 `nginx -t` 后才重载，检查菜单比较配置校验值。漂移配置只报告，不覆盖人工改动。
- 兼容 APT、DNF/YUM、Zypper、APK，并在 systemd/OpenRC 间运行时检测。服务名、PHP-FPM socket 和软件包可用性仍需目标发行版验证。
- 不提供会删除数据库数据的卸载操作。HTTP 模式不会自动申请 TLS 证书；公网部署前应配置 HTTPS。代理共用 443 需要先有可用证书，现有代理入站必须监听 loopback；非 WebSocket 入站不会自动加入 Nginx 转发。

运行：

```bash
sudo bash wordpress.sh
```

## Xsw-install_v5.sh

### 功能

- 一键或通过 whiptail 多选部署 Xray、sing-box、TUIC、Hysteria2、WordPress、MariaDB、PHP-FPM、Nginx 与 ACME。
- 支持 HTTP-01 和 Cloudflare DNS-01 证书签发，并设置续期任务。
- 使用 Nginx Stream 按 SNI 分流；TUIC 和 Hysteria2 使用 Docker Compose。Docker 模式为混合部署，Xray、sing-box、WordPress 和 Nginx 仍由 systemd 管理。
- 保存部署组件意图和生成配置校验清单。状态菜单比较服务/容器状态，并检查受管配置是否发生变化。

### 运行方式

```bash
sudo bash Xsw-install_v5.sh
```

脚本使用交互菜单，不接受操作参数。启动时只探测包管理器；选择安装后才进入部署流程。菜单提供安装/配置、证书管理、状态检查与自愈、参数查看和退出。部署前会要求确认，并可能下载组件、安装软件、写入配置、设置服务及占用 TCP 80/443 和代理端口。

### Linux 兼容范围

- 运行时探测 APT、DNF、YUM、Zypper，并对已知包名差异做映射。
- 系统服务部署要求正在运行的 systemd；不会猜测 OpenRC 等服务管理器的替代操作。
- 缺少 sing-box 时支持 Debian 系 `.deb` 和 RPM/SUSE 系 `.rpm`，目标架构为 x86_64/aarch64。
- Docker 组件需要 Docker Engine 和 Compose；不会静默安装 Docker。

### 状态检查与自愈

状态菜单读取已保存的部署意图，并以配置校验清单判断能否安全启动未运行的组件。只有校验通过且用户确认后才启动，并逐项验证结果；systemd 启动失败时会停止本次刚启动的服务。配置漂移或旧部署没有清单时只报告，不覆盖人工配置。

### 验证与限制

- 配置写入前保留备份；Nginx、Xray、sing-box 配置检测或启动验证失败时，脚本会尽量恢复原配置。
- Docker 容器的启动失败会报告问题；已成功启动的其他容器不保证全部撤销。
- WordPress 数据库密码限制为指定的安全字符集。数据库、域名、端口和证书条件仍需按目标主机确认。

## Xsw-install.sh

### 功能

保留 Xray、sing-box、TUIC、独立 Hysteria2、WordPress、ACME，以及 systemd/Docker Compose 部署功能。部署按选择的组件逐项处理，不会无条件启动未选择的 TUIC/Hysteria2，也不会仅因 ShadowTLS 模式直接停止 Nginx。

### 运行方式

```bash
sudo bash Xsw-install.sh
```

脚本使用交互菜单，不接受操作参数；开始部署前会要求确认。部署会安装软件、写入配置、启动服务或容器，并可能修改端口监听和证书续期设置。

### Linux 兼容范围

- 运行时探测 APT、DNF、YUM、Zypper，并对已知包名差异做映射。
- sing-box 官方包按 Debian/RPM 系和 x86_64/aarch64 架构选择。
- systemd 部署要求 systemd；Docker Compose 部署要求 Docker Engine 与 Compose 可用。

### 状态检查与自愈

安装流程先检查 Xray、sing-box 和 Nginx 配置；Docker 模式通过对应容器镜像检查配置，并检查 Compose 文件。随后逐个启动用户选择的服务或容器并验证运行状态。失败时会停止本次刚启动的组件，并尽量恢复备份配置。

### 验证与限制

WordPress 只在站点目录没有 `index.php` 时下载；解包时不覆盖已存在的文件。完整安装涉及软件源、上游下载、证书和服务状态，应在目标发行版隔离环境验证。

## oe-bridge-ssh-suite_v3_4.sh

### 功能

当前保留的集成套件包含桥接/VLAN、SSH 转发、SELinux、网络检查、部署辅助和执行报告。sing-box 子流程按 CPU 架构选择官方 Debian `.deb` 或 RPM `.rpm` 资产，并验证安装结果。

### 运行方式

```bash
sudo bash oe-bridge-ssh-suite_v3_4.sh
```

从交互菜单选择具体操作。桥接/VLAN 和服务管理操作可能影响主机网络或服务状态；执行前应核对菜单显示的接口、连接和变更内容。

### Linux 兼容范围

主套件针对其检测支持的 Linux 发行版和服务管理方式；sing-box 包安装另支持 Debian/Ubuntu、RHEL/openEuler/Fedora 与 SUSE 系的对应包格式，架构为 x86_64/aarch64。具体软件包名和服务单元仍需在目标发行版确认。

### 状态检查与自愈

sing-box 配置写入前备份并运行 `sing-box check`，同时保存配置校验值。状态菜单只有在当前配置与清单匹配时才询问是否启动未运行的 sing-box，并检查启动结果；配置被人工修改或校验失败时只报告，不覆盖、不重启。

### 验证与限制

桥接/VLAN 操作按脚本原有流程检查和修复连接状态。本轮通过 Bash 语法检查，并用隔离目录和 mock 命令模拟 sing-box 配置、校验清单及拒绝服务修复的路径；没有对生产网络或系统服务做测试性修改。

## 本轮验证范围

```bash
bash -n Xsw-install.sh
bash -n Xsw-install_v5.sh
bash -n oe-bridge-ssh-suite_v3_4.sh
git diff --check
```

Xsw 状态自愈、Docker 配置检查及 v3_4 sing-box 状态路径使用临时目录和 mock `systemctl`/`docker` 做了模拟。真实部署仍需在目标发行版隔离环境检查包名、服务单元和上游资产。

主机运维菜单专项测试：`bash tests/host-ops-menu.test.sh`。测试通过本地 mock 覆盖 Debian/Ubuntu APT 预览、Fedora 拒绝、systemd/OpenRC/SysV auditd 路径，以及 journald 预览、应用、备份和失败回滚；不会连接或修改真实主机。

## GM/T 0129 SSH 互通验证实验

[`openssh-gmt0129-lab/`](./openssh-gmt0129-lab/) 提供固定版本、交互式的 OpenSSH 国密补丁与 gmputty 构建环境，并包含仅回环地址的互通及强制重协商测试。当前结果是实验性互通原型，不代表符合 GM/T 0129；尚未在设备或 ARM64 上验证。运行构建菜单前请先阅读该目录的 [README](./openssh-gmt0129-lab/README.md)。
