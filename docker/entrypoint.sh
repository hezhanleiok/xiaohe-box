#!/bin/bash
set -euo pipefail

LOCAL_PORT="${PORT:-8001}"
SUB_PORT="${SUB_PORT:-3000}"
XRAY_LISTEN="${XRAY_LISTEN:-127.0.0.1}"
SUB_BIND="${SUB_BIND:-0.0.0.0}"
ARGO_TOKEN="${ARGO_TOKEN:-}"
ARGO_DOMAIN="${ARGO_DOMAIN:-}"

HY2_ENABLE="${HY2_ENABLE:-true}"
HY2_PORT="${HY2_PORT:-8443}"
HY2_PASSWORD="${HY2_PASSWORD:-}"
HY2_SNI="${HY2_SNI:-www.bing.com}"
HY2_HOST="${HY2_HOST:-}"

# 与 core/sub.sh 保持一致：6 个默认优选域名/IP × 6 个 CF HTTPS 端口 = 36 个优选节点
DEFAULT_CF_HOSTS="cf.877774.xyz cdns.doon.eu.org 104.16.132.229 104.17.148.229 162.159.135.42 172.64.155.209"
DEFAULT_CF_PORTS="443 2053 2083 2087 2096 8443"
CF_OPTIMIZE_HOSTS="${CF_OPTIMIZE_HOSTS:-$DEFAULT_CF_HOSTS}"
CF_OPTIMIZE_PORTS="${CF_OPTIMIZE_PORTS:-$DEFAULT_CF_PORTS}"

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

is_valid_host_or_ipv6() {
    local raw="${1:-}"
    [ -n "$raw" ] || return 1
    case "$raw" in
        *[[:space:]]*|*\"*|*\'*|*\\*|*/*|*\;*|*\$*|*\`*) return 1 ;;
        *:*)
            # 允许 IPv6 字面量（带或不带方括号）
            local stripped="${raw#[}"
            stripped="${stripped%]}"
            printf '%s' "$stripped" | grep -Eq '^[0-9a-fA-F:]+$'
            return $?
            ;;
        *) return 0 ;;
    esac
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

gen_password() {
    local val=""
    if command -v openssl >/dev/null 2>&1; then
        val=$(openssl rand -hex 12 2>/dev/null | tr -d '\r\n' || true)
    fi
    if [ -z "$val" ] && command -v python3 >/dev/null 2>&1; then
        val=$(python3 -c 'import secrets; print(secrets.token_hex(12))' 2>/dev/null | tr -d '\r\n' || true)
    fi
    if [ -n "$val" ]; then
        printf '%s' "$val"
        return 0
    fi
    return 1
}

get_public_ip() {
    local ip=""
    if command -v curl >/dev/null 2>&1; then
        ip=$(curl -s4f --connect-timeout 3 --max-time 5 https://api.ipify.org 2>/dev/null || true)
        if [ -z "$ip" ]; then
            ip=$(curl -s6f --connect-timeout 3 --max-time 5 https://api64.ipify.org 2>/dev/null || true)
        fi
    fi
    if [ -n "$ip" ]; then
        printf '%s' "$ip"
        return 0
    fi
    return 1
}

format_uri_host() {
    local raw="$1"
    local stripped="${raw#[}"
    stripped="${stripped%]}"
    case "$stripped" in
        *:*) printf '[%s]' "$stripped" ;;
        *) printf '%s' "$stripped" ;;
    esac
}

# 基础参数校验
if ! is_valid_port "$LOCAL_PORT"; then
    echo "❌ 无效的 PORT: ${LOCAL_PORT}（需为 1-65535 整数）。" >&2
    exit 1
fi
if ! is_valid_port "$SUB_PORT"; then
    echo "❌ 无效的 SUB_PORT: ${SUB_PORT}（需为 1-65535 整数）。" >&2
    exit 1
fi

HY2_ENABLE_NORM=$(printf '%s' "$HY2_ENABLE" | tr '[:upper:]' '[:lower:]')
case "$HY2_ENABLE_NORM" in
    true|false) HY2_ENABLE="$HY2_ENABLE_NORM" ;;
    *)
        echo "❌ 无效的 HY2_ENABLE: ${HY2_ENABLE}（仅支持 true / false）。" >&2
        exit 1
        ;;
esac

