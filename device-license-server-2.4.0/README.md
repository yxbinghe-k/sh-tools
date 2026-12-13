# Device License Server 2.4.0 Preview 13

# Device License Server 2.4.0 Preview 13

Preview 12 在 Preview 11 基础上，为所有交互式二级子菜单增加统一的返回入口。子菜单输入 `0` 返回主菜单；主菜单输入 `0` 仍然退出程序。返回操作不触发设备连接、配置、授权、软件包或数据库业务操作。

## Preview 12 菜单返回

- 菜单 `1` 的注册/授权二级菜单新增 `0=返回主菜单`。
- 菜单 `7` 的设备初始化/授权查询菜单新增 `0=返回主菜单`。
- 菜单 `8` 的软件管理菜单新增 `0=返回主菜单`；现在先选择查看/安装/卸载/返回，再建立 SSH 管理连接，选择返回时不会连接设备。
- 原有菜单编号、注册/撤销/授权流程、菜单 7 配置及只读授权查询、菜单 8 软件白名单和授权门禁保持不变。
- 增加菜单返回回归测试，确保输入 `0` 不启动相应业务操作。

在 Preview 10 基础上，菜单 7 新增独立的授权信息自动检测。该功能通过 SSH 自动识别设备身份，读取设备端授权 JSON、执行设备端 Ed25519 本地验签，并与服务端授权/撤销记录交叉核对。查询为只读操作，不要求设备已处于 `AUTHORIZED`，因此也可用于诊断待授权、撤销或验签失败的设备。

## Preview 11 菜单 7 新增功能

新增 `6=授权信息自动检测`，不改变原有菜单 7 的 1～5 项：

- 通过 SSH 自动采集设备序列号、Fingerprint、Hostname；不要求手工录入序列号或 Fingerprint。
- 读取设备 `/var/lib/rk3588-device-id/authorization.json` 的授权元数据，包括 License ID、签发时间、状态、签名算法和服务器 Key ID；不输出授权签名原文或设备私钥。
- 如果授权文件存在，调用设备端 `dls-device-agent verify` 检查授权签名、设备身份、服务器 Key ID 和本地撤销凭据。
- 查询服务端设备状态、授权签发/交付/验证状态、撤销状态及生产登记资料，并输出交叉核验 JSON。
- 该选项不经过菜单 7 配置操作的 `AUTHORIZED` 门禁；这是为了让未授权设备也能查询并诊断授权状态。SSH 身份采集及服务端查询仍然执行。
- 全程只读：不签发授权、不登记或轮换设备密钥、不修改授权文件、不修改设备配置、不更新数据库状态。
- 如果设备未安装 Agent、授权文件不存在或格式异常，会将相应检查标记为不可用/缺失/异常，不会尝试安装或修复。

### 菜单 7 现在为

1. 设置时区
2. 设置启动目标
3. 校正 N2N IP
4. 组合配置
5. 只查看当前配置
6. 授权信息自动检测

Preview 10 的首次授权签发入口 `1 → 5`、独立密钥登记 `1 → 4` 及菜单 7 / 8 原有授权门禁保持不变。

---


在 Preview 7 基础上增加独立设备端 Ed25519 授权验签、设备私钥挑战应答和服务端验证状态落库。第一阶段 `rk3588-device-id.sh` 不包含在本包中，也不会被修改。


## Preview 10 更新内容（首次授权流程）

- 菜单 `1 → 4` 只负责设备 Ed25519 密钥初始化/登记及独立密钥持有证明，不签发设备授权。
- 新增菜单 `1 → 5`：首次授权签发/验证。仅接受已完成生产注册、Fingerprint 匹配、设备公钥已登记且未处于撤销状态的设备。
- 首次授权流程复用现有设备密钥，服务端签发 Ed25519 授权 JSON，通过 SSH 写入设备，再执行设备端验签和一次性 Challenge-Response；只有完整验证成功后，服务端才记录设备授权验证状态。
- 授权签发失败或 SSH 中断时，重新执行 `1 → 5` 会复用同一条兼容协议的待完成授权，不重复生成设备密钥或重复签发；不兼容的历史授权记录不会被自动覆盖。
- 已撤销设备仍必须使用 `1 → 3` 重新授权；首次授权入口不会清除或绕过撤销记录。
- 菜单 7 / 8 原有 `AUTHORIZED` 门禁保持不变。

