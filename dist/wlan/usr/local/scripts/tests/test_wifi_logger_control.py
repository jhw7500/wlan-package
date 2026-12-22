import fcntl
import json
import os
import subprocess
from dataclasses import dataclass
from pathlib import Path

import pytest


WLAN_ROOT = Path(__file__).resolve().parents[4]
REPO_ROOT = WLAN_ROOT.parents[1]
TEMPLATE = WLAN_ROOT / "opt/wlan/config/wifi_init_conf.json"
SCHEMA = REPO_ROOT / "docs/wifi_init_conf.schema.json"
APPLY_ENABLED = WLAN_ROOT / "usr/local/scripts/wifi_apply_enabled.sh"
SERVICES = WLAN_ROOT / "usr/local/scripts/wifi_services.sh"
SERVICES_LIB = WLAN_ROOT / "usr/local/scripts/wifi_services_lib.sh"
CONTROL = WLAN_ROOT / "usr/local/scripts/wifi_logger_control.sh"
WIFI = WLAN_ROOT / "usr/local/scripts/wifi.sh"
LOGCTL = WLAN_ROOT / "usr/local/scripts/logctl.sh"


@dataclass
class ControlResult:
    returncode: int
    stdout: str
    stderr: str
    calls: list[list[str]]
    config: Path
    apply_strict: str


def _write_exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


@pytest.fixture
def run_control(tmp_path):
    config = tmp_path / "wifi_init_conf.json"
    config.write_bytes(TEMPLATE.read_bytes())
    calls = tmp_path / "systemctl.calls"
    calls.write_text("")

    fake_systemctl = tmp_path / "systemctl"
    _write_exe(
        fake_systemctl,
        """#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_SYSTEMCTL_CALLS"
case "$1" in
  is-enabled)
    case ",${FAKE_ENABLED_UNITS:-}," in *",$3,"*) exit 0;; *) exit 1;; esac ;;
  is-active)
    case ",${FAKE_ACTIVE_UNITS:-}," in *",$3,"*) exit 0;; *) exit 3;; esac ;;
  show)
    case ",${FAKE_INACTIVE_UNITS:-}," in
      *",$2,"*) active=inactive; sub=dead ;;
      *) active="${FAKE_ACTIVE_STATE:-active}"; sub="${FAKE_SUB_STATE:-running}" ;;
    esac
    printf 'ActiveState=%s\nSubState=%s\nNRestarts=%s\n' \
      "$active" "$sub" "${FAKE_NRESTARTS:-0}"
    ;;
esac
exit "${FAKE_SYSTEMCTL_RC:-0}"
""",
    )
    fake_apply = tmp_path / "apply-enabled"
    apply_strict = tmp_path / "apply.strict"
    _write_exe(
        fake_apply,
        '#!/bin/sh\nprintf "%s" "${WIFI_APPLY_STRICT:-}" > "$FAKE_APPLY_STRICT"\n'
        'exit "${FAKE_APPLY_RC:-0}"\n',
    )
    fake_sync = tmp_path / "sync"
    _write_exe(fake_sync, '#!/bin/sh\nexit "${FAKE_SYNC_RC:-0}"\n')

    def run(scope, action, **extra_env):
        calls.write_text("")
        env = os.environ | {
            "WIFI_INIT_CONF_JSON": str(config),
            # radio-json.lock 의 위치. 비-root 에서는 기본값 /run/wifi 를 만들 수 없다(#607).
            "WIFI_RUN_DIR": str(tmp_path / "run"),
            "WIFI_LOGGER_SYSTEMCTL": str(fake_systemctl),
            "WIFI_LOGGER_APPLY_ENABLED_SH": str(fake_apply),
            "WIFI_LOGGER_SYNC": str(fake_sync),
            "FAKE_SYSTEMCTL_CALLS": str(calls),
            "FAKE_APPLY_STRICT": str(apply_strict),
        }
        env.update({key: str(value) for key, value in extra_env.items()})
        cp = subprocess.run(
            ["bash", str(CONTROL), scope, action],
            env=env,
            text=True,
            capture_output=True,
            timeout=5,
        )
        recorded = [line.split() for line in calls.read_text().splitlines()]
        return ControlResult(
            cp.returncode,
            cp.stdout,
            cp.stderr,
            recorded,
            config,
            apply_strict.read_text() if apply_strict.exists() else "",
        )

    return run


