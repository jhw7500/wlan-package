"""`wifi log dump [all|today]` · `wifi log clear [today|all]` · `wifi log reset` (#462).

wifi.sh 를 실제로 실행한다. 로그 트리는 WIFI_LOG_BASE, logrotate 설정은
WIFI_LOGROTATE_CONF, journald 스냅샷 잠금은 WIFI_JOURNALD_LOCK 으로 옮기고,
date·systemctl·logger·sync 는 PATH 스텁으로 고정한다. 대상 목록의 기대값은
이 파일의 독립 파서(_conf_patterns)가 출하 logrotate.rsyslog 에서 만든다.
"""
import calendar
import fcntl
import fnmatch
import gzip
import os
import re
import shutil
import subprocess
import tarfile
import threading
import time
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
WIFI = SCRIPTS / "wifi.sh"
EXTRACT = SCRIPTS / "wifi_log_extract.py"
WLAN_ROOT = SCRIPTS.parents[2]
LOGROTATE_CONF = WLAN_ROOT / "opt/wlan/config/logrotate.d/logrotate.rsyslog"
RSYSLOG_CONF = WLAN_ROOT / "opt/wlan/config/rsyslog.conf"
PREFIX = "/var/log/cantops/"

TODAY = "2026-11-08"
YESTERDAY = "2026-11-07"
TODAY_YMD = "20261108"
YESTERDAY_YMD = "20261107"
OLDER_YMD = "20261106"
# TZ=UTC 로 실행하므로 오늘 0시는 UTC 기준이다.
MIDNIGHT = calendar.timegm((2026, 11, 8, 0, 0, 0))
OLD_MTIME = MIDNIGHT - 12 * 3600
STAMP = "20261108_093000"

MAC_A = "02_00_00_00_00_01"
MAC_B = "02_00_00_00_00_02"
MAC_ORPHAN = "02_00_00_00_00_99"
ROTATED_RE = re.compile(r"-\d{8}(-\d{6})?(\.gz)?$")
SCRIPT_KEYWORDS = ("postrotate", "prerotate", "firstaction", "lastaction", "preremove")


def _conf_patterns(text):
    """logrotate 설정에서 /var/log/cantops/ 아래 경로 패턴을 고른다(시험 쪽 독립 구현)."""
    patterns, depth, in_script = [], 0, False
    for raw in text.splitlines():
        words = raw.split("#", 1)[0].replace("{", " { ").replace("}", " } ").split()
        if in_script:
            if words[:1] == ["endscript"]:
                in_script = False
            continue
        if depth and words[:1] and words[0] in SCRIPT_KEYWORDS:
            in_script = True
            continue
        for word in words:
            if word == "{":
                depth += 1
            elif word == "}":
                depth = max(depth - 1, 0)
            elif depth == 0 and word.startswith(PREFIX):
                rel = word[len(PREFIX):]
                if rel not in patterns:
                    patterns.append(rel)
    return patterns


def _line(day, clock, text):
    return f"{day} {clock}.000 {text}\n"


