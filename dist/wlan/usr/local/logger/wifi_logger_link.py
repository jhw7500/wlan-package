import subprocess
import json
import time
import re
import sys
import os
import signal
import fcntl
import tempfile
import shutil
import argparse
from datetime import datetime
import logging
import logging.handlers
from sUTILS import Logger, _EXTRA_
from roam_policy import RoamPolicyError, decode_wpa_ssid_text
from roam_state import lease_active, roam_state_paths

VERSION = "0.4"
IFACE = ""
LOG_DIR = "/var/log/cantops/json"
LINK_PATH = "/var/log/cantops/json"
TARGET_PATH = "/dev/shm/json"
MWLAN_LOG_PATH = "/proc/mwlan/adapter0/mlan0/log"
LOOP_INTERVAL = 0.9  # 코드 폴백 — 템플릿 <iface>.logger.link_interval_sec 와 fail-same
SPIKE_THRESHOLD_FAIL = 1
SPIKE_THRESHOLD_RETRY = 10
# reconfigure/select_network 직후 100~200ms 순간 끊김(station dump 일시적 공백)을
# "끊김"으로 표시하지 않기 위한 빠른 재시도. count*delay 가 끊김 무시 윈도우(기본 ~200ms).
LINK_RETRY_COUNT = 4
LINK_RETRY_DELAY = 0.05
# FW 커스텀 설정(rate_adapt/antcfg/mcs_tier) 변화 감시 주기(초). 0=끔.
# 한 주기에 설정 하나씩 라운드로빈하므로 설정 3개 기준 전체 순회는 3배 주기다.
# 관측 전용 — mcs_tier 첫 assoc 리셋, rate_adapt 30/50 변화(2026-08-28, 미재현)처럼
# FW 가 pre-association 설정값을 되돌리는 사건의 다음 발생을 포착하기 위한 계측.
FWCFG_WATCH_SEC = 60
# radio.log(syslog local4) 한 줄 주기(초, #459). 0=끔. 코드 폴백 — 템플릿
# <iface>.logger.radio_log_interval_sec 와 fail-same.
RADIO_LOG_INTERVAL_SEC = 5
# 사용률 구간의 |Δactive − Δmono| 허용치(ms) — opcd OPCD_FAULT_NET_CLOCK_SLACK_MS(#192)와 같다.
RADIO_CU_CLOCK_SLACK_MS = 500
# __main__ 이 채운다. eth0·주기 0·syslog 소켓 실패면 None 으로 남아 radio.log 를 쓰지 않는다.
RADIO = None
RADIO_EMIT = None


def build_arg_parser():
    parser = argparse.ArgumentParser()
    parser.add_argument("iface", nargs="?", default="mlan0",
                        choices=["mlan0", "mlan1", "eth0"],
                        help="Interface name")
    parser.add_argument("--interval", type=float, default=LOOP_INTERVAL,
                        help=f"Main loop interval in seconds (default: {LOOP_INTERVAL})")
    parser.add_argument("--spike-fail", type=int, default=SPIKE_THRESHOLD_FAIL,
                        help=f"TX fail spike threshold per cycle "
                             f"(default: {SPIKE_THRESHOLD_FAIL})")
    parser.add_argument("--spike-retry", type=int, default=SPIKE_THRESHOLD_RETRY,
                        help=f"TX retry spike threshold per cycle "
                             f"(default: {SPIKE_THRESHOLD_RETRY})")
    parser.add_argument("--link-retry-count", type=int, default=LINK_RETRY_COUNT,
                        help=f"Fast-retry count when station dump is momentarily empty "
                             f"(reconfigure/select_network blip suppression, "
                             f"default: {LINK_RETRY_COUNT})")
    parser.add_argument("--link-retry-delay", type=float, default=LINK_RETRY_DELAY,
                        help=f"Fast-retry delay between attempts in seconds "
                             f"(default: {LINK_RETRY_DELAY})")
    parser.add_argument("--fwcfg-watch", type=float, default=FWCFG_WATCH_SEC,
                        help=f"FW custom-setting change-watch period in seconds, 0=off "
                             f"(default: {FWCFG_WATCH_SEC})")
    parser.add_argument("--radio-log-interval", type=int, default=RADIO_LOG_INTERVAL_SEC,
                        help=f"radio.log (syslog local4) line period in seconds, 0=off "
                             f"(default: {RADIO_LOG_INTERVAL_SEC})")
    return parser

def handle_sigterm(signum, frame):
    logger.message('crit', f"[{IFACE}] SIGTERM {signum} received! Cleaning up...", _EXTRA_())
    cleanup()
    sys.exit(0)

def cleanup():
    pass

def remove_any(path):
    if not os.path.lexists(path):
        return  #     ^~  ^u^x  ^`  ^u^j ^|      ^u^d     ^c ^o^d  ^u^h  ^u

    logger.message('info', f"[{IFACE}] remove {path}", _EXTRA_())

    if os.path.islink(path) or os.path.isfile(path):
        os.remove(path)          #  ^l^l ^}   ^x^p ^j^t  ^k          ^a ^a   ^b   ^|
    elif os.path.isdir(path):
        shutil.rmtree(path)      #  ^t^t  ^i ^d       ^d     ^b   ^|
    else:
        os.unlink(path)          #     ^c^`  ^j  ^h^x  ^l^l ^}

def compact_lists(text):
    pattern = re.compile(r'\[\s*\n\s*((?:.+,\s*\n)+)\s*(.+?)\s*\]')
    return pattern.sub(lambda m: '[' + re.sub(r'\s+', ' ', m.group(1) + m.group(2)).strip() + ']', text)

def save_db(db, dir=LOG_DIR):
    raw_json = json.dumps(db, indent=2)
    compacted_json = compact_lists(raw_json)

    tmp_path = os.path.join(dir, "link.json.tmp")
    final_path = os.path.join(dir, "link.json")

    with open(tmp_path, 'w') as f:
        f.write(compacted_json)
        f.flush()
        os.fsync(f.fileno())  # 디스크에 flush 보장

    os.rename(tmp_path, final_path)  # atomic한 rename

r'''
def save_db(db):
    def compact_lists(text):
        pattern = re.compile(r'\[\s*\n\s*((?:.+,\s*\n)+)\s*(.+?)\s*\]')
        return pattern.sub(lambda m: '[' + re.sub(r'\s+', ' ', m.group(1) + m.group(2)).strip() + ']', text)

    raw_json = json.dumps(db, indent=2)
    compacted_json = compact_lists(raw_json)
    
    with open(f"{LOG_DIR}/link.json", "w") as f:
        f.write(compacted_json)
'''

def validate_station(output):
    return "Station" in output or "signal" in output

def validate_info(output):
    return "ssid" in output or "type" in output

def validate_survey(output):
    return "channel" in output or "frequency" in output

def run_command_with_retry(cmd, retries=2, delay=0.1, validate_fn=None):
    for attempt in range(1, retries + 1):
        output = run_command(cmd)
        
        if output is None or output.strip() == "":
            #logger.message("warn", f"{cmd} -> empty result (attempt {attempt})", _EXTRA_())
            pass
        elif validate_fn is not None and not validate_fn(output):
            logger.message("warn", f"[{IFACE}] {cmd} -> failed validation (attempt {attempt})", _EXTRA_())
            #pass
        else:
            return output

        if attempt < retries:
            time.sleep(delay)

    #logger.message("err", f"[{IFACE}] {cmd} -> all {retries} attempts failed", _EXTRA_())
    return None

LINK_COMMAND_TIMEOUT_S = 3


def run_command(cmd, timeout=LINK_COMMAND_TIMEOUT_S):
    try:
        result = subprocess.run(
            cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            check=True, timeout=timeout,
        )
        return result.stdout.strip()
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired, OSError) as e:
        print(f"Command failed: {e}")
        return ""

def fast_retry_station_dump(count, delay):
    """station dump가 비었을 때(reconfigure/select_network 직후 순간 끊김 의심)
    짧은 간격(delay)으로 최대 count회 빠르게 재조회한다.

    윈도우(count*delay, 기본 ~200ms) 안에서 station이 회복되면 그 출력을 반환하고,
    끝까지 비어 있으면 None을 반환한다(진짜 끊김으로 판정). 정상 연결 중에는 호출되지
    않으므로 주기 오버헤드가 없다. 회복(블립 억제) 시 운영 진단용 info 로그를 남긴다."""
    for attempt in range(1, count + 1):
        time.sleep(delay)
        out = run_command(["iw", IFACE, "station", "dump"])
        if out and validate_station(out):
            logger.message("info",
                f"[{IFACE}] link blip suppressed: station recovered on fast-retry "
                f"{attempt}/{count} (~{int(attempt * delay * 1000)}ms)", _EXTRA_())
            return out
    return None

