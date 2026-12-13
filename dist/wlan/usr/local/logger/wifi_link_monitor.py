import json
import time
import curses
import os
import argparse
import sys
import signal
import subprocess
import re
from collections import deque
from datetime import datetime
from unicodedata import east_asian_width

INTERVAL = 1.0
FILE_PATH = None
RUNNING = True
COMPACT_MODE = False
SUMMARY_PATH = "/var/log/cantops/summary/summary.log"
SUMMARY_LINES = 5
PING_LINES = 5
ROAM_DISPLAY_SEC = 5
CONF_PATH = "/usr/local/etc/wifi_init_conf.json"
# Upstream diagnostics (#577)
UPSTREAM_STALE_SEC = 5.0      # link.json 이 이 시간 넘게 안 바뀌면 FW 초당값은 stale
QDISC_DROP_WINDOW_SEC = 60.0  # 최근 qdisc 드롭 합계 구간
DETAIL_REFRESH_SEC = 5.0      # 드라이버 debug 읽기 간격 (읽을 때마다 dmesg 에 오류가 남을 수 있음)
DETAIL_KEYS = (ord("d"), ord("D"))
_IFNAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,15}$")

def signal_handler(signum, frame):
    global RUNNING
    RUNNING = False

def safe_end_curses():
    """curses 화면을 정상 종료"""
    try:
        curses.nocbreak()
        curses.echo()
        curses.endwin()
    except Exception:
        pass

def load_json(filepath):
    try:
        with open(filepath, "r") as f:
            return json.load(f)
    except:
        return {}


def load_json_stamped(filepath):
    """JSON 과 같은 열린 파일의 mtime 을 함께 반환한다.

    link.json 은 tmp+rename 으로 교체되므로 fd 의 fstat 시각이 읽은 내용의 작성 시각이다.
    'date' 필드는 1초 해상도라 초당값 분모로 쓰지 않는다. 실패 시 ({}, None).
    """
    try:
        with open(filepath, "r") as f:
            mtime = os.fstat(f.fileno()).st_mtime
            return json.load(f), mtime
    except Exception:
        return {}, None


# ── Compact 모드 유틸 함수/클래스 ──────────────────────────────

def is_service_active(name):
    """systemd 서비스가 active 상태인지 확인"""
    try:
        result = subprocess.run(
            ["systemctl", "is-active", name],
            capture_output=True, text=True, timeout=2
        )
        return result.stdout.strip() == "active"
    except Exception:
        return False


