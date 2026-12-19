# Xray-TUN 部署指南

## 安装

将项目文件夹放到 LXC 上并进入该目录，在项目内编辑 `setup.conf`，填写 VPS 地址、端口、UUID、SNI 和 XHTTP 路径。安装器和更新器默认从各自所在目录读取 `setup.conf` 和模板，不会将这些项目文件复制到 `/etc`。

在项目目录中运行安装脚本：

```bash
sudo bash ./install_xray_tun.sh
```

项目输入文件：

- 部署参数：`setup.conf`
- Xray 配置模板：`xray_tun_config.json.template`

安装器仍会将生成后的 Xray 配置写入 `/usr/local/etc/xray/config.json`，并在系统目录安装 systemd 服务及 sysctl 配置。

## 代理设置

- `ENABLE_INSTALL_PROXY=true` 使用代理下载。
- `ENABLE_INSTALL_PROXY=false` 不使用代理。

## Xray 更新

在 `setup.conf` 中设置 `ENABLE_UPDATE_PROXY`，选择更新时是否使用代理。可通过 `UPDATE_PROXY` 单独指定更新代理；留空时使用 `INSTALL_PROXY`。

```bash
sudo bash ./update_xray.sh
```

更新脚本会检查下载包，并用新版本测试现有配置后再替换二进制、重启服务。若更新后服务无法启动，会恢复旧版二进制并尝试重新启动。
