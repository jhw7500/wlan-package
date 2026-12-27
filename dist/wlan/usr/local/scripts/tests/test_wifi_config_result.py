"""`wifi <iface> config` · `wifi [iface] mfg` 는 드라이버 설정 파일에 실제로 쓴 뒤에만 성공을 알린다.

wifi.sh 를 실제로 실행한다. 고정 경로의 wifi_config.py 호출은 PATH 의 python3 스텁이 받아, 경로만
임시 디렉터리로 바꾼 사본을 실행한다. 설정 파일은 출하 wifi_mod_para.conf 의 사본이다.
"""
import os
import re
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WIFI_SH = SCRIPTS / "wifi.sh"
WIFI_INIT = SCRIPTS / "wifi_init.sh"
WIFI_INIT_UNIT = SCRIPTS.parents[2] / "etc/systemd/system/wifi_init.service"
WIFI_CONFIG = SCRIPTS.parent / "logger/wifi_config.py"
SHIPPED_CONF = SCRIPTS.parents[1] / "lib/firmware/cts/wifi_mod_para.conf"

SUTILS_STUB = """
import logging, logging.handlers
class Logger:
    def __init__(self, **kwargs): pass
    def message(self, level, text, extra=None): pass
def _EXTRA_(): return ("", 0)
"""


def exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


class Board:
    def __init__(self, tmp_path):
        firmware = tmp_path / "firmware"
        (firmware / "cts").mkdir(parents=True)
        self.conf = firmware / "cts/wifi_mod_para.conf"
        self.conf.write_text(SHIPPED_CONF.read_text())
        json_conf = tmp_path / "wifi_init_conf.json"
        json_conf.write_text('{"global": {}, "mlan0": {}, "mlan1": {}}\n')

        logger_dir = tmp_path / "logger"
        logger_dir.mkdir()
        (logger_dir / "sUTILS.py").write_text(SUTILS_STUB)
        source = WIFI_CONFIG.read_text()
        assert "/lib/firmware/" in source and "/usr/local/etc/wifi_init_conf.json" in source
        self.wifi_config = logger_dir / "wifi_config.py"
        self.wifi_config.write_text(source.replace("/lib/firmware/", f"{firmware}/").replace(
            "/usr/local/etc/wifi_init_conf.json", str(json_conf)))

        bindir = tmp_path / "bin"
        bindir.mkdir()
        for name in ("logger", "sync", "systemctl", "mlanutl", "wpa_cli", "iw"):
            exe(bindir / name, "#!/bin/sh\nexit 0\n")
        exe(bindir / "python3",
            '#!/bin/sh\nif [ "$1" = /usr/local/logger/wifi_config.py ]; then\n'
            f'  shift; exec "{sys.executable}" "{self.wifi_config}" "$@"\nfi\n'
            f'exec "{sys.executable}" "$@"\n')
        self.env = dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin", LC_ALL="C.UTF-8",
                        WIFI_RUN_DIR=str(tmp_path / "run"), WIFI_INIT_CONF_JSON=str(json_conf))
        self.tmp = tmp_path

    def run(self, argv):
        return subprocess.run(argv, env=self.env, cwd=self.tmp, capture_output=True, text=True, timeout=30)

    def wifi(self, *args):
        return self.run(["bash", str(WIFI_SH), *args])

    def block(self, name):
        body = re.search(rf"^{name} = {{\n(.*?)^}}", self.conf.read_text(), re.S | re.M).group(1)
        return [line.strip() for line in body.splitlines()]

    def drop_block(self, name):
        self.conf.write_text(re.sub(rf"^{name} = {{\n.*?^}}\n", "", self.conf.read_text(), flags=re.S | re.M))


@pytest.fixture
def board(tmp_path):
    return Board(tmp_path)


COMMANDS = [("0", "config", "drvdbg", "0x7"), ("0", "mfg", "on"), ("0", "mfg", "off"), ("mfg", "on"), ("mfg", "off")]


@pytest.mark.parametrize("args", COMMANDS, ids=" ".join)
def test_failed_write_is_reported_as_failure(board, args):
    board.conf.unlink()
    board.conf.mkdir()  # 읽기도 쓰기도 실패한다(root 로 시험해도 같다)

    res = board.wifi(*args)

    assert res.returncode == 1, res.stdout + res.stderr
    assert res.stdout == ""
    assert re.search(r"^Error: .*not (fully )?written", res.stderr, re.M)


@pytest.mark.parametrize("args", COMMANDS, ids=" ".join)
def test_missing_block_is_reported_as_failure(board, args):
    board.drop_block("SD9098_0")

    res = board.wifi(*args)

    assert res.returncode == 1, res.stdout + res.stderr
    assert res.stdout == ""
    assert "SD9098_0 not found" in res.stderr