def _parse_mwlan_text(text):
    """mwlan log 텍스트를 {key: int | [int]} 로 파싱한다. 'key = value'(diag-9098-11ax.sh
    :179 가 가정하는 /proc 포맷)와 'key  value'(mlanutl getlog 공백정렬) 둘 다 수용한다.
    /proc 원본 포맷이 레포 증거로 미확정이라 양쪽 robust 파싱(어느 포맷이든 mwlan_log 채움).
    값이 숫자가 아니거나 키만 있는 잡음/헤더 줄은 무시. 공백구분 다중값(QoS AC별)은 리스트."""
    parsed = {}
    for line in (text or "").splitlines():
        if "=" in line:
            key, rest = line.split("=", 1)
            key, toks = key.strip(), rest.split()
        else:
            toks = line.split()
            if len(toks) < 2:
                continue
            key, toks = toks[0], toks[1:]
        # 키가 단순 식별자(dot11* 등)일 때만 인정 — '=' 포함 요약줄("IEEE 802.11 ... MCS=7")의
        # 공백·콜론 키나 빈 키를 잡키로 저장하지 않는다(link.json 오염 방지).
        if not key.isidentifier() or not toks:
            continue
        # 값 토큰이 전부 정수일 때만 카운터 줄로 인정. int() 가 판단 권위(isdigit 은
        # 다중 dash '--7'·유니코드 digit '²' 를 통과시켜 ValueError 유발). 하나라도
        # 비정수면 헤더/요약 잡음 줄로 보고 통째 skip → ValueError 방지 + 잡키 오염 방지.
        try:
            nums = [int(t) for t in toks]
        except ValueError:
            continue
        parsed[key] = nums[0] if len(nums) == 1 else nums
    return parsed


def parse_mwlan_log():
    # 상주 데몬이므로 catch-all 로 어떤 파싱/IO 예외에도 루프를 죽이지 않는다(OLD 동작 복원).
    try:
        with open(MWLAN_LOG_PATH, "r") as f:
            return _parse_mwlan_text(f.read())
    except Exception as e:
        return {"error": str(e)}

address = ""

def parse_iw_info(output):
    result = {}
    for line in output.splitlines():
        if "addr" in line:
            result["address"] = line.split()[-1]
        elif line.lstrip().startswith("ssid "):
            # Consume only iw's structural delimiter.  Its printable SSID
            # form escapes UTF-8, backslashes, and edge spaces as \xNN.
            token = line.lstrip()[len("ssid "):]
            try:
                result["ssid"] = decode_wpa_ssid_text(token)
            except RoamPolicyError:
                pass
        elif "channel" in line:
            match = re.search(r"channel\s+(\d+)\s+\(([\d]+) MHz\),\s+width:\s+([\d]+ MHz)", line)
            if match:
                result["channel"] = int(match.group(1))
                result["freq"] = int(match.group(2))
                result["width"] = match.group(3)
        elif "txpower" in line:
            result["txpower"] = line.split()[-2]  # Remove dBm
            
    return result

def parse_station_dump(output):
    global address
    result = {}
    for line in output.splitlines():
        stripped = line.strip()
        if stripped.startswith("Station "):
            result["address"] = stripped.split("Station")[1].split("(")[0].strip()
            address = result["address"]
            continue
        key_value = stripped.split(":", 1)
        if len(key_value) == 2:
            key = key_value[0].strip().replace(" ", "_")
            value = key_value[1].strip()
            result[key] = value
    return result

def parse_survey_dump(output):
    lines = output.strip().splitlines()
    survey_data = {}
    current_freq = None

    for line in lines:
        line = line.strip()
        if line.startswith("frequency:"):
            freq_mhz = int(re.findall(r'\d+', line)[0])
            current_freq = str(freq_mhz)
            survey_data[current_freq] = {}
        elif line.startswith("noise:"):
            noise = int(re.findall(r'-?\d+', line)[0])
            survey_data[current_freq]["noise"] = noise
        elif line.startswith("channel active time:"):
            active_time = int(re.findall(r'\d+', line)[0])
            survey_data[current_freq]["active_time_ms"] = active_time
        elif line.startswith("channel busy time:"):
            busy_time = int(re.findall(r'\d+', line)[0])
            survey_data[current_freq]["busy_time_ms"] = busy_time

    return survey_data

def parse_survey_in_use(output):
    """운용 채널(`[in use]`) 행의 누적 active·busy 시간(ms). 없으면 None.

    moal 은 이 행만 연결 이후 누적값을 주고(나머지 행은 마지막 스캔 구간값), 연결할 때마다
    0 부터 다시 센다. opcd 는 이 값의 증가분으로 Network 혼잡(채널 점유율)을 계산한다(#192).
    """
    in_use = None
    for line in output.strip().splitlines():
        line = line.strip()
        if line.startswith("frequency:"):
            if in_use is not None:
                break
            if "[in use]" in line:
                in_use = {"freq": int(re.findall(r'\d+', line)[0])}
        elif in_use is not None and line.startswith("channel active time:"):
            in_use["active_time_ms"] = int(re.findall(r'\d+', line)[0])
        elif in_use is not None and line.startswith("channel busy time:"):
            in_use["busy_time_ms"] = int(re.findall(r'\d+', line)[0])
    if in_use is None or "active_time_ms" not in in_use or "busy_time_ms" not in in_use:
        return None
    return in_use

def survey_in_use_record(output, mono_ms):
    """link.json 의 survey_in_use 레코드. 운용 채널 행이 없으면 None.

    active time 은 드라이버가 벽시계로 세므로, survey 를 읽은 직후의 단조 시각(mono_ms)을
    함께 싣는다. opcd 는 두 증가분을 대조해 시계 조정이 낀 구간을 버린다(#192).
    """
    record = parse_survey_in_use(output) if output else None
    if record:
        record["mono_ms"] = mono_ms
    return record


def radio_log_interval_from_conf(conf, iface, default=None):
    """<iface>.logger.radio_log_interval_sec → logger.radio_log_interval_sec → 기본값.
    정수 0 이상만 인정한다(0=끔, bool·실수·문자열 제외) — 그 밖의 값이면 None."""
    if default is None:
        default = RADIO_LOG_INTERVAL_SEC
    value = conf.get(iface, {}).get("logger", {}).get(
        "radio_log_interval_sec",
        conf.get("logger", {}).get("radio_log_interval_sec", default))
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        return None
    return value


def _make_radio_emitter(address="/dev/log"):
    """radio.log 줄을 syslog local4 로 보내는 함수(rsyslog.conf 의 local4.* 선택자).
    태그 RADIO 는 wifi_ 로 시작하면 안 된다 — rsyslog.conf 의 ^wifi_ 규칙이 logger.log 로
    보내고 멈춰 local4 선택자에 닿지 않는다. 소켓을 열지 못하면 OSError."""
    handler = logging.handlers.SysLogHandler(
        address=address, facility=logging.handlers.SysLogHandler.LOG_LOCAL4)
    handler.setFormatter(logging.Formatter("RADIO %(message)s"))
    radio = logging.getLogger("wifi_logger_link.radio")
    radio.handlers[:] = [handler]
    radio.propagate = False
    radio.setLevel(logging.INFO)
    return radio.info


def _connected_seconds(link):
    """station dump 의 `connected time: N seconds`(parse_station_dump 의 connected_time)."""
    match = re.match(r"\s*(\d+)\s+seconds", str(link.get("connected_time", "")))
    return int(match.group(1)) if match else None


