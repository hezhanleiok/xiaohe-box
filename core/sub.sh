#!/bin/bash
# XiaoHe-Box 本地订阅生成、CF 优选节点池与 HTTP 托管模块

SUB_DIR="$BASE_DIR/sub"
SUB_PID_FILE="$SUB_DIR/http_server.pid"
mkdir -p "$SUB_DIR" 2>/dev/null || echo -e "${RED}❌ 无法创建订阅目录: ${SUB_DIR}${PLAIN}" >&2

# 默认 Cloudflare 优选域名/IP 池与官方 HTTPS 端口（6 x 6 = 36 个优选节点 + 默认 Argo + 可选 Hy2）
DEFAULT_CF_HOSTS=(
    "cf.877774.xyz"
    "cdns.doon.eu.org"
    "104.16.132.229"
    "104.17.148.229"
    "162.159.135.42"
    "172.64.155.209"
)
DEFAULT_CF_PORTS=(443 2053 2083 2087 2096 8443)

load_cf_hosts() {
    local custom_file="${CF_OPTIMIZE_FILE:-}"
    local line item
    CF_HOSTS_LIST=()

    if [ -z "$custom_file" ] && [ -s "$SUB_DIR/cf_hosts.txt" ]; then
        custom_file="$SUB_DIR/cf_hosts.txt"
    fi

    if [ -n "$custom_file" ] && [ -r "$custom_file" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%%#*}"
            line="${line//$'\r'/}"
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%"${line##*[![:space:]]}"}"
            [ -z "$line" ] && continue
            if is_valid_host "$line"; then
                CF_HOSTS_LIST+=("$line")
            fi
        done < "$custom_file"
    elif [ -n "${CF_OPTIMIZE_HOSTS:-}" ]; then
        local normalized="${CF_OPTIMIZE_HOSTS//,/ }"
        for item in $normalized; do
            if is_valid_host "$item"; then
                CF_HOSTS_LIST+=("$item")
            fi
        done
    else
        CF_HOSTS_LIST=("${DEFAULT_CF_HOSTS[@]}")
        if [ -n "${CF_OPTIMIZE_HOST:-}" ] && is_valid_host "$CF_OPTIMIZE_HOST"; then
            local exists=0 existing
            for existing in "${CF_HOSTS_LIST[@]}"; do
                if [ "$existing" = "$CF_OPTIMIZE_HOST" ]; then
                    exists=1
                    break
                fi
            done
            if [ "$exists" -eq 0 ]; then
                CF_HOSTS_LIST=("$CF_OPTIMIZE_HOST" "${CF_HOSTS_LIST[@]}")
            fi
        fi
    fi

    if [ "${#CF_HOSTS_LIST[@]}" -eq 0 ]; then
        CF_HOSTS_LIST=("${DEFAULT_CF_HOSTS[@]}")
    fi
}

load_cf_ports() {
    local item
    CF_PORTS_LIST=()

    if [ -n "${CF_OPTIMIZE_PORTS:-}" ]; then
        local normalized="${CF_OPTIMIZE_PORTS//,/ }"
        for item in $normalized; do
            if is_valid_port "$item"; then
                CF_PORTS_LIST+=("$item")
            fi
        done
    fi

    if [ "${#CF_PORTS_LIST[@]}" -eq 0 ]; then
        CF_PORTS_LIST=("${DEFAULT_CF_PORTS[@]}")
    fi
}

generate_sub_file() {
    local sub_content="$1"
    local encoded tmp_file

    if [ -z "$sub_content" ]; then
        echo -e "${RED}❌ 订阅内容为空，拒绝写入！${PLAIN}"
        return 1
    fi

    if ! mkdir -p "$SUB_DIR" 2>/dev/null; then
        echo -e "${RED}❌ 无法创建订阅目录: ${SUB_DIR}${PLAIN}"
        return 1
    fi

    if ! encoded=$(b64_encode_oneline "$sub_content") || [ -z "$encoded" ]; then
        echo -e "${RED}❌ Base64 编码失败，请确认系统存在 base64 / python3 / openssl 之一。${PLAIN}"
        return 1
    fi

    tmp_file="$SUB_DIR/sub.txt.tmp.$$"
    if ! printf '%s' "$encoded" > "$tmp_file" || [ ! -s "$tmp_file" ]; then
        rm -f "$tmp_file"
        echo -e "${RED}❌ 写入订阅文件失败: ${SUB_DIR}/sub.txt${PLAIN}"
        return 1
    fi

    if ! mv -f "$tmp_file" "$SUB_DIR/sub.txt"; then
        rm -f "$tmp_file"
        echo -e "${RED}❌ 更新订阅文件失败: ${SUB_DIR}/sub.txt${PLAIN}"
        return 1
    fi

    echo -e "${GREEN}✅ 订阅文件已更新: ${SUB_DIR}/sub.txt${PLAIN}"
    return 0
}

