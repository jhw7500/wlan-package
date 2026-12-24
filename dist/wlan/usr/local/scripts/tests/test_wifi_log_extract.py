import gzip
import os
import subprocess
import sys
import tarfile
import time
from datetime import date, datetime
from pathlib import Path

import pytest


SCRIPT_DIR = Path(__file__).resolve().parents[1]
SCRIPT = SCRIPT_DIR / "wifi_log_extract.py"
sys.path.insert(0, str(SCRIPT_DIR))

import wifi_log_extract


def test_time_only_uses_supplied_current_date():
    start, end = wifi_log_extract.normalize_range(
        "13:03", "13:23:45", today=date(2026, 7, 30)
    )

    assert start == datetime(2026, 7, 30, 13, 3, 0)
    assert end == datetime(2026, 7, 30, 13, 23, 45)


def test_full_datetime_does_not_use_current_date():
    start, end = wifi_log_extract.normalize_range(
        "2026-07-21 23:59", "2026-07-22 00:01:00",
        today=date(2030, 1, 1),
    )

    assert start == datetime(2026, 7, 21, 23, 59)
    assert end == datetime(2026, 7, 22, 0, 1)


@pytest.mark.parametrize(
    "start,end",
    [
        ("25:00", "26:00"),
        ("2026-02-30 10:00", "2026-02-30 11:00"),
        ("2026/07/30 10:00", "2026-07-30 11:00"),
        ("14:00", "13:00"),
    ],
)
def test_invalid_ranges_are_rejected(start, end):
    with pytest.raises(wifi_log_extract.RangeError):
        wifi_log_extract.normalize_range(
            start, end, today=date(2026, 7, 30)
        )


def test_extract_preserves_plain_and_legacy_multiline_records(tmp_path):
    source = tmp_path / "ap.log"
    source.write_text(
        "[2026-07-30 12:59:59]\n"
        "old body\n"
        "2026-07-30 13:00:00\n"
        "new body 1\n"
        "new body 2\n"
        "===== 2026-07-30 13:10:00 =====\n"
        "legacy snap body\n"
        "[2026-07-30 13:20:01]\n"
        "late body\n"
    )
    destination = tmp_path / "out.log"

    written = wifi_log_extract.extract_file(
        source,
        destination,
        datetime(2026, 7, 30, 13, 0),
        datetime(2026, 7, 30, 13, 20),
    )

    expected = (
        "2026-07-30 13:00:00\n"
        "new body 1\n"
        "new body 2\n"
        "===== 2026-07-30 13:10:00 =====\n"
        "legacy snap body\n"
    )
    assert destination.read_text() == expected
    assert written == len(expected.encode())


def test_extract_includes_millisecond_lines_at_end_second(tmp_path):
    source = tmp_path / "logger.log"
    source.write_text(
        "2026-07-30 13:19:59.999 before\n"
        "2026-07-30 13:20:00.999 included\n"
        "2026-07-30 13:20:01.000 excluded\n"
    )
    destination = tmp_path / "out.log"

    wifi_log_extract.extract_file(
        source,
        destination,
        datetime(2026, 7, 30, 13, 20),
        datetime(2026, 7, 30, 13, 20),
    )

    assert destination.read_text() == (
        "2026-07-30 13:20:00.999 included\n"
    )


def _rotated_tree(base):
    """10:01 과 11:01 에 회전한 ap.log. 먼저 회전한 것은 압축돼 있다."""
    base.mkdir()
    (base / "ap.log-20260730-000001.gz").write_bytes(gzip.compress(b"2026-07-29 23:00:00 yesterday\n"))
    (base / "ap.log-20260730-100100.gz").write_bytes(gzip.compress(
        b"2026-07-30 08:00:00 early\n2026-07-30 09:10:00 A\nA body\n"))
    (base / "ap.log-20260730-110100").write_bytes(b"A tail\n2026-07-30 10:30:00 B\n")
    (base / "ap.log").write_bytes(b"2026-07-30 11:30:00 C\n2026-07-30 12:30:00 late\n")
    for name in ("ap.log-20260730-100100.bak", "ap.log.old", "map.log-20260730-100100"):
        (base / name).write_bytes(b"2026-07-30 09:20:00 not a rotated copy\n")
    return base / "ap.log"


