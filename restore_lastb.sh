#!/usr/bin/env bash
# restore_lastb.sh
# 一键检测并恢复传统 util-linux last/lastb（Debian 13 兼容）
set -euo pipefail

echo "====== 开始恢复标准 last/lastb（util-linux）流程 ======"

# 确保非交互式 apt
export DEBIAN_FRONTEND=noninteractive

# helper
run_apt_update=false

_last_path="$(command -v last || true)"
echo "检测到 last 路径: ${_last_path:-<not found>}"

suspect_sqlite=false
provider_pkg=""

if [[ -n "${_last_path}" ]]; then
  # 尝试通过 last --version 判断
  _ver_out="$( { last --version 2>&1 || true; } )"
  echo "last --version 输出："
  echo "${_ver_out}" | sed -n '1,5p'
  # 如果输出中有 util-linux 字样，则很可能是标准版本
  if echo "${_ver_out}" | grep -qi "util-linux"; then
    echo "检测到 last 来自 util-linux（看起来正常）。"
  else
    echo "注意：last 版本信息不包含 'util-linux'，可能为 SQLite 替代实现或其它非标准实现。"
    suspect_sqlite=true
  fi

  # 尝试找出哪个包提供了这个可执行文件
  provider_pkg="$(dpkg -S "${_last_path}" 2>/dev/null | awk -F: '{print $1; exit}' || true)"
  echo "提供 last 可执行文件的软件包: ${provider_pkg:-<unknown>}"
else
  echo "系统中未发现 last 可执行文件。"
  suspect_sqlite=true
fi

# 如果怀疑是 SQLite 替代实现或 last 不存在，尝试卸载提供者包（如果不是 util-linux）
if [[ "${suspect_sqlite}" = true ]]; then
  if [[ -n "${provider_pkg}" && "${provider_pkg}" != "util-linux" ]]; then
    echo "尝试卸载提供 last 的包: ${provider_pkg}"
     apt remove -y "${provider_pkg}" || true
    run_apt_update=true
  else
    echo "没有发现替代包名或提供包即为 util-linux（或未知）。"
  fi
fi

# 确保 util-linux 安装（强制重装以覆盖）
echo "确保 util-linux 已安装并强制重装..."
if [[ "${run_apt_update}" = true ]]; then
   apt update
fi
 apt install --reinstall -y util-linux

# 确认当前 last 来自 util-linux
_new_last_path="$(command -v last || true)"
echo "重新检测 last 路径: ${_new_last_path:-<not found>}"
echo "再次输出 last --version："
{ last --version 2>&1 || true; } | sed -n '1,5p'

# 备份并创建干净的 /var/log/btmp
echo "备份并创建干净的 /var/log/btmp ..."
if [[ -e /var/log/btmp ]]; then
  timestamp=$(date +%Y%m%d%H%M%S)
   mv /var/log/btmp /var/log/btmp.bak."${timestamp}" || true
  echo "已备份 /var/log/btmp -> /var/log/btmp.bak.${timestamp}"
fi

 touch /var/log/btmp
 chmod 600 /var/log/btmp
# 有些系统使用 group utmp；若不存在 utmp group 则默认 root:root
if getent group utmp >/dev/null 2>&1; then
   chown root:utmp /var/log/btmp
else
   chown root:root /var/log/btmp
fi
echo "/var/log/btmp 已创建并设置权限 (600) 与所有者。"

# optional: ensure acct installed (用于其它审计)
if ! dpkg -l acct 2>/dev/null | grep -q '^ii'; then
  echo "安装 acct（GNU accounting tools）以支持相关工具..."
   apt update
   apt install -y acct || true
fi

# 在 /etc/bash.bashrc 中添加 alias lastb
echo "在 /etc/bash.bashrc 中添加 alias lastb（如果未存在）..."
if ! grep -q "alias lastb='last -f /var/log/btmp'" /etc/bash.bashrc 2>/dev/null; then
  echo "alias lastb='last -f /var/log/btmp'" |  tee -a /etc/bash.bashrc >/dev/null
  echo "已添加别名到 /etc/bash.bashrc"
else
  echo "别名已存在，跳过添加。"
fi

# 尝试刷新当前 shell（仅在以 root 交互运行时生效）
if [[ $(id -u) -eq 0 ]]; then
  # 如果当前 shell 是 bash，source /etc/bash.bashrc
  if [[ -n "${BASH_VERSION:-}" ]]; then
    # shellcheck disable=SC1090
    source /etc/bash.bashrc || true
    echo "已尝试刷新当前 bash 环境配置。"
  fi
fi

echo "------ 最终检查 ------"
echo "which last: $(command -v last || true)"
echo "last --version ->"
{ last --version 2>&1 || true; } | sed -n '1,5p'

echo "尝试读取 /var/log/btmp（如为空表示日志刚重建，将在未来记录失败登录）："
echo " last -f /var/log/btmp | head -n 8"
echo "----- 自动运行测试（不保证有条目）-----"
 last -f /var/log/btmp | head -n 8 || true

echo
echo "✅ 恢复脚本执行完毕。"
echo "请注意："
echo "  * 如果你使用的是某些定制镜像（cloud/mini）且替代版被强制保留，脚本可能无法卸载替代包。"
echo "  * 若需要立即生成测试条目，请从另一主机尝试一次错误的 SSH 登录（错误密码），然后再运行：  lastb -F | head"
echo
echo "如需我把该脚本直接调试或出现错误信息，粘贴脚本运行过程输出给我，我来协助分析。"

