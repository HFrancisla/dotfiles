#!/usr/bin/env python3
"""Exercise bootstrap interaction without installing packages or touching real HOME."""

import errno
import os
import pty
import select
import signal
import subprocess
import tempfile
import time
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BOOTSTRAP = ROOT / "scripts/bootstrap"
INSTALLERS = ("arch.sh", "ubuntu-wsl.sh")
COMMON = (BOOTSTRAP / "common.sh").read_text()


def run_pty(args, env, responses=()):
    """Answer only expected prompts; a pager or unexpected prompt must time out."""
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(env["HOME"])
        os.execvpe(args[0], args, env)

    output = bytearray()
    prompt_buffer = bytearray()
    answers = iter(responses)
    pending = next(answers, None)
    deadline = time.monotonic() + 15
    try:
        while time.monotonic() < deadline:
            if not select.select([fd], [], [], 0.1)[0]:
                continue
            try:
                chunk = os.read(fd, 65536)
            except OSError as exc:
                if exc.errno != errno.EIO:
                    raise
                break
            if not chunk:
                break
            output.extend(chunk)
            prompt_buffer.extend(chunk)
            if pending and pending[0].encode() in prompt_buffer:
                os.write(fd, pending[1].encode() + b"\r")
                prompt_buffer.clear()
                pending = next(answers, None)
        else:
            expected = pending[0] if pending else "<process exit>"
            tail = output[-4096:].decode(errors="replace")
            raise AssertionError(f"Unexpected terminal wait for {expected!r}: {tail}")
        _, status = os.waitpid(pid, 0)
        pid = None
        assert pending is None, output.decode(errors="replace")
        return os.waitstatus_to_exitcode(status), output.decode(errors="replace")
    finally:
        if pid is not None:
            os.killpg(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
        os.close(fd)


def function(text, name):
    return f"{name}() {{\n" + text.split(f"\n{name}() {{\n", 1)[1].split("\n}\n", 1)[0] + "\n}\n"


def isolated_env(home):
    env = os.environ.copy()
    for key in list(env):
        if key.startswith(("CHEZMOI_", "GIT_CONFIG_", "XDG_", "MISE_")):
            env.pop(key)
    env.update(
        HOME=str(home),
        XDG_CONFIG_HOME=str(home / ".config"),
        XDG_CACHE_HOME=str(home / ".cache"),
        XDG_DATA_HOME=str(home / ".local/share"),
        XDG_STATE_HOME=str(home / ".local/state"),
        GIT_CONFIG_GLOBAL="/dev/null",
        GIT_CONFIG_NOSYSTEM="1",
        TERM="dumb",
        NO_COLOR="1",
    )
    return env


def check_installer(name, home):
    platform_text = (BOOTSTRAP / name).read_text()
    text = COMMON + "\n" + platform_text
    platform = "arch" if name == "arch.sh" else "ubuntu"
    home.mkdir()
    env = isolated_env(home)
    source = home / "workspace/personal/dotfiles"
    source.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(source)], env=env, check=True)
    marker = home / "pager-called"
    (source / ".chezmoi.toml.tmpl").write_text(
        'sourceDir = {{ .chezmoi.sourceDir | quote }}\n'
        f'[diff]\npager = "touch {marker}; cat"\n'
        '[data]\n'
        'name = {{ promptStringOnce . "name" "Git 提交者姓名" | quote }}\n'
        'email = {{ promptStringOnce . "email" "Git 提交者邮箱" | quote }}\n'
    )
    managed = source / "dot_probe"
    managed.write_text("initial\n")
    subprocess.run(["git", "-C", str(source), "add", "."], env=env, check=True)
    subprocess.run(
        [
            "git", "-C", str(source),
            "-c", "user.name=Test User",
            "-c", "user.email=test@example.invalid",
            "commit", "-q", "-m", "initial",
        ],
        env=env,
        check=True,
    )
    dest = home / ".probe"
    script = source / "scripts/apply.sh"
    script.parent.mkdir()
    (source / ".chezmoiignore").write_text("scripts/\n")
    script.write_text(
        'set -Eeuo pipefail\nYELLOW= BOLD= NC=\n'
        'step() { :; }\ninfo() { printf "%s\\n" "$*"; }\n'
        'warn() { printf "%s\\n" "$*" >&2; }\nerror() { warn "$@"; }\n'
        'success() { info "$@"; }\n'
        + function(text, "resolve_git_identity")
        + function(text, "resolve_dotfiles_source")
        + function(text, "backup_managed_targets")
        + function(text, "apply_dotfiles")
        + 'apply_dotfiles\n'
    )
    args = ["bash", str(script)]

    # No bootstrap prompt is allowed. The repository commit author must not
    # become this machine's Git identity when the current user has not configured one.
    rc, out = run_pty(args, env)
    assert rc == 0 and dest.read_text() == "initial\n" and not marker.exists(), out
    assert "自动应用到家目录" in out, out
    assert "跳过 user.name/user.email 配置" in out, out
    config = tomllib.loads((home / ".config/chezmoi/chezmoi.toml").read_text())
    assert config["data"]["name"] == "" and config["data"]["email"] == "", config

    rc, out = run_pty(args, env)
    assert rc == 0 and "没有检测到差异" in out and not marker.exists(), out

    # The pager remains enabled for normal interactive/manual commands.
    managed.write_text("manual diff\n")
    subprocess.run(["chezmoi", "diff"], env=env, cwd=home, check=True, capture_output=True)
    assert marker.exists(), "test pager was never configured"
    marker.unlink()

    # The bootstrap source repository is authoritative. Local managed-file edits
    # are overwritten without entering chezmoi's conflict TUI.
    dest.write_text("local edit\n")
    managed.write_text("updated\n")
    rc, out = run_pty(args, env)
    assert rc == 0 and dest.read_text() == "updated\n" and not marker.exists(), out
    assert "自动应用到家目录" in out and "overwrite" not in out.lower(), out
    backups = list((home / ".local/state/dotfiles/backups").glob("*/.probe"))
    assert len(backups) == 1 and backups[0].read_text() == "local edit\n", backups
    assert (backups[0].parent.stat().st_mode & 0o777) == 0o700, backups[0].parent

    # Use the actual entrypoint guard with a harmless main; the piped script
    # must not supply stdin to child commands.
    entry = platform_text[platform_text.index("# 安装命令统一使用非交互 stdin；sudo 从 TTY 获取授权。"):]
    pipe_script = home / "pipe.sh"
    pipe_script.write_text(
        'set -eu\nerror() { printf "%s\\n" "$*" >&2; }\n'
        'main() { if read -r answer; then printf "unexpected stdin: %s\\n" "$answer" >&2; return 91; fi; }\n'
        + entry
    )
    rc, out = run_pty(
        ["bash", "-c", 'cat "$1" | bash', "_", str(pipe_script)],
        env,
    )
    assert rc == 0 and "unexpected stdin" not in out, out
    no_tty = subprocess.run(
        ["bash", str(pipe_script)], check=False, env=env, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, start_new_session=True, timeout=5,
    )
    assert no_tty.returncode != 0 and "TTY" in no_tty.stderr, no_tty

    # Only a local sibling common.sh may be loaded; missing files must fail.
    loader = home / "loader.sh"
    loader.write_text(
        'set -Eeuo pipefail\n'
        + function(platform_text, "load_bootstrap_common")
        + 'load_bootstrap_common\ndeclare -F prepare_sudo >/dev/null\n'
    )
    result = subprocess.run(["bash", str(loader)], check=False, env=env,
                            cwd=home, capture_output=True)
    assert result.returncode != 0, result
    (home / "common.sh").write_text(COMMON)
    result = subprocess.run(["bash", str(loader)], check=False, env=env,
                            cwd=home, capture_output=True)
    assert result.returncode == 0, result

    # A failed downloader must never run partial script content or report success.
    functions = (
        f'set -Eeuo pipefail\nDOTFILES_PLATFORM={platform}\nstep() {{ :; }}\ninfo() {{ :; }}\n'
        'success() { :; }\nerror() { printf "%s\\n" "$*" >&2; }\n'
    )
    downloader = (
        functions
        + 'curl() { printf "touch %s\\n" "$HOME/partial-executed"; return 22; }\n'
        + 'install_zsh_plugins() { touch "$HOME/plugins-called"; }\n'
        + function(text, "install_oh_my_zsh")
        + 'install_oh_my_zsh\n'
    )
    result = subprocess.run(["bash", "-c", downloader], check=False, env=env, cwd=home, capture_output=True)
    assert result.returncode == 22, result
    assert not (home / "partial-executed").exists() and not (home / "plugins-called").exists()

    # Test both successful and failed one-shot environment loading, without
    # running real mise installation or modifying installed tools.
    mise_mock = (
        functions
        + """timeout() {
    case "$3" in 20m|10m) ;; *) return 91;; esac
    test "$1" = --signal=TERM && test "$2" = --kill-after=30s || return 91
    shift 3
    "$@"
}
verify_mermaid_cli() { return 0; }
mise() {
    case "$1" in
        lock)
            test "$#" = 3 && test "$2" = --check && test "$3" = --global || return 95
            test "${MISE_LOCK_FAIL:-0}" = 0 || return 96
            ;;
        install)
            printf 'install\\n' >> "$HOME/mise-calls"
            test "$2" = --locked && test "$3" = --yes && test "$4" = --jobs && test "$5" = 1 || return 92
            test "$MISE_JOBS" = 1 && test "$MISE_HTTP_TIMEOUT" = 30s || return 93
            test "$MISE_HTTP_DOWNLOAD_TIMEOUT" = 10m && test "$MISE_HTTP_RETRIES" = 5 || return 94
            ;;
        reshim) ;;
        env)
            test "$2" = -s && test "$3" = bash
            test "${MISE_ENV_FAIL:-0}" = 0 || return 23
            printf 'export MISE_PROBE=ready\\n'
            ;;
        exec)
            case "$3" in lua) echo 'Lua 5.1';; luarocks) echo '5.1';; *) return 1;; esac
            ;;
        *) return 1;;
    esac
}
"""
        + function(text, "setup_mise")
        + 'setup_mise\ntest "$MISE_PROBE" = ready\n'
    )
    result = subprocess.run(["bash", "-c", mise_mock], check=False, env=env, cwd=home, capture_output=True)
    assert result.returncode == 0, result
    result = subprocess.run(
        ["bash", "-c", mise_mock], check=False, env={**env, "MISE_ENV_FAIL": "1"}, cwd=home, capture_output=True
    )
    assert result.returncode == 23, result
    calls = (home / "mise-calls").read_bytes()
    result = subprocess.run(
        ["bash", "-c", mise_mock], check=False, env={**env, "MISE_LOCK_FAIL": "1"}, cwd=home, capture_output=True
    )
    assert result.returncode == 1 and "mise 锁文件校验失败" in result.stderr.decode(), result
    assert (home / "mise-calls").read_bytes() == calls, "invalid lock must not start installation"

    # uv owns the development Python runtime. The installer must read the
    # deployed latest-stable CPython request, install default python/python3
    # entry points, and reject a missing request without touching the host interpreter.
    uv_config = home / ".config/uv"
    uv_config.mkdir(parents=True, exist_ok=True)
    (uv_config / ".python-version").write_text("cpython\n")
    uv_mock = (
        functions
        + r"""uv() {
    test "$1" = python || return 81
    case "$2" in
        install)
            test "$3" = --default && test "$4" = cpython && test "$#" = 4 || return 82
            managed="$HOME/.local/share/uv/python/cpython-3.15-test/bin/python3.15"
            mkdir -p "${managed%/*}"
            printf '#!/bin/sh\nexit 0\n' >"$managed"
            chmod +x "$managed"
            mkdir -p "$HOME/.local/bin"
            ln -sfn "$managed" "$HOME/.local/bin/python"
            ln -sfn "$managed" "$HOME/.local/bin/python3"
            ;;
        find)
            test "$3" = cpython && test "$4" = --managed-python || return 83
            printf '%s\n' "$HOME/.local/share/uv/python/cpython-3.15-test/bin/python3.15"
            ;;
        *) return 84;;
    esac
}
"""
        + function(text, "setup_uv_python")
        + 'setup_uv_python\ntest "$(readlink -f "$HOME/.local/bin/python")" = "$(readlink -f "$HOME/.local/bin/python3")"\n'
    )
    result = subprocess.run(["bash", "-c", uv_mock], check=False, env=env, cwd=home, capture_output=True)
    assert result.returncode == 0, result
    (uv_config / ".python-version").unlink()
    result = subprocess.run(["bash", "-c", uv_mock], check=False, env=env, cwd=home, capture_output=True)
    assert result.returncode != 0, result
    (uv_config / ".python-version").write_text("cpython\n")

    tools_mock = (
        functions
        + 'uv() { test "$1" = tool && test "$2" = install && test "$#" = 3 || return 81; printf "%s\\n" "$3"; }\n'
        + function(text, "setup_uv_tools")
        + "setup_uv_tools\n"
    )
    result = subprocess.run(["bash", "-c", tools_mock], env=env, cwd=home,
                            check=True, capture_output=True, text=True)
    assert result.stdout.splitlines() == [
        "chardet", "diff-cover", "hf", "nvitop", "ruff", "sqlfluff",
        "tau-ai==0.4.4", "yamllint", "yt-dlp",
    ], result

    print(
        f"{name}: non-interactive chezmoi init/apply, pager isolation, repeat, "
        "conflict overwrite, stdin isolation, local loader, no-TTY, downloader, mise and uv checks passed"
    )


