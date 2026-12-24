#!/bin/bash
# XiaoHe-Box 环境嗅探与公共函数库

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;36m'
PLAIN='\033[0m'

# 基础工具检测
has_cmd() {
    command -v "$1" >/dev/null 2>&1
}

# 基础路径定义（兼容 root 与非 root 环境，容错 unset $HOME）
if [ "$(id -u)" -eq 0 ]; then
    IS_ROOT=true
    BASE_DIR="/opt/xiaohe-box"
    BIN_DIR="/usr/local/bin"
else
    IS_ROOT=false
    if [ -z "${HOME:-}" ] || [ ! -d "${HOME:-}" ] || [ ! -w "${HOME:-}" ]; then
        SAFE_HOME="/tmp/.xiaohe-home-$(id -u)"
        mkdir -p "$SAFE_HOME" 2>/dev/null || true
        HOME="$SAFE_HOME"
    fi
    BASE_DIR="$HOME/.xiaohe-box"
    BIN_DIR="$HOME/.local/bin"
fi

if ! mkdir -p "$BASE_DIR" "$BIN_DIR" 2>/dev/null; then
    echo -e "${RED}❌ 无法创建工作目录: ${BASE_DIR} 或 ${BIN_DIR}，请检查权限或设置 writable \$HOME。${PLAIN}" >&2
fi

# 1. 检测操作系统与包管理器（在子 shell 中读取，避免污染全局变量）
detect_os() {
    if [ -f /etc/os-release ]; then
        OS_NAME=$(. /etc/os-release && printf '%s' "${ID:-unknown}")
    else
        OS_NAME="unknown"
    fi

    if has_cmd apt-get; then
        PKG_MGR="apt"
    elif has_cmd dnf; then
        PKG_MGR="dnf"
    elif has_cmd yum; then
        PKG_MGR="yum"
    elif has_cmd apk; then
        PKG_MGR="apk"
    else
        PKG_MGR="unknown"
    fi
}

# 2. 检测 CPU 架构（不静默回退到 amd64，防止 Exec format error）
detect_arch() {
    local arch
    arch=$(uname -m 2>/dev/null || echo "unknown")
    case "$arch" in
        x86_64|amd64)
            ARCH="amd64"
            XRAY_ARCH="64"
            CF_ARCH="amd64"
            HY2_ARCH="amd64"
            ;;
        aarch64|arm64)
            ARCH="arm64"
            XRAY_ARCH="arm64-v8a"
            CF_ARCH="arm64"
            HY2_ARCH="arm64"
            ;;
        *)
            ARCH="unsupported (${arch})"
            XRAY_ARCH=""
            CF_ARCH=""
            HY2_ARCH=""
            ;;
    esac
}

ensure_supported_arch() {
    if [ -z "${XRAY_ARCH:-}" ] || [ -z "${CF_ARCH:-}" ] || [ -z "${HY2_ARCH:-}" ]; then
        echo -e "${RED}❌ 不支持的 CPU 架构: ${ARCH}（当前仅支持 amd64 / arm64）。${PLAIN}"
        return 1
    fi
    return 0
}

# 3. 检测初始化系统（区分 systemd、OpenRC 与无 init 容器/沙盒）
detect_init() {
    if [ -d /run/systemd/system ] && has_cmd systemctl; then
        HAS_SYSTEMD=true
        ENV_MODE="标准 VPS (Systemd)"
    elif [ -d /run/openrc ] && has_cmd rc-service; then
        HAS_SYSTEMD=false
        ENV_MODE="VPS / 容器 (OpenRC)"
    else
        HAS_SYSTEMD=false
        ENV_MODE="容器 / 沙盒 (无 Systemd)"
    fi
}