def _write(path, text, mtime=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    data = text.encode() if isinstance(text, str) else text
    if path.name.endswith(".gz"):
        data = gzip.compress(data)
    path.write_bytes(data)
    if mtime is not None:
        os.utime(path, (mtime, mtime))


def _exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


def _snapshot(base):
    return {
        p.relative_to(base).as_posix(): p.read_bytes()
        for p in base.rglob("*")
        if p.is_file() and not p.is_symlink()
    }


def _current_targets(base, patterns):
    found = set()
    for pattern in patterns:
        for path in base.glob(pattern):
            if path.is_file() and not ROTATED_RE.search(path.name):
                found.add(path.relative_to(base).as_posix())
    return found


def _rotated_targets(rels, patterns):
    found = set()
    for rel in rels:
        match = ROTATED_RE.search(rel)
        if match and any(fnmatch.fnmatchcase(rel[: match.start()], p) for p in patterns):
            found.add(rel)
    return found


class Tree:
    def __init__(self, tmp_path, conf_text=None, conf_path=None):
        self.tmp = tmp_path
        self.base = tmp_path / "cantops"
        self.base.mkdir()
        self.out = tmp_path / "out"
        self.out.mkdir()
        self.calls = tmp_path / "calls"
        self.lock = tmp_path / "journald_snapshot.lock"
        self.patterns = []
        if conf_path is None:
            conf_path = tmp_path / "logrotate.rsyslog"
            conf_path.write_text(conf_text if conf_text is not None else LOGROTATE_CONF.read_text())
        self.conf = conf_path
        bin_dir = tmp_path / "bin"
        bin_dir.mkdir()
        real_date = shutil.which("date")
        _exe(bin_dir / "logger", "#!/bin/sh\nexit 0\n")
        _exe(bin_dir / "sync", "#!/bin/sh\nexit 0\n")
        _exe(bin_dir / "systemctl", f'#!/bin/sh\nprintf "systemctl %s\\n" "$*" >> "{self.calls}"\nexit 0\n')
        _exe(
            bin_dir / "date",
            "#!/bin/sh\n"
            'case "$*" in\n'
            f'  "+%F %Y%m%d_%H%M%S") echo "{TODAY} {STAMP}" ;;\n'
            f'  "+%Y%m%d_%H%M%S") echo "{STAMP}" ;;\n'
            f'  "+%F") echo "{TODAY}" ;;\n'
            f'  *) exec "{real_date}" "$@" ;;\n'
            "esac\n",
        )
        self.env = os.environ | {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "WIFI_RUN_DIR": str(tmp_path / "run"),
            "WIFI_LOG_BASE": str(self.base),
            "WIFI_LOGROTATE_CONF": str(self.conf),
            "WIFI_JOURNALD_LOCK": str(self.lock),
            "WIFI_LOG_EXTRACT_SCRIPT": str(EXTRACT),
            "TZ": "UTC",
        }

    def run(self, *argv):
        return subprocess.run(
            ["bash", str(WIFI), *argv],
            env=self.env,
            cwd=self.out,
            text=True,
            capture_output=True,
            timeout=60,
        )

    def hup_calls(self):
        if not self.calls.exists():
            return []
        return [c for c in self.calls.read_text().splitlines() if "HUP" in c]


def _populate(base, patterns):
    """출하 설정의 대상마다 현재 파일을 만들고, 회전본·journald·err·상태 파일을 둔다."""
    for pattern in patterns + ["ping.log"]:
        names = [pattern]
        if "*" in pattern:
            stem = pattern.rsplit("/", 1)[0]
            names = [f"{stem}/stat.log", f"{stem}/snap.log", f"{stem}/{MAC_A}.log", f"{stem}/{MAC_B}.log"]
        for rel in names:
            _write(base / rel, _line(YESTERDAY, "23:59:58", f"old {rel}") + _line(TODAY, "09:00:00", f"new {rel}"))
    block = (
        _line(YESTERDAY, "23:59:00", "[scan] old block") + "  old-cont-1\n"
        + _line(TODAY, "09:00:00", "[scan] new block") + "  new-cont-1\n  new-cont-2\n"
    )
    _write(base / "scan/mlan0/ap.log", block)
    _write(base / "scan/mlan1/ap.log", block.replace("[scan]", "[scan1]"))
    # 오늘 레코드가 없는 대상(쓰는 곳 없는 gmgmt.log) — dump today 에서 빠져야 한다
    _write(base / "mgmt/mlan1/gmgmt.log", _line(YESTERDAY, "23:59:58", "old only"))
    # 회전본: 오늘 회전한 평문과 .gz(전날 줄 + 자정 직후 줄), 옛 회전본, HUP 실패로 오늘도 쓰인 옛 이름 회전본
    _write(base / f"kern.log-{TODAY_YMD}", _line(YESTERDAY, "12:00:00", "kern yesterday") + _line(TODAY, "00:00:01", "kern straggler"))
    _write(base / f"radio.log-{TODAY_YMD}.gz", _line(YESTERDAY, "12:00:00", "radio yesterday") + _line(TODAY, "00:00:02", "radio straggler"))
    _write(base / f"kern.log-{YESTERDAY_YMD}.gz", _line("2026-11-06", "12:00:00", "kern older"), OLD_MTIME)
    _write(base / f"sys.log-{YESTERDAY_YMD}.gz", _line(TODAY, "08:00:00", "misdated but old copy"), OLD_MTIME)
    _write(base / f"logger.log-{YESTERDAY_YMD}", _line(YESTERDAY, "23:00:00", "logger yesterday") + _line(TODAY, "10:00:00", "logger after failed HUP"), MIDNIGHT + 10 * 3600)
    _write(base / f"stat/mlan1/{MAC_ORPHAN}.log-{YESTERDAY_YMD}.gz", _line(YESTERDAY, "12:00:00", "orphan ap"), OLD_MTIME)
    _write(base / f"stat/mlan0/{MAC_A}.log-{OLDER_YMD}.gz", _line("2026-11-05", "12:00:00", "mac older"), OLD_MTIME)
    # 시각이 붙은 이름(#627): 오늘 두 번 회전한 로그, 옛 회전본, HUP 실패로 오늘도 쓰인 옛 이름 회전본
    _write(base / f"cpu/cpu.log-{TODAY_YMD}-000001.gz", _line(YESTERDAY, "12:00:00", "cpu yesterday") + _line(TODAY, "00:00:00", "cpu first"))
    _write(base / f"cpu/cpu.log-{TODAY_YMD}-080100", _line(TODAY, "08:00:00", "cpu second"))
    _write(base / f"wpa/mlan0/wpa.log-{YESTERDAY_YMD}-230100.gz", _line(TODAY, "08:00:00", "misdated but old copy"), OLD_MTIME)
    _write(base / f"summary/summary.log-{YESTERDAY_YMD}-230100", _line(YESTERDAY, "23:00:00", "summary yesterday") + _line(TODAY, "10:00:00", "summary after failed HUP"), MIDNIGHT + 10 * 3600)
    # journald 스냅샷과 커서
    _write(base / "journald/.cursor", "s=cursor\n")
    _write(base / "journald/.cursor.bak", "s=cursor-bak\n")
    _write(base / f"journald/{OLDER_YMD}/journal.log.gz", f"{'2026-11-06'}T12:00:00+0000 host kernel: older\n", OLD_MTIME)
    _write(base / f"journald/{YESTERDAY_YMD}/journal.log.gz", f"{YESTERDAY}T12:00:00+0000 host kernel: yesterday\n", OLD_MTIME)
    _write(
        base / f"journald/{TODAY_YMD}/journal.log",
        f"{YESTERDAY}T23:59:59+0000 host kernel: before midnight\n"
        f"{TODAY}T09:00:00+0000 host wpa_supplicant[1]: mlan0: SME: Trying to authenticate\n",
    )
    # err/ 과 상태 파일, 대상이 아닌 파일
    _write(base / f"err/module_{TODAY_YMD}_090000.log", "[  1.0] dmesg\n")
    _write(base / f"err/module_{YESTERDAY_YMD}_120000.log", "[  2.0] dmesg\n")
    _write(base / "json/mlan0/link.json", '{"state": 1}\n')
    _write(base / "base_mac", "02:00:00:00:00:00\n")
    _write(base / ".fake-hwclock.data", "2026-11-08 09:00:00\n")
    _write(base / f"backup/cfg-{YESTERDAY_YMD}.tar.gz", b"backup")
    _write(base / "fw_watch.state", "ok\n")
    _write(base / "capture/x.pcap", b"pcap")
    _write(base / "other.log", _line(TODAY, "09:00:00", "not a target"))


@pytest.fixture
def shipped(tmp_path):
    patterns = _conf_patterns(LOGROTATE_CONF.read_text())
    tree = Tree(tmp_path)
    _populate(tree.base, patterns)
    tree.patterns = patterns
    return tree


def test_shipped_conf_parser_sees_known_targets():
    patterns = _conf_patterns(LOGROTATE_CONF.read_text())
    assert {"kern.log", "radio.log", "wpa/mlan0/wpa.log", "stat/mlan0/*.log", "stat/mlan1/*.log"} <= set(patterns)
    assert not any(p.startswith("/") or ".." in p.split("/") for p in patterns)


@pytest.mark.parametrize("argv", [["log", "clear", "today"], ["log", "clear"]])
def test_clear_today_empties_exactly_the_logrotate_targets_and_global_ping(shipped, argv):
    before = _snapshot(shipped.base)
    expected = _current_targets(shipped.base, shipped.patterns + ["ping.log"])
    assert {"radio.log", "ping.log", f"stat/mlan0/{MAC_A}.log", "stat/mlan1/snap.log"} <= expected

    cp = shipped.run(*argv)

    assert cp.returncode == 0, cp.stderr
    after = _snapshot(shipped.base)
    assert set(after) == set(before)
    emptied = {rel for rel in after if after[rel] == b"" and before[rel] != b""}
    assert emptied == expected
    assert all(after[rel] == before[rel] for rel in before if rel not in expected)
    assert shipped.hup_calls() == ["systemctl kill -s HUP rsyslog"]
    assert f"Cleared {len(expected)} log(s)" in cp.stdout


def test_clear_all_also_removes_rotated_copies_of_targets_only(shipped):
    before = _snapshot(shipped.base)
    rotated = _rotated_targets(before, shipped.patterns + ["ping.log"])
    assert {f"kern.log-{TODAY_YMD}", f"stat/mlan1/{MAC_ORPHAN}.log-{YESTERDAY_YMD}.gz",
            f"cpu/cpu.log-{TODAY_YMD}-080100", f"cpu/cpu.log-{TODAY_YMD}-000001.gz"} <= rotated

    cp = shipped.run("log", "clear", "all")

    assert cp.returncode == 0, cp.stderr
    after = _snapshot(shipped.base)
    assert set(before) - set(after) == rotated
    current = _current_targets(shipped.base, shipped.patterns + ["ping.log"])
    assert all(after[rel] == b"" for rel in current)
    kept = set(before) - rotated - current
    assert all(after[rel] == before[rel] for rel in kept)
    assert f"backup/cfg-{YESTERDAY_YMD}.tar.gz" in kept and f"journald/{TODAY_YMD}/journal.log" in kept
    assert f"removed {len(rotated)} rotated file(s)" in cp.stdout
    assert shipped.hup_calls() == ["systemctl kill -s HUP rsyslog"]


def test_reset_also_removes_journald_snapshots_and_err_but_keeps_state(shipped):
    before = _snapshot(shipped.base)
    rotated = _rotated_targets(before, shipped.patterns + ["ping.log"])
    journald = {rel for rel in before if re.match(r"journald/\d{8}/", rel)}
    errs = {rel for rel in before if rel.startswith("err/")}
    state = {"journald/.cursor", "journald/.cursor.bak", "json/mlan0/link.json", "base_mac",
             ".fake-hwclock.data", f"backup/cfg-{YESTERDAY_YMD}.tar.gz", "fw_watch.state",
             "capture/x.pcap", "other.log"}

    cp = shipped.run("log", "reset")

    assert cp.returncode == 0, cp.stderr
    after = _snapshot(shipped.base)
    assert set(before) - set(after) == rotated | journald | errs
    assert all(after[rel] == before[rel] for rel in state)
    assert not any((shipped.base / "journald" / d).exists() for d in (OLDER_YMD, YESTERDAY_YMD, TODAY_YMD))
    assert all(after[rel] == b"" for rel in _current_targets(shipped.base, shipped.patterns + ["ping.log"]))
    assert "3 journald snapshot(s)" in cp.stdout and "2 err file(s)" in cp.stdout


def test_reset_waits_for_the_journald_snapshot_lock(shipped):
    fd = os.open(shipped.lock, os.O_CREAT | os.O_RDWR, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)

    def release():
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)

    timer = threading.Timer(1.5, release)
    timer.start()
    started = time.monotonic()
    cp = shipped.run("log", "reset")
    elapsed = time.monotonic() - started
    timer.join()

    assert cp.returncode == 0, cp.stderr
    assert elapsed >= 1.4
    assert not (shipped.base / "journald" / TODAY_YMD).exists()
    assert (shipped.base / "journald/.cursor").exists()


