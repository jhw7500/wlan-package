"""Execute the init MAC/driver phase with real JSON and .link writes.

Only kernel, udev, logging and board-module verification cross fake OS
boundaries. The fake driver uses cached .link settings until udev is reloaded,
matching the stale-setting hypothesis; a separate override models apply failure.
"""

import json
import os
from pathlib import Path
import shlex
import subprocess
import sys

import pytest


SCRIPTS = Path(__file__).resolve().parents[1]
WLAN = SCRIPTS.parents[2]
INIT_UNIT = WLAN / "etc/systemd/system/wifi_init.service"
EMERGENCY_UNIT = WLAN / "etc/systemd/system/wlan_emergency_reboot.service"
WPA_UNIT = WLAN / "opt/wlan/config/wpa_supplicant/wpa_supplicant@.service"
PEER = "00:e0:4c:68:2b:1f"


def run_mac_phase(tmp_path, *, mode="static", override=None, reload_rc=0,
                  wait_rc=0, secondary_enabled=False, secondary_mac="",
                  mfg=False, blocked_write=False, help_rc=0, ip_discovery=None, absent="", on_wait=""):
    network = tmp_path / "network"
    sysfs = tmp_path / "net"
    bin_dir = tmp_path / "bin"
    peer_dir = tmp_path / "peer"
    for directory in (network, sysfs, bin_dir, peer_dir):
        directory.mkdir()
    # A previous wifi_init run in the same boot left these behind (tmpfs survives a rerun).
    (peer_dir / "eth0_client_ip").write_text("192.168.0.20\n")
    (peer_dir / "eth0_client_mac").write_text("02:11:22:33:44:55\n")
    calls = tmp_path / "calls"
    calls.write_text("")
    config = tmp_path / "config.json"
    config.write_text(json.dumps({"mac": {
        "mlan0": {"base": "", "target": PEER},
        "mlan1": {"base": secondary_mac}, "eth0": {"base": ""},
    }}))
    (network / "20-mlan0.link").write_text(
        "[Match]\nOriginalName=mlan0\n[Link]\nMACAddress=00:50:43:02:fe:01\n")
    if blocked_write:
        (network / "10-operator.link").write_text(
            f"[Match]\nOriginalName=other0\n[Link]\nMACAddress={PEER}\n")
    udev = bin_dir / "udevadm"
    udev.write_text("""#!/bin/bash
printf 'udev %s\\n' "$*" >> "$CALLS"
if [ "$*" = 'wait --help' ]; then exit "$HELP_RC"; fi
case "$1" in
    control)
        [ "$*" = 'control --timeout=5 --reload' ] || exit 90
        [ "$RELOAD_RC" = 0 ] || exit "$RELOAD_RC"
        touch "$SYSFS/reloaded" ;;
    wait)
        [ "$2" = '--timeout=5' ] || exit 91
        [ -d "$3" ] || exit 1
        eval "$ON_WAIT"
        exit "$WAIT_RC" ;;
    *) exit 93 ;;
esac
""")
    insmod = bin_dir / "insmod"
    insmod.write_text("""#!/bin/bash
printf 'insmod %s\\n' "$*" >> "$CALLS"
case "$1" in
    *moal*)
        for iface in mlan0 mlan1; do
            case " $ABSENT " in *" $iface "*) continue ;; esac
            mkdir "$SYSFS/$iface"
            value=00:50:43:02:fe:01
            [ "$iface" != mlan1 ] || value=00:50:43:02:fe:02
            if [ -e "$SYSFS/reloaded" ]; then
                case "$iface" in
                    mlan0) link=20-mlan0.link ;;
                    mlan1) link=21-mlan1.link ;;
                esac
                configured=$(awk -F= '$1 == "MACAddress" {print $2}' "$SYSTEMD_NETWORK_DIR/$link" 2>/dev/null)
                [ -z "$configured" ] || value="$configured"
            fi
            if [ "$iface" = mlan0 ] && [ -n "$OVERRIDE" ]; then value="$OVERRIDE"; fi
            printf '%s\\n' "$value" > "$SYSFS/$iface/address"
        done ;;
esac
""")
    logger = bin_dir / "logger"
    logger.write_text('#!/bin/bash\nprintf "log %s\\n" "$*" >> "$CALLS"\n')
    board = bin_dir / "board"
    board.write_text('#!/bin/bash\nexit 0\n')
    ip = bin_dir / "ip"
    ip.write_text('#!/bin/bash\nprintf "ip %s\\n" "$*" >> "$CALLS"\n')
    # Wired-peer discovery boundary: record the call and which peer files exist at that moment.
    python = bin_dir / "python3"
    python.write_text(f"""#!/bin/bash
case "$1" in
    */wired_mac_ip_get.py)
        state() {{ if [ -e "$PEER_DIR/$1" ]; then echo present; else echo absent; fi; }}
        printf 'discover client_ip=%s client_mac=%s\\n' "$(state eth0_client_ip)" \\
            "$(state eth0_client_mac)" >> "$CALLS"
        exit 0 ;;
esac
exec {shlex.quote(sys.executable)} "$@"
""")
    for executable in bin_dir.iterdir():
        executable.chmod(0o755)
    block = tmp_path / "wifi/mac-contract-blocked"
    block.parent.mkdir()
    block.touch()
    source = (SCRIPTS / "wifi_init.sh").read_text()
    functions = source[source.index("try_insmod() {"):
                       source.index("# BRIDGE: MAC_MODE")]
    phase = source[source.index("# BRIDGE: MAC_MODE"):
                   source.index("MLAN0_SETUP_IFINDEX=")]
    # Redirect OS paths, leaving the real decisions and update helper intact.
    prepare = source[source.index("# MAC 초기화 중이거나 실패한 동안"):
                     source.index("# 이미 로드된 모듈이 있으면")]
    body = (prepare + functions + phase).replace(
        "/usr/local/scripts/update_mac.sh", str(SCRIPTS / "update_mac.sh")
    ).replace("/sys/class/net", str(sysfs)).replace("/run/wifi", str(tmp_path / "wifi")
    ).replace("/tmp/eth0_client_", str(peer_dir / "eth0_client_"))
    library = tmp_path / "mac_link_lib.sh"
    library.write_text((SCRIPTS / library.name).read_text().replace("/sys/class/net", str(sysfs)))
    harness = f"""set -euo pipefail
. {shlex.quote(str(library))}
. {shlex.quote(str(SCRIPTS / 'wifi_fw_config_lib.sh'))}
WIFI_CHIP_FW_FILE={shlex.quote(str(tmp_path / 'chip_fw'))}
MOD_PARA=cts/wifi_mod_para.conf
dmesg() {{ :; }}
tag=wifi_init-test
BRIDGE_IFACE=mlan0
BRIDGE_NONE=false
MAC_MODE={shlex.quote(mode)}
MAC_CLONE_REQUIRE_PEER=true
{"" if ip_discovery is None else "WBRIDGE_IP_DISCOVERY=" + shlex.quote(ip_discovery)}
IFACE_ENABLED_DEFAULT=false
MLAN0_ENABLED=true
MLAN1_ENABLED={str(secondary_enabled).lower()}
MFG_MODE={int(mfg)}
MFG_LOADED_FLAG={shlex.quote(str(tmp_path / 'mfg'))}
ANT_TYPE=''
MLAN_KO=mlan_imx93.ko
MOAL_KO=moal_imx93.ko
BOARD_TYPE=imx93
ACTUAL_SOC_ID=iMX93
BOARD_CONFIG_SH={shlex.quote(str(board))}
moal_args=''
wifi_init_iface_is_enabled() {{ [ "$1" = mlan0 ]; }}
{body}
printf 'association-ready\\n' >> "$CALLS"
"""
    env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}",
           "WIFI_INIT_CONF_JSON": str(config), "SYSTEMD_NETWORK_DIR": str(network),
           "SYSFS": str(sysfs), "CALLS": str(calls), "OVERRIDE": override or "",
           "PEER_DIR": str(peer_dir),
           "ABSENT": absent, "ON_WAIT": on_wait,
           "RELOAD_RC": str(reload_rc), "WAIT_RC": str(wait_rc), "HELP_RC": str(help_rc)}
    result = subprocess.run(["bash", "-c", harness], env=env, text=True,
                            capture_output=True, timeout=10)
    return result, calls.read_text(), sysfs


