"""roam_scenario_driver.sh — 스케줄 검증·사전조건·복원 계약.

이 하네스는 실기 상태를 바꾸므로(link.json 주입, DIFF_TH 변경, 로거 정지) 잘못된
입력이나 복원 누락이 곧 장비 상태 오염이 된다. 장치 없이 검증 가능한 축을 여기서
고정한다 — 스케줄 파서, 최강/최약 판정, 유닛 원상복원, ack/dry-run 게이트.

설계 전제는 실기 실측에서 나왔다(스크립트 헤더 주석 참조). 특히 "현재 AP 가 최강이면
전환이 없는 것이 정상"이라 사전조건에서 걸러야 하고, link.json 은 30초 stale 가드가
있어 주입이 주기적이어야 한다.
"""
import os
import shlex
import shutil
import subprocess
import unittest
from pathlib import Path

QA_DIR = Path(__file__).resolve().parent
DRIVER = QA_DIR / "roam_scenario_driver.sh"


def call(func: str, *args: str, stdin: str = "") -> subprocess.CompletedProcess:
    """스크립트를 source 해 순수 함수 하나만 호출한다(main 은 실행 가드로 막혀 있다)."""
    quoted = " ".join(shlex.quote(a) for a in args)
    cmd = f'source {shlex.quote(str(DRIVER))}; {func} {quoted}'
    return subprocess.run(
        ["bash", "-c", cmd], input=stdin, capture_output=True, text=True, timeout=30
    )


def run_driver(*args: str, env: dict | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["bash", str(DRIVER), *args],
        capture_output=True, text=True, timeout=30,
        env={**os.environ, **(env or {})},
    )


class ScheduleParsing(unittest.TestCase):
    def test_accepts_a_well_formed_line(self):
        r = call("validate_schedule_line", "-85", "20", "1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip().split("\t"), ["-85", "20", "1"])

    def test_rejects_a_non_negative_rssi(self):
        # 양수 RSSI 는 오타다. 통과시키면 진입 게이트가 절대 안 열려 조용히 무의미해진다.
        self.assertNotEqual(call("validate_schedule_line", "85", "20", "1").returncode, 0)

    def test_rejects_rssi_outside_the_plausible_range(self):
        self.assertNotEqual(call("validate_schedule_line", "-5", "20", "1").returncode, 0)
        self.assertNotEqual(call("validate_schedule_line", "-140", "20", "1").returncode, 0)

    def test_rejects_zero_hold(self):
        self.assertNotEqual(call("validate_schedule_line", "-85", "0", "1").returncode, 0)

    def test_rejects_non_numeric_diff(self):
        self.assertNotEqual(call("validate_schedule_line", "-85", "20", "x").returncode, 0)

    def test_diff_range_matches_the_wifi_cli(self):
        """`wifi <if> roam diff` 는 0..30 만 받는다. 넓게 받으면 CLI 가 거부한 구간이 돈다(#522)."""
        self.assertEqual(call("validate_schedule_line", "-85", "20", "0").returncode, 0)
        self.assertEqual(call("validate_schedule_line", "-85", "20", "30").returncode, 0)
        for diff in ("31", "50"):
            r = call("validate_schedule_line", "-85", "20", diff)
            self.assertNotEqual(r.returncode, 0, diff)
            self.assertIn("diff_th out of range (0..30)", r.stderr)

    def test_leading_zeros_are_read_as_decimal(self):
        """검사는 10진수로 하는데 산술이 8진수로 읽으면 `08` 은 오류, `010` 은 조용히 8 이 된다(#528)."""
        r = call("validate_schedule_line", "-085", "010", "07")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip().split("\t"), ["-85", "10", "7"])

    def test_dry_run_totals_leading_zero_holds_in_decimal(self):
        for hold, total in (("08", "8"), ("010", "10")):
            with self.subTest(hold=hold):
                p = self._tmp(f"lead{hold}.tsv", f"-85 {hold} 5\n")
                r = run_driver("--iface", "mlan0", "--schedule", p, "--dry-run")
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn(f"total {total}s", r.stdout)

    def test_parse_schedule_ignores_comments_and_blanks(self):
        with self.subTest("mixed file"):
            path = Path(self._tmp("sched.tsv", """
# rssi hold diff  note
-85  20  1   진입 게이트 개방

-40  15  7   정상 복귀
"""))
            r = call("parse_schedule", str(path))
            self.assertEqual(r.returncode, 0, r.stderr)
            rows = [l.split("\t") for l in r.stdout.strip().splitlines()]
            self.assertEqual(rows, [["-85", "20", "1"], ["-40", "15", "7"]])

    def test_parse_schedule_rejects_the_whole_file_on_one_bad_line(self):
        path = Path(self._tmp("bad.tsv", "-85 20 1\n-85 0 1\n"))
        r = call("parse_schedule", str(path))
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("schedule line 2", r.stderr)

    def _tmp(self, name: str, body: str) -> str:
        import tempfile
        d = tempfile.mkdtemp()
        p = os.path.join(d, name)
        with open(p, "w", encoding="utf-8") as f:
            f.write(body)
        self.addCleanup(lambda: os.path.exists(p) and os.remove(p))
        return p


class Preconditions(unittest.TestCase):
    CANDS = "aa:aa:aa:aa:aa:aa -45\nbb:bb:bb:bb:bb:bb -50\ncc:cc:cc:cc:cc:cc -52\n"

    def test_current_is_strongest_detects_no_room_to_roam(self):
        # 최강 AP 에 붙어 있으면 어떤 주입으로도 전환이 안 난다(baseline 이 스캔값이므로).
        r = call("current_is_strongest", "aa:aa:aa:aa:aa:aa", stdin=self.CANDS)
        self.assertEqual(r.returncode, 0)

    def test_current_is_strongest_is_false_when_a_better_ap_exists(self):
        r = call("current_is_strongest", "cc:cc:cc:cc:cc:cc", stdin=self.CANDS)
        self.assertNotEqual(r.returncode, 0)

    def test_weakest_other_skips_the_current_bssid(self):
        r = call("weakest_other_bssid", "cc:cc:cc:cc:cc:cc", stdin=self.CANDS)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "bb:bb:bb:bb:bb:bb")

    def test_weakest_other_fails_when_there_is_no_other_candidate(self):
        r = call("weakest_other_bssid", "aa:aa:aa:aa:aa:aa", stdin="aa:aa:aa:aa:aa:aa -45\n")
        self.assertNotEqual(r.returncode, 0)


