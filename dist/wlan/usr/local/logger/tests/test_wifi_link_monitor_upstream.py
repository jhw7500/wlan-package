"""`wifi <iface> mon c` 업스트림 진단 지표와 장애 상세 (#577).

tc·moal_bridge 고정값은 2026-12-13 보드 캡처(qdisc mq root, p2w err 702 = qdisc dropped 702)
형식 그대로다. debug 키 형식은 moal_debug.c 의 `%s=%d`·`wmm_tx_pending[%d]:%d` 출력이다.
"""
import json
import os
import sys
from types import SimpleNamespace
from unittest.mock import MagicMock

sys.modules.setdefault("curses", MagicMock())
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import wifi_link_monitor as monitor  # noqa: E402


TC_BOARD = (
    "qdisc mq 0: root \n"
    " Sent 246837359 bytes 175069 pkt (dropped 702, overlimits 0 requeues 4) \n"
    " backlog 0b 0p requeues 4\n"
    "qdisc pfifo_fast 0: parent :4 bands 3 priomap 1 2 2 2 1 2 0 0 1 1 1 1 1 1 1 1\n"
    " Sent 0 bytes 0 pkt (dropped 9, overlimits 0 requeues 0) \n"
    " backlog 3028b 2p requeues 0\n"
)

DEBUG_BOARD = (
    "drvdbg=0x7\n"
    "num_cmd_timeout=1\n"
    "timeout_cmd_id=0xa4\n"
    "num_tx_h2c_fail=3\n"
    "tcp_ack_cnt=0\n"
    "wmm_tx_pending[0]:0\n"
    "wmm_tx_pending[1]:0\n"
    "wmm_tx_pending[2]:800\n"
    "wmm_tx_pending[3]:5\n"
)


# ── 파서 ───────────────────────────────────────────────────────

def test_tc_root_block_wins_over_child_queues():
    assert monitor.parse_tc_qdisc(TC_BOARD) == {"dropped": 702, "backlog_pkts": 0}


def test_tc_backlog_packets_read_from_bytes_packets_pair():
    text = ("qdisc mq 0: root \n"
            " Sent 6926656219 bytes 5248970 pkt (dropped 1787433, overlimits 0 requeues 3166) \n"
            " backlog 3028b 2p requeues 3166\n")
    assert monitor.parse_tc_qdisc(text) == {"dropped": 1787433, "backlog_pkts": 2}


def test_tc_without_root_or_stats_is_unreadable_not_zero():
    child_only = "qdisc pfifo_fast 0: parent :4\n Sent 0 bytes 0 pkt (dropped 0, overlimits 0 requeues 0)\n backlog 0b 0p\n"
    assert monitor.parse_tc_qdisc(child_only) is None
    assert monitor.parse_tc_qdisc("qdisc mq 0: root \n") is None
    assert monitor.parse_tc_qdisc("") is None
    assert monitor.parse_tc_qdisc(None) is None


def test_debug_fields_parsed_from_driver_format():
    out = monitor.parse_moal_debug(DEBUG_BOARD)
    assert out == {"num_tx_h2c_fail": 3, "num_cmd_timeout": 1,
                   "wmm_tx_pending": [0, 0, 800, 5]}


def test_debug_missing_fields_stay_none():
    out = monitor.parse_moal_debug("num_cmd_timeout=0\nwmm_tx_pending[2]:7\n")
    assert out == {"num_tx_h2c_fail": None, "num_cmd_timeout": 0, "wmm_tx_pending": None}


def test_debug_path_follows_logger_adapter_mapping():
    assert monitor.moal_debug_path("mlan0") == "/proc/mwlan/adapter0/mlan0/debug"
    assert monitor.moal_debug_path("mlan1") == "/proc/mwlan/adapter1/mlan1/debug"
    assert monitor.moal_debug_path("eth0") is None


def test_wired_peer_follows_moal_peer_setting():
    assert monitor.wired_peer_iface({"wbridge": {"moal": {"peer": "eth1"}}}) == "eth1"
    assert monitor.wired_peer_iface({"wbridge": {"moal": {"peer": ""}}}) == "eth0"
    assert monitor.wired_peer_iface({"wbridge": {"moal": {"peer": "bad name"}}}) == "eth0"
    assert monitor.wired_peer_iface({"wbridge": []}) == "eth0"
    assert monitor.wired_peer_iface({}) == "eth0"