def test_static_mac_is_live_before_association_without_operator_reload(tmp_path):
    result, calls, sysfs = run_mac_phase(tmp_path)
    assert result.returncode == 0, result.stderr
    assert (sysfs / "mlan0/address").read_text().strip() == PEER
    assert calls.index("udev control") < calls.index("insmod")
    assert calls.index("udev wait --timeout=5") < calls.index("association-ready")
    assert not (tmp_path / "wifi/mac-contract-blocked").exists()


@pytest.mark.parametrize("fault", ["reload", "mismatch", "write", "duplicate"])
def test_mac_failure_blocks_association_with_non_reboot_status(tmp_path, fault):
    kwargs = {"reload": {"reload_rc": 1},
              "mismatch": {"override": "00:50:43:02:fe:01"},
              "write": {"blocked_write": True},
              "duplicate": {"secondary_mac": PEER, "secondary_enabled": True}}[fault]
    result, calls, _ = run_mac_phase(tmp_path, **kwargs)
    assert result.returncode == 78, (result.stderr, calls)
    assert "association-ready" not in calls
    assert (tmp_path / "wifi/mac-contract-blocked").exists()
    if fault in {"reload", "write", "duplicate"}:
        assert "insmod" not in calls
    else:
        assert "ip link set mlan0 down" in calls


