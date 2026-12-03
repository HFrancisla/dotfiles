# dotfiles

Personal Linux dotfiles managed with [chezmoi](https://www.chezmoi.io/) for Arch Linux and Ubuntu (native or WSL).

## Stack

- Shell: Zsh, Oh My Zsh, Starship
- Editor: Neovim (LazyVim)
- Terminal tools: tmux, Yazi, fzf, zoxide, eza, bat, fd, ripgrep
- Development: Git, GitHub CLI, mise, GDB
- Database clients: psql, pgcli, mycli, iredis, pspg
- Arch desktop: Hyprland, Waybar, Anyrun, Kanata

## Installation

Run the appropriate bootstrap script as a regular user in an interactive terminal (TTY). The base scripts install dependencies, initialize chezmoi, preview changes for confirmation, and verify the applied configuration.

| Environment | Command |
| --- | --- |
| Ubuntu / WSL | `bash install_ubuntu_wsl.sh` |
| Arch Linux | `bash install_arch.sh` |
| Arch with keyboard remapping | `bash install_arch.sh --kanata` |
| Arch desktop (after base setup) | `bash install_desktop_arch.sh` |

The base installers also run directly from their GitHub raw URLs without a local clone. They use the standard XDG directories under your home directory. The Arch desktop and optional Kanata setup require a running systemd user session.

The desktop configuration requires Hyprland 0.57 or later. On NVIDIA systems without an existing supported driver, set `NVIDIA_DRIVER_PACKAGE` to a package appropriate for your GPU. Keep machine-specific Hyprland settings in `~/.config/hypr/local.lua`.

## Usage

The bootstrap scripts use `~/workspace/personal/dotfiles` as the chezmoi source directory and leave existing Git repositories untouched.

- `chezmoi diff`: preview local changes.
- `chezmoi apply`: apply the current source.
- `chezmoi update`: pull and apply upstream changes.
- `chezmoi init`: regenerate chezmoi's configuration after editing `.chezmoi.toml.tmpl`.

Desktop configurations are deployed only on Arch. Shared SSH defaults live in `~/.ssh/config.d/10-dotfiles.conf`; machine-specific SSH entries remain in `~/.ssh/config` and take precedence. Credentials and runtime state are kept outside the repository.

## Validation

Run `bash scripts/check.sh` to check syntax, rendered configurations, permissions, and key behaviors in isolated environments. The checks require no root access and do not install packages or modify hardware. Desktop drivers, Wayland, audio, and Kanata still require validation on the target machine.
