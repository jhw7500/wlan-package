#!/usr/bin/env python3
"""wired_peer_mac.py [초] — 지금 eth0 에 보이는 유선 장치 MAC 후보를 읽기 전용으로 출력한다 (#600).

`wifi 2 mac find [초]`(듣기)와 `spoof static` 이 부른다. eth0 에 들어오는 프레임을 정해진 시간(기본 3초, 1..10초) 동안
관찰해 출발지 MAC 을 모으고, 관찰한 프레임 수가 많은 순으로 한 줄에 하나씩 출력한다. 순서는 추천이
아니다(웹 UI 를 연 PC 가 맨 위일 수 있다).

후보에서 빼는 것:
  - 보드가 eth0 로 내보낸 프레임. 브리지(moal)가 무선 쪽에서 넘긴 프레임은 출발지가 무선 쪽 호스트다.
    커널 옵션 PACKET_IGNORE_OUTGOING 으로 먼저 막고, recvfrom 의 패킷 종류(PACKET_OUTGOING)로 한 번 더 거른다.
  - eth0 자신의 MAC, zero·그룹(멀티캐스트·브로드캐스트) 출발지.
  - 목적지가 IEEE 802.1 link-local(01:80:c2:00:00:00~0f, STP·LLDP 등)인 프레임 — 관리형 스위치의 MAC 이다.
mlan0·mlan1 의 MAC 과 설정된 target MAC 은 빼지 않는다. mac_mode=dynamic(출하 기본)은 유선 장치 MAC 을
브리지 인터페이스에 복제하고, static 의 target 도 보통 유선 장치 MAC 이기 때문이다.

eth0 링크·promisc·라우트·neigh·/tmp 파일·설정 파일은 바꾸지 않는다. moal 브리지가 동작 중이면 드라이버가 eth0 를
이미 promisc 로 붙여 두므로 따로 켜지 않는다. promisc 가 아니면 보드로 오는 프레임과 브로드캐스트·멀티캐스트만
보인다. 관찰 시간 동안 아무것도 보내지 않는 장치는 찾지 못한다.

종료 코드: 0=후보 있음(stdout 한 줄 한 MAC), 1=없음(stdout 비어 있음), 2=사용법,
          3=eth0 링크 down, 4=오류(인터페이스 없음, 소켓·권한 등 모든 예외).
원시 소켓을 쓰므로 root(CAP_NET_RAW)가 필요하다.
"""

import errno
import os
import re
import socket
import sys
import time
from collections import Counter

IFACE = "eth0"
DEFAULT_SECONDS = 3
MAX_SECONDS = 10

ETH_P_ALL = 0x0003
SOL_PACKET = 263  # linux/socket.h
PACKET_IGNORE_OUTGOING = 23  # linux/if_packet.h (커널 4.20+)
PACKET_OUTGOING = 4  # recvfrom 주소의 pkttype
LINK_LOCAL_PREFIX = b"\x01\x80\xc2\x00\x00"  # 01:80:c2:00:00:00~0f

EXIT_FOUND = 0
EXIT_NONE = 1
EXIT_USAGE = 2
EXIT_LINK_DOWN = 3
EXIT_ERROR = 4

USAGE = "Usage: wired_peer_mac.py [1..10]  (관찰 초, 기본 3)"


class UsageError(Exception):
    pass


def parse_seconds(argv):
    if not argv:
        return DEFAULT_SECONDS
    if len(argv) != 1 or not re.fullmatch(r"[1-9][0-9]?", argv[0]):
        raise UsageError
    seconds = int(argv[0])
    if seconds > MAX_SECONDS:
        raise UsageError
    return seconds


def format_mac(raw):
    return ":".join(f"{octet:02x}" for octet in raw)


def link_is_up(net_dir, iface):
    try:
        with open(os.path.join(net_dir, iface, "carrier"), encoding="ascii") as handle:
            return handle.read().strip() == "1"
    except OSError as exc:
        # 인터페이스가 admin down 이면 carrier 읽기가 EINVAL 로 실패한다.
        if exc.errno == errno.EINVAL:
            return False
        raise