@pytest.mark.parametrize("fault", [
    {"absent": "mlan0 mlan1"},                         # the driver is still bringing the card up, or it never came
    {"wait_rc": 1},                                    # it appeared as the wait ended, udev is not done with it
    {"on_wait": 'rm "$3/address"; rmdir "$3"'},        # it vanished between the wait and the read
])
def test_a_device_that_cannot_be_checked_does_not_stop_every_recovery(tmp_path, fault):
    """78 stops systemd's retry, the emergency reboot, wifi_checker and wlan_fw_watch. It means a wrong MAC (#661).
    The start condition of the supplicant checks the device again, so an unchecked one never connects."""
    result, calls, _ = run_mac_phase(tmp_path, **fault)
    assert result.returncode == 0, (result.stderr, calls)
    assert "association-ready" in calls
    assert not (tmp_path / "wifi/mac-contract-blocked").exists(), "wifi_checker keeps idle while this is there"
    assert any("local0.warn" in line and "[mlan0]" in line and PEER in line for line in calls.splitlines()), calls
    assert "ip link set mlan0 down" not in calls


def test_a_missing_second_device_does_not_stop_the_first(tmp_path):
    result, calls, sysfs = run_mac_phase(tmp_path, absent="mlan1", secondary_enabled=True,
                                         secondary_mac="02:aa:bb:cc:dd:02")
    assert result.returncode == 0, (result.stderr, calls)
    assert (sysfs / "mlan0/address").read_text().strip() == PEER
    assert not (tmp_path / "wifi/mac-contract-blocked").exists()


def test_disabled_secondary_mac_is_not_required_on_live_device(tmp_path):
    result, calls, _ = run_mac_phase(tmp_path, secondary_mac="02:aa:bb:cc:dd:02")
    assert result.returncode == 0, result.stderr
    assert "udev wait --timeout=5" in calls
    assert not any("udev wait --timeout=5" in line and "mlan1" in line for line in calls.splitlines())


def test_mfg_skips_udev_mac_gate(tmp_path):
    result, calls, _ = run_mac_phase(tmp_path, mfg=True, reload_rc=1, wait_rc=1)
    assert result.returncode == 0, result.stderr
    assert "udev " not in calls


def test_empty_mac_plan_needs_no_live_address_override(tmp_path):
    result, calls, _ = run_mac_phase(tmp_path, mode="default")
    assert result.returncode == 0, result.stderr
    assert "udev wait --timeout=5" not in calls


@pytest.mark.parametrize("mode", ["static", "default"])
def test_ip_discovery_runs_wired_peer_discovery_without_dynamic_mac(tmp_path, mode):
    """#597: peer-route needs the peer IP at boot even when the bridge MAC is not cloned."""
    result, calls, sysfs = run_mac_phase(tmp_path, mode=mode, ip_discovery="true")
    assert result.returncode == 0, result.stderr
    # Stale files from an earlier run are cleared first, so a failed discovery cannot
    # make wifi_peer_net_reapply.sh pin the old peer's route and permanent neigh again.
    assert "discover client_ip=absent client_mac=absent" in calls, calls
    if mode == "static":
        assert (sysfs / "mlan0/address").read_text().strip() == PEER


