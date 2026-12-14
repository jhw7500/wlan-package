"""릴리스 게이트의 커버리지가 조용히 새지 않도록 고정한다.

게이트는 두 층이다:

* ``validate_release.sh source`` — 산출물 비의존. **CI 가 돌린다.**
* ``validate_release.sh pre``    — 위에 산출물 의존 검사를 더한 것. 릴리스 빌드 전용.

이 분리에는 실패 모드가 둘 있고, 둘 다 **이미 일어난 적이 있다**:

1. 새 검사를 ``run_prebuild`` 에 직접 붙이면 CI 가 못 본다. #279 의 블로커 3건이
   그렇게 머지됐다(게이트 자체가 CI 에서 안 돌던 시절).
2. 새 테스트 스크립트를 만들고 목록에 안 넣으면 아무도 안 돌린다. 실제로
   ``wifi_radio_test.sh`` 는 mock 기반이라 어디서든 도는데 목록에 없었고,
   ``validate_release_test.sh`` 는 게이트 자신의 테스트인데 호출처가 없었다.

exit code 만 보는 검사로는 둘 다 안 잡힌다 — 빠진 검사는 실패하지 않고 그냥 없다.
그래서 게이트 스크립트의 **모양**을 단언한다(이 저장소가 이미 쓰는 관용구:
``wifi_init_config_test.sh`` 의 "has one update_mac write point").
"""
import os
import re
import shutil
import tempfile
import subprocess
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
GATE = REPO / "scripts" / "validate_release.sh"

# run_prebuild 가 불러도 되는 것. 산출물이 필요한 검사와 소스 검사 위임뿐이다.
PREBUILD_ALLOWED = {
    'cd "$REPO"',
    "validate_source_product_defaults",
    "validate_payload_manifest",
    "bash scripts/validate_release_test.sh",
    "run_source",
}

# 진행 표시는 검사가 아니다. 게이트는 산출물 없이 수 분을 도는데, 그동안 아무것도
# 찍지 않으면 "멈춤"과 구별되지 않아 사람이 빌드를 중단한다. 중단은 자체 테스트가
# 임시 교체한 staging 파일을 복원 못 한 채 남길 수 있으므로 침묵 자체가 위험하다.
# 따라서 `gate_step` 호출은 위 목록의 예외로 둔다 — 다만 그 예외가 검사를 숨기는
# 통로가 되지 않도록, gate_step 이 정말 출력만 하는지를 아래에서 따로 단언한다.
PROGRESS_CALL = "gate_step "

# 게이트에서 제외되는 테스트 스크립트 — 전부 실기 자원을 요구한다.
# 새로 넣으려면 여기에 이유와 함께 적어야 한다(빈칸으로 두면 이 테스트가 막는다).
ON_TARGET_ONLY = {
    "dist/wlan/usr/local/scripts/emmc_test.sh":
        "/dev/mmcblk2 에 직접 접근한다 (EMMC_DEV 기본값)",
    "dist/wlan/usr/local/scripts/wbridge_smoke_test.sh":
        "systemctl daemon-reload 와 /usr/local/etc/wifi_init_conf.json 을 건드린다",
    "dist/wlan/usr/local/vhl_daemon/tests/test_vhld.sh":
        "동작 중인 vhld 데몬(127.0.0.1:50000)에 접속한다",
}


def _function_body(name):
    text = GATE.read_text(encoding="utf-8")
    m = re.search(rf"^{name}\(\) \{{\n(.*?)^\}}$", text, re.M | re.S)
    assert m, f"{name}() 를 {GATE} 에서 찾지 못했다"
    return m.group(1)


def _source_test_list():
    """run_source 의 셸 스위트 목록(경로들)."""
    body = _function_body("run_source")
    m = re.search(r"for test in \\\n(.*?); do$", body, re.M | re.S)
    assert m, "run_source 의 셸 스위트 목록을 찾지 못했다"
    return {
        line.strip().rstrip("\\").strip()
        for line in m.group(1).splitlines()
        if line.strip().rstrip("\\").strip()
    }