def check_prerequisites(home):
    """Exercise package selection with a fake package database and no sudo."""
    home.mkdir()
    env = isolated_env(home)
    common = (
        'set -Eeuo pipefail\nstep() { :; }\ninfo() { :; }\n'
        'success() { :; }\nwarn() { :; }\n'
        'sudo() { printf "%s\\n" "$*" >>"$HOME/apt-log"; }\n'
    )
    ubuntu = (BOOTSTRAP / "ubuntu-wsl.sh").read_text()
    ubuntu_mock = (
        common
        + """dpkg-query() {
    test "$#" = 3 && test "$1" = -W &&
        test "$2" = '-f=${db:Status-Eflag} ${db:Status-Status}' || return 90
    printf '%s\\n' "$3" >>"$HOME/queried"
    case "$3" in
        dnsutils|pkg-config) return 1 ;;
        libreadline-dev)
            if [[ "${MISSING:-0}" == 1 ]]; then return 1; fi ;;
        libncurses-dev)
            if [[ "${MISSING:-0}" == 1 ]]; then printf 'ok unpacked'; return; fi ;;
        pkgconf)
            if [[ "${MISSING:-0}" == 1 ]]; then printf 'reinstreq installed'; return; fi ;;
    esac
    printf 'ok installed'
}
"""
        + function(ubuntu, "install_prerequisites")
        + 'install_prerequisites\n'
    )
    subprocess.run(["bash", "-c", ubuntu_mock], env=env, cwd=home, check=True)
    queried = (home / "queried").read_text().splitlines()
    assert {
        "bind9-dnsutils", "libreadline-dev", "libncurses-dev", "pkgconf",
        "iproute2", "openssh-client", "psmisc", "libnspr4", "libnss3",
        "libatk1.0-0t64", "libatk-bridge2.0-0t64", "libdbus-1-3",
        "libxcomposite1", "libxdamage1", "libxfixes3", "libxrandr2",
        "libgbm1", "libxkbcommon0", "libasound2t64", "libatspi2.0-0t64",
    } <= set(queried), queried
    assert not {"dnsutils", "pkg-config"} & set(queried), queried
    assert not (home / "apt-log").exists(), "installed packages must not trigger apt"
    subprocess.run(["bash", "-c", ubuntu_mock], env={**env, "MISSING": "1"},
                   cwd=home, check=True)
    assert (home / "apt-log").read_text().splitlines() == [
        "-n apt-get update -qq -o APT::Update::Error-Mode=any",
        "-n apt-get install -y -qq libreadline-dev libncurses-dev pkgconf",
    ]

    arch = (BOOTSTRAP / "arch.sh").read_text()
    (home / "apt-log").unlink()
    (home / "queried").unlink()
    arch_mock = (
        common
        + """pacman() {
    test "$1" = -Qi || return 90
    printf '%s\\n' "$2" >>"$HOME/queried"
    [[ "$2" != ncurses || "${MISSING:-0}" != 1 ]]
}
yay() { :; }
"""
        + function(arch, "install_prerequisites")
        + 'install_prerequisites\n'
    )
    subprocess.run(["bash", "-c", arch_mock], env=env, cwd=home, check=True)
    assert {
        "readline", "ncurses", "pkgconf", "bind", "openssh", "iproute2",
        "at-spi2-core", "libxcomposite", "libxdamage", "libxrandr", "libxkbcommon",
    } <= set((home / "queried").read_text().splitlines())
    assert (home / "apt-log").read_text().splitlines() == ["-n pacman -Syu --noconfirm"]
    (home / "apt-log").unlink()
    subprocess.run(["bash", "-c", arch_mock], env={**env, "MISSING": "1"},
                   cwd=home, check=True)
    assert (home / "apt-log").read_text().splitlines() == [
        "-n pacman -Syu --noconfirm", "-n pacman -S --needed --noconfirm ncurses"
    ]
    print("Ubuntu/Arch prerequisite package selection and repeat-install checks passed")


