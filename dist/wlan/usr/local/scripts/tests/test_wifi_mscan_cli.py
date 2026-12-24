"""`wifi <if> mscan`(mlanutl setuserscan)의 인자 계약(#634).

핸들러를 실제로 실행하고, PATH 앞의 가짜 `mlanutl` 이 받은 인자를 NUL 로 나눠 적는다.
인자를 통째로 비교하므로 SSID 가 쪼개지거나 펼쳐지면 드러난다.
"""

import fcntl
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPTS_DIR = Path(__file__).resolve().parents[1]
WIFI_SH = SCRIPTS_DIR / "wifi.sh"


class MscanHarness(unittest.TestCase):
    def setUp(self):
        tempdir = tempfile.TemporaryDirectory(prefix="mscan-test-")
        self.addCleanup(tempdir.cleanup)
        self.root = Path(tempdir.name)
        self.bin_dir = self.root / "bin"
        self.run_dir = self.root / "run"
        self.work_dir = self.root / "work"
        for path in (self.bin_dir, self.run_dir, self.work_dir):
            path.mkdir()
        # `*` 가 펼쳐지면 이 파일 이름이 인자에 섞인다.
        (self.work_dir / "expanded-by-the-shell").touch()
        self.calls = self.root / "calls"
        self.events = self.root / "events"
        self._stub("logger", "exit 0")
        self._stub("sync", "exit 0")
        self._stub(
            "wpa_cli",
            'printf "wpa_cli %s\\n" "$*" >> "$MSCAN_EVENTS"\n'
            'case "$*" in *abort_scan) echo "$MSCAN_ABORT_REPLY" ;; *) echo OK ;; esac',
        )
        self._stub(
            "mlanutl",
            'echo mlanutl >> "$MSCAN_EVENTS"\nprintf "%s\\0" "$@" >> "$MSCAN_CALLS"\n'
            'exit "$MSCAN_TOOL_RC"',
        )

    def _stub(self, name, body):
        path = self.bin_dir / name
        path.write_text("#!/bin/bash\n" + body + "\n")
        path.chmod(0o755)

    def mscan(self, *args, iface="0", abort_reply="FAIL", tool_rc=0, **env):
        self.calls.unlink(missing_ok=True)
        self.events.unlink(missing_ok=True)
        merged = dict(os.environ)
        merged.update(
            PATH=f"{self.bin_dir}:{os.environ['PATH']}",
            WIFI_RUN_DIR=str(self.run_dir),
            WPA_CONF_DIR=str(self.root / "conf"),
            MSCAN_CALLS=str(self.calls),
            MSCAN_EVENTS=str(self.events),
            MSCAN_ABORT_REPLY=abort_reply,
            MSCAN_TOOL_RC=str(tool_rc),
            **env,
        )
        return subprocess.run(
            ["bash", str(WIFI_SH), iface, "mscan", *args],
            capture_output=True,
            text=True,
            timeout=20,
            cwd=self.work_dir,
            env=merged,
        )

    def tool_args(self):
        """가짜 mlanutl 이 받은 인자. 한 번도 부르지 않았으면 None."""
        if not self.calls.exists():
            return None
        return self.calls.read_text().split("\0")[:-1]

    def assert_scan(self, args, expected, **kwargs):
        result = self.mscan(*args, **kwargs)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.tool_args(), expected)
        return result

    def assert_refused(self, args, rc=1, **kwargs):
        result = self.mscan(*args, **kwargs)
        self.assertEqual(result.returncode, rc, result.stdout + result.stderr)
        self.assertIsNone(self.tool_args(), "mlanutl 을 불렀다")
        return result


class FullScan(MscanHarness):
    def test_no_argument_scans_every_channel(self):
        self.assert_scan([], ["mlan0", "setuserscan"])

    def test_second_interface(self):
        self.assert_scan([], ["mlan1", "setuserscan"], iface="1")


