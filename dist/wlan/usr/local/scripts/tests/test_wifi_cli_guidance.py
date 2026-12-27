"""`wifi` 명령은 틀린 말을 짚어 주고, 저장만 한 설정이 언제 적용되는지 알린다(#650).

wifi.sh 를 실제로 실행한다. 고정 경로(`/etc/systemd/network`, write_mac.sh)만 임시 디렉터리로 바꾼
사본을 쓰고, 옆의 lib 은 원본을 가리키는 링크다. 설정은 출하 템플릿의 사본이다.

안내는 표준 오류로만 나온다. Web UI 와 스크립트가 읽을 수 있는 표준 출력은 문구 전체를 고정한다.
"""
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WLAN = SCRIPTS.parents[2]
WIFI_SH = SCRIPTS / "wifi.sh"
WIFI_INIT = SCRIPTS / "wifi_init.sh"
WIFI_CONFIG = SCRIPTS.parent / "logger/wifi_config.py"
CONFIG = WLAN / "opt/wlan/config"
NETWORK_DIR = "/etc/systemd/network"
WRITE_MAC = "/usr/local/scripts/write_mac.sh"
HINT = "Run 'wifi help' to see every command."

SUTILS_STUB = """
import logging, logging.handlers
class Logger:
    def __init__(self, **kwargs): pass
    def message(self, level, text, extra=None): pass
def _EXTRA_(): return ("", 0)
"""


def _exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


class Board:
    def __init__(self, tmp):
        self.tmp = tmp
        scripts = tmp / "scripts"
        scripts.mkdir()
        for item in SCRIPTS.iterdir():
            if item.is_file() and item.name != "wifi.sh":
                (scripts / item.name).symlink_to(item)
        self.net = tmp / "network"
        self.net.mkdir()
        for name in ("20-mlan0", "21-mlan1", "22-eth0"):
            iface = name.split("-")[1]
            (self.net / f"{name}.network").write_text(f"[Match]\nName={iface}\n\n[Network]\nAddress=192.0.2.1/24\n")
            (self.net / f"{name}.link").write_text(f"[Match]\nOriginalName={iface}\n")
        source = WIFI_SH.read_text()
        assert NETWORK_DIR in source and WRITE_MAC in source
        self.wifi_sh = scripts / "wifi.sh"
        self.wifi_sh.write_text(source.replace(NETWORK_DIR, str(self.net)).replace(
            WRITE_MAC, str(scripts / "write_mac.sh")))

        self.wpa = tmp / "wpa"
        self.wpa.mkdir()
        for iface in ("mlan0", "mlan1"):
            name = f"wpa_supplicant-{iface}.conf"
            shutil.copyfile(CONFIG / "wpa_supplicant" / name, self.wpa / name)
        self.conf = tmp / "wifi_init_conf.json"
        shutil.copyfile(CONFIG / "wifi_init_conf.json", self.conf)

        firmware = tmp / "firmware"
        (firmware / "cts").mkdir(parents=True)
        shutil.copyfile(CONFIG / "wlan/wifi_mod_para.conf", firmware / "cts/wifi_mod_para.conf")
        logger_dir = tmp / "logger"
        logger_dir.mkdir()
        (logger_dir / "sUTILS.py").write_text(SUTILS_STUB)
        (logger_dir / "wifi_config.py").write_text(WIFI_CONFIG.read_text().replace(
            "/lib/firmware/", f"{firmware}/").replace("/usr/local/etc/wifi_init_conf.json", str(self.conf)))

        bindir = tmp / "bin"
        bindir.mkdir()
        self.calls = tmp / "calls"
        self.calls.write_text("")
        for name in ("systemctl", "networkctl", "mlanutl", "wpa_cli", "iw", "ip"):
            _exe(bindir / name, f'#!/bin/sh\necho "{name} $*" >> "{self.calls}"\nexit 0\n')
        for name in ("logger", "sync"):
            _exe(bindir / name, "#!/bin/sh\nexit 0\n")
        # 비루트에서 `install -o root -g root` 를 돌리는 대역(test_wifi_conf_json_guard.py 와 같다).
        _exe(bindir / "install",
             '#!/bin/bash\nargs=()\nwhile [ $# -gt 0 ]; do\n'
             '    case "$1" in -o|-g) shift ;; *) args+=("$1") ;; esac\n    shift\ndone\n'
             'exec /usr/bin/install "${args[@]}"\n')
        _exe(bindir / "python3",
             '#!/bin/sh\nif [ "$1" = /usr/local/logger/wifi_config.py ]; then\n'
             f'  shift; exec "{sys.executable}" "{logger_dir}/wifi_config.py" "$@"\nfi\n'
             f'exec "{sys.executable}" "$@"\n')
        self.env = dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin", LC_ALL="C.UTF-8",
                        WIFI_RUN_DIR=str(tmp / "run"), WIFI_INIT_CONF_JSON=str(self.conf),
                        WPA_CONF_DIR=str(self.wpa), SYSTEMD_NETWORK_DIR=str(self.net),
                        OPC_ESSID_MARKER=str(tmp / "essid.restore"))

    def wifi(self, *args):
        return subprocess.run(["bash", str(self.wifi_sh), *args], env=self.env, cwd=self.tmp,
                              capture_output=True, text=True, timeout=30)

    def edit(self, change):
        doc = json.loads(self.conf.read_text())
        change(doc)
        self.conf.write_text(json.dumps(doc))