def test_logger_policy_defaults_are_explicit():
    template = json.loads(TEMPLATE.read_text())
    schema = json.loads(SCHEMA.read_text())

    assert template["logger"]["enabled"] is True
    assert template["mlan0"]["logger"]["enabled"] is True
    assert template["mlan1"]["logger"]["enabled"] is False
    assert template["eth0"]["logger"]["enabled"] is True

    logger_schema = schema["properties"]["logger"]["properties"]
    eth0_logger_schema = (
        schema["properties"]["eth0"]["properties"]["logger"]["properties"]
    )
    assert logger_schema["enabled"]["type"] == "boolean"
    assert logger_schema["enabled"]["default"] is True
    assert eth0_logger_schema["enabled"]["type"] == "boolean"
    assert eth0_logger_schema["enabled"]["default"] is True


def test_apply_enabled_maps_system_and_eth0_before_mfg_gate():
    text = APPLY_ENABLED.read_text()
    mfg_gate = text.index("if [ \"${MFG_MODE:-0}\" = \"1\" ]")

    system_mapping = 'apply wifi_logger.service     "$(get_bool ".logger.enabled" "true")"'
    # wifi_logger@eth0 is PartOf=wifi_init, so it goes through apply_partof (#458).
    eth0_mapping = 'apply_partof wifi_logger@eth0.service "$(get_bool ".eth0.logger.enabled" "true")"'
    assert system_mapping in text
    assert eth0_mapping in text
    assert text.index(system_mapping) < mfg_gate
    assert text.index(eth0_mapping) < mfg_gate


def test_boot_starter_includes_non_wireless_logger_groups_before_mfg_gate():
    services = SERVICES_LIB.read_text()
    starter = SERVICES.read_text()

    assert "wifi_logger.service" in services
    assert "wifi_logger@eth0.service" in services
    assert "wifi_services_start_non_wireless" in starter
    assert starter.index("wifi_services_start_non_wireless") < starter.index(
        'if [ "$(_mfg_mode)" = "1" ]'
    )


@pytest.mark.parametrize(
    "scope,unit",
    [
        ("system", "wifi_logger.service"),
        ("mlan0", "wifi_logger@mlan0.service"),
        ("mlan1", "wifi_logger@mlan1.service"),
        ("eth0", "wifi_logger@eth0.service"),
    ],
)
def test_runtime_start_targets_only_controller(run_control, scope, unit):
    result = run_control(scope, "start")

    assert result.returncode == 0
    assert result.calls == [["start", unit]]


def test_system_stop_warns_about_thermal_protection(run_control):
    result = run_control("system", "stop")

    assert result.returncode == 0
    assert "overtemperature protection" in result.stderr
    assert result.calls == [["stop", "wifi_logger.service"]]


def test_restart_resets_expected_children_before_controller(run_control):
    result = run_control("eth0", "restart")

    assert result.returncode == 0
    assert result.calls == [
        ["reset-failed", "wifi_logger_link@eth0.service"],
        ["restart", "wifi_logger@eth0.service"],
    ]


def test_system_disable_updates_only_system_logger(run_control):
    before = json.loads(run_control("system", "status").config.read_text())

    result = run_control("system", "disable")
    after = json.loads(result.config.read_text())

    assert result.returncode == 0
    assert "overtemperature protection" in result.stderr
    assert after["logger"]["enabled"] is False
    assert after["mlan0"] == before["mlan0"]
    assert after["mlan1"] == before["mlan1"]
    assert after["eth0"] == before["eth0"]


def test_eth0_enable_updates_only_eth0_logger(run_control):
    before = json.loads(run_control("system", "status").config.read_text())

    result = run_control("eth0", "disable")
    after = json.loads(result.config.read_text())

    assert result.returncode == 0
    assert after["eth0"]["logger"]["enabled"] is False
    assert after["logger"] == before["logger"]
    assert after["mlan0"] == before["mlan0"]


def test_malformed_json_changes_neither_file_nor_systemd(run_control):
    probe = run_control("system", "status")
    probe.config.write_text("{")

    result = run_control("mlan0", "enable")

    assert result.returncode == 2
    assert result.config.read_text() == "{"
    assert result.calls == []


def test_sync_failure_does_not_replace_config(run_control):
    probe = run_control("system", "status")
    before = probe.config.read_bytes()

    result = run_control("mlan0", "disable", FAKE_SYNC_RC=1)

    assert result.returncode == 1
    assert result.config.read_bytes() == before


