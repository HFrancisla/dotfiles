#!/bin/bash
# Arch Linux bootstrap。可在仓库中直接执行，也可从 raw URL 管道执行。

set -Eeuo pipefail
umask 022

SUDO_KEEPALIVE_PID=""

cleanup() {
	if [[ -n "${SUDO_KEEPALIVE_PID:-}" ]]; then
		kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
		wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
	fi
}

trap cleanup EXIT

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

	if [ "$OS_ID" != "arch" ]; then
		error "此脚本仅适用于 Arch Linux，检测到: $OS_ID"
		exit 1
	fi

	# AUR 构建固定优先使用系统工具链。
	export PATH="/usr/bin:$PATH"

	info "检测到操作系统: ${BOLD}${OS_ID}${NC}"
}

prepare_sudo() {
	step "获取管理员权限"
	info "安装期间需要 sudo 权限；若缓存无效，现在会要求输入一次密码"
	sudo -v </dev/tty
	if ! sudo -n true; then
		error "sudo 凭据无法用于非交互命令；请检查 sudo 时间戳策略"
		return 1
	fi

	(
		while sleep 60; do
			sudo -n -v >/dev/null 2>&1 || exit 0
		done
	) &
	SUDO_KEEPALIVE_PID=$!
	success "sudo 授权已就绪"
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
		"$HOME/.ssh"
	chmod 700 "$state_dir"/{gdb,postgresql,zsh,mycli,pgcli,iredis,less}
	chmod 700 "$HOME/.ssh"

	success "运行时目录已就绪"
}

MERMAID_VERIFY_ERROR=""

verify_mermaid_cli() {
	local mermaid_dir log_file rc=0
	local -a mmdc_args=()
	MERMAID_VERIFY_ERROR=""

	if ! type -P mmdc &>/dev/null; then
		MERMAID_VERIFY_ERROR="mmdc 命令不存在"
		return 1
	fi

	if [[ -n "${DOTFILES_MMDC_PUPPETEER_CONFIG:-}" ]]; then
		if [[ ! -r "$DOTFILES_MMDC_PUPPETEER_CONFIG" ]]; then
			MERMAID_VERIFY_ERROR="Puppeteer 配置不可读: $DOTFILES_MMDC_PUPPETEER_CONFIG"
			return 1
		fi
		mmdc_args=(-p "$DOTFILES_MMDC_PUPPETEER_CONFIG")
	fi

	mermaid_dir=$(mktemp -d)
	log_file="$mermaid_dir/stderr.log"
	printf 'graph TD\n  A-->B\n' >"$mermaid_dir/probe.mmd"
	mmdc "${mmdc_args[@]}" -i "$mermaid_dir/probe.mmd" -o "$mermaid_dir/probe.svg" \
		>/dev/null 2>"$log_file" || rc=$?
	if (( rc == 0 )) && [[ ! -s "$mermaid_dir/probe.svg" ]]; then
		rc=1
		printf '%s\n' "mmdc 返回成功但未生成 SVG" >"$log_file"
	fi
	if (( rc != 0 )); then
		MERMAID_VERIFY_ERROR=$(tail -n 20 "$log_file")
	fi
	rm -rf -- "$mermaid_dir"
	return "$rc"
}

mermaid_sandbox_unavailable() {
	printf '%s\n' "$MERMAID_VERIFY_ERROR" |
		grep -qiE 'No usable sandbox|Failed to move to new namespace|Operation not permitted.*namespace'
}

mermaid_browser_missing() {
	printf '%s\n' "$MERMAID_VERIFY_ERROR" |
		grep -qiE 'Could not find (chrome|chrome-headless-shell)|did not perform an installation before running'
}

