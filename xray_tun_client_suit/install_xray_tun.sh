#!/bin/bash
set -Eeuo pipefail

export LC_ALL=C.UTF-8
export LANG=C.UTF-8

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
CONFIG_DIR="$SCRIPT_DIR"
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

create_local_configs() {
    mkdir -p "$CONFIG_DIR"
    if [[ ! -f "$SETUP_CONF" ]]; then
        cat <<'CONF' >"$SETUP_CONF"
# Xray 安装与节点设置
# 修改此文件后重新运行脚本即可，无需再修改脚本。

# 安装阶段代理
ENABLE_INSTALL_PROXY=true
INSTALL_PROXY="http://192.168.31.3:10808"
DOWNLOAD_URL="https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip"

# Xray 更新阶段代理（update_xray.sh 使用）
ENABLE_UPDATE_PROXY=true
UPDATE_PROXY="http://192.168.31.3:10808"

# VPS 节点
VPS_ADDR=""
VPS_PORT=443
UUID=""
SNI=""
XHTTP_PATH="/"

# TUN 与内核
TUN_NAME="xray0"
TUN_MTU=1500
TUN_GATEWAY="10.0.0.1/30"
TUN_DNS="1.1.1.1,9.9.9.9"
TUN_AUTO_ROUTES="0.0.0.0/1,128.0.0.0/1"
IP_FORWARD=true
DISABLE_IPV6=true

# 日志与 DNS
LOG_LEVEL="warning"
CF_DNS="1.1.1.1"
QUAD9_DNS="9.9.9.9"
GOOGLE_DNS="8.8.8.8"
CONF
        chmod 0600 "$SETUP_CONF"
    fi

    if [[ ! -f "$XRAY_CONFIG_TEMPLATE" ]]; then
        cat <<'JSON_TEMPLATE' >"$XRAY_CONFIG_TEMPLATE"
{
  "log": {
    "loglevel": "{{LOG_LEVEL}}"
  },
  "dns": {
    "servers": {{DNS_SERVERS}},
    "queryStrategy": "UseIPv4"
  },
  "inbounds": [
    {
      "tag": "tun-in",
      "protocol": "tun",
      "settings": {
        "name": "{{TUN_NAME}}",
        "MTU": {{TUN_MTU}},
        "gateway": {{TUN_GATEWAY_JSON}},
        "dns": {{TUN_DNS_JSON}},
        "autoSystemRoutingTable": {{TUN_AUTO_ROUTES_JSON}}
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    }
  ],
  "outbounds": [
    {
      "tag": "proxy",
      "protocol": "vless",
      "settings": {
        "vnext": [
          {
            "address": "{{VPS_ADDR_JSON}}",
            "port": {{VPS_PORT}},
            "users": [
              {
                "id": "{{UUID_JSON}}",
                "encryption": "none"
              }
            ]
          }
        ]
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "tls",
        "tlsSettings": {
          "serverName": "{{SNI_JSON}}"
        },
        "xhttpSettings": {
          "path": "{{XHTTP_PATH_JSON}}",
          "mode": "auto"
        }
      }
    },
    {
      "tag": "direct",
      "protocol": "freedom"
    },
    {
      "tag": "block",
      "protocol": "blackhole"
    }
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "type": "field",
        "port": 853,
        "outboundTag": "block"
      },
      {{VPS_DIRECT_RULE}}
      {
        "type": "field",
        "ip": [
          "10.0.0.0/8",
          "172.16.0.0/12",
          "192.168.0.0/16",
          "127.0.0.0/8",
          "224.0.0.0/4"
        ],
        "outboundTag": "direct"
      },
      {
        "type": "field",
        "network": "tcp,udp",
        "outboundTag": "proxy"
      }
    ]
  }
}
JSON_TEMPLATE
        chmod 0644 "$XRAY_CONFIG_TEMPLATE"
    fi
}

require_root

if [[ ! -f "$SETUP_CONF" || ! -f "$XRAY_CONFIG_TEMPLATE" ]]; then
    create_local_configs
    echo "错误: 已在项目目录 $CONFIG_DIR 创建缺失的配置文件。" >&2
    echo "请填写 $SETUP_CONF 和按需修改 $XRAY_CONFIG_TEMPLATE，然后重新运行此脚本。" >&2
    exit 2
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

echo ">>> 正在下载 Xray-core..."
apt-get update -qq
apt-get install -y -qq curl unzip ca-certificates iproute2 >/dev/null
require_command curl
require_command unzip

mkdir -p /usr/local/etc/xray /usr/local/share/xray /var/log/xray
curl --fail --location --retry 3 --connect-timeout 20 "${DOWNLOAD_URL}" --output /tmp/xray.zip
unzip -oq /tmp/xray.zip xray -d /usr/local/bin/
chmod 0755 /usr/local/bin/xray
rm -f /tmp/xray.zip
require_command /usr/local/bin/xray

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
QUAD9_DNS="${QUAD9_DNS:-9.9.9.9}"
GOOGLE_DNS="${GOOGLE_DNS:-8.8.8.8}"
DOH_CF="https://${CF_HOST}/dns-query"

if is_valid_ipv4 "$VPS_ADDR"; then
    DNS_SERVERS="[
      \"$DOH_CF\",
      \"$GOOGLE_DNS\"
    ]"
    VPS_DIRECT_RULE="{
        \"type\": \"field\",
        \"ip\": [\"$VPS_ADDR_JSON\"],
        \"outboundTag\": \"direct\"
      },"
else
    VPS_DOMAIN_JSON=$(json_escape "full:$VPS_ADDR")
    DNS_SERVERS="[
      \"$DOH_CF\",
      {
        \"address\": \"$QUAD9_DNS\",
        \"domains\": [\"$VPS_DOMAIN_JSON\"]
      }
    ]"
    VPS_DIRECT_RULE="{
        \"type\": \"field\",
        \"domain\": [\"$VPS_DOMAIN_JSON\"],
        \"outboundTag\": \"direct\"
      },"
fi

CONFIG_TEMPLATE=$(cat "$XRAY_CONFIG_TEMPLATE")
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{LOG_LEVEL\}\}/${LOG_LEVEL:-warning}}
CONFIG_TEMPLATE=${CONFIG_TEMPLATE//\{\{DNS_SERVERS\}\}/$DNS_SERVERS}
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

systemctl enable --now xray
if ! systemctl is-active --quiet xray; then
    echo "错误: Xray 服务启动失败。" >&2
    systemctl status xray --no-pager || true
    exit 1
fi

echo "=================================================="
echo "部署完成！Xray 状态如下："
systemctl is-active xray
echo "当前内存占用情况："
free -m
echo "=================================================="