def test_counter_text_rejects_non_ascii_digits_and_bools():
    assert monitor.to_counter("42") == 42
    assert monitor.to_counter("²") is None
    assert monitor.to_counter(True) is None
    assert monitor.to_counter(-1) is None
    assert monitor.to_counter("-") is None


# ── 초당값 상태 ────────────────────────────────────────────────

def test_rate_uses_real_elapsed_time():
    c = monitor.RateCounter()
    c.update(100, 10.0)
    assert (c.state, monitor.fmt_rate(c)) == ("wait", "wait")
    c.update(250, 11.5)
    assert c.state == "ok" and c.delta == 150
    assert monitor.fmt_rate(c) == "100/s"


def test_valid_zero_is_distinct_from_first_reset_and_failure():
    c = monitor.RateCounter()
    c.update(5, 1.0)
    first = monitor.fmt_rate(c)
    c.update(5, 2.0)
    zero = monitor.fmt_rate(c)
    c.update(1, 3.0)
    reset = monitor.fmt_rate(c)
    c.update(None, 4.0)
    failed = monitor.fmt_rate(c)
    assert (first, zero, reset, failed) == ("wait", "0/s", "reset", "n/a")
    c.update(7, 5.0)
    assert monitor.fmt_rate(c) == "wait"


def test_small_rate_is_not_rounded_to_zero():
    c = monitor.RateCounter()
    c.update(0, 0.0)
    c.update(1, 2.5)
    assert monitor.fmt_rate(c) == "0.4/s"


def test_unchanged_sample_time_holds_previous_rate():
    c = monitor.RateCounter()
    c.update(0, 1.0)
    c.update(90, 1.9)
    c.update(90, 1.9)
    assert (c.state, monitor.fmt_rate(c)) == ("ok", "100/s")


# ── 60초 드롭 이력 ─────────────────────────────────────────────

def test_drop_history_sums_window_and_keeps_last_drop():
    h = monitor.DropHistory(window=60)
    h.observe(0.0)
    h.add(0, 1.0, 1000.0)
    h.add(37, 2.0, 1001.0)
    h.add(5, 30.0, 1029.0)
    text = h.summary(30.0)
    assert text.startswith("42 pkt in last 30s  last drop ")
    assert text.endswith(" +5 pkt")
    assert h.summary(61.5).startswith("42 pkt in last 60s")
    assert h.summary(62.5).startswith("5 pkt in last 60s")
    assert h.summary(91.0).startswith("0 pkt in last 60s")
    assert h.summary(91.0).endswith(" +5 pkt")


def test_drop_history_without_valid_sample_is_unknown():
    assert monitor.DropHistory().summary(10.0) == "n/a"


def test_persistent_qdisc_failure_is_not_a_valid_zero_window():
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    up.sample(0.0, 1000.0, {}, {"dropped": 0, "backlog_pkts": 0}, (None, None), None, None)
    up.sample(1.0, 1001.0, {}, {"dropped": 37, "backlog_pkts": 0}, (None, None), None, None)
    for k in range(70):
        up.sample(2.0 + k, 1002.0 + k, {}, None, (None, None), None, None)
    assert _lines(up, 71.0)["qdisc drops"] == "   qdisc drops: n/a"
    # 복구하면 합계 구간을 그 시점부터 다시 세고, 마지막 드롭 사실은 남긴다
    up.sample(72.0, 1072.0, {}, {"dropped": 40, "backlog_pkts": 0}, (None, None), None, None)
    up.sample(75.0, 1075.0, {}, {"dropped": 40, "backlog_pkts": 0}, (None, None), None, None)
    drops = _lines(up, 75.0)["qdisc drops"]
    assert drops.startswith("   qdisc drops: 0 pkt in last 3s  last drop ")
    assert drops.endswith(" +37 pkt")


def test_qdisc_counter_reset_restarts_window_from_new_baseline():
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    up.sample(0.0, 1000.0, {}, {"dropped": 100, "backlog_pkts": 0}, (None, None), None, None)
    up.sample(1.0, 1001.0, {}, {"dropped": 150, "backlog_pkts": 0}, (None, None), None, None)
    up.sample(2.0, 1002.0, {}, {"dropped": 3, "backlog_pkts": 0}, (None, None), None, None)
    up.sample(4.0, 1004.0, {}, {"dropped": 5, "backlog_pkts": 0}, (None, None), None, None)
    drops = _lines(up, 4.0)["qdisc drops"]
    assert drops.startswith("   qdisc drops: 2 pkt in last 2s  last drop ")
    assert drops.endswith(" +2 pkt")


