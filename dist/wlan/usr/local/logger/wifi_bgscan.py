
import subprocess
import re
import os
import time
import random
import logging
import sys
import json
import signal
import threading
from datetime import datetime
from sUTILS import Logger, _EXTRA_
from roam_state import lease_active, process_start_time, roam_state_paths, scan_transition_lock
from roam_policy import (
    RoamPolicyError,
    decode_wpa_ssid_text,
    load_boot_roam_policy,
    parse_wpa_ssid_value,
    scan_backend_for_policy,
    validate_ssid,
    validate_ssid_list,
)

LOG_DIR = "/var/log/cantops/scan"

# 모듈 로드 시 mlan0 기본 경로로 평가 — __main__ 이 실제 IFACE 로 재대입한다
# (iface 미구분 전역 파일이면 DBDC 시 mlan0 roam 조건이 mlan1 bgscan 을 정지시킴).
ROAM_CONDITION_FLAG, LAST_SCAN_TIME_FILE = roam_state_paths("mlan0")
WIFI_INIT_CONF_JSON = "/usr/local/etc/wifi_init_conf.json"
ROAM_HINT_DIR = "/tmp"  # roam backoff hint 파일 디렉터리 (wifi_roam.roam_hint_touched 가 소비)
WPA_CONF_FILE = f"/etc/wpa_supplicant/wpa_supplicant-mlan0.conf"
# 이중 폴백(JSON 키 부재 + wpa conf `#!INTERVAL` 마커 부재) 시의 스캔 주기 — 템플릿
# bgscan.interval(60)과 fail-same 정렬(작으면 폴백 상태에서 30s 폭주 + cache_fresh 전제 붕괴).
DEFAULT_INTERVAL = 60
MAX_SCAN_SSIDS = 10  # nl80211 max # scan SSIDs (NXP mlan 실측). 초과 시 iw가 -EINVAL로 스캔 전체 실패.
#last_log_time = 0
VERSION = "0.0"
IFACE = ""
_WPA_CLI_WARNED = False   # wpa_cli 부재 로그 1회 제한 플래그
_WILDCARD_PROBE_WARNED = False   # ssid_filter=false+extra_ssids 와일드카드 probe 가정 경고 1회 제한
_FREQ_FILTER_DEPRECATED_WARNED = False  # common freq 정책과 충돌하는 false 경고 1회
_IW_PASSIVE_FORCED_ACTIVE_WARNED = False  # iw periodic passive safety override 경고 1회
_LAST_WPA_FREQ = None  # 마지막 is_wpa_connected 가 COMPLETED 로 본 운용 주파수(MHz 문자열)
_OPERATING_FREQ_WARNED_FOR = None  # 운용 주파수를 conf 목록에 더한 경고는 (주파수, 목록) 조합이 바뀔 때 1회
_LAST_WPA_SSID = None  # 같은 status 의 ssid=(printf_encode 를 푼 SSID identity, #583)
_LAST_WPA_NETWORK_ID = None  # 같은 status 의 id=(연결 중인 실행 network 번호 문자열, #583)
_LIVE_SSID_WARNED_FOR = None  # 연결 SSID 가 conf SSID 에 없다는 경고는 (연결 SSID, conf 기본 SSID, probe 여부) 조합이 바뀔 때 1회
_RUNNING_FREQS_WARNED_FOR = None  # 실행 중 freq_list 를 더한 경고는 (더한 주파수, 목록) 조합이 바뀔 때 1회
_LAST_GOOD_CONF = None  # (conf 경로, 마지막 성공 parse 결과): 재로드 실패 때 현재 실행 값을 붙여 다시 만든다(#583)


class BgscanConfigError(RuntimeError):
    """스캔 backend 소유권을 안전하게 결정할 수 없는 시작 설정."""

def handle_sigterm(signum, frame):
    logger.message('crit', f"[{IFACE}] SIGTERM {signum} received! Cleaning up...", _EXTRA_())
    cleanup()
    sys.exit(0)

def cleanup():
    pass

# bgscan 은 roam_condition PID lease의 reader 전용이다. 죽은 writer/PID 재사용/구버전
# 정수 플래그는 reader가 자동 폐기해 같은 boot에서 bgscan이 영구 억제되지 않게 한다.
def get_flag(path=None) -> bool:
    # 기본 인자는 def 시점 바인딩이라 __main__ 의 iface별 재대입이 반영되지 않는다
    # → None 센티널로 호출 시점 전역을 읽는다(mlan1 인스턴스의 mlan0 플래그 오독 방지).
    if path is None:
        path = ROAM_CONDITION_FLAG
    return lease_active(path)

def is_wpa_running(interface="mlan0"):
    result = subprocess.run(
        ["systemctl", "is-active", f"wpa_supplicant@{interface}"],
        capture_output=True, text=True
    )
    return result.stdout.strip() == "active"

