"""펌웨어 복구 뒤 유닛·무선 설정 되돌리기(#622).

드라이버가 펌웨어를 복구하면 mlan* 장치가 지워졌다가 새 ifindex 로 다시 생긴다. 그때 장치에 묶인
유닛(BindsTo)은 멈춘 채 남고, 부팅 때 넣은 무선 설정은 펌웨어 기본값으로 돌아간다. 여기서는
`wlan_netdev_restore.sh` 를 가짜 장치·mlanutl·systemctl 위에서 실제로 실행해 본다.
"""
import json
import os
import re
import subprocess
import time
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WLAN = SCRIPTS.parents[2]
RESTORE = SCRIPTS / "wlan_netdev_restore.sh"
HOOK = SCRIPTS / "wlan_wpa_reattach.sh"
WIFI_INIT = SCRIPTS / "wifi_init.sh"
RADIO_LIB = SCRIPTS / "wifi_radio_setup_lib.sh"
WPA_UNIT = WLAN / "opt/wlan/config/wpa_supplicant/wpa_supplicant@.service"
UNIT = WLAN / "etc/systemd/system/wlan_netdev_restore@.service"
RULES = WLAN / "etc/udev/rules.d/99-wlan-wpa-reattach.rules"
TEMPLATE = WLAN / "opt/wlan/config/wifi_init_conf.json"
LOGGERS = [f"{u}@mlan0.service" for u in (
    "wifi_logger", "wifi_logger_link", "wifi_logger_scan", "wifi_logger_stat", "wifi_link_snapshot")]
BRIDGE = "wifi_bridge@mlan0.service"

SYSTEMCTL = r"""#!/bin/bash
# 유닛 상태는 $T/state/<유닛>, 장치에 묶인 유닛은 $T/bound_by 에 둔다.
st() { cat "$T/state/$1" 2>/dev/null || echo inactive; }
case "$1" in
    show) echo "$*" >> "$T/queries"; cat "$T/bound_by"; exit 0 ;;
    is-active) shift; rc=3; for u; do s=$(st "$u"); echo "$s"; [ "$s" = active ] && rc=0; done; exit $rc ;;
    is-enabled) exit 0 ;;
esac
echo "systemctl $*" >> "$T/calls"
case " $* " in
    *" start "*)
        [ -e "$T/on_start" ] && . "$T/on_start"
        rc=0
        for u; do
            case "$u" in *.service) ;; *) continue ;; esac
            if [ -e "$T/broken/$u" ]; then echo failed > "$T/state/$u"; rc=1; else echo active > "$T/state/$u"; fi
        done
        exit $rc ;;
    *" stop "*) [ -e "$T/on_stop" ] && . "$T/on_stop" ;;
esac
exit 0
"""


