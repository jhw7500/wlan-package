"""설정 JSON 을 jq 결과로 바꾸는 wifi.sh 경로가 빈 결과·객체 하나가 아닌 결과를 쓰지 않는다(#536).

jq 는 비었거나 공백뿐인 입력에 아무것도 내지 않고 0 으로 끝난다. 그 결과를 그대로 바꿔 쓰면
설정이 0바이트가 되고 명령은 성공을 알렸다. `mcs off|on|reset` 은 jq 가 실패해도 성공 문구를 찍고
`.tmp` 를 남겼고, `standard`·`txpwrlimit`·`cal`·`set`·`mac target`·`spoof` 는 호출부가 갱신
실패를 무시했다. 경로마다 빈·공백·깨진·두 문서 설정에서는 종료 코드·원래 파일·임시 파일·성공
문구를, 정상 설정에서는 기록된 값과 성공 출력을 본다(양성 대조).

wifi.sh 를 실제로 실행한다. logger·sync·systemctl 은 PATH 스텁이고 잠금은 WIFI_RUN_DIR 로 옮긴다
(test_wifi_iface_log_stat_reset.py 와 같은 방식). radio-apply 경로는 스텁이 많아
wifi_radio_test.sh 의 T76~T78 이 본다.
"""
import copy
import fcntl
import json
import os
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WIFI = SCRIPTS / "wifi.sh"
LIB = SCRIPTS / "wifi_init_config_lib.sh"

BASE = {
    "global": {"STANDARD": "ax"},
    "mac": {"mlan0": {"base": "02:00:00:00:00:01", "target": ""}},
    "mlan0": {
        "STANDARD": "ax",
        "roaming": {"DIFF_TH": 8, "GOOD_SIGNAL_RESET_GATE": {"enable": False}},
        "mcs_tier": {"enabled": True, "ht": "7"},
        "antcfgnss": {"enabled": True, "value": "0x1111"},
        "logger": {"stat_reset_interval_sec": 3600},
        "rate_adapt": {"mode": 1, "low_thresh": 30, "high_thresh": 50, "interval_ms": 100},
    },
    "wbridge": {
        "engine": "pcap",
        "bridge_iface": "mlan0",
        "optimize": {"enabled": True, "wlan_txqueuelen": 512},
        "peer_route": {"enabled": True},
        "ip_discovery": True,
        "arp_ignore_always": {"enabled": True},
        "moal": {"local_hairpin": ""},
        "eth_fallback": {"enabled": True},
    },
}

