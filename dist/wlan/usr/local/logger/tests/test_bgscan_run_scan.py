import os
import sys
import json
from contextlib import contextmanager
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest


sys.modules.setdefault("sUTILS", MagicMock())
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import wifi_bgscan


wifi_bgscan.logger = MagicMock()
wifi_bgscan.IFACE = "mlan0"


class _Run:
    def __init__(self, returncode=0, stdout="", stderr=""):
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr


def test_wpa_scan_requires_ok_reply_even_when_process_exit_is_zero():
    with patch.object(
        wifi_bgscan.subprocess, "run", return_value=_Run(0, "FAIL-BUSY\n")
    ) as run:
        assert wifi_bgscan.run_scan_command(
            ["wpa_cli", "-i", "mlan0", "scan"], "wpa_cli"
        ) is False
    run.assert_called_once()


def test_wpa_scan_accepts_only_zero_exit_and_ok_first_line():
    with patch.object(
        wifi_bgscan.subprocess, "run", return_value=_Run(0, "OK\n")
    ):
        assert wifi_bgscan.run_scan_command(
            ["wpa_cli", "-i", "mlan0", "scan"], "wpa_cli"
        ) is True

    with patch.object(
        wifi_bgscan.subprocess, "run", return_value=_Run(1, "OK\n", "socket error")
    ):
        assert wifi_bgscan.run_scan_command(
            ["wpa_cli", "-i", "mlan0", "scan"], "wpa_cli"
        ) is False


def test_iw_scan_uses_process_exit_status():
    with patch.object(wifi_bgscan.subprocess, "run", return_value=_Run(0)):
        assert wifi_bgscan.run_scan_command(
            ["iw", "mlan0", "scan", "passive"], "iw"
        ) is True
    with patch.object(
        wifi_bgscan.subprocess, "run", return_value=_Run(1, stderr="busy")
    ):
        assert wifi_bgscan.run_scan_command(
            ["iw", "mlan0", "scan", "passive"], "iw"
        ) is False


def test_timeout_fails_without_invoking_an_alternate_backend():
    run = MagicMock(
        side_effect=wifi_bgscan.subprocess.TimeoutExpired(
            ["wpa_cli", "-i", "mlan0", "scan"], 30
        )
    )
    with patch.object(wifi_bgscan.subprocess, "run", run):
        assert wifi_bgscan.run_scan_command(
            ["wpa_cli", "-i", "mlan0", "scan"], "wpa_cli"
        ) is False
    run.assert_called_once()


def _write_runtime_config(tmp_path, monkeypatch, *, freq_filter=True, passive=False):
    json_path = tmp_path / "wifi_init_conf.json"
    json_path.write_text(
        json.dumps(
            {
                "mlan0": {
                    "bgscan": {
                        "interval": 45,
                        "ssid_filter": True,
                        "freq_filter": freq_filter,
                        "passive": passive,
                        "emit_roam_hint": True,
                    },
                    "roaming": {
                        "enabled": True,
                        "generate_network_blocks": True,
                        "extra_ssids": ["JsonOnly"],
                    },
                }
            }
        )
    )
    monkeypatch.setattr(wifi_bgscan, "WIFI_INIT_CONF_JSON", str(json_path))
    conf = tmp_path / "wpa.conf"
    conf.write_text(
        """\
freq_list=5180 5200
network={
    ssid="Base"
    freq_list=5180 5200
}
network={
    ssid="Office"
    freq_list=5180 5200
}
"""
    )
    return str(conf)


