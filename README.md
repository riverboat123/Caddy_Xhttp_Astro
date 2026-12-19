# Caddy + Xray XHTTP + Astro

使用 Caddy 为 Astro 静态站点和 Xray 提供 HTTPS 入口，并通过 XHTTP 传输 VLESS 流量。仓库还包含面向 Ubuntu LXC 的 Xray TUN 客户端安装与更新脚本。

## 项目结构

```text
.
├── xray-caddy-server/
│   ├── caddy/                       # Caddy 配置与 Compose 文件
│   └── xray/                        # Xray 服务端配置与 Compose 文件
├── xray-tun-client-suit/            # 普通 Xray TUN 客户端
└── xray-tun-whitelist-client-suit/  # 中国域名/IP 直连的 TUN 客户端
```

## 服务端部署

### 前置条件

- 一台可从公网访问的 Linux 服务器，已安装 Docker 和 Docker Compose 插件。
- 域名的 DNS 记录指向服务器，并允许公网访问 TCP 80、443 端口，以便 Caddy 提供 HTTPS。
- 如果需要代理 Astro 动态应用，应用应监听服务器本机的 `127.0.0.1:5244`；静态网站文件放在 Caddy 目录下的 `srv/astro`。

### 配置

1. 在 `xray-caddy-server/xray/config.json` 中设置服务端 VLESS 用户 UUID 和 XHTTP 路径。客户端的 UUID、服务器地址、端口、SNI 与路径必须与服务端匹配。
2. 在 `xray-caddy-server/caddy/Caddyfile` 中将示例域名改为自己的域名，并按需调整静态站点目录、首页和动态应用反代地址。
3. 确认 Caddy 的 XHTTP 路径匹配 Xray 配置中的路径。当前示例使用 `/video`，并将匹配请求转发到本机 `127.0.0.1:10000`。
4. 将 Astro 静态文件放入 `xray-caddy-server/caddy/srv/astro`。Compose 配置将该目录挂载为容器内的 `/srv`。

> 配置文件包含连接参数。部署前请替换示例域名和 UUID，并妥善保管自己的连接信息。

### 启动

先启动 Xray，再启动 Caddy：

```bash
cd xray-caddy-server/xray
docker compose up -d

cd ../caddy
docker compose up -d
```

查看服务状态或日志：

```bash
docker compose ps
docker compose logs -f
```

请在相应的服务目录中运行以上 Compose 命令。Caddy 使用 host 网络，Xray 的服务端入站仅监听本机 `127.0.0.1:10000`，无需将 10000 端口开放到公网。

## TUN 客户端

两个客户端目录都面向 Ubuntu 26.04 LXC，安装需要 root 权限、systemd 和可用的 `/dev/net/tun`。请先在 LXC 宿主配置中启用并映射 TUN 设备。

根据所需路由策略选择一个目录：

| 目录 | 路由策略 |
| --- | --- |
| `xray-tun-client-suit/` | 局域网和 Xray 服务端地址直连，其余 TCP/UDP 流量通过代理。 |
| `xray-tun-whitelist-client-suit/` | 在上述基础上，`geosite:cn` 和 `geoip:cn` 规则也直连；其余 TCP/UDP 流量通过代理。 |

将选定的目录复制到 LXC，在该目录编辑 `setup.conf`，填写 `VPS_ADDR`、`VPS_PORT`、`UUID`、`SNI` 和 `XHTTP_PATH`。默认 XHTTP 路径为 `/`；必须与服务端配置一致。然后在目录中运行：

```bash
sudo bash ./install_xray_tun.sh
```

安装脚本会安装 Xray、生成并验证运行配置、创建 systemd 服务并启动 Xray。安装生成的运行配置位于 `/usr/local/etc/xray/config.json`；项目中的 `setup.conf` 和模板需保留在原目录。

两个客户端目录均提供 `update_xray.sh`，可手动更新 Xray 核心：

```bash
sudo bash ./update_xray.sh
```

白名单客户端还提供 `update_geodata.sh`，并在安装时配置每周自动更新：

```bash
sudo bash ./update_geodata.sh
systemctl list-timers xray-geodata-update.timer
```

更新脚本会在替换前验证新版本或数据；白名单客户端的地理数据定时服务会直接调用项目目录中的脚本，安装后不要移动或删除该目录。

更多客户端参数和行为说明见各目录中的 README：

- [普通 TUN 客户端说明](xray-tun-client-suit/README.md)
- [白名单 TUN 客户端说明](xray-tun-whitelist-client-suit/README.md)