# (이름, argv, 바뀌는 키 경로, 정상 설정에서 그 키의 이전 값, 기록돼야 할 값, 성공 문구)
CASES = [
    ("br-txq", ["mlan0", "br", "txq", "128"],
     ["wbridge", "optimize", "wlan_txqueuelen"], 512, 128, "(persist)"),
    ("br-engine", ["mlan0", "br", "moal"], ["wbridge", "engine"], "pcap", "moal", "wbridge updated"),
    ("br-profile", ["mlan0", "br", "profile", "mlan0-ip", "apply"],
     ["wbridge", "peer_route", "enabled"], True, False, "applied (backup"),
    ("roam-diff", ["mlan0", "roam", "diff", "5"], ["mlan0", "roaming", "DIFF_TH"], 8, 5, "(persist)"),
    ("roam-gate", ["mlan0", "roam", "gate", "on"],
     ["mlan0", "roaming", "GOOD_SIGNAL_RESET_GATE", "enable"], False, True, "(persist)"),
    ("stand", ["stand", "ac"], ["global", "STANDARD"], "ax", "ac", "STANDARD updated"),
    ("mcs-off", ["mlan0", "mcs", "off"], ["mlan0", "mcs_tier", "enabled"], True, False,
     "mcs_tier disabled"),
    ("mcs-on", ["mlan0", "mcs", "on"], ["mlan0", "mcs_tier", "enabled"], False, True,
     "mcs_tier enabled"),
    ("mcs-reset", ["mlan0", "mcs", "reset"], ["mlan0", "mcs_tier", "enabled"], True, False,
     "mcs_tier disabled"),
    ("mcs-set", ["mlan0", "mcs", "ht", "15"], ["mlan0", "mcs_tier", "ht"], "7", "15",
     "mcs_tier updated"),
    ("nss-off", ["mlan0", "nss", "off"], ["mlan0", "antcfgnss", "enabled"], True, False,
     "antcfgnss disabled"),
    # 아래는 호출부가 함수의 실패를 무시해 오류 문구 뒤에도 성공 문구와 종료 코드 0 이 나오던 경로다.
    ("set-fem", ["set", "fem"], ["global", "CAL_DATA_CFG"], "", "cts/WlanCalData_ext_a0.conf",
     "Updated in"),
    ("iface-standard", ["mlan0", "standard", "ac"], ["mlan0", "STANDARD"], "ax", "ac",
     "STANDARD updated"),
    ("txpwrlimit", ["mlan0", "txpwrlimit", "no"], ["mlan0", "TXPWRLIMIT_PATH"],
     "/lib/firmware/cts/txpwrlimit_cfg_9098.conf", "none", "persisted as"),
    ("cal", ["mlan0", "cal", "1"], ["mlan0", "CAL_DATA_CFG"], "none", "cts/WlanCalData_ext.conf",
     "CAL_DATA_CFG updated"),
    ("mac-target", ["mlan0", "mac", "target", "02:00:00:00:00:22"], ["mac", "mlan0", "target"],
     "", "02:00:00:00:00:22", "target mac set"),
    ("spoof-dynamic", ["mlan0", "spoof", "dynamic"], ["mac", "mlan0", "target"],
     "02:00:00:00:00:33", "", "spoofing mode set"),
    # 아래 둘은 빈 결과는 막았지만(`[ -s ]`, rate 검증) 문서 두 개를 그대로 다시 썼다.
    ("stat-interval", ["mlan0", "stat", "interval", "60"],
     ["mlan0", "logger", "stat_reset_interval_sec"], 3600, 60, "stat_reset_interval_sec set to"),
    ("rate", ["mlan0", "rate", "0", "40", "65", "10"], ["mlan0", "rate_adapt", "mode"], 1, 0,
     "rate_adapt configured"),
]

# 정상 설정의 성공 출력 전문 — 실패 전파를 고친 뒤에도 바이트 단위로 같아야 한다.
SUCCESS_STDOUT = {
    "set-fem": "Updating configuration to fem profile...\nUpdated in {conf}:\n"
               "  CAL_DATA_CFG    = cts/WlanCalData_ext_a0.conf\n"
               "  TXPWRLIMIT_PATH = /lib/firmware/cts/txpwrlimit_cfg_9098_a0.conf\n",
    "iface-standard": "STANDARD updated to ac for mlan0 in {conf}\n",
    "txpwrlimit": "no txpwrlimit for mlan0\nTXPWRLIMIT_PATH persisted as 'none' for mlan0\n",
    "cal": "CAL_DATA_CFG updated to 'cts/WlanCalData_ext.conf' for mlan0 in {conf}\n",
    "mac-target": "target mac set to 02:00:00:00:00:22 for mlan0\n",
    "spoof-dynamic": "spoofing mode set to dynamic for mlan0\n",
    "stat-interval": "stat_reset_interval_sec set to 60s for mlan0 in {conf}\n",
    "rate": "rate_adapt configured for mlan0: mode=0 low=40 high=65 interval_ms=10\n"
            "Apply: next boot before association. Current connection is unchanged.\n",
}

BAD = {
    "empty": "",
    "whitespace": "  \n",
    "broken": '{"mlan0": ',
    "two-docs": '{"mlan0": {}}\n{"mlan0": {}}\n',
}


def _exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


def _get(doc, keys):
    for key in keys:
        doc = doc[key]
    return doc


def _set(doc, keys, value):
    for key in keys[:-1]:
        doc = doc[key]
    doc[keys[-1]] = value