def is_wpa_connected(interface="mlan0"):
    """wpa_state==COMPLETED(연결 완료)인지. 미연결(스캔/인증/assoc 중)이면 False.
    wpa_cli 부재/오류는 로그로 가시화 — silent False면 bgscan이 영영 skip돼도 진단 불가.
    연결이면 같은 출력의 freq= 를 _LAST_WPA_FREQ 에 남긴다(스캔 목록에 운용 채널을 넣는 데 쓴다, #580).
    ssid=·id= 도 _LAST_WPA_SSID·_LAST_WPA_NETWORK_ID 에 남긴다. wifi connect --no-save 처럼 실행 중 설정이
    conf 파일과 갈라져도 연결 중인 네트워크를 probe 하는 데 쓴다(#583)."""
    global _LAST_WPA_FREQ, _LAST_WPA_SSID, _LAST_WPA_NETWORK_ID
    _LAST_WPA_FREQ = None
    _LAST_WPA_SSID = None
    _LAST_WPA_NETWORK_ID = None
    try:
        result = subprocess.run(
            ["wpa_cli", "-i", interface, "status"],
            capture_output=True, text=True, timeout=5
        )
        if result.returncode != 0:
            logger.message("err", f"[{interface}] wpa_cli status exited {result.returncode} - treating as disconnected", _EXTRA_())
            return False
        state = None
        freq = None
        ssid_text = None
        network_id = None
        for line in result.stdout.splitlines():
            if state is None and line.startswith("wpa_state="):
                state = line.split("=", 1)[1].strip()
            elif freq is None and line.startswith("freq="):
                freq = line.split("=", 1)[1].strip()
            elif ssid_text is None and line.startswith("ssid="):
                # 앞뒤 공백도 SSID identity 라 strip 하지 않는다(wifi_roam 의 status 해석과 같다).
                ssid_text = line.split("=", 1)[1]
            elif network_id is None and line.startswith("id="):
                network_id = line.split("=", 1)[1].strip()
        if state is not None:
            if state == "COMPLETED":
                if freq and re.fullmatch(r"[0-9]+", freq) and int(freq) > 0:
                    _LAST_WPA_FREQ = str(int(freq))
                if ssid_text is not None:
                    try:
                        _LAST_WPA_SSID = decode_wpa_ssid_text(ssid_text)
                    except RoamPolicyError:
                        _LAST_WPA_SSID = None  # 풀 수 없으면 conf SSID 만 probe 한다(지금 동작)
                if network_id and re.fullmatch(r"[0-9]+", network_id):
                    _LAST_WPA_NETWORK_ID = str(int(network_id))
            return state == "COMPLETED"
        # exit 0인데 wpa_state= 라인 부재(소켓 오류 등) — silent False 방지 위해 로그
        logger.message("err", f"[{interface}] wpa_state not found in wpa_cli output - treating as disconnected", _EXTRA_())
    except FileNotFoundError:
        # wpa_cli 부재는 영구 상태 → 매 호출 로그 flood 방지 위해 1회만 남긴다.
        global _WPA_CLI_WARNED
        if not _WPA_CLI_WARNED:
            logger.message("err", f"[{interface}] wpa_cli not found - bgscan cannot verify connection (skipping scans)", _EXTRA_())
            _WPA_CLI_WARNED = True
    except Exception as e:
        logger.message("err", f"[{interface}] wpa_cli status error: {e}", _EXTRA_())
    return False

def read_running_network_freqs(interface, network_id):
    """연결 network 의 실행 중 freq_list(MHz 문자열 목록, 순서 유지·중복 제거).

    wpa_cli backend 전용(#583): 그 backend 의 로밍 주체인 wpa_supplicant 는 conf 파일이 아니라
    실행 중 network 설정으로 후보를 고른다. 번호가 없거나, 읽지 못하거나, 비었거나, FAIL 이면
    [] — 호출부는 conf 목록만 쓴다(지금 동작)."""
    if not network_id:
        return []
    try:
        result = subprocess.run(
            ["wpa_cli", "-i", interface, "get_network", network_id, "freq_list"],
            capture_output=True, text=True, timeout=5
        )
    except (OSError, subprocess.SubprocessError) as e:
        logger.message("err", f"[{interface}] wpa_cli get_network freq_list error: {e}", _EXTRA_())
        return []
    if result.returncode != 0:
        return []
    tokens = (result.stdout or "").split()
    if not tokens or not all(re.fullmatch(r"[0-9]+", t) and int(t) > 0 for t in tokens):
        return []
    freqs = []
    for token in tokens:
        freq = str(int(token))
        if freq not in freqs:
            freqs.append(freq)
    return freqs

