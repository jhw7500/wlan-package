"""명령을 잘못 쳐도 비밀번호가 시스템 로그에 남지 않는다(#651).

wifi.sh 는 받은 명령을 logger 로 남긴다. 앞의 시험은 wifi.sh 를 실제로 실행해 logger 대역이 받은 내용을 읽고,
뒤의 시험은 로그 문자열을 만드는 함수만 꺼내 돌린다(모든 명령을 실제로 실행하면 이 PC 의 상태가 바뀐다).
WPA 비밀번호는 8바이트 이상이므로(wifi.sh 의 psk 검사), 그보다 긴 단어는 뜻을 아는 것만 로그에 남아야 한다.
"""
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WIFI_SH = SCRIPTS / "wifi.sh"
CONFIG = SCRIPTS.parents[2] / "opt/wlan/config"
SECRET = "DUMMYSECRET"
IFACES = ("0", "1", "2", "mlan0", "mlan1", "eth0")


def run_logged(tmp_path, *args):
    """wifi.sh 를 실행하고 `cmd :` 로그를 돌려준다."""
    bindir, wpa, log = tmp_path / "bin", tmp_path / "wpa", tmp_path / "log"
    bindir.mkdir()
    wpa.mkdir()
    (tmp_path / "run").mkdir(mode=0o700)  # stage-psk 는 주인과 권한이 맞는 폴더에만 저장한다
    conf = tmp_path / "wifi_init_conf.json"
    shutil.copyfile(CONFIG / "wifi_init_conf.json", conf)
    log.write_text("")
    for name in ("sync", "systemctl", "networkctl", "mlanutl", "wpa_cli", "iw", "ip"):
        (bindir / name).write_text("#!/bin/sh\nexit 0\n")
    (bindir / "logger").write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{log}"\n')
    for stub in bindir.iterdir():
        stub.chmod(0o755)
    env = dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin", WIFI_RUN_DIR=str(tmp_path / "run"),
               WIFI_INIT_CONF_JSON=str(conf), WPA_CONF_DIR=str(wpa), WIFI_RUNTIME_STAGE_EXPECT_UID=str(os.getuid()))
    res = subprocess.run(["bash", str(WIFI_SH), *args], env=env, cwd=tmp_path, capture_output=True, text=True, timeout=30)
    text = log.read_text()
    lines = [line.split("cmd : ", 1)[1].rstrip() for line in text.splitlines() if "cmd : " in line]
    assert len(lines) == 1, text
    return res, lines[0], text


def log_texts(commands):
    """명령마다 cmd_log_text 가 만드는 문자열. bash 를 한 번만 띄운다."""
    source = WIFI_SH.read_text()
    functions = "\n".join(re.search(rf"^{name}\(\) \{{\n.*?^\}}$", source, re.M | re.S).group(0) for name in ("is_secret_name", "cmd_log_text"))
    loop = 'while [ $# -gt 0 ]; do n=$1; shift; cmd_log_text "${@:1:n}"; printf "\\0"; shift "$n"; done'
    argv = [word for args in commands for word in (str(len(args)), *args)]
    res = subprocess.run(["bash", "-c", f"{functions}\n{loop}", "wifi", *argv], capture_output=True, text=True, timeout=30)
    assert (res.returncode, res.stderr) == (0, "")
    texts = [text.rstrip() for text in res.stdout.split("\0")[:-1]]
    assert len(texts) == len(commands)
    return texts


def log_text(*args):
    return log_texts([args])[0]


def dispatch_labels(selector):
    """`case "$1" in`(전역)·`case "$2" in`(인터페이스) 에서 실제로 처리하는 명령 이름."""
    body = re.search(rf'^case "\{selector}" in\n(.*?)^esac$', WIFI_SH.read_text(), re.M | re.S).group(1)
    names = [name.strip() for label in re.findall(r"^  (\S[^#\n]*?)\)$", body, re.M) for name in label.split("|")]
    return [name for name in names if name not in ("*", '""')]


