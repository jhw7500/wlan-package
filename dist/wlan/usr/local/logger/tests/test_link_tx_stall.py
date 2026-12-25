"""송신 멈춤(TX_STALL) 판정: 드라이버가 펌웨어에 넘긴 프레임 수와 펌웨어가 보낸 수의 비교(#631)."""
import json
import os
import sys
from unittest.mock import MagicMock

# These tests do not need sUTILS; stub before importing the module.
sys.modules.setdefault("sUTILS", MagicMock())

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import roam_state  # noqa: E402
import wifi_logger_link as wl  # noqa: E402

import pytest  # noqa: E402

AP = "02:00:00:00:00:01"

# 한 창에서 (넘긴 수, 묶어 보낸 수, 펌웨어가 보낸 수, 펌웨어 송신 실패 수).
# 보드 실측: 대량 전송 51554/51556, 소량 송신 60/60, 2-word 고정 속도로 멈춘 뒤 60/2(실패 0),
# 모두 실패하는 고정 속도 102/1(실패 102).
BULK = (51554, 0, 51556, 0)
LIGHT = (60, 0, 60, 0)
STOPPED = (60, 0, 2, 0)
ALL_FAIL = (102, 0, 1, 102)
IDLE = (4, 0, 0, 0)
# 묶어 보내면 펌웨어는 묶음 하나를 1 로 센다(실측: 180개를 보내 118 로 셈, 그중 묶음 62개).
BUNDLED = (180, 124, 118, 0)
SMALL_BUNDLED = (3000, 2980, 120, 0)
# 멈춘 동안에도 스캔 전후에는 일부가 나간다(보드 실측, 이어진 네 창).
LEAKING = [(50, 0, 15, 36), (50, 0, 12, 45), (58, 0, 21, 37), (50, 0, 6, 44)]
PARTLY = (60, 0, 20, 0)


class Feed:
    """카운터를 누적해 판정기에 넣는다. step() 한 번이 10초 창 하나다."""

    def __init__(self, bridge_board=False, start=(500000, 0, 500000, 0)):
        self.det = wl.TxStallDetector(window_sec=10.0, min_handed=10, windows=3, gap_sec=60.0)
        self.t = 1000.0
        self.c = list(start)
        self.bcn = 1000
        self.conn = None if bridge_board else 100
        self.bssid = AP
        self.put()

    def put(self):
        handed, bundled, sent, failed = self.c
        return self.det.update(self.t, self.bssid, self.conn, self.bcn, handed, bundled, sent, failed)

    def step(self, delta, sec=10.0):
        self.t += sec
        self.bcn += int(10 * sec)
        if self.conn is not None:
            self.conn += int(sec)
        self.c = [a + b for a, b in zip(self.c, delta)]
        return self.put()

    def dead(self):
        """멈춤 판정이 선 상태까지."""
        assert [bool(self.step(STOPPED)) for _ in range(3)] == [False, False, True]

    def assert_starts_over(self):
        """앞의 의심 창 두 개가 지워졌는지: 다시 세 창이 지나야 판정한다."""
        assert [bool(self.step(STOPPED)) for _ in range(3)] == [False, False, True]

    def reconnect(self):
        """같은 AP 재연결: 펌웨어 카운터·비콘·묶음 수는 0 부터, 넘긴 수는 이어진다."""
        self.t += 1.0
        self.bcn = 2
        if self.conn is not None:
            self.conn = 0
        self.c = [self.c[0], 0, 0, 0]
        return self.put()


@pytest.mark.parametrize("dead", [STOPPED, ALL_FAIL])
def test_three_dead_windows_report_once(dead):
    f = Feed()
    assert f.step(dead) is None
    assert f.step(dead) is None
    assert f.det.stalled is None
    level, text = f.step(dead)
    assert level == "warn"
    assert text == (f"TX_STALL suspect: handed=+{3 * dead[0]} sent=+{3 * dead[2]} "
                    f"failed=+{3 * dead[3]} in 30s")
    assert f.step(dead) is None
    assert f.step(dead) is None


@pytest.mark.parametrize("fine", [BULK, LIGHT, IDLE, BUNDLED, SMALL_BUNDLED])
def test_normal_traffic_is_never_reported(fine):
    f = Feed()
    assert [f.step(fine) for _ in range(30)] == [None] * 30
    assert f.det.stalled is None


