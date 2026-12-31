# OpenClaw WSL2 一键部署脚本

[![Shell](https://img.shields.io/badge/Shell-Bash-green)](https://www.gnu.org/software/bash/)
[![OpenClaw](https://img.shields.io/badge/OpenClaw-v2026.12.16-blue)](https://docs.openclaw.ai)
[![Platform](https://img.shields.io/badge/Platform-WSL2%20Ubuntu-orange)](https://learn.microsoft.com/en-us/windows/wsl/)

> 一条命令完成 OpenClaw + 飞书机器人的全套部署，适用于 WSL2 Ubuntu 环境。

## 功能概述

本脚本自动完成以下全部步骤：

| 步骤 | 说明 |
|------|------|
| 基础工具检查 | 自动安装 `curl` / `git` / `openssl` |
| Node.js 检查与安装 | 确保 Node.js 满足 `>=24.16.0 <25` 或 `>=26.1.0`（不支持 Node 22/23/25），不满足或全局目录不可写时通过 nvm 安装 Node.js 24 |
| 参数收集 | 交互式收集 API Key、飞书 App ID 和 App Secret |
| OpenClaw 安装 | 安装指定版本 OpenClaw（`openclaw@2026.12.16`） |
| 配置生成 | 自动生成 `~/.openclaw/openclaw.json`（默认模型 `deepseek-v4-flash`，飞书 `websocket`） |
| 配置校验与预览 | 执行 `openclaw config validate` 并输出脱敏后的配置预览 |
| 网关服务安装 | 安装 systemd 网关服务 |

## 前置准备

在运行脚本前，请准备好以下凭据：

| 凭据 | 获取方式 |
|------|----------|
| **API Key** | 从 LLM API 服务提供方获取 |
| **飞书 App ID** | [飞书开放平台](https://open.feishu.cn) → 创建企业自建应用 → 获取 |
| **飞书 App Secret** | 同上，创建应用后可在凭证页面查看 |

> **API Base URL 已内置**（`https://api-aigw.corp.hongsong.club/v1`），默认模型已固定为 `deepseek-v4-flash`，飞书连接方式固定为 `websocket`（使用 OpenClaw 官方内置飞书插件，无需单独安装第三方插件）。

## 快速开始

```bash
# 1. 下载并运行
bash <(curl -fsSL https://raw.githubusercontent.com/Cqyyz/openclaw-/main/install.sh)

# 2. 按提示依次输入：API Key → 飞书 App ID → 飞书 App Secret

# 3. 若本次通过 nvm 安装了 Node.js，请先刷新环境或重开终端
source ~/.bashrc

# 4. 部署完成后，启动网关
openclaw gateway start
```

## 自动检测与升级（从旧版本如 v2026.4.12 升级）

如果机器上已部署旧版本 OpenClaw，可直接运行 `upgrade.sh` 自动完成：**完整备份 → 自动检测/升级 Node.js（nvm 切换并设 default）→ 停旧网关并在新 Node 下重装 OpenClaw → `openclaw doctor --fix` 迁移与校验 → 绑定新 Node 路径并重启网关**。

```bash
# 升级到 npm latest 最新稳定版
bash <(curl -fsSL https://raw.githubusercontent.com/Cqyyz/openclaw-/main/upgrade.sh)

# 升级到指定版本
bash <(curl -fsSL https://raw.githubusercontent.com/Cqyyz/openclaw-/main/upgrade.sh) 2026.12.16
```

## 脚本运行过程

```
   ___                  ___ _
  / _ \ _ __   ___ _ _ / __| |__ ___ __ __
 | (_) | '_ \ / -_) ' \(__| / _/ _ \ V  V /
  \___/| .__/ \___|_||_\___|_\__\___/\_/\_/
       |_|  WSL2 Ubuntu 一键部署脚本
              版本：2026.12.16

━━━ STEP 1 | 检查基础工具 (curl / git / openssl) ━━━
━━━ STEP 2 | 检查 Node.js（要求 24.16.0+ 的 24.x，或 26.1.0+） ━━━
━━━ STEP 3 | 收集配置参数 ━━━      ← 交互式输入
━━━ STEP 4 | 安装 OpenClaw v2026.12.16 ━━━
━━━ STEP 5 | 写入配置 (~/.openclaw/openclaw.json) ━━━
━━━ STEP 6 | 校验配置并预览（敏感值已隐藏） ━━━
━━━ STEP 7 | 安装 OpenClaw 网关服务 ━━━
```

## 配置说明

脚本会自动生成 `~/.openclaw/openclaw.json`（权限 `600`），包含：

- **模型配置**：固定默认模型 `deepseek-v4-flash`（使用 OpenAI 兼容协议 `openai-completions`）
- **飞书通道**：使用 OpenClaw 官方内置插件，连接方式固定为 `websocket`
- **网关配置**：默认端口 `18789`，本地回环绑定，自动生成随机鉴权 Token

## 部署后常用命令

```bash
openclaw gateway status            # 查看网关状态
openclaw gateway start             # 启动网关
openclaw gateway restart           # 重启网关
openclaw channels status --probe   # 查看通道（飞书）连接状态
openclaw dashboard                 # 打开控制台
openclaw plugins list              # 列出已安装插件
openclaw doctor                    # 检查配置
openclaw doctor --fix              # 自动诊断并修复问题
```

## 注意事项

- 脚本使用 `set -euo pipefail` 与 `umask 077`，任何步骤失败会自动终止
- 已有配置文件会自动备份为 `openclaw.json.bak.<时间戳>`（权限 `600`）
- Node.js 要求：`>=24.16.0 <25` 或 `>=26.1.0`；安全建议：`24.24.0+` 或 `26.15.1+`
- npm 仅在未配置或使用官方源时切换为淘宝镜像（`npmmirror.com`），避免覆盖自定义源
- 若本次通过 nvm 新安装了 Node.js，请先执行 `source ~/.bashrc`（zsh 用户执行 `source ~/.zshrc`）或重新打开终端

## 版本信息

- **脚本目标版本**：OpenClaw `v2026.12.16`

## 许可证

MIT
