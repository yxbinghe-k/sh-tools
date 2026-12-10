#!/usr/bin/env bash
# ~/kali-port-check.sh
# 纯终端交互版：本机 / 局域网 / 自定义 端口检测脚本 (Kali)
# 功能：
#  - 列出本机监听端口 (ss/netstat)
#  - 交互式选择网卡 (文本界面)
#  - 选择模式：local / lan / custom
#  - 推荐端口（可选择全部 / 部分 / 自定义）
#  - 并行度（扫描速率）配置
#  - 优先使用 nmap；否则用 nc + xargs
#  - 即时在终端输出扫描进度并写入日志文件
#
# 使用：
#   chmod +x ~/kali-port-check.sh
#   sudo ./kali-port-check.sh
#
# 说明：对局域网扫描请在授权范围内使用。

set -euo pipefail
IFS=$'\n\t'
umask 077

DEFAULT_PORTS=(10809 10808 7890 1080 1081 1087 8118 3128 8080 80 443 22 3389)
TIMESTAMP=$(date +'%Y%m%d-%H%M%S')
OUTFILE=$(mktemp "$HOME/kali-port-scan-${TIMESTAMP}.XXXXXX.log")
TMP_HOSTS=$(mktemp /tmp/kali-port-hosts.XXXXXX)
MAX_TARGETS=4096

HAS_SS=$(command -v ss >/dev/null 2>&1 && echo "1" || echo "0")
HAS_NETSTAT=$(command -v netstat >/dev/null 2>&1 && echo "1" || echo "0")
HAS_NMAP=$(command -v nmap >/dev/null 2>&1 && echo "1" || echo "0")
HAS_NC=$(command -v nc >/dev/null 2>&1 && echo "1" || echo "0")
HAS_XARGS=$(command -v xargs >/dev/null 2>&1 && echo "1" || echo "0")
HAS_PYTHON=$(command -v python3 >/dev/null 2>&1 && echo "1" || echo "0")
HAS_LSOF=$(command -v lsof >/dev/null 2>&1 && echo "1" || echo "0")

cleanup() {
  rm -f -- "$TMP_HOSTS"
}
trap cleanup EXIT

echo "==============================================="
echo " Kali Port Check (terminal interactive)"
echo " Output file: $OUTFILE"
echo "==============================================="
echo

# Show local listening snapshot
echo "=== 本机当前监听 (ss/netstat) ==="
if [ "$HAS_SS" = "1" ]; then
  ss -tulnp 2>/dev/null || true
elif [ "$HAS_NETSTAT" = "1" ]; then
  netstat -tulnp 2>/dev/null || true
else
  echo "未安装 ss/netstat，无法显示监听进程。建议安装 iproute2 或 net-tools。"
fi
echo "==============================================="
echo

# Choose interface
if ! command -v ip >/dev/null 2>&1; then
  echo "未安装 ip 命令，无法读取网卡地址；请安装 iproute2。" >&2
  exit 1
