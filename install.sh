#!/bin/bash
# XiaoHe-Box (小何全能 Linux 工具箱) 总入口

REPO_RAW="${XIAOHE_REPO_RAW:-https://raw.githubusercontent.com/hezhanleiok/xiaohe-box/main}"
SCRIPT_PATH="${BASH_SOURCE[0]:-}"
SCRIPT_DIR=""
if [ -n "$SCRIPT_PATH" ] && [ -f "$SCRIPT_PATH" ]; then
    SCRIPT_DIR=$(cd "$(dirname "$SCRIPT_PATH")" 2>/dev/null && pwd || true)
fi

if [ "$(id -u)" -eq 0 ]; then
    IS_ROOT_INIT=true
    BASE_DIR="/opt/xiaohe-box"
    BIN_DIR="/usr/local/bin"
else
    IS_ROOT_INIT=false
    if [ -z "${HOME:-}" ] || [ ! -d "${HOME:-}" ] || [ ! -w "${HOME:-}" ]; then
        SAFE_HOME="/tmp/.xiaohe-home-$(id -u)"
        mkdir -p "$SAFE_HOME" 2>/dev/null || true
        HOME="$SAFE_HOME"
    fi
    BASE_DIR="$HOME/.xiaohe-box"
    BIN_DIR="$HOME/.local/bin"
fi

fetch_module_file() {
    local url="$1"
    local dest="$2"
    local tmp="${dest}.tmp.$$"

    rm -f "$tmp"
    if command -v curl >/dev/null 2>&1; then
        if ! curl -fsSL --retry 2 --connect-timeout 10 --max-time 60 "$url" -o "$tmp"; then
            rm -f "$tmp"
            return 1
        fi
    elif command -v wget >/dev/null 2>&1; then
        if ! wget -q --timeout=20 --tries=2 "$url" -O "$tmp"; then
            rm -f "$tmp"
            return 1
        fi
    else
        echo "❌ 未检测到 curl 或 wget，无法拉取模块: $url" >&2
        return 1
    fi

    if [ ! -s "$tmp" ] || ! bash -n "$tmp" 2>/dev/null; then
        echo "❌ 下载的文件无效或存在语法错误: $url" >&2
        rm -f "$tmp"
        return 1
    fi

    mv -f "$tmp" "$dest" && chmod +x "$dest"
}

ensure_bin_in_path() {
    [ "$IS_ROOT_INIT" = "true" ] && return 0

    case ":${PATH:-}:" in
        *":$BIN_DIR:"*) return 0 ;;
    esac

    local path_line="export PATH=\"\$HOME/.local/bin:\$PATH\""
    if [ "$BIN_DIR" != "$HOME/.local/bin" ]; then
        path_line="export PATH=\"${BIN_DIR}:\$PATH\""
    fi

    local rc_file updated_files=""
    for rc_file in "$HOME/.bashrc" "$HOME/.profile"; do
        if [ -f "$rc_file" ] && grep -Fq "$BIN_DIR" "$rc_file" 2>/dev/null; then
            continue
        fi
        if [ -f "$rc_file" ] && grep -Fq '$HOME/.local/bin' "$rc_file" 2>/dev/null && [ "$BIN_DIR" = "$HOME/.local/bin" ]; then
            continue
        fi
        if printf '\n# XiaoHe-Box shortcut PATH\n%s\n' "$path_line" >> "$rc_file" 2>/dev/null; then
            updated_files="${updated_files:+${updated_files} 和 }${rc_file}"
        fi
    done

    export PATH="${BIN_DIR}:${PATH:-}"
    if [ -n "$updated_files" ]; then
        echo "ℹ️ 已将 ${BIN_DIR} 追加至 ${updated_files}，请执行 source ~/.bashrc（或 ~/.profile）或重开终端生效。"
    else
        echo "ℹ️ ${BIN_DIR} 尚未在当前 \$PATH 中，请执行 source ~/.bashrc（或 ~/.profile）或重开终端生效。"
    fi
}

sync_modules() {
    local mode="${1:-}"
    local failed=0
    local f

    if ! mkdir -p "$BASE_DIR/core" "$BASE_DIR/modules" "$BIN_DIR" 2>/dev/null; then
        echo "❌ 无法创建安装目录: $BASE_DIR 或 $BIN_DIR" >&2
        return 1
    fi

    local files=(
        "install.sh"
        "core/env.sh"
        "core/sub.sh"
        "modules/vps_base.sh"
        "modules/cert.sh"
        "modules/proxy_lite.sh"
        "modules/proxy_full.sh"
        "modules/warp_route.sh"
    )

    for f in "${files[@]}"; do
        if [ ! -s "$BASE_DIR/$f" ] || [ "$mode" = "force" ]; then
            if [ "$mode" != "force" ] && [ -n "$SCRIPT_DIR" ] && [ -s "$SCRIPT_DIR/$f" ] && [ "$SCRIPT_DIR" != "$BASE_DIR" ]; then
                if ! cp -f "$SCRIPT_DIR/$f" "$BASE_DIR/$f" || ! chmod +x "$BASE_DIR/$f"; then
                    echo "❌ 复制本地模块失败: $f" >&2
                    failed=1
                fi
            else
                if ! fetch_module_file "${REPO_RAW}/${f}" "$BASE_DIR/$f"; then
                    echo "❌ 拉取模块失败: $f" >&2
                    failed=1
                fi
            fi
        fi
    done

    if [ -f "$BASE_DIR/install.sh" ]; then
        if ! ln -sf "$BASE_DIR/install.sh" "$BIN_DIR/xiaohe" || ! ln -sf "$BASE_DIR/install.sh" "$BIN_DIR/xh"; then
            echo "⚠️ 快捷命令软链接创建失败，请检查 ${BIN_DIR} 权限。" >&2
        else
            ensure_bin_in_path
        fi
    fi

    return "$failed"
}