# 4. 检测公网 IPv4 / IPv6（兼容无 curl 环境）
fetch_url_text() {
    local url="$1"
    local ip_ver="${2:-}"
    if has_cmd curl; then
        if [ -n "$ip_ver" ]; then
            curl "-s${ip_ver}" -f --connect-timeout 3 --max-time 5 "$url" 2>/dev/null
        else
            curl -sf --connect-timeout 3 --max-time 5 "$url" 2>/dev/null
        fi
    elif has_cmd wget; then
        if [ "$ip_ver" = "4" ]; then
            wget -qO- -4 -T 5 "$url" 2>/dev/null
        elif [ "$ip_ver" = "6" ]; then
            wget -qO- -6 -T 5 "$url" 2>/dev/null
        else
            wget -qO- -T 5 "$url" 2>/dev/null
        fi
    else
        return 1
    fi
}

detect_network() {
    IPV4=$(fetch_url_text "https://api.ipify.org" "4" || true)
    IPV6=$(fetch_url_text "https://api64.ipify.org" "6" || true)
    [ -z "$IPV4" ] && IPV4="无"
    [ -z "$IPV6" ] && IPV6="无"
}

get_public_ip() {
    detect_network
    if [ "$IPV4" != "无" ]; then
        printf '%s' "$IPV4"
        return 0
    elif [ "$IPV6" != "无" ]; then
        printf '%s' "$IPV6"
        return 0
    fi
    return 1
}

# 5. 输入校验工具
is_positive_int() {
    case "${1:-}" in
        ''|*[!0-9]*|0) return 1 ;;
        *) return 0 ;;
    esac
}

is_valid_port() {
    is_positive_int "${1:-}" || return 1
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

is_valid_uuid() {
    printf '%s' "${1:-}" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
}

is_valid_host() {
    local val="${1:-}"
    [ -n "$val" ] || return 1
    # 拒绝空白、引号、反斜杠、斜杠、冒号及控制字符（允许 IPv4/域名）
    case "$val" in
        *[[:space:]]*|*\"*|*\'*|*\\*|*/*|*:*|*\;*|*\$*|*\`*) return 1 ;;
    esac
    return 0
}

# 6. 安全随机 UUID / ShortID 生成（禁止硬编码默认值）
gen_uuid() {
    local xray_bin="${1:-}"
    local val=""

    if [ -n "$xray_bin" ] && [ -x "$xray_bin" ]; then
        val=$("$xray_bin" uuid 2>/dev/null | tr -d '\r\n' || true)
        if is_valid_uuid "$val"; then
            printf '%s' "$val"
            return 0
        fi
    fi

    if [ -r /proc/sys/kernel/random/uuid ]; then
        val=$(tr -d '\r\n' < /proc/sys/kernel/random/uuid 2>/dev/null || true)
        if is_valid_uuid "$val"; then
            printf '%s' "$val"
            return 0
        fi
    fi

    if has_cmd python3; then
        val=$(python3 -c 'import uuid; print(uuid.uuid4())' 2>/dev/null | tr -d '\r\n' || true)
        if is_valid_uuid "$val"; then
            printf '%s' "$val"
            return 0
        fi
    fi

    if [ -r /dev/urandom ] && has_cmd od; then
        local hex
        hex=$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \t\r\n' || true)
        if [ "${#hex}" -eq 32 ]; then
            val="${hex:0:8}-${hex:8:4}-4${hex:13:3}-a${hex:17:3}-${hex:20:12}"
            if is_valid_uuid "$val"; then
                printf '%s' "$val"
                return 0
            fi
        fi
    fi

    return 1
}

gen_short_id() {
    local val=""
    if has_cmd openssl; then
        val=$(openssl rand -hex 4 2>/dev/null | tr -d '\r\n' || true)
    fi
    if [ -z "$val" ] && has_cmd python3; then
        val=$(python3 -c 'import secrets; print(secrets.token_hex(4))' 2>/dev/null | tr -d '\r\n' || true)
    fi
    if [ -z "$val" ] && [ -r /dev/urandom ] && has_cmd od; then
        val=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \t\r\n' || true)
    fi
    if [ -n "$val" ] && printf '%s' "$val" | grep -Eq '^[0-9a-fA-F]{2,16}$'; then
        printf '%s' "$val"
        return 0
    fi
    return 1
}

gen_password() {
    local val=""
    if has_cmd openssl; then
        val=$(openssl rand -hex 12 2>/dev/null | tr -d '\r\n' || true)
    fi
    if [ -z "$val" ] && has_cmd python3; then
        val=$(python3 -c 'import secrets; print(secrets.token_hex(12))' 2>/dev/null | tr -d '\r\n' || true)
    fi
    if [ -z "$val" ] && [ -r /dev/urandom ] && has_cmd od; then
        val=$(od -An -N12 -tx1 /dev/urandom 2>/dev/null | tr -d ' \t\r\n' || true)
    fi
    if [ -n "$val" ] && printf '%s' "$val" | grep -Eq '^[0-9a-zA-Z_-]{12,64}$'; then
        printf '%s' "$val"
        return 0
    fi
    return 1
}

is_port_free() {
    local proto="$1"
    local port="$2"
    is_valid_port "$port" || return 1

    if has_cmd python3; then
        CHK_PROTO="$proto" CHK_PORT="$port" python3 - << 'PYEOF' >/dev/null 2>&1
import os, socket, sys
proto = os.environ["CHK_PROTO"]
port = int(os.environ["CHK_PORT"])
sock_type = socket.SOCK_DGRAM if proto == "udp" else socket.SOCK_STREAM
s = socket.socket(socket.AF_INET, sock_type)
try:
    s.bind(("0.0.0.0", port))
except OSError:
    sys.exit(1)
finally:
    s.close()
PYEOF
        return $?
    fi

    if has_cmd ss; then
        if [ "$proto" = "udp" ]; then
            ! ss -uln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
        else
            ! ss -tln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
        fi
        return $?
    elif has_cmd netstat; then
        if [ "$proto" = "udp" ]; then
            ! netstat -uln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
        else
            ! netstat -tln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}$"
        fi
        return $?
    fi

    return 0
}

