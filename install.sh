#!/usr/bin/env bash
# =============================================================
#  OpenClaw WSL2 Ubuntu 一键部署脚本
#  目标版本：openclaw@latest（默认安装最新稳定版）
#  Node 要求：>=24.16.0 <25 或 >=26.1.0
#  baseUrl 固定：https://api-aigw.corp.hongsong.club/v1
#  默认模型：deepseek-v4-flash
#  飞书：直接使用 OpenClaw 官方内置插件，不再单独安装第三方插件
#  用户只需提供：API Key、飞书 AppID/Secret
#
#  运行方式：bash install.sh
# =============================================================

# 防止通过 sh/dash 启动时出现难以理解的语法错误
if [ -z "${BASH_VERSION:-}" ]; then
    printf '%s\n' '请使用 bash 运行本脚本：bash install.sh' >&2
    exit 1
fi

set -euo pipefail
umask 077

# 颜色定义
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

# 版本配置（默认安装最新稳定版，也可通过环境变量 OPENCLAW_VERSION 指定）
OPENCLAW_VERSION="${OPENCLAW_VERSION:-latest}"
OPENCLAW_NPM_SPEC="openclaw@${OPENCLAW_VERSION}"

# Node 版本要求（来自 openclaw@2026.12.x 的 engines.node）
NODE_INSTALL_MAJOR="24"
NODE_MIN_24="24.16.0"
NODE_MIN_26="26.1.0"
NODE_SECURE_24="24.24.0"
NODE_SECURE_26="26.15.1"
CURRENT_NPM=""

# 固定模型配置（无需用户输入）
MODEL_IDS=("deepseek-v4-flash")
PRIMARY_MODEL="deepseek-v4-flash"

# 固定配置
CUSTOM_API_BASE="https://api-aigw.corp.hongsong.club/v1"
PROVIDER_ID="custom-api-aigw-corp-hongsong-club"
# OpenClaw 2026.12.x 的飞书插件仅支持 websocket / webhook；
# webhook 还需要公网回调地址和额外密钥，因此这里固定使用 websocket。
CONNECTION_MODE="websocket"

# 通用函数
info()    { echo -e "${BLUE}[INFO]${RESET}  $*"; }
success() { echo -e "${GREEN}[✅ OK]${RESET}  $*"; }
warn()    { echo -e "${YELLOW}[⚠️  WARN]${RESET} $*"; }
error()   { echo -e "${RED}[❌ ERR]${RESET}  $*" >&2; exit 1; }
step()    { echo -e "\n${BOLD}${CYAN}━━━ $1 ━━━${RESET}"; }

# JSON 转义函数
json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

# 美化输入框函数
input_box() {
    local title="$1"
    local var_name="$2"
    local is_secret="${3:-false}"
    local input_fd="/dev/stdin"
    if [[ -r /dev/tty ]]; then
        input_fd="/dev/tty"
    fi
    echo -e "\n${CYAN}┌─────────────────────────────────────────┐${RESET}"
    echo -e "${CYAN}│${RESET} ${BOLD}${title}${RESET}"
    echo -e "${CYAN}└─────────────────────────────────────────┘${RESET}"
    if [[ "$is_secret" == "true" ]]; then
        if ! IFS= read -rsp "  ➜ 请输入（不回显）: " "$var_name" < "$input_fd"; then
            echo
            error "输入已取消"
        fi
        echo
    else
        IFS= read -rp "  ➜ 请输入: " "$var_name" < "$input_fd" || error "输入已取消"
    fi
}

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