def _write_mode_b_config(tmp_path, monkeypatch, *, ssid_filter=True, extras=None,
                         passive=False, extra_in_roam_scan=None):
    json_path = tmp_path / "wifi_init_conf.json"
    json_path.write_text(json.dumps({
        "mlan0": {
            "bgscan": {"ssid_filter": ssid_filter, "passive": passive},
            "roaming": {
                "generate_network_blocks": False,
                "extra_ssids": ["LiveJsonMustNotWin"],
                **({"extra_ssids_in_roam_scan": extra_in_roam_scan}
                   if extra_in_roam_scan is not None else {}),
            },
        }
    }))
    monkeypatch.setattr(wifi_bgscan, "WIFI_INIT_CONF_JSON", str(json_path))
    conf = tmp_path / "wpa.conf"
    conf.write_text('freq_list=5180 5200\nnetwork={\n    ssid="Base"\n}\n')
    policy = {"generate_network_blocks": False, "extra_ssids": extras or []}
    return str(conf), policy


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
@pytest.mark.parametrize("extra_in_roam_scan", [None, False])
def test_mode_b_uses_boot_extras_without_generating_network_blocks(
    tmp_path, monkeypatch, backend, extra_in_roam_scan
):
    conf, policy = _write_mode_b_config(
        tmp_path, monkeypatch, extras=["Office", "Guest"],
        extra_in_roam_scan=extra_in_roam_scan,
    )

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, boot_policy=policy)

    if backend == "iw":
        assert cmd[cmd.index("ssid") + 1:] == ["Base", "Office", "Guest"]
    else:
        assert [cmd[i + 1] for i, part in enumerate(cmd[:-1]) if part == "ssid"] == [
            ssid.encode().hex() for ssid in ("Base", "Office", "Guest")
        ]
    assert Path(conf).read_text().count("network={") == 1


def test_mode_b_boot_extras_survive_missing_live_json(tmp_path, monkeypatch):
    conf, policy = _write_mode_b_config(tmp_path, monkeypatch, extras=["Office"])
    monkeypatch.setattr(
        wifi_bgscan, "WIFI_INIT_CONF_JSON", str(tmp_path / "missing.json")
    )

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, "iw", boot_policy=policy)

    assert cmd[cmd.index("ssid") + 1:] == ["Base", "Office"]


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_mode_b_unfiltered_scan_keeps_broad_discovery_and_probes_extras(
    tmp_path, monkeypatch, backend
):
    conf, policy = _write_mode_b_config(
        tmp_path, monkeypatch, ssid_filter=False, extras=["Office"]
    )

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, boot_policy=policy)

    if backend == "iw":
        assert cmd[cmd.index("ssid") + 1:] == ["", "Base", "Office"]
    else:
        assert [cmd[i + 1] for i, token in enumerate(cmd[:-1]) if token == "ssid"] == [
            "",
            "Base".encode().hex(),
            "Office".encode().hex()
        ]


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_mode_a_unfiltered_extra_probe_command_is_unchanged(
    tmp_path, monkeypatch, backend
):
    conf, policy = _write_mode_b_config(
        tmp_path, monkeypatch, ssid_filter=False, extras=["Office"]
    )
    policy["generate_network_blocks"] = True

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, boot_policy=policy)

    if backend == "iw":
        assert cmd[cmd.index("ssid") + 1:] == ["", "Office"]
    else:
        assert [cmd[i + 1] for i, token in enumerate(cmd[:-1]) if token == "ssid"] == [
            "Office".encode().hex()
        ]


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_mode_b_unfiltered_probe_cap_preserves_wildcard_and_base(
    tmp_path, monkeypatch, backend
):
    conf, policy = _write_mode_b_config(
        tmp_path, monkeypatch, ssid_filter=False,
        extras=[f"Office{i}" for i in range(10)],
    )

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, boot_policy=policy)

    if backend == "iw":
        probes = cmd[cmd.index("ssid") + 1:]
    else:
        probes = [cmd[i + 1] for i, token in enumerate(cmd[:-1]) if token == "ssid"]
        probes = [bytes.fromhex(probe).decode() for probe in probes]
    assert probes[:2] == ["", "Base"]
    assert len(probes) == wifi_bgscan.MAX_SCAN_SSIDS


def test_mode_b_native_passive_keeps_existing_no_probe_contract(
    tmp_path, monkeypatch
):
    conf, policy = _write_mode_b_config(
        tmp_path, monkeypatch, extras=["Office"], passive=True
    )

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, "wpa_cli", boot_policy=policy)

    assert "passive=1" in cmd
    assert "ssid" not in cmd


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
@pytest.mark.parametrize("ssid_filter", [True, False])
def test_mode_b_empty_extras_preserve_scan_command(
    tmp_path, monkeypatch, backend, ssid_filter
):
    conf, policy = _write_mode_b_config(
        tmp_path, monkeypatch, ssid_filter=ssid_filter
    )

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, boot_policy=policy)

    if backend == "iw":
        expected = ["iw", "mlan0", "scan", "freq", "5180", "5200"]
        if ssid_filter:
            expected += ["ssid", "Base"]
    else:
        expected = ["wpa_cli", "-i", "mlan0", "scan", "freq=5180,5200"]
        if ssid_filter:
            expected += ["ssid", "Base".encode().hex()]
    assert cmd == expected


