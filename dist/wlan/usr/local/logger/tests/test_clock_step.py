"""시각 동기나 수동 설정이 벽시계를 옮겨도 로밍 억제와 스캔 주기가 늘거나 줄지 않는다(#645)."""
import os
import sys
from contextlib import contextmanager
from unittest.mock import MagicMock

import pytest

sys.modules.setdefault("sUTILS", MagicMock())
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import wifi_bgscan
import wifi_roam

A, B, OTHER = "aa:aa:aa:aa:aa:aa", "bb:bb:bb:bb:bb:bb", "cc:cc:cc:cc:cc:cc"
STEPS = [-3600, -5, 0, 3600]


class Clock:
    """sleep() 은 두 시계를 함께, step() 은 벽시계만 옮긴다."""

    def __init__(self):
        self.mono, self.offset = 1000.0, 1.7e9

    def time(self):
        return self.mono + self.offset

    def monotonic(self):
        return self.mono

    def sleep(self, seconds):
        self.mono += seconds

    def step(self, seconds):
        self.offset += seconds


@pytest.fixture
def clock(monkeypatch, tmp_path):
    clk = Clock()
    for module in (wifi_roam, wifi_bgscan):
        monkeypatch.setattr(module, "time", clk)
        monkeypatch.setattr(module, "logger", MagicMock(), raising=False)
        monkeypatch.setattr(module, "LAST_SCAN_TIME_FILE", str(tmp_path / "last_scan"))
    return clk


@pytest.mark.parametrize("step", STEPS)
def test_return_to_the_previous_ap_is_held_for_the_detection_time_only(clock, step):
    guard = wifi_roam.PingPongPreventer(20, 3)
    guard.add_roam(A, B)
    clock.step(step)
    clock.sleep(wifi_roam.PING_PONG_DETECTION_TIME - 1)
    assert guard.would_block(B, A) == "round-trip"
    clock.sleep(2)
    assert guard.would_block(B, A) is None


@pytest.mark.parametrize("step", STEPS)
def test_roam_count_window_does_not_stretch(clock, step):
    guard = wifi_roam.PingPongPreventer(20, 3)
    for pair in ((A, B), (B, OTHER), (OTHER, B)):
        guard.add_roam(*pair)
    clock.step(step)
    clock.sleep(19)
    assert guard.would_block(B, "dd:dd:dd:dd:dd:dd") == "too-many-roams"
    assert guard.get_roam_count() == 3
    clock.sleep(2)
    assert guard.would_block(B, "dd:dd:dd:dd:dd:dd") is None
    assert guard.get_roam_count() == 0


@pytest.mark.parametrize("step", STEPS)
def test_grace_after_association_does_not_stretch(clock, step):
    state = wifi_roam.new_gate_state()
    wifi_roam.track_association({"bssid": A}, state)
    clock.step(step)
    clock.sleep(wifi_roam.GOOD_SIGNAL_GATE_GRACE_SEC - 1)
    assert wifi_roam.good_signal_reset_allowed(-60, -60, state["assoc_ts"]) == (True, "post-assoc-grace")
    clock.sleep(2)
    assert wifi_roam.good_signal_reset_allowed(-60, -60, state["assoc_ts"]) == (False, "stationary(0dB)")


@pytest.mark.parametrize("step", STEPS)
def test_signal_trend_keeps_samples_for_their_age_only(clock, step):
    trend = wifi_roam.RSSITrendTracker(max_age=30)
    trend.add_sample(-60)
    clock.step(step)
    clock.sleep(29)
    trend.add_sample(-61)
    assert [rssi for _, rssi in trend.rssi_history] == [-60, -61]
    clock.sleep(2)
    trend.add_sample(-62)
    assert [rssi for _, rssi in trend.rssi_history] == [-61, -62]


@pytest.mark.parametrize("step", STEPS)
def test_cross_ssid_cooldown_does_not_stretch(clock, step):
    cooldown = wifi_roam.CrossSsidCooldown(0)
    cooldown.register_failure("other", post_sleep=5)
    clock.step(step)
    assert cooldown.is_cooling("other")
    clock.sleep(5 + wifi_roam.compute_no_result_backoff(1) + 1)
    assert not cooldown.is_cooling("other")


def run_bgscan(clock, monkeypatch, seconds, on_tick=lambda elapsed: None):
    """periodic_scan 을 seconds 초 돌리고 스캔한 시각(시작부터의 초)을 돌려준다."""
    start, scans = clock.mono, []

    class Stop(Exception):
        pass

    def sleep(amount):
        clock.mono += amount
        on_tick(clock.mono - start)
        if clock.mono - start >= seconds:
            raise Stop

    @contextmanager
    def lock(_iface):
        yield True

    monkeypatch.setattr(clock, "sleep", sleep)
    monkeypatch.setattr(wifi_bgscan, "scan_transition_lock", lock)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_running", lambda *_: True)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_connected", lambda *_: True)
    monkeypatch.setattr(wifi_bgscan, "get_flag", lambda *_: False)
    monkeypatch.setattr(wifi_bgscan, "build_scan_request", lambda *a, **k: (["scan"], 60, False))
    monkeypatch.setattr(wifi_bgscan, "run_scan_command", lambda *_: scans.append(round(clock.mono - start)) or True)
    real_exists = os.path.exists
    monkeypatch.setattr(wifi_bgscan.os.path, "exists", lambda p: str(p).startswith("/sys/class/net/") or real_exists(p))
    with pytest.raises(Stop):
        wifi_bgscan.periodic_scan("unused", "iw", {})
    return scans


@pytest.mark.parametrize("step", STEPS)
def test_background_scan_keeps_its_period(clock, monkeypatch, step):
    def on_tick(elapsed):
        if elapsed == 90:
            clock.step(step)

    scans = run_bgscan(clock, monkeypatch, 400, on_tick)
    assert len(scans) >= 6
    assert max(b - a for a, b in zip([0] + scans, scans)) <= 62


@pytest.mark.parametrize("step", STEPS)
def test_roam_scan_still_puts_the_next_background_scan_off(clock, monkeypatch, step):
    clock.step(step)

    def on_tick(elapsed):
        if elapsed == 30:
            wifi_roam._record_roam_scan_time()

    assert 89 <= run_bgscan(clock, monkeypatch, 200, on_tick)[0] <= 92


def test_wall_clock_value_from_an_older_wifi_roam_is_ignored(clock, monkeypatch):
    """업데이트하고 재부팅하기 전에는 옛 wifi_roam 이 벽시계 값을 적는다. 그 값을 믿으면 스캔이 멈춘다."""
    with open(wifi_bgscan.LAST_SCAN_TIME_FILE, "w") as f:
        f.write(str(clock.time()))
    assert run_bgscan(clock, monkeypatch, 200)[0] <= 62