def check_homebrew_policy(home):
    """Verify Homebrew only updates when packages are missing and stays non-interactive."""
    home.mkdir()
    env = isolated_env(home)
    text = (BOOTSTRAP / "ubuntu-wsl.sh").read_text()
    script = (
        'set -Eeuo pipefail\nstep() { :; }\ninfo() { :; }\n'
        'success() { :; }\nwarn() { :; }\nerror() { printf "%s\\n" "$*" >&2; }\n'
        + """brew() {
    case "$1" in
        update)
            test "$HOMEBREW_NO_ASK" = 1 || return 81
            test "$HOMEBREW_NO_AUTO_UPDATE" = 1 || return 84
            test "$HOMEBREW_DOWNLOAD_CONCURRENCY" = 8 || return 82
            count=0; test ! -f "$HOME/update-count" || read -r count <"$HOME/update-count"
            count=$((count + 1)); printf '%s\n' "$count" >"$HOME/update-count"
            if [[ "${FAIL_UPDATES:-0}" == 1 && $count -lt 3 ]]; then return 86; fi
            ;;
        list)
            if [[ "$2" == chezmoi && "${MISSING:-0}" == 1 && ! -f "$HOME/installed" ]]; then
                return 1
            fi
            ;;
        install)
            touch "$HOME/installed"
            ;;
        --prefix) printf '/tmp/llvm\n' ;;
        *) return 83 ;;
    esac
}
"""
        + function(text, "install_packages")
        + 'install_packages\n'
    )

    # Fully installed systems must not pay the network cost of brew update.
    result = subprocess.run(["bash", "-c", script], check=False, env=env, cwd=home, capture_output=True)
    assert result.returncode == 0, result
    assert not (home / "update-count").exists(), result
    assert not (home / "installed").exists(), result

    # Missing packages trigger update, retry transient update failures, then install.
    result = subprocess.run(
        ["bash", "-c", script],
        check=False, env={**env, "MISSING": "1", "FAIL_UPDATES": "1"},
        cwd=home,
        capture_output=True,
    )
    assert result.returncode == 0, result
    assert (home / "update-count").read_text().strip() == "3"
    assert (home / "installed").exists()

    (home / "update-count").unlink()
    (home / "installed").unlink()
    result = subprocess.run(
        ["bash", "-c", script],
        check=False, env={**env, "MISSING": "1", "HOMEBREW_DOWNLOAD_CONCURRENCY": "3"},
        cwd=home,
        capture_output=True,
    )
    # A caller override must be preserved; the mock intentionally requires the default 8.
    assert result.returncode == 82, result
    print("Ubuntu Homebrew skip-update, retry and non-interactive policy checks passed")


