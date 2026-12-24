#!/bin/bash
# 低配 / 容器 / 沙盒专属代理引擎 (Xray VLESS-WS + Cloudflare Argo 隧道 + 保活)

LITE_DIR="$BASE_DIR/lite"
LITE_XRAY_PID="$LITE_DIR/xray.pid"
LITE_CF_PID="$LITE_DIR/cloudflared.pid"
LITE_KEEPALIVE_PID="$LITE_DIR/keepalive.pid"
mkdir -p "$LITE_DIR" 2>/dev/null || echo -e "${RED}❌ 无法创建目录: ${LITE_DIR}${PLAIN}" >&2

download_lite_bins() {
    ensure_supported_arch || return 1
    mkdir -p "$LITE_DIR" || return 1

    if [ ! -x "$LITE_DIR/xray" ] || [ ! -s "$LITE_DIR/xray" ]; then
        echo -e "${BLUE}正在下载 Xray-core (${XRAY_ARCH})...${PLAIN}"
        if ! download_file "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${XRAY_ARCH}.zip" "$LITE_DIR/xray.zip"; then
            echo -e "${RED}❌ Xray-core 下载失败！${PLAIN}"
            return 1
        fi
        if ! extract_xray_zip "$LITE_DIR/xray.zip" "$LITE_DIR"; then
            echo -e "${RED}❌ Xray-core 解压失败（请先安装 unzip 或 python3）！${PLAIN}"
            return 1
        fi
    fi

    if [ ! -x "$LITE_DIR/cloudflared" ] || [ ! -s "$LITE_DIR/cloudflared" ]; then
        echo -e "${BLUE}正在下载 cloudflared (${CF_ARCH})...${PLAIN}"
        if ! download_file "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}" "$LITE_DIR/cloudflared"; then
            echo -e "${RED}❌ cloudflared 下载失败！${PLAIN}"
            return 1
        fi
        chmod +x "$LITE_DIR/cloudflared"
    fi

    if ! "$LITE_DIR/xray" version >/dev/null 2>&1; then
        echo -e "${RED}❌ Xray 二进制无法执行（可能架构不匹配或文件损坏），已清理请重试。${PLAIN}"
        rm -f "$LITE_DIR/xray"
        return 1
    fi
    return 0
}