class RadioLog:
    """radio.log(syslog local4) 한 줄을 만든다(#459). 링크 로거가 매 주기 sample() 을 부른다.

    줄: `<iface> bssid=<bssid> ch=<ch> bw=<MHz> bcn=T(+N) miss=T(+N) cu=N%`. bcn·miss 의 T 는
    그 줄 시점의 beaconReceivedCount·beaconMissedCount 값, N 은 직전 줄 이후 증가분이다. cu 는
    운용 채널 survey 의 Δbusy/Δactive 다. 재연결·로밍(bssid·채널 변경, connected time 감소,
    survey 누적값·beaconReceivedCount 감소 — moal 은 연결마다 0 부터 센다)이 구간에 끼면 세 값 모두,
    beaconMissedCount 만 줄면 miss 만 증가분을 내지 않고(bcn·miss 는 `T(-)`, cu 는 '-') 다음 줄은 새 기준에서 센다.
    카운터를 읽지 못하면 bcn·miss 는 '-'다. beaconReceivedCount 는 재연결·로밍 때 0 부터 다시 세므로(보드 실측)
    같은 AP 재연결은 connected time 이 없는 보드에서도 bcn 감소로 드러나고, 그 구간의 miss·cu 도 증가분 없이
    쓴다(#497). cu 는 opcd(#192)와 같은 규칙으로만 낸다: busy·active·단조 시각이 모두
    늘고 |Δactive − Δmono| ≤ RADIO_CU_CLOCK_SLACK_MS 일 때만, busy 가 active 이상이면 100%.
    연결이 끊긴 동안은 reset() 으로 기준을 버리고 줄을 쓰지 않는다.
    """

    def __init__(self, iface, interval_sec):
        self.iface = iface
        self.interval = interval_sec
        self.reset()

    def reset(self):
        self._base = None   # 직전 줄(또는 연결 뒤 첫 표본)
        self._prev = None   # 바로 앞 표본 — 재연결·감소는 연속 표본 사이에서 본다
        self._due = None
        self._tainted = set()

    def sample(self, now, link, info, mwlan_log, survey):
        """주기가 찼으면 줄(str), 아니면 None."""
        if self.interval <= 0:
            return None
        cur = self._read(link, info, mwlan_log, survey)
        if self._base is None:
            self._base = self._prev = cur
            self._due = now + self.interval
            return None
        self._taint(self._prev, cur)
        self._prev = cur
        if now < self._due:
            return None
        text = self._format(self._base, cur)
        self._base = cur
        self._tainted = set()
        self._due += self.interval
        if self._due <= now:
            self._due = now + self.interval
        return text

    @staticmethod
    def _read(link, info, mwlan_log, survey):
        survey = survey or {}
        return {
            "bssid": link.get("address"),
            "channel": info.get("channel"),
            "freq": survey.get("freq", info.get("freq")),
            "width": info.get("width"),
            "conn": _connected_seconds(link),
            "bcn": _counter(mwlan_log or {}, "beaconReceivedCount"),
            "miss": _counter(mwlan_log or {}, "beaconMissedCount"),
            "busy": survey.get("busy_time_ms"),
            "active": survey.get("active_time_ms"),
            "mono": survey.get("mono_ms"),
        }

    def _taint(self, prev, cur):
        def known(key):
            return prev[key] is not None and cur[key] is not None

        # bcn 감소는 재연결이다 — connected time 이 없는 보드에서는 같은 AP 재연결이 이것으로만 드러난다(#497).
        if (any(known(k) and prev[k] != cur[k] for k in ("bssid", "channel", "freq"))
                or any(known(k) and cur[k] < prev[k] for k in ("conn", "busy", "active", "bcn"))):
            self._tainted |= {"bcn", "miss", "cu"}
        if known("miss") and cur["miss"] < prev["miss"]:
            self._tainted.add("miss")

    def _format(self, base, cur):
        def count(key):
            if cur[key] is None:
                return "-"
            if key in self._tainted or base[key] is None or cur[key] < base[key]:
                return f"{cur[key]}(-)"
            return f"{cur[key]}(+{cur[key] - base[key]})"

        width = re.match(r"\d+", str(cur["width"] or ""))
        channel = cur["channel"] if cur["channel"] is not None else "-"
        return (f"{self.iface} bssid={cur['bssid'] or '-'} ch={channel} "
                f"bw={width.group(0) if width else '-'} "
                f"bcn={count('bcn')} miss={count('miss')} cu={self._cu(base, cur)}")

    def _cu(self, base, cur):
        if "cu" in self._tainted or any(
                base[k] is None or cur[k] is None for k in ("busy", "active", "mono")):
            return "-"
        d_busy = cur["busy"] - base["busy"]
        d_active = cur["active"] - base["active"]
        d_mono = cur["mono"] - base["mono"]
        if (d_busy < 0 or d_active <= 0 or d_mono <= 0
                or abs(d_active - d_mono) > RADIO_CU_CLOCK_SLACK_MS):
            return "-"
        return "100%" if d_busy >= d_active else f"{d_busy * 100 // d_active}%"


def _radio_reset():
    if RADIO is not None:
        RADIO.reset()


def _radio_tick(now, link, info, mwlan_log, survey):
    """radio.log 한 주기. 관측 전용 — 어떤 예외도 메인 루프(link.json 생산)로 내보내지 않고,
    예외가 나면 1회 기록하고 radio.log 를 끈다."""
    global RADIO
    if RADIO is None:
        return
    try:
        line = RADIO.sample(now, link, info, mwlan_log, survey)
        if line and RADIO_EMIT is not None:
            RADIO_EMIT(line)
    except Exception as e:
        RADIO = None
        logger.message("warn", f"[{IFACE}] radio log off after error: {e}", _EXTRA_())

def get_ip_info(iface):
    info = {
        "ip_address": None,
        "netmask": None,
        "gateway": None,
    }

    ip_out = run_command(["ip", "addr", "show", iface])
    if ip_out:
        for line in ip_out.splitlines():
            line = line.strip()
            if line.startswith("inet "):
                m = re.search(r"inet\s+(\d+\.\d+\.\d+\.\d+)/(\d+)", line)
                if m:
                    info["ip_address"] = m.group(1)
                    cidr = int(m.group(2))
                    netmask = [str((0xffffffff << (32 - cidr) >> i) & 0xff) for i in (24, 16, 8, 0)]
                    info["netmask"] = ".".join(netmask)
                    break

    route_out = run_command(["ip", "route", "show", "default", "dev", iface])
    if route_out:
        m = re.search(r"default\s+via\s+(\d+\.\d+\.\d+\.\d+)", route_out)
        if m:
            info["gateway"] = m.group(1)

    return info

def parse_eth_info(iface):
    stats = {
        "mac_address": None,
        "ip_address": None,
        "netmask": None,
        "gateway": None,
        "rx_packets": 0,
        "rx_bytes": 0,
        "rx_errors": 0,
        "rx_dropped": 0,
        "tx_packets": 0,
        "tx_bytes": 0,
        "tx_errors": 0,
        "tx_dropped": 0
    }

    ip_out = run_command(["ip", "addr", "show", iface])
    for line in ip_out.splitlines():
        line = line.strip()
        if line.startswith("link/ether"):
            m = re.search(r"link/ether\s+([0-9a-f:]+)", line)
            if m:
                stats["mac_address"] = m.group(1)

    stats.update(get_ip_info(iface))

    # traffic
    with open("/proc/net/dev") as f:
        for line in f:
            if iface + ":" in line:
                parts = line.split(f"{iface}:", 1)[1].split()
                stats.update({
                    "rx_bytes": int(parts[0]),
                    "rx_packets": int(parts[1]),
                    "rx_errors": int(parts[2]),
                    "rx_dropped": int(parts[3]),
                    "tx_bytes": int(parts[8]),
                    "tx_packets": int(parts[9]),
                    "tx_errors": int(parts[10]),
                    "tx_dropped": int(parts[11])
                })
    return stats

def parse_eth_phy(iface):
    out = run_command(["ethtool", iface])
    result = {}

    for line in out.splitlines():
        line = line.strip()
        if line.startswith("Speed:"):
            result["speed"] = line.split(":", 1)[1].strip()
        elif line.startswith("Duplex:"):
            result["duplex"] = line.split(":", 1)[1].strip()
        elif line.startswith("Port:"):
            result["port"] = line.split(":", 1)[1].strip()
        elif line.startswith("Link detected:"):
            val = line.split(":", 1)[1].strip()
            result["link"] = "up" if val == "yes" else "down"

    return result

def is_wpa_running(interface="mlan0"):
    return os.path.exists(f"/run/wpa_supplicant/{interface}")

def is_wifi_connected_wpa(interface="mlan0") -> bool:
    try:
        result = subprocess.check_output(["wpa_cli", "-i", interface, "status"], encoding="utf-8")
        for line in result.splitlines():
            if line.startswith("wpa_state="):
                state = line.split("=")[1]
                return state == "COMPLETED"
        return False
    except subprocess.CalledProcessError:
        return False

# --- supplicant 상태(Phase2a) — SNMP WIFInfoStaSupplicantState 원천 -----------
# 매 주기 wpa_cli status(+필요시 list_networks)를 폴링해 supplicant.json 에
# {wpa_state, temp_disabled} 를 기록한다. wpa_state→MIB enum(invalid/success/
# failure/authenticating) 매핑은 SNMP 소비자(wifi_snmp_pp.py)가 한다. link.json 의
# 미연결 계약(link 섹션 없음 — opcd/passive_roam 의존)을 깨지 않으려 별도 파일로 분리.
SUPP_FILE = "supplicant.json"

def extract_supplicant(status_text, networks_text=""):
    """wpa_cli status(+list_networks) 출력에서 supplicant '사실'만 추출.
    {wpa_state: <str>, temp_disabled: <bool>, ssid: <str>}. temp_disabled 는 인증
    반복실패로 wpa_supplicant 가 네트워크를 일시비활성([TEMP-DISABLED]) 했는지 —
    폴링으로 잡히는 실패(3) 신호다(단발 실패는 1Hz 사이로 빠질 수 있음).

    ssid 는 link.json info.ssid 의 원천이다. `iw <IFACE> info` 는 managed STA 에서
    ssid 줄을 출력하지 않고(AP 모드 전용 필드), SSID 를 싣던 `iw link` 는 station
    dump 로 대체되면서 빠졌다. wpa_cli status 는 이미 매 주기 호출되므로 추가
    subprocess 없이 SSID 를 얻는 유일한 경로다. 미연결이면 빈 문자열."""
    wpa_state = ""
    ssid = ""
    for line in (status_text or "").splitlines():
        if not wpa_state and line.startswith("wpa_state="):
            wpa_state = line.split("=", 1)[1].strip()
        elif not ssid and line.startswith("ssid="):
            # CTRL_IFACE status 는 upstream printf_encode 형식 → 정확한 UTF-8 로 복원.
            try:
                ssid = decode_wpa_ssid_text(line.split("=", 1)[1].strip())
            except RoamPolicyError:
                ssid = ""
    # single-station/single-network 전제: list_networks 에 [TEMP-DISABLED] 가 하나라도
    # 있으면 실패로 본다. TODO(dual-station): 다중 프로파일 시 대상 네트워크 행의 flags 만
    # 검사해야 타 네트워크 disable 의 오귀속을 막는다.
    temp_disabled = "[TEMP-DISABLED]" in (networks_text or "")
    return {"wpa_state": wpa_state, "temp_disabled": temp_disabled, "ssid": ssid}

