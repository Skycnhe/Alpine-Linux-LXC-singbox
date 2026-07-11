cat << 'OUTER_EOF' > /tmp/singbox_install.sh
#!/bin/sh

# 颜色定义
RED='\033;0;31m'
GREEN='\033;0;32m'
YELLOW='\033;0;33m'
BLUE='\033;0;34m'
PLAIN='\033[0m'

# GitHub 加速代理前缀
GH_PROXY="https://gh-proxy.com/"

CONFIG_DIR="/etc/sing-box"
CONFIG_FILE="${CONFIG_DIR}/config.json"
BINARY_PATH="/usr/local/bin/sing-box"
INIT_PATH="/etc/init.d/sing-box"

# 1. 权限检查
if [ "$(id -u)" -ne 0 ]; then
    echo -e "${RED}Error: 必须使用 root 用户或使用 sudo 运行此脚本！${PLAIN}"
    exit 1
fi

# 2. 系统环境检查
if [ ! -f /etc/alpine-release ]; then
    echo -e "${RED}Error: 本脚本仅支持 Alpine Linux 系统！${PLAIN}"
    exit 1
fi

# 3. 自动配置清华源并强制启用 community 仓库
change_mirror() {
    echo -e "${BLUE}[*] 正在备份原有的软件源配置...${PLAIN}"
    cp /etc/apk/repositories /etc/apk/repositories.bak 2>/dev/null

    # 获取当前 Alpine 的大版本号
    ALPINE_VER=$(cut -d. -f1,2 /etc/alpine-release 2>/dev/null)
    if [ -z "$ALPINE_VER" ]; then
        ALPINE_VER="latest-stable"
    fi

    echo -e "${BLUE}[*] 正在配置清华大学镜像源，并确保开启 main 与 community 依赖仓库...${PLAIN}"
    cat <<EOF > /etc/apk/repositories
https://mirrors.tuna.tsinghua.edu.cn/alpine/v${ALPINE_VER}/main
https://mirrors.tuna.tsinghua.edu.cn/alpine/v${ALPINE_VER}/community
EOF

    echo -e "${BLUE}[*] 正在更新 apk 本地依赖缓存...${PLAIN}"
    apk update
    if [ $? -eq 0 ]; then
        echo -e "${GREEN}[+] 换源成功！已成功启用 main 与 community 核心依赖仓库。${PLAIN}"
    else
        echo -e "${RED}[-] 换源后更新索引失败，正在还原备份...${PLAIN}"
        mv /etc/apk/repositories.bak /etc/apk/repositories 2>/dev/null
        apk update
        return 1
    fi
}

# 自动检测系统硬件架构
detect_arch() {
    echo -e "${BLUE}[*] 正在检测系统硬件架构...${PLAIN}"
    RAW_ARCH=$(uname -m)
    case "$RAW_ARCH" in
        x86_64|amd64)
            SB_ARCH="linux-amd64"
            ;;
        aarch64|arm64)
            SB_ARCH="linux-arm64"
            ;;
        armv7l|armv8l|armv6l|armhf)
            SB_ARCH="linux-armv7"
            ;;
        i386|i686|386)
            SB_ARCH="linux-386"
            ;;
        riscv64)
            SB_ARCH="linux-riscv64"
            ;;
        s390x)
            SB_ARCH="linux-s390x"
            ;;
        mips64el)
            SB_ARCH="linux-mips64el"
            ;;
        *)
            echo -e "${RED}[-] 错误: 无法识别或暂不支持的系统架构: ${RAW_ARCH}${PLAIN}"
            exit 1
            ;;
    esac
    echo -e "${GREEN}[+] 架构检测成功! 物理架构: ${RAW_ARCH} -> 匹配 Sing-box 编译版本: ${SB_ARCH}${PLAIN}"
}