# 정책을 고쳐 쓰는 동안 라디오 쓰기와 같은 radio-json.lock 을 기다리지 않고 잡는다(#607).
# 다른 프로세스가 잡고 있으면 설정도 systemd 도 그대로 두고, 풀리면 지금처럼 기록한다.
@pytest.mark.parametrize(
    ("scope", "key", "path"),
    [
        ("system", "logger.enabled", ("logger", "enabled")),
        ("mlan0", "mlan0.logger.enabled", ("mlan0", "logger", "enabled")),
    ],
)
def test_policy_update_fails_unchanged_while_radio_json_lock_is_held(run_control, tmp_path, scope, key, path):
    before = run_control("system", "status").config.read_bytes()
    lock_dir = tmp_path / "run"
    lock_dir.mkdir(exist_ok=True)

    with open(lock_dir / "radio-json.lock", "w") as holder:
        fcntl.flock(holder, fcntl.LOCK_EX | fcntl.LOCK_NB)
        held = run_control(scope, "disable")

    assert held.returncode == 1
    assert f"radio JSON transaction busy; {key} not changed" in held.stderr
    assert held.config.read_bytes() == before
    assert held.calls == []
    assert held.apply_strict == ""

    released = run_control(scope, "disable")

    assert released.returncode == 0
    node = json.loads(released.config.read_text())
    for part in path:
        node = node[part]
    assert node is False
    assert released.apply_strict == "1"


# 비었거나 공백뿐인 설정은 `jq empty` 를 통과하고, 렌더 결과도 비어 그대로 커밋됐다(#536).
@pytest.mark.parametrize("content", ["", "  \n"])
def test_empty_config_changes_neither_file_nor_systemd(run_control, content):
    probe = run_control("system", "status")
    probe.config.write_text(content)

    result = run_control("mlan0", "disable")

    assert result.returncode == 1
    assert "Error: failed to render logger policy" in result.stderr
    assert result.config.read_text() == content
    assert result.calls == []
    assert result.apply_strict == ""
    assert list(result.config.parent.glob(result.config.name + ".logger.*")) == []


# status 도 같다 — `jq empty` 만 보고 정책을 읽어 disabled 와 0 을 냈다(#542). "{" 는 예전부터 malformed.
@pytest.mark.parametrize("content", ["{", "", "  \n", "{}\n{}\n"])
def test_status_reports_malformed_config(run_control, content):
    probe = run_control("system", "status")
    probe.config.write_text(content)

    result = run_control("system", "status")

    assert result.returncode == 2
    assert "Error: malformed logger config" in result.stderr
    assert result.calls == []
    assert result.config.read_text() == content


def test_apply_failure_keeps_committed_policy_for_boot_retry(run_control):
    result = run_control("mlan1", "enable", FAKE_APPLY_RC=1)

    assert result.returncode == 1
    assert json.loads(result.config.read_text())["mlan1"]["logger"]["enabled"] is True


def test_policy_update_requires_strict_systemd_synchronization(run_control):
    result = run_control("mlan1", "enable")

    assert result.returncode == 0
    assert result.apply_strict == "1"


def test_status_reports_healthy_controller_and_children(run_control):
    result = run_control(
        "system",
        "status",
        FAKE_ENABLED_UNITS="wifi_logger.service",
        FAKE_ACTIVE_STATE="active",
        FAKE_SUB_STATE="running",
    )

    assert result.returncode == 0
    assert "wifi_logger.service" in result.stdout
    assert "wifi_logger_temp.service" in result.stdout
    assert "active" in result.stdout


def test_status_returns_three_for_intentionally_disabled_inactive_group(run_control):
    result = run_control(
        "mlan1",
        "status",
        FAKE_ACTIVE_STATE="inactive",
        FAKE_SUB_STATE="dead",
    )

    assert result.returncode == 3
    assert "disabled" in result.stdout


def test_status_returns_zero_for_healthy_runtime_override(run_control):
    result = run_control(
        "mlan1",
        "status",
        FAKE_ACTIVE_STATE="active",
        FAKE_SUB_STATE="running",
    )

    assert result.returncode == 0
    assert "runtime-override" in result.stdout


def test_status_rejects_runtime_override_with_failed_child(run_control):
    result = run_control(
        "mlan1",
        "status",
        FAKE_INACTIVE_UNITS="wifi_logger_scan@mlan1.service",
    )

    assert result.returncode == 1
    assert "state=runtime-override" in result.stdout
    assert any(
        line.startswith("wifi_logger_scan@mlan1.service") and " inactive " in line
        for line in result.stdout.splitlines()
    )


