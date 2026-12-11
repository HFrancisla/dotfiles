# dotfiles

使用 [chezmoi](https://www.chezmoi.io/) 管理的个人 Linux 配置，支持 x86-64 Arch Linux 和 Ubuntu 24.04+（含 WSL）。

## 安装

克隆仓库后，以普通用户在交互式终端中执行对应命令：

| 环境 | 命令 |
| --- | --- |
| Ubuntu / WSL | `bash scripts/bootstrap/ubuntu-wsl.sh` |
| Arch Linux | `bash scripts/bootstrap/arch.sh` |
| Arch + Kanata | `bash scripts/bootstrap/arch.sh --kanata` |
| Arch 桌面（基础安装后） | `bash scripts/bootstrap/arch-desktop.sh` |

安装时，待覆盖的现有受管配置默认备份到 `~/.local/state/dotfiles/backups/`（或 `$XDG_STATE_HOME/dotfiles/backups/`）。

## 日常使用

- `chezmoi diff` / `chezmoi apply`：查看差异 / 应用配置。
- `chezmoi update`：拉取并应用最新配置。
- `sysup`：更新系统及开发工具。
- `agy`、`agy1`、`agy2`：默认跳过工具权限确认。

## 维护

更新 mise 工具后，执行 `mise lock --check --global`，再将锁文件与 npm 依赖快照同步回仓库：

- `chezmoi add ~/.config/mise/mise.lock`
- `chezmoi forget --force ~/.config/mise/locks && chezmoi add --recursive --exact ~/.config/mise/locks`

锁文件与依赖快照一并提交。
