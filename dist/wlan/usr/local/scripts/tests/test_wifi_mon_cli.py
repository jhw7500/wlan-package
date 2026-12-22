"""`wifi <iface> mon` CLI 분기 (#577) 와 띄어 쓴 옵션 값 전달.

`mon c help` 는 curses 모니터(python3)나 장치 명령 없이 한국어 사용법만 출력하고 0 으로
끝나야 한다. 기존 `mon c [interval]` 호출은 그대로 모니터를 띄워야 한다. 장치·모니터 명령은
호출을 기록하는 PATH 스텁으로 바꿔, 기록 자체로 호출 여부를 판정한다.
"""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS_DIR = Path(__file__).resolve().parents[1]
WIFI_SH = SCRIPTS_DIR / "wifi.sh"
STUBS = ("python3", "mlanutl", "iw", "ip", "tc", "wpa_cli", "systemctl",
         "ethtool", "jq", "logger", "sync")


class WifiMonCliTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.calls = root / "calls.log"
        bindir = root / "bin"
        bindir.mkdir()
        for name in STUBS:
            stub = bindir / name
            stub.write_text(f'#!/bin/bash\necho "{name} $*" >> "{self.calls}"\nexit 0\n')
            stub.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin", LC_ALL="C.UTF-8")

    def run_wifi(self, *args):
        return subprocess.run(["bash", str(WIFI_SH), *args], env=self.env, cwd=self.tmp.name,
                              capture_output=True, text=True, timeout=30)

    def recorded(self):
        if not self.calls.exists():
            return []
        return self.calls.read_text().splitlines()

    def device_calls(self):
        return [c for c in self.recorded() if c.split()[0] not in ("logger", "sync")]

    def test_mon_c_help_prints_korean_manual_without_monitor_or_device(self):
        for args in (("0", "mon", "c", "help"), ("mlan1", "mon", "compact", "help")):
            with self.subTest(args=args):
                if self.calls.exists():
                    self.calls.unlink()
                res = self.run_wifi(*args)
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(self.device_calls(), [])
                out = res.stdout
                for text in ("[화면 순서]", "[Upstream 줄]", "[숫자 대신 나오는 표시]",
                             "[최근 드롭 읽는 법]", "[장애 상세] d 키로 열고, 다시 d 키로 닫는다.",
                             "[카운터를 세는 곳]", "[판독 예시]"):
                    self.assertIn(text, out)
                for text in ("pkt/s", "Mbps", "누적", "초당", "현재값", "wait", "reset",
                             "stale", "n/a", "in last Ns"):
                    self.assertIn(text, out)

    def test_help_explains_counter_locations_and_reading_examples(self):
        out = self.run_wifi("0", "mon", "c", "help").stdout
        for text in ("qdisc dropped :", "P2W err       :", "TX_RETRY      :", "TX_FAIL       :",
                     "두 값을 더하지 않는다", "재시도 뒤 성공할 수", "보드에서는 확인할 수 없다",
                     "1) 송신 PC 는 보내는데 1 Wired RX pkt/s 가 거의 0",
                     "2) Wired RX 는 유지되는데 2 Bridge fwd 가 급감",
                     "3) FW retry/s 가 늘고 qdisc backlog 가 쌓인 뒤 dropped 가 증가",
                     "4) P2W fwd 와 FW tx 가 계속 늘고 큐 드롭은 0 인데 수신 PC 가 멈춤",
                     "Block Ack", "포트 미러", "커널 로그(dmesg)",
                     "카운터 리셋 뒤에는 그때부터 다시 세므로", "읽기 실패 중에는 n/a 다.",
                     "'[Summary Log] hidden: terminal too small, need N rows' 한 줄로 접는다.",
                     "'[Detail] terminal too small' 한 줄만 보이고 debug 를 읽지 않는다.",
                     "d 외의 키는 무시한다."):
            self.assertIn(text, out)

    def test_existing_compact_and_interval_calls_still_start_monitor(self):
        cases = {
            ("0", "mon", "c"): "python3 /usr/local/logger/wifi_link_monitor.py mlan0 --interval 1 --compact",
            ("1", "mon", "c", "2"): "python3 /usr/local/logger/wifi_link_monitor.py mlan1 --interval 2 --compact",
            ("0", "mon"): "python3 /usr/local/logger/wifi_link_monitor.py mlan0 --interval 1",
        }
        for args, expected in cases.items():
            with self.subTest(args=args):
                if self.calls.exists():
                    self.calls.unlink()
                res = self.run_wifi(*args)
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(self.device_calls(), [expected])

    def test_option_value_after_space_is_not_taken_as_interval(self):
        # usage 가 안내하는 `--roam-display N` 처럼 띄어 쓴 값이 갱신 주기로 읽히면 모니터가
        # 값 없는 옵션을 받아 종료 코드 2 로 끝난다.
        base = "python3 /usr/local/logger/wifi_link_monitor.py mlan0 --interval"
        cases = {
            ("c", "--roam-display", "10"): f"{base} 1 --compact --roam-display 10",
            ("c", "--summary-lines", "3"): f"{base} 1 --compact --summary-lines 3",
            ("c", "--ping-lines", "4"): f"{base} 1 --compact --ping-lines 4",
            ("c", "--interval", "2"): f"{base} 1 --compact --interval 2",
            ("--path", "1.json"): f"{base} 1 --path 1.json",
            ("c", "0.5", "--roam-display", "10"): f"{base} 0.5 --compact --roam-display 10",
            ("c", "--roam-display", "10", "0.5"): f"{base} 0.5 --compact --roam-display 10",
            ("c", "--summary-lines", "3", "--roam-display", "10"):
                f"{base} 1 --compact --summary-lines 3 --roam-display 10",
        }
        for args, expected in cases.items():
            with self.subTest(args=args):
                if self.calls.exists():
                    self.calls.unlink()
                self.run_wifi("0", "mon", *args)
                self.assertEqual(self.device_calls(), [expected])

    def test_equals_form_and_missing_value_reach_the_monitor_unchanged(self):
        base = "python3 /usr/local/logger/wifi_link_monitor.py mlan0 --interval"
        cases = {
            ("c", "2", "--roam-display=10"): f"{base} 2 --compact --roam-display=10",
            ("c", "--roam-display"): f"{base} 1 --compact --roam-display",
        }
        for args, expected in cases.items():
            with self.subTest(args=args):
                if self.calls.exists():
                    self.calls.unlink()
                self.run_wifi("0", "mon", *args)
                self.assertEqual(self.device_calls(), [expected])

    def test_help_word_elsewhere_is_not_the_offline_manual(self):
        res = self.run_wifi("0", "mon", "c", "help", "2")
        self.assertNotIn("[화면 순서]", res.stdout)
        self.assertEqual(
            self.device_calls(),
            ["python3 /usr/local/logger/wifi_link_monitor.py mlan0 --interval 2 --compact help"])


if __name__ == "__main__":
    unittest.main()