### Preview 10 操作顺序

1. 确认服务端 Ed25519 密钥对已存在（主菜单 `6`）；生产环境不要使用强制轮换。
2. 对已经完成生产注册的设备，先执行 `1 → 4`。该步骤只部署/复用设备 Agent、生成或复用设备密钥、登记设备公钥，并验证设备对密钥的持有证明；不签发授权 JSON。
3. 再执行 `1 → 5`。该步骤只复用已登记设备密钥，完成首次授权签发、SSH 交付、设备端 Ed25519 验签和授权 Challenge-Response。
4. 只有服务端交叉检查返回 `AUTHORIZED` 后，才能使用菜单 7 / 8。

对于 LS-133 这类已经注册的设备，不要再次执行新设备注册。若尚未登记设备公钥，先执行 `1 → 4`，然后执行 `1 → 5`。

## Preview 9 更新内容（菜单 7 / 8）

### 菜单 7：被管理设备初始化

- 仅允许服务端状态为 `AUTHORIZED` 的生产设备进入；每次操作前通过 SSH 重新读取硬件身份，并执行设备端 Ed25519 授权验签及一次性 Challenge-Response。
- 支持读取当前时区、systemd 默认启动目标、可用 target 和 N2N `edge.conf -a` 地址。
- 支持单独设置时区、systemd 默认启动目标、N2N IP，或组合设置。时区必须存在于设备 `timedatectl list-timezones`；启动目标必须存在于设备 systemd target 列表。
- N2N IP 不接受手工任意输入，始终使用服务端生产数据库中该设备已分配的地址（`10.100.10.1–254/24`）；只修改现有 `edge.conf` 唯一有效的 `-a` 行，保留其他配置内容。
- 修改前校验所有目标值；N2N 配置变更前备份原 `edge.conf`；变更后回读验证时区、启动目标和 N2N 地址。失败时尝试补偿恢复之前的时区、启动目标及 N2N 配置。
- 不自动重启 N2N edge 服务，避免远程管理连接中断；N2N 地址写入配置后，需管理员在维护窗口自行安排服务重启/重连。

### 菜单 8：被授权客户端软件管理

- 同样要求设备处于 `AUTHORIZED`，并在每次软件操作前重新完成 Ed25519 授权验签和设备私钥挑战应答。
- 固定软件白名单：`neofetch`、`tcpdump`、`traceroute`、`arping`。支持查看状态、安装和卸载；不接受任意软件包名或 shell 命令。
- 自动识别 `apt`、`dnf`、`yum`、`zypper`、`apk`，按发行版映射软件包名称；不自动执行全系统升级，也不自动添加第三方软件源。
- `apt` 下 `arping` 对应 `iputils-arping`。在 `dnf/yum/zypper/apk` 环境中，`arping` 可能由包含 `ping` 的共享 `iputils` 软件包提供，因此拒绝单独卸载 `arping`，避免连带删除基础网络工具。
- 安装/卸载前显示设备、动作和软件清单，并要求管理员确认；完成后回读二进制状态。仓库缺包、包源不可用或依赖冲突时返回包管理器错误，不擅自更换软件或添加源。

### 菜单 7 / 8 的授权边界

- 未注册、已撤销、禁用、身份指纹不匹配、授权未交付或设备端验签/挑战应答失败的设备，一律拒绝进入管理操作。
- 菜单 7 / 8 只服务于已完成授权闭环、服务端状态为 `AUTHORIZED` 的设备。
- 自动化测试覆盖远程脚本语法、N2N 地址池限制、时区/启动目标/N2N 变更和备份、apt 包名映射、共享 iputils 卸载保护及授权门禁；自动化测试不等同于所有发行版的真实设备安装测试。

