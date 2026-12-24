# XiaoHe-Box

适用于 VPS、低配容器/沙盒和 Docker 的代理与运维工具箱。

## 快速开始

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/hezhanleiok/xiaohe-box/main/install.sh)
```

安装后可在终端直接输入 `xiaohe` 或 `xh` 打开菜单（非 root 用户若命令未生效，执行 `source ~/.bashrc` 或重开终端）。

| 命令 | 说明 |
| --- | --- |
| `xiaohe status` | 查看各服务运行状态与 PID |
| `xiaohe sub` | 输出明文节点链接与 Base64 订阅 |
| `xiaohe restart` | 重启代理服务（临时隧道自动刷新订阅） |
| `xiaohe help` | 查看子命令帮助 |

## 核心功能

- 容器/沙盒双协议部署：一键拉起 Hysteria2 直连与 Xray + Cloudflare Argo 隧道，内置 36 个 CF 优选节点。
- 高配 VPS 部署：一键部署 VLESS-Vision-Reality 或安装 3x-ui 面板。
- 出口分流：支持挂载自定义 SOCKS5 住宅/落地代理或随时恢复直连。
- 运维与证书：提供常用依赖安装、BBR、Swap、端口防火墙管理及 SSL 证书申请。

## Docker 部署

### 支持 UDP 的平台 / VPS

极速版（不填 Token，自动生成随机凭据并走临时隧道）：

```bash
docker run -d --name xiaohe-box --restart always \
  -p 3000:3000 \
  -p 8443:8443/udp \
  ghcr.io/hezhanleiok/xiaohe-box:latest
```

固定隧道版：

```bash
docker run -d --name xiaohe-box --restart always \
  -p 3000:3000 \
  -p 8443:8443/udp \
  -e ARGO_TOKEN="你的Cloudflare隧道Token" \
  -e ARGO_DOMAIN="v1.example.com" \
  -e SUB_PORT="3000" \
  -e HY2_ENABLE="true" \
  -e HY2_PORT="8443" \
  -e HY2_HOST="你的公网IP或域名" \
  ghcr.io/hezhanleiok/xiaohe-box:latest
```

请在防火墙或安全组中放行 `8443/UDP`（如需外网拉取订阅，同时放行 `3000/TCP`），订阅地址为 `http://服务器IP:3000/sub.txt`。

### 纯 HTTP 平台（Koyeb / Render / Northflank 等）

```bash
docker run -d --name xiaohe-box --restart always \
  -p 3000:3000 \
  -e HY2_ENABLE="false" \
  -e SUB_PORT="3000" \
  ghcr.io/hezhanleiok/xiaohe-box:latest
```

关闭 Hysteria2 后无需映射 UDP 端口，Argo 隧道与 36 个 CF 优选节点仍正常可用；固定隧道只需在控制台补填 `ARGO_TOKEN` 和 `ARGO_DOMAIN`。

## 环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `UUID` | 自动生成 | VLESS 客户端 UUID，未设置时打印到日志 |
| `SUB_PORT` | `3000` | 订阅 HTTP 服务端口 |
| `ARGO_TOKEN` | 空 | Cloudflare 固定隧道 Token，留空走临时隧道 |
| `ARGO_DOMAIN` | 空 | 固定隧道绑定的节点域名 |
| `HY2_ENABLE` | `true` | 是否启用 Hysteria2，纯 HTTP 平台设为 `false` |
| `HY2_PORT` | `8443` | Hysteria2 UDP 监听端口 |
| `HY2_PASSWORD` | 自动生成 | Hysteria2 认证密码，未设置时打印到日志 |

<details>
<summary>更多进阶环境变量</summary>

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `8001` | 容器内 Xray VLESS-WS 监听端口 |
| `XRAY_LISTEN` | `127.0.0.1` | Xray 监听地址 |
| `SUB_BIND` | `0.0.0.0` | 订阅 HTTP 服务监听地址 |
| `HY2_HOST` | 自动探测 | Hysteria2 订阅链接地址（支持 IPv6） |
| `HY2_SNI` | `www.bing.com` | Hysteria2 自签证书 SNI |
| `CF_OPTIMIZE_HOSTS` | 内置 6 个域名/IP | 覆盖 CF 优选地址池（空格或逗号分隔） |
| `CF_OPTIMIZE_PORTS` | `443 2053 2083 2087 2096 8443` | 覆盖 CF 优选端口（空格或逗号分隔） |
| `CF_OPTIMIZE_FILE` | 空 | Linux 脚本模式指定外部优选列表文件 |
| `KEEPALIVE_URL` | `https://cp.cloudflare.com/generate_204` | Linux 脚本模式保活探活地址 |

</details>