def check_shell_switch(home):
    """Verify shell switching is automatic, sudo-n only, and idempotent."""
    home.mkdir()
    for installer in INSTALLERS:
        text = COMMON + "\n" + (BOOTSTRAP / installer).read_text()
        state = home / f"{installer}.shell"
        state.write_text("/bin/bash\n")
        marker = home / f"{installer}.sudo-called"
        script = (
            'set -Eeuo pipefail\n'
            'step() { :; }\ninfo() { :; }\nsuccess() { :; }\n'
            'error() { printf "%s\\n" "$*" >&2; }\n'
            'id() { test "$1" = -un && printf "tester\\n"; }\n'
            'getent() { test "$1" = passwd && test "$2" = tester; '
            'printf "tester:x:1001:1001::/home/tester:%s\\n" "$(cat "$SHELL_STATE")"; }\n'
            'readlink() { test "$1" = -f && printf "%s\\n" "$2"; }\n'
            'grep() { return 0; }\n'
            'sudo() {\n'
            '  test "$1" = -n; shift\n'
            '  test "$1" = chsh && test "$2" = -s && test "$3" = /usr/bin/zsh && test "$4" = tester\n'
            '  printf "/usr/bin/zsh\\n" >"$SHELL_STATE"\n'
            '  touch "$SUDO_MARKER"\n'
            '}\n'
            + function(text, "set_default_shell")
            + 'set_default_shell\n'
        )
        env = {
            **isolated_env(home),
            "SHELL_STATE": str(state),
            "SUDO_MARKER": str(marker),
        }
        result = subprocess.run(["bash", "-c", script], check=False, env=env, cwd=home, capture_output=True)
        assert result.returncode == 0 and state.read_text().strip() == "/usr/bin/zsh", result
        assert marker.exists(), f"{installer}: sudo chsh was not called"
        marker.unlink()

        result = subprocess.run(["bash", "-c", script], check=False, env=env, cwd=home, capture_output=True)
        assert result.returncode == 0 and not marker.exists(), result
    print("Ubuntu/Arch automatic default-shell switching and idempotence checks passed")