@pytest.fixture
def board(tmp_path):
    return Board(tmp_path)


def notes(res):
    return [line for line in res.stderr.splitlines() if line.startswith(("Apply:", "Note:"))]


# --- 틀린 말 -------------------------------------------------------------------------------------

@pytest.mark.parametrize("args,word", [
    (("foo",), "foo"), (("3", "info"), "3"), (("0", "sidd", "x"), "sidd"), (("eth0", "foo"), "foo"),
])
def test_unknown_command_names_the_word_and_not_the_whole_help(board, args, word):
    res = board.wifi(*args)

    assert (res.returncode, res.stdout) == (1, "")
    first, last = res.stderr.splitlines()[0], res.stderr.splitlines()[-1]
    assert first.startswith("Error: unknown ") and f"'{word}'" in first
    assert last == HINT
    assert len(res.stderr.splitlines()) == 2


def test_command_without_interface_shows_the_right_order(board):
    res = board.wifi("ssid", "lab")

    assert (res.returncode, res.stdout) == (1, "")
    assert "'ssid'" in res.stderr.splitlines()[0]
    assert "wifi {0|1|mlan0|mlan1} ssid {id}" in res.stderr
    assert "lab" not in res.stderr  # 값은 비밀번호일 수 있어 되풀이하지 않는다


@pytest.mark.parametrize("args,shown,hidden", [
    (("0", "spoof", "foo"), "} spoof {", "} standard {"),
    (("0", "standard", "foo"), "} standard {", "wifi stand {"),
    (("stand", "foo"), "wifi stand {", "} standard {"),
    (("0", "cal", "foo"), "} cal {", "} mcs ["),
    (("cal", "foo"), "wifi cal {", "} mcs ["),
    (("0", "mac", "foo"), "} mac {0|1|base|target}", "} spoof {"),
    (("0", "br", "foo"), "} br profile {", "} spoof {"),
    (("0", "mfg", "foo"), "wifi mfg {", "} spoof {"),
    (("0", "log", "foo"), "} log extract ", "} spoof {"),
    (("0", "txpwrlimit", "foo"), "} txpwr {", "} spoof {"),
    (("mfg", "foo"), "wifi mfg {", "} spoof {"),
    (("ant", "foo"), "wifi ant {", "wifi antcfg"),
    (("set", "foo"), "wifi set {", "wifi stand {"),
    (("txpwr", "foo"), "wifi txpwr {", "} spoof {"),
    (("ip", "foo"), "wifi ip apply", "} spoof {"),
    (("log", "foo"), "wifi log dump", "} spoof {"),
], ids=lambda v: " ".join(v) if isinstance(v, tuple) else "")
def test_wrong_value_names_it_and_shows_only_that_command(board, args, shown, hidden):
    res = board.wifi(*args)

    assert (res.returncode, res.stdout) == (1, "")
    lines = res.stderr.splitlines()
    assert lines[0].startswith("Error: ") and "'foo'" in lines[0]
    assert shown in res.stderr and hidden not in res.stderr
    assert lines[-1] == HINT
    assert len(lines) <= 20