write_keepalive_script() {
    local sub_port="$1"
    local argo_token="$2"
    local local_port="$3"
    local probe_url="${KEEPALIVE_URL:-https://cp.cloudflare.com/generate_204}"

    # 保存参数供保活重启使用（子 shell 中设置 umask，避免影响主进程）
    (
        umask 077
        {
            printf 'LITE_DIR=%q\n' "$LITE_DIR"
            printf 'SUB_DIR=%q\n' "$SUB_DIR"
            printf 'SUB_PID_FILE=%q\n' "$SUB_PID_FILE"
            printf 'LITE_XRAY_PID=%q\n' "$LITE_XRAY_PID"
            printf 'LITE_CF_PID=%q\n' "$LITE_CF_PID"
            printf 'LOCAL_PORT=%q\n' "$local_port"
            printf 'SUB_PORT=%q\n' "$sub_port"
            printf 'ARGO_TOKEN=%q\n' "$argo_token"
            printf 'PROBE_URL=%q\n' "$probe_url"
        } > "$LITE_DIR/keepalive.env"
    )
    chmod 600 "$LITE_DIR/keepalive.env"

    cat << 'EOF' > "$LITE_DIR/keepalive.sh"
#!/bin/bash
SCRIPT_DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
ENV_FILE="${SCRIPT_DIR}/keepalive.env"
[ -r "$ENV_FILE" ] || exit 1
# shellcheck source=/dev/null
source "$ENV_FILE"

pid_alive() {
    local pf="$1"
    local pid
    [ -f "$pf" ] || return 1
    pid=$(tr -d '[:space:]' < "$pf" 2>/dev/null || true)
    case "$pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$pid" 2>/dev/null
}

spawn_with_pid() {
    local pidf="$1"
    local logf="$2"
    shift 2
    if command -v nohup >/dev/null 2>&1; then
        nohup "$@" </dev/null >> "$logf" 2>&1 &
    else
        "$@" </dev/null >> "$logf" 2>&1 &
    fi
    printf '%s\n' "$!" > "$pidf"
}

while true; do
    if ! pid_alive "$LITE_XRAY_PID" && [ -x "$LITE_DIR/xray" ] && [ -s "$LITE_DIR/xray.json" ]; then
        spawn_with_pid "$LITE_XRAY_PID" "$LITE_DIR/xray.log" "$LITE_DIR/xray" run -c "$LITE_DIR/xray.json"
    fi

    if ! pid_alive "$LITE_CF_PID" && [ -x "$LITE_DIR/cloudflared" ]; then
        if [ -n "$ARGO_TOKEN" ]; then
            TUNNEL_TOKEN="$ARGO_TOKEN" spawn_with_pid "$LITE_CF_PID" "$LITE_DIR/argo.log" "$LITE_DIR/cloudflared" tunnel --no-autoupdate --protocol http2 run
        else
            spawn_with_pid "$LITE_CF_PID" "$LITE_DIR/argo.log" "$LITE_DIR/cloudflared" tunnel --no-autoupdate --url "http://127.0.0.1:${LOCAL_PORT}"
        fi
    fi

    if ! pid_alive "$SUB_PID_FILE" && command -v python3 >/dev/null 2>&1 && [ -d "$SUB_DIR" ]; then
        (cd "$SUB_DIR" && exec python3 -m http.server "$SUB_PORT" --bind 127.0.0.1) >> "$SUB_DIR/http_server.log" 2>&1 &
        printf '%s\n' "$!" > "$SUB_PID_FILE"
    fi

    if command -v curl >/dev/null 2>&1; then
        curl -fsI --connect-timeout 5 --max-time 10 "$PROBE_URL" >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
        wget --spider -q -T 10 "$PROBE_URL" >/dev/null 2>&1 || true
    fi

    date > "$LITE_DIR/.keepalive" 2>/dev/null || true
    sleep 240
done
EOF
    chmod 700 "$LITE_DIR/keepalive.sh"
}

