"""`wifi <iface> mon c` 업스트림 진단 지표와 장애 상세 (#577).

tc·moal_bridge 고정값은 2026-12-13 보드 캡처(qdisc mq root, p2w err 702 = qdisc dropped 702)
형식 그대로다. debug 키 형식은 moal_debug.c 의 `%s=%d`·`wmm_tx_pending[%d]:%d` 출력이다.
"""
import json
import os
import sys
from types import SimpleNamespace
from unittest.mock import MagicMock

_curses = sys.modules.setdefault("curses", MagicMock())
if isinstance(_curses, MagicMock):
    # 스텁에는 한 번만 고정한다. monkeypatch 로 넣었다 되돌리면 pytest 9.2 의 undo 가 MagicMock
    # 속성을 지워, 같은 스텁을 쓰는 다음 테스트에서 KEY_RESIZE 가 사라진다.
    _curses.KEY_RESIZE = 410
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import wifi_link_monitor as monitor  # noqa: E402

KEY_RESIZE = monitor.curses.KEY_RESIZE  # 스텁이면 410, 진짜 curses 면 그 값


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
    def __init__(self, rows=60, cols=80):
        self.rows = rows
        self.cols = cols
        self.lines = []
        self.cells = []

    def clear(self):
        pass

    def getmaxyx(self):
        return self.rows, self.cols

    def addstr(self, y, x, value, _attr=0):
        # 실제 curses 처럼 마지막 줄의 마지막 칸에 쓰면 실패한다
        assert not (y == self.rows - 1 and x + len(value) >= self.cols), (y, x, value)
        self.lines.append((y, value))
        self.cells.append((y, x, value))

    def refresh(self):
        pass

    def final_rows(self):
        """실제 화면처럼 칸 단위로 덮어쓴 결과. 덮지 못한 이전 글자도 남는다.

        draw_compact_screen 은 x=1 부터 쓰므로 0번 칸을 떼고 오른쪽 공백을 뗀다."""
        grid = {}
        for y, x, value in self.cells:
            row = grid.setdefault(y, [" "] * self.cols)
            for i, ch in enumerate(value[: self.cols - x]):
                row[x + i] = ch
        return {y: "".join(row)[1:].rstrip() for y, row in grid.items()}


def _quiet_collectors(monkeypatch):
    monkeypatch.setattr(monitor, "get_temperatures", lambda: {"cpu": "-", "mlan0": "-", "mlan1": "-"})
    monkeypatch.setattr(monitor, "get_cpu_usage", lambda: "-")
    monkeypatch.setattr(monitor, "get_mem_usage", lambda: "-")
    monkeypatch.setattr(monitor, "get_bridge_status", lambda: {
        "effective": "-", "requested": "-", "thermal": "-", "governor": "-"})
    monkeypatch.setattr(monitor, "get_moal_bridge_stats", lambda: {"w2p_fwd": "-"})
    monkeypatch.setattr(monitor, "read_last_lines", lambda *_a: ["summary line"])


def _draw(screen, upstream=None, detail=None, irq=None, moal_stats=None, data=None):
    wpa = SimpleNamespace(last_scan_time=None, last_down_ms=None,
                          last_assoc_ms=None, last_handshake_ms=None)
    roam = SimpleNamespace(get_display=lambda: None)
    monitor.draw_compact_screen(screen, data or {}, wpa, roam, "/missing", ip_gw=("-", "-"),
                                irq_tracker=irq, upstream=upstream, detail=detail, now=1.0,
                                moal_stats=moal_stats)
    return [text for _y, text in sorted(screen.lines, key=lambda r: r[0])]


# 브리지 보드의 실제 조건: MoalBr 두 줄과 IRQ 줄이 모두 나온다(24행에서 Summary 가 밀려난 조건)
_MOAL_FULL = {k: "1" for k in ("w2p_fwd", "w2p_drop", "w2p_err", "w2p_oom", "w2p_qlen",
                               "p2w_fwd", "p2w_drop", "p2w_err", "p2w_oom", "p2w_qlen", "active")}
_IRQ = SimpleNamespace(wlan_name="mlan0", prev_wlan=1, delta_wlan=1, avg_wlan=1, eth_name="eth0",
                       prev_eth_data=1, delta_eth_data=1, avg_eth_data=1,
                       prev_eth_err=0, delta_eth_err=0)


# ChUtil 줄도 나오게 채널 점유율을 넣는다
_CHUTIL_DATA = {"info": {"freq": 5180},
                "channel_info": {"5180": {"busy_time_ms": 5, "active_time_ms": 10, "noise": -90}}}