if [ "$HY2_ENABLE" = "true" ]; then
    if ! is_valid_port "$HY2_PORT"; then
        echo "❌ 无效的 HY2_PORT: ${HY2_PORT}（需为 1-65535 整数）。" >&2
        exit 1
    fi
    if [ "$(id -u)" -ne 0 ] && [ "$HY2_PORT" -lt 1024 ]; then
        echo "❌ 当前非 root 用户，无法监听 1024 以下 UDP 端口 (${HY2_PORT})，请改用高位端口或使用 --user 0。" >&2
        exit 1
    fi
    if ! is_valid_host "$HY2_SNI"; then
        echo "❌ 无效的 HY2_SNI: ${HY2_SNI}" >&2
        exit 1
    fi
    if [ -n "$HY2_HOST" ] && ! is_valid_host_or_ipv6 "$HY2_HOST"; then
        echo "❌ 无效的 HY2_HOST: ${HY2_HOST}" >&2
        exit 1
    fi
    if [ -z "$HY2_PASSWORD" ]; then
        if ! HY2_PASSWORD=$(gen_password); then
            echo "❌ 未指定 HY2_PASSWORD 且无法自动生成随机密码！" >&2
            exit 1
        fi
        echo "ℹ️ 未指定 HY2_PASSWORD，已自动生成随机密码: ${HY2_PASSWORD}"
    fi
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
if [ ! -x /app/xray ] || [ ! -x /app/cloudflared ] || { [ "$HY2_ENABLE" = "true" ] && [ ! -x /app/hysteria ]; }; then
    ARCH=$(uname -m 2>/dev/null || echo "unknown")
    case "$ARCH" in
        x86_64|amd64) XRAY_ARCH="64"; CF_ARCH="amd64"; HY2_ARCH="amd64" ;;
        aarch64|arm64) XRAY_ARCH="arm64-v8a"; CF_ARCH="arm64"; HY2_ARCH="arm64" ;;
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
    if [ "$HY2_ENABLE" = "true" ] && [ ! -x /app/hysteria ]; then
        curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 \
            "https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${HY2_ARCH}" \
            -o /app/hysteria.tmp
        mv -f /app/hysteria.tmp /app/hysteria
        chmod +x /app/hysteria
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

mkdir -p /app/sub /app/cert

HY2_LINK=""
if [ "$HY2_ENABLE" = "true" ]; then
    CERT_FILE="/app/cert/cert.crt"
    KEY_FILE="/app/cert/private.key"
    if [ ! -s "$CERT_FILE" ] || [ ! -s "$KEY_FILE" ]; then
        echo "ℹ️ 正在生成 Hysteria2 自签 EC 证书 (SNI: ${HY2_SNI})..."
        if ! openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
            -keyout "$KEY_FILE" -out "$CERT_FILE" \
            -subj "/CN=${HY2_SNI}" \
            -addext "subjectAltName=DNS:${HY2_SNI}" \
            -days 3650 2>/dev/null; then
            openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
                -keyout "$KEY_FILE" -out "$CERT_FILE" \
                -subj "/CN=${HY2_SNI}" \
                -days 3650
        fi
        chmod 600 "$KEY_FILE"
    else
        echo "ℹ️ 检测到已存在的证书文件，直接复用: ${CERT_FILE}"
    fi

    # 安全生成 /app/hy2.yaml（JSON 为 YAML 1.2 子集，杜绝特殊字符注入）并设为 600
    (
        umask 077
        HY2_PORT="$HY2_PORT" HY2_PASSWORD="$HY2_PASSWORD" CERT_FILE="$CERT_FILE" KEY_FILE="$KEY_FILE" python3 - << 'PYEOF'
import json, os

config = {
    "listen": f":{os.environ['HY2_PORT']}",
    "tls": {
        "cert": os.environ["CERT_FILE"],
        "key": os.environ["KEY_FILE"],
    },
    "auth": {
        "type": "password",
        "password": os.environ["HY2_PASSWORD"],
    },
    "masquerade": {
        "type": "proxy",
        "proxy": {
            "url": "https://www.bing.com/",
            "rewriteHost": True,
        },
    },
}

with open("/app/hy2.yaml", "w", encoding="utf-8") as f:
    json.dump(config, f, indent=2)
PYEOF
    )
    chmod 600 /app/hy2.yaml

    if [ -z "$HY2_HOST" ]; then
        if HY2_HOST=$(get_public_ip); then
            echo "ℹ️ 自动检测到公网 IP: ${HY2_HOST}"
        else
            echo "⚠️ 未能自动获取公网 IP，Hysteria2 链接暂填 YOUR_SERVER_IP，建议通过 -e HY2_HOST 指定。" >&2
            HY2_HOST="YOUR_SERVER_IP"
        fi
    fi

    HY2_HOST_FMT=$(format_uri_host "$HY2_HOST")
    HY2_LINK=$(HY2_PASSWORD="$HY2_PASSWORD" HY2_HOST_FMT="$HY2_HOST_FMT" HY2_PORT="$HY2_PORT" HY2_SNI="$HY2_SNI" python3 - << 'PYEOF'
import os, urllib.parse
pw = urllib.parse.quote(os.environ["HY2_PASSWORD"], safe="")
host = os.environ["HY2_HOST_FMT"]
port = os.environ["HY2_PORT"]
sni = urllib.parse.quote(os.environ["HY2_SNI"], safe="")
remark = urllib.parse.quote(f"XiaoHe_Docker_Hy2_{port}", safe="")
print(f"hysteria2://{pw}@{host}:{port}?insecure=1&sni={sni}#{remark}", end="")
PYEOF
)
fi

