#!/bin/bash
# update_mac.sh 동작 검증 테스트.
# 실제 update_mac.sh를 SYSTEMD_NETWORK_DIR 오버라이드 + logger 셰임으로 비-root에서 실행한다.
# 사용: bash update_mac_test.sh   (성공 시 exit 0)
set -uo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
UPDATE_MAC="$SCRIPT_DIR/update_mac.sh"
WRITE_MAC="$SCRIPT_DIR/write_mac.sh"

PASS_COUNT=0
FAIL_COUNT=0
log_pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo "[PASS] $*"; }
log_fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); echo "[FAIL] $*"; }

# --- 격리 환경 (임시 network 디렉토리 + logger 셰임) ---
WORK=$(mktemp -d)
BINDIR="$WORK/bin"; NET="$WORK/net"
mkdir -p "$BINDIR" "$NET"
printf '#!/bin/sh\nexit 0\n' > "$BINDIR/logger"; chmod +x "$BINDIR/logger"
# write_mac.sh 가 JSON 을 고칠 때 잡는 radio-json.lock 의 위치. 비-root 에서는 기본값 /run/wifi 를
# 만들 수 없다(#607).
export WIFI_RUN_DIR="$WORK/run"
REAL_INSTALL=$(command -v install)
REAL_JQ=$(command -v jq || true)
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

LF="$NET/21-mlan1.link"   # mlan1 대상

run_um() { # <iface> <mac> [<plan-iface>=<plan-mac> ...]
  SYSTEMD_NETWORK_DIR="$NET" PATH="$BINDIR:$PATH" bash "$UPDATE_MAC" "$@"
}
run_wm() { # <iface> <mac>
  SYSTEMD_NETWORK_DIR="$NET" WIFI_INIT_CONF_JSON="$WORK/no-config.json" \
    PATH="$BINDIR:$PATH" bash "$WRITE_MAC" "$1" "$2"
}
macof() { grep -oP '^MACAddress=\K.*' "$1" 2>/dev/null || true; }
# [Match]의 MACAddress(선택 조건)까지 잡는 macof와 달리 [Link] 섹션의 할당 주소만 읽는다.
linkmacof() {
  bash -c '. "$1"; mac_read_link_address "$2"' _ "$SCRIPT_DIR/mac_link_lib.sh" "$1" 2>/dev/null || true
}
count_baks() { ls -1 "$NET"/21-mlan1.link.bak.* 2>/dev/null | wc -l | tr -d ' '; }
count_tmps() { find "$NET" -maxdepth 1 -type f -name '*.link.tmp.*' 2>/dev/null | wc -l | tr -d ' '; }
reset_net() { rm -rf "$NET"; mkdir -p "$NET"; }

assert_eq() { # desc expected actual
  if [ "$2" = "$3" ]; then log_pass "$1"; else log_fail "$1 (expected [$2] got [$3])"; fi
}
assert_has() { # desc file pattern
  if grep -q "$3" "$2" 2>/dev/null; then log_pass "$1"; else log_fail "$1 (missing /$3/ in $2)"; fi
}

if [ ! -x "$UPDATE_MAC" ]; then echo "missing/not-executable: $UPDATE_MAC" >&2; exit 1; fi
if [ ! -x "$WRITE_MAC" ]; then echo "missing/not-executable: $WRITE_MAC" >&2; exit 1; fi

echo "=== update_mac.sh tests ==="

# T01: .link 없음 → [Match]/OriginalName/MACAddress 갖춘 유효 파일 생성
reset_net
run_um mlan1 "de:ad:be:ef:00:01" >/dev/null 2>&1
assert_has "T01 missing→create [Match]"      "$LF" '^\[Match\]'
assert_has "T01 missing→create OriginalName" "$LF" '^OriginalName=mlan1'
assert_eq  "T01 missing→create MACAddress"   "de:ad:be:ef:00:01" "$(macof "$LF")"

# T02: 0바이트 .link(구버전 버그 잔재) → 재생성 (Codex 지적 회귀 방지)
reset_net
: > "$LF"
run_um mlan1 "de:ad:be:ef:00:02" >/dev/null 2>&1
assert_eq  "T02 empty→regenerate MACAddress" "de:ad:be:ef:00:02" "$(macof "$LF")"
assert_has "T02 empty→regenerate [Match]"    "$LF" '^\[Match\]'

