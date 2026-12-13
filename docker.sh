#!/bin/bash

# 安装 Docker
echo "开始安装 Docker..."

# 设置 Docker 源为清华源
curl -fsSL https://mirrors.tuna.tsinghua.edu.cn/docker-ce/linux/centos/docker-ce.repo -o /etc/yum.repos.d/docker-ce.repo
sed -i 's#https://download.docker.com#https://mirrors.tuna.tsinghua.edu.cn/docker-ce#' /etc/yum.repos.d/docker-ce.repo
sed -i 's#$releasever#7#g' /etc/yum.repos.d/docker-ce.repo

# 安装 Docker
yum install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

# 重启 Docker 服务并设置开机自启
systemctl restart docker
systemctl enable docker --now

echo "Docker 安装完成！"

# 查看当前 Docker 版本
docker_version=$(docker --version)
echo "当前 Docker 版本为：$docker_version"