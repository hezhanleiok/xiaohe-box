# XiaoHe-Box (小何全能多环境 Linux 工具箱)

专为 **高配 VPS、低配小鸡、Alpine、受限容器沙盒（Altare / 游戏机等）及 Docker/PaaS 平台** 打造的一键式运维与代理工具箱。

## ✨ 核心特性

- **多环境自动嗅探**：自动识别系统发行版（Debian/Ubuntu/CentOS/Alpine）、CPU 架构（`amd64`/`arm64`）、权限（`root`/普通用户）及初始化系统（`systemd` / `OpenRC` / 容器无 `systemd` 模式）。
- **低配/沙盒双协议引擎 (`proxy_lite`)**：
  - **极速零交互模式**：一键无需任何输入，自动生成随机 UUID / 密码 / 高位 UDP 端口 / 自签证书，拉起 **Hysteria2 直连** + **Xray (VLESS-WS) + Argo 临时隧道** + **批量 CF 优选节点池（30~40 个节点）** + PID 保活守护。
  - **专业自定义模式**：支持固定 Argo Token 隧道或临时隧道，并可选开启 Hysteria2 直连节点，统一汇总进同一份 Base64 订阅。
- **内置 Cloudflare 优选节点池 (`core/sub.sh`)**：默认覆盖 6 个优选域名/Anycast IP × 6 个 CF HTTPS 端口（`443/2053/2083/2087/2096/8443`）= **36 个优选节点**，叠加默认 Argo 节点与置顶 Hysteria2 直连节点，单行 Base64 输出，导入 v2rayN 即可一键真连接测速。
- **高配 VPS 引擎 (`proxy_full`)**：一键部署 VLESS-Vision-Reality 节点、自动注册 `systemd` 开机自启（无 `systemd`/非 `root` 自动回退后台模式），支持快速调用 3x-ui 面板。
- **出口分流降风险 (`warp_route`)**：一键将 `proxy_lite` 的 Xray 出口切换为自定义 SOCKS5 住宅/落地代理或恢复直连（`freedom`）；修改前自动备份配置并通过 `xray run -test` 自动兼容新版扁平格式与旧版 `servers[]` 格式。
- **系统运维与证书 (`vps_base` / `cert`)**：一键安装基础依赖（含 `openssl` / `iproute2` / `psmisc`）、开启 BBR、管理端口与防火墙、添加 Swap 虚拟内存、`acme.sh` 正式证书与自签证书（含 SAN）申请。
- **Docker / PaaS 一键部署**：基于 `alpine:3.25` 的多架构镜像（构建期预打包 `xray`、`cloudflared` 与 `hysteria`），内置 Hysteria2 直连、CF 批量优选节点池、进程监管、优雅退出、随机 UUID/密码与临时隧道自动订阅生成。

---

## 🚀 一键运行与快捷子命令

在已安装 `bash` 与 `curl`（或 `wget`）的 Linux 终端中执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/hezhanleiok/xiaohe-box/main/install.sh)
```

> - `root` 用户快捷命令软链接位于 `/usr/local/bin/xiaohe`（别名 `xh`）。
> - 非 `root` 用户快捷命令软链接位于 `$HOME/.local/bin/xiaohe`（别名 `xh`）；若 `$HOME/.local/bin` 不在 `$PATH` 中，脚本会自动防重复追加至 `~/.bashrc` 与 `~/.profile`，执行 `source ~/.bashrc` 或重开终端即可生效。

### 命令行直达子命令（免进菜单）

查看 `xray` / `cloudflared` / `hysteria` / `http.server` / `keepalive` 运行状态与 PID：

```bash
xiaohe status
```

直接输出当前明文节点链接与单行 Base64 订阅：

```bash
xiaohe sub
```

一键重启容器/沙盒代理服务（临时隧道重启后会自动刷新订阅）：

```bash
xiaohe restart
```

查看子命令帮助：

```bash
xiaohe help
```

---

## ⚡ CF 优选节点池自定义

`core/sub.sh` 默认生成：**置顶 Hysteria2 直连（如已启用） + Argo 默认域名 (`443`) + 6 组优选域名/IP × 6 个端口 (`443/2053/2083/2087/2096/8443`)**。

可通过以下任意方式覆盖优选池：

- **外部文件**：写入 `$BASE_DIR/sub/cf_hosts.txt`（每行一个域名或 IP，支持 `#` 注释），或通过环境变量 `CF_OPTIMIZE_FILE=/path/to/hosts.txt` 指定。
- **环境变量**：
  - `CF_OPTIMIZE_HOSTS="cf.example.com 104.16.132.229"`（空格或逗号分隔）
  - `CF_OPTIMIZE_PORTS="443,2053,2083,2087,2096,8443"`（空格或逗号分隔）
  - `HY2_SNI="www.bing.com"`（极速模式自签证书 SNI）
  - `KEEPALIVE_URL="https://cp.cloudflare.com/generate_204"`（保活探活地址）