def _extract_cli(source, output, start="2026-07-30 09:00", end="2026-07-30 12:00"):
    return subprocess.run(
        [sys.executable, str(SCRIPT), "--iface", "mlan0", "--start", start, "--end", end,
         "--output", str(output), str(source)], text=True, capture_output=True, check=False)


def test_extract_reads_the_copies_rotated_within_the_range(tmp_path):
    """로그가 크기 때문에 낮에 회전해도 그날 앞부분이 빠지지 않는다(#627)."""
    output = tmp_path / "out"

    result = _extract_cli(_rotated_tree(tmp_path / "logs"), output)

    assert (result.returncode, result.stderr) == (0, "")
    assert [p.name for p in output.iterdir()] == ["ap.log"]
    assert (output / "ap.log").read_text() == (
        "2026-07-30 09:10:00 A\nA body\nA tail\n2026-07-30 10:30:00 B\n2026-07-30 11:30:00 C\n")


def test_extract_reports_an_unreadable_copy_and_keeps_the_rest(tmp_path):
    source = _rotated_tree(tmp_path / "logs")
    broken = source.with_name("ap.log-20260730-100100.gz")
    broken.write_bytes(broken.read_bytes()[:-12])
    output = tmp_path / "out"

    result = _extract_cli(source, output)

    assert result.returncode == 0
    assert result.stderr.startswith("Warning: ") and str(broken) in result.stderr
    assert (output / "ap.log").read_text().endswith(
        "2026-07-30 10:30:00 B\n2026-07-30 11:30:00 C\n")


def _rotate(source, stamp):
    """logrotate(delaycompress)가 하는 순서: 앞 회전본을 압축하고, 현재 파일의 이름을 바꾸고, 새로 만든다."""
    for plain in source.parent.glob(f"{source.name}-????????-??????"):
        if plain.is_file():
            plain.with_name(plain.name + ".gz").write_bytes(gzip.compress(plain.read_bytes()))
            plain.unlink()
    source.rename(source.with_name(f"{source.name}-{stamp}"))
    source.write_bytes(b"2026-07-30 23:00:00 after the rotation\n")


