"""송신 멈춤 복구(#631): 링크 로거의 판정 파일을 보고 wifi_checker 가 재연결하는 조건과 상한."""

import fcntl
import json
import os
import signal
import subprocess
import sys
from pathlib import Path
from unittest.mock import MagicMock

import pytest


SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS.parent / "logger"))
AP = "02:00:00:00:00:01"
CONNECT = "wifi mlan0 connect origin=checker lock_wait=0"

# 가짜 sleep 이 시간을 흘린다: 부른 초만큼 uptime 을 올리고, renew 가 있으면 10초마다 새 근거를 쓴다.
SLEEP = """read -r up _ < "$T/uptime"
up=$((${up%%.*} + ${1%%.*}))
printf '%s.50 0.00\\n' "$up" > "$T/uptime"
if [ -e "$T/renew" ] && [ $((up % 10)) -eq 0 ]; then
    sed "s/^up=.*/up=$up/" "$T/renew" > "$T/run/mlan0.tx-stall"
fi
n=$(($(cat "$T/ticks") + 1))
echo "$n" > "$T/ticks"
[ ! -e "$T/at-$n" ] || . "$T/at-$n"
[ "$n" -lt "$TICKS" ] || kill -TERM "$PPID"
"""

WIFI = """echo "wifi $* origin=${WIFI_CONNECT_ORIGIN:-manual} lock_wait=${WIFI_SCAN_TRANSITION_LOCK_TIMEOUT:-15}" >> "$T/events"
cp "$T/run/mlan0.tx-stall-reconnects" "$T/history-during-connect" 2>/dev/null
[ ! -e "$T/uptime-after-connect" ] || cp "$T/uptime-after-connect" "$T/uptime"
[ ! -e "$T/cures" ] || rm -f "$T/renew" "$T/run/mlan0.tx-stall"
exit "$(cat "$T/connect-rc")"
"""


def state(up):
    return f"up={up}\nbssid={AP}\nhanded=180\nsent=6\nfailed=0\nseconds=30\nsignal=-57\n"


