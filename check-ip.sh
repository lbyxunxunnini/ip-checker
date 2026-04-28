#!/bin/bash
#
# check-ip — 检查当前外网 IP 类型（住宅/数据中心）及真实延迟
#
# 用法:
#   check-ip              运行检查
#   check-ip -h, --help   显示帮助
#   check-ip --install    全局安装到 /usr/local/bin
#
# 功能:
#   1. 显示当前公网 IP、地理位置、运营商、AS 信息
#   2. 多源交叉验证 IP 类型（住宅 IP / 数据中心）
#      - ip-api.com: hosting/proxy 字段
#      - ipinfo.io:  org ASN 关键词匹配
#      - ipapi.co:   org 关键词匹配
#   3. HTTP 延迟测试（DNS/TCP/TLS/TTFB），目标: Google + Cloudflare
#
# 依赖: curl, jq
# 安装: ./check-ip.sh --install
# 卸载: sudo rm /usr/local/bin/check-ip
#

set -euo pipefail

SCRIPT_VERSION="1.0.0"

# ── 颜色定义 ──────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'  # 重置

# ── 帮助信息 ──────────────────────────────────────────────
show_help() {
    cat <<'HELP'

  check-ip — 检查当前外网 IP 类型及真实延迟

  用法:
    check-ip              运行 IP 检查
    check-ip -h, --help   显示此帮助
    check-ip --install    全局安装到 /usr/local/bin
    check-ip --version    显示版本号

  功能:
    1. 显示公网 IP、地理位置、运营商、AS
    2. 多源交叉验证 IP 类型（住宅 / 数据中心）
    3. HTTP 延迟测试（DNS/TCP/TLS/TTFB）

  数据源:
    - ip-api.com   hosting/proxy 字段
    - ipinfo.io    org ASN 关键词
    - ipapi.co     org 关键词

  延迟目标:
    - Google    (8.8.8.8)
    - Cloudflare (1.1.1.1)

  依赖: curl, jq

HELP
    exit 0
}

# ── 全局安装 ──────────────────────────────────────────────
do_install() {
    local target="/usr/local/bin/check-ip"
    local src
    src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

    echo -e "${CYAN}正在安装 check-ip 到 ${target} ...${NC}"

    if [[ ! -d "/usr/local/bin" ]]; then
        echo -e "${YELLOW}创建 /usr/local/bin 目录...${NC}"
        mkdir -p /usr/local/bin 2>/dev/null || sudo mkdir -p /usr/local/bin
    fi

    cp "$src" "$target" 2>/dev/null || sudo cp "$src" "$target"
    chmod +x "$target" 2>/dev/null || sudo chmod +x "$target"

    echo -e "${GREEN}✓ 安装成功！${NC}"
    echo -e "  现在可以在任意位置运行: ${BOLD}check-ip${NC}"
    echo -e "  卸载命令: ${DIM}rm ${target}${NC}"
    exit 0
}

# ── 参数解析 ──────────────────────────────────────────────
case "${1:-}" in
    -h|--help)    show_help ;;
    --install)    do_install ;;
    --version)    echo "check-ip v${SCRIPT_VERSION}"; exit 0 ;;
esac

# ── 分隔线 ──────────────────────────────────────────────
divider() {
    echo -e "${DIM}══════════════════════════════════════════${NC}"
}

# ── 依赖检查 ──────────────────────────────────────────────
for cmd in curl jq; do
    if ! command -v "$cmd" &>/dev/null; then
        echo -e "${RED}错误: 需要安装 $cmd${NC}" >&2
        exit 1
    fi
done

# ── 超时设置（秒）──
TIMEOUT=5

# ══════════════════════════════════════════════════════════
#  第一部分：获取外网 IP
# ══════════════════════════════════════════════════════════

echo ""
echo -e "${BOLD}${CYAN}  🌐 IP 信息检查${NC}"
divider

# 用 ip-api 获取基础信息（同时拿到 IP 和地理信息）
IPAPI_JSON=$(curl -s --max-time "$TIMEOUT" "http://ip-api.com/json/?fields=status,message,query,country,regionName,city,isp,org,as,proxy,hosting" 2>/dev/null || echo "")

if [[ -z "$IPAPI_JSON" ]] || [[ "$(echo "$IPAPI_JSON" | jq -r '.status' 2>/dev/null)" != "success" ]]; then
    echo -e "${RED}  错误: 无法获取 IP 信息${NC}"
    exit 1
fi