def write_supplicant_json(log_dir, supp):
    """supplicant.json 을 atomic(tmp+fsync+rename)으로 기록 — SNMP pass_persist 가
    동시 read 하므로 torn read 방지(save_db 와 동일 패턴). 보조 파일이므로 기록 실패가
    주 link 로깅 루프를 죽이지 않도록 OSError 를 삼키고 로그만 남긴다."""
    try:
        tmp_path = os.path.join(log_dir, SUPP_FILE + ".tmp")
        final_path = os.path.join(log_dir, SUPP_FILE)
        with open(tmp_path, "w", encoding="utf-8") as f:
            json.dump(supp, f)
            f.flush()
            os.fsync(f.fileno())
        os.rename(tmp_path, final_path)
    except OSError as e:
        logger.message("err", f"[{IFACE}] supplicant.json write failed: {e}", _EXTRA_())

def poll_supplicant(interface):
    """wpa_cli 로 현재 supplicant 상태를 읽어 extract_supplicant dict 반환.
    list_networks(temp-disable 판정용)는 status 가 유효하고 COMPLETED 가 아닐 때만 호출
    (wpa 무응답=빈 status 면 list_networks 도 무의미 → 생략, 불필요 subprocess 절감)."""
    status = run_command(["wpa_cli", "-i", interface, "status"]) or ""
    networks = ""
    if status and "wpa_state=COMPLETED" not in status:
        networks = run_command(["wpa_cli", "-i", interface, "list_networks"]) or ""
    return extract_supplicant(status, networks)

_prev_tx_failed = None
_prev_tx_retries = None

def check_tx_spike(link_data):
    """tx_failed / tx_retries 급증 감지 → syslog 기록"""
    global _prev_tx_failed, _prev_tx_retries

    try:
        cur_fail = int(link_data.get("tx_failed", 0))
        cur_retry = int(link_data.get("tx_retries", 0))
    except (ValueError, TypeError):
        return

    if _prev_tx_failed is not None:
        d_fail = cur_fail - _prev_tx_failed
        d_retry = cur_retry - _prev_tx_retries
        if d_fail >= SPIKE_THRESHOLD_FAIL:
            logger.message("warn",
                f"[{IFACE}] TX_FAIL spike: +{d_fail} (total {cur_fail})", _EXTRA_())
        if d_retry >= SPIKE_THRESHOLD_RETRY:
            logger.message("warn",
                f"[{IFACE}] TX_RETRY spike: +{d_retry} (total {cur_retry})", _EXTRA_())

    _prev_tx_failed = cur_fail
    _prev_tx_retries = cur_retry


# RX 불일치 감지(디버깅 보조 로그) — 펌웨어는 유니캐스트를 받는데 호스트로 거의 안 올라오는 상태.
# 같은 AP 에 같은 MAC 이 둘 붙으면(동적 클론 잔존) wpa 는 COMPLETED 인 채 유니캐스트 무수신이
# 이어지고, 브로드캐스트는 계속 올라온다(2026-10-21 cts-wlan 실측 10s 창, ping 5/s:
# 좀비 fw 유니캐스트 20/31 · 호스트 2/0, 정상 51/50/53 · 51/50/52). 그래서 유니캐스트끼리 비교한다.
# - 펌웨어 유니캐스트 = dot11ReceivedFragmentCount − dot11GroupReceivedFrameCount
# - 호스트 유니캐스트 = netdev + 브리지 w2p − 2 × 호스트 브로드캐스트. 무선 IP 가 있으면 브리지가
#   eth0 으로 넘긴 IPv4 유니캐스트는 moal_recv_packet 의 rx_packets++ 앞에서 빠지고, 그룹 프레임은
#   복제+스택 배달로 양쪽에 잡힌다. 펌웨어가 센 그룹 프레임이 호스트에 다 오지는 않으므로(11:34 실측 그룹 173 >
#   브리지 111) 호스트 브로드캐스트는 min(그룹, netdev, 브리지) 로 상한을 잡는다.
# - 이 값은 실제보다 작을 수 있다. 남에게 가는 ARP 응답 같은 유니캐스트도 양쪽에 잡혀(드라이버
#   moal_bridge.c 의 clone+스택 배달) 브로드캐스트로 보고 빼게 된다. 호스트가 받은 수가 펌웨어
#   유니캐스트의 3/4 이상이면 다 도착했을 수도 있으므로 의심으로 보지 않는다(#667: 랩 시험에 남은
#   경고 70건은 0.95 이상, 위 좀비는 0.5 이하). 대신 브로드캐스트가 그만큼 많은 창의 좀비는 놓친다.
#   bridge_local_hairpin=1 이면 보드가 eth0 으로 보낸 프레임도 w2p 에 들어가 조금 더 놓칠 수 있다.
RX_MISMATCH_ENABLED = True  # 코드 폴백 — 템플릿 <iface>.logger.rx_mismatch_enabled 와 fail-same
RX_MISMATCH_WINDOW_SEC = 10.0
RX_MISMATCH_MIN_FW = 20
# 의심 보고 최소 간격 — 디버깅 보조 로그가 logger.log 를 채우지 않게 한다(운용 무영향).
RX_MISMATCH_REPORT_GAP_SEC = 60.0
NETDEV_RX_PATH_FMT = "/sys/class/net/{}/statistics/rx_packets"
BRIDGE_STATS_PATH = "/sys/kernel/moal_bridge/stats"


def _parse_bridge_w2p(text, iface):
    """moal 브리지 stats 에서 iface 쪽 무선→유선 방향으로 브리지가 가져간 프레임 수
    (w2p fwd+drop+err+oom). 브리지 비활성이거나 다른 iface 의 브리지면 None.
    판정은 0/비0 만 보므로 drop/err 중복 집계는 무해하다."""
    w2p = None
    br_iface = None
    for line in text.splitlines():
        if line.startswith("w2p "):
            fields = {}
            for kv in line.split()[1:]:
                k, _, v = kv.partition("=")
                fields[k] = v
            try:
                w2p = sum(int(fields[k]) for k in ("fwd", "drop", "err", "oom"))
            except (KeyError, ValueError):
                return None
        elif line.startswith("iface="):
            br_iface = line.split()[0].partition("=")[2]
    return w2p if br_iface == iface else None


def _read_int(path):
    try:
        with open(path) as f:
            return int(f.read().strip())
    except (OSError, ValueError):
        return None


def _read_bridge_w2p(iface):
    try:
        with open(BRIDGE_STATS_PATH) as f:
            return _parse_bridge_w2p(f.read(), iface)
    except OSError:
        return None


class RxMismatchDetector:
    """창(window_sec)마다 펌웨어/호스트 유니캐스트 증가량을 비교해 사건당 의심 1줄, 해소 1줄을
    (level, text) 로 돌려준다. 의심 = 호스트가 펌웨어의 1/4 미만, 해소 = 1/2 이상. 펌웨어 유니캐스트가
    min_fw 미만인 창은 판정하지 않는다. 호스트가 받은 전체 수(netdev·브리지 중 큰 쪽)가 펌웨어
    유니캐스트의 3/4 이상인 창은 의심으로 보지 않는다. 의심 보고는 report_gap_sec 에 1번이고,
    보고하지 않은 사건은 해소도 남기지 않는다."""

    def __init__(self, window_sec, min_fw, report_gap_sec):
        self.window_sec = window_sec
        self.min_fw = min_fw
        self.report_gap_sec = report_gap_sec
        self._base = None         # (t, fw, group, netdev, bridge, bcn)
        self._since = None        # 진행 중 사건의 시작 시각
        self._reported = False    # 진행 중 사건을 로그로 남겼는지
        self._last_report = None  # 마지막 의심 보고 시각

    def update(self, now, fw, group, netdev, bridge, bcn):
        if fw is None or netdev is None:
            return None
        cur = (now, fw, group if group is not None else 0, netdev, bridge, bcn)
        base = self._base
        if (base is None or now - base[0] > 2 * self.window_sec
                or (base[4] is None) != (bridge is None)):
            # 첫 표본 / 갱신이 멈췄던 구간(미연결) / 브리지 유무 변화 → 기준점만 다시 잡는다
            self._base = cur
            return None
        if now - base[0] < self.window_sec:
            return None
        self._base = cur
        d_fw, d_grp, d_net = fw - base[1], cur[2] - base[2], netdev - base[3]
        d_br = bridge - base[4] if bridge is not None else 0
        if min(d_fw, d_grp, d_net, d_br) < 0:
            # 카운터 리셋(fw_reload·netdev 재생성) — 이 창은 판정하지 않는다
            return None
        fw_uc = d_fw - d_grp
        if bridge is not None:
            host_uc = d_net + d_br - 2 * min(d_grp, d_net, d_br)
        else:
            host_uc = d_net - min(d_grp, d_net)
        if fw_uc < self.min_fw:
            return None
        d_bcn = bcn - base[5] if bcn is not None and base[5] is not None else None
        maybe_delivered = max(d_net, d_br) * 4 >= fw_uc * 3
        suspect = (host_uc * 4 < fw_uc and not maybe_delivered
                   and (d_bcn is None or d_bcn > 0))
        gap_elapsed = (self._last_report is None
                       or now - self._last_report >= self.report_gap_sec)
        if self._since is not None:
            if host_uc * 2 >= fw_uc:
                duration = int(now - self._since)
                self._since = None
                if self._reported:
                    return ("info", f"RX_MISMATCH cleared after {duration}s: "
                                    f"fw_unicast=+{fw_uc} host_unicast={host_uc:+d}")
                return None
            # 보고 간격 때문에 억제된 사건이 계속되면 간격이 지난 첫 의심 창에서 보고한다
            if self._reported or not (suspect and gap_elapsed):
                return None
        elif suspect:
            self._since = base[0]
            if not gap_elapsed:
                self._reported = False
                return None
        else:
            return None
        self._reported = True
        self._last_report = now
        br_txt = f"+{d_br}" if bridge is not None else "n/a"
        bcn_txt = f"+{d_bcn}" if d_bcn is not None else "n/a"
        return ("warn", f"RX_MISMATCH suspect (duplicate MAC or key mismatch): "
                        f"fw_unicast=+{fw_uc} host_unicast={host_uc:+d} "
                        f"(netdev=+{d_net} bridge={br_txt} group=+{d_grp}) "
                        f"beacon={bcn_txt} in {int(now - base[0])}s")


