#!/bin/bash
# 系统运维与基础工具模块

run_as_root() {
    if [ "$IS_ROOT" = "true" ]; then
        "$@"
    elif has_cmd sudo; then
        sudo "$@"
    else
        echo -e "${RED}❌ 当前非 root 用户且系统未安装 sudo，无法执行特权操作！${PLAIN}"
        return 1
    fi
}

install_base_deps() {
    echo -e "${BLUE}正在安装基础依赖 (curl, wget, unzip, socat, ca-certificates, openssl, python3, procps)...${PLAIN}"
    local rc=1
    case "$PKG_MGR" in
        apt)
            run_as_root env DEBIAN_FRONTEND=noninteractive apt-get update -y && \
            run_as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
                curl wget unzip socat ca-certificates openssl python3 procps iproute2 psmisc
            rc=$?
            ;;
        yum|dnf)
            run_as_root "$PKG_MGR" install -y \
                curl wget unzip socat ca-certificates openssl python3 procps-ng iproute psmisc
            rc=$?
            ;;
        apk)
            run_as_root apk add --no-cache \
                curl wget unzip socat ca-certificates openssl python3 bash procps iproute2 psmisc
            rc=$?
            ;;
        *)
            echo -e "${RED}未识别的包管理器，请手动安装 curl、unzip、openssl 和 python3。${PLAIN}"
            return 1
            ;;
    esac

    if [ "$rc" -eq 0 ]; then
        echo -e "${GREEN}✅ 基础依赖安装完成！${PLAIN}"
        return 0
    else
        echo -e "${RED}❌ 基础依赖安装失败（退出码: ${rc}），请检查权限与软件源！${PLAIN}"
        return 1
    fi
}

enable_bbr() {
    if [ "$IS_ROOT" != "true" ]; then
        echo -e "${RED}❌ 开启 BBR 需要 root 权限。${PLAIN}"
        return 1
    fi
    if has_cmd systemd-detect-virt && systemd-detect-virt --container >/dev/null 2>&1; then
        echo -e "${YELLOW}⚠️ 当前处于容器虚拟化环境，内核参数由宿主机控制，无法开启 BBR。${PLAIN}"
        return 1
    fi
    if [ ! -w /proc/sys/net/ipv4/tcp_congestion_control ]; then
        echo -e "${YELLOW}⚠️ 当前环境内核参数不可写（可能是受限容器/沙盒），无法开启 BBR。${PLAIN}"
        return 1
    fi

    if ! grep -Eq '^[[:space:]]*net\.core\.default_qdisc[[:space:]]*=[[:space:]]*fq([[:space:]]|$)' /etc/sysctl.conf 2>/dev/null; then
        echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
    fi
    if ! grep -Eq '^[[:space:]]*net\.ipv4\.tcp_congestion_control[[:space:]]*=[[:space:]]*bbr([[:space:]]|$)' /etc/sysctl.conf 2>/dev/null; then
        echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
    fi

    if ! sysctl -p >/dev/null 2>&1; then
        echo -e "${RED}❌ 执行 sysctl -p 失败，请检查内核版本（BBR 需要 Linux 4.9+）。${PLAIN}"
        return 1
    fi

    local algo
    algo=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "unknown")
    if [ "$algo" = "bbr" ]; then
        echo -e "${GREEN}✅ BBR 已启用，当前算法: ${algo}${PLAIN}"
        return 0
    else
        echo -e "${YELLOW}⚠️ 配置已写入，但当前算法仍为: ${algo}（内核可能不支持 BBR 或需重启）。${PLAIN}"
        return 1
    fi
}

manage_swap() {
    if [ "$IS_ROOT" != "true" ]; then
        echo -e "${YELLOW}⚠️ 非 root 权限无法创建 Swap 虚拟内存。${PLAIN}"
        return 1
    fi
    if has_cmd systemd-detect-virt && systemd-detect-virt --container >/dev/null 2>&1; then
        echo -e "${YELLOW}⚠️ 容器环境通常不支持创建 Swap 虚拟内存。${PLAIN}"
        return 1
    fi

    local swap_mb="" avail_mb=""
    read -r -p "请输入要创建的 Swap 大小 (单位 MB，例如 1024): " swap_mb
    [ -z "$swap_mb" ] && return 0
    if ! is_positive_int "$swap_mb"; then
        echo -e "${RED}❌ Swap 大小必须为正整数（单位 MB）！${PLAIN}"
        return 1
    fi

    if has_cmd df; then
        avail_mb=$(df -Pm / 2>/dev/null | awk 'NR==2 {print $4}' || true)
        if is_positive_int "$avail_mb" && [ "$swap_mb" -ge "$avail_mb" ]; then
            echo -e "${RED}❌ 根分区可用空间不足（当前可用 ${avail_mb}MB，请求 ${swap_mb}MB）。${PLAIN}"
            return 1
        fi
    fi

    swapoff /swapfile 2>/dev/null || true
    rm -f /swapfile

    if dd --help 2>&1 | grep -q 'status='; then
        dd if=/dev/zero of=/swapfile bs=1M count="$swap_mb" status=progress || { rm -f /swapfile; echo -e "${RED}❌ 创建 /swapfile 失败！${PLAIN}"; return 1; }
    else
        dd if=/dev/zero of=/swapfile bs=1M count="$swap_mb" || { rm -f /swapfile; echo -e "${RED}❌ 创建 /swapfile 失败！${PLAIN}"; return 1; }
    fi

    chmod 600 /swapfile || { rm -f /swapfile; return 1; }
    mkswap /swapfile || { rm -f /swapfile; echo -e "${RED}❌ mkswap 失败！${PLAIN}"; return 1; }
    swapon /swapfile || { rm -f /swapfile; echo -e "${RED}❌ swapon 失败（当前内核/容器可能禁止开启 Swap）！${PLAIN}"; return 1; }

    grep -Eq '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab 2>/dev/null || echo "/swapfile none swap sw 0 0" >> /etc/fstab
    echo -e "${GREEN}✅ ${swap_mb}MB Swap 虚拟内存已启用！${PLAIN}"
    has_cmd free && free -h
    return 0
}