def _board_draw(screen, detail=None):
    return _draw(screen, upstream=monitor.UpstreamMonitor("mlan0", "eth0"), detail=detail,
                 irq=_IRQ, moal_stats=_MOAL_FULL, data=_CHUTIL_DATA)


def _row_starting(screen, prefix):
    rows = [y for y, text in screen.final_rows().items() if text.startswith(prefix)]
    assert len(rows) == 1, (prefix, screen.final_rows())
    return rows[0]


def _open_panel(reads=None, read_now=True):
    def reader(iface):
        if reads is not None:
            reads.append(iface)
        return monitor.parse_moal_debug(DEBUG_BOARD)
    panel = monitor.DetailPanel("mlan0", reader=reader)
    panel.toggle()
    if read_now:
        panel.refresh(0.0, "12:00:00")
    return panel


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


def test_detail_rows_constant_covers_every_panel_state():
    closed = monitor.DetailPanel("mlan0", reader=lambda _i: None)
    closed.toggle()
    closed.refresh(0.0, "t")
    assert len(_open_panel().lines()) == monitor.DetailPanel.ROWS
    assert len(closed.lines()) <= monitor.DetailPanel.ROWS


def test_open_detail_is_fully_visible_on_80x24_bridge_board(monkeypatch):
    # #578 리뷰: 24행에서는 상세 시작 줄이 24 로 밀려 한 줄도 보이지 않았다
    _quiet_collectors(monkeypatch)
    panel = _open_panel()
    screen = _Screen(rows=24)
    _board_draw(screen, detail=panel)
    rows = screen.final_rows()
    want = panel.lines()
    starts = [y for y, text in rows.items() if text.startswith("[Detail] mlan0 driver debug")]
    assert len(starts) == 1
    start = starts[0]
    assert start + len(want) - 1 <= 24 - 2  # 마지막 줄은 비워 둔 채로 다 보인다
    assert [rows[start + i] for i in range(len(want))] == want
    assert panel.visible is True
    # 링크·보드 줄(IRQ 까지)은 덮지 않는다
    irq_row = next(y for y, text in rows.items() if text.startswith("IRQ:"))
    assert irq_row < start


def test_open_detail_on_too_small_terminal_shows_note_and_stops_debug_reads(monkeypatch):
    _quiet_collectors(monkeypatch)
    reads = []
    panel = _open_panel(reads, read_now=False)  # d 를 막 누른 상태: 아직 읽지 않았다
    screen = _Screen(rows=14)
    _board_draw(screen, detail=panel)
    notes = [t for t in screen.final_rows().values() if t.startswith("[Detail] terminal too small")]
    assert len(notes) == 1 and "have 14" in notes[0]
    assert panel.visible is False and reads == []
    assert panel.refresh(100.0, "t") is False and reads == []
    # 터미널을 키우면 그 프레임에서 읽고 값이 바로 보인다(debug n/a 가 아니다)
    big = _Screen(rows=40)
    _board_draw(big, detail=panel)
    assert panel.visible is True and reads == ["mlan0"]
    shown = big.final_rows().values()
    assert any(t.startswith("  BE tx pending (q2): 800") for t in shown), list(shown)
    assert not any("debug n/a" in t for t in shown)


def test_summary_collapses_to_one_line_when_it_does_not_fit(monkeypatch):
    _quiet_collectors(monkeypatch)
    screen = _Screen(rows=24)
    texts = _board_draw(screen)
    assert "[Summary Log]" not in texts and "summary line" not in texts
    row = _row_starting(screen, "[Summary Log] hidden: terminal too small, need ")
    assert row == 23  # ChUtil·MoalBr·IRQ 가 다 나오는 보드에서는 마지막 줄(구분선 자리)이다
    note = screen.final_rows()[row]
    assert "ChUtil" in screen.final_rows()[7] and note.endswith("have 24")
    need = int(note.split("need ")[1].split(" rows")[0])
    # 안내가 말한 행 수면 Summary 가 다시 나온다
    full = _board_draw(_Screen(rows=need))
    assert "[Summary Log]" in full and "summary line" in full


def test_summary_note_moves_to_last_row_when_its_separator_is_off_screen(monkeypatch):
    # 실제 curses PTY 16행에서 구분선이 화면 밖이라 안내가 아예 그려지지 않았다
    _quiet_collectors(monkeypatch)
    screen = _Screen(rows=20)
    _board_draw(screen)
    row = _row_starting(screen, "[Summary Log] hidden: terminal too small")
    assert row == 19 and screen.final_rows()[row].endswith("have 20")