_rx_mismatch = RxMismatchDetector(RX_MISMATCH_WINDOW_SEC, RX_MISMATCH_MIN_FW,
                                  RX_MISMATCH_REPORT_GAP_SEC)
_rx_mismatch_disabled = False


def rx_mismatch_enabled_from_conf(conf, iface):
    """<iface>.logger.rx_mismatch_enabled → logger.rx_mismatch_enabled → 코드 기본값.
    JSON boolean 만 인정한다(문자열 "false" 를 켜짐으로 읽지 않게) — 그 밖의 값이면 None."""
    value = conf.get(iface, {}).get("logger", {}).get(
        "rx_mismatch_enabled",
        conf.get("logger", {}).get("rx_mismatch_enabled", RX_MISMATCH_ENABLED))
    return value if isinstance(value, bool) else None


def _counter(mwlan_log, *keys):
    """첫 번째로 있는 키의 정수 카운터. 같은 카운터가 드라이버 /proc 와 getlog 에서 이름이 다르다
    (dot11Group* / dot11Multicast*, README_MLAN) — wifi_snmp_pp.py 와 같이 둘 다 받는다."""
    for key in keys:
        value = mwlan_log.get(key)
        if isinstance(value, int):
            return value
    return None


def check_rx_mismatch(mwlan_log, now):
    """RX 불일치 판정 → 의심/해소 시 syslog 기록 (local0 → logger.log).
    디버깅 보조 기능이라 어떤 예외도 메인 루프로 내보내지 않는다 — 예외가 나면 1회 기록하고
    이 프로세스에서는 끈다(link.json 생산 등 운용 경로 무영향)."""
    global _rx_mismatch_disabled
    if _rx_mismatch_disabled:
        return
    try:
        event = _rx_mismatch.update(
            now,
            _counter(mwlan_log, "dot11ReceivedFragmentCount"),
            _counter(mwlan_log, "dot11GroupReceivedFrameCount", "dot11MulticastReceivedFrameCount"),
            _read_int(NETDEV_RX_PATH_FMT.format(IFACE)),
            _read_bridge_w2p(IFACE),
            _counter(mwlan_log, "beaconReceivedCount"))
        if event:
            logger.message(event[0], f"[{IFACE}] {event[1]}", _EXTRA_())
    except Exception as e:
        _rx_mismatch_disabled = True
        try:
            logger.message("warn", f"[{IFACE}] RX_MISMATCH check disabled: {e}", _EXTRA_())
        except Exception:
            pass


# 송신 멈춤 판정(#631) — 연결은 유지되는데 보낸 프레임이 나가지 않는 상태.
# 드라이버가 펌웨어에 넘긴 프레임 수와 펌웨어가 보내는 데 성공한 수를 비교한다. 보드 실측:
# 정상은 대량 전송 51554/51556·소량 60/60, 2-word 고정 속도로 멈춘 뒤에는 60/2(송신 실패 0),
# 모두 실패하는 고정 속도에서는 102/1(실패 102). tx_failed 만 보면 앞의 멈춤을 놓친다.
# - 넘긴 수 = station dump tx packets − TransmitMSDUinAMSDUCount. 펌웨어는 A-MSDU 묶음 하나를 1 로
#   세므로 묶어 보낸 프레임은 뺀다. 묶음 수는 호스트가 묶을 때 세므로 멈춘 동안에도 늘고, 그래서
#   보낸 수에 더하면 멈춤을 놓친다.
# - 보낸 수 = dot11TransmittedFrameCount
# 판정이 서면 근거를 /run/wifi/<iface>.tx-stall 에 쓴다. wifi_checker.sh 가 읽어 재연결한다
# (<iface>.checker.TX_STALL_RECONNECT, 기본 꺼짐).
TX_STALL_ENABLED = True  # 코드 폴백 — 템플릿 <iface>.logger.tx_stall_enabled 와 fail-same
TX_STALL_WINDOW_SEC = 10.0
TX_STALL_MIN_HANDED = 10
TX_STALL_WINDOWS = 3
TX_STALL_GAP_SEC = 60.0
WIFI_RUN_DIR = "/run/wifi"


class TxStallDetector:
    """창(window_sec)마다 넘긴 수와 보낸 수의 증가량을 비교한다. 보낸 수가 넘긴 수의 1/2 미만인 창이
    windows 번 이어지고 그 창들을 합쳐 1/4 미만이면 (level, text) 로 의심 1줄, 1/2 이상인 창이 나오면
    해소 1줄을 돌려준다. 창마다 1/4 을 넘는지 보지 않는 것은 멈춘 동안에도 스캔 전후에는 일부가 나가기
    때문이다(보드 실측: 이어진 창에서 50 중 6, 58 중 21).
    두 수가 모두 min_handed 미만인 창은 세지도 끊지도 않지만, 세는 창 사이가 gap_sec 를 넘으면 처음부터
    센다. 넘긴 수를 먼저 읽으므로 그 사이에 몰아 보낸 프레임은 보낸 수에 먼저 잡힌다 — 넘긴 수가 적어도
    보낸 수가 min_handed 이상이면 정상 창이다. AP 가 바뀌거나 connected time·비콘·카운터 가운데 하나라도 줄면(재연결) 기준을 다시 잡는다.
    재연결하면 묶음 수만 0 이 되고 넘긴 수는 이어지므로, 계산한 값이 아니라 원래 값을 각각 본다.
    stalled 는 판정이 서 있는 동안의 근거(dict)이고, 의심이 이어지는 동안 창마다 새 dict 로 바뀐다."""

    def __init__(self, window_sec, min_handed, windows, gap_sec):
        self.window_sec = window_sec
        self.min_handed = min_handed
        self.windows = windows
        self.gap_sec = gap_sec
        self._since = None   # 사건의 시작 — 재연결을 넘어 해소될 때까지 유지한다
        self.reset()

    def reset(self):
        """연결이 끊기거나 카운터를 읽지 못하면 부른다. 다음 표본이 새 기준이 된다."""
        self.stalled = None
        self._prev = None    # 바로 앞 표본 — 재연결은 연속 표본 사이에서 본다
        self._base = None    # 현재 창의 시작 표본
        self._recent = []    # 이어진 1/2 미만 창 가운데 마지막 windows 개: (시작 표본, 넘긴 수, 보낸 수)
        self._last = None    # 그 마지막 창이 끝난 시각
        self._start = None   # 합이 1/4 미만이 된 첫 창의 시작 표본

    def update(self, now, bssid, conn, bcn, handed, bundled, sent, failed):
        if handed is None or bundled is None or sent is None:
            self.reset()
            return None
        cur = (now, bssid, (conn, bcn, handed, bundled, sent, failed))
        prev = self._prev
        if prev is None or prev[1] != bssid or any(
                a is not None and b is not None and b < a for a, b in zip(prev[2], cur[2])):
            self.reset()
            self._prev = self._base = cur
            return None
        self._prev = cur
        span = now - self._base[0]
        if span < self.window_sec:
            return None
        base, self._base = self._base, cur
        if span > 2 * self.window_sec:
            self._recent = []
            return None
        d_handed, d_sent, _ = self._delta(base, cur)
        if d_handed < self.min_handed and d_sent < self.min_handed:
            return None
        if d_sent * 2 >= d_handed:
            self._recent = []
            self.stalled = None
            if self._since is None:
                return None
            duration, self._since = int(now - self._since), None
            return ("info", f"TX_STALL cleared after {duration}s: handed=+{d_handed} sent=+{d_sent}")
        if self._recent and now - self._last > self.gap_sec:
            self._recent = []
        self._recent = [*self._recent, (base, d_handed, d_sent)][-self.windows:]
        self._last = now
        if (len(self._recent) < self.windows
                or sum(w[2] for w in self._recent) * 4 >= sum(w[1] for w in self._recent)):
            self._start = None
            return None
        if self._start is None:
            self._start = self._recent[0][0]
        first = self.stalled is None
        if self._since is None:
            self._since = self._start[0]
        d_handed, d_sent, d_failed = self._delta(self._start, cur)
        self.stalled = {"handed": d_handed, "sent": d_sent, "failed": d_failed,
                        "seconds": int(now - self._start[0])}
        if not first:
            return None
        return ("warn", f"TX_STALL suspect: handed=+{d_handed} sent=+{d_sent} "
                        f"failed=+{d_failed} in {int(now - self._start[0])}s")

    @staticmethod
    def _delta(base, cur):
        _, _, handed0, bundled0, sent0, failed0 = base[2]
        _, _, handed1, bundled1, sent1, failed1 = cur[2]
        failed = failed1 - failed0 if failed0 is not None and failed1 is not None else 0
        return max(0, (handed1 - handed0) - (bundled1 - bundled0)), sent1 - sent0, failed


