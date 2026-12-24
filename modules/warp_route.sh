#!/bin/bash
# 出口分流模块（挂载自定义 SOCKS5 住宅/落地代理，解决高风险机房/容器 IP 问题）

restart_lite_xray_checked() {
    local cfg="$1"
    local backup="${2:-}"
    local xray_bin="$BASE_DIR/lite/xray"
    local pid_file="$BASE_DIR/lite/xray.pid"
    local log_file="$BASE_DIR/lite/xray.log"
    local new_pid

    if [ ! -x "$xray_bin" ]; then
        echo -e "${RED}❌ 未找到可执行的 ${xray_bin}${PLAIN}"
        return 1
    fi

    stop_pidfile "$pid_file" "xray"
    if has_cmd nohup; then
        nohup "$xray_bin" run -c "$cfg" > "$log_file" 2>&1 &
    else
        "$xray_bin" run -c "$cfg" > "$log_file" 2>&1 &
    fi
    new_pid=$!
    disown "$new_pid" 2>/dev/null || true

    sleep 1
    if kill -0 "$new_pid" 2>/dev/null; then
        printf '%s\n' "$new_pid" > "$pid_file"
        return 0
    fi

    echo -e "${RED}❌ Xray 重启失败，日志如下:${PLAIN}"
    cat "$log_file" 2>/dev/null || true
    if [ -n "$backup" ] && [ -s "$backup" ]; then
        echo -e "${YELLOW}正在从备份回滚配置并恢复 Xray...${PLAIN}"
        cp -f "$backup" "$cfg"
        if has_cmd nohup; then
            nohup "$xray_bin" run -c "$cfg" > "$log_file" 2>&1 &
        else
            "$xray_bin" run -c "$cfg" > "$log_file" 2>&1 &
        fi
        new_pid=$!
        disown "$new_pid" 2>/dev/null || true
        sleep 1
        if kill -0 "$new_pid" 2>/dev/null; then
            printf '%s\n' "$new_pid" > "$pid_file"
        fi
    fi
    return 1
}