# T03: 섹션 없는 쓰레기 .link → 재생성
reset_net
printf 'garbage line\nno sections here\n' > "$LF"
run_um mlan1 "de:ad:be:ef:00:03" >/dev/null 2>&1
assert_eq  "T03 section-less→regenerate"     "de:ad:be:ef:00:03" "$(macof "$LF")"
assert_has "T03 section-less→[Link] present" "$LF" '^\[Link\]'

# T04: [Match]+[Link] 있고 MACAddress 없음(배포 기본형) → MACAddress 추가, [Match] 보존
reset_net
printf '[Match]\nOriginalName=mlan1\n\n[Link]\n' > "$LF"
run_um mlan1 "de:ad:be:ef:00:04" >/dev/null 2>&1
assert_eq  "T04 add MACAddress"              "de:ad:be:ef:00:04" "$(macof "$LF")"
assert_has "T04 preserve OriginalName"       "$LF" '^OriginalName=mlan1'

# T05: 기존 MACAddress → 교체
reset_net
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=00:00:00:00:00:00\n' > "$LF"
run_um mlan1 "de:ad:be:ef:00:05" >/dev/null 2>&1
assert_eq  "T05 replace MACAddress"          "de:ad:be:ef:00:05" "$(macof "$LF")"

# T06: 동일 타깃 MAC → 조기 종료(변경 없음, 백업 증가 없음)
reset_net
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=de:ad:be:ef:00:06\n' > "$LF"
run_um mlan1 "de:ad:be:ef:00:06" >/dev/null 2>&1
assert_eq  "T06 same MAC → no backup"        "0" "$(count_baks)"
assert_eq  "T06 same MAC → unchanged"        "de:ad:be:ef:00:06" "$(macof "$LF")"

# T07: 7회 서로 다른 MAC → 백업 최대 5개, .bak.1=직전, .bak.5=가장 오래된 보존분
reset_net
for n in 01 02 03 04 05 06 07; do run_um mlan1 "de:ad:be:ef:00:$n" >/dev/null 2>&1; done
assert_eq  "T07 rotate cap = 5"              "5" "$(count_baks)"
assert_eq  "T07 .link = latest(07)"          "de:ad:be:ef:00:07" "$(macof "$LF")"
assert_eq  "T07 .bak.1 = prev(06)"           "de:ad:be:ef:00:06" "$(macof "$NET/21-mlan1.link.bak.1")"
assert_eq  "T07 .bak.5 = oldest kept(02)"    "de:ad:be:ef:00:02" "$(macof "$NET/21-mlan1.link.bak.5")"

# T08: 백업 대상이 .bak.1과 동일 MAC → 중복 백업 생성 안 함 (T07 상태 이어서)
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=de:ad:be:ef:00:06\n' > "$LF"  # 현재를 .bak.1(06)과 동일하게
before=$(count_baks)
run_um mlan1 "de:ad:be:ef:00:08" >/dev/null 2>&1
assert_eq  "T08 dedup → backup count unchanged" "$before" "$(count_baks)"
assert_eq  "T08 dedup → .link updated(08)"   "de:ad:be:ef:00:08" "$(macof "$LF")"

# T09: 잘못된 MAC + 현재 유효 → 복구 skip(현재 유지)
reset_net
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=aa:aa:aa:aa:aa:aa\n' > "$LF"
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=bb:bb:bb:bb:bb:bb\n' > "$NET/21-mlan1.link.bak.1"
run_um mlan1 "INVALID-MAC" >/dev/null 2>&1
assert_eq  "T09 invalid+valid → keep current" "aa:aa:aa:aa:aa:aa" "$(macof "$LF")"

# T10: 잘못된 MAC + 현재 무효(빈 파일) → .bak.1에서 복구
reset_net
: > "$LF"
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=cc:cc:cc:cc:cc:cc\n' > "$NET/21-mlan1.link.bak.1"
run_um mlan1 "INVALID-MAC" >/dev/null 2>&1
assert_eq  "T10 invalid+invalid-current → restore .bak.1" "cc:cc:cc:cc:cc:cc" "$(macof "$LF")"

# T11: MAC 인자 없음 → 아무것도 생성/변경 안 함
reset_net
run_um mlan1 "" >/dev/null 2>&1
if [ ! -e "$LF" ]; then log_pass "T11 no MAC arg → no file created"; else log_fail "T11 no MAC arg → file unexpectedly created"; fi

