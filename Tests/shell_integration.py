"""Interactive smoke tests using isolated shells and a pseudo-terminal."""
import os
from pathlib import Path
import pty
import re
import select
import shlex
import shutil
import signal
import tempfile
import termios
import time
from urllib.parse import quote, unquote

scripts = Path(__file__).resolve().parents[1] / "Scripts" / "ShellIntegration"


def check(shell, options, setup, login=False, debugger=False):
    executable = shutil.which(shell)
    if not executable:
        print("SKIP", shell)
        return
    with tempfile.TemporaryDirectory() as home:
        home = os.path.realpath(home)
        folder = Path(home).resolve() / "حرف #%"
        folder.mkdir()
        env = {
            "HOME": home, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color",
            "LANG": "en_US.UTF-8", "ZDOTDIR": home,
        }
        if login:
            if shell == "bash":
                profile = "shopt -q login_shell && PS1='TEST>'\n"
                if debugger:
                    profile += "trap ':' DEBUG\n"
                Path(home, ".bash_profile").write_text(profile)
                env["HARF_BASH_START"] = str(scripts / "start.bash")
                env["PROMPT_COMMAND"] = 'printf hook%d $?\n__harf_debug=$(trap -p DEBUG); builtin source "$HARF_BASH_START"'
            elif shell == "zsh":
                dot = Path(home, "custom dotfiles")
                dot.mkdir()
                env.update(ZDOTDIR=str(scripts / "zsh"), HARF_ORIGINAL_ZDOTDIR=str(dot))
                for name in [".zshenv", ".zprofile", ".zshrc", ".zlogin"]:
                    (dot / name).write_text(f"echo {name} >> $HOME/order\nPS1='TEST>'\n")
            else:
                config = Path(home, ".config/fish")
                config.mkdir(parents=True)
                (config / "config.fish").write_text(setup + "\n")
                options = ["--init-command", "source " + shlex.quote(str(scripts / "harf.fish"))]

        pid, fd = pty.fork()
        if not pid:
            termios.tcsetwinsize(0, (30, 120))
            os.chdir(home)
            os.execve(executable, ["-" + shell if login else executable, *options, "-i"], env)

        def run(command, pattern=rb"TEST>\x1b\]133;B(?:\x07|\x1b\\)"):
            if command:
                os.write(fd, command.encode() + b"\n")
            data = b""
            deadline = time.monotonic() + 4
            # Ignore the startup prompt and echoed input. Accept BEL and ST terminators.
            while not re.search(pattern, data):
                if not select.select([fd], [], [], max(0, deadline - time.monotonic()))[0]:
                    raise AssertionError(data[-1500:])
                chunk = os.read(fd, 8192)
                assert chunk and time.monotonic() < deadline, data[-1500:]
                data += chunk
                if b"\x1b[0c" in chunk:
                    os.write(fd, b"\x1b[?1;2c")
            return data

        try:
            if debugger:
                run("", rb"TEST>")
                output = run("trap -p DEBUG; echo loaded=${__harf_loaded-no}", rb"loaded=no")
                assert b"trap -- ':' DEBUG" in output and b"\x1b]133;" not in output, output
                print("PASS bash existing debugger")
                return
            source = "source " + shlex.quote(str(scripts / ("harf." + shell)))
            run("" if login else setup + "; " + source + "; " + source)
            if login and shell == "zsh":
                assert Path(home, "order").read_text().splitlines() == [
                    ".zshenv", ".zprofile", ".zshrc", ".zlogin"
                ]
            for command, status in [("true", 0), ("false", 1), ("echo 'حرف; 100%'", 0), ("cd 'حرف #%'", 0)]:
                output = run(command)
                marks = re.findall(rb"\x1b\]133;([^\x07\x1b]*)(?:\x07|\x1b\\)", output)
                prefix = b"C;cmdline_url="
                assert marks[0].startswith(prefix) and unquote(marks[0][len(prefix):].decode()) == command, marks
                marks = [m if m.startswith(b"D;") else m.split(b";")[0] for m in marks]
                assert marks == [b"C", b"D;%d" % status, b"A", b"B"], output
                if shell == "bash":
                    assert b"hook%d" % status in output, output
                if command.startswith("cd"):
                    assert b"\x1b]7;file://" + quote(str(folder)).encode() + b"\x07" in output, output
            if shell == "bash":
                run("HISTCONTROL=ignorespace")
                ignored = run(" true")
                assert b"cmdline_url" not in ignored, ignored
            print("PASS", shell, "login" if login else "manual", *options)
        finally:
            os.kill(pid, signal.SIGKILL)
            os.close(fd)
            os.waitpid(pid, 0)


check("bash", ["--noprofile", "--norc"], "PS1='TEST>'; PROMPT_COMMAND='printf hook%d $?'")
check("zsh", ["-f"], "PS1='TEST>'")
check("fish", ["-N"], "function fish_prompt; printf 'TEST>'; end")
check("fish", ["-N", "--features=no-mark-prompt"], "function fish_prompt; printf 'TEST>'; end")
check("zsh", [], "", login=True)
check("bash", [], "", login=True)
check("fish", [], "function fish_prompt; printf 'TEST>'; end", login=True)
check("bash", [], "", login=True, debugger=True)
