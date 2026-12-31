#!/usr/bin/env bash
# =============================================================
#  OpenClaw 自动检测与升级脚本（WSL2 Ubuntu / Linux）
#  适用场景：从旧版本（如 v2026.4.12）自动升级到最新版本
#  自动处理：
#    1. 备份现有配置 ~/.openclaw/openclaw.json
#    2. 自动检测/升级 Node.js（通过 nvm 切换并设为默认）
#    3. 在新 Node 环境下重新安装目标版本 OpenClaw（解决切换 Node 后命令丢失）
#    4. 停止旧网关并将网关服务重新绑定到当前 Node / OpenClaw 运行时
#    5. 在网关离线且 CLI/服务版本一致后执行迁移与配置修复（doctor --fix / config validate）
#    6. 启动网关并检查服务状态
#
#  用法：
#    bash upgrade.sh              # 升级到 npm latest 最新版本
#    bash upgrade.sh 2026.12.16   # 升级到指定版本
# =============================================================

if [ -z "${BASH_VERSION:-}" ]; then
    printf '%s\n' '请使用 bash 运行本脚本：bash upgrade.sh' >&2
    exit 1
fi

set -euo pipefail
umask 077

# 颜色定义
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

info()    { echo -e "${BLUE}[INFO]${RESET}  $*"; }
success() { echo -e "${GREEN}[✅ OK]${RESET}  $*"; }
warn()    { echo -e "${YELLOW}[⚠️  WARN]${RESET} $*"; }
error()   { echo -e "${RED}[❌ ERR]${RESET}  $*" >&2; exit 1; }
step()    { echo -e "\n${BOLD}${CYAN}━━━ $1 ━━━${RESET}"; }

# 目标版本（可通过第一个参数指定，默认 latest）
REQUESTED_VERSION="${1:-latest}"
NODE_INSTALL_MAJOR="24"
NODE_MIN_24="24.16.0"
NODE_MIN_26="26.1.0"
NODE_SECURE_24="24.24.0"
NODE_SECURE_26="26.15.1"

OPENCLAW_DIR="$HOME/.openclaw"
CONFIG_FILE="$OPENCLAW_DIR/openclaw.json"
BACKUP_FILE=""
NODE_CHANGED=false
OLD_NODE="未安装"
OLD_OPENCLAW="未安装"
CURRENT_NPM=""