def parse_wpa_supplicant_conf(path):
    base_ssid = None
    network_ssids = []
    global_freqs = []
    base_freqs = []
    legacy_scan_freqs = []
    interval = DEFAULT_INTERVAL  # `#!INTERVAL=` 마커 부재 시 폴백(템플릿과 fail-same)
    in_network = False
    network_index = 0

    with open(path, "r") as f:
        for raw_line in f:
            line = raw_line.strip()
            if line.startswith("#!INTERVAL="):
                try:
                    interval = int(line.split("=")[1])
                except ValueError:
                    logger.message('err', f"[{IFACE}] INTERVAL : {interval} is invalid in {path}", _EXTRA_())
                continue
            if not line or line.startswith("#"):
                continue
            if re.match(r"^network\s*=\s*\{", line):
                in_network = True
                network_index += 1
                continue
            if in_network and line.startswith("}"):
                in_network = False
                continue

            if in_network and line.startswith("ssid="):
                try:
                    ssid = parse_wpa_ssid_value(line.split("=", 1)[1])
                except RoamPolicyError as exc:
                    raise ValueError(f"invalid SSID in {path}: {exc}") from exc
                if base_ssid is None:
                    base_ssid = ssid
                if ssid in network_ssids:
                    raise ValueError(f"duplicate SSID identity in {path}: {ssid!r}")
                network_ssids.append(ssid)
            elif not in_network and line.startswith("freq_list="):
                if not global_freqs:
                    value = line.split("=", 1)[1].split("#", 1)[0]
                    global_freqs = value.strip().split()
            elif in_network and network_index == 1 and line.startswith("freq_list="):
                if not base_freqs:
                    value = line.split("=", 1)[1].split("#", 1)[0]
                    base_freqs = value.strip().split()
            elif in_network and network_index == 1 and line.startswith("scan_freq="):
                # Boot-only compatibility fallback; canonical configs use freq_list.
                if not legacy_scan_freqs:
                    value = line.split("=", 1)[1].split("#", 1)[0]
                    legacy_scan_freqs = value.strip().split()

    freqs = global_freqs or base_freqs or legacy_scan_freqs
    return base_ssid, network_ssids, freqs, interval

def load_scan_policy(iface, run_dir=None):
    """이 boot에서 불변인 owner/topology snapshot을 fail-closed로 읽는다."""
    try:
        return load_boot_roam_policy(iface, run_dir=run_dir)
    except RoamPolicyError as e:
        raise BgscanConfigError(str(e)) from e


def load_scan_backend(iface, run_dir=None):
    """Boot snapshot에서 고정 scan requester를 결정한다."""
    try:
        return scan_backend_for_policy(load_scan_policy(iface, run_dir=run_dir))
    except RoamPolicyError as e:
        raise BgscanConfigError(str(e)) from e


def load_bgscan_json(iface, boot_policy=None):
    """`.iface.bgscan`에서 interval/ssid_filter/freq_filter/emit_roam_hint를,
    `.iface.roaming.extra_ssids`에서 추가 스캔 SSID를 한 번의 파일 읽기로 로드.
    interval은 양의 정수만, 필터/emit_roam_hint는 bool만, extra_ssids는 문자열 리스트만
    수용. 없음/형식오류면 (None, True, True, [], True).
    extra_ssids는 두 topology 모두에서 directed scan 대상이다. production main은
    boot_policy를 전달하므로 런타임 JSON 편집은 scan 대상을 바꾸지 않는다."""
    interval, ssid_filter, freq_filter, extra_ssids = None, True, True, []
    emit_roam_hint = True
    # Native wpa_cli compatibility default. The iw constructor safety-overrides it to active.
    passive = True
    try:
        with open(WIFI_INIT_CONF_JSON, "r") as f:
            data = json.load(f)
        iface_cfg = data.get(iface, {})
        bg = iface_cfg.get("bgscan", {})
        iv = bg.get("interval")
        if isinstance(iv, int) and iv > 0:
            interval = iv
        if isinstance(bg.get("ssid_filter"), bool):
            ssid_filter = bg["ssid_filter"]
        if isinstance(bg.get("freq_filter"), bool):
            freq_filter = bg["freq_filter"]
        if isinstance(bg.get("emit_roam_hint"), bool):
            emit_roam_hint = bg["emit_roam_hint"]
        if isinstance(bg.get("passive"), bool):
            passive = bg["passive"]
        # owner/topology는 production main이 전달한 /run boot snapshot에서만 읽는다.
        # boot_policy=None은 단위테스트/구버전 직접호출 호환 경로일 뿐 daemon 경로가 아니다.
        roaming_cfg = iface_cfg.get("roaming", {})
        topology_cfg = boot_policy if boot_policy is not None else roaming_cfg
        extra = topology_cfg.get("extra_ssids")
        extra_ssids = validate_ssid_list(extra)
    except FileNotFoundError:
        pass
    except Exception as e:
        logger.message("err", f"[{iface}] bgscan json load error: {e}", _EXTRA_())
    return interval, ssid_filter, freq_filter, extra_ssids, emit_roam_hint, passive

def emit_roam_hint_touch(iface):
    """roam backoff 해제 신호: /tmp/wifi_roam_hint_<iface> 를 touch(mtime 갱신).

    단방향(bgscan write / roam read)이라 race-free. 실패는 조용히 무시(다음 스캔 재시도).
    호출부는 스캔 성공 직후 emit_roam_hint=True 일 때만 호출한다."""
    path = os.path.join(ROAM_HINT_DIR, f"wifi_roam_hint_{iface}")
    try:
        with open(path, "a"):
            pass
        os.utime(path, None)
    except OSError as e:
        logger.message("err", f"[{iface}] roam hint touch failed: {e}", _EXTRA_())

