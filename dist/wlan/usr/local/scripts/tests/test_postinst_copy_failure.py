"""postinst 의 파일 복사가 실패하면 옛 파일이 남고, 설치가 끝날 때 빠진 파일을 알린다(#653).

postinst 원문의 함수와 마지막 안내 블록을 그대로 돌린다. 공간 부족은 `cp` 대역으로 만든다. 대역은 진짜 cp 처럼
대상 파일을 먼저 비우고 일부만 쓴 뒤 실패하므로, 대상에 바로 복사하면 옛 파일이 잘린다.
"""

import os
import re
import stat
import subprocess
from pathlib import Path

import pytest

POSTINST = Path(__file__).resolve().parents[4] / "DEBIAN/postinst"
BEGIN, END = "  # >>> copy-failure-report\n", "  # <<< copy-failure-report\n"
FULL_DISK_CP = """#!/bin/bash
for last; do :; done
printf 'cut' > "$last"
echo "cp: error writing '$last': No space left on device" >&2
exit 1
"""


def text():
    return POSTINST.read_text(encoding="utf-8")


def report_block():
    source = text()
    return source[source.index(BEGIN):source.index(END)]


def run(tmp_path, body, full_disk=False):
    """postinst 를 함수만 읽고 body 를 실행한다. logger 대역이 받은 내용은 log 파일에 남는다."""
    bindir, log = tmp_path / "bin", tmp_path / "log"
    bindir.mkdir(exist_ok=True)
    log.write_text("")
    (bindir / "logger").write_text(f'#!/bin/bash\nprintf "%s\\n" "$*" >> "{log}"\n')
    if full_disk:
        (bindir / "cp").write_text(FULL_DISK_CP)
    for stub in bindir.iterdir():
        stub.chmod(0o755)
    res = subprocess.run(["bash", "-c", f'tag=postinst KEY=PKG\n. "{POSTINST}"\n{body}'], capture_output=True, text=True, timeout=20,
                         env=dict(os.environ, PATH=f"{bindir}:/usr/bin:/bin"))
    return res, log.read_text()


def make(tmp_path, old="old\n", mode=0o644):
    src, dest = tmp_path / "src.conf", tmp_path / "etc" / "dest.conf"
    src.write_text("new\n")
    src.chmod(0o644)
    dest.parent.mkdir()
    if old is not None:
        dest.write_text(old)
        dest.chmod(mode)
    return src, dest


def test_a_failed_copy_keeps_the_old_file_and_is_reported_at_the_end(tmp_path):
    src, dest = make(tmp_path)
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\necho "went on"\n{report_block()}', full_disk=True)

    assert dest.read_text() == "old\n"
    assert os.listdir(dest.parent) == ["dest.conf"]
    assert "went on" in res.stdout
    assert str(dest) in res.stderr.splitlines()[-1]
    assert [str(dest) in line for line in log.splitlines()] == [True, True]
    assert res.returncode == 1


def test_every_failed_file_is_named_in_the_last_message(tmp_path):
    src, dest = make(tmp_path)
    second = dest.with_name("second file.conf")
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\ninstall_file "{src}" "{second}"\n{report_block()}', full_disk=True)

    assert not second.exists()
    for last in (res.stderr.splitlines()[-1], log.splitlines()[-1]):
        assert str(dest) in last and str(second) in last
    assert res.returncode == 1


def test_a_missing_source_is_a_failure_too(tmp_path):
    src, dest = make(tmp_path)
    src.unlink()
    res, _ = run(tmp_path, f'install_file "{src}" "{dest}"\n{report_block()}')

    assert (dest.read_text(), res.returncode) == ("old\n", 1)
    assert os.listdir(dest.parent) == ["dest.conf"]


def test_a_successful_install_says_nothing_and_ends_with_success(tmp_path):
    src, dest = make(tmp_path)
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\n{report_block()}')

    assert (dest.read_text(), res.returncode, res.stdout, res.stderr, log) == ("new\n", 0, "", "", "")
    assert os.listdir(dest.parent) == ["dest.conf"]


