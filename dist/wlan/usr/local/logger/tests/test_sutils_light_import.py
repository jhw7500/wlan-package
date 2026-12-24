"""sUTILS 를 읽는 프로그램은 numpy·paho·serial 을 메모리에 올리지 않는다(#633).

sUTILS.py 가 맨 위에서 이 셋을 읽어, Logger 만 쓰는 데몬마다 전용 메모리가 8.5~13 MiB 씩 더 들었다.
sUTILS 를 읽는 파일을 소스에서 직접 찾아, 파일마다 새 프로세스에서 import 하고 세 라이브러리를 찾으려
했는지 본다. 다른 시험이 sys.modules["sUTILS"] 를 MagicMock 으로 채우므로 같은 프로세스에서는 볼 수 없다.
"""

import ast
import json
import subprocess
import sys
from pathlib import Path

import pytest

WLAN_ROOT = Path(__file__).resolve().parents[4]
LOGGER_DIR = WLAN_ROOT / "usr/local/logger"
HEAVY = ("numpy", "paho", "serial")

# argv: HEAVY(JSON), 읽을 파일, 그 파일이 sUTILS 에서 가져오는 이름들(JSON)
_CHILD = """
import importlib.util, json, logging, logging.handlers, sys
from unittest.mock import MagicMock

heavy, path, names = json.loads(sys.argv[1]), sys.argv[2], json.loads(sys.argv[3])
asked = []


class Block:
    # 설치돼 있든 없든 같은 결과가 나오게, 찾으려 한 것만 적고 막는다.
    def find_spec(self, name, path=None, target=None):
        if name.split(".")[0] in heavy:
            asked.append(name)
            raise ImportError("blocked by the test: " + name)
        return None


sys.meta_path.insert(0, Block())
for name in ("scapy", "scapy.config", "scapy.sendrecv", "scapy.layers", "scapy.layers.l2",
             "scapy.layers.inet", "scapy.layers.dhcp", "scapy.arch"):
    sys.modules[name] = MagicMock()
logging.handlers.SysLogHandler.createSocket = lambda self: None
logging.handlers.SysLogHandler.emit = lambda self, record: None

sys.argv = [path]
error, missing = "", []
try:
    spec = importlib.util.spec_from_file_location("under_test", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    import sUTILS  # 함수 안에서 늦게 읽는 파일도 결국 이것을 읽는다
    missing = [name for name in names if not hasattr(sUTILS, name)]
except ImportError as e:
    error = str(e)
print("RESULT " + json.dumps({"asked": asked, "error": error, "missing": missing}))
"""


def _readers():
    """{파일: sUTILS 에서 가져오는 이름} — 함수 안의 import 도 센다. 시험 파일은 뺀다."""
    found = {}
    for path in sorted(WLAN_ROOT.rglob("*.py")):
        if "tests" in path.relative_to(WLAN_ROOT).parts:
            continue
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"), filename=str(path))):
            if isinstance(node, ast.ImportFrom) and node.module == "sUTILS":
                found.setdefault(path, []).extend(alias.name for alias in node.names)
            elif isinstance(node, ast.Import) and any(a.name == "sUTILS" for a in node.names):
                found.setdefault(path, [])
    return found


READERS = _readers()


def test_reader_search_finds_the_daemons():
    names = {path.name for path in READERS}
    assert {"wifi_roam.py", "wifi_bgscan.py", "wifi_logger_link.py", "wifi_logger_scan.py",
            "wifi_logger_stat.py", "wifi_logger_summary.py", "wifi_snmp.py"} <= names


@pytest.mark.parametrize("path", list(READERS), ids=lambda p: str(p.relative_to(WLAN_ROOT)))
def test_reader_does_not_ask_for_heavy_libraries(path):
    result = subprocess.run(
        [sys.executable, "-c", _CHILD, json.dumps(HEAVY), str(path), json.dumps(READERS[path])],
        cwd=LOGGER_DIR, env={"PATH": "/usr/bin:/bin", "PYTHONPATH": str(LOGGER_DIR),
                             "PYTHONDONTWRITEBYTECODE": "1"},
        text=True, capture_output=True, timeout=30,
    )
    lines = [line for line in result.stdout.splitlines() if line.startswith("RESULT ")]
    assert len(lines) == 1, (result.returncode, result.stderr[-500:])
    assert json.loads(lines[0][7:]) == {"asked": [], "error": "", "missing": []}
