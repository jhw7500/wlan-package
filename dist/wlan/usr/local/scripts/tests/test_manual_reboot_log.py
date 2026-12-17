"""Exercise the login profile with a PATH containing only test commands (#586)."""

import re
import shutil
import subprocess
from pathlib import Path

import pytest

PROFILE = Path(__file__).resolve().parents[4] / "etc/profile.d/00-cantops.sh"


def invoke(tmp_path, args, *, shell="/bin/bash", interactive=True, ssh=False,
           terminal="/dev/ttymxc0", user="operator", logger="exit 0"):
    trace = tmp_path / "trace"

    def stub(name, script):
        path = tmp_path / name
        path.write_text("#!/bin/sh\n" + script + "\n")
        path.chmod(0o755)

    # Never inherit a host PATH or a login shell's startup files.
    (tmp_path / "timeout").symlink_to(shutil.which("timeout"))
    for name in ("systemctl", "reboot"):
        stub(name, r"""printf 'exec <%s>\n' "${0##*/}" "$@" >> "$TRACE"
exit 23""")
    stub("id", 'printf "%s\\n" "$TEST_USER"')
    stub("tty", 'printf "%s\\n" "$TEST_TTY"')
    stub("logger", 'printf "log %s\\n" "$*" >> "$TRACE"\n' + logger)
    env = {"PATH": str(tmp_path), "TRACE": str(trace), "TEST_TTY": terminal,
           "TEST_USER": user, "HOME": str(tmp_path)}
    if ssh:
        env["SSH_CONNECTION"] = "192.0.2.1 1234 192.0.2.2 22"
    result = subprocess.run(
        [shell, *(["-i"] if interactive else []), "-c",
         'test "$(command -v "$1")" = "$PATH/$1" || exit 99; . "$0"; "$@"',
         str(PROFILE), *args],
        env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=6,
    )
    assert result.returncode == 23, result.stderr
    lines = trace.read_text().splitlines()
    assert lines[-len(args):] == [f"exec <{arg}>" for arg in args]
    return lines[:-len(args)]


@pytest.mark.parametrize("shell", ["/bin/bash", "/bin/sh"])
@pytest.mark.parametrize("args,ssh,session", [
    (["reboot"], True, "ssh"),
    (["systemctl", "reboot"], False, "console"),
])
def test_record_before_command(tmp_path, shell, args, ssh, session):
    (line,) = invoke(tmp_path, args, shell=shell, ssh=ssh)
    assert "local0.notice" in line
    assert "event=reboot_request source=manual" in line
    command = " ".join(args)
    assert f'command="{command}"' in line
    assert f"user=operator session={session}" in line
    assert re.search(r"uptime_s=\d+\b", line)
    assert "reason=unspecified" in line
    assert "192.0.2." not in line


@pytest.mark.parametrize("args", [
    ["reboot", "--help"], ["reboot", "-w"], ["systemctl", "status", "a b", ""],
    ["systemctl", "--dry-run", "reboot"], ["systemctl", "reboot", "--help"],
])
def test_other_forms_pass_through(tmp_path, args):
    assert not invoke(tmp_path, args)


@pytest.mark.parametrize("args", [["reboot"], ["systemctl", "reboot"]])
def test_noninteractive_is_not_manual(tmp_path, args):
    assert not invoke(tmp_path, args, interactive=False)


@pytest.mark.parametrize("logger", ["exit 1", "exec /bin/sleep 10"])
def test_logger_failure_does_not_block_or_replace_command_status(tmp_path, logger):
    (line,) = invoke(tmp_path, ["reboot"], logger=logger, terminal="/dev/pts/2",
                   user="root\nforged")
    assert "user=unknown session=unknown" in line
