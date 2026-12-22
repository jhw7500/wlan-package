"""wired_peer_find.py (#611): eth0 에 직결된 유선 장치 MAC 을 ip(ARP)·link(eth0 재연결) 방식으로 찾는 헬퍼.

외부 명령(ip·arping)·링크 조작·소켓·시계·sleep·sysfs 를 가짜로 바꿔 본다.
- ip: 대상 IP 선택(인자 → wbridge.eth_client_ip, 둘 다 없으면 2), neigh 표 우선(PERMANENT·NOARP 제외),
  같은 대역 eth0 주소가 있으면 그 주소를 발신 IP 로, 없으면 DAD 프로브(-D). MAC 은 arping 종료 코드가
  아니라 출력 줄에서 읽는다(DAD 모드는 응답을 받으면 1 로 끝난다 — 보드 실측 2026-12-21).
- link: 경로·neigh 기록 → 소켓 열기 → eth0 down → up → 캐리어부터 관찰 → 경로·neigh 복원 순서,
  링크가 내려갈 때 받는 ENETDOWN 을 견디기, 신호를 받아도 링크를 올리고 복원하기.
"""

import errno
import importlib.util
import json
import os
import signal
import socket
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
SCRIPT = SCRIPTS / "wired_peer_find.py"

OWN = "02:00:00:00:00:01"
PEER = "00:11:22:33:44:55"
OTHER = "00:aa:bb:cc:dd:ee"
PACKET_HOST, PACKET_OUTGOING = 0, 4


@pytest.fixture(scope="module")
def wpf():
    spec = importlib.util.spec_from_file_location("wired_peer_find", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def mac(text):
    return bytes.fromhex(text.replace(":", ""))


def frame(dst, src):
    return mac(dst) + mac(src) + b"\x08\x06" + b"\x00" * 28


def make_net(tmp_path, carrier="1"):
    dev = tmp_path / "net" / "eth0"
    dev.mkdir(parents=True)
    (dev / "address").write_text(OWN + "\n")
    if carrier is not None:
        (dev / "carrier").write_text(carrier + "\n")
    return tmp_path / "net"


class Sink:
    def __init__(self):
        self.parts = []

    def write(self, text):
        self.parts.append(text)

    def flush(self):
        pass

    @property
    def text(self):
        return "".join(self.parts)


class FakeClock:
    def __init__(self):
        self.t = 100.0

    def __call__(self):
        return self.t


class FakeRun:
    """argv 앞부분이 맞는 첫 응답을 돌려준다. 맞는 것이 없으면 (0, "", "").
    응답이 리스트면 같은 명령의 호출 순서대로 하나씩 쓴다."""

    def __init__(self, responses=(), events=None):
        self.responses = list(responses)
        self.used = [0] * len(self.responses)
        self.calls = []
        self.events = events if events is not None else []

    def __call__(self, argv):
        self.calls.append(list(argv))
        self.events.append(("run", tuple(argv)))
        for index, (prefix, result) in enumerate(self.responses):
            if list(argv[:len(prefix)]) == list(prefix):
                if isinstance(result, list):  # 같은 명령의 n 번째 호출에 n 번째 응답(마지막은 반복)
                    result = result[min(self.used[index], len(result) - 1)]
                    self.used[index] += 1
                if isinstance(result, BaseException):
                    raise result
                return result
        return (0, "", "")

    def calls_starting(self, *prefix):
        return [c for c in self.calls if c[:len(prefix)] == list(prefix)]


# ---------------------------------------------------------------- ip 방식

NEIGH = ("ip", "-4", "neigh", "show", "to")
ADDR = ("ip", "-4", "-o", "addr", "show", "dev", "eth0")
ARPING = ("arping",)
ADDR_OFF_SUBNET = (0, "2: eth0    inet 192.168.8.5/24 brd 192.168.8.255 scope global eth0\\       valid_lft forever\n", "")
ADDR_SAME_SUBNET = (0, "2: eth0    inet 192.168.8.5/24 brd 192.168.8.255 scope global eth0\\\n"
                       "2: eth0    inet 192.168.0.1/24 brd 192.168.0.255 scope global eth0\\\n", "")
DAD_REPLY = (1, "ARPING 192.168.0.10 from 0.0.0.0 eth0\n"
                "Unicast reply from 192.168.0.10 [00:04:9F:0A:DA:12]  1.781ms\n"
                "Sent 1 probes (1 broadcast(s))\nReceived 1 response(s)\n", "")
NO_REPLY = (1, "ARPING 192.168.0.10 from 192.168.8.5 eth0\nSent 3 probes (3 broadcast(s))\nReceived 0 response(s)\n", "")


def run_ip(wpf, tmp_path, argv=("ip", "192.168.0.10"), responses=(), carrier="1", conf=None):
    net = make_net(tmp_path, carrier=carrier)
    conf_path = tmp_path / "conf.json"
    if conf is not None:
        conf_path.write_text(json.dumps(conf))
    run = FakeRun(responses)
    out, err = Sink(), Sink()
    rc = wpf.main(list(argv), net_dir=str(net), conf_path=str(conf_path), run=run,
                  socket_factory=None, link_setter=None, out=out, err=err)
    return rc, out.text, err.text, run


def test_ip_neigh_entry_is_used_without_sending(wpf, tmp_path):
    rc, out, err, run = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, "192.168.0.10 lladdr 00:04:9f:0a:da:12 REACHABLE\n", ""))])
    assert (rc, out) == (0, "00:04:9f:0a:da:12\n"), err
    assert run.calls_starting("arping") == []
    assert run.calls_starting(*NEIGH) == [list(NEIGH) + ["192.168.0.10", "dev", "eth0"]]


