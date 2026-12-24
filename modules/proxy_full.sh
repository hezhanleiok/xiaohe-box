#!/bin/bash
# 高配 VPS 代理引擎 (VLESS-Reality / 3x-ui)

FULL_DIR="$BASE_DIR/full"
FULL_XRAY_PID="$FULL_DIR/xray.pid"
mkdir -p "$FULL_DIR" 2>/dev/null || echo -e "${RED}❌ 无法创建目录: ${FULL_DIR}${PLAIN}" >&2

deploy_reality() {
    local port="" sni="" uuid="" keys="" priv_key="" pub_key="" short_id="" server_ip="" host_fmt="" tmp_cfg="" link="" x_pid=""

    ensure_supported_arch || return 1
    mkdir -p "$FULL_DIR" || return 1

    if [ "$HAS_SYSTEMD" != "true" ]; then
        echo -e "${YELLOW}⚠️ 检测到当前无 systemd（可能是受限容器或 OpenRC），建议优先使用「低配/容器 Argo 引擎」。${PLAIN}"
    fi

    if [ ! -x "$FULL_DIR/xray" ] || [ ! -s "$FULL_DIR/xray" ]; then
        echo -e "${BLUE}正在下载 Xray-core (${XRAY_ARCH})...${PLAIN}"
        if ! download_file "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${XRAY_ARCH}.zip" "$FULL_DIR/xray.zip"; then
            echo -e "${RED}❌ Xray-core 下载失败！${PLAIN}"
            return 1
        fi
        if ! extract_xray_zip "$FULL_DIR/xray.zip" "$FULL_DIR"; then
            echo -e "${RED}❌ Xray-core 解压失败（请先安装 unzip 或 python3）！${PLAIN}"
            return 1
        fi
    fi

    if ! "$FULL_DIR/xray" version >/dev/null 2>&1; then
        echo -e "${RED}❌ Xray 二进制无法执行，已清理请重试。${PLAIN}"
        rm -f "$FULL_DIR/xray"
        return 1
    fi

    read -r -p "请输入监听端口 [默认 443]: " port
    port=${port:-443}
    if ! is_valid_port "$port"; then
        echo -e "${RED}❌ 无效端口: ${port}（需为 1-65535 整数）。${PLAIN}"
        return 1
    fi
    if [ "$IS_ROOT" != "true" ] && [ "$port" -lt 1024 ]; then
        echo -e "${RED}❌ 当前非 root 用户，无法绑定 1024 以下端口 (${port})，请改用高位端口或以 root 运行。${PLAIN}"
        return 1
    fi

    read -r -p "请输入伪装目标域名 (SNI) [默认 www.microsoft.com]: " sni
    sni=${sni:-www.microsoft.com}
    if ! is_valid_host "$sni"; then
        echo -e "${RED}❌ 无效的伪装域名 (SNI): ${sni}${PLAIN}"
        return 1
    fi

    if ! uuid=$(gen_uuid "$FULL_DIR/xray"); then
        echo -e "${RED}❌ 无法生成随机 UUID！${PLAIN}"
        return 1
    fi

    if ! keys=$("$FULL_DIR/xray" x25519 2>&1); then
        echo -e "${RED}❌ 执行 xray x25519 生成密钥对失败: ${keys}${PLAIN}"
        return 1
    fi

    # 兼容旧版 (Private key / Public key) 与 Xray v25.3.6+ (PrivateKey / Password)
    priv_key=$(printf '%s\n' "$keys" | awk -F': *' '/^(PrivateKey|Private key):/{gsub(/\r/,"",$2); print $2; exit}')
    pub_key=$(printf '%s\n' "$keys" | awk -F': *' '/^(Password|Public key|PublicKey)/{gsub(/\r/,"",$2); print $2; exit}')
    if [ -z "$priv_key" ] || [ -z "$pub_key" ]; then
        echo -e "${RED}❌ 无法从 xray x25519 输出解析密钥对，原始输出:${PLAIN}"
        printf '%s\n' "$keys"
        return 1
    fi

    if ! short_id=$(gen_short_id); then
        echo -e "${RED}❌ 无法生成随机 shortId（缺少 openssl / python3 / od）。${PLAIN}"
        return 1
    fi

    if server_ip=$(get_public_ip); then
        case "$server_ip" in
            *:*) host_fmt="[${server_ip}]" ;;
            *) host_fmt="$server_ip" ;;
        esac
    else
        echo -e "${YELLOW}⚠️ 未能自动获取公网 IP，请部署后手动替换链接中的 YOUR_SERVER_IP。${PLAIN}"
        host_fmt="YOUR_SERVER_IP"
    fi

    # 服务端使用新版规范字段 raw 与 target（客户端分享链接仍保留 type=tcp 兼容主流客户端）
    tmp_cfg="$FULL_DIR/reality.json.tmp.$$"
    cat << EOF > "$tmp_cfg"
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "tag": "vless-reality-in",
    "listen": "0.0.0.0",
    "port": ${port},
    "protocol": "vless",
    "settings": {
      "clients": [{ "id": "${uuid}", "flow": "xtls-rprx-vision" }],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "raw",
      "security": "reality",
      "realitySettings": {
        "show": false,
        "target": "${sni}:443",
        "xver": 0,
        "serverNames": ["${sni}"],
        "privateKey": "${priv_key}",
        "shortIds": ["${short_id}"]
      }
    }
  }],
  "outbounds": [{ "tag": "direct", "protocol": "freedom" }]
}
EOF

    if ! "$FULL_DIR/xray" run -test -c "$tmp_cfg" >/dev/null 2>&1; then
        echo -e "${RED}❌ 生成的 Reality 配置未通过校验:${PLAIN}"
        "$FULL_DIR/xray" run -test -c "$tmp_cfg" 2>&1 || true
        rm -f "$tmp_cfg"
        return 1
    fi
    mv -f "$tmp_cfg" "$FULL_DIR/reality.json"

    if [ "$HAS_SYSTEMD" = "true" ] && [ "$IS_ROOT" = "true" ]; then
        cat << EOF > /etc/systemd/system/xiaohe-reality.service
