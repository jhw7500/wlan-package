"""첫째 MAC 이 시작하지 못해 둘째 MAC 이 mlan0 이 된 상태를 wifi_checker 가 알아채는지(#652)."""

import os
import signal
import subprocess
from pathlib import Path

import pytest


SCRIPTS = Path(__file__).resolve().parents[1]
FIRST, SECOND = "mmc2:0001:1", "mmc2:0001:2"
NOTE = "is the second MAC"
MISSING = "is not exist"
LIMIT = 7  # 5초씩 여섯 번 세고 재부팅을 요청한다. 일곱 번째 sleep 은 요청 뒤의 대기다.

# 가짜 sleep 이 주기를 센다. at-N 이 있으면 N 번째에 실행해 상태를 바꾼다.
SLEEP = """n=$(($(cat "$T/ticks") + 1))
echo "$n" > "$T/ticks"
echo "sleep $1" >> "$T/events"
[ ! -e "$T/at-$n" ] || . "$T/at-$n"
[ "$n" -lt "$TICKS" ] || kill -TERM "$PPID"
"""


class Board:
    def __init__(self, tmp_path):
        self.root = tmp_path
        self.bin = tmp_path / "bin"
        for d in ("bin", "run", "net", "logs", "firmware/cts", "sdio/devices/" + FIRST):
            (tmp_path / d).mkdir(parents=True)
        self.put("wpa_state", "SCANNING\n")
        for name, body in {
            "logger": 'shift 2; echo "log $*" >> "$T/events"\n',
            "print": "exit 0\n",
            "dmesg": "exit 0\n",
            "sync": "exit 0\n",
            "lsmod": "echo 'moal 1 0'\n",
            "iw": '[ ! -e "$T/station" ] || echo "Station 02:00:00:00:00:01 (on mlan0)"\n',
            "wpa_cli": '[ -e "$T/wpa_state" ] || exit 1\n'
                       '[ "$3" = status ] && echo "wpa_state=$(cat "$T/wpa_state")"\n',
            "systemctl": '[ "$1" = is-active ] && exit 0\n'
                         "[ \"$2\" = wifi_init.service ] && printf 'ActiveState=active\\nExecMainStatus=0\\n'\n",
            "wifi": "exit 0\n",
            "sleep": SLEEP,
            "policy": 'echo "policy $*" >> "$T/events"\nexit 11\n',
            "snapshot": "exit 0\n",
        }.items():
            path = self.bin / name
            path.write_text("#!/bin/sh\n" + body)
            path.chmod(0o700)

    def put(self, name, text):
        (self.root / name).write_text(text)

    def netdev(self, iface, device, operstate="dormant"):
        d = self.root / "net" / iface
        d.mkdir()
        (d / "operstate").write_text(operstate + "\n")
        if device:
            (d / "device").symlink_to(f"../../../{device}")

    def connected_second_mac(self):
        self.netdev("mlan0", SECOND, operstate="up")
        self.put("wpa_state", "COMPLETED\n")
        self.put("station", "")

    def at(self, tick, commands):
        self.put(f"at-{tick}", f'cd "$T"\n{commands}\n')

    def run(self, ticks, iface="mlan0"):
        self.put("events", "")
        self.put("ticks", "0")
        source = (SCRIPTS / "wifi_checker.sh").read_text(encoding="utf-8")
        paths = {
            "/usr/local/scripts/wlan_reboot_policy.sh": "bin/policy",
            "/usr/local/scripts/journald_snapshot.sh": "bin/snapshot",
            "/usr/local/etc/wifi_init_conf.json": "missing.json",
            "/lib/firmware/": "firmware/",
            "/sys/class/net/": "net/",
            "/sys/bus/sdio/": "sdio/",
            "/var/log/cantops": "logs",
            "/run/wifi/": "run/",
        }
        for old, new in paths.items():
            assert old in source, f"path moved, the test would use the real one: {old}"
            source = source.replace(old, f"{self.root}/{new}")
            assert old not in source
        script = self.root / "checker_copy.sh"
        script.write_text(source, encoding="utf-8")
        proc = subprocess.Popen(
            ["/bin/bash", str(script), iface],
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


def policy(events):
    return [e for e in events if e.startswith("policy ")]


def logged(events, text):
    return [e for e in events if e.startswith("log ") and text in e]


def test_second_mac_as_mlan0_asks_for_a_reboot(board):
    board.netdev("mlan0", SECOND)
    events = board.run(LIMIT)
    assert len(policy(events)) == 1, events
    assert "--source wifi_checker --iface mlan0" in policy(events)[0]
    assert "first_mac_down" in policy(events)[0]
    waited = events[: events.index(policy(events)[0])]
    assert sum(int(e.split()[1]) for e in waited if e.startswith("sleep ")) <= 30
    assert len(logged(waited, NOTE)) == 6
    assert not logged(events, MISSING)


def test_first_mac_as_mlan0_is_left_alone(board):
    board.netdev("mlan0", FIRST)
    events = board.run(20)
    assert not policy(events)
    assert not logged(events, NOTE)


def test_connected_second_mac_is_reported_once_and_kept(board):
    board.connected_second_mac()
    events = board.run(20)
    assert not policy(events)
    assert len(logged(events, NOTE)) == 1, events


def test_connected_second_mac_is_kept_when_the_supplicant_does_not_answer(board):
    board.connected_second_mac()
    board.at(3, "rm wpa_state")
    events = board.run(20)
    assert not policy(events)
    assert len(logged(events, NOTE)) == 1, events


def test_second_mac_without_a_link_and_a_supplicant_asks_for_a_reboot(board):
    board.netdev("mlan0", SECOND)
    (board.root / "wpa_state").unlink()
    assert len(policy(board.run(LIMIT))) == 1


def test_second_mac_which_loses_its_link_asks_for_a_reboot(board):
    board.connected_second_mac()
    board.at(5, "echo SCANNING > wpa_state; rm station")
    events = board.run(12)
    assert len(policy(events)) == 1, events


def test_connecting_in_time_starts_the_count_again(board):
    board.netdev("mlan0", SECOND)
    board.at(5, "echo COMPLETED > wpa_state; touch station")
    board.at(7, "echo SCANNING > wpa_state; rm station")
    assert not policy(board.run(12))


@pytest.mark.parametrize("device", [None, "0000:01:00.0", "mmc2:0002:1"])
def test_only_the_second_sdio_function_counts(board, device):
    board.netdev("mlan0", device)
    events = board.run(20)
    assert not policy(events)
    assert not logged(events, NOTE)


def test_second_mac_as_mlan1_is_normal(board):
    board.netdev("mlan1", SECOND)
    events = board.run(20, iface="mlan1")
    assert not policy(events)
    assert not logged(events, NOTE)


def test_mfg_mode_still_holds_the_checker(board):
    board.netdev("mlan0", SECOND)
    board.put("firmware/cts/wifi_mod_para.conf", "mfg_mode=1\n")
    events = board.run(20)
    assert logged(events, "mfg_mode=1"), events
    assert not policy(events)
    assert not logged(events, NOTE)


def test_short_absence_during_a_recovery_is_left_alone(board):
    board.netdev("mlan0", FIRST)
    board.at(3, "mv net/mlan0 gone")
    board.at(7, "mv gone net/mlan0")
    events = board.run(20)
    assert len(logged(events, MISSING)) == 4
    assert not policy(events)


def test_missing_mlan0_keeps_its_own_cause(board):
    events = board.run(LIMIT)
    assert len(policy(events)) == 1, events
    assert "fw_crash" in policy(events)[0]
    assert not logged(events, NOTE)
