# XiaoHe-Box (小何全能多环境 Linux 工具箱)

专为 **高配 VPS、低配小鸡、Alpine、受限容器沙盒（Altare / 游戏机等）及 Docker/PaaS 平台** 打造的一键式运维与代理工具箱。

## ✨ 核心特性

- **多环境自动嗅探**：自动识别系统发行版（Debian/Ubuntu/CentOS/Alpine）、CPU 架构（`amd64`/`arm64`）、权限（`root`/普通用户）及初始化系统（`systemd` / `OpenRC` / 容器无 `systemd` 模式）。
- **低配/沙盒专属引擎 (`proxy_lite`)**：无需 `systemd` 和外网直连端口，一键部署 Xray (VLESS-WS) + Cloudflare Argo（固定 Token / 临时隧道）+ 本地订阅服务 + PID 守护保活。
- **高配 VPS 引擎 (`proxy_full`)**：一键部署 VLESS-Vision-Reality 节点、自动注册 `systemd` 开机自启（无 `systemd`/非 `root` 自动回退后台模式），支持快速调用 3x-ui 面板。
- **出口分流降风险 (`warp_route`)**：一键将 `proxy_lite` 的 Xray 出口切换为自定义 SOCKS5 住宅/落地代理或恢复直连（`freedom`）；修改前自动备份配置并通过 `xray run -test` 自动兼容新版扁平格式与旧版 `servers[]` 格式。
- **系统运维与证书 (`vps_base` / `cert`)**：一键安装基础依赖（含 `openssl` / `iproute2` / `psmisc`）、开启 BBR、管理端口与防火墙、添加 Swap 虚拟内存、`acme.sh` 正式证书与自签证书（含 SAN）申请。
- **Docker / PaaS 一键部署**：基于 `alpine:3.25` 的多架构镜像（构建期预打包 `xray` 与 `cloudflared`），内置进程监管、优雅退出、随机 UUID 与临时隧道自动订阅生成。

---

## 🚀 一键运行命令

在已安装 `bash` 与 `curl`（或 `wget`）的 Linux 终端中执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/hezhanleiok/xiaohe-box/main/install.sh)
```

> - `root` 用户快捷命令软链接位于 `/usr/local/bin/xiaohe`（别名 `xh`）。
> - 非 `root` 用户快捷命令软链接位于 `$HOME/.local/bin/xiaohe`（别名 `xh`）；若 `$HOME/.local/bin` 不在 `$PATH` 中，脚本会自动防重复追加至 `~/.bashrc` 与 `~/.profile`，执行 `source ~/.bashrc` 或重开终端即可生效。

---

## 🐳 Docker / PaaS 部署方式

推送代码到 GitHub 后，GitHub Actions 会自动构建 `linux/amd64` 与 `linux/arm64` 多架构镜像并发布至 `ghcr.io/<owner>/<repo>:latest`（自动转小写，兼容 Fork）。

```bash
docker run -d --name xiaohe-box --restart always \
  -p 3000:3000 \
  -e UUID="$(cat /proc/sys/kernel/random/uuid)" \
  -e ARGO_TOKEN="你的Cloudflare隧道Token" \
  -e ARGO_DOMAIN="v1.example.com" \
  -e SUB_PORT="3000" \
  ghcr.io/hezhanleiok/xiaohe-box:latest
```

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
| `CF_OPTIMIZE_HOST` | `cf.877774.xyz` | 优选 Cloudflare 节点地址 |

---

## 📂 目录结构

```text
xiaohe-box/
├── .gitattributes                   # 统一 LF 换行符规则（防 Windows CRLF 污染）
├── .dockerignore                    # 精简 Docker 构建上下文
├── install.sh                       # 总入口：环境检测、拉取模块、快捷命令与主菜单
├── core/
│   ├── env.sh                       # 环境嗅探库与公共工具函数（OS/架构/下载/PID/校验）
│   └── sub.sh                       # 本地单行 Base64 订阅生成器与 HTTP 服务
├── modules/
│   ├── vps_base.sh                  # 基础依赖、BBR、Swap、端口与防火墙管理
│   ├── cert.sh                      # acme.sh 证书申请与自签证书生成（含 SAN）
│   ├── proxy_lite.sh                # 容器/沙盒引擎（Xray + Argo 隧道 + PID 保活）
│   ├── proxy_full.sh                # 高配 VPS 引擎（VLESS-Reality / 3x-ui）
│   └── warp_route.sh                # 出口分流（自定义 SOCKS5 住宅/落地代理 / 恢复直连）
├── docker/
│   ├── Dockerfile                   # Alpine 3.25 多架构镜像（构建期预打包 xray / cloudflared）
│   └── entrypoint.sh                # Docker 免交互启动、临时隧道订阅生成与进程监管
└── .github/workflows/
    └── docker-build.yml             # GitHub Actions 自动构建并推送 GHCR 多架构镜像
```