def test_build_request_uses_passed_backend_not_reloadable_owner(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)

    cmd, interval, emit_hint = wifi_bgscan.build_scan_request(conf, "wpa_cli")

    assert cmd[:4] == ["wpa_cli", "-i", wifi_bgscan.IFACE, "scan"]
    assert interval == 45
    assert emit_hint is False
    assert "TYPE=ONLY" not in cmd


def test_build_request_uses_common_freq_even_when_legacy_filter_is_false(
    tmp_path, monkeypatch
):
    conf = _write_runtime_config(tmp_path, monkeypatch, freq_filter=False)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, "iw")

    assert cmd[:3] == ["iw", wifi_bgscan.IFACE, "scan"]
    assert cmd[cmd.index("freq") + 1 : cmd.index("ssid")] == ["5180", "5200"]


def test_build_request_passive_json_mode_a_is_forced_to_ordered_active_iw(
    tmp_path, monkeypatch
):
    conf = _write_runtime_config(tmp_path, monkeypatch, passive=True)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, "iw")

    assert cmd == [
        "iw", "mlan0", "scan", "freq", "5180", "5200",
        "ssid", "Base", "Office", "JsonOnly",
    ]
    assert "passive" not in cmd


def test_native_request_combines_conf_and_json_ssids_in_order(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, "wpa_cli")

    ssids = [cmd[i + 1] for i, token in enumerate(cmd[:-1]) if token == "ssid"]
    assert ssids == [name.encode().hex() for name in ("Base", "Office", "JsonOnly")]


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_generated_extra_and_boot_snapshot_overlap_is_one_probe(
    tmp_path, monkeypatch, backend
):
    conf = Path(_write_runtime_config(tmp_path, monkeypatch))
    conf.write_text(
        """\
freq_list=5180 5200
network={
    ssid="Base"
}
# >>> wifi_extra_ssid auto-generated (do not edit) >>>
network={
    ssid=4f6666696365
}
# <<< wifi_extra_ssid auto-generated <<<
"""
    )
    boot_policy = {
        "generate_network_blocks": True,
        "extra_ssids": ["Office"],
    }

    cmd, _, _ = wifi_bgscan.build_scan_request(
        str(conf), backend, boot_policy=boot_policy
    )

    if backend == "iw":
        probes = cmd[cmd.index("ssid") + 1 :]
    else:
        probes = [cmd[i + 1] for i, token in enumerate(cmd[:-1]) if token == "ssid"]
        probes = [bytes.fromhex(probe).decode("utf-8") for probe in probes]
    assert probes == ["Base", "Office"]


@pytest.mark.parametrize("extra_ssids", [["Office", "Office"], ["Base"]])
def test_build_request_deduplicates_boot_snapshot_extras(
    tmp_path, monkeypatch, extra_ssids
):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    boot_policy = {
        "generate_network_blocks": True,
        "extra_ssids": extra_ssids,
    }

    cmd, _, _ = wifi_bgscan.build_scan_request(
        conf, "iw", boot_policy=boot_policy
    )

    assert cmd[cmd.index("ssid") + 1 :] == ["Base", "Office"]


