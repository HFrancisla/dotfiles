#!/bin/bash
# Ubuntu / WSL bootstrap。可在仓库中直接执行，也可从 raw URL 管道执行。

set -Eeuo pipefail

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
	echo -e "\033[0;31m[ERROR]\033[0m 此脚本需要 Bash 4.4+，当前版本: $BASH_VERSION" >&2
	exit 1
fi

trap 'echo -e "\033[0;31m[ERROR]\033[0m 安装过程中发生错误 (行 $LINENO)，请检查输出信息" >&2; exit 1' ERR

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

info() { echo -e "${BLUE}[INFO]${NC}    $*"; }
success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC}    $*"; }
error() { echo -e "${RED}[ERROR]${NC}   $*" >&2; }
step() { echo -e "\n${CYAN}${BOLD}▸ $*${NC}"; }

if (( EUID == 0 )); then
	error "请以普通用户运行安装脚本，不要使用 sudo bash"
	exit 1
fi

detect_os() {
	if [ -f /etc/os-release ]; then
		. /etc/os-release
		OS_ID="$ID"
	else
		OS_ID="unknown"
	fi

	if [ "$OS_ID" != "ubuntu" ]; then
		error "此脚本仅适用于 Ubuntu（原生或 WSL），检测到: $OS_ID"
		exit 1
	fi

	IS_WSL=false
	if grep -qEi "(Microsoft|WSL)" /proc/version 2>/dev/null; then
		IS_WSL=true
	fi

	info "检测到操作系统: ${BOLD}${OS_ID}${NC}"
	if $IS_WSL; then
		info "检测到 WSL 环境"
	fi
}

