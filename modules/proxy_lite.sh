#!/bin/bash
# 低配 / 容器 / 沙盒专属代理引擎 (Hysteria2 直连 + Xray VLESS-WS + Cloudflare Argo 隧道 + 批量优选 + 保活)

LITE_DIR="$BASE_DIR/lite"
LITE_CERT_DIR="$BASE_DIR/cert"
LITE_XRAY_PID="$LITE_DIR/xray.pid"
LITE_CF_PID="$LITE_DIR/cloudflared.pid"
LITE_HY2_PID="$LITE_DIR/hysteria.pid"
LITE_KEEPALIVE_PID="$LITE_DIR/keepalive.pid"
mkdir -p "$LITE_DIR" "$LITE_CERT_DIR" 2>/dev/null || echo -e "${RED}❌ 无法创建目录: ${LITE_DIR}${PLAIN}" >&2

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

download_hysteria_bin() {
    ensure_supported_arch || return 1
    mkdir -p "$LITE_DIR" || return 1

    if [ ! -x "$LITE_DIR/hysteria" ] || [ ! -s "$LITE_DIR/hysteria" ]; then
        echo -e "${BLUE}正在下载 Hysteria2 (${HY2_ARCH})...${PLAIN}"
        if ! download_file "https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${HY2_ARCH}" "$LITE_DIR/hysteria"; then
            echo -e "${RED}❌ Hysteria2 下载失败！${PLAIN}"
            return 1
        fi
        chmod +x "$LITE_DIR/hysteria"
    fi

    if ! "$LITE_DIR/hysteria" version >/dev/null 2>&1; then
        echo -e "${RED}❌ Hysteria2 二进制无法执行（可能架构不匹配或文件损坏），已清理请重试。${PLAIN}"
        rm -f "$LITE_DIR/hysteria"
        return 1
    fi
    return 0
}

ensure_hy2_cert() {
    local sni="${1:-www.bing.com}"
    local cert_file="$LITE_CERT_DIR/cert.crt"
    local key_file="$LITE_CERT_DIR/private.key"
    local err_out=""

    mkdir -p "$LITE_CERT_DIR" || return 1

    if [ -s "$cert_file" ] && [ -s "$key_file" ]; then
        return 0
    fi

    if ! has_cmd openssl; then
        echo -e "${YELLOW}⚠️ 未检测到 openssl，跳过 Hysteria2 自签证书生成。${PLAIN}" >&2
        return 1
    fi

    if ! err_out=$(openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
        -keyout "$key_file" -out "$cert_file" \
        -subj "/CN=${sni}" \
        -addext "subjectAltName=DNS:${sni}" \
        -days 3650 2>&1); then
        if ! err_out=$(openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
            -keyout "$key_file" -out "$cert_file" \
            -subj "/CN=${sni}" \
            -days 3650 2>&1); then
            echo -e "${RED}❌ Hysteria2 自签证书生成失败:${PLAIN}" >&2
            printf '%s\n' "$err_out" >&2
            return 1
        fi
    fi

    if [ ! -s "$cert_file" ] || [ ! -s "$key_file" ]; then
        return 1
    fi
    chmod 600 "$key_file" 2>/dev/null || true
    return 0
}

