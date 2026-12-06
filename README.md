# dotfiles

Personal Linux dotfiles managed with [chezmoi](https://www.chezmoi.io/) for Arch Linux and Ubuntu (native or WSL).

## Stack

- Shell: Zsh, Oh My Zsh, Starship
- Editor: Neovim (LazyVim)
- Terminal tools: tmux, Yazi, fzf, zoxide, eza, bat, fd, ripgrep
- Development: Git, GitHub CLI, mise, GDB
- Database clients: psql, pgcli, mycli, iredis, pspg (database servers run in containers)
- Arch desktop: Hyprland, Waybar, Anyrun, Kanata

## Toolchain ownership

The dotfiles keep one active owner per development runtime while allowing package-manager dependencies to coexist:

- `mise`: Node.js, pnpm, Go, Java, Lua, tree-sitter CLI, uv, and managed CLI tools.
- `uv`: development CPython installations, the latest-stable global Python, project-pinned runtimes/virtual environments, and Python tools.
- `rustup`: Rust toolchains and components.
- Ubuntu/Arch packages: system libraries and foundational Git/GnuPG/GCC/binutils integration. The system Python is never replaced.
- Homebrew on Ubuntu/WSL: general CLI applications and LLVM. Homebrew-provided Python, Java, GnuPG, Git, binutils, or libraries may remain as application dependencies but do not own the selected foundational/development runtime.

`~/.local/bin` is kept ahead of Homebrew so uv's default `python`/`python3` entry points are selected. The global request is `cpython`, so bootstrap moves those two entry points to uv's latest stable CPython release; a project-local `.python-version` or project environment still overrides that global default for the project. Python package operations use `uv add`, `uv sync`, `uv pip`, and `uv tool` directly; the dotfiles do not provide global `pip`/`pip3` compatibility commands. An inherited `VIRTUAL_ENV` is placed ahead of every global toolchain so child Zsh processes preserve the active project environment. System Git/GnuPG/GCC/binutils are placed ahead of Homebrew’s general `bin`, while Homebrew LLVM remains explicit; this prevents GCC from silently linking with Homebrew binutils and keeps GnuPG on the system keybox implementation.

On Ubuntu/WSL, `sysup` updates APT, Homebrew, mise-managed tools, uv-managed CLI tools, and Rustup in sequence. Python runtime installation/default selection remains a bootstrap responsibility rather than part of routine system updates.

Database servers are intentionally not installed on the host. PostgreSQL/MySQL/Redis services are expected to run in Docker or another isolated runtime. On Ubuntu/WSL, Homebrew `libpq` owns the native PostgreSQL client tools (`psql`, `pg_dump`, `pg_restore`, `pg_isready`); on Arch, `postgresql-libs` provides the same client-side role. `pgcli`, `mycli`, and `iredis` are the interactive human-facing clients. No host MySQL server or native `mysql` CLI is required by the dotfiles; version-sensitive administrative commands can be run inside the matching database container.

## Installation

Run the appropriate bootstrap script as a regular user in an interactive terminal (TTY). The base installer obtains `sudo` authorization at the start when needed, then installs dependencies, initializes chezmoi, applies the configuration non-interactively, and verifies the result.

| Environment | Command |
| --- | --- |
| Ubuntu / WSL | `bash install_ubuntu_wsl.sh` |
| Arch Linux | `bash install_arch.sh` |
| Arch with keyboard remapping | `bash install_arch.sh --kanata` |
| Arch desktop (after base setup) | `bash install_desktop_arch.sh` |

The base installers also run directly from their GitHub raw URLs without a local clone. When launched from an existing clone or fork, that Git repository is used as the chezmoi source automatically. Raw-URL installs default to `~/workspace/personal/dotfiles` and `https://github.com/HFrancisla/dotfiles.git`; set `DOTFILES_SOURCE_DIR` and `DOTFILES_REPO_URL` to override either value.

Git identity is never inferred from the dotfiles repository author. `DOTFILES_GIT_NAME` and `DOTFILES_GIT_EMAIL` take precedence, followed by the current user's global Git configuration. If a complete identity is unavailable, the generated Git config omits `user.name` and `user.email` and installation continues.

Before a changed configuration is force-applied, existing managed files and symlinks are copied under `$XDG_STATE_HOME/dotfiles/backups/` (normally `~/.local/state/dotfiles/backups/`) with restricted directory permissions. Set `DOTFILES_BACKUP_EXISTING=0` only when this backup is intentionally unnecessary. Existing `RUSTUP_DIST_SERVER` and `RUSTUP_UPDATE_ROOT` values are respected; otherwise the installers keep the current USTC defaults.

The installers use the standard XDG directories under your home directory. The Arch desktop and optional Kanata setup require a running systemd user session.

The desktop configuration requires Hyprland 0.57 or later. On NVIDIA systems without an existing supported driver, set `NVIDIA_DRIVER_PACKAGE` to a package appropriate for your GPU. Keep machine-specific Hyprland settings in `~/.config/hypr/local.lua`.

## Usage

The bootstrap scripts leave an existing source Git repository untouched: they do not automatically pull, rebase, or modify its worktree.

- `chezmoi diff`: preview local changes.
- `chezmoi apply`: apply the current source.
- `chezmoi update`: pull and apply upstream changes.
- `chezmoi init`: regenerate chezmoi's configuration after editing `.chezmoi.toml.tmpl`.

Desktop configurations are deployed only on Arch. Shared SSH defaults live in `~/.ssh/config.d/10-dotfiles.conf`; machine-specific SSH entries remain in `~/.ssh/config` and take precedence. Credentials and runtime state are kept outside the repository.

## Validation

Run `bash scripts/check.sh` to check syntax, rendered configurations, permissions, and key behaviors in isolated environments. The checks require no root access and do not install packages or modify hardware. Desktop drivers, Wayland, audio, and Kanata still require validation on the target machine.
