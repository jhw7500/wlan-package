"""`wifi <iface> spoof static|dynamic` 이 부팅 때 MAC 결정 방식까지 바꾼다(#597).

wifi_init.sh 는 wbridge.mac_mode 로 MAC 결정 방식을 정하고(93행) mac_mode=static 일 때만 브리지
iface 의 target 을 쓴다(resolve_mac). 예전 spoof 는 target 만 고쳐 "set to static/dynamic" 출력과
달리 방식이 그대로였다. wifi.sh 를 실제로 실행해 기록된 JSON 과 출력을 보고, 같은 JSON 을
wifi_init.sh 원문에서 잘라 낸 설정 읽기·정규화·브리지 활성 게이트(1154행)·resolve_mac 에 먹여
부팅 때 고를 MAC 과 출처까지 본다(소비자 대조). wifi.sh 하네스는 test_wifi_conf_json_guard.py 와
같다(logger·sync·systemctl 스텁, 잠금은 WIFI_RUN_DIR). 유선 peer MAC 파일은
WIFI_ETH_CLIENT_MAC_FILE 로 옮긴다.

#603 부터 `spoof static` 은 부팅 파일이 아니라 지금 eth0 에 보이는 유선 장치를 `mac find` 듣기 헬퍼
(wired_peer_mac.py)로 관찰해 정한다. 헬퍼는 WIFI_PEER_SCRIPT_DIR 의 가짜 wired_peer_mac.py 로 바꿔
출력·종료 코드를 정하고 호출 인자를 기록한다. 헬퍼가 eth0·라우트·neigh·/tmp 를 바꾸지 않는다는 것은
test_wired_peer_mac.py 가 고정한다.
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


# 가짜 wired_peer_mac.py: 설정 JSON 의 out(한 줄 한 MAC)·err·rc 를 그대로 내고, 받은 인자를 기록한다.
FAKE_PEER = """import json, sys
cfg = json.load(open({cfg!r}))
with open({log!r}, "a") as handle:
    handle.write(json.dumps(sys.argv[1:]) + "\\n")
sys.stdout.write("".join(mac + "\\n" for mac in cfg["out"]))
if cfg["err"]:
    sys.stderr.write(cfg["err"] + "\\n")
