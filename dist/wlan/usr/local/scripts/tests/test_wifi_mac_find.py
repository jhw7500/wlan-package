"""wifi.sh `mac find` (#611): eth0 에 직결된 유선 장치 MAC 찾기 — 듣기·ip·link 세 방식의 위임과 `br peer` 제거.

듣기(옵션 없음·초)는 wired_peer_mac.py, ip(0|ip)·link(1|link)는 wired_peer_find.py 에 넘긴다. 두 헬퍼는
WIFI_PEER_SCRIPT_DIR 의 스텁으로 바꾼다. 스텁은 받은 인자와 그때 eth0 change lock 이 잡혀 있었는지를 기록하고
STUB_RC 로 끝난다. link 는 eth0 change lock 을 배타로 잡고, 헬퍼가 링크를 내린 채 죽었으면 올린다
(sysfs 는 WIRED_PEER_MAC_NET_DIR 의 가짜, ip 는 PATH 스텁). eth0 가 아닌 iface 는 사용법 오류이고 변경 가드에
걸리지 않는다 — 같은 상태에서 가드가 걸리는 `br route set` 이 6 으로 끝나는 것을 양성 대조로 둔다.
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
import json, os, subprocess, sys
lock = os.path.join(os.environ["WIFI_RUN_DIR"], "eth0.change.lock")
held = os.path.exists(lock) and subprocess.run(["flock", "-n", "-s", lock, "true"]).returncode != 0
with open(os.environ["STUB_ARGS_FILE"], "a", encoding="utf-8") as f:
    f.write(json.dumps({"helper": os.path.basename(__file__), "args": sys.argv[1:], "eth0_lock_held": held}) + "\\n")
if os.environ.get("STUB_SET_FLAGS"):  # 헬퍼가 링크를 내린 채 죽은 상황을 흉내 낸다
    with open(os.path.join(os.environ["WIRED_PEER_MAC_NET_DIR"], "eth0", "flags"), "w") as f:
        f.write(os.environ["STUB_SET_FLAGS"] + "\\n")
rc = int(os.environ.get("STUB_RC", "0"))
if rc == 0:
    print("00:11:22:33:44:55")
sys.exit(rc)
"""

IP_STUB = """#!/bin/bash
printf '%s\\n' "$*" >> "$IP_CALLS_FILE"
exit 0
"""


@pytest.fixture
def env(tmp_path):
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name in ("systemctl", "networkctl", "sync", "logger"):
        stub = bin_dir / name
        stub.write_text("#!/bin/bash\nexit 0\n")
        stub.chmod(0o755)
    (bin_dir / "ip").write_text(IP_STUB)
    (bin_dir / "ip").chmod(0o755)
    helper_dir = tmp_path / "helper"
    helper_dir.mkdir()
    for name in ("wired_peer_mac.py", "wired_peer_find.py"):
        (helper_dir / name).write_text(STUB_HELPER)
    net = tmp_path / "net" / "eth0"
    net.mkdir(parents=True)
    (net / "flags").write_text("0x1003\n")  # IFF_UP 켜짐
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
        WIRED_PEER_MAC_NET_DIR=str(tmp_path / "net"),
        STUB_ARGS_FILE=str(tmp_path / "args.log"),
        IP_CALLS_FILE=str(tmp_path / "ip.log"),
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


def calls(environ):
    return [(c["helper"], c["args"]) for c in helper_calls(environ)]


def ip_calls(environ):
    path = Path(environ["IP_CALLS_FILE"])
    return path.read_text().splitlines() if path.exists() else []


# ---------------------------------------------------------------- 듣기

def test_find_without_option_listens_and_passes_stdout(env):
    proc = run(env, "2", "mac", "find")
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.splitlines() == ["00:11:22:33:44:55"]
    assert calls(env) == [("wired_peer_mac.py", [])]


def test_find_seconds_listens_for_that_long(env):
    proc = run(env, "eth0", "mac", "find", "5")
    assert proc.returncode == 0, proc.stderr
    assert calls(env) == [("wired_peer_mac.py", ["5"])]


@pytest.mark.parametrize("rc", [1, 2, 3, 4])
def test_find_returns_helper_exit_code(env, rc):
    env["STUB_RC"] = str(rc)
    proc = run(env, "2", "mac", "find")
    assert proc.returncode == rc
    assert proc.stdout == ""


def test_find_passes_empty_argument_verbatim(env):
    # 빈 문자열을 기본값으로 바꾸지 않고 헬퍼에 넘긴다(헬퍼가 2 로 거부한다).
    proc = run(env, "2", "mac", "find", "")
    assert proc.returncode == 0, proc.stderr
    assert calls(env) == [("wired_peer_mac.py", [""])]


def test_listen_does_not_take_the_eth0_lock(env):
    run(env, "2", "mac", "find")
    assert [c["eth0_lock_held"] for c in helper_calls(env)] == [False]


# ------------------------------------------------------------------ ip

@pytest.mark.parametrize("option", ["0", "ip"])
def test_find_ip_option_runs_ip_mode(env, option):
    proc = run(env, "2", "mac", "find", option)
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.splitlines() == ["00:11:22:33:44:55"]
    assert calls(env) == [("wired_peer_find.py", ["ip"])]


