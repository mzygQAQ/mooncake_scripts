#!/bin/bash
# install-mooncake-service.sh — 将 mooncake_master 安装为 systemd 服务，开机自启
# 支持一台机器跑多个实例（服务名、日志、配置均按 cluster_id 隔离）
#
# 用法: sudo bash install-mooncake-service.sh [选项]
#
# 选项:
#   --cluster-id=NAME       集群名称（必填，用于区分多实例）
#   --rpc-port=PORT         RPC 端口（默认: 50051）
#   --enable-ha=1|0         启用 HA 模式（默认: 0）
#   --etcd-endpoints=URL    etcd 地址，如 http://10.0.0.1:2379,http://10.0.0.2:2379
#   --enable-metrics=1|0    启用指标上报（默认: 1）
#   --metrics-port=PORT     指标端口（默认: 9003）
#
# 示例:
#   sudo bash install-mooncake-service.sh --cluster-id=cluster-a --rpc-port=50051
#   sudo bash install-mooncake-service.sh --cluster-id=cluster-b --rpc-port=50052 --enable-ha=1 --etcd-endpoints=http://127.0.0.1:2379

set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[0;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${BLUE}==>${NC} $1"; }
ok()    { echo -e "${GREEN}✓${NC} $1"; }
warn()  { echo -e "${YELLOW}⚠${NC} $1"; }
err()   { echo -e "${RED}✗${NC} $1"; exit 1; }

[ $EUID -ne 0 ] && err "请用 root 执行"

# ============================================================
# 默认参数
# ============================================================
CLUSTER_ID=""
RPC_PORT=50051
ENABLE_HA=0
ETCD_ENDPOINTS=""
ENABLE_METRICS=1
METRICS_PORT=9003

# ============================================================
# 解析命令行参数
# ============================================================
while [ $# -gt 0 ]; do
    case "$1" in
        --cluster-id=*)      CLUSTER_ID="${1#*=}" ;;
        --rpc-port=*)        RPC_PORT="${1#*=}" ;;
        --enable-ha=*)       ENABLE_HA="${1#*=}" ;;
        --etcd-endpoints=*)  ETCD_ENDPOINTS="${1#*=}" ;;
        --enable-metrics=*)  ENABLE_METRICS="${1#*=}" ;;
        --metrics-port=*)    METRICS_PORT="${1#*=}" ;;
        -h|--help)
            sed -n '/^# 选项:/,/^$/p' "$0" | sed 's/^# //; s/^#$//'
            exit 0
            ;;
        *) err "未知参数: $1，使用 --help 查看帮助" ;;
    esac
    shift
done

[ -z "$CLUSTER_ID" ] && err "必须指定 --cluster-id=NAME"

BIN=$(command -v mooncake_master 2>/dev/null) || \
    BIN=$(find /usr/local/lib -name mooncake_master -type f 2>/dev/null | head -1) || \
    err "未找到 mooncake_master，请先 pip install"

# ============================================================
# 多实例隔离：服务名、配置、日志均按 cluster_id 区分
# ============================================================
SERVICE_NAME="mooncake-master-${CLUSTER_ID}"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
FLAG_FILE="/etc/mooncake/${CLUSTER_ID}/mooncake_master.flags"
LOG_DIR="/var/log/mooncake/${CLUSTER_ID}"

echo -e "${BLUE}========== 配置预览 ==========${NC}"
echo "  服务名:           ${SERVICE_NAME}"
echo "  cluster_id:       ${CLUSTER_ID}"
echo "  rpc_port:         ${RPC_PORT}"
echo "  enable_ha:        ${ENABLE_HA}"
echo "  etcd_endpoints:   ${ETCD_ENDPOINTS:-（未设置）}"
echo "  enable_metrics:   ${ENABLE_METRICS}"
echo "  metrics_port:     ${METRICS_PORT}"
echo "  flags 文件:        ${FLAG_FILE}"
echo "  日志目录:          ${LOG_DIR}"
echo -e "${BLUE}===============================${NC}"
echo ""

