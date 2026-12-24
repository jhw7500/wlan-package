"""`wifi info` 의 CAL·송신 출력 파일 표시는 부팅이 고르는 값과 같아야 한다.

부팅(wifi_init.sh)은 mlanN 값이 있으면 전역 값 대신 쓴다. 표시가 전역 값만 보이면 `wifi 0 cal 1` 로
바꾼 뒤에도 바뀌지 않은 것처럼 보인다.
"""
import json
import os
import subprocess
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WIFI_SH = SCRIPTS / "wifi.sh"
WIFI_INIT = SCRIPTS / "wifi_init.sh"
RADIO_LIB = SCRIPTS / "wifi_radio_setup_lib.sh"
TEMPLATE = SCRIPTS.parents[2] / "opt/wlan/config/wifi_init_conf.json"
KEYS = {"CAL_DATA_CFG": "CAL_DATA_CFG", "TXPWRLIMIT": "TXPWRLIMIT_PATH"}


@pytest.fixture
def board(tmp_path):
    conf_path = tmp_path / "wifi_init_conf.json"
    conf_path.write_text(TEMPLATE.read_text())
    bindir = tmp_path / "bin"
    bindir.mkdir()
    for name in ("logger", "sync", "systemctl", "mlanutl", "wpa_cli", "iw", "ip", "ethtool"):
        stub = bindir / name
        stub.write_text("#!/bin/sh\nexit 0\n")
        stub.chmod(0o755)
    env = dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin", LC_ALL="C.UTF-8",
               WIFI_RUN_DIR=str(tmp_path / "run"), WIFI_INIT_CONF_JSON=str(conf_path))

    class Board:
        def __init__(self):
            self.conf = json.loads(conf_path.read_text())

        def wifi(self, *args):
            return subprocess.run(["bash", str(WIFI_SH), *args], env=env, cwd=tmp_path,
                                  capture_output=True, text=True, timeout=60)

        def set(self, section, key, value):
            self.conf[section][key] = value
            conf_path.write_text(json.dumps(self.conf))

        def driver_config(self, *args):
            """[Driver Config] 절을 {표시 이름: [값, 그 아래 mlanN 줄...]} 로 읽는다."""
            out = self.wifi(*args).stdout
            section = out.split("[Driver Config]\n", 1)[1].split("\n\n", 1)[0]
            shown, label = {}, None
            for line in section.splitlines():
                name, value = (part.strip() for part in line.split(":", 1))
                if line.startswith("    "):
                    shown[label].append(f"{name}={value}")
                else:
                    label = name
                    shown[label] = [value]
            return shown

    return Board()


def test_cal_command_result_is_visible_in_info(board):
    changed = board.wifi("0", "cal", "1")
    assert changed.returncode == 0, changed.stderr

    global_cal = board.conf["global"]["CAL_DATA_CFG"]
    assert global_cal != "cts/WlanCalData_ext.conf"
    assert board.driver_config("0", "info")["CAL_DATA_CFG"] == ["cts/WlanCalData_ext.conf"]
    assert board.driver_config("1", "info")["CAL_DATA_CFG"] == [global_cal]
    assert board.driver_config("info")["CAL_DATA_CFG"] == [
        global_cal, "mlan0=cts/WlanCalData_ext.conf (overrides global)"]


@pytest.mark.parametrize("label,key", KEYS.items())
def test_info_without_override_shows_only_the_global_value(board, label, key):
    value = board.conf["global"][key]
    for args in (("info",), ("0", "info"), ("1", "info")):
        assert board.driver_config(*args)[label] == [value], args


@pytest.mark.parametrize("label,key", KEYS.items())
def test_info_for_all_interfaces_lists_each_override(board, label, key):
    value = board.conf["global"][key]
    board.set("mlan0", key, "cts/zero.conf")
    board.set("mlan1", key, "cts/one.conf")
    assert board.driver_config("info")[label] == [
        value, "mlan0=cts/zero.conf (overrides global)", "mlan1=cts/one.conf (overrides global)"]


def boot_function(name, indent, path=WIFI_INIT):
    source = path.read_text()
    start = source.index(f"{indent}{name}() {{\n")
    end = f"\n{indent}}}\n"
    return source[start:source.index(end, start) + len(end)]


def boot_line(prefix):
    lines = [l.strip() for l in WIFI_INIT.read_text().splitlines() if l.strip().startswith(prefix)]
    assert len(lines) == 1, lines
    return lines[0] + "\n"


def boot_choice(key, iface, tmp_path):
    """부팅 코드를 그대로 실행해 드라이버·펌웨어에 넘기는 파일을 읽는다. 넘기지 않으면 none."""
    if key == "CAL_DATA_CFG":
        body = (boot_line("g_caldata=$(jq") + '_set_kv_in_block() { echo "$3"; }\n'
                + boot_function("_apply_cal_data_cfg", "    ") + f"_apply_cal_data_cfg {iface} SD9098\n")
    else:
        body = (boot_line("TXPWRLIMIT_PATH=$(jq") + "logger() { :; }\n"
                + f'mlanutl() {{ echo "$3" >> "{tmp_path}/sent"; }}\n' + boot_function("apply_iface_txpwrlimit", "", RADIO_LIB)
                + f'apply_iface_txpwrlimit {iface} true\n[ ! -e "{tmp_path}/sent" ] || sort -u "{tmp_path}/sent"\n')
    script = tmp_path / "boot.sh"
    script.write_text("tag=t\n" + body)
    res = subprocess.run(["bash", str(script)], capture_output=True, text=True, timeout=10,
                         env=dict(os.environ, WIFI_INIT_CONF_JSON=str(tmp_path / "wifi_init_conf.json")))
    assert (res.returncode, res.stderr) == (0, "")
    return res.stdout.strip() or "none"


@pytest.mark.parametrize("label,key", KEYS.items())
@pytest.mark.parametrize("common", ["cts/common.conf", "none", "", None])
@pytest.mark.parametrize("own", ["", "none", "cts/own.conf"])
def test_info_picks_the_same_file_as_boot(board, tmp_path, label, key, common, own):
    if common is None:
        del board.conf["global"][key]
    else:
        board.conf["global"][key] = common
    board.set("mlan1", key, own)

    assert [v or "none" for v in board.driver_config("1", "info")[label]] == [boot_choice(key, "mlan1", tmp_path)]
