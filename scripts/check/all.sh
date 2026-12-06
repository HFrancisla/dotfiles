#!/usr/bin/env bash
# Non-destructive checks: test actual rendered configs in an isolated destination.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/home-arch" "$tmp/bin" "$tmp/drm"
cat >"$tmp/chezmoi.toml" <<'TOML'
[data]
name = 'A # B "quoted" \ path'
email = 'test@example.invalid'
TOML
cm=(chezmoi --config "$tmp/chezmoi.toml" --persistent-state "$tmp/state.db" --cache "$tmp/cache" --source "$root")
ubuntu=( "${cm[@]}" --destination "$tmp/home" --override-data '{"chezmoi":{"osRelease":{"id":"ubuntu"}}}' )
arch=( "${cm[@]}" --destination "$tmp/home-arch" --override-data '{"chezmoi":{"osRelease":{"id":"arch"}}}' )
cat >"$tmp/chezmoi-empty-identity.toml" <<'TOML'
[data]
name = ''
email = ''
TOML
empty_identity=(chezmoi --config "$tmp/chezmoi-empty-identity.toml" --source "$root")

echo '[1] syntax and static analysis'
test ! -e install_arch.sh
test ! -e install_desktop_arch.sh
test ! -e install_ubuntu_wsl.sh
for f in scripts/bootstrap/*.sh scripts/check/all.sh dot_config/waybar/scripts/*.sh; do bash -n "$f"; done
sh -n private_dot_ssh/modify_private_config
shellcheck -S warning scripts/bootstrap/*.sh scripts/check/all.sh dot_config/waybar/scripts/*.sh
for installer in scripts/bootstrap/arch.sh scripts/bootstrap/ubuntu-wsl.sh; do
    grep -Eq '^[[:space:]]*shellcheck[[:space:]]*(#.*)?$' "$installer"
done
! grep -q 'git-delta' scripts/bootstrap/arch.sh scripts/bootstrap/ubuntu-wsl.sh
! grep -Eq '(^|[[:space:]])delta([[:space:]]|$)' scripts/bootstrap/arch.sh scripts/bootstrap/ubuntu-wsl.sh
grep -q '^uv = "latest"$' dot_config/mise/config.toml
! grep -Eq '^python[[:space:]]*=' dot_config/mise/config.toml
test "$(cat dot_config/uv/dot_python-version)" = cpython
python3 - <<'PY'
import tomllib
with open('dot_config/mise/config.toml', 'rb') as f:
    config = tomllib.load(f)
assert 'python' not in config['tools'], config['tools']
assert config['settings']['npm']['package_manager'] == 'aube'
assert config['settings']['lockfile'] is True
assert config['settings']['lockfile_platforms'] == ['linux-x64']
mermaid = config['tools']['npm:@mermaid-js/mermaid-cli']
assert mermaid['version'] == 'latest'
assert mermaid['minimum_release_age'] == '70d'
assert mermaid['allow_builds'] == ['puppeteer'], mermaid
with open('dot_config/uv/uv.toml', 'rb') as f:
    uv = tomllib.load(f)
assert uv['python-preference'] == 'only-managed', uv
assert uv['index-url'] == 'https://mirrors.aliyun.com/pypi/simple', uv
PY
! sed -n '/local DEV_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/arch.sh | grep -Eq '^[[:space:]]*uv[[:space:]]*$'
! sed -n '/local DEV_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/ubuntu-wsl.sh | grep -Eq '^[[:space:]]*uv[[:space:]]*$'
grep -Eq '^[[:space:]]*libpq[[:space:]]*$' < <(sed -n '/local DB_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/ubuntu-wsl.sh)
grep -Eq '^[[:space:]]*postgresql-libs[[:space:]]*$' < <(sed -n '/local DB_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/arch.sh)
! grep -Eq '^[[:space:]]*(postgresql(@[0-9]+)?|mysql|mariadb)[[:space:]]*$' < <(sed -n '/local DB_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/ubuntu-wsl.sh)
! grep -Eq '^[[:space:]]*(postgresql|mysql|mariadb)[[:space:]]*$' < <(sed -n '/local DB_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/arch.sh)
! grep -Eq '^[[:space:]]*redis[[:space:]]*$' < <(sed -n '/local DB_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/ubuntu-wsl.sh)
! grep -Eq '^[[:space:]]*redis[[:space:]]*$' < <(sed -n '/local DB_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/arch.sh)
! grep -Eq '^[[:space:]]*postgresql-client[[:space:]]*$' < <(sed -n '/local prerequisites=(/,/^[[:space:]]*)/p' scripts/bootstrap/ubuntu-wsl.sh)
! grep -q 'MYSQL_HISTFILE' dot_zshenv
! grep -q 'CONDA_PREFIX' dot_zshenv
! grep -q 'dotfiles_path_prefix' dot_zshenv
! sed -n '/^sysup() {/,/^}/p' dot_config/zsh/alias.zsh.tmpl | grep -Eq 'uv python|managed_python|ln -sfn|mkdir -p'
grep -q 'uv tool upgrade --all' dot_config/zsh/alias.zsh.tmpl
! sed -n '/local CORE_PACKAGES=(/,/^[[:space:]]*)/p' scripts/bootstrap/ubuntu-wsl.sh | grep -Eq '^[[:space:]]*git[[:space:]]*$'
test -d dot_config/nvim/lua/exact_plugins
test ! -e dot_config/nvim/lua/plugins
for ignored in \
    '.config/nvim/lazy-lock.json' \
    '.config/tmux/plugins/' \
    '.config/yazi/plugins/' \
    '.config/yazi/flavors/' \
    '.config/yazi/bookmark' \
    '.oh-my-zsh/'; do
    grep -Fxq "$ignored" .chezmoiignore
done
! grep -Fxq '.config/nvim/lua/plugins/example.lua' .chezmoiignore
python3 - <<'PY'
from pathlib import Path

mise_owned = {"node", "pnpm", "tree-sitter", "lua", "luarocks", "java", "go", "uv"}
uv_owned = {"python", "python3"}
for installer in ("scripts/bootstrap/arch.sh", "scripts/bootstrap/ubuntu-wsl.sh"):
    text = Path(installer).read_text()
    assert "set -Eeuo pipefail\numask 022" in text
    assert text.index("\tprepare_sudo\n") < text.index("\tinstall_prerequisites\n")
    assert text.count("sudo -v </dev/tty") == 1
    assert "read -rp" not in text
    assert 'main "$@" </dev/null' in text
    assert 'sudo -n chsh -s "$zsh_path" "$username"' in text
    assert '--promptString "Git 提交者姓名=$DOTFILES_RESOLVED_GIT_NAME"' in text
    assert '--promptString "Git 提交者邮箱=$DOTFILES_RESOLVED_GIT_EMAIL"' in text
    identity_region = text[text.index("resolve_git_identity() {"):text.index("resolve_dotfiles_source() {")]
    assert "git log" not in identity_region and "git -C" not in identity_region
    assert "DOTFILES_SOURCE_DIR" in text and "DOTFILES_REPO_URL" in text
    assert "DOTFILES_BACKUP_EXISTING" in text
    assert "backup_managed_targets" in text
    assert 'chezmoi apply -v --force --no-tty --no-pager --color=false' in text
    assert 'RUSTUP_DIST_SERVER="${RUSTUP_DIST_SERVER:-https://mirrors.ustc.edu.cn/rust-static}"' in text
    assert 'RUSTUP_UPDATE_ROOT="${RUSTUP_UPDATE_ROOT:-https://mirrors.ustc.edu.cn/rust-static/rustup}"' in text
    assert "DOTFILES_MMDC_PUPPETEER_CONFIG" in text
    assert "nvim --headless --clean +qa" in text
    if installer == "scripts/bootstrap/arch.sh":
        assert 'git clone --depth 1 https://aur.archlinux.org/yay.git "$yay_dir/yay"' in text
    assert text.index("\tsetup_mise\n") < text.index("\tsetup_uv_python\n") < text.index("\tsetup_neovim_providers\n")
    runtime_dirs = text[text.index("setup_runtime_dirs() {"):text.index("setup_mise() {")]
    for name in ("gdb", "postgresql", "zsh", "mycli", "pgcli", "iredis", "less"):
        assert f'"$state_dir/{name}"' in runtime_dirs, f"{installer} missing state dir: {name}"
    assert 'chmod 700 "$state_dir"/{gdb,postgresql,zsh,mycli,pgcli,iredis,less}' in runtime_dirs

    mise_region = text[text.index("setup_mise() {"):text.index("setup_uv_python() {")]
    assert 'MISE_JOBS=1' in mise_region and 'MISE_HTTP_DOWNLOAD_TIMEOUT=10m' in mise_region
    assert 'timeout --signal=TERM --kill-after=30s 20m mise install --locked --yes --jobs 1' in mise_region
    uv_region = text[text.index("setup_uv_python() {"):text.index("install_rustup() {")]
    assert 'uv python install "$python_request"' in uv_region
    assert 'uv python find "$python_request" --managed-python' in uv_region
    assert 'ln -sfn "$managed_python" "$HOME/.local/bin/python"' in uv_region
    assert 'ln -sfn "$managed_python" "$HOME/.local/bin/python3"' in uv_region
    assert 'mise uninstall --all --yes python' in uv_region
    provider_region = text[text.index("setup_neovim_providers() {"):text.index("install_oh_my_zsh() {")]
    assert 'uv python find "$python_request" --managed-python' in provider_region
    assert 'uv venv --python "$managed_python"' in provider_region
    ownership_region = text[text.index("verify_runtime_ownership() {"):text.index("post_install_check() {")]
    assert 'mise config get tools.python' in ownership_region
    assert 'mise ls --installed python' in ownership_region
    assert 'uv python find cpython --managed-python' in ownership_region
    assert 'env -u VIRTUAL_ENV -u CONDA_PREFIX zsh -c' in ownership_region
    assert 'expected="/usr/bin/$tool"' in ownership_region
    assert '"psql-owner"' in ownership_region
    assert 'postgres mysqld mariadbd redis-server redis-sentinel' in ownership_region
    post_check = text[text.index("post_install_check() {"):]
    assert 'resolved=$(type -P "$tool"' in post_check
    assert 'resolved=$(command -v "$tool"' not in post_check

    package_region = text[text.index("install_packages() {"):text.index("setup_runtime_dirs() {")]
    package_tokens = {
        line.strip()
        for line in package_region.splitlines()
        if line.startswith("\t\t") and line.strip() and not line.strip().startswith('"')
    }
    overlap = mise_owned & package_tokens
    assert not overlap, f"{installer} package manager duplicates mise-owned tools: {sorted(overlap)}"
    uv_overlap = uv_owned & package_tokens
    assert not uv_overlap, f"{installer} package manager duplicates uv-owned tools: {sorted(uv_overlap)}"
PY
for f in dot_zshenv dot_config/zsh/dot_zshrc dot_config/zsh/dot_zprofile; do zsh -n "$f"; done
while IFS= read -r -d '' f; do luac -p "$f"; done < <(find dot_config -name '*.lua' -print0)
python3 - <<'PY'
import json, pathlib, tomllib
for path in pathlib.Path('dot_config').rglob('*.toml'):
    with path.open('rb') as f: tomllib.load(f)
for path in pathlib.Path('dot_config').rglob('*.json'):
    json.loads(path.read_text())

path = pathlib.Path('dot_config/waybar/config.jsonc')
s = path.read_text()
out = []
i = 0
in_string = False
escaped = False
while i < len(s):
    c = s[i]
    if in_string:
        out.append(c)
        if escaped:
            escaped = False
        elif c == '\\':
            escaped = True
        elif c == '"':
            in_string = False
        i += 1
        continue
    if c == '"':
        in_string = True
        out.append(c)
        i += 1
        continue
    if c == '/' and i + 1 < len(s) and s[i + 1] == '/':
        i += 2
        while i < len(s) and s[i] not in '\r\n':
            i += 1
        continue
    if c == '/' and i + 1 < len(s) and s[i + 1] == '*':
        i += 2
        while i + 1 < len(s) and not (s[i] == '*' and s[i + 1] == '/'):
            i += 1
        if i + 1 >= len(s):
            raise ValueError(f'unterminated block comment in {path}')
        i += 2
        continue
    out.append(c)
    i += 1
json.loads(''.join(out))

zshrc = pathlib.Path('dot_config/zsh/dot_zshrc').read_text()
zshenv = pathlib.Path('dot_zshenv').read_text()
omz_source = zshrc.index('source "$ZSH/oh-my-zsh.sh"')
hist_size = zshrc.index('HISTSIZE=10000')
assert hist_size > omz_source, "HISTSIZE must override Oh My Zsh after it loads"
assert 'export HISTFILE=' not in zshrc
assert 'export HISTSIZE=' not in zshrc
assert 'export SAVEHIST=' not in zshrc
assert 'typeset +x HISTFILE HISTSIZE SAVEHIST' in zshrc
assert 'HISTFILE="$XDG_STATE_HOME/zsh/history"' in zshrc
assert 'export LESSHISTFILE="$XDG_STATE_HOME/less/history"' in zshenv
assert 'REDISCLI_HISTFILE' not in zshenv
assert 'export LANG="${LANG:-C.UTF-8}"' in zshenv
assert 'export LANG="C.UTF-8"' not in zshenv

for path in [
    pathlib.Path('dot_config/zsh/dot_zprofile'),
    pathlib.Path('dot_config/zsh/dot_zshrc'),
]:
    for line in path.read_text().splitlines():
        assert not line.lstrip().startswith('. /etc/os-release'), f"{path} sources /etc/os-release"

treesitter = pathlib.Path('dot_config/nvim/lua/exact_plugins/treesitter.lua').read_text()
assert '"norg"' not in treesitter, "unsupported norg parser is still configured"
PY
for f in dot_config/eza/theme.yml dot_config/conda/dot_condarc_*; do yq eval '.' "$f" >/dev/null; done
mise config explain --file dot_config/mise/config.toml >/dev/null

echo '[1b] bootstrap interaction and pager isolation'
python3 scripts/check/bootstrap.py

echo '[2] render and apply to temporary homes'
"${ubuntu[@]}" apply --no-pager --color=false
"${arch[@]}" apply --no-pager --color=false
"${empty_identity[@]}" execute-template <dot_config/git/config.tmpl >"$tmp/git-empty-identity.conf"
! grep -qx '\[user\]' "$tmp/git-empty-identity.conf"
! git config --file "$tmp/git-empty-identity.conf" --get user.name >/dev/null
! git config --file "$tmp/git-empty-identity.conf" --get user.email >/dev/null
git config --file "$tmp/git-empty-identity.conf" --get core.pager >/dev/null
u="$tmp/home"
a="$tmp/home-arch"
for dest in "$u" "$a"; do
    python3 - "$dest/.config/mise" <<'PYLOCK'
import json, pathlib, sys, tomllib
root = pathlib.Path(sys.argv[1])
config = tomllib.loads((root / 'config.toml').read_text())
lock = tomllib.loads((root / 'mise.lock').read_text())
assert lock['lockfile_version'] >= 2, lock['lockfile_version']
assert set(config['tools']) == set(lock['tools']), lock['tools'].keys()
sidecars = set()
for tool, request in config['tools'].items():
    specifier = request if isinstance(request, str) else request['version']
    entries = lock['tools'][tool]
    assert len(entries) == 1, (tool, entries)
    entry = entries[0]
    assert specifier in entry['specifiers'], (tool, entry)
    if entry['backend'].startswith('npm:'):
        graph = entry['aube']
        path = root / graph['path']
        assert path.is_relative_to(root / 'locks'), graph
        assert graph['digest'].startswith('sha256:') and len(graph['digest']) == 71, graph
        manifest = json.loads((path / 'package.json').read_text())
        assert manifest['dependencies'][entry['backend'].removeprefix('npm:')] == entry['version'], entry
        assert (path / 'aube-lock.yaml').stat().st_size > 0, path
        sidecars.add(path)
assert sidecars == {p.parent for p in (root / 'locks').rglob('aube-lock.yaml')}, sidecars
PYLOCK
    zsh -n "$dest/.config/zsh/alias.zsh"
    test "$(git config --file "$dest/.config/git/config" --get user.name)" = 'A # B "quoted" \ path'
    test "$(git config --file "$dest/.config/git/config" --get user.email)" = test@example.invalid
    ! git config --file "$dest/.config/git/config" --get core.editor >/dev/null
    test "$(git config --file "$dest/.config/git/config" --get core.pager)" = 'diff-so-fancy | less --tabs=4 -RFX'
    test "$(git config --file "$dest/.config/git/config" --get interactive.diffFilter)" = 'diff-so-fancy --patch'
    test "$(git config --file "$dest/.config/git/config" --get gpg.program)" = /usr/bin/gpg
    test "$(cat "$dest/.config/uv/.python-version")" = cpython
    grep -qx 'python-preference = "only-managed"' "$dest/.config/uv/uv.toml"
    grep -qx 'index-url = "https://mirrors.aliyun.com/pypi/simple"' "$dest/.config/uv/uv.toml"
    test ! -e "$dest/bin/pip"
    test ! -e "$dest/bin/pip3"
    test "$(git config --file "$dest/.config/git/config" --get-all credential.helper | tail -n 1)" = "cache --timeout=3600"
    test "$(stat -c %a "$dest/.ssh/config")" = 600
    test "$(stat -c %a "$dest/.ssh/config.d/10-dotfiles.conf")" = 600
    test "$(grep -c 'Include.*10-dotfiles.conf' "$dest/.ssh/config")" = 1
    grep -q '^table_format = psql_unicode$' "$dest/.config/pgcli/config"
    grep -qx 'pager = env PAGER=less pspg --only-for-tables' "$dest/.config/pgcli/config"
    grep -qx 'pager = env PAGER=less pspg --only-for-tables' "$dest/.config/mycli/myclirc"
    grep -qx 'history_file = ~/.local/state/mycli/history' "$dest/.config/mycli/myclirc"
    grep -qx 'log_file = ~/.local/state/mycli/log' "$dest/.config/mycli/myclirc"
    grep -qx 'history_file = ~/.local/state/pgcli/history' "$dest/.config/pgcli/config"
    grep -qx 'log_file = ~/.local/state/pgcli/log' "$dest/.config/pgcli/config"
    grep -qx 'history_location = ~/.local/state/iredis/history' "$dest/.config/iredis/iredisrc"
    ! grep -Eq '^log_location[[:space:]]*=' "$dest/.config/iredis/iredisrc"
    ! grep -Eq '^(smart_completion|timing|enable_pager)[[:space:]]*=' "$dest/.config/mycli/myclirc"
    ! grep -Eq '^(smart_completion|timing|enable_pager)[[:space:]]*=' "$dest/.config/pgcli/config"
    grep -qx 'theme = 22' "$dest/.config/pspg/pspgconf"
    grep -qx 'no_mouse = true' "$dest/.config/pspg/pspgconf"
    ! grep -Eq '^(show_scrollbar|last_row_search|progressive_load_mode|border_type)[[:space:]]*=' "$dest/.config/pspg/pspgconf"
    ! grep -Eq '^pager[[:space:]]*=' "$dest/.config/iredis/iredisrc"
    test "$(stat -c %a "$dest/.config/gh/config.yml")" = 600
    test "$(yq eval '.aliases.co' "$dest/.config/gh/config.yml")" = 'pr checkout'
    test ! -e "$dest/.config/gh/hosts.yml"
done

test "$(VISUAL=nvim EDITOR=nvim GIT_CONFIG_GLOBAL="$u/.config/git/config" GIT_CONFIG_NOSYSTEM=1 git var GIT_EDITOR)" = nvim
test "$(VISUAL='' EDITOR=nvim GIT_CONFIG_GLOBAL="$u/.config/git/config" GIT_CONFIG_NOSYSTEM=1 git var GIT_EDITOR)" = nvim
test ! -e "$u/.config/hypr"
test -x "$a/.config/waybar/scripts/gpu-usage.sh"
test -f "$a/.config/wallpapers/lock.jpg"
test ! -e "$a/.config/wallpapers/lock.png"
test "$(file -b --mime-type "$a/.config/wallpapers/lock.jpg")" = image/jpeg
grep -q 'wallpapers/lock.jpg' "$a/.config/hypr/hyprlock.conf"
grep -q 'wallpapers/wallpaper.png' "$a/.config/hypr/hyprland.lua"
grep -Fq 'hl.env("XMODIFIERS", "@im=fcitx")' "$a/.config/hypr/hyprland.lua"
grep -Fq 'hl.env("QT_IM_MODULE", "fcitx")' "$a/.config/hypr/hyprland.lua"
! grep -Fq 'ELECTRON_OZONE_PLATFORM_HINT' "$a/.config/hypr/hyprland.lua"
! grep -Fq 'hl.env("OZONE_PLATFORM"' "$a/.config/hypr/hyprland.lua"
grep -qx -- '--enable-wayland-ime' "$a/.config/chrome-flags.conf"
! grep -q -- '--ozone-platform=wayland' "$a/.config/chrome-flags.conf"
! grep -q '^[[:space:]]*#' "$a/.config/chrome-flags.conf"
"${ubuntu[@]}" apply --no-pager --color=false
"${arch[@]}" apply --no-pager --color=false
"${ubuntu[@]}" verify --no-pager --color=false
"${arch[@]}" verify --no-pager --color=false
test "$(grep -c 'Include.*10-dotfiles.conf' "$a/.ssh/config")" = 1
"${cm[@]}" execute-template --init < .chezmoi.toml.tmpl > "$tmp/rendered.toml"
python3 - "$tmp/rendered.toml" "$u/.config/starship/starship.toml" <<'PY'
import sys, tomllib
with open(sys.argv[1], 'rb') as f:
    config = tomllib.load(f)
data = config['data']
assert data['name'] == 'A # B "quoted" \\ path'
assert config['diff']['pager'] == 'diff-so-fancy | less --tabs=4 -RFX'
with open(sys.argv[2], 'rb') as f: tomllib.load(f)
PY
STARSHIP_CONFIG="$u/.config/starship/starship.toml" all_proxy=socks5h://127.0.0.1:7890 starship prompt --right | grep -q 'socks5h://127.0.0.1:7890'
ssh_effective=$(ssh -G -F "$a/.ssh/config" example.invalid 2>/dev/null)
grep -q '^serveraliveinterval 60$' <<<"$ssh_effective"
grep -q '^serveralivecountmax 3$' <<<"$ssh_effective"
grep -q '^controlmaster auto$' <<<"$ssh_effective"

echo '[3] database pager behavior'
mkdir -p "$u/.local/state/"{mycli,pgcli,iredis}
mycli_python=$(head -1 "$(command -v mycli)" | sed 's/^#!//')
HOME="$u" PAGER=less LESS=-R "$mycli_python" - "$u/.config/mycli/myclirc" <<'PY'
import os
import sys

from mycli.client import MyCli

client = MyCli(myclirc=sys.argv[1])
main = client.config["main"]
assert main["smart_completion"] == "True"
assert main["timing"] == "True"
assert main["enable_pager"] == "True"
assert main["numeric_alignment"] == "right"
assert main["binary_display"] == "hex"
assert main["multi_line"] == "True"
assert main["destructive_warning"] == "True"
assert main["table_format"] == "psql_unicode"
assert main["auto_vertical_output"] == "True"
assert main["keyword_casing"] == "upper"
assert main["syntax_style"] == "native"
assert main["history_file"] == "~/.local/state/mycli/history"
assert main["log_file"] == "~/.local/state/mycli/log"
assert client.config["colors"]["completion-menu.completion"] == "bg:#008888 #ffffff"
assert client.config["colors"]["bottom-toolbar"] == "bg:#3a3a5c #c0c0d0"
client.configure_pager()
assert os.environ["PAGER"] == "env PAGER=less pspg --only-for-tables"
assert os.environ["LESS"] == "-R"
PY

pgcli_python=$(head -1 "$(command -v pgcli)" | sed 's/^#!//')
HOME="$u" PAGER=less LESS=-R "$pgcli_python" - "$u/.config/pgcli/config" "$tmp" <<'PY'
import os
import pathlib
import sys

from pgcli.main import PGCli, OutputSettings, format_output

config_path, out_dir = sys.argv[1:3]
client = PGCli(pgclirc_file=config_path)
assert os.environ["PAGER"] == "env PAGER=less pspg --only-for-tables"
assert os.environ["LESS"] == "-R"
assert client.config["main"]["smart_completion"] == "True"
assert client.config["main"]["timing"] == "True"
assert client.config["main"]["enable_pager"] == "True"
assert client.config["main"]["auto_retry_closed_connection"] == "True"
assert client.config["main"]["multi_line"] == "True"
assert client.config["main"]["table_format"] == "psql_unicode"
assert client.config["main"]["auto_expand"] == "True"
assert client.config["main"]["keyword_casing"] == "upper"
assert client.config["main"]["syntax_style"] == "native"
assert client.config["main"]["row_limit"] == "1000"
assert client.config["main"]["max_field_width"] == "500"
assert client.config["main"]["history_file"] == "~/.local/state/pgcli/history"
assert client.config["main"]["log_file"] == "~/.local/state/pgcli/log"
assert client.config["colors"]["completion-menu.completion"] == "bg:#008888 #ffffff"
assert client.config["colors"]["bottom-toolbar"] == "bg:#3a3a5c #c0c0d0"

normal = OutputSettings(
    table_format=client.table_format,
    missingval=client.null_string,
    max_width=80,
    max_field_width=client.max_field_width,
)
vertical = normal._replace(expanded=True)

table = "\n".join(
    format_output(None, [(1, "Alice"), (2, "Bob")], ["id", "name"], None, normal)
)
long_text = "plan-" + ("x" * 180)
expanded = "\n".join(
    format_output(None, [(long_text,)], ["EXPLAIN"], None, vertical)
)

pathlib.Path(out_dir, "pgcli-table.txt").write_text(table + "\n")
pathlib.Path(out_dir, "pgcli-vertical.txt").write_text(expanded + "\n")
pathlib.Path(out_dir, "plain-text.txt").write_text(
    "ordinary long prose output that is not a table and should fall back to less\n"
)
PY

cat >"$tmp/bin/pager-fallback" <<'SH'
#!/bin/sh
printf 'fallback\n' >>"$PAGER_MARKER"
cat
SH
chmod +x "$tmp/bin/pager-fallback"

: >"$tmp/table.marker"
printf q | timeout 3 script -qfec \
    "PAGER_MARKER='$tmp/table.marker' PAGER='$tmp/bin/pager-fallback' PSPG_CONF='$u/.config/pspg/pspgconf' TERM=xterm pspg --only-for-tables '$tmp/pgcli-table.txt'" \
    /dev/null >/dev/null 2>&1 || true
test ! -s "$tmp/table.marker"

: >"$tmp/vertical.marker"
printf q | timeout 3 script -qfec \
    "PAGER_MARKER='$tmp/vertical.marker' PAGER='$tmp/bin/pager-fallback' PSPG_CONF='$u/.config/pspg/pspgconf' TERM=xterm pspg --only-for-tables '$tmp/pgcli-vertical.txt'" \
    /dev/null >/dev/null 2>&1 || true
test ! -s "$tmp/vertical.marker"

: >"$tmp/text.marker"
PAGER_MARKER="$tmp/text.marker" PAGER="$tmp/bin/pager-fallback" PSPG_CONF="$u/.config/pspg/pspgconf" TERM=xterm \
    pspg --only-for-tables "$tmp/plain-text.txt" >/dev/null 2>&1
grep -qx fallback "$tmp/text.marker"

iredis_python=$(head -1 "$(command -v iredis)" | sed 's/^#!//')
HOME="$u" PAGER=less LESS=-R "$iredis_python" - "$u/.config/iredis/iredisrc" <<'PY'
import os
import sys

import iredis.config as config_module
from iredis.client import Client

config_module.load_config_files(sys.argv[1])
assert not config_module.config.pager
assert config_module.config.history_location == "~/.local/state/iredis/history"
assert not config_module.config.log_location
client = object.__new__(Client)
Client.set_default_pager(client, config_module.config)
assert os.environ["PAGER"] == "less"
assert os.environ["LESS"] == "-R"
PY

echo '[4] GPU counters and fallback'
cat >"$tmp/bin/nvidia-smi" <<'SH'
#!/bin/sh
printf '%s\n' "$GPU_MOCK"
exit "${GPU_MOCK_RC:-0}"
SH
chmod +x "$tmp/bin/nvidia-smi"
gpu="$a/.config/waybar/scripts/gpu-usage.sh"
export GPU_SYSFS_ROOT="$tmp/drm"
test "$(PATH="$tmp/bin:$PATH" GPU_MOCK=$'20\n40\nN/A\n150' "$gpu")" = '30%'
test "$(PATH="$tmp/bin:$PATH" GPU_MOCK=N/A "$gpu")" = 'N/A'
mkdir -p "$tmp/drm/card0/device" "$tmp/drm/card1/device"
printf '0x1002\n' >"$tmp/drm/card0/device/vendor"
printf '0x1002\n' >"$tmp/drm/card1/device/vendor"
printf '20\n' >"$tmp/drm/card0/device/gpu_busy_percent"
printf '80\n' >"$tmp/drm/card1/device/gpu_busy_percent"
test "$(PATH="$tmp/bin:$PATH" GPU_MOCK=N/A "$gpu")" = '50%'
test "$(PATH="$tmp/bin:$PATH" GPU_MOCK=99 GPU_MOCK_RC=1 "$gpu")" = '50%'
printf 'N/A\n' >"$tmp/drm/card0/device/gpu_busy_percent"
printf '101\n' >"$tmp/drm/card1/device/gpu_busy_percent"
test "$(PATH="$tmp/bin:$PATH" GPU_MOCK=N/A "$gpu")" = 'N/A'
printf '0x8086\n' >"$tmp/drm/card1/device/vendor"
printf '42\n' >"$tmp/drm/card1/device/gpu_busy_percent"
test "$(PATH="$tmp/bin:$PATH" GPU_MOCK=N/A "$gpu")" = '42%'

echo '[5] Zsh PATH, history, aliases, proxy and Git workflow'
zsh -f -c '
  source "$1"
  [[ "$LESSHISTFILE" == "$XDG_STATE_HOME/less/history" ]] || exit 1
  first=$PATH
  source "$1"
  [[ "$PATH" == "$first" ]] || { print -u2 "PATH not idempotent"; exit 1; }
  [[ ${#path} == ${#${(u)path}} ]] || exit 1
  [[ "$(whence -p git)" == /usr/bin/git ]] || exit 1
  [[ "$(whence -p gpg)" == /usr/bin/gpg ]] || exit 1
  [[ "$(whence -p gcc)" == /usr/bin/gcc ]] || exit 1
  [[ "$(whence -p ld)" == /usr/bin/ld ]] || exit 1
  if [[ -d /home/linuxbrew/.linuxbrew ]]; then
    [[ "$(whence -p clang)" == /home/linuxbrew/.linuxbrew/opt/llvm/bin/clang ]] || exit 1
    [[ "$(whence -p psql)" == /home/linuxbrew/.linuxbrew/opt/libpq/bin/psql ]] || exit 1
  else
    [[ -n "$(whence -p clang)" ]] || exit 1
  fi
' _ "$root/dot_zshenv"
# A child shell must read ~/.zshenv again, not inherit an exported ZDOTDIR.
mkdir -p "$tmp/zhome/.config/zsh"
cp dot_zshenv "$tmp/zhome/.zshenv"
printf '%s\n' 'export DOTFILES_ENV_LOADED=1' >>"$tmp/zhome/.zshenv"
env -u ZDOTDIR HOME="$tmp/zhome" zsh -c '
    [[ "$DOTFILES_ENV_LOADED" == 1 && "$ZDOTDIR" == "$HOME/.config/zsh" ]] || exit 1
    [[ -z "$(command env | command grep "^ZDOTDIR=")" ]] || exit 1
    unset DOTFILES_ENV_LOADED
    zsh -c "test \"\$DOTFILES_ENV_LOADED\" = 1"
'

mkdir -p "$tmp/zhome-venv/.venv/bin" "$tmp/zhome-venv/.local/share/mise/shims"
cp dot_zshenv "$tmp/zhome-venv/.zshenv"
printf '#!/bin/sh\nexit 0\n' >"$tmp/zhome-venv/.venv/bin/python"
chmod +x "$tmp/zhome-venv/.venv/bin/python"
env -u ZDOTDIR HOME="$tmp/zhome-venv" VIRTUAL_ENV="$tmp/zhome-venv/.venv" PATH=/usr/bin:/bin zsh -c '
    [[ "$(whence -p python)" == "$VIRTUAL_ENV/bin/python" ]] || exit 1
    first=$PATH
    zsh -c '"'"'[[ "$(whence -p python)" == "$VIRTUAL_ENV/bin/python" ]]'"'"' || exit 1
    [[ "$PATH" == "$first" ]] || exit 1
'

# Simulate Oh My Zsh's history floor and verify our final policy wins without exporting shell-only state.
mkdir -p "$tmp/zhome-history/.oh-my-zsh"
cat >"$tmp/zhome-history/.oh-my-zsh/oh-my-zsh.sh" <<'SH'
(( HISTSIZE < 50000 )) && HISTSIZE=50000
(( SAVEHIST < 10000 )) && SAVEHIST=10000
setopt HIST_IGNORE_DUPS
setopt SHARE_HISTORY
SH
env -u NAME -u VERSION -u ID -u ID_LIKE -u PRETTY_NAME -u VERSION_ID \
    HISTFILE=/tmp/inherited-history HISTSIZE=123 SAVEHIST=456 \
    HOME="$tmp/zhome-history" XDG_STATE_HOME="$tmp/zhome-history/.local/state" PATH=/usr/bin:/bin XDG_VTNR=0 \
    /usr/bin/zsh -dfi -c '
        mkdir -p "$XDG_STATE_HOME/zsh"
        source "$1"
        source "$2"
        [[ "$HISTFILE" == "$XDG_STATE_HOME/zsh/history" ]] || exit 1
        [[ "$HISTSIZE" == 10000 && "$SAVEHIST" == 10000 ]] || exit 1
        [[ -o HIST_IGNORE_DUPS && -o HIST_IGNORE_ALL_DUPS && -o HIST_REDUCE_BLANKS && -o SHARE_HISTORY ]] || exit 1
        [[ -z "${NAME+x}${VERSION+x}${ID+x}${ID_LIKE+x}${PRETTY_NAME+x}${VERSION_ID+x}" ]] || exit 1
        ! export -p | grep -Eq " (HISTFILE|HISTSIZE|SAVEHIST)="
        print -s -- xdg-history-probe
        fc -W "$HISTFILE"
        grep -q xdg-history-probe "$HISTFILE"
    ' _ "$u/.config/zsh/.zprofile" "$u/.config/zsh/.zshrc"

awk '/^proxy\(\) {/{copy=1} /^conda-mirror\(\) {/{copy=0} copy' dot_config/zsh/dot_zshrc >"$tmp/proxy.zsh"
# Synthetic WSL + NAT/mirrored, regardless of the host running this test.
cat >"$tmp/bin/grep" <<'SH'
#!/bin/sh
case "$*" in *'/proc/version'*) exit 0;; esac
exec /usr/bin/grep "$@"
SH
cat >"$tmp/bin/wslinfo" <<'SH'
#!/bin/sh
printf '%s\n' "$WSL_MODE"
SH
cat >"$tmp/bin/ip" <<'SH'
#!/bin/sh
printf '%s\n' 'default via 172.20.0.1 dev eth0'
SH
chmod +x "$tmp/bin/"{grep,wslinfo,ip}
PATH="$tmp/bin:$PATH" zsh -f -c '
    source "$1"
    export WSL_MODE=mirrored
    proxy >/dev/null && [[ "$http_proxy" == http://127.0.0.1:7890 && "$HTTP_PROXY" == "$http_proxy" ]] || exit 1
    export WSL_MODE=nat
    proxy >/dev/null && [[ "$http_proxy" == http://172.20.0.1:7890 ]] || exit 1
    proxy 192.0.2.1 >/dev/null && [[ "$all_proxy" == socks5h://192.0.2.1:7890 ]] || exit 1
    unproxy >/dev/null
    [[ -z "${http_proxy+x}${HTTP_PROXY+x}${all_proxy+x}${ALL_PROXY+x}" ]]
' _ "$tmp/proxy.zsh"

cat >"$tmp/bin/matlab" <<'SH'
#!/bin/sh
printf '<%s>\n' "$@"
SH
cp "$tmp/bin/matlab" "$tmp/bin/matlab.exe"
chmod +x "$tmp/bin/"{matlab,matlab.exe}
PATH="$tmp/bin:$PATH" zsh -f -c '
    source "$1"
    [[ "$(alias ur)" == "ur='\''uv run'\''" ]] || exit 1
    alias -s tar >/dev/null
    alias -s tgz >/dev/null
    ! alias -s tar.gz >/dev/null 2>&1
    out=$(mrun "disp(1); exit") || exit 1
    [[ "$out" == *"<-r>"* && "$out" == *"<disp(1); exit>"* ]] || exit 1
    ! mrun one two >/dev/null 2>&1
' _ "$u/.config/zsh/alias.zsh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
git init -q --bare --initial-branch=main "$tmp/remote.git"
git clone -q "$tmp/remote.git" "$tmp/producer"
git -C "$tmp/producer" commit -qm initial --allow-empty
git -C "$tmp/producer" push -qu origin main
git clone -q "$tmp/remote.git" "$tmp/repo"
git init -q "$tmp/repo/nested"
git -C "$tmp/producer" commit -qm update --allow-empty
git -C "$tmp/producer" push -q
# Ignore the nested repository for the dirty-worktree test; it must never be traversed.
printf '/nested/\n' >"$tmp/repo/.git/info/exclude"
setsid --wait zsh -f -c '
    source "$1"
    out=$(gpall -n 2 "$2") || exit 1
    [[ "$out" == *"命中 1 个仓库"* && "$out" == *"updated +1 commits"* ]] || { print -r -- "$out"; exit 1; }
    out=$(gpall -n 2 "$2") || exit 1
    [[ "$out" == *"already up to date"* ]] || exit 1
    touch "$2/untracked"
    out=$(gpall "$2") || exit 1
    [[ "$out" == *"skipped: uncommitted changes"* ]] || exit 1
    rm "$2/untracked"
    git -C "$2" commit --quiet --allow-empty -m ahead
    out=$(gpall "$2") || exit 1
    [[ "$out" == *"local branch ahead by 1 commits"* ]] || exit 1
    out=$(gpall -n 2>&1); rc=$?
    [[ $rc == 2 && "$out" != *"shift"* ]] || exit 1
    # A competing upstream commit must fail fast-forward without touching local HEAD.
    git -C "$3" commit --quiet --allow-empty -m diverged
    git -C "$3" push --quiet
    before=$(git -C "$2" rev-parse HEAD)
    out=$(gpall "$2"); rc=$?
    [[ $rc == 1 && "$out" == *"diverged from upstream"* && "$(git -C "$2" rev-parse HEAD)" == "$before" ]] || exit 1
    cd "$2"
    touch do-not-delete
    gnuke </dev/null >/dev/null 2>&1
    [[ $? == 1 && -f do-not-delete ]] || exit 1
    alias gnuke="false"
    source "$1"
    [[ "$(whence -w gnuke)" == "gnuke: function" ]] || exit 1
' _ "$u/.config/zsh/alias.zsh" "$tmp/repo" "$tmp/producer"

echo '[6] Neovim, GDB and tmux configuration'
cat >"$tmp/nvim-check.lua" <<'LUA'
dofile(vim.env.DOTFILES_AUTOCMDS)
vim.api.nvim_exec_autocmds("BufEnter", {})
assert(#vim.fn.getmatches() == 1, "missing whitespace highlight")
vim.cmd("enew")
vim.bo.buftype = "nofile"
vim.api.nvim_exec_autocmds("BufEnter", {})
assert(#vim.fn.getmatches() == 0, "highlight leaked to special buffer")
vim.bo.buftype = ""
vim.api.nvim_exec_autocmds("BufEnter", {})
assert(#vim.fn.getmatches() == 1, "highlight not restored")
vim.api.nvim_exec_autocmds("ColorScheme", {})
assert(vim.api.nvim_get_hl(0, { name = "ExtraWhitespace" }).bg == 0xff0000)
vim.bo.filetype = "lua"
assert(vim.bo.shiftwidth == 2)
LUA
DOTFILES_AUTOCMDS="$root/dot_config/nvim/lua/config/autocmds.lua" nvim --headless -u NONE -i NONE -l "$tmp/nvim-check.lua"
# Project-local .gdbinit is enabled only inside the trusted ~/workspace tree.
mkdir -p "$tmp/gdb-home/.config/gdb" "$tmp/gdb-home/.local/state/gdb" "$tmp/gdb-home/workspace/project"
cp dot_config/gdb/gdbinit "$tmp/gdb-home/.config/gdb/gdbinit"
printf '%s\n' 'set history size 12345' >"$tmp/gdb-home/workspace/project/.gdbinit"
gdb_output=$(
    cd "$tmp/gdb-home/workspace/project"
    HOME="$tmp/gdb-home" XDG_CONFIG_HOME="$tmp/gdb-home/.config" gdb -q --batch -ex 'show auto-load safe-path' -ex 'show history size' 2>&1
)
grep -q 'The size of the command history is 12345.' <<<"$gdb_output"
# Skip plugin bootstrap; verify all native tmux settings using a private socket.
sed '/run.*plugins\/tpm\/tpm/d' dot_config/tmux/tmux.conf >"$tmp/tmux.conf"
tmux -S "$tmp/tmux.sock" -f "$tmp/tmux.conf" new-session -d
test "$(tmux -S "$tmp/tmux.sock" show-option -gv prefix)" = C-b
tmux -S "$tmp/tmux.sock" kill-server
echo 'All dotfiles regression checks passed.'