def _live_probe(ssid, live_ssid, validated_extras):
    """연결 SSID 를 기본 SSID 바로 뒤에 probe 할지(#583). 기본·extras 에 이미 있으면 [] 라
    conf 와 실행 중 설정이 같을 때 명령이 바뀌지 않는다."""
    if not live_ssid or live_ssid == ssid or live_ssid in validated_extras:
        return []
    return [validate_ssid(live_ssid)]


def _scan_cmd_probes(cmd, name):
    """만든 스캔 명령이 name 을 directed probe 하는지 명령 자체에서 읽는다(#583).
    iw 는 `ssid` 키워드 뒤 값이 모두 probe 대상이고, wpa_cli 는 `ssid <UTF-8 hex>` 쌍이다."""
    if cmd[0] == "iw":
        return "ssid" in cmd and name in cmd[cmd.index("ssid") + 1:]
    target = name.encode("utf-8").hex()
    return any(token == "ssid" and cmd[i + 1] == target for i, token in enumerate(cmd[:-1]))


def _warn_unlisted_live_ssid(cmd, live_ssid, ssid):
    """연결 SSID 가 conf 기본·추가 SSID 에 없다고 알린다(#583). 문구는 생성기 조건을 다시 적지 않고 만든 명령에서
    고른다: wpa_cli passive, ssid_filter=false(Mode B extras 아님), conf 기본 SSID 없음에서는 probe 하지 않는다."""
    global _LIVE_SSID_WARNED_FOR
    probed = _scan_cmd_probes(cmd, live_ssid)
    warn_key = (live_ssid, ssid, probed)
    if _LIVE_SSID_WARNED_FOR == warn_key:
        return
    if probed:
        detail = "probing it with the conf SSID"
    else:
        detail = "this scan config does not probe it (wpa_cli passive scan, ssid_filter=false or no conf SSID)"
    logger.message(
        "warn",
        f"[{IFACE}] connected SSID {live_ssid!r} is not in conf SSIDs; {detail} "
        "(running wpa config differs from conf file?)",
        _EXTRA_(),
    )
    _LIVE_SSID_WARNED_FOR = warn_key


def construct_iw_scan_cmd(ssid, configured_freqs, ssid_filter=True, freq_filter=True,
                          extra_ssids=None, passive=False, probe_base_on_unfiltered=False,
                          live_ssid=None):
    global _IW_PASSIVE_FORCED_ACTIVE_WARNED

    cmd = ["iw", IFACE, "scan"]

    # NXP moal 437.p3에서 반복 다채널 passive iw scan은 supplicant가 COMPLETED여도
    # data plane을 strand할 수 있다. JSON default는 native wpa_cli 호환 때문에 유지하되,
    # iw periodic backend는 언제나 기존 directed active grammar로 안전하게 구성한다.
    if passive:
        if not _IW_PASSIVE_FORCED_ACTIVE_WARNED:
            logger.message(
                "warn",
                f"[{IFACE}] bgscan.passive=true requested for iw; forcing active scanning "
                "because repeated multi-channel passive scans can strand the data plane "
                "on supported mlan hardware",
                _EXTRA_(),
            )
            _IW_PASSIVE_FORCED_ACTIVE_WARNED = True

    # freq_filter=false면 freq 필터를 빼고 전체 대역 스캔(기본 true).
    if freq_filter and configured_freqs:
        cmd += ["freq"] + configured_freqs

    # directed probe(ssid 토큰) 대상 수집:
    #  - 기본/현재 ssid: ssid_filter=true일 때 probe. Mode B + extras에서는 false여도
    #    이슈 #419 계약에 따라 기본 SSID를 probe하고 wildcard로 광범위 탐색을 유지한다.
    #  - roaming.extra_ssids: 두 topology에서 스캔 probe 대상이며 ssid_filter와 무관하다.
    #    hidden extra SSID는 directed probe로만 발견되므로 ssid_filter=false에서도 누락되면 안 된다.
    # iw는 다중 ssid 토큰을 지원. 중복 제거하여 추가.
    #  - ssid_filter=false인데 extra_ssids가 있으면 directed probe만 남아 와일드카드
    #    probe가 사라진다(NXP mlan 포함 대부분의 드라이버는 ssid 지정 시 와일드카드를
    #    보내지 않음) → 광범위 스캔 의도가 깨져 extra 외 일반 AP가 누락될 수 있다.
    #    빈 문자열 ""(와일드카드 probe)을 함께 넣어 광범위 스캔을 보존한다.
    #    NOTE: `iw scan ssid ""`의 와일드카드 해석은 표준 API가 아니다. 새 플랫폼/드라이버
    #    도입 시 extra_ssids 사용 전 실제로 와일드카드 probe가 나가는지(빈 SSID 무시 여부) 검증할 것.
    # iw 문법은 `ssid <ssid>*` — 키워드는 1회만 쓰고 값을 나열한다(wifi_roam 과 동일 규칙).
    # 키워드를 반복하면 iw 5.19 파서(SSID 상태에서 키워드 복귀 없음)가 두 번째 'ssid' 를
    # 리터럴 SSID 로 소비해 probe 대상이 2N-1 개로 불어나고, 존재하지 않는 "ssid" 네트워크
    # directed probe 가 전파로 나간다.
    #  - 연결 SSID(#583): 실행 중 설정이 conf 와 갈라지면 기본 SSID 와 같은 조건으로 바로 뒤에 probe 한다.
    validated_extras = validate_ssid_list(
        list(extra_ssids or []), base_ssid=ssid if ssid is not None else None
    )
    probe_bases = ssid_filter or probe_base_on_unfiltered
    probe = (
        ([validate_ssid(ssid)] if probe_bases and ssid else [])
        + (_live_probe(ssid, live_ssid, validated_extras) if probe_bases and ssid else [])
        + validated_extras
    )
    if not ssid_filter and validated_extras:
        probe.insert(0, "")
    probe = [s for s in probe if s is not None]
    # 드라이버 max-scan-SSID 초과 시 iw 가 -EINVAL 로 스캔 전체를 실패시킨다 → bgscan 이
    # 매 주기 전량 실패하면 ap.log 배경 캐시가 갱신되지 않아 로밍 Stage 2 까지 연쇄로 죽는다.
    # wildcard/현재 ssid가 리스트 앞이라 slice가 우선순위를 보존한다.
    if len(probe) > MAX_SCAN_SSIDS:
        logger.message(
            "warn",
            f"[{IFACE}] scan SSIDs {len(probe)} > driver max {MAX_SCAN_SSIDS}; "
            f"capping directed probes (excess hidden SSIDs may be missed)",
            _EXTRA_(),
        )
        probe = probe[:MAX_SCAN_SSIDS]
    if probe:
        cmd += ["ssid"] + probe

    return cmd