def test_target_list_follows_the_logrotate_conf(tmp_path):
    conf = (
        "# /var/log/cantops/commented.log\n"
        "/var/log/cantops/a.log /var/log/cantops/b.log\n"
        "/var/log/cantops/sub/c.log {\n"
        "    daily\n"
        "    postrotate\n"
        "        echo /var/log/cantops/in_script.log {\n"
        "    endscript\n"
        "}\n"
        "/var/log/other.log\n"
        "{\n    weekly\n}\n"
        "/var/log/cantops/glob/*.log\n"
        "{\n}\n"
    )
    tree = Tree(tmp_path, conf_text=conf)
    assert _conf_patterns(conf) == ["a.log", "b.log", "sub/c.log", "glob/*.log"]
    for rel in ["a.log", "b.log", "sub/c.log", "glob/x.log", "glob/y.log", "glob/z.txt",
                "ping.log", "commented.log", "in_script.log", "other.log"]:
        _write(tree.base / rel, _line(TODAY, "09:00:00", rel))
    before = _snapshot(tree.base)

    cp = tree.run("log", "clear", "today")

    assert cp.returncode == 0, cp.stderr
    after = _snapshot(tree.base)
    emptied = {rel for rel in after if after[rel] == b""}
    assert emptied == {"a.log", "b.log", "sub/c.log", "glob/x.log", "glob/y.log", "ping.log"}
    assert all(after[rel] == before[rel] for rel in before if rel not in emptied)


