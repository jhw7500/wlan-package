"""패키지 런타임은 i.MX93(SDIO)만 다룬다(#551).

i.MX8MM(PCIe) 보드는 폐기했고 제품도 i.MX93 만 지원한다. 런타임 스크립트·postinst·로거·
진단 도구에 i.MX8 분기, i.MX8 전용 경로, pcie 기본값이 남으면 설정을 못 읽을 때 i.MX93 이
i.MX8 경로로 빠진다(예: 예전 switchd.sh 의 "imx93 이 아니면 imx8 PMIC"). 그 흔적을 정적으로 막고,
설정이 없을 때 eMMC 수명 로거가 i.MX93 경로를 읽는지 실행으로 확인한다.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
from pathlib import Path

import pytest

TESTS_DIR = Path(__file__).resolve().parent
SCRIPTS_DIR = TESTS_DIR.parent
WLAN = TESTS_DIR.parents[3]  # dist/wlan
REPO = TESTS_DIR.parents[5]

# 검사 대상: 장치에서 도는 코드. 시험 파일과 #551 비목표는 뺀다.
EXCLUDED = {
    # #551 비목표: 호출하는 곳 없는 PCIE9098 고정 MAC 도구, 따로 판단한다.
    "usr/local/logger/wifi_mac_save.py",
    "usr/local/logger/wifi_mac_set.py",
}


def runtime_files() -> list[Path]:
    files = [WLAN / "DEBIAN" / "postinst"]
    for pattern in ("usr/local/scripts/*.sh", "usr/local/logger/*.py", "usr/local/tools/wifi-sniff/*.sh"):
        files += sorted(WLAN.glob(pattern))
    keep = []
    for path in files:
        rel = path.relative_to(WLAN).as_posix()
        if rel in EXCLUDED or path.name.endswith("_test.sh"):
            continue
        keep.append(path)
    return keep


# i.MX8(PCIe) 흔적. 대소문자를 가리지 않는다.
FORBIDDEN = [
    (re.compile(r"imx8", re.I), "imx8 이름"),
    (re.compile(r"i\.mx8", re.I), "i.MX8 이름"),
    (re.compile(r"\"pcie\"|'pcie'|:-pcie\b|=pcie\b", re.I), "pcie 버스 값"),
    (re.compile(r"pcie(uart)?9098", re.I), "PCIe 펌웨어·mod_para 블록"),
    (re.compile(r"0-004b"), "i.MX8MM PMIC 레지스터"),
    (re.compile(r"mmcblk2"), "i.MX8MM eMMC 블록 장치"),
    (re.compile(r"/sys/bus/pci/devices"), "PCIe 장치 경로"),
]

# 남겨도 되는 줄(파일, 줄에 들어 있는 글자). mod_para 파일에는 PCIE9098 블록이 그대로 남으므로
# (#551 비목표) 설치 검증 패턴은 두 블록 이름을 모두 받는다.
ALLOWED = [
    ("DEBIAN/postinst", "wifi_mod_para.conf:PCIE9098_0|SD9098_0"),
]


def violations(rel: str, text: str) -> list[str]:
    found = []
    for lineno, line in enumerate(text.splitlines(), 1):
        if any(rel == f and allow in line for f, allow in ALLOWED):
            continue
        for pattern, label in FORBIDDEN:
            if pattern.search(line):
                found.append(f"{rel}:{lineno}: {label}: {line.strip()}")
    return found


@pytest.mark.parametrize(
    "line",
    [
        'BOARD_TYPE="imx8mm"',
        "    imx8mm) MLAN_KO=mlan_imx8.ko ;;",
        "# iMX8MM: mmcblk2",
        "_bus=$(jq -r '.global.BUS_TYPE // \"pcie\"' \"$J\")",
        "BUS_TYPE=${WBRIDGE_BUS_TYPE:-pcie}",
        '_FW="cts/pcie9098_wlan.bin"',
        'PMIC_REGMAP="/sys/kernel/debug/regmap/0-004b/registers"',
        'BUS_LINK="/sys/bus/pci/devices/0000:01:00.0"',
    ],
)
def test_scanner_catches_known_imx8_traces(line):
    """양성 대조: 예전 코드에 있던 줄을 검사기가 잡는다."""
    assert violations("usr/local/scripts/x.sh", line), line


def test_scanner_keeps_the_allowed_mod_para_pattern():
    assert violations("DEBIAN/postinst", '"/lib/firmware/cts/wifi_mod_para.conf:PCIE9098_0|SD9098_0"') == []


def test_runtime_has_no_imx8_or_pcie_trace():
    files = runtime_files()
    assert len(files) > 50, [f.name for f in files]
    found = []
    for path in files:
        found += violations(path.relative_to(WLAN).as_posix(), path.read_text(encoding="utf-8", errors="replace"))
    assert found == []


# 빌드·릴리스 게이트·payload 도 i.MX93 산출물만 다룬다(#551 ②). i.MX8 wbridge·드라이버·wpa·mlanevent,
# PCIe 전용 펌웨어, i.MX8MM eMMC 를 읽던 chk_mmc.sh 와 그 cron 항목이 다시 들어오면 실패한다.
BUILD_FILES = [
    "build.sh",
    "scripts/validate_release.sh",
    "scripts/validate_release_test.sh",
    "scripts/package_tar_test.sh",
    "scripts/source_archive_manifest.txt",
    "dist/wlan/DEBIAN/payload-manifest.txt",
    "dist/wlan/opt/wlan/config/crontab",
    "dist/wlan/opt/wlan/driver/DRIVER_MANIFEST.md",
]
BUILD_FORBIDDEN = re.compile(r"imx8|pcie(?:uart)?9098|chk_mmc", re.I)


def build_violations(rel: str, text: str) -> list[str]:
    return [f"{rel}:{n}: {line.strip()}" for n, line in enumerate(text.splitlines(), 1) if BUILD_FORBIDDEN.search(line)]


@pytest.mark.parametrize(
    "line",
    [
        'MAKE_FOR_IMX8="${WBRIDGE_DIR}/make-for-imx8"',
        '    WBRIDGE_BINS=("wbridge_imx8" "wbridge-tpacket_imx8" "wbridge_imx93" "wbridge-tpacket_imx93")',
        "opt/wlan/driver/mlan_imx8.ko",
        "usr/lib/firmware/cts/pcieuart9098_combo.bin",
        "00 *     * * *    root        /usr/local/scripts/chk_mmc.sh",
    ],
)
def test_build_scanner_catches_known_imx8_artifacts(line):
    """양성 대조: 예전 빌드·목록·crontab 에 있던 줄을 검사기가 잡는다."""
    assert build_violations("x", line), line


def test_build_gates_and_payload_have_no_imx8_artifacts():
    found = []
    for rel in BUILD_FILES:
        path = REPO / rel
        if not path.is_file():
            if (REPO / ".git").exists():
                pytest.fail(f"missing build input: {rel}")
            pytest.skip("not a git checkout (extracted source archive)")
        found += build_violations(rel, path.read_text(encoding="utf-8", errors="replace"))
    assert found == []


def test_no_tracked_imx8_payload_files():
    if not (REPO / ".git").exists():
        pytest.skip("not a git checkout (extracted source archive)")
    tracked = subprocess.run(
        ["git", "-C", str(REPO), "ls-files", "dist/wlan"], capture_output=True, text=True, check=True
    ).stdout.splitlines()
    assert any(p.endswith("wpa_supplicant.imx93") for p in tracked), "git ls-files matcher is broken"
    assert [p for p in tracked if BUILD_FORBIDDEN.search(p.rsplit("/", 1)[-1])] == []


# 문서·스키마·템플릿 주석도 i.MX93(SDIO) 사실만 적는다(#551 ③). 과거 기록(CHANGELOG 지난 절,
# docs/archive, DEBIAN control 이력)·공급사 README·비목표 파일은 목록에 넣지 않는다.
DOC_FILES = [
    "docs/wifi_init_conf.schema.json",
    "docs/wifi_init_conf_webui_handoff.md",
    "docs/wifi_init_conf_guide.md",
    "docs/he_diag_guide.md",
    "docs/knob_audit_2026-07.md",
    "dist/wlan/opt/wlan/config/wifi_init_conf.json",
    "dist/wlan/usr/local/tools/wifi-sniff/README.md",
    "README.md",
    "AGENTS.md",
    "dist/wlan/usr/local/scripts/tests/test_wpa_log_filter.py",
    "dist/wlan/usr/local/scripts/tests/test_wifi_devinfo.py",
    "dist/wlan/usr/local/scripts/wifi_init_config_test.sh",
]
DOC_FORBIDDEN = FORBIDDEN + [(re.compile(r"\bpcie\b|mx8", re.I), "PCIe·MX8 서술")]


def doc_violations(rel: str, text: str) -> list[str]:
    found = []
    for lineno, line in enumerate(text.splitlines(), 1):
        for pattern, label in DOC_FORBIDDEN:
            if pattern.search(line):
                found.append(f"{rel}:{lineno}: {label}: {line.strip()[:160]}")
                break
    return found


@pytest.mark.parametrize(
    "line",
    [
        '            "imx8mm",',
        "| `BUS_TYPE` | detected enum (read-only) | N/A (detected) | 버스 종류. `sdio`\\|`pcie`.",
        "NXP/Marvell 9098 STA 보드(IMX93 SDIO / IMX8MM PCIe)에서",
        "| `.mlan0.net_rx` | `PCIE9098_0` | `SD9098_0` |",
        "- **타겟 플랫폼:** iMX8MP + NXP 88Q9098",
    ],
)
def test_doc_scanner_catches_known_imx8_text(line):
    """양성 대조: 예전 문서에 있던 줄을 검사기가 잡는다."""
    assert doc_violations("x", line), line


def _repo_text(rel: str) -> str:
    path = REPO / rel
    if not path.is_file():
        if (REPO / ".git").exists():
            pytest.fail(f"missing doc: {rel}")
        pytest.skip("not a git checkout (extracted source archive)")
    return path.read_text(encoding="utf-8", errors="replace")


def test_docs_and_schema_have_no_imx8_or_pcie_text():
    found = []
    for rel in DOC_FILES:
        found += doc_violations(rel, _repo_text(rel))
    assert found == []


def test_schema_board_fields_are_detected_read_only_and_by_board_is_gone():
    schema = json.loads(_repo_text("docs/wifi_init_conf.schema.json"))
    glob = schema["properties"]["global"]["properties"]
    assert glob["BOARD_TYPE"]["enum"] == ["imx93"]
    assert glob["BUS_TYPE"]["enum"] == ["sdio"]
    assert glob["BOARD_TYPE"]["x-ui-editable"] == "no"
    assert glob["BUS_TYPE"]["x-ui-editable"] == "no"
    assert "x-ui-editable-by-board" not in json.dumps(schema)


# wlan-bridge scripts/setup-irq-affinity.sh(69bf7e5) 는 --bus-type 이 없으면 WBRIDGE_BUS_TYPE, 그것도 없으면
# pcie 로 보고 PCIe 갈래로 IRQ 를 찾는다. wifi_bridge.sh 는 WBRIDGE_BUS_TYPE 를 더는 내보내지 않으므로
# 부를 때마다 sdio 를 넘겨야 한다.
IRQ_CALL = re.compile(r'"\$OPT_DIR/setup-irq-affinity\.sh"\s+(?P<args>[^>]*)')
BUS_ASSIGN = re.compile(r"^\s*(?:local\s+|export\s+)?BUS_TYPE=(?P<value>\S*)")


def bridge_irq_bus_types(text: str) -> list[str | None]:
    """setup-irq-affinity.sh 호출마다 실제로 넘기는 --bus-type 값. 인자가 없거나 변수에 값이 없으면 None."""
    found: list[str | None] = []
    bus = None
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        assign = BUS_ASSIGN.match(line)
        if assign:
            bus = assign.group("value").strip("\"'")
            continue
        call = IRQ_CALL.search(line)
        if not call or "[ -x" in line:
            continue
        args = call.group("args").split()
        value = None
        if "--bus-type" in args and args.index("--bus-type") + 1 < len(args):
            raw = args[args.index("--bus-type") + 1].strip("\"'")
            value = bus if raw in ("$BUS_TYPE", "${BUS_TYPE}") else raw
        found.append(value)
    return found


def test_bridge_passes_sdio_bus_type_to_irq_affinity():
    text = (SCRIPTS_DIR / "wifi_bridge.sh").read_text(encoding="utf-8")
    assert bridge_irq_bus_types(text) == ["sdio"]


@pytest.mark.parametrize(
    "old, new",
    [
        (' --bus-type "$BUS_TYPE"', ""),  # 인자를 빼면 IRQ 스크립트가 pcie 로 본다
        ("        BUS_TYPE=sdio\n", ""),  # 값 없는 변수를 넘긴다
        ("        BUS_TYPE=sdio\n", "        BUS_TYPE=pcie\n"),
    ],
)
def test_bridge_bus_type_check_catches_mutations(old, new):
    """양성 대조: 브리지가 sdio 를 넘기지 않게 바꾼 사본을 검사기가 잡는다."""
    text = (SCRIPTS_DIR / "wifi_bridge.sh").read_text(encoding="utf-8")
    assert text.count(old) == 1, old
    assert bridge_irq_bus_types(text.replace(old, new)) != ["sdio"]


def _run_mmc_logger(tmp_path: Path, conf: str | None) -> list[str]:
    stub = tmp_path / "bin"
    stub.mkdir()
    log = tmp_path / "logger.log"
    (stub / "logger").write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{log}"\n')
    (stub / "logger").chmod(0o755)
    conf_path = tmp_path / "wifi_init_conf.json"
    if conf is not None:
        conf_path.write_text(conf)
    env = dict(
        os.environ,
        PATH=f"{stub}:{os.environ['PATH']}",
        WIFI_INIT_CONF_JSON=str(conf_path),
        WIFI_LOGGER_ONESHOT="1",
        WIFI_LOGGER_COMMAND_TIMEOUT_SEC="2",
        WIFI_LOGGER_COMMAND_LIB=str(SCRIPTS_DIR / "wifi_logger_command_lib.sh"),
    )
    env.pop("WIFI_MMC_EXT_CSD_PATH", None)
    proc = subprocess.run(
        ["bash", str(SCRIPTS_DIR / "wifi_logger_mmc.sh")], env=env, capture_output=True, text=True, timeout=30
    )
    assert proc.returncode == 0, proc.stderr
    return log.read_text().splitlines() if log.exists() else []


@pytest.mark.parametrize(
    "conf",
    [
        None,  # 설정 파일 없음
        "{not json",  # 깨진 설정 — jq 가 빈 값을 낸다
        '{"global":{"BOARD_TYPE":"imx8mm"}}',  # 남은 옛 값
    ],
)
def test_mmc_logger_reads_the_imx93_emmc_without_a_usable_config(tmp_path, conf):
    lines = _run_mmc_logger(tmp_path, conf)
    failed = [line for line in lines if "MMC read failed" in line]
    assert failed, lines
    assert all("/sys/kernel/debug/mmc0/mmc0:0001/ext_csd" in line for line in failed), failed
