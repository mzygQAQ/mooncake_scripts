#!/bin/bash
# install-mooncake.sh — 一键安装 Mooncake（系统依赖 + pip 安装）
# 适用: Ubuntu / Debian / CentOS 7 / 龙蜥 (Anolis OS)
#
# 用法: sudo bash install-mooncake.sh [选项]
#
# 选项:
#   --variant=non-cuda    构建变体: cuda / non-cuda / cuda13 / npu（默认: non-cuda）
#   --version=latest      pip 版本号，如 0.3.11、0.4.0（默认: latest）
#   --local-wheel=PATH    从本地 .whl 文件安装（指定后忽略 --variant / --version）
#   --skip-deps           跳过系统依赖安装
#   --skip-pip            跳过 pip 安装（只装系统依赖）
#
# 示例:
#   sudo bash install-mooncake.sh --variant=cuda13
#   sudo bash install-mooncake.sh --variant=non-cuda --version=0.3.11
#   sudo bash install-mooncake.sh --local-wheel=./mooncake-transfer-engine-*.whl
#   sudo bash install-mooncake.sh --variant=npu --skip-deps

set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; YELLOW='\033[0;33m'; RED='\033[0;31m'; NC='\033[0m'
info()  { echo -e "${BLUE}==>${NC} $1"; }
ok()    { echo -e "${GREEN}✓${NC} $1"; }
warn()  { echo -e "${YELLOW}⚠${NC} $1"; }
err()   { echo -e "${RED}✗${NC} $1"; exit 1; }

# ============================================================
# 默认参数
# ============================================================
VARIANT="non-cuda"
PKG_VERSION="latest"
LOCAL_WHEEL=""
SKIP_DEPS=false
SKIP_PIP=false

# ============================================================
# 解析命令行参数
# ============================================================
while [ $# -gt 0 ]; do
    case "$1" in
        --variant=*)       VARIANT="${1#*=}" ;;
        --version=*)       PKG_VERSION="${1#*=}" ;;
        --local-wheel=*)   LOCAL_WHEEL="${1#*=}" ;;
        --skip-deps)       SKIP_DEPS=true ;;
        --skip-pip)        SKIP_PIP=true ;;
        -h|--help)
            sed -n '/^# 选项:/,/^$/p' "$0" | sed 's/^# //; s/^#$//'
            exit 0
            ;;
        *) err "未知参数: $1，使用 --help 查看帮助" ;;
    esac
    shift
done

# ============================================================
# 映射 variant → pip 包名
# ============================================================
case "$VARIANT" in
    cuda)       PACKAGE="mooncake-transfer-engine" ;;
    non-cuda)   PACKAGE="mooncake-transfer-engine-non-cuda" ;;
    cuda13)     PACKAGE="mooncake-transfer-engine-cuda13" ;;
    npu)        PACKAGE="mooncake-transfer-engine-npu" ;;
    *)          err "不支持的 variant: $VARIANT（可选: cuda / non-cuda / cuda13 / npu）" ;;
esac

# ============================================================
# 预览
# ============================================================
echo -e "${BLUE}========== Mooncake 安装配置 ==========${NC}"
if [ -n "$LOCAL_WHEEL" ]; then
    echo "  安装方式:    本地 wheel 文件"
    echo "  文件路径:    ${LOCAL_WHEEL}"
else
    echo "  构建变体:    ${VARIANT}"
    echo "  包名:        ${PACKAGE}"
    echo "  版本:        ${PKG_VERSION}"
fi
echo "  安装系统依赖: $([ "$SKIP_DEPS" = true ] && echo '跳过' || echo '是')"
echo "  安装 Python 包: $([ "$SKIP_PIP" = true ] && echo '跳过' || echo '是')"
echo -e "${BLUE}========================================${NC}"
echo ""

# ============================================================
# 权限检查
# ============================================================
[ $EUID -ne 0 ] && err "请用 root 执行"

# ============================================================
# 检测操作系统
# ============================================================
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS=$(echo "$ID" | tr '[:upper:]' '[:lower:]')
        OS_VERSION=$VERSION_ID
    elif [ -f /etc/redhat-release ]; then
        OS="centos"
    else
        err "无法检测操作系统"
    fi
    info "检测到操作系统: $OS ${OS_VERSION:-unknown}"
}
detect_os

# ============================================================
# 第一步：安装系统依赖（libibverbs + libcurl + libnuma）
# ============================================================
if [ "$SKIP_DEPS" = false ]; then
    info "安装系统依赖（libibverbs + libcurl + libnuma）..."
    case "$OS" in
        ubuntu|debian)
            apt-get update -qq
            apt-get install -y libibverbs1 libcurl4 libnuma1
            ;;
        centos|rhel|rocky|almalinux)
            if echo "${OS_VERSION:-0}" | grep -q "^7"; then
                info "启用 EPEL 仓库..."
                yum install -y epel-release || warn "EPEL 安装失败"
            fi
            yum install -y rdma-core libcurl numactl-libs
            ;;
        anolis|alinux|openeuler)
            yum install -y rdma-core libcurl numactl-libs
            ;;
        *) err "不支持的操作系统: $OS" ;;
    esac

    # 刷新 ldconfig 缓存，确保刚装的库能检测到
    ldconfig

    # 验证
    MISSING=0
    for lib in libibverbs.so.1 libcurl.so.4 libnuma.so.1; do
        if ldconfig -p | grep -q "$lib"; then
            ok "$lib 已安装"
        else
            warn "$lib 未找到"
            MISSING=$((MISSING + 1))
        fi
    done
    [ $MISSING -gt 0 ] && warn "部分系统依赖未安装，Mooncake 可能无法正常运行"
    echo ""
else
    info "跳过系统依赖安装"
fi

# ============================================================
# 第二步：pip 安装 Mooncake
# ============================================================
if [ "$SKIP_PIP" = false ]; then
    info "安装 Mooncake Python 包..."

    # 构造 pip install 命令
    PIP_CMD="pip3 install"

    if [ -n "$LOCAL_WHEEL" ]; then
        # 从本地 wheel 文件安装
        [ ! -f "$LOCAL_WHEEL" ] && err "本地 wheel 文件不存在: ${LOCAL_WHEEL}"
        PIP_CMD="$PIP_CMD $LOCAL_WHEEL"
        info "安装本地 wheel: ${LOCAL_WHEEL}"
    else
        # 从 PyPI 安装
        if [ "$PKG_VERSION" = "latest" ]; then
            PIP_CMD="$PIP_CMD --upgrade $PACKAGE"
        else
            PIP_CMD="$PIP_CMD --upgrade ${PACKAGE}==${PKG_VERSION}"
        fi
        if [ "$PKG_VERSION" = "latest" ]; then
            info "安装 PyPI 包: ${PACKAGE}（最新版）..."
        else
            info "安装 PyPI 包: ${PACKAGE}==${PKG_VERSION}..."
        fi
    fi

    # 执行安装
    $PIP_CMD
    ok "Mooncake 安装完成"

    # 验证命令行可用
    if command -v mooncake_master &>/dev/null; then
        ok "mooncake_master 命令可用"
    else
        warn "mooncake_master 未在 PATH 中，请检查 pip 安装是否成功"
    fi
    echo ""
else
    info "跳过 pip 安装"
fi