pick_free_port() {
    local proto="${1:-udp}"
    local preferred="${2:-}"
    local i candidate rnd

    if [ -n "$preferred" ] && is_valid_port "$preferred"; then
        if [ "$IS_ROOT" = "true" ] || [ "$preferred" -ge 1024 ]; then
            if is_port_free "$proto" "$preferred"; then
                printf '%s' "$preferred"
                return 0
            fi
        fi
    fi

    for i in $(seq 1 30); do
        rnd=""
        if [ -r /dev/urandom ] && has_cmd od; then
            rnd=$(od -An -N2 -tu2 /dev/urandom 2>/dev/null | tr -d ' \t\r\n' || true)
        fi
        if ! is_positive_int "$rnd"; then
            rnd=$((RANDOM + i * 37))
        fi
        candidate=$((20000 + (rnd % 40000)))
        if is_port_free "$proto" "$candidate"; then
            printf '%s' "$candidate"
            return 0
        fi
    done

    return 1
}

# 7. 纯 Bash UTF-8 安全 URL 编码（兼容无 python3 环境）
url_encode() {
    local str="${1:-}"
    if has_cmd python3; then
        URI_RAW="$str" python3 -c 'import os, urllib.parse; print(urllib.parse.quote(os.environ["URI_RAW"], safe=""), end="")' 2>/dev/null && return 0
    fi
    local LC_ALL=C
    local i ch hex out=""
    local len=${#str}
    for ((i = 0; i < len; i++)); do
        ch="${str:i:1}"
        case "$ch" in
            [a-zA-Z0-9.~_-]) out+="$ch" ;;
            *)
                printf -v hex '%%%02X' "'$ch"
                out+="$hex"
                ;;
        esac
    done
    printf '%s' "$out"
}

# 8. 可靠下载与解压（带 -f、超时、原子替换与 wget/python3 回退）
download_file() {
    local url="$1"
    local dest="$2"
    local tmp="${dest}.tmp.$$"

    rm -f "$tmp"
    if has_cmd curl; then
        if ! curl -fsSL --retry 2 --connect-timeout 10 --max-time 180 "$url" -o "$tmp"; then
            rm -f "$tmp"
            return 1
        fi
    elif has_cmd wget; then
        if ! wget -q --timeout=30 --tries=2 "$url" -O "$tmp"; then
            rm -f "$tmp"
            return 1
        fi
    else
        echo -e "${RED}❌ 未检测到 curl 或 wget，无法下载文件！${PLAIN}" >&2
        return 1
    fi

    if [ ! -s "$tmp" ]; then
        rm -f "$tmp"
        echo -e "${RED}❌ 下载文件为空: ${url}${PLAIN}" >&2
        return 1
    fi

    if ! mv -f "$tmp" "$dest"; then
        rm -f "$tmp"
        return 1
    fi
    return 0
}