[Unit]
Description=XiaoHe Xray Reality Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${FULL_DIR}
ExecStart="${FULL_DIR}/xray" run -c "${FULL_DIR}/reality.json"
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
        if ! systemctl daemon-reload || ! systemctl enable --now xiaohe-reality; then
            echo -e "${RED}❌ systemd 服务启动失败，请执行 systemctl status xiaohe-reality 排查。${PLAIN}"
            return 1
        fi
    else
        if [ "$HAS_SYSTEMD" = "true" ] && [ "$IS_ROOT" != "true" ]; then
            echo -e "${YELLOW}⚠️ 当前非 root 用户，无法写入 /etc/systemd/system，改为后台进程方式启动。${PLAIN}"
        fi
        stop_pidfile "$FULL_XRAY_PID" "reality.json"
        if has_cmd nohup; then
            nohup "$FULL_DIR/xray" run -c "$FULL_DIR/reality.json" > "$FULL_DIR/xray.log" 2>&1 &
        else
            "$FULL_DIR/xray" run -c "$FULL_DIR/reality.json" > "$FULL_DIR/xray.log" 2>&1 &
        fi
        x_pid=$!
        disown "$x_pid" 2>/dev/null || true
        sleep 1
        if ! kill -0 "$x_pid" 2>/dev/null; then
            echo -e "${RED}❌ Xray Reality 启动失败，请查看日志: ${FULL_DIR}/xray.log${PLAIN}"
            cat "$FULL_DIR/xray.log" 2>/dev/null || true
            return 1
        fi
        printf '%s\n' "$x_pid" > "$FULL_XRAY_PID"
    fi

    link="vless://${uuid}@${host_fmt}:${port}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${sni}&fp=chrome&pbk=${pub_key}&sid=${short_id}&type=tcp#XiaoHe_Reality"
    echo -e "${GREEN}✅ VLESS-Reality 节点部署完成！${PLAIN}"
    echo -e "${BLUE}${link}${PLAIN}"
    generate_sub_file "$link" >/dev/null 2>&1 || true
    echo -e "${YELLOW}ℹ️ 已将节点链接同步写入 ${SUB_DIR}/sub.txt（可在主菜单「6. 查看订阅」中随时查看）。${PLAIN}"
    return 0
}

install_3x_ui() {
    if [ "$IS_ROOT" != "true" ]; then
        echo -e "${RED}❌ 3x-ui 安装脚本需要 root 权限运行。${PLAIN}"
        return 1
    fi
    local tmp_script="/tmp/3x-ui-install.$$.sh"
    echo -e "${BLUE}正在下载 3x-ui 官方安装脚本...${PLAIN}"
    if ! download_file "https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh" "$tmp_script"; then
        echo -e "${RED}❌ 3x-ui 安装脚本下载失败！${PLAIN}"
        return 1
    fi
    bash "$tmp_script"
    local rc=$?
    rm -f "$tmp_script"
    return "$rc"
}

menu_proxy_full() {
    echo -e "${YELLOW}=== 高配 VPS 代理引擎 ===${PLAIN}"
    echo "1. 一键部署 VLESS-Vision-Reality (免证书满速直连)"
    echo "2. 一键安装 3x-ui 可视化面板 (官方脚本)"
    echo "0. 返回主菜单"
    read -r -p "请选择 [0-2]: " opt || return
    case "$opt" in
        1) deploy_reality ;;
        2) install_3x_ui ;;
        0) return ;;
        *) echo -e "${RED}无效选项！${PLAIN}" ;;
    esac
}
