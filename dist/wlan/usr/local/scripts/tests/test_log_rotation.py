"""로그 회전(#627): 같은 날 여러 번 회전, 매시 실행, 보관 개수, 예전 회전본 이름 바꾸기.

출하 logrotate.rsyslog 의 경로만 임시 트리로 옮겨 실제 logrotate 로 돌린다. 옵션(maxsize 50M,
rotate, dateformat)은 출하 값 그대로 쓴다. postinst 함수와 journald_snapshot.sh 도 원문을 돌린다.
"""
import ctypes
import gzip
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WLAN_ROOT = SCRIPTS.parents[2]
CONFIG = WLAN_ROOT / "opt/wlan/config"
LOGROTATE_CONF = CONFIG / "logrotate.d/logrotate.rsyslog"
CRONTAB = CONFIG / "crontab"
POSTINST = WLAN_ROOT / "DEBIAN/postinst"
SNAPSHOT = SCRIPTS / "journald_snapshot.sh"
WATCHDOG = SCRIPTS / "log_watchdog.sh"
LOGROTATE = shutil.which("logrotate", path="/usr/sbin:/usr/bin:/sbin:/bin")
needs_logrotate = pytest.mark.skipif(LOGROTATE is None, reason="logrotate not installed")

KEEP = 30
OVER_LIMIT = 51 * 1024 * 1024
RENAME = "migrate_rotated_log_names"
# rsyslog 가 쓰는 로그와 stat 로거가 쓰는 로그는 설정 블록이 다르다.
BOTH_BLOCKS = ["kern.log", "stat/mlan0/stat.log"]


def _exe(path, text):
    path.write_text(text, encoding="utf-8")
    path.chmod(0o755)


def _hourly_script():
    """postinst 가 /etc/cron.hourly 에 두는 실행 파일의 원문."""
    script = re.search(r"install_file - /etc/cron\.hourly/([\w-]+) 755 << 'EOF'\n(.*?\n)EOF\n",
                       POSTINST.read_text(encoding="utf-8"), re.S)
    assert script, "postinst 가 cron.hourly 에 실행 파일을 두지 않는다"
    return script.group(2)


class Rotation:
    def __init__(self, tmp_path):
        self.base = tmp_path / "cantops"
        self.other = other = tmp_path / "other"
        self.run_tmp = run_tmp = tmp_path / "tmp"
        for d in (self.base, other, run_tmp):
            d.mkdir()
        pkill = tmp_path / "pkill"
        _exe(pkill, "#!/bin/sh\nexit 0\n")
        text = LOGROTATE_CONF.read_text(encoding="utf-8")
        text = text.replace("/var/log/cantops/", f"{self.base}/").replace("/var/log/", f"{other}/")
        text = text.replace("/usr/bin/pkill", str(pkill)).replace("/tmp/wifi_stat", f"{run_tmp}/wifi_stat")
        self.conf = tmp_path / "logrotate.conf"
        self.conf.write_text(text, encoding="utf-8")
        self.conf.chmod(0o644)
        self.state = tmp_path / "state"

    def write(self, rel, size=OVER_LIMIT):
        path = self.base / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        for d in [path.parent, *path.parent.parents]:
            if d == self.base.parent:
                break
            d.chmod(0o755)
        with open(path, "wb") as f:
            f.truncate(size)
        path.chmod(0o640)
        return path

    def hourly_script(self):
        text = _hourly_script()
        assert text.count("/usr/sbin/logrotate ") == 1
        for old, new in (("/usr/sbin/logrotate ", f"{LOGROTATE} -s {self.state} "),
                         ("/etc/logrotate.d/logrotate.rsyslog", str(self.conf)),
                         ("/var/log/cantops/", f"{self.base}/")):
            text = text.replace(old, new)
        assert "/etc/" not in text and "/var/log" not in text
        script = self.conf.with_name("hourly")
        _exe(script, text)
        return script

    def hourly(self):
        return subprocess.run([str(self.hourly_script())], env=os.environ | {"TMPDIR": str(self.run_tmp)},
                              text=True, capture_output=True, timeout=60)

    def watchdog(self):
        """로그 파티션이 95% 였다가 1단계 뒤에 50% 가 된 것으로 하고 log_watchdog.sh 를 한 번 돌린다."""
        bin_dir = self.conf.with_name("bin")
        bin_dir.mkdir(exist_ok=True)
        _exe(bin_dir / "logger", "#!/bin/sh\nexit 0\n")
        _exe(bin_dir / "logrotate", f'#!/bin/sh\nexec {LOGROTATE} -s {self.state} "$@"\n')
        _exe(bin_dir / "df", '#!/bin/sh\necho header\nif [ -e "$0.used" ]; then echo "x 1 1 1 50% /"; '
                             'else touch "$0.used"; echo "x 1 1 1 95% /"; fi\n')
        (bin_dir / "df.used").unlink(missing_ok=True)
        text = WATCHDOG.read_text(encoding="utf-8")
        for old, new in (("/var/log/cantops", str(self.base)),
                         ("/etc/logrotate.d/logrotate.rsyslog", str(self.conf)),
                         ("/etc/cron.hourly/logrotate-wlan", str(self.hourly_script()))):
            text = text.replace(old, new)
        assert "/etc/" not in text and "/var/log" not in text
        script = self.conf.with_name("log_watchdog.sh")
        _exe(script, text)
        cp = subprocess.run([str(script)], text=True, capture_output=True, timeout=60,
                            env=os.environ | {"TMPDIR": str(self.run_tmp), "PATH": f"{bin_dir}:/usr/bin:/bin"})
        assert (bin_dir / "df.used").exists()
        return cp

    def run(self, *args):
        return subprocess.run([str(LOGROTATE), *args, "-s", str(self.state), str(self.conf)],
                              text=True, capture_output=True, timeout=60)

    def copies(self, rel):
        path = self.base / rel
        return sorted(p.name for p in path.parent.glob(path.name + "-*"))