---

## 🐳 Docker / PaaS 部署方式

推送代码到 GitHub 后，GitHub Actions 会自动构建 `linux/amd64` 与 `linux/arm64` 多架构镜像并发布至 `ghcr.io/<owner>/<repo>:latest`（自动转小写，兼容 Fork）。

### 场景一：VPS / 支持 UDP 的平台（推荐，Hysteria2 直连 + Argo + 36 个 CF 优选节点）

**极速零配置版**（不填 Token，自动随机生成 UUID 与 Hysteria2 密码，走临时隧道 + Hysteria2 直连）：

```bash
docker run -d --name xiaohe-box --restart always \
  -p 3000:3000 \
  -p 8443:8443/udp \
  ghcr.io/hezhanleiok/xiaohe-box:latest
```

**固定隧道版**（绑定自有 Cloudflare 隧道与域名，UUID、密码及 `HY2_HOST` 可按需修改或留空自动生成/探测）：

```bash
docker run -d --name xiaohe-box --restart always \
  -p 3000:3000 \
  -p 8443:8443/udp \
  -e UUID="你的UUID或留空删除本行自动生成" \
  -e ARGO_TOKEN="你的Cloudflare隧道Token" \
  -e ARGO_DOMAIN="v1.example.com" \
  -e SUB_PORT="3000" \
  -e HY2_ENABLE="true" \
  -e HY2_PORT="8443" \
  -e HY2_PASSWORD="你的强密码" \
  -e HY2_HOST="你的公网IP或域名" \
  ghcr.io/hezhanleiok/xiaohe-box:latest
```

> 提示：部署完成后请在服务器防火墙 / 云厂商安全组中放行 `8443/UDP`（如需外网访问订阅，再放行 `3000/TCP`）；订阅地址为 `http://你的服务器IP:3000/sub.txt`。

---

### 场景二：不支持 UDP 的纯 HTTP PaaS 平台（如 Koyeb、Render、Northflank 等）

不映射 UDP 端口并关闭 Hysteria2，Argo 隧道与 36 个 CF 优选节点依然完全可用：

```bash
docker run -d --name xiaohe-box --restart always \
  -p 3000:3000 \
  -e HY2_ENABLE="false" \
  -e SUB_PORT="3000" \
  ghcr.io/hezhanleiok/xiaohe-box:latest
```

**网页端环境变量对照表**（在 PaaS 控制台直接填入即可，无需手动映射 UDP 端口）：

| 环境变量 | 推荐值 | 是否必填 | 说明 |
| --- | --- | --- | --- |
| `HY2_ENABLE` | `false` | 必填 | 关闭 Hysteria2（纯 HTTP 平台无法入站 UDP） |
| `SUB_PORT` | `3000` | 必填 | 订阅 HTTP 服务端口（与平台配置的 HTTP 端口保持一致） |
| `ARGO_TOKEN` | 你的 Cloudflare 隧道 Token | 可选 | 留空时自动启动 `trycloudflare.com` 临时隧道 |
| `ARGO_DOMAIN` | `v1.example.com` | 可选 | 固定隧道模式必填；临时隧道模式留空自动生成 |

