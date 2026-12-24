#!/usr/bin/env python3
"""Extract timestamped Wi-Fi log records.

The default CLI copies a time range into a cp-style directory
(`wifi <iface> log extract`). `today-archive` writes one day's records of the
given logs into a tar.gz that keeps their paths (`wifi log dump today`, #462).
"""

from __future__ import annotations

import argparse
import gzip
import os
import re
import sys
import tarfile
import tempfile
import zlib
from contextlib import ExitStack
from datetime import date, datetime, time as dtime
from pathlib import Path
from typing import BinaryIO, Iterable, Iterator, List, Optional, Sequence, Tuple


TIME_ONLY_RE = re.compile(r"^\d{2}:\d{2}(?::\d{2})?$")
DATE_TIME_RE = re.compile(
    r"^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(?::\d{2})?$"
)
LOG_TIMESTAMP_RE = re.compile(
    rb"^(?:\[\s*|=+\s*)?"
    rb"(?P<date>\d{4}-\d{2}-\d{2})[ T]"
    rb"(?P<time>\d{2}:\d{2}:\d{2})(?:\.\d+)?"
)


class RangeError(ValueError):
    """Raised when a requested log time range is invalid."""


def parse_datetime(value: str, today: date) -> datetime:
    """Parse a full datetime or combine a time-only value with ``today``."""
    value = value.strip()
    if TIME_ONLY_RE.fullmatch(value):
        value = f"{today.isoformat()} {value}"
    elif DATE_TIME_RE.fullmatch(value):
        value = value.replace("T", " ", 1)
    else:
        raise RangeError(
            f"invalid datetime '{value}' "
            "(expected HH:MM[:SS] or YYYY-MM-DD HH:MM[:SS])"
        )

    fmt = "%Y-%m-%d %H:%M:%S" if value.count(":") == 2 else "%Y-%m-%d %H:%M"
    try:
        return datetime.strptime(value, fmt)
    except ValueError as exc:
        raise RangeError(f"invalid datetime '{value}': {exc}") from exc


def normalize_range(
    start_value: str,
    end_value: str,
    today: Optional[date] = None,
) -> Tuple[datetime, datetime]:
    """Normalize a start/end pair, using one consistent local date."""
    base_date = today or datetime.now().astimezone().date()
    start = parse_datetime(start_value, base_date)
    end = parse_datetime(end_value, base_date)
    if end < start:
        raise RangeError(
            f"end datetime ({end:%Y-%m-%d %H:%M:%S}) is before "
            f"start datetime ({start:%Y-%m-%d %H:%M:%S})"
        )
    return start, end


def default_output_dir(iface: str, start: datetime, end: datetime) -> str:
    """Return a filesystem-safe default directory name for a time range."""
    return (
        f"{iface}_log_"
        f"{start:%Y%m%d_%H%M%S}-"
        f"{end:%Y%m%d_%H%M%S}"
    )


def extract_file(
    source: Path,
    destination: Path,
    start: datetime,
    end: datetime,
) -> int:
    """Copy records in the inclusive range and return written byte count.

    A timestamped line starts a record. Untimestamped lines following it are
    kept with that record, which preserves ap.log/freq.log/snap.log blocks.
    Rotated copies of ``source`` are read before it, because a log over the size
    limit also rotates within the day (#627). ``source`` is opened before the copies
    are listed, so a rotation while they are read loses nothing. An unreadable copy
    is reported and skipped.
    """
    start_key = start.strftime("%Y-%m-%d %H:%M:%S").encode("ascii")
    end_key = end.strftime("%Y-%m-%d %H:%M:%S").encode("ascii")
    include_record = False
    written = 0

    with open_log(source) as live, destination.open("wb") as writer:
        for path in (*rotated_copies(source, start, live), source):
            try:
                for line in _checked_lines(live) if path == source else _log_lines(path):
                    match = LOG_TIMESTAMP_RE.match(line)
                    if match:
                        timestamp = match.group("date") + b" " + match.group("time")
                        include_record = start_key <= timestamp <= end_key
                    if include_record:
                        writer.write(line)
                        written += len(line)
            except SourceReadError as exc:
                if path == source:
                    raise OSError(str(exc)) from exc
                print(f"Warning: unreadable log skipped: {path} ({exc})", file=sys.stderr)

    return written