def test_find_ip_passes_target_address(env):
    proc = run(env, "2", "mac", "find", "ip", "192.0.2.10")
    assert proc.returncode == 0, proc.stderr
    assert calls(env) == [("wired_peer_find.py", ["ip", "192.0.2.10"])]
    assert [c["eth0_lock_held"] for c in helper_calls(env)] == [False]


@pytest.mark.parametrize("rc", [1, 2, 3, 4])
def test_find_ip_returns_helper_exit_code(env, rc):
    env["STUB_RC"] = str(rc)
    proc = run(env, "2", "mac", "find", "0", "192.0.2.10")
    assert proc.returncode == rc


# ---------------------------------------------------------------- link

@pytest.mark.parametrize("option", ["1", "link"])
def test_find_link_option_runs_link_mode_under_the_eth0_lock(env, option):
    proc = run(env, "2", "mac", "find", option)
    assert proc.returncode == 0, proc.stderr
    assert calls(env) == [("wired_peer_find.py", ["link"])]
    assert [c["eth0_lock_held"] for c in helper_calls(env)] == [True]
    assert ip_calls(env) == []  # 링크가 올라와 있으면 손대지 않는다


def test_find_link_passes_seconds(env):
    proc = run(env, "2", "mac", "find", "link", "5")
    assert proc.returncode == 0, proc.stderr
    assert calls(env) == [("wired_peer_find.py", ["link", "5"])]


def _hold_lock(lock_path):
    holder = subprocess.Popen(["flock", "-x", str(lock_path), "sleep", "20"])
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        probe = subprocess.run(["flock", "-n", "-s", str(lock_path), "true"])
        if probe.returncode != 0:
            return holder
        time.sleep(0.05)
    holder.kill()
    pytest.fail("lock was not taken by the holder")


def test_find_link_busy_eth0_lock_exits_4_without_running(env):
    holder = _hold_lock(Path(env["WIFI_RUN_DIR"]) / "eth0.change.lock")
    try:
        proc = run(env, "2", "mac", "find", "link")
    finally:
        holder.kill()
        holder.wait()
    assert proc.returncode == 4, (proc.returncode, proc.stderr)
    assert "busy" in proc.stderr
    assert calls(env) == []


def test_find_link_brings_eth0_up_if_the_helper_left_it_down(env):
    env["STUB_SET_FLAGS"] = "0x1002"  # 실행 중에 IFF_UP 이 꺼진다
    env["STUB_RC"] = "4"
    proc = run(env, "2", "mac", "find", "link")
    assert proc.returncode == 4
    assert ip_calls(env) == ["link set eth0 up"]
    assert "eth0" in proc.stderr and "reboot" in proc.stderr


def test_find_link_leaves_an_eth0_that_was_down_before_alone(env):
    # 운영자가 미리 내려 둔 eth0 는 올리지 않는다(헬퍼는 캐리어가 없어 3 으로 끝난다).
    (Path(env["WIRED_PEER_MAC_NET_DIR"]) / "eth0" / "flags").write_text("0x1002\n")
    env["STUB_RC"] = "3"
    proc = run(env, "2", "mac", "find", "link")
    assert proc.returncode == 3
    assert ip_calls(env) == []


# --------------------------------------------------------- 인자·iface

@pytest.mark.parametrize("extra", [["3", "x"], ["ip", "192.0.2.1", "x"], ["link", "5", "x"], ["0", "", "x"]])
def test_find_rejects_extra_argument_without_running_helper(env, extra):
    proc = run(env, "2", "mac", "find", *extra)
    assert proc.returncode == 2
    assert proc.stdout == ""
    assert "Usage" in proc.stderr
    assert calls(env) == []


@pytest.mark.parametrize("iface", ["0", "1", "mlan0"])
def test_find_on_a_wireless_iface_is_a_usage_error(env, iface):
    proc = run(env, iface, "mac", "find", "1")
    assert proc.returncode == 2
    assert "Usage" in proc.stderr and "eth0" in proc.stderr
    assert calls(env) == []


def test_find_on_a_wireless_iface_is_not_blocked_by_its_change_guard(env):
    holder = _hold_lock(Path(env["WIFI_RUN_DIR"]) / "mlan0.change.lock")
    try:
        # 양성 대조: 가드가 걸리는 명령은 같은 상태에서 busy(6)로 끝난다.
        control = run(env, "0", "br", "route", "set", "192.0.2.10")
        find = run(env, "0", "mac", "find")
    finally:
        holder.kill()
        holder.wait()
    assert control.returncode == 6, (control.returncode, control.stderr)
    assert find.returncode == 2, (find.returncode, find.stderr)


def test_find_missing_helper_returns_4(env, tmp_path):
    empty = tmp_path / "nohelper"
    empty.mkdir()
    env["WIFI_PEER_SCRIPT_DIR"] = str(empty)
    for option in ([], ["ip", "192.0.2.1"], ["link"]):
        proc = run(env, "2", "mac", "find", *option)
        assert proc.returncode == 4, (option, proc.stderr)
        assert proc.stdout == ""


# ------------------------------------------------------- br peer 제거

def test_br_peer_is_removed(env):
    proc = run(env, "0", "br", "peer")
    assert proc.returncode != 0
    assert calls(env) == []
    assert "br peer" not in proc.stdout


def test_usage_lists_mac_find_instead_of_br_peer(env):
    proc = run(env, "0", "br", "no-such-subcommand")
    assert "br peer" not in proc.stdout
    assert "mac find" in proc.stdout