class PrebuildStaysThin(unittest.TestCase):
    """`pre` 에 검사를 직접 붙이면 CI 가 놓친다 — 붙이지 못하게 한다."""

    def test_run_prebuild_only_delegates(self):
        stray = []
        for raw in _function_body("run_prebuild").splitlines():
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith(PROGRESS_CALL):
                continue
            if line not in PREBUILD_ALLOWED:
                stray.append(line)
        self.assertEqual(
            stray, [],
            "run_prebuild 에 직접 붙은 검사가 있다. 산출물이 필요 없으면 run_source 로 "
            "옮겨라 — 그래야 CI 가 본다.",
        )

    def test_run_prebuild_delegates_to_run_source(self):
        self.assertIn("run_source", _function_body("run_prebuild"))

    def test_progress_helper_only_reports(self):
        """`gate_step` 예외가 검사를 숨기는 통로가 되지 않게 한다.

        run_prebuild 의 허용 목록은 `gate_step ...` 을 통째로 면제한다. 그 면제가
        안전한 이유는 gate_step 이 출력만 하기 때문이므로, 그 전제가 깨지면
        면제도 깨져야 한다.
        """
        offenders = [
            line.strip()
            for line in _function_body("gate_step").splitlines()
            if line.strip() and not line.strip().startswith("#")
            and not line.strip().startswith("printf ")
        ]
        self.assertEqual(
            offenders, [],
            "gate_step 이 출력 외의 일을 한다. run_prebuild 의 면제 근거가 사라졌으니 "
            "검사는 run_source 로 옮기고 gate_step 은 printf 만 남겨라.",
        )


class EveryTestScriptIsWiredOrExcluded(unittest.TestCase):
    """만들어만 두고 아무도 안 돌리는 테스트가 생기지 않게 한다."""

    def test_no_test_script_is_orphaned(self):
        tracked = subprocess.run(
            ["git", "-C", str(REPO), "ls-files",
             "dist/wlan/**_test.sh", "dist/wlan/**/test_*.sh"],
            capture_output=True, text=True, check=True,
        ).stdout.split()
        self.assertTrue(tracked, "테스트 스크립트를 하나도 못 찾았다 — 탐색이 깨졌다")

        wired = _source_test_list()
        orphans = [
            path for path in tracked
            if path not in wired and path not in ON_TARGET_ONLY
        ]
        self.assertEqual(
            orphans, [],
            "게이트에서 아무도 안 돌리는 테스트 스크립트다. run_source 목록에 넣거나, "
            "실기 전용이면 ON_TARGET_ONLY 에 이유와 함께 등록하라.",
        )

    def test_exclusions_carry_a_reason(self):
        for path, reason in ON_TARGET_ONLY.items():
            self.assertTrue(reason.strip(), f"{path} 의 제외 사유가 비어 있다")
            self.assertTrue(
                (REPO / path).exists(),
                f"{path} 가 없다 — 제외 목록이 낡았다",
            )