def test_missing_value_is_called_missing(board):
    res = board.wifi("0", "spoof")

    assert (res.returncode, res.stdout) == (1, "")
    assert res.stderr.startswith("Error: missing value for 'spoof'")


@pytest.mark.parametrize("args,shown", [
    (("0", "nss", "1", "2"), "} nss ["), (("0", "nss", "get", "--force"), "} nss ["), (("2", "nss"), "} nss ["),
    (("0", "antcfg", "on", "1"), "} antcfg ["), (("0", "antcfg", "1", "2", "3"), "} antcfg ["),
    (("2", "antcfg"), "} antcfg ["), (("0", "mcs", "foo", "1"), "} mcs ["),
], ids=lambda v: " ".join(v) if isinstance(v, tuple) else "")
def test_wrong_arguments_show_only_that_command(board, args, shown):
    res = board.wifi(*args)

    assert (res.returncode, res.stdout) == (1, "")
    assert res.stderr.startswith("Error: ") and shown in res.stderr and "} spoof {" not in res.stderr
    assert res.stderr.splitlines()[-1] == HINT


@pytest.mark.parametrize("word", ["help", "-h", "--help"])
def test_help_is_a_success_with_the_whole_text(board, word):
    res = board.wifi(word)

    assert (res.returncode, res.stderr) == (0, "")
    assert res.stdout.startswith("Usage: wifi ")
    for part in ("} spoof {", "wifi backup", "radio-apply exit:", "txpwr set <dBm>"):
        assert part in res.stdout


def test_no_argument_still_prints_the_whole_text_and_fails(board):
    res = board.wifi()

    assert res.returncode == 1
    assert res.stdout == board.wifi("help").stdout


# --- 적용 시점 -----------------------------------------------------------------------------------

NET = "Apply: 'wifi {n} net apply' or reboot."
WPA = "Apply: 'wifi {n} restart' or reboot."
REBOOT = "Apply: reboot."
OWN_MAC = "02:00:00:00:00:22"

