#!/usr/bin/env python3
"""wired_peer_find.py {ip [IP] | link [초]} — eth0 에 직결된 유선 장치의 MAC 을 능동적으로 찾는다 (#611).

`wifi 2 mac find 0|ip [IP]`, `wifi 2 mac find 1|link [초]` 가 부른다. 듣기만 하는 방식(옵션 없음)은
wired_peer_mac.py 가 맡는다. 결과는 한 줄에 하나씩 MAC 을 출력하고, 등록은 `wifi 0 mac target` 이 따로 한다.

ip [IP]   대상 IP 는 인자, 없으면 wbridge.eth_client_ip. 둘 다 없으면 2 로 끝내며 link 방식을 안내한다.
          eth0 neigh 표에 장치에게서 배운 항목이 있으면(PERMANENT·NOARP 제외) 패킷을 보내지 않고 그 MAC 을 낸다.
          없으면 arping 을 보낸다. 대상과 같은 대역의 eth0 주소가 있으면 그 주소를 발신 IP 로 쓰고, 없으면
          발신 0.0.0.0 의 DAD 프로브(-D)로 보낸다. 대역 밖 발신자의 ARP 를 무시하는 장치가 있어서다
          (imx93 EVK, 랩 IPC 실측). DAD 모드는 응답을 받으면 1 로 끝나므로 MAC 은 출력의
          `reply from <IP> [<MAC>]` 줄에서 읽는다.
link [초] eth0 를 1초 내렸다 올려 장치가 링크 업 직후 보내는 알림(MLD·IGMP·LLMNR 등)을 받는다. 그 묶음이 캐리어
          직후 0.1초 안에 지나가므로 소켓을 먼저 연 채 링크를 흔들고, 캐리어가 올라온 때부터 정한 시간(기본 10초,
          1..10)을 관찰한다. 링크를 내리면 커널이 eth0 경로(모든 테이블)와 고정 neigh 를 지우므로, 내리기 전에
          `proto kernel` 이 아닌 IPv4 경로와 PERMANENT neigh 를 기록했다가 끝에 빠진 항목만 다시 넣는다.
          그사이 다른 경로가 같은 키(대상·table·metric)의 경로나 같은 IP 의 PERMANENT neigh 를 넣었으면
          그 값을 그대로 둔다. 같은 IP 에 동적 neigh 만 있으면 기록한 값으로 다시 고정한다.
          링크가 내려가 있는 동안에는 종료 신호(TERM·HUP·INT)를 막아 두고, 신호를 받아도 링크를 올리고 복원한다.
          보드와 장치 사이에 스위치가 있으면 장치 쪽 링크는 흔들리지 않는다.

종료 코드: 0=찾음(stdout 한 줄 한 MAC), 1=없음(stdout 비어 있음), 2=사용법·대상 IP 없음,
          3=eth0 링크 down(link 는 재연결 뒤 캐리어가 돌아오지 않을 때도), 4=오류(경로 복원 실패 포함 —
          이때 찾은 MAC 은 stderr 에 적는다). root(CAP_NET_RAW·CAP_NET_ADMIN)가 필요하다.
"""

import errno
import fcntl
import ipaddress
import json
import os
import re
import signal
import socket
import struct
import subprocess
import sys
import time

sys.dont_write_bytecode = True  # /usr/local/scripts 에 __pycache__ 를 남기지 않는다.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import wired_peer_mac as wpm  # noqa: E402

IFACE = wpm.IFACE
LINK_DEFAULT_SECONDS = 10
LINK_DOWN_SECONDS = 1.0
CARRIER_WAIT_SECONDS = 10.0
CARRIER_POLL_SECONDS = 0.05
ARPING_DEADLINE_SECONDS = 2
COMMAND_TIMEOUT_SECONDS = 15
DEFAULT_CONF = "/usr/local/etc/wifi_init_conf.json"

SIOCGIFFLAGS = 0x8913
SIOCSIFFLAGS = 0x8914
IFF_UP = 0x1
IFREQ = struct.Struct("16sH22x")  # struct ifreq(64비트 리눅스 40바이트): ifr_name + ifr_flags

