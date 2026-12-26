"""유선 링크를 재는 동안 벽시계가 바뀌어도 브리지가 제때 시작하고 멈춘다(#645)."""
import re
import subprocess
import time
from pathlib import Path

import pytest

SCRIPT = (Path(__file__).parents[1] / "wifi_bridge.sh").read_text(encoding="utf-8")
FUNCTIONS = "\n".join(re.findall(
    r"^(?:uptime_sec|wait_for_link_ready|monitor_bridge_process)\(\) \{\n.*?^\}", SCRIPT, re.M | re.S))
# 벽시계는 시작하고 1초 뒤에 STEP 초 옮겨진다. 단조 시계(/proc/uptime)와 sleep 은 진짜다.
STAND_INS = r"""
tag=t IFACE=mlan0 WIRED_IF=eth0 LINK_GUARD=1 WLAN_DOWN_RESTART=0 WLAN_ROAM_GRACE_SEC=15
LINK_UP_STABLE_SEC=3 LINK_DOWN_DEBOUNCE_SEC=3 LINK_IDLE_POLL_SEC=2 WAIT_READY_TIMEOUT_SEC=20
T0=$(command date +%s)
date() { local t; t=$(command date +%s); [ "$t" -le "$T0" ] || t=$((t + STEP)); echo "$t"; }
logger() { :; }
wireless_up() { return 0; }
stop_bridge_process() { echo stopped; }
"""
# 3초를 정수 초로 재므로 시작한 때에 따라 2초 남짓이 될 수 있다. 벽시계로 재면 앞으로 갈 때 1초 만에 끝난다.
MIN_SEC = 1.9


def seconds_until_done(step, body):
    start = time.monotonic()
    out = subprocess.run(["bash", "-c", f"STEP={step}\n{FUNCTIONS}\n{STAND_INS}\n{body}"],
                         capture_output=True, text=True, timeout=15)
    assert (out.returncode, out.stderr) == (0, "")
    return time.monotonic() - start, out.stdout.strip()


@pytest.mark.parametrize("step", [-600, 3600])
def test_bridge_starts_once_the_wired_link_is_stable(step):
    took, _ = seconds_until_done(step, "wired_up() { return 0; }\nwait_for_link_ready")
    assert MIN_SEC <= took < 10


@pytest.mark.parametrize("step", [-600, 3600])
def test_bridge_stops_once_the_wired_link_is_lost(step):
    took, out = seconds_until_done(step, "wired_up() { return 1; }\nBRIDGE_PID=$$\nmonitor_bridge_process")
    assert out == "stopped"
    assert MIN_SEC <= took < 10