class Board:
    def __init__(self, tmp):
        self.t = tmp
        for d in ("bin", "scripts", "run", "state", "broken", "net/mlan0", "net/mlan1", "proc/mwlan",
                  "ipv4/mlan0", "ipv4/mlan1"):
            (tmp / d).mkdir(parents=True)
        for name, body in {
            "systemctl": SYSTEMCTL,
            "logger": '#!/bin/bash\necho "$*" >> "$T/log"\n',
            "mlanutl": '#!/bin/bash\necho "mlanutl $*" >> "$T/calls"\n[ -e "$T/on_mlanutl" ] && . "$T/on_mlanutl"\nexit 0\n',
            "sleep": '#!/bin/bash\necho "sleep $*" >> "$T/sleeps"\n[ -e "$T/on_sleep" ] && . "$T/on_sleep"\nexit 0\n',
            "mv": '#!/bin/bash\n[ -e "$T/on_mv" ] && . "$T/on_mv"\nexec /bin/mv "$@"\n',
            "wpa_cli": "#!/bin/bash\nexit 1\n",
            "iw": "#!/bin/bash\nexit 1\n",
        }.items():
            path = tmp / "bin" / name
            path.write_text(body)
            path.chmod(0o755)
        for src in (*SCRIPTS.glob("*_lib.sh"), RESTORE, HOOK):
            text = src.read_text(encoding="utf-8")
            for old, new in (("/usr/bin/systemctl", "bin/systemctl"), ("/usr/bin/logger", "bin/logger"),
                             ("/sys/class/net", "net"), ("/proc/mwlan", "proc/mwlan"),
                             ("/proc/sys/net/ipv4/conf", "ipv4"), ("/run/wifi", "run"),
                             ("/lib/firmware/cts/config/debug.conf", "debug.conf")):
                text = text.replace(old, str(tmp / new))
            (tmp / "scripts" / src.name).write_text(text)
            (tmp / "scripts" / src.name).chmod(0o755)
        (tmp / "debug.conf").touch()
        self.conf = json.loads(TEMPLATE.read_text(encoding="utf-8"))
        self.save()
        self.status(0)
        self.states(**{"wifi_init.service": "active"})
        for iface in ("mlan0", "mlan1"):
            self.ifindex(iface, 3)
            (tmp / "ipv4" / iface / "ignore_routes_with_linkdown").write_text("0\n")

    def save(self):
        (self.t / "conf.json").write_text(json.dumps(self.conf))

    def status(self, value):
        (self.t / "proc/mwlan/wifi_status").write_text(f"{value}\n")

    def ifindex(self, iface, value):
        (self.t / "net" / iface / "ifindex").write_text(f"{value}\n")

    def linkdown(self, iface="mlan0"):
        return (self.t / "ipv4" / iface / "ignore_routes_with_linkdown").read_text().strip()

    def env(self):
        return dict(os.environ, T=str(self.t), PATH=f"{self.t}/bin:{os.environ['PATH']}",
                    WIFI_INIT_CONF_JSON=str(self.t / "conf.json"), WIFI_RUN_DIR=str(self.t / "run"),
                    WIFI_MCS_PENDING_DIR=str(self.t / "run"), WPA_CONF_DIR=str(self.t))

    def run(self, *args, script="wlan_netdev_restore.sh"):
        return subprocess.run(["bash", str(self.t / "scripts" / script), *args],
                              capture_output=True, text=True, timeout=30, env=self.env())

    def lib(self, code):
        """wifi_init.sh 처럼 라이브러리를 불러 함수를 실행한다(set -euo pipefail)."""
        libs = "".join(f'. "{self.t}/scripts/{n}"\n' for n in (
            "wifi_init_config_lib.sh", "wifi_fw_config_lib.sh", "wlan_link_lib.sh", "wifi_radio_setup_lib.sh"))
        res = subprocess.run(["bash", "-c", f"set -euo pipefail\ntag=wifi_init.sh\n{libs}{code}"],
                             capture_output=True, text=True, timeout=30, env=self.env())
        assert res.returncode == 0, res.stderr
        return res.stdout

    def booted(self, *ifaces):
        """wifi_init 이 설정을 다 넣은 상태."""
        for iface in ifaces or ("mlan0",):
            self.lib(f'wlan_netdev_mark_ready {iface} "$(wlan_netdev_ifindex {iface})" {self.linkdown(iface)}')

    def lines(self, name):
        path = self.t / name
        return path.read_text().splitlines() if path.exists() else []

    def states(self, **units):
        for unit, state in units.items():
            (self.t / "state" / unit).write_text(state + "\n")

    def bound(self, units):
        (self.t / "bound_by").write_text(" ".join(units) + "\n")

    @property
    def record(self):
        return self.lines("run/netdev_units_mlan0")


@pytest.fixture
def board(tmp_path):
    return Board(tmp_path)


# ── 설정: 연결 전에, 장치가 바뀌었을 때만 ─────────────────────────────────

def test_settings_are_reapplied_when_the_device_was_recreated(board):
    board.booted()
    board.ifindex("mlan0", 5)
    res = board.run("settings", "mlan0")
    assert res.returncode == 0, res.stderr
    sent = "\n".join(board.lines("calls"))
    path = board.conf["global"]["TXPWRLIMIT_PATH"]
    for want in (f"mlanutl mlan0 hostcmd {path} txpwrlimit_2g_cfg_set",
                 *(f"mlanutl mlan0 hostcmd {path} txpwrlimit_5g_cfg_set_sub{n}" for n in range(4)),
                 f"mlanutl mlan0 hostcmd {board.t}/debug.conf enable_thermal_mgmt",
                 "mlanutl mlan0 macctrl 0x00010e13", "mlanutl mlan0 httxcfg 0x00000063",
                 "mlanutl mlan0 htcapinfo 0x05c20000", "mlanutl mlan0 antcfgnss 0x1111",
                 "mlanutl mlan0 rate_adapt_cfg 1 40 65", "mlanutl mlan0 mcstiercfg ht 15 vht 7"):
        assert want in sent, f"{want} 를 다시 넣지 않았다:\n{sent}"
    assert "mlan1" not in sent


