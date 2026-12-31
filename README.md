# OpenClaw WSL2 一键部署脚本

[![Shell](https://img.shields.io/badge/Shell-Bash-green)](https://www.gnu.org/software/bash/)
[![OpenClaw](https://img.shields.io/badge/OpenClaw-latest-blue)](https://docs.openclaw.ai)
[![Platform](https://img.shields.io/badge/Platform-WSL2%20Ubuntu-orange)](https://learn.microsoft.com/en-us/windows/wsl/)

> 一条命令完成 OpenClaw + 飞书机器人的全套部署，适用于 WSL2 Ubuntu 环境。

## 功能概述

本脚本自动完成以下全部步骤：

| 步骤 | 说明 |
|------|------|
| 基础工具检查 | 自动安装 `curl` / `git` / `openssl` |
| Node.js 检查与安装 | 确保 Node.js 满足 `>=24.16.0 <25` 或 `>=26.1.0`（不支持 Node 22/23/25），不满足或全局目录不可写时通过 nvm 安装 Node.js 24 |
| 参数收集 | 交互式收集 API Key、飞书 App ID 和 App Secret |
| OpenClaw 安装 | 默认安装最新稳定版 OpenClaw（`openclaw@latest`），支持通过 `OPENCLAW_VERSION=2026.12.16 bash install.sh` 环境变量指定版本 |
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

如果机器上已部署旧版本 OpenClaw，可直接运行 `upgrade.sh` 自动完成：**完整备份 → 自动检测/升级 Node.js（nvm 切换并设 default）→ 停旧网关并在新 Node 下重装 OpenClaw → 将网关服务重新绑定到新 Node 并停止 → `openclaw doctor --fix` 迁移与校验 → 启动网关并检查状态**。只有先把网关服务切到与 CLI 相同的版本，数据库迁移才不会因新旧版本不一致而被拒绝。

```bash
# 升级到 npm latest 最新稳定版
bash <(curl -fsSL https://raw.githubusercontent.com/Cqyyz/openclaw-/main/upgrade.sh)

# 升级到指定版本
bash <(curl -fsSL https://raw.githubusercontent.com/Cqyyz/openclaw-/main/upgrade.sh) 2026.12.16
```

> [!CAUTION]
> **常见必看：旧版第三方飞书插件（`@larksuite/openclaw-lark`）冲突处理**
>
> 之前通过 `v2026.4.12` 部署的机器大多安装了第三方飞书插件 `@larksuite/openclaw-lark`，而新版 OpenClaw（`v2026.12.x`）已**内置官方飞书插件**。升级后若新旧插件并存，常见报错为插件加载冲突、校验失败或飞书通道异常，**需要 IT 人员手动处理**：
>
> ```bash
> # 1. 查看当前已安装插件，确认是否存在旧版第三方飞书插件
> openclaw plugins list
>
> # 2. 若存在 @larksuite/openclaw-lark（或 openclaw-lark），卸载旧插件
> openclaw plugins uninstall @larksuite/openclaw-lark
>
> # 3. 如 ~/.openclaw/openclaw.json 的 plugins 配置里仍残留旧插件条目，手动删除后执行自动修复
> openclaw doctor --fix
>
> # 4. 校验配置并重启网关
> openclaw config validate && openclaw gateway restart
>
> # 5. 确认飞书通道恢复正常
> openclaw channels status --probe
> ```
>
> 若 `uninstall` 报错或找不到插件名，先执行 `cp ~/.openclaw/openclaw.json ~/.openclaw/openclaw.json.bak` 备份，再编辑 `~/.openclaw/openclaw.json`，移除 `plugins` 下与 `openclaw-lark` 相关的条目（**保留 `channels.feishu` 里的 `appId` / `appSecret`**），然后重新执行步骤 3～5。

## 脚本运行过程

```
   ___                  ___ _
  / _ \ _ __   ___ _ _ / __| |__ ___ __ __
 | (_) | '_ \ / -_) ' \(__| / _/ _ \ V  V /
  \___/| .__/ \___|_||_\___|_\__\___/\_/\_/
       |_|  WSL2 Ubuntu 一键部署脚本
              版本：latest（默认安装最新稳定版）

━━━ STEP 1 | 检查基础工具 (curl / git / openssl) ━━━
━━━ STEP 2 | 检查 Node.js（要求 24.16.0+ 的 24.x，或 26.1.0+） ━━━
━━━ STEP 3 | 收集配置参数 ━━━      ← 交互式输入
━━━ STEP 4 | 安装 OpenClaw（latest） ━━━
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

- **脚本目标版本**：默认安装 OpenClaw 最新稳定版（`latest`），如需指定版本可运行 `OPENCLAW_VERSION=2026.12.16 bash <(curl -fsSL https://raw.githubusercontent.com/Cqyyz/openclaw-/main/install.sh)`

## 许可证

MIT