@pytest.mark.parametrize("conf_state", ["missing", "no-cantops-entry"])
@pytest.mark.parametrize("argv", [["log", "clear", "today"], ["log", "clear", "all"], ["log", "reset"], ["log", "dump", "today"]])
def test_unusable_conf_fails_without_touching_logs(tmp_path, conf_state, argv):
    if conf_state == "missing":
        tree = Tree(tmp_path, conf_path=tmp_path / "absent.conf")
    else:
        tree = Tree(tmp_path, conf_text="/var/log/other.log\n{\n    daily\n}\n")
    _populate(tree.base, _conf_patterns(LOGROTATE_CONF.read_text()))
    before = _snapshot(tree.base)

    cp = tree.run(*argv)

    assert cp.returncode != 0
    assert "log targets unavailable" in cp.stderr
    assert _snapshot(tree.base) == before
    assert tree.hup_calls() == []
    assert list(tree.out.iterdir()) == []


@pytest.mark.parametrize("argv", [["log", "dump"], ["log", "dump", "all"]])
def test_dump_and_dump_all_archive_everything_but_the_config_backups(shipped, argv):
    """backup/ 에는 `wifi backup` 이 만든 /etc 사본이 있다. 로그와 함께 나가면 안 된다."""
    _write(shipped.base / "backup/etc.tar.gz", b"wpa psk")
    _write(shipped.base / "err/backup/kept.log", "same name elsewhere\n")
    tree = _snapshot(shipped.base)
    expected = {f"cantops/{rel}" for rel in tree if not rel.startswith("backup/")}
    assert len(expected) == len(tree) - 2

    cp = shipped.run(*argv)

    assert cp.returncode == 0, cp.stderr
    assert "backup (config backups may contain passwords)" in cp.stdout
    archive = shipped.out / f"cantops_log_{STAMP}.tar.gz"
    with tarfile.open(archive) as tar:
        members = {m.name for m in tar.getmembers() if m.isfile()}
    assert members == expected