@pytest.mark.parametrize("state", ["PERMANENT", "NOARP", "FAILED", "INCOMPLETE"])
def test_ip_neigh_entry_not_learned_from_the_device_is_ignored(wpf, tmp_path, state):
    rc, out, err, run = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, f"192.168.0.10 lladdr 00:66:77:88:99:aa {state}\n", "")),
        (ADDR, ADDR_OFF_SUBNET), (ARPING, DAD_REPLY)])
    assert (rc, out) == (0, "00:04:9f:0a:da:12\n"), err
    assert len(run.calls_starting("arping")) == 1


def test_ip_off_subnet_target_uses_dad_probe_and_reads_mac_from_output(wpf, tmp_path):
    # DAD 모드는 응답을 받으면 1 로 끝난다(보드 실측). 종료 코드가 아니라 출력 줄로 판정한다.
    rc, out, err, run = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, "", "")), (ADDR, ADDR_OFF_SUBNET), (ARPING, DAD_REPLY)])
    assert (rc, out) == (0, "00:04:9f:0a:da:12\n"), err
    (call,) = run.calls_starting("arping")
    assert "-D" in call and "-s" not in call
    assert call[:3] == ["arping", "-I", "eth0"] and call[-1] == "192.168.0.10"


def test_ip_same_subnet_target_sends_from_that_eth0_address(wpf, tmp_path):
    rc, out, err, run = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, "", "")), (ADDR, ADDR_SAME_SUBNET),
        (ARPING, (0, "Unicast reply from 192.168.0.10 [00:04:9f:0a:da:12]  0.9ms\n", ""))])
    assert (rc, out) == (0, "00:04:9f:0a:da:12\n"), err
    (call,) = run.calls_starting("arping")
    assert "-D" not in call
    assert call[call.index("-s") + 1] == "192.168.0.1"


def test_ip_no_reply_exits_1(wpf, tmp_path):
    rc, out, err, _ = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, "", "")), (ADDR, ADDR_OFF_SUBNET), (ARPING, NO_REPLY)])
    assert (rc, out) == (1, "")
    assert "192.168.0.10" in err


def test_ip_reply_from_another_address_is_not_the_target(wpf, tmp_path):
    reply = (0, "Unicast reply from 192.168.0.99 [00:04:9f:0a:da:12]  0.9ms\n", "")
    rc, out, _, _ = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, "", "")), (ADDR, ADDR_OFF_SUBNET), (ARPING, reply)])
    assert (rc, out) == (1, "")


def test_ip_arping_error_exit_is_an_error_not_none(wpf, tmp_path):
    rc, out, err, _ = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, "", "")), (ADDR, ADDR_OFF_SUBNET), (ARPING, (2, "", "arping: socket: Operation not permitted\n"))])
    assert (rc, out) == (4, "")
    assert "arping" in err


def test_ip_missing_arping_exits_4(wpf, tmp_path):
    rc, out, err, _ = run_ip(wpf, tmp_path, responses=[
        (NEIGH, (0, "", "")), (ADDR, ADDR_OFF_SUBNET), (ARPING, wpf.CommandError("arping not installed"))])
    assert (rc, out) == (4, "")
    assert "arping not installed" in err


def test_ip_target_comes_from_eth_client_ip_when_no_argument(wpf, tmp_path):
    rc, out, err, run = run_ip(wpf, tmp_path, argv=("ip",), conf={"wbridge": {"eth_client_ip": "192.168.0.10"}},
                               responses=[(NEIGH, (0, "192.168.0.10 lladdr 00:04:9f:0a:da:12 STALE\n", ""))])
    assert (rc, out) == (0, "00:04:9f:0a:da:12\n"), err
    assert run.calls_starting(*NEIGH)[0][5] == "192.168.0.10"