class RestoreContract(unittest.TestCase):
    """원래 active 였으면 active 로, inactive 였으면 inactive 로 되돌려야 한다."""

    def _with_stub_systemctl(self, func: str, *args: str) -> tuple[subprocess.CompletedProcess, str]:
        import tempfile
        d = tempfile.mkdtemp()
        stub = Path(d) / "systemctl"
        stub.write_text(
            "#!/bin/sh\n"
            'echo "$@" >> "$SYSTEMCTL_LOG"\n'
            'case "$1" in is-active) [ "$STUB_ACTIVE" = 1 ] && exit 0 || exit 3 ;; esac\n'
            "exit 0\n"
        )
        stub.chmod(0o755)
        log = Path(d) / "calls"
        log.write_text("")
        cmd = f'source {shlex.quote(str(DRIVER))}; {func} ' + " ".join(shlex.quote(a) for a in args)
        r = subprocess.run(
            ["bash", "-c", cmd], capture_output=True, text=True, timeout=30,
            env={**os.environ, "PATH": f"{d}:{os.environ['PATH']}",
                 "SYSTEMCTL_LOG": str(log), "STUB_ACTIVE": self.stub_active},
        )
        return r, log.read_text()

    def test_originally_active_unit_is_started_again(self):
        self.stub_active = "1"
        r, calls = self._with_stub_systemctl("restore_unit_active_state", "u.service", "1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("start u.service", calls)

    def test_originally_inactive_unit_is_stopped_again(self):
        self.stub_active = "0"
        r, calls = self._with_stub_systemctl("restore_unit_active_state", "u.service", "0")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("stop u.service", calls)


class Gates(unittest.TestCase):
    def _sched(self) -> str:
        import tempfile
        d = tempfile.mkdtemp()
        p = os.path.join(d, "s.tsv")
        with open(p, "w", encoding="utf-8") as f:
            f.write("-85 5 1\n")
        return p

    def test_dry_run_prints_the_plan_without_requiring_ack_or_root(self):
        r = run_driver("--iface", "mlan0", "--schedule", self._sched(), "--dry-run")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("-85", r.stdout)
        self.assertIn("dry-run", r.stdout)

    def test_refuses_to_touch_the_device_without_ack(self):
        r = run_driver("--iface", "mlan0", "--schedule", self._sched())
        self.assertEqual(r.returncode, 66)
        self.assertIn("--ack", r.stderr)

    def test_rejects_an_unknown_interface(self):
        r = run_driver("--iface", "wlan9", "--schedule", self._sched(), "--dry-run")
        self.assertEqual(r.returncode, 64)

    def test_rejects_a_bad_schedule_before_anything_else(self):
        import tempfile
        d = tempfile.mkdtemp()
        p = os.path.join(d, "bad.tsv")
        with open(p, "w", encoding="utf-8") as f:
            f.write("-85 0 1\n")
        r = run_driver("--iface", "mlan0", "--schedule", p, "--ack")
        self.assertEqual(r.returncode, 65)

    def test_dry_run_rejects_a_diff_the_cli_would_refuse(self):
        import tempfile
        d = tempfile.mkdtemp()
        p = os.path.join(d, "wide.tsv")
        with open(p, "w", encoding="utf-8") as f:
            f.write("-85 5 31\n")
        r = run_driver("--iface", "mlan0", "--schedule", p, "--dry-run")
        self.assertEqual(r.returncode, 65)
        self.assertIn("schedule rejected", r.stderr)



class RemoteSafety(unittest.TestCase):
    """2026-08-29 사고 회귀 — ssh 세션이 끊겨도 실기에 하네스가 남으면 안 된다.

    당시 로컬 ssh 가 timeout 으로 죽었는데 원격 스크립트가 살아남아 주입 루프가 계속
    돌고 link logger 는 정지된 채 방치됐다. 아래 축이 그때 비어 있던 것들이다.
    """

    def test_inject_loop_exits_when_its_parent_disappears(self):
        """부모가 SIGKILL 돼도 고아 주입 루프가 남지 않아야 한다(사고의 실제 메커니즘)."""
        import json
        import signal
        import tempfile
        import time

        d = tempfile.mkdtemp()
        link = Path(d) / "link.json"
        link.write_text(json.dumps({"link": {"signal": "-40 dBm", "signal_avg": "-40 dBm"}}))

        # 죽일 수 있는 가짜 부모.
        parent = subprocess.Popen(["sleep", "60"])
        loop = subprocess.Popen(
            ["bash", "-c",
             f'source {shlex.quote(str(DRIVER))}; '
             f'inject_loop {shlex.quote(str(link))} -85 {parent.pid}'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            time.sleep(2)
            self.assertIsNone(loop.poll(), "주입 루프가 부모 생존 중에 죽으면 안 된다")
            self.assertIn("-85", link.read_text(), "주입이 실제로 파일을 바꿔야 한다")

            parent.send_signal(signal.SIGKILL)
            parent.wait(timeout=5)

            # 부모가 사라지면 다음 주기에 스스로 끝나야 한다.
            loop.wait(timeout=10)
            self.assertIsNotNone(loop.poll(), "부모가 사라졌는데 주입 루프가 남았다")
        finally:
            for p in (loop, parent):
                if p.poll() is None:
                    p.kill()

    def test_inject_loop_keeps_the_file_fresh(self):
        """얼려두면 30초 stale 가드에 걸려 판정이 보류된다 — 주기적 재기록이어야 한다."""
        import json
        import tempfile
        import time

        d = tempfile.mkdtemp()
        link = Path(d) / "link.json"
        link.write_text(json.dumps({"link": {"signal": "-40 dBm", "signal_avg": "-40 dBm"}}))
        parent = subprocess.Popen(["sleep", "60"])
        loop = subprocess.Popen(
            ["bash", "-c",
             f'source {shlex.quote(str(DRIVER))}; '
             f'inject_loop {shlex.quote(str(link))} -85 {parent.pid}'],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            time.sleep(1.5)
            first = link.stat().st_mtime
            time.sleep(2.5)
            self.assertGreater(link.stat().st_mtime, first,
                               "재기록이 멈추면 stale 가드에 걸린다")
        finally:
            for p in (loop, parent):
                if p.poll() is None:
                    p.kill()

    def test_restore_is_wired_to_the_disconnect_signals(self):
        """EXIT 만으로는 ssh 절단(HUP)·외부 종료(TERM)에서 복원이 돌지 않는다."""
        body = DRIVER.read_text(encoding="utf-8")
        # assertIn 은 실패 시 스크립트 전문을 덤프해 로그를 못 쓰게 만든다 — 짧게 말한다.
        # 신호마다 종료 코드를 넘기는 배선이다(#537). 동작은 MainRun 의 신호 시험이 본다.
        for line in ("trap restore EXIT", "trap 'restore 129' HUP",
                     "trap 'restore 130' INT", "trap 'restore 143' TERM"):
            self.assertTrue(
                line in body,
                f"'{line}' 가 없다 — ssh 절단(HUP)·외부 종료(TERM)·중단(INT)에서 복원이 돌지 않거나 0 으로 끝난다",
            )

    def test_injector_is_launched_with_detached_stdio(self):
        """주입 루프가 ssh 의 stdout 을 물고 있으면 세션이 닫히지 않아 하네스가 남는다."""
        body = DRIVER.read_text(encoding="utf-8")
        self.assertTrue(
            'inject_loop "$link" "$rssi" "$$" </dev/null >/dev/null 2>&1 &' in body,
            "주입 루프가 ssh 의 stdio 를 물면 세션이 안 닫혀 원격에 하네스가 남는다",
        )

    def test_schedule_total_seconds_sums_the_holds(self):
        """자체 마감시각의 근거 — 신호가 끝내 안 와도 하네스가 무한히 남지 않는다."""
        r = call("schedule_total_seconds", stdin="-85\t20\t1\n-40\t15\t7\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "35")

class RestoreScope(unittest.TestCase):
    """복원 경로가 **최상위 스코프**에서 돌아야 한다.

    EXIT 트랩은 main 이 반환한 **뒤** 최상위에서 실행된다. 복원 함수를 main 안에
    중첩해 두고 main 의 local 을 참조하면, `set -u` 가 그 시점에 unbound variable 로
    복원을 중단시킨다 — 정상 완주 경로만 깨지고 SIGHUP/SIGTERM 경로는 멀쩡해서
    신호 테스트로는 잡히지 않는다. 실기에서 주입 루프·DIFF_TH·로거가 복원되지 않은
    채 남았던 실제 사고 모드다(2026-09-02).
    """

    def _stubs(self):
        import tempfile
        d = Path(tempfile.mkdtemp())
        log = d / "calls"
        log.write_text("")
        for name in ("systemctl", "wpa_cli"):
            stub = d / name
            stub.write_text(
                "#!/bin/sh\n"
                f'echo "{name} $@" >> "$STUB_LOG"\n'
                'case "$1" in is-active) exit 0 ;; esac\n'
                # wpa_cli 는 요청을 받으면 OK, 거부하면 FAIL 을 출력한다.
                + ('echo "${STUB_WPA_REPLY-OK}"\n' if name == "wpa_cli" else "")
                + "exit 0\n"
            )
            stub.chmod(0o755)
        # `wifi roam diff` 는 timeout 아래에서 불린다. 앞의 STUB_WIFI_FAIL 번은 STUB_WIFI_RC
        # (기본 6 = 변경 가드 점유)로 실패하고 그 뒤는 성공한다. 다른 명령은 그대로 넘긴다.
        timeout = d / "timeout"
        timeout.write_text(
            "#!/bin/sh\n"
            "shift\n"
            'if [ "$1" = /usr/local/bin/wifi ]; then\n'
            '  echo "wifi $*" >> "$STUB_LOG"\n'
            '  c="${STUB_WIFI_COUNT:-/dev/null}"; n=$(cat "$c" 2>/dev/null); n=$(( ${n:-0} + 1 ))\n'
            '  echo "$n" > "$c"\n'
            '  [ "$n" -le "${STUB_WIFI_FAIL:-0}" ] && exit "${STUB_WIFI_RC:-6}"\n'
            "  exit 0\n"
            "fi\n"
            'exec "$@"\n'
        )
        timeout.chmod(0o755)
        return d, log

    def _run(self, body: str, env: dict | None = None) -> tuple[subprocess.CompletedProcess, str]:
        d, log = self._stubs()
        script = d / "harness.sh"
        script.write_text(
            f"source {shlex.quote(str(DRIVER))}\n"
            "IFACE=mlan0\n"
            'RESTORE_UNIT="u.service"\n'
            'RESTORE_ORIG_DIFF="7"\n'
            "RESTORE_WAS_ACTIVE=1\n"
            "RESTORE_DIFF_RETRY_SEC=0\n"
            + body
        )
        r = subprocess.run(
            ["bash", str(script)], capture_output=True, text=True, timeout=30,
            env={**os.environ, "PATH": f"{d}:{os.environ['PATH']}", "STUB_LOG": str(log),
                 "STUB_WIFI_COUNT": str(d / "wifi.count"), **(env or {})},
        )
        return r, log.read_text()

    def test_restore_is_callable_from_top_level_scope(self):
        r, calls = self._run("restore\n")
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("DIFF_TH=7", r.stdout)
        self.assertIn("u.service restored", r.stdout)
        self.assertIn("start u.service", calls)

    def test_exit_trap_armed_inside_a_function_still_restores_after_it_returns(self):
        """실기 순서 그대로 — 함수 안에서 트랩을 걸고, 함수가 반환한 뒤 셸이 끝난다."""
        r, calls = self._run(
            "arm() { trap restore EXIT INT TERM HUP; return 0; }\n"
            "arm\n"
        )
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertNotIn("unbound variable", r.stderr)
        self.assertIn("== restore ==", r.stdout)
        self.assertIn("start u.service", calls)

    def test_restore_reports_failure_when_the_unit_cannot_be_restored(self):
        """복원 실패를 조용히 삼키지 않는다(rc=70)."""
        import tempfile
        d = Path(tempfile.mkdtemp())
        stub = d / "systemctl"
        stub.write_text('#!/bin/sh\ncase "$1" in is-active) exit 3 ;; esac\nexit 0\n')
        stub.chmod(0o755)
        (d / "wpa_cli").write_text("#!/bin/sh\necho OK\nexit 0\n")
        (d / "wpa_cli").chmod(0o755)
        script = d / "harness.sh"
        script.write_text(
            f"source {shlex.quote(str(DRIVER))}\n"
            "IFACE=mlan0\n"
            'RESTORE_UNIT="u.service"\n'
            'RESTORE_ORIG_DIFF="7"\n'
            "RESTORE_WAS_ACTIVE=1\n"
            "restore\n"
        )
        r = subprocess.run(
            ["bash", str(script)], capture_output=True, text=True, timeout=30,
            env={**os.environ, "PATH": f"{d}:{os.environ['PATH']}"},
        )
        self.assertEqual(r.returncode, 70, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("restore failed for u.service", r.stderr)
        # 요약 줄도 복원됐다고 쓰지 않는다(#528).
        self.assertNotIn("u.service restored", r.stdout)
        self.assertIn("u.service NOT restored", r.stdout)

    def test_restore_does_not_claim_networks_it_could_not_re_enable(self):
        """`enable_network all` 이 거부되면 데몬이 그 SSID 를 다시 고르지 못한다 — 알린다(#528)."""
        for reply in ("FAIL", ""):
            with self.subTest(reply=reply):
                r, calls = self._run("restore\n", env={"STUB_WPA_REPLY": reply})
                self.assertEqual(r.returncode, 70, f"stdout={r.stdout} stderr={r.stderr}")
                self.assertIn("restore failed: networks not re-enabled", r.stderr)
                self.assertIn("networks NOT re-enabled", r.stdout)
                self.assertNotIn("all networks enabled", r.stdout)
                self.assertIn("DIFF_TH=7,", r.stdout)
                self.assertIn("start u.service", calls)

    def test_restore_survives_a_dead_stdout_pipe(self):
        """ssh 절단 후 복원이 자기 echo 로 죽지 않아야 한다.

        실기에서 감사 로그에 `restore: enter` 한 줄만 남고 프로세스가 사라졌다 —
        복원 중 stdout write 가 SIGPIPE 를 맞았고, 그 시점엔 트랩이 이미 해제돼
        있어 DIFF_TH·로거·주입 루프가 전부 시험 상태로 방치됐다.
        """
        import tempfile
        d, log = self._stubs()
        audit = d / "restore.log"
        script = d / "harness.sh"
        script.write_text(
            f"source {shlex.quote(str(DRIVER))}\n"
            "IFACE=mlan0\n"
            'RESTORE_UNIT="u.service"\n'
            'RESTORE_ORIG_DIFF="7"\n'
            "RESTORE_WAS_ACTIVE=1\n"
            "restore\n"
        )
        # stdout 을 곧바로 닫히는 파이프에 물린다 — 절단된 ssh 와 같은 조건.
        r = subprocess.run(
            ["bash", "-c",
             f"bash {shlex.quote(str(script))} | (exec true)"],
            capture_output=True, text=True, timeout=30,
            env={**os.environ, "PATH": f"{d}:{os.environ['PATH']}",
                 "STUB_LOG": str(log), "RESTORE_LOG": str(audit)},
        )
        trail = audit.read_text() if audit.exists() else ""
        self.assertIn("restore: enter", trail, f"복원 진입 자체가 없다: {r.stderr}")
        self.assertIn("restore: leave", trail,
                      f"복원이 중간에 죽었다(SIGPIPE) — 남은 감사 로그:\n{trail}")
        self.assertIn("start u.service", log.read_text())

    def test_restore_retries_a_busy_diff_th_after_the_unit_is_back(self):
        """적용 실패로 일찍 복원에 들어오면 변경 가드가 아직 잡혀 있을 수 있다(종료 코드 6).

        유닛·네트워크를 먼저 되돌린 뒤 DIFF_TH 를 다시 시도해 원래 값으로 돌려놓는다.
        """
        r, calls = self._run("restore\n", env={"STUB_WIFI_FAIL": "2"})
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        lines = calls.splitlines()
        wifi = [i for i, l in enumerate(lines) if l.startswith("wifi ")]
        self.assertEqual(len(wifi), 3, calls)
        self.assertLess(lines.index("systemctl start u.service"), wifi[1], calls)
        self.assertIn("DIFF_TH=7, all networks enabled", r.stdout)

    def test_restore_does_not_claim_a_diff_th_that_stays_busy(self):
        """끝내 되돌리지 못한 DIFF_TH 를 복원됐다고 하지 않는다 — 시험값이 설정에 남는다."""
        r, calls = self._run("RESTORE_DIFF_TRIES=3\nrestore\n", env={"STUB_WIFI_FAIL": "99"})
        self.assertEqual(r.returncode, 70, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertEqual(sum(l.startswith("wifi ") for l in calls.splitlines()), 3, calls)
        self.assertIn("restore failed: DIFF_TH is not back to 7", r.stderr)
        self.assertNotIn("DIFF_TH=7,", r.stdout)
        self.assertIn("DIFF_TH NOT restored", r.stdout)
        self.assertIn("start u.service", calls)

    def test_restore_does_not_retry_a_non_busy_diff_th_failure(self):
        r, calls = self._run("restore\n", env={"STUB_WIFI_FAIL": "99", "STUB_WIFI_RC": "1"})
        self.assertEqual(r.returncode, 70, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertEqual(sum(l.startswith("wifi ") for l in calls.splitlines()), 1, calls)

    def test_session_watchdog_tracks_process_liveness(self):
        alive = call("harness_session_alive", str(os.getpid()))
        self.assertEqual(alive.returncode, 0, alive.stderr)
        # 존재할 수 없는 pid — 절단된 ssh 세션과 같은 상태
        dead = call("harness_session_alive", "2147483647")
        self.assertEqual(dead.returncode, 1, dead.stderr)

class DiffApplication(unittest.TestCase):
    """구간의 DIFF_TH 를 바꾸지 못하면 그 구간을 돌리지 않는다(#522).

    CLI 가 값을 거부해도(범위·잠금·시간 초과) 종료 코드를 버리면 구간이 이전 DIFF_TH 로
    돌고, 결과 줄에는 요청한 diff_th 가 찍힌다. `timeout` 을 가짜로 바꿔 CLI 호출의
    성패를 정한다.
    """

    def _apply(self, rc: int) -> tuple[subprocess.CompletedProcess, str]:
        import tempfile
        d = Path(tempfile.mkdtemp())
        log = d / "calls"
        stub = d / "timeout"
        stub.write_text(
            '#!/bin/sh\necho "$@" >> "$STUB_LOG"\n'
            '[ "$STUB_RC" = 0 ] || echo "Error: configuration/connection change busy for mlan0" >&2\n'
            'exit "$STUB_RC"\n'
        )
        stub.chmod(0o755)
        cmd = f"source {shlex.quote(str(DRIVER))}; IFACE=mlan0; apply_diff_th 12"
        r = subprocess.run(
            ["bash", "-c", cmd], capture_output=True, text=True, timeout=30,
            env={**os.environ, "PATH": f"{d}:{os.environ['PATH']}",
                 "STUB_LOG": str(log), "STUB_RC": str(rc)},
        )
        return r, log.read_text() if log.exists() else ""

    def test_a_refused_value_is_reported_and_fails(self):
        r, calls = self._apply(1)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("roam diff 12 적용 실패", r.stderr)
        self.assertEqual(calls, "20 /usr/local/bin/wifi mlan0 roam diff 12\n")

    def test_a_refused_value_reports_the_cli_exit_code_and_error(self):
        """거부 원인(범위·잠금·시간 초과)을 가르도록 종료 코드와 CLI 오류를 남긴다."""
        r, _ = self._apply(6)
        self.assertIn("rc=6: Error: configuration/connection change busy for mlan0", r.stderr)

    def test_an_applied_value_passes_quietly(self):
        r, calls = self._apply(0)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("적용 실패", r.stderr)
        self.assertEqual(calls, "20 /usr/local/bin/wifi mlan0 roam diff 12\n")


class MainRun(unittest.TestCase):
    """`main` 을 끝까지 실행해 실행 루프의 순서·판정·중단을 확인한다(#528).

    실기 경로(`LINK_JSON_DIR`·`WIFI_INIT_CONF`)는 source 한 뒤 바꾸고, 장치 명령은 PATH
    스텁으로 바꾼다. BSSID 는 DIFF_TH 적용(`wifi roam diff` 성공) 전후로 나눠 정한다 —
    적용 전 `status` 는 STUB_BSSID_PRE, 적용 뒤 첫 `status` 는 STUB_BSSID_POST_FIRST,
    그 뒤는 STUB_BSSID_POST. `wifi_roam@` 의 is-active 는 앞의 STUB_ROAM_ACTIVE_CHECKS 번만
    active 로 답한다.
    """

    A, B, C = "aa:aa:aa:aa:aa:01", "aa:aa:aa:aa:aa:02", "aa:aa:aa:aa:aa:03"

    STUBS = {
        "id": 'echo 0\n',
        "systemctl": r'''echo "systemctl $*" >> "$STUB_LOG"
if [ "$1" = is-active ]; then
  case "$3" in
    wifi_roam@*)
      n=$(cat "$STUB_DIR/roam.count" 2>/dev/null); n=$(( ${n:-0} + 1 )); echo "$n" > "$STUB_DIR/roam.count"
      [ "$n" -le "${STUB_ROAM_ACTIVE_CHECKS:-99}" ] && exit 0
      exit 3 ;;
  esac
fi
exit 0
''',
        "wpa_cli": r'''shift 2
echo "wpa_cli $*" >> "$STUB_LOG"
case "$1" in
  status)
    if [ -e "$STUB_DIR/applied" ]; then
      n=$(cat "$STUB_DIR/post.count" 2>/dev/null); n=$(( ${n:-0} + 1 )); echo "$n" > "$STUB_DIR/post.count"
      if [ -n "${STUB_BSSID_POST_SEQ-}" ]; then
        # 적용 뒤 n 번째 status 는 목록의 n 번째 값(마지막 값을 반복, '-' 는 BSSID 없음).
        set -- $STUB_BSSID_POST_SEQ
        while [ "$#" -gt 1 ] && [ "$n" -gt 1 ]; do shift; n=$((n - 1)); done
        b="$1"; [ "$b" = - ] && b=""
      elif [ "$n" -eq 1 ]; then b="${STUB_BSSID_POST_FIRST-$STUB_BSSID_POST}"; else b="$STUB_BSSID_POST"; fi
    elif [ -e "$STUB_DIR/roamed" ]; then
      b="$(cat "$STUB_DIR/roamed")"
    else
      b="$STUB_BSSID_PRE"
    fi
    if [ -n "$b" ]; then echo "bssid=$b"; fi
    echo "ssid=lab"
    echo "wpa_state=COMPLETED" ;;
  scan_results)
    printf 'bssid / frequency / signal level / flags / ssid\n'
    printf 'aa:aa:aa:aa:aa:01\t5180\t-70\t[ESS]\tlab\n'
    printf 'aa:aa:aa:aa:aa:02\t5180\t-40\t[ESS]\tlab\n' ;;
  roam)
    # STUB_ROAM_MOVES 가 있을 때만 실제로 옮겨 간다(없으면 OK 만 내고 그대로 남는다).
    if [ -n "${STUB_ROAM_MOVES-}" ]; then echo "$2" > "$STUB_DIR/roamed"; fi
    echo OK ;;
  enable_network)
    if [ -n "${STUB_ENABLE_FAIL-}" ]; then echo FAIL; else echo OK; fi ;;
  *) echo OK ;;
esac
''',
        "timeout": r'''shift
if [ "$1" = /usr/local/bin/wifi ]; then
  echo "wifi $*" >> "$STUB_LOG"
  n=$(cat "$STUB_DIR/wifi.count" 2>/dev/null); n=$(( ${n:-0} + 1 )); echo "$n" > "$STUB_DIR/wifi.count"
  if [ "$n" -le "${STUB_WIFI_FAIL:-0}" ]; then echo "Error: refused" >&2; exit 1; fi
  : > "$STUB_DIR/applied"
  exit 0
fi
exec "$@"
''',
    }

    CONF = '{"mlan0": {"roaming": {"DIFF_TH": 7}}}'

    def _run(self, schedule: str, env: dict | None = None, *, args: tuple[str, ...] = (),
             pre: str = "", conf: str | None = CONF) -> tuple[subprocess.CompletedProcess, list[str]]:
        """`pre` 는 source 뒤·main 앞에 넣는 셸 줄, `conf` 는 설정 파일 내용(None 이면 파일 없음)."""
        import json
        import tempfile
        d = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, d, True)
        bin_dir = d / "bin"
        bin_dir.mkdir()
        stubs = {**self.STUBS, "sleep": f"exec {shutil.which('sleep')} 0.01\n"}
        for name, body in stubs.items():
            (bin_dir / name).write_text("#!/bin/sh\n" + body)
            (bin_dir / name).chmod(0o755)
        (d / "mlan0").mkdir()
        (d / "mlan0" / "link.json").write_text(
            json.dumps({"link": {"signal": "-40 dBm", "signal_avg": "-40 dBm"}}))
        if conf is not None:
            (d / "conf.json").write_text(conf)
        (d / "s.tsv").write_text(schedule)
        log = d / "calls"
        log.write_text("")
        (d / "harness.sh").write_text(
            f"source {shlex.quote(str(DRIVER))}\n"
            f"LINK_JSON_DIR={shlex.quote(str(d))}\n"
            f"WIFI_INIT_CONF={shlex.quote(str(d / 'conf.json'))}\n"
            "RESTORE_DIFF_RETRY_SEC=0\n"
            f"{pre}\n"
            f"main --iface mlan0 --schedule {shlex.quote(str(d / 's.tsv'))} --ack"
            f" {' '.join(shlex.quote(a) for a in args)}\n"
        )
        r = subprocess.run(
            ["bash", str(d / "harness.sh")], capture_output=True, text=True, timeout=60,
            env={**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}",
                 "STUB_LOG": str(log), "STUB_DIR": str(d), "RESTORE_LOG": str(d / "restore.log"),
                 "STUB_BSSID_PRE": self.A, "STUB_BSSID_POST": self.A, **(env or {})},
        )
        return r, log.read_text().splitlines()

    @staticmethod
    def _diffs(calls: list[str]) -> list[str]:
        return [l.rsplit(" ", 1)[-1] for l in calls if l.startswith("wifi ")]

    def test_a_full_run_applies_each_diff_th_and_restores(self):
        r, calls = self._run("-85 2 3\n-80 2 4\n")
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertEqual(self._diffs(calls), ["3", "4", "7"])
        self.assertIn(f"rssi=-85 diff_th=3 hold=2s -> no transition (still {self.A})", r.stdout)
        self.assertIn(f"rssi=-80 diff_th=4 hold=2s -> no transition (still {self.A})", r.stdout)
        self.assertIn("DIFF_TH=7, all networks enabled, wifi_logger_link@mlan0 restored", r.stdout)

    def test_refuses_before_touching_the_device_when_wifi_roam_is_inactive(self):
        """데몬이 꺼져 있으면 `wifi roam diff` 가 값만 저장하고 0 으로 끝난다 — 결과가 판정 없이 나온다."""
        r, calls = self._run("-85 2 3\n", {"STUB_ROAM_ACTIVE_CHECKS": "0"})
        self.assertEqual(r.returncode, 72, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("wifi_roam@mlan0", r.stderr)
        self.assertNotIn("== restore ==", r.stdout)
        touched = [l for l in calls
                   if l.startswith(("wpa_cli ", "wifi ", "systemctl stop", "systemctl start"))]
        self.assertEqual(touched, [], calls)

    def test_stops_and_restores_when_wifi_roam_stops_mid_run(self):
        r, calls = self._run("-85 2 3\n-80 2 4\n", {"STUB_ROAM_ACTIVE_CHECKS": "1"})
        self.assertEqual(r.returncode, 72, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("wifi_roam@mlan0", r.stderr)
        self.assertNotIn("rssi=", r.stdout)
        self.assertIn("== restore ==", r.stdout)
        self.assertEqual(self._diffs(calls), ["3", "7"])

    def test_stops_and_restores_when_wifi_roam_stops_during_the_hold(self):
        """보유 중에 데몬이 멈추면 그 구간 결과를 판정된 것처럼 쓰지 않는다(Tribunal A-R1-001)."""
        r, calls = self._run("-85 2 3\n", {"STUB_ROAM_ACTIVE_CHECKS": "2"})
        self.assertEqual(r.returncode, 72, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("wifi_roam@mlan0", r.stderr)
        self.assertNotIn("rssi=", r.stdout)
        self.assertIn("== restore ==", r.stdout)
        self.assertEqual(self._diffs(calls), ["3", "7"])

    def test_the_run_loop_stops_when_a_diff_th_is_refused(self):
        """적용 실패를 버리면 구간이 이전 DIFF_TH 로 돌고 결과 줄에는 요청 값이 찍힌다(#522)."""
        r, calls = self._run("-85 2 3\n-80 2 4\n", {"STUB_WIFI_FAIL": "1"})
        self.assertEqual(r.returncode, 71, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("roam diff 3 적용 실패", r.stderr)
        self.assertNotIn("rssi=", r.stdout)
        self.assertIn("== restore ==", r.stdout)
        self.assertEqual(self._diffs(calls), ["3", "7"])

    def test_segment_start_bssid_is_read_after_the_diff_th_is_applied(self):
        """적용하는 동안 일어난 로밍은 새 구간의 결과가 아니다."""
        r, _ = self._run("-85 2 3\n", {"STUB_BSSID_POST": self.C})
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn(f"no transition (still {self.C})", r.stdout)
        self.assertNotIn("ROAMED", r.stdout)

    def test_a_real_roam_is_still_reported(self):
        r, _ = self._run("-85 3 3\n", {"STUB_BSSID_POST_FIRST": self.A, "STUB_BSSID_POST": self.B})
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn(f"-> ROAMED @1s {self.A} -> {self.B}", r.stdout)

    def test_an_unreadable_bssid_is_not_reported_as_a_roam(self):
        r, _ = self._run("-85 2 3\n", {"STUB_BSSID_POST_FIRST": self.A, "STUB_BSSID_POST": ""})
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertNotIn("ROAMED", r.stdout)
        self.assertNotIn("no transition", r.stdout)
        self.assertIn("-> undetermined", r.stdout)

    def test_a_bssid_lost_at_the_end_of_the_hold_is_not_reported_as_no_transition(self):
        """보유 끝에 끊긴 상태를 앞서 읽은 값으로 "still A" 라고 쓰지 않는다."""
        r, _ = self._run("-85 3 3\n", {"STUB_BSSID_POST_SEQ": f"{self.A} {self.A} -"})
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertNotIn("no transition", r.stdout)
        self.assertNotIn("ROAMED", r.stdout)
        self.assertIn("-> undetermined", r.stdout)

    def test_a_momentary_unreadable_bssid_mid_hold_does_not_hide_the_result(self):
        r, _ = self._run("-85 3 3\n", {"STUB_BSSID_POST_SEQ": f"{self.A} - {self.A}"})
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn(f"-> no transition (still {self.A})", r.stdout)

    def test_a_missing_start_bssid_is_not_reported_as_no_transition(self):
        r, _ = self._run("-85 2 3\n", {"STUB_BSSID_PRE": "", "STUB_BSSID_POST": ""})
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertNotIn("ROAMED", r.stdout)
        self.assertNotIn("no transition", r.stdout)
        self.assertIn("-> undetermined", r.stdout)

    # ── #537: 일부만 돈 실행·seed 실패·원래 DIFF_TH·로그 수집 ──────────────────────
    def _touched(self, calls: list[str]) -> list[str]:
        return [l for l in calls if l.startswith(("wpa_cli ", "wifi ", "systemctl stop", "systemctl start"))]

    def test_a_run_cut_short_by_the_deadline_restores_and_fails(self):
        """남은 구간을 버린 실행을 완주(0)와 구분한다(#537)."""
        r, calls = self._run("-85 2 3\n-80 2 4\n", pre="DEADLINE_MARGIN_SEC=-1000")
        self.assertEqual(r.returncode, 73, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("deadline exceeded", r.stderr)
        self.assertNotIn("rssi=", r.stdout)
        self.assertIn("DIFF_TH=7, all networks enabled, wifi_logger_link@mlan0 restored", r.stdout)
        self.assertEqual(self._diffs(calls), ["3", "7"])

    def test_a_run_whose_session_is_gone_restores_and_fails(self):
        # 이미 거둔 자식의 PID 는 /proc 에 없다 — 사라진 실행 세션과 같다.
        r, calls = self._run("-85 2 3\n-80 2 4\n",
                             pre='( exit 0 ) & HARNESS_PARENT=$!; wait "$HARNESS_PARENT"')
        self.assertEqual(r.returncode, 73, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("실행 세션이 사라졌다", r.stderr)
        self.assertNotIn("rssi=", r.stdout)
        self.assertIn("DIFF_TH=7, all networks enabled, wifi_logger_link@mlan0 restored", r.stdout)
        self.assertEqual(self._diffs(calls), ["3", "7"])

    def test_a_restore_failure_still_wins_over_a_cut_short_run(self):
        r, _ = self._run("-85 2 3\n", {"STUB_ENABLE_FAIL": "1"}, pre="DEADLINE_MARGIN_SEC=-1000")
        self.assertEqual(r.returncode, 70, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("networks NOT re-enabled", r.stdout)

    def _signal_run(self, sig: str, env: dict | None = None) -> tuple[subprocess.CompletedProcess, list[str], str]:
        """첫 DIFF_TH 적용(트랩을 건 뒤)을 호출 로그에서 본 뒤 `sig` 를 보낸다."""
        import tempfile
        d = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, d, True)
        rlog = d / "restore.log"
        slp = shlex.quote(shutil.which("sleep") or "sleep")
        watcher = (f"( for _ in $(seq 400); do grep -q '^wifi ' \"$STUB_LOG\" && break; {slp} 0.05; done; "
                   f"kill -{sig} $$ ) </dev/null >/dev/null 2>&1 &")
        r, calls = self._run("-85 600 3\n-80 600 4\n", {"RESTORE_LOG": str(rlog), **(env or {})}, pre=watcher)
        return r, calls, rlog.read_text() if rlog.exists() else ""

    def test_a_run_cut_short_by_a_signal_restores_and_fails(self):
        """ssh 절단(HUP)·외부 종료(TERM)·중단(INT)도 남은 구간을 버린 실행이다(#537, Tribunal A-R1-001)."""
        for sig, code in (("HUP", 129), ("INT", 130), ("TERM", 143)):
            with self.subTest(sig):
                r, calls, rlog = self._signal_run(sig)
                self.assertEqual(r.returncode, code, f"stdout={r.stdout} stderr={r.stderr}")
                self.assertNotIn("rssi=", r.stdout)
                self.assertIn("DIFF_TH=7, all networks enabled, wifi_logger_link@mlan0 restored", r.stdout)
                self.assertEqual(self._diffs(calls), ["3", "7"])
                self.assertIn(f"restore: enter rc={code}", rlog)
                self.assertIn(f"restore: leave rc={code}", rlog)

    def test_a_restore_failure_still_wins_over_a_signal(self):
        r, _, rlog = self._signal_run("HUP", {"STUB_ENABLE_FAIL": "1"})
        self.assertEqual(r.returncode, 70, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn("networks NOT re-enabled", r.stdout)
        self.assertIn("restore: leave rc=70", rlog)

    def test_seed_weak_stops_when_the_strongest_ap_is_still_current(self):
        """이동하지 못했으면 전환이 없는 것이 정상인 상태라 구간을 돌리지 않는다(#537)."""
        r, calls = self._run("-85 2 3\n", {"STUB_BSSID_PRE": self.B}, args=("--seed-weak",))
        self.assertEqual(r.returncode, 69, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn(f"wpa_cli roam {self.A}", calls)
        self.assertIn("seed-weak", r.stderr)
        self.assertNotIn("rssi=", r.stdout)
        self.assertIn("DIFF_TH=7, all networks enabled, wifi_logger_link@mlan0 restored", r.stdout)
        self.assertEqual(self._diffs(calls), ["7"])

    def test_seed_weak_runs_the_schedule_after_a_real_move(self):
        r, calls = self._run("-85 2 3\n", {"STUB_BSSID_PRE": self.B, "STUB_ROAM_MOVES": "1"},
                             args=("--seed-weak",))
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn(f"seeded: bssid={self.A}", r.stdout)
        self.assertIn(f"-> no transition (still {self.A})", r.stdout)
        self.assertEqual(self._diffs(calls), ["3", "7"])

    def test_an_unreadable_original_diff_th_stops_before_touching_the_device(self):
        """복원이 되돌릴 값이 없으면 시험값이 설정에 남는다 — 트랩을 걸기 전에 멈춘다(#537)."""
        cases = {
            "missing key": '{"mlan0": {"roaming": {}}}',
            "null": '{"mlan0": {"roaming": {"DIFF_TH": null}}}',
            "text": '{"mlan0": {"roaming": {"DIFF_TH": "abc"}}}',
            "out of range": '{"mlan0": {"roaming": {"DIFF_TH": 31}}}',
            "negative": '{"mlan0": {"roaming": {"DIFF_TH": -1}}}',
            "fraction": '{"mlan0": {"roaming": {"DIFF_TH": 7.5}}}',
            "broken json": '{"mlan0": ',
            "no file": None,
        }
        for name, conf in cases.items():
            with self.subTest(name):
                r, calls = self._run("-85 2 3\n", conf=conf)
                self.assertEqual(r.returncode, 74, f"stdout={r.stdout} stderr={r.stderr}")
                self.assertIn("DIFF_TH", r.stderr)
                self.assertNotIn("== restore ==", r.stdout)
                self.assertEqual(self._touched(calls), [], calls)

    def test_original_diff_th_at_the_cli_bounds_is_restored(self):
        for value in ("0", "30"):
            with self.subTest(value):
                r, calls = self._run("-85 2 3\n", conf=f'{{"mlan0": {{"roaming": {{"DIFF_TH": {value}}}}}}}')
                self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
                self.assertEqual(self._diffs(calls), ["3", value])

    def _artifact_run(self, logger: str | None) -> tuple[subprocess.CompletedProcess, Path]:
        import tempfile
        d = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, d, True)
        source = d / "logger.log"
        if logger is not None:
            source.write_text(logger)
        art = d / "artifact"
        r, _ = self._run("-85 2 3\n", args=("--artifact", str(art)),
                         pre=f"ROAM_LOG_SOURCE={shlex.quote(str(source))}")
        return r, art

    def test_a_missing_logger_log_is_not_reported_as_an_artifact(self):
        r, art = self._artifact_run(None)
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertNotIn("artifact:", r.stdout)
        self.assertIn("roam.log not written", r.stderr)
        self.assertFalse((art / "roam.log").exists())

    def test_a_logger_log_without_roam_lines_is_not_reported_as_an_artifact(self):
        r, art = self._artifact_run("boot\nlink up\n")
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertNotIn("artifact:", r.stdout)
        self.assertIn("roam.log not written", r.stderr)
        self.assertFalse((art / "roam.log").exists())

    def test_collected_roam_lines_are_reported_as_the_artifact(self):
        r, art = self._artifact_run("t1 ROAM a->b\nlink up\nt2 ROAM b->a\n")
        self.assertEqual(r.returncode, 0, f"stdout={r.stdout} stderr={r.stderr}")
        self.assertIn(f"artifact: {art}/roam.log", r.stdout)
        self.assertEqual((art / "roam.log").read_text(), "t1 ROAM a->b\nt2 ROAM b->a\n")


class ModuleWiring(unittest.TestCase):
    """직접 실행(`python3 <file>`)이 pytest 와 같은 수의 테스트를 돌려야 한다.

    `unittest.main()` 뒤에 클래스를 덧붙이면 그 클래스는 직접 실행에서 **조용히
    누락**된다. 실제로 RemoteSafety(사고 회귀 5건)가 그렇게 빠져 있었고 pytest 로만
    돌아 22 passed 로 보였다. 실행 경로가 달라 커버리지가 갈리는 것을 여기서 막는다.
    """

    @unittest.skipIf(os.environ.get("_ROAM_QA_SELFTEST") == "1",
                     "재귀 방지 — 하위 실행에서는 건너뛴다(집계에는 포함)")
    def test_direct_execution_runs_every_test_in_this_module(self):
        import re as _re

        expected = sum(
            1
            for obj in list(globals().values())
            if isinstance(obj, type) and issubclass(obj, unittest.TestCase)
            for name in dir(obj)
            if name.startswith("test_")
        )
        r = subprocess.run(
            ["python3", str(Path(__file__).resolve())],
            capture_output=True, text=True, timeout=120,
            env={**os.environ, "_ROAM_QA_SELFTEST": "1"},
        )
        m = _re.search(r"^Ran (\d+) tests?", r.stderr, _re.M)
        self.assertIsNotNone(m, f"직접 실행 요약을 못 읽었다:\n{r.stderr[-500:]}")
        self.assertEqual(
            int(m.group(1)), expected,
            "직접 실행이 일부 테스트를 건너뛴다 — unittest.main() 뒤에 클래스가 있는지 확인하라",
        )


if __name__ == "__main__":
    unittest.main()