@pytest.mark.parametrize("inside", [False, True], ids=["elsewhere", "in-log-dir"])
def test_dump_leaves_out_earlier_dumps(shipped, inside):
    """0.8.18 까지의 묶음에는 backup/etc.tar.gz 가 들어 있을 수 있다. 로그 폴더에 남아 있어도 새 묶음에 담지 않는다."""
    earlier = ["cantops_log_20261101_000000.tar.gz", "err/cantops_log_20261102_000000.tar.gz"]
    for rel in earlier:
        _write(shipped.base / rel, b"old dump")
    _write(shipped.base / "cantops_log_note.txt", "not an archive\n")
    expected = {f"cantops/{rel}" for rel in _snapshot(shipped.base)
                if not rel.startswith("backup/") and rel not in earlier}
    if inside:
        shipped.out = shipped.base

    cp = shipped.run("log", "dump")

    assert cp.returncode == 0, cp.stderr
    assert "Skipped earlier dumps" in cp.stdout
    with tarfile.open(shipped.out / f"cantops_log_{STAMP}.tar.gz") as tar:
        members = {m.name for m in tar.getmembers() if m.isfile()}
    assert members == expected
    assert all((shipped.base / rel).exists() for rel in earlier)


def test_dump_does_not_count_itself_as_an_earlier_dump(shipped):
    shipped.out = shipped.base

    cp = shipped.run("log", "dump")

    assert cp.returncode == 0, cp.stderr
    assert "earlier dumps" not in cp.stdout