def test_successful_config_writes_the_block_and_keeps_its_message(board):
    res = board.wifi("0", "config", "drvdbg", "0x7")

    assert (res.returncode, res.stderr) == (0, "Apply: reboot.\n")
    assert res.stdout == "config drvdbg value set to 0x7 for mlan0\n"
    assert "drvdbg=0x7" in board.block("SD9098_0")
    assert "drvdbg=0x7" not in board.block("SD9098_1")


@pytest.mark.parametrize("args,blocks", [(("0", "mfg", "on"), ["SD9098_0"]), (("1", "mfg", "on"), ["SD9098_1"]),
                                         (("mfg", "on"), ["SD9098_0", "SD9098_1"])])
def test_successful_mfg_writes_mode_and_firmware_together(board, args, blocks):
    res = board.wifi(*args)

    assert (res.returncode, res.stderr) == (0, "")
    for name in ("SD9098_0", "SD9098_1"):
        written = {"mfg_mode=1", "fw_name=cts/sd9098_wlan.bin"} <= set(board.block(name))
        assert written == (name in blocks), name


@pytest.mark.parametrize("args", [("0", "mfg", "on"), ("mfg", "on")], ids=" ".join)
def test_mfg_fails_when_only_the_firmware_name_cannot_be_written(board, args):
    wrapper = board.tmp / "bin/python3"
    exe(wrapper, wrapper.read_text().replace("#!/bin/sh\n", '#!/bin/sh\n[ "$3" != fw_name ] || exit 1\n', 1))

    res = board.wifi(*args)

    assert res.returncode == 1, res.stdout + res.stderr
    assert res.stdout == ""
    assert "not fully written" in res.stderr
    assert "mfg_mode=1" in board.block("SD9098_0")  # 일부는 바뀌었으므로 안내도 그렇게 말해야 한다


@pytest.mark.parametrize("args", COMMANDS, ids=" ".join)
def test_a_full_disk_leaves_the_file_as_it_was(board, args):
    """쓰다가 실패해도 원래 파일이 남아야 한다. 비워지면 드라이버 설정이 사라진다."""
    before = board.conf.read_bytes()
    wrapper = board.tmp / "bin/python3"
    exe(wrapper, wrapper.read_text().replace("#!/bin/sh\n", "#!/bin/sh\nulimit -f 0\n", 1))

    res = board.wifi(*args)

    assert res.returncode == 1, res.stdout + res.stderr
    assert res.stdout == ""
    assert "File too large" in res.stderr  # 쓰기 단계에서 실패했다는 확인
    assert board.conf.read_bytes() == before
    assert [p.name for p in board.conf.parent.iterdir()] == [board.conf.name]


def test_a_written_file_keeps_its_mode_and_symlink(board):
    real = board.tmp / "real.conf"
    board.conf.rename(real)
    real.chmod(0o640)
    board.conf.symlink_to(real)

    res = board.wifi("0", "config", "drvdbg", "0x7")

    assert res.returncode == 0, res.stderr
    assert board.conf.is_symlink() and "drvdbg=0x7" in real.read_text()
    assert real.stat().st_mode & 0o7777 == 0o640


def test_wifi_config_rejects_an_unknown_interface(board):
    before = board.conf.read_text()
    res = board.run([sys.executable, str(board.wifi_config), "wlan9", "drvdbg", "1"])
    assert res.returncode == 1
    assert board.conf.read_text() == before


OLD_FW, NEW_FW = "fw_name=cts/old.bin", "fw_name=cts/sd9098_wlan_v1.bin"


@pytest.mark.parametrize("state,level", [("outdated", "local0.info"), ("unwritable", "local0.err"),
                                         ("missing", "local0.err"), ("empty", "local0.err"),
                                         ("no-block", "local0.err")])