install_mermaid_browser() {
	local mermaid_root mermaid_package puppeteer_cli
	if ! mermaid_root=$(mise where 'npm:@mermaid-js/mermaid-cli' 2>/dev/null); then
		error "无法定位 Mermaid CLI 安装目录"
		return 1
	fi
	if ! mermaid_package=$(realpath -e "$mermaid_root/node_modules/@mermaid-js/mermaid-cli"); then
		error "无法定位 Mermaid CLI 的 aube 包目录"
		return 1
	fi
	puppeteer_cli="$(dirname "$(dirname "$mermaid_package")")/.bin/puppeteer"
	if [[ ! -x "$puppeteer_cli" ]]; then
		error "Mermaid CLI 内置 Puppeteer 命令不存在: $puppeteer_cli"
		return 1
	fi

	info "安装 Mermaid CLI 所需的 chrome-headless-shell..."
	timeout --signal=TERM --kill-after=30s 10m "$puppeteer_cli" browsers install chrome-headless-shell
}

report_mermaid_error() {
	if [[ -n "$MERMAID_VERIFY_ERROR" ]]; then
		printf '%s\n' "$MERMAID_VERIFY_ERROR" | sed 's/^/    /' >&2
	fi
}

setup_mise() {
	step "初始化 mise 运行时和 CLI 工具"

	if ! command -v mise &>/dev/null; then
		error "mise 未安装，无法初始化运行时和 CLI 工具"
		return 1
	fi

	# 全局配置只有静态 tools/settings，不需要 trust；直接安装所有配置工具。
	info "安装 mise 配置的运行时和 CLI 工具..."
	local attempt install_rc=1
	for attempt in 1 2; do
		if MISE_NODE_VERIFY=true MISE_NODE_GPG_VERIFY=true \
			MISE_JOBS=1 MISE_HTTP_TIMEOUT=30s MISE_HTTP_DOWNLOAD_TIMEOUT=10m MISE_HTTP_RETRIES=5 \
			timeout --signal=TERM --kill-after=30s 20m mise install --locked --yes --jobs 1; then
			install_rc=0
			break
		else
			install_rc=$?
		fi
		if (( attempt == 1 )); then
			warn "mise 安装未完成 (退出码: $install_rc)，重试一次..."
		fi
	done
	if (( install_rc != 0 )); then
		error "mise 工具安装失败 (退出码: $install_rc)"
		return "$install_rc"
	fi
	mise reshim
	# 非交互式 Bash 不依赖 PROMPT_COMMAND；安装后一次性加载实际工具环境。
	local mise_env
	mise_env=$(mise env -s bash)
	eval "$mise_env"
	# npm backend 可能安装了 Mermaid CLI 但未留下 Puppeteer 浏览器缓存。
	# 缺浏览器时使用该 Mermaid CLI 自带的 Puppeteer 精确安装匹配版本；
	# Docker 的 Chromium sandbox 限制仍不视为安装损坏，也不在真实系统自动降级。
	if ! verify_mermaid_cli; then
		if mermaid_sandbox_unavailable; then
			error "mmdc 当前环境无法使用 Chromium sandbox；不自动启用 --no-sandbox"
			report_mermaid_error
			return 1
		fi

		if mermaid_browser_missing; then
			warn "mmdc 缺少 Puppeteer 浏览器，正在补装..."
			if ! install_mermaid_browser; then
				error "Mermaid CLI 浏览器安装失败"
				return 1
			fi
		else
			warn "mmdc 浏览器运行环境不可用，重新安装 Mermaid CLI..."
			if ! MISE_JOBS=1 MISE_HTTP_TIMEOUT=30s MISE_HTTP_DOWNLOAD_TIMEOUT=10m MISE_HTTP_RETRIES=5 \
				timeout --signal=TERM --kill-after=30s 10m mise install --locked --yes --jobs 1 --force 'npm:@mermaid-js/mermaid-cli'; then
				error "Mermaid CLI 浏览器运行环境修复失败"
				return 1
			fi
			mise reshim
		fi

		# 强制重装 CLI 后也可能需要单独补齐 Puppeteer 浏览器。
		if ! verify_mermaid_cli && mermaid_browser_missing; then
			warn "Mermaid CLI 已安装但浏览器仍缺失，正在补装..."
			if ! install_mermaid_browser; then
				error "Mermaid CLI 浏览器安装失败"
				return 1
			fi
		fi

		if ! verify_mermaid_cli; then
			if mermaid_sandbox_unavailable; then
				error "mmdc 当前环境无法使用 Chromium sandbox；不自动启用 --no-sandbox"
			else
				error "mmdc 安装完成但浏览器渲染仍失败"
			fi
			report_mermaid_error
			return 1
		fi
	fi
	# mise 自带 LuaRocks，校验其解释器版本，避免系统 LuaRocks 指向其他 Lua。
	if [[ "$(mise exec -- lua -e 'print(_VERSION)')" != "Lua 5.1" ]] ||
	   [[ "$(mise exec -- luarocks config lua_version)" != "5.1" ]]; then
		error "mise Lua 与 LuaRocks 版本不一致"
		return 1
	fi

	success "mise 工具环境初始化完成"
}