def get_bridge_status():
    """wbridge 모드, thermal state, cpufreq governor 조회"""
    status = {"effective": "-", "requested": "-", "thermal": "-", "governor": "-"}
    try:
        with open("/run/wbridge.effective.json", "r") as f:
            ej = json.load(f)
        status["effective"] = ej.get("profile_effective", "-")
        status["requested"] = ej.get("mode_requested", "-")
        status["thermal"] = ej.get("thermal_state", "-")
    except Exception:
        pass
    try:
        with open("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "r") as f:
            status["governor"] = f.read().strip()
    except Exception:
        pass
    return status


def get_moal_bridge_stats():
    """/sys/kernel/moal_bridge/stats (driver-level L2 bridge) 파싱.
    Returns per-direction fields (w2p_*, p2w_*) + active. 노드/파싱 실패 시 '-'."""
    directions = ("w2p", "p2w")
    metrics = ("fwd", "drop", "err", "oom", "qlen")
    out = {f"{d}_{m}": "-" for d in directions for m in metrics}
    out["active"] = "-"
    try:
        with open("/sys/kernel/moal_bridge/stats", "r") as f:
            txt = f.read()
    except Exception:
        return out
    try:
        for line in txt.splitlines():
            line = line.strip()
            for d in directions:
                if line.startswith(d + " "):
                    for kv in line.split()[1:]:
                        k, _, v = kv.partition("=")
                        if k in metrics:
                            out[f"{d}_{k}"] = v
                    break
            if line.startswith("active="):
                for kv in line.split():
                    k, _, v = kv.partition("=")
                    if k == "active":
                        out["active"] = v
    except Exception:
        pass
    return out


# ── 업스트림 진단 (#577): 유선 RX → 브리지 p2w → 무선 qdisc → FW TX ──

def to_counter(value):
    """누적 카운터 값을 int 로. 없거나 형식이 다르면 None (유효한 0 과 구별)."""
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value if value >= 0 else None
    if isinstance(value, str) and value.isascii() and value.isdigit():
        return int(value)
    return None


def wired_peer_iface(conf):
    """moal 브리지의 유선 peer. wifi_init.sh 와 같이 유효한 wbridge.moal.peer, 아니면 eth0."""
    wb = conf.get("wbridge") if isinstance(conf, dict) else None
    moal = wb.get("moal") if isinstance(wb, dict) else None
    peer = moal.get("peer") if isinstance(moal, dict) else None
    if isinstance(peer, str) and _IFNAME_RE.match(peer):
        return peer
    return "eth0"


def read_iface_rx(iface):
    """sysfs 의 netdev 누적 RX (packets, bytes). 실패 시 (None, None)."""
    base = f"/sys/class/net/{iface}/statistics/"
    try:
        with open(base + "rx_packets", "r") as f:
            pkts = to_counter(f.read().strip())
        with open(base + "rx_bytes", "r") as f:
            nbytes = to_counter(f.read().strip())
    except Exception:
        return None, None
    return pkts, nbytes


_TC_DROPPED_RE = re.compile(r"\(dropped (\d+),")
_TC_BACKLOG_RE = re.compile(r"backlog \S+ (\d+)p")


def parse_tc_qdisc(text):
    """`tc -s qdisc show dev X` 의 root qdisc backlog(패킷)·누적 dropped.

    mq root 는 자식 큐의 합을 보여 준다. root 항목이 없거나 형식이 다르면 None.
    """
    if not isinstance(text, str):
        return None
    block, found = [], False
    for line in text.splitlines():
        if line.startswith("qdisc "):
            if found:
                break
            found = " root" in line
        if found:
            block.append(line)
    if not found:
        return None
    body = "\n".join(block)
    dropped = _TC_DROPPED_RE.search(body)
    backlog = _TC_BACKLOG_RE.search(body)
    if not dropped or not backlog:
        return None
    return {"dropped": int(dropped.group(1)), "backlog_pkts": int(backlog.group(1))}


def read_qdisc(iface):
    """무선 송신 qdisc 통계. tc 실패·형식 불일치는 None."""
    try:
        res = subprocess.run(["tc", "-s", "qdisc", "show", "dev", iface],
                             capture_output=True, text=True, timeout=2)
    except Exception:
        return None
    if res.returncode != 0:
        return None
    return parse_tc_qdisc(res.stdout)


def moal_debug_path(iface):
    """wifi_logger_link.py 의 adapter 매핑과 같은 /proc/mwlan debug 경로."""
    adapter = {"mlan0": "adapter0", "mlan1": "adapter1"}.get(iface)
    return f"/proc/mwlan/{adapter}/{iface}/debug" if adapter else None


_DBG_KV_RE = re.compile(r"^(num_tx_h2c_fail|num_cmd_timeout)=(\d+)$")
_DBG_WMM_RE = re.compile(r"^wmm_tx_pending\[([0-3])\]:(-?\d+)$")


def parse_moal_debug(text):
    """moal debug 의 num_tx_h2c_fail·num_cmd_timeout(누적)과 wmm_tx_pending[0..3](현재값)."""
    out = {"num_tx_h2c_fail": None, "num_cmd_timeout": None, "wmm_tx_pending": None}
    if not isinstance(text, str):
        return out
    pending = {}
    for line in text.splitlines():
        line = line.strip()
        m = _DBG_KV_RE.match(line)
        if m:
            out[m.group(1)] = int(m.group(2))
            continue
        m = _DBG_WMM_RE.match(line)
        if m:
            pending[int(m.group(1))] = int(m.group(2))
    if len(pending) == 4:
        out["wmm_tx_pending"] = [pending[i] for i in range(4)]
    return out


def read_moal_debug(iface):
    """드라이버 debug 를 읽어 파싱. 읽을 때마다 드라이버 상태 검사가 돌아 타임아웃이 기록된
    상태에서는 dmesg 에 오류 줄이 남으므로 상세 화면에서만, DETAIL_REFRESH_SEC 간격으로 부른다."""
    path = moal_debug_path(iface)
    if not path:
        return None
    try:
        with open(path, "r") as f:
            text = f.read()
    except Exception:
        return None
    return parse_moal_debug(text)


class RateCounter:
    """누적 카운터 → 초당값. 상태: wait(첫 표본)·ok·reset(감소)·n/a(읽기 실패).

    분모는 표본 시각의 실제 차이다. 시각이 그대로면(원본 미갱신) 직전 상태를 유지한다.
    """

    def __init__(self):
        self.prev = None
        self.state = "wait"
        self.rate = None
        self.delta = None

    def update(self, value, t):
        if value is None or t is None:
            self.prev, self.state, self.rate, self.delta = None, "n/a", None, None
            return
        if self.prev is None:
            self.prev, self.state, self.rate, self.delta = (value, t), "wait", None, None
            return
        prev_value, prev_t = self.prev
        if t <= prev_t:
            return
        if value < prev_value:
            self.prev, self.state, self.rate, self.delta = (value, t), "reset", None, None
            return
        self.delta = value - prev_value
        self.rate = self.delta / (t - prev_t)
        self.state = "ok"
        self.prev = (value, t)


def fmt_rate(counter, unit="/s", scale=1.0, digits=None):
    """초당값 표시. 0 은 변화 없음, 10 미만은 소수 1자리(0.4/s 가 0 으로 보이지 않게).
    digits 를 주면 그 자릿수로 고정한다(Mbps)."""
    if counter.state != "ok":
        return counter.state
    value = counter.rate * scale
    if value == 0:
        return f"0{unit}"
    if digits is None:
        digits = 0 if value >= 10 else 1
    return f"{value:.{digits}f}{unit}"


class DropHistory:
    """최근 window 초의 qdisc 드롭 합계와 마지막 드롭 증가 시각·건수."""

    def __init__(self, window=QDISC_DROP_WINDOW_SEC):
        self.window = window
        self.events = deque()
        self.first_t = None
        self.last_wall = None
        self.last_count = None

    def observe(self, t):
        if self.first_t is None:
            self.first_t = t

    def gap(self):
        """읽기 실패·카운터 리셋: 그 사이 드롭을 알 수 없으므로 합계 구간을 비우고 다시 센다.
        마지막 드롭 시각·건수는 이미 관측한 사실이라 유지한다."""
        self.events.clear()
        self.first_t = None

    def add(self, delta, t, wall):
        self.observe(t)
        if delta and delta > 0:
            self.events.append((t, delta))
            self.last_wall, self.last_count = wall, delta
        self._prune(t)

    def _prune(self, t):
        while self.events and t - self.events[0][0] > self.window:
            self.events.popleft()

    def summary(self, t):
        if self.first_t is None:
            return "n/a"
        self._prune(t)
        total = sum(n for _, n in self.events)
        covered = int(min(self.window, t - self.first_t))
        last = "-"
        if self.last_wall is not None:
            last = f"{time.strftime('%H:%M:%S', time.localtime(self.last_wall))} +{self.last_count} pkt"
        return f"{total} pkt in last {covered}s  last drop {last}"


class UpstreamMonitor:
    """업스트림 단계별 초당값. 모니터가 도는 동안 갱신 주기마다 sample() 한다."""

    FW_KEYS = (("tx", "dot11TransmittedFrameCount"),
               ("retry", "dot11RetryCount"),
               ("fail", "dot11FailedCount"))

    def __init__(self, wlan_iface, peer_iface):
        self.wlan = wlan_iface
        self.peer = peer_iface
        self.rx_pkts = RateCounter()
        self.rx_bytes = RateCounter()
        self.p2w = {k: RateCounter() for k in ("fwd", "err", "drop")}
        self.bridge_active = "-"
        self.backlog = None
        self.qdrop = RateCounter()
        self.drops = DropHistory()
        self.fw = {k: RateCounter() for k, _ in self.FW_KEYS}
        self.fw_stale = False

    def sample(self, now, wall, bridge, qdisc, rx, mwlan_log, json_mtime):
        """now=monotonic, wall=time.time(). FW 카운터는 link.json mtime 을 표본 시각으로 쓴다."""
        pkts, nbytes = rx
        self.rx_pkts.update(pkts, now)
        self.rx_bytes.update(nbytes, now)
        bridge = bridge if isinstance(bridge, dict) else {}
        for key, counter in self.p2w.items():
            counter.update(to_counter(bridge.get(f"p2w_{key}")), now)
        self.bridge_active = bridge.get("active", "-")
        if qdisc:
            self.backlog = qdisc["backlog_pkts"]
            self.qdrop.update(qdisc["dropped"], now)
        else:
            self.backlog = None
            self.qdrop.update(None, now)
        if self.qdrop.state == "ok":
            self.drops.add(self.qdrop.delta, now, wall)
        elif self.qdrop.state == "wait":
            self.drops.observe(now)
        else:
            # n/a 는 실패가 이어지는 동안 합계를 n/a 로, reset 은 새 기준점부터 다시 센다
            self.drops.gap()
            if self.qdrop.state == "reset":
                self.drops.observe(now)
        log = mwlan_log if isinstance(mwlan_log, dict) else {}
        for key, field in self.FW_KEYS:
            value = to_counter(log.get(field)) if json_mtime is not None else None
            self.fw[key].update(value, json_mtime)
        self.fw_stale = json_mtime is not None and wall - json_mtime > UPSTREAM_STALE_SEC

    def lines(self, now):
        def fw(key):
            return "stale" if self.fw_stale else fmt_rate(self.fw[key])
        backlog = f"{self.backlog} pkt" if self.backlog is not None else "n/a"
        return [
            f"[Upstream {self.peer} -> {self.wlan}]  rates per second  (d: detail)",
            f" 1 Wired RX  {self.peer}: {fmt_rate(self.rx_pkts, ' pkt/s')}"
            f"  {fmt_rate(self.rx_bytes, ' Mbps', 8 / 1e6, digits=1)}",
            f" 2 Bridge p2w: fwd {fmt_rate(self.p2w['fwd'])}  err {fmt_rate(self.p2w['err'])}"
            f"  drop {fmt_rate(self.p2w['drop'])}  act={self.bridge_active}",
            f" 3 TX qdisc {self.wlan}: backlog {backlog}  dropped {fmt_rate(self.qdrop)}",
            f"   qdisc drops: {self.drops.summary(now)}",
            f" 4 FW TX {self.wlan}: tx {fw('tx')}  retry {fw('retry')}  fail {fw('fail')}",
        ]


class DetailPanel:
    """d 키로 여닫는 장애 상세. 열려 있고 화면에 보일 때만 refresh_sec 간격으로 드라이버 debug 를 읽는다."""

    ROWS = 5  # lines() 의 최대 줄 수. 화면 배치는 데이터 유무와 무관하게 이 값으로 정한다.

    def __init__(self, iface, reader=None, refresh_sec=DETAIL_REFRESH_SEC):
        self.iface = iface
        self.reader = reader
        self.refresh_sec = refresh_sec
        self.open = False
        self.visible = True  # 화면이 패널을 다 담지 못하면 draw_compact_screen 이 False 로 둔다
        self.data = None
        self.prev = None
        self.last_read = None
        self.read_at = None

    def toggle(self):
        self.open = not self.open
        if self.open:
            self.data = self.prev = self.last_read = self.read_at = None

    def refresh(self, now, clock):
        """읽었으면 True. clock 은 화면에 보일 읽은 시각 문자열."""
        if not self.open or not self.visible:
            # 보이지 않는 상세 때문에 debug 를 읽어 dmesg 에 오류 줄을 남기지 않는다
            return False
        if self.last_read is not None and now - self.last_read < self.refresh_sec:
            return False
        self.prev = self.data
        self.data = (self.reader or read_moal_debug)(self.iface)
        self.last_read, self.read_at = now, clock
        return True

    def lines(self):
        out = [f"[Detail] {self.iface} driver debug, read every "
               f"{self.refresh_sec:g}s  (d: back)"]
        if self.data is None:
            path = moal_debug_path(self.iface) or "no debug file for this iface"
            out.append(f"  debug n/a: {path}")
            return out

        def total(key):
            cur = self.data.get(key)
            if cur is None:
                return "n/a"
            old = self.prev.get(key) if isinstance(self.prev, dict) else None
            if old is None or cur < old:
                return str(cur)
            return f"{cur} (+{cur - old} since last read)"

        wmm = self.data.get("wmm_tx_pending")
        if wmm:
            out.append(f"  BE tx pending (q2): {wmm[2]} pkt   q0..q3 {'/'.join(map(str, wmm))}"
                       "  (q2=BE in default WMM order)")
        else:
            out.append("  BE tx pending (q2): n/a")
        out.append(f"  host->card tx fail: {total('num_tx_h2c_fail')}")
        out.append(f"  FW cmd timeout    : {total('num_cmd_timeout')}")
        out.append(f"  read at {self.read_at}")
        return out


def wait_for_key(stdscr, interval, wanted=DETAIL_KEYS, clock=time.monotonic):
    """interval 초까지 wanted 키를 기다린다. 받은 키 코드, 시간이 다 되면 -1.

    다른 키(KEY_RESIZE 포함)는 버리고 남은 시간만큼 다시 기다린다. 키 입력이 표본 주기를
    당기면 IRQ 초당값이 작게 나오고 키 반복 속도만큼 tc 가 실행되기 때문이다."""
    deadline = clock() + interval
    while True:
        remaining = deadline - clock()
        if remaining <= 0:
            # 주기 작업이 INTERVAL 을 넘겨도 이미 들어온 키는 한 번 확인한다(d·창 크기 변경 유실 방지)
            stdscr.timeout(0)
            key = stdscr.getch()
            return key if key in wanted else -1
        stdscr.timeout(max(1, int(remaining * 1000)))
        key = stdscr.getch()
        if key == -1 or key in wanted:
            return key


def get_temperatures():
    """CPU / mlan0 / mlan1 온도 (°C 정수)"""
    temps = {"cpu": "-", "mlan0": "-", "mlan1": "-"}
    try:
        with open("/sys/devices/virtual/thermal/thermal_zone0/temp", "r") as f:
            temps["cpu"] = str(int(f.read().strip()) // 1000)
    except Exception:
        pass
    for iface in ("mlan0", "mlan1"):
        try:
            out = subprocess.check_output(
                ["mlanutl", iface, "get_sensor_temp"],
                timeout=2, stderr=subprocess.DEVNULL
            ).decode()
            m = re.search(r"[\s=]+(\d+(?:\.\d+)?)\s*C", out)
            if m:
                temps[iface] = str(int(float(m.group(1))))
        except Exception:
            pass
    return temps


def get_ip_and_gw(iface):
    """인터페이스의 IP 주소와 기본 게이트웨이 조회"""
    ip_addr, gw = "-", "-"
    try:
        out = subprocess.check_output(
            ["ip", "-4", "addr", "show", iface],
            timeout=2, stderr=subprocess.DEVNULL
        ).decode()
        m = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)", out)
        if m:
            ip_addr = m.group(1)
    except Exception:
        pass
    try:
        out = subprocess.check_output(
            ["ip", "-4", "route", "show", "default", "dev", iface],
            timeout=2, stderr=subprocess.DEVNULL
        ).decode()
        m = re.search(r"via\s+(\d+\.\d+\.\d+\.\d+)", out)
        if m:
            gw = m.group(1)
    except Exception:
        pass
    return ip_addr, gw


_prev_cpu = None

def get_cpu_usage():
    """/proc/stat 기반 CPU 사용률 (%)"""
    global _prev_cpu
    try:
        with open("/proc/stat", "r") as f:
            line = f.readline()
        vals = [int(x) for x in line.split()[1:]]
        idle = vals[3] + vals[4]
        total = sum(vals)
        if _prev_cpu is None:
            _prev_cpu = (idle, total)
            return "-"
        prev_idle, prev_total = _prev_cpu
        _prev_cpu = (idle, total)
        d_idle = idle - prev_idle
        d_total = total - prev_total
        if d_total == 0:
            return "0"
        return str(round((1 - d_idle / d_total) * 100))
    except Exception:
        return "-"


def get_mem_usage():
    """/proc/meminfo 기반 메모리 사용률 (%)"""
    try:
        info = {}
        with open("/proc/meminfo", "r") as f:
            for line in f:
                parts = line.split()
                if parts[0] in ("MemTotal:", "MemAvailable:"):
                    info[parts[0]] = int(parts[1])
                if len(info) == 2:
                    break
        total = info["MemTotal:"]
        avail = info["MemAvailable:"]
        return str(round((1 - avail / total) * 100))
    except Exception:
        return "-"


def read_last_lines(filepath, n=5):
    """파일 마지막 N줄 반환"""
    try:
        with open(filepath, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            read_size = min(size, 4096)
            f.seek(size - read_size)
            data = f.read().decode("utf-8", errors="replace")
        lines = data.strip().split("\n")
        return lines[-n:]
    except Exception:
        return []


class WpaEventTracker:
    """wpa.log tail 파싱: 재연결 지연을 3구간(끊김/연결시도/4-Way)으로 분해 추적"""

    def __init__(self, wpa_log_path):
        self.path = wpa_log_path
        self.last_pos = 0
        self.last_scan_time = None
        # 재연결 지연 3구간 (각 구간 ms). 합 = DISCONNECTED→CONNECTED 전체 outage
        self.last_down_ms = None       # 실제 끊긴시간: DISCONNECTED → Trying to associate (down+scan)
        self.last_assoc_ms = None      # 연결 시도: Trying to associate → 4-Way 시작 (auth+assoc)
        self.last_handshake_ms = None  # 4-Way 구간: RX msg 1 of 4-Way → CONNECTED
        self._disc_ts = None           # 이번 cycle 첫 CTRL-EVENT-DISCONNECTED 시각
        self._roam_start = None        # 직전 "Trying to associate" 시각
        self._hs_start = None          # 직전 "WPA: RX message 1 of 4-Way" 시각

    def update(self):
        try:
            with open(self.path, "r") as f:
                f.seek(0, 2)
                size = f.tell()
                if size < self.last_pos:
                    self.last_pos = 0
                f.seek(self.last_pos)
                new_lines = f.readlines()
                self.last_pos = f.tell()
        except Exception:
            return
        for line in new_lines:
            self._parse_line(line)

    def _parse_timestamp(self, line):
        try:
            return datetime.strptime(line[:23], "%Y-%m-%d %H:%M:%S.%f")
        except Exception:
            return None

    @staticmethod
    def _delta_ms(t_start, t_end):
        return max(0, int((t_end - t_start).total_seconds() * 1000))

    def _parse_line(self, line):
        # 한 라인은 하나의 이벤트만 매칭(상호배타) — 전체를 elif 체인으로 통일.
        if "CTRL-EVENT-SCAN-STARTED" in line:
            ts = self._parse_timestamp(line)
            if ts:
                self.last_scan_time = ts.strftime("%H:%M:%S")
        # 끊김 시작: "CTRL-EVENT-DISCONNECTED" → 최신 드롭으로 anchor.
        # 주의: "CTRL-EVENT-DISCONNECTED"는 "CTRL-EVENT-CONNECTED" substring과 겹치지 않음.
        # 모든 끊김에서 진행 중이던(실패한) association 타이밍을 버리고 _disc_ts를 갱신한다.
        # 직전 cycle이 connect 없이 중단(association 실패/handshake timeout/로그 로테이션)되어도
        # stale anchor가 다음 outage로 누수되지 않아 Down 부풀림을 막는다.
        # (정상 단일 끊김 결과 243/58/9는 불변; 다중 드롭 outage는 마지막 레그 기준 = bounded)
        elif "CTRL-EVENT-DISCONNECTED" in line:
            self._roam_start = None
            self._hs_start = None
            self._disc_ts = self._parse_timestamp(line)
        # 연결 시도 시작: "Trying to associate with <bssid> (SSID='...' ...)"
        elif "Trying to associate with" in line:
            self._roam_start = self._parse_timestamp(line)
        # 4-Way 시작
        elif "WPA: RX message 1 of 4-Way" in line:
            self._hs_start = self._parse_timestamp(line)
        # 재연결 완료: 3구간 확정
        elif "CTRL-EVENT-CONNECTED" in line:
            ts = self._parse_timestamp(line)
            if ts:
                # 각 구간은 시작 앵커가 없으면 None으로 초기화한다(Open망/seamless/이벤트 누락 시
                # 이전 사이클 값이 화면에 잔류하는 stale leak 방지).
                # ④ 4-Way 구간: RX msg 1 → CONNECTED
                if self._hs_start:
                    self.last_handshake_ms = self._delta_ms(self._hs_start, ts)
                else:
                    self.last_handshake_ms = None   # 4-Way 없음(Open망 등)
                # ② 연결 시도: Trying to associate → 4-Way 시작(없으면 CONNECTED까지)
                if self._roam_start:
                    assoc_end = self._hs_start if self._hs_start else ts
                    self.last_assoc_ms = self._delta_ms(self._roam_start, assoc_end)
                else:
                    self.last_assoc_ms = None       # associate 미관측(이벤트 누락)
                # ① 실제 끊긴시간: DISCONNECTED → Trying to associate
                if self._disc_ts and self._roam_start:
                    self.last_down_ms = self._delta_ms(self._disc_ts, self._roam_start)
                elif self._roam_start and self._disc_ts is None:
                    self.last_down_ms = 0           # seamless 로밍(끊김 이벤트 없음)
                else:
                    self.last_down_ms = None         # associate 미관측 → 잔류 방지
            # cycle 리셋
            self._disc_ts = None
            self._roam_start = None
            self._hs_start = None


class RoamTracker:
    """AP MAC 변경 기반 로밍 감지 (최소 display_sec초 표시)"""

    def __init__(self, display_sec=3):
        self.display_sec = display_sec
        self.prev_ap = None
        self.roam_from = None
        self.roam_to = None
        self.roam_time = None

    def check(self, current_ap):
        if current_ap and self.prev_ap and current_ap != self.prev_ap:
            self.roam_from = self.prev_ap
            self.roam_to = current_ap
            self.roam_time = time.time()
        if current_ap:
            self.prev_ap = current_ap

    def get_display(self):
        if self.roam_time is None:
            return None
        elapsed = time.time() - self.roam_time
        if elapsed > self.display_sec:
            return None
        return f"{self.roam_from} -> {self.roam_to}  ({int(elapsed)}s ago)"


class InterruptTracker:
    """플랫폼별 WLAN/ETH 인터럽트 추적 (delta/s + avg/s)"""

    # BUS_TYPE → WLAN IRQ 패턴, BOARD_TYPE → ETH IRQ 패턴
    # i.MX93(SDIO) 전용(#551). 모르는 값도 i.MX93 이름으로 본다.
    WLAN_MAP = {"sdio": "mmc2"}
    ETH_MAP = {"imx93": "eth0"}

    def __init__(self, bus_type, board_type, interval=1.0):
        self.wlan_name = self.WLAN_MAP.get(bus_type, "mmc2")
        self.eth_name = self.ETH_MAP.get(board_type, "eth0")
        self._num_cpus = self._get_num_cpus()
        self._interval = interval
        self._eth_lines = self._count_irq_lines(self.eth_name)
        # WLAN
        self.start_wlan = self._read_irq_all(self.wlan_name)
        self.prev_wlan = self.start_wlan
        self.delta_wlan = 0
        self.avg_wlan = 0
        # ETH data (1st line)
        self.start_eth_data = self._read_irq_nth(self.eth_name, 0)
        self.prev_eth_data = self.start_eth_data
        self.delta_eth_data = 0
        self.avg_eth_data = 0
        # ETH err (2nd line, if exists)
        self.start_eth_err = self._read_irq_nth(self.eth_name, 1) if self._eth_lines >= 2 else 0
        self.prev_eth_err = self.start_eth_err
        self.delta_eth_err = 0
        self.start_time = time.time()

    @staticmethod
    def _get_num_cpus():
        try:
            with open("/proc/interrupts", "r") as f:
                return len(f.readline().split())
        except Exception:
            return 4

    def _get_matching_lines(self, name):
        """name에 매칭되는 모든 라인 반환"""
        lines = []
        try:
            with open("/proc/interrupts", "r") as f:
                for line in f:
                    if name in line:
                        lines.append(line)
        except Exception:
            pass
        return lines

    def _sum_line(self, line):
        """한 줄의 CPU 카운트 합산"""
        total = 0
        parts = line.split()
        for i in range(1, self._num_cpus + 1):
            if i < len(parts) and parts[i].isdigit():
                total += int(parts[i])
        return total

    def _read_irq_all(self, name):
        """매칭되는 모든 라인의 CPU 카운트 합산"""
        return sum(self._sum_line(l) for l in self._get_matching_lines(name))

    def _read_irq_nth(self, name, n):
        """매칭되는 N번째(0-based) 라인의 CPU 카운트"""
        lines = self._get_matching_lines(name)
        if n < len(lines):
            return self._sum_line(lines[n])
        return 0

    def _count_irq_lines(self, name):
        return len(self._get_matching_lines(name))

    def update(self):
        cur_wlan = self._read_irq_all(self.wlan_name)
        cur_eth_data = self._read_irq_nth(self.eth_name, 0)
        cur_eth_err = self._read_irq_nth(self.eth_name, 1) if self._eth_lines >= 2 else 0
        # 카운터 리셋 감지 (드라이버 재로드 등)
        if cur_wlan < self.prev_wlan or cur_eth_data < self.prev_eth_data:
            self.start_wlan = cur_wlan
            self.start_eth_data = cur_eth_data
            self.start_eth_err = cur_eth_err
            self.start_time = time.time()
            self.delta_wlan = 0
            self.delta_eth_data = 0
            self.delta_eth_err = 0
            self.avg_wlan = 0
            self.avg_eth_data = 0
        else:
            self.delta_wlan = int((cur_wlan - self.prev_wlan) / self._interval)
            self.delta_eth_data = int((cur_eth_data - self.prev_eth_data) / self._interval)
            self.delta_eth_err = int((cur_eth_err - self.prev_eth_err) / self._interval)
            elapsed = int(time.time() - self.start_time)
            if elapsed > 0:
                self.avg_wlan = (cur_wlan - self.start_wlan) // elapsed
                self.avg_eth_data = (cur_eth_data - self.start_eth_data) // elapsed
        self.prev_wlan = cur_wlan
        self.prev_eth_data = cur_eth_data
        self.prev_eth_err = cur_eth_err


# ── 화면 그리기 ────────────────────────────────────────────────

def format_roam_beacon_line(roam_display, mwlan_log, width):
    """Keep firmware beacon counters before roam history on one screen row."""
    if not isinstance(mwlan_log, dict):
        mwlan_log = {}

    def columns(text):
        return sum(2 if east_asian_width(ch) in ("F", "W") else 1 for ch in text)

    def clip(text, limit):
        shown, used = [], 0
        for ch in text:
            size = 2 if east_asian_width(ch) in ("F", "W") else 1
            if used + size > limit:
                break
            shown.append(ch)
            used += size
        return "".join(shown)

    def counter(key):
        value = mwlan_log.get(key)
        return str(value) if type(value) is int and value >= 0 else "없음"

    roam_text = f"RoamAP: * {roam_display}" if roam_display else "RoamAP: -"
    beacon_text = (f"beacon count : {counter('beaconMissedCount')}/"
                   f"{counter('beaconReceivedCount')}")
    if columns(roam_text) + 2 + columns(beacon_text) > width:
        room = width - columns(beacon_text) - 2
        if room >= len("RoamAP:"):
            roam_text = clip(roam_text, room)
    return clip(f"{beacon_text}  {roam_text}", max(width, 0))


def draw_compact_screen(stdscr, data, wpa_tracker, roam_tracker, summary_path, ping_log_path=None, ip_gw=None, irq_tracker=None, start_time=None, upstream=None, detail=None, now=None, moal_stats=None):
    """Compact 모드: 최소 라인으로 핵심 WiFi 상태 표시"""
    stdscr.clear()
    max_y, max_x = stdscr.getmaxyx()
    sep = "-" * min(max_x - 2, 60)

    def safe_addstr(y, x, text, attr=0):
        if y < 0 or y >= max_y or x < 0 or x >= max_x:
            return
        # curses 는 마지막 줄의 마지막 칸에 쓰면 오류를 낸다. 그 칸 하나는 비워 둔다.
        width = max_x - x - (1 if y == max_y - 1 else 0)
        stdscr.addstr(y, x, text[:width], attr)

    y = 0
    info = data.get("info", {}) if isinstance(data, dict) else {}
    link = data.get("link", {}) if isinstance(data, dict) else {}
    date_str = data.get("date", "") if isinstance(data, dict) else ""

    ssid = info.get("ssid", "-")
    ch = info.get("channel", "-")
    freq = info.get("freq", "-")
    width = info.get("width", "-")
    ap_addr = link.get("address", "-")

    # 헤더
    runtime_str = ""
    if start_time:
        elapsed = int(time.time() - start_time)
        h, m, s = elapsed // 3600, (elapsed % 3600) // 60, elapsed % 60
        runtime_str = f"  RT:{h:02d}:{m:02d}:{s:02d}"
    safe_addstr(y, 1, "Compact WiFi Monitor", curses.A_BOLD)
    safe_addstr(y, 23, date_str + runtime_str)
    y += 1
    safe_addstr(y, 1, sep)
    y += 1

    # info: MAC, IP, GW / AP, BW, SSID, CH
    my_mac = info.get("address", "-")
    ch_freq = f"{ch}({freq})" if ch != "-" and freq != "-" else str(ch)
    ip_addr, gw = ip_gw if ip_gw else ("-", "-")
    safe_addstr(y, 1, f"MAC: {my_mac}  IP: {ip_addr}  GW: {gw}")
    y += 1
    safe_addstr(y, 1, f"AP: {ap_addr}  BW: {width}  SSID: {ssid}  CH: {ch_freq}")
    y += 1

    # 전송률 + MCS 정보
    tx_rate = link.get("tx_bitrate", "-")
    rx_rate = link.get("rx_bitrate", "-")
    tx_s = tx_rate.split(" ")[0] if isinstance(tx_rate, str) else str(tx_rate)
    rx_s = rx_rate.split(" ")[0] if isinstance(rx_rate, str) else str(rx_rate)
    def _extract_mcs(rate_str):
        if not isinstance(rate_str, str):
            return ""
        parts = rate_str.split("MBit/s", 1)
        if len(parts) < 2 or not parts[1].strip():
            return ""
        mcs_info = parts[1].strip()
        mcs_info = mcs_info.replace("VHT-NSS", "NSS").replace("HE-NSS", "NSS").replace("HT-NSS", "NSS")
        return mcs_info
    tx_mcs = _extract_mcs(tx_rate)
    rx_mcs = _extract_mcs(rx_rate)
    safe_addstr(y, 1, f"TX: {tx_s}M {tx_mcs}")
    y += 1
    safe_addstr(y, 1, f"RX: {rx_s}M {rx_mcs}")
    y += 1

    # RSSI + tx_failed / tx_retries
    sig = link.get("signal", "-")
    sig_avg = link.get("signal_avg", "-")
    sig_s = sig.replace(" dBm", "") if isinstance(sig, str) else str(sig)
    sig_a = sig_avg.replace(" dBm", "") if isinstance(sig_avg, str) else str(sig_avg)
    tx_fail = link.get("tx_failed", "-")
    mwlan_log = data.get("mwlan_log", {}) if isinstance(data, dict) else {}
    if not isinstance(mwlan_log, dict):
        mwlan_log = {}
    tx_retry = mwlan_log.get("dot11RetryCount", link.get("tx_retries", "-"))
    safe_addstr(y, 1, f"RSSI: {sig_s}/{sig_a} dBm  TX_FAIL: {tx_fail}  TX_RETRY: {tx_retry}")
    y += 1

    # channel_info: 현재 연결 채널의 채널 점유율(busy/active) + noise (link.json)
    # NXP moal의 survey 는 마지막 스캔 표에서 나온다. 운용 채널 행([in use])은 연결 이후 누적이고
    # 나머지 행은 그 채널을 스캔한 구간값이라, 어느 쪽이든 직전값 Δ 없이 busy/active 비율을 쓴다.
    # 스캔 표에 운용 채널이 없으면 운용 채널 행이 다음 스캔까지 빠진다(#580). 그때 다른 채널 행으로
    # 대체하면 그 채널의 오래된 값을 현재 채널 점유율처럼 보이므로, 운용 채널은 info.freq 와
    # survey_in_use.freq 로만 찾고 없으면 같은 자리에 n/a 를 보인다.
    ch_info = data.get("channel_info") if isinstance(data, dict) else None
    if not isinstance(ch_info, dict):  # 손상/예상외 데이터(list 등)에서 .items() AttributeError 방어
        ch_info = {}

    def _survey_row(row):
        return isinstance(row, dict) and row.get("busy_time_ms") is not None

    ch_disp_freq = str(freq) if freq not in (None, "-") else None
    ch_cur = ch_info.get(ch_disp_freq) if ch_disp_freq else None
    if not _survey_row(ch_cur):
        ch_cur = None
        in_use = data.get("survey_in_use") if isinstance(data, dict) else None
        in_use_freq = in_use.get("freq") if isinstance(in_use, dict) else None
        if in_use_freq is not None and _survey_row(ch_info.get(str(in_use_freq))):
            ch_disp_freq, ch_cur = str(in_use_freq), ch_info[str(in_use_freq)]
    if ch_cur is not None:
        _busy = ch_cur.get("busy_time_ms", 0)
        _act = ch_cur.get("active_time_ms", 0) or 0
        _noise = ch_cur.get("noise")
        _noise_s = f"{_noise}dBm" if isinstance(_noise, int) else "-"  # noise 없으면 'noise -dBm' 대신 '-'
        _util = f"{min(_busy / _act * 100, 100):.0f}%" if _act else "-"
        safe_addstr(y, 1, f"ChUtil: @{ch_disp_freq}MHz busy {_util}  noise {_noise_s}")
        y += 1
    elif any(_survey_row(row) for row in ch_info.values()):
        if ch_disp_freq:
            safe_addstr(y, 1, f"ChUtil: @{ch_disp_freq}MHz n/a  (current channel not in last scan survey)")
        else:
            safe_addstr(y, 1, "ChUtil: n/a  (current channel unknown)")
        y += 1

    # 온도 + CPU/MEM
    temps = get_temperatures()
    cpu_u = get_cpu_usage()
    mem_u = get_mem_usage()
    safe_addstr(y, 1, f"Temp: {temps['cpu']} / {temps['mlan0']} / {temps['mlan1']}")
    safe_addstr(y, 35, f"Usage: CPU {cpu_u}% / MEM {mem_u}%")
    y += 1

    # 브릿지 모드 / thermal state / cpufreq
    bs = get_bridge_status()
    mode_str = bs["effective"]
    if bs["effective"] != bs["requested"] and bs["requested"] != "-":
        mode_str = f"{bs['effective']} (req:{bs['requested']})"
    safe_addstr(y, 1, f"Bridge: {mode_str}  thermal:{bs['thermal']}  gov:{bs['governor']}")
    y += 1

    # MOAL 커널 브릿지 stats (sysfs: /sys/kernel/moal_bridge/stats)
    # main 이 넘기면 [Upstream] 초당값과 같은 시점의 값이다. 한 주기에 두 번 읽지 않는다.
    mb = moal_stats if moal_stats is not None else get_moal_bridge_stats()
    if mb["w2p_fwd"] != "-":
        safe_addstr(y, 1,
            f"MoalBr w2p: fwd={mb['w2p_fwd']} drop={mb['w2p_drop']} "
            f"err={mb['w2p_err']} oom={mb['w2p_oom']} "
            f"qlen={mb['w2p_qlen']}  [act={mb['active']}]")
        y += 1
        safe_addstr(y, 1,
            f"MoalBr p2w: fwd={mb['p2w_fwd']} drop={mb['p2w_drop']} "
            f"err={mb['p2w_err']} oom={mb['p2w_oom']} "
            f"qlen={mb['p2w_qlen']}")
        y += 1

    # 인터럽트 (IRQ)
    if irq_tracker:
        t = irq_tracker
        safe_addstr(y, 1,
            f"IRQ: {t.wlan_name} {t.prev_wlan} +{t.delta_wlan}/s (avg:{t.avg_wlan})"
            f"  {t.eth_name} {t.prev_eth_data} +{t.delta_eth_data}/s (avg:{t.avg_eth_data})"
            f"  err:{t.prev_eth_err} +{t.delta_eth_err}/s")
        y += 1

    # 여기부터 아래는 열린 장애 상세가 덮어쓸 수 있는 영역이다(링크·보드 줄은 남긴다)
    lower_top = y

    # 업스트림 진단 (#577): 유선 RX → 브리지 p2w → 무선 qdisc → FW TX
    if upstream:
        safe_addstr(y, 1, sep)
        y += 1
        for i, line in enumerate(upstream.lines(time.monotonic() if now is None else now)):
            safe_addstr(y, 1, line, curses.A_BOLD if i == 0 else 0)
            y += 1

    safe_addstr(y, 1, sep)
    y += 1

    # 스캔 시각 / 재연결 지연 3구간 (Down=실제 끊김, Assoc=연결 시도, 4-Way=핸드쉐이크)
    scan_str = wpa_tracker.last_scan_time or "idle"
    down_str = f"{wpa_tracker.last_down_ms}ms" if wpa_tracker.last_down_ms is not None else "-"
    assoc_str = f"{wpa_tracker.last_assoc_ms}ms" if wpa_tracker.last_assoc_ms is not None else "-"
    hs_str = f"{wpa_tracker.last_handshake_ms}ms" if wpa_tracker.last_handshake_ms is not None else "-"
    safe_addstr(y, 1, f"Scan: {scan_str}")
    safe_addstr(y, 20, f"Down: {down_str}")
    safe_addstr(y, 36, f"Assoc: {assoc_str}")
    safe_addstr(y, 54, f"4-Way: {hs_str}")
    y += 1

    # 로밍 이벤트 (AP 변경 감지)
    roam_disp = roam_tracker.get_display()
    safe_addstr(y, 1, format_roam_beacon_line(roam_disp, mwlan_log, max_x - 2),
                curses.A_BOLD if roam_disp else 0)
    y += 1

    sep_y = y
    safe_addstr(y, 1, sep)
    y += 1

    # 내용 줄은 max_y - 2 까지 쓴다(아래 루프들의 y >= max_y - 1 경계와 같다)
    last_row = max_y - 2

    # 장애 상세가 열려 있으면 Summary/Ping 자리에 표시한다. 그 자리가 모자라면 시작 줄을
    # 끌어올려 Scan·Roam 과 [Upstream] 끝부분을 덮는다(사용자가 연 패널이 우선).
    if detail and detail.open:
        start = min(y, last_row + 1 - DetailPanel.ROWS)
        if start < lower_top:
            # 링크·보드 줄까지 덮어야 하면 안내 한 줄만 보이고 debug 를 읽지 않는다.
            # 안내 한 줄은 아주 작은 터미널에서도 보이도록 마지막 내용 줄에 둔다.
            detail.visible = False
            need = lower_top + DetailPanel.ROWS + 1
            lines = [f"[Detail] terminal too small: need {need} rows, have {max_y}  (d: back)"]
            start = min(y, last_row)
        else:
            # 자리가 확인된 뒤에만 읽는다. 읽은 값은 이번 프레임에 바로 보인다.
            detail.visible = True
            detail.refresh(time.monotonic() if now is None else now,
                           datetime.now().strftime("%H:%M:%S"))
            lines = detail.lines()
        for i, line in enumerate(lines):
            row = start + i
            if row > last_row:
                break
            # 덮어쓰는 줄은 이전 글자가 남지 않게 줄 끝까지 공백으로 채운다
            text = line.ljust(max_x - 1) if row < y else line
            safe_addstr(row, 1, text, curses.A_BOLD if i == 0 else 0)
        stdscr.refresh()
        return

    # Summary 헤더와 한 줄도 못 놓으면 Summary 앞 구분선 자리에 안내 한 줄로 접는다.
    # 구분선마저 화면 밖이면 마지막 줄에 둔다(그 줄의 원래 내용은 안내로 덮는다).
    if y + 1 > last_row:
        need = y + 1 + SUMMARY_LINES + 1
        note = f"[Summary Log] hidden: terminal too small, need {need} rows, have {max_y}"
        safe_addstr(min(sep_y, max_y - 1), 1, note.ljust(max_x))
        stdscr.refresh()
        return

    # summary.log 최근 5줄
    safe_addstr(y, 1, "[Summary Log]", curses.A_BOLD)
    y += 1
    lines = read_last_lines(summary_path, SUMMARY_LINES)
    for line in lines:
        if y >= max_y - 1:
            break
        safe_addstr(y, 1, line.strip())
        y += 1

    # ping.log 최근 N줄 (ping_monitor 서비스 활성 시)
    if ping_log_path and y < max_y - 2:
        safe_addstr(y, 1, sep)
        y += 1
        safe_addstr(y, 1, "[Ping Log]", curses.A_BOLD)
        y += 1
        plines = read_last_lines(ping_log_path, PING_LINES)
        for line in plines:
            if y >= max_y - 1:
                break
            safe_addstr(y, 1, line.strip())
            y += 1

    stdscr.refresh()


def draw_screen(stdscr, data):
    stdscr.clear()
    max_y, max_x = stdscr.getmaxyx()

    def safe_addstr(y, x, text, attr=0):
        # 화면 밖이면 그리기 스킵
        if y < 0 or y >= max_y:
            return
        if x < 0 or x >= max_x:
            return
        # 오른쪽으로 넘치는 부분은 잘라냄
        stdscr.addstr(y, x, text[: max_x - x], attr)

    y = 0
    safe_addstr(y, 2, "Realtime JSON Monitor", curses.A_BOLD | curses.A_UNDERLINE)
    y += 2

    def print_section(title, content, keys=None):
        nonlocal y
        if y >= max_y - 2:
            return  # 더 이상 쓸 공간 없음

        safe_addstr(y, 2, f"[{title}]", curses.A_BOLD)
        y += 1

        for k, v in content.items():
            if keys and k not in keys:
                continue
            if y >= max_y - 1:
                return

            v_str = "-" if v is None else str(v)
            line = f"{k:<30}: {v_str}"
            safe_addstr(y, 4, line)
            y += 1

        y += 1

    if isinstance(data, dict):
        if "info" in data and isinstance(data["info"], dict):
            print_section("info", data["info"])
        if "link" in data and isinstance(data["link"], dict):
            print_section("link", data["link"])
        if "channel_info" in data and isinstance(data["channel_info"], dict):
            print_section("channel_info", data["channel_info"])
        if "mwlan_log" in data and isinstance(data["mwlan_log"], dict):
            print_section(
                "mwlan_log",
                data["mwlan_log"],
                keys=["dot11FailedCount", "dot11RetryCount"],
            )

        if "eth_stats" in data and isinstance(data["eth_stats"], dict):
            eth = data["eth_stats"]
            if "info" in eth and isinstance(eth["info"], dict):
                print_section(
                    "Eth Interface Info",
                    eth["info"],
                    keys=[
                        "mac_address", "rx_packets", "rx_bytes", "rx_errors",
                        "rx_dropped", "tx_packets", "tx_bytes",
                        "tx_errors", "tx_dropped",
                    ],
                )
            if "phy" in eth and isinstance(eth["phy"], dict):
                print_section(
                    "Eth PHY Info",
                    eth["phy"],
                    keys=["link", "speed", "duplex"],
                )

        if "date" in data and y < max_y:
            safe_addstr(y, 2, f"[Last Updated] {data['date']}")

    stdscr.refresh()

def main(stdscr, file_path):
    global RUNNING
    global INTERVAL

    # compact 모드 객체 초기화
    wpa_tracker = None
    roam_tracker = None
    ping_log_path = None
    _cached_ip_gw = None
    irq_tracker = None
    upstream = None
    detail = None
    _start_time = time.time()
    if COMPACT_MODE:
        iface = "mlan0"
        parts = file_path.split("/")
        for i, p in enumerate(parts):
            if p == "json" and i + 1 < len(parts):
                iface = parts[i + 1]
                break
        wpa_log = f"/var/log/cantops/wpa/{iface}/wpa.log"
        wpa_tracker = WpaEventTracker(wpa_log)
        roam_tracker = RoamTracker(display_sec=ROAM_DISPLAY_SEC)
        if is_service_active("wifi_ping_monitor"):
            ping_log_path = f"/var/log/cantops/ping/{iface}/ping.log"
        _cached_ip_gw = get_ip_and_gw(iface)
        conf = load_json(CONF_PATH)
        bus_type = conf.get("global", {}).get("BUS_TYPE", "sdio")
        board_type = conf.get("global", {}).get("BOARD_TYPE", "imx93")
        irq_tracker = InterruptTracker(bus_type, board_type, interval=INTERVAL)
        if iface.startswith("mlan"):
            upstream = UpstreamMonitor(iface, wired_peer_iface(conf))
            detail = DetailPanel(iface)

    while RUNNING:
        try:
            if COMPACT_MODE:
                data, json_mtime = load_json_stamped(file_path)
                wpa_tracker.update()
                if irq_tracker:
                    irq_tracker.update()
                ap = None
                if isinstance(data, dict):
                    ap = data.get("link", {}).get("address")
                roam_tracker.check(ap)
                now = time.monotonic()
                deadline = now + INTERVAL
                mb = get_moal_bridge_stats()  # 화면 누적값과 [Upstream] 초당값이 같은 표본을 쓴다
                if upstream:
                    upstream.sample(now, time.time(), mb,
                                    read_qdisc(upstream.wlan), read_iface_rx(upstream.peer),
                                    data.get("mwlan_log") if isinstance(data, dict) else None,
                                    json_mtime)

                def redraw():
                    # 장애 상세의 debug 읽기는 화면에 들어갈 때만 draw_compact_screen 이 한다
                    draw_compact_screen(stdscr, data, wpa_tracker, roam_tracker, SUMMARY_PATH, ping_log_path, _cached_ip_gw, irq_tracker, _start_time,
                                        upstream=upstream, detail=detail, now=time.monotonic(), moal_stats=mb)

                redraw()
                # sleep 대신 키 대기: d 로 장애 상세를 여닫고, 창 크기가 바뀌면 바로 다시 그린다.
                # 둘 다 표본을 다시 뜨지 않고 화면만 다시 그린 뒤 남은 시간을 마저 기다려,
                # 표본 주기를 INTERVAL 로 유지한다.
                redraw_keys = (DETAIL_KEYS if detail else ()) + (curses.KEY_RESIZE,)
                while True:
                    key = wait_for_key(stdscr, deadline - time.monotonic(), wanted=redraw_keys)
                    if key == -1:
                        break
                    if detail and key in DETAIL_KEYS:
                        detail.toggle()
                    redraw()
            else:
                data = load_json(file_path)
                draw_screen(stdscr, data)
                time.sleep(INTERVAL)

        except KeyboardInterrupt:
            RUNNING = False
            break

        except Exception as e:
            stdscr.clear()
            max_y, max_x = stdscr.getmaxyx()
            msg = f"Error: {e}"
            stdscr.addstr(0, 0, msg[:max_x - 1])
            stdscr.refresh()
            time.sleep(1)

    # curses 정상 종료
    safe_end_curses()


if __name__ == "__main__":
    # Ctrl-C / kill 에 안전하게 반응하도록 signal 등록
    #signal.signal(signal.SIGINT, signal_handler)
    signal.signal(signal.SIGTERM, signal_handler)

    parser = argparse.ArgumentParser()
    parser.add_argument("iface", nargs="?", default="mlan0",
                        choices=["mlan0", "mlan1", "eth0"],
                        help="Interface name")
    parser.add_argument("--path", help="Optional JSON path override")
    parser.add_argument("--interval", type=float, default=None,
                        help="Screen refresh interval (default: from conf or 1.0)")
    parser.add_argument("--compact", action="store_true",
                        help="Compact mode: minimal display with essential info")
    parser.add_argument("--summary-lines", type=int, default=None,
                        help="Number of summary.log lines to show (default: from conf or 5)")
    parser.add_argument("--ping-lines", type=int, default=None,
                        help="Number of ping.log lines to show (default: from conf or 5)")
    parser.add_argument("--roam-display", type=int, default=None,
                        help="Roam event display duration in seconds (default: from conf or 5)")
    args = parser.parse_args()

    # 우선순위: CLI args > wifi_init_conf.json > 하드코딩 기본값
    conf = load_json(CONF_PATH)
    mon = conf.get("monitor", {})

    INTERVAL = args.interval if args.interval is not None else mon.get("interval_sec", INTERVAL)
    COMPACT_MODE = args.compact
    SUMMARY_LINES = args.summary_lines if args.summary_lines is not None else mon.get("summary_lines", SUMMARY_LINES)
    PING_LINES = args.ping_lines if args.ping_lines is not None else mon.get("ping_lines", PING_LINES)
    ROAM_DISPLAY_SEC = args.roam_display if args.roam_display is not None else mon.get("roam_display_sec", ROAM_DISPLAY_SEC)

    if args.path:
        FILE_PATH = args.path
    else:
        FILE_PATH = f"/var/log/cantops/json/{args.iface}/link.json"

    try:
        curses.wrapper(main, FILE_PATH)
    finally:
        safe_end_curses()