def construct_wpa_scan_cmd(
    iface,
    ssid,
    configured_freqs,
    ssid_filter=True,
    extra_ssids=None,
    passive=False,
    probe_base_on_unfiltered=False,
    live_ssid=None,
):
    """wpa_supplicant가 결과를 native selection에 쓰는 SCAN 요청을 만든다.

    `TYPE=ONLY`는 scan_only_handler를 설치해 selection을 막으므로 사용하지 않는다.
    전역 목록이 있으면 wpa의 조건부 fallback에 기대지 않고 명시적 comma-list로 넘긴다.
    ctrl_iface의 `ssid` 값은 raw 문자열이 아니라 UTF-8 hex 형식이다.
    """
    cmd = ["wpa_cli", "-i", iface, "scan"]
    if configured_freqs:
        cmd.append(f"freq={','.join(configured_freqs)}")
    if passive:
        cmd.append("passive=1")
        return cmd

    validated_extras = validate_ssid_list(
        list(extra_ssids or []), base_ssid=ssid if ssid is not None else None
    )
    probe_bases = ssid_filter or probe_base_on_unfiltered
    probe = (
        ([validate_ssid(ssid)] if probe_bases and ssid else [])
        + (_live_probe(ssid, live_ssid, validated_extras) if probe_bases and ssid else [])
        + validated_extras
    )
    if not ssid_filter and validated_extras and probe_base_on_unfiltered:
        # Mode B의 기존 광범위 탐색도 유지한다. ctrl_iface의 빈 hex SSID는 wildcard다.
        probe.insert(0, "")
    if len(probe) > MAX_SCAN_SSIDS:
        logger.message(
            "warn",
            f"[{iface}] scan SSIDs {len(probe)} > driver max {MAX_SCAN_SSIDS}; "
            f"capping directed probes (excess hidden SSIDs may be missed)",
            _EXTRA_(),
        )
        probe = probe[:MAX_SCAN_SSIDS]
    for name in probe:
        cmd.extend(["ssid", name.encode("utf-8").hex()])
    return cmd


def run_scan_command(cmd, backend):
    """고정 backend의 scan 요청을 한 번 실행하고 실제 수락 여부를 반환한다."""
    if backend not in ("iw", "wpa_cli"):
        raise ValueError(f"unsupported scan backend: {backend}")
    try:
        result = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=30,
        )
    except subprocess.TimeoutExpired:
        logger.message(
            "err", f"[{IFACE}] {backend} scan timed out (30s)", _EXTRA_()
        )
        return False
    except OSError as e:
        logger.message(
            "err", f"[{IFACE}] {backend} scan execution failed: {e}", _EXTRA_()
        )
        return False

    if result.returncode != 0:
        detail = (result.stderr or "").strip() or (result.stdout or "").strip()
        logger.message(
            "err",
            f"[{IFACE}] {backend} scan exited {result.returncode}: {detail}",
            _EXTRA_(),
        )
        return False
    if backend == "wpa_cli":
        reply = next(
            (line.strip() for line in (result.stdout or "").splitlines() if line.strip()),
            "",
        )
        if reply != "OK":
            logger.message(
                "err",
                f"[{IFACE}] wpa_cli scan rejected: {reply or 'empty reply'}",
                _EXTRA_(),
            )
            return False
    return True


