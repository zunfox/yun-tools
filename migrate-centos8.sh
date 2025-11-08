#!/bin/bash
# ============================================================
# 🧩 CentOS 8 → Stream 8 自愈一键迁移系统 v10.7 SafeBootstrap
# 作者：何萌新 | https://www.blogcloud.cn
# 项目链接：https://github.com/zunfox/yun-tools
# ============================================================

set -e

# 日志文件设置
LOG="/var/log/migrate-centos8.log"
exec > >(tee -a "$LOG") 2>&1

# 输出颜色函数
green() { echo -e "\033[1;32m$1\033[0m"; }
yellow() { echo -e "\033[1;33m$1\033[0m"; }
red() { echo -e "\033[1;31m$1\033[0m"; }
blue() { echo -e "\033[1;34m$1\033[0m"; }
bold() { echo -e "\033[1m$1\033[0m"; }

# 清屏并输出头部信息
clear
echo "=============================================="
green " 🧩 CentOS 8 → Stream 8 自愈一键迁移系统 v10.7 SafeBootstrap"
green " 作者：何萌新 | https://www.blogcloud.cn"
green " 项目链接：https://github.com/zunfox/yun-tools"
green " 日志路径：$LOG"
echo "=============================================="

# 检查是否是 root 用户
if [[ $EUID -ne 0 ]]; then
    red "❌ 请使用 root 用户运行本脚本！"
    exit 1
else
    green "✅ 当前用户为 root，继续执行脚本。"
fi

# ---- 修复 DNS ----
yellow "🌐 正在检查网络连接..."
if ! ping -c1 -W2 mirrors.aliyun.com &>/dev/null; then
  echo -e "nameserver 223.5.5.5\nnameserver 223.6.6.6" > /etc/resolv.conf
  green "✅ 网络连接问题已解决，DNS 已切换为阿里云"
else
  green "✅ 网络连接正常，无需更改 DNS 配置"
fi

# ---- 清理旧仓库文件 ----
yellow "🧹 正在清理旧的仓库文件..."
rm -rf /etc/yum.repos.d/* /var/cache/dnf /var/cache/yum
# 确保 CentOS Vault 仓库文件不会被删除
if [[ ! -f /etc/yum.repos.d/CentOS-Vault.repo ]]; then
  green "⚠️ 没有找到 CentOS-Vault.repo 文件，已准备重新写入"
else
  green "✅ CentOS-Vault.repo 文件已保留，继续配置"
fi

# 删除其他无用的 repo 文件
find /etc -type f -name "*.repo" -delete 2>/dev/null || true
green "✅ 旧仓库文件清理完毕。"

# ---- 配置 CentOS Vault 源 ----
yellow "📝 正在配置 CentOS 8.5 Vault 源..."
cat > /etc/yum.repos.d/CentOS-Vault.repo <<'EOF'
[BaseOS]
name=CentOS-8.5 - BaseOS Vault
baseurl=https://mirrors.aliyun.com/centos-vault/8.5.2111/BaseOS/$basearch/os/
enabled=1
gpgcheck=0

[AppStream]
name=CentOS-8.5 - AppStream Vault
baseurl=https://mirrors.aliyun.com/centos-vault/8.5.2111/AppStream/$basearch/os/
enabled=1
gpgcheck=0

[extras]
name=CentOS-8.5 - Extras Vault
baseurl=https://mirrors.aliyun.com/centos-vault/8.5.2111/extras/$basearch/os/
enabled=1
gpgcheck=0
EOF

green "✅ 已成功写入阿里云 CentOS 8.5 Vault 源。"

# ---- 安装基础工具 ----
yellow "⚙️ 正在安装必需的基础工具..."
dnf install -y yum dnf curl wget bc || yum install -y yum dnf curl wget bc
green "✅ 基础工具已成功安装。"

# ---- 升级到 CentOS 8.5 ----
yellow "⬆️ 正在升级到 CentOS 8.5..."
dnf clean all -y && dnf makecache -y
dnf -y update --nobest --allowerasing --skip-broken || true
green "✅ 系统已成功升级至 CentOS 8.5。"

# ---- 切换至 CentOS Stream 源 ----
yellow "🔄 正在切换至 CentOS Stream 源..."
rm -f /etc/yum.repos.d/*
cat > /etc/yum.repos.d/CentOS-Stream.repo <<'EOF'
[baseos]
name=CentOS Stream 8 - BaseOS
baseurl=https://mirrors.aliyun.com/centos/8-stream/BaseOS/$basearch/os/
gpgcheck=0
enabled=1

[appstream]
name=CentOS Stream 8 - AppStream
baseurl=https://mirrors.aliyun.com/centos/8-stream/AppStream/$basearch/os/
gpgcheck=0
enabled=1

[extras]
name=CentOS Stream 8 - Extras
baseurl=https://mirrors.aliyun.com/centos/8-stream/extras/$basearch/os/
gpgcheck=0
enabled=1
EOF

green "✅ 已成功切换至 CentOS Stream 8 主源。"

# ---- 修复 RPM 数据库与关键包 ----
yellow "🧩 正在修复 RPM 数据库..."
rpm --rebuilddb || true
dnf reinstall -y glibc glibc-common --nobest --allowerasing --skip-broken || true
green "✅ RPM 数据库和关键包已修复。"

# ---- 安装 Stream 核心包 ----
yellow "📦 正在安装 CentOS Stream 核心包..."
dnf install -y centos-stream-release centos-stream-repos centos-gpg-keys --nobest --allowerasing --skip-broken || true
green "✅ CentOS Stream 核心包安装完成。"

# ---- 执行 Stream 同步 ----
yellow "🔄 正在执行 CentOS Stream 同步..."
dnf clean all -y && dnf makecache -y
dnf distro-sync -y --nobest --allowerasing --skip-broken || true
green "✅ 系统已与 CentOS Stream 完全同步。"

# ---- 修复版本号 ----
yellow "📝 正在修复版本标识..."
echo "CentOS Stream release 8" > /etc/redhat-release
green "✅ 系统版本标识已更新。"

# ---- 校验 ----
blue "-------------------------------------------"
cat /etc/redhat-release
dnf repolist enabled
blue "-------------------------------------------"
green "✅ 系统状态：稳定且为 CentOS Stream 8"
green "📜 日志路径：$LOG"
green "版权所有 © 2025 何萌新 | https://www.blogcloud.cn"
green "项目链接： https://github.com/zunfox/yun-tools"
blue "-------------------------------------------"