# 生成统一订阅：1. Hysteria2 直连（如已启用）排在最前；2. 默认 Argo 域名；3. 批量 CF 优选节点池
generate_combined_sub() {
    local uuid="$1"
    local argo_domain="$2"
    local hy2_link="${3:-}"
    local ws_path="${4:-/ws}"
    local encoded_path host port remark
    local lines=()
    local hy2_count=0 argo_count=0

    if ! is_valid_uuid "$uuid"; then
        echo -e "${RED}❌ 无效的 UUID，无法生成订阅！${PLAIN}"
        return 1
    fi
    if ! is_valid_host "$argo_domain"; then
        echo -e "${RED}❌ 无效的 Argo 域名，无法生成订阅！${PLAIN}"
        return 1
    fi

    encoded_path=$(url_encode "$ws_path")

    if [ -n "$hy2_link" ]; then
        lines+=("$hy2_link")
        hy2_count=1
    fi

    remark=$(url_encode "XiaoHe_Argo默认_443")
    lines+=("vless://${uuid}@${argo_domain}:443?encryption=none&security=tls&sni=${argo_domain}&type=ws&host=${argo_domain}&path=${encoded_path}#${remark}")
    argo_count=$((argo_count + 1))

    load_cf_hosts
    load_cf_ports

    for host in "${CF_HOSTS_LIST[@]}"; do
        for port in "${CF_PORTS_LIST[@]}"; do
            if [ "$host" = "$argo_domain" ] && [ "$port" = "443" ]; then
                continue
            fi
            remark=$(url_encode "XiaoHe_CF_${host}_${port}")
            lines+=("vless://${uuid}@${host}:${port}?encryption=none&security=tls&sni=${argo_domain}&type=ws&host=${argo_domain}&path=${encoded_path}#${remark}")
            argo_count=$((argo_count + 1))
        done
    done

    local joined
    joined=$(printf '%s\n' "${lines[@]}")
    if ! generate_sub_file "$joined"; then
        return 1
    fi
    echo -e "${BLUE}ℹ️ 共写入 ${#lines[@]} 个节点（Hysteria2 直连: ${hy2_count}，Argo/CF 优选: ${argo_count}）。${PLAIN}"
    return 0
}

start_sub_server() {
    local sub_port="${1:-3000}"
    local bind_addr="${2:-127.0.0.1}"
    local log_file="$SUB_DIR/http_server.log"
    local pid

    if ! is_valid_port "$sub_port"; then
        echo -e "${RED}❌ 无效的订阅端口: ${sub_port}（需为 1-65535 整数）。${PLAIN}"
        return 1
    fi

    stop_pidfile "$SUB_PID_FILE" "http.server"

    if ! has_cmd python3; then
        echo -e "${YELLOW}⚠️ 未检测到 python3，已生成静态文件 ${SUB_DIR}/sub.txt，跳过内置 HTTP 服务。${PLAIN}"
        return 0
    fi

    if has_cmd nohup; then
        (cd "$SUB_DIR" && exec nohup python3 -m http.server "$sub_port" --bind "$bind_addr") > "$log_file" 2>&1 &
    else
        (cd "$SUB_DIR" && exec python3 -m http.server "$sub_port" --bind "$bind_addr") > "$log_file" 2>&1 &
    fi
    pid=$!
    disown "$pid" 2>/dev/null || true

    sleep 1
    if kill -0 "$pid" 2>/dev/null; then
        printf '%s\n' "$pid" > "$SUB_PID_FILE"
        echo -e "${GREEN}✅ 本地订阅 HTTP 服务已启动 (${bind_addr}:${sub_port}, PID: ${pid})${PLAIN}"
        return 0
    else
        rm -f "$SUB_PID_FILE"
        echo -e "${RED}❌ 本地订阅 HTTP 服务启动失败（端口 ${sub_port} 可能被占用或无权限）:${PLAIN}"
        cat "$log_file" 2>/dev/null || true
        return 1
    fi
}

show_sub_info() {
    if [ ! -s "$SUB_DIR/sub.txt" ]; then
        echo -e "${RED}当前尚未生成任何有效订阅节点，请先部署节点！${PLAIN}"
        return 1
    fi
    local decoded
    if ! decoded=$(b64_decode_file "$SUB_DIR/sub.txt") || [ -z "$decoded" ]; then
        echo -e "${RED}❌ 订阅文件解码失败或缺少解码工具（base64 / python3 / openssl）。${PLAIN}"
        return 1
    fi
    echo -e "${YELLOW}=== 当前明文节点链接 ===${PLAIN}"
    printf '%s\n' "$decoded"
    echo ""
    echo -e "${YELLOW}=== Base64 订阅内容 ===${PLAIN}"
    cat "$SUB_DIR/sub.txt"
    echo ""
    return 0
}