def test_settings_are_applied_once_per_device(board):
    board.booted()
    board.ifindex("mlan0", 5)
    board.run("settings", "mlan0")
    assert board.lines("calls")
    (board.t / "calls").unlink()
    board.run("settings", "mlan0")
    assert board.lines("calls") == [], "연결이 끊겨 supplicant 만 다시 시작해도 설정을 다시 넣었다"


@pytest.mark.parametrize("ready", [False, True])
def test_settings_stay_out_of_the_boot_path(board, ready):
    """표식이 없으면 아직 wifi_init 이 넣을 차례고, ifindex 가 같으면 이미 들어가 있다."""
    if ready:
        board.booted()
    res = board.run("settings", "mlan0")
    assert res.returncode == 0, res.stderr
    assert board.lines("calls") == []


def test_restore_covers_every_setting_the_boot_path_applies():
    """부팅 쪽에 인터페이스별 설정을 더하고 복구 쪽을 빠뜨리면 여기서 걸린다."""
    call = re.compile(r"^\s*(apply_iface_\w+)\s", re.M)
    boot = set(call.findall(WIFI_INIT.read_text(encoding="utf-8")))
    assert len(boot) >= 3, boot
    assert set(call.findall(RESTORE.read_text(encoding="utf-8"))) == boot


def test_settings_wait_until_the_driver_finished_the_reload(board):
    board.booted()
    board.ifindex("mlan0", 5)
    board.status(10)
    (board.t / "on_sleep").write_text(
        'n=$(wc -l < "$T/sleeps")\nif [ "$n" = 3 ]; then [ -e "$T/calls" ] && echo early >> "$T/bad"; echo 0 > "$T/proc/mwlan/wifi_status"; fi\n')
    assert board.run("settings", "mlan0").returncode == 0
    assert board.lines("bad") == [], "드라이버가 끝나기 전에 설정을 넣었다"
    assert board.lines("calls")


def test_settings_do_not_wait_forever_for_the_driver(board):
    board.booted()
    board.ifindex("mlan0", 5)
    board.status(10)
    assert board.run("settings", "mlan0").returncode == 0
    waits = [s for s in board.lines("sleeps") if s == "sleep 0.2"]
    assert 15 <= len(waits) <= 40, len(waits)
    assert board.lines("calls"), "상한이 지나면 그대로 진행해야 한다"
    assert any("local0.warn" in l and "wifi_status" in l for l in board.lines("log"))


def test_a_hanging_driver_call_cannot_hold_the_connection_back(board):
    board.booted()
    board.ifindex("mlan0", 5)
    (board.t / "on_mlanutl").write_text("/bin/sleep 20\n")
    script = board.t / "scripts/wlan_netdev_restore.sh"
    text = script.read_text()
    assert text.count("SETTINGS_LIMIT_SEC=20\n") == 1
    script.write_text(text.replace("SETTINGS_LIMIT_SEC=20\n", "SETTINGS_LIMIT_SEC=1\n"))
    began = time.monotonic()
    res = board.run("settings", "mlan0")
    assert time.monotonic() - began < 10
    assert res.returncode != 0
    assert any("local0.err" in l and "settings" in l for l in board.lines("log"))


def test_two_interfaces_do_not_mix_their_settings(board):
    """antcfgnss 는 두 인터페이스가 함께 쓰는 값이라 나란히 넣지 않는다."""
    board.conf["mlan1"]["enabled"] = True
    board.save()
    board.booted("mlan0", "mlan1")
    board.ifindex("mlan0", 5)
    board.ifindex("mlan1", 6)
    (board.t / "on_mlanutl").write_text("/bin/sleep 0.02\n")
    procs = [subprocess.Popen(["bash", str(board.t / "scripts/wlan_netdev_restore.sh"), "settings", i],
                              env=board.env(), stderr=subprocess.DEVNULL) for i in ("mlan0", "mlan1")]
    assert [p.wait(timeout=30) for p in procs] == [0, 0]
    order = [l.split()[1] for l in board.lines("calls")]
    assert set(order) == {"mlan0", "mlan1"}
    changes = sum(a != b for a, b in zip(order, order[1:]))
    assert changes == 1, order