# `ip route show` 출력에만 나오고 `ip route add` 입력으로는 받지 않는 플래그.
ROUTE_OUTPUT_FLAGS = {"linkdown", "dead", "pervasive", "notify", "offload", "trap", "offload_failed",
                      "rt_offload", "rt_trap", "rt_offload_failed", "unresolved"}
NOT_LEARNED_STATES = {"PERMANENT", "NOARP", "FAILED", "INCOMPLETE"}
TERMINATING = (signal.SIGTERM, signal.SIGHUP, signal.SIGINT)
ENTRY_EXISTS = "File exists"  # ip ... add 가 같은 키의 항목이 이미 있을 때 내는 EEXIST 문구(LC_ALL=C)
REPLY_RE = re.compile(r"reply from (\S+) \[([0-9A-Fa-f:]+)\]")
MAC_RE = re.compile(r"[0-9a-f]{2}(?::[0-9a-f]{2}){5}")

USAGE = "Usage: wired_peer_find.py ip [IP] | link [1..10]"
NO_TARGET = ("no target IP: give the device IP or set wbridge.eth_client_ip, "
             "or use link mode (wifi 2 mac find link)")


class UsageError(Exception):
    pass


class CommandError(Exception):
    pass


class Interrupted(Exception):
    pass


def run_command(argv):
    env = dict(os.environ, LC_ALL="C")
    try:
        proc = subprocess.run(argv, capture_output=True, text=True, timeout=COMMAND_TIMEOUT_SECONDS, env=env)
    except FileNotFoundError:
        raise CommandError(f"{argv[0]} not installed") from None
    except subprocess.TimeoutExpired:
        raise CommandError(f"{argv[0]} timed out") from None
    return proc.returncode, proc.stdout, proc.stderr


def checked(run, argv):
    rc, out, err = run(argv)
    if rc != 0:
        raise CommandError(f"{' '.join(argv)} failed (exit {rc}): {err.strip()}")
    return out


def normalize_mac(text):
    value = text.lower()
    if not MAC_RE.fullmatch(value):
        return None
    if int(value[:2], 16) & 0x01 or value == "00:00:00:00:00:00":
        return None
    return value


def usable_ipv4(text):
    try:
        address = ipaddress.IPv4Address(text)
    except ValueError:
        return None
    if address.is_unspecified or address.is_multicast or address.is_loopback or address.is_reserved:
        return None
    return address


def link_state(net_dir):
    """사전 확인. 문제가 있으면 (종료 코드, 메시지), 없으면 None."""
    if not os.path.isdir(os.path.join(net_dir, IFACE)):
        return wpm.EXIT_ERROR, f"Error: {IFACE} interface not found"
    if not wpm.link_is_up(net_dir, IFACE):
        return wpm.EXIT_LINK_DOWN, f"{IFACE} link down (no carrier)"
    return None


def emit(macs, out, err):
    try:
        out.write("".join(f"{value}\n" for value in macs))
        out.flush()
    except OSError as exc:
        wpm.discard_output(out)
        print(f"Error: cannot write output: {exc}", file=err)
        return wpm.EXIT_ERROR
    return wpm.EXIT_FOUND


# ---------------------------------------------------------------- ip 방식

def resolve_target(rest, conf_path):
    if len(rest) > 1:
        raise UsageError
    if rest and rest[0] != "":  # 빈 인자(Web UI 의 빈 입력란)는 생략과 같다.
        address = usable_ipv4(rest[0])
        if address is None:
            raise UsageError
        return address
    try:
        with open(conf_path, encoding="utf-8") as handle:
            value = json.load(handle).get("wbridge", {}).get("eth_client_ip")
    except (OSError, ValueError, AttributeError):
        return None
    return usable_ipv4(value) if isinstance(value, str) else None