@pytest.mark.parametrize("args,logged", [
    (("psk", SECRET), "wifi [unknown command]"),
    (("psk", "0", SECRET), "wifi [unknown command]"),
    (("connect", "lab", SECRET), "wifi [unknown command]"),
    ((SECRET,), "wifi [unknown command]"),
    (("0", "pks", SECRET), "wifi 0 [unknown command]"),
    (("0", "key", SECRET), "wifi 0 key [redacted]"),
    (("0", "connect", "lab", SECRET), "wifi 0 connect lab [redacted]"),
    (("0", "ssid", "lab", SECRET), "wifi 0 ssid lab [redacted]"),
    (("0", "psk", SECRET), "wifi 0 psk [redacted]"),
    (("set", "psk", SECRET), "wifi set psk [redacted]"),
    (("0", "config", "psk", SECRET), "wifi 0 config psk [redacted]"),
    (("0", "mac", "base", SECRET), "wifi 0 mac base [redacted]"),
    (("", "psk", SECRET), "wifi [unknown command]"),
], ids=lambda v: " ".join(v) if isinstance(v, tuple) else "")
def test_password_never_reaches_the_log(tmp_path, args, logged):
    res, line, everything = run_logged(tmp_path, *args)

    assert res.returncode != 0
    assert line == logged
    assert SECRET not in everything


def test_a_stored_password_is_not_logged_either(tmp_path):
    res, line, everything = run_logged(tmp_path, "0", "stage-psk", SECRET)

    assert res.returncode == 0, res.stderr
    assert (tmp_path / "run/mlan0.runtime-psk").read_text() == SECRET
    assert line == "wifi 0 stage-psk [redacted]"
    assert SECRET not in everything


def test_an_empty_command_logs_no_word_after_it(tmp_path):
    """`wifi 0 "" 단어` 는 `wifi 0` 처럼 현재 상태를 보여 준다."""
    _, line, everything = run_logged(tmp_path, "0", "", SECRET)

    assert line == "wifi 0 [unknown command]"
    assert SECRET not in everything


def test_valid_command_is_logged_as_before(tmp_path):
    res, line, _ = run_logged(tmp_path, "help")

    assert (res.returncode, line) == (0, "wifi help")


@pytest.mark.parametrize("args,logged", [
    (("0", "ssid", "lab"), "wifi 0 ssid lab"),
    (("mlan1", "ssid", "my lab"), "wifi mlan1 ssid my lab"),
    (("0", "connect"), "wifi 0 connect"),
    (("0", "connect", "lab", "5180"), "wifi 0 connect lab 5180"),
    (("0", "connect", "--no-save", "lab", SECRET), "wifi 0 connect --no-save lab"),
    (("0", "connect", "--", SECRET + "-as-ssid"), f"wifi 0 connect -- {SECRET}-as-ssid"),
    (("0", "connect", "lab", "5180x"), "wifi 0 connect lab [redacted]"),
    (("0", "connect", "lab", "5180 5200,5220"), "wifi 0 connect lab 5180 5200,5220"),
    (("0", "scan", "--ssid", "a long lab name"), "wifi 0 scan --ssid a long lab name"),
    (("0", "mscan", "--ssid", "a long lab name"), "wifi 0 mscan --ssid a long lab name"),
    (("0", "freq", "5180,5200,5220"), "wifi 0 freq 5180,5200,5220"),
    (("0", "config", "cal_data_cfg", "cts/WlanCalData_ext.conf"), "wifi 0 config cal_data_cfg cts/WlanCalData_ext.conf"),
    (("0", "config", "amsdu_disable", "1"), "wifi 0 config amsdu_disable 1"),
    (("0", "config", "fw_name", "nxp/sduart_nw61x_v1.bin.se"), "wifi 0 config fw_name nxp/sduart_nw61x_v1.bin.se"),
    (("0", "config", "dev_cap_mask", "0xffffffff"), "wifi 0 config dev_cap_mask 0xffffffff"),
    (("0", "config", "lab", "my_password1"), "wifi 0 config lab [redacted]"),
    (("0", "config", SECRET, "x"), "wifi 0 config [redacted] x"),
    (("0", "status", "--ssid", SECRET), "wifi 0 status --ssid [redacted]"),
    (("0", "connect", "lab", "1234 5678"), "wifi 0 connect lab [redacted]"),
    (("0", "up", "5180 5200"), "wifi 0 up [redacted]"),
    (("0", "up", "2024-01-01"), "wifi 0 up [redacted]"),
    (("0", "up", "/my/secret"), "wifi 0 up [redacted]"),
    (("0", "ip", "192.168.100.20/24"), "wifi 0 ip 192.168.100.20/24"),
    (("0", "stat", "reset", "02:00:00:00:00:22"), "wifi 0 stat reset 02:00:00:00:00:22"),
    (("0", "log", "extract", "12:34:56"), "wifi 0 log extract 12:34:56"),
    (("0", "log", "extract", "2026-12-26 12:34:56"), "wifi 0 log extract 2026-12-26 12:34:56"),
    (("0", "log", "cp", "/home/root/logs"), "wifi 0 log cp /home/root/logs"),
    (("0", "log", "cp", "./incident_dir"), "wifi 0 log cp ./incident_dir"),
    (("0", "freq", "36", "40", "44", "149"), "wifi 0 freq 36 40 44 149"),
    (("eth0", "mac", "base", "02:00:00:00:00:22"), "wifi eth0 mac base 02:00:00:00:00:22"),
    (("0", "psk"), "wifi 0 psk [redacted]"),
    (("0",), "wifi 0"),
    ((), "wifi"),
], ids=lambda v: " ".join(v) if isinstance(v, tuple) else "")
def test_log_text_keeps_what_is_safe(args, logged):
    assert log_text(*args) == logged


