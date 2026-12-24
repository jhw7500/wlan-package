"""칩에 실제로 있는 펌웨어와 설정(fw_name)이 다르면 알려야 한다(#630).

칩은 재부팅하거나 리셋될 때만 펌웨어를 새로 받는다. 드라이버만 다시 올리면 `already running! Skip FW
download` 로 있던 것을 그대로 쓰므로, 제조 모드나 블루투스 설정을 바꾸고 재부팅하지 않으면 설정과 칩이 다르다.

wifi_init.sh 는 멱등 가드와 드라이버 적재 구간을 잘라 실제로 실행하고, wifi.sh 는 통째로 실행한다.
커널 로그 줄은 랩 보드(88W9098)에서 나온 그대로다.
"""
import os
import shlex
import subprocess
from pathlib import Path

import pytest

from .test_wifi_config_result import Board, exe

SCRIPTS = Path(__file__).resolve().parents[1]
LIB = SCRIPTS / "wifi_fw_config_lib.sh"
SHIPPED_CONF = SCRIPTS.parents[1] / "lib/firmware/cts/wifi_mod_para.conf"

NORMAL = "cts/sd9098_wlan_v1.bin"
MFG = "cts/sd9098_wlan.bin"
MFG_BT = "cts/sduart9098_combo.bin"
CAL = "cts/WlanCalData_ext_RD.conf"


def request(name):
    return f"[   25.985158] Request firmware: {name}\n"


def downloaded(name):
    return (request(name)
            + "[   26.149837] Wlan: FW download over, firmwarelen=659736 downloaded 512380\n"
            + "[   26.401891] WLAN FW is active\n" + request(CAL))


def skipped(name):
    return (request(name)
            + "[  312.918153] WLAN FW already running! Skip FW download\n"
            + "[  312.918200] WLAN FW is active\n" + request(CAL))


BOOT = downloaded(NORMAL) + skipped(NORMAL)  # 두 번째 MAC 은 늘 Skip 이다


class Init:
    """wifi_init.sh 의 멱등 가드와 드라이버 적재 구간."""

    def __init__(self, tmp_path):
        self.tmp = tmp_path
        self.run_dir = tmp_path / "run"
        self.run_dir.mkdir()
        self.flag = self.run_dir / "mfg_loaded"
        self.record = self.run_dir / "chip_fw"
        firmware = tmp_path / "firmware"
        (firmware / "cts").mkdir(parents=True)
        self.conf = firmware / "cts/wifi_mod_para.conf"
        self.dmesg = tmp_path / "dmesg.txt"
        self.calls = tmp_path / "calls"
        self.calls.touch()
        self.moal = tmp_path / "moal_loaded"
        bindir = tmp_path / "bin"
        bindir.mkdir()
        exe(bindir / "dmesg", f'#!/bin/sh\ncat "{self.dmesg}"\n')
        exe(bindir / "logger", f'#!/bin/sh\necho "log $*" >> "{self.calls}"\n')
        exe(bindir / "lsmod", f'#!/bin/sh\n[ ! -e "{self.moal}" ] || echo "moal 1 0"\n')
        exe(bindir / "udevadm", "#!/bin/sh\nexit 0\n")
        exe(bindir / "board", "#!/bin/sh\nexit 0\n")
        exe(bindir / "insmod", f'#!/bin/sh\necho "insmod $*" >> "{self.calls}"\n'
            f'case "$1" in *moal*) exit "$(cat "{tmp_path}/insmod_rc" 2>/dev/null || echo 0)" ;; esac\n')
        self.bindir = bindir

        source = (SCRIPTS / "wifi_init.sh").read_text()

        def cut(start, end):
            return source[source.index(start):source.index(end)]

        body = (cut("try_insmod() {", "try_read_mac() {")
                + cut("# MFG 프로파일 멱등 가드", "# 이미 로드된 모듈이 있으면")
                + cut('if ! try_insmod "/opt/wlan/driver/$MLAN_KO"', "# 전용 status 78은 parent를"))
        body = body.replace("/run/wifi", str(self.run_dir)).replace("/lib/firmware/", f"{firmware}/")
        self.script = tmp_path / "boot.sh"
        self.script.write_text(
            "set -euo pipefail\n"
            f"WIFI_CHIP_FW_FILE={shlex.quote(str(self.record))}\n. {shlex.quote(str(LIB))}\n"
            f"MFG_LOADED_FLAG={shlex.quote(str(self.flag))}\n"
            "tag=t; MOD_PARA=cts/wifi_mod_para.conf; MOAL_MOD=moal; MLAN_MOD=mlan; moal_args=\n"
            "MLAN_KO=mlan_imx93.ko; MOAL_KO=moal_imx93.ko; BOARD_TYPE=imx93; ACTUAL_SOC_ID=iMX93\n"
            f"BOARD_CONFIG_SH={shlex.quote(str(bindir / 'board'))}\n" + body + "echo normal-setup-continues\n")

    def start(self, configured, mfg, dmesg):
        """fw_name=configured, mfg_mode=mfg 로 wifi_init 을 한 번 돌린다."""
        self.conf.write_text(SHIPPED_CONF.read_text().replace(f"fw_name={NORMAL}", f"fw_name={configured}"))
        self.dmesg.write_text(dmesg)
        self.calls.write_text("")
        env = dict(os.environ, PATH=f"{self.bindir}:/usr/bin:/bin", MFG_MODE=str(mfg), LC_ALL="C.UTF-8")
        return subprocess.run(["bash", str(self.script)], env=env, capture_output=True, text=True, timeout=30)

    def errors(self):
        return [line for line in self.calls.read_text().splitlines() if line.startswith("log -p local0.err")]


