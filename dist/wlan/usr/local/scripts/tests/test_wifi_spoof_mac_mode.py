"""`wifi <iface> spoof static|dynamic` 이 부팅 때 MAC 결정 방식까지 바꾼다(#597).

wifi_init.sh 는 wbridge.mac_mode 로 MAC 결정 방식을 정하고(93행) mac_mode=static 일 때만 브리지
iface 의 target 을 쓴다(resolve_mac). 예전 spoof 는 target 만 고쳐 "set to static/dynamic" 출력과
달리 방식이 그대로였다. wifi.sh 를 실제로 실행해 기록된 JSON 과 출력을 보고, 같은 JSON 을
wifi_init.sh 원문에서 잘라 낸 설정 읽기·정규화·브리지 활성 게이트(1154행)·resolve_mac 에 먹여
부팅 때 고를 MAC 과 출처까지 본다(소비자 대조). wifi.sh 하네스는 test_wifi_conf_json_guard.py 와
같다(logger·sync·systemctl 스텁, 잠금은 WIFI_RUN_DIR). 유선 peer MAC 파일은
WIFI_ETH_CLIENT_MAC_FILE 로 옮긴다.
"""
import copy
import json
import os
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WIFI = SCRIPTS / "wifi.sh"
INIT = SCRIPTS / "wifi_init.sh"
LINK_LIB = SCRIPTS / "mac_link_lib.sh"
CONFIG_LIB = SCRIPTS / "wifi_init_config_lib.sh"

PEER = "00:e0:4c:68:2b:1f"        # spoof 를 실행할 때 찾아 둔 유선 peer
OTHER_PEER = "00:e0:4c:00:00:02"  # 다음 부팅에서 찾은 다른 유선 peer
TARGET = "02:00:00:00:00:22"

# 부팅 때 브리지 MAC override 를 받으려면 wbridge.enabled 와 브리지 iface 의 enabled 가 모두 참이어야
# 한다(wifi_init.sh 92·251·1154행). 설정을 읽을 수 있는데 키가 없으면 둘 다 거짓으로 본다.
BASE = {
    "mac": {
        "mlan0": {"base": "02:00:00:00:00:01", "target": ""},
        "mlan1": {"base": "02:00:00:00:00:02", "target": ""},
    },
    "mlan0": {"enabled": True},
    "mlan1": {"enabled": True},
    "wbridge": {"enabled": True, "bridge_iface": "mlan0", "mac_mode": "dynamic"},
}

# 부팅 때 브리지 MAC override 를 막는 설정들(wifi_init.sh 92·251·264·1154행).
INACTIVE = ["wbridge-disabled", "wbridge-enabled-missing", "iface-disabled", "iface-key-missing"]


def _deactivate(doc, patch):
    if patch == "wbridge-disabled":
        doc["wbridge"]["enabled"] = False
    elif patch == "wbridge-enabled-missing":
        del doc["wbridge"]["enabled"]
    elif patch == "iface-disabled":
        doc["mlan0"]["enabled"] = False
    else:
        del doc["mlan0"]["enabled"]


BAD = {
    "empty": "",
    "whitespace": "  \n",
    "broken": '{"mac": ',
    "two-docs": '{"mac": {}}\n{"mac": {}}\n',
}


def _exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


class Wifi:
    def __init__(self, tmp_path, doc=None, client_mac: "str | None" = PEER):
        self.dir = tmp_path / "etc"
        self.dir.mkdir()
        self.conf = self.dir / "wifi_init_conf.json"
        self.client = tmp_path / "eth0_client_mac"
        if client_mac is not None:
            self.client.write_text(client_mac + "\n")
        if doc is not None:
            self.conf.write_text(json.dumps(doc, indent=2) + "\n")
        self.bin = tmp_path / "bin"
        self.bin.mkdir()
        for name in ("logger", "sync", "systemctl"):
            _exe(self.bin / name, "#!/bin/sh\nexit 0\n")
        self.env = os.environ | {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "WIFI_RUN_DIR": str(tmp_path / "run"),
            "WIFI_INIT_CONF_JSON": str(self.conf),
            "WIFI_ETH_CLIENT_MAC_FILE": str(self.client),
        }

    def run(self, *argv):
        return subprocess.run(["bash", str(WIFI), *argv], env=self.env, cwd=self.dir,
                              text=True, capture_output=True, timeout=60)

    def read(self):
        return json.loads(self.conf.read_text())

    def temps(self):
        return sorted(p.name for p in self.dir.iterdir() if p.name.startswith(self.conf.name + ".tmp"))


