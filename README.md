# dotfiles

Personal Linux dotfiles managed with [chezmoi](https://www.chezmoi.io/) for Arch Linux and Ubuntu (native or WSL).

## Stack

- Shell: Zsh, Oh My Zsh, Starship
- Editor: Neovim (LazyVim)
- Terminal tools: tmux, Yazi, fzf, zoxide, eza, bat, fd, ripgrep
- Development: Git, GitHub CLI, mise, GDB
- Database clients: psql, pgcli, mycli, iredis, pspg (database servers run in containers)
- Arch desktop: Hyprland, Waybar, Anyrun, Kanata

## Installation

Run the appropriate bootstrap script as a regular user in an interactive terminal (TTY). The base installer obtains `sudo` authorization at the start when needed, then installs dependencies, initializes chezmoi, applies the configuration non-interactively, and verifies the result.

| Environment | Command |
| --- | --- |
| Ubuntu / WSL | `bash scripts/bootstrap/ubuntu-wsl.sh` |
| Arch Linux | `bash scripts/bootstrap/arch.sh` |
| Arch with keyboard remapping | `bash scripts/bootstrap/arch.sh --kanata` |
| Arch desktop (after base setup) | `bash scripts/bootstrap/arch-desktop.sh` |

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

## mise tool updates

Global tools use mise with its embedded aube npm installer. `mise.lock` and `locks/` in `~/.config/mise/` pin tool versions, artifact metadata and npm dependency graphs. Bootstrap installs use `mise install --locked`. The checked-in snapshot targets Linux x86-64 (Arch and Ubuntu/WSL).

Use `mise upgrade --global -y` to update global tools rather than their built-in updaters (for Pi, use `pi update` only for extensions). After validating the updated tools, synchronize the generated snapshot into the repository with `chezmoi add ~/.config/mise/mise.lock` followed by `chezmoi forget --force ~/.config/mise/locks && chezmoi add --recursive --exact ~/.config/mise/locks` (rebuild the source-side lock directory without deleting installed locks); review the Git diff before committing. Keep the lockfile and sidecars together.

Mermaid currently has a temporary 70-day minimum release age because the newer Puppeteer dependency graph fails aube’s no-downgrade trust policy. Remove this delay only after verifying a newer dependency graph passes without exceptions.

## Validation

Run `bash scripts/check/all.sh` to check syntax, rendered configurations, permissions, and key behaviors in isolated environments. The checks require no root access and do not install packages or modify hardware. Desktop drivers, Wayland, audio, and Kanata still require validation on the target machine.