# T12: 실제 MAC 변경을 반복해도 install 입력용 임시파일이 남지 않아야 함
reset_net
run_um mlan1 "de:ad:be:ef:00:11" >/dev/null 2>&1
run_um mlan1 "de:ad:be:ef:00:12" >/dev/null 2>&1
assert_eq "T12 no orphan .link.tmp after updates" "0" "$(count_tmps)"

# T13: 형식만 맞는 비할당 주소(all-zero/broadcast/multicast)는 거부
for bad_mac in \
  "00:00:00:00:00:00" \
  "ff:ff:ff:ff:ff:ff" \
  "01:00:5e:00:00:01"; do
  reset_net
  run_um mlan1 "$bad_mac" >/dev/null 2>&1
  rc=$?
  assert_eq "T13 reject non-unicast $bad_mac" "1" "$rc"
  if [ ! -e "$LF" ]; then
    log_pass "T13 rejected MAC created no .link ($bad_mac)"
  else
    log_fail "T13 rejected MAC unexpectedly created $LF ($bad_mac)"
  fi
done

# T14: 다른 활성 .link가 이미 사용하는 MAC은 대소문자와 무관하게 거부
reset_net
run_um mlan0 "DE:AD:BE:EF:00:21" >/dev/null 2>&1
run_um mlan1 "de:ad:be:ef:00:21" >/dev/null 2>&1
rc=$?
assert_eq "T14 reject MAC used by another .link" "1" "$rc"
if [ ! -e "$LF" ]; then
  log_pass "T14 duplicate rejection created no mlan1 .link"
else
  log_fail "T14 duplicate rejection unexpectedly created $LF"
fi

# T15: write_mac.sh도 같은 의미 검증/활성 .link 중복 검사를 사용
reset_net
run_wm mlan1 "01:00:5e:00:00:01" >/dev/null 2>&1
rc=$?
assert_eq "T15 write_mac rejects multicast" "1" "$rc"
run_um mlan0 "de:ad:be:ef:00:31" >/dev/null 2>&1
run_wm mlan1 "DE:AD:BE:EF:00:31" >/dev/null 2>&1
rc=$?
assert_eq "T15 write_mac rejects cross-link duplicate" "1" "$rc"

# T16: write_mac.sh 성공 경로는 active/fixed backup을 갱신하고 tmp를 남기지 않음
reset_net
run_um mlan1 "de:ad:be:ef:00:41" >/dev/null 2>&1
run_wm mlan1 "DE:AD:BE:EF:00:42" >/dev/null 2>&1
rc=$?
assert_eq "T16 write_mac succeeds" "0" "$rc"
assert_eq "T16 write_mac normalizes active MAC" "de:ad:be:ef:00:42" "$(macof "$LF")"
assert_eq "T16 write_mac fixed backup" "de:ad:be:ef:00:42" "$(macof "$LF.bak")"
assert_eq "T16 write_mac leaves no tmp" "0" "$(count_tmps)"

# T17: cleanup은 owned orphan/숫자 상한 초과분만 제거하고 정상 세대·사용자 .link는 보존
reset_net
touch "$LF.tmp.old1" "$LF.tmp.old2" "$LF.bak.5" "$LF.bak.6" "$LF.bak.99"
touch "$NET/99-operator.link"
run_um mlan1 --cleanup >/dev/null 2>&1
rc=$?
assert_eq "T17 cleanup command succeeds" "0" "$rc"
assert_eq "T17 cleanup removes orphan tmp" "0" "$(count_tmps)"
if [ -e "$LF.bak.5" ] && [ ! -e "$LF.bak.6" ] && [ ! -e "$LF.bak.99" ]; then
  log_pass "T17 cleanup enforces backup generation cap"
else
  log_fail "T17 cleanup did not enforce backup generation cap"
fi
if [ -e "$NET/99-operator.link" ]; then
  log_pass "T17 cleanup preserves operator .link"
else
  log_fail "T17 cleanup removed operator .link"
fi
if [ ! -e "$LF" ]; then
  log_pass "T17 cleanup-only created no active .link"
else
  log_fail "T17 cleanup-only unexpectedly created $LF"
fi

