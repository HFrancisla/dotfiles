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

`arch.sh` 与 `ubuntu-wsl.sh` 只保留平台差异，共享逻辑位于 `scripts/bootstrap/common.sh`。从本地 clone/fork 运行时会直接加载同目录的公共脚本；通过 GitHub raw URL 管道执行时，如果本地不存在公共脚本，则默认从本仓库 `main` 分支下载。对 fork 或其他分支执行 raw 脚本时，可通过 `DOTFILES_BOOTSTRAP_COMMON_URL` 指定与入口脚本匹配的 `common.sh`。

从已有 clone/fork 启动时，该 Git 仓库会自动成为唯一的 chezmoi source，安装器不会自动 pull、rebase 或修改其工作区。Raw URL 安装默认使用 `~/workspace/personal/dotfiles` 和 `https://github.com/HFrancisla/dotfiles.git`；可分别通过 `DOTFILES_SOURCE_DIR` 与 `DOTFILES_REPO_URL` 覆盖。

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

## mise 工具更新

全局工具由 mise 管理，npm 工具使用其内置 aube 安装器。`~/.config/mise/mise.lock` 与 `locks/` 固定工具版本、制品元数据和 npm 完整依赖图，bootstrap 使用 `mise install --locked` 安装。

使用 `mise upgrade --global -y` 更新全局工具，不使用各工具自身的 updater；Pi 仅用 `pi update` 更新扩展。验证更新后的工具后，先执行 `chezmoi add ~/.config/mise/mise.lock`，再执行 `chezmoi forget --force ~/.config/mise/locks && chezmoi add --recursive --exact ~/.config/mise/locks` 重建 source 侧 sidecar 快照，提交前检查 Git diff。锁文件与 sidecar 必须一起更新。

Mermaid 暂时设置了 70 天最小发布时间，以避开当前较新的 Puppeteer 依赖图触发 aube no-downgrade 信任策略的问题；只有确认新的依赖图无需例外即可通过后再移除该限制。

## 验证

执行 `bash scripts/check/all.sh` 运行语法、静态分析、bootstrap 行为、chezmoi 渲染/应用、权限以及关键工具行为回归。检查过程不需要 root，不安装软件包，也不操作硬件。桌面驱动、Wayland、音频和 Kanata 仍需在目标 Arch 机器上做最终实机验证。