def build_scan_request(conf_path, backend, boot_policy=None, operating_freq=None,
                       live_ssid=None, running_freqs=None):
    """reload 가능한 scan 파라미터로 고정 backend의 다음 요청을 구성한다.

    operating_freq: 연결 중인 운용 주파수(MHz 문자열). conf 목록이 있고 그 안에 없으면 맨 앞에 더한다.
    live_ssid: 연결 중인 SSID. conf 기본·extras 에 없으면 기본 SSID 와 같은 조건으로 바로 뒤에 probe 한다(#583).
    running_freqs: wpa_cli backend 에서 연결 network 의 실행 중 freq_list. conf 목록에 없는 것을 앞에 더한다(#583).
    conf 를 다시 읽지 못하면 같은 conf 경로의 마지막 성공 parse 결과에 위 실행 값을 붙여 만든다(#583).
    직전 명령을 그대로 쓰면 그 사이 바뀐 운용 주파수·연결 SSID 가 빠진다. 성공한 적이 없으면 예외를 올린다."""
    global _LAST_GOOD_CONF
    runtime = (operating_freq, live_ssid, running_freqs)
    try:
        parsed = parse_wpa_supplicant_conf(conf_path)
        request = _build_scan_request_from_conf(parsed, backend, boot_policy, *runtime)
    except Exception as e:
        if _LAST_GOOD_CONF is None or _LAST_GOOD_CONF[0] != conf_path:
            raise
        logger.message(
            "err",
            f"[{IFACE}] bgscan config reload failed; using the last good conf with the current link: {e}",
            _EXTRA_(),
        )
        return _build_scan_request_from_conf(_LAST_GOOD_CONF[1], backend, boot_policy, *runtime)
    _LAST_GOOD_CONF = (conf_path, parsed)
    return request


def _build_scan_request_from_conf(parsed, backend, boot_policy, operating_freq, live_ssid,
                                  running_freqs):
    """parse_wpa_supplicant_conf 결과와 현재 실행 값으로 다음 요청을 만든다(build_scan_request 참조)."""
    global _WILDCARD_PROBE_WARNED, _FREQ_FILTER_DEPRECATED_WARNED, _OPERATING_FREQ_WARNED_FOR
    global _RUNNING_FREQS_WARNED_FOR

    ssid, network_ssids, freqs, wpa_interval = parsed
    (
        json_interval,
        ssid_filter,
        freq_filter,
        extra_ssids,
        emit_roam_hint,
        passive,
    ) = load_bgscan_json(IFACE, boot_policy=boot_policy)
    interval = json_interval or wpa_interval or DEFAULT_INTERVAL

    # 전역 freq_list가 있으면 두 backend 모두 같은 목록을 반드시 사용한다. wpa는
    # 명시 freq를 빼도 전역 fallback이 적용돼 `freq_filter=false=전대역`을 구현할 수
    # 없으므로, backend별 의미가 갈라지는 legacy false를 더 이상 적용하지 않는다.
    if freqs and not freq_filter:
        if not _FREQ_FILTER_DEPRECATED_WARNED:
            logger.message(
                "warn",
                f"[{IFACE}] bgscan.freq_filter=false is deprecated; "
                "common global freq_list remains enforced",
                _EXTRA_(),
            )
            _FREQ_FILTER_DEPRECATED_WARNED = True
        freq_filter = True

    # #583: wpa_cli backend 의 로밍 주체는 wpa_supplicant 이고, 실행 중 network 설정으로 후보를 고른다.
    # wifi connect --no-save 는 그 network 의 freq_list 를 conf 파일과 다르게 바꿀 수 있으므로, conf 목록에
    # 없는 실행 중 주파수를 앞에 더한다. conf 작성기는 전역·각 network 에 같은 freq_list 를 쓰므로 둘이
    # 같을 때는 아무것도 더하지 않는다. iw backend 는 wifi_roam 이 conf freq_list 채널 후보만 받으므로 손대지 않는다.
    if backend == "wpa_cli" and freqs and running_freqs:
        missing = []
        for freq in running_freqs:
            if freq not in freqs and freq not in missing:
                missing.append(freq)
        if missing:
            freqs = missing + list(freqs)
            warn_key = (tuple(missing), tuple(freqs))
            if _RUNNING_FREQS_WARNED_FOR != warn_key:
                logger.message(
                    "warn",
                    f"[{IFACE}] running network freq_list {' '.join(missing)} is not in conf freq_list; "
                    "scanning it too (running wpa config differs from conf file?)",
                    _EXTRA_(),
                )
                _RUNNING_FREQS_WARNED_FOR = warn_key

    # #580: moal survey 는 마지막 스캔 표에 운용 채널이 있을 때만 [in use] 행(연결 이후 누적 점유율)을 만든다.
    # 실행 중 설정이 conf 파일과 갈라지면(wifi connect --no-save 등) conf 목록만 스캔해 매 주기 그 행을 지우므로,
    # 운용 주파수를 맨 앞에 더한다. 목록이 비면 전 대역 스캔이라 이미 포함되므로 손대지 않는다.
    if freqs and operating_freq and operating_freq not in freqs:
        freqs = [operating_freq] + list(freqs)
        warn_key = (operating_freq, tuple(freqs))
        if _OPERATING_FREQ_WARNED_FOR != warn_key:
            logger.message(
                "warn",
                f"[{IFACE}] operating freq {operating_freq} is not in conf freq_list; "
                "scanning it too so the survey [in use] row stays (running wpa config differs from conf file?)",
                _EXTRA_(),
            )
            _OPERATING_FREQ_WARNED_FOR = warn_key

    try:
        conf_extras = validate_ssid_list(network_ssids[1:], base_ssid=ssid)
        snapshot_source = extra_ssids
        if boot_policy is not None:
            snapshot_source = boot_policy.get("extra_ssids")
        snapshot_extras = validate_ssid_list(snapshot_source, base_ssid=ssid)
        conf_extra_identities = set(conf_extras)
        scan_extras = conf_extras + [
            extra
            for extra in snapshot_extras
            if extra not in conf_extra_identities
        ]
    except RoamPolicyError as exc:
        raise BgscanConfigError(f"invalid scan SSID topology: {exc}") from exc
    # #583: 연결 SSID 는 wifi_roam 후보(get_allowed_ssids 의 라이브 SSID)와 같다. 풀 수 없는 값은 쓰지 않는다.
    try:
        live_ssid = validate_ssid(live_ssid) if live_ssid else None
    except RoamPolicyError:
        live_ssid = None
    live_unlisted = bool(live_ssid and live_ssid != ssid and live_ssid not in scan_extras)
    mode_b_unfiltered_extras = bool(
        boot_policy is not None
        and boot_policy.get("generate_network_blocks") is False
        and not ssid_filter
        and scan_extras
    )
    if backend == "iw":
        cmd = construct_iw_scan_cmd(
            ssid,
            freqs,
            ssid_filter,
            freq_filter,
            scan_extras,
            passive=passive,
            probe_base_on_unfiltered=mode_b_unfiltered_extras,
            live_ssid=live_ssid,
        )
        if live_unlisted:
            _warn_unlisted_live_ssid(cmd, live_ssid, ssid)
        if not ssid_filter and scan_extras and not _WILDCARD_PROBE_WARNED:
            logger.message(
                "warn",
                f"[{IFACE}] ssid_filter=false + extra SSIDs: wildcard(\"\") probe inserted "
                "- verify broad discovery on new drivers/platforms",
                _EXTRA_(),
            )
            _WILDCARD_PROBE_WARNED = True
        return cmd, interval, emit_roam_hint
    if backend == "wpa_cli":
        cmd = construct_wpa_scan_cmd(
            IFACE,
            ssid,
            freqs,
            ssid_filter=ssid_filter,
            extra_ssids=scan_extras,
            passive=passive,
            probe_base_on_unfiltered=mode_b_unfiltered_extras,
            live_ssid=live_ssid,
        )
        if live_unlisted:
            _warn_unlisted_live_ssid(cmd, live_ssid, ssid)
        # wifi_roam.py가 실행되지 않는 native owner에는 backoff hint 소비자가 없다.
        return cmd, interval, False
    raise ValueError(f"unsupported scan backend: {backend}")