setup_uv_python() {
	step "初始化 uv Python 运行时"

	if ! command -v uv &>/dev/null; then
		error "uv 未安装，无法初始化 Python 运行时"
		return 1
	fi

	local pin_file="${XDG_CONFIG_HOME:-$HOME/.config}/uv/.python-version"
	local python_request managed_python cmd actual
	if [[ ! -r "$pin_file" ]] || ! IFS= read -r python_request <"$pin_file" || [[ -z "$python_request" ]]; then
		error "uv 全局 Python 版本文件缺失或为空: $pin_file"
		return 1
	fi
	if [[ "$python_request" == *[[:space:]]* ]]; then
		error "uv Python 版本请求不能包含空白字符: $python_request"
		return 1
	fi

	info "使用 uv 安装默认 Python: $python_request"
	if ! uv python install "$python_request"; then
		error "uv Python 安装失败: $python_request"
		return 1
	fi

	managed_python=$(uv python find "$python_request" --managed-python) || {
		error "uv 无法解析受管 Python: $python_request"
		return 1
	}
	mkdir -p "$HOME/.local/bin"
	ln -sfn "$managed_python" "$HOME/.local/bin/python"
	ln -sfn "$managed_python" "$HOME/.local/bin/python3"
	export PATH="$HOME/.local/bin:$PATH"

	# Python 解释器只由 uv 主动管理；清理旧 dotfiles 留下的 mise Python 安装和 shim。
	if mise ls --installed python 2>/dev/null | grep -q '^python[[:space:]]'; then
		info "移除 mise 遗留 Python 安装..."
		mise uninstall --all --yes python
		mise reshim
	fi

	for cmd in python python3; do
		actual=$(type -P "$cmd" 2>/dev/null) || actual=""
		if [[ -z "$actual" || "$(readlink -f "$actual")" != "$(readlink -f "$managed_python")" ]]; then
			error "$cmd 未解析到 uv 受管 Python: ${actual:-<missing>}"
			return 1
		fi
	done

	success "uv Python 运行时已就绪 ($python_request)"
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
		info "正在安装 Rustup..."
		# 尊重调用环境已有的 Rustup 源；未指定时保留当前 USTC 默认加速源。
		export RUSTUP_DIST_SERVER="${RUSTUP_DIST_SERVER:-https://mirrors.ustc.edu.cn/rust-static}"
		export RUSTUP_UPDATE_ROOT="${RUSTUP_UPDATE_ROOT:-https://mirrors.ustc.edu.cn/rust-static/rustup}"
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

	local NVIM_VENV="$HOME/.virtualenvs/nvim-python"
	local pin_file="${XDG_CONFIG_HOME:-$HOME/.config}/uv/.python-version"
	local python_request managed_python current_python

	if ! command -v uv &>/dev/null; then
		error "uv 未安装，无法配置 Neovim Python provider"
		return 1
	fi
	if [[ ! -r "$pin_file" ]] || ! IFS= read -r python_request <"$pin_file" || [[ -z "$python_request" ]]; then
		error "uv 全局 Python 版本文件缺失或为空: $pin_file"
		return 1
	fi
	managed_python=$(uv python find "$python_request" --managed-python) || {
		error "uv 无法解析 Neovim provider 所需 Python: $python_request"
		return 1
	}

	if [[ -x "$NVIM_VENV/bin/python" ]]; then
		current_python=$(readlink -f "$NVIM_VENV/bin/python")
	else
		current_python=""
	fi
	if [[ "$current_python" != "$(readlink -f "$managed_python")" ]]; then
		info "重建 Neovim Python 虚拟环境: $NVIM_VENV"
		rm -rf -- "$NVIM_VENV"
		uv venv --python "$managed_python" "$NVIM_VENV" -q
	fi
	info "安装 pynvim 到虚拟环境..."
	uv pip install -p "$NVIM_VENV/bin/python" pynvim -q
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

resolve_git_identity() {
	local name="${DOTFILES_GIT_NAME:-}" email="${DOTFILES_GIT_EMAIL:-}"

	if [[ -z "$name" ]]; then
		name=$(git config --global --get user.name 2>/dev/null || true)
	fi
	if [[ -z "$email" ]]; then
		email=$(git config --global --get user.email 2>/dev/null || true)
	fi

	# Git identity 必须属于当前用户，不能从 dotfiles 仓库作者反推。
	# 信息不完整时保持为空，让 Git 在真正提交时再由用户配置。
	if [[ -z "$name" || -z "$email" ]]; then
		warn "未检测到完整 Git identity；跳过 user.name/user.email 配置"
		name=""
		email=""
	else
		info "使用当前用户已有的 Git identity"
	fi

	DOTFILES_RESOLVED_GIT_NAME="$name"
	DOTFILES_RESOLVED_GIT_EMAIL="$email"
}

resolve_dotfiles_source() {
	local source="${DOTFILES_SOURCE_DIR:-}"
	local repo="${DOTFILES_REPO_URL:-https://github.com/HFrancisla/dotfiles.git}"
	local script_dir repo_root

	# 直接从已 clone/fork 的仓库运行时，优先把当前仓库作为唯一 chezmoi source。
	if [[ -z "$source" && -f "${BASH_SOURCE[0]}" ]]; then
		script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
		repo_root=$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null || true)
		if [[ -n "$repo_root" && -f "$repo_root/.chezmoi.toml.tmpl" ]]; then
			source="$repo_root"
		fi
	fi

	# raw URL 执行时没有本地仓库上下文，保留当前个人工作区布局作为默认值。
	if [[ -z "$source" ]]; then
		source="$HOME/workspace/personal/dotfiles"
	fi

	DOTFILES_RESOLVED_SOURCE=$(realpath -m "$source")
	DOTFILES_RESOLVED_REPO="$repo"
}