def boot_mac(tmp_path, conf, client_mac):
    """wifi_init.sh 원문의 설정 읽기·정규화·브리지 활성 게이트·resolve_mac 으로 부팅 때 고를 MAC.

    "<브리지 iface> <mac> <출처>" 를 돌려준다. 게이트(1154행)에 막히면 "<브리지 iface> - inactive"
    (부팅은 base MAC 을 유지한다, 1178행). client_mac 은 그 부팅에서 찾은 유선 peer 다.
    """
    source = INIT.read_text()
    reads = [line for line in source.splitlines()
             if line.startswith(("    BRIDGE_IFACE=$(jq", "    WBRIDGE_ENABLED=$(jq", "    MAC_MODE=$(jq"))]
    assert len(reads) == 3, reads
    enabled_default = source[source.index("IFACE_ENABLED_DEFAULT=false\n"):
                             source.index('MLAN0_ENABLED=$(wifi_init_get_iface_enabled')]
    normalize = source[source.index('BRIDGE_IFACE="${BRIDGE_IFACE:-mlan0}"'):
                       source.index("# jq/JSON을 못 읽은 경우에도")]
    gate = [line for line in source.splitlines()
            if line.startswith('if [ "$BRIDGE_NONE" != "true" ] && wifi_init_iface_is_enabled "$BRIDGE_IFACE"')]
    assert len(gate) == 1, gate
    functions = source[source.index("try_read_mac() {"):source.index("validate_final_mac_plan() {")]
    client = tmp_path / "boot_eth0_client_mac"
    client.write_text(client_mac + "\n")
    functions = functions.replace("/tmp/eth0_client_mac", str(client))
    assert str(client) in functions
    bin_dir = tmp_path / "boot_bin"
    bin_dir.mkdir(exist_ok=True)
    _exe(bin_dir / "logger", "#!/bin/sh\nexit 0\n")
    newline = "\n"
    script = f"""set -euo pipefail
. {shlex.quote(str(CONFIG_LIB))}
. {shlex.quote(str(LINK_LIB))}
tag=wifi_init-test
{enabled_default}
{newline.join(reads)}
{normalize}
{functions}
{gate[0]}
    printf '%s %s\\n' "$BRIDGE_IFACE" "$(resolve_mac "$BRIDGE_IFACE" "$MAC_MODE")"
else
    printf '%s - inactive\\n' "$BRIDGE_IFACE"
fi
"""
    env = os.environ | {"PATH": f"{bin_dir}:{os.environ['PATH']}", "WIFI_INIT_CONF_JSON": str(conf)}
    cp = subprocess.run(["bash", "-c", script], env=env, text=True, capture_output=True, timeout=10)
    assert cp.returncode == 0, cp.stderr
    return cp.stdout.strip()


@pytest.mark.parametrize("patch", INACTIVE)
def test_boot_harness_keeps_the_base_mac_when_the_bridge_is_inactive(tmp_path, patch):
    """하네스가 부팅 게이트를 원문대로 적용하는지 본다(양성 대조). 막히면 target 이 있어도 쓰지 않는다."""
    doc = copy.deepcopy(BASE)
    doc["mac"]["mlan0"]["target"] = PEER
    doc["wbridge"]["mac_mode"] = "static"
    conf = tmp_path / "conf.json"
    conf.write_text(json.dumps(doc))
    assert boot_mac(tmp_path, conf, OTHER_PEER) == f"mlan0 {PEER} target"

    _deactivate(doc, patch)
    conf.write_text(json.dumps(doc))

    assert boot_mac(tmp_path, conf, OTHER_PEER) == "mlan0 - inactive"


@pytest.mark.parametrize("arg", ["static", "1"])
def test_spoof_static_fixes_the_boot_mac_to_the_wired_peer(tmp_path, arg):
    wifi = Wifi(tmp_path, BASE)

    cp = wifi.run("mlan0", "spoof", arg)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == f"spoofing mode set to static for mlan0 (mac={PEER})\n"
    assert cp.stderr == ""
    expected = copy.deepcopy(BASE)
    expected["mac"]["mlan0"]["target"] = PEER
    expected["wbridge"]["mac_mode"] = "static"
    assert wifi.read() == expected
    assert wifi.temps() == []
    # 다음 부팅에서 다른 peer 를 찾아도 고정한 MAC 을 쓴다.
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"mlan0 {PEER} target"