@pytest.mark.parametrize("conf", [None, {}, {"wbridge": {"eth_client_ip": ""}}, {"wbridge": {"eth_client_ip": "garbage"}}])
def test_ip_without_any_target_exits_2_and_points_to_link_mode(wpf, tmp_path, conf):
    rc, out, err, run = run_ip(wpf, tmp_path, argv=("ip",), conf=conf)
    assert (rc, out) == (2, "")
    assert "link" in err
    assert run.calls == []


@pytest.mark.parametrize("argv", [("ip", "192.168.0"), ("ip", "0.0.0.0"), ("ip", "224.0.0.1"),
                                  ("ip", "255.255.255.255"), ("ip", "127.0.0.1"), ("ip", "1.2.3.4", "x")])
def test_ip_invalid_target_is_a_usage_error(wpf, tmp_path, argv):
    rc, out, err, run = run_ip(wpf, tmp_path, argv=argv)
    assert (rc, out) == (2, "")
    assert run.calls == []


def test_ip_link_down_exits_3_without_sending(wpf, tmp_path):
    rc, out, _, run = run_ip(wpf, tmp_path, carrier="0")
    assert (rc, out) == (3, "")
    assert run.calls == []


# -------------------------------------------------------------- link 방식

ROUTES = ("ip", "-4", "route", "show", "table", "all", "dev", "eth0")
NEIGHS = ("ip", "-4", "neigh", "show", "dev", "eth0", "nud", "permanent")
ROUTE_DUMP = (
    "default via 192.168.8.1 proto static metric 100\n"
    "192.168.8.0/24 proto kernel scope link src 192.168.8.5\n"
    "192.168.0.10 scope link src 192.168.1.50 linkdown\n"
    "192.168.1.0/24 table 100 scope link\n"
    "local 192.168.8.5 table local proto kernel scope host src 192.168.8.5\n"
    "broadcast 192.168.8.255 table local proto kernel scope link src 192.168.8.5\n"
)
NEIGH_DUMP = "192.168.0.10 lladdr 00:04:9f:0a:da:12 PERMANENT\n"
# 기록 때는 PERMANENT 항목이 보이고, 복원 직전 다시 읽을 때는 링크를 내려 지워진 뒤다.
NEIGHS_FLUSHED = [(0, NEIGH_DUMP, ""), (0, "", "")]


class FakeLink:
    """eth0 down/up 을 흉내 낸다. up 뒤 carrier_delay 초가 지나야 carrier 가 1 이 된다."""

    def __init__(self, net, clock, events, carrier_delay=1.5, fail_down=None, fail_up=None):
        self.carrier = net / "eth0" / "carrier"
        self.clock = clock
        self.events = events
        self.carrier_delay = carrier_delay
        self.carrier_at = None
        self.fail_down = fail_down
        self.fail_up = fail_up
        self.calls = []
        self.term_blocked = []

    def __call__(self, iface, up):
        self.calls.append((iface, up))
        self.term_blocked.append(signal.SIGTERM in signal.pthread_sigmask(signal.SIG_BLOCK, []))
        self.events.append(("link", up))
        if not up and self.fail_down:
            raise self.fail_down
        if up and self.fail_up:
            raise self.fail_up
        if up:
            self.carrier_at = None if self.carrier_delay is None else self.clock.t + self.carrier_delay
        else:
            self.carrier.write_text("0\n")

    def sleep(self, seconds):
        self.events.append(("sleep", seconds))
        self.clock.t += seconds
        if self.carrier_at is not None and self.clock.t >= self.carrier_at:
            self.carrier.write_text("1\n")


class FakeSocket:
    def __init__(self, frames, clock, events, enetdown_first=False, on_recv=None):
        self.frames = list(frames)
        self.clock = clock
        self.events = events
        self.enetdown_first = enetdown_first
        self.on_recv = on_recv
        self.timeouts = []
        self.closed = False

    def settimeout(self, value):
        self.timeouts.append(value)

    def recvfrom(self, bufsize):
        if self.on_recv:
            self.on_recv()
        self.clock.t += 0.01
        if self.enetdown_first:
            self.enetdown_first = False
            raise OSError(errno.ENETDOWN, "Network is down")
        if self.frames:
            data, pkttype = self.frames.pop(0)
            return data[:bufsize], ("eth0", 0x0806, pkttype, 1, b"\x00" * 6)
        self.clock.t += self.timeouts[-1]
        raise socket.timeout("timed out")

    def close(self):
        self.closed = True
        self.events.append(("close",))


