#!/bin/bash
# openEuler Docker Compose 一键安装脚本
# 适配架构：x86_64 / aarch64

set -e

echo "📦 检查系统架构..."
ARCH=$(uname -m)
VERSION=v2.26.0
URL="https://github.com/docker/compose/releases/download/${VERSION}/docker-compose-$(uname -s)-${ARCH}"

echo "➡️ 下载 docker-compose ${VERSION} ..."
sudo curl -L "$URL" -o /usr/local/bin/docker-compose

echo "🔧 设置执行权限..."
sudo chmod +x /usr/local/bin/docker-compose

echo "✅ 验证安装结果..."
docker-compose version || { echo "❌ 安装失败，请检查网络或架构匹配"; exit 1; }

echo "🎉 Docker Compose 安装完成！"