# (argv, 표준 출력 전문, 표준 오류의 안내 전문)
SAVED = [
    (("0", "ip", "192.0.2.9/24"), 'Address set to "192.0.2.9/24" in {net}/20-mlan0.network\n', [NET.format(n=0)]),
    (("2", "ip", "192.0.2.9/24"), 'Address set to "192.0.2.9/24" in {net}/22-eth0.network\n', [NET.format(n=2)]),
    (("0", "ip", "0"), "Address removed from {net}/20-mlan0.network\n", [NET.format(n=0)]),
    (("1", "gt", "192.0.2.1"), 'Gateway set to "192.0.2.1" in {net}/21-mlan1.network\n', [NET.format(n=1)]),
    (("0", "ssid", "lab"), 'ssid changed to "lab" in {wpa}/wpa_supplicant-mlan0.conf\n',
     [WPA.format(n=0) + " Until then roaming also searches for the new SSID."]),
    (("0", "psk", "0123456789"), "psk changed in {wpa}/wpa_supplicant-mlan0.conf\n", [WPA.format(n=0)]),
    (("0", "key", "SAE"), "key_mgmt changed to SAE in {wpa}/wpa_supplicant-mlan0.conf\n", [WPA.format(n=0)]),
    (("0", "freq", "36", "149"), "global/block freq_list configured 5180 5745 in {wpa}/wpa_supplicant-mlan0.conf\n",
     [WPA.format(n=0) + " Until then roaming already scans the new list."]),
    (("1", "mac", "base", OWN_MAC), f"base mac set to {OWN_MAC} for mlan1\n", [REBOOT]),
    (("2", "mac", "base", OWN_MAC), f"base mac set to {OWN_MAC} for eth0\n", [REBOOT]),
    (("0", "cal", "none"), "CAL_DATA_CFG updated to 'none' for mlan0 in {conf}\n", [REBOOT]),
    (("0", "standard", "ac"), "STANDARD updated to ac for mlan0 in {conf}\n", [REBOOT]),
    (("0", "config", "drvdbg", "0x7"), "config drvdbg value set to 0x7 for mlan0\n", [REBOOT]),
    (("cal", "0"), "Updated:\n  CAL_DATA_CFG=\n", [REBOOT]),
    (("txpwr", "low"), "Updated:\n  TXPWRLIMIT_PATH=/lib/firmware/cts/txpwrlimit_cfg_9098_low.conf\n", [REBOOT]),
    (("set", "fem"), "Updating configuration to fem profile...\nUpdated in {conf}:\n"
                     "  CAL_DATA_CFG    = cts/WlanCalData_ext_a0.conf\n"
                     "  TXPWRLIMIT_PATH = /lib/firmware/cts/txpwrlimit_cfg_9098_a0.conf\n", [REBOOT]),
]


@pytest.mark.parametrize("args,stdout,expected", SAVED, ids=[" ".join(c[0][:3]) for c in SAVED])
def test_saved_setting_tells_when_it_applies(board, args, stdout, expected):
    res = board.wifi(*args)

    assert res.returncode == 0, res.stderr
    assert res.stdout == stdout.format(net=board.net, wpa=board.wpa, conf=board.conf)
    assert notes(res) == expected


@pytest.mark.parametrize("args", [
    ("0", "ip", "999.1.1.1"), ("0", "gt", "192.0.2.1/24"), ("0", "psk", "short"), ("0", "key", "WPAPSK"),
    ("0", "freq", "abc"), ("0", "mac", "base", "zz"), ("0", "mac", "target", "zz"), ("0", "config", "bad key", "1"),
    ("1", "standard", "ax"),
], ids=" ".join)
def test_refused_setting_does_not_announce_an_apply_time(board, args):
    res = board.wifi(*args)

    assert res.returncode != 0
    assert notes(res) == []


@pytest.mark.parametrize("args", [("0", "standard", "ac"), ("stand", "ac"), ("cal", "0"), ("0", "cal", "none"),
                                  ("set", "fem"), ("txpwr", "low"), ("0", "mac", "target", OWN_MAC)], ids=" ".join)
def test_failed_json_write_does_not_announce_an_apply_time(board, args):
    board.conf.write_text("")

    res = board.wifi(*args)

    assert res.returncode != 0
    assert notes(res) == []


def test_shipped_global_standard_is_not_used_and_says_so(board):
    """출하 설정은 인터페이스마다 STANDARD 가 있어 전역 값이 쓰이지 않는다."""
    res = board.wifi("stand", "n")

    assert (res.returncode, res.stdout) == (0, f"STANDARD updated to n in {board.conf}\n")
    assert notes(res) == [
        "Note: mlan0 keeps its own STANDARD=ax. To change it: wifi 0 standard <value>",
        "Note: mlan1 keeps its own STANDARD=ac. To change it: wifi 1 standard <value>",
    ]