@pytest.mark.parametrize("umask", ["022", "077"])
@pytest.mark.parametrize("old,mode", [("old\n", 0o600), ("old\n", 0o664), ("", 0o640), (None, None)])
def test_mode_is_what_cp_leaves(tmp_path, old, mode, umask):
    """이미 있던 파일은 그 권한을, 새 파일은 원본 권한에 umask 를 적용한 값을 갖는다(전에 쓰던 `cp` 와 같다)."""
    src, dest = make(tmp_path, old, mode)
    twin = dest.with_name("twin.conf")
    if old is not None:
        twin.write_text(old)
        twin.chmod(mode)
    res, _ = run(tmp_path, f'umask {umask}\n/usr/bin/cp "{src}" "{twin}"\ninstall_file "{src}" "{dest}"')

    assert res.returncode == 0, res.stderr
    assert dest.read_text() == "new\n"
    assert stat.S_IMODE(dest.stat().st_mode) == stat.S_IMODE(twin.stat().st_mode)


def test_a_symlink_keeps_pointing_and_its_target_gets_the_content(tmp_path):
    src, dest = make(tmp_path)
    link = dest.with_name("link.conf")
    link.symlink_to(dest)
    res, _ = run(tmp_path, f'install_file "{src}" "{link}"')

    assert (res.returncode, link.is_symlink(), dest.read_text()) == (0, True, "new\n")


def test_a_missing_folder_is_created(tmp_path):
    """/etc/samba 처럼 의존 패키지가 보장하지 않는 폴더가 없어도 설치가 새로 실패하지 않는다."""
    src, _ = make(tmp_path)
    dest = tmp_path / "samba" / "smb.conf"
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\n{report_block()}')

    assert (dest.read_text(), res.returncode, res.stderr, log) == ("new\n", 0, "", "")


@pytest.mark.parametrize("old,expected", [(None, "new\n"), ("", "new\n"), ("mine\n", "mine\n")])
def test_cpchk_fills_only_a_missing_or_empty_file(tmp_path, old, expected):
    src, dest = make(tmp_path, old)
    source = text()
    cpchk = re.search(r"^cpchk\(\) \{\n.*?^\}\n", source, re.M | re.S).group(0)
    res, _ = run(tmp_path, f'{cpchk}\ncpchk "{src}" "{dest}"\n{report_block()}')

    assert (dest.read_text(), res.returncode) == (expected, 0)


def test_cpchk_reports_a_failed_copy(tmp_path):
    src, dest = make(tmp_path, None)
    cpchk = re.search(r"^cpchk\(\) \{\n.*?^\}\n", text(), re.M | re.S).group(0)
    res, _ = run(tmp_path, f'{cpchk}\ncpchk "{src}" "{dest}"\n{report_block()}', full_disk=True)

    assert (dest.exists(), res.returncode) == (False, 1)
    assert str(dest) in res.stderr.splitlines()[-1]


def hourly_script_part(target):
    """cron.hourly 스크립트를 쓰는 부분. 대상 경로만 바꾼다."""
    part = re.search(r"^  install_file - /etc/cron\.hourly/logrotate-wlan .*?^EOF\n", text(), re.M | re.S).group(0)
    return part.replace("/etc/cron.hourly/logrotate-wlan", str(target))


def test_the_hourly_script_is_written_whole_or_not_at_all(tmp_path):
    _, dest = make(tmp_path)
    res, _ = run(tmp_path, hourly_script_part(dest) + report_block())
    assert res.returncode == 0, res.stderr
    assert dest.read_text().startswith("#!/bin/sh\n") and dest.read_text().endswith('/usr/sbin/logrotate "$conf"\n')
    assert stat.S_IMODE(dest.stat().st_mode) == 0o755

    dest.write_text("old\n")
    res, _ = run(tmp_path, "cat() { printf cut; return 1; }\n" + hourly_script_part(dest) + report_block())
    assert (dest.read_text(), res.returncode) == ("old\n", 1)


def test_no_copy_into_the_system_skips_the_check():
    """설정 파일을 바로 `cp` 하는 줄이 다시 생기면 실패한다. 남은 cp 는 함수 안과 백업용뿐이다."""
    lines = [line.strip() for line in text().splitlines() if re.match(r"\s*(if ! )?cp\s", line)]
    assert [line for line in lines if not re.search(r'"\$tmp"|\.orig$|"\$f\.bak"', line)] == []
    assert len(re.findall(r"^\s*install_file /(opt|usr)/", text(), re.M)) == 11


def test_the_report_is_the_last_thing_configure_does():
    source = text()
    tail = source[source.index(END) + len(END):]
    assert re.match(r"  ;;\n\nupgrade\)", tail), tail[:80]
    assert source.index("installer_progress_done\n  # >>> copy-failure-report") > source.index("init_protect_baks\n")