def check_mermaid_policy(home):
    """Verify sandbox diagnosis and explicit test-only Puppeteer config handling."""
    home.mkdir()
    bin_dir = home / "bin"
    bin_dir.mkdir()
    mmdc = bin_dir / "mmdc"
    mmdc.write_text(
        "#!/usr/bin/env bash\n"
        "set -eu\n"
        "if [[ ${MMDC_SANDBOX_FAIL:-0} == 1 ]]; then\n"
        "  echo 'FATAL: No usable sandbox!' >&2\n"
        "  exit 1\n"
        "fi\n"
        "printf '%s\\n' \"$@\" >\"$HOME/mmdc-args\"\n"
        "out=\n"
        "while (( $# )); do\n"
        "  if [[ \"$1\" == -o ]]; then shift; out=$1; fi\n"
        "  shift\n"
        "done\n"
        "printf '<svg/>\\n' >\"$out\"\n"
    )
    mmdc.chmod(0o755)

    text = COMMON + "\n" + (BOOTSTRAP / "ubuntu-wsl.sh").read_text()
    functions = (
        'set -Eeuo pipefail\nMERMAID_VERIFY_ERROR=""\n'
        + function(text, "verify_mermaid_cli")
        + function(text, "mermaid_sandbox_unavailable")
        + function(text, "mermaid_browser_missing")
        + function(text, "install_mermaid_browser")
        + function(text, "report_mermaid_error")
    )
    env = isolated_env(home)
    env["PATH"] = f"{bin_dir}:{env['PATH']}"

    result = subprocess.run(
        ["bash", "-c", functions + 'if verify_mermaid_cli; then exit 91; fi\nmermaid_sandbox_unavailable\n'],
        check=False, env={**env, "MMDC_SANDBOX_FAIL": "1"},
        cwd=home,
        capture_output=True,
    )
    assert result.returncode == 0, result

    result = subprocess.run(
        ["bash", "-c", functions + 'MERMAID_VERIFY_ERROR="Error: Could not find chrome-headless-shell (ver. 1)"\nmermaid_browser_missing\n'],
        check=False, env=env,
        cwd=home,
        capture_output=True,
    )
    assert result.returncode == 0, result

    mermaid_root = home / "mermaid-root"
    package_modules = mermaid_root / "node_modules/.mise/mermaid-with-peers/node_modules"
    package = package_modules / "@mermaid-js/mermaid-cli"
    package.mkdir(parents=True)
    link = mermaid_root / "node_modules/@mermaid-js/mermaid-cli"
    link.parent.mkdir(parents=True)
    link.symlink_to(package, target_is_directory=True)
    puppeteer = package_modules / ".bin/puppeteer"
    puppeteer.parent.mkdir(parents=True)
    puppeteer.write_text(
        "#!/usr/bin/env bash\n"
        "set -eu\n"
        "printf '%s\\n' \"$@\" >\"$HOME/puppeteer-args\"\n"
    )
    puppeteer.chmod(0o755)
    browser_install = (
        functions
        + 'info() { :; }\nerror() { printf "%s\\n" "$*" >&2; }\n'
        + 'mise() { test "$1" = where; test "$2" = "npm:@mermaid-js/mermaid-cli"; '
          'printf "%s\\n" "$MERMAID_ROOT"; }\n'
        + 'install_mermaid_browser\n'
    )
    result = subprocess.run(
        ["bash", "-c", browser_install],
        check=False, env={**env, "MERMAID_ROOT": str(mermaid_root)},
        cwd=home,
        capture_output=True,
    )
    assert result.returncode == 0, result
    assert (home / "puppeteer-args").read_text().splitlines() == [
        "browsers", "install", "chrome-headless-shell"
    ]

    config = home / "puppeteer.json"
    config.write_text('{"args":["--no-sandbox"]}\n')
    result = subprocess.run(
        ["bash", "-c", functions + 'verify_mermaid_cli\n'],
        check=False, env={**env, "DOTFILES_MMDC_PUPPETEER_CONFIG": str(config)},
        cwd=home,
        capture_output=True,
    )
    assert result.returncode == 0, result
    args = (home / "mmdc-args").read_text().splitlines()
    assert args[:2] == ["-p", str(config)], args
    print("Mermaid sandbox diagnosis and explicit Puppeteer test-config checks passed")


