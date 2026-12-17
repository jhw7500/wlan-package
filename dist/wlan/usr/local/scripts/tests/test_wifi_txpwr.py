"""#574: wifi txpwr CLI with temporary firmware paths and no radio access."""
import fcntl
import json
import os
from pathlib import Path
import subprocess

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
HELPER = "txpower_family_set.sh"


def executable(path, body):
    path.write_text("#!/bin/bash\n" + body + "\n")
    path.chmod(0o755)


@pytest.fixture
def wifi(tmp_path):
    scripts = tmp_path / "scripts"
    firmware = tmp_path / "firmware"
    bin_dir = tmp_path / "bin"
    for directory in (scripts, firmware, bin_dir):
        directory.mkdir()
    # Mirror the installed symlink and redirect all firmware copies and backups.
    source = (SCRIPTS / "wifi.sh").read_text()
    script = scripts / "wifi.sh"
    script.write_text(source.replace("/lib/firmware/cts", str(firmware))
                      .replace("/usr/local/scripts", str(scripts)))
    for lib in ("wifi_init_config_lib.sh", "wifi_fw_config_lib.sh", "wifi_connect_fallback_lib.sh"):
        (scripts / lib).symlink_to(SCRIPTS / lib)
    (bin_dir / "wifi").symlink_to(script)
    for name in ("sync", "logger", "systemctl"):
        executable(bin_dir / name, "exit 0")
    executable(bin_dir / "install", """if [[ $1 == -o && $3 == -g ]]; then shift 4; fi
exec /usr/bin/install "$@"
""")
    executable(bin_dir / "mlanutl", r"""printf '%s\t' "$@" >> "$CALLS"
printf '\n' >> "$CALLS"
""")
    executable(bin_dir / "iw", 'echo "tx bitrate: 33.3 MBit/s 20MHz HE-MCS 3 HE-NSS 1"')
    executable(scripts / HELPER, 'printf "%s\\n" "$@" > "$ARGS"\nexit "$HELPER_RC"')
    conf = tmp_path / "wifi.json"
    conf.write_text(json.dumps({"global": {"TXPWRLIMIT_PATH": "global.conf"},
                                "mlan0": {"TXPWRLIMIT_PATH": "keep.conf"}, "mlan1": {}}))

    def run(*args, rc=0):
        env = dict(os.environ, PATH=f"{bin_dir}:/usr/bin:/bin", WIFI_INIT_CONF_JSON=str(conf),
                   WIFI_RUN_DIR=str(tmp_path), TXPOWER_STATE_DIR=str(tmp_path),
                   MLANUTL=str(bin_dir / "mlanutl"), IW=str(bin_dir / "iw"),
                   CALLS=str(tmp_path / "calls"), ARGS=str(tmp_path / "args"), HELPER_RC=str(rc))
        return subprocess.run(["bash", str(bin_dir / "wifi"), *args], cwd=tmp_path,
                              env=env, text=True, capture_output=True, timeout=10)
    return run


@pytest.mark.parametrize("value,suffix", [
    ("no", None), ("0", None), ("default", ""), ("1", ""), ("low", "_low"),
    ("2", "_low"), ("test", "_org"), ("3", "_org"), ("custom file.conf", "custom"),
])
def test_interface_profile_applies_and_persists(wifi, tmp_path, value, suffix):
    firmware = tmp_path / "firmware"
    if suffix == "custom":
        (tmp_path / value).write_text("profile")
        target = firmware / value
    elif suffix is not None:
        target = firmware / f"txpwrlimit_cfg_9098{suffix}.conf"
        target.write_text("profile")
    else:
        target = None

    result = wifi("0", "txpwr", value)
    assert result.returncode == 0, result.stderr
    config = json.loads((tmp_path / "wifi.json").read_text())
    assert config["global"]["TXPWRLIMIT_PATH"] == "global.conf"
    assert config["mlan0"]["TXPWRLIMIT_PATH"] == (str(target) if target else "none")
    assert not (tmp_path / "args").exists()
    if target is None:
        assert not (tmp_path / "calls").exists()
    else:
        assert target.read_text() == Path(f"{target}.bak").read_text() == "profile"
        groups = ["2g_cfg_set"] + [f"5g_cfg_set_sub{i}" for i in range(4)]
        calls = (tmp_path / "calls").read_text().splitlines()
        assert calls == [f"mlan0\thostcmd\t{target}\ttxpwrlimit_{group}\t" for group in groups]


