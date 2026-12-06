#!/bin/bash
# Arch Linux bootstrap。可在仓库中直接执行，也可从 raw URL 管道执行。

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
export DOTFILES_PLATFORM=arch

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

	if [ "$OS_ID" != "arch" ]; then
		error "此脚本仅适用于 Arch Linux，检测到: $OS_ID"
		exit 1
	fi
	if [[ "$(uname -m)" != "x86_64" ]]; then
		error "当前 mise 锁文件仅支持 Linux x86-64，检测到架构: $(uname -m)"
		exit 1
	fi

	# AUR 构建固定优先使用系统工具链。
	export PATH="/usr/bin:$PATH"

	info "检测到操作系统: ${BOLD}${OS_ID}${NC}"
}

install_prerequisites() {
	step "检查基础依赖 (git, curl, zsh, base-devel)"

	info "同步软件源并升级系统..."
	sudo -n pacman -Syu --noconfirm

	# 显式声明 mise 编译 Lua 和 Mermaid/Puppeteer Chromium 运行所需的系统库。
	# Arch 的开发头文件随库一起提供。
	local prerequisites=(
		git curl zsh base-devel
		readline ncurses pkgconf
		gnupg bind iproute2 openssh
		strace ltrace bpftrace bcc-tools bubblewrap less unzip
		at-spi2-core libxcomposite libxdamage libxrandr libxkbcommon
	)
	local missing=() pkg
	for pkg in "${prerequisites[@]}"; do
		if ! pacman -Qi "$pkg" &>/dev/null; then
			missing+=("$pkg")
		fi
	done

	if [ ${#missing[@]} -gt 0 ]; then
		info "安装缺失的基础依赖: ${missing[*]}"
		sudo -n pacman -S --needed --noconfirm "${missing[@]}"
	fi

	if ! command -v yay &>/dev/null; then
		warn "未检测到 yay，正在安装..."
		install_yay
	fi

	success "基础依赖已就绪"
}

install_yay() (
	info "从源码编译安装 yay..."
	local yay_dir
	yay_dir=$(mktemp -d)
	trap 'rm -rf "$yay_dir"' EXIT
	git clone --depth 1 https://aur.archlinux.org/yay.git "$yay_dir/yay"
	(cd "$yay_dir/yay" && makepkg -si --noconfirm)
	rm -rf "$yay_dir"
	trap - EXIT
	success "yay 安装完成"
)

install_packages() {
	step "安装核心工具包"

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
		clang
		mise
		gdb
		shellcheck
		github-cli
		lazygit
		serpl
		jq
		yq
		dasel
		xmlstarlet
		diff-so-fancy
		sqlite
		dive
		trivy
	)

	local DB_PACKAGES=(
		postgresql-libs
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
		pandoc-cli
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
		7zip
	)

	local to_install=()
	for pkg in "${ALL_PACKAGES[@]}"; do
		if ! pacman -Qi "$pkg" &>/dev/null; then
			to_install+=("$pkg")
		fi
	done

	if [ ${#to_install[@]} -eq 0 ]; then
		info "所有核心工具包已是最新，跳过安装"
	else
		info "使用 yay 安装 ${#to_install[@]} 个缺失的包..."
		if ! yay -S --needed --noconfirm "${to_install[@]}"; then
			warn "部分包可能安装失败，尝试逐个安装..."
			local failed=()
			for pkg in "${to_install[@]}"; do
				if ! yay -S --needed --noconfirm "$pkg"; then
					failed+=("$pkg")
				fi
			done
			if [ ${#failed[@]} -gt 0 ]; then
				error "以下核心包安装失败: ${failed[*]}"
				return 1
			fi
		fi
	fi

	success "核心工具包安装完成"
}

setup_hyprland_local_lua() {
	step "初始化 Hyprland local 配置占位文件"

	local HYPR_DIR="$HOME/.config/hypr"
	mkdir -p "$HYPR_DIR"
	touch "$HYPR_DIR/local.lua"

	success "Hyprland local.lua 已就绪"
}

install_zsh_plugins() {
	step "安装 Zsh 第三方插件"

	local ZSH_PKGS=(
		zsh-completions
		zsh-autosuggestions
		zsh-syntax-highlighting
	)
	local to_install=()
	for pkg in "${ZSH_PKGS[@]}"; do
		if ! pacman -Qi "$pkg" &>/dev/null; then
			to_install+=("$pkg")
		fi
	done

	if [ ${#to_install[@]} -gt 0 ]; then
		info "使用 yay 安装 ${#to_install[@]} 个缺失的 Zsh 插件..."
		yay -S --needed --noconfirm "${to_install[@]}"
	else
		info "所有 Zsh 插件均已安装，跳过"
	fi

	# zsh-shift-select: AUR 中没有此包，统一安装到 OMZ custom 目录
	local ZSH_CUSTOM="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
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

setup_kanata() {
	step "配置 Kanata 键盘映射工具"

	if ! pacman -Qi kanata-bin &>/dev/null; then
		info "使用 yay 安装 kanata-bin..."
		yay -S --needed --noconfirm kanata-bin
		success "kanata-bin 安装完成"
	else
		info "kanata-bin 已安装"
	fi

	# 先解析配置，再申请输入设备权限。
	/usr/bin/kanata --check --cfg "$HOME/.config/kanata/kanata.kbd"

	# Kanata 需要 input 读权限和 uinput 写权限。
	info "配置 uinput 权限..."

	if ! getent group uinput &>/dev/null; then
		info "创建 uinput 系统组..."
		sudo -n groupadd --system uinput
	fi

	if ! grep -qw input <<<"$(id -nG "$(id -un)")"; then
		info "将 $(id -un) 添加到 input 组..."
		sudo -n usermod -aG input "$(id -un)"
	fi
	if ! grep -qw uinput <<<"$(id -nG "$(id -un)")"; then
		info "将 $(id -un) 添加到 uinput 组..."
		sudo -n usermod -aG uinput "$(id -un)"
	fi

	local UDEV_RULE='/etc/udev/rules.d/99-dotfiles-kanata.rules'
	local UDEV_CONTENT='KERNEL=="uinput", MODE="0660", GROUP="uinput", OPTIONS+="static_node=uinput"'
	if [ ! -f "$UDEV_RULE" ] || ! grep -Fxq "$UDEV_CONTENT" "$UDEV_RULE"; then
		info "创建 udev 规则: $UDEV_RULE"
		echo "$UDEV_CONTENT" | sudo -n tee "$UDEV_RULE" >/dev/null
		sudo -n udevadm control --reload-rules
		sudo -n udevadm trigger --subsystem-match=misc --sysname-match=uinput
	else
		info "udev 规则已存在"
	fi

	if [ ! -e /dev/uinput ]; then
		info "加载 uinput 内核模块..."
		sudo -n modprobe uinput
	fi

	local MODULES_LOAD='/etc/modules-load.d/dotfiles-kanata.conf'
	if [ ! -f "$MODULES_LOAD" ] || ! grep -Fxq uinput "$MODULES_LOAD"; then
		info "配置 uinput 模块开机自动加载..."
		echo 'uinput' | sudo -n tee "$MODULES_LOAD" >/dev/null
	fi

	local SERVICE_FILE="$HOME/.config/systemd/user/kanata.service"
	if [ -f "$SERVICE_FILE" ]; then
		info "启用 Kanata systemd 用户服务..."
		systemctl --user daemon-reload
		systemctl --user enable kanata.service
		# 新增组权限可能要重新登录后才生效。
		systemctl --user start kanata.service 2>/dev/null ||
			warn "Kanata 服务启动失败 (可能需要重新登录以生效用户组权限)"
		success "Kanata systemd 服务已启用 (开机自启)"
	else
		error "Kanata systemd 服务文件不存在: $SERVICE_FILE"
		return 1
	fi

	success "Kanata 键盘映射配置完成"
}

main() {
	INSTALL_KANATA=false
	case "${1:-}" in
		--kanata) INSTALL_KANATA=true; shift ;;
	esac
	if (( $# )); then
		error "用法: bash scripts/bootstrap/arch.sh [--kanata]"
		return 2
	fi
	echo ""
	echo -e "${CYAN}${BOLD}╔══════════════════════════════════════════════════╗${NC}"
	echo -e "${CYAN}${BOLD}║      🚀 Dotfiles 一键部署脚本 (Arch Linux)      ║${NC}"
	echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════╝${NC}"
	echo ""

	detect_os
	prepare_sudo
	# 与 .zshenv 的固定 XDG 布局一致，且不加载调用目录的项目级 mise 配置。
	export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
	export XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state"
	cd "$HOME"
	if $INSTALL_KANATA && ! systemctl --user show-environment >/dev/null; then
		error "Kanata 需要可用的 systemd 用户会话，请登录后重试"
		return 1
	fi
	install_prerequisites
	install_packages
	setup_runtime_dirs
	# 后续步骤依赖已部署的 mise/Yazi 配置。
	apply_dotfiles
	setup_hyprland_local_lua
	setup_mise
	setup_uv_python
	install_rustup
	setup_neovim_providers
	install_oh_my_zsh
	install_tpm
	install_yazi_plugins
	if $INSTALL_KANATA; then setup_kanata; fi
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