def check_identity_and_source_policy(home):
    """Verify Git identity is user-owned and local forks become the chezmoi source."""
    home.mkdir()
    for installer in INSTALLERS:
        text = COMMON + "\n" + (BOOTSTRAP / installer).read_text()
        identity = function(text, "resolve_git_identity")
        assert "git -C" not in identity and "git log" not in identity, installer

        common = (
            'set -Eeuo pipefail\n'
            'info() { :; }\nwarn() { printf "%s\\n" "$*" >&2; }\n'
            + identity
            + 'resolve_git_identity\n'
            + 'printf "%s|%s\\n" "$DOTFILES_RESOLVED_GIT_NAME" "$DOTFILES_RESOLVED_GIT_EMAIL"\n'
        )
        env = isolated_env(home)

        result = subprocess.run(
            ["bash", "-c", common],
            check=False, env={**env, "DOTFILES_GIT_NAME": "Env User", "DOTFILES_GIT_EMAIL": "env@example.invalid"},
            cwd=home,
            capture_output=True,
            text=True,
        )
        assert result.returncode == 0 and result.stdout.strip() == "Env User|env@example.invalid", result

        git_config = home / f"{installer}.gitconfig"
        subprocess.run(["git", "config", "--file", str(git_config), "user.name", "Global User"], check=True)
        subprocess.run(
            ["git", "config", "--file", str(git_config), "user.email", "global@example.invalid"],
            check=True,
        )
        result = subprocess.run(
            ["bash", "-c", common],
            check=False, env={**env, "GIT_CONFIG_GLOBAL": str(git_config)},
            cwd=home,
            capture_output=True,
            text=True,
        )
        assert result.returncode == 0 and result.stdout.strip() == "Global User|global@example.invalid", result

        result = subprocess.run(
            ["bash", "-c", common],
            check=False, env={**env, "DOTFILES_GIT_NAME": "Only Name"},
            cwd=home,
            capture_output=True,
            text=True,
        )
        assert result.returncode == 0 and result.stdout.strip() == "|", result
        assert "跳过 user.name/user.email 配置" in result.stderr, result

        repo = home / f"{installer}.fork"
        repo.mkdir()
        subprocess.run(["git", "init", "-q", str(repo)], env=env, check=True)
        (repo / ".chezmoi.toml.tmpl").write_text("sourceDir = {{ .chezmoi.sourceDir | quote }}\n")
        probe = repo / "source-probe.sh"
        probe.write_text(
            'set -Eeuo pipefail\n'
            + 'error() { printf "%s\\n" "$*" >&2; }\n'
            + function(text, "resolve_dotfiles_source")
            + 'resolve_dotfiles_source\n'
            + 'printf "%s\\n" "$DOTFILES_RESOLVED_SOURCE"\n'
        )
        result = subprocess.run(
            ["bash", str(probe)],
            check=False, env=env,
            cwd=home,
            capture_output=True,
            text=True,
        )
        expected = str(repo.resolve())
        assert result.returncode == 0 and result.stdout.strip() == expected, result

        outside = home / f"{installer}.outside.sh"
        outside.write_text(probe.read_text())
        result = subprocess.run(["bash", str(outside)], check=False, env=env,
                                cwd=home, capture_output=True)
        assert result.returncode != 0, result

    print("Git identity ownership and local checkout checks passed")