_tx_stall = TxStallDetector(TX_STALL_WINDOW_SEC, TX_STALL_MIN_HANDED, TX_STALL_WINDOWS,
                            TX_STALL_GAP_SEC)
_tx_stall_written = {}   # 상태 파일에 마지막으로 쓴 근거. None 이면 파일이 없다({} = 시작 때, 모름)
_tx_stall_disabled = False


def tx_stall_enabled_from_conf(conf, iface):
    """<iface>.logger.tx_stall_enabled → logger.tx_stall_enabled → 코드 기본값.
    JSON boolean 만 인정한다 — 그 밖의 값이면 None."""
    value = conf.get(iface, {}).get("logger", {}).get(
        "tx_stall_enabled",
        conf.get("logger", {}).get("tx_stall_enabled", TX_STALL_ENABLED))
    return value if isinstance(value, bool) else None


def _uptime():
    """/proc/uptime 과 같은 시계. 장치 시각이 바뀌어도 상태 파일의 나이가 틀리지 않게 한다."""
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def _roam_condition():
    return lease_active(roam_state_paths(IFACE)[0])


def _tx_stall_path():
    return os.path.join(WIFI_RUN_DIR, f"{IFACE}.tx-stall")


def _write_tx_stall(stalled, bssid, signal_dbm):
    os.makedirs(WIFI_RUN_DIR, exist_ok=True)
    path = _tx_stall_path()
    fields = {"up": int(_uptime()), "bssid": bssid, **stalled, "signal": signal_dbm}
    with open(f"{path}.tmp", "w", encoding="ascii") as f:
        f.writelines(f"{key}={value}\n" for key, value in fields.items())
    os.replace(f"{path}.tmp", path)


def _tx_stall_reset_file():
    """판정이 없으면 상태 파일도 없다. 앞서 돌던 프로세스가 남긴 파일도 처음에 지운다.
    지우지 못해도 넘어간다 — 새로 쓰지 않는 파일은 wifi_checker.sh 가 30초 뒤부터 무시한다."""
    global _tx_stall_written
    if _tx_stall_written is None:
        return
    try:
        os.unlink(_tx_stall_path())
    except OSError:
        pass
    _tx_stall_written = None


def _tx_stall_reset():
    """연결이 끊기면 판정을 거둔다."""
    _tx_stall.reset()
    _tx_stall_reset_file()


def check_tx_stall(link_data, mwlan_log, now):
    """송신 멈춤 판정 → 의심/해소를 logger.log 에 기록하고 상태 파일을 맞춘다. 관측 기능이라 어떤
    예외도 메인 루프로 내보내지 않는다 — 예외가 나면 1회 기록하고 끈다. 꺼진 뒤에는 상태 파일만 치운다."""
    global _tx_stall_written, _tx_stall_disabled
    if _tx_stall_disabled:
        _tx_stall_reset_file()
        return
    try:
        try:
            handed = int(link_data["tx_packets"])
        except (KeyError, ValueError):
            handed = None
        event = _tx_stall.update(
            now, link_data.get("address"), _connected_seconds(link_data),
            _counter(mwlan_log, "beaconReceivedCount"), handed,
            _counter(mwlan_log, "TransmitMSDUinAMSDUCount"),
            _counter(mwlan_log, "dot11TransmittedFrameCount"),
            _counter(mwlan_log, "dot11FailedCount"))
        stalled = _tx_stall.stalled
        signal_dbm = (str(link_data.get("signal", "")).split() or ["-"])[0]
        if event:
            level, text = event
            if level == "warn":
                text += f" (signal={signal_dbm} roaming={int(_roam_condition())})"
            logger.message(level, f"[{IFACE}] {text}", _EXTRA_())
        if stalled is None:
            _tx_stall_reset_file()
        elif stalled is not _tx_stall_written:
            _write_tx_stall(stalled, link_data.get("address"), signal_dbm)
            _tx_stall_written = stalled
    except Exception as e:
        _tx_stall_disabled = True
        try:
            logger.message("warn", f"[{IFACE}] TX_STALL check disabled: {e}", _EXTRA_())
        except Exception:
            pass


_RE_RA_LOW = re.compile(r"Low\s*:\s*(\d+)")
_RE_RA_HIGH = re.compile(r"High\s*:\s*(\d+)")
_RE_RA_IV = re.compile(r"Eval Timer interval\s*:\s*(\d+)")
_RE_ANT_TX = re.compile(r"Mode of Tx path is\s*(0x[0-9a-fA-F]+)")
_RE_ANT_RX = re.compile(r"Mode of Rx path is\s*(0x[0-9a-fA-F]+)")
_RE_ANT_HTS = re.compile(r"user_htstream=(0x[0-9a-fA-F]+)")
_RE_MCS_HT = re.compile(r"HT\s+\(11n\)\s*:\s*(.+?)\s*$", re.M)
_RE_MCS_VTX = re.compile(r"VHT Tx:\s*(0x[0-9a-fA-F]+)")
_RE_MCS_VRX = re.compile(r"VHT Rx:\s*(0x[0-9a-fA-F]+)")
_RE_MCS_HTX = re.compile(r"HE Tx:\s*(0x[0-9a-fA-F]+)")
_RE_MCS_HRX = re.compile(r"HE Rx:\s*(0x[0-9a-fA-F]+)")


def _norm_rate_adapt(text):
    """mlanutl rate_adapt_cfg 출력 -> 비교용 정규 문자열. 파싱 실패 시 None."""
    if not text or "RateAdapt" not in text:
        return None
    if "Legacy RateAdapt Enabled" in text:
        return "legacy"
    _iv = _RE_RA_IV.search(text)
    iv = _iv.group(1) if _iv else "?"
    if "Dynamic rate adaptation" in text:
        return f"SR dyn/dyn iv={iv}"
    low, high = _RE_RA_LOW.search(text), _RE_RA_HIGH.search(text)
    if not (low and high):
        return None
    return f"SR {low.group(1)}/{high.group(1)} iv={iv}"


def _norm_antcfg(text):
    """mlanutl antcfg 출력 -> 비교용 정규 문자열. 파싱 실패 시 None."""
    tx, rx = _RE_ANT_TX.search(text or ""), _RE_ANT_RX.search(text or "")
    if not (tx and rx):
        return None
    hts = _RE_ANT_HTS.search(text)
    return f"tx={tx.group(1)} rx={rx.group(1)} hts={hts.group(1) if hts else '?'}"


def _norm_mcs_tier(text):
    """mlanutl mcstiercfg 출력 -> 비교용 정규 문자열. 파싱 실패 시 None.

    출력에 섞여 있는 'NSS limit (antcfg)' 줄은 antcfg 항목이 따로 보므로 제외해
    두 신호가 서로 독립적으로 움직이게 한다.
    """
    ht = _RE_MCS_HT.search(text or "")
    vtx, vrx = _RE_MCS_VTX.search(text or ""), _RE_MCS_VRX.search(text or "")
    if not (ht and vtx and vrx):
        return None
    htx, hrx = _RE_MCS_HTX.search(text), _RE_MCS_HRX.search(text)
    he = f"{htx.group(1)}/{hrx.group(1)}" if (htx and hrx) else "?/?"
    # NSS 토큰만 쓰면 HT MCS 상한 변화(0~7 -> 0~15)를 놓친다. 줄 전체를 공백
    # 정규화해 상한까지 비교 대상에 넣는다(PR #206 Codex P2).
    ht_v = " ".join(ht.group(1).split())
    return f"HT={ht_v} VHT={vtx.group(1)}/{vrx.group(1)} HE={he}"