def test_periodic_scan_lock_contention_defers_full_interval_without_subprocess(
    tmp_path, monkeypatch
):
    """A busy association transition is a neutral skipped bgscan cycle.

    The scan scheduler must record the attempted time even though no scan was
    issued, so the next loop at +1s does not spin/retry before the configured
    normal interval.  This gives the daemon a deterministic no-wait seam while
    production still uses the real per-interface flock.
    """
    conf = _write_runtime_config(tmp_path, monkeypatch)
    calls = []

    @contextmanager
    def denied_lock(*_args, **_kwargs):
        yield False

    # ``raising=False`` deliberately lets this execute on the pre-Task-10
    # code: it then demonstrates the missing serialization as an iw/wpa scan.
    monkeypatch.setattr(wifi_bgscan, "scan_transition_lock", denied_lock, raising=False)
    monkeypatch.setattr(wifi_bgscan.os.path, "exists", lambda _path: True)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_running", lambda _iface: True)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_connected", lambda _iface: calls.append("connected") or True)
    monkeypatch.setattr(wifi_bgscan, "get_flag", lambda: False)
    monkeypatch.setattr(wifi_bgscan, "build_scan_request", lambda *_a, **_k: (["iw", "mlan0", "scan"], 60, False))
    run = MagicMock(return_value=True)
    monkeypatch.setattr(wifi_bgscan, "run_scan_command", run)

    now = iter((0, 61, 61, 62))
    last_now = 62

    def fake_time():
        nonlocal last_now
        try:
            last_now = next(now)
        except StopIteration:
            pass
        return last_now

    monkeypatch.setattr(wifi_bgscan.time, "monotonic", fake_time)
    sleep_calls = 0

    def fake_sleep(_seconds):
        nonlocal sleep_calls
        sleep_calls += 1
        if sleep_calls == 3:
            raise RuntimeError("stop periodic loop")

    monkeypatch.setattr(wifi_bgscan.time, "sleep", fake_sleep)

    with pytest.raises(RuntimeError, match="stop periodic loop"):
        wifi_bgscan.periodic_scan(conf, "iw", {})

    assert run.call_count == 0, "contention must not issue a scan subprocess"
    assert calls == ["connected"], "the +1s loop must be deferred until interval"


# #580: moal survey 는 마지막 스캔 표에 운용 채널이 있을 때만 [in use] 행을 만든다. 연결 중이면 운용 주파수를
# conf 목록에 더해, 실행 설정이 conf 와 갈라져도 bgscan 이 그 행을 지우지 않게 한다.
def _freq_args(cmd):
    if cmd[0] == "iw":
        return cmd[cmd.index("freq") + 1 : cmd.index("ssid")] if "freq" in cmd else []
    freq = [part for part in cmd if part.startswith("freq=")]
    return freq[0][len("freq="):].split(",") if freq else []


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_operating_freq_outside_conf_list_is_scanned_first(tmp_path, monkeypatch, backend):
    conf = _write_runtime_config(tmp_path, monkeypatch)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, operating_freq="5240")

    assert _freq_args(cmd) == ["5240", "5180", "5200"]


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_operating_freq_inside_conf_list_keeps_the_list(tmp_path, monkeypatch, backend):
    conf = _write_runtime_config(tmp_path, monkeypatch)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, operating_freq="5200")

    assert _freq_args(cmd) == ["5180", "5200"]


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_operating_freq_does_not_narrow_an_all_band_scan(tmp_path, monkeypatch, backend):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    Path(conf).write_text('network={\n    ssid="Base"\n}\n')

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, operating_freq="5240")

    assert _freq_args(cmd) == []


def test_is_wpa_connected_records_operating_freq_only_when_completed(monkeypatch):
    monkeypatch.setattr(wifi_bgscan, "_LAST_WPA_FREQ", None)
    with patch.object(wifi_bgscan.subprocess, "run",
                      return_value=_Run(0, "freq=5240\nssid=Live\nwpa_state=COMPLETED\n")):
        assert wifi_bgscan.is_wpa_connected("mlan0") is True
    assert wifi_bgscan._LAST_WPA_FREQ == "5240"

    with patch.object(wifi_bgscan.subprocess, "run",
                      return_value=_Run(0, "freq=5240\nwpa_state=SCANNING\n")):
        assert wifi_bgscan.is_wpa_connected("mlan0") is False
    assert wifi_bgscan._LAST_WPA_FREQ is None


