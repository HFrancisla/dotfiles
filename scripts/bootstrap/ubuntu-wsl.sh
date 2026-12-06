#!/bin/bash
# Ubuntu / WSL bootstrap。可在仓库中直接执行，也可从 raw URL 管道执行。

set -Eeuo pipefail
umask 022

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
	echo -e "\033[0;31m[ERROR]\033[0m 此脚本需要 Bash 4.4+，当前版本: $BASH_VERSION" >&2
	exit 1
fi

trap 'echo -e "\033[0;31m[ERROR]\033[0m 安装过程中发生错误 (行 $LINENO)，请检查输出信息" >&2; exit 1' ERR

load_bootstrap_common() {
	local script_path="${BASH_SOURCE[0]:-}" common_path common_url common_tmp

	if [[ -n "$script_path" && -f "$script_path" ]]; then
		common_path="$(cd "$(dirname "$script_path")" && pwd)/common.sh"
		if [[ -r "$common_path" ]]; then
			# common.sh 路径由当前入口脚本动态解析。
			# shellcheck disable=SC1090,SC1091
			source "$common_path"
			return 0
		fi
	fi

	common_url="${DOTFILES_BOOTSTRAP_COMMON_URL:-https://raw.githubusercontent.com/HFrancisla/dotfiles/main/scripts/bootstrap/common.sh}"
	common_tmp=$(mktemp)
	if ! curl -fsSL "$common_url" -o "$common_tmp"; then
		rm -f -- "$common_tmp"
		printf '[ERROR] 无法下载 bootstrap 公共逻辑: %s\n' "$common_url" >&2
		return 1
	fi
	# shellcheck source=/dev/null
	source "$common_tmp"
	rm -f -- "$common_tmp"
}

load_bootstrap_common
export DOTFILES_PLATFORM=ubuntu

trap cleanup EXIT

if (( EUID == 0 )); then
	error "请以普通用户运行安装脚本，不要使用 sudo bash"
	exit 1
fi

detect_os() {
	if [ -f /etc/os-release ]; then
		# /etc/os-release 是系统运行时文件。
		# shellcheck disable=SC1091
		. /etc/os-release
		OS_ID="$ID"
	else
		OS_ID="unknown"
	fi

	if [ "$OS_ID" != "ubuntu" ]; then
		error "此脚本仅适用于 Ubuntu（原生或 WSL），检测到: $OS_ID"
		exit 1
	fi
	if [[ -z "${VERSION_ID:-}" ]] || ! dpkg --compare-versions "$VERSION_ID" ge 24.04; then
		error "此脚本需要 Ubuntu 24.04+，检测到版本: ${VERSION_ID:-unknown}"
		exit 1
	fi
	if [[ "$(uname -m)" != "x86_64" ]]; then
		error "当前 mise 锁文件仅支持 Linux x86-64，检测到架构: $(uname -m)"
		exit 1
	fi

	IS_WSL=false
	if grep -qEi "(Microsoft|WSL)" /proc/version 2>/dev/null; then
		IS_WSL=true
	fi

	info "检测到操作系统: ${BOLD}${OS_ID} ${VERSION_ID}${NC}"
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
		procps psmisc file bind9-dnsutils gnupg iproute2 openssh-client
		strace ltrace bpftrace bpfcc-tools bubblewrap
		gdb less unzip
		# Puppeteer/Chrome Headless Shell 运行 mmdc 所需动态库。
		libnspr4 libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 libdbus-1-3
		libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libgbm1 libxkbcommon0
		libasound2t64 libatspi2.0-0t64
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
		sudo -n apt-get update -qq
		sudo -n apt-get install -y -qq "${missing[@]}"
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

	# Homebrew 7 默认询问安装确认；bootstrap 必须保持非交互。
	# 限制并发下载，避免大量 GHCR 连接导致瞬时 TLS 失败。
	export HOMEBREW_NO_ASK=1
	export HOMEBREW_NO_AUTO_UPDATE=1
	export HOMEBREW_DOWNLOAD_CONCURRENCY="${HOMEBREW_DOWNLOAD_CONCURRENCY:-8}"

	local CORE_PACKAGES=(
		chezmoi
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
		libpq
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
		info "所有核心工具包均已安装，跳过 Homebrew 更新与安装"
	else
		info "检测到 ${#to_install[@]} 个缺失包，更新 Homebrew 软件源..."
		local update_attempt update_rc=1
		for update_attempt in 1 2 3; do
			if brew update --quiet; then
				update_rc=0
				break
			else
				update_rc=$?
			fi
			if (( update_attempt < 3 )); then
				warn "Homebrew 更新失败 (退出码: $update_rc)，重试 $((update_attempt + 1))/3..."
				sleep 2
			fi
		done
		if (( update_rc != 0 )); then
			error "Homebrew 更新失败 (退出码: $update_rc)"
			return "$update_rc"
		fi

		info "使用 brew 安装 ${#to_install[@]} 个缺失的包..."
		if ! brew install "${to_install[@]}"; then
			warn "批量安装未完成，逐个重试失败或缺失的包..."
			local failed=() install_attempt
			for pkg in "${to_install[@]}"; do
				if brew list "$pkg" &>/dev/null; then
					continue
				fi
				local installed=false
				for install_attempt in 1 2 3; do
					if brew install "$pkg"; then
						installed=true
						break
					fi
					if (( install_attempt < 3 )); then
						warn "$pkg 安装失败，重试 $((install_attempt + 1))/3..."
						sleep 2
					fi
				done
				if ! $installed; then
					failed+=("$pkg")
				fi
			done
			if [ ${#failed[@]} -gt 0 ]; then
				error "以下 Homebrew 包安装失败: ${failed[*]}"
				return 1
			fi
		fi
	fi

	# llvm/libpq 都是 Homebrew keg-only；让当前 bootstrap 进程立即可用，
	# 与 ~/.zshenv 中的长期 PATH 配置保持一致。
	local llvm_prefix libpq_prefix
	llvm_prefix=$(brew --prefix llvm)
	libpq_prefix=$(brew --prefix libpq)
	export PATH="$llvm_prefix/bin:$libpq_prefix/bin:$PATH"

	success "核心工具包安装完成"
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

main() {
	if (( $# )); then
		error "用法: bash scripts/bootstrap/ubuntu-wsl.sh"
		return 2
	fi
	echo ""
	echo -e "${CYAN}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
	echo -e "${CYAN}${BOLD}║      🚀 Dotfiles 一键部署脚本 (Ubuntu/WSL)      ║${NC}"
	echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
	echo ""

	detect_os
	prepare_sudo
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
	setup_uv_python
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
main "$@" </dev/null