def run_link(wpf, tmp_path, argv=("link",), frames=(), responses=None, carrier="1",
             carrier_delay=1.5, fail_down=None, fail_up=None, enetdown_first=False, on_recv=None):
    net = make_net(tmp_path, carrier=carrier)
    clock = FakeClock()
    events = []
    if responses is None:
        responses = [(ROUTES, (0, ROUTE_DUMP, "")), (NEIGHS, NEIGHS_FLUSHED)]
    run = FakeRun(responses, events)
    link = FakeLink(net, clock, events, carrier_delay, fail_down, fail_up)
    sockets = []

    def factory(iface):
        events.append(("socket", iface))
        sock = FakeSocket(frames, clock, events, enetdown_first, on_recv)
        sockets.append(sock)
        return sock

    out, err = Sink(), Sink()
    rc = wpf.main(list(argv), net_dir=str(net), conf_path=str(tmp_path / "none.json"), run=run,
                  socket_factory=factory, link_setter=link, clock=clock, sleep=link.sleep, out=out, err=err)
    return rc, out.text, err.text, run, link, sockets, events


def kinds(events):
    out = []
    for event in events:
        if event[0] == "run":
            argv = event[1]
            if argv[:len(ROUTES)] == ROUTES:
                out.append("snapshot-routes")
            elif argv[:len(NEIGHS)] == NEIGHS:
                out.append("restore-neigh-check" if "snapshot-neigh" in out else "snapshot-neigh")
            elif argv[:4] == ("ip", "-4", "route", "add"):
                out.append("restore-route")
            elif argv[:3] == ("ip", "neigh", "replace"):
                out.append("restore-neigh")
            else:
                out.append("run:" + " ".join(argv))
        elif event[0] == "link":
            out.append("up" if event[1] else "down")
        elif event[0] in ("socket", "close"):
            out.append(event[0])
    return out


def test_link_order_snapshot_socket_bounce_collect_restore(wpf, tmp_path):
    frames = [(frame("ff:ff:ff:ff:ff:ff", PEER), PACKET_HOST), (frame(OWN, PEER), PACKET_HOST),
              (frame(OWN, OTHER), PACKET_HOST), (frame(PEER, "00:66:77:88:99:aa"), PACKET_OUTGOING)]
    rc, out, err, run, link, sockets, events = run_link(wpf, tmp_path, frames=frames)
    assert rc == 0, err
    assert out.splitlines() == [PEER, OTHER]
    seq = [k for k in kinds(events) if not k.startswith("restore")]
    assert seq == ["snapshot-routes", "snapshot-neigh", "socket", "down", "up", "close"]
    assert kinds(events)[-1].startswith("restore")
    assert link.calls == [("eth0", False), ("eth0", True)]
    assert sockets[0].closed


def test_link_waits_one_second_down_and_observes_from_carrier(wpf, tmp_path):
    rc, _, _, _, _, sockets, events = run_link(wpf, tmp_path, argv=("link", "5"), carrier_delay=1.5)
    assert rc == 1
    down = events.index(("link", False))
    assert events[down + 1] == ("sleep", 1.0)
    # 관찰 창은 캐리어가 올라온 때부터 잰다: 첫 settimeout 이 요청한 초 전체다.
    assert sockets[0].timeouts[0] == pytest.approx(5.0)


def test_link_default_window_is_10_seconds(wpf, tmp_path):
    _, _, _, _, _, sockets, _ = run_link(wpf, tmp_path)
    assert sockets[0].timeouts[0] == pytest.approx(10.0)


def test_link_tolerates_enetdown_from_the_bounce(wpf, tmp_path):
    rc, out, err, *_ = run_link(wpf, tmp_path, frames=[(frame(OWN, PEER), PACKET_HOST)], enetdown_first=True)
    assert (rc, out) == (0, PEER + "\n"), err


def test_link_restores_routes_and_permanent_neigh(wpf, tmp_path):
    rc, _, err, run, *_ = run_link(wpf, tmp_path)
    assert rc == 1, err
    assert run.calls_starting("ip", "-4", "route", "add") == [
        ["ip", "-4", "route", "add", "default", "via", "192.168.8.1", "proto", "static", "metric", "100", "dev", "eth0"],
        ["ip", "-4", "route", "add", "192.168.0.10", "scope", "link", "src", "192.168.1.50", "dev", "eth0"],
        ["ip", "-4", "route", "add", "192.168.1.0/24", "table", "100", "scope", "link", "dev", "eth0"],
    ]
    assert run.calls_starting("ip", "neigh", "replace") == [
        ["ip", "neigh", "replace", "192.168.0.10", "lladdr", "00:04:9f:0a:da:12", "dev", "eth0", "nud", "permanent"]]
    assert run.calls_starting("ip", "neigh", "add") == []
    assert len(run.calls_starting(*NEIGHS)) == 2  # 기록 한 번, 복원 직전 다시 읽기 한 번