@pytest.mark.parametrize("value", ["1", "0"])
def test_linkdown_route_policy_returns_with_the_device(board, value):
    """eth_fallback·peer_route 가 mlan0 에 걸어 둔 커널 값도 장치와 함께 사라진다."""
    node = board.t / "ipv4/mlan0/ignore_routes_with_linkdown"
    node.write_text(f"{value}\n")
    board.booted()
    node.write_text("0\n")
    board.ifindex("mlan0", 5)
    board.run("settings", "mlan0")
    assert board.linkdown() == value
    # 두 번째 복구에도 남아 있어야 한다.
    node.write_text("0\n")
    board.ifindex("mlan0", 7)
    board.run("settings", "mlan0")
    assert board.linkdown() == value


def test_settings_do_not_bring_back_a_marker_that_wifi_init_removed(board):
    """설정을 넣는 사이에 wifi_init 이 다시 시작하면, 준비됐다는 표식은 wifi_init 이 새로 남긴다."""
    board.booted()
    board.ifindex("mlan0", 5)
    (board.t / "on_mlanutl").write_text('rm -f "$T/run/netdev_ready_mlan0"\n')
    board.run("settings", "mlan0")
    assert board.lines("calls")
    assert not (board.t / "run/netdev_ready_mlan0").exists()


def test_a_marker_removed_at_the_last_moment_stays_removed(board):
    """과열 차단·wifi_init 은 표식을 지워 복구를 막는다. 끝났다고 적는 바로 그 순간에 지워도 되살아나면 안 된다."""
    board.booted()
    board.ifindex("mlan0", 5)
    (board.t / "on_mv").write_text(
        'case "$*" in *netdev_*) echo x >> "$T/raced"; rm -f "$T/run/netdev_ready_mlan0" ;; esac\n')
    assert board.run("settings", "mlan0").returncode == 0
    assert board.lines("calls") and board.lines("raced") == ["x"]
    assert not (board.t / "run/netdev_ready_mlan0").exists()


# ── 유닛: 돌던 것만 ───────────────────────────────────────────────────────

def test_record_keeps_only_units_that_were_running(board):
    board.booted()
    board.bound([*LOGGERS, BRIDGE, "wifi_arping@mlan0.service", "wifi_capture@mlan0.service",
                 "wlan_netdev_restore@mlan0.service"])
    board.states(**{u: "active" for u in LOGGERS}, **{
        BRIDGE: "activating", "wifi_arping@mlan0.service": "inactive", "wifi_capture@mlan0.service": "failed",
        "wlan_netdev_restore@mlan0.service": "activating"})
    assert board.run("record", "mlan0").returncode == 0
    assert sorted(board.record) == sorted([*LOGGERS, BRIDGE])
    assert board.lines("queries") == ["show -p BoundBy --value sys-subsystem-net-devices-mlan0.device"]


def test_nothing_is_recorded_unless_boot_setup_is_complete(board):
    """wifi_init 이 모듈을 내리는 동안의 제거까지 적으면, 나중에 끈 유닛을 되살린다."""
    board.bound(LOGGERS)
    board.states(**{u: "active" for u in LOGGERS})
    assert board.run("record", "mlan0").returncode == 0
    assert not (board.t / "run/netdev_units_mlan0").exists()
    assert board.lines("queries") == [], "wifi_init 이 도는 동안에는 systemd 에 묻지도 않는다"


def test_second_removal_keeps_units_not_started_yet(board):
    board.booted()
    board.bound([*LOGGERS, BRIDGE])
    board.states(**{u: "active" for u in [*LOGGERS, BRIDGE]})
    board.run("record", "mlan0")
    board.states(**{u: "inactive" for u in LOGGERS}, **{BRIDGE: "active"})
    board.run("record", "mlan0")
    assert sorted(board.record) == sorted([*LOGGERS, BRIDGE])


