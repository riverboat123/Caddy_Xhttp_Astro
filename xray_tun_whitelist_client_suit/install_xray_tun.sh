#!/bin/bash
set -Eeuo pipefail

export LC_ALL=C.UTF-8
export LANG=C.UTF-8

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
SETUP_CONF="${SETUP_CONF:-$SCRIPT_DIR/setup.conf}"
XRAY_CONFIG_TEMPLATE="${XRAY_CONFIG_TEMPLATE:-$SCRIPT_DIR/xray_tun_config.json.template}"
XRAY_CONFIG="/usr/local/etc/xray/config.json"

echo "=================================================="
echo "  Ubuntu 26.04 LXC + Xray-core (XHTTP TUN) 一键部署"
echo "=================================================="

require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        echo "错误: 请使用 sudo 或 root 用户运行此脚本。" >&2
        exit 1
    fi
}

require_command() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "错误: 缺少命令 $1。" >&2
        exit 1
    fi
}

json_escape() {
    local value="$1"
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//$'\b'/\\b}
    value=${value//$'\f'/\\f}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    value=${value//$'\t'/\\t}
    printf '%s' "$value"
}

is_valid_ipv4() {
    local address="$1"
    local -a parts

    [[ "$address" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS='.' read -r -a parts <<<"$address"
    for part in "${parts[@]}"; do
        ((10#$part <= 255)) || return 1
    done
    return 0
}

require_root

if [[ ! -f "$SETUP_CONF" || ! -f "$XRAY_CONFIG_TEMPLATE" ]]; then
    echo "错误: 请确保 setup.conf 和 xray_tun_config.json.template 与安装脚本位于同一目录。" >&2
    echo "缺少的文件: $SETUP_CONF 或 $XRAY_CONFIG_TEMPLATE" >&2
    exit 1
fi

source "$SETUP_CONF"

if [[ "${ENABLE_INSTALL_PROXY,,}" == "true" ]]; then
    export http_proxy="${INSTALL_PROXY}"
    export https_proxy="${INSTALL_PROXY}"
    export all_proxy="${INSTALL_PROXY}"
else
    unset http_proxy https_proxy all_proxy
fi

if [[ ! -c /dev/net/tun ]]; then
    echo "错误: 未检测到 /dev/net/tun。请先在 LXC 配置中添加 /dev/net/tun。" >&2
    exit 1
fi

if [[ -z "${VPS_ADDR:-}" ]]; then
    echo "错误: 请在 $SETUP_CONF 中填写 VPS_ADDR。" >&2
    exit 1
fi
if [[ ! "${VPS_PORT:-}" =~ ^[0-9]+$ ]] || ((10#$VPS_PORT < 1 || 10#$VPS_PORT > 65535)); then
    echo "错误: VPS_PORT 必须是 1 到 65535 之间的数字。" >&2
    exit 1
fi
VPS_PORT=$((10#$VPS_PORT))

if [[ -z "${UUID:-}" || ! "$UUID" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]; then
    echo "错误: 请在 $SETUP_CONF 中填写有效的 UUID。" >&2
    exit 1
fi
if [[ ! -r "$SCRIPT_DIR/update_geodata.sh" ]]; then
    echo "错误: 找不到随项目提供的 update_geodata.sh。" >&2
    exit 1
fi

SNI="${SNI:-$VPS_ADDR}"
XHTTP_PATH="${XHTTP_PATH:-/}"
if [[ "$VPS_ADDR" =~ [[:space:]] || "$SNI" =~ [[:space:]] || "$SNI" == *','* ]]; then
    echo "错误: VPS_ADDR 或 SNI 包含非法字符。" >&2
    exit 1
fi
if [[ "$XHTTP_PATH" != /* ]]; then
    echo "错误: XHTTP_PATH 必须以 / 开头。" >&2
    exit 1
fi

VPS_ADDR_JSON=$(json_escape "$VPS_ADDR")
UUID_JSON=$(json_escape "$UUID")
SNI_JSON=$(json_escape "$SNI")
XHTTP_PATH_JSON=$(json_escape "$XHTTP_PATH")

IFS=',' read -r -a TUN_GATEWAY_ITEMS <<<"${TUN_GATEWAY:-}"
IFS=',' read -r -a TUN_DNS_ITEMS <<<"${TUN_DNS:-}"
IFS=',' read -r -a TUN_ROUTE_ITEMS <<<"${TUN_AUTO_ROUTES:-}"

to_json_array() {
    local -n items=$1
    local output="["
    local item
    for item in "${items[@]}"; do
        item=$(json_escape "${item//[[:space:]]/}")
        output+="\"$item\","
    done
    output="${output%,}]"
    printf '%s' "$output"
}

TUN_GATEWAY_JSON=$(to_json_array TUN_GATEWAY_ITEMS)
TUN_DNS_JSON=$(to_json_array TUN_DNS_ITEMS)
TUN_AUTO_ROUTES_JSON=$(to_json_array TUN_ROUTE_ITEMS)

echo ">>> 正在优化内核网络参数..."
mkdir -p /etc/sysctl.d
IP_FORWARD_VALUE=$([[ "${IP_FORWARD,,}" == "true" ]] && echo 1 || echo 0)
DISABLE_IPV6_VALUE=$([[ "${DISABLE_IPV6,,}" == "true" ]] && echo 1 || echo 0)
cat <<SYSCTL >/etc/sysctl.d/99-xray-tun.conf
net.ipv4.ip_forward = $IP_FORWARD_VALUE
net.ipv6.conf.all.disable_ipv6 = $DISABLE_IPV6_VALUE
net.ipv6.conf.default.disable_ipv6 = $DISABLE_IPV6_VALUE
SYSCTL
sysctl -p /etc/sysctl.d/99-xray-tun.conf >/dev/null 2>&1 || true

echo ">>> 正在准备安装依赖..."
apt-get update -qq
apt-get install -y -qq curl unzip ca-certificates iproute2 >/dev/null
require_command curl
require_command unzip

if [[ -x /usr/local/bin/xray ]]; then
    echo ">>> 检测到 Xray 已安装，跳过下载和安装。"
else
    echo ">>> 正在下载 Xray-core..."
    mkdir -p /usr/local/bin /usr/local/share/xray
    curl --fail --location --retry 3 --connect-timeout 20 "${DOWNLOAD_URL}" --output /tmp/xray.zip
    unzip -oq /tmp/xray.zip xray -d /usr/local/bin/
    unzip -oq /tmp/xray.zip geoip.dat geosite.dat -d /usr/local/share/xray/
    chmod 0755 /usr/local/bin/xray
    rm -f /tmp/xray.zip
fi
mkdir -p /usr/local/etc/xray /usr/local/share/xray /var/log/xray
require_command /usr/local/bin/xray
if [[ ! -s /usr/local/share/xray/geoip.dat || ! -s /usr/local/share/xray/geosite.dat ]]; then
    echo "错误: Xray 官方发布包缺少有效的 geoip.dat 或 geosite.dat。" >&2
    exit 1
fi

cat <<'SERVICE' >/etc/systemd/system/xray.service
[Unit]
Description=Xray Service
Documentation=https://github.com/XTLS/Xray-core
After=network.target nss-lookup.target

[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json
Restart=on-failure
RestartPreventExitStatus=23
RestartSec=3
LimitNPROC=10000
LimitNOFILE=1000000

[Install]
WantedBy=multi-user.target
SERVICE
systemctl daemon-reload

CF_HOST="${CF_DNS:-1.1.1.1}"
if ! is_valid_ipv4 "$CF_HOST"; then
    echo "错误: CF_DNS 必须是有效的 IPv4 地址。" >&2
    exit 1
fi
if is_valid_ipv4 "$VPS_ADDR"; then
    VPS_DIRECT_RULE="{
        \"type\": \"field\",
        \"ip\": [\"$VPS_ADDR_JSON\"],
        \"outboundTag\": \"direct\"
      },"
else
    VPS_DOMAIN_JSON=$(json_escape "full:$VPS_ADDR")
    VPS_DIRECT_RULE="{
        \"type\": \"field\",
        \"domain\": [\"$VPS_DOMAIN_JSON\"],
        \"outboundTag\": \"direct\"
      },"
fi

CONFIG_TEMPLATE=$(cat "$XRAY_CONFIG_TEMPLATE")
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{LOG_LEVEL\}\}/${LOG_LEVEL:-warning}}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{CF_DNS\}\}/$CF_HOST}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{TUN_NAME\}\}/${TUN_NAME:-xray0}}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{TUN_MTU\}\}/${TUN_MTU:-1500}}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{TUN_GATEWAY_JSON\}\}/$TUN_GATEWAY_JSON}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{TUN_DNS_JSON\}\}/$TUN_DNS_JSON}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{TUN_AUTO_ROUTES_JSON\}\}/$TUN_AUTO_ROUTES_JSON}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{VPS_ADDR_JSON\}\}/$VPS_ADDR_JSON}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{VPS_PORT\}\}/$VPS_PORT}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{UUID_JSON\}\}/$UUID_JSON}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{SNI_JSON\}\}/$SNI_JSON}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{XHTTP_PATH_JSON\}\}/$XHTTP_PATH_JSON}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{VPS_DIRECT_RULE\}\}/$VPS_DIRECT_RULE}

echo ">>> 正在生成 $XRAY_CONFIG ..."
printf '%s\n' "$CONFIG_TEMPLATE" >"$XRAY_CONFIG"
chmod 0600 "$XRAY_CONFIG"

echo ">>> 正在验证配置并启动 Xray 服务..."
if ! /usr/local/bin/xray run -test -config "$XRAY_CONFIG"; then
    echo "错误: Xray 配置验证失败，服务未启动。" >&2
    exit 1
fi

systemd_quote() {
    local value="$1"
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//%/%%}
    printf '"%s"' "$value"
}

GEODATA_SCRIPT=$(systemd_quote "$SCRIPT_DIR/update_geodata.sh")
GEODATA_CONFIG=$(systemd_quote "SETUP_CONF=$SETUP_CONF")
cat <<GEODATA_SERVICE >/etc/systemd/system/xray-geodata-update.service
[Unit]
Description=Update Xray official geodata
After=network-online.target xray.service
Wants=network-online.target

[Service]
Type=oneshot
Environment=$GEODATA_CONFIG
ExecStart=/bin/bash $GEODATA_SCRIPT
GEODATA_SERVICE

cat <<'GEODATA_TIMER' >/etc/systemd/system/xray-geodata-update.timer
[Unit]
Description=Weekly update of Xray official geodata

[Timer]
OnCalendar=weekly
Persistent=true
RandomizedDelaySec=1h

[Install]
WantedBy=timers.target
GEODATA_TIMER

systemctl daemon-reload
systemctl enable --now xray
if ! systemctl is-active --quiet xray; then
    echo "错误: Xray 服务启动失败。" >&2
    systemctl status xray --no-pager || true
    exit 1
fi
systemctl enable --now xray-geodata-update.timer

echo "=================================================="
echo "部署完成！Xray 状态如下："
systemctl is-active xray
echo "当前内存占用情况："
free -m
echo "=================================================="