# ── 업스트림 표본 ──────────────────────────────────────────────

def _bridge(fwd, err, drop, active="1"):
    return {"p2w_fwd": str(fwd), "p2w_err": str(err), "p2w_drop": str(drop), "active": active}


def _fw(tx, retry, fail):
    return {"dot11TransmittedFrameCount": tx, "dot11RetryCount": retry, "dot11FailedCount": fail}


def _lines(up, now):
    return {line.split(":", 1)[0].strip(): line for line in up.lines(now)}


def test_upstream_rows_show_direction_units_and_rates():
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    up.sample(100.0, 5000.0, _bridge(1000, 0, 0), {"dropped": 10, "backlog_pkts": 0},
              (5000, 6_000_000), _fw(900, 50, 1), 4999.5)
    up.sample(101.0, 5001.0, _bridge(3650, 0, 0), {"dropped": 10, "backlog_pkts": 3},
              (7650, 9_975_000), _fw(3500, 170, 1), 5000.4)
    rows = up.lines(101.0)
    assert rows[0] == "[Upstream eth0 -> mlan0]  rates per second  (d: detail)"
    assert rows[1] == " 1 Wired RX  eth0: 2650 pkt/s  31.8 Mbps"
    assert rows[2] == " 2 Bridge p2w: fwd 2650/s  err 0/s  drop 0/s  act=1"
    assert rows[3] == " 3 TX qdisc mlan0: backlog 3 pkt  dropped 0/s"
    assert rows[4] == "   qdisc drops: 0 pkt in last 1s  last drop -"
    assert rows[5] == " 4 FW TX mlan0: tx 2889/s  retry 133/s  fail 0/s"
    assert all(len(row) <= 78 for row in rows)


def test_qdisc_drop_increase_is_counted_and_timestamped():
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    up.sample(10.0, 2000.0, _bridge(0, 0, 0), {"dropped": 100, "backlog_pkts": 0}, (0, 0), {}, None)
    up.sample(11.0, 2001.0, _bridge(10, 702, 0), {"dropped": 802, "backlog_pkts": 255}, (0, 0), {}, None)
    rows = _lines(up, 11.0)
    assert rows["3 TX qdisc mlan0"].endswith("backlog 255 pkt  dropped 702/s")
    assert "err 702/s" in rows["2 Bridge p2w"]
    drops = rows["qdisc drops"]
    assert "702 pkt in last 1s" in drops and drops.endswith(" +702 pkt")


def test_reset_stale_and_unreadable_sources_are_not_zero():
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    up.sample(10.0, 2000.0, _bridge(500, 5, 2), {"dropped": 50, "backlog_pkts": 0},
              (900, 9000), _fw(100, 10, 0), 1999.0)
    # 드라이버 재적재(카운터 감소), qdisc 읽기 실패, link.json 미갱신 8초
    up.sample(11.0, 2007.0, _bridge(3, 0, 0), None, (None, None), _fw(200, 20, 0), 1999.0)
    rows = _lines(up, 11.0)
    assert rows["1 Wired RX  eth0"].endswith("eth0: n/a  n/a")
    assert rows["2 Bridge p2w"] == " 2 Bridge p2w: fwd reset  err reset  drop reset  act=1"
    assert rows["3 TX qdisc mlan0"].endswith("backlog n/a  dropped n/a")
    assert rows["4 FW TX mlan0"].endswith("tx stale  retry stale  fail stale")
    assert "0/s" not in " ".join(rows.values())


def test_fw_rates_use_link_json_mtime_and_hold_between_logger_writes():
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    up.sample(1.0, 100.0, {}, None, (None, None), _fw(0, 0, 0), 99.8)
    up.sample(2.0, 101.0, {}, None, (None, None), _fw(450, 0, 0), 100.7)
    assert _lines(up, 2.0)["4 FW TX mlan0"].startswith(" 4 FW TX mlan0: tx 500/s")
    # 모니터 주기가 로거보다 짧아 같은 link.json 을 다시 읽어도 0 으로 떨어지지 않는다
    up.sample(3.0, 102.0, {}, None, (None, None), _fw(450, 0, 0), 100.7)
    assert _lines(up, 3.0)["4 FW TX mlan0"].startswith(" 4 FW TX mlan0: tx 500/s")