# 检查 LXC TUN 设备可用性
check_tun() {
    echo -e "${BLUE}[*] 正在检查 TUN 设备...${PLAIN}"
    if [ ! -c /dev/net/tun ]; then
        echo -e "${YELLOW}[!] 警告: 未检测到 /dev/net/tun 设备！${PLAIN}"
        echo -e "${YELLOW}    如果您打算开启 TUN 模式，请确保在 PVE 或 LXC 宿主机的配置文件中添加了以下参数：${PLAIN}"
        echo -e "${YELLOW}    lxc.cgroup2.devices.allow: c 10:200 rwm${PLAIN}"
        echo -e "${YELLOW}    lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file${PLAIN}"
    else
        echo -e "${GREEN}[+] TUN 设备已准备就绪。${PLAIN}"
    fi
}

# 获取最新版本
get_latest_version() {
    echo -e "${BLUE}[*] 正在获取 Sing-box 最新版本号...${PLAIN}"
    LATEST_TAG=$(curl -fsSL "${GH_PROXY}https://api.github.com/repos/SagerNet/sing-box/releases/latest" | jq -r .tag_name 2>/dev/null)
    if [ -z "$LATEST_TAG" ] || [ "$LATEST_TAG" = "null" ]; then
        LATEST_TAG=$(curl -fsSL "https://api.github.com/repos/SagerNet/sing-box/releases/latest" | jq -r .tag_name 2>/dev/null)
    fi
    if [ -z "$LATEST_TAG" ] || [ "$LATEST_TAG" = "null" ]; then
        LATEST_TAG="v1.13.14" 
        echo -e "${YELLOW}[!] 无法连接到 GitHub API。使用备用版本: ${LATEST_TAG}${PLAIN}"
    else
        echo -e "${GREEN}[+] 获取成功，最新版本为: ${LATEST_TAG}${PLAIN}"
    fi
    VERSION=${LATEST_TAG#v}
}

# 安装/更新 Sing-box
install_singbox() {
    # 引导换源
    printf "是否需要切换为国内清华大学镜像源并自动启用社区依赖库？[Y/n]: "
    read -r need_mirror
    if [ "$need_mirror" != "n" ] && [ "$need_mirror" != "N" ]; then
        change_mirror
    fi

    # 自动检测架构
    detect_arch

    # 安装依赖
    echo -e "${BLUE}[*] 正在安装必要依赖...${PLAIN}"
    apk add curl jq tar unzip ca-certificates iptables ip6tables iproute2 libcap
    if [ $? -ne 0 ]; then
        echo -e "${RED}[-] 依赖包安装失败！请确认上一步换源是否正常成功，然后重试。${PLAIN}"
        exit 1
    fi

    get_latest_version

    # 下载 Sing-box 主程序
    DOWNLOAD_URL="${GH_PROXY}https://github.com/SagerNet/sing-box/releases/download/v${VERSION}/sing-box-${VERSION}-${SB_ARCH}.tar.gz"
    echo -e "${BLUE}[*] 正在通过加速代理下载 Sing-box v${VERSION}...${PLAIN}"
    
    TEMP_DIR=$(mktemp -d)
    curl -Lo "${TEMP_DIR}/sing-box.tar.gz" "${DOWNLOAD_URL}"
    if [ $? -ne 0 ]; then
        echo -e "${RED}[-] 下载失败，请确认您的网络是否可以访问加速代理！${PLAIN}"
        rm -rf "${TEMP_DIR}"
        exit 1
    fi

    echo -e "${BLUE}[*] 正在解压...${PLAIN}"
    tar -zxf "${TEMP_DIR}/sing-box.tar.gz" -C "${TEMP_DIR}"
    if [ $? -ne 0 ]; then
        echo -e "${RED}[-] 解压失败！${PLAIN}"
        rm -rf "${TEMP_DIR}"
        exit 1
    fi

    # 移动主程序并授权
    echo -e "${BLUE}[*] 正在安装二进制程序...${PLAIN}"
    mv "${TEMP_DIR}/sing-box-${VERSION}-${SB_ARCH}/sing-box" "${BINARY_PATH}"
    chmod +x "${BINARY_PATH}"
    setcap 'cap_net_admin,cap_net_bind_service=+ep' "${BINARY_PATH}" 2>/dev/null

    # 交互式设定 API 面板端口与 Secret
    printf "请输入 Web 面板 API 监听端口 (默认 9090): "
    read -r API_PORT
    [ -z "$API_PORT" ] && API_PORT="9090"

    printf "请输入 Web 面板访问密钥/Secret (默认 singbox123): "
    read -r API_SECRET
    [ -z "$API_SECRET" ] && API_SECRET="singbox123"

    # 下载并部署 Web UI 面板 (Yacd-meta)
    echo -e "${BLUE}[*] 正在通过加速代理拉取控制面板 (Yacd-meta)...${PLAIN}"
    mkdir -p "${CONFIG_DIR}/ui"
    TEMP_ZIP="${TEMP_DIR}/yacd.zip"
    
    curl -Lo "${TEMP_ZIP}" "${GH_PROXY}https://github.com/MetaCubeX/Yacd-meta/archive/gh-pages.zip" 2>/dev/null
    if [ $? -eq 0 ] && [ -f "${TEMP_ZIP}" ]; then
        unzip -q "${TEMP_ZIP}" -d "${TEMP_DIR}"
        if [ -d "${TEMP_DIR}/Yacd-meta-gh-pages" ]; then
            mv "${TEMP_DIR}/Yacd-meta-gh-pages"/* "${CONFIG_DIR}/ui/" 2>/dev/null
            echo -e "${GREEN}[+] Web 面板本地下载并部署成功！${PLAIN}"
        fi
    else
        echo -e "${YELLOW}[!] Web 面板通过代理下载失败。${PLAIN}"
    fi

    rm -rf "${TEMP_DIR}"

    # 创建基础配置
    if [ ! -f "${CONFIG_FILE}" ]; then
        echo -e "${BLUE}[*] 正在创建包含 Clash API 面板的基础配置...${PLAIN}"
        cat <<EOF > "${CONFIG_FILE}"
{
  "log": {
    "level": "info",
    "timestamp": true
  },
  "dns": {
    "servers": [
      {
        "tag": "dns_direct",
        "address": "1.1.1.1",
        "detour": "direct"
      }
    ]
  },
  "inbounds": [
    {
      "type": "mixed",
      "tag": "mixed-in",
      "listen": "::",
      "listen_port": 2080,
      "sniff": true
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "rules": [
      {
        "outbound": "direct"
      }
    ]
  },
  "experimental": {
    "cache_file": {
      "enabled": true,
      "path": "/etc/sing-box/cache.db"
    },
    "clash_api": {
      "external_controller": "0.0.0.0:${API_PORT}",
      "external_ui": "ui",
      "external_ui_download_url": "${GH_PROXY}https://github.com/MetaCubeX/Yacd-meta/archive/gh-pages.zip",
      "secret": "${API_SECRET}",
      "default_mode": "rule"
    }
  }
}
EOF
    else
        echo -e "${YELLOW}[!] 检测到已存在配置文件。为避免覆盖，未自动替换原有配置。${PLAIN}"
    fi

    # 编写 OpenRC 服务管理脚本
    echo -e "${BLUE}[*] 正在创建 OpenRC 服务脚本...${PLAIN}"
    cat <<'EOF' > "${INIT_PATH}"
#!/sbin/openrc-run

name="sing-box"
description="sing-box universal proxy platform"

command="/usr/local/bin/sing-box"
command_args="run -c /etc/sing-box/config.json"
command_background="yes"
pidfile="/run/sing-box.pid"
output_log="/var/log/sing-box.log"
error_log="/var/log/sing-box.err"

depend() {
    need net
    after firewall
}

start_pre() {
    if [ ! -f "/etc/sing-box/config.json" ]; then
        eerror "Configuration file /etc/sing-box/config.json missing!"
        return 1
    fi
    $command check -c /etc/sing-box/config.json >/dev/null 2>&1
    if [ $? -ne 0 ]; then
        eerror "Configuration check failed!"
        return 1
    fi
}
EOF
    chmod +x "${INIT_PATH}"

    # 设置开机自启并启动服务
    echo -e "${BLUE}[*] 正在启动 Sing-box 并设置开机自启...${PLAIN}"
    rc-update add sing-box default
    rc-service sing-box restart

    # 检查 TUN 状态
    check_tun

    # 获取当前容器的第一个局域网 IP
    LXC_IP=$(ip addr | grep -E 'inet ' | grep -v '127.0.0.1' | awk '{print $2}' | cut -d/ -f1 | head -n1)

    echo -e "=================================================="
    echo -e "${GREEN}[+] Sing-box 安装与服务初始化完成！${PLAIN}"
    echo -e "=================================================="
    echo -e "  - 检测到系统架构: ${RAW_ARCH}"
    echo -e "  - 配置文件路径: ${CONFIG_FILE}"
    echo -e "  - 面板访问地址: http://${LXC_IP:-IP}:${API_PORT}/ui/"
    echo -e "  - API 密钥/Secret: ${API_SECRET}"
    echo -e "=================================================="
}

# 卸载 Sing-box
uninstall_singbox() {
    echo -e "${YELLOW}[*] 正在停止服务并清理程序...${PLAIN}"
    rc-service sing-box stop 2>/dev/null
    rc-update del sing-box default 2>/dev/null
    
    rm -f "${BINARY_PATH}"
    rm -f "${INIT_PATH}"
    
    printf "是否同时删除配置文件与面板目录 (%s)? [y/N]: " "$CONFIG_DIR"
    read -r rm_config
    case "$rm_config" in
        [yY][eE][sS]|[yY])
            rm -rf "${CONFIG_DIR}"
            echo -e "${GREEN}[+] 配置与面板文件已成功清理。${PLAIN}"
            ;;
        *)
            echo -e "${YELLOW}[*] 已保留配置文件目录。${PLAIN}"
            ;;
    esac
    
    echo -e "${GREEN}[+] Sing-box 卸载完成。${PLAIN}"
}

# 查询服务状态
show_status() {
    if [ -f "${INIT_PATH}" ]; then
        rc-service sing-box status
        echo -e "${BLUE}--- 最近 15 行日志 ---${PLAIN}"
        if [ -f /var/log/sing-box.log ]; then
            tail -n 15 /var/log/sing-box.log
        else
            echo -e "${YELLOW}未检测到日志文件，服务可能尚未启动或未生成日志。${PLAIN}"
        fi
    else
        echo -e "${RED}[-] 未检测到 Sing-box 服务安装记录。${PLAIN}"
    fi
}

# 检查配置文件语法
check_config() {
    if [ -f "${BINARY_PATH}" ]; then
        if [ -f "${CONFIG_FILE}" ]; then
            "${BINARY_PATH}" check -c "${CONFIG_FILE}"
            if [ $? -eq 0 ]; then
                echo -e "${GREEN}[+] 配置文件格式合法！${PLAIN}"
            else
                echo -e "${RED}[-] 配置文件存在错误，请检查日志。${PLAIN}"
            fi
        else
            echo -e "${RED}[-] 配置文件 ${CONFIG_FILE} 不存在。${PLAIN}"
        fi
    else
        echo -e "${RED}[-] 找不到 Sing-box 二进制文件。${PLAIN}"
    fi
}

# 交互主菜单
menu() {
    clear
    echo -e "=========================================="
    echo -e "   Alpine Linux & LXC Sing-box 安装工具  "
    echo -e "=========================================="
    echo -e " 1. 安装 / 升级 Sing-box"
    echo -e " 2. 单独执行换源 (切换为国内清华源并启用社区依赖库)"
    echo -e " 3. 卸载 Sing-box"
    echo -e " 4. 查看服务状态与日志"
    echo -e " 5. 校验配置文件格式"
    echo -e " 6. 校验 LXC TUN 兼容性"
    echo -e " 0. 退出脚本"
    echo -e "=========================================="
    printf "请输入选项 [0-6]: "
    read -r choice
    case "$choice" in
        1) install_singbox ;;
        2) change_mirror ;;
        3) uninstall_singbox ;;
        4) show_status ;;
        5) check_config ;;
        6) check_tun ;;
        0) exit 0 ;;
        *)
            echo -e "${RED}请输入正确的选项！${PLAIN}"
            sleep 1
            menu
            ;;
    esac
}

menu
OUTER_EOF
chmod +x /tmp/singbox_install.sh && /tmp/singbox_install.sh