class SourceGateIsReachableFromCI(unittest.TestCase):
    """게이트를 CI 에서 부를 수 있어야 한다 — 서브커맨드가 살아 있는지 본다."""

    def test_source_subcommand_is_dispatched(self):
        text = GATE.read_text(encoding="utf-8")
        self.assertRegex(text, r"(?m)^\s*source\)\s*run_source\s*;;")

    def test_usage_mentions_source(self):
        self.assertIn("<source|pre|package", GATE.read_text(encoding="utf-8"))

    def test_source_runs_pcap_analyzer_unit_tests(self):
        """source 게이트가 실캡처 없이 도는 pcap 회귀 테스트를 실행한다."""
        probe = r'''
source "$1"
python3() { printf '__PYTHON__ %s\n' "$*"; }
bash() { :; }
find() { :; }
run_source
'''
        result = subprocess.run(
            ["bash", "-c", probe, "gate-probe", str(GATE)],
            cwd=REPO,
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertIn(
            "__PYTHON__ -m pytest "
            "dist/wlan/usr/local/tools/pcap-analyzer/tests/test_assoc_4way.py "
            "dist/wlan/usr/local/tools/pcap-analyzer/tests/test_extractor.py "
            "dist/wlan/usr/local/tools/pcap-analyzer/tests/test_models.py "
            "dist/wlan/usr/local/tools/pcap-analyzer/tests/test_ping_matching.py -q",
            result.stdout,
        )

    def test_source_runs_factory_provision_with_packaged_helper(self):
        """CI must exercise provisioning with this checkout's actual selector helper."""
        probe = r'''
source "$1"
python3() { :; }
bash() { printf '__SHELL__ %s helper=%s\n' "$1" "${PROVISION_TEST_TOPOLOGY_HELPER:-}"; }
find() { :; }
run_source
'''
        result = subprocess.run(
            ["bash", "-c", probe, "gate-probe", str(GATE)],
            cwd=REPO, capture_output=True, text=True, check=True,
        )
        self.assertIn(
            "__SHELL__ wlan-opc/scripts/provision/test_bd_provision_factory_topology.sh "
            f"helper={REPO}/dist/wlan/usr/local/scripts/wifi_factory_topology.py",
            result.stdout,
        )


class NativeLoggerBuildPreparation(unittest.TestCase):
    def test_release_prepares_start_logger_before_prebuild_gate(self):
        # Both targets use host cc here; the ARM64 package gate checks ABI.
        for arch in ("aarch64", "arm64", "x86_64"):
            with self.subTest(arch=arch), tempfile.TemporaryDirectory() as scratch:
                root = Path(scratch)
                lib = root / "dist/wlan/opt/ftpcmd/lib"
                lib.mkdir(parents=True)
                for name in ("Makefile", "ftpcmd_start_log.c"):
                    shutil.copy2(REPO / "dist/wlan/opt/ftpcmd/lib" / name, lib / name)
                shutil.copy2(REPO / "build.sh", root / "build.sh")
                scripts = root / "scripts"
                scripts.mkdir()
                gate = scripts / "validate_release.sh"
                gate.write_text('''#!/bin/sh
helper="$PWD/dist/wlan/opt/ftpcmd/lib/ftpcmd_start_log"
[ "$1" = pre ] || exit 80
if [ ! -f "$helper" ] || [ ! -x "$helper" ] || [ -L "$helper" ]; then
    printf 'TEST: native logger missing at pre gate\n'
    exit 78
fi
printf 'TEST: native logger ready at pre gate\n'
exit 77
''')
                stubs = root / "stubs"
                stubs.mkdir()
                uname = stubs / "uname"
                uname.write_text("#!/bin/sh\nprintf '%s\\n' '" + arch + "'\n")
                uname.chmod(0o755)
                result = subprocess.run(
                    ["bash", str(root / "build.sh"), "--release"], cwd=root,
                    env={**os.environ, "PATH": str(stubs) + ":" + os.environ["PATH"],
                         "CC": "cc", "CROSS_CC": "cc", "CPPFLAGS": "", "CFLAGS": "",
                         "LDFLAGS": "", "LDLIBS": ""},
                    capture_output=True, text=True, timeout=15,
                )
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("TEST: native logger ready at pre gate", result.stdout)
                self.assertNotIn("Building wbridge", result.stdout)
                self.assertFalse((root / "release").exists())


class ReleaseGateRunsAfterStaging(unittest.TestCase):
    """#573: 이전 개발 빌드가 없는 새 클론에서 --release 가 돌려면, pre 게이트가 불릴 때
    게이트 2/4(payload manifest)와 3/4(자체 시험 픽스처)가 읽는 산출물이 이번 빌드로
    이미 스테이징돼 있어야 한다. 스테이징 디렉터리가 없는 임시 루트에서 확인한다."""

    BRIDGE_PREFIX = "usr/local/wlan-bridge/"
    GATE_STUB = r'''#!/bin/sh
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
[ "$1" = pre ] || exit 80
missing=0
while IFS= read -r rel; do
    if [ ! -f "$root/dist/wlan/$rel" ] || [ -L "$root/dist/wlan/$rel" ]; then
        printf 'TEST: missing at pre gate: %s\n' "$rel"
        missing=1
    fi
done < "$root/required.txt"
[ "$missing" -eq 0 ] && printf 'TEST: staged artifacts ready at pre gate\n'
exit 77
'''

    @staticmethod
    def _bridge_payload():
        manifest = (REPO / "dist/wlan/DEBIAN/payload-manifest.txt").read_text(encoding="utf-8")
        return [line.strip() for line in manifest.splitlines()
                if line.strip().startswith(ReleaseGateRunsAfterStaging.BRIDGE_PREFIX)]

    @staticmethod
    def _self_test_runtime_binaries():
        """게이트 3/4 의 make_tree 가 dist/wlan 에서 직접 복사하는 실행 파일 목록."""
        text = (REPO / "scripts/validate_release_test.sh").read_text(encoding="utf-8")
        pattern = r"for rel in \\\n((?:[ \t]+[\w./@-]+ \\\n)*[ \t]+[\w./@-]+); do"
        for block in re.finditer(pattern, text):
            names = block.group(1).replace("\\", " ").split()
            if "usr/local/opc/bin/opcd" in names:
                return names
        raise AssertionError("gate self-test runtime binary list not found")

    def _make_tree(self, root, bridge):
        lib = root / "dist/wlan/opt/ftpcmd/lib"
        lib.mkdir(parents=True)
        for name in ("Makefile", "ftpcmd_start_log.c"):
            shutil.copy2(REPO / "dist/wlan/opt/ftpcmd/lib" / name, lib / name)
        shutil.copy2(REPO / "build.sh", root / "build.sh")
        thermal = root / "dist/wlan/usr/local/scripts/wifi_thermal_state_update.sh"
        thermal.parent.mkdir(parents=True)
        thermal.write_text("#!/bin/sh\n")
        if bridge:
            for rel in self._bridge_payload():
                sub = rel[len(self.BRIDGE_PREFIX):]
                if sub == "scripts/wifi_thermal_state_update.sh":
                    continue  # build.sh 가 dist/wlan/usr/local/scripts 에서 복사한다.
                dest = root / "wlan-bridge" / sub
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_text(sub + "\n")
            wbridge = root / "wlan-bridge/wbridge"
            (wbridge / "Makefile").write_text(
                ".PHONY: clean release\nclean:\n\trm -rf release debug\n"
                "release:\n\tmkdir -p release && touch release/wbridge release/wbridge-tpacket\n")
            cross = wbridge / "make-for-imx93"
            cross.write_text('#!/bin/sh\nset -e\nmkdir -p "$1"\n'
                             ': > "$1/wbridge${BOARD_SUFFIX}"\n'
                             ': > "$1/wbridge-tpacket${BOARD_SUFFIX}"\n')
            cross.chmod(0o755)
        opc = root / "wlan-opc"
        (opc / "opcd").mkdir(parents=True)
        (opc / "opcd/opcd.service").write_text("[Unit]\n")
        (opc / "Makefile").write_text(
            ".PHONY: clean native arm64\nclean:\n\trm -rf build\n"
            "native arm64:\n\tmkdir -p build/$@/opcd build/$@/vhlctl\n"
            "\ttouch build/$@/opcd/opcd build/$@/vhlctl/vhlctl\n")
        vhld = root / "dist/wlan/usr/local/vhl_daemon"
        vhld.mkdir(parents=True)
        (vhld / "Makefile").write_text(
            ".PHONY: clean release cross\nclean:\n\trm -f vhld\nrelease cross:\n\ttouch vhld\n")
        scripts = root / "scripts"
        scripts.mkdir()
        gate = scripts / "validate_release.sh"
        gate.write_text(self.GATE_STUB)
        gate.chmod(0o755)

    def test_pre_gate_sees_this_builds_staged_artifacts(self):
        binaries = self._self_test_runtime_binaries()
        self.assertTrue(any(name.endswith("wbridge_imx93") for name in binaries), binaries)
        bridge_payload = self._bridge_payload()
        self.assertTrue(bridge_payload)
        cases = (
            ("x86_64", True),     # 공식 빌드: cross 호스트, bridge 포함
            # 네이티브: wbridge 는 접미사 없는 이름으로 스테이징된다. 실제 3/4 는 여기서도
            # wbridge_imx93 을 요구해 멈추며, 그 결함은 #573 범위 밖이다(CHANGELOG #573).
            ("aarch64", True),
            ("x86_64", False),    # wlan-bridge 서브모듈 없음: bridge 없는 패키지
        )
        for arch, bridge in cases:
            with self.subTest(arch=arch, bridge=bridge), tempfile.TemporaryDirectory() as scratch:
                root = Path(scratch)
                self._make_tree(root, bridge)
                required = []
                for name in binaries:
                    if name.startswith(self.BRIDGE_PREFIX):
                        if not bridge:
                            continue
                        if arch == "aarch64":
                            name = name.replace("_imx93", "")
                    required.append(name)
                if bridge:
                    required += bridge_payload
                (root / "required.txt").write_text("\n".join(required) + "\n")
                stubs = root / "stubs"
                stubs.mkdir()
                uname = stubs / "uname"
                uname.write_text("#!/bin/sh\nprintf '%s\\n' '" + arch + "'\n")
                uname.chmod(0o755)
                env = {key: value for key, value in os.environ.items()
                       if key != "WLAN_PACKAGE_NO_BRIDGE"}
                env.update({"PATH": str(stubs) + ":" + os.environ["PATH"],
                            "CC": "cc", "CROSS_CC": "cc", "CPPFLAGS": "", "CFLAGS": "",
                            "LDFLAGS": "", "LDLIBS": ""})
                result = subprocess.run(
                    ["bash", str(root / "build.sh"), "--release"], cwd=root, env=env,
                    capture_output=True, text=True, timeout=30,
                )
                output = result.stdout + result.stderr
                self.assertEqual(result.returncode, 1, output)
                self.assertNotIn("TEST: missing at pre gate", result.stdout, output)
                self.assertIn("TEST: staged artifacts ready at pre gate", result.stdout, output)
                self.assertFalse((root / "release").exists())


if __name__ == "__main__":
    unittest.main()