@pytest.mark.parametrize("secret", [
    "12345678", "0123456789", SECRET, "my secret pw", "two\nlines here", "-DUMMYSECRET", "--ssid=SECRET", "PSK=DUMMYSECRET", "*?[a-z]*",
    "a/b/c/d/e", "10.20.30.40.50", "비밀번호",  "0123456789abcdef" * 4,
], ids=repr)
def test_no_command_logs_a_word_that_can_be_a_password(secret):
    """명령 이름만 맞고 나머지를 잘못 쳤을 때. 비밀번호가 SSID 자리에 온 것은 구별할 수 없어 빼고 본다."""
    names = {"ssid", "connect"}
    top = [name for name in dispatch_labels("$1") if name not in IFACES]
    iface = dispatch_labels("$2") + ["net"]
    typed = [(name, *rest) for name in top for rest in ((secret,), ("on", secret), ("a", "b", secret), ("psk", secret), ("PSK", "x", secret))]
    typed += [("0", name, *rest) for name in iface if name not in names for rest in ((secret,), ("on", secret), ("psk", secret), ("Password", secret))]
    typed += [("0", name, *rest) for name in ("ssid", "connect") for rest in (("lab", secret), ("--", "lab", secret), ("psk", secret))]
    typed += [("0", "scan", secret), ("0", "freq", "36", "40", "44", "149", secret), ("0", "config", secret), ("", secret), ("0", "", secret)]
    assert len(typed) > 200

    assert [args for args, text in zip(typed, log_texts(typed)) if secret in text] == []


def test_a_password_with_spaces_is_hidden_word_by_word():
    assert log_text("0", "info", "psk", "my", "pw") == "wifi 0 info psk [redacted]"
    assert log_text("set", "password", "my", "pw") == "wifi set password [redacted]"


def test_long_words_of_the_help_are_logged():
    """도움말에 있는 긴 선택어는 비밀번호로 오해해 가리지 않는다. 새 선택어를 만들면 로그의 목록에도 넣는다."""
    text = re.search(r"^usage_text\(\) \{\n(.*?)^\}$", WIFI_SH.read_text(), re.M | re.S).group(1)
    commands = "\n".join(re.findall(r'^    echo "(?:Usage:|      ) wifi (.*?)(?: : |"$)', text, re.M))
    words = {word for word in re.findall(r"[A-Za-z0-9._-]+", commands) if len(word) >= 8}
    words -= {"freq_list", "channel_list", "mac_address", "password", "interval_ms", "timeout_s", "0..10000", "64..10000", "connectraw"} | set(dispatch_labels("$2"))
    assert {"mlan0-ip", "--no-save", "factory-profile", "external"} <= words

    assert [word for word in sorted(words) if log_text("0", "br", word) != f"wifi 0 br {word}"] == []


def test_config_refuses_a_password_and_keeps_it_out_of_the_driver_file(tmp_path):
    res, _, everything = run_logged(tmp_path, "0", "config", "PSK", SECRET)

    assert res.returncode == 1
    assert "wifi 0 psk" in res.stderr
    assert "wifi_config" not in everything