def periodic_scan(conf_path, backend, boot_policy):

    # 스캔 명령/주기/필터는 매 스캔 직전 wpa_supplicant conf + JSON에서 재구성한다.
    # 초기 1회 구성 (실패해도 기동 — 다음 스캔 직전 재시도).
    cmd = None
    interval = DEFAULT_INTERVAL
    emit_roam_hint = backend == "iw"
    try:
        cmd, interval, emit_roam_hint = build_scan_request(
            conf_path, backend, boot_policy=boot_policy
        )
        logger.message(
            "info",
            f"[{IFACE}] bgscan start: backend={backend}, cmd={cmd}, interval={interval}",
            _EXTRA_(),
        )
    except Exception as e:
        logger.message("err", f"[{IFACE}] initial bgscan config load failed: {e}", _EXTRA_())

    # 벽시계로 재면 시각 동기가 시계를 뒤로 옮긴 만큼 스캔이 멈춘다.
    last_time = time.monotonic()

    while True:
        if not os.path.exists(f"/sys/class/net/{IFACE}"):
            logger.message("info", f"[{IFACE}] waiting for interface...", _EXTRA_())
            time.sleep(5)
            continue

        if not is_wpa_running(IFACE):
            time.sleep(5)
            continue

        if get_flag():
            #logger.message("info", f"[{IFACE}] roam condition on", _EXTRA_())
            time.sleep(5)
            continue

        # roam 스캔이 발생한 경우 bgscan 주기 초기화
        try:
            with open(LAST_SCAN_TIME_FILE, "r") as f:
                roam_scan_time = float(f.read().strip())
            # 지금보다 뒤인 값은 같은 시계로 적은 것이 아니다(업데이트 뒤 재부팅 전의 옛 wifi_roam).
            if last_time < roam_scan_time <= time.monotonic():
                last_time = roam_scan_time
                logger.message("info", f"[{IFACE}] bgscan timer reset by roam scan", _EXTRA_())
        except (FileNotFoundError, ValueError):
            pass

        if time.monotonic() - last_time >= interval:
            # 연결 상태 확인은 스캔 주기 도래 시에만 수행한다(매 tick wpa_cli 서브프로세스 호출 회피).
            # 미연결(스캔/인증/assoc 중)이면 wpa_supplicant의 재연결 스캔/association과 라디오 경합
            # (-EBUSY)·off-channel 교란을 피하려 skip하고 다음 주기로 back off한다.
            # (연결 상태에서 로밍 후보 탐색이 bgscan 본래 목적이라 미연결 스캔은 무의미)
            if not is_wpa_connected(IFACE):
                # last_time을 리셋하지 않는다 → 재연결 직후 (대기 없이) 곧바로 첫 스캔이 발생해
                # 로밍 후보를 빠르게 갱신. 미연결 동안은 5s 간격으로만 재확인하므로 매 tick
                # wpa_cli 호출은 없다(연결 상태에선 interval마다 1회만 호출됨).
                time.sleep(5)
                continue

            # 스캔 직전에 wpa conf + JSON을 다시 읽어 최신 ssid/freq/interval/필터로 스캔한다
            # (런타임 변경 반영). 방금 본 연결 상태(운용 주파수·연결 SSID, wpa_cli backend 는 실행 중
            # freq_list)도 넘긴다(#580·#583). 재로드에 실패하면 build_scan_request 가 마지막 성공 conf 로
            # 다시 만들고, 성공한 적이 없을 때만 직전 cmd/interval 을 유지한다.
            try:
                running_freqs = (
                    read_running_network_freqs(IFACE, _LAST_WPA_NETWORK_ID)
                    if backend == "wpa_cli" else None
                )
                cmd, interval, emit_roam_hint = build_scan_request(
                    conf_path, backend, boot_policy=boot_policy, operating_freq=_LAST_WPA_FREQ,
                    live_ssid=_LAST_WPA_SSID, running_freqs=running_freqs,
                )
            except Exception as e:
                logger.message("err", f"[{IFACE}] bgscan config reload failed (keep last): {e}", _EXTRA_())

            if cmd:
                with scan_transition_lock(IFACE) as acquired:
                    if acquired:
                        logger.message("info", f"[{IFACE}] {cmd}", _EXTRA_())
                        if run_scan_command(cmd, backend):
                            # 스캔 성공(드라이버에 새 BSS 결과 적재) → roam backoff 해제 신호 touch.
                            # roam이 mtime 변화를 보면 후보없음 streak=0 으로 고속 복귀(spec §4 reset-b).
                            if emit_roam_hint:
                                emit_roam_hint_touch(IFACE)
                    else:
                        logger.message("info", f"[{IFACE}] scan-transition busy; defer bgscan", _EXTRA_())
            # 성공/실패 무관하게 다음 주기까지 back off (실패 시 1s 폭주 재시도 방지)
            last_time = time.monotonic()

        time.sleep(1)