# ============================================================
# 1. 创建日志目录
# ============================================================
info "创建日志目录 ${LOG_DIR}..."
mkdir -p "$LOG_DIR"
chmod 755 "$LOG_DIR"

# ============================================================
# 2. 创建 flags 配置文件
# ============================================================
info "创建 flags 配置 ${FLAG_FILE}..."
mkdir -p "/etc/mooncake/${CLUSTER_ID}"

# 生成 HA / etcd 配置行
HA_LINES=""
if [ "$ENABLE_HA" = "1" ]; then
    if [ -n "$ETCD_ENDPOINTS" ]; then
        HA_LINES="--enable_ha=1
--etcd_endpoints=${ETCD_ENDPOINTS}"
    else
        warn "enable_ha=1 但未设置 --etcd-endpoints，HA 将无法正常工作"
        HA_LINES="--enable_ha=1
# --etcd_endpoints=（未设置，请手动添加）"
    fi
else
    HA_LINES="# --enable_ha=0
# --etcd_endpoints="
fi

cat > "$FLAG_FILE" << EOF
# mooncake_master 启动参数
# 每行一个 flag，格式: --flag_name=value
# 实例: ${CLUSTER_ID}

# === 基础配置 ===
--rpc_port=${RPC_PORT}
--rpc_address=0.0.0.0
--rpc_thread_num=4
--cluster_id=${CLUSTER_ID}
--log_dir=${LOG_DIR}
--max_log_size=200

# === 高可用 / etcd ===
${HA_LINES}

# === 指标上报 ===
--enable_metric_reporting=${ENABLE_METRICS}
--metrics_port=${METRICS_PORT}

# === HTTP metadata server（可选）===
# --enable_http_metadata_server=1
# --http_metadata_server_port=8080
EOF
ok "已创建 ${FLAG_FILE}"

# ============================================================
# 3. 创建 systemd service
# ============================================================
info "创建 systemd service ${SERVICE_FILE}..."

cat > "$SERVICE_FILE" << EOF
[Unit]
Description=Mooncake Master Service (cluster=${CLUSTER_ID}, port=${RPC_PORT})
Documentation=https://github.com/kvcache-ai/Mooncake
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
ExecStart=${BIN} --flagfile=${FLAG_FILE}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=5
StandardOutput=append:${LOG_DIR}/stdout.log
StandardError=append:${LOG_DIR}/stderr.log

# 安全与资源限制
NoNewPrivileges=true
LimitNOFILE=1048576
LimitMEMLOCK=infinity

[Install]
WantedBy=multi-user.target
EOF
ok "已创建 ${SERVICE_FILE}"

# ============================================================
# 4. 配置 logrotate（日志轮转）
# ============================================================
info "配置 logrotate..."
cat > "/etc/logrotate.d/mooncake-${CLUSTER_ID}" << EOF
${LOG_DIR}/*.log
${LOG_DIR}/*.log.*
{
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
EOF
ok "已配置 logrotate（每天轮转，保留 14 天）"

# ============================================================
# 5. 启用并启动服务
# ============================================================
info "重新加载 systemd 并启用服务..."
systemctl daemon-reload
systemctl enable "${SERVICE_NAME}"
systemctl restart "${SERVICE_NAME}"

sleep 1
if systemctl is-active --quiet "${SERVICE_NAME}"; then
    ok "${SERVICE_NAME} 已启动并设为开机自启"
else
    warn "服务启动失败，查看日志:"
    echo "  journalctl -u ${SERVICE_NAME} --no-pager -n 50"
fi

echo ""
echo -e "${BLUE}========== 服务: ${SERVICE_NAME} ==========${NC}"
echo "  sudo systemctl status  ${SERVICE_NAME}    # 状态"
echo "  sudo systemctl restart ${SERVICE_NAME}    # 重启"
echo "  sudo journalctl -u     ${SERVICE_NAME} -f # 实时日志"
echo ""
echo -e "${YELLOW}  修改参数: sudo vim ${FLAG_FILE}${NC}"
echo -e "${YELLOW}  重载参数: sudo systemctl restart ${SERVICE_NAME}${NC}"
echo -e "${BLUE}========================================${NC}"
