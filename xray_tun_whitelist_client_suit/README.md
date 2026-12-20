# Xray-TUN 部署指南

## 安装

将项目文件夹放到 LXC 上并进入该目录，在项目内编辑 `setup.conf`，填写 VPS 地址、端口、UUID、SNI 和 XHTTP 路径。安装器和两个更新脚本默认从各自所在目录读取 `setup.conf` 及配置模板，不会将这些项目文件复制到 `/etc`。

在项目目录中运行：

```bash
sudo bash ./install_xray_tun.sh
```

输入文件保留在项目目录：

- 部署参数：`setup.conf`
- Xray 配置模板：`xray_tun_config.json.template`

安装器仍会把运行所需的 Xray 配置写入 `/usr/local/etc/xray/config.json`，并在系统目录安装 systemd 服务和定时器。

## 代理与流量规则

- `ENABLE_INSTALL_PROXY=true` 使用代理下载；设为 `false` 则不使用代理。
- Xray 官方 `geosite:cn` 和 `geoip:cn` 规则走直连，局域网地址保持直连，其余 TCP/UDP 流量走代理。
- DNS 请求由 Xray 的 DNS outbound 处理：`geosite:cn` 域名优先使用阿里 DoH，其余域名优先使用 `setup.conf` 中 `CF_DNS` 指定的 Cloudflare DoH；回退服务器仍使用 DoH，不配置明文 DNS 回退。阿里 DoH 地址直连，Cloudflare DoH 地址按配置经代理访问。

## Xray 核心更新

在 `setup.conf` 中设置 `ENABLE_UPDATE_PROXY`，并可通过 `UPDATE_PROXY` 单独指定更新代理；留空时使用 `INSTALL_PROXY`。

```bash
sudo bash update_xray.sh
```

更新脚本会检查下载包，并用新版本验证现有配置后再替换二进制、重启服务。若更新后服务无法启动，会恢复旧版二进制并尝试重新启动。

## 地理数据更新

部署时会从 Xray 官方发布包安装 `geoip.dat` 和 `geosite.dat`，并启用每周 systemd 定时更新。只有数据变化且通过配置检查后才会替换数据并重启 Xray。

手动更新：

在项目目录中手动运行：

```bash
sudo bash ./update_geodata.sh
```

查看定时器：

```bash
systemctl list-timers xray-geodata-update.timer
```

## 项目目录位置

systemd 每周更新服务会直接调用项目目录中的 `update_geodata.sh`，因此安装后不要移动或删除该目录；如需更换目录位置，请重新运行 `install_xray_tun.sh` 更新服务路径。已有部署若配置仍在 `/etc/xray-tun`，请先将需要保留的 `setup.conf` 和模板手动放入项目目录。