class Board:
    def __init__(self, tmp_path):
        self.root = tmp_path
        self.bin = tmp_path / "bin"
        self.run_dir = tmp_path / "run"
        for d in (self.bin, self.run_dir, tmp_path / "net/mlan0", tmp_path / "logs"):
            d.mkdir(parents=True)
        (tmp_path / "net/mlan0/operstate").write_text("up\n")
        self.put("connect-rc", "0")
        self.put("wpa_status", f"bssid={AP}\nwpa_state=COMPLETED\n")
        self.put("uptime", "5000.50 0.00\n")
        self.conf = {"mlan0": {"logger": {"enabled": True, "tx_stall_enabled": True},
                               "checker": {"TX_STALL_RECONNECT": True}}}
        for name, body in {
            "logger": 'shift 2; echo "log $*" >> "$T/events"\n',
            "lsmod": "echo 'moal 1 0'\n",
            "iw": "echo 'Station 02:00:00:00:00:01 (on mlan0)'\n",
            "wpa_cli": '[ "$3" = status ] && cat "$T/wpa_status"\n',
            "systemctl": '[ "$1" = is-active ] && exit 0\n'
                         "[ \"$2\" = wifi_init.service ] && printf 'ActiveState=active\\nExecMainStatus=0\\n'\n",
            "wifi": WIFI,
            "sleep": SLEEP,
        }.items():
            path = self.bin / name
            path.write_text("#!/bin/sh\n" + body)
            path.chmod(0o700)

    def put(self, name, text):
        (self.root / name).write_text(text)

    @property
    def state(self):
        return self.run_dir / "mlan0.tx-stall"

    @property
    def history(self):
        return self.run_dir / "mlan0.tx-stall-reconnects"

    def stalled(self, renew=True):
        self.state.write_text(state(5000))
        if renew:
            self.put("renew", state(5000))

    def run(self, ticks):
        """5초 주기를 ticks 번 돌리고 이번에 남은 기록만 돌려준다."""
        self.put("events", "")
        self.put("ticks", "0")
        self.put("conf.json", json.dumps(self.conf))
        source = (SCRIPTS / "wifi_checker.sh").read_text(encoding="utf-8")
        for old, new in {
            "/usr/local/etc/wifi_init_conf.json": "conf.json",
            "/lib/firmware/": "firmware/",
            "/sys/class/net/": "net/",
            "/var/log/cantops": "logs",
            "/run/wifi/": "run/",
            "/proc/uptime": "uptime",
        }.items():
            source = source.replace(old, f"{self.root}/{new}")
        script = self.root / "checker_copy.sh"
        script.write_text(source, encoding="utf-8")
        proc = subprocess.Popen(
            ["/bin/bash", str(script), "mlan0"],
            env=os.environ | {"PATH": f"{self.bin}:{os.environ['PATH']}", "T": str(self.root),
                              "TICKS": str(ticks),
                              "WIFI_LOGGER_COMMAND_LIB": str(SCRIPTS / "wifi_logger_command_lib.sh")},
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
        try:
            _, err = proc.communicate(timeout=30)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            raise
        assert err == ""
        assert int((self.root / "ticks").read_text()) >= ticks
        return (self.root / "events").read_text().splitlines()


@pytest.fixture
def board(tmp_path):
    return Board(tmp_path)


BUSY = "TX_STALL reconnect skipped: another connect, scan or setting change is running"


def connects(events):
    return [e for e in events if e.startswith("wifi ")]


def notes(events):
    return [e.split("[mlan0] ", 1)[1] for e in events if "TX_STALL" in e]


def test_reconnects_once_and_logs_evidence_and_result(board):
    board.stalled()
    board.put("cures", "")
    events = board.run(8)
    assert connects(events) == [CONNECT]
    assert notes(events) == [
        "TX_STALL reconnect 1/3 done (rc=0): handed=+180 sent=+6 failed=+0 in 30s signal=-57"]


def test_reads_the_file_the_link_logger_writes(board, monkeypatch):
    monkeypatch.setitem(sys.modules, "sUTILS", MagicMock())
    import wifi_logger_link
    monkeypatch.setattr(wifi_logger_link, "IFACE", "mlan0")
    monkeypatch.setattr(wifi_logger_link, "WIFI_RUN_DIR", str(board.run_dir))
    monkeypatch.setattr(wifi_logger_link, "_uptime", lambda: 4990.9)
    wifi_logger_link._write_tx_stall(
        {"handed": 306, "sent": 3, "failed": 306, "seconds": 31}, AP, "-61")
    assert notes(board.run(1)) == [
        "TX_STALL reconnect 1/3 done (rc=0): handed=+306 sent=+3 failed=+306 in 31s signal=-61"]


@pytest.mark.parametrize("value", [False, None, "true", 1])
def test_only_json_true_turns_recovery_on(board, value):
    board.conf["mlan0"]["checker"]["TX_STALL_RECONNECT"] = value
    board.stalled()
    events = board.run(8)
    assert connects(events) == [] and notes(events) == []


def test_missing_key_leaves_recovery_off(board):
    del board.conf["mlan0"]["checker"]["TX_STALL_RECONNECT"]
    board.stalled()
    assert connects(board.run(8)) == []


def test_healthy_link_is_left_alone(board):
    events = board.run(8)
    assert connects(events) == [] and notes(events) == []


def test_still_dead_link_is_retried_after_30s_up_to_three_times(board):
    board.stalled()
    events = board.run(40)
    assert connects(events) == [CONNECT] * 3
    done = [int(line) for line in board.history.read_text().split()]
    assert len(done) == 3
    assert min(b - a for a, b in zip(done, done[1:])) >= 30
    assert [n for n in notes(events) if "limit" in n] == [
        "TX_STALL persists: 3 reconnect attempts within an hour, limit reached"]


def test_limit_survives_a_checker_restart(board):
    board.stalled()
    board.run(40)
    assert connects(board.run(20)) == []


def test_attempts_older_than_an_hour_do_not_count(board):
    board.history.write_text("1300\n1350\n1390\n")
    board.stalled()
    assert connects(board.run(3)) == [CONNECT]
    assert board.history.read_text().split() == ["5000"]


def test_attempts_within_the_hour_count(board):
    board.history.write_text("1300\n1600\n4100\n")
    board.stalled()
    events = board.run(20)
    assert connects(events) == [CONNECT]
    assert notes(events)[0].startswith("TX_STALL reconnect 3/3")


def test_attempt_is_recorded_before_connecting(board):
    """재연결 도중 checker 가 죽어도 상한에 들어간다."""
    board.stalled()
    board.run(1)
    assert (board.root / "history-during-connect").read_text().split() == ["5000"]


def test_retry_wait_counts_from_the_end_of_the_attempt(board):
    """재연결은 십수 초 걸릴 수 있다. 그동안 새로 쓰인 근거로 곧바로 다시 재연결하지 않는다."""
    board.stalled()
    board.put("uptime-after-connect", "5017.50 0.00\n")
    assert connects(board.run(1)) == [CONNECT]
    assert board.history.read_text().split() == ["5017"]


def test_evidence_older_than_30s_is_ignored(board):
    """링크 로거가 멈추면 파일만 남는다."""
    board.stalled(renew=False)
    board.put("uptime", "5031.50 0.00\n")
    assert connects(board.run(5)) == []


@pytest.mark.parametrize("content", ["", "up=\n", "up=abc\nhanded=1\n", "handed=180\nsent=6\n",
                                     "up=5000\nhanded=180\nsent=6\n"])
def test_broken_state_file_is_ignored(board, content):
    board.state.write_text(content)
    events = board.run(5)
    assert connects(events) == [] and notes(events) == []


def roam_lease(board, monkeypatch):
    """wifi_roam 이 쓰는 함수로 지금 살아 있는 프로세스의 lease 를 만든다."""
    monkeypatch.setitem(sys.modules, "sUTILS", MagicMock())
    import roam_state
    path = board.run_dir / "roam_condition_mlan0"
    roam_state.write_flag(1, str(path))
    return path


def test_live_roam_lease_skips_and_is_logged_once(board, monkeypatch):
    """근거가 쓰인 뒤에 로밍 조건이 켜져도 알아본다."""
    roam_lease(board, monkeypatch)
    board.stalled()
    events = board.run(12)
    assert connects(events) == []
    assert notes(events) == ["TX_STALL reconnect skipped: roam condition active"]
    assert not board.history.exists()


@pytest.mark.parametrize("lease", ["0", "1", "1 {pid} 1", "1 999999999 5", ""])
def test_ended_or_stale_roam_lease_does_not_skip(board, lease):
    (board.run_dir / "roam_condition_mlan0").write_text(lease.format(pid=os.getpid()))
    board.stalled()
    assert connects(board.run(1)) == [CONNECT]


def test_skip_is_logged_again_for_the_next_stall(board, monkeypatch):
    roam_lease(board, monkeypatch)
    board.stalled()
    board.put("at-2", 'mv "$T/renew" "$T/saved"; rm -f "$T/run/mlan0.tx-stall"\n')
    board.put("at-4", 'mv "$T/saved" "$T/renew"\n')
    assert notes(board.run(9)) == ["TX_STALL reconnect skipped: roam condition active"] * 2


def test_evidence_from_another_ap_is_ignored(board):
    """로밍이 막 끝나 근거 파일이 아직 지워지지 않은 순간."""
    board.stalled()
    board.put("wpa_status", "bssid=02:00:00:00:00:02\nwpa_state=COMPLETED\n")
    assert connects(board.run(3)) == []


def test_held_scan_lock_skips_without_waiting(board):
    """로밍·스캔이 잠금을 쥐고 있으면 기다렸다가 새 연결을 끊지 않는다."""
    board.stalled()
    with open(board.run_dir / "mlan0.scan-transition.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        events = board.run(6)
    assert connects(events) == []
    assert notes(events) == [BUSY]
    assert not board.history.exists()
    assert connects(board.run(1)) == [CONNECT]


def test_reconfigure_grace_skips(board):
    board.stalled()
    (board.run_dir / "mlan0.reconfigure-grace").touch()
    events = board.run(5)
    assert connects(events) == []
    assert notes(events) == ["TX_STALL reconnect skipped: reconfigure in progress"]


def test_no_reconnect_while_already_connecting(board):
    board.stalled()
    board.put("wpa_status", f"bssid={AP}\nwpa_state=ASSOCIATING\n")
    assert connects(board.run(5)) == []


def test_busy_attempt_is_not_counted_and_is_retried(board):
    """rc 6 은 설정·연결을 바꾸는 다른 작업이 진행 중이라 아무것도 하지 않았다는 뜻이다."""
    board.stalled()
    board.put("connect-rc", "6")
    events = board.run(6)
    assert len(connects(events)) == 6
    assert notes(events) == [BUSY]
    assert board.history.read_text() == ""
    board.put("connect-rc", "0")
    board.put("cures", "")
    assert connects(board.run(3)) == [CONNECT]


def test_failed_reconnect_is_reported(board):
    board.stalled()
    board.put("connect-rc", "8")
    assert notes(board.run(2))[0].startswith("TX_STALL reconnect 1/3 failed (rc=8)")


@pytest.mark.parametrize("change", [
    {"mlan0": {"enabled": False, "tx_stall_enabled": True}},
    {"mlan0": {"enabled": True, "tx_stall_enabled": False}},
    {"mlan0": {"enabled": True}, "global": {"tx_stall_enabled": False}},
])
def test_warns_once_when_nothing_judges(board, change):
    board.conf["mlan0"]["logger"] = change["mlan0"]
    if "global" in change:
        board.conf["logger"] = change["global"]
    assert notes(board.run(5)) == [
        "TX_STALL_RECONNECT is on but the link logger does not check for TX_STALL (logger.enabled, "
        "logger.tx_stall_enabled)"]