@pytest.mark.parametrize(
    "scope,action",
    [("all", "start"), ("interfaces", "stop"), ("mlan0", "clean")],
)
def test_invalid_scope_or_action_returns_usage(run_control, scope, action):
    result = run_control(scope, action)

    assert result.returncode == 2
    assert result.calls == []


@pytest.mark.parametrize(
    "argv,expected",
    [
        (["mlan0", "log", "status"], ["mlan0", "status"]),
        (["1", "log", "restart"], ["mlan1", "restart"]),
        (["eth0", "log", "enable"], ["eth0", "enable"]),
        (["log", "system", "disable"], ["system", "disable"]),
    ],
)
def test_wifi_dispatches_logger_lifecycle_to_helper(tmp_path, argv, expected):
    calls = tmp_path / "control.calls"
    fake_control = tmp_path / "control"
    _write_exe(
        fake_control,
        '#!/bin/sh\nprintf "%s\\n" "$*" >> "$FAKE_CONTROL_CALLS"\nexit 17\n',
    )
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    _write_exe(fake_bin / "logger", "#!/bin/sh\nexit 0\n")
    _write_exe(fake_bin / "sync", "#!/bin/sh\nexit 0\n")

    env = os.environ | {
        "PATH": f"{fake_bin}:{os.environ['PATH']}",
        "WIFI_LOGGER_CONTROL_SH": str(fake_control),
        "FAKE_CONTROL_CALLS": str(calls),
        "WIFI_RUN_DIR": str(tmp_path / "wifi-run"),
    }
    cp = subprocess.run(
        ["bash", str(WIFI), *argv],
        env=env,
        text=True,
        capture_output=True,
        timeout=5,
    )

    assert cp.returncode == 17
    assert calls.read_text().split() == expected


@pytest.mark.parametrize(
    "action,expected",
    [
        ("start", ["log", "system", "start"]),
        ("stop", ["log", "system", "stop"]),
        ("restart", ["log", "system", "restart"]),
        ("status", ["log", "system", "status"]),
        ("enable", ["log", "system", "enable"]),
        ("disable", ["log", "system", "disable"]),
        ("clean", ["log", "clear", "today"]),
    ],
)
def test_logctl_is_only_a_wifi_sh_compatibility_wrapper(tmp_path, action, expected):
    calls = tmp_path / "wifi.calls"
    fake_wifi = tmp_path / "wifi"
    _write_exe(
        fake_wifi,
        '#!/bin/sh\nprintf "%s\\n" "$*" > "$FAKE_WIFI_CALLS"\nexit 23\n',
    )
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    _write_exe(fake_bin / "systemctl", "#!/bin/sh\nexit 0\n")
    _write_exe(fake_bin / "rm", "#!/bin/sh\nexit 0\n")
    env = os.environ | {
        "PATH": f"{fake_bin}:{os.environ['PATH']}",
        "WIFI_SH": str(fake_wifi),
        "FAKE_WIFI_CALLS": str(calls),
    }

    cp = subprocess.run(
        ["bash", str(LOGCTL), action],
        env=env,
        text=True,
        capture_output=True,
        timeout=5,
    )

    assert cp.returncode == 23
    assert calls.read_text().split() == expected


@pytest.mark.parametrize("iface", ["mlan0", "mlan1", "eth0"])
def test_logger_stop_script_leaves_the_capture_to_the_operator(tmp_path, iface):
    # wifi_capture@* 는 운영자가 직접 켜고 끈다(wifi_apply_enabled.sh). 로거 정지·재시작이 건드리지 않는다.
    calls = tmp_path / "calls"
    calls.write_text("")
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    for name in ("logger", "systemctl", "rm"):
        _write_exe(fake_bin / name, f'#!/bin/sh\necho "{name} $*" >> "{calls}"\n')

    cp = subprocess.run(
        ["bash", str(WLAN_ROOT / "usr/local/scripts/wifi_logger_stop.sh"), iface],
        env=os.environ | {"PATH": f"{fake_bin}:/usr/bin:/bin"},
        text=True,
        capture_output=True,
        timeout=5,
    )

    assert cp.returncode == 0
    lines = calls.read_text().splitlines()
    assert f"rm /dev/shm/json/{iface}/*" in lines
    assert not [line for line in lines if line.startswith("systemctl") or "wifi_capture" in line]