# 디스크가 차면 압축이 잘리고, 읽는 중에 파일이 줄면 압축은 정상으로 닫히고 안의 tar 만 그 파일 중간에서 끝난다.
# 묶음의 절반이 큰 파일 안에 오도록 BIG 을 함께 묶는다.
BIG = 1 << 20
CUTS = {"disk-full": 'truncate -s 200 "$2"',
        "short-read": f'gzip -dc "$2" | head -c {BIG // 2} | gzip > "$2.cut" && mv "$2.cut" "$2"'}


def _tar_stub(path, rc, cut="", only="*"):
    """실제 tar 로 묶은 뒤 이름이 only 에 맞는 묶음을 cut 으로 자르고 rc 로 끝난다. 읽기는 그대로 넘긴다."""
    real = shutil.which("tar")
    _exe(path, f'#!/bin/sh\ncase "$1" in -t*) exec "{real}" "$@" ;; esac\n"{real}" "$@" || exit 9\n'
               f'case "$2" in {only}) {cut or ":"}; exit {rc} ;; esac\n')


@pytest.mark.parametrize("cut", CUTS)
def test_dump_fails_when_the_archive_was_cut_short(shipped, cut):
    """보드의 BusyBox tar 는 두 경우 모두 1 로 끝난다. 잘린 묶음을 성공으로 알리면 안 된다."""
    _write(shipped.base / "big.log", bytes(BIG))
    _tar_stub(shipped.tmp / "bin/tar", 1, CUTS[cut])

    cp = shipped.run("log", "dump")

    assert cp.returncode == 1
    assert "Compressed" not in cp.stdout
    assert "tar failed (rc=1)" in cp.stderr
    assert list(shipped.out.iterdir()) == []


def test_dump_accepts_a_complete_archive_with_a_warning(shipped):
    """GNU tar 는 읽는 중에 로그가 바뀌면 1 로 끝나지만 묶음은 온전하다."""
    _tar_stub(shipped.tmp / "bin/tar", 1)

    cp = shipped.run("log", "dump")

    assert cp.returncode == 0, cp.stderr
    assert (shipped.out / f"cantops_log_{STAMP}.tar.gz").exists()


# --- backup.sh ---------------------------------------------------------------


class Backup:
    """backup.sh 사본. 백업 대상 네 경로를 임시 트리로 옮긴다."""

    def __init__(self, tmp_path):
        self.root = tmp_path / "root"
        for rel in ("var/log/cantops/journald/20261108/journal.log", "var/log/cantops/logger.log",
                    "usr/local/a", "opt/wlan/b", "etc/c"):
            _write(self.root / rel, rel)
        self.dir = self.root / "var/log/cantops/backup"
        source = (SCRIPTS / "backup.sh").read_text()
        for path in ("/var/log/cantops", "/usr/local", "/opt/wlan", "/etc"):
            assert path in source
            source = re.sub(rf"(?<![\w.]){re.escape(path)}(?=[\s/}}])", f"{self.root}{path}", source)
        self.script = tmp_path / "backup.sh"
        self.script.write_text(source)
        self.bin = tmp_path / "bin"
        self.bin.mkdir()
        _exe(self.bin / "logger", "#!/bin/sh\nexit 0\n")

    def run(self):
        return subprocess.run(["bash", str(self.script), str(self.dir)], text=True, capture_output=True, timeout=30,
                              env=os.environ | {"PATH": f"{self.bin}:{os.environ['PATH']}"})

    def members(self, name):
        with tarfile.open(self.dir / name) as tar:
            return [m.name for m in tar.getmembers() if m.isfile()]