def test_a_stall_that_lets_a_part_through_is_reported():
    f = Feed()
    events = [f.step(w) for w in LEAKING]
    assert events == [None] * 3 + [
        ("warn", "TX_STALL suspect: handed=+158 sent=+39 failed=+126 in 30s")]


@pytest.mark.parametrize("sent, reported", [
    ((10, 10, 10), False),   # 합이 꼭 1/4
    ((10, 10, 9), True),
    ((0, 0, 19), True),      # 마지막 창이 1/2 바로 아래
    ((0, 0, 20), False),     # 마지막 창이 1/2 — 정상 창
    ((19, 0, 0), True),
    ((19, 19, 0), False),
])
def test_three_windows_are_judged_by_their_sum(sent, reported):
    f = Feed()
    events = [f.step((40, 0, n, 0)) for n in sent]
    assert [bool(e) for e in events] == [False, False, reported]


def test_only_the_last_three_windows_are_summed():
    f = Feed()
    assert [f.step(PARTLY) for _ in range(10)] == [None] * 10
    assert f.step(STOPPED) == ("warn", "TX_STALL suspect: handed=+180 sent=+42 failed=+0 in 30s")


@pytest.mark.parametrize("fine", [LIGHT, (10, 0, 10, 0)])
def test_a_healthy_window_restarts_the_count(fine):
    f = Feed()
    events = [f.step(w) for w in (STOPPED, STOPPED, fine, STOPPED, STOPPED)]
    assert events == [None] * 5
    assert f.step(STOPPED) is not None


def test_a_quiet_window_neither_counts_nor_restarts():
    f = Feed()
    events = [f.step(w) for w in (STOPPED, IDLE, STOPPED, IDLE)]
    assert events == [None] * 4
    assert f.step(STOPPED) is not None


def test_dead_windows_a_minute_apart_add_up():
    f = Feed()
    f.step(STOPPED)
    f.step(STOPPED)
    for _ in range(5):
        f.step(IDLE)
    assert f.step(STOPPED) is not None


def test_dead_windows_far_apart_do_not_add_up():
    f = Feed()
    f.step(STOPPED)
    f.step(STOPPED)
    for _ in range(6):
        f.step(IDLE)
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is not None


@pytest.mark.parametrize("bridge_board", [False, True])
def test_reconnect_to_the_same_ap_starts_over(bridge_board):
    """connected time 이 없는 보드에서도 비콘 카운터 감소로 재연결을 알아본다(#497)."""
    f = Feed(bridge_board)
    f.step(STOPPED)
    f.step(STOPPED)
    assert f.reconnect() is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is not None


@pytest.mark.parametrize("signal, value", [("bcn", 2), ("conn", 0)])
def test_beacon_count_or_connected_time_alone_reveals_a_reconnect(signal, value):
    f = Feed()
    f.step(STOPPED)
    f.step(STOPPED)
    f.t += 1.0
    setattr(f, signal, value)
    assert f.put() is None
    f.assert_starts_over()


def test_burst_split_between_the_two_reads_is_not_a_stall():
    """넘긴 수를 읽고 보낸 수를 읽기 전에 몰아 보낸 프레임은 두 창에 나뉘어 잡힌다."""
    f = Feed()
    events = [f.step(w) for _ in range(20) for w in ((0, 0, 20, 0), (20, 0, 0, 0), IDLE)]
    assert events == [None] * 60


def test_one_bad_window_does_not_renew_an_old_verdict():
    f = Feed()
    f.dead()
    before = f.det.stalled
    for _ in range(30):
        f.step(IDLE)
    f.step(STOPPED)
    f.step(STOPPED)
    assert f.det.stalled is before
    f.step(STOPPED)
    assert f.det.stalled == {"handed": 180, "sent": 6, "failed": 0, "seconds": 30}


def test_reconnect_after_bundled_traffic_is_not_a_stall():
    """재연결하면 묶음 수만 0 이 돼, 계산한 값(넘긴 수 - 묶음 수)은 줄지 않고 크게 뛴다."""
    f = Feed()
    for _ in range(3):
        f.step(SMALL_BUNDLED)
    f.reconnect()
    assert [f.step(LIGHT) for _ in range(5)] == [None] * 5


def test_roam_to_another_ap_starts_over():
    f = Feed()
    f.step(STOPPED)
    f.step(STOPPED)
    f.bssid = "02:00:00:00:00:02"
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is not None


@pytest.mark.parametrize("index", [0, 1, 2, 3])
def test_any_counter_going_back_starts_over(index):
    f = Feed(start=[500000] * 4)
    f.step(STOPPED)
    f.step(STOPPED)
    f.c[index] -= 400000
    assert f.step((0, 0, 0, 0), sec=1.0) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is not None


