#!/bin/bash
set -euo pipefail

LOCAL_PORT="${PORT:-8001}"
SUB_PORT="${SUB_PORT:-3000}"
XRAY_LISTEN="${XRAY_LISTEN:-127.0.0.1}"
SUB_BIND="${SUB_BIND:-0.0.0.0}"
ARGO_TOKEN="${ARGO_TOKEN:-}"
ARGO_DOMAIN="${ARGO_DOMAIN:-}"
CF_OPTIMIZE_HOST="${CF_OPTIMIZE_HOST:-cf.877774.xyz}"

is_valid_port() {
    case "${1:-}" in
        ''|*[!0-9]*|0) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

is_valid_uuid() {
    printf '%s' "${1:-}" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
}

is_valid_host() {
    case "${1:-}" in
        ''|*[[:space:]]*|*\"*|*\'*|*\\*|*/*|*:*|*\;*|*\$*|*\`*) return 1 ;;
    esac
    return 0
}

gen_uuid() {
    local val=""
    if [ -x /app/xray ]; then
        val=$(/app/xray uuid 2>/dev/null | tr -d '\r\n' || true)
    fi
    if ! is_valid_uuid "$val" && [ -r /proc/sys/kernel/random/uuid ]; then
        val=$(tr -d '\r\n' < /proc/sys/kernel/random/uuid 2>/dev/null || true)
    fi
    if ! is_valid_uuid "$val" && command -v python3 >/dev/null 2>&1; then
        val=$(python3 -c 'import uuid; print(uuid.uuid4())' 2>/dev/null | tr -d '\r\n' || true)
    fi
    if is_valid_uuid "$val"; then
        printf '%s' "$val"
        return 0
    fi
    return 1
}

if ! is_valid_port "$LOCAL_PORT"; then
    echo "❌ 无效的 PORT: ${LOCAL_PORT}（需为 1-65535 整数）。" >&2
    exit 1
fi
if ! is_valid_port "$SUB_PORT"; then
    echo "❌ 无效的 SUB_PORT: ${SUB_PORT}（需为 1-65535 整数）。" >&2
    exit 1
fi

# 未传入 UUID 时自动生成随机 UUID（避免硬编码公开默认值）
if [ -z "${UUID:-}" ]; then
    if ! UUID=$(gen_uuid); then
        echo "❌ 未指定 UUID 且无法自动生成随机 UUID！" >&2
        exit 1
    fi
    echo "ℹ️ 未指定 UUID，已自动生成随机 UUID: ${UUID}"
elif ! is_valid_uuid "$UUID"; then
    echo "❌ 传入的 UUID 格式无效: ${UUID}" >&2
    exit 1
fi

# 兜底检查：若挂载空卷覆盖 /app，则按架构安全下载（不静默回退 amd64）
if [ ! -x /app/xray ] || [ ! -x /app/cloudflared ]; then
    ARCH=$(uname -m 2>/dev/null || echo "unknown")
    case "$ARCH" in
        x86_64|amd64) XRAY_ARCH="64"; CF_ARCH="amd64" ;;
        aarch64|arm64) XRAY_ARCH="arm64-v8a"; CF_ARCH="arm64" ;;
        *) echo "❌ 不支持的 CPU 架构: ${ARCH}" >&2; exit 1 ;;
    esac
    if [ ! -x /app/xray ]; then
        curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 \
            "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${XRAY_ARCH}.zip" \
            -o /tmp/xray.zip
        unzip -qo /tmp/xray.zip xray -d /app
        rm -f /tmp/xray.zip
        chmod +x /app/xray
    fi
    if [ ! -x /app/cloudflared ]; then
        curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 \
            "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}" \
            -o /app/cloudflared.tmp
        mv -f /app/cloudflared.tmp /app/cloudflared
        chmod +x /app/cloudflared
    fi
fi

# 安全生成 Xray 配置（保留 ws 以确保 Cloudflare Argo 隧道兼容）
XRAY_LISTEN="$XRAY_LISTEN" LOCAL_PORT="$LOCAL_PORT" UUID="$UUID" python3 - << 'PYEOF'
import json, os

config = {
    "log": {"loglevel": "warning"},
    "inbounds": [{
        "tag": "vless-ws-in",
        "listen": os.environ["XRAY_LISTEN"],
        "port": int(os.environ["LOCAL_PORT"]),
        "protocol": "vless",
        "settings": {
            "clients": [{"id": os.environ["UUID"]}],
            "decryption": "none",
        },
        "streamSettings": {
            "network": "ws",
            "wsSettings": {"path": "/ws"},
        },
    }],
    "outbounds": [{"tag": "direct", "protocol": "freedom"}],
}

with open("/app/xray.json", "w", encoding="utf-8") as f:
    json.dump(config, f, indent=2)
PYEOF

if ! /app/xray run -test -c /app/xray.json; then
    echo "❌ /app/xray.json 校验失败，退出！" >&2
    exit 1
fi

write_sub_file() {
    local domain="$1"
    local node1 node2 tmp_sub
    node1="vless://${UUID}@${CF_OPTIMIZE_HOST}:443?encryption=none&security=tls&sni=${domain}&type=ws&host=${domain}&path=%2Fws#XiaoHe_Docker_CF443"
    node2="vless://${UUID}@${domain}:443?encryption=none&security=tls&sni=${domain}&type=ws&host=${domain}&path=%2Fws#XiaoHe_Docker_Argo"
    tmp_sub="/app/sub/sub.txt.tmp.$$"
    printf '%s\n%s\n' "$node1" "$node2" | base64 | tr -d '\r\n' > "$tmp_sub"
    mv -f "$tmp_sub" /app/sub/sub.txt
    echo "✅ 订阅文件已生成: /app/sub/sub.txt (域名: ${domain})"
    echo "   节点1: ${node1}"
    echo "   节点2: ${node2}"
}