# 比较 x.y.z 版本：version_ge A B 表示 A >= B
version_ge() {
    local lhs="${1%%[-+]*}"
    local rhs="${2%%[-+]*}"
    local IFS=.
    local -a a b
    read -r -a a <<< "$lhs"
    read -r -a b <<< "$rhs"
    local i x y
    for i in 0 1 2; do
        x="${a[$i]:-0}"
        y="${b[$i]:-0}"
        [[ "$x" =~ ^[0-9]+$ && "$y" =~ ^[0-9]+$ ]] || return 1
        if (( 10#$x > 10#$y )); then
            return 0
        fi
        if (( 10#$x < 10#$y )); then
            return 1
        fi
    done
    return 0
}

# Node 是否满足 OpenClaw 新版要求：>=24.16.0 <25 || >=26.1.0
node_version_supported() {
    local v="${1#v}"
    [[ "$v" == *-* ]] && return 1
    local major="${v%%.*}"
    [[ "$major" =~ ^[0-9]+$ ]] || return 1
    if (( 10#$major == 24 )); then
        version_ge "$v" "$NODE_MIN_24"
        return $?
    fi
    if (( 10#$major == 26 )); then
        version_ge "$v" "$NODE_MIN_26"
        return $?
    fi
    if (( 10#$major > 26 )); then
        return 0
    fi
    return 1
}

node_security_recommended() {
    local v="${1#v}"
    local major="${v%%.*}"
    [[ "$major" =~ ^[0-9]+$ ]] || return 1
    if (( 10#$major == 24 )); then
        version_ge "$v" "$NODE_SECURE_24"
        return $?
    fi
    if (( 10#$major == 26 )); then
        version_ge "$v" "$NODE_SECURE_26"
        return $?
    fi
    return 0
}

get_node_version() {
    local v
    v="$(node -v 2>/dev/null || true)"
    printf '%s' "${v#v}"
}

get_openclaw_version() {
    local raw
    raw="$(openclaw --version 2>/dev/null || true)"
    # 从输出中提取形如 2026.12.16 的版本号
    if [[ "$raw" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    else
        printf '%s' "$raw"
    fi
}

npm_global_writable() {
    if (( EUID == 0 )); then
        return 0
    fi
    local prefix
    prefix="$(npm prefix -g 2>/dev/null || true)"
    [[ -n "$prefix" && -w "$prefix" ]]
}

# 加载 nvm（nvm.sh 与 set -u 不兼容）
load_nvm() {
    export NVM_DIR="$HOME/.nvm"
    [[ -s "$NVM_DIR/nvm.sh" ]] || return 1
    set +u
    \. "$NVM_DIR/nvm.sh"
    local rc=$?
    set -u
    return "$rc"
}

clean_npmrc_conflict() {
    local npmrc="$HOME/.npmrc"
    [[ -f "$npmrc" ]] || return 0
    if grep -Eq '^[[:space:]]*(prefix|globalconfig)[[:space:]]*=' "$npmrc"; then
        local bak="${npmrc}.bak.$(date +%Y%m%d%H%M%S)"
        warn "检测到 .npmrc 中存在与 nvm 冲突的 prefix/globalconfig 配置"
        cp "$npmrc" "$bak"
        chmod 600 "$bak"
        info "原 .npmrc 已备份到 $bak"
        sed -i '/^[[:space:]]*prefix[[:space:]]*=/d; /^[[:space:]]*globalconfig[[:space:]]*=/d' "$npmrc"
        if [[ ! -s "$npmrc" ]]; then
            rm -f "$npmrc"
            success "已删除空的 .npmrc 文件"
        else
            success "已清理 .npmrc 中的冲突配置"
        fi
    fi
}

install_nvm() {
    local nvm_mirror="https://gitee.com/mirrors/nvm/raw/master/install.sh"
    local tmp_script
    tmp_script="$(mktemp /tmp/nvm-install.XXXXXX.sh)"
    info "正在安装 nvm（使用 Gitee 镜像）..."
    if ! curl -fsSL --connect-timeout 10 --max-time 60 "$nvm_mirror" -o "$tmp_script"; then
        rm -f "$tmp_script"
        error "无法下载 nvm 安装脚本，请检查网络后重试"
    fi
    if ! bash "$tmp_script"; then
        rm -f "$tmp_script"
        error "nvm 安装脚本执行失败"
    fi
    rm -f "$tmp_script"
    success "nvm 安装完成"
}

ensure_nvm_rc() {
    local rc
    for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
        [[ -f "$rc" ]] || continue
        if ! grep -q 'NVM_DIR' "$rc"; then
            cat >> "$rc" << 'NVM_EOF'

# nvm
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"
NVM_EOF
            success "已更新 $rc"
        fi
    done
}

install_and_switch_node() {
    clean_npmrc_conflict
    export NVM_DIR="$HOME/.nvm"
    if [[ ! -s "$NVM_DIR/nvm.sh" ]]; then
        install_nvm
    fi
    load_nvm || error "nvm 加载失败，请检查 $NVM_DIR 目录"

    export NVM_NODEJS_ORG_MIRROR="https://npmmirror.com/mirrors/node"
    info "正在通过 nvm 安装 Node.js ${NODE_INSTALL_MAJOR}..."
    set +u
    if ! nvm install "$NODE_INSTALL_MAJOR"; then
        warn "国内镜像失败，尝试官方源..."
        unset NVM_NODEJS_ORG_MIRROR
        if ! nvm install "$NODE_INSTALL_MAJOR"; then
            set -u
            error "Node.js ${NODE_INSTALL_MAJOR} 安装失败"
        fi
    fi
    if ! nvm use "$NODE_INSTALL_MAJOR" --silent; then
        set -u
        error "无法切换到 Node.js ${NODE_INSTALL_MAJOR}"
    fi
    if ! nvm alias default "$NODE_INSTALL_MAJOR" >/dev/null; then
        warn "nvm alias default ${NODE_INSTALL_MAJOR} 设置失败，下次打开终端请手动执行"
    fi
    set -u
    unset NVM_NODEJS_ORG_MIRROR
    ensure_nvm_rc
    hash -r
    NODE_CHANGED=true
    success "已切换并默认使用 Node.js $(node -v)"
}

configure_npm_registry() {
    local registry
    registry="$(npm config get registry 2>/dev/null || true)"
    case "$registry" in
        *npmmirror.com*)
            success "npm 已使用 npmmirror 镜像"
            ;;
        "https://registry.npmjs.org/"|"http://registry.npmjs.org/"|"")
            info "配置 npm 镜像加速（https://registry.npmmirror.com）..."
            npm config set registry https://registry.npmmirror.com
            success "npm 镜像配置完成"
            ;;
        *)
            info "检测到自定义 npm registry：$registry，保持不变"
            ;;
    esac
}

# ============================================================================
# 主流程
# ============================================================================
echo -e "${BOLD}${CYAN}"
cat << 'BANNER'
╔══════════════════════════════════════════╗
║      OpenClaw 自动检测与升级脚本         ║
╚══════════════════════════════════════════╝
BANNER
echo -e "${RESET}"

# 尽量先加载 nvm，以便准确检测已安装的 node/openclaw
load_nvm >/dev/null 2>&1 || true

# STEP 1：检测当前环境
step "STEP 1 | 检测当前环境"

if command -v node >/dev/null 2>&1; then
    OLD_NODE="$(get_node_version)"
    info "当前 Node.js：v${OLD_NODE}"
else
    warn "当前未检测到 Node.js"
fi

if command -v openclaw >/dev/null 2>&1; then
    OLD_OPENCLAW="$(get_openclaw_version)"
    info "当前 OpenClaw：${OLD_OPENCLAW}"
else
    warn "当前未检测到 openclaw 命令"
fi

if command -v npm >/dev/null 2>&1; then
    configure_npm_registry
fi

# STEP 2：升级前备份（优先用 OpenClaw 官方备份；失败时归档整个数据目录）
step "STEP 2 | 备份现有配置与数据"
mkdir -p "$HOME/openclaw-backup"
if command -v openclaw >/dev/null 2>&1; then
    if openclaw backup create --verify --output "$HOME/openclaw-backup"; then
        BACKUP_FILE="$HOME/openclaw-backup"
        success "已完成 OpenClaw 完整备份并校验：$BACKUP_FILE"
    else
        warn "openclaw backup create 失败或当前版本不支持，改为归档数据目录"
    fi
fi
if [[ -z "$BACKUP_FILE" && -d "$OPENCLAW_DIR" ]]; then
    info "先停止网关以确保归档数据一致..."
    openclaw gateway stop --force >/dev/null 2>&1 || true
    FALLBACK_BACKUP="$HOME/openclaw-backup/openclaw-data-$(date +%Y%m%d%H%M%S).tar.gz"
    info "正在归档 $OPENCLAW_DIR 到 $FALLBACK_BACKUP（数据量大时可能耗时较长）..."
    if tar -czf "$FALLBACK_BACKUP" -C "$HOME" .openclaw 2>/dev/null; then
        chmod 600 "$FALLBACK_BACKUP"
        BACKUP_FILE="$FALLBACK_BACKUP"
        success "已完整归档备份 OpenClaw 数据目录：$BACKUP_FILE"
    else
        rm -f "$FALLBACK_BACKUP"
        warn "数据目录归档失败，改为仅备份配置文件"
    fi
fi
if [[ -z "$BACKUP_FILE" && -f "$CONFIG_FILE" ]]; then
    BACKUP_FILE="${CONFIG_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    cp "$CONFIG_FILE" "$BACKUP_FILE"
    chmod 600 "$BACKUP_FILE"
    success "已备份配置到：$BACKUP_FILE"
elif [[ -z "$BACKUP_FILE" ]]; then
    info "未发现 $CONFIG_FILE，跳过备份"
fi

# STEP 3：检查并升级 Node.js（如需）
step "STEP 3 | 检查 / 升级 Node.js"

NEED_NODE_UPGRADE=false
if [[ "$OLD_NODE" == "未安装" ]]; then
    warn "需要安装 Node.js ${NODE_INSTALL_MAJOR}"
    NEED_NODE_UPGRADE=true
elif ! node_version_supported "$OLD_NODE"; then
    warn "当前 Node.js v${OLD_NODE} 不满足新版 OpenClaw 要求（需 ${NODE_MIN_24}+ 的 24.x 或 ${NODE_MIN_26}+）"
    NEED_NODE_UPGRADE=true
elif ! npm_global_writable; then
    warn "当前 npm 全局目录不可写，将改用 nvm 切换到用户目录下的 Node.js ${NODE_INSTALL_MAJOR}"
    NEED_NODE_UPGRADE=true
else
    success "Node.js v${OLD_NODE} 满足版本要求且全局目录可写"
    if ! node_security_recommended "$OLD_NODE"; then
        warn "Node.js v${OLD_NODE} 低于安全建议版本（Node 24.24.0+ 或 Node 26.15.1+），建议后续升级"
    fi
fi

if [[ "$NEED_NODE_UPGRADE" == "true" ]]; then
    install_and_switch_node
    configure_npm_registry
fi

command -v node >/dev/null 2>&1 || error "Node.js 不可用，请检查 PATH"
command -v npm >/dev/null 2>&1 || error "npm 不可用，请检查 Node.js 安装"
CURRENT_NODE="$(get_node_version)"
CURRENT_NPM="$(npm -v)"
if ! node_version_supported "$CURRENT_NODE"; then
    error "升级后 Node.js v${CURRENT_NODE} 仍不满足要求（${NODE_MIN_24}+ 的 24.x 或 ${NODE_MIN_26}+）"
fi
success "当前生效环境：Node.js v${CURRENT_NODE}，npm v${CURRENT_NPM}"

# STEP 4：查询目标 OpenClaw 版本
step "STEP 4 | 查询目标 OpenClaw 版本"
TARGET_VERSION="$(npm view "openclaw@${REQUESTED_VERSION}" version 2>/dev/null | tail -n 1 || true)"
if [[ -z "$TARGET_VERSION" ]]; then
    error "无法从 npm 查询 openclaw@${REQUESTED_VERSION} 版本信息，请检查网络或 registry"
fi
info "目标 OpenClaw 版本：${TARGET_VERSION}"

# 若 Node 未切换、命令可用且版本已一致，则无需重复安装
NEED_OPENCLAW_INSTALL=true
if [[ "$NODE_CHANGED" == "false" ]] && command -v openclaw >/dev/null 2>&1; then
    CUR_VER="$(get_openclaw_version)"
    if [[ "$CUR_VER" == "$TARGET_VERSION" ]]; then
        NEED_OPENCLAW_INSTALL=false
        success "OpenClaw 已是目标版本 ${TARGET_VERSION}，跳过重装"
    fi
fi

# STEP 5：在当前 Node 环境下安装/重装 OpenClaw
step "STEP 5 | 安装 / 升级 OpenClaw v${TARGET_VERSION}"
if [[ "$NEED_OPENCLAW_INSTALL" == "true" ]]; then
    if command -v openclaw >/dev/null 2>&1; then
        info "尝试先停止旧网关服务..."
        openclaw gateway stop --force >/dev/null 2>&1 || true
    fi
    if [[ "$NODE_CHANGED" == "true" ]]; then
        info "检测到 Node.js 已切换，将在新 Node 环境下重新安装 openclaw@${TARGET_VERSION}..."
    else
        info "正在安装 openclaw@${TARGET_VERSION}..."
    fi

    NPM_INSTALL_FLAGS=(--no-fund --no-audit)
    if version_ge "$CURRENT_NPM" "11.16.0"; then
        NPM_INSTALL_FLAGS+=(--allow-scripts=openclaw)
        info "npm v${CURRENT_NPM} 支持 --allow-scripts，允许 openclaw 生命周期脚本"
    fi

    if ! npm install -g "openclaw@${TARGET_VERSION}" "${NPM_INSTALL_FLAGS[@]}"; then
        error "openclaw@${TARGET_VERSION} 安装失败，请检查网络、npm registry 与权限"
    fi
    hash -r
fi

command -v openclaw >/dev/null 2>&1 || error "openclaw 命令仍不可用，请检查 npm 全局 bin 是否在 PATH 中"
NEW_OPENCLAW="$(get_openclaw_version)"
if [[ "$NEW_OPENCLAW" != *"$TARGET_VERSION"* ]]; then
    error "安装后版本（${NEW_OPENCLAW:-未知}）与目标版本（${TARGET_VERSION}）不一致"
fi
success "OpenClaw 已就绪：${NEW_OPENCLAW}（$(command -v openclaw)）"

# STEP 6：停止旧网关并把服务重新绑定到当前 Node / OpenClaw 运行时
# 新版 CLI 在执行数据库迁移前会核对网关服务所用的运行时版本；如果服务仍指向
# 旧版 Node / OpenClaw，doctor --fix 会拒绝前向迁移。因此必须先完成运行时切换。
step "STEP 6 | 切换网关服务运行时并停止网关"
NODE_BIN_PATH="$(command -v node)"
info "当前 Node：${NODE_BIN_PATH}"
info "当前 OpenClaw：$(command -v openclaw)"

info "正在停止旧网关服务..."
openclaw gateway stop --force >/dev/null 2>&1 || true

info "正在将网关服务绑定到 Node：${NODE_BIN_PATH}"
if [[ -d "$HOME/.config/systemd/user" ]]; then
    chmod go-w "$HOME/.config/systemd/user" 2>/dev/null || true
fi
if openclaw gateway install --force --runtime-path "$NODE_BIN_PATH" 2>/dev/null \
    || openclaw gateway install --force 2>/dev/null \
    || openclaw gateway install; then
    success "网关服务已重新注册到当前 Node / OpenClaw 环境"
else
    warn "网关服务安装失败（WSL2 未启用 systemd 时属常见现象）"
fi

# gateway install 会顺带启动服务；数据库迁移要求网关处于停止状态，这里再停一次。
info "正在停止网关服务，确保迁移时网关处于离线状态..."
if openclaw gateway stop --force >/dev/null 2>&1; then
    success "网关已停止"
else
    warn "网关停止命令未成功返回；如迁移仍提示版本冲突，请手动执行：openclaw gateway stop --force"
fi

# STEP 7：执行升级后迁移与配置修复（openclaw doctor --fix）
step "STEP 7 | 执行迁移并校验配置"
if openclaw doctor --fix; then
    success "openclaw doctor --fix 执行完成"
else
    warn "openclaw doctor --fix 返回非零状态，请留意上方提示"
fi
if [[ -f "$CONFIG_FILE" ]]; then
    if openclaw config validate; then
        success "配置校验通过"
    else
        error "配置校验失败。备份位置：${BACKUP_FILE:-无}，请人工检查后重试"
    fi
else
    warn "未检测到 $CONFIG_FILE，跳过配置校验"
fi

# STEP 8：启动网关并检查状态
step "STEP 8 | 启动 OpenClaw 网关"
GATEWAY_STARTED=false
for attempt in 1 2 3; do
    if [[ "$attempt" == "1" ]]; then
        if openclaw gateway restart 2>/dev/null || openclaw gateway start; then
            GATEWAY_STARTED=true
            break
        fi
    else
        # doctor --fix 可能仍有 SQLite 离线维护在收尾，稍等后重试启动
        warn "网关暂未就绪，15 秒后进行第 ${attempt} 次启动尝试..."
        sleep 15
        if openclaw gateway start; then
            GATEWAY_STARTED=true
            break
        fi
    fi
done
if [[ "$GATEWAY_STARTED" == "true" ]]; then
    success "网关已启动 / 重启"
else
    warn "网关自动启动失败，请手动执行：openclaw gateway start"
fi

info "当前网关状态（--deep）："
openclaw gateway status --deep || true

# 完成摘要
echo ""
echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════╗${RESET}"
echo -e "${GREEN}${BOLD}║         🎉 OpenClaw 升级完成！           ║${RESET}"
echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════╝${RESET}"
echo -e "  • Node.js：  v${OLD_NODE}  →  v${CURRENT_NODE}"
echo -e "  • OpenClaw： ${OLD_OPENCLAW}  →  ${NEW_OPENCLAW}"
[[ -n "$BACKUP_FILE" ]] && echo -e "  • 备份位置： ${BACKUP_FILE}"
if [[ "$NODE_CHANGED" == "true" ]]; then
    echo ""
    echo -e "  ${YELLOW}提示：本次切换了 Node.js 版本，请执行以下命令刷新当前终端环境或重开终端：${RESET}"
    echo -e "    source ~/.bashrc   # zsh 用户请执行：source ~/.zshrc"
fi
echo ""
echo -e "  ${BOLD}建议检查命令：${RESET}"
echo -e "    openclaw channels status --probe   # 检查飞书等通道是否正常"
echo -e "    openclaw logs                      # 查看运行日志"
echo ""