@pytest.mark.parametrize("arg", ["dynamic", "0"])
def test_spoof_dynamic_returns_the_boot_mac_to_the_wired_peer(tmp_path, arg):
    doc = copy.deepcopy(BASE)
    doc["mac"]["mlan0"]["target"] = PEER
    doc["wbridge"]["mac_mode"] = "static"
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "spoof", arg)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == "spoofing mode set to dynamic for mlan0\n"
    assert cp.stderr == ""
    expected = copy.deepcopy(doc)
    expected["mac"]["mlan0"]["target"] = ""
    expected["wbridge"]["mac_mode"] = "dynamic"
    assert wifi.read() == expected
    assert wifi.temps() == []
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"mlan0 {OTHER_PEER} dynamic"


@pytest.mark.parametrize("bridge, iface", [("mlan0", "mlan1"), ("mlan1", "mlan0"), ("none", "mlan0")])
@pytest.mark.parametrize("arg, target", [("static", PEER), ("dynamic", "")])
def test_spoof_on_a_non_bridge_iface_keeps_mac_mode_and_says_target_is_unused(
        tmp_path, bridge, iface, arg, target):
    doc = copy.deepcopy(BASE)
    doc["wbridge"]["bridge_iface"] = bridge
    doc["mac"][iface]["target"] = "02:00:00:00:00:99"
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run(iface, "spoof", arg)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout.startswith(f"spoofing mode set to {arg} for {iface}")
    assert f"mac.{iface}.target" in cp.stderr
    assert f"wbridge.bridge_iface={bridge}" in cp.stderr
    expected = copy.deepcopy(doc)
    expected["mac"][iface]["target"] = target
    assert wifi.read() == expected


@pytest.mark.parametrize("wbridge_iface, global_iface, bridge", [
    (None, None, "mlan0"),     # 키가 없으면 mlan0
    ("", None, "mlan0"),       # 빈 값은 wifi_init.sh 가 mlan0 으로 본다
    ("bogus", None, "mlan0"),  # 알 수 없는 값도 mlan0 으로 되돌린다
    (None, "mlan1", "mlan1"),  # 옛 global.BRIDGE_IFACE
])
def test_spoof_finds_the_bridge_iface_the_way_wifi_init_does(
        tmp_path, wbridge_iface, global_iface, bridge):
    doc = copy.deepcopy(BASE)
    if wbridge_iface is None:
        del doc["wbridge"]["bridge_iface"]
    else:
        doc["wbridge"]["bridge_iface"] = wbridge_iface
    if global_iface is not None:
        doc["global"] = {"BRIDGE_IFACE": global_iface}
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run(bridge, "spoof", "static")

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stderr == ""
    written = wifi.read()
    assert written["mac"][bridge]["target"] == PEER
    assert written["wbridge"]["mac_mode"] == "static"
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"{bridge} {PEER} target"


@pytest.mark.parametrize("content", [
    None, "", "\n", "garbage\n", "01:00:5e:00:00:01\n", "00:00:00:00:00:00\n", "ff:ff:ff:ff:ff:ff\n",
], ids=["missing", "empty", "newline", "garbage", "multicast", "zero", "broadcast"])
def test_spoof_static_without_a_usable_wired_peer_mac_changes_nothing(tmp_path, content):
    wifi = Wifi(tmp_path, BASE, client_mac=None)
    if content is not None:
        wifi.client.write_text(content)
    before = wifi.conf.read_bytes()

    cp = wifi.run("mlan0", "spoof", "static")

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert "Error" in cp.stdout + cp.stderr
    assert "spoofing mode set" not in cp.stdout
    assert wifi.temps() == []


@pytest.mark.parametrize("bad", list(BAD), ids=list(BAD))
@pytest.mark.parametrize("arg", ["static", "dynamic"])
def test_spoof_on_an_unreadable_config_fails_and_changes_nothing(tmp_path, bad, arg):
    wifi = Wifi(tmp_path)
    wifi.conf.write_text(BAD[bad])
    before = wifi.conf.read_bytes()

    cp = wifi.run("mlan0", "spoof", arg)

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert "Error" in cp.stderr
    assert "spoofing mode set" not in cp.stdout
    assert wifi.temps() == []


