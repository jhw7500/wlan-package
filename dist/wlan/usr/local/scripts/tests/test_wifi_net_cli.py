"""`wifi [iface] net apply|status` CLI 어순.

인터페이스는 `wifi` 바로 다음에 오고, 없으면 전체 대상이다. 뒤에 쓰던 옛 형식(`wifi net apply 0`)은
안내를 내고 같은 동작을 한다. networkd·ip 명령은 호출을 기록하는 PATH 스텁으로 바꾼다.
"""
import os
import subprocess
from pathlib import Path

import pytest

WIFI_SH = Path(__file__).resolve().parents[1] / "wifi.sh"
STUBS = ("systemctl", "ip", "logger", "sync", "jq", "iw", "mlanutl", "wpa_cli", "ethtool")


@pytest.fixture
def wifi(tmp_path):
    calls = tmp_path / "calls.log"
    bindir = tmp_path / "bin"
    bindir.mkdir()
    for name in STUBS + ("networkctl",):
        help_line = 'if [ "$1" = --help ]; then echo "  reconfigure DEVICES..."; exit 0; fi\n'
        stub = bindir / name
        stub.write_text("#!/bin/bash\n" + (help_line if name == "networkctl" else "")
                        + f'echo "{name} $*" >> "{calls}"\nexit 0\n')
        stub.chmod(0o755)
    env = dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin", LC_ALL="C.UTF-8",
               WIFI_RUN_DIR=str(tmp_path / "run"))

    def run(*args):
        calls.write_text("")
        res = subprocess.run(["bash", str(WIFI_SH), *args], env=env, cwd=tmp_path,
                             capture_output=True, text=True, timeout=30)
        changes = [c for c in calls.read_text().splitlines() if c.startswith(("networkctl", "systemctl"))]
        return res, changes

    return run


def ifaces_shown(res):
    return [line[:-1] for line in res.stdout.splitlines() if line.endswith(":") and not line.startswith(" ")]


@pytest.mark.parametrize("sel,iface", [("0", "mlan0"), ("mlan0", "mlan0"), ("1", "mlan1"),
                                       ("mlan1", "mlan1"), ("2", "eth0"), ("eth0", "eth0")])
def test_iface_comes_right_after_wifi(wifi, sel, iface):
    res, changes = wifi(sel, "net", "apply")
    assert (res.returncode, res.stderr) == (0, "")
    assert changes == ["networkctl reload", f"networkctl reconfigure {iface}"]

    res, changes = wifi(sel, "net", "status")
    assert (res.returncode, res.stderr) == (0, "")
    assert ifaces_shown(res) == [iface]
    assert changes == []


def test_without_iface_the_command_covers_everything(wifi):
    res, changes = wifi("net", "apply")
    assert res.returncode == 0
    assert changes == ["networkctl reload"]
    assert "wifi <iface> net apply" in res.stdout

    res, _ = wifi("net", "status")
    assert res.returncode == 0
    assert ifaces_shown(res) == ["mlan0", "mlan1", "eth0"]


def test_old_trailing_iface_still_works_and_names_the_new_form(wifi):
    res, changes = wifi("net", "apply", "eth0")
    assert res.returncode == 0
    assert changes == ["networkctl reload", "networkctl reconfigure eth0"]
    assert "wifi eth0 net apply" in res.stderr

    res, _ = wifi("net", "status", "0")
    assert res.returncode == 0
    assert ifaces_shown(res) == ["mlan0"]
    assert "wifi 0 net status" in res.stderr


def test_apply_does_not_claim_other_interfaces_stay_as_they_are(wifi):
    # networkctl reload 는 .network 가 바뀐 인터페이스를 모두 다시 설정한다(보드 systemd 254 확인).
    res, _ = wifi("0", "net", "apply")
    assert res.stdout.startswith("mlan0 reconfigured")
    assert "saved .network changes of other interfaces are applied too" in res.stdout

    res, _ = wifi("net", "apply")
    assert "saved .network changes are applied to their interfaces" in res.stdout

    for args in (("0", "net"), ()):
        res, _ = wifi(*args)
        assert "저장만 해 둔 다른 iface 변경도 함께" in res.stdout + res.stderr

    res, _ = wifi("ip", "apply")
    assert "저장된 변경이 없는 다른 iface는 안 끊김" in res.stderr


@pytest.mark.parametrize("args,message", [
    (("0", "net", "apply", "1"), "wifi <iface> net apply"),
    (("0", "net", "status", "0"), "wifi <iface> net status"),
    (("0", "net", "restart"), "wifi net restart"),
    (("0", "net"), "Usage: wifi [iface] net apply"),
    (("net", "apply", "9"), "unknown iface '9'"),
])
def test_unsupported_forms_are_rejected_without_touching_the_network(wifi, args, message):
    res, changes = wifi(*args)
    assert res.returncode == 1
    assert changes == []
    assert message in res.stderr


@pytest.mark.parametrize("sel,iface", [("0", "mlan0"), ("1", "mlan1"), ("2", "eth0")])
def test_ip_apply_typo_points_to_the_command_that_only_applies_saved_changes(tmp_path, sel, iface):
    """`wifi 0 ip apply` 는 주소 자리로 들어간다. 안내가 networkd 전체 재시작을 권하면 안 된다."""
    network = tmp_path / "network"
    network.mkdir()
    saved = network / f"30-{iface}.network"
    saved.write_text(f"[Match]\nName={iface}\n\n[Network]\nAddress=192.0.2.10/24\n")
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    for path in WIFI_SH.parent.glob("*.sh"):
        (scripts / path.name).symlink_to(path)
    copy = scripts / "wifi.sh"
    copy.unlink()
    copy.write_text(WIFI_SH.read_text().replace("/etc/systemd/network", str(network)))
    before = saved.read_text()

    res = subprocess.run(["bash", str(copy), sel, "ip", "apply"], cwd=tmp_path, capture_output=True, text=True,
                         timeout=30, env=dict(os.environ, WIFI_RUN_DIR=str(tmp_path / "run")))

    assert res.returncode == 1
    assert f"wifi {iface} net apply" in res.stderr
    assert "wifi ip apply" not in res.stderr
    assert saved.read_text() == before


@pytest.mark.parametrize("word,job", [("restart", "restart"), ("start", "start"), ("up", "start"), ("1", "start")])
@pytest.mark.parametrize("reset_rc", [0, 1])
def test_bridge_start_clears_the_start_count_first(wifi, tmp_path, word, job, reset_rc):
    """브리지는 5분에 3번까지만 시작된다. 사용자가 요청한 시작은 앞서 센 횟수를 지우고 한다(#679).

    systemd 가 이미 내려놓은 유닛이면 지울 것이 없어 1 로 끝난다. 그때도 시작은 한다.
    """
    stub = tmp_path / "bin/systemctl"
    stub.write_text(stub.read_text().replace("exit 0\n", f'[ "$1" = reset-failed ] && exit {reset_rc}\nexit 0\n'))
    res, changes = wifi("0", "br", word)
    assert res.returncode == 0, res.stderr
    assert changes == ["systemctl reset-failed wifi_bridge@mlan0", f"systemctl {job} wifi_bridge@mlan0"]


def test_bridge_stop_only_stops(wifi):
    res, changes = wifi("0", "br", "stop")
    assert (res.returncode, changes) == (0, ["systemctl stop wifi_bridge@mlan0"])