def test_bottom_right_cell_is_left_empty_on_narrow_terminal(monkeypatch):
    _quiet_collectors(monkeypatch)
    screen = _Screen(rows=24, cols=50)  # 안내 문구가 50칸보다 길다
    _board_draw(screen)  # _Screen.addstr 가 마지막 칸 쓰기를 실패로 잡는다
    assert _row_starting(screen, "[Summary Log] hidden") == 23


def _run_main(monkeypatch, tmp_path, keys, rows=60):
    """compact main() 을 keys 순서로 돌린다. None 은 Ctrl-C. 호출 기록을 돌려준다."""
    link = tmp_path / "json" / "mlan0" / "link.json"
    link.parent.mkdir(parents=True)
    link.write_text(json.dumps({"mwlan_log": _fw(10, 1, 0)}))
    _quiet_collectors(monkeypatch)
    calls = SimpleNamespace(qdisc=[], moal=[], debug=[])
    monkeypatch.setattr(monitor, "get_moal_bridge_stats",
                        lambda: calls.moal.append(1) or dict(_MOAL_FULL))
    monkeypatch.setattr(monitor, "COMPACT_MODE", True)
    # 가짜 getch 는 바로 돌아오므로 실제로 기다리지 않는다. 충분히 길게 잡아 첫 대기가 남은 시간
    # 0 으로 건너뛰는 일이 없게 한다.
    monkeypatch.setattr(monitor, "INTERVAL", 5.0)
    monkeypatch.setattr(monitor, "RUNNING", True)
    monkeypatch.setattr(monitor, "load_json", lambda _p: {})
    monkeypatch.setattr(monitor, "is_service_active", lambda _n: False)
    monkeypatch.setattr(monitor, "get_ip_and_gw", lambda _i: ("-", "-"))
    monkeypatch.setattr(monitor, "safe_end_curses", lambda: None)
    monkeypatch.setattr(monitor, "read_qdisc",
                        lambda i: calls.qdisc.append(i) or {"dropped": 0, "backlog_pkts": 0})
    monkeypatch.setattr(monitor, "read_iface_rx", lambda _i: (1, 1))
    monkeypatch.setattr(monitor, "read_moal_debug",
                        lambda i: calls.debug.append(i) or monitor.parse_moal_debug(DEBUG_BOARD))

    class LoopScreen(_Screen):
        def __init__(self):
            super().__init__(rows=rows)
            self.keys = list(keys)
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
    return screen, calls


def test_main_loop_samples_upstream_toggles_detail_and_exits_on_ctrl_c(monkeypatch, tmp_path):
    screen, calls = _run_main(monkeypatch, tmp_path, [ord("d"), None])
    texts = [text for _y, text in screen.lines]
    # d 는 화면만 다시 그린다. 표본(qdisc·브리지 stats)은 한 주기에 한 번이다.
    assert calls.qdisc == ["mlan0"]
    assert calls.moal == [1]
    assert calls.debug == ["mlan0"]
    # 두 번째 대기는 새 INTERVAL 이 아니라 같은 주기의 남은 시간이다
    assert len(screen.timeouts) == 2
    assert 4000 < screen.timeouts[0] <= 5000 and screen.timeouts[1] <= screen.timeouts[0]
    assert sum(t.startswith("[Upstream eth0 -> mlan0]") for t in texts) == 2
    assert sum(t.startswith("[Detail] mlan0 driver debug") for t in texts) == 1
    assert monitor.RUNNING is False


def test_main_loop_d_on_too_small_terminal_never_reads_debug(monkeypatch, tmp_path):
    # #578 최종 리뷰: toggle 뒤 그리기 전에 refresh 가 먼저 돌아 작은 화면에서도 1회 읽었다
    screen, calls = _run_main(monkeypatch, tmp_path, [ord("d"), None], rows=14)
    assert calls.debug == []
    notes = [t for _y, t in screen.lines if t.startswith("[Detail] terminal too small")]
    assert len(notes) == 1 and "have 14" in notes[0]


def test_main_loop_redraws_on_resize_without_resampling(monkeypatch, tmp_path):
    screen, calls = _run_main(monkeypatch, tmp_path, [KEY_RESIZE, ord("x"), None])
    texts = [text for _y, text in screen.lines]
    assert calls.qdisc == ["mlan0"] and calls.moal == [1] and calls.debug == []
    assert sum(t.startswith("[Upstream eth0 -> mlan0]") for t in texts) == 2  # 처음 + 크기 변경
    assert len(screen.timeouts) == 3  # 크기 변경 뒤에도 같은 주기의 남은 시간을 기다린다