@pytest.fixture
def init(tmp_path):
    return Init(tmp_path)


def test_a_normal_boot_records_the_firmware_and_reports_nothing(init):
    res = init.start(NORMAL, 0, BOOT)

    assert res.returncode == 0, res.stderr
    assert res.stdout == "normal-setup-continues\n"
    assert init.record.read_text() == f"{NORMAL}\n"
    assert init.errors() == []
    assert not init.flag.exists()


def test_manufacturing_mode_without_a_reboot_is_not_shown_as_loaded(init):
    init.start(NORMAL, 0, BOOT)
    res = init.start(MFG, 1, BOOT + skipped(MFG) * 2)

    assert res.returncode == 0, res.stderr  # 실패로 끝나면 유닛이 재시작을 되풀이한다
    assert not init.flag.exists()
    [error] = init.errors()
    assert NORMAL in error and MFG in error and "reboot" in error


def test_manufacturing_mode_after_a_reboot_is_loaded(init):
    res = init.start(MFG, 1, downloaded(MFG) + skipped(MFG))

    assert res.returncode == 0, res.stderr
    assert init.flag.exists()
    assert init.record.read_text() == f"{MFG}\n"
    assert init.errors() == []


def test_going_back_to_normal_without_a_reboot_leaves_the_reason(init):
    """이때 insmod 는 한참 뒤 성공을 돌려주지만 mlan0 이 없다. 원인이 로그에 남아야 한다."""
    init.start(MFG, 1, downloaded(MFG) + skipped(MFG))
    res = init.start(NORMAL, 0, downloaded(MFG) + skipped(MFG) + skipped(NORMAL))

    assert res.returncode == 0, res.stderr
    [error] = init.errors()
    assert NORMAL in error and MFG in error and "reboot" in error


@pytest.mark.parametrize("log", ["", "unrelated line\n", skipped(MFG) * 2,
                                 "[   26.149837] Wlan: FW download over, firmwarelen=1 downloaded 1\n"],
                         ids=["empty", "unrelated", "only-skip", "request-line-lost"])
def test_the_record_is_used_when_the_download_left_the_kernel_log(init, log):
    init.start(NORMAL, 0, BOOT)
    init.start(MFG, 1, log)

    assert init.record.read_text() == f"{NORMAL}\n"
    assert not init.flag.exists()
    assert len(init.errors()) == 1


@pytest.mark.parametrize("failing_dmesg", [False, True])
def test_an_unknown_firmware_changes_nothing(init, failing_dmesg):
    """재부팅 없이 패키지만 올렸고 내려받은 줄도 밀려났다. 알 수 없으면 전처럼 동작한다."""
    if failing_dmesg:
        exe(init.bindir / "dmesg", "#!/bin/sh\nexit 1\n")
    res = init.start(MFG, 1, skipped(MFG))

    assert res.returncode == 0, res.stderr
    assert init.flag.exists()
    assert not init.record.exists()
    assert init.errors() == []


def test_a_missing_run_directory_is_created(init):
    init.run_dir.rmdir()
    res = init.start(MFG, 1, downloaded(MFG))

    assert res.returncode == 0, res.stderr
    assert init.record.read_text() == f"{MFG}\n"


def test_an_unreadable_parameter_file_is_not_a_difference(init):
    init.start("", 1, downloaded(MFG))

    assert init.errors() == []
    assert init.flag.exists()