def check_desktop_local(home):
    home.mkdir()
    text = (BOOTSTRAP / "arch-desktop.sh").read_text()
    start = text.index("# local.lua 只保存")
    end = text.index("# 音频", start)
    local = home / "local.lua"
    original = "-- Hyprland 机器本地配置 (自动生成)\n-- my custom settings\n"
    local.write_text(original)
    script = (
        'set -eu\ninfo() { :; }\nLOCAL_CONF="$1"\n'
        + text[start:end]
        + 'test -z "${GENERATED_DIR:-}"\n'
    )
    result = subprocess.run(["bash", "-c", script, "_", str(local)], check=False, cwd=home, capture_output=True)
    assert result.returncode == 0 and local.read_text() == original, result
    print("arch-desktop.sh: existing local.lua is preserved")


with tempfile.TemporaryDirectory(prefix="dotfiles-bootstrap-") as temp:
    for installer in INSTALLERS:
        check_installer(installer, Path(temp) / installer)
    check_desktop_local(Path(temp) / "desktop")
    check_prerequisites(Path(temp) / "prerequisites")
    check_homebrew_policy(Path(temp) / "homebrew-policy")
    check_shell_switch(Path(temp) / "shell-switch")
    check_mermaid_policy(Path(temp) / "mermaid-policy")
    check_identity_and_source_policy(Path(temp) / "identity-source")