MY_IP=$(echo "$IPAPI_JSON" | jq -r '.query')
COUNTRY=$(echo "$IPAPI_JSON" | jq -r '.country')
CITY=$(echo "$IPAPI_JSON" | jq -r '.city')
ISP=$(echo "$IPAPI_JSON" | jq -r '.isp')
ORG=$(echo "$IPAPI_JSON" | jq -r '.org')
AS_INFO=$(echo "$IPAPI_JSON" | jq -r '.as')
IPAPI_HOSTING=$(echo "$IPAPI_JSON" | jq -r '.hosting')
IPAPI_PROXY=$(echo "$IPAPI_JSON" | jq -r '.proxy')

echo -e "  公网 IP:     ${BOLD}${MY_IP}${NC}"
echo -e "  地点:        ${COUNTRY} ${CITY}"
echo -e "  运营商:      ${ISP}"
echo -e "  组织:        ${ORG}"
echo -e "  AS:          ${AS_INFO}"

# ══════════════════════════════════════════════════════════
#  第二部分：多源 IP 类型检测
# ══════════════════════════════════════════════════════════

echo ""
divider
echo -e "${BOLD}${CYAN}  🔍 IP 类型检测 (多源交叉验证)${NC}"
divider

# 结果存储
DC_VOTES=0
RESIDENTIAL_VOTES=0
SRC_IPAPI=""
SRC_IPINFO=""
SRC_IPAPI_CO=""

# --- 来源 1: ip-api.com ---
if [[ "$IPAPI_HOSTING" == "true" ]] || [[ "$IPAPI_PROXY" == "true" ]]; then
    SRC_IPAPI="数据中心"
    DC_VOTES=$((DC_VOTES + 1))
else
    SRC_IPAPI="住宅/ISP"
    RESIDENTIAL_VOTES=$((RESIDENTIAL_VOTES + 1))
fi
echo -e "  ip-api.com:      ${SRC_IPAPI}  (hosting=${IPAPI_HOSTING}, proxy=${IPAPI_PROXY})"

# --- 来源 2: ipinfo.io ---
IPINFO_JSON=$(curl -s --max-time "$TIMEOUT" "https://ipinfo.io/${MY_IP}/json" 2>/dev/null || echo "")
if [[ -n "$IPINFO_JSON" ]] && [[ "$(echo "$IPINFO_JSON" | jq -r '.error // empty' 2>/dev/null)" == "" ]]; then
    IPINFO_ORG=$(echo "$IPINFO_JSON" | jq -r '.org // "N/A"')
    # 常见数据中心 ASN 关键词
    if echo "$IPINFO_ORG" | grep -qiE 'amazon|google|microsoft|azure|cloud|digitalocean|ovh|hetzner|linode|vultr|alibaba|tencent|baidu|colo|datacenter|hosting|server|racknerd|hostpapa|contabo|ionos|namecheap|dreamhost|bluehost|hostgator|siteground|a2 hosting|inmotion|liquidweb|singlehop|leaseweb|psychz|choopa|vultr|packet|equinix|scaleway|upcloud|kamatera|a1|oracle|ibm'; then
        SRC_IPINFO="数据中心"
        DC_VOTES=$((DC_VOTES + 1))
    else
        SRC_IPINFO="住宅/ISP"
        RESIDENTIAL_VOTES=$((RESIDENTIAL_VOTES + 1))
    fi
    echo -e "  ipinfo.io:       ${SRC_IPINFO}  (org=${IPINFO_ORG})"
else
    SRC_IPINFO="获取失败"
    echo -e "  ipinfo.io:       ${DIM}获取失败${NC}"
fi

# --- 来源 3: ipapi.co ---
IPAPI_CO_JSON=$(curl -s --max-time "$TIMEOUT" "https://ipapi.co/${MY_IP}/json/" 2>/dev/null || echo "")
if [[ -n "$IPAPI_CO_JSON" ]] && [[ "$(echo "$IPAPI_CO_JSON" | jq -r '.error // empty' 2>/dev/null)" == "" ]]; then
    IPAPI_CO_ORG=$(echo "$IPAPI_CO_JSON" | jq -r '.org // "N/A"')
    if echo "$IPAPI_CO_ORG" | grep -qiE 'amazon|google|microsoft|azure|cloud|digitalocean|ovh|hetzner|linode|vultr|alibaba|tencent|baidu|colo|datacenter|hosting|server|racknerd|hostpapa|contabo|ionos|namecheap|dreamhost|bluehost|hostgator|siteground|a2 hosting|inmotion|liquidweb|singlehop|leaseweb|psychz|choopa|vultr|packet|equinix|scaleway|upcloud|kamatera|a1|oracle|ibm'; then
        SRC_IPAPI_CO="数据中心"
        DC_VOTES=$((DC_VOTES + 1))
    else
        SRC_IPAPI_CO="住宅/ISP"
        RESIDENTIAL_VOTES=$((RESIDENTIAL_VOTES + 1))
    fi
    echo -e "  ipapi.co:        ${SRC_IPAPI_CO}  (org=${IPAPI_CO_ORG})"