@pytest.mark.parametrize("arg", ["static", "dynamic"])
def test_spoof_write_failure_changes_neither_target_nor_mac_mode(tmp_path, arg):
    wifi = Wifi(tmp_path, BASE)
    real_jq = shutil.which("jq")
    assert real_jq
    # 읽기는 그대로 두고 target·mac_mode 를 쓰는 jq 호출만 실패시킨다.
    _exe(wifi.bin / "jq", "#!/bin/bash\n"
         'case "$*" in *mac_mode*\'$m\'*) echo "jq: write failed" >&2; exit 5 ;; esac\n'
         f'exec {shlex.quote(real_jq)} "$@"\n')
    before = wifi.conf.read_bytes()

    cp = wifi.run("mlan0", "spoof", arg)

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert "Error" in cp.stderr
    assert "spoofing mode set" not in cp.stdout
    assert wifi.temps() == []


@pytest.mark.parametrize("mode, shown", [
    ("dynamic", "dynamic"), ("default", "default"), (None, "default"), ("bogus", "default"),
])
def test_mac_target_says_target_is_unused_unless_mac_mode_is_static(tmp_path, mode, shown):
    doc = copy.deepcopy(BASE)
    if mode is None:
        del doc["wbridge"]["mac_mode"]
    else:
        doc["wbridge"]["mac_mode"] = mode
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "mac", "target", TARGET)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == f"target mac set to {TARGET} for mlan0\n"
    assert f"wbridge.mac_mode={shown}" in cp.stderr
    assert "mac_mode=static 일 때만" in cp.stderr
    expected = copy.deepcopy(doc)
    expected["mac"]["mlan0"]["target"] = TARGET
    assert wifi.read() == expected
    # 안내대로 부팅 때 target 을 쓰지 않는다.
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER).split()[2] != "target"


@pytest.mark.parametrize("where", ["wbridge", "global"])
def test_mac_target_is_quiet_when_the_target_is_used_at_boot(tmp_path, where):
    doc = copy.deepcopy(BASE)
    if where == "wbridge":
        doc["wbridge"]["mac_mode"] = "static"
    else:
        del doc["wbridge"]["mac_mode"]
        doc["global"] = {"MAC_MODE": "static"}
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "mac", "target", TARGET)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == f"target mac set to {TARGET} for mlan0\n"
    assert cp.stderr == ""
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"mlan0 {TARGET} target"


@pytest.mark.parametrize("patch", INACTIVE)
@pytest.mark.parametrize("arg", ["static", "dynamic"])
def test_spoof_on_an_inactive_bridge_saves_and_says_the_base_mac_is_used(tmp_path, patch, arg):
    doc = copy.deepcopy(BASE)
    if arg == "dynamic":
        doc["mac"]["mlan0"]["target"] = PEER
        doc["wbridge"]["mac_mode"] = "static"
    _deactivate(doc, patch)
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "spoof", arg)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    mac = f" (mac={PEER})" if arg == "static" else ""
    assert cp.stdout == f"spoofing mode set to {arg} for mlan0{mac}\n"
    assert "브리지가 꺼져 있어" in cp.stderr
    expected = copy.deepcopy(doc)
    expected["mac"]["mlan0"]["target"] = PEER if arg == "static" else ""
    expected["wbridge"]["mac_mode"] = arg
    assert wifi.read() == expected
    # 안내대로 부팅은 브리지 MAC 을 바꾸지 않는다.
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == "mlan0 - inactive"


@pytest.mark.parametrize("patch", INACTIVE)
def test_mac_target_on_an_inactive_bridge_says_the_base_mac_is_used(tmp_path, patch):
    doc = copy.deepcopy(BASE)
    doc["wbridge"]["mac_mode"] = "static"
    _deactivate(doc, patch)
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "mac", "target", TARGET)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == f"target mac set to {TARGET} for mlan0\n"
    assert "브리지가 꺼져 있어" in cp.stderr
    assert "mac_mode=static 일 때만" not in cp.stderr
    assert wifi.read()["mac"]["mlan0"]["target"] == TARGET
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == "mlan0 - inactive"


def test_mac_target_on_a_non_bridge_iface_says_target_is_unused(tmp_path):
    doc = copy.deepcopy(BASE)
    doc["wbridge"]["mac_mode"] = "static"
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan1", "mac", "target", TARGET)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == f"target mac set to {TARGET} for mlan1\n"
    assert "mac.mlan1.target" in cp.stderr
    assert "wbridge.bridge_iface=mlan0" in cp.stderr
    assert wifi.read()["wbridge"]["mac_mode"] == "static"