@pytest.fixture
def rotation(tmp_path):
    return Rotation(tmp_path)


def _next_second():
    # logrotate 는 time() 으로 회전본 이름을 만든다. time() 은 time.time() 보다 몇 ms 늦게 새 초로 넘어가므로
    # time.time() 으로 기다리면 앞 회전과 이름이 같을 수 있다. 같은 시계로 기다린다.
    clock = ctypes.CDLL(None).time
    clock.restype = ctypes.c_long
    now = clock(None)
    while clock(None) == now:
        time.sleep(0.02)


@needs_logrotate
@pytest.mark.parametrize("rel", BOTH_BLOCKS)
def test_a_log_over_the_limit_rotates_every_time_on_the_same_day(rotation, rel):
    under = 49 * 1024 * 1024
    small = rotation.write("logger.log", under)
    for expected in (1, 2, 3):
        rotation.write(rel)
        cp = rotation.hourly()
        assert cp.returncode == 0, cp.stderr
        assert len(rotation.copies(rel)) == expected
        _next_second()
    # 한도를 넘지 않은 로그는 그날 다시 돌리지 않는다.
    assert small.stat().st_size == under and rotation.copies("logger.log") == []
    # 가장 최근 회전본만 평문이고, 이름에는 날짜와 시각이 들어간다.
    names = rotation.copies(rel)
    stem = re.escape(Path(rel).name)
    assert [bool(re.fullmatch(stem + r"-\d{8}-\d{6}\.gz", n)) for n in names] == [True, True, False]
    assert re.fullmatch(stem + r"-\d{8}-\d{6}", names[-1])


@needs_logrotate
def test_the_hourly_check_leaves_small_logs_to_the_daily_rotation(rotation):
    """0시에 비어 있던 로그와 시계가 되돌아간 로그도 낮에는 두고, 통계 초기화 표시도 만들지 않는다."""
    small = ["ui.log", "sys.log", "stat/mlan0/snap.log"]
    paths = [rotation.write(rel, 10) for rel in small] + [rotation.write("kern.log")]
    mail = rotation.other / "mail.log"
    mail.write_text("line\n")
    yesterday, future = (time.strftime("%Y-%m-%d-0:0:1", time.localtime(time.time() + d * 86400)) for d in (-1, 3))
    rotation.state.write_text("logrotate state -- version 2\n" + "".join(
        f'"{p}" {future if p.name == "sys.log" else yesterday}\n' for p in [*paths, mail]))
    rotation.state.chmod(0o640)

    cp = rotation.hourly()

    assert cp.returncode == 0, cp.stderr
    assert {rel: len(rotation.copies(rel)) for rel in [*small, "kern.log"]} == {**dict.fromkeys(small, 0), "kern.log": 1}
    assert [p.name for p in rotation.other.iterdir()] == ["mail.log"]
    assert list(rotation.run_tmp.iterdir()) == []

    # 하루 한 번 회전은 그대로 이 로그들을 회전하고 통계 초기화를 부른다.
    assert rotation.run().returncode == 0
    assert [len(rotation.copies(rel)) for rel in small] == [1, 1, 1]
    assert sorted(p.name for p in rotation.run_tmp.iterdir()) == ["wifi_stat_init_f_mlan0", "wifi_stat_init_f_mlan1"]


