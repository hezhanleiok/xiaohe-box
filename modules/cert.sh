#!/bin/bash
# SSL 证书管理模块 (acme.sh / 自签证书)

CERT_DIR="$BASE_DIR/cert"
mkdir -p "$CERT_DIR" 2>/dev/null || echo -e "${RED}❌ 无法创建证书目录: ${CERT_DIR}${PLAIN}" >&2

apply_acme_cert() {
    local domain="" email="" acme_bin="$HOME/.acme.sh/acme.sh" tmp_installer="/tmp/acme-install.$$.sh"

    if [ "$IS_ROOT" != "true" ]; then
        echo -e "${RED}❌ acme.sh --standalone 模式需要监听 80 端口，通常要求 root 权限！${PLAIN}"
        return 1
    fi
    if ! has_cmd socat; then
        echo -e "${RED}❌ 未检测到 socat，acme.sh 80 端口独立验证依赖 socat（请先在主菜单「5. 系统运维工具」中安装依赖）。${PLAIN}"
        return 1
    fi
    if ! has_cmd crontab; then
        echo -e "${YELLOW}⚠️ 未检测到 crontab，acme.sh 自动续期可能无法生效，但仍可继续签发证书。${PLAIN}"
    fi

    read -r -p "请输入已解析到本机 IP 的域名: " domain
    read -r -p "请输入邮箱 (用于 Let's Encrypt 注册): " email
    if ! is_valid_host "$domain"; then
        echo -e "${RED}❌ 无效的域名: ${domain}${PLAIN}"
        return 1
    fi
    if [ -z "$email" ] || ! printf '%s' "$email" | grep -Eq '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'; then
        echo -e "${RED}❌ 请输入有效的邮箱地址！${PLAIN}"
        return 1
    fi

    mkdir -p "$CERT_DIR" || return 1

    if [ ! -x "$acme_bin" ]; then
        echo -e "${BLUE}正在下载并安装 acme.sh...${PLAIN}"
        if ! download_file "https://get.acme.sh" "$tmp_installer"; then
            echo -e "${RED}❌ acme.sh 安装脚本下载失败！${PLAIN}"
            return 1
        fi
        if ! sh "$tmp_installer" email="$email"; then
            rm -f "$tmp_installer"
            echo -e "${RED}❌ acme.sh 安装失败！${PLAIN}"
            return 1
        fi
        rm -f "$tmp_installer"
    fi

    if [ ! -x "$acme_bin" ]; then
        echo -e "${RED}❌ 未找到可执行文件: ${acme_bin}${PLAIN}"
        return 1
    fi

    if ! "$acme_bin" --set-default-ca --server letsencrypt; then
        echo -e "${RED}❌ 设置默认 CA 为 Let's Encrypt 失败！${PLAIN}"
        return 1
    fi

    echo -e "${BLUE}正在申请正式 SSL 证书（请确保 80 端口未被占用且域名已解析到本机）...${PLAIN}"
    if ! "$acme_bin" --issue -d "$domain" --standalone --force; then
        echo -e "${RED}❌ 证书签发失败，请检查 DNS 解析、防火墙及 80 端口占用情况！${PLAIN}"
        return 1
    fi

    if ! "$acme_bin" --install-cert -d "$domain" \
        --key-file "$CERT_DIR/private.key" \
        --fullchain-file "$CERT_DIR/cert.crt"; then
        echo -e "${RED}❌ 证书安装至 ${CERT_DIR} 失败！${PLAIN}"
        return 1
    fi

    if [ ! -s "$CERT_DIR/cert.crt" ] || [ ! -s "$CERT_DIR/private.key" ]; then
        echo -e "${RED}❌ 未生成有效的证书或私钥文件！${PLAIN}"
        return 1
    fi

    echo -e "${GREEN}✅ 正式证书申请完成！${PLAIN}"
    echo -e "公钥: ${BLUE}${CERT_DIR}/cert.crt${PLAIN}"
    echo -e "私钥: ${BLUE}${CERT_DIR}/private.key${PLAIN}"
    return 0
}

generate_self_cert() {
    local fake_domain="" err_out=""

    if ! has_cmd openssl; then
        echo -e "${RED}❌ 未检测到 openssl，请先在主菜单「5. 系统运维工具」中安装基础依赖！${PLAIN}"
        return 1
    fi

    read -r -p "请输入自签伪装域名 [默认 www.bing.com]: " fake_domain
    fake_domain=${fake_domain:-www.bing.com}
    if ! is_valid_host "$fake_domain"; then
        echo -e "${RED}❌ 无效的伪装域名: ${fake_domain}${PLAIN}"
        return 1
    fi

    mkdir -p "$CERT_DIR" || return 1

    if ! err_out=$(openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
        -keyout "$CERT_DIR/private.key" -out "$CERT_DIR/cert.crt" \
        -subj "/CN=${fake_domain}" \
        -addext "subjectAltName=DNS:${fake_domain}" \
        -days 3650 2>&1); then
        # 兼容极旧版 OpenSSL (< 1.1.1，无 -addext)
        if ! err_out=$(openssl req -x509 -nodes -newkey ec:<(openssl ecparam -name prime256v1) \
            -keyout "$CERT_DIR/private.key" -out "$CERT_DIR/cert.crt" \
            -subj "/CN=${fake_domain}" \
            -days 3650 2>&1); then
            echo -e "${RED}❌ 自签证书生成失败:${PLAIN}"
            printf '%s\n' "$err_out"
            return 1
        fi
    fi

    if [ ! -s "$CERT_DIR/cert.crt" ] || [ ! -s "$CERT_DIR/private.key" ]; then
        echo -e "${RED}❌ 自签证书文件为空或未生成！${PLAIN}"
        return 1
    fi

    chmod 600 "$CERT_DIR/private.key" 2>/dev/null || true
    echo -e "${GREEN}✅ 10 年期自签证书生成完成！${PLAIN}"
    echo -e "公钥: ${BLUE}${CERT_DIR}/cert.crt${PLAIN}"
    echo -e "私钥: ${BLUE}${CERT_DIR}/private.key${PLAIN}"
    return 0
}

menu_cert() {
    echo -e "${YELLOW}=== SSL 证书管理 ===${PLAIN}"
    echo "1. 申请正式 SSL 证书 (acme.sh 80 端口模式)"
    echo "2. 一键生成自签证书 (适合无域名 / 端口受限环境)"
    echo "0. 返回主菜单"
    read -r -p "请选择 [0-2]: " opt || return
    case "$opt" in
        1) apply_acme_cert ;;
        2) generate_self_cert ;;
        0) return ;;
        *) echo -e "${RED}无效选项！${PLAIN}" ;;
    esac
}
