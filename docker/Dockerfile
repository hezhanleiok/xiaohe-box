FROM alpine:3.25

ARG TARGETARCH

RUN apk add --no-cache bash curl unzip ca-certificates openssl python3

WORKDIR /app

# 构建期按 TARGETARCH 预打包 Xray-core、cloudflared 与 Hysteria2，避免启动时联网失败
RUN set -eu; \
    case "${TARGETARCH}" in \
        amd64) XRAY_ARCH="64"; CF_ARCH="amd64"; HY2_ARCH="amd64" ;; \
        arm64) XRAY_ARCH="arm64-v8a"; CF_ARCH="arm64"; HY2_ARCH="arm64" ;; \
        *) echo "Unsupported TARGETARCH: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 --connect-timeout 15 --max-time 180 \
        "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${XRAY_ARCH}.zip" \
        -o /tmp/xray.zip; \
    unzip -qo /tmp/xray.zip xray -d /app; \
    rm -f /tmp/xray.zip; \
    chmod +x /app/xray; \
    curl -fsSL --retry 3 --connect-timeout 15 --max-time 180 \
        "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${CF_ARCH}" \
        -o /app/cloudflared; \
    chmod +x /app/cloudflared; \
    curl -fsSL --retry 3 --connect-timeout 15 --max-time 180 \
        "https://github.com/apernet/hysteria/releases/latest/download/hysteria-linux-${HY2_ARCH}" \
        -o /app/hysteria; \
    chmod +x /app/hysteria; \
    /app/xray version; \
    /app/cloudflared version; \
    /app/hysteria version

COPY docker/entrypoint.sh /app/entrypoint.sh
RUN sed -i 's/\r$//' /app/entrypoint.sh \
    && chmod +x /app/entrypoint.sh \
    && adduser -D -H -u 10001 xiaohe \
    && mkdir -p /app/sub /app/cert \
    && chown -R xiaohe:xiaohe /app

# 默认使用非 root 用户运行（若需绑定 <1024 端口请使用 --user 0）
USER xiaohe

EXPOSE 8001 3000 8443/udp
ENTRYPOINT ["/app/entrypoint.sh"]