def main_loop(backend, boot_policy):
    #subprocess.run(["ifconfig", IFACE, "up"])
    #last_log_time = time.time()

    # 스캔 파라미터(ssid/freq/interval/필터)는 periodic_scan이 매 스캔 직전 재로드하며,
    # 초기값은 periodic_scan의 "bgscan start" 로그에 찍힌다(여기서 중복 read 안 함).
    logger.message("info", f"[{IFACE}] version: {VERSION} (scan parameters reload immediately before each scan)", _EXTRA_())
    periodic_scan(WPA_CONF_FILE, backend, boot_policy)

if __name__ == "__main__":
    signal.signal(signal.SIGTERM, handle_sigterm)
    logger = Logger(app_name="SCAN", facility=logging.handlers.SysLogHandler.LOG_LOCAL0)

    if len(sys.argv) < 2:
        IFACE = "mlan0"
    else:
        IFACE = sys.argv[1]

    WPA_CONF_FILE = f"/etc/wpa_supplicant/wpa_supplicant-{IFACE}.conf"
    # roam 상태 파일 iface별 재대입 — 모듈 상수는 로드 시 mlan0 기본으로 평가됨
    # (wifi_roam ROAM_HINT_FILE 전례와 동일한 이유).
    ROAM_CONDITION_FLAG, LAST_SCAN_TIME_FILE = roam_state_paths(IFACE)
    #logger.message("info", f"[{IFACE}] version : {VERSION}", _EXTRA_())

    if IFACE != "mlan0" and IFACE != "mlan1" :
        logger.message("err", f"[{IFACE}] invalid interface", _EXTRA_())
        sys.exit(1)

    try:
        BOOT_POLICY = load_scan_policy(IFACE)
        SCAN_BACKEND = scan_backend_for_policy(BOOT_POLICY)
    except BgscanConfigError as e:
        logger.message("emerg", f"[{IFACE}] bgscan owner config invalid: {e}", _EXTRA_())
        sys.exit(2)
    if not BOOT_POLICY["bgscan_enabled"]:
        logger.message(
            "notice",
            f"[{IFACE}] boot policy disables package bgscan; refusing stale start",
            _EXTRA_(),
        )
        sys.exit(3)
    ROAM_OWNER = "wifi_roam" if SCAN_BACKEND == "iw" else "wpa_supplicant"
    logger.message(
        "notice",
        f"[{IFACE}] roam_owner={ROAM_OWNER} scan_backend={SCAN_BACKEND} (latched at start)",
        _EXTRA_(),
    )
    main_loop(SCAN_BACKEND, BOOT_POLICY)
