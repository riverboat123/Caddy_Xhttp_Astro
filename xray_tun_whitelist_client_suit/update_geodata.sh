#!/bin/bash
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SETUP_CONF="${SETUP_CONF:-$SCRIPT_DIR/setup.conf}"
XRAY_CONFIG="${XRAY_CONFIG:-/usr/local/etc/xray/config.json}"
XRAY_BIN="${XRAY_BIN:-/usr/local/bin/xray}"
ASSET_DIR="${XRAY_ASSET_DIR:-/usr/local/share/xray}"

error() {
    echo "错误: $*" >&2
    exit 1
}

if [[ "${EUID}" -ne 0 ]]; then
    error "请使用 sudo 或 root 用户运行此脚本。"
fi
if [[ ! -r "$SETUP_CONF" ]]; then
    error "找不到 $SETUP_CONF。"
fi
source "$SETUP_CONF"

if [[ ! -x "$XRAY_BIN" ]]; then
    error "找不到可执行的 Xray：$XRAY_BIN"
fi
if [[ ! -r "$XRAY_CONFIG" ]]; then
    error "找不到 Xray 配置：$XRAY_CONFIG"
fi
if ! command -v systemctl >/dev/null 2>&1 || ! systemctl cat xray.service >/dev/null 2>&1; then
    error "未找到 xray.service，无法更新地理数据并重启服务。"
fi
for command_name in curl unzip install cmp; do
    command -v "$command_name" >/dev/null 2>&1 || error "缺少命令：$command_name"
done

ENABLE_UPDATE_PROXY="${ENABLE_UPDATE_PROXY:-false}"
UPDATE_PROXY="${UPDATE_PROXY:-${INSTALL_PROXY:-}}"
DOWNLOAD_URL="${DOWNLOAD_URL:-https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip}"
CURL_ARGS=(--fail --location --retry 3 --connect-timeout 20)
case "${ENABLE_UPDATE_PROXY,,}" in
    true|yes|1)
        [[ -n "$UPDATE_PROXY" ]] || error "代理已启用，但 UPDATE_PROXY 和 INSTALL_PROXY 均为空。"
        CURL_ARGS+=(--proxy "$UPDATE_PROXY")
        ;;
    false|no|0)
        ;;
    *)
        error "ENABLE_UPDATE_PROXY 只接受 true/false、yes/no 或 1/0。"
        ;;
esac

TMP_DIR=$(mktemp -d)
trap 'rm -rf -- "$TMP_DIR"' EXIT
STAGE_DIR="$TMP_DIR/assets"
mkdir -p "$STAGE_DIR"

echo "正在下载 Xray 官方地理数据..."
curl "${CURL_ARGS[@]}" "$DOWNLOAD_URL" --output "$TMP_DIR/xray.zip"
unzip -oq "$TMP_DIR/xray.zip" geoip.dat geosite.dat -d "$STAGE_DIR"
if [[ ! -s "$STAGE_DIR/geoip.dat" || ! -s "$STAGE_DIR/geosite.dat" ]]; then
    error "官方发布包缺少有效的 geoip.dat 或 geosite.dat。"
fi

if ! XRAY_LOCATION_ASSET="$STAGE_DIR" "$XRAY_BIN" run -test -config "$XRAY_CONFIG"; then
    error "新地理数据未通过当前配置验证，保留现有文件。"
fi

if cmp -s "$STAGE_DIR/geoip.dat" "$ASSET_DIR/geoip.dat" &&
    cmp -s "$STAGE_DIR/geosite.dat" "$ASSET_DIR/geosite.dat"; then
    echo "Xray 官方地理数据已是最新版本。"
    exit 0
fi

cp -p "$ASSET_DIR/geoip.dat" "$TMP_DIR/geoip.dat.previous"
cp -p "$ASSET_DIR/geosite.dat" "$TMP_DIR/geosite.dat.previous"
install -m 0644 "$STAGE_DIR/geoip.dat" "$ASSET_DIR/geoip.dat"
install -m 0644 "$STAGE_DIR/geosite.dat" "$ASSET_DIR/geosite.dat"

if ! systemctl restart xray.service || ! systemctl is-active --quiet xray.service; then
    install -m 0644 "$TMP_DIR/geoip.dat.previous" "$ASSET_DIR/geoip.dat"
    install -m 0644 "$TMP_DIR/geosite.dat.previous" "$ASSET_DIR/geosite.dat"
    if ! systemctl restart xray.service || ! systemctl is-active --quiet xray.service; then
        error "更新失败；恢复旧地理数据后 Xray 仍未能启动，请检查 systemd 日志。"
    fi
    error "更新后 Xray 未能启动，已恢复旧地理数据。"
fi

echo "Xray 官方地理数据已更新，服务已重启。"