> 说明：设置 `HY2_ENABLE=false` 后仅跳过 Hysteria2 进程，Xray (VLESS-WS) + Cloudflare Argo 隧道 + 36 个 CF 优选节点订阅仍正常生成与运行。

### 常用环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `UUID` | 自动随机生成并打印到日志 | VLESS 客户端 UUID（请勿使用公开示例值） |
| `PORT` | `8001` | 容器内 Xray VLESS-WS 监听端口 |
| `XRAY_LISTEN` | `127.0.0.1` | Xray 监听地址（如需直接映射端口可改为 `0.0.0.0`） |
| `SUB_PORT` | `3000` | 订阅 HTTP 服务端口 |
| `SUB_BIND` | `0.0.0.0` | 订阅 HTTP 服务监听地址（仅本地访问可改为 `127.0.0.1`） |
| `ARGO_TOKEN` | 空（临时隧道） | Cloudflare 固定隧道 Token（通过 `TUNNEL_TOKEN` 环境变量传入） |
| `ARGO_DOMAIN` | 空 | 固定隧道绑定的节点域名（临时隧道模式会自动提取 `trycloudflare.com` 并生成订阅） |
| `HY2_ENABLE` | `true` | 是否启用 Hysteria2 直连（设为 `false` 跳过） |
| `HY2_PORT` | `8443` | Hysteria2 UDP 监听端口（非 root 需 `>=1024`） |
| `HY2_PASSWORD` | 自动随机生成并打印到日志 | Hysteria2 认证密码 |
| `HY2_SNI` | `www.bing.com` | Hysteria2 自签 EC 证书 SNI（复用 `/app/cert` 已挂载证书） |
| `HY2_HOST` | 自动探测公网 IP | Hysteria2 订阅链接地址（支持 IPv6 自动加方括号） |
| `CF_OPTIMIZE_HOSTS` | 内置 6 个优选域名/IP | 空格或逗号分隔，覆盖 CF 优选节点地址池 |
| `CF_OPTIMIZE_PORTS` | `443 2053 2083 2087 2096 8443` | 空格或逗号分隔，覆盖 CF 优选 HTTPS 端口 |

---

## 📂 目录结构

```text
xiaohe-box/
├── .gitattributes                   # 统一 LF 换行符规则（防 Windows CRLF 污染）
├── .dockerignore                    # 精简 Docker 构建上下文
├── install.sh                       # 总入口：环境检测、拉取模块、CLI 子命令与主菜单
├── core/
│   ├── env.sh                       # 环境嗅探库与公共工具函数（OS/架构/下载/端口/PID/校验）
│   └── sub.sh                       # CF 优选节点池与单行 Base64 统一订阅生成器
├── modules/
│   ├── vps_base.sh                  # 基础依赖、BBR、Swap、端口与防火墙管理
│   ├── cert.sh                      # acme.sh 证书申请与自签证书生成（含 SAN）
│   ├── proxy_lite.sh                # 容器/沙盒双协议引擎（Hysteria2 + Argo + 批量优选 + 保活）
│   ├── proxy_full.sh                # 高配 VPS 引擎（VLESS-Reality / 3x-ui）
│   └── warp_route.sh                # 出口分流（自定义 SOCKS5 住宅/落地代理 / 恢复直连）
├── docker/
│   ├── Dockerfile                   # Alpine 3.25 多架构镜像（预打包 xray / cloudflared / hysteria）
│   └── entrypoint.sh                # Docker 免交互启动、Hy2 + 批量 CF 订阅生成与进程监管
└── .github/workflows/
    └── docker-build.yml             # GitHub Actions 自动构建并推送 GHCR 多架构镜像
```