manage_ports() {
    local p_opt="" port=""
    echo -e "${YELLOW}--- 端口与防火墙管理 ---${PLAIN}"
    echo "1. 查看当前监听端口"
    echo "2. 放行指定端口 (UFW / Firewalld)"
    echo "3. 强制释放占用端口"
    read -r -p "请选择 [1-3]: " p_opt || return
    case "$p_opt" in
        1)
            if has_cmd ss; then
                ss -tulnp
            elif has_cmd netstat; then
                netstat -tulnp
            else
                echo -e "${YELLOW}未检测到 ss 或 netstat，请先安装基础依赖 (iproute2)。${PLAIN}"
                return 1
            fi
            ;;
        2)
            read -r -p "请输入端口号: " port
            if ! is_valid_port "$port"; then
                echo -e "${RED}❌ 无效端口号: ${port}（需为 1-65535 整数）。${PLAIN}"
                return 1
            fi
            if has_cmd ufw; then
                if run_as_root ufw allow "${port}/tcp" && run_as_root ufw allow "${port}/udp"; then
                    echo -e "${GREEN}✅ UFW 已放行端口 ${port} (TCP/UDP)。${PLAIN}"
                else
                    echo -e "${RED}❌ UFW 放行端口 ${port} 失败！${PLAIN}"
                    return 1
                fi
            elif has_cmd firewall-cmd; then
                if run_as_root firewall-cmd --zone=public --add-port="${port}/tcp" --permanent && \
                   run_as_root firewall-cmd --zone=public --add-port="${port}/udp" --permanent && \
                   run_as_root firewall-cmd --reload; then
                    echo -e "${GREEN}✅ Firewalld 已放行端口 ${port} (TCP/UDP)。${PLAIN}"
                else
                    echo -e "${RED}❌ Firewalld 放行端口 ${port} 失败！${PLAIN}"
                    return 1
                fi
            else
                echo -e "${YELLOW}未检测到 UFW 或 Firewalld，请检查云厂商安全组设置。${PLAIN}"
            fi
            ;;
        3)
            read -r -p "请输入要释放的端口号: " port
            if ! is_valid_port "$port"; then
                echo -e "${RED}❌ 无效端口号: ${port}（需为 1-65535 整数）。${PLAIN}"
                return 1
            fi
            if ! has_cmd fuser; then
                echo -e "${RED}❌ 未检测到 fuser（请先安装基础依赖 psmisc）。${PLAIN}"
                return 1
            fi
            if run_as_root fuser -k "${port}/tcp" 2>/dev/null; then
                echo -e "${GREEN}✅ 已释放占用端口 ${port}/tcp 的进程。${PLAIN}"
            else
                echo -e "${YELLOW}⚠️ 端口 ${port}/tcp 未被占用或释放失败。${PLAIN}"
            fi
            ;;
        *)
            echo -e "${RED}无效选项！${PLAIN}"
            ;;
    esac
}

menu_vps_base() {
    echo -e "${YELLOW}=== 系统运维与基础工具 ===${PLAIN}"
    echo "1. 一键安装常用基础依赖 (curl/unzip/openssl/python3)"
    echo "2. 一键开启 BBR 拥塞控制加速"
    echo "3. 添加 Swap 虚拟内存 (低配小鸡防 OOM)"
    echo "4. 端口查询与防火墙放行"
    echo "0. 返回主菜单"
    read -r -p "请选择 [0-4]: " opt || return
    case "$opt" in
        1) install_base_deps ;;
        2) enable_bbr ;;
        3) manage_swap ;;
        4) manage_ports ;;
        0) return ;;
        *) echo -e "${RED}无效选项！${PLAIN}" ;;
    esac
}
