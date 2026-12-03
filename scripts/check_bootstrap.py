#!/usr/bin/env python3
"""Exercise bootstrap interaction without installing packages or touching real HOME."""

import errno
import os
from pathlib import Path
import pty
import select
import signal
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
INSTALLERS = ("install_arch.sh", "install_ubuntu_wsl.sh")


def run_pty(args, env, responses=()):
    """Answer only expected prompts; a pager or unexpected prompt must time out."""
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(env["HOME"])
        os.execvpe(args[0], args, env)

    output = bytearray()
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
            if pending and pending[0].encode() in output:
                os.write(fd, pending[1].encode() + b"\r")
                pending = next(answers, None)
        else:
            raise AssertionError(f"Unexpected terminal wait: {output.decode(errors='replace')}")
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
    text = (ROOT / name).read_text()
    home.mkdir()
    env = isolated_env(home)
    source = home / "workspace/personal/dotfiles"
    source.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(source)], env=env, check=True)
    marker = home / "pager-called"
    (source / ".chezmoi.toml.tmpl").write_text(
        'sourceDir = {{ .chezmoi.sourceDir | quote }}\n'
        f'[diff]\npager = "touch {marker}; cat"\n'
        '[data]\nname = {{ promptStringOnce . "name" "Git name" | quote }}\n'
    )
    managed = source / "dot_probe"
    managed.write_text("initial\n")
    dest = home / ".probe"
    script = home / "apply.sh"
    script.write_text(
        'set -Eeuo pipefail\nYELLOW= BOLD= NC=\n'
        'step() { :; }\ninfo() { printf "%s\\n" "$*"; }\n'
        'warn() { printf "%s\\n" "$*" >&2; }\nerror() { warn "$@"; }\n'
        'success() { info "$@"; }\n'
        + function(text, "apply_dotfiles")
        + 'apply_dotfiles </dev/tty\n'
    )
    args = ["bash", str(script)]

    rc, out = run_pty(args, env, [("Git name", "Test User"), ("是否继续?", "n")])
    assert rc != 0 and not dest.exists() and not marker.exists(), out

    rc, out = run_pty(args, env, [("是否继续?", "y")])
    assert rc == 0 and dest.read_text() == "initial\n" and not marker.exists(), out

    rc, out = run_pty(args, env)
    assert rc == 0 and "没有检测到差异" in out and not marker.exists(), out

    # The pager remains enabled for normal interactive/manual commands.
    managed.write_text("manual diff\n")
    subprocess.run(["chezmoi", "diff"], env=env, cwd=home, check=True, capture_output=True)
    assert marker.exists(), "test pager was never configured"
    marker.unlink()

    # Local edits must not be silently overwritten. Skipping a conflict must
    # stop the bootstrap instead of reporting success and running later steps.
    dest.write_text("local edit\n")
    managed.write_text("updated\n")
    rc, out = run_pty(args, env, [("是否继续?", "y"), ("overwrite", "s")])
    assert rc != 0 and "未完全应用" in out and dest.read_text() == "local edit\n", out
    assert not marker.exists(), out

    rc, out = run_pty(args, env, [("是否继续?", "y"), ("overwrite", "o")])
    assert rc == 0 and dest.read_text() == "updated\n" and not marker.exists(), out

    # Use the actual entrypoint guard with a harmless main; the piped script
    # must not supply stdin to child commands.
    entry = text[text.index("# raw URL 管道执行时，子命令"):]
    pipe_script = home / "pipe.sh"
    pipe_script.write_text(
        'set -eu\nerror() { printf "%s\\n" "$*" >&2; }\n'
        'main() { printf "TTY-PROBE? "; read -r answer; test "$answer" = yes; }\n'
        + entry
    )
    rc, out = run_pty(
        ["bash", "-c", 'cat "$1" | bash', "_", str(pipe_script)],
        env,
        [("TTY-PROBE?", "yes")],
    )
    assert rc == 0, out
    no_tty = subprocess.run(
        ["bash", str(pipe_script)], env=env, stdin=subprocess.DEVNULL,
        capture_output=True, text=True, start_new_session=True, timeout=5,
    )
    assert no_tty.returncode != 0 and "TTY" in no_tty.stderr, no_tty
    # A failed downloader must never run partial script content or report success.
    functions = (
        'set -Eeuo pipefail\nstep() { :; }\ninfo() { :; }\n'
        'success() { :; }\nerror() { printf "%s\\n" "$*" >&2; }\n'
    )
    downloader = (
        functions
        + 'curl() { printf "touch %s\\n" "$HOME/partial-executed"; return 22; }\n'
        + 'install_zsh_plugins() { touch "$HOME/plugins-called"; }\n'
        + function(text, "install_oh_my_zsh")
        + 'install_oh_my_zsh\n'
    )
    result = subprocess.run(["bash", "-c", downloader], env=env, cwd=home, capture_output=True)
    assert result.returncode == 22, result
    assert not (home / "partial-executed").exists() and not (home / "plugins-called").exists()

    # Test both successful and failed one-shot environment loading, without
    # running real mise installation or modifying installed tools.
    mise_mock = (
        functions
        + """mise() {
    case "$1" in
        install|reshim) ;;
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
    result = subprocess.run(["bash", "-c", mise_mock], env=env, cwd=home, capture_output=True)
    assert result.returncode == 0, result
    result = subprocess.run(
        ["bash", "-c", mise_mock], env={**env, "MISE_ENV_FAIL": "1"}, cwd=home, capture_output=True
    )
    assert result.returncode == 23, result

    print(f"{name}: pager, init prompts, decline, repeat, conflicts, raw pipe, no-TTY, downloader and mise checks passed")


def check_prerequisites(home):
    """Exercise package selection with a fake package database and no sudo."""
    home.mkdir()
    env = isolated_env(home)
    common = (
        'set -Eeuo pipefail\nstep() { :; }\ninfo() { :; }\n'
        'success() { :; }\nwarn() { :; }\n'
        'sudo() { printf "%s\\n" "$*" >>"$HOME/apt-log"; }\n'
    )
    ubuntu = (ROOT / "install_ubuntu_wsl.sh").read_text()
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
    assert {"bind9-dnsutils", "libreadline-dev", "libncurses-dev", "pkgconf",
            "iproute2", "openssh-client"} <= set(queried), queried
    assert not {"dnsutils", "pkg-config"} & set(queried), queried
    assert not (home / "apt-log").exists(), "installed packages must not trigger apt"
    subprocess.run(["bash", "-c", ubuntu_mock], env={**env, "MISSING": "1"},
                   cwd=home, check=True)
    assert (home / "apt-log").read_text().splitlines() == [
        "apt-get update -qq",
        "apt-get install -y -qq libreadline-dev libncurses-dev pkgconf",
    ]

    arch = (ROOT / "install_arch.sh").read_text()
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
    assert {"readline", "ncurses", "pkgconf", "bind", "openssh", "iproute2"} <= set(
        (home / "queried").read_text().splitlines()
    )
    assert (home / "apt-log").read_text().splitlines() == ["pacman -Syu --noconfirm"]
    (home / "apt-log").unlink()
    subprocess.run(["bash", "-c", arch_mock], env={**env, "MISSING": "1"},
                   cwd=home, check=True)
    assert (home / "apt-log").read_text().splitlines() == [
        "pacman -Syu --noconfirm", "pacman -S --needed --noconfirm ncurses"
    ]
    print("Ubuntu/Arch prerequisite package selection and repeat-install checks passed")


def check_desktop_local(home):
    home.mkdir()
    text = (ROOT / "install_desktop_arch.sh").read_text()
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
    result = subprocess.run(["bash", "-c", script, "_", str(local)], cwd=home, capture_output=True)
    assert result.returncode == 0 and local.read_text() == original, result
    print("install_desktop_arch.sh: existing local.lua is preserved")


with tempfile.TemporaryDirectory(prefix="dotfiles-bootstrap-") as temp:
    for installer in INSTALLERS:
        check_installer(installer, Path(temp) / installer)
    check_desktop_local(Path(temp) / "desktop")
    check_prerequisites(Path(temp) / "prerequisites")