def test_boot_continues_whatever_happens_to_the_firmware_name(board, state, level):
    """wifi_init.sh 는 set -e 다. fw_name 을 읽거나 쓰지 못해도 부팅 순서가 멈추면 안 된다."""
    board.conf.write_text(board.conf.read_text().replace(NEW_FW, OLD_FW))
    assert OLD_FW in board.block("SD9098_0") and OLD_FW in board.block("SD9098_1")
    if state in ("missing", "unwritable"):
        board.conf.unlink()
    if state == "unwritable":
        board.conf.mkdir()
    elif state == "empty":
        board.conf.write_text("")
    elif state == "no-block":
        board.drop_block("SD9098_0")
    exe(board.tmp / "bin/logger", '#!/bin/sh\necho "$*"\n')
    source = WIFI_INIT.read_text()
    section = source[source.index("MFG_MODE=$(grep"):source.index("# 인터페이스 활성 폴백 기본값")]
    assert "wifi_config.py 2 fw_name" in section and "/lib/firmware/" in section
    script = board.tmp / "boot.sh"
    script.write_text("set -euo pipefail\ntag=t; BUS_TYPE=sdio; MOD_PARA=cts/wifi_mod_para.conf\n"
                      + section.replace("/lib/firmware/", f"{board.conf.parents[1]}/") + "echo boot-continues\n")

    res = board.run(["bash", str(script)])

    assert res.returncode == 0, res.stdout + res.stderr
    log, last = res.stdout.splitlines()
    assert last == "boot-continues"
    assert log.startswith(f"-p {level} ") and "fw_name auto-update" in log
    if state == "outdated":
        assert NEW_FW in board.block("SD9098_0") and NEW_FW in board.block("SD9098_1")


@pytest.mark.parametrize("lost", ["missing", "empty"])
@pytest.mark.parametrize("source_of_restore,bluetooth,mode,firmware", [
    ("backup", False, "1", "cts/sd9098_wlan.bin"),
    ("backup", False, "0", "cts/sd9098_wlan_v1.bin"),
    ("default", True, "0", "cts/sduart9098_combo_v1.bin"),
])
def test_boot_judges_the_restored_parameter_file(board, lost, source_of_restore, bluetooth, mode, firmware):
    """제조 모드 판정과 fw_name 은 복구가 끝난 파일을 봐야 한다.

    복구가 판정보다 늦으면 판정은 빈 파일로 끝나고, 드라이버는 복구된 파일의 값으로 올라온다.
    wifi_init.service 의 순서대로 복구, wifi_apply_enabled.sh 의 판정, wifi_init.sh 의 판정을 실행한다.
    """
    backup = board.conf.with_name(board.conf.name + ".bak")
    if source_of_restore == "backup":
        backup.write_text(board.conf.read_text().replace(NEW_FW, f"{NEW_FW}\n\tmfg_mode={mode}"))
    default = board.tmp / "default"
    (default / "wlan").mkdir(parents=True)
    (default / "wlan/wifi_mod_para.conf").write_text(SHIPPED_CONF.read_text())
    board.conf.unlink()
    if lost == "empty":
        board.conf.touch()
    (board.tmp / "wifi_init_conf.json").write_text(
        '{"global": {"BLUETOOTH": {"enable": %s}}, "mlan0": {}, "mlan1": {}}\n' % str(bluetooth).lower())

    steps = re.findall(r"^ExecStart(?:Pre)?=-?/usr/local/scripts/(\S+)", WIFI_INIT_UNIT.read_text(), re.M)
    assert steps.index("wifi_apply_enabled.sh") < steps.index("wifi_init.sh")
    body = ""
    for step in steps:
        text = (SCRIPTS / step).read_text()
        if step == "wifi_mod_para_restore.sh":
            body += f"(\n{text}\n)\n"
        elif step == "wifi_apply_enabled.sh":
            found = re.findall(r"^MFG_MODE=\$\(grep .*\n", text, re.M)
            assert len(found) == 1, found
            body += "_MOD_PARA=cts/wifi_mod_para.conf\n" + found[0] + 'echo "units=$MFG_MODE"\n'
        elif step == "wifi_init.sh":
            body += text[text.index("MFG_MODE=$(grep"):text.index("# 인터페이스 활성 폴백 기본값")]
    for real, fake in (("/lib/firmware/", f"{board.conf.parents[1]}/"), ("/opt/wlan/config", str(default)),
                       ("/usr/local/scripts/backup_file.sh", f"bash {SCRIPTS}/backup_file.sh"),
                       ("/usr/local/etc/wifi_init_conf.json", str(board.tmp / "wifi_init_conf.json"))):
        body = body.replace(real, fake)
    script = board.tmp / "boot.sh"
    script.write_text("set -euo pipefail\ntag=t; BUS_TYPE=sdio; MOD_PARA=cts/wifi_mod_para.conf\n"
                      + body + 'echo "judged=$MFG_MODE"\n')

    res = board.run(["bash", str(script)])

    assert res.returncode == 0, res.stdout + res.stderr
    assert [l for l in res.stdout.splitlines() if "=" in l] == [f"units={mode}", f"judged={mode}"]
    for name in ("SD9098_0", "SD9098_1"):
        assert f"fw_name={firmware}" in board.block(name), (name, board.block(name))