@pytest.mark.parametrize("iface,args,expected", [
    ("0", ["set", "10"], ["-i", "mlan0", "-p", "10", "--current"]),
    ("1", ["set", "2"], ["-i", "mlan1", "-p", "2", "--current"]),
    ("0", ["set", "10", "--current"], ["-i", "mlan0", "-p", "10", "--current"]),
    ("mlan1", ["set", "-2", "ht"], ["-i", "mlan1", "-p", "-2", "ht"]),
    ("1", ["status"], ["-i", "mlan1", "--status"]),
    ("mlan0", ["auto"], ["-i", "mlan0", "--auto"]),
    *[("0", ["set", "2", phy], ["-i", "mlan0", "-p", "2", phy])
      for phy in ("legacy", "vht", "he", "all")],
])
@pytest.mark.parametrize("rc", [0, 23])
def test_runtime_command_forwards_args_and_status(wifi, tmp_path, iface, args, expected, rc):
    before = (tmp_path / "wifi.json").read_bytes()
    result = wifi(iface, "txpwr", *args, rc=rc)
    assert result.returncode == rc, result.stderr
    assert (tmp_path / "args").read_text().splitlines() == expected
    assert not (tmp_path / "calls").exists()
    assert (tmp_path / "wifi.json").read_bytes() == before


@pytest.mark.parametrize("args", [
    ["0", "txpwr", "set"], ["0", "txpwr", "set", "1.5"],
    ["0", "txpwr", "set", "10", ""], ["0", "txpwr", "set", "10", "currnt"],
    ["0", "txpwr", "set", "1.5", "he"], ["0", "txpwr", "set", "10", "--auto"],
    ["0", "txpwr", "set", "10", "he", "--current"], ["1", "txpwr", "status", "low"],
    ["1", "txpwr", "auto", "--status"], ["eth0", "txpwr", "auto"],
    ["2", "txpwr", "set", "10", "he"], ["txpwr", "set", "10", "he"],
])
def test_invalid_request_cannot_reset_power(wifi, tmp_path, args):
    before = (tmp_path / "wifi.json").read_bytes()
    assert wifi(*args).returncode != 0
    assert not (tmp_path / "args").exists()
    assert not (tmp_path / "calls").exists()
    assert (tmp_path / "wifi.json").read_bytes() == before


def test_only_status_bypasses_change_lock(wifi, tmp_path):
    with (tmp_path / "mlan0.change.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        assert wifi("0", "txpwr", "set", "10", "he").returncode == 6
        assert wifi("0", "txpwr", "auto").returncode == 6
        assert not (tmp_path / "args").exists()
        assert wifi("0", "txpwr", "status").returncode == 0
        assert (tmp_path / "args").read_text().splitlines() == ["-i", "mlan0", "--status"]


def test_help_has_runtime_examples(wifi):
    out = wifi("help").stdout
    assert "wifi 0 txpwr set 10" in [line.split("#")[0].strip() for line in out.splitlines()]
    for example in ("dBm", "wifi 0 txpwr set 10 --current", "wifi 0 txpwr set 10 he",
                    "wifi 0 txpwr status", "wifi 0 txpwr auto"):
        assert example in out


@pytest.mark.parametrize("target", [(), ("--current",)])
def test_real_helper_with_fake_link_and_driver(wifi, tmp_path, target):
    helper = tmp_path / "scripts" / HELPER
    helper.unlink()
    helper.symlink_to(SCRIPTS / HELPER)
    result = wifi("0", "txpwr", "set", "10", *target)
    assert result.returncode == 0, result.stderr
    calls = (tmp_path / "calls").read_text().splitlines()
    assert calls == ["mlan0\ttxpowercfg\t0xFF\t"] + [
        f"mlan0\ttxpowercfg\t9\t{rate}\t10\t" for rate in range(12)]
    status = wifi("0", "txpwr", "status")
    assert status.returncode == 0 and "rate 11: 10 dBm" in status.stdout

    # A lost association must not reset the previous manual setting.
    state = tmp_path / "txpower_family_set.mlan0.state"
    before = state.read_bytes()
    driver_log = (tmp_path / "calls").read_bytes()
    executable(tmp_path / "bin" / "iw", 'echo "Not connected."')
    assert wifi("0", "txpwr", "set", "5", *target).returncode != 0
    assert (tmp_path / "calls").read_bytes() == driver_log
    assert state.read_bytes() == before

    assert wifi("0", "txpwr", "auto").returncode == 0
    assert "mode auto-requested" in state.read_text()