class Wifi:
    def __init__(self, tmp_path):
        self.dir = tmp_path / "etc"
        self.dir.mkdir()
        self.conf = self.dir / "wifi_init_conf.json"
        bin_dir = tmp_path / "bin"
        bin_dir.mkdir()
        _exe(bin_dir / "logger", "#!/bin/sh\nexit 0\n")
        _exe(bin_dir / "sync", "#!/bin/sh\nexit 0\n")
        _exe(bin_dir / "systemctl", "#!/bin/sh\nexit 0\n")
        # safe_install_sync 의 `install -o root -g root` 를 비루트에서 돌리는 대역
        # (wifi_nss_antcfg_test.sh 와 같다).
        _exe(bin_dir / "install",
             '#!/bin/bash\nargs=()\nwhile [ $# -gt 0 ]; do\n'
             '    case "$1" in -o|-g) shift ;; *) args+=("$1") ;; esac\n    shift\ndone\n'
             'exec /usr/bin/install "${args[@]}"\n')
        self.env = os.environ | {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "WIFI_RUN_DIR": str(tmp_path / "run"),
            "WIFI_INIT_CONF_JSON": str(self.conf),
        }

    def run(self, argv):
        return subprocess.run(["bash", str(WIFI), *argv], env=self.env, cwd=self.dir,
                              text=True, capture_output=True, timeout=60)

    def temps(self):
        return sorted(p.name for p in self.dir.iterdir() if p.name.startswith(self.conf.name + ".tmp"))


@pytest.mark.parametrize("content, ok", [
    ("", False), ("   ", False), ("\n", False), ("{}\n{}\n", False), ("[]", False),
    ("null", False), ('"text"', False), ("{bad", False),
    ('{"a": 1}\n', True), (' \n {"a": {"b": [1]}} \n', True),
])
def test_wifi_json_object_ok_accepts_exactly_one_object(tmp_path, content, ok):
    path = tmp_path / "candidate.json"
    path.write_text(content)

    cp = subprocess.run(["bash", "-c", '. "$1"; wifi_json_object_ok "$2"', "_", str(LIB), str(path)],
                        text=True, capture_output=True, timeout=10)

    assert (cp.returncode == 0) is ok, cp.stderr
    assert cp.stdout == "" and cp.stderr == ""
    assert path.read_text() == content


def test_wifi_json_object_ok_rejects_a_missing_file(tmp_path):
    cp = subprocess.run(["bash", "-c", '. "$1"; wifi_json_object_ok "$2"', "_", str(LIB),
                         str(tmp_path / "missing.json")], text=True, capture_output=True, timeout=10)

    assert cp.returncode != 0
    assert cp.stderr == ""


@pytest.mark.parametrize("name, argv, keys, old, new, marker", CASES, ids=[c[0] for c in CASES])
def test_valid_config_is_written(tmp_path, name, argv, keys, old, new, marker):
    wifi = Wifi(tmp_path)
    doc = copy.deepcopy(BASE)
    _set(doc, keys, old)
    wifi.conf.write_text(json.dumps(doc, indent=2) + "\n")

    cp = wifi.run(argv)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    written = json.loads(wifi.conf.read_text())
    assert _get(written, keys) == new
    assert written["mac"]["mlan0"]["base"] == "02:00:00:00:00:01"
    assert marker in cp.stdout
    assert wifi.temps() == []


@pytest.mark.parametrize("bad", list(BAD), ids=list(BAD))
@pytest.mark.parametrize("name, argv, keys, old, new, marker", CASES, ids=[c[0] for c in CASES])
def test_bad_config_fails_and_is_left_unchanged(tmp_path, name, argv, keys, old, new, marker, bad):
    wifi = Wifi(tmp_path)
    wifi.conf.write_text(BAD[bad])
    before = wifi.conf.read_bytes()

    cp = wifi.run(argv)

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert wifi.temps() == []
    assert "Error" in cp.stderr
    assert marker not in cp.stdout


@pytest.mark.parametrize("name", list(SUCCESS_STDOUT))
def test_success_output_of_the_fixed_callers_is_unchanged(tmp_path, name):
    _, argv, keys, old, _, _ = next(c for c in CASES if c[0] == name)
    wifi = Wifi(tmp_path)
    doc = copy.deepcopy(BASE)
    _set(doc, keys, old)
    wifi.conf.write_text(json.dumps(doc, indent=2) + "\n")

    cp = wifi.run(argv)

    assert cp.returncode == 0, cp.stderr
    assert cp.stdout == SUCCESS_STDOUT[name].format(conf=wifi.conf)