@pytest.mark.parametrize("ip_discovery", [None, "false"])
def test_static_without_ip_discovery_skips_wired_peer_discovery(tmp_path, ip_discovery):
    result, calls, _ = run_mac_phase(tmp_path, ip_discovery=ip_discovery)
    assert result.returncode == 0, result.stderr
    assert "discover " not in calls
    assert (tmp_path / "peer/eth0_client_ip").read_text() == "192.168.0.20\n"


def test_dynamic_discovery_keeps_existing_peer_file_handling(tmp_path):
    result, calls, _ = run_mac_phase(tmp_path, mode="dynamic", ip_discovery="false")
    assert result.returncode == 0, result.stderr
    assert "discover client_ip=present client_mac=absent" in calls, calls


def run_ip_discovery_read(tmp_path, conf_text):
    """Run wifi_init.sh's own wbridge.ip_discovery read against one config file."""
    source = (SCRIPTS / "wifi_init.sh").read_text()
    read = source[source.index("    _disc=$(jq"):source.index("    unset _disc\n")]
    conf = tmp_path / "conf.json"
    conf.write_text(conf_text)
    script = f"""set -euo pipefail
{read}
printf '%s\\n' "$WBRIDGE_IP_DISCOVERY"
"""
    cp = subprocess.run(["bash", "-c", script], env={**os.environ, "WIFI_INIT_CONF_JSON": str(conf)},
                        text=True, capture_output=True, timeout=5)
    assert cp.returncode == 0, cp.stderr
    return cp.stdout.strip()


@pytest.mark.parametrize("value", [True, False, None, "true", "True", "1", 1, "on", "yes",
                                   "false", "0", 0, "off", "", " true ", "t rue"])
def test_ip_discovery_read_matches_discovery_script(tmp_path, value):
    # Oracle: the rule wired_mac_ip_get.py applies to the same key.
    expected = str(value).strip().lower() in ("1", "true", "yes", "on")
    conf = json.dumps({"wbridge": {"ip_discovery": value}})
    assert run_ip_discovery_read(tmp_path, conf) == ("true" if expected else "false")


@pytest.mark.parametrize("conf_text", ['{"wbridge": {}}', "{}", "not json"])
def test_ip_discovery_read_defaults_to_false(tmp_path, conf_text):
    assert run_ip_discovery_read(tmp_path, conf_text) == "false"


DRIVER_MAC = "00:50:43:02:fe:01"


def run_unit_condition(tmp_path, unit, status, *, blocked=False, actual=PEER, wait_rc=0, systemctl_rc=0, readable_link=True,
                       link_mac=PEER, set_mac="accepted"):
    # Execute the actual shell condition with a harmless systemctl boundary.
    condition = next((line.split("=", 1)[1] for line in unit.read_text().splitlines()
                      if line.startswith("ExecCondition=")), None)
    if condition is None:
        return 0  # With no condition the unit proceeds to ExecStart.
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    systemctl = bin_dir / "systemctl"
    systemctl.write_text(f"#!/bin/sh\nprintf '%s\\n' {status}\nexit {systemctl_rc}\n")
    systemctl.chmod(0o755)
    sysfs = tmp_path / "net/mlan0"
    sysfs.mkdir(parents=True)
    if actual is not None:
        (sysfs / "address").write_text(actual + "\n")
    network = tmp_path / "network"
    network.mkdir()
    (network / "20-mlan0.link").write_text(
        "[Match]\nOriginalName=mlan0\n[Link]\n" + (f"MACAddress={link_mac}\n" if link_mac else ""))
    if not readable_link:
        (network / "20-mlan0.link").unlink()
        (network / "20-mlan0.link").mkdir()
    marker = tmp_path / "mac-contract-blocked"
    if blocked:
        marker.touch()
    condition = condition.replace("/run/wifi/mac-contract-blocked", str(marker))
    if "/usr/local/scripts/wlan_mac_ready.sh" in condition:
        helper = tmp_path / "wlan_mac_ready.sh"
        helper.write_text((SCRIPTS / helper.name).read_text().replace(
            "/run/wifi/mac-contract-blocked", str(marker)))
        helper.chmod(0o755)
        (tmp_path / "mac_link_lib.sh").write_text(
            (SCRIPTS / "mac_link_lib.sh").read_text().replace(
                "/sys/class/net", str(sysfs.parent)))
        condition = condition.replace("/usr/local/scripts/wlan_mac_ready.sh", str(helper))
    udev = bin_dir / "udevadm"
    udev.write_text(f'#!/bin/sh\nexit {wait_rc}\n')
    udev.chmod(0o755)
    # The driver refuses a new MAC while the firmware is connected. "ignored" models a request that reports success
    # and changes nothing.
    ip = bin_dir / "ip"
    ip.write_text(f"""#!/bin/sh
printf '%s\\n' "$*" >> {shlex.quote(str(tmp_path / "ip.log"))}
[ "$#" -eq 5 ] && [ "$1 $2 $3 $4" = "link set mlan0 address" ] || exit 1
case {set_mac} in
    accepted) printf '%s\\n' "$5" > {shlex.quote(str(sysfs / "address"))} ;;
    ignored) ;;
    *) exit 2 ;;
esac
""")
    ip.chmod(0o755)
    return subprocess.run(shlex.split(condition.replace("%i", "mlan0")),
                          env={**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}",
                               "SYSTEMD_NETWORK_DIR": str(network)},
                          capture_output=True, timeout=5).returncode