load_modules() {
    local mod
    local mods=(
        "core/env.sh"
        "core/sub.sh"
        "modules/vps_base.sh"
        "modules/cert.sh"
        "modules/proxy_lite.sh"
        "modules/proxy_full.sh"
        "modules/warp_route.sh"
    )
    for mod in "${mods[@]}"; do
        if [ ! -s "$BASE_DIR/$mod" ]; then
            echo "❌ 缺少关键模块: ${BASE_DIR}/${mod}，请检查网络或依赖（curl/wget）。" >&2
            return 1
        fi
        # shellcheck source=/dev/null
        source "$BASE_DIR/$mod" || {
            echo "❌ 加载模块失败: ${BASE_DIR}/${mod}" >&2
            return 1
        }
    done
    init_env
    return 0
}

if ! sync_modules; then
    echo "⚠️ 部分模块同步失败，尝试使用本地已有模块继续..." >&2
fi
load_modules || exit 1

show_main_menu() {
    local choice
    while true; do
        if [ -t 1 ] && command -v clear >/dev/null 2>&1; then
            clear 2>/dev/null || true
        fi
        echo -e "======================================================"
        echo -e "${GREEN}          XiaoHe-Box (小何全能多环境工具箱)          ${PLAIN}"
        echo -e "  系统: ${BLUE}${OS_NAME}${PLAIN} | 架构: ${BLUE}${ARCH}${PLAIN} | 模式: ${YELLOW}${ENV_MODE}${PLAIN}"
        echo -e "  快捷命令: ${GREEN}xiaohe${PLAIN} / ${GREEN}xh${PLAIN} | 直达: ${GREEN}status${PLAIN} / ${GREEN}sub${PLAIN} / ${GREEN}restart${PLAIN}"
        echo -e "======================================================"
        echo -e " ${GREEN}1.${PLAIN} 低配 / 容器 / 沙盒双协议引擎 (Hysteria2 + Argo 隧道 + 批量优选)"
        echo -e " ${GREEN}2.${PLAIN} 高配 VPS 引擎 (VLESS-Reality / 3x-ui 面板)"
        echo -e " ${GREEN}3.${PLAIN} 出口分流降风险 (挂载 SOCKS5 住宅代理 / 恢复直连)"
        echo -e " ${GREEN}4.${PLAIN} SSL 证书管理 (acme.sh 正式证书 / 自签证书)"
        echo -e " ${GREEN}5.${PLAIN} 系统运维工具 (依赖安装 / BBR / Swap / 端口管理)"
        echo -e " ${GREEN}6.${PLAIN} 查看当前节点链接与订阅信息"
        echo -e "------------------------------------------------------"
        echo -e " ${YELLOW}9.${PLAIN} 在线更新 XiaoHe-Box 到最新版本"
        echo -e " ${RED}0.${PLAIN} 退出工具箱"
        echo -e "======================================================"
        if ! read -r -p "请输入数字选择功能 [0-9]: " choice; then
            echo ""
            exit 0
        fi

        case "$choice" in
            1) menu_proxy_lite ;;
            2) menu_proxy_full ;;
            3) menu_warp_route ;;
            4) menu_cert ;;
            5) menu_vps_base ;;
            6) show_sub_info ;;
            9)
                if sync_modules "force" && load_modules; then
                    echo -e "${GREEN}✅ 更新完成并已重新加载最新模块！${PLAIN}"
                else
                    echo -e "${RED}❌ 更新失败，请检查网络连接或 GitHub 访问状况！${PLAIN}"
                fi
                ;;
            0) exit 0 ;;
            *) echo -e "${RED}无效输入，请重新选择！${PLAIN}" ;;
        esac

        echo ""
        if ! read -r -p "按回车键返回主菜单..." _; then
            echo ""
            exit 0
        fi
    done
}

show_cli_usage() {
    cat << 'EOF'
用法: xiaohe [子命令]
  (无参数)    启动交互式主菜单
  status      查看 xray / cloudflared / hysteria / http.server / keepalive 运行状态与 PID
  sub         直接输出当前明文节点链接与 Base64 订阅
  restart     一键重启容器/沙盒代理服务（临时隧道会自动刷新订阅）
  help        显示本帮助信息
EOF
}

if [ "$#" -gt 0 ]; then
    case "$1" in
        status)
            show_lite_status
            exit $?
            ;;
        sub)
            show_sub_info
            exit $?
            ;;
        restart)
            restart_lite_services
            exit $?
            ;;
        help|-h|--help)
            show_cli_usage
            exit 0
            ;;
        *)
            echo "❌ 未知子命令: $1" >&2
            show_cli_usage >&2
            exit 1
            ;;
    esac
fi

show_main_menu