# `set fem|azure` 는 CAL_DATA_CFG 와 TXPWRLIMIT_PATH 를 jq 한 번으로 함께 바꾼다(#540). 예전에는 키마다
# 따로 써서, 두 번째 쓰기가 실패하면 CAL_DATA_CFG 만 바뀐 채 1 로 끝났다.
PROFILES = {
    "fem": ("cts/WlanCalData_ext_a0.conf", "/lib/firmware/cts/txpwrlimit_cfg_9098_a0.conf"),
    "azure": ("cts/azure/cal_data.conf", "/lib/firmware/cts/azure/txpwrlimit_cfg_9098.conf"),
}

# 쓰기 실패 대역: TXPWRLIMIT_PATH 를 인자로 받은 jq 호출만 실패하거나(fail) 문서 두 개를 낸다(two-docs).
# 나머지 jq 호출(판정·다른 키 쓰기)은 진짜 jq 로 넘긴다.
JQ_WRITE_FAULTS = {
    "fail": "exit 5\n",
    "two-docs": 'out=$("$REAL_JQ" "$@") || exit $?\nprintf \'%s\\n%s\\n\' "$out" "$out"\n',
}


@pytest.mark.parametrize("profile", list(PROFILES))
def test_set_profile_writes_both_global_keys(tmp_path, profile):
    cal, pwr = PROFILES[profile]
    wifi = Wifi(tmp_path)
    wifi.conf.write_text(json.dumps(BASE, indent=2) + "\n")

    cp = wifi.run(["set", profile])

    assert cp.returncode == 0, cp.stderr
    assert cp.stdout == (f"Updating configuration to {profile} profile...\nUpdated in {wifi.conf}:\n"
                         f"  CAL_DATA_CFG    = {cal}\n  TXPWRLIMIT_PATH = {pwr}\n")
    assert cp.stderr == "Apply: reboot.\n"
    expected = copy.deepcopy(BASE)
    expected["global"].update(CAL_DATA_CFG=cal, TXPWRLIMIT_PATH=pwr)
    assert json.loads(wifi.conf.read_text()) == expected
    assert wifi.temps() == []


@pytest.mark.parametrize("fault", list(JQ_WRITE_FAULTS))
@pytest.mark.parametrize("profile", list(PROFILES))
def test_set_profile_changes_both_keys_or_neither(tmp_path, profile, fault):
    wifi = Wifi(tmp_path)
    _exe(tmp_path / "bin" / "jq",
         f'#!/bin/bash\nREAL_JQ="{shutil.which("jq")}"\nhit=0\n'
         'for a in "$@"; do [ "$a" = TXPWRLIMIT_PATH ] && hit=1; done\n'
         '[ "$hit" = 1 ] || exec "$REAL_JQ" "$@"\n' + JQ_WRITE_FAULTS[fault])
    wifi.conf.write_text(json.dumps(BASE, indent=2) + "\n")
    before = wifi.conf.read_bytes()

    cp = wifi.run(["set", profile])

    assert cp.returncode == 1, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert wifi.temps() == []
    assert "TXPWRLIMIT_PATH" in cp.stderr and "Error" in cp.stderr
    assert "Updated in" not in cp.stdout


# wbridge-bench 의 set_engine 도 같은 설정 파일을 jq 결과로 바꾼다. 도구 스크립트처럼
# `set -euo pipefail` 에서 lib 을 source 하고 부른다. systemctl 호출은 기록만 한다.
BENCH_COMMON = SCRIPTS.parent / "tools" / "wbridge-bench" / "lib" / "_common.sh"