def test_periodic_scan_passes_the_connected_freq_to_the_request(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    built = []

    @contextmanager
    def denied_lock(*_args, **_kwargs):
        yield False

    def connected(_iface):
        wifi_bgscan._LAST_WPA_FREQ = "5240"
        return True

    def build(*_args, **kwargs):
        built.append(kwargs.get("operating_freq"))
        return ["iw", "mlan0", "scan"], 60, False

    monkeypatch.setattr(wifi_bgscan, "_LAST_WPA_FREQ", None)
    monkeypatch.setattr(wifi_bgscan, "scan_transition_lock", denied_lock)
    monkeypatch.setattr(wifi_bgscan.os.path, "exists", lambda _path: True)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_running", lambda _iface: True)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_connected", connected)
    monkeypatch.setattr(wifi_bgscan, "get_flag", lambda: False)
    monkeypatch.setattr(wifi_bgscan, "build_scan_request", build)
    monkeypatch.setattr(wifi_bgscan, "run_scan_command", MagicMock(return_value=True))
    now = iter((0, 61, 61, 62))
    last_now = 62

    def fake_time():
        nonlocal last_now
        try:
            last_now = next(now)
        except StopIteration:
            pass
        return last_now

    monkeypatch.setattr(wifi_bgscan.time, "monotonic", fake_time)
    sleep_calls = 0

    def fake_sleep(_seconds):
        nonlocal sleep_calls
        sleep_calls += 1
        if sleep_calls == 3:
            raise RuntimeError("stop periodic loop")

    monkeypatch.setattr(wifi_bgscan.time, "sleep", fake_sleep)

    with pytest.raises(RuntimeError, match="stop periodic loop"):
        wifi_bgscan.periodic_scan(conf, "iw", {})

    assert built == [None, "5240"], "the start-up build has no link; the cycle build uses the recorded freq"


def test_operating_freq_warning_repeats_only_when_the_combination_changes(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    log = MagicMock()
    monkeypatch.setattr(wifi_bgscan, "logger", log)
    monkeypatch.setattr(wifi_bgscan, "_OPERATING_FREQ_WARNED_FOR", None)

    def warns():
        return sum(1 for c in log.message.call_args_list
                   if c.args[0] == "warn" and "operating freq" in c.args[1])

    for freq in ("5240", "5240", "5500", "5500"):
        wifi_bgscan.build_scan_request(conf, "iw", operating_freq=freq)

    assert warns() == 2


# #583: 실행 중 wpa 설정이 conf 파일과 갈라져도(wifi connect --no-save) 연결 중인 네트워크를 스캔한다.
# SSID 는 두 backend 모두 conf 기본 SSID 와 같은 조건으로 probe 하고, 주파수는 wpa_cli backend 만 연결
# network 의 실행 중 freq_list 를 더한다(iw 는 wifi_roam 이 conf freq_list 채널 후보만 받는다).
def _probe_args(cmd):
    if cmd[0] == "iw":
        return cmd[cmd.index("ssid") + 1:] if "ssid" in cmd else []
    return [bytes.fromhex(cmd[i + 1]).decode("utf-8")
            for i, token in enumerate(cmd[:-1]) if token == "ssid"]


def test_is_wpa_connected_records_connected_ssid_and_network_id(monkeypatch):
    monkeypatch.setattr(wifi_bgscan, "_LAST_WPA_SSID", None)
    monkeypatch.setattr(wifi_bgscan, "_LAST_WPA_NETWORK_ID", None)
    status = "freq=5240\n" + r'ssid= Caf\xc3\xa9 \"Q\"' + "\nid=1\nid_str=home\nwpa_state=COMPLETED\n"
    with patch.object(wifi_bgscan.subprocess, "run", return_value=_Run(0, status)):
        assert wifi_bgscan.is_wpa_connected("mlan0") is True
    assert wifi_bgscan._LAST_WPA_SSID == ' Café "Q"', "printf_encode is decoded; edge spaces are identity"
    assert wifi_bgscan._LAST_WPA_NETWORK_ID == "1", "id_str= must not be read as id="

    with patch.object(wifi_bgscan.subprocess, "run",
                      return_value=_Run(0, "ssid=Live\nid=1\nwpa_state=SCANNING\n")):
        assert wifi_bgscan.is_wpa_connected("mlan0") is False
    assert wifi_bgscan._LAST_WPA_SSID is None
    assert wifi_bgscan._LAST_WPA_NETWORK_ID is None

    with patch.object(wifi_bgscan.subprocess, "run",
                      return_value=_Run(0, "ssid=bad\\q\nid=2\nwpa_state=COMPLETED\n")):
        assert wifi_bgscan.is_wpa_connected("mlan0") is True
    assert wifi_bgscan._LAST_WPA_SSID is None, "an undecodable SSID falls back to the conf SSIDs"
    assert wifi_bgscan._LAST_WPA_NETWORK_ID == "2"


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_connected_ssid_missing_from_conf_is_probed_after_the_base_ssid(tmp_path, monkeypatch, backend):
    conf = _write_runtime_config(tmp_path, monkeypatch)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, live_ssid="Live")

    assert _probe_args(cmd) == ["Base", "Live", "Office", "JsonOnly"]


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
@pytest.mark.parametrize("live", [None, "Base", "Office", "JsonOnly"])
def test_matching_running_config_keeps_the_command_byte_identical(tmp_path, monkeypatch, backend, live):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    plain, _, _ = wifi_bgscan.build_scan_request(conf, backend)

    cmd, _, _ = wifi_bgscan.build_scan_request(
        conf, backend, operating_freq="5200", live_ssid=live, running_freqs=["5180", "5200"]
    )

    assert cmd == plain


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_connected_ssid_is_not_probed_when_the_base_ssid_is_not(tmp_path, monkeypatch, backend):
    json_path = tmp_path / "wifi_init_conf.json"
    json_path.write_text(json.dumps({"mlan0": {
        "bgscan": {"ssid_filter": False, "passive": False},
        "roaming": {"generate_network_blocks": True, "extra_ssids": []},
    }}))
    monkeypatch.setattr(wifi_bgscan, "WIFI_INIT_CONF_JSON", str(json_path))
    conf = tmp_path / "wpa.conf"
    conf.write_text('freq_list=5180 5200\nnetwork={\n    ssid="Base"\n}\n')
    plain, _, _ = wifi_bgscan.build_scan_request(str(conf), backend)

    cmd, _, _ = wifi_bgscan.build_scan_request(str(conf), backend, live_ssid="Live")

    assert cmd == plain
    assert "ssid" not in cmd, "a directed token would drop the wildcard broad scan"


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_connected_ssid_is_not_probed_when_conf_has_no_base_ssid(tmp_path, monkeypatch, backend):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    Path(conf).write_text("freq_list=5180 5200\n")
    plain, _, _ = wifi_bgscan.build_scan_request(conf, backend)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, live_ssid="Live")

    assert cmd == plain, "same condition as the base SSID probe: no base, no directed live probe"
    assert "Live" not in _probe_args(cmd)

