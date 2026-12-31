"""비공개일 때만 CI 를 자체 실행기로 보내고, 그 실행기가 공개 저장소의 작업을 받지 않게 고정한다(#675).

`docker` 와 `gh` 는 호출만 적는 대역이다. PATH 에 진짜로 이어지는 것이 없다.
워크플로는 PyYAML 없이 읽는다. 게이트가 도는 환경에 그 패키지가 없다.
"""
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github/workflows"
RUNNER = REPO / ".github/runner"
RUN_ONCE = RUNNER / "run-once.sh"
HOOK = RUNNER / "require-private.sh"
HOOK_IN_IMAGE = "/opt/wlan-package-ci/require-private.sh"
RUNNER_JOBS = {
    ("source-gate.yml", "source-gate"),
    ("build-test.yml", "check-enabled"),
    ("build-test.yml", "build"),
    ("shellcheck.yml", "check-enabled"),
    ("shellcheck.yml", "shellcheck"),
}
RUNNER_WORKFLOWS = sorted({name for name, _ in RUNNER_JOBS})
HOSTED_ONLY = "runner.environment == 'github-hosted'"


def jobs(filename):
    text = (WORKFLOWS / filename).read_text(encoding="utf-8").split("\njobs:\n", 1)[1]
    parts = re.split(r"^  ([\w-]+):\n", text, flags=re.M)
    return dict(zip(parts[1::2], parts[2::2]))


def steps(job):
    """주석은 뺀다. 다음 단계의 주석이 앞 단계의 글로 읽히지 않게 한다."""
    text = re.sub(r"^ *#.*\n", "", job.split("\n    steps:\n", 1)[1], flags=re.M)
    return re.split(r"^      - ", text, flags=re.M)[1:]


def field(text, name, indent, *, optional=False):
    values = re.findall(rf"^ {{{indent}}}{name}: (.+)$", text, re.M)
    if optional and not values:
        return None
    [value] = values
    return value


def selected_runner(expression, *, private, variable):
    """`a && b || c` 를 계산한다. GitHub 와 파이썬 모두 결과를 정한 피연산자를 돌려준다."""
    match = re.fullmatch(r"\$\{\{ (.+) \}\}", expression)
    assert match, expression
    source = (
        match[1]
        .replace("github.event.repository.private", "private")
        .replace("vars.CI_RUNNER", "variable")
        .replace("&&", "and")
        .replace("||", "or")
    )
    return eval(  # noqa: S307 - 입력은 이 저장소의 워크플로다
        source, {"__builtins__": {}}, {"private": private, "variable": variable}
    )


def test_every_job_of_the_three_checks_is_covered():
    assert {(name, job) for name in RUNNER_WORKFLOWS for job in jobs(name)} == RUNNER_JOBS


@pytest.mark.parametrize(("filename", "job"), sorted(RUNNER_JOBS))
@pytest.mark.parametrize(
    ("private", "variable", "expected"),
    (
        (True, "wlan-package-ci", "wlan-package-ci"),
        (True, "", "ubuntu-24.04"),
        (False, "wlan-package-ci", "ubuntu-24.04"),
        (False, "", "ubuntu-24.04"),
        (None, "wlan-package-ci", "ubuntu-24.04"),
    ),
)
def test_only_a_private_repository_with_the_variable_uses_its_own_runner(
    filename, job, private, variable, expected,
):
    expression = field(jobs(filename)[job], "runs-on", 4)
    assert selected_runner(expression, private=private, variable=variable) == expected


def test_no_other_workflow_reads_the_runner_variable():
    readers = [path.name for path in sorted(WORKFLOWS.glob("*.yml"))
               if "CI_RUNNER" in path.read_text(encoding="utf-8")]
    assert readers == RUNNER_WORKFLOWS


@pytest.mark.parametrize(("filename", "job"), sorted(RUNNER_JOBS))
def test_a_stuck_job_leaves_the_only_runner(filename, job):
    assert int(field(jobs(filename)[job], "timeout-minutes", 4)) <= 30


def installing_steps():
    return [
        (name, step)
        for name in RUNNER_WORKFLOWS for job in jobs(name).values() for step in steps(job)
        if re.search(r"\bsudo\b|\bpip install\b", step)
    ]


def test_steps_that_install_run_only_on_a_github_runner():
    """컨테이너는 sudo 를 거부한다. 도구는 이미지에 들어 있다."""
    found = installing_steps()
    assert [name for name, _ in found] == RUNNER_WORKFLOWS
    for name, step in found:
        assert HOSTED_ONLY in field(step, "if", 8).split(" && "), name