# Node 是否满足 OpenClaw 2026.12.x 的 engines.node：
# >=24.16.0 <25 || >=26.1.0
node_version_supported() {
    local v="${1#v}"
    # 官方要求中不接受预发布版本
    if [[ "$v" == *-* ]]; then
        return 1
    fi
    local major="${v%%.*}"
    if [[ ! "$major" =~ ^[0-9]+$ ]]; then
        return 1
    fi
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

# 是否达到官方强烈建议的安全版本：Node 24.24.0+ 或 Node 26.15.1+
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

# 当前 npm 全局目录是否可写（root 视为可写）
npm_global_writable() {
    if (( EUID == 0 )); then
        return 0
    fi
    local prefix
    prefix="$(npm prefix -g 2>/dev/null || true)"
    [[ -n "$prefix" && -w "$prefix" ]]
}

# 基础工具安装（apt 索引只更新一次）
if (( EUID == 0 )); then
    SUDO=()
else
    SUDO=(sudo)
fi
APT_UPDATED=false

apt_update_once() {
    if [[ "$APT_UPDATED" != "true" ]]; then
        info "更新 apt 软件包索引..."
        "${SUDO[@]}" apt-get update -qq || error "apt-get update 失败，请检查网络或软件源"
        APT_UPDATED=true
    fi
}

ensure_pkg() {
    local pkg="$1"
    if command -v "$pkg" >/dev/null 2>&1; then
        success "$pkg 已安装"
        return 0
    fi
    warn "$pkg 未安装，正在安装..."
    apt_update_once
    "${SUDO[@]}" apt-get install -y -qq "$pkg" || error "$pkg 安装失败，请手动安装后重试"
    command -v "$pkg" >/dev/null 2>&1 || error "$pkg 安装后仍不可用"
    success "$pkg 安装完成"
}

# 清理与 nvm 冲突的 npm 配置
clean_npmrc_conflict() {
    local npmrc="$HOME/.npmrc"
    [[ -f "$npmrc" ]] || return 0
    if grep -Eq '^[[:space:]]*(prefix|globalconfig)[[:space:]]*=' "$npmrc"; then
        local bak="${npmrc}.bak.$(date +%Y%m%d%H%M%S)"
        warn "检测到 .npmrc 中存在与 nvm 冲突的 prefix/globalconfig 配置"
        cp "$npmrc" "$bak"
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

# 安装 nvm（使用 Gitee 镜像）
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

# 加载 nvm（nvm.sh 与 set -u 存在兼容问题，调用期间临时关闭 nounset）
load_nvm() {
    export NVM_DIR="$HOME/.nvm"
    [[ -s "$NVM_DIR/nvm.sh" ]] || return 1
    set +u
    \. "$NVM_DIR/nvm.sh" --no-use
    local rc=$?
    set -u
    return "$rc"
}

# 通过 nvm 安装并切换到 Node 24 最新 LTS
install_node_via_nvm() {
    clean_npmrc_conflict
    export NVM_DIR="$HOME/.nvm"
    if [[ ! -s "$NVM_DIR/nvm.sh" ]]; then
        install_nvm
    fi
    load_nvm || error "nvm 加载失败，请检查 $NVM_DIR 目录"

    export NVM_NODEJS_ORG_MIRROR="https://npmmirror.com/mirrors/node"
    info "正在安装 Node.js ${NODE_INSTALL_MAJOR}（使用国内镜像加速）..."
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
    hash -r
    success "nvm 已切换到 Node.js ${NODE_INSTALL_MAJOR}"
}

# 写入 nvm 初始化片段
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

# 配置 npm 镜像（仅在尚未配置或仍为官方源时切换，避免覆盖自定义源）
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

clear 2>/dev/null || true
echo -e "${CYAN}"
cat << 'BANNER'
   ___                  ___ _               
  / _ \ _ __   ___ _ _ / __| |__ ___ __ __  
 | (_) | '_ \ / -_) ' \ (__| / _/ _ \ V  V /
  \___/| .__/ \___|_||_\___|_\__\___/\_/\_/ 
       |_|  WSL2 Ubuntu 一键部署脚本
              版本：latest（默认安装最新稳定版）
BANNER
echo -e "${RESET}"
echo -e "${GREEN}🤖 默认模型配置：${PRIMARY_MODEL}${RESET}"
echo -e "${YELLOW}⚠️  Node.js 要求：${NODE_MIN_24}+（24.x）或 ${NODE_MIN_26}+${RESET}"
echo -e "${YELLOW}   安全建议：Node 24.24.0+ 或 Node 26.15.1+；不支持 Node 22/23/25${RESET}"
echo ""

# ============================================================================
# STEP 1：基础工具检查 (curl / git / openssl)
# ============================================================================
step "STEP 1 | 检查基础工具 (curl / git / openssl)"
ensure_pkg curl
ensure_pkg git
ensure_pkg openssl

# ============================================================================
# STEP 2：检查/安装 Node.js（OpenClaw 要求 >=24.16.0 <25 或 >=26.1）
# ============================================================================
step "STEP 2 | 检查 Node.js（要求 ${NODE_MIN_24}+ 的 24.x，或 ${NODE_MIN_26}+）"

CURRENT_NODE=""
if command -v node >/dev/null 2>&1; then
    CURRENT_NODE="$(get_node_version)"
fi

NEED_NVM=false

if [[ -n "$CURRENT_NODE" ]] && node_version_supported "$CURRENT_NODE"; then
    success "Node.js v${CURRENT_NODE} 满足版本要求"
    if ! node_security_recommended "$CURRENT_NODE"; then
        warn "Node.js v${CURRENT_NODE} 低于安全建议版本（Node 24.24.0+ 或 Node 26.15.1+），建议后续升级"
    fi
else
    if [[ -n "$CURRENT_NODE" ]]; then
        warn "Node.js v${CURRENT_NODE} 不满足要求（需 ${NODE_MIN_24}+ 的 24.x，或 ${NODE_MIN_26}+；不支持 22/23/25）"
    else
        warn "未检测到 Node.js（需 ${NODE_MIN_24}+ 的 24.x，或 ${NODE_MIN_26}+）"
    fi
    NEED_NVM=true
fi

# 系统自带的 Node 可能满足版本要求，但 npm 全局目录不可写；
# 此时改用 nvm 安装用户目录下的 Node，避免 npm install -g 权限失败。
if [[ "$NEED_NVM" == "false" ]] && ! npm_global_writable; then
    warn "当前 npm 全局目录不可写：$(npm prefix -g 2>/dev/null || echo '未知')"
    info "将改用 nvm 安装用户目录下的 Node.js ${NODE_INSTALL_MAJOR}"
    NEED_NVM=true
fi

if [[ "$NEED_NVM" == "true" ]]; then
    install_node_via_nvm
    ensure_nvm_rc
    CURRENT_NODE="$(get_node_version)"
    if ! node_version_supported "$CURRENT_NODE"; then
        error "安装后的 Node.js v${CURRENT_NODE:-未知} 仍不满足要求（${NODE_MIN_24}+ 的 24.x，或 ${NODE_MIN_26}+）"
    fi
    if ! node_security_recommended "$CURRENT_NODE"; then
        warn "Node.js v${CURRENT_NODE} 低于安全建议版本（Node 24.24.0+ 或 Node 26.15.1+）"
    fi
fi

command -v node >/dev/null 2>&1 || error "Node.js 不可用，请检查 PATH"
command -v npm >/dev/null 2>&1 || error "npm 不可用，请检查 Node.js 安装"
CURRENT_NPM="$(npm -v)"
success "Node.js $(node -v)，npm v${CURRENT_NPM}"

configure_npm_registry

# ============================================================================
# STEP 3：收集配置参数
# ============================================================================
step "STEP 3 | 收集配置参数"
info "API Base URL（固定）：$CUSTOM_API_BASE"
info "默认模型：$PRIMARY_MODEL"
info "飞书连接方式（固定）：$CONNECTION_MODE"
echo ""

# API Key
input_box "1. API Key" "CUSTOM_API_KEY" true
[[ -n "$CUSTOM_API_KEY" ]] || error "API Key 不能为空"
CUSTOM_API_KEY_ESC=$(json_escape "$CUSTOM_API_KEY")

# 飞书配置
echo -e "\n${CYAN}┌─────────────────────────────────────────┐${RESET}"
echo -e "${CYAN}│${RESET} ${BOLD}2. 飞书 Channel 配置${RESET}"
echo -e "${CYAN}└─────────────────────────────────────────┘${RESET}"
input_box "飞书机器人 App ID" "FEISHU_APP_ID" false
[[ -n "$FEISHU_APP_ID" ]] || error "App ID 不能为空"
FEISHU_APP_ID_ESC=$(json_escape "$FEISHU_APP_ID")

input_box "飞书机器人 App Secret" "FEISHU_APP_SECRET" true
[[ -n "$FEISHU_APP_SECRET" ]] || error "App Secret 不能为空"
FEISHU_APP_SECRET_ESC=$(json_escape "$FEISHU_APP_SECRET")

success "参数收集完成，开始部署..."

# ============================================================================
# STEP 4：安装 OpenClaw（默认 latest 最新版）
# ============================================================================
step "STEP 4 | 安装 OpenClaw（${OPENCLAW_VERSION}）"

if command -v openclaw >/dev/null 2>&1; then
    info "检测到已安装 $(openclaw --version 2>/dev/null || echo '未知版本')，将安装 ${OPENCLAW_NPM_SPEC}..."
    info "先停止正在运行的网关服务，避免安装期间旧版本继续写入..."
    openclaw gateway stop --force >/dev/null 2>&1 || true
fi

NPM_INSTALL_FLAGS=(--no-fund --no-audit)
if version_ge "$CURRENT_NPM" "11.16.0"; then
    NPM_INSTALL_FLAGS+=(--allow-scripts=openclaw)
    info "npm v${CURRENT_NPM} 支持 --allow-scripts，安装时允许 openclaw 生命周期脚本"
else
    info "npm v${CURRENT_NPM} 低于 11.16，不传 --allow-scripts"
fi

if ! npm install -g "$OPENCLAW_NPM_SPEC" "${NPM_INSTALL_FLAGS[@]}"; then
    error "OpenClaw 安装失败，请检查网络、npm registry 与 npm 权限"
fi
hash -r

command -v openclaw >/dev/null 2>&1 || error "OpenClaw 安装后命令不可用，请检查 npm 全局 bin 是否在 PATH 中"
INSTALLED_VERSION=$(openclaw --version 2>/dev/null || true)
if [[ "$OPENCLAW_VERSION" != "latest" && "$INSTALLED_VERSION" != *"$OPENCLAW_VERSION"* ]]; then
    error "已安装版本 ${INSTALLED_VERSION:-未知} 与目标版本 ${OPENCLAW_VERSION} 不一致"
fi
success "OpenClaw：${INSTALLED_VERSION}"

# ============================================================================
# STEP 5：写入配置 (~/.openclaw/openclaw.json)
# ============================================================================
step "STEP 5 | 写入配置 (~/.openclaw/openclaw.json)"

OPENCLAW_DIR="$HOME/.openclaw"
CONFIG_FILE="$OPENCLAW_DIR/openclaw.json"
mkdir -p "$OPENCLAW_DIR"
chmod 700 "$OPENCLAW_DIR"

if [[ -f "$CONFIG_FILE" ]]; then
    BAK="${CONFIG_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    cp "$CONFIG_FILE" "$BAK"
    chmod 600 "$BAK"
    warn "原配置已备份至 $BAK"
fi

WORKSPACE_ESC=$(json_escape "$OPENCLAW_DIR/workspace")
PRIMARY_MODEL_ESC=$(json_escape "$PRIMARY_MODEL")

# 构造 models 数组
MODELS_JSON="["
for i in "${!MODEL_IDS[@]}"; do
    M="${MODEL_IDS[$i]}"
    M_ESC=$(json_escape "$M")
    [[ $i -gt 0 ]] && MODELS_JSON+=","
    MODELS_JSON+=$(cat << MEOF
{
            "id": "$M_ESC",
            "name": "$M_ESC",
            "reasoning": false,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": 200000,
            "maxTokens": 20000
          }
MEOF
)
done
MODELS_JSON+="]"

# 构造 alias map
ALIAS_MAP="{"
for i in "${!MODEL_IDS[@]}"; do
    M="${MODEL_IDS[$i]}"
    M_ESC=$(json_escape "$M")
    [[ $i -gt 0 ]] && ALIAS_MAP+=","
    ALIAS_MAP+="\"$PROVIDER_ID/$M_ESC\": {\"alias\": \"$M_ESC\"}"
done
ALIAS_MAP+="}"

# 生成随机网关 token
GATEWAY_TOKEN=$(openssl rand -hex 24)

# 写入配置文件
cat > "$CONFIG_FILE" << JSONEOF
{
  "models": {
    "mode": "merge",
    "providers": {
      "$PROVIDER_ID": {
        "baseUrl": "$CUSTOM_API_BASE",
        "apiKey": "$CUSTOM_API_KEY_ESC",
        "api": "openai-completions",
        "models": $MODELS_JSON
      }
    }
  },
  "agents": {
    "defaults": {
      "timeoutSeconds": 1200,
      "model": {
        "primary": "$PROVIDER_ID/$PRIMARY_MODEL_ESC"
      },
      "models": $ALIAS_MAP,
      "workspace": "$WORKSPACE_ESC"
    }
  },
  "channels": {
    "feishu": {
      "enabled": true,
      "connectionMode": "$CONNECTION_MODE",
      "domain": "feishu",
      "groupPolicy": "open",
      "appId": "$FEISHU_APP_ID_ESC",
      "appSecret": "$FEISHU_APP_SECRET_ESC"
    }
  },
  "gateway": {
    "port": 18789,
    "mode": "local",
    "bind": "loopback",
    "auth": {
      "mode": "token",
      "token": "$GATEWAY_TOKEN"
    }
  },
  "tools": {
    "profile": "full"
  }
}
JSONEOF

chmod 600 "$CONFIG_FILE"
[[ -f "$CONFIG_FILE" ]] || error "配置文件写入失败，请检查磁盘空间或权限"

if CONFIG_FILE="$CONFIG_FILE" node - << 'NODEEOF'
const fs = require("node:fs");
const file = process.env.CONFIG_FILE;
JSON.parse(fs.readFileSync(file, "utf8"));
NODEEOF
then
    success "配置文件写入完成，JSON 语法合法：$CONFIG_FILE"
else
    error "配置文件不是合法的 JSON，请检查写入内容"
fi

# ============================================================================
# STEP 6：校验配置与预览
# ============================================================================
step "STEP 6 | 校验配置并预览（敏感值已隐藏）"

if ! openclaw config validate; then
    error "配置校验失败。请先执行 openclaw doctor --fix，或根据上面的提示修复后重试"
fi
success "openclaw config validate 通过"

if CONFIG_FILE="$CONFIG_FILE" node - << 'NODEEOF'
const fs = require("node:fs");
const cfg = JSON.parse(fs.readFileSync(process.env.CONFIG_FILE, "utf8"));
const mask = "******";

for (const provider of Object.values(cfg.models?.providers ?? {})) {
  if (Object.hasOwn(provider, "apiKey")) provider.apiKey = mask;
}

const feishu = cfg.channels?.feishu;
if (feishu) {
  if (Object.hasOwn(feishu, "appSecret")) feishu.appSecret = mask;
  for (const account of Object.values(feishu.accounts ?? {})) {
    if (Object.hasOwn(account, "appSecret")) account.appSecret = mask;
  }
}

if (cfg.gateway?.auth && Object.hasOwn(cfg.gateway.auth, "token")) {
  cfg.gateway.auth.token = mask;
}

console.log(JSON.stringify(cfg, null, 2));
NODEEOF
then
    success "配置预览完成（API Key / App Secret / Gateway Token 均已隐藏）"
else
    warn "配置预览生成失败；openclaw config validate 已通过，不影响部署"
fi

# ============================================================================
# STEP 7：安装网关服务
# ============================================================================
step "STEP 7 | 安装 OpenClaw 网关服务"
NODE_BIN_PATH="$(command -v node)"
if [[ -d "$HOME/.config/systemd/user" ]]; then
    chmod go-w "$HOME/.config/systemd/user" 2>/dev/null || true
fi
openclaw gateway stop --force >/dev/null 2>&1 || true
info "正在将网关服务绑定到 Node：${NODE_BIN_PATH}"
if openclaw gateway install --force --runtime-path "$NODE_BIN_PATH" 2>/dev/null \
    || openclaw gateway install --force 2>/dev/null \
    || openclaw gateway install; then
    success "网关服务安装完成（已绑定当前 Node / OpenClaw 运行时）"
else
    warn "网关服务安装失败，可能由于 systemd 未运行（WSL2 常见）。"
    warn "你可以手动启动网关：openclaw gateway start"
fi

# ============================================================================
# 完成
# ============================================================================
echo ""
echo -e "${GREEN}${BOLD}"
cat << 'EOF'
╔══════════════════════════════════════════╗
║         🎉 OpenClaw 部署完成！           ║
║       已安装 OpenClaw 最新稳定版         ║
╚══════════════════════════════════════════╝
EOF
echo -e "${RESET}"
echo ""
echo -e "  ${BOLD}📌 本次部署要点：${RESET}"
echo -e "     • OpenClaw 版本：${INSTALLED_VERSION}"
echo -e "     • 默认模型：${PRIMARY_MODEL}"
echo -e "     • Node.js 要求：${NODE_MIN_24}+（24.x）或 ${NODE_MIN_26}+"
echo -e "     • 飞书：使用 OpenClaw 官方内置插件（无需单独安装），连接方式：websocket"
echo -e "     • 配置文件：${CONFIG_FILE}（权限 600）"
if [[ "$NEED_NVM" == "true" ]]; then
    echo ""
    echo -e "  ${YELLOW}提示：本次通过 nvm 安装/切换了 Node.js，请先执行以下命令刷新环境或重新打开终端：${RESET}"
    echo -e "    source ~/.bashrc   # zsh 用户请执行：source ~/.zshrc"
fi
echo ""
echo -e "  ${BOLD}检查或启动 OpenClaw 网关：${RESET}"
echo -e "    openclaw gateway status"
echo -e "    openclaw gateway start      # 仅当状态未运行时执行"
echo ""
echo -e "  ${BOLD}管理命令：${RESET}"
echo -e "    openclaw channels status --probe   # 查看通道状态"
echo -e "    openclaw dashboard                 # 打开控制台"
echo -e "    openclaw plugins list              # 列出插件"
echo -e "    openclaw doctor                    # 检查配置"
echo -e "    openclaw doctor --fix              # 自动修复配置问题"
echo ""