class _KeyScreen:
    def __init__(self, keys):
        self.keys = list(keys)
        self.timeouts = []

    def timeout(self, ms):
        self.timeouts.append(ms)

    def getch(self):
        return self.keys.pop(0)


def _clock(*values):
    it = iter(values)
    return lambda: next(it)


def test_wait_for_key_uses_interval_timeout():
    screen = _KeyScreen([ord("d")])
    assert monitor.wait_for_key(screen, 1.5, clock=_clock(0.0, 0.0)) == ord("d")
    assert screen.timeouts == [1500]
    assert ord("d") in monitor.DETAIL_KEYS and ord("D") in monitor.DETAIL_KEYS


def test_wait_for_key_ignores_other_keys_for_the_rest_of_the_interval():
    # 다른 키(여기서는 x 와 KEY_RESIZE 값 410)는 버리고 남은 시간만큼 다시 기다린다
    screen = _KeyScreen([ord("x"), 410, -1])
    assert monitor.wait_for_key(screen, 1.0, clock=_clock(0.0, 0.0, 0.4, 1.0)) == -1
    assert screen.timeouts == [1000, 600, 0]
    screen = _KeyScreen([ord("x"), ord("D")])
    assert monitor.wait_for_key(screen, 1.0, clock=_clock(0.0, 0.0, 0.5)) == ord("D")
    assert screen.timeouts == [1000, 500]


def test_wait_for_key_still_checks_pending_key_after_deadline():
    # 주기 작업이 INTERVAL 을 넘기면 남은 시간이 0 이하다. 그래도 들어온 d 는 받는다.
    screen = _KeyScreen([ord("d")])
    assert monitor.wait_for_key(screen, 0.005, clock=_clock(0.0, 0.02)) == ord("d")
    assert screen.timeouts == [0]
    screen = _KeyScreen([ord("x")])
    assert monitor.wait_for_key(screen, 0.005, clock=_clock(0.0, 0.02)) == -1


def test_wait_for_key_without_wanted_keys_only_times_out():
    screen = _KeyScreen([ord("d"), -1])
    assert monitor.wait_for_key(screen, 1.0, wanted=(), clock=_clock(0.0, 0.0, 0.2)) == -1
    assert screen.timeouts == [1000, 800]


# ChUtil 은 운용 채널 행만 쓴다(#580). 스캔 표에 운용 채널이 없으면 다른 채널 행으로 대체하지 않는다.
_ROW_5180 = {"noise": -95, "active_time_ms": 50, "busy_time_ms": 50}
_ROW_5240 = {"noise": -96, "active_time_ms": 100, "busy_time_ms": 25}


def _chutil_row(monkeypatch, data):
    _quiet_collectors(monkeypatch)
    screen = _Screen()
    _draw(screen, data=data)
    rows = [text for text in screen.final_rows().values() if text.startswith("ChUtil:")]
    assert len(rows) == 1, screen.final_rows()
    return rows[0]


def test_chutil_does_not_borrow_another_channel_row(monkeypatch):
    # 보드 실측 꼴: 5240 연결 중 survey 에 5500 한 행만 남고 survey_in_use 가 없다
    data = {"info": {"freq": 5240},
            "channel_info": {"5500": {"noise": -92, "active_time_ms": 146, "busy_time_ms": 0}}}
    assert _chutil_row(monkeypatch, data) == \
        "ChUtil: @5240MHz n/a  (current channel not in last scan survey)"


def test_chutil_matches_operating_channel_among_many_rows(monkeypatch):
    data = {"info": {"freq": 5240}, "channel_info": {"5180": _ROW_5180, "5240": _ROW_5240}}
    assert _chutil_row(monkeypatch, data) == "ChUtil: @5240MHz busy 25%  noise -96dBm"


def test_chutil_uses_survey_in_use_when_info_freq_is_missing(monkeypatch):
    data = {"info": {}, "channel_info": {"5180": _ROW_5180, "5240": _ROW_5240},
            "survey_in_use": {"freq": 5240, "active_time_ms": 100, "busy_time_ms": 25, "mono_ms": 1}}
    assert _chutil_row(monkeypatch, data) == "ChUtil: @5240MHz busy 25%  noise -96dBm"


def test_chutil_without_operating_channel_hint_is_not_the_first_row(monkeypatch):
    # 첫 행(5180)에 값이 있어도 운용 채널을 알 수 없으면 그 행을 쓰지 않는다
    data = {"info": {}, "channel_info": {"5180": _ROW_5180, "5240": _ROW_5240}}
    assert _chutil_row(monkeypatch, data) == "ChUtil: n/a  (current channel unknown)"
