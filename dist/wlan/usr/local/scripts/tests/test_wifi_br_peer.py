"""wifi.sh `br peer [초]` (#600): 헬퍼 위임·종료 코드 전달·인자 검사·변경 가드 면제.

헬퍼는 WIFI_PEER_SCRIPT_DIR 의 스텁 wired_peer_mac.py 로 바꾼다. 스텁은 받은 인자를 기록하고
STUB_RC 로 끝난다. 변경 가드 면제는 mlan0 change lock 을 다른 프로세스가 배타로 쥔 상태에서
본다 — 같은 상태에서 가드가 걸리는 `br route set` 이 6 으로 끝나는 것을 양성 대조로 둔다.
"""

import json
import os
import subprocess
import time
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WIFI_SH = SCRIPTS / "wifi.sh"

STUB_HELPER = """\
import json, os, sys
with open(os.environ["STUB_ARGS_FILE"], "a", encoding="utf-8") as f:
    f.write(json.dumps(sys.argv[1:]) + "\\n")
rc = int(os.environ.get("STUB_RC", "0"))
if rc == 0:
    print("00:11:22:33:44:55")
sys.exit(rc)
"""


@pytest.fixture
def env(tmp_path):
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name in ("systemctl", "networkctl", "sync", "logger"):
        stub = bin_dir / name
        stub.write_text("#!/bin/bash\nexit 0\n")
        stub.chmod(0o755)
    helper_dir = tmp_path / "helper"
    helper_dir.mkdir()
    (helper_dir / "wired_peer_mac.py").write_text(STUB_HELPER)
    conf = tmp_path / "conf.json"
    conf.write_text(json.dumps({"wbridge": {"peer_route": {"enabled": False}}}))
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    environ = dict(os.environ)
    environ.update(
        PATH=f"{bin_dir}:{environ.get('PATH', '/usr/bin:/bin')}",
        WIFI_INIT_CONF_JSON=str(conf),
        WIFI_RUN_DIR=str(run_dir),
        WIFI_PEER_SCRIPT_DIR=str(helper_dir),
        STUB_ARGS_FILE=str(tmp_path / "args.log"),
        STUB_RC="0",
    )
    return environ


def run(environ, *args):
    return subprocess.run(["bash", str(WIFI_SH), *args], env=environ,
                          capture_output=True, text=True, timeout=60)


def helper_calls(environ):
    path = Path(environ["STUB_ARGS_FILE"])
    if not path.exists():
        return []
    return [json.loads(line) for line in path.read_text().splitlines()]


def test_br_peer_runs_helper_and_passes_stdout(env):
    proc = run(env, "0", "br", "peer")
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.splitlines() == ["00:11:22:33:44:55"]
    assert helper_calls(env) == [[]]


def test_br_peer_passes_seconds_argument(env):
    proc = run(env, "1", "br", "peer", "5")
    assert proc.returncode == 0, proc.stderr
    assert helper_calls(env) == [["5"]]


@pytest.mark.parametrize("rc", [1, 2, 3, 4])
def test_br_peer_returns_helper_exit_code(env, rc):
    env["STUB_RC"] = str(rc)
    proc = run(env, "0", "br", "peer")
    assert proc.returncode == rc
    assert proc.stdout == ""


@pytest.mark.parametrize("extra", [["3", "extra"], ["3", "", "extra"], ["", "x"]])
def test_br_peer_rejects_extra_argument_without_running_helper(env, extra):
    proc = run(env, "0", "br", "peer", *extra)
    assert proc.returncode == 2
    assert proc.stdout == ""
    assert "Usage" in proc.stderr
    assert helper_calls(env) == []


def test_br_peer_passes_empty_argument_verbatim(env):
    # 빈 문자열을 기본값으로 바꾸지 않고 헬퍼에 넘긴다(헬퍼가 2 로 거부한다).
    proc = run(env, "0", "br", "peer", "")
    assert proc.returncode == 0, proc.stderr
    assert helper_calls(env) == [[""]]


def test_br_peer_missing_helper_returns_4(env, tmp_path):
    empty = tmp_path / "nohelper"
    empty.mkdir()
    env["WIFI_PEER_SCRIPT_DIR"] = str(empty)
    proc = run(env, "0", "br", "peer")
    assert proc.returncode == 4
    assert proc.stdout == ""


def test_usage_lists_br_peer(env):
    proc = run(env, "0", "br", "no-such-subcommand")
    assert "br peer [1..10]" in proc.stdout


def _hold_change_lock(lock_path):
    holder = subprocess.Popen(["flock", "-x", str(lock_path), "sleep", "20"])
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        probe = subprocess.run(["flock", "-n", "-s", str(lock_path), "true"])
        if probe.returncode != 0:
            return holder
        time.sleep(0.05)
    holder.kill()
    pytest.fail("change lock was not taken by the holder")


def test_br_peer_is_exempt_from_change_guard(env):
    lock = Path(env["WIFI_RUN_DIR"]) / "mlan0.change.lock"
    holder = _hold_change_lock(lock)
    try:
        # 양성 대조: 가드가 걸리는 명령은 같은 상태에서 busy(6)로 끝난다.
        control = run(env, "0", "br", "route", "set", "192.0.2.10")
        peer = run(env, "0", "br", "peer")
    finally:
        holder.kill()
        holder.wait()
    assert control.returncode == 6, (control.returncode, control.stderr)
    assert peer.returncode == 0, (peer.returncode, peer.stderr)
    assert helper_calls(env) == [[]]
