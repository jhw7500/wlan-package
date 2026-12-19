"""wired_peer_mac.py (#600): eth0 에 보이는 유선 장치 MAC 후보를 읽기 전용으로 출력하는 헬퍼.

소켓·시계·sysfs 를 가짜로 바꿔, 후보 거르기(보드 송신·자기 MAC·그룹 주소·802.1 link-local 목적지·
다른 인터페이스), 종료 코드(0 발견·1 없음·2 사용법·3 링크 down·4 오류), 관찰 시간 상한,
소켓 옵션과 부작용 없음(파일 쓰기·외부 명령 없음)을 본다.
"""

import ast
import errno
import importlib.util
import io
import socket
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "wired_peer_mac.py"

OWN = "02:00:00:00:00:01"  # eth0 자신의 MAC (locally-administered 여도 자기 MAC 이면 뺀다)
PEER = "00:11:22:33:44:55"
OTHER = "00:aa:bb:cc:dd:ee"
BCAST = "ff:ff:ff:ff:ff:ff"

PACKET_HOST, PACKET_BROADCAST, PACKET_MULTICAST, PACKET_OTHERHOST, PACKET_OUTGOING = 0, 1, 2, 3, 4


@pytest.fixture(scope="module")
def wpm():
    spec = importlib.util.spec_from_file_location("wired_peer_mac", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def mac(text):
    return bytes.fromhex(text.replace(":", ""))


def frame(dst, src, ethertype=b"\x08\x06"):
    return mac(dst) + mac(src) + ethertype + b"\x00" * 28


class FakeClock:
    def __init__(self):
        self.t = 100.0

    def __call__(self):
        return self.t


class FakeSocket:
    """recvfrom 마다 시계를 step 만큼 진행한다. 프레임이 다 떨어지면 남은 시간을 흘리고 timeout."""

    def __init__(self, frames, clock, step=0.01, endless=None):
        self.frames = list(frames)
        self.clock = clock
        self.step = step
        self.endless = endless
        self.timeouts = []
        self.closed = False

    def settimeout(self, value):
        self.timeouts.append(value)

    def recvfrom(self, bufsize):
        self.clock.t += self.step
        if self.endless is not None:
            data, pkttype, ifname = self.endless
        elif self.frames:
            data, pkttype, ifname = self.frames.pop(0)
        else:
            self.clock.t += self.timeouts[-1]
            raise socket.timeout("timed out")
        return data[:bufsize], (ifname, 0x0806, pkttype, 1, b"\x00" * 6)

    def close(self):
        self.closed = True


def make_net(tmp_path, carrier="1", address=OWN, iface="eth0"):
    net = tmp_path / "net"
    dev = net / iface
    dev.mkdir(parents=True)
    (dev / "address").write_text(address + "\n")
    if carrier is not None:
        (dev / "carrier").write_text(carrier + "\n")
    return net


def run_main(wpm, tmp_path, frames=(), argv=(), carrier="1", factory=None):
    net = make_net(tmp_path, carrier=carrier)
    clock = FakeClock()
    sockets = []

    def default_factory(iface):
        sock = FakeSocket(frames, clock)
        sockets.append((iface, sock))
        return sock

    out, err = [], []

    class Sink:
        def __init__(self, store):
            self.store = store

        def write(self, text):
            self.store.append(text)

        def flush(self):
            pass

    rc = wpm.main(
        list(argv),
        net_dir=str(net),
        socket_factory=factory or default_factory,
        clock=clock,
        out=Sink(out),
        err=Sink(err),
    )
    return rc, "".join(out), "".join(err), sockets, clock


def test_reports_wired_sources_and_excludes_board_and_noise(wpm, tmp_path):
    frames = [
        (frame(OWN, PEER), PACKET_HOST, "eth0"),
        (frame(OWN, PEER), PACKET_HOST, "eth0"),
        # 유선 장치의 ARP 브로드캐스트: 목적지가 브로드캐스트여도 출발지는 후보다.
        # OTHER 는 사전순으로 PEER 보다 뒤지만 가장 많이 보여 맨 앞에 와야 한다(빈도순 정렬).
        (frame(BCAST, OTHER), PACKET_BROADCAST, "eth0"),
        (frame(BCAST, OTHER), PACKET_BROADCAST, "eth0"),
        (frame(OWN, OTHER), PACKET_HOST, "eth0"),
        # locally-administered 출발지도 후보다(mac_is_assignable 과 같은 규칙).
        (frame(OWN, "02:11:22:33:44:66"), PACKET_HOST, "eth0"),
        # 802.1 link-local 예약 범위 바로 밖(…:10)은 거르지 않는다.
        (frame("01:80:c2:00:00:10", "00:ab:cd:ef:01:02"), PACKET_MULTICAST, "eth0"),
        # 보드가 eth0 로 보낸 프레임(브리지가 무선 쪽에서 넘긴 것): 출발지가 무선 쪽 호스트라 빼야 한다.
        (frame(PEER, "00:66:77:88:99:aa"), PACKET_OUTGOING, "eth0"),
        # eth0 자신의 MAC
        (frame(BCAST, OWN), PACKET_BROADCAST, "eth0"),
        # 관리형 스위치의 LLDP·STP (목적지 01:80:c2:00:00:0e / :00)
        (frame("01:80:c2:00:00:0e", "00:de:ad:be:ef:01"), PACKET_MULTICAST, "eth0"),
        (frame("01:80:c2:00:00:00", "00:de:ad:be:ef:02"), PACKET_MULTICAST, "eth0"),
        # 그룹·zero 출발지
        (frame(BCAST, "01:00:5e:00:00:01"), PACKET_BROADCAST, "eth0"),
        (frame(BCAST, "00:00:00:00:00:00"), PACKET_BROADCAST, "eth0"),
        # bind 전에 쌓였을 수 있는 다른 인터페이스 프레임
        (frame(OWN, "00:12:34:56:78:9a"), PACKET_HOST, "mlan0"),
        # 이더넷 헤더보다 짧은 프레임
        (b"\x00" * 10, PACKET_HOST, "eth0"),
    ]
    rc, out, err, sockets, _ = run_main(wpm, tmp_path, frames)
    assert rc == 0, err
    # 빈도 3 > 2 > 1, 같은 빈도는 MAC 순
    assert out.splitlines() == [OTHER, PEER, "00:ab:cd:ef:01:02", "02:11:22:33:44:66"]
    assert [iface for iface, _ in sockets] == ["eth0"]
    assert sockets[0][1].closed


def test_mlan_and_target_mac_are_not_excluded(wpm, tmp_path):
    # dynamic(출하 기본)은 유선 장치 MAC 을 브리지 iface 에 복제한다. 그 MAC 이 eth0 로 들어오면 후보다.
    cloned = "00:11:22:33:44:55"
    rc, out, _, _, _ = run_main(wpm, tmp_path, [(frame(BCAST, cloned), PACKET_BROADCAST, "eth0")])
    assert rc == 0
    assert out.splitlines() == [cloned]


def test_none_found_returns_1_with_empty_stdout(wpm, tmp_path):
    frames = [(frame(PEER, OTHER), PACKET_OUTGOING, "eth0")]
    rc, out, err, sockets, _ = run_main(wpm, tmp_path, frames)
    assert rc == 1
    assert out == ""
    assert err.strip()
    assert sockets[0][1].closed


def test_link_down_returns_3_without_opening_socket(wpm, tmp_path):
    rc, out, err, sockets, _ = run_main(wpm, tmp_path, carrier="0")
    assert rc == 3
    assert out == ""
    assert "down" in err
    assert sockets == []


def test_carrier_einval_means_link_down(wpm, tmp_path, monkeypatch):
    # 인터페이스가 admin down 이면 /sys/class/net/<if>/carrier 읽기가 EINVAL 로 실패한다.
    real_open = open

    def fake_open(path, *args, **kwargs):
        if str(path).endswith("/carrier"):
            raise OSError(errno.EINVAL, "Invalid argument")
        return real_open(path, *args, **kwargs)

    monkeypatch.setattr(wpm, "open", fake_open, raising=False)
    rc, out, _, sockets, _ = run_main(wpm, tmp_path)
    assert rc == 3
    assert out == ""
    assert sockets == []


def test_missing_interface_returns_4(wpm, tmp_path):
    net = tmp_path / "empty"
    net.mkdir()
    rc = wpm.main([], net_dir=str(net), socket_factory=lambda iface: pytest.fail("socket opened"),
                  clock=FakeClock(), out=sys.stdout, err=sys.stderr)
    assert rc == 4


@pytest.mark.parametrize("exc", [PermissionError(errno.EPERM, "Operation not permitted"),
                                 OSError(errno.ENODEV, "No such device"),
                                 RuntimeError("boom")])
def test_any_socket_failure_returns_4(wpm, tmp_path, exc):
    def factory(iface):
        raise exc

    rc, out, err, _, _ = run_main(wpm, tmp_path, factory=factory)
    assert rc == 4
    assert out == ""
    assert err.strip()


def test_recv_failure_returns_4_and_closes_socket(wpm, tmp_path):
    clock = FakeClock()

    class Broken(FakeSocket):
        def recvfrom(self, bufsize):
            raise OSError(errno.ENETDOWN, "Network is down")

    holder = []

    def factory(iface):
        sock = Broken([], clock)
        holder.append(sock)
        return sock

    rc, out, _, _, _ = run_main(wpm, tmp_path, factory=factory)
    assert rc == 4
    assert out == ""
    assert holder[0].closed


def test_output_write_failure_returns_4(wpm, tmp_path):
    class BrokenOut:
        def write(self, text):
            return len(text)

        def flush(self):
            raise BrokenPipeError(errno.EPIPE, "Broken pipe")

    err = io.StringIO()
    net = make_net(tmp_path)
    clock = FakeClock()
    rc = wpm.main([], net_dir=str(net), socket_factory=lambda iface: FakeSocket(
        [(frame(OWN, PEER), PACKET_HOST, "eth0")], clock), clock=clock, out=BrokenOut(), err=err)
    assert rc == 4
    assert "cannot write output" in err.getvalue()


CLOSED_PIPE_CHILD = """\
import importlib.util, socket, sys, time
spec = importlib.util.spec_from_file_location("wpm", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

class S:
    n = 0
    def settimeout(self, value):
        pass
    def recvfrom(self, bufsize):
        self.n += 1
        if self.n > 1:
            raise socket.timeout("timed out")
        time.sleep(0.5)  # 부모가 읽는 쪽을 닫을 시간을 준다
        frame = bytes.fromhex("020000000001" "001122334455") + b"\\x08\\x06" + bytes(28)
        return frame, ("eth0", 0x0806, 0, 1, b"")
    def close(self):
        pass

sys.exit(m.main(["1"], net_dir=sys.argv[2], socket_factory=lambda iface: S()))
"""


def test_cli_closed_pipe_exits_4_not_120(tmp_path):
    # 실제 파이프의 읽는 쪽이 닫히면 stdout flush 가 EPIPE 로 실패한다. 남은 버퍼가 종료 때 다시
    # flush 되며 실패하면 파이썬은 120 으로 끝나므로, 4 로 끝나려면 출력을 버려야 한다.
    net = make_net(tmp_path)
    proc = subprocess.Popen([sys.executable, "-c", CLOSED_PIPE_CHILD, str(SCRIPT), str(net)],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    proc.stdout.close()
    rc = proc.wait(timeout=30)
    err = proc.stderr.read().decode()
    proc.stderr.close()
    assert "cannot write output" in err, err  # 쓰기 실패 경로를 실제로 탔는지(전제 확인)
    assert rc == 4, (rc, err)


@pytest.mark.parametrize("argv", [["0"], ["11"], ["03"], ["abc"], ["1", "2"], ["-1"], [""], ["\u00b2"]])
def test_bad_arguments_return_2_without_opening_socket(wpm, tmp_path, argv):
    rc, out, err, sockets, _ = run_main(wpm, tmp_path, argv=argv)
    assert rc == 2
    assert out == ""
    assert "Usage" in err
    assert sockets == []


@pytest.mark.parametrize("argv,seconds", [([], 3), (["1"], 1), (["10"], 10)])
def test_observation_window_is_bounded_under_constant_traffic(wpm, tmp_path, argv, seconds):
    clock = FakeClock()
    start = clock.t
    holder = []

    def factory(iface):
        sock = FakeSocket([], clock, step=0.25, endless=(frame(OWN, PEER), PACKET_HOST, "eth0"))
        holder.append(sock)
        return sock

    net = make_net(tmp_path)
    rc = wpm.main(argv, net_dir=str(net), socket_factory=factory, clock=clock,
                  out=io.StringIO(), err=sys.stderr)
    assert rc == 0
    sock = holder[0]
    assert sock.timeouts and max(sock.timeouts) <= seconds
    assert clock.t - start <= seconds + 0.25 + 1e-9


def test_open_socket_ignores_outgoing_and_binds_eth0_only(wpm, monkeypatch):
    calls = []

    class RecordingSocket:
        def __init__(self, family, kind, proto):
            calls.append(("socket", family, kind, proto))

        def setsockopt(self, level, option, value):
            calls.append(("setsockopt", level, option, value))

        def bind(self, address):
            calls.append(("bind", address))

        def close(self):
            calls.append(("close",))

    monkeypatch.setattr(wpm.socket, "socket", RecordingSocket)
    wpm.open_socket("eth0")
    assert calls[0] == ("socket", socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0003))
    # SOL_PACKET=263, PACKET_IGNORE_OUTGOING=23 (linux/if_packet.h). promisc·멤버십 옵션은 건드리지 않는다.
    assert [c for c in calls if c[0] == "setsockopt"] == [("setsockopt", 263, 23, 1)]
    assert ("bind", ("eth0", 0x0003)) in calls
    assert ("close",) not in calls


def test_open_socket_tolerates_kernel_without_ignore_outgoing(wpm, monkeypatch):
    calls = []

    class OldKernelSocket:
        def __init__(self, *args):
            pass

        def setsockopt(self, level, option, value):
            raise OSError(errno.ENOPROTOOPT, "Protocol not available")

        def bind(self, address):
            calls.append(address)

        def close(self):
            calls.append("close")

    monkeypatch.setattr(wpm.socket, "socket", OldKernelSocket)
    wpm.open_socket("eth0")
    assert calls == [("eth0", 0x0003)]


def test_helper_has_no_side_effect_paths():
    """파일 쓰기·외부 명령·링크 조작 경로가 없어야 한다(eth0·라우트·neigh·/tmp 를 바꾸지 않는다)."""
    tree = ast.parse(SCRIPT.read_text(encoding="utf-8"))
    imported = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            imported.update(alias.name.split(".")[0] for alias in node.names)
        elif isinstance(node, ast.ImportFrom):
            imported.add((node.module or "").split(".")[0])
    assert not imported & {"subprocess", "shutil", "pty", "multiprocessing", "fcntl", "ctypes"}
    os_mutators = {"system", "popen", "execv", "execvp", "spawnv", "remove", "unlink", "rename",
                   "replace", "makedirs", "mkdir", "chmod", "chown", "symlink", "truncate"}
    path_mutators = {"write_text", "write_bytes", "unlink", "mkdir", "touch", "rename", "chmod"}
    for node in ast.walk(tree):
        if isinstance(node, ast.Call):
            func = node.func
            if isinstance(func, ast.Attribute):
                name = func.attr
                owner = func.value.id if isinstance(func.value, ast.Name) else ""
                # str.replace 같은 문자열 메서드와 구분하려고 os·shutil 호출만 본다.
                if owner in {"os", "shutil"}:
                    assert name not in os_mutators, f"{owner}.{name}"
                if owner == "os" and name == "open":
                    # 쓰기 열기는 /dev/null(출력 버리기)만 허용한다.
                    first = node.args[0] if node.args else None
                    assert (isinstance(first, ast.Attribute) and first.attr == "devnull"), "os.open"
                assert name not in path_mutators, name
            else:
                name = getattr(func, "id", "")
                assert name not in {"system", "popen"}, name
            if name == "open":
                modes = [a.value for a in node.args[1:2] if isinstance(a, ast.Constant)]
                modes += [k.value.value for k in node.keywords
                          if k.arg == "mode" and isinstance(k.value, ast.Constant)]
                assert all(set(m) <= set("rbt") for m in modes), modes
    source = SCRIPT.read_text(encoding="utf-8")
    assert "/tmp/" not in source


def test_cli_usage_error_exits_2(tmp_path):
    proc = subprocess.run([sys.executable, str(SCRIPT), "0"], capture_output=True, text=True, timeout=30)
    assert proc.returncode == 2
    assert proc.stdout == ""
    assert "Usage" in proc.stderr


def test_cli_link_down_exits_3(tmp_path):
    net = make_net(tmp_path, carrier="0")
    env = {"PATH": "/usr/bin:/bin", "WIRED_PEER_MAC_NET_DIR": str(net)}
    proc = subprocess.run([sys.executable, str(SCRIPT)], capture_output=True, text=True, timeout=30, env=env)
    assert proc.returncode == 3
    assert proc.stdout == ""