def neigh_mac(run, target):
    out = checked(run, ["ip", "-4", "neigh", "show", "to", str(target), "dev", IFACE])
    for line in out.splitlines():
        tokens = line.split()
        if not tokens or tokens[0] != str(target) or "lladdr" not in tokens[:-1]:
            continue
        if NOT_LEARNED_STATES & set(tokens):
            continue
        found = normalize_mac(tokens[tokens.index("lladdr") + 1])
        if found:
            return found
    return None


def source_address(run, target):
    out = checked(run, ["ip", "-4", "-o", "addr", "show", "dev", IFACE])
    for match in re.finditer(r"\binet (\d+\.\d+\.\d+\.\d+/\d+)", out):
        own = ipaddress.IPv4Interface(match.group(1))
        if own.network.prefixlen < 32 and target in own.network and target != own.ip:
            return str(own.ip)
    return None


def arping_mac(run, target, source):
    argv = ["arping", "-I", IFACE]
    argv += ["-s", source] if source else ["-D"]
    argv += ["-c", "1", "-w", str(ARPING_DEADLINE_SECONDS), str(target)]
    rc, out, err = run(argv)
    if rc not in (0, 1):  # iputils arping: 0/1 은 응답 여부(DAD 는 반대), 2 이상은 오류다.
        raise CommandError(f"arping failed (exit {rc}): {err.strip()}")
    for match in REPLY_RE.finditer(out):
        if match.group(1) == str(target):
            found = normalize_mac(match.group(2))
            if found:
                return found
    return None


def find_ip(rest, net_dir, conf_path, run, out, err):
    target = resolve_target(rest, conf_path)
    if target is None:
        print(NO_TARGET, file=err)
        return wpm.EXIT_USAGE
    problem = link_state(net_dir)
    if problem:
        print(problem[1], file=err)
        return problem[0]
    found = neigh_mac(run, target) or arping_mac(run, target, source_address(run, target))
    if not found:
        print(f"no ARP reply from {target} on {IFACE}", file=err)
        return wpm.EXIT_NONE
    return emit([found], out, err)


# -------------------------------------------------------------- link 방식

def parse_link_seconds(rest):
    if not rest:
        return LINK_DEFAULT_SECONDS
    if len(rest) != 1 or not re.fullmatch(r"[1-9][0-9]?", rest[0]) or int(rest[0]) > wpm.MAX_SECONDS:
        raise UsageError
    return int(rest[0])


def set_link_up(iface, up):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        name = iface.encode()
        _, flags = IFREQ.unpack(fcntl.ioctl(sock.fileno(), SIOCGIFFLAGS, IFREQ.pack(name, 0)))
        flags = flags | IFF_UP if up else flags & ~IFF_UP
        fcntl.ioctl(sock.fileno(), SIOCSIFFLAGS, IFREQ.pack(name, flags))


def snapshot(run, err):
    """링크를 내리면 지워질 eth0 IPv4 경로(proto kernel 제외)와 PERMANENT neigh 를 기록한다."""
    routes = []
    for line in checked(run, ["ip", "-4", "route", "show", "table", "all", "dev", IFACE]).splitlines():
        if not line.strip():
            continue
        if line[0].isspace():  # nexthop 줄: 앞 경로는 다중 경로라 한 줄로 되돌릴 수 없다.
            if routes and routes[-1] is not None:
                print(f"Warning: multipath route not restored: {' '.join(routes[-1])}", file=err)
                routes[-1] = None
            continue
        tokens = [t for t in line.split() if t not in ROUTE_OUTPUT_FLAGS]
        if any(a == "proto" and b == "kernel" for a, b in zip(tokens, tokens[1:])):
            routes.append(None)  # 주소가 있으면 커널이 링크 업 때 다시 만든다.
            continue
        routes.append(tokens)
    return [r for r in routes if r], permanent_neighs(run)


def permanent_neighs(run):
    neighs = []
    for line in checked(run, ["ip", "-4", "neigh", "show", "dev", IFACE, "nud", "permanent"]).splitlines():
        tokens = line.split()
        if len(tokens) >= 3 and tokens[1] == "lladdr":
            neighs.append((tokens[0], tokens[2]))
    return neighs