@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_mode_b_unfiltered_probes_the_connected_ssid_after_the_base(tmp_path, monkeypatch, backend):
    conf, policy = _write_mode_b_config(tmp_path, monkeypatch, ssid_filter=False, extras=["Office"])

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, boot_policy=policy, live_ssid="Live")

    assert _probe_args(cmd) == ["", "Base", "Live", "Office"]


def test_connected_ssid_leaves_the_native_passive_scan_unchanged(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch, passive=True)
    plain, _, _ = wifi_bgscan.build_scan_request(conf, "wpa_cli")

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, "wpa_cli", live_ssid="Live")

    assert cmd == plain
    assert "passive=1" in cmd


def _live_ssid_warnings(log):
    return [c.args[1] for c in log.message.call_args_list
            if c.args[0] == "warn" and "connected SSID" in c.args[1]]


def _no_base_config(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    Path(conf).write_text("freq_list=5180 5200\n")
    return conf, None


def _unfiltered_config(tmp_path, monkeypatch):
    json_path = tmp_path / "wifi_init_conf.json"
    json_path.write_text(json.dumps({"mlan0": {
        "bgscan": {"ssid_filter": False, "passive": False},
        "roaming": {"generate_network_blocks": True, "extra_ssids": []},
    }}))
    monkeypatch.setattr(wifi_bgscan, "WIFI_INIT_CONF_JSON", str(json_path))
    conf = tmp_path / "wpa.conf"
    conf.write_text('freq_list=5180 5200\nnetwork={\n    ssid="Base"\n}\n')
    return str(conf), None


_LIVE_WARNING_CASES = {
    "active": lambda t, m: (_write_runtime_config(t, m), None),
    "mode_b_unfiltered": lambda t, m: _write_mode_b_config(t, m, ssid_filter=False, extras=["Office"]),
    "native_passive": lambda t, m: (_write_runtime_config(t, m, passive=True), None),
    "unfiltered": _unfiltered_config,
    "no_base_ssid": _no_base_config,
}


# #583 리뷰(Tribunal A-R1-001·Claude #1): 연결 SSID 경고가 probe 하지 않는 구성에서도 "probing it" 이라고 쓰면
# hidden SSID 추적을 반대로 안내한다. 문구는 만든 명령이 실제로 그 SSID 를 probe 하는지와 같아야 한다.
@pytest.mark.parametrize("backend,case,probed", [
    ("iw", "active", True),
    ("wpa_cli", "active", True),
    ("iw", "mode_b_unfiltered", True),
    ("wpa_cli", "mode_b_unfiltered", True),
    ("iw", "native_passive", True),
    ("wpa_cli", "native_passive", False),
    ("iw", "unfiltered", False),
    ("wpa_cli", "unfiltered", False),
    ("iw", "no_base_ssid", False),
    ("wpa_cli", "no_base_ssid", False),
])
def test_connected_ssid_warning_matches_the_built_command(tmp_path, monkeypatch, backend, case, probed):
    conf, policy = _LIVE_WARNING_CASES[case](tmp_path, monkeypatch)
    log = MagicMock()
    monkeypatch.setattr(wifi_bgscan, "logger", log)
    monkeypatch.setattr(wifi_bgscan, "_LIVE_SSID_WARNED_FOR", None)

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, backend, boot_policy=policy, live_ssid="Live")

    assert ("Live" in _probe_args(cmd)) is probed
    warnings = _live_ssid_warnings(log)
    assert len(warnings) == 1, "a diverged connected SSID is reported either way"
    assert ("probing it with the conf SSID" in warnings[0]) is probed
    assert ("does not probe it" in warnings[0]) is not probed