class DirectedScan(MscanHarness):
    def test_ssid_alone_scans_every_channel(self):
        self.assert_scan(["--ssid", "MyAP"], ["mlan0", "setuserscan", "ssid=MyAP"])

    def test_ssid_with_channel_and_frequency(self):
        self.assert_scan(
            ["--ssid", "MyAP", "36", "5745", "6"],
            ["mlan0", "setuserscan", "ssid=MyAP", "chan=36a,149a,6g"],
        )

    def test_ssid_with_band(self):
        for band, chan in (("5G", "0a"), ("2G", "0g")):
            with self.subTest(band=band):
                self.assert_scan(
                    ["--ssid", "MyAP", band],
                    ["mlan0", "setuserscan", "ssid=MyAP", f"chan={chan}"],
                )

    def test_ssid_reaches_the_tool_as_one_unchanged_argument(self):
        for ssid in (
            "two words",
            "  edge  ",
            "*",
            "a*b?[c]",
            'say "hi"',
            "it's",
            "$HOME `id` \\n",
            "-dash",
            "--ssid",
            "get",
            "5G",
            "chan=1g",
            "한글 이름",
            "x" * 32,
            "가" * 10 + "ab",
        ):
            with self.subTest(ssid=ssid):
                self.assert_scan(
                    ["--ssid", ssid, "36"],
                    ["mlan0", "setuserscan", "ssid=" + ssid, "chan=36a"],
                )

    def test_ssid_the_driver_would_change_is_refused(self):
        # mlanutl 은 32바이트에서 잘라 다른 이름을 찾는다. 글자 수가 아니라 바이트 수다.
        for ssid in ("", "x" * 33, "가" * 11, "line\nbreak", "\x7f"):
            for locale in ("C", "C.UTF-8"):
                with self.subTest(ssid=ssid, locale=locale):
                    result = self.assert_refused(["--ssid", ssid], LC_ALL=locale)
                    self.assertIn("SSID", result.stderr)

    def test_missing_ssid_value_is_refused(self):
        result = self.assert_refused(["--ssid"])
        self.assertIn("--ssid", result.stderr)

    def test_wrong_channels_are_refused_with_an_ssid_too(self):
        for rest in (["5G", "36"], ["36", "5G"], ["abc"], ["get"], ["--ssid", "Other"]):
            with self.subTest(rest=rest):
                self.assert_refused(["--ssid", "MyAP", *rest])


class ScanSerialization(MscanHarness):
    """새 경로도 스캔 잠금을 잡고, 진행 중인 스캔을 취소한 뒤에 스캔한다."""

    PATHS = ([], ["--ssid", "MyAP"], ["--ssid", "MyAP", "5G"], ["36"])

    def test_native_scan_is_aborted_before_the_driver_scan(self):
        for args in self.PATHS:
            with self.subTest(args=args):
                self.assertEqual(self.mscan(*args).returncode, 0)
                self.assertEqual(
                    self.events.read_text().splitlines(),
                    ["wpa_cli -i mlan0 abort_scan", "mlanutl"],
                )

    def test_scan_that_does_not_stop_exits_6(self):
        for args in self.PATHS:
            with self.subTest(args=args):
                self.assert_refused(args, rc=6, abort_reply="OK")

    def test_held_lock_exits_6(self):
        with open(self.run_dir / "mlan0.scan-transition.lock", "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            for args in self.PATHS:
                with self.subTest(args=args):
                    self.assert_refused(args, rc=6, WIFI_SCAN_TRANSITION_LOCK_TIMEOUT="0")
                    self.assertFalse(self.events.exists(), "잠금 없이 스캔을 취소했다")

    def test_tool_failure_is_returned(self):
        for args in self.PATHS:
            with self.subTest(args=args):
                self.assertEqual(self.mscan(*args, tool_rc=3).returncode, 3)


class ExistingForms(MscanHarness):
    """이 변경 전에도 통과하는 시험이다. 전부터 되던 형식을 지킨다."""

    def test_channels_and_frequencies(self):
        result = self.assert_scan(
            ["36", "5745", "2412", "14"], ["mlan0", "setuserscan", "chan=36a,149a,1g,14g"]
        )
        self.assertEqual(
            result.stdout.splitlines(),
            [
                "mscan (setuserscan) chan=36a,149a,1g,14g for mlan0",
                "(results: wifi 0 mscan get)",
            ],
        )

    def test_band_alone(self):
        self.assert_scan(["5G"], ["mlan0", "setuserscan", "chan=0a"])
        self.assert_scan(["2G"], ["mlan0", "setuserscan", "chan=0g"])

    def test_wrong_channels(self):
        for args in (["5G", "36"], ["36", "5G"], ["abc"], ["36", "--ssid", "MyAP"], [""]):
            with self.subTest(args=args):
                self.assert_refused(args)

    def test_get_dumps_the_table_without_a_scan(self):
        self.assert_scan(["get"], ["mlan0", "getscantable"])
        self.assertEqual(self.events.read_text().splitlines(), ["mlanutl"])


class Usage(MscanHarness):
    def test_usage_shows_the_ssid_form(self):
        result = subprocess.run(["bash", str(WIFI_SH)], capture_output=True, text=True, timeout=20)
        lines = [line for line in (result.stdout + result.stderr).splitlines() if "} mscan " in line]
        self.assertEqual(len(lines), 1, lines)
        self.assertIn("--ssid", lines[0])


if __name__ == "__main__":
    unittest.main()