fi
mapfile -t IFACES < <(ip -o -4 addr show | awk '{print $2" "$4}')
if [ ${#IFACES[@]} -eq 0 ]; then
  echo "未检测到 IPv4 接口，退出。"
  exit 1
fi
echo "检测到的 IPv4 接口："
for i in "${!IFACES[@]}"; do
  idx=$((i+1))
  name=$(echo "${IFACES[$i]}" | awk '{print $1}')
  cidr=$(echo "${IFACES[$i]}" | awk '{print $2}')
  printf "%2d) %s    %s\n" "$idx" "$name" "$cidr"
done
echo
read -rp "请选择网卡编号用于 LAN 扫描（默认 1）: " if_choice
if [ -z "$if_choice" ]; then
  if_choice=1
fi
if ! [[ "$if_choice" =~ ^[0-9]+$ ]] || [ "$if_choice" -lt 1 ] || [ "$if_choice" -gt ${#IFACES[@]} ]; then
  echo "选择无效，使用第1个接口。"
  if_choice=1
fi
sel_index=$((if_choice-1))
SELECTED_IFACE=$(echo "${IFACES[$sel_index]}" | awk '{print $1}')
SELECTED_CIDR=$(echo "${IFACES[$sel_index]}" | awk '{print $2}')
echo "已选择： $SELECTED_IFACE -> $SELECTED_CIDR"
echo

# Choose mode
echo "选择扫描模式："
echo " 1) 本机 (localhost)"
echo " 2) 局域网 (基于所选网卡的子网)"
echo " 3) 自定义 (单个IP / CIDR / 文件)"
read -rp "输入编号 (默认 1): " mode_choice
case "$mode_choice" in
  2) MODE="lan" ;;
  3) MODE="custom" ;;
  *) MODE="local" ;;
esac
echo "模式： $MODE"
echo

# Choose ports
echo "推荐端口: ${DEFAULT_PORTS[*]}"
echo "1) 使用全部推荐端口"
echo "2) 从推荐端口中选择（以空格分隔输入端口）"
echo "3) 自定义端口列表（逗号或空格分隔）"
read -rp "请选择端口选项 (默认 1): " port_choice
if [ -z "$port_choice" ] || [ "$port_choice" = "1" ]; then
  PORTS=("${DEFAULT_PORTS[@]}")
elif [ "$port_choice" = "2" ]; then
  read -rp "请输入要保留的推荐端口（空格或逗号分隔）: " keep
  IFS=', ' read -r -a PORTS <<< "$keep"
else
  read -rp "请输入自定义端口（逗号或空格分隔）: " custom
  IFS=', ' read -r -a PORTS <<< "$custom"
fi

# Validate ports
VALID_PORTS=()
declare -A SEEN_PORTS=()
for p in "${PORTS[@]}"; do
  if [[ "$p" =~ ^[0-9]+$ ]] && [ "${#p}" -le 5 ]; then
    p=$((10#$p))
    if [ "$p" -ge 1 ] && [ "$p" -le 65535 ] && [[ -z "${SEEN_PORTS[$p]+x}" ]]; then
      VALID_PORTS+=("$p")
      SEEN_PORTS[$p]=1
    else
      echo "跳过无效或重复端口: $p"
    fi
  else
    echo "跳过无效端口: $p"
  fi
done
if [ ${#VALID_PORTS[@]} -eq 0 ]; then
  echo "未提供有效端口，使用推荐端口。"
  PORTS=("${DEFAULT_PORTS[@]}")
else
  PORTS=("${VALID_PORTS[@]}")
fi
echo "最终端口: ${PORTS[*]}"
echo

# Parallel setting
read -rp "设置并行线程数 (扫描速率) 默认 100: " PAR
if [ -z "$PAR" ]; then
  PAR=100
fi
if ! [[ "$PAR" =~ ^[0-9]+$ ]]; then
  echo "无效并行数，使用默认 100"
  PAR=100
fi
if [ "${#PAR}" -gt 3 ]; then
  echo "并行数过大，使用最大值 256"
  PAR=256
else
  PAR=$((10#$PAR))
  if [ "$PAR" -lt 1 ]; then
    echo "并行数必须至少为 1，使用默认 100"
    PAR=100
  elif [ "$PAR" -gt 256 ]; then
    echo "并行数过大，限制为 256"
    PAR=256
  fi
fi
PARALLEL="$PAR"
echo "并行度: $PARALLEL"
echo

# helper: cidr -> hosts using python3
cidr_to_hosts() {
  local cidr="$1"
  if [ "$HAS_PYTHON" != "1" ]; then
    echo "需要 python3 支持来生成主机列表，请安装 python3"
    return 1
  fi
  python3 - "$cidr" "$MAX_TARGETS" <<'PY'
import ipaddress
import sys

try:
    net = ipaddress.ip_network(sys.argv[1], strict=False)
    if net.version != 4:
        raise ValueError("目前仅支持 IPv4 CIDR")
    limit = int(sys.argv[2])
    host_count = net.num_addresses if net.prefixlen >= 31 else net.num_addresses - 2
    if host_count > limit:
        raise ValueError(f"目标过多：{host_count} 个地址，限制为 {limit}")
    for address in net.hosts():
        print(address)
except ValueError as exc:
    print(f"无效或超出限制的 CIDR：{exc}", file=sys.stderr)
    sys.exit(1)
PY
}

validate_target_file() {
  local source="$1" destination="$2"
  python3 - "$source" "$destination" "$MAX_TARGETS" <<'PY'
import ipaddress
import sys

source, destination, limit = sys.argv[1], sys.argv[2], int(sys.argv[3])
addresses = []
seen = set()
try:
    with open(source, encoding="utf-8") as stream:
        for number, line in enumerate(stream, 1):
            value = line.split("#", 1)[0].strip()
            if not value:
                continue
            address = ipaddress.ip_address(value)
            if address.version != 4:
                raise ValueError(f"第 {number} 行不是 IPv4 地址")
            normalized = str(address)
            if normalized not in seen:
                seen.add(normalized)
                addresses.append(normalized)
            if len(addresses) > limit:
                raise ValueError(f"目标超过 {limit} 个地址的限制")
    if not addresses:
        raise ValueError("目标文件中没有有效 IPv4 地址")
    with open(destination, "w", encoding="ascii") as stream:
        stream.write("".join(address + "\n" for address in addresses))
except (OSError, ValueError) as exc:
    print(f"目标文件校验失败：{exc}", file=sys.stderr)
    sys.exit(1)
PY
}

validate_single_host() {
  local target="$1"
  python3 - "$target" <<'PY'
import ipaddress
import sys

try:
    address = ipaddress.ip_address(sys.argv[1])
    if address.version != 4:
        raise ValueError("目前仅支持 IPv4 地址")
    print(address)
except ValueError as exc:
    print(f"无效目标：{exc}", file=sys.stderr)
    sys.exit(1)
PY
}

# scan local
scan_local() {
  echo "=== 本机扫描 (127.0.0.1) ===" | tee "$OUTFILE"
  date | tee -a "$OUTFILE"
  if [ "$HAS_SS" = "1" ]; then ss -tulnp 2>/dev/null | tee -a "$OUTFILE" || true; fi
  if [ "$HAS_NETSTAT" = "1" ]; then netstat -tulnp 2>/dev/null | tee -a "$OUTFILE" || true; fi
  echo "" | tee -a "$OUTFILE"
  echo "端口连通性测试 (127.0.0.1):" | tee -a "$OUTFILE"
  for p in "${PORTS[@]}"; do
    printf "\n-> 127.0.0.1:%s\n" "$p" | tee -a "$OUTFILE"
    if [ "$HAS_NC" = "1" ]; then
      if nc -z -w 2 127.0.0.1 "$p" >/dev/null 2>&1; then
        echo "  [OPEN] 127.0.0.1:$p" | tee -a "$OUTFILE"
        if [ "$HAS_LSOF" = "1" ]; then lsof -i :"$p" -Pn -sTCP:LISTEN 2>/dev/null | tee -a "$OUTFILE" || true; fi
      else
        echo "  [CLOSED] 127.0.0.1:$p" | tee -a "$OUTFILE"
      fi
    else
      if (echo > /dev/tcp/127.0.0.1/"$p") >/dev/null 2>&1; then
        echo "  [OPEN] 127.0.0.1:$p (/dev/tcp)" | tee -a "$OUTFILE"
      else
        echo "  [CLOSED] 127.0.0.1:$p (/dev/tcp)" | tee -a "$OUTFILE"
      fi
    fi
  done
  echo "本机扫描结果已保存至: $OUTFILE"
}

# scan hosts with nmap
scan_hosts_nmap() {
  local hosts_file="$1"
  local out="$2"
  ports_str=$(IFS=, ; echo "${PORTS[*]}")
  echo "使用 nmap 扫描: ports=$ports_str，hosts_file=$hosts_file" | tee -a "$out"
  # use sudo for SYN scan if available
  if sudo -n true 2>/dev/null; then
    nmap -sS -Pn -n -p "$ports_str" -iL "$hosts_file" -oN "${out}.nmap" 2>&1 | tee -a "$out" || true
  else
    nmap -sT -Pn -n -p "$ports_str" -iL "$hosts_file" -oN "${out}.nmap" 2>&1 | tee -a "$out" || true
  fi
  echo "nmap 输出已保存到 ${out}.nmap" | tee -a "$out"
  # extract open ports lines into the main out too
  grep -E "open" "${out}.nmap" 2>/dev/null | tee -a "$out" || true
}

# scan hosts with nc + xargs parallel
scan_hosts_nc_parallel() {
  local hosts_file="$1"
  local out="$2"
  echo "使用 nc + xargs 并行扫描 (并行度=$PARALLEL)..." | tee -a "$out"
  > "$out"
  if [ "$HAS_XARGS" = "1" ] && [ "$HAS_NC" = "1" ]; then
    # prepare host/port pairs and run in parallel
    while read -r host; do
      for p in "${PORTS[@]}"; do
        echo "$host $p"
      done
    done < "$hosts_file" | xargs -r -P "$PARALLEL" -n 2 bash -c 'h="$1"; p="$2"; if nc -z -w 1 "$h" "$p" >/dev/null 2>&1; then printf "%s:%s OPEN\n" "$h" "$p"; else printf "%s:%s closed\n" "$h" "$p"; fi' _ | tee -a "$out"
  else
    # serial fallback
    while read -r host; do
      for p in "${PORTS[@]}"; do
        if [ "$HAS_NC" = "1" ]; then
          if nc -z -w 1 "$host" "$p" >/dev/null 2>&1; then
            echo "$host:$p OPEN" | tee -a "$out"
          else
            echo "$host:$p closed" | tee -a "$out"
          fi
        else
          if (echo > /dev/tcp/"$host"/"$p") >/dev/null 2>&1; then
            echo "$host:$p OPEN" | tee -a "$out"
          else
            echo "$host:$p closed" | tee -a "$out"
          fi
        fi
      done
    done < "$hosts_file"
  fi
  echo "扫描完成，结果保存到 $out"
}

# Main execution
if [ "$MODE" = "local" ]; then
  scan_local
  exit 0
elif [ "$MODE" = "lan" ]; then
  echo "准备扫描接口 $SELECTED_IFACE 子网 $SELECTED_CIDR"
  read -rp "直接使用该子网扫描吗？(Y/n) " yn
  if [ -z "$yn" ] || [[ "$yn" =~ ^[Yy]$ ]]; then
    CIDR="$SELECTED_CIDR"
  else
    read -rp "请输入要扫描的 CIDR（例如 192.168.1.0/24）: " CIDR
  fi
  if [ "$HAS_PYTHON" != "1" ]; then
    echo "需要 python3 来生成主机列表，请安装 python3"
    exit 1
  fi
  echo "生成主机列表（跳过网络/广播地址）..."
  cidr_to_hosts "$CIDR" > "$TMP_HOSTS"
  host_count=$(wc -l < "$TMP_HOSTS")
  echo "主机数量: $host_count"
  read -rp "预览前 10 个主机？(Y/n) " preview
  if [ -z "$preview" ] || [[ "$preview" =~ ^[Yy]$ ]]; then
    head -n 10 "$TMP_HOSTS" | nl -ba
    echo "..."
  fi
  echo "开始扫描... (输出会实时打印)"
  if [ "$HAS_NMAP" = "1" ]; then
    scan_hosts_nmap "$TMP_HOSTS" "$OUTFILE"
  else
    scan_hosts_nc_parallel "$TMP_HOSTS" "$OUTFILE"
  fi
  echo "LAN 扫描完成，查看结果文件: $OUTFILE"
  exit 0
else
  # custom
  read -rp "输入单个 IP、CIDR 或 指向包含 IP 每行列表的文件路径: " target
  if [ -z "$target" ]; then
    echo "未输入目标，退出。"
    exit 1
  fi
  if [ -f "$target" ]; then
    validate_target_file "$target" "$TMP_HOSTS"
  else
    if echo "$target" | grep -q '/'; then
      if [ "$HAS_PYTHON" != "1" ]; then
        echo "CIDR 转主机列表需要 python3，请安装 python3"
        exit 1
      fi
      cidr_to_hosts "$target" > "$TMP_HOSTS"
    else
      validate_single_host "$target" > "$TMP_HOSTS"
    fi
  fi
  echo "目标主机数: $(wc -l < "$TMP_HOSTS")"
  echo "开始扫描... (输出会实时打印)"
  if [ "$HAS_NMAP" = "1" ]; then
    scan_hosts_nmap "$TMP_HOSTS" "$OUTFILE"
  else
    scan_hosts_nc_parallel "$TMP_HOSTS" "$OUTFILE"
  fi
  echo "自定义扫描完成，查看结果文件: $OUTFILE"
  exit 0
fi
