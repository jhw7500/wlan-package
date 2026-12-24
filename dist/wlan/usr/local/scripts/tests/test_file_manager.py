"""file_manager.sh: 개수·크기 한도와 끝나는 조건(#627). 실제 스크립트를 임시 폴더에 돌린다."""
import os
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "file_manager.sh"
MB = 1024 * 1024
OLD = 1_700_000_000


class Folder:
    def __init__(self, tmp_path):
        self.dir = tmp_path / "logs"
        self.dir.mkdir()
        self.bin = tmp_path / "bin"
        self.bin.mkdir()
        self.log = tmp_path / "log"
        self.log.write_text("")
        self.stub("logger", 'printf "%s\\n" "$*" >> "$LOG"')

    def stub(self, name, body):
        path = self.bin / name
        path.write_text(f"#!/bin/sh\n{body}\n")
        path.chmod(0o755)

    def add(self, name, age, size=10):
        """age 가 클수록 오래된 파일."""
        path = self.dir / name
        with open(path, "wb") as f:
            f.truncate(size)
        os.utime(path, (OLD - age, OLD - age))

    def names(self):
        return sorted(p.name for p in self.dir.iterdir())

    def run(self, limit, size_mb, *key):
        """옛 스크립트는 파일 하나마다 5초를 쉬거나 끝나지 않는다."""
        return subprocess.run(["bash", str(SCRIPT), str(self.dir), str(limit), str(size_mb), *key],
                              env=os.environ | {"PATH": f"{self.bin}:/usr/bin:/bin", "LOG": str(self.log)},
                              text=True, capture_output=True, timeout=8)

    def warnings(self):
        return [line for line in self.log.read_text().splitlines() if "local0.warn" in line or "local0.err" in line]


@pytest.fixture
def folder(tmp_path):
    return Folder(tmp_path)


def test_ends_with_one_warning_when_nothing_matches(folder):
    folder.add("other.bin", 0, 2 * MB)

    cp = folder.run(10, 1, "module")

    assert cp.returncode == 0, cp.stderr
    assert folder.names() == ["other.bin"]
    assert len(folder.warnings()) == 1 and "module" in folder.warnings()[0]


def test_deletes_matching_files_then_ends_when_the_rest_is_still_too_big(folder):
    folder.add("other.bin", 100, 2 * MB)
    folder.add("module_1.log", 2)
    folder.add("module_2.log", 1)

    cp = folder.run(10, 1, "module")

    assert cp.returncode == 0, cp.stderr
    assert folder.names() == ["other.bin"]
    assert len(folder.warnings()) == 1


def test_size_limit_deletes_the_oldest_until_it_fits(folder):
    for name, age in (("module_c.log", 40), ("module_a.log", 30), ("module_d.log", 20), ("module_b.log", 10)):
        folder.add(name, age, MB * 4 // 10)
    folder.add("other.bin", 99)

    cp = folder.run(10, 1, "module")

    assert cp.returncode == 0, cp.stderr
    assert folder.names() == ["module_b.log", "module_d.log", "other.bin"]
    assert folder.warnings() == []


def test_count_limit_deletes_the_oldest_matching_files(folder):
    for name, age in (("module_c 1.log", 50), ("module_a.log", 40), ("module_e.log", 30),
                      ("module_b.log", 20), ("module_d.log", 10)):
        folder.add(name, age)
    folder.add("other.bin", 99)
    (folder.dir / "module_dir").mkdir()

    cp = folder.run(2, 1, "module")

    assert cp.returncode == 0, cp.stderr
    assert folder.names() == ["module_b.log", "module_d.log", "module_dir", "other.bin"]
    assert folder.warnings() == []


def test_nothing_is_deleted_at_the_limits(folder):
    folder.add("module_1.log", 2)
    folder.add("module_2.log", 1)

    cp = folder.run(2, 1, "module")

    assert cp.returncode == 0, cp.stderr
    assert folder.names() == ["module_1.log", "module_2.log"]


@pytest.mark.parametrize("limit", [2, 10])
def test_ends_when_a_file_cannot_be_deleted(folder, limit):
    folder.stub("rm", "exit 1")
    for i in range(3):
        folder.add(f"module_{i}.log", i, MB)

    cp = folder.run(limit, 1, "module")

    assert cp.returncode != 0
    assert len(folder.names()) == 3
    assert len(folder.warnings()) == 1