@pytest.mark.parametrize("status,expected", [(78, 1), (75, 1), (1, 0)])
def test_emergency_condition_excludes_permanent_mac_failure(tmp_path, status, expected):
    assert run_unit_condition(tmp_path, EMERGENCY_UNIT, status) == expected


@pytest.mark.parametrize("status,expected", [(78, 1), (75, 0), (0, 0)])
def test_independent_supplicant_start_is_blocked_after_mac_failure(tmp_path, status, expected):
    assert run_unit_condition(tmp_path, WPA_UNIT, status) == expected


def test_supplicant_condition_skips_the_unit_while_mac_setup_is_blocked(tmp_path):
    # 1 to 254: systemd skips the unit and leaves it stopped, which is what a deliberate block means.
    assert run_unit_condition(tmp_path, WPA_UNIT, 0, blocked=True) == 1


@pytest.mark.parametrize("fault", [
    {"wait_rc": 1},                      # the device vanished again while the firmware was being recovered (#656)
    {"actual": None},                    # it vanished between the wait and the read
    {"actual": DRIVER_MAC, "set_mac": "refused"},  # it came back with another MAC and refuses the configured one
    {"actual": DRIVER_MAC, "set_mac": "ignored"},  # the request succeeded but the MAC is still another one
    {"systemctl_rc": 1},                 # the state of wifi_init could not be read
    {"readable_link": False},            # the expected MAC could not be read
])
def test_a_device_that_cannot_be_verified_fails_the_unit_so_that_it_is_tried_again(tmp_path, fault):
    """255 is the only code of a condition that makes the unit fail. Restart=always and wlan_wpa_reattach.sh
    bring a failed unit back; a skipped one stays off, and nothing tells it from a unit an operator stopped."""
    assert run_unit_condition(tmp_path, WPA_UNIT, 0, **fault) == 255


def mac_requests(tmp_path):
    log = tmp_path / "ip.log"
    return log.read_text().splitlines() if log.exists() else []


def test_supplicant_condition_sets_the_configured_mac_that_udev_could_not_set(tmp_path):
    """After a firmware recovery the old supplicant can connect before udev sets the MAC. The driver then refuses it
    and udev does not try again, so every later start met the same wrong MAC until a reboot (#686)."""
    assert run_unit_condition(tmp_path, WPA_UNIT, 0, actual=DRIVER_MAC) == 0
    assert mac_requests(tmp_path) == [f"link set mlan0 address {PEER}"]
    assert (tmp_path / "net/mlan0/address").read_text().strip() == PEER


@pytest.mark.parametrize("set_mac", ["refused", "ignored"])
def test_supplicant_condition_asks_for_the_mac_once_per_start(tmp_path, set_mac):
    assert run_unit_condition(tmp_path, WPA_UNIT, 0, actual=DRIVER_MAC, set_mac=set_mac) == 255
    assert mac_requests(tmp_path) == [f"link set mlan0 address {PEER}"]