# T18: [Match]의 MACAddress는 선택 조건이지 할당 주소가 아니므로 충돌로 오인하지 않음
reset_net
printf '[Match]\nMACAddress=de:ad:be:ef:00:51\n\n[Link]\n' > "$NET/99-operator.link"
run_um mlan1 "de:ad:be:ef:00:51" >/dev/null 2>&1
rc=$?
assert_eq "T18 ignore match-only MACAddress for assignment conflict" "0" "$rc"
assert_eq "T18 requested MAC assigned to mlan1" "de:ad:be:ef:00:51" "$(macof "$LF")"

# T19: own .link의 [Match] MACAddress는 보존하고 [Link] 할당 주소만 추가/교체
reset_net
printf '[Match]\nMACAddress=02:00:00:00:00:01\nOriginalName=mlan1\n\n[Link]\n' > "$LF"
run_um mlan1 "de:ad:be:ef:00:61" >/dev/null 2>&1
rc=$?
assert_eq "T19 update with match-side MAC succeeds" "0" "$rc"
assert_has "T19 preserves [Match] MACAddress" "$LF" '^MACAddress=02:00:00:00:00:01$'
assert_has "T19 writes [Link] MACAddress" "$LF" '^MACAddress=de:ad:be:ef:00:61$'
assert_eq "T19 keeps exactly match+link MACAddress" "2" "$(grep -c '^MACAddress=' "$LF")"

# T20: 패키지 소유 인터페이스가 현재 MAC을 서로 교환하는 최종 계획은 허용
reset_net
MLAN0_LINK="$NET/20-mlan0.link"
MAC_A="02:00:00:00:00:a1"
MAC_B="02:00:00:00:00:b1"
MAC_E="02:00:00:00:00:e1"
printf '[Match]\nOriginalName=mlan0\n\n[Link]\nMACAddress=%s\n' "$MAC_A" > "$MLAN0_LINK"
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=%s\n' "$MAC_B" > "$LF"
FINAL_PLAN=("mlan0=$MAC_B" "mlan1=$MAC_A" "eth0=$MAC_E")
run_um mlan0 "$MAC_B" "${FINAL_PLAN[@]}" >/dev/null 2>&1
rc_first=$?
run_um mlan1 "$MAC_A" "${FINAL_PLAN[@]}" >/dev/null 2>&1
rc_second=$?
assert_eq "T20 planned MAC swap first update succeeds" "0" "$rc_first"
assert_eq "T20 planned MAC swap second update succeeds" "0" "$rc_second"
assert_eq "T20 planned MAC swap writes mlan0" "$MAC_B" "$(macof "$MLAN0_LINK")"
assert_eq "T20 planned MAC swap writes mlan1" "$MAC_A" "$(macof "$LF")"

# T21: 인터페이스를 알 수 없는 운영자 .link는 최종 계획이 있어도 충돌로 유지
reset_net
printf '[Match]\nOriginalName=custom0\n\n[Link]\nMACAddress=%s\n' "$MAC_B" \
  > "$NET/99-operator.link"
run_um mlan1 "$MAC_B" "${FINAL_PLAN[@]}" >/dev/null 2>&1
rc=$?
assert_eq "T21 planned update still rejects operator conflict" "1" "$rc"

# T22: 서로 다른 인터페이스의 동일 MAC 동시 요청은 전역 락으로 하나만 성공
reset_net
printf '#!/bin/sh\nsleep "${TEST_INSTALL_DELAY:-0}"\nexec %s "$@"\n' "$REAL_INSTALL" \
  > "$BINDIR/install"
chmod +x "$BINDIR/install"
RACE_MAC="02:00:00:00:00:c1"
TEST_INSTALL_DELAY=0.5 SYSTEMD_NETWORK_DIR="$NET" PATH="$BINDIR:$PATH" \
  bash "$UPDATE_MAC" mlan0 "$RACE_MAC" >/dev/null 2>&1 &
pid0=$!
TEST_INSTALL_DELAY=0.5 SYSTEMD_NETWORK_DIR="$NET" PATH="$BINDIR:$PATH" \
  bash "$UPDATE_MAC" mlan1 "$RACE_MAC" >/dev/null 2>&1 &
pid1=$!
wait "$pid0"; rc0=$?
wait "$pid1"; rc1=$?
success_count=0
[ "$rc0" -eq 0 ] && success_count=$((success_count + 1))
[ "$rc1" -eq 0 ] && success_count=$((success_count + 1))
assigned_count=0
[ "$(macof "$MLAN0_LINK")" = "$RACE_MAC" ] && assigned_count=$((assigned_count + 1))
[ "$(macof "$LF")" = "$RACE_MAC" ] && assigned_count=$((assigned_count + 1))
assert_eq "T22 concurrent duplicate request has one winner" "1" "$success_count"
assert_eq "T22 concurrent duplicate request writes one link" "1" "$assigned_count"

