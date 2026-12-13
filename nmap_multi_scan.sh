#!/bin/bash

# =======================================
# 高级 Nmap 扫描：服务识别 + Web分析 + 导出
# =======================================

TARGET="$1"
OUTPUT_DIR="./nmap_results"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
OUTPUT_FILE="${OUTPUT_DIR}/${TARGET}_${TIMESTAMP}"

# 确保提供目标
if [[ -z "$TARGET" ]]; then
    echo "❗ 用法: $0 <目标IP或域名>"
    exit 1
fi

# 创建目录
mkdir -p "$OUTPUT_DIR"

echo "🔍 [1/3] 执行基础端口扫描（TCP Connect Scan）..."
sudo nmap -sT -p 21,22,53,80,443,3306,3389,8000,8080,8443,8888 \
--reason --open --traceroute -oA "$OUTPUT_FILE"_basic "$TARGET"

echo "🧠 [2/3] 服务版本识别（-sV）..."
sudo nmap -sV -p 21,22,53,80,443,3306,3389,8000,8080,8443,8888 \
--open -oA "$OUTPUT_FILE"_version "$TARGET"

echo "🌐 [3/3] Web服务识别与路径枚举..."
sudo nmap -sV --script http-title,http-methods,http-enum,http-headers \
-p 80,8000,8080,8443,8888 \
--open -oA "$OUTPUT_FILE"_web "$TARGET"

echo "✅ 扫描完成，结果保存于：$OUTPUT_DIR"
ls -lh "$OUTPUT_FILE"*