def test_global_value_applies_to_interfaces_without_their_own(board):
    board.edit(lambda d: d["mlan0"].update(STANDARD=""))
    assert notes(board.wifi("stand", "n")) == [
        REBOOT, "Note: mlan1 keeps its own STANDARD=ac. To change it: wifi 1 standard <value>"]

    board.edit(lambda d: d["mlan1"].pop("CAL_DATA_CFG"))
    board.edit(lambda d: d["mlan0"].update(CAL_DATA_CFG="none"))
    assert notes(board.wifi("cal", "0")) == [
        REBOOT, "Note: mlan0 keeps its own CAL_DATA_CFG=none. To change it: wifi 0 cal <value>"]
    assert notes(board.wifi("set", "fem")) == [
        REBOOT, "Note: mlan0 keeps its own CAL_DATA_CFG=none. To change it: wifi 0 cal <value>"]


def test_global_txpwr_is_not_promised_to_a_disabled_interface(board):
    """부팅은 꺼진 인터페이스의 송신 출력 설정을 건너뛴다(wifi_radio_setup_lib.sh)."""
    board.edit(lambda d: d["mlan0"].update(TXPWRLIMIT_PATH="none"))  # 출하 설정에서 mlan1 은 꺼져 있다
    kept = "Note: mlan0 keeps its own TXPWRLIMIT_PATH=none. To change it: wifi 0 txpwr <value>"
    assert notes(board.wifi("txpwr", "low")) == [kept]

    board.edit(lambda d: d["mlan1"].update(enabled=True))
    assert notes(board.wifi("txpwr", "low")) == [REBOOT, kept]

    board.edit(lambda d: (d["mlan0"].update(enabled=False), d["mlan1"].update(enabled=False)))
    assert notes(board.wifi("txpwr", "low")) == ["Apply: reboot after mlan0 or mlan1 is enabled."]


@pytest.mark.parametrize("args", [("ssid", "lab"), ("psk", "0123456789"), ("key", "SAE"), ("freq", "36")], ids=" ".join)
def test_disabled_interface_is_not_told_that_a_reboot_is_enough(board, args):
    expected = "Apply: 'wifi 1 restart', or reboot after setting .mlan1.enabled to true."
    res = board.wifi("1", *args)
    assert res.returncode == 0, res.stderr
    assert [line.split(" Until then")[0] for line in notes(res)] == [expected]

    board.edit(lambda d: d["mlan1"].update(enabled=True))
    assert notes(board.wifi("1", *args))[0].startswith(WPA.format(n=1))


@pytest.mark.parametrize("args", [("ssid", "lab"), ("psk", "0123456789"), ("key", "SAE"), ("freq", "36")], ids=" ".join)
def test_reboot_is_not_enough_when_the_supplicant_is_off(board, args):
    """부팅은 `.wpa_supplicant.enabled` 가 꺼져 있으면 supplicant 를 시작하지 않는다(wifi_init.sh)."""
    board.edit(lambda d: d["mlan0"]["wpa_supplicant"].update(enabled=False))
    res = board.wifi("0", *args)
    assert res.returncode == 0, res.stderr
    assert [line.split(" Until then")[0] for line in notes(res)] == [
        "Apply: 'wifi 0 restart', or reboot after setting .mlan0.wpa_supplicant.enabled to true."]


def test_every_key_that_keeps_the_supplicant_off_is_named(board):
    board.edit(lambda d: d["mlan1"]["wpa_supplicant"].update(enabled=False))  # 출하 설정에서 mlan1 은 꺼져 있다
    assert notes(board.wifi("1", "psk", "0123456789")) == [
        "Apply: 'wifi 1 restart', or reboot after setting .mlan1.enabled and .mlan1.wpa_supplicant.enabled to true."]


@pytest.mark.parametrize("value,starts", [
    (True, True), (None, True), ("on", True), (1, True), ("?", True), (0, False), ("off", False), ("No", False)])
def test_supplicant_switch_is_read_like_the_boot_reads_it(board, value, starts):
    board.edit(lambda d: d["mlan0"]["wpa_supplicant"].update(enabled=value))
    assert notes(board.wifi("0", "psk", "0123456789"))[0].startswith(WPA.format(n=0)) is starts