@needs_logrotate
def test_the_disk_watchdog_rotates_only_large_logs_and_keeps_earlier_days(rotation):
    """파티션이 찬 채로 있으면 10분마다 돈다. 작은 로그까지 돌리면 회전본 자리가 그날 것으로 찬다."""
    earlier = {}
    for rel in BOTH_BLOCKS:
        live = rotation.write(rel, 1000)
        for i in range(1, KEEP + 1):
            stamp = time.strftime("%Y%m%d", time.localtime(time.time() - i * 86400))
            live.with_name(f"{live.name}-{stamp}-000000.gz").write_bytes(gzip.compress(b"day %d" % i))
        earlier[rel] = rotation.copies(rel)
        assert len(earlier[rel]) == KEEP

    for expected in (1, 2):
        rotation.write("sys.log")
        cp = rotation.watchdog()
        assert cp.returncode == 0, cp.stderr
        assert len(rotation.copies("sys.log")) == expected
        for rel in BOTH_BLOCKS:
            rotation.write(rel, 1000)
        _next_second()

    assert {rel: rotation.copies(rel) for rel in BOTH_BLOCKS} == earlier
    assert list(rotation.run_tmp.iterdir()) == []


@needs_logrotate
@pytest.mark.parametrize("rel", BOTH_BLOCKS)
def test_the_live_log_is_there_again_with_its_mode_after_a_rotation(rotation, rel):
    """매시 실행은 /etc/logrotate.conf 의 create 를 거치지 않으므로 이 설정에 있어야 한다."""
    live = rotation.write(rel)

    assert rotation.hourly().returncode == 0

    assert len(rotation.copies(rel)) == 1
    assert live.exists(), "회전 뒤 원본 로그가 없다"
    assert live.stat().st_size == 0 and live.stat().st_mode & 0o777 == 0o640


def _function(name):
    text = POSTINST.read_text(encoding="utf-8")
    head = f"{name}() {{\n"
    assert head in text, f"postinst 에 {name} 이 없다"
    body = text.split(head, 1)[1]
    end = body.find("\n}\n")
    assert end != -1
    return head + body[:end] + "\n}\n"


def _migrate(tmp_path, base):
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir(exist_ok=True)
    calls = tmp_path / "calls"
    calls.write_text("")
    _exe(bin_dir / "logger", '#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALLS"\n')
    cp = subprocess.run(
        ["bash", "-c", f'tag=postinst\nKEY=PKG\n{_function(RENAME)}{RENAME} "$1"\necho "rc=$?"\n', "t", str(base)],
        env=os.environ | {"PATH": f"{bin_dir}:/usr/bin:/bin", "CALLS": str(calls)},
        text=True, capture_output=True, timeout=30)
    assert (cp.returncode, cp.stdout, cp.stderr) == (0, "rc=0\n", "")
    return calls.read_text()


def _tree(base):
    return {p.relative_to(base).as_posix(): (p.read_bytes(), p.stat().st_mtime_ns)
            for p in base.rglob("*") if p.is_file()}


def test_upgrade_renames_old_copies_and_nothing_else(tmp_path):
    base = tmp_path / "cantops"
    renamed = {
        "kern.log-20261122": "kern.log-20261122-000000",
        "kern.log-20261121.gz": "kern.log-20261121-000000.gz",
        "stat/mlan0/stat.log-20261121.gz": "stat/mlan0/stat.log-20261121-000000.gz",
        "scan/mlan1/ap.log-20261122": "scan/mlan1/ap.log-20261122-000000",
    }
    kept = ["kern.log", "kern.log-20261122-101112", "kern.log-20261121-101112.gz", "kern.log-2026112",
            "kern.log-20261121.gz.1", "kern.log-20261121.bak", "journald/20261121/journal.log.gz",
            "journald/x.log-20261121", "backup/x.log-20261121.gz", "err/module_20261121_010203.log"]
    for i, rel in enumerate([*renamed, *kept]):
        (base / rel).parent.mkdir(parents=True, exist_ok=True)
        (base / rel).write_text(rel)
        os.utime(base / rel, (1_700_000_000 + i, 1_700_000_000 + i))
    before = _tree(base)

    log = _migrate(tmp_path, base)

    assert _tree(base) == {renamed.get(rel, rel): content for rel, content in before.items()}
    assert f"renamed {len(renamed)} rotated log(s)" in log
    # 다시 설치해도 그대로다.
    after = _tree(base)
    assert _migrate(tmp_path, base) == ""
    assert _tree(base) == after