## Preview 8 更新内容

- 新增独立设备端程序 `dls-device-agent`，通过 SSH 安装到 `/usr/local/sbin/`；不修改或强制安装第一阶段身份脚本。
- 设备端使用 OpenSSL Ed25519 生成密钥对：私钥 `/var/lib/rk3588-device-id/device-ed25519-private.pem`（root-only、0600），公钥保存在同目录；设备私钥不上传服务器。
- 服务器验签公钥安装到设备 `/etc/device-license/server-ed25519-public.pem`。如果设备已有不同服务器公钥，程序拒绝自动覆盖，必须另行执行受控密钥轮换。
- 设备端 `dls-device-agent verify` 对授权 JSON 做 Ed25519 验签；优先核对 `identity.state` 中序列号/Fingerprint，若设备没有第一阶段状态文件，则复用 SSH 预检完全相同的只读硬件指纹算法（`SSH_READONLY_V1`），不强制安装或修改第一阶段脚本；同时核对服务器 key_id 及本地撤销凭据时间顺序。
- 设备端 `sign-challenge` 使用设备私钥对服务端随机挑战签名；服务端使用登记的设备公钥验证，挑战 120 秒有效且一次性使用，防止重放。
- 重新授权流程现在自动完成设备 Agent/密钥初始化、设备公钥登记、密钥持有证明、服务端签发、SSH 写入、设备端授权验签和挑战应答。服务端只有在验签与挑战应答都成功后，才将授权状态标记为 `AUTHORIZED`。
- 菜单 1 二级菜单新增 `4=设备密钥初始化/登记`，供已登记生产设备单独初始化设备密钥；原有 1/2/3 分支保留。Preview 10 新增 `5=首次授权签发/验证`。
- SQLite 增加 `device_challenges` 表，以及 `issued_authorizations.device_verified_at/device_key_id` 字段；旧数据库启动时自动迁移，不删除既有数据。
- 新增设备密钥登记、挑战签发、挑战验证和授权验证审计事件；设备公钥登记快照写入 `records/device-key-enrollment/`。

### Preview 8 操作

1. 先备份 `/opt/device-license`，尤其 `data/license.sqlite3`、`keys/`、`records/`。
2. 确认服务器 Ed25519 密钥已存在；没有则在主菜单选择 `6` 生成。不要对生产密钥执行 `--force`。
3. 已撤销设备重新授权：主菜单 `1 → 3`。程序会自动部署设备 Agent、生成或复用设备密钥、登记公钥、完成首次密钥持有挑战，再签发并交付授权 JSON，最后执行设备端验签和授权挑战应答。
4. 已登记但尚未登记设备公钥的设备：主菜单 `1 → 4`，按提示初始化/登记。必须先完成生产设备登记，且设备身份与服务端 Fingerprint 一致。
5. 设备本地可只读执行 `sudo /usr/local/sbin/dls-device-agent verify` 检查当前授权 JSON。

设备侧要求 Python 3.8+ 和支持 Ed25519 的 OpenSSL（建议 OpenSSL 1.1.1+；Ubuntu 22.04 默认 OpenSSL 3.x）。设备私钥如果已经存在，程序只会校验并复用；若私钥缺失但公钥仍在，不会擅自生成新密钥覆盖配对。设备 Agent、服务器公钥或密钥对不一致时会停止并报告。

### 安全边界