def test_fw_without_mwlan_log_is_unreadable():
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    up.sample(1.0, 100.0, {}, None, (None, None), None, 99.9)
    up.sample(2.0, 101.0, {}, None, (None, None), {"dot11RetryCount": 4}, 100.9)
    assert _lines(up, 2.0)["4 FW TX mlan0"] == " 4 FW TX mlan0: tx n/a  retry wait  fail n/a"


# ── 장애 상세 ──────────────────────────────────────────────────

def test_detail_reads_debug_only_while_open_and_at_refresh_interval():
    calls = []

    def reader(iface):
        calls.append(iface)
        return monitor.parse_moal_debug(DEBUG_BOARD)

    panel = monitor.DetailPanel("mlan0", reader=reader, refresh_sec=5.0)
    assert panel.refresh(0.0, "t0") is False
    panel.toggle()
    assert panel.refresh(1.0, "t1") is True
    assert panel.refresh(3.0, "t3") is False
    assert panel.refresh(6.0, "t6") is True
    panel.toggle()
    assert panel.refresh(20.0, "t20") is False
    assert calls == ["mlan0", "mlan0"]


def test_detail_lines_show_fields_deltas_and_back_key():
    reads = iter([DEBUG_BOARD, DEBUG_BOARD.replace("num_tx_h2c_fail=3", "num_tx_h2c_fail=8")])
    panel = monitor.DetailPanel(
        "mlan0", reader=lambda _i: monitor.parse_moal_debug(next(reads)), refresh_sec=5.0)
    panel.toggle()
    panel.refresh(0.0, "12:00:00")
    panel.refresh(5.0, "12:00:05")
    lines = panel.lines()
    assert lines[0] == "[Detail] mlan0 driver debug, read every 5s  (d: back)"
    assert lines[1].startswith("  BE tx pending (q2): 800 pkt   q0..q3 0/0/800/5")
    assert lines[2] == "  host->card tx fail: 8 (+5 since last read)"
    assert lines[3] == "  FW cmd timeout    : 1 (+0 since last read)"
    assert lines[4] == "  read at 12:00:05"
    assert all(len(line) <= 80 for line in lines)


def test_detail_unreadable_debug_is_reported():
    panel = monitor.DetailPanel("mlan0", reader=lambda _i: None)
    panel.toggle()
    panel.refresh(0.0, "t")
    assert panel.lines()[1] == "  debug n/a: /proc/mwlan/adapter0/mlan0/debug"


# ── compact 화면 ───────────────────────────────────────────────

class _Screen:
    def __init__(self, rows=60):
        self.rows = rows
        self.lines = []

    def clear(self):
        pass

    def getmaxyx(self):
        return self.rows, 80

    def addstr(self, y, _x, value, _attr=0):
        self.lines.append((y, value))

    def refresh(self):
        pass


def _quiet_collectors(monkeypatch):
    monkeypatch.setattr(monitor, "get_temperatures", lambda: {"cpu": "-", "mlan0": "-", "mlan1": "-"})
    monkeypatch.setattr(monitor, "get_cpu_usage", lambda: "-")
    monkeypatch.setattr(monitor, "get_mem_usage", lambda: "-")
    monkeypatch.setattr(monitor, "get_bridge_status", lambda: {
        "effective": "-", "requested": "-", "thermal": "-", "governor": "-"})
    monkeypatch.setattr(monitor, "get_moal_bridge_stats", lambda: {"w2p_fwd": "-"})
    monkeypatch.setattr(monitor, "read_last_lines", lambda *_a: ["summary line"])


def _draw(screen, upstream=None, detail=None):
    wpa = SimpleNamespace(last_scan_time=None, last_down_ms=None,
                          last_assoc_ms=None, last_handshake_ms=None)
    roam = SimpleNamespace(get_display=lambda: None)
    monitor.draw_compact_screen(screen, {}, wpa, roam, "/missing", ip_gw=("-", "-"),
                                upstream=upstream, detail=detail, now=1.0)
    return [text for _y, text in sorted(screen.lines, key=lambda r: r[0])]