def test_upgrade_keeps_both_copies_when_the_new_name_is_taken(tmp_path):
    base = tmp_path / "cantops"
    base.mkdir()
    (base / "kern.log-20261122").write_text("old")
    (base / "kern.log-20261122-000000").write_text("new")

    log = _migrate(tmp_path, base)

    assert (base / "kern.log-20261122").read_text() == "old"
    assert (base / "kern.log-20261122-000000").read_text() == "new"
    assert "kern.log-20261122" in log


def test_upgrade_without_a_log_directory_is_not_an_error(tmp_path):
    assert _migrate(tmp_path, tmp_path / "absent") == ""


def test_postinst_renames_after_removing_the_retired_stat_files():
    """옛 AP별 파일 정리는 -YYYYMMDD 이름으로 찾으므로 이름 바꾸기보다 먼저여야 한다."""
    text = POSTINST.read_text(encoding="utf-8")
    calls = [line.strip() for line in text.splitlines()
             if re.match(rf"\s+(cleanup_retired_stat_ap_logs|{RENAME}) /", line)]
    assert calls == ["cleanup_retired_stat_ap_logs /var/log/cantops/stat", f"{RENAME} /var/log/cantops"]


@needs_logrotate
@pytest.mark.parametrize("rel", BOTH_BLOCKS)
def test_old_copies_count_toward_the_limit_after_the_upgrade(rotation, tmp_path, rel):
    live = rotation.write(rel)
    for i in range(1, KEEP + 6):
        stamp = time.strftime("%Y%m%d", time.localtime(time.time() - i * 86400))
        old = live.with_name(f"{live.name}-{stamp}")
        if i == 1:  # delaycompress: 가장 최근 것만 평문
            old.write_bytes(b"day 1")
        else:
            old.with_name(old.name + ".gz").write_bytes(gzip.compress(b"day %d" % i))
    _migrate(tmp_path, rotation.base)

    for _ in range(2):
        rotation.write(rel)
        cp = rotation.run()
        assert cp.returncode == 0, cp.stderr
        _next_second()

    names = rotation.copies(rel)
    assert len(names) == KEEP
    assert [n for n in names if not n.endswith(".gz")] == names[-1:]
    # 최근 것부터 남는다: 오늘 두 개와 최근 KEEP-2일.
    oldest = time.strftime("%Y%m%d", time.localtime(time.time() - (KEEP - 2) * 86400))
    assert names[0] == f"{live.name}-{oldest}-000000.gz"


def test_cron_runs_the_hourly_folder_that_holds_the_wlan_rotation():
    active = [line.split(None, 6) for line in CRONTAB.read_text(encoding="utf-8").splitlines()
              if re.match(r"\s*[\d*]", line)]
    hourly = [f for f in active if "/etc/cron.hourly" in f[6]]
    assert len(hourly) == 1
    minute, hour, dom, mon, dow, user, command = hourly[0]
    assert (hour, dom, mon, dow, user) == ("*", "*", "*", "*", "root")
    assert command == "cd / && run-parts /etc/cron.hourly"
    # 00분에는 이미지의 logrotate.timer 가 자정 회전을 한다. 겹치면 상태 파일 잠금으로 한쪽이 실패한다.
    assert 0 < int(minute) < 60
    assert not any("/etc/cron.daily" in f[6] or "/etc/cron.weekly" in f[6] or "/etc/cron.monthly" in f[6]
                   for f in active)

    assert _hourly_script()


def test_journald_snapshots_keep_the_newest_days(tmp_path):
    base = tmp_path / "journald"
    text = SNAPSHOT.read_text(encoding="utf-8")
    for old, new in (("/var/log/cantops/journald", str(base)),
                     ("/run/journald_snapshot.lock", str(tmp_path / "lock"))):
        assert old in text
        text = text.replace(old, new)
    script = tmp_path / "journald_snapshot.sh"
    _exe(script, text)
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name in ("journalctl", "logger", "sync", "dpkg-query"):
        _exe(bin_dir / name, "#!/bin/sh\nexit 0\n")
    now = time.time()
    days = [time.strftime("%Y%m%d", time.localtime(now - i * 86400)) for i in range(1, KEEP + 6)]
    for i, day in enumerate(days, 1):
        (base / day).mkdir(parents=True)
        (base / day / "journal.log.gz").write_bytes(gzip.compress(b"x"))
        os.utime(base / day, (now - i * 86400, now - i * 86400))

    cp = subprocess.run(["bash", str(script)], env=os.environ | {"PATH": f"{bin_dir}:/usr/bin:/bin"},
                        text=True, capture_output=True, timeout=30)

    assert cp.returncode == 0, cp.stderr
    left = sorted((p.name for p in base.iterdir() if p.is_dir()), reverse=True)
    assert left == [time.strftime("%Y%m%d", time.localtime(now)), *days[:KEEP - 1]]