sys.exit(cfg["rc"])
"""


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
        peer_dir = tmp_path / "peer"
        peer_dir.mkdir()
        self.peer_cfg = tmp_path / "peer.json"
        self.peer_log = tmp_path / "peer.log"
        (peer_dir / "wired_peer_mac.py").write_text(
            FAKE_PEER.format(cfg=str(self.peer_cfg), log=str(self.peer_log)))
        # 기본: 지금 eth0 에 부팅 때와 같은 유선 장치 하나가 보인다.
        self.set_peers([PEER])
        self.env = os.environ | {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "WIFI_RUN_DIR": str(tmp_path / "run"),
            "WIFI_INIT_CONF_JSON": str(self.conf),
            "WIFI_ETH_CLIENT_MAC_FILE": str(self.client),
            "WIFI_PEER_SCRIPT_DIR": str(peer_dir),
        }

    def set_peers(self, out, rc=0, err=""):
        self.peer_cfg.write_text(json.dumps({"out": out, "rc": rc, "err": err}))

    def peer_calls(self):
        """관찰 헬퍼가 받은 인자 목록(호출마다 하나). 부르지 않았으면 []."""
        if not self.peer_log.exists():
            return []
        return [json.loads(line) for line in self.peer_log.read_text().splitlines()]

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
    assert cp.stderr == "Apply: reboot.\n"
    expected = copy.deepcopy(BASE)
    expected["mac"]["mlan0"]["target"] = PEER
    expected["wbridge"]["mac_mode"] = "static"
    assert wifi.read() == expected
    assert wifi.temps() == []
    # 다음 부팅에서 다른 peer 를 찾아도 고정한 MAC 을 쓴다.
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"mlan0 {PEER} target"
    # 지금 eth0 를 한 번, 기본 관찰 시간(인자 없음)으로 본다(#603).
    assert wifi.peer_calls() == [[]]


@pytest.mark.parametrize("arg", ["dynamic", "0"])
def test_spoof_dynamic_returns_the_boot_mac_to_the_wired_peer(tmp_path, arg):
    doc = copy.deepcopy(BASE)
    doc["mac"]["mlan0"]["target"] = PEER
    doc["wbridge"]["mac_mode"] = "static"
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "spoof", arg)

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == "spoofing mode set to dynamic for mlan0\n"
    assert cp.stderr == "Apply: reboot.\n"
    expected = copy.deepcopy(doc)
    expected["mac"]["mlan0"]["target"] = ""
    expected["wbridge"]["mac_mode"] = "dynamic"
    assert wifi.read() == expected
    assert wifi.temps() == []
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"mlan0 {OTHER_PEER} dynamic"
    # dynamic 은 MAC 을 고르지 않으므로 eth0 를 관찰하지 않는다(3초를 쓰지 않는다).
    assert wifi.peer_calls() == []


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
    assert cp.stderr == "Apply: reboot.\n"
    written = wifi.read()
    assert written["mac"][bridge]["target"] == PEER
    assert written["wbridge"]["mac_mode"] == "static"
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"{bridge} {PEER} target"


@pytest.mark.parametrize("content", [
    None, "", "\n", "garbage\n", "01:00:5e:00:00:01\n", "00:00:00:00:00:00\n", "ff:ff:ff:ff:ff:ff\n",
], ids=["missing", "empty", "newline", "garbage", "multicast", "zero", "broadcast"])
def test_spoof_static_does_not_need_a_usable_boot_file(tmp_path, content):
    """부팅 탐색을 하지 않은 장치(파일 없음)나 깨진 파일이어도 지금 보이는 장치 하나로 고정한다(#603)."""
    wifi = Wifi(tmp_path, BASE, client_mac=None)
    if content is not None:
        wifi.client.write_text(content)

    cp = wifi.run("mlan0", "spoof", "static")

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == f"spoofing mode set to static for mlan0 (mac={PEER})\n"
    # 쓸 수 없는 부팅 값은 비교·안내에 쓰지 않는다.
    assert cp.stderr == "Apply: reboot.\n"
    expected = copy.deepcopy(BASE)
    expected["mac"]["mlan0"]["target"] = PEER
    expected["wbridge"]["mac_mode"] = "static"
    assert wifi.read() == expected
    assert wifi.temps() == []
    assert boot_mac(tmp_path, wifi.conf, OTHER_PEER) == f"mlan0 {PEER} target"


def test_spoof_static_uses_the_wired_peer_seen_now_and_notes_a_different_boot_value(tmp_path):
    """부팅 파일과 관찰이 다르면 관찰을 기록하고 두 값을 알린다(#603 우선순위 규칙)."""
    wifi = Wifi(tmp_path, BASE)  # 부팅 때 찾은 값은 PEER
    wifi.set_peers([OTHER_PEER])  # 부팅 뒤 장치를 바꿨다

    cp = wifi.run("mlan0", "spoof", "static")

    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert cp.stdout == f"spoofing mode set to static for mlan0 (mac={OTHER_PEER})\n"
    assert cp.stderr.startswith("Note:"), cp.stderr
    assert PEER in cp.stderr and OTHER_PEER in cp.stderr
    expected = copy.deepcopy(BASE)
    expected["mac"]["mlan0"]["target"] = OTHER_PEER
    expected["wbridge"]["mac_mode"] = "static"
    assert wifi.read() == expected
    assert boot_mac(tmp_path, wifi.conf, PEER) == f"mlan0 {OTHER_PEER} target"
    assert wifi.peer_calls() == [[]]


# 후보를 하나로 정할 수 없는 관찰 결과: (헬퍼 stdout 줄, 종료 코드, 헬퍼 stderr)
REFUSALS = {
    "none": ([], 1, "no wired device MAC seen on eth0 in 3s"),
    "many": ([PEER, OTHER_PEER], 0, ""),
    "link-down": ([], 3, "eth0 link down (no carrier)"),
    "error": ([], 4, "Error: raw socket not permitted (root/CAP_NET_RAW required)"),
    "usage": ([], 2, "Usage: wired_peer_mac.py [1..10]"),
    "bad-output": (["garbage"], 0, ""),
    "multicast-output": (["01:00:5e:00:00:01"], 0, ""),
    "empty-output": ([], 0, ""),
}


@pytest.mark.parametrize("boot", [PEER, None], ids=["boot-file", "no-boot-file"])
@pytest.mark.parametrize("case", list(REFUSALS))
def test_spoof_static_refuses_unless_exactly_one_wired_peer_is_seen(tmp_path, case, boot):
    """0개·여럿·링크 down·오류면 부팅 파일이 있어도 설정을 그대로 두고 이유와 고정 방법을 알린다(#603)."""
    wifi = Wifi(tmp_path, BASE, client_mac=boot)
    wifi.set_peers(*REFUSALS[case])
    before = wifi.conf.read_bytes()

    cp = wifi.run("mlan0", "spoof", "static")

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert wifi.temps() == []
    assert "spoofing mode set" not in cp.stdout
    assert "Error:" in cp.stderr and "설정을 바꾸지 않았다" in cp.stderr, cp.stderr
    # 특정 MAC 을 고르는 방법: mac_mode 가 static 이 아니면 두 키를 함께 저장해야 하고
    # mac target 만으로는 고정되지 않는다.
    assert "mac.mlan0.target" in cp.stderr and "wbridge.mac_mode=static" in cp.stderr
    assert "그것만으로는 고정되지 않는다" in cp.stderr
    # 부팅 때 찾은 값은 있을 때만 참고로 보인다.
    assert ("부팅 때" in cp.stderr) == (boot is not None), cp.stderr
    if case == "many":
        assert PEER in cp.stderr and OTHER_PEER in cp.stderr
    if case == "none":
        # 조용한 장치의 한계와 대처(#603 완료 조건 5).
        assert "트래픽" in cp.stderr
    assert wifi.peer_calls() == [[]]


def test_spoof_static_refusal_on_a_static_bridge_points_to_mac_target_and_it_works(tmp_path):
    """이미 mac_mode=static 이면(재부팅 뒤 다시 고정하는 #603 의 주 시나리오) mac target 하나로 된다고 안내한다."""
    doc = copy.deepcopy(BASE)
    doc["mac"]["mlan0"]["target"] = PEER
    doc["wbridge"]["mac_mode"] = "static"
    wifi = Wifi(tmp_path, doc, client_mac=None)
    wifi.set_peers(*REFUSALS["many"])
    before = wifi.conf.read_bytes()

    cp = wifi.run("mlan0", "spoof", "static")

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert "'wifi mlan0 mac target <MAC>' 을 실행한다" in cp.stderr, cp.stderr
    assert "고정되지 않는다" not in cp.stderr
    # 안내대로 하면 다음 부팅에 그 MAC 을 쓴다(소비자 대조).
    cp = wifi.run("mlan0", "mac", "target", OTHER_PEER)
    assert cp.returncode == 0, cp.stdout + cp.stderr
    assert boot_mac(tmp_path, wifi.conf, PEER) == f"mlan0 {OTHER_PEER} target"


@pytest.mark.parametrize("bridge, iface", [("mlan0", "mlan1"), ("mlan1", "mlan0"), ("none", "mlan0")])
@pytest.mark.parametrize("mode", ["dynamic", "static"])
def test_spoof_static_refusal_on_a_non_bridge_iface_does_not_suggest_mac_mode(tmp_path, bridge, iface, mode):
    """브리지 iface 가 아니면 target 이 부팅 때 쓰이지 않으므로 고정 방법 대신 그 사실을 알린다.

    두 키를 함께 저장하라는 안내를 따르면 이 iface 는 고정되지 않고 브리지 iface 의 부팅 MAC 이
    바뀐다(Tribunal A-R1-001).
    """
    doc = copy.deepcopy(BASE)
    doc["wbridge"]["bridge_iface"] = bridge
    doc["wbridge"]["mac_mode"] = mode
    wifi = Wifi(tmp_path, doc, client_mac=None)
    wifi.set_peers(*REFUSALS["many"])
    before = wifi.conf.read_bytes()

    cp = wifi.run(iface, "spoof", "static")

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert "설정을 바꾸지 않았다" in cp.stderr, cp.stderr
    assert f"mac.{iface}.target 은 부팅 때 쓰이지 않는다" in cp.stderr, cp.stderr
    assert f"wbridge.bridge_iface={bridge}" in cp.stderr, cp.stderr
    assert "wbridge.mac_mode=static" not in cp.stderr, cp.stderr
    assert "mac target" not in cp.stderr, cp.stderr


@pytest.mark.parametrize("peers, rc", [([PEER], 0), ([], 1)], ids=["found", "none"])
def test_spoof_static_does_not_touch_eth0_routes_neigh_or_the_boot_file(tmp_path, peers, rc):
    """관찰은 헬퍼에 맡기고 wifi.sh 는 링크·라우트·neigh 명령이나 /tmp/eth0_* 파일을 건드리지 않는다(#603)."""
    wifi = Wifi(tmp_path, BASE)
    net_log = tmp_path / "net.log"
    for name in ("ip", "arping", "ifconfig", "ethtool"):
        _exe(wifi.bin / name,
             f'#!/bin/sh\necho "{name} $*" >> {shlex.quote(str(net_log))}\nexit 0\n')
    # 양성 대조: 스텁이 호출을 기록하는지 먼저 본다.
    subprocess.run([str(wifi.bin / "ip"), "link", "show"], check=True, env=wifi.env)
    assert net_log.read_text() == "ip link show\n"
    net_log.unlink()
    boot_before = wifi.client.read_bytes()
    boot_mtime = wifi.client.stat().st_mtime_ns
    wifi.set_peers(peers, rc)

    wifi.run("mlan0", "spoof", "static")

    assert not net_log.exists(), net_log.read_text()
    assert wifi.client.read_bytes() == boot_before
    assert wifi.client.stat().st_mtime_ns == boot_mtime
    assert wifi.peer_calls() == [[]]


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
def test_mac_target_only_tells_the_apply_time_when_the_target_is_used_at_boot(tmp_path, where):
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
    assert cp.stderr == "Apply: reboot.\n"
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


def test_spoof_static_with_a_busy_radio_json_lock_leaves_config_unchanged(tmp_path):
    """관찰(3초)이 끝난 뒤 기록할 때 radio-json 잠금이 차 있으면 설정을 그대로 두고 실패한다(#604)."""
    wifi = Wifi(tmp_path, BASE)
    before = wifi.conf.read_bytes()
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    fd = os.open(run_dir / "radio-json.lock", os.O_WRONLY | os.O_CREAT, 0o644)
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    try:
        cp = wifi.run("mlan0", "spoof", "static")
    finally:
        os.close(fd)

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert wifi.temps() == []
    assert "radio JSON transaction busy" in cp.stderr, cp.stderr
    assert "spoofing mode set" not in cp.stdout


@pytest.mark.parametrize("arg", ["static", "dynamic", "1", "0"])
@pytest.mark.parametrize("iface", ["eth0", "2"])
def test_spoof_rejects_eth0_before_observing_or_writing(tmp_path, iface, arg):
    """eth0 는 부팅 때 base MAC 만 쓰므로 `mac target` 처럼 spoof 도 거부한다(#604). 관찰도 하지 않는다."""
    wifi = Wifi(tmp_path, BASE)
    before = wifi.conf.read_bytes()

    cp = wifi.run(iface, "spoof", arg)

    assert cp.returncode != 0, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert wifi.peer_calls() == []
    assert "Error" in cp.stderr and "eth0" in cp.stderr, cp.stderr
    assert "spoofing mode set" not in cp.stdout


@pytest.mark.parametrize("bridge, iface", [("mlan0", "mlan1"), ("mlan1", "mlan0"), ("none", "mlan0")])
def test_invalid_mac_target_hint_on_a_non_bridge_iface_matches_boot(tmp_path, bridge, iface):
    """브리지 iface 가 아니면 spoof dynamic 은 mac_mode 를 바꾸지 않고, 부팅은 target 대신 base MAC 을
    쓴다(wifi_init.sh 1152·1153행). 오류 안내가 mac_mode=dynamic 으로 되돌린다고 말하지 않는다(#604)."""
    doc = copy.deepcopy(BASE)
    doc["wbridge"]["bridge_iface"] = bridge
    wifi = Wifi(tmp_path, doc)
    before = wifi.conf.read_bytes()

    cp = wifi.run(iface, "mac", "target", "zz")

    assert cp.returncode == 1, cp.stdout + cp.stderr
    assert wifi.conf.read_bytes() == before
    assert "invalid MAC address 'zz'" in cp.stderr
    assert "mac_mode=dynamic" not in cp.stderr, cp.stderr
    assert f"wbridge.bridge_iface={bridge}" in cp.stderr, cp.stderr
    assert "base MAC" in cp.stderr, cp.stderr
    assert f"wifi {iface} spoof dynamic" in cp.stderr, cp.stderr


def test_invalid_mac_target_hint_on_the_bridge_iface_is_unchanged(tmp_path):
    """브리지 iface 의 안내는 그대로다(#604 범위 밖)."""
    wifi = Wifi(tmp_path, BASE)

    cp = wifi.run("mlan0", "mac", "target", "zz")

    assert cp.returncode == 1, cp.stdout + cp.stderr
    assert cp.stderr == (
        "Error: invalid MAC address 'zz' (expected unicast XX:XX:XX:XX:XX:XX)\n"
        "       target 을 비우고 동적 복제(mac_mode=dynamic)로 되돌리려면: wifi mlan0 spoof dynamic\n")


SWEEP_HINT = "[INFO] eth_sweep_subnet empty"


@pytest.mark.parametrize("mode", ["dynamic", "static", "default"])
def test_br_status_sweep_hint_follows_ip_discovery_for_every_mac_mode(tmp_path, mode):
    """#597 부터 부팅 탐색은 ip_discovery=true 면 mac_mode 와 상관없이 돈다(wifi_init.sh 1166행).
    br status 의 sweep 안내도 그 조건을 따른다(#604). dynamic 은 전부터 나오던 대조군이다."""
    doc = copy.deepcopy(BASE)
    doc["wbridge"].update(mac_mode=mode, ip_discovery=True)
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "br", "status")

    assert SWEEP_HINT in cp.stdout, cp.stdout + cp.stderr


@pytest.mark.parametrize("patch", ["ip-discovery-off", "sweep-set"])
@pytest.mark.parametrize("mode", ["dynamic", "static", "default"])
def test_br_status_sweep_hint_stays_off_without_its_condition(tmp_path, mode, patch):
    """ip_discovery 가 꺼져 있거나 eth_sweep_subnet 이 있으면 안내하지 않는다."""
    doc = copy.deepcopy(BASE)
    doc["wbridge"].update(mac_mode=mode, ip_discovery=patch != "ip-discovery-off")
    if patch == "sweep-set":
        doc["wbridge"]["eth_sweep_subnet"] = "192.0.2.0/24"
    wifi = Wifi(tmp_path, doc)

    cp = wifi.run("mlan0", "br", "status")

    assert "WiFi Bridge / peer_route Status" in cp.stdout, cp.stdout + cp.stderr
    assert SWEEP_HINT not in cp.stdout, cp.stdout