render_socks_config() {
    local cfg="$1"
    local out_cfg="$2"
    local mode="$3"
    local s_host="$4"
    local s_port="$5"
    local s_user="$6"
    local s_pass="$7"

    CFG_PATH="$cfg" OUT_PATH="$out_cfg" SOCKS_MODE="$mode" \
    S_HOST="$s_host" S_PORT="$s_port" S_USER="$s_user" S_PASS="$s_pass" \
    python3 - << 'PYEOF'
import json, os

with open(os.environ["CFG_PATH"], "r", encoding="utf-8") as f:
    data = json.load(f)

host = os.environ["S_HOST"]
port = int(os.environ["S_PORT"])
user = os.environ["S_USER"]
passwd = os.environ["S_PASS"]
mode = os.environ["SOCKS_MODE"]

if mode == "flat":
    settings = {"address": host, "port": port}
    if user:
        settings["user"] = user
        settings["pass"] = passwd
else:
    server = {"address": host, "port": port}
    if user:
        server["users"] = [{"user": user, "pass": passwd}]
    settings = {"servers": [server]}

data["outbounds"] = [{
    "tag": "socks-out",
    "protocol": "socks",
    "settings": settings
}]

with open(os.environ["OUT_PATH"], "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
PYEOF
}

set_socks5_outbound() {
    local cfg="$BASE_DIR/lite/xray.json"
    local xray_bin="$BASE_DIR/lite/xray"
    local backup="${cfg}.bak"
    local tmp_cfg="${cfg}.tmp.$$"
    local s_host="" s_port="" s_user="" s_pass="" matched_mode=""

    if [ ! -s "$cfg" ]; then
        echo -e "${RED}未找到 ${cfg}，请先部署容器/Argo 节点！${PLAIN}"
        return 1
    fi
    if [ ! -x "$xray_bin" ]; then
        echo -e "${RED}未找到 ${xray_bin}，请先部署容器/Argo 节点！${PLAIN}"
        return 1
    fi
    if ! has_cmd python3; then
        echo -e "${RED}❌ 当前环境未安装 python3，无法安全修改 JSON 配置（可在主菜单「5. 系统运维工具」中安装）。${PLAIN}"
        return 1
    fi

    read -r -p "请输入住宅/落地 SOCKS5 代理 IP 或域名: " s_host
    if ! is_valid_host "$s_host"; then
        echo -e "${RED}❌ 无效的代理地址: ${s_host}${PLAIN}"
        return 1
    fi
    read -r -p "请输入端口: " s_port
    if ! is_valid_port "$s_port"; then
        echo -e "${RED}❌ 无效的端口: ${s_port}（需为 1-65535 整数）。${PLAIN}"
        return 1
    fi
    read -r -p "请输入用户名 (无认证直接回车): " s_user
    if [ -n "$s_user" ]; then
        read -r -s -p "请输入密码: " s_pass
        echo ""
    fi

    # 优先检测新版扁平格式 (Xray-core PR #7505+)，失败自动回退旧版 servers[] 格式
    for mode in flat legacy; do
        if ! render_socks_config "$cfg" "$tmp_cfg" "$mode" "$s_host" "$s_port" "$s_user" "$s_pass"; then
            rm -f "$tmp_cfg"
            echo -e "${RED}❌ 生成 SOCKS5 配置失败！${PLAIN}"
            return 1
        fi
        if "$xray_bin" run -test -c "$tmp_cfg" >/dev/null 2>&1; then
            matched_mode="$mode"
            break
        fi
    done

    if [ -z "$matched_mode" ]; then
        echo -e "${RED}❌ 新版扁平格式与旧版 servers[] 格式均未通过 Xray 校验，未修改原配置:${PLAIN}"
        "$xray_bin" run -test -c "$tmp_cfg" 2>&1 || true
        rm -f "$tmp_cfg"
        return 1
    fi

    if ! cp -f "$cfg" "$backup"; then
        echo -e "${RED}❌ 备份原配置失败: ${backup}${PLAIN}"
        rm -f "$tmp_cfg"
        return 1
    fi

    if ! mv -f "$tmp_cfg" "$cfg"; then
        rm -f "$tmp_cfg"
        echo -e "${RED}❌ 替换配置文件失败！${PLAIN}"
        return 1
    fi

    if restart_lite_xray_checked "$cfg" "$backup"; then
        echo -e "${GREEN}✅ 已将 Xray 出口切换为自定义 SOCKS5 (${s_host}:${s_port}, 格式: ${matched_mode}) 并重启生效！${PLAIN}"
        echo -e "${YELLOW}ℹ️ 原配置已备份至: ${backup}${PLAIN}"
        return 0
    else
        echo -e "${RED}❌ 切换 SOCKS5 出口后重启失败，请检查代理信息或日志。${PLAIN}"
        return 1
    fi
}

reset_freedom_outbound() {
    local cfg="$BASE_DIR/lite/xray.json"
    local xray_bin="$BASE_DIR/lite/xray"
    local backup="${cfg}.bak"
    local tmp_cfg="${cfg}.tmp.$$"

    if [ ! -s "$cfg" ]; then
        echo -e "${RED}未找到配置文件: ${cfg}${PLAIN}"
        return 1
    fi
    if [ ! -x "$xray_bin" ]; then
        echo -e "${RED}未找到 ${xray_bin}${PLAIN}"
        return 1
    fi
    if ! has_cmd python3; then
        echo -e "${RED}❌ 当前环境未安装 python3，无法安全修改 JSON 配置。${PLAIN}"
        return 1
    fi

    if ! CFG_PATH="$cfg" OUT_PATH="$tmp_cfg" python3 - << 'PYEOF'
import json, os

with open(os.environ["CFG_PATH"], "r", encoding="utf-8") as f:
    data = json.load(f)

data["outbounds"] = [{"tag": "direct", "protocol": "freedom"}]

with open(os.environ["OUT_PATH"], "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
PYEOF
    then
        rm -f "$tmp_cfg"
        echo -e "${RED}❌ 生成直连配置失败！${PLAIN}"
        return 1
    fi

    if ! "$xray_bin" run -test -c "$tmp_cfg" >/dev/null 2>&1; then
        echo -e "${RED}❌ 生成的直连配置未通过校验:${PLAIN}"
        "$xray_bin" run -test -c "$tmp_cfg" 2>&1 || true
        rm -f "$tmp_cfg"
        return 1
    fi

    if ! cp -f "$cfg" "$backup"; then
        rm -f "$tmp_cfg"
        echo -e "${RED}❌ 备份原配置失败: ${backup}${PLAIN}"
        return 1
    fi

    if ! mv -f "$tmp_cfg" "$cfg"; then
        rm -f "$tmp_cfg"
        echo -e "${RED}❌ 替换配置文件失败！${PLAIN}"
        return 1
    fi

    if restart_lite_xray_checked "$cfg" "$backup"; then
        echo -e "${GREEN}✅ 已恢复默认直连出口 (freedom) 并重启生效！${PLAIN}"
        return 0
    fi
    return 1
}

menu_warp_route() {
    echo -e "${YELLOW}=== 出口分流与降风险模块 (SOCKS5 代理) ===${PLAIN}"
    echo "1. 挂载自定义 SOCKS5 住宅/落地出口 (解决高风险 IP)"
    echo "2. 恢复默认直连出口 (freedom)"
    echo "0. 返回主菜单"
    read -r -p "请选择 [0-2]: " opt || return
    case "$opt" in
        1) set_socks5_outbound ;;
        2) reset_freedom_outbound ;;
        0) return ;;
        *) echo -e "${RED}无效选项！${PLAIN}" ;;
    esac
}