# (이름, mlanutl 서브커맨드, 정규화 함수) — 한 tick 에 하나씩 라운드로빈으로 본다.
FWCFG_WATCH_TABLE = (
    ("rate_adapt", "rate_adapt_cfg", _norm_rate_adapt),
    ("antcfg", "antcfg", _norm_antcfg),
    ("mcs_tier", "mcstiercfg", _norm_mcs_tier),
)

_fwcfg_prev = {}
_fwcfg_deadline = 0.0
_fwcfg_index = 0
_fwcfg_initialized = False

def _sample_fwcfg(entry):
    """설정 하나를 GET·정규화하고, 값이 바뀌었을 때만 기록한다."""
    name, sub, norm = entry
    cur = norm(run_command(["mlanutl", IFACE, sub]))
    if cur is None:
        return
    prev = _fwcfg_prev.get(name)
    if prev is None:
        logger.message("info", f"[{IFACE}] fwcfg_watch baseline {name}: {cur}", _EXTRA_())
    elif cur != prev:
        logger.message("warn",
            f"[{IFACE}] fwcfg_watch CHANGED {name}: {prev} -> {cur}", _EXTRA_())
    _fwcfg_prev[name] = cur


def check_fw_settings(now):
    """FW 커스텀 설정(rate_adapt/antcfg/mcs_tier)을 저빈도로 폴링해 변화만 기록한다.

    관측 전용이다 — 복구하지 않는다. 강제 복구는 pre-association 재적용이 필요해
    드라이버 재적재·재부팅 정책과 얽히므로 별도 설계 대상이다(mcs_tier 만 예외적으로
    wifi_event.sh 가 복구 훅을 갖고 있다).

    평상시에는 아무것도 남기지 않고(설정별 최초 1회 baseline info 제외) 변화 시에만
    warn 을 내보낸다. 같은 로그 스트림의 TX_FAIL/TX_RETRY spike 와 타임스탬프로 바로
    대조할 수 있다. eth0 에는 mlanutl 이 없으므로 mlan* 에서만 동작한다.
    """
    global _fwcfg_deadline, _fwcfg_index, _fwcfg_initialized
    if FWCFG_WATCH_SEC <= 0 or not IFACE.startswith("mlan"):
        return
    if now < _fwcfg_deadline:
        return
    _fwcfg_deadline = now + FWCFG_WATCH_SEC
    # 첫 호출에는 전 항목의 baseline 을 한 번에 잡는다. 라운드로빈으로 하나씩 잡으면
    # mcs_tier 는 2주기(기본 120s) 뒤에야 처음 읽히는데, 이 로거는 wifi_init 이
    # supplicant 를 띄운 뒤에 기동하므로(After=wifi_init.service, 실측 0.6s 차) 그
    # 사이 첫 association 이 값을 되돌리면 되돌아간 값이 baseline 이 되어 CHANGED 가
    # 영영 나지 않는다(PR #206 Codex P2). 이후 주기는 부하를 위해 라운드로빈한다.
    # 초기화 여부는 baseline 성공과 분리해 추적한다. `_fwcfg_prev` 가 비었는지로
    # 판정하면 GET 이 전부 실패하는 구간(FW/드라이버 ioctl 장애)에서 매 주기 전량
    # 스윕을 반복해, run_command 타임아웃 3s x 3 = 최대 9s 동안 link.json 생산이
    # 멈춘다. 실패한 baseline 은 이후 라운드로빈에서 주기당 1회씩 재시도된다
    # (PR #206 Codex P2).
    if not _fwcfg_initialized:
        _fwcfg_initialized = True
        for entry in FWCFG_WATCH_TABLE:
            _sample_fwcfg(entry)
        return
    _sample_fwcfg(FWCFG_WATCH_TABLE[_fwcfg_index % len(FWCFG_WATCH_TABLE)])
    _fwcfg_index += 1


_empty_json = b'{}\n'

def _write_empty_link():
    path = os.path.join(LOG_DIR, "link.json")
    with open(path, 'wb') as f:
        f.write(_empty_json)

SYSFS_NET = "/sys/class/net"
_MAC_RE = re.compile(r"[0-9a-f]{2}(?::[0-9a-f]{2}){5}")

def _own_mac():
    """인터페이스 자기 MAC(sysfs). 런타임 MAC 변경도 따르도록 매 주기 읽는다.
    읽기 실패·형식 이상이면 None — 인터페이스가 사라지는 경합(fw_reload 등)에서
    예외로 로거가 죽어 재시작 한도에 걸리지 않게 한다(#406)."""
    try:
        with open(os.path.join(SYSFS_NET, IFACE, "address")) as f:
            mac = f.read().strip().lower()
    except OSError:
        return None
    return mac if _MAC_RE.fullmatch(mac) else None

def _write_disconnected_link():
    """미연결 link.json: link 섹션 없이 자기 MAC(info.address)만 쓴다(#406).
    소비자는 모두 link.address 로 접속을 판정하므로 미연결 판정은 그대로이고,
    GetDeviceInfo·SNMP 의 무선 MAC 만 비지 않게 된다. ssid·channel·IP 같은 다른
    info 필드는 소비자가 접속 판정 없이 보고하므로 쓰지 않는다. MAC 을 못 읽으면 '{}'."""
    mac = _own_mac()
    if mac is None:
        _write_empty_link()
        return
    save_db({"date": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
             "info": {"address": mac}}, LOG_DIR)

def _ensure_own_mac(info):
    """`iw info` 가 실패해 address 가 비면 sysfs 자기 MAC 으로 채운다(#406 의 미연결과 같은 증상)."""
    if not info.get("address"):
        mac = _own_mac()
        if mac:
            info["address"] = mac
    return info

def main():
    os.makedirs(LOG_DIR, exist_ok=True)
    while True:
        # 주기 = 고정 sleep 이 아니라 마감 기준 — 폴링 작업(wpa_cli/iw/ip/fsync) 소요를
        # 차감해야 실주기가 LOOP_INTERVAL 을 지킨다. 고정 sleep 이면 부하 시 실주기가
        # roam tick(1s) 을 넘어 매 tick 신선한 link.json 보장이 깨진다(#162 리뷰).
        cycle_start = time.monotonic()
        if not os.path.exists(f"/sys/class/net/{IFACE}"):
            _radio_reset()
            _tx_stall_reset()
            logger.message("info", f"[{IFACE}] waiting for interface...", _EXTRA_())
            time.sleep(1)
            continue

        if IFACE == "eth0":
            eth_stats = {
                "info": parse_eth_info("eth0"),
                "phy": parse_eth_phy("eth0")
            }
            data = {
                "date": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                "eth_stats": eth_stats
            }
            save_db(data, LOG_DIR)
            time.sleep(max(0.0, LOOP_INTERVAL - (time.monotonic() - cycle_start)))
            continue

        # FW 설정 관측은 연결 여부와 무관하게 수행한다. mcs_tier 첫-assoc 리셋과
        # rate_adapt 되돌림은 association 창 안에서 벌어지므로, 연결 성립 후에만
        # 보면 첫 baseline 자체가 이미 되돌아간 값이 된다(PR #206 Codex P2).
        check_fw_settings(cycle_start)

        if not is_wpa_running(IFACE):
            # wpa 미실행 → supplicant 무효. link.json 은 미연결 형식(link 섹션 없음).
            write_supplicant_json(LOG_DIR, {"wpa_state": "", "temp_disabled": False})
            _radio_reset()
            _tx_stall_reset()
            _write_disconnected_link()
            time.sleep(1)
            continue

        # supplicant 상태(연결/인증중/실패)를 매 주기 기록 — SNMP SupplicantState 원천.
        # station dump 분기(미연결 시 link 섹션 없이 continue)보다 먼저 써, 인증중/실패도 포착한다.
        supp = poll_supplicant(IFACE)
        write_supplicant_json(LOG_DIR, supp)

        # station dump로 연결 판별 (iw link 대체).
        # 단일 조회로 시작하고, 공백/무효면 fast-retry로 넘긴다 → 끊김 억제 윈도우가
        # 설정된 fast-retry(count*delay)와 정확히 일치한다(run_command_with_retry의 추가
        # 0.1s 재시도가 윈도우를 ~300ms로 늘리던 문제 제거).
        link_out = run_command(["iw", IFACE, "station", "dump"])
        if not (link_out and validate_station(link_out)):
            # reconfigure/select_network로 인한 100~200ms 순간 끊김을 끊김으로 표시하지
            # 않도록 빠르게 재시도. 윈도우 안에서 회복되면 정상 처리로 진행한다.
            link_out = fast_retry_station_dump(LINK_RETRY_COUNT, LINK_RETRY_DELAY)
        if not link_out:
            _radio_reset()
            _tx_stall_reset()
            _write_disconnected_link()
            time.sleep(1)
            continue

        link_data = parse_station_dump(link_out)

        # iw info는 매 주기 호출 (ssid·channel·width·txpower가 같은 AP에서도 변할 수 있어 캐시 시 stale)
        info_out = run_command_with_retry(["iw", IFACE, "info"], validate_fn=validate_info)

        channel_out = run_command(["iw", IFACE, "survey", "dump"])
        survey_mono_ms = int(time.monotonic() * 1000)
        channel_data = parse_survey_dump(channel_out) if channel_out else {}

        check_tx_spike(link_data)

        info_data = _ensure_own_mac(parse_iw_info(info_out) if info_out else {})
        info_data.update(get_ip_info(IFACE))
        # `iw info` 의 ssid 분기는 managed STA 에서 절대 매치되지 않으므로(AP 모드 전용),
        # 비어 있으면 supplicant 값으로 채운다. opcd 가 device-info 의 ESSID(사양 §4.3.4)를
        # 여기서 읽기 때문에, 비워 두면 상호운용 시 빈 ESSID 가 나간다.
        if not info_data.get("ssid") and supp.get("ssid"):
            info_data["ssid"] = supp["ssid"]

        mwlan_log = parse_mwlan_log()
        check_rx_mismatch(mwlan_log, time.monotonic())
        check_tx_stall(link_data, mwlan_log, time.monotonic())

        data = {
            "date": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
            "info": info_data,
            "link": link_data,
            "channel_info": channel_data,
            "mwlan_log": mwlan_log
        }
        survey_in_use = survey_in_use_record(channel_out, survey_mono_ms)
        if survey_in_use:
            data["survey_in_use"] = survey_in_use
        _radio_tick(cycle_start, link_data, info_data, mwlan_log, survey_in_use)

        save_db(data, LOG_DIR)
        time.sleep(max(0.0, LOOP_INTERVAL - (time.monotonic() - cycle_start)))

