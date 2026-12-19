# Caddy + Xray 服务端

本目录包含通过 Caddy 提供 HTTPS 的静态站点，以及将 XHTTP 流量转发给本机 Xray 的服务端配置。

## 目录结构

```text
xray-caddy-server/
├── caddy/
│   ├── Caddyfile
│   └── docker-compose.yml
└── xray/
    ├── config.json
    └── docker-compose.yml
```

## 部署前准备

- Linux 服务器已安装 Docker 和 Docker Compose 插件。
- 将需要使用的域名解析到服务器，并允许公网访问 TCP 80 和 443 端口，供 Caddy 申请和续期 HTTPS 证书。
- 如使用静态站点，将文件放在 `caddy/srv/astro`；当前配置的首页文件为 `index-demo.html`。
- 如使用 `www` 域名的动态应用反代，应用应监听服务器本机的 `127.0.0.1:5244`。

## 配置

### Xray

编辑 `xray/config.json`：

- 将 VLESS 用户的 `clients[].id` 替换为自己的 UUID。
- 记下 XHTTP 路径（当前为 `/video`），客户端必须使用相同路径。
- 服务端入站监听 `127.0.0.1:10000`，通过 Caddy 访问，不需要将 10000 端口开放到公网。

### Caddy

编辑 `caddy/Caddyfile`：

- 将示例域名 `blog.arch-share.de`、`arch-share.de` 和 `www.arch-share.de` 替换为自己的域名。
- XHTTP matcher 当前匹配 `/video*`，并通过 h2c 转发到 `127.0.0.1:10000`；请确保匹配路径与 Xray 的 XHTTP 路径对应。
- 按需调整静态站点根目录和首页，或修改 `www` 的反代地址（当前为 `127.0.0.1:5244`）。

Caddy 使用 host 网络，配置文件将 `caddy/srv` 挂载到容器内的 `/srv`，证书数据保存在 `caddy/data`。

## 启动

在 `xray-caddy-server` 目录下运行：

```bash
docker compose -f xray/docker-compose.yml up -d
docker compose -f caddy/docker-compose.yml up -d
```

查看状态和日志：

```bash
docker compose -f xray/docker-compose.yml ps
docker compose -f xray/docker-compose.yml logs -f
docker compose -f caddy/docker-compose.yml ps
docker compose -f caddy/docker-compose.yml logs -f
```

启动后检查域名 HTTPS 页面、静态文件和 XHTTP 连接是否可用。客户端使用的服务器地址、端口、UUID、SNI 与 XHTTP 路径应与本目录的服务端配置一致。