# T23: 서로 다른 인터페이스의 write_mac 동시 실행도 공유 JSON 갱신을 유실하지 않음
reset_net
JSON_FILE="$WORK/wifi_init_conf.json"
NEW_0="02:00:00:00:00:d1"
NEW_1="02:00:00:00:00:d2"
printf '{"mac":{"mlan0":{"base":"02:00:00:00:00:01"},"mlan1":{"base":"02:00:00:00:00:02"}}}\n' \
  > "$JSON_FILE"
printf '[Match]\nOriginalName=mlan0\n\n[Link]\nMACAddress=02:00:00:00:00:01\n' > "$MLAN0_LINK"
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=02:00:00:00:00:02\n' > "$LF"
if [ -n "$REAL_JQ" ]; then
  printf '#!/bin/sh\n%s "$@"\nrc=$?\nsleep "${TEST_JQ_DELAY:-0}"\nexit "$rc"\n' "$REAL_JQ" \
    > "$BINDIR/jq"
  chmod +x "$BINDIR/jq"
  TEST_JQ_DELAY=0.5 SYSTEMD_NETWORK_DIR="$NET" WIFI_INIT_CONF_JSON="$JSON_FILE" \
    PATH="$BINDIR:$PATH" bash "$WRITE_MAC" mlan0 "$NEW_0" >/dev/null 2>&1 &
  pid0=$!
  TEST_JQ_DELAY=0.5 SYSTEMD_NETWORK_DIR="$NET" WIFI_INIT_CONF_JSON="$JSON_FILE" \
    PATH="$BINDIR:$PATH" bash "$WRITE_MAC" mlan1 "$NEW_1" >/dev/null 2>&1 &
  pid1=$!
  wait "$pid0"; rc0=$?
  wait "$pid1"; rc1=$?
  assert_eq "T23 concurrent write_mac mlan0 succeeds" "0" "$rc0"
  assert_eq "T23 concurrent write_mac mlan1 succeeds" "0" "$rc1"
  assert_eq "T23 concurrent JSON keeps mlan0 update" "$NEW_0" \
    "$("$REAL_JQ" -r '.mac.mlan0.base' "$JSON_FILE")"
  assert_eq "T23 concurrent JSON keeps mlan1 update" "$NEW_1" \
    "$("$REAL_JQ" -r '.mac.mlan1.base' "$JSON_FILE")"
else
  log_fail "T23 jq is required for concurrent JSON test"
fi

# T24: wifi_init처럼 부모가 잡은 전역 락을 자식 update_mac이 상속해 재진입해도 교착되지 않음
reset_net
INHERITED_MAC="02:00:00:00:00:f1"
SYSTEMD_NETWORK_DIR="$NET" PATH="$BINDIR:$PATH" timeout 5 bash -c '
  . "$1"
  mac_acquire_global_lock "$2" || exit 1
  bash "$3" mlan0 "$4"
  rc=$?
  mac_release_global_lock || exit 1
  exit "$rc"
' _ "$SCRIPT_DIR/mac_link_lib.sh" "$NET" "$UPDATE_MAC" "$INHERITED_MAC" \
  >/dev/null 2>&1
rc=$?
assert_eq "T24 inherited global lock does not deadlock child update" "0" "$rc"
assert_eq "T24 inherited global lock writes requested MAC" "$INHERITED_MAC" \
  "$(macof "$MLAN0_LINK")"

# T25: 공장 초기화용 reset은 active/운영자 파일은 보존하고 패키지 소유 백업만 제거
reset_net
printf '[Match]\nOriginalName=mlan1\n\n[Link]\n' > "$LF"
touch "$LF.bak" "$LF.bak.1" "$LF.bak.5" "$LF.bak.99" "$LF.bak.operator" "$LF.tmp.old"
touch "$NET/99-operator.link"
run_um mlan1 --reset-backups >/dev/null 2>&1
rc=$?
assert_eq "T25 reset-backups command succeeds" "0" "$rc"
if [ -e "$LF" ] && [ -e "$NET/99-operator.link" ] && [ -e "$LF.bak.operator" ]; then
  log_pass "T25 reset-backups preserves active and operator-owned files"
