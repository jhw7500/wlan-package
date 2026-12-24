"""wifi_apply_enabled.sh 는 systemctl daemon-reload 를 따로 부르지 않는다(#633).

wifi_init.service 의 ExecStartPre 라서 바뀐 유닛이 없는 부팅도 재로딩 1.4초를 기다렸다. 유닛을 켜거나
끄면 systemctl enable·disable 이 스스로 재로딩하므로 따로 부를 필요가 없다.
"""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import subprocess

_SIBLING = Path(__file__).with_name("test_apply_enabled_partof_stop.py")
_spec = importlib.util.spec_from_file_location("_apply_enabled_partof_stop_helpers", _SIBLING)
assert _spec is not None and _spec.loader is not None
_helpers = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_helpers)
_config, _fake_env, _run_apply = _helpers._config, _helpers._fake_env, _helpers._run_apply
_write_exe, APPLY, TIMER = _helpers._write_exe, _helpers.APPLY, _helpers.TIMER
# 설정에 키가 없으면 켜는 유닛이라, 바뀐 것이 없는 경우를 만들려면 이미 켜져 있어야 한다.
NTP = "systemd-timesyncd.service"


def _changes(calls: list[str]) -> list[str]:
    return [line for line in calls if line.split()[0] in ("enable", "disable")]


def _reloads(calls: list[str]) -> list[str]:
    return [line for line in calls if "daemon-reload" in line.split()]


def _config_net_rx(level: int) -> dict:
    data = _config(False, bgscan_enabled=False)
    data["mlan0"]["net_rx"] = level
    return data


def test_unchanged_units_do_not_reload(tmp_path: Path) -> None:
    result, calls = _run_apply(tmp_path / "run", _config_net_rx(0), enabled_units={NTP})

    assert result.returncode == 0, result.stderr
    assert f"is-enabled --quiet {TIMER}" in calls
    assert _changes(calls) == []
    assert _reloads(calls) == []


def test_enabling_a_unit_does_not_reload_again(tmp_path: Path) -> None:
    result, calls = _run_apply(tmp_path / "run", _config_net_rx(6), enabled_units={NTP})

    assert result.returncode == 0, result.stderr
    assert _changes(calls) == [f"enable {TIMER}"]
    assert _reloads(calls) == []


def test_disabling_a_unit_does_not_reload_again(tmp_path: Path) -> None:
    result, calls = _run_apply(tmp_path / "run", _config_net_rx(0), enabled_units={NTP, TIMER})

    assert result.returncode == 0, result.stderr
    assert _changes(calls) == [f"disable {TIMER}"]
    assert _reloads(calls) == []


def test_mfg_profile_does_not_reload_again(tmp_path: Path) -> None:
    run_dir = tmp_path / "run"
    run_dir.mkdir()
    data = _config_net_rx(6)
    data["global"]["MOD_PARA"] = "test-mfg.conf"
    config = run_dir / "wifi_init_conf.json"
    config.write_text(json.dumps(data))
    env, calls_file = _fake_env(run_dir, enabled_units={NTP, TIMER})
    _write_exe(
        run_dir / "bin/grep",
        """#!/bin/sh
case "$*" in
  *"/lib/firmware/test-mfg.conf"*) printf 'mfg_mode=1\\n'; exit 0 ;;
esac
exec /bin/grep "$@"
""",
    )
    env |= {"WIFI_INIT_CONF_JSON": str(config), "WIFI_APPLY_STRICT": "1"}

    result = subprocess.run(["bash", str(APPLY)], env=env, text=True, capture_output=True, timeout=10)
    calls = calls_file.read_text().splitlines()

    assert result.returncode == 0, result.stderr
    # net_rx 6 이면 일반 경로는 이 타이머를 켠다. 꺼졌으면 제조 모드 경로를 지난 것이다.
    assert _changes(calls) == [f"disable {TIMER}"]
    assert f"stop {TIMER}" in calls
    assert _reloads(calls) == []