if __name__ == "__main__":
    signal.signal(signal.SIGTERM, handle_sigterm)
    logger = Logger(app_name="LINK", facility=logging.handlers.SysLogHandler.LOG_LOCAL0)

    parser = build_arg_parser()
    args = parser.parse_args()

    IFACE = args.iface

    # 단일 인스턴스 락(iface별): 재시작 중복 실행 시 로그 동시 write 방지.
    # IFACE는 argparse choices(mlan0/mlan1/eth0)로 이미 검증됨.
    # 락은 /run(root 전용, non-world-writable)에 둬 /tmp 심링크 truncate 공격을 차단한다.
    try:
        _lock_fp = open(f"/run/wifi_logger_link_{IFACE}.lock", "w")
    except OSError as e:
        logger.message("warn", f"[{IFACE}] lock file open failed: {e} - exit", _EXTRA_())
        sys.exit(1)   # open 실패는 운영 에러(권한/mount) — 중복 회피 exit 0과 구분
    _locked = False
    for _ in range(5):
        try:
            fcntl.flock(_lock_fp, fcntl.LOCK_EX | fcntl.LOCK_NB)
            _locked = True
            break
        except OSError:
            time.sleep(1)
    if not _locked:
        logger.message("warn", f"[{IFACE}] another wifi_logger_link already running - exit", _EXTRA_())
        # exit 3 = 중복 실행(flock-loss). systemd 유닛의 RestartPreventExitStatus=3 이 이
        # 종료를 재시작하지 않게 해 재시작 폭주를 막는다(이미 다른 인스턴스가 link.json 생산 중).
        sys.exit(3)

    # Load tunables from JSON: {iface}.logger.<key> → logger.<key> → arg default
    # link_retry_* 키는 아직 기본 JSON에 없어도 무방하다(없으면 arg/모듈 기본값 사용).
    _link_interval = args.interval
    _retry_count = args.link_retry_count
    _retry_delay = args.link_retry_delay
    _ra_watch = args.fwcfg_watch
    _rx_enabled = RX_MISMATCH_ENABLED
    _tx_stall_on = TX_STALL_ENABLED
    _radio_interval = args.radio_log_interval
    try:
        with open("/usr/local/etc/wifi_init_conf.json") as _f:
            _conf = json.load(_f)
        _global = _conf.get("logger", {}).get("link_interval_sec", _link_interval)
        _link_interval = _conf.get(IFACE, {}).get("logger", {}).get("link_interval_sec", _global)
        _g_cnt = _conf.get("logger", {}).get("link_retry_count", _retry_count)
        _retry_count = _conf.get(IFACE, {}).get("logger", {}).get("link_retry_count", _g_cnt)
        _g_dly = _conf.get("logger", {}).get("link_retry_delay_sec", _retry_delay)
        _retry_delay = _conf.get(IFACE, {}).get("logger", {}).get("link_retry_delay_sec", _g_dly)
        _g_ra = _conf.get("logger", {}).get("fwcfg_watch_sec", _ra_watch)
        _ra_watch = _conf.get(IFACE, {}).get("logger", {}).get("fwcfg_watch_sec", _g_ra)
        _rx_enabled = rx_mismatch_enabled_from_conf(_conf, IFACE)
        _tx_stall_on = tx_stall_enabled_from_conf(_conf, IFACE)
        _radio_interval = radio_log_interval_from_conf(_conf, IFACE, args.radio_log_interval)
    except (OSError, json.JSONDecodeError) as e:
        print(f"WARN: [{IFACE}] config load failed, using defaults: {e}", file=sys.stderr)

    LOOP_INTERVAL = _link_interval
    SPIKE_THRESHOLD_FAIL = args.spike_fail
    SPIKE_THRESHOLD_RETRY = args.spike_retry
    try:
        LINK_RETRY_COUNT = max(0, int(_retry_count))
        LINK_RETRY_DELAY = max(0.0, float(_retry_delay))
    except (ValueError, TypeError):
        print(f"WARN: [{IFACE}] invalid link_retry_* config, using defaults "
              f"({args.link_retry_count}/{args.link_retry_delay})", file=sys.stderr)
        LINK_RETRY_COUNT = args.link_retry_count
        LINK_RETRY_DELAY = args.link_retry_delay
    try:
        FWCFG_WATCH_SEC = max(0.0, float(_ra_watch))
    except (ValueError, TypeError):
        print(f"WARN: [{IFACE}] invalid fwcfg_watch_sec, using default "
              f"({args.fwcfg_watch})", file=sys.stderr)
        FWCFG_WATCH_SEC = args.fwcfg_watch
    if _rx_enabled is None:
        print(f"WARN: [{IFACE}] invalid rx_mismatch_enabled, using default "
              f"({RX_MISMATCH_ENABLED})", file=sys.stderr)
        _rx_enabled = RX_MISMATCH_ENABLED
    _rx_mismatch_disabled = not _rx_enabled
    if _tx_stall_on is None:
        print(f"WARN: [{IFACE}] invalid tx_stall_enabled, using default "
              f"({TX_STALL_ENABLED})", file=sys.stderr)
        _tx_stall_on = TX_STALL_ENABLED
    _tx_stall_disabled = not _tx_stall_on
    if _radio_interval is None or _radio_interval < 0:
        print(f"WARN: [{IFACE}] invalid radio_log_interval_sec, using default "
              f"({RADIO_LOG_INTERVAL_SEC})", file=sys.stderr)
        _radio_interval = RADIO_LOG_INTERVAL_SEC
    RADIO_LOG_INTERVAL_SEC = _radio_interval

    LOG_DIR = f"/var/log/cantops/json/{IFACE}"
    logger.message("info",
        f"[{IFACE}] version: {VERSION}, interval: {LOOP_INTERVAL}s, "
        f"spike_fail: {SPIKE_THRESHOLD_FAIL}, spike_retry: {SPIKE_THRESHOLD_RETRY}, "
        f"link_retry: {LINK_RETRY_COUNT}x{LINK_RETRY_DELAY}s, "
        f"fwcfg_watch: {FWCFG_WATCH_SEC}s, "
        f"rx_mismatch: {'on' if _rx_enabled else 'off'}, "
        f"tx_stall: {'on' if _tx_stall_on else 'off'}, "
        f"radio_log: {RADIO_LOG_INTERVAL_SEC}s, "
        f"log: {LOG_DIR}/link.json", _EXTRA_())

    if IFACE == "mlan0":
        MWLAN_LOG_PATH = "/proc/mwlan/adapter0/mlan0/log"
    elif IFACE == "mlan1":
        MWLAN_LOG_PATH = "/proc/mwlan/adapter1/mlan1/log"
    elif IFACE == "eth0":
        MWLAN_LOG_PATH = ""
    else:
        logger.message("emerg", f"[{IFACE}] is not valid interface", _EXTRA_())
        sys.exit(1)

    if not os.path.exists(TARGET_PATH):
        os.makedirs(TARGET_PATH, exist_ok=True)

    if not os.path.islink(LINK_PATH):
        remove_any(LINK_PATH)
        logger.message("err", f"[{IFACE}] symbolic link {LINK_PATH} with {TARGET_PATH}", _EXTRA_())
        os.symlink(TARGET_PATH, LINK_PATH)

    if not os.path.exists(LOG_DIR):
        os.makedirs(LOG_DIR, exist_ok=True)

    if IFACE != "eth0" and RADIO_LOG_INTERVAL_SEC > 0:
        try:
            RADIO_EMIT = _make_radio_emitter()
            RADIO = RadioLog(IFACE, RADIO_LOG_INTERVAL_SEC)
        except OSError as e:
            logger.message("warn",
                f"[{IFACE}] radio.log syslog unavailable, radio log off: {e}", _EXTRA_())

    main()