def test_unreadable_counters_start_over():
    f = Feed()
    f.step(STOPPED)
    f.step(STOPPED)
    f.t += 1
    assert f.det.update(f.t, AP, f.conn, f.bcn, f.c[0], None, None, None) is None
    f.put()
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is not None


def test_samples_that_stopped_for_a_while_are_not_judged():
    f = Feed()
    f.step(STOPPED)
    f.step(STOPPED)
    assert f.step(STOPPED, sec=25.0) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is not None


def test_recovery_without_reconnect_is_reported_once():
    f = Feed()
    for _ in range(4):
        f.step(STOPPED)
    level, text = f.step(LIGHT)
    assert (level, text) == ("info", "TX_STALL cleared after 50s: handed=+60 sent=+60")
    assert f.det.stalled is None
    assert f.step(LIGHT) is None


def test_recovery_by_reconnect_is_reported():
    f = Feed()
    for _ in range(3):
        f.step(STOPPED)
    assert f.det.stalled is not None
    f.reconnect()
    assert f.det.stalled is None
    level, text = f.step(LIGHT)
    assert level == "info"
    assert text.startswith("TX_STALL cleared after 41s")


def test_still_dead_after_reconnect_is_reported_again():
    f = Feed()
    for _ in range(3):
        f.step(STOPPED)
    f.reconnect()
    assert f.step(STOPPED) is None
    assert f.step(STOPPED) is None
    level, text = f.step(STOPPED)
    assert level == "warn" and "in 30s" in text


def test_partly_working_link_neither_clears_nor_renews():
    """세 창의 합이 1/4 이상이고 1/2 이상인 창이 없으면 고장도 회복도 아니다. 근거를 새로 쓰지 않아
    복구 요청이 낡게 둔다."""
    f = Feed()
    f.dead()
    assert [f.step(PARTLY) for _ in range(2)] == [None] * 2
    before = f.det.stalled
    assert before == {"handed": 300, "sent": 46, "failed": 0, "seconds": 50}
    assert [f.step(PARTLY) for _ in range(5)] == [None] * 5
    assert f.det.stalled is before
    assert f.step(STOPPED) is None
    assert f.det.stalled == {"handed": 180, "sent": 42, "failed": 0, "seconds": 30}


# ---- 루프 연결부: 상태 파일 --------------------------------------------------

@pytest.fixture
def wired(monkeypatch, tmp_path):
    roam = tmp_path / "roam_flag_fixture"
    clock = {"up": 5000.7}
    monkeypatch.setattr(wl, "IFACE", "mlan0")
    monkeypatch.setattr(wl, "WIFI_RUN_DIR", str(tmp_path / "state_dir"))
    monkeypatch.setattr(wl, "logger", MagicMock(), raising=False)
    monkeypatch.setattr(wl, "_uptime", lambda: clock["up"])
    monkeypatch.setattr(wl, "roam_state_paths", lambda _iface: (str(roam), ""))
    monkeypatch.setattr(wl, "_tx_stall", wl.TxStallDetector(10.0, 10, 3, 60.0))
    monkeypatch.setattr(wl, "_tx_stall_written", {})
    monkeypatch.setattr(wl, "_tx_stall_disabled", False)

    class Env:
        state = tmp_path / "state_dir" / "mlan0.tx-stall"
        t = 0.0
        handed = sent = 1000
        address = AP

        def samples(self, handed, sent, windows=1):
            for _ in range(windows):
                self.t += 10.0
                clock["up"] += 10.0
                self.handed += handed
                self.sent += sent
                self.sample()

        def sample(self, **override):
            log = {"dot11TransmittedFrameCount": self.sent, "TransmitMSDUinAMSDUCount": 0,
                   "dot11FailedCount": int(self.t), "beaconReceivedCount": 1000 + int(self.t) * 10}
            log.update(override)
            link = {"address": self.address, "tx_packets": str(self.handed), "signal": "-57 [-60, -59] dBm"}
            wl.check_tx_stall(link, log, self.t)

        def fields(self):
            return dict(line.split("=", 1) for line in self.state.read_text().splitlines())

        def logged(self):
            return [c.args[:2] for c in wl.logger.message.call_args_list]

    env = Env()
    env.sample()
    return env