ARCHIVES = {"logs.tar.gz", "journald.tar.gz", "local.tar.gz", "wlan.tar.gz", "etc.tar.gz"}


@pytest.fixture
def backup(tmp_path):
    return Backup(tmp_path)


def test_backup_writes_every_archive_and_never_nests_older_backups(backup):
    for _ in range(2):  # 두 번째에는 앞서 만든 백업이 폴더에 있다
        cp = backup.run()
        assert cp.returncode == 0, cp.stderr
        assert cp.stdout.splitlines()[-1] == "complete"
    assert {p.name for p in backup.dir.iterdir()} == ARCHIVES
    names = backup.members("logs.tar.gz")
    assert any(n.endswith("cantops/logger.log") for n in names)
    assert not [n for n in names if "/cantops/backup/" in n]


def test_backup_excludes_itself_in_the_form_busybox_tar_matches(backup):
    """BusyBox tar 는 앞의 / 를 뗀 이름과 패턴을 비교한다(1.36.1 archival/tar.c writeFileToTarball)."""
    _exe(backup.bin / "tar", f'#!/bin/sh\necho "$*" >> "{backup.root}/tar.calls"\n'
                             f'exec "{shutil.which("tar")}" "$@"\n')
    assert backup.run().returncode == 0
    excludes = re.findall(r"--exclude=(\S+)", (backup.root / "tar.calls").read_text())
    assert excludes == [str(backup.dir).lstrip("/")]


@pytest.mark.parametrize("rc,cut", [(1, "disk-full"), (1, "short-read"), (2, "disk-full")])
def test_backup_reports_the_archive_that_failed_and_still_makes_the_others(backup, rc, cut):
    _write(backup.root / "usr/local/a", bytes(BIG))
    _tar_stub(backup.bin / "tar", rc, CUTS[cut], "*/local.tar.gz")
    cp = backup.run()
    assert cp.returncode == 1
    assert "complete" not in cp.stdout.splitlines()
    assert cp.stderr.splitlines()[-1] == "Error: backup failed: local.tar.gz"
    assert any(n.endswith("etc/c") for n in backup.members("etc.tar.gz"))


def test_backup_accepts_a_complete_archive_with_a_warning(backup):
    _tar_stub(backup.bin / "tar", 1)
    cp = backup.run()
    assert cp.returncode == 0, cp.stderr
    assert {p.name for p in backup.dir.iterdir()} == ARCHIVES


def test_backup_without_a_usable_directory_fails(backup):
    backup.dir.write_text("not a directory")
    cp = backup.run()
    assert cp.returncode == 1
    assert "complete" not in cp.stdout


def test_backup_without_journald_snapshots_is_complete(backup):
    shutil.rmtree(backup.root / "var/log/cantops/journald")
    cp = backup.run()
    assert cp.returncode == 0, cp.stderr
    assert {p.name for p in backup.dir.iterdir()} == ARCHIVES - {"journald.tar.gz"}


def _today_members(tree):
    cp = tree.run("log", "dump", "today")
    assert cp.returncode == 0, cp.stderr
    archive = tree.out / f"cantops_log_today_{STAMP}.tar.gz"
    assert str(archive) in cp.stdout
    members = {}
    with tarfile.open(archive) as tar:
        for member in tar.getmembers():
            if member.isfile():
                reader = tar.extractfile(member)
                assert reader is not None
                members[member.name] = reader.read()
    return members


