#!/bin/bash
# XiaoHe-Box 本地订阅生成与 HTTP 托管模块

SUB_DIR="$BASE_DIR/sub"
SUB_PID_FILE="$SUB_DIR/http_server.pid"
mkdir -p "$SUB_DIR" 2>/dev/null || echo -e "${RED}❌ 无法创建订阅目录: ${SUB_DIR}${PLAIN}" >&2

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