def test_boot_setup_forgets_an_unfinished_record(board):
    """복구가 실패해 장치가 돌아오지 않으면 기록이 남는다. wifi_init 이 다시 시작하면 버린다."""
    board.booted()
    board.bound(LOGGERS)
    board.states(**{u: "active" for u in LOGGERS})
    board.run("record", "mlan0")
    board.ifindex("mlan0", 5)
    board.run("settings", "mlan0")
    assert board.record and board.lines("run/netdev_applied_mlan0") == ["5"]
    board.lib("wlan_netdev_forget")
    assert list((board.t / "run").glob("netdev_*mlan*")) == []


def test_a_record_in_progress_does_not_outlive_the_marker(board):
    """적는 사이에 과열 차단이나 wifi_init 이 표식과 기록을 지웠으면, 늦게 쓴 기록도 남기지 않는다."""
    board.booted()
    board.bound(LOGGERS)
    board.states(**{u: "active" for u in LOGGERS})
    (board.t / "on_mv").write_text('rm -f "$T/run/netdev_ready_mlan0" "$T/run/netdev_units_mlan0"\n')
    assert board.run("record", "mlan0").returncode == 0
    assert not (board.t / "run/netdev_units_mlan0").exists()


def test_units_stay_stopped_without_the_marker(board):
    """과열 차단은 표식을 지운다. 그때 기록이 남아 있어도 켜지 않고, 다음 복구로도 넘기지 않는다."""
    (board.t / "run/netdev_units_mlan0").write_text(f"{LOGGERS[0]}\n{BRIDGE}\n")
    assert board.run("units", "mlan0").returncode == 0
    assert board.lines("calls") == []
    assert not (board.t / "run/netdev_units_mlan0").exists()


def test_only_recorded_units_are_started(board):
    board.booted()
    (board.t / "run/netdev_units_mlan0").write_text("".join(f"{u}\n" for u in [*LOGGERS, BRIDGE]))
    res = board.run("units", "mlan0")
    assert res.returncode == 0, res.stderr
    calls = [c.split() for c in board.lines("calls")]
    start = [c for c in calls if "start" in c]
    assert len(start) == 1 and "--job-mode=ignore-dependencies" in start[0], calls
    assert sorted(w for w in start[0] if w.endswith(".service")) == sorted([*LOGGERS, BRIDGE])
    reset = [i for i, c in enumerate(calls) if "reset-failed" in c]
    assert reset and reset[0] < calls.index(start[0]), "브리지는 5분에 3번까지만 시작된다"
    assert BRIDGE in calls[reset[0]]
    assert not (board.t / "run/netdev_units_mlan0").exists()


def test_units_without_a_record_does_nothing(board):
    board.booted()
    assert board.run("units", "mlan0").returncode == 0
    assert board.lines("calls") == []


def test_units_stay_stopped_after_wifi_init_was_stopped(board):
    """장치가 돌아오기 전에 wifi_init 을 멈추면 딸린 유닛도 멈춘 것이 맞다. 다음 복구로도 넘기지 않는다."""
    board.booted()
    (board.t / "run/netdev_units_mlan0").write_text(f"{LOGGERS[0]}\n{BRIDGE}\n")
    board.states(**{"wifi_init.service": "inactive"})
    assert board.run("units", "mlan0").returncode == 0
    assert board.lines("calls") == []
    assert not (board.t / "run/netdev_units_mlan0").exists()


def test_a_unit_that_cannot_start_is_logged_and_forgotten(board):
    board.booted()
    (board.t / "run/netdev_units_mlan0").write_text(f"{LOGGERS[0]}\n{BRIDGE}\n")
    (board.t / "broken" / BRIDGE).touch()
    assert board.run("units", "mlan0").returncode != 0
    errors = [l for l in board.lines("log") if "local0.err" in l]
    assert any(BRIDGE in l for l in errors) and not any(LOGGERS[0] in l for l in errors), errors
    assert not (board.t / "run/netdev_units_mlan0").exists()