- 设备私钥当前存放在普通文件系统 `/var/lib/rk3588-device-id/`，权限为 root-only 0600；**尚未接入 RK3588 TEE/RPMB 安全密钥存储**。这不是防 root/物理攻击的硬件信任根。
- 设备端授权验签由本机 Agent 执行，但目前没有把它接入 systemd 启动门禁或业务服务启动链；因此它能验证并报告授权，不代表能阻止攻击者以 root 身份绕过 Agent 启动业务。
- 在线 SSH 挑战应答可确认当前设备持有登记私钥；离线撤销同步协议尚未完成。设备离线期间无法即时获知服务端新撤销状态。
- 授权 JSON 目前没有强制到期时间策略；是否需要期限/宽限期需另行确定，不能默认推断。
- SSH 主机密钥必须预先登记，未知主机密钥仍拒绝连接。

## Preview 7 更新内容（历史）

在 2.2.0 基础上增量增加交互式终端入口、只读 Web 查询、ISO 国家代码数据库、SSH 密码认证和远程 hostname/n2n 配置能力。原有设备身份脚本不包含在本包中，也不会被修改。

## Preview 7 更新内容

- 菜单 1 二级菜单增加“3=已撤销设备重新授权（SSH）”，原有新设备注册和授权撤销分支保留。
- 重新授权要求设备序列号与 Fingerprint 同时匹配服务端记录，并由管理员二次确认。
- 使用服务器 Ed25519 私钥签发新的授权 JSON；同一授权交付失败后重试时复用原 license_id，不重复签发。
- 设备端 `/var/lib/rk3588-device-id/authorization.json` 写入前，如存在旧文件，先复制到 `history/authorization/`；撤销凭据继续独立保存在 `history/revoked-authorization/`。
- 自动检查设备 `/etc/hosts`。仅当当前 hostname 与 `/etc/hostname` 一致且映射缺失时，先备份 `/etc/hosts`，再补充 `127.0.1.1` 主机名映射；不修改 `/etc/hostname`，不覆盖已有条目。
- 服务器撤销历史、审计事件和 JSON 记录保留；重新授权不删除旧撤销记录。
- **Preview 7 历史边界（已由 Preview 8 部分覆盖）**：当时只完成服务端签名与 SSH JSON 交付，尚无设备端验签和设备私钥挑战应答；Preview 8 已实现这两项在线能力，但离线撤销同步仍未完成。
- 未修改第一阶段 `rk3588-device-id.sh`。

### Preview 7 重新授权操作

1. 首次使用前确认服务器已有 Ed25519 签名密钥；如尚未生成，先在主菜单选择 `6. 生成服务器 Ed25519 密钥`。不要使用 `--force` 轮换已有生产密钥。
2. 进入主菜单 `1`，二级菜单选择 `3=已撤销设备重新授权（SSH）`。
3. 输入设备 SSH 地址并完成身份预检；必须与服务端生产记录中的序列号和 Fingerprint 完全匹配。
4. 管理员确认后，服务端签发并保存新的 Ed25519 签名授权，再通过 SSH 写入设备 `/var/lib/rk3588-device-id/authorization.json`。
5. 若 SSH 交付失败，再次进入 `1 → 3` 会复用同一 `license_id` 重试，不会重复签发。

设备上若已有旧 `authorization.json`，新文件覆盖前会先复制旧文件到 `history/authorization/`；撤销凭据继续保留在 `history/revoked-authorization/`。以上是 Preview 7 当时的行为说明；Preview 8 已增加设备端验签与挑战应答闭环，但菜单 7/8 仍保持安全占位。

### Preview 7 `/etc/hosts` 自动补全

SSH 身份与服务端记录核对通过后，系统自动读取设备当前 hostname 和 `/etc/hostname`。两者一致且 `/etc/hosts` 缺少该主机名时，先生成 `/etc/hosts.dls-<UTC>.bak`，再将主机名追加到现有 `127.0.1.1` 映射，或在没有该映射时新增该行。已有映射不重复追加；hostname 不一致时不修改任何文件。该步骤不会修改 `/etc/hostname`。

## 1. 升级与安装

建议先在服务器备份 `/opt/device-license`（尤其 `data/license.sqlite3`、`keys/`、`records/`）。本安装脚本不会主动删除数据库、密钥和注册记录。