extract_xray_zip() {
    local zip_path="$1"
    local dest_dir="$2"
    local ok=1

    if has_cmd unzip; then
        if unzip -qo "$zip_path" xray -d "$dest_dir"; then
            ok=0
        fi
    elif has_cmd python3; then
        if ZIP_PATH="$zip_path" DEST_DIR="$dest_dir" python3 - << 'PYEOF'
import os, shutil, zipfile
zip_path = os.environ["ZIP_PATH"]
dest_dir = os.environ["DEST_DIR"]
with zipfile.ZipFile(zip_path, "r") as zf:
    with zf.open("xray") as src, open(os.path.join(dest_dir, "xray"), "wb") as dst:
        shutil.copyfileobj(src, dst)
PYEOF
        then
            ok=0
        fi
    else
        echo -e "${RED}❌ 未检测到 unzip 或 python3，无法解压 Xray 安装包！${PLAIN}" >&2
    fi

    rm -f "$zip_path"
    if [ "$ok" -ne 0 ] || [ ! -s "$dest_dir/xray" ]; then
        rm -f "$dest_dir/xray"
        return 1
    fi
    chmod +x "$dest_dir/xray"
    return 0
}

# 9. 基于 PID 文件的进程管理（不依赖 procps/pkill，避免跨模块误杀）
is_pid_running() {
    local pidfile="$1"
    local pid
    [ -f "$pidfile" ] || return 1
    pid=$(tr -d '[:space:]' < "$pidfile" 2>/dev/null || true)
    case "$pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$pid" 2>/dev/null
}

stop_pidfile() {
    local pidfile="$1"
    local expected_hint="${2:-}"
    local pid i cmdline

    [ -f "$pidfile" ] || return 0
    pid=$(tr -d '[:space:]' < "$pidfile" 2>/dev/null || true)
    rm -f "$pidfile"

    case "$pid" in
        ''|*[!0-9]*) return 0 ;;
    esac

    if ! kill -0 "$pid" 2>/dev/null; then
        return 0
    fi

    if [ -n "$expected_hint" ] && [ -r "/proc/$pid/cmdline" ]; then
        cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)
        case "$cmdline" in
            *"$expected_hint"*) ;;
            *) return 0 ;;
        esac
    fi

    kill "$pid" 2>/dev/null || true
    for i in 1 2 3 4 5; do
        kill -0 "$pid" 2>/dev/null || return 0
        sleep 1
    done
    kill -9 "$pid" 2>/dev/null || true
    return 0
}

# 10. Base64 单行编码 / 解码（兼容 Alpine BusyBox 与无 base64 环境）
b64_encode_oneline() {
    local data="$1"
    if has_cmd base64; then
        printf '%s\n' "$data" | base64 | tr -d '\r\n'
        return 0
    elif has_cmd python3; then
        B64_IN="$data" python3 -c 'import base64, os; print(base64.b64encode((os.environ["B64_IN"] + "\n").encode("utf-8")).decode("ascii"), end="")'
        return $?
    elif has_cmd openssl; then
        printf '%s\n' "$data" | openssl base64 -A
        return $?
    fi
    return 1
}

b64_decode_file() {
    local file="$1"
    if has_cmd base64; then
        base64 -d "$file" 2>/dev/null
        return $?
    elif has_cmd python3; then
        B64_FILE="$file" python3 -c 'import base64, os, sys; sys.stdout.buffer.write(base64.b64decode(open(os.environ["B64_FILE"], "rb").read().strip()))'
        return $?
    elif has_cmd openssl; then
        openssl base64 -d -A -in "$file" 2>/dev/null
        return $?
    fi
    return 1
}

init_env() {
    detect_os
    detect_arch
    detect_init
}