def test_compact_screen_places_upstream_before_scan_and_keeps_summary(monkeypatch):
    _quiet_collectors(monkeypatch)
    up = monitor.UpstreamMonitor("mlan0", "eth0")
    texts = _draw(_Screen(), upstream=up)
    head = texts.index("[Upstream eth0 -> mlan0]  rates per second  (d: detail)")
    scan = next(i for i, t in enumerate(texts) if t.startswith("Scan:"))
    bridge = next(i for i, t in enumerate(texts) if t.startswith("Bridge:"))
    assert bridge < head < scan
    assert texts[head + 1].startswith(" 1 Wired RX")
    assert texts[head + 5].startswith(" 4 FW TX")
    assert "[Summary Log]" in texts and "summary line" in texts


def test_compact_screen_without_upstream_is_unchanged(monkeypatch):
    _quiet_collectors(monkeypatch)
    texts = _draw(_Screen())
    assert not any("Upstream" in t for t in texts)
    assert "[Summary Log]" in texts


def test_open_detail_replaces_summary_and_ping(monkeypatch):
    _quiet_collectors(monkeypatch)
    panel = monitor.DetailPanel("mlan0", reader=lambda _i: monitor.parse_moal_debug(DEBUG_BOARD))
    panel.toggle()
    panel.refresh(0.0, "12:00:00")
    texts = _draw(_Screen(), upstream=monitor.UpstreamMonitor("mlan0", "eth0"), detail=panel)
    assert "[Detail] mlan0 driver debug, read every 5s  (d: back)" in texts
    assert "[Summary Log]" not in texts


def test_main_loop_samples_upstream_toggles_detail_and_exits_on_ctrl_c(monkeypatch, tmp_path):
    link = tmp_path / "json" / "mlan0" / "link.json"
    link.parent.mkdir(parents=True)
    link.write_text(json.dumps({"mwlan_log": _fw(10, 1, 0)}))
    _quiet_collectors(monkeypatch)
    monkeypatch.setattr(monitor, "COMPACT_MODE", True)
    monkeypatch.setattr(monitor, "INTERVAL", 0.01)
    monkeypatch.setattr(monitor, "RUNNING", True)
    monkeypatch.setattr(monitor, "load_json", lambda _p: {})
    monkeypatch.setattr(monitor, "is_service_active", lambda _n: False)
    monkeypatch.setattr(monitor, "get_ip_and_gw", lambda _i: ("-", "-"))
    monkeypatch.setattr(monitor, "safe_end_curses", lambda: None)
    qdisc_calls, debug_reads = [], []
    monkeypatch.setattr(monitor, "read_qdisc",
                        lambda i: qdisc_calls.append(i) or {"dropped": 0, "backlog_pkts": 0})
    monkeypatch.setattr(monitor, "read_iface_rx", lambda _i: (1, 1))
    monkeypatch.setattr(monitor, "read_moal_debug",
                        lambda i: debug_reads.append(i) or monitor.parse_moal_debug(DEBUG_BOARD))

    class LoopScreen(_Screen):
        def __init__(self):
            super().__init__()
            self.keys = [ord("d"), None]
            self.timeouts = []

        def timeout(self, ms):
            self.timeouts.append(ms)

        def addstr(self, y, x, value, attr=0):
            # main() 은 루프 예외를 화면에 찍고 재시도한다. 테스트가 멈추지 않게 바로 실패시킨다.
            assert not value.startswith("Error:"), value
            super().addstr(y, x, value, attr)

        def getch(self):
            key = self.keys.pop(0)
            if key is None:
                raise KeyboardInterrupt
            return key

    screen = LoopScreen()
    monitor.main(screen, str(link))
    texts = [text for _y, text in screen.lines]
    assert qdisc_calls == ["mlan0", "mlan0"]
    assert debug_reads == ["mlan0"]
    assert screen.timeouts == [10, 10]
    assert sum(t.startswith("[Upstream eth0 -> mlan0]") for t in texts) == 2
    assert sum(t.startswith("[Detail] mlan0 driver debug") for t in texts) == 1
    assert monitor.RUNNING is False


def test_wait_for_key_uses_interval_timeout():
    seen = {}

    class KeyScreen:
        def timeout(self, ms):
            seen["ms"] = ms

        def getch(self):
            return ord("d")

    assert monitor.wait_for_key(KeyScreen(), 1.5) == ord("d")
    assert seen["ms"] == 1500
    assert ord("d") in monitor.DETAIL_KEYS and ord("D") in monitor.DETAIL_KEYS