@pytest.mark.parametrize("args", [("cal", "0"), ("standard", "ac")], ids=" ".join)
def test_radio_setting_of_the_wired_interface_is_not_promised(board, args):
    """부팅은 mlan0·mlan1 의 값만 읽는다(wifi_init.sh apply_mod_para_from_json)."""
    res = board.wifi("2", *args)
    assert res.returncode == 0, res.stderr
    assert notes(res) == ["Note: eth0 is not a wireless interface, so this value is not used."]


@pytest.mark.parametrize("key,iface,rewritten", [
    ("cal_data_cfg", "0", True), ("dev_cap_mask", "1", True), ("net_rx", "0", True), ("mgmt_hex_dump", "1", True),
    ("bridge_mode", "0", True), ("fw_name", "0", True), ("fw_name", "1", False), ("drvdbg", "0", False),
])
def test_config_key_rewritten_at_boot_is_not_promised(board, key, iface, rewritten):
    res = board.wifi(iface, "config", key, "1")

    assert res.returncode == 0, res.stderr
    assert notes(res) == ([f"Note: wifi_init rewrites {key} from wifi_init_conf.json at every start, "
                           "so this value is not used."] if rewritten else [REBOOT])


def test_rewritten_key_list_matches_what_wifi_init_writes():
    """wifi_init.sh 가 부팅 때 다시 쓰는 키가 늘거나 줄면 안내 목록도 함께 고쳐야 한다."""
    init = WIFI_INIT.read_text()
    written = set(re.findall(r'^\s*_(?:set|del)_kv_in_block\s+"[^"]+"\s+"(\w+)"', init, re.M))
    assert "wifi_config.py 2 fw_name" in init
    listed = set(re.findall(r"(\w+):\*", WIFI_SH.read_text().split('case "$_CFG_KEY:$NUM" in', 1)[1].split(")", 1)[0]))
    assert len(written) == 5 and listed == written


@pytest.mark.parametrize("mode,target,expected", [
    ("dynamic", "", ["Apply: reboot. mac_mode=dynamic uses the wired device MAC; base is only the fallback."]),
    ("static", OWN_MAC, ["Apply: reboot. mac_mode=static uses target; base is only the fallback."]),
    ("static", "", [REBOOT]),
    ("default", "", [REBOOT]),
])
def test_base_mac_of_the_bridge_interface_says_when_it_is_only_a_fallback(board, mode, target, expected):
    def change(doc):
        doc["wbridge"].update(enabled=True, bridge_iface="mlan0", mac_mode=mode)
        doc["mlan0"]["enabled"] = True
        doc["mac"]["mlan0"]["target"] = target
    board.edit(change)

    res = board.wifi("0", "mac", "base", "02:00:00:00:00:44")

    assert (res.returncode, res.stdout) == (0, "base mac set to 02:00:00:00:00:44 for mlan0\n")
    assert notes(res) == expected


def test_target_and_spoof_announce_reboot_only_when_the_boot_uses_them(board):
    def bridge(doc):
        doc["wbridge"].update(enabled=True, bridge_iface="mlan0", mac_mode="static")
        doc["mlan0"]["enabled"] = True
    board.edit(bridge)
    assert notes(board.wifi("0", "mac", "target", OWN_MAC)) == [REBOOT]
    assert notes(board.wifi("0", "spoof", "dynamic")) == [REBOOT]

    # 지금 mac_mode 는 dynamic 이라 target 은 부팅 때 쓰이지 않는다. 기존 안내만 나온다.
    lines = notes(board.wifi("0", "mac", "target", OWN_MAC))
    assert len(lines) == 1 and "target 은 부팅 때 쓰이지 않는다" in lines[0]
    lines = notes(board.wifi("1", "spoof", "dynamic"))
    assert len(lines) == 1 and lines[0].startswith("Note: mlan1")
