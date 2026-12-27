"""postinst 의 파일 복사가 실패하면 옛 파일이 남고, 설치가 끝날 때 빠진 파일을 알린다(#653).

postinst 원문의 함수와 종료 trap 을 그대로 돌린다. 공간 부족은 `cp` 대역으로 만든다. 대역은 진짜 cp 처럼
대상 파일을 먼저 비우고 일부만 쓴 뒤 실패하므로, 대상에 바로 복사하면 옛 파일이 잘린다.
"""

import os
import re
import stat
import subprocess
from pathlib import Path

import pytest

POSTINST = Path(__file__).resolve().parents[4] / "DEBIAN/postinst"
TRAP = "  trap report_copy_failures EXIT\n"
FULL_DISK_CP = """#!/bin/bash
for last; do :; done
printf 'cut' > "$last"
echo "cp: error writing '$last': No space left on device" >&2
exit 1
"""


def text():
    return POSTINST.read_text(encoding="utf-8")


def run(tmp_path, body, full_disk=False):
    """postinst 를 함수만 읽고 종료 trap 을 건 뒤 body 를 실행한다. logger 대역이 받은 내용은 log 파일에 남는다."""
    assert text().count(TRAP) == 1
    bindir, log = tmp_path / "bin", tmp_path / "log"
    bindir.mkdir(exist_ok=True)
    log.write_text("")
    (bindir / "logger").write_text(f'#!/bin/bash\nprintf "%s\\n" "$*" >> "{log}"\n')
    if full_disk:
        (bindir / "cp").write_text(FULL_DISK_CP)
    for stub in bindir.iterdir():
        stub.chmod(0o755)
    res = subprocess.run(["bash", "-c", f'tag=postinst KEY=PKG\n. "{POSTINST}"\n{TRAP}{body}'], capture_output=True, text=True, timeout=20,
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
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\necho "went on"', full_disk=True)

    assert dest.read_text() == "old\n"
    assert os.listdir(dest.parent) == ["dest.conf"]
    assert "went on" in res.stdout
    assert str(dest) in res.stderr.splitlines()[-1]
    assert [str(dest) in line for line in log.splitlines()] == [True, True]
    assert res.returncode == 1


def test_every_failed_file_is_named_in_the_last_message(tmp_path):
    src, dest = make(tmp_path)
    second = dest.with_name("second file.conf")
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\ninstall_file "{src}" "{second}"', full_disk=True)

    assert not second.exists()
    for last in (res.stderr.splitlines()[-1], log.splitlines()[-1]):
        assert str(dest) in last and str(second) in last
    assert res.returncode == 1


def test_a_missing_source_is_a_failure_too(tmp_path):
    src, dest = make(tmp_path)
    src.unlink()
    res, _ = run(tmp_path, f'install_file "{src}" "{dest}"')

    assert (dest.read_text(), res.returncode) == ("old\n", 1)
    assert os.listdir(dest.parent) == ["dest.conf"]


def test_a_successful_install_says_nothing_and_ends_with_success(tmp_path):
    src, dest = make(tmp_path)
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"')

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
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"')

    assert (dest.read_text(), res.returncode, res.stderr, log) == ("new\n", 0, "", "")


@pytest.mark.parametrize("old,expected", [(None, "new\n"), ("", "new\n"), ("mine\n", "mine\n")])
def test_cpchk_fills_only_a_missing_or_empty_file(tmp_path, old, expected):
    src, dest = make(tmp_path, old)
    source = text()
    cpchk = re.search(r"^cpchk\(\) \{\n.*?^\}\n", source, re.M | re.S).group(0)
    res, _ = run(tmp_path, f'{cpchk}\ncpchk "{src}" "{dest}"')

    assert (dest.read_text(), res.returncode) == (expected, 0)


def test_cpchk_reports_a_failed_copy(tmp_path):
    src, dest = make(tmp_path, None)
    cpchk = re.search(r"^cpchk\(\) \{\n.*?^\}\n", text(), re.M | re.S).group(0)
    res, _ = run(tmp_path, f'{cpchk}\ncpchk "{src}" "{dest}"', full_disk=True)

    assert (dest.exists(), res.returncode) == (False, 1)
    assert str(dest) in res.stderr.splitlines()[-1]


def hourly_script_part(target):
    """cron.hourly 스크립트를 쓰는 부분. 대상 경로만 바꾼다."""
    part = re.search(r"^  install_file - /etc/cron\.hourly/logrotate-wlan .*?^EOF\n", text(), re.M | re.S).group(0)
    return part.replace("/etc/cron.hourly/logrotate-wlan", str(target))


def test_the_hourly_script_is_written_whole_or_not_at_all(tmp_path):
    _, dest = make(tmp_path)
    res, _ = run(tmp_path, hourly_script_part(dest))
    assert res.returncode == 0, res.stderr
    assert dest.read_text().startswith("#!/bin/sh\n") and dest.read_text().endswith('/usr/sbin/logrotate "$conf"\n')
    assert stat.S_IMODE(dest.stat().st_mode) == 0o755

    dest.write_text("old\n")
    res, _ = run(tmp_path, "cat() { printf cut; return 1; }\n" + hourly_script_part(dest))
    assert (dest.read_text(), res.returncode) == ("old\n", 1)


def test_no_copy_into_the_system_skips_the_check():
    """설정 파일을 바로 `cp` 하는 줄이 다시 생기면 실패한다. 남은 cp 는 함수 안과 백업용뿐이다."""
    lines = [line.strip() for line in text().splitlines() if re.match(r"\s*(if ! )?cp\s", line)]
    assert [line for line in lines if not re.search(r'"\$tmp"|\.orig$|"\$f\.bak"', line)] == []
    assert len(re.findall(r"^\s*install_file /(opt|usr)/", text(), re.M)) == 11


def test_the_report_covers_every_way_out_of_configure():
    source = re.sub(r"<< 'EOF'\n.*?^EOF$", "", text(), flags=re.M | re.S)
    first_copy = re.search(r"^  install_file ", source, re.M).start()
    assert source.index("\nconfigure)\n") < source.index(TRAP) < first_copy
    assert len(re.findall(r"^\s*trap\s", source, re.M)) == 1  # a second EXIT trap would replace this one


@pytest.mark.parametrize("ending,code", [("exit 3", 1), ("false", 1), ("true", 1)])
def test_files_are_named_even_when_a_later_step_ends_the_install(tmp_path, ending, code):
    src, dest = make(tmp_path)
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\n{ending}', full_disk=True)

    assert str(dest) in res.stderr.splitlines()[-1] and str(dest) in log.splitlines()[-1]
    assert res.returncode == code


@pytest.mark.parametrize("ending,code", [("exit 3", 3), ("true", 0)])
def test_the_report_keeps_the_exit_code_when_every_copy_worked(tmp_path, ending, code):
    src, dest = make(tmp_path)
    res, log = run(tmp_path, f'install_file "{src}" "{dest}"\n{ending}')

    assert (res.returncode, res.stderr, log) == (code, "", "")


def supplicant_steps(tmp_path):
    """`wpa_supplicant` 설정 두 개를 두고 권한을 다지는 줄과 그 줄이 부르는 함수. 경로는 tmp_path 아래로 바꾼다."""
    source = text()
    part = source[source.index("  cpchk /opt/wlan/config/wpa_supplicant/wpa_supplicant-mlan0.conf"):
                  source.index("  cpchk /opt/wlan/config/systemd/network/20-mlan0.network")]
    functions = "".join(re.search(rf"^{name}\(\) \{{\n.*?^\}}\n", source, re.M | re.S).group(0)
                        for name in ("cpchk", "cleanup_mlan1_supplicant_bgscan", "secure_wpa_conf"))
    part = part.replace("/etc/wpa_supplicant/", f"{tmp_path}/etc/").replace("/opt/wlan/config/wpa_supplicant/", f"{tmp_path}/opt/")
    return f'{functions}\n{part}\necho "went on"', [tmp_path / f"etc/wpa_supplicant-mlan{n}.conf" for n in (0, 1)]


def test_a_supplicant_conf_that_could_not_be_copied_does_not_stop_the_other_steps(tmp_path):
    """새 장비에는 옛 파일이 없다. 권한을 다질 파일이 없다고 끝내면 네트워크 설정 같은 뒤의 단계를 건너뛴다."""
    steps, confs = supplicant_steps(tmp_path)
    res, _ = run(tmp_path, steps, full_disk=True)

    assert "went on" in res.stdout, res.stderr
    assert res.returncode == 1 and all(str(conf) in res.stderr.splitlines()[-1] for conf in confs)


@pytest.mark.parametrize("masked", [0, 1])
def test_a_masked_supplicant_conf_does_not_stop_the_other_steps(tmp_path, masked):
    """`/dev/null` 은 있지만 일반 파일이 아니다. 권한을 다지려다 끝내면 원인도 없이 뒤의 단계를 건너뛴다."""
    steps, confs = supplicant_steps(tmp_path)
    confs[0].parent.mkdir(exist_ok=True)
    confs[masked].symlink_to("/dev/null")
    confs[1 - masked].write_text("network={\n}\n")
    confs[1 - masked].chmod(0o644)
    res, _ = run(tmp_path, steps.replace("chown root:root", "true"))

    assert (res.returncode, "went on" in res.stdout, os.readlink(confs[masked])) == (0, True, "/dev/null"), res.stderr
    assert confs[1 - masked].stat().st_mode & 0o777 == 0o600


def test_a_file_masked_with_dev_null_stays_masked(tmp_path):
    """`/dev/null` 링크는 운영자가 설정을 막아 둔 것이다. 가리키는 곳을 바꿔 넣으면 장치 노드가 일반 파일이 된다.

    cp 와 mv 대역은 `/dev` 로 가는 호출을 적기만 한다. root 로 도는 시험이 진짜 장치를 망가뜨리지 않게 한다."""
    src, dest = make(tmp_path, None)
    dest.symlink_to("/dev/null")
    (tmp_path / "bin").mkdir()
    for name in ("cp", "mv", "chmod", "chown"):
        (tmp_path / "bin" / name).write_text(
            f'#!/bin/bash\nfor a; do case "$a" in /dev/*) echo "{name} $*" >> "{tmp_path}/touched"; exit 0 ;; esac; done\n'
            f'exec /usr/bin/{name} "$@"\n')
    res, _ = run(tmp_path, f'install_file "{src}" "{dest}"')

    assert not (tmp_path / "touched").exists(), (tmp_path / "touched").read_text()
    assert (res.returncode, res.stderr, os.readlink(dest)) == (0, "", "/dev/null")


@pytest.mark.parametrize("kind", ["fifo", "folder"])
@pytest.mark.parametrize("linked", [False, True])
def test_only_a_regular_file_is_replaced(tmp_path, kind, linked):
    src, dest = make(tmp_path, None)
    os.mkfifo(dest) if kind == "fifo" else dest.mkdir()
    before, name = dest.stat(), dest
    if linked:
        name = dest.with_name("link.conf")
        name.symlink_to(dest)
    res, _ = run(tmp_path, f'install_file "{src}" "{name}"')

    assert (dest.stat().st_ino, dest.stat().st_mode) == (before.st_ino, before.st_mode)
    assert sorted(os.listdir(dest.parent)) == sorted({"dest.conf", name.name})
    assert (os.listdir(dest) if kind == "folder" else []) == []
    assert res.returncode == 1 and str(name) in res.stderr.splitlines()[-1]
