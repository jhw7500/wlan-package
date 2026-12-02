"""postinst `migrate_wbridge_txqueuelen` — 무선 송신 큐 기본값 256 의 업그레이드 1회 강제 반영(#555).

`json_merge` 는 기존 값을 보존하므로, 기본값만 512 → 256 으로 바꾸면 0.8.11·0.8.12 가 이미
저장한 512 가 업그레이드 뒤에도 남는다. postinst 는 이 변경 이전 버전(dpkg 가 넘기는 이전 버전
`$2` < 경계 버전)에서 올라올 때만 값을 기존 값과 상관없이 템플릿 값으로 한 번 바꾸고, 그 뒤의
업그레이드·같은 버전 재설치·신규 설치에서는 건드리지 않는다.

postinst 에서 함수 원문을 꺼내 실제 jq·dpkg 로 실행한다. `chown`·`logger`·`sync` 만 스텁이다.
"""
import json
import os
import re
import shutil
import subprocess

import pytest

_REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), *[".."] * 6))
_POSTINST = os.path.join(_REPO, "dist", "wlan", "DEBIAN", "postinst")
_TMPL = os.path.join(_REPO, "dist", "wlan", "opt", "wlan", "config", "wifi_init_conf.json")

_FUNCS = ("json_object_ok", "atomic_json_install", "json_content_unchanged", "migrate_wbridge_txqueuelen")

pytestmark = pytest.mark.skipif(
    shutil.which("jq") is None or shutil.which("dpkg") is None, reason="jq·dpkg 필요"
)


def _postinst_src():
    with open(_POSTINST, encoding="utf-8") as f:
        return f.read()


def _postinst_fn(name):
    """함수 본문을 원문 그대로 꺼낸다(끝은 열 0 의 단독 `}` 행)."""
    src = _postinst_src()
    head = f"{name}() {{\n"
    assert head in src, f"postinst 에 {name} 이 없다"
    body = src.split(head, 1)[1]
    end = body.find("\n}\n")
    assert end != -1, f"{name} 의 종료 행을 찾지 못했다"
    return f"{head}{body[:end]}\n}}\n"


def _run(tmp_path, active_obj, prev, template=_TMPL):
    """설치본 JSON 을 쓰고 마이그레이션을 실행한 뒤 (rc, 결과 JSON, 다시 썼는지) 를 돌려준다."""
    active = tmp_path / "wifi_init_conf.json"
    active.write_text(json.dumps(active_obj, indent=2) + "\n", encoding="utf-8")
    before = os.stat(active)
    script = "\n".join(
        [
            "set -u",
            "tag=postinst; KEY=PKG",
            'logger() { :; }',
            'chown() { :; }',
            *(_postinst_fn(n) for n in _FUNCS),
            'migrate_wbridge_txqueuelen "$1" "$2" "$3"',
        ]
    )
    proc = subprocess.run(
        ["bash", "-c", script, "postinst-test", str(active), str(template), prev],
        capture_output=True, text=True, timeout=30,
    )
    after = os.stat(active)
    rewritten = (before.st_ino, before.st_mtime_ns) != (after.st_ino, after.st_mtime_ns)
    return proc.returncode, json.loads(active.read_text(encoding="utf-8")), rewritten


def _conf(value=None, with_key=True):
    opt = {"enabled": True, "mode": "normal"}
    if with_key:
        opt["wlan_txqueuelen"] = value
    return {"wbridge": {"engine": "moal", "optimize": opt}, "mlan0": {"STANDARD": "ax"}}


def _txq(obj):
    return obj["wbridge"]["optimize"].get("wlan_txqueuelen")


def test_template_default_is_256():
    with open(_TMPL, encoding="utf-8") as f:
        assert json.load(f)["wbridge"]["optimize"]["wlan_txqueuelen"] == 256


@pytest.mark.parametrize(
    "prev, value, with_key",
    [
        ("0.8.12", 512, True),
        ("0.8.12", 700, True),
        ("0.8.11", 64, True),
        ("0.8.10", None, False),
        ("0.7.0", 10000, True),
    ],
)
def test_upgrade_from_older_version_forces_template_value(tmp_path, prev, value, with_key):
    rc, out, rewritten = _run(tmp_path, _conf(value, with_key), prev)
    assert rc == 0
    assert _txq(out) == 256
    assert rewritten
    assert out["mlan0"] == {"STANDARD": "ax"} and out["wbridge"]["optimize"]["mode"] == "normal"


@pytest.mark.parametrize("prev", ["0.8.13", "0.8.14", "0.9.0"])
def test_upgrade_from_boundary_or_newer_preserves_operator_value(tmp_path, prev):
    rc, out, rewritten = _run(tmp_path, _conf(700), prev)
    assert rc == 0
    assert _txq(out) == 700
    assert not rewritten


def test_fresh_install_does_nothing(tmp_path):
    rc, out, rewritten = _run(tmp_path, _conf(512), "")
    assert rc == 0
    assert _txq(out) == 512
    assert not rewritten


def test_already_template_value_is_not_rewritten(tmp_path):
    rc, out, rewritten = _run(tmp_path, _conf(256), "0.8.12")
    assert rc == 0
    assert _txq(out) == 256
    assert not rewritten


def test_missing_optimize_block_is_left_alone(tmp_path):
    rc, out, rewritten = _run(tmp_path, {"wbridge": {"engine": "moal"}}, "0.8.12")
    assert rc == 0
    assert "optimize" not in out["wbridge"]
    assert not rewritten


@pytest.mark.parametrize("wbridge", ["x", 1, [1], None])
def test_non_object_wbridge_is_left_alone(tmp_path, wbridge):
    # .wbridge 가 객체가 아니면 jq 가 .wbridge.optimize 에서 오류를 내 postinst 가 exit 1 로 멈추면 안 된다.
    rc, out, rewritten = _run(tmp_path, {"wbridge": wbridge, "mlan0": {}}, "0.8.12")
    assert rc == 0
    assert out["wbridge"] == wbridge
    assert not rewritten


def test_value_comes_from_template(tmp_path):
    tmpl = tmp_path / "template.json"
    tmpl.write_text(json.dumps(_conf(128)), encoding="utf-8")
    sub = tmp_path / "active"
    sub.mkdir()
    rc, out, _ = _run(sub, _conf(512), "0.8.12", template=tmpl)
    assert rc == 0
    assert _txq(out) == 128


def test_unreadable_template_value_skips_without_failing(tmp_path):
    tmpl = tmp_path / "template.json"
    tmpl.write_text(json.dumps(_conf(with_key=False)), encoding="utf-8")
    sub = tmp_path / "active"
    sub.mkdir()
    rc, out, rewritten = _run(sub, _conf(512), "0.8.12", template=tmpl)
    assert rc == 0
    assert _txq(out) == 512
    assert not rewritten


def test_called_after_json_merge_with_dpkg_previous_version():
    src = _postinst_src()
    merge = src.index("json_merge /opt/wlan/config/wifi_init_conf.json /usr/local/etc/wifi_init_conf.json")
    call = re.search(
        r'^  migrate_wbridge_txqueuelen /usr/local/etc/wifi_init_conf\.json '
        r'/opt/wlan/config/wifi_init_conf\.json "\$\{2:-\}" \|\| exit 1$',
        src, re.M,
    )
    assert call, "postinst 가 설치본·템플릿·dpkg 이전 버전으로 마이그레이션을 부르지 않는다"
    assert call.start() > merge