def _run_and_rotate_while_reading(argv, fifo, source):
    """회전본 자리에 둔 FIFO 를 도구가 읽기 시작했을 때 ``source`` 를 회전한다."""
    os.mkfifo(fifo)
    proc = subprocess.Popen(argv, text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        for _ in range(500):
            try:
                fd = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
                break
            except OSError:
                assert proc.poll() is None, proc.communicate()
                time.sleep(0.02)
        else:
            pytest.fail("the tool did not read the rotated copy")
        _rotate(source, "20260730-120100")
        os.write(fd, b"2026-07-30 09:05:00 first\n")
        os.close(fd)
        out, err = proc.communicate(timeout=30)
    finally:
        proc.kill()
    return proc.returncode, out, err


def test_extract_keeps_records_when_the_log_rotates_while_it_reads(tmp_path):
    """읽는 도중 회전하면 현재 파일은 이름이 바뀌고, 앞 회전본은 압축되며 이름이 바뀐다."""
    source = _rotated_tree(tmp_path / "logs")
    output = tmp_path / "out"

    rc, _, err = _run_and_rotate_while_reading(
        [sys.executable, str(SCRIPT), "--iface", "mlan0", "--start", "2026-07-30 09:00",
         "--end", "2026-07-30 12:00", "--output", str(output), str(source)],
        source.with_name("ap.log-20260730-000500"), source)

    assert (rc, err) == (0, "")
    assert (output / "ap.log").read_text() == (
        "2026-07-30 09:05:00 first\n2026-07-30 09:10:00 A\nA body\nA tail\n"
        "2026-07-30 10:30:00 B\n2026-07-30 11:30:00 C\n")


def test_extract_reads_a_log_once_when_it_rotates_before_the_copies_are_listed(tmp_path, monkeypatch):
    source = _rotated_tree(tmp_path / "logs")
    listing = wifi_log_extract.rotated_copies

    def rotate_then_list(*args):
        _rotate(source, "20260730-120100")
        return listing(*args)

    monkeypatch.setattr(wifi_log_extract, "rotated_copies", rotate_then_list)
    wifi_log_extract.extract_file(source, tmp_path / "out", datetime(2026, 7, 30, 9), datetime(2026, 7, 30, 12))

    assert (tmp_path / "out").read_text() == (
        "2026-07-30 09:10:00 A\nA body\nA tail\n2026-07-30 10:30:00 B\n2026-07-30 11:30:00 C\n")


def test_extract_reads_a_copy_once_while_it_is_being_compressed(tmp_path):
    """logrotate 는 .gz 를 다 쓴 뒤에 원본을 지운다. 그 사이에는 둘 다 있고 .gz 는 덜 쓰였다."""
    source = _rotated_tree(tmp_path / "logs")
    plain = source.with_name("ap.log-20260730-110100")
    plain.with_name(plain.name + ".gz").write_bytes(gzip.compress(plain.read_bytes())[:-12])

    result = _extract_cli(source, tmp_path / "out")

    assert (result.returncode, result.stderr) == (0, "")
    assert (tmp_path / "out" / "ap.log").read_text().count("10:30:00 B") == 1


def _day_archive_argv(base, archive, *names):
    return [sys.executable, str(SCRIPT), "today-archive", "--base", str(base), "--date", "2026-07-30",
            "--archive", str(archive), "--", *(str(base / n) for n in names)]


def _members(archive):
    with tarfile.open(archive) as tar:
        return {m.name.split("/", 1)[1]: tar.extractfile(m).read().decode() for m in tar.getmembers()}


def test_day_archive_keeps_records_when_a_log_rotates_while_it_reads(tmp_path):
    base = tmp_path / "logs"
    source = _rotated_tree(base)
    (base / "aa.log").write_bytes(b"")
    names = ["aa.log", "aa.log-20260730-000500", "ap.log", "ap.log-20260730-100100.gz", "ap.log-20260730-110100"]

    rc, _, err = _run_and_rotate_while_reading(
        _day_archive_argv(base, tmp_path / "a.tgz", *names),
        base / "aa.log-20260730-000500", source)

    assert (rc, err) == (0, "")
    assert _members(tmp_path / "a.tgz") == {
        "aa.log-20260730-000500": "2026-07-30 09:05:00 first\n",
        "ap.log": "2026-07-30 11:30:00 C\n2026-07-30 12:30:00 late\n",
        "ap.log-20260730-100100": "2026-07-30 08:00:00 early\n2026-07-30 09:10:00 A\nA body\n",
        "ap.log-20260730-110100": "2026-07-30 10:30:00 B\n"}


def test_day_archive_finds_a_copy_rotated_after_the_logs_were_listed(tmp_path):
    base = tmp_path / "logs"
    source = _rotated_tree(base)
    _rotate(source, "20260730-120100")

    result = subprocess.run(_day_archive_argv(base, tmp_path / "a.tgz", "ap.log"),
                            text=True, capture_output=True, check=False)

    assert (result.returncode, result.stderr) == (0, "")
    assert _members(tmp_path / "a.tgz")["ap.log-20260730-120100"] == (
        "2026-07-30 11:30:00 C\n2026-07-30 12:30:00 late\n")


def test_day_archive_takes_a_copy_compressed_after_the_logs_were_listed(tmp_path):
    """정상 회전과 겹쳤을 뿐이므로 경고하지 않는다."""
    base = tmp_path / "logs"
    source = _rotated_tree(base)
    _rotate(source, "20260730-120100")

    result = subprocess.run(_day_archive_argv(base, tmp_path / "a.tgz", "ap.log", "ap.log-20260730-110100"),
                            text=True, capture_output=True, check=False)

    assert (result.returncode, result.stderr) == (0, "")
    assert _members(tmp_path / "a.tgz")["ap.log-20260730-110100"] == "2026-07-30 10:30:00 B\n"


def test_day_archive_reports_a_log_that_was_missing_when_it_started(tmp_path, monkeypatch):
    """회전은 이름을 바꾼 뒤 새 파일을 만든다. 그 틈에 못 연 로그를 나중에 다시 열면 회전본이 말없이 빠진다."""
    base = tmp_path / "logs"
    source = _rotated_tree(base)
    open_log, calls = wifi_log_extract.open_log, []

    def missing_at_first(path):
        calls.append(path)
        if calls == [source]:
            raise FileNotFoundError(2, "No such file or directory", str(path))
        return open_log(path)

    monkeypatch.setattr(wifi_log_extract, "open_log", missing_at_first)
    count, warnings = wifi_log_extract.write_day_archive([source], base, date(2026, 7, 30), tmp_path / "a.tgz")

    assert count == 0
    assert len(warnings) == 1 and warnings[0].startswith("unreadable log skipped: ap.log (")


def test_day_archive_takes_a_copy_once_and_does_not_follow_links(tmp_path):
    """덜 압축된 .gz 가 평문과 함께 있으면 평문만 담고 알린다. 링크는 회전본으로 보지 않는다."""
    base = tmp_path / "logs"
    _rotated_tree(base)
    plain = base / "ap.log-20260730-110100"
    plain.with_name(plain.name + ".gz").write_bytes(gzip.compress(plain.read_bytes())[:-12])
    (tmp_path / "elsewhere").write_bytes(b"2026-07-30 09:20:00 linked\n")
    (base / "ap.log-20260730-115900").symlink_to(tmp_path / "elsewhere")
    (base / "ap.log-20260730-115901").symlink_to(tmp_path / "missing")

    result = subprocess.run(_day_archive_argv(base, tmp_path / "a.tgz", "ap.log", plain.name, plain.name + ".gz"),
                            text=True, capture_output=True, check=False, timeout=30)

    assert (result.returncode, result.stderr) == (0, f"Warning: duplicate log name skipped: {plain.name}.gz\n")
    assert sorted(_members(tmp_path / "a.tgz")) == ["ap.log", "ap.log-20260730-100100", "ap.log-20260730-110100"]


def test_extract_logs_creates_empty_files_for_no_match(tmp_path):
    source = tmp_path / "stat.log"
    source.write_text("2026-07-30 12:00:00 MAC:aa:bb:cc:dd:ee:ff\n")
    output = tmp_path / "result"

    count, nonempty = wifi_log_extract.extract_logs(
        [source],
        output,
        datetime(2026, 7, 30, 13, 0),
        datetime(2026, 7, 30, 14, 0),
    )

    assert (count, nonempty) == (1, 0)
    assert (output / "stat.log").read_bytes() == b""


def test_extract_logs_refuses_to_overwrite_source(tmp_path):
    source = tmp_path / "stat.log"
    source.write_text("2026-07-30 13:00:00 data\n")

    with pytest.raises(ValueError, match="overwrite source"):
        wifi_log_extract.extract_logs(
            [source],
            tmp_path,
            datetime(2026, 7, 30, 13, 0),
            datetime(2026, 7, 30, 14, 0),
        )

    assert source.read_text() == "2026-07-30 13:00:00 data\n"


def test_cli_time_only_uses_local_today(tmp_path):
    source = tmp_path / "logger.log"
    today = datetime.now().astimezone().date().isoformat()
    source.write_text(
        f"{today} 13:00:00 first\n"
        f"{today} 13:01:00 second\n"
    )
    output = tmp_path / "extracted"

    result = subprocess.run(
        [
            sys.executable,
            str(SCRIPT),
            "--iface",
            "mlan0",
            "--start",
            "13:00",
            "--end",
            "13:00",
            "--output",
            str(output),
            str(source),
        ],
        env=os.environ.copy(),
        capture_output=True,
        text=True,
    )

    assert result.returncode == 0, result.stderr
    assert (output / "logger.log").read_text() == (
        f"{today} 13:00:00 first\n"
    )