def _set_engine(tmp_path, content, engine):
    conf = tmp_path / "wifi_init_conf.json"
    conf.write_text(content)
    calls = tmp_path / "systemctl.calls"
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    _exe(bin_dir / "logger", "#!/bin/sh\nexit 0\n")
    _exe(bin_dir / "systemctl", f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{calls}"\nexit 0\n')
    env = os.environ | {"PATH": f"{bin_dir}:{os.environ['PATH']}", "WBRIDGE_CONF_JSON": str(conf),
                        "WBRIDGE_DRIVER_SETTLE_SEC": "0"}
    cp = subprocess.run(["bash", "-c", 'set -euo pipefail; . "$1"; set_engine "$2"', "_",
                         str(BENCH_COMMON), engine], env=env, text=True, capture_output=True, timeout=30)
    temps = sorted(p.name for p in tmp_path.iterdir() if p.name.startswith(conf.name + ".tmp"))
    return cp, conf, calls, temps


def test_bench_set_engine_writes_a_valid_config(tmp_path):
    cp, conf, calls, temps = _set_engine(tmp_path, json.dumps(BASE, indent=2) + "\n", "moal")

    assert cp.returncode == 0, cp.stderr
    written = json.loads(conf.read_text())
    assert written["wbridge"]["engine"] == "moal"
    assert written["mac"] == BASE["mac"]
    assert cp.stdout == ("[INFO ] engine set in JSON: moal (was=pcap)\n"
                         "[INFO ] wifi_init restarted (driver reload). settle 0s\n")
    assert "restart wifi_init.service" in calls.read_text()
    assert temps == []


@pytest.mark.parametrize("bad", list(BAD), ids=list(BAD))
def test_bench_set_engine_leaves_a_bad_config_unchanged(tmp_path, bad):
    cp, conf, calls, temps = _set_engine(tmp_path, BAD[bad], "moal")

    assert cp.returncode == 2, cp.stdout + cp.stderr
    assert conf.read_text() == BAD[bad]
    assert temps == []
    assert "[ERROR]" in cp.stderr
    assert "engine set in JSON" not in cp.stdout
    assert not calls.exists()


def _hold_radio_json_lock(run_dir):
    """radio-apply·OPC 처럼 다른 프로세스가 radio-json.lock(wifi_radio_json_lock_acquire 의 FD8 잠금)을
    쥔 상태를 만든다. 돌려준 fd 를 닫으면 풀린다."""
    run_dir.mkdir(exist_ok=True)
    fd = os.open(run_dir / "radio-json.lock", os.O_WRONLY | os.O_CREAT, 0o644)
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    return fd


# 설정 파일을 읽고 고쳐 쓰는 CLI 경로는 라디오 쓰기·OPC 와 같은 radio-json 잠금을 잡는다(#604). 잠금이 차
# 있으면 읽기~기록 구간이 겹쳐 한쪽 변경이 사라지므로 설정을 그대로 두고 라디오 쓰기와 같은 문구로 실패한다.
# 잠금이 비어 있을 때의 기록은 test_valid_config_is_written 이 본다. nss-off 는 전부터 잠그던
# fwcfg_update 경로라 대조군이다.
@pytest.mark.parametrize("name, argv, keys, old, new, marker", CASES, ids=[c[0] for c in CASES])
def test_busy_radio_json_lock_leaves_config_unchanged(tmp_path, name, argv, keys, old, new, marker):
    wifi = Wifi(tmp_path)
    doc = copy.deepcopy(BASE)
    _set(doc, keys, old)
    wifi.conf.write_text(json.dumps(doc, indent=2) + "\n")
    before = wifi.conf.read_bytes()
    fd = _hold_radio_json_lock(tmp_path / "run")
    try:
        cp = wifi.run(argv)
    finally:
        os.close(fd)

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert wifi.temps() == []
    assert "radio JSON transaction busy" in cp.stderr, cp.stderr
    assert marker not in cp.stdout


# 잠금을 푸는 코드를 mv 뒤에 넣어도 mv 실패의 종료 코드를 잃지 않는다(#604). update_json_* 7개 함수는
# 마지막 mv 의 결과를 돌려주고 호출부는 `|| exit 1` 로 끝난다. mv 대역은 설정 파일로 옮기는 호출만 실패한다.
MV_FAIL_CASES = ["br-txq", "roam-diff", "roam-gate", "stand", "set-fem", "iface-standard",
                 "txpwrlimit", "cal", "mac-target", "spoof-dynamic"]
REAL_MV = shutil.which("mv")


@pytest.mark.parametrize("name", MV_FAIL_CASES)
def test_failed_mv_into_the_config_still_fails_the_command(tmp_path, name):
    _, argv, keys, old, _, marker = next(c for c in CASES if c[0] == name)
    wifi = Wifi(tmp_path)
    doc = copy.deepcopy(BASE)
    _set(doc, keys, old)
    wifi.conf.write_text(json.dumps(doc, indent=2) + "\n")
    before = wifi.conf.read_bytes()
    _exe(tmp_path / "bin" / "mv",
         f'#!/bin/bash\n[ "${{@: -1}}" = {shlex.quote(str(wifi.conf))} ] && exit 1\n'
         f'exec {shlex.quote(REAL_MV)} "$@"\n')

    cp = wifi.run(argv)

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert marker not in cp.stdout


# 잠금이 차 있어 설정을 바꾸지 못할 때는 그 앞의 부작용도 일어나면 안 된다(#604 리뷰). FW 송신출력 적용
# (mlanutl hostcmd)·보정 파일 반입·`Updated:` 출력보다 잠금을 먼저 잡는다. 잠금이 비었을 때 같은 부작용이
# 실제로 일어나는 것을 함께 확인해, 스텁이 호출을 기록할 수 있는 상태에서의 "호출 없음"임을 보인다.
def _busy_run(wifi, tmp_path, argv):
    wifi.conf.write_text(json.dumps(BASE, indent=2) + "\n")
    before = wifi.conf.read_bytes()
    fd = _hold_radio_json_lock(tmp_path / "run")
    try:
        cp = wifi.run(argv)
    finally:
        os.close(fd)
    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert "radio JSON transaction busy" in cp.stderr, cp.stderr
    return cp


def _stub_mlanutl(tmp_path):
    calls = tmp_path / "mlanutl.calls"
    _exe(tmp_path / "bin" / "mlanutl", f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{calls}"\nexit 0\n')
    return calls


@pytest.mark.parametrize("busy", [False, True], ids=["free", "busy"])
def test_iface_txpwrlimit_applies_fw_only_when_it_can_persist(tmp_path, busy):
    wifi = Wifi(tmp_path)
    calls = _stub_mlanutl(tmp_path)
    if busy:
        _busy_run(wifi, tmp_path, ["mlan0", "txpwrlimit", "low"])
        assert not calls.exists(), calls.read_text()
    else:
        wifi.conf.write_text(json.dumps(BASE, indent=2) + "\n")
        cp = wifi.run(["mlan0", "txpwrlimit", "low"])
        assert cp.returncode == 0, cp.stdout + cp.stderr
        assert len(calls.read_text().splitlines()) == 5
        assert json.loads(wifi.conf.read_text())["mlan0"]["TXPWRLIMIT_PATH"] == \
            "/lib/firmware/cts/txpwrlimit_cfg_9098_low.conf"


@pytest.mark.parametrize("busy", [False, True], ids=["free", "busy"])
@pytest.mark.parametrize("prefix", [[], ["mlan0"]], ids=["global", "mlan0"])
def test_cal_conf_stages_the_file_only_when_it_can_persist(tmp_path, prefix, busy):
    wifi = Wifi(tmp_path)
    cts = tmp_path / "cts"
    cts.mkdir()
    helper_calls = tmp_path / "calbk.calls"
    helper = tmp_path / "bin" / "calbk"
    _exe(helper, f'#!/bin/sh\nprintf "%s\\n" "$1" >> "{helper_calls}"\nexit 0\n')
    wifi.env |= {"WIFI_CTS_DIR": str(cts), "WIFI_CAL_BACKUP_SH": str(helper)}
    src = tmp_path / "MyCal.conf"
    src.write_text("01 00 0F 00 08 00\n")
    argv = [*prefix, "cal", str(src)]
    if busy:
        cp = _busy_run(wifi, tmp_path, argv)
        assert sorted(p.name for p in cts.iterdir()) == []
        assert not helper_calls.exists(), helper_calls.read_text()
        assert "Updated:" not in cp.stdout
    else:
        wifi.conf.write_text(json.dumps(BASE, indent=2) + "\n")
        cp = wifi.run(argv)
        assert cp.returncode == 0, cp.stdout + cp.stderr
        assert (cts / "MyCal.conf").read_text() == src.read_text()
        assert helper_calls.read_text().split() == ["check", "mark"]


def test_global_txpwrlimit_reports_nothing_updated_when_busy(tmp_path):
    cp = _busy_run(Wifi(tmp_path), tmp_path, ["txpwrlimit", "low"])
    assert "Updated:" not in cp.stdout, cp.stdout