def test_state_file_carries_the_evidence(wired):
    wired.samples(60, 2, windows=2)
    assert not wired.state.exists()
    wired.samples(60, 2)
    assert wired.fields() == {"up": "5030", "bssid": AP, "handed": "180", "sent": "6",
                              "failed": "30", "seconds": "30", "signal": "-57"}
    assert wired.logged() == [("warn", "[mlan0] TX_STALL suspect: handed=+180 sent=+6 failed=+30 "
                                       "in 30s (signal=-57 roaming=0)")]
    assert [p.name for p in wired.state.parent.iterdir()] == ["mlan0.tx-stall"]


def test_roam_and_beacon_restart_reach_the_detector(wired):
    wired.samples(60, 2, windows=2)
    wired.address = "02:00:00:00:00:02"
    wired.samples(60, 2, windows=3)
    assert not wired.state.exists()
    wired.sample(beaconReceivedCount=2)
    wired.samples(60, 2, windows=2)
    assert not wired.state.exists()
    wired.samples(60, 2)
    assert wired.fields()["bssid"] == "02:00:00:00:00:02"


def test_state_file_is_renewed_while_dead(wired):
    wired.samples(60, 2, windows=4)
    assert (wired.fields()["up"], wired.fields()["seconds"]) == ("5040", "40")
    assert len(wired.logged()) == 1


def test_log_says_when_the_roam_condition_is_active(wired, tmp_path):
    roam_state.write_flag(1, str(tmp_path / "roam_flag_fixture"))
    wired.samples(60, 2, windows=3)
    assert wired.logged()[0][1].endswith("(signal=-57 roaming=1)")


def test_stall_is_logged_even_if_the_state_file_cannot_be_written(wired, tmp_path):
    (tmp_path / "state_dir").write_text("not a directory")
    wired.samples(60, 2, windows=3)
    assert "TX_STALL suspect" in wired.logged()[0][1]
    assert "TX_STALL check disabled" in wired.logged()[1][1]


def test_state_path_that_cannot_be_removed_does_not_stop_the_loop(wired, monkeypatch):
    monkeypatch.setattr(wl, "_tx_stall_written", {})
    wired.state.mkdir(parents=True)
    wl._tx_stall_reset()


def test_state_file_is_not_renewed_without_new_evidence(wired):
    wired.samples(60, 2, windows=3)
    wired.samples(3, 0, windows=2)
    assert wired.fields()["up"] == "5030"


def test_state_file_goes_away_on_recovery(wired):
    wired.samples(60, 2, windows=3)
    wired.samples(60, 60)
    assert not wired.state.exists()
    assert wired.logged()[-1][0] == "info"


def test_state_file_goes_away_when_the_link_is_lost(wired):
    wired.samples(60, 2, windows=3)
    wl._tx_stall_reset()
    assert not wired.state.exists()


def test_file_left_by_an_earlier_process_is_removed(wired):
    wired.state.parent.mkdir(exist_ok=True)
    wired.state.write_text("up=1\n")
    wl._tx_stall_written = {}
    wired.samples(60, 60)
    assert not wired.state.exists()


def test_unreadable_proc_file_withdraws_the_verdict(wired):
    wired.samples(60, 2, windows=3)
    wl.check_tx_stall({"address": AP, "tx_packets": "9999"}, {"error": "gone"}, wired.t + 1)
    assert not wired.state.exists()


def test_error_turns_the_check_off_and_withdraws_the_verdict(wired, monkeypatch):
    wired.samples(60, 2, windows=3)
    monkeypatch.setattr(wl._tx_stall, "update", MagicMock(side_effect=RuntimeError("boom")))
    wired.samples(60, 2, windows=2)
    assert not wired.state.exists()
    assert [m for m in wired.logged() if "disabled" in m[1]] == [
        ("warn", "[mlan0] TX_STALL check disabled: boom")]


def test_disabled_check_leaves_nothing(wired, monkeypatch):
    """꺼서 다시 띄우면 앞서 돌던 프로세스가 남긴 파일도 치운다."""
    monkeypatch.setattr(wl, "_tx_stall_disabled", True)
    monkeypatch.setattr(wl, "_tx_stall_written", {})
    wired.state.parent.mkdir(exist_ok=True)
    wired.state.write_text("up=1\n")
    wired.samples(60, 2, windows=5)
    assert not wired.state.exists()
    assert wired.logged() == []


class _Stop(Exception):
    pass