@pytest.mark.parametrize("state,expected", [
    ({}, 0),                                             # the MAC is already the configured one
    ({"actual": PEER.upper()}, 0),                       # the same MAC in another spelling
    ({"actual": DRIVER_MAC, "link_mac": None}, 0),       # no MAC is configured
    ({"actual": DRIVER_MAC, "blocked": True}, 1),        # MAC setup is blocked on purpose
    ({"actual": DRIVER_MAC, "status": 78}, 1),           # wifi_init gave up on the MAC for good
    ({"actual": DRIVER_MAC, "wait_rc": 1}, 255),         # udev has not finished with the device
    ({"actual": None}, 255),                             # the device is gone
    ({"actual": DRIVER_MAC, "link_mac": "01:00:5e:00:00:01"}, 255),  # the configured MAC cannot belong to a device
])
def test_supplicant_condition_leaves_the_mac_alone(tmp_path, state, expected):
    state = dict(state)
    assert run_unit_condition(tmp_path, WPA_UNIT, state.pop("status", 0), **state) == expected
    assert mac_requests(tmp_path) == []


def test_mac_failure_prevents_parent_auto_restart_without_becoming_success():
    service = INIT_UNIT.read_text().splitlines()
    prevent = [line.split("=", 1)[1].split() for line in service
               if line.startswith("RestartPreventExitStatus=")]
    success = [line.split("=", 1)[1].split() for line in service
               if line.startswith("SuccessExitStatus=")]
    assert any("78" in values for values in prevent)
    assert not any("78" in values for values in success)


def test_missing_udev_wait_capability_stops_before_driver_operations(tmp_path):
    result, calls, _ = run_mac_phase(tmp_path, help_rc=1)
    assert result.returncode == 78, result.stderr
    assert "insmod" not in calls
    assert "association-ready" not in calls
    assert (tmp_path / "wifi/mac-contract-blocked").exists()


def run_moal_args(tmp_path, *, enabled=True, engine="moal", bridge_iface="mlan0",
                  loop_guard="", module_declares_loop_guard=True):
    """Run the bridge-switch and moal-argument section of wifi_init.sh."""
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    calls = tmp_path / "calls"
    calls.write_text("")
    logger = bin_dir / "logger"
    logger.write_text('#!/bin/bash\nprintf "log %s\\n" "$*" >> "$CALLS"\n')
    logger.chmod(0o755)
    # A module that declares every gated parameter, so the gates add them.
    module = tmp_path / "moal_imx93.ko"
    declared = [b"bridge_keepalive_idle_ms", b"wq_sched_policy"]
    if module_declares_loop_guard:
        declared.append(b"bridge_loop_guard")
    module.write_bytes(b"\0".join(b"parmtype=%s:int" % name for name in declared))
    source = (SCRIPTS / "wifi_init.sh").read_text()
    section = source[source.index('BRIDGE_IFACE="${BRIDGE_IFACE:-mlan0}"'):
                     source.index("# MFG 프로파일 멱등 가드")]
    section = section.replace("/opt/wlan/driver/$MOAL_KO", str(module))
    harness = f"""set -euo pipefail
tag=wifi_init-test
WBRIDGE_ENABLED={'true' if enabled else 'false'}
BRIDGE_IFACE={shlex.quote(bridge_iface)}
WBRIDGE_ENGINE={shlex.quote(engine)}
MAC_MODE=default
MAC_CLONE_REQUIRE_PEER=true
BOARD_TYPE=imx93 MLAN_KO=mlan_imx93.ko MOAL_KO=moal_imx93.ko
MLAN0_ENABLED=true MLAN0_FREQ=auto MLAN1_ENABLED=false MLAN1_FREQ=auto
MFG_MODE=0
moal_args='mod_para=cts/wifi_mod_para.conf'
bridge_debug=0 bridge_wlan_idx=0 bridge_keepalive_ms=1 bridge_keepalive_idle_ms=20
bridge_peer='' bridge_consume_link_local='' bridge_local_hairpin='' bridge_roam_announce=''
bridge_loop_guard={shlex.quote(loop_guard)}
bridge_deliver_rt_prio=45
{section}
printf 'moal_args=%s\\n' "$moal_args"
"""
    env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}", "CALLS": str(calls)}
    result = subprocess.run(["bash", "-c", harness], env=env, text=True,
                            capture_output=True, timeout=10)
    assert result.returncode == 0, result.stderr
    args = next(line for line in result.stdout.splitlines() if line.startswith("moal_args="))
    return args.split("=", 1)[1].split(), calls.read_text()