deploy_argo_node() {
    local uuid="" local_port="" argo_token="" argo_domain="" sub_port=""
    local cf_host="${CF_OPTIMIZE_HOST:-cf.877774.xyz}"
    local tmp_cfg xray_pid cf_pid ka_pid i remark1 remark2 node1 node2

    download_lite_bins || return 1

    read -r -p "请输入 UUID [回车随机生成]: " uuid
    if [ -z "$uuid" ]; then
        if ! uuid=$(gen_uuid "$LITE_DIR/xray"); then
            echo -e "${RED}❌ 无法生成随机 UUID（缺少 /proc/sys/kernel/random/uuid、python3 和 od）。${PLAIN}"
            return 1
        fi
        echo -e "${BLUE}已自动生成 UUID: ${uuid}${PLAIN}"
    elif ! is_valid_uuid "$uuid"; then
        echo -e "${RED}❌ UUID 格式无效，请检查后重试。${PLAIN}"
        return 1
    fi

    read -r -p "请输入本地 Xray 监听端口 [默认 8001]: " local_port
    local_port=${local_port:-8001}
    if ! is_valid_port "$local_port"; then
        echo -e "${RED}❌ 无效的本地端口: ${local_port}（需为 1-65535 整数）。${PLAIN}"
        return 1
    fi

    read -r -p "请输入 Cloudflare Argo Token (留空则使用临时隧道): " argo_token
    if [ -n "$argo_token" ]; then
        read -r -p "请输入隧道绑定的节点域名 (如 v1.example.com): " argo_domain
        if ! is_valid_host "$argo_domain"; then
            echo -e "${RED}❌ 固定隧道必须填写有效的节点域名！${PLAIN}"
            return 1
        fi
    fi

    read -r -p "请输入本地订阅 HTTP 端口 [默认 3000]: " sub_port
    sub_port=${sub_port:-3000}
    if ! is_valid_port "$sub_port"; then
        echo -e "${RED}❌ 无效的订阅端口: ${sub_port}（需为 1-65535 整数）。${PLAIN}"
        return 1
    fi

    # 保留 ws 以确保 Cloudflare Argo 隧道兼容
    tmp_cfg="$LITE_DIR/xray.json.tmp.$$"
    cat << EOF > "$tmp_cfg"
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "tag": "vless-ws-in",
    "listen": "127.0.0.1",
    "port": ${local_port},
    "protocol": "vless",
    "settings": { "clients": [{ "id": "${uuid}" }], "decryption": "none" },
    "streamSettings": { "network": "ws", "wsSettings": { "path": "/ws" } }
  }],
  "outbounds": [{ "tag": "direct", "protocol": "freedom" }]
}
EOF

    if ! "$LITE_DIR/xray" run -test -c "$tmp_cfg" >/dev/null 2>&1; then
        echo -e "${RED}❌ 生成的 Xray 配置未通过校验:${PLAIN}"
        "$LITE_DIR/xray" run -test -c "$tmp_cfg" 2>&1 || true
        rm -f "$tmp_cfg"
        return 1
    fi
    mv -f "$tmp_cfg" "$LITE_DIR/xray.json"

    stop_pidfile "$LITE_KEEPALIVE_PID" "keepalive.sh"
    stop_pidfile "$LITE_XRAY_PID" "xray"
    stop_pidfile "$LITE_CF_PID" "cloudflared"

    if has_cmd nohup; then
        nohup "$LITE_DIR/xray" run -c "$LITE_DIR/xray.json" > "$LITE_DIR/xray.log" 2>&1 &
    else
        "$LITE_DIR/xray" run -c "$LITE_DIR/xray.json" > "$LITE_DIR/xray.log" 2>&1 &
    fi
    xray_pid=$!
    disown "$xray_pid" 2>/dev/null || true

    sleep 1
    if ! kill -0 "$xray_pid" 2>/dev/null; then
        echo -e "${RED}❌ Xray 启动失败，请查看日志: ${LITE_DIR}/xray.log${PLAIN}"
        cat "$LITE_DIR/xray.log" 2>/dev/null || true
        return 1
    fi
    printf '%s\n' "$xray_pid" > "$LITE_XRAY_PID"

    : > "$LITE_DIR/argo.log"
    if [ -n "$argo_token" ]; then
        if has_cmd nohup; then
            TUNNEL_TOKEN="$argo_token" nohup "$LITE_DIR/cloudflared" tunnel --no-autoupdate --protocol http2 run > "$LITE_DIR/argo.log" 2>&1 &
        else
            TUNNEL_TOKEN="$argo_token" "$LITE_DIR/cloudflared" tunnel --no-autoupdate --protocol http2 run > "$LITE_DIR/argo.log" 2>&1 &
        fi
        cf_pid=$!
        disown "$cf_pid" 2>/dev/null || true
        sleep 2
        if ! kill -0 "$cf_pid" 2>/dev/null; then
            echo -e "${RED}❌ cloudflared 固定隧道启动失败，请查看日志: ${LITE_DIR}/argo.log${PLAIN}"
            cat "$LITE_DIR/argo.log" 2>/dev/null || true
            return 1
        fi
        printf '%s\n' "$cf_pid" > "$LITE_CF_PID"
    else
        if has_cmd nohup; then
            nohup "$LITE_DIR/cloudflared" tunnel --no-autoupdate --url "http://127.0.0.1:${local_port}" > "$LITE_DIR/argo.log" 2>&1 &
        else
            "$LITE_DIR/cloudflared" tunnel --no-autoupdate --url "http://127.0.0.1:${local_port}" > "$LITE_DIR/argo.log" 2>&1 &
        fi
        cf_pid=$!
        disown "$cf_pid" 2>/dev/null || true
        printf '%s\n' "$cf_pid" > "$LITE_CF_PID"

        echo -e "${BLUE}正在等待临时隧道域名分配 (最长 30 秒)...${PLAIN}"
        argo_domain=""
        for i in $(seq 1 30); do
            if ! kill -0 "$cf_pid" 2>/dev/null; then
                echo -e "${RED}❌ cloudflared 临时隧道意外退出，请查看日志: ${LITE_DIR}/argo.log${PLAIN}"
                cat "$LITE_DIR/argo.log" 2>/dev/null || true
                rm -f "$LITE_CF_PID"
                return 1
            fi
            argo_domain=$(grep -oE 'https://[a-zA-Z0-9-]+\.trycloudflare\.com' "$LITE_DIR/argo.log" 2>/dev/null | grep -v 'api\.trycloudflare\.com' | head -n 1 | sed 's#^https://##' || true)
            if [ -n "$argo_domain" ]; then
                break
            fi
            sleep 1
        done

        if [ -z "$argo_domain" ]; then
            echo -e "${RED}❌ 未能获取到 trycloudflare.com 临时域名，请检查网络或查看 ${LITE_DIR}/argo.log${PLAIN}"
            return 1
        fi
    fi

    remark1=$(url_encode "XiaoHe_优选CF443")
    remark2=$(url_encode "XiaoHe_Argo默认443")
    node1="vless://${uuid}@${cf_host}:443?encryption=none&security=tls&sni=${argo_domain}&type=ws&host=${argo_domain}&path=%2Fws#${remark1}"
    node2="vless://${uuid}@${argo_domain}:443?encryption=none&security=tls&sni=${argo_domain}&type=ws&host=${argo_domain}&path=%2Fws#${remark2}"

    generate_sub_file "$(printf '%s\n%s' "$node1" "$node2")" || return 1
    start_sub_server "$sub_port" "127.0.0.1" || true

    write_keepalive_script "$sub_port" "$argo_token" "$local_port"
    if has_cmd nohup; then
        nohup bash "$LITE_DIR/keepalive.sh" >/dev/null 2>&1 &
    else
        bash "$LITE_DIR/keepalive.sh" >/dev/null 2>&1 &
    fi
    ka_pid=$!
    disown "$ka_pid" 2>/dev/null || true
    printf '%s\n' "$ka_pid" > "$LITE_KEEPALIVE_PID"

    echo -e "${GREEN}✅ 容器/Argo 节点与保活守护已全部启动！${PLAIN}"
    show_sub_info
    return 0
}