def extract_logs(
    sources: Iterable[Path],
    output_dir: Path,
    start: datetime,
    end: datetime,
) -> Tuple[int, int]:
    """Extract all sources, returning (file count, non-empty file count)."""
    source_list = list(sources)
    names = [source.name for source in source_list]
    if len(names) != len(set(names)):
        raise ValueError("source log basenames must be unique")

    resolved_output = output_dir.resolve()
    for source in source_list:
        destination = resolved_output / source.name
        if source.resolve() == destination.resolve():
            raise ValueError(
                f"output directory would overwrite source log: {source}"
            )

    output_dir.mkdir(parents=True, exist_ok=True)
    nonempty = 0
    for source in source_list:
        written = extract_file(source, output_dir / source.name, start, end)
        if written:
            nonempty += 1
    return len(source_list), nonempty


# ``-YYYYMMDD-HHMMSS`` now, ``-YYYYMMDD`` before #627.
ROTATED_NAME_RE = re.compile(r"-(?P<ymd>\d{8})(?:-\d{6})?(?:\.gz)?$")


class SourceReadError(Exception):
    """Raised when a log source cannot be read to the end."""


def is_day_source(path: Path, mtime: float, day: date, day_start: float) -> bool:
    """Return whether ``path`` can hold records of ``day``.

    logrotate names a rotated copy with the day it was rotated (``dateformat``), so a
    copy named before ``day`` holds older records only, unless a writer kept
    appending to it after rotation (failed HUP). Its mtime then reaches ``day``.
    """
    match = ROTATED_NAME_RE.search(path.name)
    if not match:
        return True
    return match.group("ymd") >= day.strftime("%Y%m%d") or mtime >= day_start


def open_log(path: Path) -> BinaryIO:
    """Open a log for reading, decompressed.

    logrotate compresses a copy one rotation later and then removes the plain file, so
    a copy that was listed plain can be there only as ``.gz`` by now.
    """
    packed = path.with_name(f"{path.name}.gz")
    try:
        return (gzip.open if path.name.endswith(".gz") else open)(path, "rb")
    except FileNotFoundError:
        if not packed.exists():
            raise
        return gzip.open(packed, "rb")


def rotated_copies(source: Path, start: datetime, live: BinaryIO) -> List[Path]:
    """Return rotated copies of ``source`` that can hold records since ``start``, oldest first.

    ``live`` is ``source`` as opened before this call. A copy that is the same file was
    renamed since then and is left out. So is a ``.gz`` whose plain file is still there:
    it is being written.
    """
    day = start.date()
    day_start = datetime.combine(day, dtime()).timestamp()
    live_stat = os.fstat(live.fileno())
    while True:
        try:
            stats = {
                path: path.stat() for path in source.parent.glob(f"{source.name}-*")
                if ROTATED_NAME_RE.fullmatch(path.name, len(source.name)) and not path.is_symlink()
            }
            break
        except FileNotFoundError:  # logrotate renamed or removed one: list again
            continue
    return sorted(
        path for path, stat in stats.items()
        if is_day_source(path, stat.st_mtime, day, day_start)
        and not os.path.samestat(stat, live_stat)
        and not (path.name.endswith(".gz") and path.with_name(path.name[:-3]) in stats)
    )


def _log_lines(path: Path) -> Iterator[bytes]:
    try:
        with open_log(path) as reader:
            yield from reader
    except (OSError, EOFError, zlib.error) as exc:
        raise SourceReadError(str(exc)) from exc


def _checked_lines(reader: Iterable[bytes]) -> Iterator[bytes]:
    try:
        yield from reader
    except (OSError, EOFError, zlib.error) as exc:
        raise SourceReadError(str(exc)) from exc


def copy_day_records(reader: Iterable[bytes], writer: BinaryIO, day: date) -> int:
    """Copy records dated ``day`` and return the written byte count.

    As in ``extract_file``, an untimestamped line belongs to the record above it.
    """
    day_key = day.isoformat().encode("ascii")
    include = False
    written = 0
    for line in reader:
        match = LOG_TIMESTAMP_RE.match(line)
        if match:
            include = match.group("date") == day_key
        if include:
            writer.write(line)
            written += len(line)
    return written