@pytest.mark.parametrize("lost", ["station", "supplicant", "interface"])
def test_main_loop_judges_and_withdraws_when_the_link_goes(tmp_path, monkeypatch, wired, lost):
    """main() 을 5초 주기로 돌린다: 0~30초 송신 멈춤, 35초에 연결·wpa_supplicant·인터페이스 가운데 하나가 없어짐."""
    sysfs = tmp_path / "net_fixture"
    (sysfs / "lo").mkdir(parents=True)
    (sysfs / "lo" / "address").write_text("02:11:22:33:44:55\n")
    (tmp_path / "json").mkdir()
    clock = {"t": 0.0}
    seen = {}
    state = tmp_path / "state_dir" / "lo.tx-stall"

    def gone(what):
        return lost == what and clock["t"] >= 35.0

    exists = os.path.exists
    monkeypatch.setattr(wl.os.path, "exists", lambda p: exists(p) and not (
        p == "/sys/class/net/lo" and gone("interface")))

    def sleep(_seconds):
        seen[clock["t"]] = state.exists()
        clock["t"] += 5.0
        if clock["t"] > 35.0:
            raise _Stop

    def run_command(cmd):
        if cmd[-2:] == ["station", "dump"] and not gone("station"):
            return (f"Station {AP} (on lo)\n\ttx packets:\t{1000 + int(clock['t']) * 6}\n"
                    f"\tconnected time:\t{100 + int(clock['t'])} seconds\n")
        return ""

    monkeypatch.setattr(wl, "IFACE", "lo")
    monkeypatch.setattr(wl, "SYSFS_NET", str(sysfs))
    monkeypatch.setattr(wl, "LOG_DIR", str(tmp_path / "json"))
    monkeypatch.setattr(wl, "time", type("T", (), {
        "monotonic": staticmethod(lambda: clock["t"]), "sleep": staticmethod(sleep)}))
    monkeypatch.setattr(wl, "check_fw_settings", lambda *_: None)
    monkeypatch.setattr(wl, "is_wpa_running", lambda _iface: not gone("supplicant"))
    monkeypatch.setattr(wl, "poll_supplicant",
                        lambda _iface: {"wpa_state": "COMPLETED", "temp_disabled": False})
    monkeypatch.setattr(wl, "run_command", run_command)
    monkeypatch.setattr(wl, "validate_station", lambda out: bool(out))
    monkeypatch.setattr(wl, "fast_retry_station_dump", lambda *_: None)
    monkeypatch.setattr(wl, "run_command_with_retry", lambda *_a, **_k: "")
    monkeypatch.setattr(wl, "get_ip_info", lambda _iface: {})
    monkeypatch.setattr(wl, "check_rx_mismatch", lambda *_: None)
    monkeypatch.setattr(wl, "RADIO", None, raising=False)
    monkeypatch.setattr(wl, "parse_mwlan_log", lambda: {
        "dot11TransmittedFrameCount": 7, "TransmitMSDUinAMSDUCount": 0, "dot11FailedCount": 0,
        "beaconReceivedCount": 1000 + 10 * int(clock["t"])})
    with pytest.raises(_Stop):
        wl.main()
    assert seen == {0.0: False, 5.0: False, 10.0: False, 15.0: False, 20.0: False, 25.0: False,
                    30.0: True, 35.0: False}


# ---- 설정 (wifi_init_conf.json) ----------------------------------------------

_TEMPLATE = os.path.join(os.path.dirname(__file__), "..", "..", "..", "..",
                         "opt", "wlan", "config", "wifi_init_conf.json")


@pytest.mark.parametrize("conf, expected", [
    ({}, True),
    ({"mlan0": {"logger": {"tx_stall_enabled": False}}}, False),
    ({"logger": {"tx_stall_enabled": False}}, False),
    ({"logger": {"tx_stall_enabled": False}, "mlan0": {"logger": {"tx_stall_enabled": True}}}, True),
    ({"mlan0": {"logger": {"tx_stall_enabled": "false"}}}, None),
])
def test_setting(conf, expected):
    assert wl.tx_stall_enabled_from_conf(conf, "mlan0") is expected


def test_template_judges_but_does_not_reconnect():
    """판정 기록은 켜고 복구는 끈 채 내보낸다. 복구를 켤지는 오판을 센 뒤 정한다(#631)."""
    with open(_TEMPLATE, encoding="utf-8") as f:
        template = json.load(f)
    for iface in ("mlan0", "mlan1"):
        assert template[iface]["logger"]["tx_stall_enabled"] is True
        assert template[iface]["checker"]["TX_STALL_RECONNECT"] is False