def test_connected_ssid_warning_repeats_only_when_the_probe_outcome_changes(tmp_path, monkeypatch):
    log = MagicMock()
    monkeypatch.setattr(wifi_bgscan, "logger", log)
    monkeypatch.setattr(wifi_bgscan, "_LIVE_SSID_WARNED_FOR", None)

    for passive in (True, True, False, False):
        conf = _write_runtime_config(tmp_path, monkeypatch, passive=passive)
        wifi_bgscan.build_scan_request(conf, "wpa_cli", live_ssid="Live")

    warnings = _live_ssid_warnings(log)
    assert len(warnings) == 2
    assert "does not probe it" in warnings[0] and "probing it with the conf SSID" in warnings[1]


def test_wpa_cli_scans_running_network_freqs_missing_from_conf_first(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)

    cmd, _, _ = wifi_bgscan.build_scan_request(
        conf, "wpa_cli", operating_freq="5240", running_freqs=["5240", "5260", "5200"]
    )

    assert _freq_args(cmd) == ["5240", "5260", "5180", "5200"]


def test_iw_keeps_conf_plus_operating_freq_and_ignores_running_freqs(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)

    cmd, _, _ = wifi_bgscan.build_scan_request(
        conf, "iw", operating_freq="5240", running_freqs=["5240", "5260"]
    )

    assert _freq_args(cmd) == ["5240", "5180", "5200"]