def test_dump_today_keeps_only_todays_records_with_their_paths(shipped):
    members = _today_members(shipped)

    current = _current_targets(shipped.base, shipped.patterns + ["ping.log"])
    assert "mgmt/mlan1/gmgmt.log" in current
    current -= {"mgmt/mlan1/gmgmt.log"}
    for rel in current - {"scan/mlan0/ap.log", "scan/mlan1/ap.log"}:
        assert members[f"cantops/{rel}"] == _line(TODAY, "09:00:00", f"new {rel}").encode()
    block = _line(TODAY, "09:00:00", "[scan] new block") + "  new-cont-1\n  new-cont-2\n"
    assert members["cantops/scan/mlan0/ap.log"] == block.encode()
    assert members["cantops/scan/mlan1/ap.log"] == block.replace("[scan]", "[scan1]").encode()
    assert members[f"cantops/kern.log-{TODAY_YMD}"] == _line(TODAY, "00:00:01", "kern straggler").encode()
    assert members[f"cantops/radio.log-{TODAY_YMD}"] == _line(TODAY, "00:00:02", "radio straggler").encode()
    assert members[f"cantops/journald/{TODAY_YMD}/journal.log"] == (
        f"{TODAY}T09:00:00+0000 host wpa_supplicant[1]: mlan0: SME: Trying to authenticate\n".encode()
    )
    assert members[f"cantops/cpu/cpu.log-{TODAY_YMD}-000001"] == _line(TODAY, "00:00:00", "cpu first").encode()
    assert members[f"cantops/cpu/cpu.log-{TODAY_YMD}-080100"] == _line(TODAY, "08:00:00", "cpu second").encode()
    expected_names = (
        {f"cantops/{rel}" for rel in current}
        | {f"cantops/cpu/cpu.log-{TODAY_YMD}-000001", f"cantops/cpu/cpu.log-{TODAY_YMD}-080100",
           f"cantops/summary/summary.log-{YESTERDAY_YMD}-230100"}
        | {f"cantops/kern.log-{TODAY_YMD}", f"cantops/radio.log-{TODAY_YMD}",
           f"cantops/logger.log-{YESTERDAY_YMD}", f"cantops/journald/{TODAY_YMD}/journal.log"}
    )
    assert set(members) == expected_names


def test_dump_today_reads_an_old_named_copy_still_written_today(shipped):
    members = _today_members(shipped)

    assert members[f"cantops/logger.log-{YESTERDAY_YMD}"] == _line(TODAY, "10:00:00", "logger after failed HUP").encode()
    assert f"cantops/sys.log-{YESTERDAY_YMD}" not in members
    assert members[f"cantops/summary/summary.log-{YESTERDAY_YMD}-230100"] == _line(TODAY, "10:00:00", "summary after failed HUP").encode()
    assert f"cantops/wpa/mlan0/wpa.log-{YESTERDAY_YMD}-230100" not in members


def test_a_wide_glob_does_not_empty_rotated_copies(tmp_path):
    """현재 파일을 고를 때 두 이름 형식의 회전본을 모두 뺀다."""
    tree = Tree(tmp_path, conf_text="/var/log/cantops/wide/*\n{\n}\n")
    rotated = [f"wide/a.log-{YESTERDAY_YMD}", f"wide/a.log-{YESTERDAY_YMD}.gz",
               f"wide/a.log-{YESTERDAY_YMD}-230100", f"wide/a.log-{YESTERDAY_YMD}-220100.gz"]
    for rel in ["wide/a.log", *rotated]:
        _write(tree.base / rel, _line(YESTERDAY, "09:00:00", rel))
    before = _snapshot(tree.base)

    cp = tree.run("log", "clear", "today")

    assert cp.returncode == 0, cp.stderr
    after = _snapshot(tree.base)
    assert {rel for rel in after if after[rel] == b""} == {"wide/a.log"}
    assert all(after[rel] == before[rel] for rel in rotated)


def test_dump_rejects_an_unknown_scope(shipped):
    cp = shipped.run("log", "dump", "week")

    assert cp.returncode != 0
    assert list(shipped.out.iterdir()) == []


def test_every_rsyslog_cantops_file_is_a_logrotate_target_or_global_ping():
    patterns = _conf_patterns(LOGROTATE_CONF.read_text())
    destinations = set()
    for raw in RSYSLOG_CONF.read_text().splitlines():
        line = raw.strip()
        if line.startswith("#"):
            continue
        destinations.update(m.group(1) for m in re.finditer(r'file="/var/log/cantops/([^"]+)"', line))
        match = re.search(r"\s-?/var/log/cantops/(\S+)\s*$", line)
        if match:
            destinations.add(match.group(1))
    assert {"radio.log", "kern.log", "wpa/mlan0/wpa.log", "ping.log"} <= destinations

    uncovered = sorted(
        d for d in destinations
        if d != "ping.log" and not any(fnmatch.fnmatchcase(d, p) for p in patterns)
    )
    assert uncovered == []