def test_link_skips_multipath_routes_with_a_warning(wpf, tmp_path):
    dump = "default proto static metric 50\n\tnexthop via 192.168.8.1 weight 1\n192.168.1.0/24 table 100 scope link\n"
    rc, _, err, run, *_ = run_link(wpf, tmp_path, responses=[(ROUTES, (0, dump, "")), (NEIGHS, (0, "", ""))])
    assert rc == 1
    assert run.calls_starting("ip", "-4", "route", "add") == [
        ["ip", "-4", "route", "add", "192.168.1.0/24", "table", "100", "scope", "link", "dev", "eth0"]]
    assert "multipath" in err


def test_link_restore_failure_exits_4_and_reports_found_mac_on_stderr(wpf, tmp_path):
    responses = [(ROUTES, (0, ROUTE_DUMP, "")), (NEIGHS, NEIGHS_FLUSHED),
                 (("ip", "-4", "route", "add"), (2, "", "Error: Nexthop has invalid gateway.\n"))]
    rc, out, err, *_ = run_link(wpf, tmp_path, frames=[(frame(OWN, PEER), PACKET_HOST)], responses=responses)
    assert (rc, out) == (4, "")
    assert PEER in err and "restore" in err


def test_link_snapshot_failure_does_not_touch_the_link(wpf, tmp_path):
    rc, out, err, _, link, sockets, _ = run_link(
        wpf, tmp_path, responses=[(ROUTES, (1, "", "Cannot open netlink socket\n"))])
    assert (rc, out) == (4, "")
    assert link.calls == [] and sockets == []


def test_link_down_at_start_exits_3_without_touching_the_link(wpf, tmp_path):
    rc, out, _, run, link, sockets, _ = run_link(wpf, tmp_path, carrier="0")
    assert (rc, out) == (3, "")
    assert link.calls == [] and sockets == [] and run.calls == []


def test_link_carrier_that_never_returns_exits_3_after_restoring(wpf, tmp_path):
    rc, out, err, run, link, sockets, _ = run_link(wpf, tmp_path, carrier_delay=None)
    assert (rc, out) == (3, "")
    assert link.calls == [("eth0", False), ("eth0", True)]
    assert sockets[0].timeouts == []  # 관찰하지 않았다
    assert run.calls_starting("ip", "-4", "route", "add")
    assert "carrier" in err


def test_link_failed_down_leaves_link_alone(wpf, tmp_path):
    rc, out, err, _, link, *_ = run_link(wpf, tmp_path, fail_down=PermissionError(errno.EPERM, "Operation not permitted"))
    assert (rc, out) == (4, "")
    assert link.calls == [("eth0", False)]


def test_link_failed_up_falls_back_to_ip_link_set_up(wpf, tmp_path):
    rc, _, err, run, link, *_ = run_link(wpf, tmp_path, fail_up=OSError(errno.EIO, "I/O error"))
    assert run.calls_starting("ip", "link", "set") == [["ip", "link", "set", "eth0", "up"]]
    assert link.calls == [("eth0", False), ("eth0", True)]


def test_link_blocks_termination_signals_while_the_link_is_down(wpf, tmp_path):
    _, _, _, _, link, *_ = run_link(wpf, tmp_path)
    assert link.term_blocked == [True, True]
    assert signal.SIGTERM not in signal.pthread_sigmask(signal.SIG_BLOCK, [])


def test_link_sigterm_while_observing_still_restores(wpf, tmp_path):
    before = signal.getsignal(signal.SIGTERM)
    sent = []

    def term_once():
        if not sent:
            sent.append(1)
            os.kill(os.getpid(), signal.SIGTERM)

    rc, out, err, run, link, sockets, _ = run_link(wpf, tmp_path, frames=[(frame(OWN, PEER), PACKET_HOST)],
                                                   on_recv=term_once)
    assert (rc, out) == (4, "")
    assert "interrupt" in err.lower()
    assert link.calls == [("eth0", False), ("eth0", True)]
    assert run.calls_starting("ip", "-4", "route", "add")
    assert sockets[0].closed
    assert signal.getsignal(signal.SIGTERM) == before


class SignalOnFirstRouteAdd(FakeRun):
    """첫 `ip -4 route add` 호출 때 행동(on_restore)을 한 번 일으킨다."""

    def __init__(self, responses, events, on_restore):
        super().__init__(responses, events)
        self.on_restore = on_restore
        self.fired = False

    def __call__(self, argv):
        if not self.fired and list(argv[:4]) == ["ip", "-4", "route", "add"]:
            self.fired = True
            self.calls.append(list(argv))
            self.on_restore()
        return super().__call__(argv)