else
  log_fail "T25 reset-backups removed active/operator-owned file"
fi
if [ ! -e "$LF.bak" ] && [ ! -e "$LF.bak.1" ] \
    && [ ! -e "$LF.bak.5" ] && [ ! -e "$LF.bak.99" ]; then
  log_pass "T25 reset-backups removes fixed and all numeric generations"
else
  log_fail "T25 reset-backups left package-owned backup"
fi
assert_eq "T25 reset-backups removes orphan tmp" "0" "$(count_tmps)"

# T26: --clear는 [Link] MACAddress만 제거하고 나머지 구조/[Match] 조건은 보존한다.
#      (dynamic 클론 잔재 폐기 경로 — 쓸 MAC이 없을 때 이전 클론이 재적용되는 것을 막는다)
reset_net
printf '[Match]\nOriginalName=mlan1\nMACAddress=aa:bb:cc:dd:ee:ff\n\n[Link]\nMACAddress=02:00:00:00:00:c1\nMTUBytes=1500\n' > "$LF"
run_um mlan1 --clear >/dev/null 2>&1
rc=$?
assert_eq "T26 clear command succeeds" "0" "$rc"
assert_eq "T26 clear removes [Link] MACAddress" "" "$(linkmacof "$LF")"
assert_has "T26 clear preserves [Match] MACAddress condition" "$LF" "^MACAddress=aa:bb:cc:dd:ee:ff"
assert_has "T26 clear preserves other [Link] keys" "$LF" "^MTUBytes=1500"
assert_eq "T26 clear rotates one backup" "1" "$(count_baks)"
assert_eq "T26 clear backup keeps previous MAC" "02:00:00:00:00:c1" "$(linkmacof "$LF.bak.1")"
assert_eq "T26 clear leaves no orphan tmp" "0" "$(count_tmps)"

# T27: 이미 MACAddress가 없으면 no-op — 백업을 만들지 않는다.
run_um mlan1 --clear >/dev/null 2>&1
rc=$?
assert_eq "T27 clear on address-less link succeeds" "0" "$rc"
assert_eq "T27 clear on address-less link does not rotate" "1" "$(count_baks)"

# T28: .link 자체가 없어도 성공 (신규 설치/공장 초기화 직후)
reset_net
run_um mlan1 --clear >/dev/null 2>&1
rc=$?
assert_eq "T28 clear without link file succeeds" "0" "$rc"
if [ ! -e "$LF" ]; then
  log_pass "T28 clear does not create a link file"
else
  log_fail "T28 clear created a link file"
fi

# T29: clear 후 다시 MAC을 쓰면 정상 복구된다 (유선 peer 재연결 시나리오)
printf '[Match]\nOriginalName=mlan1\n\n[Link]\n' > "$LF"
run_um mlan1 02:00:00:00:00:d1 >/dev/null 2>&1
assert_eq "T29 write after clear restores MAC" "02:00:00:00:00:d1" "$(macof "$LF")"

# T30: wifi_init.sh는 전역 락을 쥔 채 --clear를 호출한다 — 상속된 락에서 데드락이 없어야 한다.
reset_net
printf '[Match]\nOriginalName=mlan0\n\n[Link]\nMACAddress=02:00:00:00:00:e1\n' > "$MLAN0_LINK"
SYSTEMD_NETWORK_DIR="$NET" PATH="$BINDIR:$PATH" timeout 5 bash -c '
  . "$1"
  mac_acquire_global_lock "$2" || exit 1
  bash "$3" mlan0 --clear
  rc=$?
  mac_release_global_lock || exit 1
  exit "$rc"
' _ "$SCRIPT_DIR/mac_link_lib.sh" "$NET" "$UPDATE_MAC" >/dev/null 2>&1
rc=$?
assert_eq "T30 inherited global lock does not deadlock clear" "0" "$rc"
assert_eq "T30 inherited global lock clears MACAddress" "" "$(linkmacof "$MLAN0_LINK")"