# 汇总生成单行 Base64 订阅：1. Hysteria2 直连 -> 2. Argo 默认 443 -> 3. 批量 CF 优选节点
write_sub_file() {
    local domain="$1"
    UUID="$UUID" ARGO_DOMAIN="$domain" HY2_LINK="$HY2_LINK" \
    CF_OPTIMIZE_HOSTS="$CF_OPTIMIZE_HOSTS" CF_OPTIMIZE_PORTS="$CF_OPTIMIZE_PORTS" \
    SUB_OUT="/app/sub/sub.txt" python3 - << 'PYEOF'
import base64, os, re, urllib.parse

uuid = os.environ["UUID"]
domain = os.environ["ARGO_DOMAIN"]
hy2_link = os.environ.get("HY2_LINK", "").strip()
out_path = os.environ["SUB_OUT"]

def valid_host(h):
    if not h or any(c in h for c in ' \t\r\n"\'\\/:;`$'):
        return False
    return True

def valid_port(p):
    return p.isdigit() and 1 <= int(p) <= 65535

hosts = [h for h in re.split(r"[\s,]+", os.environ["CF_OPTIMIZE_HOSTS"].strip()) if valid_host(h)]
ports = [p for p in re.split(r"[\s,]+", os.environ["CF_OPTIMIZE_PORTS"].strip()) if valid_port(p)]

lines = []
hy2_count = 0
if hy2_link:
    lines.append(hy2_link)
    hy2_count = 1

argo_remark = urllib.parse.quote("XiaoHe_Docker_Argo_443", safe="")
lines.append(
    f"vless://{uuid}@{domain}:443?encryption=none&security=tls&sni={domain}&type=ws&host={domain}&path=%2Fws#{argo_remark}"
)
cf_count = 0
for h in hosts:
    for p in ports:
        if h == domain and p == "443":
            continue
        remark = urllib.parse.quote(f"XiaoHe_CF_{h}_{p}", safe="")
        lines.append(
            f"vless://{uuid}@{h}:{p}?encryption=none&security=tls&sni={domain}&type=ws&host={domain}&path=%2Fws#{remark}"
        )
        cf_count += 1

raw_text = "\n".join(lines) + "\n"
encoded = base64.b64encode(raw_text.encode("utf-8")).decode("ascii")
tmp_path = f"{out_path}.tmp.{os.getpid()}"
with open(tmp_path, "w", encoding="ascii") as f:
    f.write(encoded)
os.replace(tmp_path, out_path)

print(f"✅ 订阅文件已生成: {out_path} (域名: {domain})")
print(f"   汇总: 共 {len(lines)} 个节点（Hysteria2: {hy2_count}, Argo默认: 1, CF优选: {cf_count}）")
if hy2_link:
    print(f"   [1] {hy2_link}")
print(f"   [{hy2_count + 1}] {lines[hy2_count]}")
PYEOF
}

XRAY_PID=""
HY2_PID=""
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
    kill_pid_graceful "$HY2_PID"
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

# 2. 启动 Hysteria2（如已启用）
if [ "$HY2_ENABLE" = "true" ]; then
    /app/hysteria server -c /app/hy2.yaml &
    HY2_PID=$!
    sleep 1
    if ! kill -0 "$HY2_PID" 2>/dev/null; then
        echo "❌ Hysteria2 启动失败！" >&2
        exit 1
    fi
    echo "✅ Hysteria2 已启动 (PID: ${HY2_PID}, 监听: UDP :${HY2_PORT}, SNI: ${HY2_SNI})"
else
    echo "ℹ️ HY2_ENABLE=false，已跳过启动 Hysteria2。"
fi

# 3. 启动 cloudflared（固定隧道用 TUNNEL_TOKEN 环境变量避免泄露到 ps）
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

# 4. 启动订阅 HTTP 服务
(cd /app/sub && exec python3 -m http.server "$SUB_PORT" --bind "$SUB_BIND") >/dev/null 2>&1 &
SUB_PID=$!
sleep 1
if ! kill -0 "$SUB_PID" 2>/dev/null; then
    echo "❌ 订阅 HTTP 服务启动失败 (${SUB_BIND}:${SUB_PORT})！" >&2
    exit 1
fi
echo "✅ 订阅 HTTP 服务已启动 (PID: ${SUB_PID}, 监听: ${SUB_BIND}:${SUB_PORT})"

# 5. 进程监管循环：任意核心进程退出则优雅终止并交由容器重启策略拉起
while true; do
    if ! kill -0 "$XRAY_PID" 2>/dev/null; then
        echo "❌ 检测到 Xray (PID: ${XRAY_PID}) 已退出，准备终止容器！" >&2
        exit 1
    fi
    if [ "$HY2_ENABLE" = "true" ] && ! kill -0 "$HY2_PID" 2>/dev/null; then
        echo "❌ 检测到 Hysteria2 (PID: ${HY2_PID}) 已退出，准备终止容器！" >&2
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