def test_its_own_runner_fails_when_the_namespace_tests_are_left_out():
    """그 시험은 스킵되지 않고 경고만 남긴 채 빠지므로, 경고 문구가 유일한 흔적이다."""
    [step] = [step for step in steps(jobs("source-gate.yml")["source-gate"])
              if field(step, "if", 8, optional=True) == "runner.environment == 'self-hosted'"]
    [phrase] = re.findall(r"grep -q '(.+)' gate\.log", step)
    tests = REPO / "dist/wlan/usr/local/scripts/tests/test_wifi_connect_cli.py"
    assert f'f"{phrase} (' in tests.read_text(encoding="utf-8")


def image_packages():
    text = (RUNNER / "Dockerfile").read_text(encoding="utf-8").replace("\\\n", " ")
    [system] = re.findall(r"apt-get install -y --no-install-recommends ([^&]+)", text)
    [python] = re.findall(r"pip install --break-system-packages --no-cache-dir (.+)", text)
    return set(system.split()), set(python.split())


def test_the_image_has_every_package_the_workflows_install():
    system, python = set(), set()
    for _, step in installing_steps():
        text = step.replace("\\\n", " ")
        for packages in re.findall(r"apt-get install -y (.+)", text):
            system |= set(packages.split())
        for packages in re.findall(r"pip install --upgrade (.+)", text):
            python |= set(packages.split())
    assert {"tshark", "shellcheck", "libpcap-dev"} <= system and "pytest" in python
    in_image_system, in_image_python = image_packages()
    assert system - in_image_system == set()
    assert python - in_image_python == set()


def test_the_image_carries_the_hook_where_the_runner_looks_for_it():
    lines = (RUNNER / "Dockerfile").read_text(encoding="utf-8").splitlines()
    assert f"COPY --chmod=755 require-private.sh {HOOK_IN_IMAGE}" in lines
    assert "ENV LANG=C.UTF-8" in lines
    assert lines[-1] == "USER runner"