def test_the_name_comes_from_the_request_of_the_download_itself(init):
    """드라이버는 보정값 파일과 VDLL 에도 같은 말을 쓴다. 스스로 복구하면 펌웨어를 다시 받는다."""
    started = request(NORMAL) + f"[   26.000000] VDLL: Request firmware: {MFG}\n"
    log = started + "[   26.149837] Wlan: FW download over, firmwarelen=1 downloaded 1\n" + request(CAL) + skipped(MFG)
    init.start(NORMAL, 0, log)
    assert init.record.read_text() == f"{NORMAL}\n"

    init.start(NORMAL, 0, log + downloaded(MFG))
    assert init.record.read_text() == f"{MFG}\n"


@pytest.mark.parametrize("configured,errors", [(MFG, 0), (MFG_BT, 1)])
def test_a_restart_in_manufacturing_mode_compares_without_touching_the_driver(init, configured, errors):
    """블루투스를 바꾸면 fw_name 만 바뀌고 가드에서 끝난다. 시험 중인 드라이버는 그대로 둔다."""
    log = downloaded(MFG) + skipped(MFG)
    init.start(MFG, 1, log)
    init.moal.touch()

    res = init.start(configured, 1, log)

    assert res.returncode == 0, res.stderr
    assert "insmod" not in init.calls.read_text()
    assert init.flag.exists()
    assert len(init.errors()) == errors


def test_a_failed_load_does_not_keep_the_old_flag_and_still_leaves_the_reason(init):
    init.start(MFG, 1, downloaded(MFG) + skipped(MFG))
    assert init.flag.exists()
    (init.tmp / "insmod_rc").write_text("1")

    res = init.start(NORMAL, 0, downloaded(MFG) + skipped(NORMAL))

    assert res.returncode == 1
    assert not init.flag.exists()
    assert len(init.errors()) == 1


class Cli(Board):
    """wifi.sh 사본. /lib/firmware 만 임시 디렉터리로 바꾸고 라이브러리는 옆의 것을 쓴다."""

    def __init__(self, tmp_path):
        super().__init__(tmp_path)
        scripts = tmp_path / "scripts"
        scripts.mkdir()
        for path in SCRIPTS.glob("*.sh"):
            (scripts / path.name).symlink_to(path)
        (scripts / "wifi.sh").unlink()
        source = (SCRIPTS / "wifi.sh").read_text()
        assert '"/lib/firmware/$_mfg_mp"' in source
        self.wifi_sh = scripts / "wifi.sh"
        self.wifi_sh.write_text(source.replace("/lib/firmware/$_mfg_mp", f"{self.conf.parents[1]}/$_mfg_mp"))
        self.record = tmp_path / "chip_fw"
        self.env["WIFI_CHIP_FW_FILE"] = str(self.record)
        for name in ("ip", "ethtool"):
            exe(tmp_path / "bin" / name, "#!/bin/sh\nexit 0\n")

    def wifi(self, *args):
        return self.run(["bash", str(self.wifi_sh), *args])

    def mfg_section(self):
        out = self.wifi("info").stdout
        lines = out.split("[MFG]\n", 1)[1].split("\n\n", 1)[0].splitlines()
        return {key.strip(): value.strip() for key, value in (line.split(":", 1) for line in lines)}


@pytest.fixture
def cli(tmp_path):
    return Cli(tmp_path)


@pytest.mark.parametrize("args", [("mfg", "on"), ("mfg", "off"), ("0", "mfg", "on"), ("0", "mfg", "off")],
                         ids=" ".join)
def test_mfg_says_that_a_reboot_applies_it(cli, args):
    res = cli.wifi(*args)

    assert (res.returncode, res.stderr) == (0, "")
    assert "reboot" in res.stdout.lower()


def test_info_shows_the_firmware_on_the_chip(cli):
    cli.record.write_text(f"{NORMAL}\n")

    shown = cli.mfg_section()

    assert shown["chip_fw"].split()[0] == NORMAL
    assert not any("재부팅 필요" in value for value in shown.values())


@pytest.mark.parametrize("mode", ["on", "off"])
def test_info_asks_for_a_reboot_while_the_chip_runs_something_else(cli, mode):
    cli.record.write_text(f"{NORMAL if mode == 'on' else MFG}\n")
    assert cli.wifi("mfg", mode).returncode == 0

    shown = cli.mfg_section()

    assert shown["fw_name"].split()[0] == (MFG if mode == "on" else NORMAL)
    assert shown["chip_fw"].split()[0] == (NORMAL if mode == "on" else MFG)
    assert shown["profile"].startswith("MFG" if mode == "on" else "normal")
    assert "재부팅 필요" in shown["profile"]


def test_info_does_not_guess_when_nothing_was_recorded(cli):
    assert cli.wifi("mfg", "on").returncode == 0

    shown = cli.mfg_section()

    assert shown["chip_fw"].startswith("N/A")
    assert "재부팅 필요" not in shown["profile"]