@pytest.mark.parametrize("val,shown", [
    ("1", "1"), ("0x0303", "0x0303"), ("02:00:00:00:00:22", "02:00:00:00:00:22"), ("cts/WlanCalData_ext.conf", "cts/WlanCalData_ext.conf"),
    ("nxp/sdiouart9098_combo_v1.bin.se", "nxp/sdiouart9098_combo_v1.bin.se"), (SECRET, "[redacted]"), ("12345678", "[redacted]"), ("my_password1", "[redacted]"), ("비밀번호", "[redacted]"),
])
def test_config_writer_logs_only_a_value_that_cannot_be_a_password(tmp_path, val, shown):
    """wifi_config.py 는 기록한 값을 따로 로그에 남긴다. 성공과 실패를 함께 본다."""
    conf = tmp_path / "mod_para.conf"
    conf.write_text("SD9098_0 = {\n    cfg80211_wext=0xf\n}\n")
    code = """
import sys, types
lines = []
sys.modules["sUTILS"] = types.SimpleNamespace(Logger=None, _EXTRA_=dict)
sys.path.insert(0, sys.argv[1])
import wifi_config
wifi_config.logger = types.SimpleNamespace(message=lambda level, text, extra: lines.append(text))
assert wifi_config.insert_config(sys.argv[2], "lab", sys.argv[3]) is True
assert wifi_config.insert_config(sys.argv[2], "lab", sys.argv[3], "NOBLOCK") is False
assert wifi_config.insert_config(sys.argv[2], "DUMMYSECRET", "1") is True
assert wifi_config.insert_config(sys.argv[2], "dev_cap_mask", "1") is True
print("\\n".join(lines))
"""
    res = subprocess.run([sys.executable, "-c", code, str(SCRIPTS.parent / "logger"), str(conf), val], capture_output=True, text=True, timeout=20)

    assert res.returncode == 0, res.stderr
    lines = res.stdout.splitlines()
    assert [line.count(f"lab={shown} ") for line in lines[:2]] == [1, 1]
    assert [line.split()[1] for line in lines[2:]] == ["[redacted]=1", "dev_cap_mask=1"]
    assert f"lab={val}\n" in conf.read_text()


@pytest.mark.parametrize("script,args,said", [
    ("write_mac.sh", ("mlan0", SECRET), "invalid MAC"),
    ("wifi_eth_peer_route.sh", (SECRET,), "invalid IP"),
    ("wifi_eth_peer_find.sh", (SECRET,), "invalid subnet"),
    ("wifi_eth_peer_find.sh", ("DUMMY/SECRET",), "invalid subnet addr"),
    ("wifi_eth_peer_find.sh", ("192.168.0.0/" + SECRET,), "invalid prefix"),
    ("wifi_connect_raw.sh", ("mlan0", "--" + SECRET), "unknown option"),
], ids=lambda v: " ".join(v) if isinstance(v, tuple) else str(v))
def test_helpers_do_not_log_a_wrong_value(tmp_path, script, args, said):
    """wifi.sh 가 받은 단어를 그대로 넘기는 스크립트가 잘못된 값을 따로 로그에 남기지 않는다."""
    log, bindir = tmp_path / "log", tmp_path / "bin"
    bindir.mkdir()
    (bindir / "logger").write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{log}"\n')
    (bindir / "logger").chmod(0o755)
    (tmp_path / "net").mkdir()
    (tmp_path / "carrier").write_text("1\n")
    env = dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin", SYSTEMD_NETWORK_DIR=str(tmp_path / "net"), WIFI_INIT_CONF_JSON=str(tmp_path / "none.json"),
               ETH_CARRIER_PATH=str(tmp_path / "carrier"))
    res = subprocess.run(["bash", str(SCRIPTS / script), *args], env=env, capture_output=True, text=True, timeout=20)

    assert res.returncode != 0
    assert said in log.read_text()
    assert SECRET not in log.read_text()


def test_every_dispatched_command_is_known_to_the_log():
    """명령을 새로 만들고 로그 목록에 넣지 않으면 그 명령의 기록이 사라진다."""
    top, iface = dispatch_labels("$1"), dispatch_labels("$2") + ["net"]  # `wifi <iface> net` 은 전역 쪽에서 처리한다
    assert {"info", "--help", "txpwrlimit", "backup"} <= set(top)
    assert {"info", "down", "stage-psk", "radio_apply", "gt"} <= set(iface)
    hidden = {"psk", "stage-psk", "key"}

    assert {name: log_text(name, "a", "b") for name in top if name not in IFACES} == {
        name: f"wifi {name} a b" for name in top if name not in IFACES}
    assert {name: log_text("0", name, "a", "1") for name in iface} == {
        name: f"wifi 0 {name} " + ("[redacted]" if name in hidden else "a 1") for name in iface}