```bash
tar -xzf device-license-server-2.4.0-preview13.tar.gz
cd device-license-server-2.4.0
bash install.sh
dls init
```

安装要求 Linux、Python 3.8+、venv、pip、root。Python 依赖为 `cryptography`、`paramiko`。需能访问配置的 Python 包源。

## 2. 三种操作模式

### 交互模式

```bash
dls
```

直接进入终端菜单，供人工生产注册、设备查询、密钥管理和审计检查。

### 命令模式

```bash
dls device-list
dls production-device-list
dls production-device-show --serial A1B2C3D4E5
dls audit-verify
```

SSH 密钥认证：

```bash
# 自动读取当前运行用户的 ~/.ssh/config、默认密钥（id_ed25519/id_rsa 等）和 SSH Agent
dls device-register-ssh --host 192.0.2.120 --user root

# 也可以显式指定私钥
dls device-register-ssh --host 192.0.2.120 --user root --identity-file /root/.ssh/rk3588_mgmt
```
交互菜单选择私钥认证后，私钥路径留空即启用自动发现；私钥带口令时，先用 `ssh-add` 加载到 SSH Agent。

SSH 密码认证（交互提示密码，不写入数据库或命令行参数）：

```bash
dls device-register-ssh --host 192.0.2.120 --user root --auth password
```

两种 SSH 认证均要求目标主机公钥预先存在于执行用户的 `known_hosts` 或 `/etc/ssh/ssh_known_hosts`。未知主机密钥会拒绝连接，不自动信任。

## 3. 国家代码、Hostname 和全球 IP 池

- Hostname 格式：`ISO 3166-1 alpha-2 国家代码-设备编号`，例如 `JP-120`。
- 国家代码从随包提供的 ISO alpha-2 数据表初始化到 SQLite `countries` 表。
- 设备编号必须为 1～254。
- 全球统一 IP 池：`10.100.10.1–10.100.10.254`。
- `JP-120` 对应 `10.100.10.120/24`；`CN-120` 也会对应同一地址，因此会发生全局冲突并被拒绝。
- Hostname、IP、条码均有唯一性约束；旧 IP 记录保留，不因设备离线或改名自动释放。
- 国家代码与设备编号分别存储/查询；未来可扩展多地址池。

## 4. 服务端远程配置 hostnamectl 和 edge.conf

命令：

```bash
dls device-configure-ssh --host 192.0.2.120 --user root --hostname JP-120 --identity-file /root/.ssh/rk3588_mgmt
```

密码认证：

```bash
dls device-configure-ssh --host 192.0.2.120 --user root --hostname JP-120 --auth password
```

功能：
- 远程执行 `hostnamectl set-hostname JP-120`。
- 只修改 `/etc/n2n/edge.conf` 中唯一一条有效 `-a` 地址配置，地址设为 `10.100.10.120/24`。
- 修改前生成带时间戳的配置备份。
- 修改后回读 hostname 和地址验证；失败时恢复旧配置和旧 hostname。
- 不自动重启 n2n edge 服务，避免未确认的网络中断。
- 非 root SSH 用户必须具备对应的 `sudo -n` 权限；建议使用受限专用管理账户。

交互菜单注册流程也可先执行上述设备配置，再读取硬件身份和录入生产资料。远程配置与数据库写入是两个系统边界，无法形成跨 SSH/SQLite 的真正原子事务。Preview 4 在数据库注册未提交时会尝试使用本次 edge.conf 备份和原 hostname 自动补偿回滚；若远程回滚失败，会明确输出备份路径，要求管理员人工恢复。

## 5. Web 只读查询

设置 Web 登录凭据并启动：

```bash
export DLS_WEB_USER='查询用户名'
read -rsp 'Web 查询密码: ' DLS_WEB_PASSWORD; export DLS_WEB_PASSWORD; echo
dls web --host 127.0.0.1 --port 8080
```