@pytest.mark.parametrize(
    ("value", "expected"), (("true", "true"), ("false", "false"), ("false  # 이유", "false"))
)
def test_the_config_switch_works_without_yq(tmp_path, value, expected):
    """GitHub 이미지에는 yq 가 있지만 자체 실행기 이미지에는 없다."""
    action = (REPO / ".github/actions/check-workflow-enabled/action.yml").read_text(encoding="utf-8")
    script = re.sub(r"^ {8}", "", action.split("      run: |\n", 1)[1], flags=re.M)
    (tmp_path / ".github").mkdir()
    (tmp_path / ".github/workflow-config.yml").write_text(
        "workflows:\n  other:\n    enabled: true\n\n  build-test:\n"
        f"    # enabled: true\n    enabled: {value}\n    description: \"x\"\n", encoding="utf-8")
    tools = tmp_path / "bin"
    tools.mkdir()
    for name in ("awk", "cat", "tr"):
        (tools / name).symlink_to(shutil.which(name))
    output = tmp_path / "output"
    result = subprocess.run(
        ["/bin/bash", "-e", "-o", "pipefail", "-c", script], cwd=tmp_path,
        env={"PATH": str(tools), "GITHUB_OUTPUT": str(output),
             "WORKFLOW_NAME": "build-test", "FORCE_RUN": "false"},
        capture_output=True, text=True, timeout=30,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert output.read_text(encoding="utf-8").splitlines()[0] == f"enabled={expected}"


# --- 실행기 -----------------------------------------------------------------

REMOVE = "docker [rm] [-f] [wlan-package-ci] [wlan-package-ci-net]"
LOGIN_CHECK = "gh [auth] [token]"
PRIVATE_CHECK = "gh [api] [repos/jhw7500/wlan-package] [--jq] [.private]"
NETWORK_RULES = """\
*filter
:OUTPUT DROP
-A OUTPUT -o lo -j ACCEPT
-A OUTPUT -d 1.1.1.1 -p udp --dport 53 -j ACCEPT
-A OUTPUT -d 1.1.1.1 -p tcp --dport 53 -j ACCEPT
-A OUTPUT -d 8.8.8.8 -p udp --dport 53 -j ACCEPT
-A OUTPUT -d 8.8.8.8 -p tcp --dport 53 -j ACCEPT
-A OUTPUT -d 10.0.0.0/8 -j REJECT
-A OUTPUT -d 100.64.0.0/10 -j REJECT
-A OUTPUT -d 169.254.0.0/16 -j REJECT
-A OUTPUT -d 172.16.0.0/12 -j REJECT
-A OUTPUT -d 192.168.0.0/16 -j REJECT
-A OUTPUT -p tcp --dport 443 -j ACCEPT
-A OUTPUT -j REJECT
COMMIT
"""
STAND_IN = """#!/bin/bash
printf '%s' "${0##*/}" >>"$CALLS"
printf ' [%s]' "$@" >>"$CALLS"
printf '\\n' >>"$CALLS"
"""
DOCKER = STAND_IN + """
case "$*" in
*iptables-restore) cat >"$CALLS.rules"; exit "$RULES_RC" ;;
*"test -x"*) exit "$HOOK_RC" ;;
esac
"""
GH = STAND_IN + """
case "$*" in
"auth token") [ "$LOGIN" = yes ] || { echo 'no oauth token found for github.com' >&2; exit 1; }; echo made-up-token ;;
*generate-jitconfig*) printf '41\\nACTIONS_RUNNER_INPUT_JITCONFIG=one-job\\n' ;;
*DELETE*) ;;
*) [ "$PRIVATE" != error ] || exit 1; printf '%s\\n' "$PRIVATE" ;;
esac
"""


@pytest.fixture
def run_once(tmp_path):
    tools = tmp_path / "bin"
    tools.mkdir()
    for name, body in (("docker", DOCKER), ("gh", GH)):
        (tools / name).write_text(body, encoding="utf-8")
        (tools / name).chmod(0o755)
    for name in ("cat", "date", "head", "mktemp", "rm", "tail"):
        (tools / name).symlink_to(shutil.which(name))
    installed = tmp_path / "installed"
    installed.mkdir()
    for name in ("run-once.sh", "seccomp.json"):
        shutil.copy(RUNNER / name, installed / name)
    calls = tmp_path / "calls"

    def run(*, private="true", rules_rc=0, hook_rc=0, login="yes", profile=True):
        if not profile:
            (installed / "seccomp.json").unlink()
        calls.write_text("", encoding="utf-8")
        result = subprocess.run(
            ["/bin/bash", str(installed / "run-once.sh")],
            env={"PATH": str(tools), "TMPDIR": str(tmp_path), "CALLS": str(calls),
                 "PRIVATE": private, "RULES_RC": str(rules_rc), "HOOK_RC": str(hook_rc),
                 "LOGIN": login},
            capture_output=True, text=True, timeout=30,
        )
        return result, calls.read_text(encoding="utf-8").splitlines()

    return run


def registrations(calls):
    return [call for call in calls if "generate-jitconfig" in call]


def started_jobs(calls):
    return [call for call in calls if "[./run.sh]" in call]


@pytest.mark.parametrize("private", ("false", "null", "", "error"))
def test_nothing_starts_unless_the_repository_is_known_to_be_private(run_once, private):
    result, calls = run_once(private=private)
    assert result.returncode != 0
    # 죽은 실행이 남긴 실행기는 그래도 지운다.
    assert calls == [REMOVE, LOGIN_CHECK, PRIVATE_CHECK]
    assert "is not known to be private: not starting a runner" in result.stderr


def test_a_login_that_cannot_be_read_is_named_as_the_reason(run_once):
    """키링이 잠기면 GitHub 는 비공개 저장소가 없다고 답한다. 그래서 먼저 확인한다."""
    result, calls = run_once(login="no")
    assert result.returncode != 0
    assert calls == [REMOVE, LOGIN_CHECK]
    assert "unlock" in result.stderr and "private" not in result.stderr


def test_a_private_repository_gets_one_isolated_job(run_once, tmp_path):
    """두 컨테이너의 옵션을 통째로 비교한다. 옵션 하나만 더해도 격리가 풀릴 수 있다."""
    result, calls = run_once()
    assert result.returncode == 0, result.stderr
    assert "made-up-token" not in result.stdout + result.stderr

    [registration] = registrations(calls)
    assert "[labels[]=wlan-package-ci]" in registration
    assert registration.count("labels[]") == 1

    [job] = started_jobs(calls)
    job = re.sub(r"\[[^]]*/env\]", "[ENV]", job).replace(str(tmp_path / "installed"), "INSTALLED")
    assert job == (
        "docker [run] [--rm] [--name] [wlan-package-ci]"
        " [--network] [container:wlan-package-ci-net] [--env-file] [ENV]"
        f" [--env] [ACTIONS_RUNNER_HOOK_JOB_STARTED={HOOK_IN_IMAGE}]"
        " [--env] [ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT=0]"
        " [--cap-drop] [ALL] [--security-opt] [no-new-privileges]"
        " [--security-opt] [seccomp=INSTALLED/seccomp.json]"
        " [--cpus] [6] [--memory] [8g] [--pids-limit] [1024] [wlan-package-ci] [./run.sh]"
    )
    network = (
        "docker [run] [-d] [--name] [wlan-package-ci-net]"
        " [--cap-drop] [ALL] [--security-opt] [no-new-privileges]"
        " [--cap-add] [NET_ADMIN] [--user] [root]"
        " [--dns] [1.1.1.1] [--dns] [8.8.8.8] [--dns-option] [timeout:1]"
        " [--sysctl] [net.ipv6.conf.all.disable_ipv6=1]"
        " [--entrypoint] [sleep] [wlan-package-ci] [infinity]"
    )
    assert [call for call in calls if call.startswith("docker [run]")][0] == network
    assert len([call for call in calls if call.startswith("docker [run]")]) == 2
    assert (tmp_path / "calls.rules").read_text(encoding="utf-8") == NETWORK_RULES

    order = [calls.index(call) for call in (
        REMOVE, LOGIN_CHECK, PRIVATE_CHECK, network,
        "docker [exec] [-i] [wlan-package-ci-net] [iptables-restore]",
        registration, started_jobs(calls)[0],
    )]
    assert order == sorted(order)
    assert calls[-1] == "gh [api] [-X] [DELETE] [repos/jhw7500/wlan-package/actions/runners/41]"


@pytest.mark.parametrize("failure", ({"rules_rc": 1}, {"hook_rc": 1}, {"profile": False}))
def test_nothing_registers_without_the_rules_the_hook_and_the_profile(run_once, failure):
    result, calls = run_once(**failure)
    assert result.returncode != 0
    assert registrations(calls) == [] and started_jobs(calls) == []


def test_the_service_starts_the_installed_script_again_after_every_job():
    unit = (RUNNER / "wlan-package-ci.service").read_text(encoding="utf-8")
    assert "\nExecStart=%h/.local/share/wlan-package-ci/run-once.sh\n" in unit
    assert "\nRestart=always\n" in unit


def test_the_profile_adds_only_the_call_the_namespace_tests_make():
    """`unshare -Upf`(#297 시험) 말고 다른 네임스페이스를 만들 수 없어야 한다."""
    profile = json.loads((RUNNER / "seccomp.json").read_text(encoding="utf-8"))
    assert profile["defaultAction"] == "SCMP_ACT_ERRNO"
    # Docker 기본 프로필에서 이 호출은 컨테이너에 CAP_SYS_ADMIN 이 있을 때만 열린다.
    rules = [rule for rule in profile["syscalls"] if "unshare" in rule["names"]]
    without_capability = [rule for rule in rules if "caps" not in rule.get("includes", {})]
    new_user_and_pid = 0x10000000 | 0x20000000
    assert without_capability == [{
        "names": ["unshare"], "action": "SCMP_ACT_ALLOW",
        "args": [{"index": 0, "value": new_user_and_pid, "op": "SCMP_CMP_EQ"}],
    }]


KILL_RUNNER = "\tkill -KILL -1\n"


@pytest.fixture
def harmless_hook(tmp_path):
    """kill 을 바꾼 사본. 진짜 파일은 이 사용자의 프로세스를 모두 끝낸다."""
    source = HOOK.read_text(encoding="utf-8")
    assert source.count("kill") == 1 and source.count(KILL_RUNNER) == 1
    guarded = "if [ -O /proc/1 ]; then\n" + KILL_RUNNER + "fi\nexit 1\n"
    assert source.endswith(guarded)
    copy = tmp_path / "hook.sh"
    copy.write_text(source.replace(guarded, "exit 97\n"), encoding="utf-8")
    return copy


@pytest.mark.parametrize(
    ("event", "expected"),
    (
        ('{"repository": {"private": true}}', 0),
        ('{"repository": {"private": false}}', 97),
        ('{"repository": {"private": null}}', 97),
        ('{"repository": {}}', 97),
        ("not json", 97),
        ("", 97),
        (None, 97),
    ),
)
def test_the_hook_lets_only_a_private_event_through(harmless_hook, tmp_path, event, expected):
    path = tmp_path / "event.json"
    if event is not None:
        path.write_text(event, encoding="utf-8")
    # 앞선 단계가 PATH 앞에 둔 jq 가 판정하면 안 된다.
    planted = tmp_path / "planted"
    planted.mkdir()
    (planted / "jq").write_text("#!/bin/sh\necho true\n", encoding="utf-8")
    (planted / "jq").chmod(0o755)
    result = subprocess.run(
        ["/bin/bash", str(harmless_hook)],
        env={"PATH": f"{planted}{os.pathsep}/usr/bin:/bin", "GITHUB_EVENT_PATH": str(path)},
        capture_output=True, text=True, timeout=30,
    )
    assert result.returncode == expected, result.stderr