def test_record_survives_when_the_device_vanishes_again(board):
    board.booted()
    (board.t / "run/netdev_units_mlan0").write_text(f"{LOGGERS[0]}\n")
    (board.t / "on_start").write_text('echo 9 > "$T/net/mlan0/ifindex"\n')
    board.run("units", "mlan0")
    assert board.record == [LOGGERS[0]]


def test_record_survives_when_the_device_is_already_gone(board):
    board.booted()
    (board.t / "run/netdev_units_mlan0").write_text(f"{LOGGERS[0]}\n")
    (board.t / "net/mlan0/ifindex").unlink()
    board.run("units", "mlan0")
    assert board.lines("calls") == [] and board.record == [LOGGERS[0]]


# ── 훅과 유닛 배선 ────────────────────────────────────────────────────────

@pytest.mark.parametrize("state,wpa_job", [("active", True), ("inactive", False)])
def test_hook_starts_the_units_after_the_supplicant(board, state, wpa_job):
    board.states(**{"wpa_supplicant@mlan0.service": state})
    (board.t / "run/netdev_units_mlan0").write_text(f"{LOGGERS[0]}\n")
    assert board.run("mlan0", script="wlan_wpa_reattach.sh").returncode == 0
    want = ["systemctl reset-failed wpa_supplicant@mlan0.service",
            "systemctl --no-block restart wpa_supplicant@mlan0.service"] if wpa_job else []
    assert board.lines("calls") == [*want, "systemctl --no-block restart wlan_netdev_restore@mlan0.service"]


def test_hook_leaves_units_alone_without_a_record(board):
    board.states(**{"wpa_supplicant@mlan0.service": "active"})
    board.run("mlan0", script="wlan_wpa_reattach.sh")
    assert board.lines("calls") == ["systemctl reset-failed wpa_supplicant@mlan0.service",
                                    "systemctl --no-block restart wpa_supplicant@mlan0.service"]


@pytest.mark.parametrize("bad", ["eth0", "", "mlan0; rm -rf /", "../mlan0"])
def test_only_wireless_interfaces_are_accepted(board, bad):
    for sub in ("record", "settings", "units"):
        assert board.run(sub, bad).returncode == 64
    assert board.lines("calls") == [] and board.lines("queries") == []


def _directives(path):
    return [l.strip() for l in path.read_text(encoding="utf-8").splitlines()
            if l.strip() and not l.lstrip().startswith("#")]


def test_supplicant_applies_settings_first_and_survives_their_failure():
    lines = _directives(WPA_UNIT)
    assert "ExecStartPre=-/usr/local/scripts/wlan_netdev_restore.sh settings %i" in lines


def test_restore_unit_follows_the_supplicant():
    lines = _directives(UNIT)
    device = "sys-subsystem-net-devices-%i.device"
    after = next(l for l in lines if l.startswith("After=")).split("=", 1)[1].split()
    assert {device, "wifi_init.service", "wpa_supplicant@%i.service"} <= set(after)
    assert f"BindsTo={device}" in lines
    assert "PartOf=wifi_init.service" in lines, "wifi_init 을 멈추면 대기 중인 재시작도 멈춰야 한다"
    assert "Type=oneshot" in lines and "StartLimitIntervalSec=0" in lines
    assert "ExecStart=/usr/local/scripts/wlan_netdev_restore.sh units %i" in lines
    # 자동으로 켤 유닛이 아니다. 훅이 기록이 있을 때만 시작한다.
    assert not any(l.startswith("WantedBy=") for l in lines)


def test_overheat_shutdown_cancels_the_restart_first():
    """과열 차단은 멈춘 유닛이 식기 전에 되살아나지 않게 한다. 대기 중인 재시작도 먼저 취소한다."""
    text = (SCRIPTS / "wifi_logger_temp.sh").read_text(encoding="utf-8")
    units = re.search(r'^WIFI_STOP_UNITS=\$\{WIFI_STOP_UNITS:-"([^"]*)"\}$', text, re.M).group(1).split()
    assert units[:2] == ["wlan_netdev_restore@mlan0", "wlan_netdev_restore@mlan1"]