def restore(run, routes, neighs):
    """링크를 내릴 때 지워진 항목만 다시 넣는다. 기록과 복원 사이에 eth0 락을 잡지 않는 경로(wifi eth0 net apply 등)가
    쓴 새 값을 옛 값으로 덮지 않기 위해서다.
    경로는 add 로 넣고, 같은 키(대상·table·metric)의 경로가 이미 있으면(EEXIST) 그대로 둔다.
    고정 neigh 는 지금 PERMANENT 가 아닌 IP 만 replace 로 고정하고, 이미 PERMANENT 인 IP 는 그대로 둔다.
    add 를 쓰지 않는 것은 링크가 올라온 뒤 커널이 만든 같은 IP 의 동적 항목(STALE 등)도 EEXIST 로 막기 때문이다."""
    failures = []

    def attempt(argv, exists_ok):
        try:
            rc, _, stderr = run(argv)
        except CommandError as exc:
            rc, stderr = -1, str(exc)
        if rc != 0 and not (exists_ok and ENTRY_EXISTS in stderr):
            failures.append(f"{' '.join(argv[1:])}: {stderr.strip()}")

    for tokens in routes:
        attempt(["ip", "-4", "route", "add", *tokens] + ([] if "dev" in tokens else ["dev", IFACE]), True)
    if neighs:
        try:
            pinned = {ip for ip, _ in permanent_neighs(run)}
        except CommandError as exc:
            failures.append(f"neigh show: {exc}")
            pinned = set()  # 지금 상태를 모르면 기록한 값을 모두 다시 고정한다.
        for ip, lladdr in neighs:
            if ip not in pinned:
                attempt(["ip", "neigh", "replace", ip, "lladdr", lladdr, "dev", IFACE, "nud", "permanent"], False)
    return failures


class DownTolerantSocket:
    """링크가 내려갈 때 소켓에 남는 ENETDOWN 을 한 번의 끼어듦으로 바꿔 collect 가 남은 시간만큼 계속 받게 한다."""

    def __init__(self, sock):
        self._sock = sock

    def settimeout(self, value):
        self._sock.settimeout(value)

    def recvfrom(self, bufsize):
        try:
            return self._sock.recvfrom(bufsize)
        except OSError as exc:
            if exc.errno == errno.ENETDOWN:
                raise InterruptedError from exc
            raise


def bounce(link_setter, run, sleep):
    """종료 신호를 막은 채 eth0 를 내렸다 올린다. 막힌 신호는 링크가 올라온 뒤 전달된다."""
    signal.pthread_sigmask(signal.SIG_BLOCK, TERMINATING)
    try:
        link_setter(IFACE, False)
        try:
            sleep(LINK_DOWN_SECONDS)
        finally:
            try:
                link_setter(IFACE, True)
            except OSError as exc:
                rc, _, stderr = run(["ip", "link", "set", IFACE, "up"])
                if rc != 0:
                    raise CommandError(f"cannot bring {IFACE} back up: {exc}; {stderr.strip()}") from exc
    finally:
        signal.pthread_sigmask(signal.SIG_UNBLOCK, TERMINATING)


def wait_carrier(net_dir, clock, sleep):
    deadline = clock() + CARRIER_WAIT_SECONDS
    while not wpm.link_is_up(net_dir, IFACE):
        if clock() >= deadline:
            return False
        sleep(CARRIER_POLL_SECONDS)
    return True


class Interrupter:
    """종료 신호 처리기. 첫 신호만 Interrupted 로 바꿔 던지고, 그 뒤의 신호는 무시한다.
    첫 신호가 어디서 예외가 되든 바깥 finally 의 복원은 돈다. 두 번째 신호가 그 복원을 끊지 못하게 한다."""

    def __init__(self):
        self.signame = None

    def __call__(self, signum, _frame):
        if self.signame is None:
            self.signame = signal.Signals(signum).name
            raise Interrupted(self.signame)