def run_link_with_run(wpf, tmp_path, run_factory):
    net = make_net(tmp_path)
    clock = FakeClock()
    events = []
    run = run_factory(events)
    link = FakeLink(net, clock, events)

    def factory(iface):
        return FakeSocket((), clock, events)

    out, err = Sink(), Sink()
    rc = wpf.main(["link"], net_dir=str(net), conf_path=str(tmp_path / "none.json"), run=run,
                  socket_factory=factory, link_setter=link, clock=clock, sleep=link.sleep, out=out, err=err)
    return rc, out.text, err.text, run, link


RESTORE_ALL = 4  # ROUTE_DUMP 의 경로 3개 + NEIGH_DUMP 의 neigh 1개


def restore_calls(run):
    return run.calls_starting("ip", "-4", "route", "add") + run.calls_starting("ip", "neigh", "replace")


def test_link_signal_during_restore_does_not_cut_it_short(wpf, tmp_path):
    # 복원 중에 온 TERM 은 막아 두었다가 복원을 마친 뒤에 원래 처리기로 전달한다.
    received = []
    before = signal.signal(signal.SIGTERM, lambda signum, frame: received.append(signum))
    try:
        rc, out, err, run, link = run_link_with_run(wpf, tmp_path, lambda events: SignalOnFirstRouteAdd(
            [(ROUTES, (0, ROUTE_DUMP, "")), (NEIGHS, NEIGHS_FLUSHED)], events,
            lambda: os.kill(os.getpid(), signal.SIGTERM)))
        assert len(restore_calls(run)) == RESTORE_ALL + 1, restore_calls(run)  # 첫 호출은 두 번 기록된다
        assert received == [signal.SIGTERM]
        assert link.calls == [("eth0", False), ("eth0", True)]
        assert rc == 1, err
    finally:
        signal.signal(signal.SIGTERM, before)


def test_link_signal_just_before_signals_are_blocked_still_restores(wpf, tmp_path, monkeypatch):
    # 관찰이 끝나고 복원 전에 신호를 막는 호출이 효력을 내기 직전에 TERM 이 오는 틈을 재현한다.
    real = signal.pthread_sigmask
    blocks = []

    def sigmask(how, mask):
        if how == signal.SIG_BLOCK and signal.SIGTERM in set(mask):
            blocks.append(how)
            if len(blocks) == 2:  # 1번째는 bounce, 2번째가 복원 전 차단
                os.kill(os.getpid(), signal.SIGTERM)
        return real(how, mask)

    monkeypatch.setattr(wpf.signal, "pthread_sigmask", sigmask)
    before = signal.getsignal(signal.SIGTERM)
    rc, out, err, run, link = run_link_with_run(wpf, tmp_path, lambda events: FakeRun(
        [(ROUTES, (0, ROUTE_DUMP, "")), (NEIGHS, NEIGHS_FLUSHED)], events))
    assert len(blocks) >= 2
    assert len(restore_calls(run)) == RESTORE_ALL, restore_calls(run)
    assert link.calls == [("eth0", False), ("eth0", True)]
    assert (rc, out) == (4, "")
    assert "interrupt" in err.lower()
    assert signal.getsignal(signal.SIGTERM) == before
    assert signal.SIGTERM not in real(signal.SIG_BLOCK, [])


def test_interrupter_raises_only_for_the_first_signal(wpf):
    # 두 번째 신호가 복원을 끊지 못하게, 예외로 바꾸는 것은 첫 신호뿐이다.
    interrupter = wpf.Interrupter()
    with pytest.raises(wpf.Interrupted):
        interrupter(signal.SIGTERM, None)
    interrupter(signal.SIGHUP, None)
    assert interrupter.signame == "SIGTERM"


def test_ip_empty_argument_means_no_argument(wpf, tmp_path):
    rc, out, err, run = run_ip(wpf, tmp_path, argv=("ip", ""), conf={"wbridge": {"eth_client_ip": "192.168.0.10"}},
                               responses=[(NEIGH, (0, "192.168.0.10 lladdr 00:04:9f:0a:da:12 REACHABLE\n", ""))])
    assert (rc, out) == (0, "00:04:9f:0a:da:12\n"), err
    rc, out, err, run = run_ip(wpf, tmp_path / "b", argv=("ip", ""))
    assert (rc, out) == (2, "")
    assert "no target IP" in err