def read_own_mac(net_dir, iface):
    with open(os.path.join(net_dir, iface, "address"), encoding="ascii") as handle:
        raw = bytes.fromhex(handle.read().strip().replace(":", ""))
    if len(raw) != 6:
        raise ValueError(f"{iface} address is not a 6-octet MAC")
    return raw


def candidate_source(frame, pkttype, ifname, iface, own_mac):
    """후보가 되는 출발지 MAC(6바이트)을 돌려준다. 후보가 아니면 None."""
    if ifname != iface or pkttype == PACKET_OUTGOING or len(frame) < 14:
        return None
    dst, src = frame[0:6], frame[6:12]
    if dst[:5] == LINK_LOCAL_PREFIX and dst[5] <= 0x0F:
        return None
    if src[0] & 0x01 or src == b"\x00" * 6 or src == own_mac:
        return None
    return src


def open_socket(iface):
    sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(ETH_P_ALL))
    try:
        try:
            sock.setsockopt(SOL_PACKET, PACKET_IGNORE_OUTGOING, 1)
        except OSError:
            pass  # 옵션이 없는 커널: candidate_source 의 pkttype 검사로 거른다.
        sock.bind((iface, ETH_P_ALL))
    except BaseException:
        sock.close()
        raise
    return sock


def collect(sock, seconds, iface, own_mac, clock=time.monotonic):
    counts = Counter()
    deadline = clock() + seconds
    while True:
        remaining = deadline - clock()
        if remaining <= 0:
            break
        sock.settimeout(remaining)
        try:
            frame, address = sock.recvfrom(64)
        except socket.timeout:
            break
        except InterruptedError:
            continue
        # bind 전에 쌓인 다른 인터페이스 프레임이 섞일 수 있어 인터페이스 이름도 본다.
        source = candidate_source(frame, address[2], address[0], iface, own_mac)
        if source is not None:
            counts[source] += 1
    return counts


def main(argv=None, net_dir=None, socket_factory=open_socket, clock=time.monotonic,
         out=None, err=None):
    argv = sys.argv[1:] if argv is None else argv
    net_dir = net_dir or os.environ.get("WIRED_PEER_MAC_NET_DIR") or "/sys/class/net"
    out = out or sys.stdout
    err = err or sys.stderr
    try:
        seconds = parse_seconds(argv)
    except UsageError:
        print(USAGE, file=err)
        return EXIT_USAGE
    try:
        if not os.path.isdir(os.path.join(net_dir, IFACE)):
            print(f"Error: {IFACE} interface not found", file=err)
            return EXIT_ERROR
        if not link_is_up(net_dir, IFACE):
            print(f"{IFACE} link down (no carrier)", file=err)
            return EXIT_LINK_DOWN
        own_mac = read_own_mac(net_dir, IFACE)
        sock = socket_factory(IFACE)
        try:
            counts = collect(sock, seconds, IFACE, own_mac, clock)
        finally:
            sock.close()
    except PermissionError as exc:
        print(f"Error: raw socket not permitted (root/CAP_NET_RAW required): {exc}", file=err)
        return EXIT_ERROR
    except Exception as exc:  # 모든 예외는 '없음'(1)과 구분되게 4로 끝낸다.
        print(f"Error: {type(exc).__name__}: {exc}", file=err)
        return EXIT_ERROR
    if not counts:
        print(f"no wired device MAC seen on {IFACE} in {seconds}s", file=err)
        return EXIT_NONE
    ordered = sorted(counts.items(), key=lambda item: (-item[1], item[0]))
    try:
        out.write("".join(f"{format_mac(source)}\n" for source, _ in ordered))
        out.flush()
    except OSError as exc:  # 읽는 쪽이 닫힌 파이프 등. 1(없음)이나 120 이 아니라 4 로 끝낸다.
        discard_output(out)
        print(f"Error: cannot write output: {exc}", file=err)
        return EXIT_ERROR
    return EXIT_FOUND


def discard_output(out):
    """버퍼에 남은 출력이 종료 때 다시 flush 되며 실패(종료 코드 120)하지 않게 fd 를 /dev/null 로 돌린다."""
    try:
        fd = out.fileno()
    except (AttributeError, OSError, ValueError):
        return
    devnull = os.open(os.devnull, os.O_WRONLY)
    try:
        os.dup2(devnull, fd)
    finally:
        os.close(devnull)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(EXIT_ERROR)