浏览器访问 `http://127.0.0.1:8080/`，或读取只读 JSON 接口 `/api/devices`、`/api/devices/<硬件序列号>`。

Web 仅提供设备列表和查询 API；所有 POST 请求均拒绝。首期不开放注册、条码分配、IP 修改、hostname 修改、授权签发或打印。建议只绑定 localhost，通过 Nginx/Caddy 等反向代理提供 HTTPS；不要将明文 HTTP 直接暴露到公网。Web 认证使用 HTTP Basic，必须配合 HTTPS。

## 6. 数据库

SQLite：`/opt/device-license/data/license.sqlite3`。

新增 `countries` 表及 `production_devices.country_code` 字段；升级时通过 `CREATE TABLE IF NOT EXISTS` 和缺失字段迁移，不删除既有设备、授权、条码或 IP 记录。未来 PostgreSQL 迁移尚未实现。

## 7. 兼容性及未完成项（按 Preview 10 更新）

- Preview 9 自动化测试覆盖 Ed25519 授权链路、菜单 7 时区/启动目标/N2N 配置脚本与回读/回滚、菜单 8 软件包管理器映射及安全限制；尚未在所有目标发行版和真实 RK3588 上完成菜单 7/8 实机验收。
- Web 当前为轻量只读页面/API，不是完整生产级用户/角色管理系统。
- TEE/RPMB 硬件密钥保护、授权 systemd/业务启动门禁、离线撤销同步、授权期限策略、PostgreSQL、升级备份回退及 GP-9034T 标签打印仍需后续阶段实现。
- 远程 `edge.conf` 变更不会自动重启 edge 服务。
- SSH host key 必须事先登记；不允许跳过校验。


### 2.3.2 生产资料与自定义国家代码

- 制造商、产品型号、产品系列、物料代码及生产日期均可独立填写或留空。
- 国家代码可选择 ISO 官方代码模式，或自定义两位大写字母代码模式。自定义代码会登记到 countries 表，并显示为 Custom code (XX)。
- 国家代码模式不会改变设备编号与 n2n IP 的映射；编号仍为 1～254，IP 仍全局唯一且不会因改名自动释放。
- 交互模式会在 SSH 修改 hostname/edge.conf 之前校验产品资料和国家代码，避免已知输入错误导致远端先修改、数据库随后失败。

## 2.4.0 变更说明（预览构建）

- SSH 连接后先执行只读设备预检；不再强制调用或安装第一阶段 `rk3588-device-id.sh`。
- 优先读取设备现有 `/var/lib/rk3588-device-id/identity.state`；不存在时使用只读硬件采集，并将来源标记为 `SSH_READONLY_V1`。该临时指纹不等同于第一阶段脚本生成的身份指纹，需在注册前由管理员确认。
- 尝试读取 `/var/lib/rk3588-device-id/authorization.json`，但仅标记文件存在，绝不把文件存在视为签名有效或授权有效。
- 服务端增加身份/注册记录交叉检查，阻止已登记设备、指纹冲突和禁用设备被作为新设备覆盖。
- 菜单调整为 1–9，保留原 Web 只读入口为 9。

### 重要限制

此构建是 2.4.0 预览交付，不应作为完整授权生产版本直接部署。服务端 Ed25519 签发、设备端验签及在线 SSH 挑战应答已实现；TEE/RPMB 硬件密钥保护、启动门禁集成、离线撤销同步尚未完成。菜单 7、8 已在 Preview 9 实现，但仅对已完成设备端密码学验证的 `AUTHORIZED` 设备开放；仍需按目标发行版完成实机测试。

### 2.4.0 预览修正（交互预检与输入校验）