show_lite_status() {
    echo -e "${YELLOW}=== 进程运行状态 ===${PLAIN}"
    local name_pf name pf pid
    for name_pf in "xray:$LITE_XRAY_PID" "cloudflared:$LITE_CF_PID" "http.server:$SUB_PID_FILE" "keepalive:$LITE_KEEPALIVE_PID"; do
        name="${name_pf%%:*}"
        pf="${name_pf#*:}"
        if is_pid_running "$pf"; then
            pid=$(tr -d '[:space:]' < "$pf")
            echo -e "  ${GREEN}●${PLAIN} ${name}: 运行中 (PID: ${pid})"
        else
            echo -e "  ${RED}○${PLAIN} ${name}: 未运行"
        fi
    done

    if has_cmd ps; then
        echo ""
        echo -e "${BLUE}--- ps -ef 详情 ---${PLAIN}"
        ps -ef 2>/dev/null | grep -E "[x]ray|[c]loudflared|[h]ttp\.server|[k]eepalive\.sh" || echo "（无匹配进程）"
    fi
}

menu_proxy_lite() {
    echo -e "${YELLOW}=== 低配 / 容器 / 沙盒代理引擎 ===${PLAIN}"
    echo "1. 一键部署 Xray (VLESS-WS) + Cloudflare Argo 隧道 + 保活"
    echo "2. 查看当前节点链接与订阅信息"
    echo "3. 查看后台进程运行状态"
    echo "0. 返回主菜单"
    read -r -p "请选择 [0-3]: " opt || return
    case "$opt" in
        1) deploy_argo_node ;;
        2) show_sub_info ;;
        3) show_lite_status ;;
        0) return ;;
        *) echo -e "${RED}无效选项！${PLAIN}" ;;
    esac
}