# 启动 Hysteria2 并通过全局 HY2_RESULT_LINK 返回客户端链接
start_hysteria2() {
    local hy2_port="$1"
    local hy2_pass="$2"
    local hy2_sni="$3"
    local cert_file="$LITE_CERT_DIR/cert.crt"
    local key_file="$LITE_CERT_DIR/private.key"
    local cfg_file="$LITE_DIR/hy2.yaml"
    local tmp_cfg="${cfg_file}.tmp.$$"
    local log_file="$LITE_DIR/hy2.log"
    local hy2_pid server_ip host_fmt remark enc_pass

    HY2_RESULT_LINK=""

    if ! is_valid_port "$hy2_port"; then
        echo -e "${RED}❌ 无效的 Hysteria2 UDP 端口: ${hy2_port}${PLAIN}"
        return 1
    fi
    if [ "$IS_ROOT" != "true" ] && [ "$hy2_port" -lt 1024 ]; then
        echo -e "${RED}❌ 非 root 用户无法监听 1024 以下 UDP 端口 (${hy2_port})。${PLAIN}"
        return 1
    fi
    if ! is_valid_host "$hy2_sni"; then
        echo -e "${RED}❌ 无效的 Hysteria2 SNI: ${hy2_sni}${PLAIN}"
        return 1
    fi

    download_hysteria_bin || return 1
    ensure_hy2_cert "$hy2_sni" || return 1

    # 使用 JSON 风格（YAML 1.2 子集）双引号安全写入，避免密码/路径含特殊字符破坏语法
    local pass_esc="${hy2_pass//\\/\\\\}"
    pass_esc="${pass_esc//\"/\\\"}"
    local cert_esc="${cert_file//\\/\\\\}"
    cert_esc="${cert_esc//\"/\\\"}"
    local key_esc="${key_file//\\/\\\\}"
    key_esc="${key_esc//\"/\\\"}"

    cat << EOF > "$tmp_cfg"
{
  "listen": ":${hy2_port}",
  "tls": {
    "cert": "${cert_esc}",
    "key": "${key_esc}"
  },
  "auth": {
    "type": "password",
    "password": "${pass_esc}"
  },
  "masquerade": {
    "type": "proxy",
    "proxy": {
      "url": "https://www.bing.com/",
      "rewriteHost": true
    }
  }
}
EOF
    mv -f "$tmp_cfg" "$cfg_file"
    chmod 600 "$cfg_file" 2>/dev/null || true

    stop_pidfile "$LITE_HY2_PID" "hysteria"
    if has_cmd nohup; then
        nohup "$LITE_DIR/hysteria" server -c "$cfg_file" > "$log_file" 2>&1 &
    else
        "$LITE_DIR/hysteria" server -c "$cfg_file" > "$log_file" 2>&1 &
    fi
    hy2_pid=$!
    disown "$hy2_pid" 2>/dev/null || true

    sleep 1
    if ! kill -0 "$hy2_pid" 2>/dev/null; then
        echo -e "${RED}❌ Hysteria2 启动失败，请查看日志: ${log_file}${PLAIN}"
        cat "$log_file" 2>/dev/null || true
        return 1
    fi
    printf '%s\n' "$hy2_pid" > "$LITE_HY2_PID"

    if server_ip=$(get_public_ip); then
        case "$server_ip" in
            *:*) host_fmt="[${server_ip}]" ;;
            *) host_fmt="$server_ip" ;;
        esac
    else
        echo -e "${YELLOW}⚠️ 未能自动获取公网 IP，Hysteria2 链接暂填 YOUR_SERVER_IP，请按需替换。${PLAIN}"
        host_fmt="YOUR_SERVER_IP"
    fi

    enc_pass=$(url_encode "$hy2_pass")
    remark=$(url_encode "XiaoHe_Hy2_直连_${hy2_port}")
    HY2_RESULT_LINK="hysteria2://${enc_pass}@${host_fmt}:${hy2_port}?insecure=1&sni=${hy2_sni}#${remark}"
    echo -e "${GREEN}✅ Hysteria2 已启动 (UDP :${hy2_port}, PID: ${hy2_pid}, SNI: ${hy2_sni})${PLAIN}"
    return 0
}

write_xray_lite_config() {
    local local_port="$1"
    local uuid="$2"
    local tmp_cfg="$LITE_DIR/xray.json.tmp.$$"

    # 保留 ws 以确保 Cloudflare Argo 隧道兼容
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
    return 0
}

start_xray_lite() {
    local xray_pid
    stop_pidfile "$LITE_XRAY_PID" "xray"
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
    echo -e "${GREEN}✅ Xray 已启动 (127.0.0.1, PID: ${xray_pid})${PLAIN}"
    return 0
}