- SSH 预检阶段增加 N2N edge 程序、服务状态、`edge.conf` 路径、`-a` 地址和本机 N2N 接口地址读取；全部只读。
- 只有确认检测到 N2N 且找到现有 `edge.conf` 后，才开放服务端设置 hostname / `edge.conf` 的选项。未检测到 N2N 或配置文件时停止注册配置，不创建未知配置文件。
- 已有服务端设备记录时，先显示记录并询问是否保留；选择保留不会重复注册或改写设备。此条描述 Preview 8 之前的历史基线；Preview 8 已增加独立的设备密钥初始化/登记及在线授权验证流程。
- 对新设备先检测当前 hostname 与 `edge.conf -a` 是否匹配；匹配时优先询问是否保留现有配置。`teamhd` 等不符合生产格式的初始 hostname 会进入生产配置流程。
- 区域码必填，模式为 `ISO` 或 `CUSTOM`；数据库新增 `region_code_mode`，并保留 `country_code`。旧数据库自动迁移，不删除旧记录。
- 区域码与设备编号共同组成 Hostname（例如 `LS-133`），设备编号映射到既定统一地址池 `10.100.10.133/24`。区域码不改变 N2N 网段；相同编号在全球地址池中仍然冲突。
- 录入设备编号时立即检查数据库 hostname/IP 保留记录及设备当前 N2N 接口地址；发现冲突立即要求重新输入。
- 条形码在输入时立即校验 10 位数字和数据库唯一性；回车默认使用上次成功条码 + 1，输入 `AUTO` 使用数据库自动分配序列。
- 区域码模式、区域码、下一个设备编号建议值、条码及产品资料默认值保存在服务端 `config/registration_defaults.json`；只有注册成功后才推进默认值。
- 生产日期采用严格 `YYYY-MM-DD` 格式校验；校验失败立即重新输入，不等待最终写库时报错。
- 注册前再次进行只读冲突检查；最终数据库唯一约束仍是并发情况下的最后防线。


### 2.4.0 预览修正（Preview 3：注册失败补偿回滚）

- 远程 hostname/N2N 配置成功后，延迟输出“设备配置完成”，先执行服务端数据库注册。
- 若数据库注册失败且确认生产设备记录尚未提交，自动通过 SSH 恢复本次 edge.conf 备份及原 hostname。
- 回滚操作校验备份文件命名和目录位置，避免把任意路径当作 DLS 备份恢复。
- 若数据库记录已提交但注册快照文件写入失败，不回滚设备，避免出现数据库已登记而设备被恢复到旧配置的状态。
- SQLite 连接在上下文退出时确定性关闭，避免连接对象长期滞留。
- 新增远程回滚脚本测试；当前自动化测试共 22 项。

限制：补偿回滚仍依赖 SSH 可用、sudo/root 权限和备份文件存在；网络中断、设备掉电或回滚命令失败时不能保证自动恢复。真实设备上的故障注入/回滚演练尚未执行。Preview 8 已增加 Ed25519 授权签发/设备验签与在线设备私钥 challenge-response。TEE/RPMB 硬件密钥保护、systemd 启动门禁、离线撤销同步、升级备份回退及标签打印仍未完成。


## Preview 4 更新

- 生产日期提示默认使用程序运行当天的本地日期，不再沿用上一次成功注册日期；直接回车采用当天日期，输入 `NONE` 表示留空。
- 主菜单第 1 项调整为“新设备注册 / 授权撤销（SSH）”，进入后选择注册或撤销；其他菜单编号不变。
- 授权撤销先通过 SSH 读取设备身份并与服务端生产/设备记录核对指纹；确认后写入 `authorization_revocations` 撤销表、禁用已有设备密钥记录并追加审计事件。
- 随后通过 SSH 将 `/var/lib/rk3588-device-id/authorization.json` 移入设备端 `history/revoked-authorization/`。若设备端归档失败，服务端撤销仍然生效。
- 撤销记录会阻止该设备再次通过服务端注册预检。

**撤销能力边界：** 当前实现的是服务端集中拒绝记录 + SSH 写入设备端撤销凭据；Preview 8 已实现 Ed25519 授权签发、设备端验签和在线 SSH 挑战应答，但离线撤销同步仍未完成。设备断网时无法即时获知服务端新撤销状态；设备端撤销 JSON 当前也不是独立的 Ed25519 签名吊销令牌。