@pytest.mark.parametrize("argv", [("link", "0"), ("link", "11"), ("link", "x"), ("link", "3", "4"), ("nope",), ()])
def test_usage_errors_exit_2(wpf, tmp_path, argv):
    rc, out, err, run, link, *_ = run_link(wpf, tmp_path, argv=argv)
    assert (rc, out) == (2, "")
    assert "Usage" in err
    assert link.calls == [] and run.calls == []


# ------------------------------------------------------------------ CLI

def test_cli_link_with_link_down_exits_3_without_side_effects(tmp_path):
    net = make_net(tmp_path, carrier="0")
    env = {"PATH": "/usr/bin:/bin", "WIRED_PEER_MAC_NET_DIR": str(net)}
    proc = subprocess.run([sys.executable, str(SCRIPT), "link"], capture_output=True, text=True, timeout=30, env=env)
    assert proc.returncode == 3, proc.stderr
    assert proc.stdout == ""


def test_cli_ip_without_target_exits_2(tmp_path):
    net = make_net(tmp_path)
    env = {"PATH": "/usr/bin:/bin", "WIRED_PEER_MAC_NET_DIR": str(net),
           "WIFI_INIT_CONF_JSON": str(tmp_path / "missing.json")}
    proc = subprocess.run([sys.executable, str(SCRIPT), "ip"], capture_output=True, text=True, timeout=30, env=env)
    assert proc.returncode == 2, proc.stderr
    assert "link" in proc.stderr


def test_cli_does_not_write_bytecode_next_to_the_scripts(tmp_path):
    # 보드의 /usr/local/scripts 에 __pycache__ 를 남기지 않는다(형제 모듈 wired_peer_mac 을 import 한다).
    copy = tmp_path / "scripts"
    copy.mkdir()
    for name in ("wired_peer_find.py", "wired_peer_mac.py"):
        (copy / name).write_bytes((SCRIPTS / name).read_bytes())
    env = {"PATH": "/usr/bin:/bin"}
    proc = subprocess.run([sys.executable, str(copy / "wired_peer_find.py"), "nope"],
                          capture_output=True, text=True, timeout=30, env=env)
    assert proc.returncode == 2, proc.stderr
    assert not (copy / "__pycache__").exists()


def test_link_restore_treats_an_existing_entry_as_present(wpf, tmp_path):
    # 경로는 빠진 것만 add 한다. 같은 키의 경로가 이미 있다는 응답(EEXIST)은 있는 것으로 보고 실패로 치지 않는다.
    # 복원 직전에 이미 PERMANENT 인 neigh IP 는 건드리지 않는다.
    exists = (2, "", "RTNETLINK answers: File exists\n")
    responses = [(ROUTES, (0, ROUTE_DUMP, "")), (NEIGHS, (0, NEIGH_DUMP, "")), (("ip", "-4", "route", "add"), exists)]
    rc, out, err, run, *_ = run_link(wpf, tmp_path, frames=[(frame(OWN, PEER), PACKET_HOST)], responses=responses)
    assert (rc, out) == (0, PEER + "\n"), err
    assert "restore" not in err
    assert len(run.calls_starting("ip", "-4", "route", "add")) == 3
    assert run.calls_starting("ip", "-4", "route", "replace") == []
    assert run.calls_starting("ip", "neigh", "replace") == [] and run.calls_starting("ip", "neigh", "add") == []


def test_link_neigh_reread_failure_pins_every_recorded_neigh_and_exits_4(wpf, tmp_path):
    # 복원 직전 PERMANENT neigh 를 다시 읽지 못하면 기록한 값을 모두 다시 고정하고, 확인하지 못했으므로 4 로 끝낸다.
    responses = [(ROUTES, (0, ROUTE_DUMP, "")),
                 (NEIGHS, [(0, NEIGH_DUMP, ""), (1, "", "Cannot open netlink socket\n")])]
    rc, out, err, run, *_ = run_link(wpf, tmp_path, frames=[(frame(OWN, PEER), PACKET_HOST)], responses=responses)
    assert (rc, out) == (4, "")
    assert PEER in err and "neigh show" in err
    assert run.calls_starting("ip", "neigh", "replace") == [
        ["ip", "neigh", "replace", "192.168.0.10", "lladdr", "00:04:9f:0a:da:12", "dev", "eth0", "nud", "permanent"]]