def test_running_freqs_do_not_narrow_an_all_band_scan(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    Path(conf).write_text('network={\n    ssid="Base"\n}\n')

    cmd, _, _ = wifi_bgscan.build_scan_request(conf, "wpa_cli", running_freqs=["5240"])

    assert _freq_args(cmd) == []


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
@pytest.mark.parametrize("break_conf", ["duplicate_ssid", "missing_file"])
def test_reload_failure_rebuilds_from_the_last_good_conf_with_the_current_link(
    tmp_path, monkeypatch, backend, break_conf
):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    log = MagicMock()
    monkeypatch.setattr(wifi_bgscan, "logger", log)
    first, _, _ = wifi_bgscan.build_scan_request(conf, backend, operating_freq="5200")
    assert _freq_args(first) == ["5180", "5200"]
    if break_conf == "duplicate_ssid":
        Path(conf).write_text('network={\n    ssid="Base"\n}\nnetwork={\n    ssid="Base"\n}\n')
    else:
        Path(conf).unlink()

    cmd, interval, _ = wifi_bgscan.build_scan_request(
        conf, backend, operating_freq="5240", live_ssid="Live"
    )

    assert _freq_args(cmd) == ["5240", "5180", "5200"], "the moved operating freq is scanned"
    assert _probe_args(cmd) == ["Base", "Live", "Office", "JsonOnly"]
    assert interval == 45
    assert any(c.args[0] == "err" and "using the last good conf" in c.args[1]
               for c in log.message.call_args_list)


def test_reload_failure_without_a_good_conf_for_that_path_still_raises(tmp_path, monkeypatch):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    wifi_bgscan.build_scan_request(conf, "iw")

    with pytest.raises(OSError):
        wifi_bgscan.build_scan_request(str(tmp_path / "other.conf"), "iw", operating_freq="5240")


@pytest.mark.parametrize("stdout, rc, expected", [
    ("5240 5260 5240\n", 0, ["5240", "5260"]),
    ("FAIL\n", 0, []),
    ("\n", 0, []),
    ("5240\n", 1, []),
])
def test_read_running_network_freqs_parses_only_a_clean_reply(stdout, rc, expected):
    with patch.object(wifi_bgscan.subprocess, "run", return_value=_Run(rc, stdout)) as run:
        assert wifi_bgscan.read_running_network_freqs("mlan0", "1") == expected
    assert run.call_args.args[0] == ["wpa_cli", "-i", "mlan0", "get_network", "1", "freq_list"]


def test_read_running_network_freqs_without_an_id_or_on_os_error_is_empty():
    with patch.object(wifi_bgscan.subprocess, "run") as run:
        assert wifi_bgscan.read_running_network_freqs("mlan0", None) == []
    run.assert_not_called()

    with patch.object(wifi_bgscan.subprocess, "run", side_effect=OSError("no wpa_cli")):
        assert wifi_bgscan.read_running_network_freqs("mlan0", "1") == []


@pytest.mark.parametrize("backend", ["iw", "wpa_cli"])
def test_periodic_scan_passes_the_running_link_to_the_request(tmp_path, monkeypatch, backend):
    conf = _write_runtime_config(tmp_path, monkeypatch)
    built = []
    reads = []

    @contextmanager
    def denied_lock(*_args, **_kwargs):
        yield False

    def connected(_iface):
        wifi_bgscan._LAST_WPA_FREQ = "5240"
        wifi_bgscan._LAST_WPA_SSID = "Live"
        wifi_bgscan._LAST_WPA_NETWORK_ID = "1"
        return True

    def read_freqs(iface, network_id):
        reads.append((iface, network_id))
        return ["5260"]

    def build(*_args, **kwargs):
        built.append(kwargs)
        return ["iw", "mlan0", "scan"], 60, False

    for name in ("_LAST_WPA_FREQ", "_LAST_WPA_SSID", "_LAST_WPA_NETWORK_ID"):
        monkeypatch.setattr(wifi_bgscan, name, None)
    monkeypatch.setattr(wifi_bgscan, "scan_transition_lock", denied_lock)
    monkeypatch.setattr(wifi_bgscan.os.path, "exists", lambda _path: True)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_running", lambda _iface: True)
    monkeypatch.setattr(wifi_bgscan, "is_wpa_connected", connected)
    monkeypatch.setattr(wifi_bgscan, "read_running_network_freqs", read_freqs)
    monkeypatch.setattr(wifi_bgscan, "get_flag", lambda: False)
    monkeypatch.setattr(wifi_bgscan, "build_scan_request", build)
    monkeypatch.setattr(wifi_bgscan, "run_scan_command", MagicMock(return_value=True))
    now = iter((0, 61, 61, 62))
    last_now = 62

    def fake_time():
        nonlocal last_now
        try:
            last_now = next(now)
        except StopIteration:
            pass
        return last_now

    monkeypatch.setattr(wifi_bgscan.time, "monotonic", fake_time)
    sleep_calls = 0

    def fake_sleep(_seconds):
        nonlocal sleep_calls
        sleep_calls += 1
        if sleep_calls == 3:
            raise RuntimeError("stop periodic loop")

    monkeypatch.setattr(wifi_bgscan.time, "sleep", fake_sleep)

    with pytest.raises(RuntimeError, match="stop periodic loop"):
        wifi_bgscan.periodic_scan(conf, backend, {})

    assert len(built) == 2
    cycle = built[1]
    assert (cycle["operating_freq"], cycle["live_ssid"]) == ("5240", "Live")
    if backend == "wpa_cli":
        assert reads == [("mlan0", "1")]
        assert cycle["running_freqs"] == ["5260"]
    else:
        assert reads == [], "iw does not read the running freq_list"
        assert cycle["running_freqs"] is None