def find_link(rest, net_dir, run, socket_factory, link_setter, clock, sleep, out, err):
    seconds = parse_link_seconds(rest)
    problem = link_state(net_dir)
    if problem:
        print(problem[1], file=err)
        return problem[0]
    own_mac = wpm.read_own_mac(net_dir, IFACE)
    routes, neighs = snapshot(run, err)
    previous = {signum: signal.getsignal(signum) for signum in TERMINATING}
    interrupter = Interrupter()
    counts = None
    failures = []
    try:
        for signum in TERMINATING:
            signal.signal(signum, interrupter)
        try:
            sock = socket_factory(IFACE)
            try:
                bounce(link_setter, run, sleep)
                if wait_carrier(net_dir, clock, sleep):
                    counts = wpm.collect(DownTolerantSocket(sock), seconds, IFACE, own_mac, clock)
            finally:
                sock.close()
        finally:
            # 복원이 끝날 때까지 신호를 막는다. 이 차단 직전에 온 신호는 바깥 finally 로 넘어가 복원을 막지 못한다.
            signal.pthread_sigmask(signal.SIG_BLOCK, TERMINATING)
    finally:
        try:
            failures = restore(run, routes, neighs)
            for failure in failures:
                print(f"Error: restore failed: {failure}", file=err)
        finally:
            # 원래 처리기로 돌린 뒤 푼다. 복원 중에 막혀 있던 신호는 그 처리기가 받는다.
            for signum, handler in previous.items():
                signal.signal(signum, handler)
            signal.pthread_sigmask(signal.SIG_UNBLOCK, TERMINATING)
    ordered = [wpm.format_mac(source) for source, _ in
               sorted((counts or {}).items(), key=lambda item: (-item[1], item[0]))]
    if failures:
        found = ", ".join(ordered) or "none"
        print(f"Error: {IFACE} routes/neigh were not fully restored (found: {found})", file=err)
        return wpm.EXIT_ERROR
    if counts is None:
        print(f"{IFACE} carrier did not return within {CARRIER_WAIT_SECONDS:g}s after the link restart", file=err)
        return wpm.EXIT_LINK_DOWN
    if not ordered:
        print(f"no wired device MAC seen on {IFACE} in {seconds}s after the link restart", file=err)
        return wpm.EXIT_NONE
    return emit(ordered, out, err)


def main(argv=None, net_dir=None, conf_path=None, run=run_command, socket_factory=wpm.open_socket,
         link_setter=set_link_up, clock=time.monotonic, sleep=time.sleep, out=None, err=None):
    argv = sys.argv[1:] if argv is None else argv
    net_dir = net_dir or os.environ.get("WIRED_PEER_MAC_NET_DIR") or "/sys/class/net"
    conf_path = conf_path or os.environ.get("WIFI_INIT_CONF_JSON") or DEFAULT_CONF
    out = out or sys.stdout
    err = err or sys.stderr
    mode, rest = (argv[0], list(argv[1:])) if argv else (None, [])
    try:
        if mode == "ip":
            return find_ip(rest, net_dir, conf_path, run, out, err)
        if mode == "link":
            return find_link(rest, net_dir, run, socket_factory, link_setter, clock, sleep, out, err)
        raise UsageError
    except UsageError:
        print(USAGE, file=err)
        return wpm.EXIT_USAGE
    except Interrupted as exc:
        print(f"Error: interrupted by {exc}", file=err)
        return wpm.EXIT_ERROR
    except PermissionError as exc:
        print(f"Error: not permitted (root required): {exc}", file=err)
        return wpm.EXIT_ERROR
    except Exception as exc:  # 모든 예외는 '없음'(1)과 구분되게 4로 끝낸다.
        print(f"Error: {type(exc).__name__}: {exc}", file=err)
        return wpm.EXIT_ERROR


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:  # 링크를 건드리기 전(신호 처리기 설치 전)의 Ctrl-C
        sys.exit(wpm.EXIT_ERROR)