mkdir -p /app/sub

XRAY_PID=""
CF_PID=""
SUB_PID=""
SHUTTING_DOWN=0

kill_pid_graceful() {
    local pid="${1:-}"
    local i
    [ -n "$pid" ] || return 0
    kill -0 "$pid" 2>/dev/null || return 0
    kill -TERM "$pid" 2>/dev/null || true
    for i in 1 2 3 4 5; do
        kill -0 "$pid" 2>/dev/null || return 0
        sleep 1
    done
    kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
}

shutdown() {
    local exit_code="${1:-0}"
    if [ "$SHUTTING_DOWN" -eq 1 ]; then
        return
    fi
    SHUTTING_DOWN=1
    echo "ℹ️ 正在优雅停止服务..."
    kill_pid_graceful "$CF_PID"
    kill_pid_graceful "$SUB_PID"
    kill_pid_graceful "$XRAY_PID"
    exit "$exit_code"
}

trap 'shutdown 0' SIGTERM SIGINT
trap 'shutdown $?' EXIT

# 1. 启动 Xray
/app/xray run -c /app/xray.json &
XRAY_PID=$!
sleep 1
if ! kill -0 "$XRAY_PID" 2>/dev/null; then
    echo "❌ Xray 启动失败！" >&2
    exit 1
fi
echo "✅ Xray 已启动 (PID: ${XRAY_PID}, 监听: ${XRAY_LISTEN}:${LOCAL_PORT})"

# 2. 启动 cloudflared（固定隧道用 TUNNEL_TOKEN 环境变量避免泄露到 ps）
ARGO_LOG="/tmp/argo.log"
: > "$ARGO_LOG"
if [ -n "$ARGO_TOKEN" ]; then
    TUNNEL_TOKEN="$ARGO_TOKEN" /app/cloudflared tunnel --no-autoupdate --protocol http2 run &
    CF_PID=$!
    echo "✅ cloudflared 固定隧道已启动 (PID: ${CF_PID})"
    if [ -n "$ARGO_DOMAIN" ]; then
        if is_valid_host "$ARGO_DOMAIN"; then
            write_sub_file "$ARGO_DOMAIN"
        else
            echo "⚠️ ARGO_DOMAIN 格式无效，跳过生成 sub.txt: ${ARGO_DOMAIN}" >&2
        fi
    else
        echo "⚠️ 已设置 ARGO_TOKEN 但未设置 ARGO_DOMAIN，暂不生成 /app/sub/sub.txt。" >&2
    fi
else
    if [ -n "$ARGO_DOMAIN" ]; then
        echo "⚠️ 未设置 ARGO_TOKEN（使用临时隧道），将忽略自定义 ARGO_DOMAIN=${ARGO_DOMAIN}。" >&2
    fi
    /app/cloudflared tunnel --no-autoupdate --url "http://127.0.0.1:${LOCAL_PORT}" > "$ARGO_LOG" 2>&1 &
    CF_PID=$!
    echo "ℹ️ 正在等待临时隧道域名分配 (PID: ${CF_PID}, 最长 30 秒)..."
    TMP_DOMAIN=""
    for _ in $(seq 1 30); do
        if ! kill -0 "$CF_PID" 2>/dev/null; then
            echo "❌ cloudflared 临时隧道意外退出，日志如下:" >&2
            cat "$ARGO_LOG" >&2 || true
            exit 1
        fi
        TMP_DOMAIN=$(grep -oE 'https://[a-zA-Z0-9-]+\.trycloudflare\.com' "$ARGO_LOG" 2>/dev/null | grep -v 'api\.trycloudflare\.com' | head -n 1 | sed 's#^https://##' || true)
        if [ -n "$TMP_DOMAIN" ]; then
            break
        fi
        sleep 1
    done
    if [ -n "$TMP_DOMAIN" ]; then
        write_sub_file "$TMP_DOMAIN"
    else
        echo "⚠️ 未在 30 秒内获取到临时隧道域名，请检查网络或隧道日志:" >&2
        cat "$ARGO_LOG" >&2 || true
    fi
fi

# 3. 启动订阅 HTTP 服务
(cd /app/sub && exec python3 -m http.server "$SUB_PORT" --bind "$SUB_BIND") >/dev/null 2>&1 &
SUB_PID=$!
sleep 1
if ! kill -0 "$SUB_PID" 2>/dev/null; then
    echo "❌ 订阅 HTTP 服务启动失败 (${SUB_BIND}:${SUB_PORT})！" >&2
    exit 1
fi
echo "✅ 订阅 HTTP 服务已启动 (PID: ${SUB_PID}, 监听: ${SUB_BIND}:${SUB_PORT})"

# 4. 进程监管循环：任意核心进程退出则优雅终止并交由容器重启策略拉起
while true; do
    if ! kill -0 "$XRAY_PID" 2>/dev/null; then
        echo "❌ 检测到 Xray (PID: ${XRAY_PID}) 已退出，准备终止容器！" >&2
        exit 1
    fi
    if ! kill -0 "$CF_PID" 2>/dev/null; then
        echo "❌ 检测到 cloudflared (PID: ${CF_PID}) 已退出，准备终止容器！" >&2
        exit 1
    fi
    if ! kill -0 "$SUB_PID" 2>/dev/null; then
        echo "⚠️ 检测到订阅 HTTP 服务 (PID: ${SUB_PID}) 已退出，尝试重启..." >&2
        (cd /app/sub && exec python3 -m http.server "$SUB_PORT" --bind "$SUB_BIND") >/dev/null 2>&1 &
        SUB_PID=$!
    fi
    sleep 2
done