# T31: 설정 JSON 이 비었거나 공백뿐이면 jq 가 빈 결과를 종료 코드 0 으로 내, 설정을 0바이트로
#      바꾸고 .link 까지 썼다(#536). 이제 설정과 .link 를 그대로 두고 1 로 끝난다.
for _content in empty whitespace; do
  reset_net
  JSON_FILE="$WORK/wifi_init_conf.json"
  if [ "$_content" = empty ]; then : > "$JSON_FILE"; else printf '  \n' > "$JSON_FILE"; fi
  cp "$JSON_FILE" "$WORK/conf.before"
  printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=02:00:00:00:00:02\n' > "$LF"
  SYSTEMD_NETWORK_DIR="$NET" WIFI_INIT_CONF_JSON="$JSON_FILE" PATH="$BINDIR:$PATH" \
    bash "$WRITE_MAC" mlan1 02:00:00:00:00:e2 >/dev/null 2>&1
  rc=$?
  assert_eq "T31 $_content config: write_mac fails" "1" "$rc"
  if cmp -s "$WORK/conf.before" "$JSON_FILE"; then
    log_pass "T31 $_content config: JSON untouched"
  else
    log_fail "T31 $_content config: JSON untouched"
  fi
  assert_eq "T31 $_content config: .link untouched" "02:00:00:00:00:02" "$(macof "$LF")"
  if [ ! -e "$LF.bak" ]; then
    log_pass "T31 $_content config: no .bak written"
  else
    log_fail "T31 $_content config: no .bak written"
  fi
  assert_eq "T31 $_content config: no JSON temp left" "0" \
    "$(find "$WORK" -maxdepth 1 -name 'wifi_init_conf.json.tmp.*' | wc -l | tr -d ' ')"
done

# T32: 설정 JSON 은 라디오 쓰기와 같은 radio-json.lock 을 기다리지 않고 잡은 채 고친다(#607).
#      다른 프로세스가 잡고 있으면 JSON·.link·.bak 를 그대로 두고 잠금 문구와 1 로 끝나고,
#      잠금이 풀리면 지금처럼 기록한다(같은 입력의 양성 대조).
reset_net
JSON_FILE="$WORK/wifi_init_conf.json"
printf '{"mac":{"mlan1":{"base":"02:00:00:00:00:02"}}}\n' > "$JSON_FILE"
cp "$JSON_FILE" "$WORK/conf.before"
printf '[Match]\nOriginalName=mlan1\n\n[Link]\nMACAddress=02:00:00:00:00:02\n' > "$LF"
mkdir -p "$WIFI_RUN_DIR"
exec 7>"$WIFI_RUN_DIR/radio-json.lock"
if flock -n -x 7; then
  SYSTEMD_NETWORK_DIR="$NET" WIFI_INIT_CONF_JSON="$JSON_FILE" PATH="$BINDIR:$PATH" \
    bash "$WRITE_MAC" mlan1 02:00:00:00:00:e3 >/dev/null 2>"$WORK/t32.err" 7>&-
  rc=$?
  flock -u 7
  assert_eq "T32 held lock: write_mac fails" "1" "$rc"
  assert_has "T32 held lock: busy message" "$WORK/t32.err" \
    'radio JSON transaction busy; mac\.mlan1\.base not changed'
  if cmp -s "$WORK/conf.before" "$JSON_FILE"; then
    log_pass "T32 held lock: JSON untouched"
  else
    log_fail "T32 held lock: JSON untouched"
  fi
  assert_eq "T32 held lock: .link untouched" "02:00:00:00:00:02" "$(macof "$LF")"
  if [ ! -e "$LF.bak" ]; then
    log_pass "T32 held lock: no .bak written"
  else
    log_fail "T32 held lock: no .bak written"
  fi
  assert_eq "T32 held lock: no JSON temp left" "0" \
    "$(find "$WORK" -maxdepth 1 -name 'wifi_init_conf.json.tmp.*' | wc -l | tr -d ' ')"
  SYSTEMD_NETWORK_DIR="$NET" WIFI_INIT_CONF_JSON="$JSON_FILE" PATH="$BINDIR:$PATH" \
    bash "$WRITE_MAC" mlan1 02:00:00:00:00:e3 >/dev/null 2>&1 7>&-
  rc=$?
  assert_eq "T32 free lock: write_mac succeeds" "0" "$rc"
  assert_eq "T32 free lock: JSON base written" "02:00:00:00:00:e3" \
    "$(jq -r '.mac.mlan1.base' "$JSON_FILE" 2>/dev/null)"
  assert_eq "T32 free lock: .link written" "02:00:00:00:00:e3" "$(macof "$LF")"
else
  log_fail "T32 test could not take radio-json.lock"
fi
exec 7>&-

echo ""
echo "PASS: $PASS_COUNT"
echo "FAIL: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