else
    SRC_IPAPI_CO="获取失败"
    echo -e "  ipapi.co:        ${DIM}获取失败${NC}"
fi

# --- 综合判断 ---
echo ""
if (( DC_VOTES > RESIDENTIAL_VOTES )); then
    IP_TYPE="数据中心"
    TYPE_COLOR="${YELLOW}"
    TYPE_ICON="🏢"
elif (( RESIDENTIAL_VOTES > DC_VOTES )); then
    IP_TYPE="住宅 IP"
    TYPE_COLOR="${GREEN}"
    TYPE_ICON="🏠"
else
    IP_TYPE="不确定"
    TYPE_COLOR="${YELLOW}"
    TYPE_ICON="❓"
fi

echo -e "  IP 类型:     ${TYPE_COLOR}${BOLD}${TYPE_ICON}  ${IP_TYPE}${NC}"
echo -e "  ${DIM}(投票: 数据中心=${DC_VOTES} vs 住宅=${RESIDENTIAL_VOTES})${NC}"

# ══════════════════════════════════════════════════════════
#  第三部分：HTTP 延迟测试
# ══════════════════════════════════════════════════════════

echo ""
divider
echo -e "${BOLD}${CYAN}  ⏱️  延迟测试${NC}"
divider

# curl -w 格式：DNS, TCP, TLS, TTFB, 总时间
CURL_FORMAT='{"dns":%{time_namelookup},"tcp":%{time_connect},"tls":%{time_appconnect},"ttfb":%{time_starttransfer},"total":%{time_total}}'

test_latency() {
    local name="$1"
    local url="$2"
    local port="$3"

    echo -e "  ${BOLD}${name}${NC}"

    # 跑 3 次取中位数
    local results=()
    for i in 1 2 3; do
        local result
        result=$(curl -s -o /dev/null -w "$CURL_FORMAT" --max-time 10 "$url" 2>/dev/null || echo '{"dns":0,"tcp":0,"tls":0,"ttfb":0,"total":0}')
        results+=("$result")
        sleep 0.3
    done

    # 取中位数（对 total 排序取中间值）
    local sorted_indices
    sorted_indices=$(for i in 0 1 2; do
        echo "$i $(echo "${results[$i]}" | jq -r '.total')"
    done | sort -k2 -n | awk '{print $1}')

    local mid_idx
    mid_idx=$(echo "$sorted_indices" | sed -n '2p')
    local best="${results[$mid_idx]}"

    local dns tcp tls ttfb total
    dns=$(echo "$best" | jq -r '.dns')
    tcp=$(echo "$best" | jq -r '.tcp')
    tls=$(echo "$best" | jq -r '.tls')
    ttfb=$(echo "$best" | jq -r '.ttfb')
    total=$(echo "$best" | jq -r '.total')

    # 转换为毫秒
    dns_ms=$(awk "BEGIN{printf \"%.0f\", $dns * 1000}")
    tcp_ms=$(awk "BEGIN{printf \"%.0f\", $tcp * 1000}")
    tls_ms=$(awk "BEGIN{printf \"%.0f\", $tls * 1000}")
    ttfb_ms=$(awk "BEGIN{printf \"%.0f\", $ttfb * 1000}")
    total_ms=$(awk "BEGIN{printf \"%.0f\", $total * 1000}")

    # 延迟等级着色
    color_latency() {
        local ms=$1
        if (( ms < 50 )); then
            echo -e "${GREEN}${ms}ms${NC}"
        elif (( ms < 150 )); then
            echo -e "${YELLOW}${ms}ms${NC}"
        else
            echo -e "${RED}${ms}ms${NC}"
        fi
    }

    echo -e "    DNS:  $(color_latency $dns_ms)  |  TCP: $(color_latency $tcp_ms)  |  TLS: $(color_latency $tls_ms)  |  TTFB: $(color_latency $ttfb_ms)  |  总计: ${BOLD}$(color_latency $total_ms)${NC}"
}

test_latency "Google (8.8.8.8)" "https://www.google.com/generate_204" "443"
test_latency "Cloudflare (1.1.1.1)" "https://1.1.1.1/cdn-cgi/trace" "443"

# ══════════════════════════════════════════════════════════
#  完成
# ══════════════════════════════════════════════════════════

echo ""
divider
echo -e "${DIM}  完成于 $(date '+%Y-%m-%d %H:%M:%S')${NC}"
echo ""