def test_enabled_moal_bridge_passes_its_driver_arguments(tmp_path):
    args, _ = run_moal_args(tmp_path)
    assert "bridge_mode=1" in args
    assert "bridge_keepalive_idle_ms=20" in args
    assert "wq_sched_policy=1" in args


@pytest.mark.parametrize("setting", [{"enabled": False}, {"bridge_iface": "none"}])
def test_disabled_bridge_passes_no_moal_bridge_arguments(tmp_path, setting):
    # Stopping only the services leaves the moal driver bridging (#402).
    args, calls = run_moal_args(tmp_path, **setting)
    assert args == ["mod_para=cts/wifi_mod_para.conf"]
    assert "bridge disabled: skip moal bridge params" in calls


def test_userspace_engine_never_passes_moal_bridge_arguments(tmp_path):
    args, _ = run_moal_args(tmp_path, engine="pcap")
    assert args == ["mod_para=cts/wifi_mod_para.conf"]


# wbridge.moal.loop_guard (#448): "0" persists the loop guard off across reboots,
# but only when the module declares the parameter (old .ko would fail insmod).
def test_loop_guard_zero_reaches_a_module_that_declares_the_param(tmp_path):
    args, calls = run_moal_args(tmp_path, loop_guard="0")
    assert "bridge_loop_guard=0" in args
    assert "lacks bridge_loop_guard" not in calls


def test_loop_guard_is_skipped_with_a_warning_when_the_module_lacks_the_param(tmp_path):
    args, calls = run_moal_args(tmp_path, loop_guard="0", module_declares_loop_guard=False)
    assert not any(a.startswith("bridge_loop_guard=") for a in args)
    assert "lacks bridge_loop_guard param; skip (driver default)" in calls


def test_loop_guard_empty_passes_no_argument(tmp_path):
    args, _ = run_moal_args(tmp_path, loop_guard="")
    assert not any(a.startswith("bridge_loop_guard=") for a in args)


def read_mac_clone_require_peer(tmp_path, wbridge):
    """Run the config-reading block of wifi_init.sh with real jq and return
    the MAC_CLONE_REQUIRE_PEER value it settles on."""
    conf = tmp_path / "wifi_init_conf.json"
    conf.write_text(json.dumps({"global": {}, "wbridge": wbridge}))
    source = (SCRIPTS / "wifi_init.sh").read_text()
    section = source[source.index('#logger -p local0.info "[$tag:$LINENO] wifi initializing"'):
                     source.index("# 커널 모듈 (보드별 드라이버 선택)")]
    harness = f"""set -euo pipefail
tag=wifi_init-test
WIFI_INIT_CONF_JSON={shlex.quote(str(conf))}
{section}
printf 'MAC_CLONE_REQUIRE_PEER=%s\\n' "${{MAC_CLONE_REQUIRE_PEER-unset}}"
"""
    result = subprocess.run(["bash", "-c", harness], text=True,
                            capture_output=True, timeout=10)
    assert result.returncode == 0, result.stderr
    line = next(l for l in result.stdout.splitlines()
                if l.startswith("MAC_CLONE_REQUIRE_PEER="))
    return line.split("=", 1)[1]


# wbridge.mac_clone_require_peer (#452): jq's `//` also replaces false, so
# `.k // true` turned an operator's false into true.
def test_mac_clone_require_peer_false_in_json_is_honoured(tmp_path):
    assert read_mac_clone_require_peer(tmp_path, {"mac_clone_require_peer": False}) == "false"


@pytest.mark.parametrize("wbridge", [{"mac_clone_require_peer": True},
                                     {"mac_clone_require_peer": None}, {}])
def test_mac_clone_require_peer_defaults_to_true(tmp_path, wbridge):
    assert read_mac_clone_require_peer(tmp_path, wbridge) == "true"
