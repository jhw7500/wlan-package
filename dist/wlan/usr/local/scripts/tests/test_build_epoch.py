"""postinst raises a clock that is behind the time the package was built (#643).

build.sh writes the build time into the packaged control file only, so Git never holds it.  postinst
reads it back through dpkg and falls back to 2026-01-01 00:00 UTC when it is missing or malformed.
"""

import os
import subprocess
import time
from pathlib import Path

import pytest


REPO = Path(__file__).resolve().parents[6]
CONTROL = REPO / "dist/wlan/DEBIAN/control"
ACTIVE_JSON = "/usr/local/etc/wifi_init_conf.json"
FLOOR = 1767225600  # 2026-01-01 00:00:00 UTC
BUILT = 1790000000


def marked_block(path, name):
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    stripped = [line.strip() for line in lines]
    assert stripped.count(f"# >>> {name}") == stripped.count(f"# <<< {name}") == 1
    return "".join(lines[stripped.index(f"# >>> {name}"):stripped.index(f"# <<< {name}") + 1])


def write_exe(path, text):
    path.write_text("#!/bin/bash\n" + text)
    path.chmod(0o755)


def run_postinst(tmp_path, now, field, zone="Asia/Seoul", first_install=False):
    """Run the time-floor block on a board whose clock is at `now`.

    field is what dpkg reports for Build-Epoch, or None when dpkg-query fails.  Returns the
    timedatectl calls; a set-time argument is turned into the instant it means in the zone in force.
    """
    block = marked_block(REPO / "dist/wlan/DEBIAN/postinst", "time-floor")
    assert ACTIVE_JSON in block
    active = tmp_path / "wifi_init_conf.json"
    if not first_install:
        active.write_text("{}\n")
    state, calls, bin_dir = tmp_path / "zone", tmp_path / "calls", tmp_path / "bin"
    state.write_text(zone)
    calls.write_text("")
    bin_dir.mkdir()
    write_exe(bin_dir / "date", f'[ "$*" = +%s ] && {{ echo {now}; exit; }}\nTZ=$(cat {state}) exec /usr/bin/date "$@"\n')
    write_exe(bin_dir / "dpkg-query", "exit 1\n" if field is None else
              f"[ \"$*\" = \"-W -f=\\${{Build-Epoch}} wlan-proc\" ] || exit 2\nprintf %s '{field}'\n")
    write_exe(bin_dir / "timedatectl", f"""case $1 in
set-timezone) echo "$2" >{state} ;;
set-time) echo "set-time $(TZ=$(cat {state}) /usr/bin/date -d "$2" +%s)" >>{calls} ;;
*) echo "$*" >>{calls} ;;
esac
""")
    result = subprocess.run(["bash", "-c", block.replace(ACTIVE_JSON, str(active))], capture_output=True, text=True,
                            timeout=10, env={"PATH": f"{bin_dir}:/usr/bin:/bin"})
    assert result.returncode == 0, result.stderr
    return calls.read_text().splitlines()


@pytest.mark.parametrize("zone", ["UTC", "Asia/Seoul", "America/New_York"])
@pytest.mark.parametrize("first_install", [True, False])
@pytest.mark.parametrize("behind", [1, 3600, 86400 * 200])
def test_a_clock_behind_the_build_time_is_set_to_that_instant(tmp_path, zone, first_install, behind):
    assert run_postinst(tmp_path, BUILT - behind, str(BUILT), zone, first_install) == ["set-ntp false", f"set-time {BUILT}"]


def test_a_build_time_in_the_repeated_hour_of_a_dst_zone_is_not_moved(tmp_path):
    built = 1793514600  # the second 01:30 of 2026-11-01 in New York
    assert run_postinst(tmp_path, built - 1, str(built), "America/New_York") == ["set-ntp false", f"set-time {built}"]


@pytest.mark.parametrize("zone", ["UTC", "Asia/Seoul"])
@pytest.mark.parametrize("ahead", [0, 1, 86400 * 400])
def test_a_clock_at_or_after_the_build_time_is_left_alone(tmp_path, zone, ahead):
    assert run_postinst(tmp_path, BUILT + ahead, str(BUILT), zone, first_install=True) == []


@pytest.mark.parametrize("field", [None, "", "soon", "17900", "17900000000", "-1790000000", "1790000000x", "1600000000"])
def test_without_a_usable_build_time_the_fixed_floor_holds(tmp_path, field):
    (tmp_path / "behind").mkdir()
    (tmp_path / "ahead").mkdir()
    assert run_postinst(tmp_path / "behind", FLOOR - 1, field) == ["set-ntp false", f"set-time {FLOOR}"]
    assert run_postinst(tmp_path / "ahead", FLOOR, field) == []


def run_build_block(tmp_path, epoch=None):
    """Run build.sh's block on a staged copy of the control file; returns the exit status and the staged text."""
    staged = tmp_path / "stage/wlan/DEBIAN/control"
    staged.parent.mkdir(parents=True)
    staged.write_bytes(CONTROL.read_bytes())
    staged.chmod(0o755)
    env = {key: value for key, value in os.environ.items() if key != "SOURCE_DATE_EPOCH"}
    env.update(PKG_STAGE=str(tmp_path / "stage"), **({} if epoch is None else {"SOURCE_DATE_EPOCH": epoch}))
    result = subprocess.run(["bash", "-c", marked_block(REPO / "build.sh", "build-epoch")], env=env,
                            capture_output=True, text=True, timeout=10)
    assert staged.stat().st_mode & 0o777 == 0o755
    return result.returncode, staged.read_text(encoding="utf-8")


def added_lines(text):
    """The lines the block added; everything else must still be the source control file."""
    source, lines = CONTROL.read_text(encoding="utf-8").splitlines(), text.splitlines()
    added = [line for line in lines if line.startswith("Build-Epoch")]
    assert [line for line in lines if line not in added] == source
    # A line after Description would become part of it.
    assert all(lines.index(line) < next(i for i, x in enumerate(lines) if x.startswith("Description:")) for line in added)
    return added


def test_the_build_writes_its_time_into_the_staged_control_only(tmp_path):
    before, source = int(time.time()), CONTROL.read_bytes()
    status, text = run_build_block(tmp_path)
    (line,) = added_lines(text)
    assert status == 0 and before <= int(line.removeprefix("Build-Epoch: ")) <= time.time()
    assert CONTROL.read_bytes() == source and b"Build-Epoch" not in source


def test_source_date_epoch_replaces_the_build_time(tmp_path):
    assert (lambda r: (r[0], added_lines(r[1])))(run_build_block(tmp_path, str(BUILT))) == (0, [f"Build-Epoch: {BUILT}"])


@pytest.mark.parametrize("epoch", ["soon", "0", "179000000", "1790000000.5", "1790000000\nEssential: yes"])
def test_the_build_stops_on_a_malformed_source_date_epoch(tmp_path, epoch):
    status, text = run_build_block(tmp_path, epoch)
    assert status != 0 and added_lines(text) == []