class FakeKernel:
    """eth0 의 경로·neigh 표를 흉내 내는 run. add 는 같은 키(경로: 대상·table·metric, neigh: 상태와 무관하게 IP)가
    있으면 `RTNETLINK answers: File exists`(2)로 거부하고, replace 는 덮어쓴다. `nud permanent` 조회는 PERMANENT 만
    보인다(iproute2 5.15·커널 실측, 2026-12-21). neighs 는 IP -> (lladdr, 상태)."""

    def __init__(self, routes, neighs, events):
        self.routes = dict(routes)
        self.neighs = dict(neighs)
        self.events = events
        self.calls = []

    @staticmethod
    def route_key(tokens):
        def value(name, default):
            return tokens[tokens.index(name) + 1] if name in tokens else default
        return tokens[0], value("table", "main"), value("metric", "0")

    def __call__(self, argv):
        argv = list(argv)
        self.calls.append(argv)
        self.events.append(("run", tuple(argv)))
        exists = (2, "", "RTNETLINK answers: File exists\n")
        if argv[:len(ROUTES)] == list(ROUTES):
            return 0, "".join(line + "\n" for line in self.routes.values()), ""
        if argv[:len(NEIGHS)] == list(NEIGHS):
            return 0, "".join(f"{ip} lladdr {lladdr} PERMANENT\n"
                              for ip, (lladdr, state) in self.neighs.items() if state == "PERMANENT"), ""
        if argv[:3] == ["ip", "-4", "route"] and argv[3] in ("add", "replace"):
            tokens = argv[4:-2] if argv[-2:] == ["dev", "eth0"] else argv[4:]
            key = self.route_key(tokens)
            if argv[3] == "add" and key in self.routes:
                return exists
            self.routes[key] = " ".join(tokens)
            return 0, "", ""
        if argv[:2] == ["ip", "neigh"] and argv[2] in ("add", "replace"):
            if argv[2] == "add" and argv[3] in self.neighs:
                return exists
            self.neighs[argv[3]] = (argv[5], argv[argv.index("nud") + 1].upper())
            return 0, "", ""
        return 0, "", ""

    def flush(self):
        self.routes.clear()
        self.neighs.clear()


KERNEL_ROUTES = {
    ("default", "main", "100"): "default via 192.168.1.254 proto static metric 100",
    ("192.168.0.10", "main", "0"): "192.168.0.10 scope link src 192.168.1.50",
    ("192.168.1.0/24", "100", "0"): "192.168.1.0/24 table 100 scope link",
}
KERNEL_NEIGHS = {"192.168.0.10": ("00:04:9f:0a:da:12", "PERMANENT")}


@pytest.mark.parametrize("other_writer", ["none", "pinned", "dynamic"])
def test_link_restore_keeps_entries_another_writer_set_during_the_window(wpf, tmp_path, other_writer):
    # Tribunal A-R1-001: 기록과 복원 사이(최대 약 21초)에 eth0 락을 잡지 않는 경로(wifi eth0 net apply 등)가
    # 같은 키의 경로나 같은 IP 의 PERMANENT neigh 를 새 값으로 쓰면, 복원은 그 값을 옛 값으로 되돌리지 않는다.
    # 같은 IP 에 커널이 만든 동적 neigh 만 있으면(독립 리뷰 HIGH) 기록한 값으로 다시 고정한다.
    # 다른 writer 가 없으면 링크를 내릴 때 지워진 항목을 모두 원래 값으로 되돌린다.
    net = make_net(tmp_path)
    clock = FakeClock()
    events = []
    kernel = FakeKernel(KERNEL_ROUTES, KERNEL_NEIGHS, events)
    link = FakeLink(net, clock, events)

    def link_setter(iface, up):
        link(iface, up)
        if not up:
            kernel.flush()  # 링크를 내리면 커널이 eth0 경로·고정 neigh 를 지운다

    def write_newer():
        if other_writer == "pinned":
            kernel.routes[("default", "main", "100")] = "default via 192.168.1.253 proto static metric 100"
            kernel.neighs["192.168.0.10"] = ("00:04:9f:0a:da:99", "PERMANENT")
        elif other_writer == "dynamic":
            kernel.neighs["192.168.0.10"] = ("00:04:9f:0a:da:12", "REACHABLE")

    def factory(iface):
        return FakeSocket((), clock, events, on_recv=write_newer)

    out, err = Sink(), Sink()
    rc = wpf.main(["link"], net_dir=str(net), conf_path=str(tmp_path / "none.json"), run=kernel,
                  socket_factory=factory, link_setter=link_setter, clock=clock, sleep=link.sleep, out=out, err=err)
    assert (rc, out.text) == (1, ""), err.text
    assert "restore" not in err.text
    expected_routes = dict(KERNEL_ROUTES)
    expected_neighs = dict(KERNEL_NEIGHS)
    if other_writer == "pinned":
        expected_routes[("default", "main", "100")] = "default via 192.168.1.253 proto static metric 100"
        expected_neighs["192.168.0.10"] = ("00:04:9f:0a:da:99", "PERMANENT")
    assert kernel.routes == expected_routes
    assert kernel.neighs == expected_neighs