def write_day_archive(
    sources: Iterable[Path], base: Path, day: date, archive: Path
) -> Tuple[int, List[str]]:
    """Archive ``day``'s records of each source as ``<base name>/<relative path>``.

    Return (archived log count, warnings). A ``.gz`` source is read decompressed
    and stored without the suffix. A log without a record of ``day`` is left out.
    Current logs are opened first and their rotated copies are listed again after
    that, so a rotation since ``sources`` was made loses nothing (#627).
    An unreadable source is skipped with a warning. The archive appears only when
    it is complete, with the mode a plain file would get under the umask.
    """
    day_start = datetime.combine(day, dtime()).timestamp()
    archive_dir = archive.parent
    archived = set()
    warnings: List[str] = []
    fd, tmp_name = tempfile.mkstemp(prefix=f".{archive.name}.", dir=archive_dir)
    os.close(fd)
    try:
        with tarfile.open(tmp_name, "w:gz") as tar, ExitStack() as stack:
            listed = set(sources)
            opened = {}
            for source in sorted(listed):
                if ROTATED_NAME_RE.search(source.name):
                    continue
                try:
                    opened[source] = stack.enter_context(open_log(source))
                except OSError as exc:
                    warnings.append(f"unreadable log skipped: {source.relative_to(base).as_posix()} ({exc})")
                    listed.discard(source)
            for source, live in opened.items():
                listed.update(rotated_copies(source, datetime.combine(day, dtime()), live))
            # Given as a plain file and compressed since: the new listing has it as .gz.
            listed -= {path for path in listed
                       if not path.exists() and path.with_name(f"{path.name}.gz") in listed}
            for source in sorted(listed):
                rel = source.relative_to(base).as_posix()
                name = rel[:-3] if rel.endswith(".gz") else rel
                try:
                    reader = opened[source] if source in opened else open_log(source)
                except OSError as exc:
                    warnings.append(f"unreadable log skipped: {rel} ({exc})")
                    continue
                with reader, tempfile.TemporaryFile(dir=archive_dir) as spool:
                    mtime = os.fstat(reader.fileno()).st_mtime
                    if not is_day_source(source, mtime, day, day_start):
                        continue
                    if name in archived:
                        warnings.append(f"duplicate log name skipped: {rel}")
                        continue
                    try:
                        size = copy_day_records(_checked_lines(reader), spool, day)
                    except SourceReadError as exc:
                        warnings.append(f"unreadable log skipped: {rel} ({exc})")
                        continue
                    if not size:
                        continue
                    spool.seek(0)
                    info = tarfile.TarInfo(f"{base.name}/{name}")
                    info.size = size
                    info.mtime = int(mtime)
                    info.mode = 0o644
                    tar.addfile(info, spool)
                archived.add(name)
        umask = os.umask(0)
        os.umask(umask)
        os.chmod(tmp_name, 0o666 & ~umask)
        os.replace(tmp_name, archive)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return len(archived), warnings


def build_day_archive_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="wifi_log_extract.py today-archive",
        description="Archive one day's records of the given logs into a tar.gz.",
    )
    parser.add_argument("--base", required=True, type=Path,
                        help="log root; members keep paths relative to it")
    parser.add_argument("--date", required=True, type=date.fromisoformat,
                        help="day to keep, YYYY-MM-DD")
    parser.add_argument("--archive", required=True, type=Path)
    parser.add_argument("sources", nargs="*", type=Path)
    return parser


def day_archive_main(argv: Sequence[str]) -> int:
    args = build_day_archive_parser().parse_args(argv)
    try:
        archived, warnings = write_day_archive(
            args.sources, args.base, args.date, args.archive
        )
    except (OSError, ValueError, tarfile.TarError) as exc:
        print(f"Error: log dump today failed: {exc}", file=sys.stderr)
        return 2
    for warning in warnings:
        print(f"Warning: {warning}", file=sys.stderr)
    print(
        f"Archived {args.date.isoformat()} records from {archived} log(s) "
        f"into {args.archive}"
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Extract timestamped log records. Time-only values use today's "
            "local date; range endpoints are inclusive."
        )
    )
    parser.add_argument("--iface", required=True)
    parser.add_argument("--start", required=True)
    parser.add_argument("--end", required=True)
    parser.add_argument("--output")
    parser.add_argument("sources", nargs="+", type=Path)
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv[:1] == ["today-archive"]:
        return day_archive_main(argv[1:])
    args = build_parser().parse_args(argv)
    try:
        start, end = normalize_range(args.start, args.end)
        output_dir = Path(
            args.output or default_output_dir(args.iface, start, end)
        )
        file_count, nonempty_count = extract_logs(
            args.sources, output_dir, start, end
        )
    except (OSError, RangeError, ValueError) as exc:
        print(f"Error: log extract failed: {exc}", file=sys.stderr)
        return 2

    print(
        f"Extracted {file_count} log(s) for {args.iface} "
        f"from {start:%Y-%m-%d %H:%M:%S} "
        f"to {end:%Y-%m-%d %H:%M:%S} "
        f"into {output_dir.resolve()}"
    )
    if nonempty_count != file_count:
        print(
            f"No matching records in {file_count - nonempty_count} log(s); "
            "empty files were created."
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