# 启动 cloudflared，若为临时隧道则自动轮询域名写入全局 ARGO_RESULT_DOMAIN
start_cloudflared_lite() {
    local local_port="$1"
    local argo_token="${2:-}"
    local argo_domain="${3:-}"
    local cf_pid i

    ARGO_RESULT_DOMAIN="$argo_domain"
    stop_pidfile "$LITE_CF_PID" "cloudflared"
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
        echo -e "${GREEN}✅ cloudflared 固定隧道已启动 (PID: ${cf_pid}, 域名: ${ARGO_RESULT_DOMAIN})${PLAIN}"
        return 0
    fi

    if has_cmd nohup; then
        nohup "$LITE_DIR/cloudflared" tunnel --no-autoupdate --url "http://127.0.0.1:${local_port}" > "$LITE_DIR/argo.log" 2>&1 &
    else
        "$LITE_DIR/cloudflared" tunnel --no-autoupdate --url "http://127.0.0.1:${local_port}" > "$LITE_DIR/argo.log" 2>&1 &
    fi
    cf_pid=$!
    disown "$cf_pid" 2>/dev/null || true
    printf '%s\n' "$cf_pid" > "$LITE_CF_PID"

    echo -e "${BLUE}正在等待 Argo 临时隧道域名分配 (最长 30 秒)...${PLAIN}"
    ARGO_RESULT_DOMAIN=""
    for i in $(seq 1 30); do
        if ! kill -0 "$cf_pid" 2>/dev/null; then
            echo -e "${RED}❌ cloudflared 临时隧道意外退出，请查看日志: ${LITE_DIR}/argo.log${PLAIN}"
            cat "$LITE_DIR/argo.log" 2>/dev/null || true
            rm -f "$LITE_CF_PID"
            return 1
        fi
        ARGO_RESULT_DOMAIN=$(grep -oE 'https://[a-zA-Z0-9-]+\.trycloudflare\.com' "$LITE_DIR/argo.log" 2>/dev/null | grep -v 'api\.trycloudflare\.com' | head -n 1 | sed 's#^https://##' || true)
        if [ -n "$ARGO_RESULT_DOMAIN" ]; then
            break
        fi
        sleep 1
    done

    if [ -z "$ARGO_RESULT_DOMAIN" ]; then
        echo -e "${RED}❌ 未能获取到 trycloudflare.com 临时域名，请检查网络或查看 ${LITE_DIR}/argo.log${PLAIN}"
        return 1
    fi
    echo -e "${GREEN}✅ cloudflared 临时隧道已就绪 (PID: ${cf_pid}, 域名: ${ARGO_RESULT_DOMAIN})${PLAIN}"
    return 0
}

