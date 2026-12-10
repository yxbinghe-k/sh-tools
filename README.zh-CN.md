# sh-tools 中文文档

本文为 [sh-tools 脚本目录](./README.md)中近期维护的统一代理部署脚本和集成套件提供中文说明。目录脚本总览、其他工具的功能和影响范围见英文索引 [README.md](./README.md)。

## 脚本索引

| 脚本 | 功能 | 用法与影响 |
| --- | --- | --- |
| [Xsw-install_v5.sh](./Xsw-install_v5.sh) | 交互式部署 Xray、sing-box、TUIC、Hysteria2、WordPress 与 ACME，并提供状态检查和自愈菜单。 | `sudo bash Xsw-install_v5.sh`；部署会安装软件、写入配置并启动所选服务。详见下文。 |
| [Xsw-install.sh](./Xsw-install.sh) | 交互式统一部署 Xray、sing-box、TUIC、Hysteria2、WordPress 与 ACME，支持 systemd 或 Docker Compose。 | `sudo bash Xsw-install.sh`；部署会修改系统配置、服务和监听端口。详见下文。 |
| [oe-bridge-ssh-suite_v3_4.sh](./oe-bridge-ssh-suite_v3_4.sh) | 集成桥接/VLAN、SSH 转发、SELinux、部署辅助与状态报告；包含 sing-box 部署菜单。 | `sudo bash oe-bridge-ssh-suite_v3_4.sh`；具体操作按菜单选择，网络和服务操作可能影响主机。详见下文。 |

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