def test_overheat_shutdown_drops_the_record_before_stopping_units(board):
    """장치가 사라진 사이에 차단이 걸리면 멈출 재시작이 아직 없다. 기록이 남으면 장치가 돌아올 때 켜진다."""
    board.booted("mlan0", "mlan1")
    for iface in ("mlan0", "mlan1"):
        (board.t / f"run/netdev_units_{iface}").write_text(f"wifi_logger@{iface}.service\n")
    (board.t / "on_stop").write_text('ls "$T/run" | grep netdev_ >> "$T/left"\n')
    text = (SCRIPTS / "wifi_logger_temp.sh").read_text(encoding="utf-8")
    code = re.search(r"^WIFI_STOP_UNITS=.*?^\}$", text, re.M | re.S).group(0)
    subprocess.run(["bash", "-c", f"{code}\nstop_wifi_and_bridge"], check=True, timeout=30, env=board.env())
    assert "systemctl stop wpa_supplicant@mlan0" in board.lines("calls")
    assert board.lines("left") == [], "유닛을 멈추기 전에 지워야 한다"


def test_removal_is_recorded_by_udev():
    rules = [l for l in _directives(RULES) if 'ACTION=="remove"' in l]
    assert rules == ['ACTION=="remove", SUBSYSTEM=="net", KERNEL=="mlan[0-9]*", '
                     'RUN+="/usr/local/scripts/wlan_netdev_restore.sh record %k"']


def test_boot_setup_clears_state_first_and_marks_ready_before_connecting():
    text = WIFI_INIT.read_text(encoding="utf-8")
    assert '\n. "$SCRIPT_DIR/wifi_radio_setup_lib.sh"\n' in text
    code = "\n".join("" if l.lstrip().startswith("#") else l for l in text.splitlines())
    forget = code.index("wlan_netdev_forget")
    assert forget < code.index('BOARD_CONFIG_SH="'), "여기서부터는 도중에 끝날 수 있다"
    assert forget < code.index("rmmod")
    last_setting = max(m.start() for m in re.finditer(r"^\s*apply_iface_\w+ ", code, re.M))
    connect = code.index('systemctl start --no-block "wpa_supplicant@')
    marks = [m.start() for m in re.finditer(r"wlan_netdev_mark_ready", code)]
    assert marks and all(last_setting < m < connect for m in marks)


def _boot_code(first, last):
    """wifi_init.sh 에서 first 로 시작하는 줄부터 last 로 시작하는 줄 앞까지."""
    lines = WIFI_INIT.read_text(encoding="utf-8").splitlines()
    begin = [i for i, l in enumerate(lines) if l.strip().startswith(first)]
    end = [i for i, l in enumerate(lines) if l.strip().startswith(last)]
    assert len(begin) == 1 and end and end[-1] > begin[0], (first, begin, last, end)
    return "\n".join(lines[begin[0]:next(i for i in end if i > begin[0])])


def _boot(board, during, *, peer_route=False):
    """wifi_init.sh 의 표식 관련 부분을 순서대로 실행한다. during 은 네트워크 설정을 넣은 뒤, 표식 전에 일어난 일."""
    for name, body in {
        "ip": "#!/bin/bash\nexit 0\n",
        "sysctl": '#!/bin/bash\nIFS=. read -r _ _ _ iface key <<< "${2%%=*}"\n'
                  '[ -e "$T/ipv4/$iface/$key" ] && echo "${2#*=}" > "$T/ipv4/$iface/$key"\nexit 0\n',
    }.items():
        (board.t / "bin" / name).write_text(body)
        (board.t / "bin" / name).chmod(0o755)
    (board.t / "net/eth0").mkdir()
    network = _boot_code("_safe_sysctl() {", "# === eth0 대표주소")
    network = network.replace("/sys/class/net", f"{board.t}/net").replace("/etc/systemd/network", str(board.t))
    board.lib("\n".join([
        "MLAN0_ENABLED=true MLAN1_ENABLED=true", _boot_code("MLAN0_SETUP_IFINDEX=", "apply_iface_"),
        f"_peer_route_enabled={str(peer_route).lower()}", network, during,
        _boot_code('if [ "$MLAN0_ENABLED" = "true" ]; then wlan_netdev_mark_ready', "# supplicant 데몬 게이트")]))


