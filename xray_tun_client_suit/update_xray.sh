#!/bin/bash
set -Eeuo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SETUP_CONF="${SETUP_CONF:-$SCRIPT_DIR/setup.conf}"
XRAY_CONFIG="${XRAY_CONFIG:-/usr/local/etc/xray/config.json}"
XRAY_BIN="${XRAY_BIN:-/usr/local/bin/xray}"

error() {
    echo "错误: $*" >&2
    exit 1
}

if [[ "${EUID}" -ne 0 ]]; then
    error "请使用 sudo 或 root 用户运行此脚本。"
fi

if [[ ! -r "$SETUP_CONF" ]]; then
    error "找不到 $SETUP_CONF。请先运行部署脚本并配置代理选项。"
fi

source "$SETUP_CONF"

if [[ ! -x "$XRAY_BIN" ]]; then
    error "找不到可执行的 Xray：$XRAY_BIN"
fi
if [[ ! -r "$XRAY_CONFIG" ]]; then
    error "找不到 Xray 配置：$XRAY_CONFIG"
fi
if ! command -v systemctl >/dev/null 2>&1 || ! systemctl cat xray.service >/dev/null 2>&1; then
    error "未找到 xray.service，无法安全更新并重启服务。"
fi

ENABLE_UPDATE_PROXY="${ENABLE_UPDATE_PROXY:-false}"
UPDATE_PROXY="${UPDATE_PROXY:-${INSTALL_PROXY:-}}"
DOWNLOAD_URL="${DOWNLOAD_URL:-https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip}"

case "${ENABLE_UPDATE_PROXY,,}" in
    true|yes|1)
        [[ -n "$UPDATE_PROXY" ]] || error "代理已启用，但 UPDATE_PROXY 和 INSTALL_PROXY 均为空。"
        export http_proxy="$UPDATE_PROXY"
        export https_proxy="$UPDATE_PROXY"
        export all_proxy="$UPDATE_PROXY"
        export HTTP_PROXY="$UPDATE_PROXY"
        export HTTPS_PROXY="$UPDATE_PROXY"
        export ALL_PROXY="$UPDATE_PROXY"
        echo "更新下载将通过代理：$UPDATE_PROXY"
        ;;
    false|no|0)
        unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
        echo "更新下载不使用代理。"
        ;;
    *)
        error "ENABLE_UPDATE_PROXY 只接受 true/false、yes/no 或 1/0。"
        ;;
esac

for command_name in curl unzip install; do
    command -v "$command_name" >/dev/null 2>&1 || error "缺少命令：$command_name"
done

TMP_DIR=$(mktemp -d)
cleanup() {
    rm -rf -- "$TMP_DIR"
}
trap cleanup EXIT

echo "正在下载 Xray 更新包..."
curl --fail --location --retry 3 --connect-timeout 20 "$DOWNLOAD_URL" --output "$TMP_DIR/xray.zip"
unzip -tq "$TMP_DIR/xray.zip" >/dev/null || error "下载文件不是有效 ZIP 包。"
unzip -oq "$TMP_DIR/xray.zip" xray -d "$TMP_DIR"
[[ -s "$TMP_DIR/xray" ]] || error "更新包中没有有效的 xray 二进制文件。"
chmod 0755 "$TMP_DIR/xray"

echo "待安装版本："
"$TMP_DIR/xray" version

echo "验证现有配置..."
"$TMP_DIR/xray" run -test -config "$XRAY_CONFIG" || error "新版本无法通过现有配置验证，未替换当前程序。"

cp -p "$XRAY_BIN" "$TMP_DIR/xray.previous"
NEW_BIN="${XRAY_BIN}.new.$$"
install -m 0755 "$TMP_DIR/xray" "$NEW_BIN"
mv -f -- "$NEW_BIN" "$XRAY_BIN"

if systemctl restart xray.service && systemctl is-active --quiet xray.service; then
    echo "Xray 更新完成："
    "$XRAY_BIN" version
    exit 0
fi

echo "更新后服务未能正常启动，正在恢复旧版本..." >&2
ROLLBACK_BIN="${XRAY_BIN}.rollback.$$"
install -m 0755 "$TMP_DIR/xray.previous" "$ROLLBACK_BIN"
mv -f -- "$ROLLBACK_BIN" "$XRAY_BIN"
if systemctl restart xray.service && systemctl is-active --quiet xray.service; then
    error "更新失败；已恢复旧版 Xray，服务已重新启动。请检查 systemd 日志。"
fi

error "更新失败且旧版恢复后服务仍未启动，请检查：journalctl -u xray.service -n 100 --no-pager"