install_prerequisites() {
	step "检查基础依赖 (git, curl, zsh, build-essential)"

	# 使用实体包，避免虚拟包或过渡包导致重复安装；Lua 由 mise 编译。
	local prerequisites=(
		git curl zsh build-essential
		libreadline-dev libncurses-dev pkgconf
		procps file bind9-dnsutils gnupg iproute2 openssh-client
		strace ltrace bpftrace bpfcc-tools bubblewrap
		gdb postgresql-client less unzip
	)
	local missing=() pkg
	for pkg in "${prerequisites[@]}"; do
		# 仅检查实际安装状态和错误标记，不把 hold 等选择状态误判为缺失。
		if [[ "$(dpkg-query -W -f='${db:Status-Eflag} ${db:Status-Status}' "$pkg" 2>/dev/null)" != "ok installed" ]]; then
			missing+=("$pkg")
		fi
	done
	if [ ${#missing[@]} -gt 0 ]; then
		info "安装缺失的基础依赖: ${missing[*]}"
		sudo apt-get update -qq
		sudo apt-get install -y -qq "${missing[@]}"
	fi

	success "基础依赖已就绪"
}

install_homebrew() {
	step "检查 Homebrew"

	local brew_bin brew_env installer
	if command -v brew &>/dev/null; then
		brew_bin=$(command -v brew)
	elif [ -x /home/linuxbrew/.linuxbrew/bin/brew ]; then
		brew_bin=/home/linuxbrew/.linuxbrew/bin/brew
	else
		info "正在安装 Homebrew..."
		installer=$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)
		# 非交互安装需要可用的 sudo 凭据。
		sudo -v
		NONINTERACTIVE=1 /bin/bash -c "$installer"
		brew_bin=/home/linuxbrew/.linuxbrew/bin/brew
	fi

	# 已安装但尚未加入 PATH 的 Homebrew 也必须初始化当前脚本环境。
	brew_env=$("$brew_bin" shellenv bash)
	eval "$brew_env"
	command -v brew >/dev/null
	success "Homebrew 已就绪"
}

install_packages() {
	step "安装核心工具包"

	info "更新 Homebrew 软件源..."
	brew update --quiet

	local CORE_PACKAGES=(
		chezmoi
		git
		neovim
		tmux
		starship
		fzf
		yazi
	)

	local MODERN_CLI_PACKAGES=(
		eza
		zoxide
		bat
		ripgrep
		fd
		sd
		dust
		duf
		procs
		gping
		tealdeer
	)

	local MONITOR_PACKAGES=(
		btop
		htop
		bottom
		fastfetch
		gdu
		ncdu
		bandwhich
		trippy
		mtr
		progress
	)

	local DEV_PACKAGES=(
		llvm
		mise
		shellcheck
		gh
		lazygit
		serpl
		jq
		yq
		dasel
		xmlstarlet
		repren
		diff-so-fancy
		sqlite
		dive
		trivy
	)

	local DB_PACKAGES=(
		pgcli
		mycli
		iredis
		pspg
	)

	local PREVIEW_PACKAGES=(
		ffmpeg
		imagemagick
		poppler
		glow
	)

	local UTIL_PACKAGES=(
		dos2unix
		pandoc
		pv
	)

	local ALL_PACKAGES=(
		"${CORE_PACKAGES[@]}"
		"${MODERN_CLI_PACKAGES[@]}"
		"${MONITOR_PACKAGES[@]}"
		"${DEV_PACKAGES[@]}"
		"${DB_PACKAGES[@]}"
		"${PREVIEW_PACKAGES[@]}"
		"${UTIL_PACKAGES[@]}"
		sevenzip
	)

	local to_install=()
	for pkg in "${ALL_PACKAGES[@]}"; do
		if ! brew list "$pkg" &>/dev/null; then
			to_install+=("$pkg")
		fi
	done

	if [ ${#to_install[@]} -eq 0 ]; then
		info "所有核心工具包已是最新，跳过安装"
	else
		info "使用 brew 安装 ${#to_install[@]} 个缺失的包..."
		if ! brew install "${to_install[@]}"; then
			warn "部分包可能安装失败，尝试逐个安装..."
			local failed=()
			for pkg in "${to_install[@]}"; do
				if ! brew install "$pkg"; then
					failed+=("$pkg")
				fi
			done
			if [ ${#failed[@]} -gt 0 ]; then
				error "以下 Homebrew 包安装失败: ${failed[*]}"
				return 1
			fi
		fi
	fi

	# llvm 是 Homebrew keg-only；让当前 bootstrap 进程立即可用，
	# 与 ~/.zshenv 中的长期 PATH 配置保持一致。
	local llvm_prefix
	llvm_prefix=$(brew --prefix llvm)
	export PATH="$llvm_prefix/bin:$PATH"

	success "核心工具包安装完成"
}

setup_runtime_dirs() {
	step "准备运行时目录"

	local state_dir="$HOME/.local/state"
	mkdir -p \
		"$state_dir/gdb" \
		"$state_dir/postgresql" \
		"$state_dir/zsh" \
		"$state_dir/mycli" \
		"$state_dir/pgcli" \
		"$state_dir/iredis" \
		"$state_dir/less" \
		"$state_dir/mysql" \
		"$state_dir/redis-cli" \
		"$HOME/.ssh"
	chmod 700 "$state_dir"/{gdb,postgresql,zsh,mycli,pgcli,iredis,less,mysql,redis-cli}
	chmod 700 "$HOME/.ssh"

	success "运行时目录已就绪"
}

setup_mise() {
	step "初始化 mise 运行时和 CLI 工具"

	if ! command -v mise &>/dev/null; then
		error "mise 未安装，无法初始化运行时和 CLI 工具"
		return 1
	fi

	# 使用系统 GnuPG，避免 Homebrew gpg 与系统 keyboxd 版本冲突。
	# 保留 mise 的 Node.js 签名校验，不设置 MISE_NODE_VERIFY=false。
	# 全局配置只有静态 tools/settings，不需要 trust；直接安装所有配置工具。
	info "安装 mise 配置的运行时和 CLI 工具..."
	if ! PATH="/usr/bin:$PATH" MISE_NODE_VERIFY=true MISE_NODE_GPG_VERIFY=true mise install --yes; then
		error "mise 工具安装失败"
		return 1
	fi
	mise reshim
	# 非交互式 Bash 不依赖 PROMPT_COMMAND；安装后一次性加载实际工具环境。
	local mise_env
	mise_env=$(mise env -s bash)
	eval "$mise_env"
	# mise 自带 LuaRocks，校验其解释器版本，避免系统 LuaRocks 指向其他 Lua。
	if [[ "$(mise exec -- lua -e 'print(_VERSION)')" != "Lua 5.1" ]] ||
	   [[ "$(mise exec -- luarocks config lua_version)" != "5.1" ]]; then
		error "mise Lua 与 LuaRocks 版本不一致"
		return 1
	fi

	success "mise 工具环境初始化完成"
}

install_rustup() {
	step "安装 Rustup (Rust 官方工具链)"

	local CARGO_ENV="$HOME/.cargo/env"

	if [ -f "$CARGO_ENV" ]; then
		# shellcheck source=/dev/null
		source "$CARGO_ENV"
	fi

	if command -v rustup &>/dev/null; then
		info "Rustup 已安装"
	else
		info "正在安装 Rustup (使用 USTC 镜像加速)..."
		export RUSTUP_DIST_SERVER=https://mirrors.ustc.edu.cn/rust-static
		export RUSTUP_UPDATE_ROOT=https://mirrors.ustc.edu.cn/rust-static/rustup
		local installer
		installer=$(curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs)
		sh -s -- -y --no-modify-path <<<"$installer"
		success "Rustup 安装完成"
	fi

	if [ -f "$CARGO_ENV" ]; then
		# shellcheck source=/dev/null
		source "$CARGO_ENV"
	fi

	if ! command -v rustup &>/dev/null; then
		error "Rustup 安装后仍不可用"
		return 1
	fi
	info "确保核心组件已安装 (clippy, rust-analyzer)..."
	rustup component add clippy rust-analyzer
}

setup_neovim_providers() {
	step "配置 Neovim 运行环境 (Python)"

	# options.lua 固定使用该虚拟环境作为 Python provider。
	local NVIM_VENV="$HOME/.virtualenvs/nvim-python"

	if ! command -v uv &>/dev/null; then
		error "uv 未安装，无法配置 Neovim Python provider"
		return 1
	fi

	info "使用 uv 创建 Neovim 专属 Python 虚拟环境: $NVIM_VENV"
	if [ ! -d "$NVIM_VENV" ]; then
		uv venv "$NVIM_VENV" -q
	fi
	info "安装 pynvim 到虚拟环境..."
	uv pip install -p "$NVIM_VENV" pynvim -q
	success "Python 虚拟环境配置完成"
}

install_oh_my_zsh() {
	step "检查 Oh My Zsh"

	local OMZ_DIR="$HOME/.oh-my-zsh"

	if [ -r "$OMZ_DIR/oh-my-zsh.sh" ]; then
		info "Oh My Zsh 已安装"
	elif [ -e "$OMZ_DIR" ]; then
		error "Oh My Zsh 目录存在但不完整: $OMZ_DIR，请检查后重试"
		return 1
	else
		info "正在安装 Oh My Zsh..."
		# 不启动 Zsh、不切换默认 shell，也不覆盖现有 .zshrc。
		local installer
		installer=$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)
		ZSH="$OMZ_DIR" sh -c "$installer" "" \
			--unattended --keep-zshrc
		success "Oh My Zsh 安装完成"
	fi

	install_zsh_plugins
}

install_zsh_plugins() {
	step "安装 Zsh 第三方插件"

	# Ubuntu 将第三方插件安装到 OMZ custom 目录。
	local ZSH_CUSTOM="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
	local plugins_dir="$ZSH_CUSTOM/plugins"
	mkdir -p "$plugins_dir"

	local -A ZSH_PLUGIN_REPOS=(
		[zsh-completions]="https://github.com/zsh-users/zsh-completions.git"
		[zsh-autosuggestions]="https://github.com/zsh-users/zsh-autosuggestions.git"
		[zsh-syntax-highlighting]="https://github.com/zsh-users/zsh-syntax-highlighting.git"
	)

	for plugin_name in "${!ZSH_PLUGIN_REPOS[@]}"; do
		local plugin_dir="$plugins_dir/$plugin_name"
		local plugin_entry
		case "$plugin_name" in
			zsh-completions) plugin_entry="$plugin_dir/src" ;;
			*) plugin_entry="$plugin_dir/$plugin_name.plugin.zsh" ;;
		esac
		if [ -e "$plugin_entry" ]; then
			info "插件已存在: $plugin_name (跳过)"
		elif [ -e "$plugin_dir" ]; then
			error "插件目录存在但不完整: $plugin_dir"
			return 1
		else
			info "克隆插件: $plugin_name"
			git clone --depth 1 "${ZSH_PLUGIN_REPOS[$plugin_name]}" "$plugin_dir"
		fi
	done

	# zsh-shift-select: 统一安装到 OMZ custom 目录
	local shift_select_dir="$ZSH_CUSTOM/plugins/zsh-shift-select"

	if [ -r "$shift_select_dir/zsh-shift-select.plugin.zsh" ]; then
		info "插件已存在: zsh-shift-select (跳过)"
	elif [ -e "$shift_select_dir" ]; then
		error "插件目录存在但不完整: $shift_select_dir"
		return 1
	else
		info "克隆插件: zsh-shift-select (Shift+Arrow 文本选择)"
		mkdir -p "$(dirname "$shift_select_dir")"
		git clone --depth 1 https://github.com/jirutka/zsh-shift-select.git "$shift_select_dir"
	fi

	success "Zsh 插件安装完成"
}

install_tpm() {
	step "检查 Tmux Plugin Manager (TPM)"

	local TPM_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/tmux/plugins/tpm"

	if [ -x "$TPM_DIR/tpm" ]; then
		info "TPM 已安装"
	else
		info "正在安装 TPM..."
		if [ -e "$TPM_DIR" ]; then
			error "TPM 目录存在但不完整: $TPM_DIR，请检查后重试"
			return 1
		fi
		mkdir -p "$(dirname "$TPM_DIR")"
		git clone --depth 1 https://github.com/tmux-plugins/tpm "$TPM_DIR"
		success "TPM 安装完成"
	fi
}

apply_dotfiles() {
	step "使用 chezmoi 应用 dotfiles"

	local CHEZMOI_SOURCE="$HOME/workspace/personal/dotfiles"
	local DOTFILES_REPO="https://github.com/HFrancisla/dotfiles.git"

	# 开发仓库本身就是唯一的 chezmoi source，不再维护 ~/.local/share/chezmoi 的第二份 clone。
	if [ ! -e "$CHEZMOI_SOURCE/.git" ]; then
		info "正在克隆 dotfiles 开发仓库到: $CHEZMOI_SOURCE"

		# 如果存在非 Git 目录，先备份以防冲突
		if [ -d "$CHEZMOI_SOURCE" ]; then
			local backup_name
			backup_name="${CHEZMOI_SOURCE}.bak.$(date +%Y%m%d%H%M%S)"
			warn "发现已存在的非 Git 目录，正在备份到: $backup_name"
			mv "$CHEZMOI_SOURCE" "$backup_name"
		fi

		mkdir -p "$(dirname "$CHEZMOI_SOURCE")"
		chezmoi init --source "$CHEZMOI_SOURCE" "$DOTFILES_REPO"
		success "dotfiles 开发仓库已由 chezmoi 初始化"
	else
		info "使用已有 dotfiles 开发仓库；不自动 pull/rebase 或修改 Git 工作区"
		git -C "$CHEZMOI_SOURCE" rev-parse --is-inside-work-tree >/dev/null
		# 重新渲染 chezmoi 配置，确保 sourceDir 与当前开发仓库一致。
		chezmoi init --source "$CHEZMOI_SOURCE"
		success "已绑定现有本地 dotfiles 仓库"
	fi

	if [ "$(chezmoi source-path)" != "$CHEZMOI_SOURCE" ]; then
		error "chezmoi sourceDir 未正确指向开发仓库: $(chezmoi source-path)"
		return 1
	fi
	success "chezmoi source 已绑定到开发仓库"

	info "应用 dotfiles (diff 预览)..."
	local diff_output
	# 捕获 diff 时禁用交互式分页器；诊断信息保留在 stderr。
	if ! diff_output=$(chezmoi diff --no-pager --color=false); then
		error "chezmoi diff 失败，停止部署以避免基于无效配置继续执行"
		return 1
	fi

	if [ -z "$diff_output" ]; then
		info "没有检测到差异 (当前配置已经是最新的)"
	else
		printf '%s\n\n' "$diff_output"
		echo -e "${YELLOW}${BOLD}即将应用以上更改到家目录。${NC}"
		local confirm
		if ! read -rp "是否继续? [y/N] " confirm </dev/tty || [[ ! "$confirm" =~ ^[Yy]$ ]]; then
			error "已取消 dotfiles 应用；后续步骤依赖已应用的配置，因此停止部署"
			return 1
		fi
	fi

	# 保留 chezmoi 的冲突确认，但禁止 apply 的详细输出进入分页器。
	chezmoi apply -v --no-pager --color=false
	# 跳过冲突文件时 apply 也可能返回成功；必须验证实际部署结果。
	if ! chezmoi verify --no-pager --color=false; then
		error "dotfiles 未完全应用，请处理剩余差异后重试"
		return 1
	fi
	success "Dotfiles 已成功应用"
}

install_yazi_plugins() {
	step "安装 Yazi 插件"

	if ! command -v ya &>/dev/null; then
		error "ya 命令未找到，无法安装 Yazi 插件"
		return 1
	fi

	info "正在安装 Yazi 插件包..."
	ya pkg install

	success "Yazi 插件安装完成"
}

set_default_shell() {
	step "检查默认 Shell"

	local current_shell zsh_path=/usr/bin/zsh confirm
	current_shell=$(getent passwd "$(id -un)" | cut -d: -f7)
	if [ ! -x "$zsh_path" ] || [ -z "$current_shell" ]; then
		error "无法确定系统 Zsh 或当前登录 Shell"
		return 1
	fi

	if [ "$(readlink -f "$current_shell")" = "$(readlink -f "$zsh_path")" ]; then
		info "默认 Shell 已经是 Zsh"
		return 0
	fi

	echo -e "${YELLOW}当前默认 Shell: ${current_shell}${NC}"
	if ! read -rp "是否将默认 Shell 切换为 Zsh? [Y/n] " confirm </dev/tty; then
		warn "未收到确认，跳过 Shell 切换"
		return 0
	fi
	confirm=${confirm:-Y}

	if [[ "$confirm" =~ ^[Yy]$ ]]; then
		if ! grep -Fxq "$zsh_path" /etc/shells; then
			info "将 $zsh_path 添加到 /etc/shells ..."
			printf '%s\n' "$zsh_path" | sudo tee -a /etc/shells >/dev/null
		fi
		chsh -s "$zsh_path"
		success "默认 Shell 已切换为 Zsh (重新登录后生效)"
	else
		warn "已跳过 Shell 切换，你可以稍后执行: chsh -s $zsh_path"
	fi
}

install_tmux_plugins() {
	step "安装 Tmux 插件"

	local TPM_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/tmux/plugins/tpm"

	if [ ! -x "$TPM_DIR/bin/install_plugins" ]; then
		error "TPM 安装脚本未找到: $TPM_DIR/bin/install_plugins"
		return 1
	fi

	info "正在安装 Tmux 插件..."
	"$TPM_DIR/bin/install_plugins"

	success "Tmux 插件安装完成"
}

post_install_check() {
	step "安装验证"

	local all_ok=true
	local tools=(
		chezmoi git zsh nvim tmux
		starship fastfetch btop htop fzf
		eza zoxide fd bat rg sd
		dust duf procs gping tldr
		diff-so-fancy yazi lazygit serpl jq yq dasel xmlstarlet repren gh
		bandwhich trip mtr progress
		clang luarocks sqlite3 dive trivy shellcheck
		mise uv btm ncdu glow
		ffmpeg pdftotext pandoc dos2unix pv less unzip
		gdb psql pgcli mycli iredis pspg
		node npm pnpm tree-sitter lua python3 java go
		neovim-node-host mmdc opencode pi voyager paseo
		rustup cargo rustc clippy-driver rust-analyzer
	)

	# 验证可能因发行版版本不同而改名的命令。
	local tools_with_alt=(
		"gdu|gdu-go"     # gdu vs gdu-go (Homebrew Linux 可能避免与 coreutils du 冲突)
		"magick|convert" # ImageMagick v7 vs v6
		"7zz|7z"         # 7zip vs p7zip
	)

	echo ""
	printf "  %-18s %s\n" "Tool" "Status"
	printf "  %-18s %s\n" "------------------" "------"

	for tool in "${tools[@]}"; do
		local resolved
		resolved=$(command -v "$tool" 2>/dev/null) || resolved=""
		if [[ "$resolved" == */mise/shims/* ]]; then
			resolved=$(mise which "$tool" 2>/dev/null) || resolved=""
		fi
		if [[ -n "$resolved" && -x "$resolved" ]]; then
			printf "  %-18s ${GREEN}✓ 已安装${NC}\n" "$tool"
		else
			printf "  %-18s ${RED}✗ 未检测到${NC}\n" "$tool"
			all_ok=false
		fi
	done

	for entry in "${tools_with_alt[@]}"; do
		IFS='|' read -ra cmds <<<"$entry"
		local found=false found_cmd=""
		for cmd in "${cmds[@]}"; do
			if command -v "$cmd" &>/dev/null; then
				found=true
				found_cmd="$cmd"
				break
			fi
		done
		if $found; then
			printf "  %-18s ${GREEN}✓ 已安装${NC}\n" "$found_cmd"
		else
			printf "  %-18s ${RED}✗ 未检测到${NC}\n" "${cmds[0]}"
			all_ok=false
		fi
	done

	echo ""
	if $all_ok; then
		success "所有工具已就绪！"
	else
		error "安装验证失败：仍有必需工具未检测到"
		return 1
	fi
}

print_summary() {
	echo ""
	echo -e "${CYAN}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
	echo -e "${CYAN}${BOLD}║         🎉 Dotfiles 部署完成!                   ║${NC}"
	echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
	echo ""
	echo -e "  ${BOLD}后续操作:${NC}"
	echo -e "  1. 重新登录或执行 ${GREEN}exec env -u ZDOTDIR zsh${NC} 以加载新配置"
	echo -e "  2. 打开 nvim 将自动安装/同步 LazyVim 插件"
	echo -e "  3. 执行 ${GREEN}tldr --update${NC} 更新 tealdeer 缓存"
	echo ""
	echo -e "  ${BOLD}常用命令:${NC}"
	echo -e "  • ${GREEN}chezmoi edit <file>${NC}  编辑配置"
	echo -e "  • ${GREEN}chezmoi diff${NC}         查看变更"
	echo -e "  • ${GREEN}chezmoi apply${NC}        应用配置"
	echo -e "  • ${GREEN}chezmoi cd${NC}           进入 source 目录"
	echo ""
}

main() {
	if (( $# )); then
		error "用法: bash install_ubuntu_wsl.sh"
		return 2
	fi
	echo ""
	echo -e "${CYAN}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
	echo -e "${CYAN}${BOLD}║      🚀 Dotfiles 一键部署脚本 (Ubuntu/WSL)      ║${NC}"
	echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
	echo ""

	detect_os
	# 与 .zshenv 的固定 XDG 布局一致，且不加载调用目录的项目级 mise 配置。
	export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
	export XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state"
	cd "$HOME"
	install_prerequisites
	install_homebrew
	install_packages
	setup_runtime_dirs
	# 后续步骤依赖已部署的 mise/Yazi 配置。
	apply_dotfiles
	setup_mise
	install_rustup
	setup_neovim_providers
	install_oh_my_zsh
	install_tpm
	install_yazi_plugins
	install_tmux_plugins
	set_default_shell
	post_install_check
	print_summary
}

# raw URL 管道执行时，子命令不得读取 Bash 自身的脚本输入流。
if ! ( : </dev/tty ) 2>/dev/null; then
	error "安装需要可用的交互式终端 (TTY)，请在终端中运行"
	exit 1
fi
main "$@" </dev/tty