def test_boot_marks_the_device_that_received_the_settings(board):
    """설정을 넣는 도중에 장치가 바뀌면 새 장치는 설정을 받지 못했다. 처음 본 ifindex 로 표식을 남겨야 다시 넣는다."""
    code = [l.strip() for l in WIFI_INIT.read_text(encoding="utf-8").splitlines() if not l.lstrip().startswith("#")]
    seen = [i for i, l in enumerate(code) if "=$(wlan_netdev_ifindex mlan" in l]
    assert len(seen) == 2 and max(seen) < next(i for i, l in enumerate(code) if l.startswith("apply_iface_"))
    _boot(board, f"echo 9 > {board.t}/net/mlan0/ifindex")
    assert board.lines("run/netdev_ready_mlan0") == ["3 0"]
    assert board.run("settings", "mlan0").returncode == 0
    assert board.lines("calls"), "바뀐 장치에 설정을 넣지 않았다"


def test_a_device_that_appears_after_the_boot_settings_receives_them(board):
    """부팅이 설정을 넣을 때 장치가 없었으면 그 설정은 모두 실패했다. 늦게 나타난 장치가 연결하기 전에 넣어야 한다(#661)."""
    (board.t / "net/mlan0/ifindex").unlink()
    _boot(board, "")
    assert board.run("settings", "mlan0").returncode == 0
    assert board.lines("calls") == [], "장치가 없는데 설정을 넣었다"
    board.ifindex("mlan0", 3)
    assert board.run("settings", "mlan0").returncode == 0
    sent = "\n".join(board.lines("calls"))
    assert "txpwrlimit_2g_cfg_set" in sent and "mlanutl mlan0 antcfgnss 0x1111" in sent, sent
    log = "\n".join(board.lines("log"))
    assert "appeared after boot setup" in log and "recreated" not in log, "펌웨어 복구로 읽힌다"
    (board.t / "calls").unlink()
    assert board.run("settings", "mlan0").returncode == 0
    assert board.lines("calls") == [], "같은 장치에 다시 넣었다"


@pytest.mark.parametrize("late", [True, False])
def test_every_recovery_is_logged_with_the_device_it_replaced(board, late):
    """늦게 부팅한 장치의 펌웨어 복구가 '부팅 뒤 나타남'으로 읽히면 복구가 있었는지 로그로 알 수 없다(#661)."""
    if late:
        (board.t / "net/mlan0/ifindex").unlink()
    else:
        board.ifindex("mlan0", 2)
    _boot(board, "")
    for index in (3, 8):
        board.ifindex("mlan0", index)
        assert board.run("settings", "mlan0").returncode == 0
    log = board.lines("log")
    assert sum("device recreated (ifindex 3 -> 8)" in line for line in log) == 1, log
    assert sum("appeared after boot setup" in line for line in log) == late, log


@pytest.mark.parametrize("peer_route,fallback,address,want", [
    (True, False, "192.0.2.10/24", ("1", "1")),
    (False, True, "192.0.2.10/24", ("1", "0")),
    (True, True, "192.0.2.10/24", ("1", "1")),
    (False, False, "192.0.2.10/24", ("0", "0")),
    (False, True, "not-an-address", ("0", "0")),  # 주소가 없으면 부팅도 넣지 않는다
])
def test_linkdown_policy_survives_a_device_change_during_boot(board, peer_route, fallback, address, want):
    """새 장치의 커널 값은 0 이다. 표식에는 지금 장치의 값이 아니라 부팅이 넣은 값을 남겨야 한다."""
    board.conf["wbridge"]["eth_fallback"]["enabled"] = fallback
    board.save()
    (board.t / "20-mlan0.network").write_text(f"[Network]\nAddress={address}\n")
    nodes = {i: board.t / "ipv4" / i / "ignore_routes_with_linkdown" for i in ("mlan0", "mlan1")}
    _boot(board, "\n".join([f'echo "$(cat {n})" >> {board.t}/applied' for n in nodes.values()] +
                           [f"echo 0 > {n}; echo 9 > {board.t}/net/{i}/ifindex" for i, n in nodes.items()]),
          peer_route=peer_route)
    assert tuple(board.lines("applied")) == want, "부팅이 넣는 값부터 다르다"
    for iface in nodes:
        assert board.run("settings", iface).returncode == 0
    assert (board.linkdown("mlan0"), board.linkdown("mlan1")) == want