## Preview 5 更新

- 修复撤销归档使用 `base64` 时缺少导入的问题。
- 修复 SSH 预检输出字段边界，避免 Hostname 与操作系统信息粘连。
- 已撤销设备可重新连接补做设备端操作，不重复创建服务端撤销记录。

## Preview 6 更新

- 按设备查证要求，撤销时不再移动或删除设备原始 `/var/lib/rk3588-device-id/authorization.json`。
- 改为在设备端 `/var/lib/rk3588-device-id/history/revoked-authorization/` 写入独立的 `revocation-<serial>-<UTC时间>.json` 撤销凭据，目录权限 0700、文件权限 0600。
- 撤销凭据包含设备序列号、Fingerprint、Hostname、撤销时间、操作者和原因；原授权 JSON 保持原位不变。
- 如果原授权 JSON 已经不存在，明确返回 `NOT_FOUND`，不会伪造或自动重建原授权文件。
- 服务端撤销状态仍然阻止该设备再次注册；设备端保留 JSON 不代表授权仍有效。该撤销凭据目前不是 Ed25519 签名，也不构成离线撤销同步。


## Preview 8 验证状态

- 自动化测试覆盖服务端 Ed25519 签名、设备端 OpenSSL 验签、签名挑战、挑战一次性使用、授权与设备 key_id 绑定、设备密钥部署脚本语法及 Preview 7 注册/撤销/重新授权回归。
- 自动化测试不等同于 RK3588 实机验证；本预览交付后仍需在实际设备上验证 OpenSSL 版本、SSH sudo 权限、密钥文件权限、Agent 安装、授权验签和挑战应答。
- 设备密钥以软件文件方式保护，不能宣称硬件防提取；如需硬件级安全，应在目标 RK3588 板卡上确认 TEE/RPMB 方案及密钥接口后单独实施。


## Preview 9 验证边界

- 自动化测试共 41 项，通过；包含菜单 7/8 远程脚本编译及关键配置/包管理逻辑模拟测试。
- 未对所有 apt/dnf/yum/zypper/apk 发行版执行真实软件仓库安装测试；具体软件是否存在于目标发行版已配置仓库，以设备端包管理器结果为准。
- 未在真实设备上执行菜单 7 的时区、启动目标、N2N IP 变更，也未执行菜单 8 的实际软件安装/卸载。首次上线应先选择一台可维护、已授权设备进行单项测试。
- 菜单 7 的 N2N 配置只更新 `edge.conf`，不自动重启 edge 服务；更改前生成 `edge.conf.dls-menu7-<UTC>.bak` 备份。
- 菜单 8 仅对固定白名单执行包管理器操作；不会执行 `apt upgrade`、`dnf upgrade`、`yum update`、`zypper update` 或系统全量升级。


## Preview 13：软件管理配置驱动

Preview 13 仅扩展菜单 8 的软件管理实现：

- 软件允许清单位于 `/opt/device-license/config/software_catalog.json`。
- 菜单编号根据启用的软件条目动态生成；新增软件只需维护 JSON 清单，不需要修改 Python 核心程序。
- 每个条目可配置发行版包名、检测二进制、服务名称、启用状态及卸载限制。
- 现有 `neofetch`、`tcpdump`、`traceroute`、`arping` 保留原有管理范围和 arping 共享包卸载保护。
- 新增 `cron`：支持 apt/dnf/yum/zypper/apk 包映射，并检测 cron/crond 服务状态。
- 软件安装/卸载仍由原有远程 SSH 授权验证流程保护；服务状态检测只读，不额外执行 enable、start、stop 或 restart。
- 安装升级时仅在软件清单文件不存在时初始化默认清单，不覆盖管理员已经维护的清单。

管理员可编辑 `config/software_catalog.json` 增加、禁用或调整软件条目。修改清单不需要重建数据库，也不改变设备授权数据。