backup_managed_targets() {
	if [[ "${DOTFILES_BACKUP_EXISTING:-1}" == 0 ]]; then
		warn "已通过 DOTFILES_BACKUP_EXISTING=0 禁用应用前备份"
		return 0
	fi

	local backup_base="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/backups"
	local backup_root managed_list target rel backed_up=false
	backup_root="$backup_base/$(date +%Y%m%d%H%M%S)-$$"
	managed_list=$(mktemp)

	if ! chezmoi managed --include=files,symlinks --path-style=absolute --nul-path-separator >"$managed_list"; then
		rm -f -- "$managed_list"
		error "无法枚举 chezmoi 受管目标，停止应用"
		return 1
	fi

	while IFS= read -r -d '' target; do
		if [[ ! -e "$target" && ! -L "$target" ]]; then
			continue
		fi
		case "$target" in
			"$HOME"/*) rel="${target#"$HOME"/}" ;;
			*)
				warn "跳过 HOME 之外的受管目标备份: $target"
				continue
				;;
		esac

		if ! $backed_up; then
			install -d -m 700 "$backup_base" "$backup_root"
			backed_up=true
		fi
		install -d -m 700 "$backup_root/$(dirname "$rel")"
		if ! cp -a -- "$target" "$backup_root/$rel"; then
			rm -f -- "$managed_list"
			error "备份受管目标失败: $target"
			return 1
		fi
	done <"$managed_list"
	rm -f -- "$managed_list"

	if $backed_up; then
		success "已备份现有受管文件: $backup_root"
	else
		info "没有需要备份的现有受管文件"
	fi
}
apply_dotfiles() {
	step "使用 chezmoi 应用 dotfiles"

	resolve_dotfiles_source
	local CHEZMOI_SOURCE="$DOTFILES_RESOLVED_SOURCE"
	local DOTFILES_REPO="$DOTFILES_RESOLVED_REPO"

	# 开发仓库本身就是唯一的 chezmoi source，不再维护 ~/.local/share/chezmoi 的第二份 clone。
	if [ ! -e "$CHEZMOI_SOURCE/.git" ]; then
		info "正在克隆 dotfiles 开发仓库到: $CHEZMOI_SOURCE"

		if [ -d "$CHEZMOI_SOURCE" ]; then
			local backup_name
			backup_name="${CHEZMOI_SOURCE}.bak.$(date +%Y%m%d%H%M%S)"
			warn "发现已存在的非 Git 目录，正在备份到: $backup_name"
			mv "$CHEZMOI_SOURCE" "$backup_name"
		fi

		mkdir -p "$(dirname "$CHEZMOI_SOURCE")"
		git clone "$DOTFILES_REPO" "$CHEZMOI_SOURCE"
		success "dotfiles 开发仓库克隆完成"
	else
		info "使用已有 dotfiles 开发仓库；不自动 pull/rebase 或修改 Git 工作区"
		git -C "$CHEZMOI_SOURCE" rev-parse --is-inside-work-tree >/dev/null
	fi

	resolve_git_identity
	# 显式提供 promptString 数据并关闭 TTY，首次初始化也不会中途询问 Git 身份。
	chezmoi init --source "$CHEZMOI_SOURCE" --no-tty \
		--promptString "Git 提交者姓名=$DOTFILES_RESOLVED_GIT_NAME" \
		--promptString "Git 提交者邮箱=$DOTFILES_RESOLVED_GIT_EMAIL"
	success "已绑定本地 dotfiles 仓库"

	if [ "$(readlink -f "$(chezmoi source-path)")" != "$(readlink -f "$CHEZMOI_SOURCE")" ]; then
		error "chezmoi sourceDir 未正确指向开发仓库: $(chezmoi source-path)"
		return 1
	fi
	success "chezmoi source 已绑定到开发仓库"

	info "应用 dotfiles (diff 预览)..."
	local diff_output
	if ! diff_output=$(chezmoi diff --no-tty --no-pager --color=false); then
		error "chezmoi diff 失败，停止部署以避免基于无效配置继续执行"
		return 1
	fi

	if [ -z "$diff_output" ]; then
		info "没有检测到差异 (当前配置已经是最新的)"
	else
		printf '%s\n\n' "$diff_output"
		info "检测到 dotfiles 变更，自动应用到家目录"
		backup_managed_targets
	fi

	# source 仓库是唯一真源；安装流程不进入冲突 TUI，直接同步受管目标。
	chezmoi apply -v --force --no-tty --no-pager --color=false
	if ! chezmoi verify --no-tty --no-pager --color=false; then
		error "dotfiles 未完全应用，请检查剩余差异后重试"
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

	if ! id -nG "$(id -un)" | grep -qw input; then
		info "将 $(id -un) 添加到 input 组..."
		sudo -n usermod -aG input "$(id -un)"
	fi
	if ! id -nG "$(id -un)" | grep -qw uinput; then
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

set_default_shell() {
	step "检查默认 Shell"

	local current_shell zsh_path=/usr/bin/zsh username
	username=$(id -un)
	current_shell=$(getent passwd "$username" | cut -d: -f7)
	if [ ! -x "$zsh_path" ] || [ -z "$current_shell" ]; then
		error "无法确定系统 Zsh 或当前登录 Shell"
		return 1
	fi

	if [ "$(readlink -f "$current_shell")" = "$(readlink -f "$zsh_path")" ]; then
		info "默认 Shell 已经是 Zsh"
		return 0
	fi

	info "当前默认 Shell: $current_shell；自动切换为 $zsh_path"
	if ! grep -Fxq "$zsh_path" /etc/shells; then
		info "将 $zsh_path 添加到 /etc/shells ..."
		printf '%s\n' "$zsh_path" | sudo -n tee -a /etc/shells >/dev/null
	fi

	sudo -n chsh -s "$zsh_path" "$username"
	current_shell=$(getent passwd "$username" | cut -d: -f7)
	if [ "$(readlink -f "$current_shell")" != "$(readlink -f "$zsh_path")" ]; then
		error "默认 Shell 切换失败: $current_shell"
		return 1
	fi

	success "默认 Shell 已切换为 Zsh (重新登录后生效)"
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

verify_runtime_ownership() {
	local ok=true uv_python actual tool expected

	uv_python=$(uv python find cpython --managed-python 2>/dev/null) || uv_python=""
	for tool in python python3; do
		actual=$(env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c "whence -p $tool" 2>/dev/null) || actual=""
		if [[ -n "$uv_python" && -n "$actual" && "$(readlink -f "$actual")" == "$(readlink -f "$uv_python")" ]]; then
			printf "  %-18s ${GREEN}✓ uv managed${NC}\\n" "$tool-owner"
		else
			printf "  %-18s ${RED}✗ 非 uv managed${NC}\\n" "$tool-owner"
			ok=false
		fi
	done

	if mise config get tools.python >/dev/null 2>&1; then
		printf "  %-18s ${RED}✗ mise 仍声明 Python${NC}\\n" "python-policy"
		ok=false
	else
		printf "  %-18s ${GREEN}✓ uv 独占管理${NC}\\n" "python-policy"
	fi

	if mise ls --installed python 2>/dev/null | grep -q '^python[[:space:]]'; then
		printf "  %-18s ${RED}✗ mise 仍安装 Python${NC}\\n" "python-install"
		ok=false
	else
		printf "  %-18s ${GREEN}✓ 无 mise Python${NC}\\n" "python-install"
	fi

	for tool in node pnpm tree-sitter lua java go uv; do
		actual=$(env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c "whence -p $tool" 2>/dev/null) || actual=""
		if mise which "$tool" >/dev/null 2>&1 && [[ "$actual" == "$HOME/.local/share/mise/shims/"* ]]; then
			printf "  %-18s ${GREEN}✓ mise managed${NC}\\n" "$tool-owner"
		else
			printf "  %-18s ${RED}✗ 非 mise managed${NC}\\n" "$tool-owner"
			ok=false
		fi
	done

	actual=$(env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c 'whence -p rustc' 2>/dev/null) || actual=""
	if [[ "$actual" == "$HOME/.cargo/bin/"* ]]; then
		printf "  %-18s ${GREEN}✓ rustup managed${NC}\\n" "rust-owner"
	else
		printf "  %-18s ${RED}✗ 非 rustup managed${NC}\\n" "rust-owner"
		ok=false
	fi

	for tool in git gpg gcc ld; do
		actual=$(env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c "whence -p $tool" 2>/dev/null) || actual=""
		expected="/usr/bin/$tool"
		if [[ "$actual" == "$expected" ]]; then
			printf "  %-18s ${GREEN}✓ system managed${NC}\\n" "$tool-owner"
		else
			printf "  %-18s ${RED}✗ 期望 $expected${NC}\\n" "$tool-owner"
			ok=false
		fi
	done

	actual=$(env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c 'whence -p clang' 2>/dev/null) || actual=""
	if [[ -d /home/linuxbrew/.linuxbrew ]]; then
		expected="/home/linuxbrew/.linuxbrew/opt/llvm/bin/clang"
	else
		expected="/usr/bin/clang"
	fi
	if [[ "$actual" == "$expected" ]]; then
		printf "  %-18s ${GREEN}✓ explicit toolchain${NC}\\n" "clang-owner"
	else
		printf "  %-18s ${RED}✗ 期望 $expected${NC}\\n" "clang-owner"
		ok=false
	fi

	actual=$(env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c 'whence -p psql' 2>/dev/null) || actual=""
	if [[ -d /home/linuxbrew/.linuxbrew ]]; then
		expected="/home/linuxbrew/.linuxbrew/opt/libpq/bin/psql"
	else
		expected="/usr/bin/psql"
	fi
	if [[ "$actual" == "$expected" ]]; then
		printf "  %-18s ${GREEN}✓ client only${NC}\\n" "psql-owner"
	else
		printf "  %-18s ${RED}✗ 期望 $expected${NC}\\n" "psql-owner"
		ok=false
	fi

	for tool in postgres mysqld mariadbd redis-server redis-sentinel; do
		actual=$(env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c "whence -p $tool" 2>/dev/null) || actual=""
		if [[ -n "$actual" ]]; then
			printf "  %-18s ${RED}✗ 宿主存在数据库服务端: $actual${NC}\\n" "database-server"
			ok=false
		fi
	done
	if $ok; then
		printf "  %-18s ${GREEN}✓ container only${NC}\\n" "database-server"
	fi

	$ok
}

post_install_check() {
	step "安装验证"

	local all_ok=true
	local tools=(
		chezmoi git zsh nvim tmux
		starship fastfetch btop htop btm fzf
		eza zoxide fd bat rg sd
		dust duf procs gping tldr
		diff-so-fancy yazi lazygit serpl jq yq dasel xmlstarlet gh
		gdu ncdu bandwhich trip mtr progress
		clang luarocks sqlite3 uv dive trivy shellcheck
		ffmpeg pdftotext glow pandoc dos2unix pv less unzip
		gdb psql pgcli mycli iredis pspg
		mise node npm pnpm tree-sitter lua python python3 java go
		neovim-node-host mmdc opencode pi voyager paseo
		rustup cargo rustc clippy-driver rust-analyzer
	)

	if $INSTALL_KANATA; then tools+=(kanata); fi

	# 验证可能因发行版版本不同而改名的命令。
	local tools_with_alt=(
		"magick|convert" # ImageMagick v7 vs v6
		"7zz|7z"         # 7zip vs p7zip
	)

	echo ""
	printf "  %-18s %s\n" "工具" "状态"
	printf "  %-18s %s\n" "──────────────────" "──────"

	for tool in "${tools[@]}"; do
		local resolved
		resolved=$(type -P "$tool" 2>/dev/null) || resolved=""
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
			if type -P "$cmd" &>/dev/null; then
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

	if type -P mmdc &>/dev/null; then
		if verify_mermaid_cli; then
			printf "  %-18s ${GREEN}✓ 渲染正常${NC}\n" "mmdc-render"
		else
			printf "  %-18s ${RED}✗ 浏览器渲染失败${NC}\n" "mmdc-render"
			report_mermaid_error
			all_ok=false
		fi
	fi

	if ! verify_runtime_ownership; then
		all_ok=false
	fi

	if timeout 20s nvim --headless --clean +qa >/dev/null 2>&1; then
		printf "  %-18s ${GREEN}✓ 可启动${NC}\n" "nvim-headless"
	else
		printf "  %-18s ${RED}✗ 启动失败${NC}\n" "nvim-headless"
		all_ok=false
	fi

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
	echo -e "  4. 如需 Hyprland 桌面，执行 ${GREEN}bash scripts/bootstrap/arch-desktop.sh${NC}"
	if $INSTALL_KANATA; then
		echo -e "  5. Kanata 如未启动，重新登录后运行 systemctl --user status kanata.service"
	else
		echo -e "  5. Kanata 为可选组件，如需要，使用 --kanata 参数安装"
	fi
	echo ""
	echo -e "  ${BOLD}常用命令:${NC}"
	echo -e "  • ${GREEN}chezmoi edit <file>${NC}  编辑配置"
	echo -e "  • ${GREEN}chezmoi diff${NC}         查看变更"
	echo -e "  • ${GREEN}chezmoi apply${NC}        应用配置"
	echo -e "  • ${GREEN}chezmoi cd${NC}           进入 source 目录"
	echo ""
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
