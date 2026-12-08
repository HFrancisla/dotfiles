# dotfiles

面向 Linux x86-64 的个人 dotfiles，使用 [chezmoi](https://www.chezmoi.io/) 管理，目标环境为 Arch Linux 与 Ubuntu 24.04+（原生或 WSL）。

## 技术栈

- Shell：Zsh、Oh My Zsh、Starship
- 编辑器：Neovim（LazyVim）
- 终端工具：tmux、Yazi、fzf、zoxide、eza、bat、fd、ripgrep
- 开发工具：Git、GitHub CLI、mise、uv、GDB
- 数据库客户端：psql、pgcli、mycli、iredis、pspg；数据库服务端只在容器中运行
- Arch 桌面：Hyprland、Waybar、Anyrun、Kanata

## 安装

安装脚本必须由普通用户在交互式终端（TTY）中运行。基础安装器会在开始时获取一次 `sudo` 授权，随后安装依赖、初始化 chezmoi、非交互应用配置并执行安装后验证。

| 环境 | 命令 |
| --- | --- |
| Ubuntu 24.04+ / WSL | `bash scripts/bootstrap/ubuntu-wsl.sh` |
| Arch Linux | `bash scripts/bootstrap/arch.sh` |
| Arch + Kanata | `bash scripts/bootstrap/arch.sh --kanata` |
| Arch 桌面（基础安装完成后） | `bash scripts/bootstrap/arch-desktop.sh` |

先将仓库 clone 到本地，再从该 checkout 执行安装命令。安装器直接使用当前仓库作为唯一的 chezmoi source，不支持 raw URL 管道安装，也不会自动 clone、pull、rebase 或修改工作区，确保脚本、配置与锁文件来自同一版本。

平台入口保留各自的软件包和硬件差异，共享安装、部署及验证逻辑集中在 `scripts/bootstrap/common.sh`。

Git identity 不从 dotfiles 仓库作者推断。优先使用 `DOTFILES_GIT_NAME` 与 `DOTFILES_GIT_EMAIL`，其次使用当前用户的全局 Git 配置；信息不完整时不生成 `user.name` / `user.email`，安装仍继续。

配置发生变化并准备强制应用前，现有受管文件和符号链接会备份到 `$XDG_STATE_HOME/dotfiles/backups/`，通常为 `~/.local/state/dotfiles/backups/`。仅在明确不需要备份时设置 `DOTFILES_BACKUP_EXISTING=0`。已有的 `RUSTUP_DIST_SERVER` 与 `RUSTUP_UPDATE_ROOT` 会被保留，否则使用当前 USTC 默认镜像。

基础安装器只支持 Linux x86-64，因为仓库中的 mise 锁快照按 `linux-x64` 固定。Ubuntu 要求 24.04 或更高版本。Arch 桌面与可选 Kanata 配置要求可用的 systemd 用户会话。

桌面配置要求 Hyprland 0.57+。NVIDIA 机器若没有已安装且受支持的驱动，可通过 `NVIDIA_DRIVER_PACKAGE` 指定与 GPU 匹配的驱动包。机器专属 Hyprland 覆盖统一放在 `~/.config/hypr/local.lua`。

## 日常使用

- `chezmoi diff`：查看 source 与目标文件的差异。
- `chezmoi apply`：应用当前 source。
- `chezmoi update`：拉取 source 上游后应用。
- `chezmoi init`：修改 `.chezmoi.toml.tmpl` 后重新生成 chezmoi 配置。
- `ya pkg upgrade`：更新 Yazi 插件锁；确认后用 chezmoi 将新的 `package.toml` 收回仓库。

桌面配置只部署到 Arch。共享 SSH 默认项位于 `~/.ssh/config.d/10-dotfiles.conf`；机器专属 SSH 配置保留在 `~/.ssh/config` 并具有更高优先级。凭据和运行时状态均不进入仓库。

AGY 的 `agy`、`agy1`、`agy2` 默认使用 `--dangerously-skip-permissions` 自动批准工具权限；多账号 profile 只隔离配置和凭据，并非文件系统安全沙箱。tmux 前缀键使用 `Ctrl+Space`，如与输入法快捷键冲突，应调整输入法快捷键。

## 日常维护

`sysup` 是 Zsh 更新函数，按平台升级系统包、Homebrew（Ubuntu）、mise 全局工具、uv CLI 和 Rust。各管理器独立执行，APT 索引失败时跳过 APT 升级，其他阶段仍继续；仅在有失败时输出失败汇总并返回非零状态，全部成功时不额外输出汇总。使用 `uv tool list`、`chezmoi verify` 等原生命令检查日常状态，bootstrap 自带运行时归属验证。

系统包管理器提供基础工具链，Ubuntu 的 Homebrew 提供通用 CLI，mise 管理 Node、Go、Java、Lua、uv 等全局开发工具，uv 管理 Python 解释器及独立 CLI，Rustup 管理 Rust。全局 uv CLI 安装清单集中在 `common.sh` 的 `setup_uv_tools()`。全局 Python 使用 uv 原生 `uv python install --default cpython` 管理。默认使用 PyPI，需要镜像时按环境设置 `UV_DEFAULT_INDEX`。

全局 npm 工具通过 mise 内置 aube 安装器管理。`~/.config/mise/mise.lock` 与 `locks/` 固定工具版本、制品元数据和 npm 完整依赖图，bootstrap 先使用 `mise lock --check --global` 校验，再使用 `mise install --locked` 安装。更新并验证全局工具后（先执行 `mise lock --check --global`），执行 `chezmoi add ~/.config/mise/mise.lock`，再执行 `chezmoi forget --force ~/.config/mise/locks && chezmoi add --recursive --exact ~/.config/mise/locks` 重建 source 侧 sidecar 快照（需要先 forget，避免残留旧版本）。随后检查 Git diff，锁与 sidecar 一起提交；若同步中断，重新执行同步命令。不要使用 mise 所管理工具的自身 updater；Pi 仅用 `pi update` 更新扩展。

Mermaid 暂时设置了 70 天最小发布时间，以避开当前较新的 Puppeteer 依赖图触发 aube no-downgrade 信任策略的问题；只有确认新的依赖图无需例外即可通过后再移除该限制。

Zsh 的 `dot_zshrc` 负责交互环境与模块加载，`alias.zsh` 定义纯 alias，`functions.zsh.tmpl` 管理通用函数及平台相关逻辑，`agy.zsh` 和 `gpall.zsh` 分别管理 AGY 与 Git 批量更新。文件列表使用 `ls` / `l`（简洁列表）、`ll`（详细列表）、`la`（详细列表含隐藏文件）、`lt`（两层目录树）；`cat` 保持原生语义，使用 `bat` 高亮阅读。`proxy [host] [port]` 支持 WSL 自动识别 NAT/mirrored 网络、显式地址及端口，并保留本地服务的代理排除项；`unproxy` 取消代理。Docker 的 `dprune` 不再默认清理 volumes，仅使用现代 Compose 子命令。

## 验证

执行 `bash scripts/check/all.sh`，按静态检查、bootstrap 行为、配置渲染、数据库、GPU、Zsh、应用配置七组运行回归。统一 Shell 测试入口与 Python 安装行为测试保留原有验证覆盖，并模拟更新阶段失败。mise 部分在隔离的空安装目录执行原生锁校验及锁定安装预检，不依赖本机已安装的工具。检查过程不需要 root，不安装软件包，也不操作硬件。桌面驱动、Wayland、音频和 Kanata 仍需在目标 Arch 机器上做最终实机验证。