write_keepalive_script() {
    local sub_port="$1"
    local argo_token="$2"
    local local_port="$3"
    local uuid="$4"
    local argo_domain="$5"
    local hy2_enabled="${6:-false}"
    local hy2_link="${7:-}"
    local hy2_port="${8:-}"
    local probe_url="${KEEPALIVE_URL:-https://cp.cloudflare.com/generate_204}"

    # 保存参数供保活与 xiaohe restart 使用（子 shell 中设置 umask，避免影响主进程）
    (
        umask 077
        {
            printf 'LITE_DIR=%q\n' "$LITE_DIR"
            printf 'SUB_DIR=%q\n' "$SUB_DIR"
            printf 'SUB_PID_FILE=%q\n' "$SUB_PID_FILE"
            printf 'LITE_XRAY_PID=%q\n' "$LITE_XRAY_PID"
            printf 'LITE_CF_PID=%q\n' "$LITE_CF_PID"
            printf 'LITE_HY2_PID=%q\n' "$LITE_HY2_PID"
            printf 'UUID=%q\n' "$uuid"
            printf 'LOCAL_PORT=%q\n' "$local_port"
            printf 'SUB_PORT=%q\n' "$sub_port"
            printf 'ARGO_TOKEN=%q\n' "$argo_token"
            printf 'ARGO_DOMAIN=%q\n' "$argo_domain"
            printf 'HY2_ENABLED=%q\n' "$hy2_enabled"
            printf 'HY2_LINK=%q\n' "$hy2_link"
            printf 'HY2_PORT=%q\n' "$hy2_port"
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

    if [ "${HY2_ENABLED:-false}" = "true" ] && ! pid_alive "$LITE_HY2_PID" && [ -x "$LITE_DIR/hysteria" ] && [ -s "$LITE_DIR/hy2.yaml" ]; then
        spawn_with_pid "$LITE_HY2_PID" "$LITE_DIR/hy2.log" "$LITE_DIR/hysteria" server -c "$LITE_DIR/hy2.yaml"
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

start_keepalive_daemon() {
    local ka_pid
    stop_pidfile "$LITE_KEEPALIVE_PID" "keepalive.sh"
    if has_cmd nohup; then
        nohup bash "$LITE_DIR/keepalive.sh" >/dev/null 2>&1 &
    else
        bash "$LITE_DIR/keepalive.sh" >/dev/null 2>&1 &
    fi
    ka_pid=$!
    disown "$ka_pid" 2>/dev/null || true
    printf '%s\n' "$ka_pid" > "$LITE_KEEPALIVE_PID"
    echo -e "${GREEN}✅ 保活守护已启动 (PID: ${ka_pid})${PLAIN}"
}

# 模式一：极速零交互模式（Hysteria2 直连 + Argo 临时隧道 + 批量 CF 优选节点）
deploy_turbo_node() {
    local uuid="" local_port="" sub_port="" hy2_port="" hy2_pass="" hy2_sni="${HY2_SNI:-www.bing.com}"
    local hy2_enabled="false" hy2_link=""

    echo -e "${BLUE}=== 启动极速零交互部署 (Hysteria2 + Argo 临时隧道 + 批量 CF 优选) ===${PLAIN}"
    download_lite_bins || return 1

    if ! uuid=$(gen_uuid "$LITE_DIR/xray"); then
        echo -e "${RED}❌ 无法生成随机 UUID！${PLAIN}"
        return 1
    fi
    if ! local_port=$(pick_free_port "tcp" "8001"); then
        echo -e "${RED}❌ 无法分配空闲本地 TCP 端口！${PLAIN}"
        return 1
    fi
    if ! sub_port=$(pick_free_port "tcp" "3000"); then
        echo -e "${RED}❌ 无法分配空闲订阅 HTTP 端口！${PLAIN}"
        return 1
    fi

    if ! is_valid_host "$hy2_sni"; then
        hy2_sni="www.bing.com"
    fi

    stop_pidfile "$LITE_KEEPALIVE_PID" "keepalive.sh"

    # 1. 自动配置并启动 Hysteria2（缺失 openssl 等依赖时优雅降级继续部署 Argo）
    if hy2_port=$(pick_free_port "udp" "") && hy2_pass=$(gen_password); then
        if start_hysteria2 "$hy2_port" "$hy2_pass" "$hy2_sni"; then
            hy2_enabled="true"
            hy2_link="$HY2_RESULT_LINK"
        else
            echo -e "${YELLOW}⚠️ Hysteria2 部署未成功，将继续完成 Xray + Argo 临时隧道部署。${PLAIN}"
            hy2_port=""
        fi
    else
        echo -e "${YELLOW}⚠️ 无法分配空闲 UDP 端口或随机密码，跳过 Hysteria2。${PLAIN}"
        hy2_port=""
    fi

    # 2. 启动 Xray (VLESS-WS) 与 Argo 临时隧道
    write_xray_lite_config "$local_port" "$uuid" || return 1
    start_xray_lite || return 1
    start_cloudflared_lite "$local_port" "" "" || return 1

    # 3. 批量生成统一订阅（Hy2 置顶 + Argo 默认 + 整排 CF 优选节点）
    generate_combined_sub "$uuid" "$ARGO_RESULT_DOMAIN" "$hy2_link" "/ws" || return 1
    start_sub_server "$sub_port" "127.0.0.1" || true

    # 4. 写入保活环境并启动守护
    write_keepalive_script "$sub_port" "" "$local_port" "$uuid" "$ARGO_RESULT_DOMAIN" "$hy2_enabled" "$hy2_link" "$hy2_port"
    start_keepalive_daemon

    echo ""
    echo -e "${GREEN}✅ 极速双协议部署完成！${PLAIN}"
    echo -e "  UUID: ${BLUE}${uuid}${PLAIN} | Xray 本地端口: ${BLUE}${local_port}${PLAIN} | 订阅端口: ${BLUE}${sub_port}${PLAIN}"
    if [ "$hy2_enabled" = "true" ]; then
        echo -e "  Hysteria2: ${BLUE}UDP :${hy2_port} (SNI: ${hy2_sni}, 自签证书 insecure=1)${PLAIN}"
    fi
    echo -e "  快捷命令: ${GREEN}xiaohe status${PLAIN} | ${GREEN}xiaohe sub${PLAIN} | ${GREEN}xiaohe restart${PLAIN}"
    echo ""
    show_sub_info
    return 0
}

# 模式二：专业自定义模式（固定/临时 Argo 隧道 + 可选 Hysteria2 直连）
deploy_argo_node() {
    local uuid="" local_port="" argo_token="" argo_domain="" sub_port=""
    local enable_hy2_opt="" want_hy2="false" hy2_enabled="false" hy2_port="" hy2_pass="" hy2_sni="" hy2_link=""
    local default_udp=""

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

    read -r -p "是否同时开启 Hysteria2 直连节点并汇总进订阅? [Y/n]: " enable_hy2_opt
    case "${enable_hy2_opt:-Y}" in
        [nN]*)
            want_hy2="false"
            hy2_enabled="false"
            stop_pidfile "$LITE_HY2_PID" "hysteria"
            ;;
        *)
            want_hy2="true"
            default_udp=$(pick_free_port "udp" "" 2>/dev/null || echo "44321")
            read -r -p "请输入 Hysteria2 UDP 端口 [默认随机高位 ${default_udp}]: " hy2_port
            hy2_port=${hy2_port:-$default_udp}
            if ! is_valid_port "$hy2_port"; then
                echo -e "${RED}❌ 无效的 Hysteria2 UDP 端口: ${hy2_port}${PLAIN}"
                return 1
            fi
            if [ "$IS_ROOT" != "true" ] && [ "$hy2_port" -lt 1024 ]; then
                echo -e "${RED}❌ 非 root 用户无法监听 1024 以下 UDP 端口 (${hy2_port})。${PLAIN}"
                return 1
            fi
            read -r -s -p "请输入 Hysteria2 认证密码 [回车随机生成]: " hy2_pass
            echo ""
            if [ -z "$hy2_pass" ]; then
                if ! hy2_pass=$(gen_password); then
                    echo -e "${RED}❌ 无法生成随机 Hysteria2 密码！${PLAIN}"
                    return 1
                fi
            fi
            read -r -p "请输入 Hysteria2 自签证书 SNI [默认 www.bing.com]: " hy2_sni
            hy2_sni=${hy2_sni:-www.bing.com}
            if ! is_valid_host "$hy2_sni"; then
                echo -e "${RED}❌ 无效的 SNI: ${hy2_sni}${PLAIN}"
                return 1
            fi
            ;;
    esac

    stop_pidfile "$LITE_KEEPALIVE_PID" "keepalive.sh"

    if [ "$want_hy2" = "true" ]; then
        if start_hysteria2 "$hy2_port" "$hy2_pass" "$hy2_sni"; then
            hy2_enabled="true"
            hy2_link="$HY2_RESULT_LINK"
        else
            echo -e "${YELLOW}⚠️ Hysteria2 启动失败，将继续完成 Argo 隧道部署。${PLAIN}"
            hy2_port=""
        fi
    fi

    write_xray_lite_config "$local_port" "$uuid" || return 1
    start_xray_lite || return 1
    start_cloudflared_lite "$local_port" "$argo_token" "$argo_domain" || return 1

    generate_combined_sub "$uuid" "$ARGO_RESULT_DOMAIN" "$hy2_link" "/ws" || return 1
    start_sub_server "$sub_port" "127.0.0.1" || true

    write_keepalive_script "$sub_port" "$argo_token" "$local_port" "$uuid" "$ARGO_RESULT_DOMAIN" "$hy2_enabled" "$hy2_link" "$hy2_port"
    start_keepalive_daemon

    echo -e "${GREEN}✅ 自定义双协议/Argo 节点与保活守护已启动！${PLAIN}"
    echo -e "  快捷命令: ${GREEN}xiaohe status${PLAIN} | ${GREEN}xiaohe sub${PLAIN} | ${GREEN}xiaohe restart${PLAIN}"
    show_sub_info
    return 0
}

restart_lite_services() {
    local env_file="$LITE_DIR/keepalive.env"
    if [ ! -r "$env_file" ]; then
        echo -e "${RED}❌ 未找到部署状态文件 ${env_file}，请先执行一次部署！${PLAIN}"
        return 1
    fi

    # shellcheck source=/dev/null
    source "$env_file"
    local rc=0
    local hy2_pid

    echo -e "${BLUE}正在重启容器/沙盒代理服务...${PLAIN}"
    stop_pidfile "$LITE_KEEPALIVE_PID" "keepalive.sh"
    stop_pidfile "$LITE_CF_PID" "cloudflared"
    stop_pidfile "$LITE_XRAY_PID" "xray"
    stop_pidfile "$LITE_HY2_PID" "hysteria"
    stop_pidfile "$SUB_PID_FILE" "http.server"

    if [ -x "$LITE_DIR/xray" ] && [ -s "$LITE_DIR/xray.json" ]; then
        start_xray_lite || rc=1
    fi

    if [ "${HY2_ENABLED:-false}" = "true" ] && [ -x "$LITE_DIR/hysteria" ] && [ -s "$LITE_DIR/hy2.yaml" ]; then
        if has_cmd nohup; then
            nohup "$LITE_DIR/hysteria" server -c "$LITE_DIR/hy2.yaml" > "$LITE_DIR/hy2.log" 2>&1 &
        else
            "$LITE_DIR/hysteria" server -c "$LITE_DIR/hy2.yaml" > "$LITE_DIR/hy2.log" 2>&1 &
        fi
        hy2_pid=$!
        disown "$hy2_pid" 2>/dev/null || true
        sleep 1
        if kill -0 "$hy2_pid" 2>/dev/null; then
            printf '%s\n' "$hy2_pid" > "$LITE_HY2_PID"
            echo -e "${GREEN}✅ Hysteria2 已重启 (UDP :${HY2_PORT:-?}, PID: ${hy2_pid})${PLAIN}"
        else
            echo -e "${RED}❌ Hysteria2 重启失败，请查看 ${LITE_DIR}/hy2.log${PLAIN}"
            rc=1
        fi
    fi

    if [ -x "$LITE_DIR/cloudflared" ]; then
        if start_cloudflared_lite "${LOCAL_PORT:-8001}" "${ARGO_TOKEN:-}" "${ARGO_DOMAIN:-}"; then
            # 临时隧道重启后域名会变更，自动刷新统一订阅与保活环境
            if [ -z "${ARGO_TOKEN:-}" ] && [ -n "${UUID:-}" ]; then
                generate_combined_sub "$UUID" "$ARGO_RESULT_DOMAIN" "${HY2_LINK:-}" "/ws" || rc=1
                write_keepalive_script "${SUB_PORT:-3000}" "" "${LOCAL_PORT:-8001}" "$UUID" "$ARGO_RESULT_DOMAIN" "${HY2_ENABLED:-false}" "${HY2_LINK:-}" "${HY2_PORT:-}"
            fi
        else
            rc=1
        fi
    fi

    if [ -s "$SUB_DIR/sub.txt" ]; then
        start_sub_server "${SUB_PORT:-3000}" "127.0.0.1" || true
    fi

    if [ -x "$LITE_DIR/keepalive.sh" ]; then
        start_keepalive_daemon
    fi

    echo ""
    show_lite_status
    return "$rc"
}

show_lite_status() {
    echo -e "${YELLOW}=== 进程运行状态 ===${PLAIN}"
    local name_pf name pf pid
    for name_pf in \
        "xray:$LITE_XRAY_PID" \
        "cloudflared:$LITE_CF_PID" \
        "hysteria:$LITE_HY2_PID" \
        "http.server:$SUB_PID_FILE" \
        "keepalive:$LITE_KEEPALIVE_PID"; do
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
        ps -ef 2>/dev/null | grep -E "[x]ray|[c]loudflared|[h]ysteria|[h]ttp\.server|[k]eepalive\.sh" || echo "（无匹配进程）"
    fi
}

menu_proxy_lite() {
    echo -e "${YELLOW}=== 低配 / 容器 / 沙盒双协议代理引擎 ===${PLAIN}"
    echo "1. 一键极速部署 (Hysteria2 直连 + Argo 临时隧道 + 批量 CF 优选节点)"
    echo "2. 专业自定义部署 (固定/临时 Argo 隧道 + 可选 Hysteria2 直连)"
    echo "3. 查看当前节点链接与订阅信息"
    echo "4. 查看后台进程运行状态"
    echo "5. 一键重启容器代理服务"
    echo "0. 返回主菜单"
    read -r -p "请选择 [0-5]: " opt || return
    case "$opt" in
        1) deploy_turbo_node ;;
        2) deploy_argo_node ;;
        3) show_sub_info ;;
        4) show_lite_status ;;
        5) restart_lite_services ;;
        0) return ;;
        *) echo -e "${RED}无效选项！${PLAIN}" ;;
    esac
}
