#!/bin/bash
# wifi.sh mode/bw/radio-apply/radio-discard/ip CLI 테스트 — mock mlanutl/wpa_cli/iw/systemctl
# 하드웨어 불필요. 실행: bash wifi_radio_test.sh
# (lib 순수 함수 테스트는 wifi_init_config_test.sh, 이 파일은 CLI 경로 커버)
set -u
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WIFI_SH="$SCRIPT_DIR/wifi.sh"
TD=$(mktemp -d)
kill_stub_daemons() {
  local p
  [ -f "$TD/daemon.pids" ] || return 0
  while read -r p; do kill "$p" 2>/dev/null; done < "$TD/daemon.pids"
}
trap 'kill_stub_daemons; rm -rf "$TD"' EXIT
STUB="$TD/bin"
export STATE_DIR="$TD/state"
export CALL_LOG="$TD/calls.log"
export WIFI_RUN_DIR="$TD/run"
# radio stage 를 이 실행의 디렉터리에 둔다. 공유 /tmp/.radio_pending_* 는 다른 실행·보드의
# staged 값이라 만들거나 지우지 않는다(#543).
export WIFI_RADIO_PENDING_DIR="$TD/pending"
PD="$WIFI_RADIO_PENDING_DIR"
# wpa_cli -a 데몬 스텁이 PID 를 남기는 곳(남은 데몬 확인·정리용, #513)
export DAEMON_PIDS="$TD/daemon.pids"
mkdir -p "$STUB" "$STATE_DIR" "$PD"
# 11axcfg GET 기본 레코드(2026-11-28 보드 1 실측, 5 GHz, PHY byte0 0x04 = 40/80 MHz) — #510
export HE_ORIG='02 ff 00 19 00 23 03 08 00 02 00 00 04 30 72 c9 fd 01 a0 0a 00 3d 00 f0 ff f0 ff a1 ff 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00'

# ---- stubs ----
# logger: 경고 문구를 시험이 확인할 수 있게 $STATE_DIR/logger.log 에 남긴다(#510).
cat > "$STUB/logger" <<'EOF'
#!/bin/bash
echo "logger $*" >> "$STATE_DIR/logger.log"
EOF
chmod +x "$STUB/logger"
cat > "$STUB/mlanutl" <<'EOF'
#!/bin/bash
echo "mlanutl $*" >> "$CALL_LOG"
case "${2:-}" in
  bandcfg)
    if [ -n "${3:-}" ]; then
      n=$(cat "$STATE_DIR/bandcfg_fail" 2>/dev/null || echo 0)
      if [ "$n" -gt 0 ]; then echo $((n-1)) > "$STATE_DIR/bandcfg_fail"; exit 1; fi
      # bandcfg_fail_from=N: N 번째 SET 부터 실패하고 원인을 stderr 로 낸다(#516 롤백 로그 시험).
      c=$(( $(cat "$STATE_DIR/bandcfg_set_count" 2>/dev/null || echo 0) + 1 )); echo "$c" > "$STATE_DIR/bandcfg_set_count"
      if [ -f "$STATE_DIR/bandcfg_fail_from" ] && [ "$c" -ge "$(cat "$STATE_DIR/bandcfg_fail_from")" ]; then
        echo "ERR: stub bandcfg rejected (connected)" >&2; exit 1
      fi
      exit 0
    fi
    [ -f "$STATE_DIR/bandcfg_get_fail" ] && exit 1
    echo "Band Configuration:"; echo "  Infra Band: 0x35f ( B G A GN AN AAC GAX AAX )"; exit 0 ;;
  htcapinfo)
    if [ $# -eq 2 ]; then
      echo "HT cap info: "
      echo "    BG band:  0x05c20000"
      echo "     A band:  0x05c20000"
      exit 0
    fi
    [ -f "$STATE_DIR/htcap_fail" ] && exit 1
    exit 0 ;;
  vhtcfg)
    if [ $# -eq 4 ]; then
      [ -f "$STATE_DIR/vht_get_empty" ] && exit 0
      echo "11AC VHT Configuration: "
      echo "Band: 5G"
      echo "    BW config: Follow BW in VHT Capabilities"
      echo "    VHT Capabilities Info: 0x339b79f2"
      exit 0
    fi
    [ -f "$STATE_DIR/vht_fail" ] && exit 1
    exit 0 ;;
  htstreamcfg)
    if [ -f "$STATE_DIR/htstream_1x1" ]; then echo "HT stream is in 1x1 mode"; else echo "HT stream is in 2x2 mode"; fi
    exit 0 ;;
  11axcmd)
    [ -f "$STATE_DIR/omi_fail" ] && exit 1
    exit 0 ;;
  getdatarate)
    echo "Data Rate:"
    echo "  TX: "
    echo "    Type: $(cat "$STATE_DIR/datarate_type" 2>/dev/null || echo HE)"
    exit 0 ;;
  11axcfg)
    # GET: 헤더 + 16바이트씩. SET: conf 의 [Band]·[HECap] 바이트를 55바이트로 채워 저장.
    [ -f "$STATE_DIR/he" ] || echo "$HE_ORIG" > "$STATE_DIR/he"
    if [ $# -eq 2 ]; then
      # he_get_fail_after_sets: SET 이 그 횟수 이상 있은 뒤의 GET 은 못 읽는다(롤백 '확인 불가' 시험, #513).
      if [ -f "$STATE_DIR/he_get_fail_after_sets" ] && \
         [ "$(cat "$STATE_DIR/he_set_count" 2>/dev/null || echo 0)" -ge "$(cat "$STATE_DIR/he_get_fail_after_sets")" ]; then
        exit 1
      fi
      echo "11axcfg: len=55"
      awk '{for (i = 1; i <= NF; i++) printf "%s%s", $i, (i % 16 == 0 || i == NF) ? "\n" : " "}' "$STATE_DIR/he"
      exit 0
    fi
    [ -f "$STATE_DIR/he_set_fail" ] && exit 1
    echo $(( $(cat "$STATE_DIR/he_set_count" 2>/dev/null || echo 0) + 1 )) > "$STATE_DIR/he_set_count"
    # he_set_ignore_after_first: 첫 SET 뒤의 SET 은 rc 0 이지만 반영하지 않는다(복원 확인 시험, #510).
    if [ -f "$STATE_DIR/he_set_ignore_after_first" ] && [ -f "$STATE_DIR/he_set_done" ]; then exit 0; fi
    touch "$STATE_DIR/he_set_done"
    awk '/^\[Band\]/ {s = 1; next} /^\[\/Band\]/ {s = 0; next} /^\[HECap\]/ {s = 1; next} /^\[\/HECap\]/ {s = 0; next}
         s && !/^#/ {for (i = 1; i <= NF; i++) t[n++] = $i}
         END {while (n < 55) t[n++] = "00"; for (i = 0; i < 55; i++) printf "%s%s", t[i], (i < 54) ? " " : "\n"}' "$3" > "$STATE_DIR/he.new" \
      && mv "$STATE_DIR/he.new" "$STATE_DIR/he"
    exit 0 ;;
  httxcfg)
    # 상태 "BG A"(기본 0x63 두 대역). GET 은 실기 형식(2026-12-02 보드 1), SET 은 대역 인자
    # (1=BG, 2=A, 없으면 둘 다) — #510
    [ -f "$STATE_DIR/httx" ] || echo "0x00000063 0x00000063" > "$STATE_DIR/httx"
    read -r bg a < "$STATE_DIR/httx"
    if [ $# -eq 2 ]; then
      printf 'HT Tx cfg: \n    BG band:  %s\n     A band:  %s\n' "$bg" "$a"; exit 0
    fi
    [ -f "$STATE_DIR/httx_set_fail" ] && exit 1
    case "${4:-}" in 1) bg=$3 ;; 2) a=$3 ;; *) bg=$3; a=$3 ;; esac
    echo "$bg $a" > "$STATE_DIR/httx"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF
cat > "$STUB/wpa_cli" <<'EOF'
#!/bin/bash
# --daemon: `wpa_cli -a <action> -B -P <pidfile>` 데몬 흉내(#513, tests/test_wifi_connect_cli.py 스텁과
# 같은 방식). $STATE_DIR/fire 가 생기면 action 에 CONNECTED(WPA_ID) 를 넘긴다.
if [ "${1:-}" = "--daemon" ]; then
  action="$2"; iface="$3"; pidfile="$4"
  echo "$$" > "$pidfile"
  echo "$$" >> "$DAEMON_PIDS"
  while [ -d "$STATE_DIR" ]; do
    if [ -f "$STATE_DIR/fire" ]; then
      id=$(cat "$STATE_DIR/fire"); rm -f "$STATE_DIR/fire"
      WPA_ID="$id" "$action" "$iface" CONNECTED
    fi
    sleep 0.05
  done
  exit 0
fi
echo "wpa_cli $*" >> "$CALL_LOG"
iface=""; action=""; pidfile=""; cmd=""; args=()
while [ $# -gt 0 ]; do
  case "$1" in
    -i) iface="$2"; shift ;;
    -a) action="$2"; shift ;;
    -P) pidfile="$2"; shift ;;
    -B) ;;
    *) if [ -z "$cmd" ]; then cmd="$1"; else args+=("$1"); fi ;;
  esac
  shift
done
if [ -n "$action" ]; then
  [ -f "$STATE_DIR/monitor_fail" ] && exit 1
  nohup "$0" --daemon "$action" "$iface" "$pidfile" >/dev/null 2>&1 &
  exit 0
fi
case "$cmd" in
  abort_scan)
    n=$(cat "$STATE_DIR/abort_ok_remaining" 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then
      echo $((n-1)) > "$STATE_DIR/abort_ok_remaining"
      echo OK
    else
      echo FAIL
    fi ;;
  disconnect)  if [ -f "$STATE_DIR/disc_fail" ]; then echo FAIL; else echo OK; fi ;;
  reconfigure) if [ -f "$STATE_DIR/reconf_fail" ]; then echo FAIL; else echo OK; fi ;;
  reconnect)   if [ -f "$STATE_DIR/reconn_fail" ]; then echo FAIL; else echo OK; fi ;;
  reassociate)
    if [ -f "$STATE_DIR/reassoc_fail" ]; then echo FAIL; exit 0; fi
    # 재결합 시점에 감시기가 이미 arm 돼 있었는지 남긴다(arm → 명령 순서, #513).
    if ls "$WIFI_RUN_DIR"/*.connect-monitor.*/armed >/dev/null 2>&1; then
      echo "armed-at-reassociate" >> "$CALL_LOG"
    fi
    # 기본은 재결합 성공 → CONNECTED(id 0). no_reassoc_event 면 이벤트가 없다(AP 가 freq_list 밖 등).
    if [ ! -f "$STATE_DIR/no_reassoc_event" ]; then
      echo 0 > "$STATE_DIR/fire.tmp" && mv -f "$STATE_DIR/fire.tmp" "$STATE_DIR/fire"
    fi
    echo OK ;;
  status)
    [ -f "$STATE_DIR/status_delay" ] && sleep "$(cat "$STATE_DIR/status_delay")"
    echo "wpa_state=$(cat "$STATE_DIR/wpa_state" 2>/dev/null || echo COMPLETED)"
    echo "freq=$(cat "$STATE_DIR/freq" 2>/dev/null || echo 5180)"
    echo "id=0" ;;
  dump)
    [ -f "$STATE_DIR/global_freq_list" ] && echo "freq_list=$(cat "$STATE_DIR/global_freq_list")" ;;
  get_network)
    if [ "${args[1]:-}" = freq_list ] && [ -f "$STATE_DIR/net_freq_list" ]; then
      cat "$STATE_DIR/net_freq_list"
    else
      echo FAIL
    fi ;;
esac
exit 0
EOF
cat > "$STUB/iw" <<'EOF'
#!/bin/bash
echo "iw $*" >> "$CALL_LOG"
echo "Connected to aa:bb:cc:dd:ee:ff (on mlan0)"
EOF
cat > "$STUB/systemctl" <<'EOF'
#!/bin/bash
echo "systemctl $*" >> "$STATE_DIR/ip_calls.log"
[ -f "$STATE_DIR/networkd_fail" ] && exit 1
exit 0
EOF
chmod +x "$STUB/mlanutl" "$STUB/wpa_cli" "$STUB/iw" "$STUB/systemctl"
export PATH="$STUB:$PATH"

PASS=0; FAIL=0
check() { # desc expected_rc actual_rc [extra_cond]
  local desc="$1" exp="$2" act="$3" cond="${4:-0}"
  if [ "$act" = "$exp" ] && [ "$cond" = "0" ]; then
    echo "PASS: $desc"; PASS=$((PASS+1))
  else
    echo "FAIL: $desc (exit=$act expected=$exp cond=$cond)"; FAIL=$((FAIL+1))
  fi
}
fresh_json() {
  export WIFI_INIT_CONF_JSON="$TD/conf.json"
  echo '{"mlan0":{},"mlan1":{},"global":{}}' > "$WIFI_INIT_CONF_JSON"
  rm -f "$STATE_DIR"/* "$CALL_LOG" "$PD"/.radio_pending_mlan0.* "$PD"/.radio_pending_mlan1.*
}

# T1: mode SET 정상
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1; rc=$?
v=$(cat "$PD/.radio_pending_mlan0.mode" 2>/dev/null)
j=$(jq -r '.mlan0.radio.mode // "none"' "$WIFI_INIT_CONF_JSON")
[ "$v" = "ac" ] && [ "$j" = "none" ]; check "T1 mode ac staged (not committed)" 0 "$rc" $?

# T2: mode 잘못된 값 → 2
fresh_json
bash "$WIFI_SH" 0 mode zz >/dev/null 2>&1; check "T2 mode invalid → 2" 2 $?

# T3: mlan1 + ax → 2
fresh_json
bash "$WIFI_SH" 1 mode ax >/dev/null 2>&1; check "T3 mlan1 ax → 2" 2 $?

# T4: bw SET 정상
fresh_json
bash "$WIFI_SH" 1 bw 40 >/dev/null 2>&1; rc=$?
v=$(cat "$PD/.radio_pending_mlan1.bw" 2>/dev/null)
[ "$v" = "40" ]; check "T4 bw 40 staged" 0 "$rc" $?

# T5: bw 잘못된 값 → 2
fresh_json
bash "$WIFI_SH" 0 bw 160 >/dev/null 2>&1; check "T5 bw invalid → 2" 2 $?

# T6: radio-apply 설정 없음 → 0
fresh_json
bash "$WIFI_SH" 0 radio-apply >/dev/null 2>&1; check "T6 nothing to apply → 0" 0 $?

# T7: bw 40 stage → bw-only 경로 (reassociate + cap 적용, OMI 없음)
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "htcapinfo 0x05c20000" "$CALL_LOG" && \
  grep -q "vhtcfg 2 2 0 0x339b79f2" "$CALL_LOG" && \
  grep -q "reassociate" "$CALL_LOG" && \
  ! grep -q "tx_omi" "$CALL_LOG" && \
  ! grep -q "disconnect" "$CALL_LOG" && \
  [ "$(jq -r '.mlan0.radio.bw' "$WIFI_INIT_CONF_JSON")" = "40" ] && \
  [ ! -f "$PD/.radio_pending_mlan0.bw" ]
check "T7 bw40 bw-only → reassoc+cap, no omi/disconnect" 0 "$rc" $?

# T8: 성공 경로 (mode ac + bw 40, bandcfg 2회 실패 후 성공)
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
echo 2 > "$STATE_DIR/bandcfg_fail"
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
grep -q "mlanutl mlan0 bandcfg 0x5F" "$CALL_LOG" && \
  grep -q "mlanutl mlan0 htcapinfo 0x05c20000" "$CALL_LOG" && \
  grep -q "mlanutl mlan0 vhtcfg 2 2 0 0x339b79f2" "$CALL_LOG" && \
  grep -q "wpa_cli -i mlan0 disconnect" "$CALL_LOG" && \
  grep -q "wpa_cli -i mlan0 reconnect" "$CALL_LOG"
check "T8 mode path (disconnect+bandcfg+cap+reconnect)" 0 "$rc" $?
n_bandcfg=$(grep -c "bandcfg 0x5F" "$CALL_LOG")
[ "$n_bandcfg" = "3" ]; check "T8b bandcfg retried 3 calls" 0 0 $?

# T9: bandcfg 영구 실패 → 4
fresh_json
bash "$WIFI_SH" 0 mode n >/dev/null 2>&1
echo 99 > "$STATE_DIR/bandcfg_fail"
bash "$WIFI_SH" 0 radio-apply 3 >/dev/null 2>&1; check "T9 bandcfg fail → 4" 4 $?

# T10: assoc 미완료 → 8
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
echo SCANNING > "$STATE_DIR/wpa_state"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 2 >/dev/null 2>&1; rc=$?
grep -q "bandcfg 0x35f" "$CALL_LOG" && \
  [ "$(jq -r '.mlan0.radio.mode // "none"' "$WIFI_INIT_CONF_JSON")" = "none" ] && \
  [ -f "$PD/.radio_pending_mlan0.mode" ]
check "T10 assoc timeout → 8 + rollback + no-commit" 8 "$rc" $?

# T11: wpa_cli disconnect 실패 → 7
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
touch "$STATE_DIR/disc_fail"
bash "$WIFI_SH" 0 radio-apply >/dev/null 2>&1; check "T11 disconnect fail → 7" 7 $?

# T12: bw 20 → htcapinfo 0x05c00000 + bwcfg 0
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "htcapinfo 0x05c00000" "$CALL_LOG" && grep -q "vhtcfg 2 2 0 " "$CALL_LOG"
check "T12 bw20 → htcap bit17 clear (0x05c00000)" 0 "$rc" $?

# T13: bw 80 + mode ax → bwcfg 1, exit 0
fresh_json
bash "$WIFI_SH" 0 mode ax >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 80 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "bandcfg 0x35F" "$CALL_LOG" && grep -q "vhtcfg 2 2 1 " "$CALL_LOG"
check "T13 ax+bw80 mode path ok" 0 "$rc" $?

# T14: timeout 인자 검증 → 2
fresh_json
bash "$WIFI_SH" 0 radio-apply abc >/dev/null 2>&1; check "T14 bad timeout → 2" 2 $?

# T15: vhtcfg SET 실패 → 6
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 80 >/dev/null 2>&1
touch "$STATE_DIR/vht_fail"
bash "$WIFI_SH" 0 radio-apply 3 >/dev/null 2>&1; check "T15 vhtcfg fail → 6" 6 $?

echo ""
echo "RESULT: PASS=$PASS FAIL=$FAIL"

# ===== 리뷰 수정 검증 추가 테스트 =====
# T16: JSON 파손 → radio-apply exit 9
fresh_json
echo '{"mlan0":' > "$WIFI_INIT_CONF_JSON"
bash "$WIFI_SH" 0 radio-apply >/dev/null 2>&1; check "T16 invalid JSON → 9" 9 $?

# T17: mlan1 + bw 20 (mode 미설정) → 게이트 제외, exit 0 + htcap bit17 clear
fresh_json
bash "$WIFI_SH" 1 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 1 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "mlanutl mlan1 htcapinfo 0x05c00000" "$CALL_LOG"
check "T17 mlan1 bw20 no-gate → 0" 0 "$rc" $?

# T18: reconfigure FAIL → exit 7 + rollback reconnect 시도
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
touch "$STATE_DIR/reconf_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "bandcfg 0x35f" "$CALL_LOG" && grep -q "reassociate" "$CALL_LOG"
check "T18 reconfigure FAIL → 7 + rollback(reassoc)" 7 "$rc" $?

# T19: STANDARD=n + mode ac → 경고 출력하되 persist 성공(exit 0)
fresh_json
jq '.mlan0.STANDARD = "n"' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
out=$(bash "$WIFI_SH" 0 mode ac 2>&1); rc=$?
echo "$out" | grep -q "Warning: STANDARD=n"
check "T19 STANDARD conflict warning" 0 "$rc" $?

# T19b: iface STANDARD="" 는 global 로 넘어간다(#516) — 사전 경고와 Effective STANDARD 표시
fresh_json
jq '.mlan0.STANDARD = "" | .global.STANDARD = "ac"' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
out=$(bash "$WIFI_SH" 0 mode ax 2>&1); rc=$?
echo "$out" | grep -q "Warning: STANDARD=ac caps FW capability below mode=ax"
check "T19b empty iface STANDARD falls through to global (warning)" 0 "$rc" $?
out=$(bash "$WIFI_SH" 0 mode get 2>&1)
echo "$out" | sed -n '/Effective STANDARD/{n;p}' | grep -qx "ac"
check "T19b empty iface STANDARD falls through to global (display)" 0 0 $?

# T20: 대문자 입력 정규화 (bw AUTO)
fresh_json
bash "$WIFI_SH" 0 bw AUTO >/dev/null 2>&1; rc=$?
v=$(cat "$PD/.radio_pending_mlan0.bw" 2>/dev/null)
[ "$v" = "auto" ]; check "T20 bw AUTO → auto staged" 0 "$rc" $?

# T21: mode GET 대문자 → GET 동작 (exit 0, 저장 없음)
fresh_json
bash "$WIFI_SH" 0 mode GET >/dev/null 2>&1; rc=$?
[ ! -f "$PD/.radio_pending_mlan0.mode" ]; check "T21 mode GET uppercase" 0 "$rc" $?

# T22: standard 하향 시 radio.mode 초과 경고
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
out=$(bash "$WIFI_SH" 0 standard n 2>&1); rc=$?
echo "$out" | grep -q "Warning: persisted radio.mode=ac"
check "T22 standard downgrade warning" 0 "$rc" $?

echo ""
echo "FINAL: PASS=$PASS FAIL=$FAIL"

# T23: STANDARD=ac(11ax 비활성) + bw 40 (mode 미설정) → 게이트 제외, exit 0
fresh_json
jq '.mlan0.STANDARD = "ac"' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "mlanutl mlan0 htcapinfo 0x05c20000" "$CALL_LOG" && grep -q "reassociate" "$CALL_LOG"
check "T23 STANDARD=ac + bw40 → 0 (cap+reassoc)" 0 "$rc" $?

# T24: STANDARD 없음 + bw 40 → OMI 경로 exit 0
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "htcapinfo 0x05c20000" "$CALL_LOG" && grep -q "vhtcfg 2 2 0 " "$CALL_LOG" && grep -q "reassociate" "$CALL_LOG"
check "T24 no-STANDARD + bw40 → 0 (cap+reassoc)" 0 "$rc" $?

echo ""
echo "FINAL2: PASS=$PASS FAIL=$FAIL"

# T25: vhtcfg GET 빈값 + bw 40 (VHT 불필요) → skip + exit 0
fresh_json
bash "$WIFI_SH" 0 mode n >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
touch "$STATE_DIR/vht_get_empty"
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
! grep -q "vhtcfg 2 2 0 0x" "$CALL_LOG" && echo "$out" | grep -q "vhtcfg skipped"
check "T25 vht GET empty + bw40 → 0 (skip)" 0 "$rc" $?

# T26: vhtcfg GET 빈값 + bw 80 (VHT 필수) → exit 6
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 80 >/dev/null 2>&1
touch "$STATE_DIR/vht_get_empty"
bash "$WIFI_SH" 0 radio-apply 3 >/dev/null 2>&1; check "T26 vht GET empty + bw80 → 6" 6 $?

echo ""
echo "FINAL3: PASS=$PASS FAIL=$FAIL"

# ===== freq↔mode 교차 검증 가드 테스트 =====
export WPA_CONF_DIR=$TD/wpa
mkdir -p "$WPA_CONF_DIR"
mkconf() {
  cat > "$WPA_CONF_DIR/wpa_supplicant-mlan0.conf" <<EOC
network={
    ssid="test"
    freq_list=$1
}
EOC
}

# T27: mode g + 5G 전용 freq → exit 11 (disconnect 호출 전 거부)
fresh_json
bash "$WIFI_SH" 0 mode g >/dev/null 2>&1
mkconf "5180 5200"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
! grep -q "disconnect" "$CALL_LOG"
check "T27 g+5G-only freq → 11 (no disconnect)" 11 "$rc" $?

# T28: mode g + 2G/5G 혼합 → Notice + exit 0
fresh_json
bash "$WIFI_SH" 0 mode g >/dev/null 2>&1
mkconf "2412 5180"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
echo "$out" | grep -q "Notice: mode=g"
check "T28 g+mixed freq → 0 + notice" 0 "$rc" $?

# T29: mode g + 2.4G 전용 → 정상 적용 (bandcfg 0x3)
fresh_json
bash "$WIFI_SH" 0 mode g >/dev/null 2>&1
mkconf "2412 2437"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "bandcfg 0x3" "$CALL_LOG"
check "T29 g+2.4G freq → 0 (bandcfg 0x3)" 0 "$rc" $?

# T30: mode b persist 시 5G 전용 conf 경고 (exit 0 유지)
fresh_json
mkconf "5180"
out=$(bash "$WIFI_SH" 0 mode b 2>&1); rc=$?
echo "$out" | grep -q "radio-apply will be rejected"
check "T30 mode b persist warning" 0 "$rc" $?

echo ""
echo "FINAL4: PASS=$PASS FAIL=$FAIL"

# ===== staged-commit 트랜잭션 테스트 =====
# T35: radio-discard — staged 제거
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
bash "$WIFI_SH" 0 radio-discard >/dev/null 2>&1; rc=$?
[ ! -f "$PD/.radio_pending_mlan0.mode" ] && [ ! -f "$PD/.radio_pending_mlan0.bw" ]
check "T35 radio-discard clears staged" 0 "$rc" $?

# T36: staged가 committed를 override + 성공 시 commit 갱신
fresh_json
jq '.mlan0.radio.mode = "n"' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "bandcfg 0x5F" "$CALL_LOG" && \
  [ "$(jq -r '.mlan0.radio.mode' "$WIFI_INIT_CONF_JSON")" = "ac" ] && \
  [ ! -f "$PD/.radio_pending_mlan0.mode" ]
check "T36 staged overrides committed + commit" 0 "$rc" $?

# T38: committed만 있고 staged 없음 → 재적용 동작 (commit 변화 없음)
fresh_json
jq '.mlan0.radio.bw = "80"' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "vhtcfg 2 2 1 " "$CALL_LOG"
check "T38 committed-only reapply" 0 "$rc" $?

echo ""
echo "FINAL6: PASS=$PASS FAIL=$FAIL"

# T39: reconnect 실패 → exit 7 + 롤백 (스냅샷 복원 호출 확인)
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
touch "$STATE_DIR/reconn_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "bandcfg 0x35f" "$CALL_LOG" && [ -f "$PD/.radio_pending_mlan0.mode" ]
check "T39 reconnect fail → 7 + rollback" 7 "$rc" $?

# ===== 재설계(reassoc/default) 테스트 =====
# T40: bw-only reassociate 실패 → exit 7 + rollback
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
touch "$STATE_DIR/reassoc_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
! grep -q "disconnect" "$CALL_LOG" && [ -f "$PD/.radio_pending_mlan0.bw" ]
check "T40 bw-only reassoc fail → 7 + staged kept" 7 "$rc" $?

# T41: bw default → cap 80 적용 + reassoc + radio.bw 삭제(commit 아님)
fresh_json
jq '.mlan0.radio.bw = "40"' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
bash "$WIFI_SH" 0 bw default >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "htcapinfo 0x05c20000" "$CALL_LOG" && grep -q "vhtcfg 2 2 1 " "$CALL_LOG" && \
  grep -q "reassociate" "$CALL_LOG" && \
  [ "$(jq -r '.mlan0.radio.bw // "DELETED"' "$WIFI_INIT_CONF_JSON")" = "DELETED" ]
check "T41 bw default → cap80+reassoc+radio.bw deleted" 0 "$rc" $?

# T42: bw default 입력 검증 (stage 성공)
fresh_json
bash "$WIFI_SH" 0 bw default >/dev/null 2>&1; rc=$?
[ "$(cat "$PD/.radio_pending_mlan0.bw" 2>/dev/null)" = "default" ]
check "T42 bw default staged" 0 "$rc" $?

# T43: mode+bw 동시 stage → mode 경로(disconnect), bw도 cap 적용
fresh_json
bash "$WIFI_SH" 0 mode ax >/dev/null 2>&1
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "disconnect" "$CALL_LOG" && grep -q "bandcfg 0x35F" "$CALL_LOG" && \
  grep -q "htcapinfo 0x05c00000" "$CALL_LOG" && \
  [ "$(jq -r '.mlan0.radio.mode' "$WIFI_INIT_CONF_JSON")" = "ax" ] && \
  [ "$(jq -r '.mlan0.radio.bw' "$WIFI_INIT_CONF_JSON")" = "20" ]
check "T43 mode+bw → mode path, both committed" 0 "$rc" $?

# T44: committed mode가 라이브와 다름(부팅 skip 복구) → bandcfg 재적용 (mode 경로)
# stub bandcfg GET은 0x35f(=ax) 반환. committed mode=ac(0x5F)면 라이브와 달라 APPLY_MODE 승격.
fresh_json
jq '.mlan0.radio.mode = "ac"' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "disconnect" "$CALL_LOG" && grep -q "bandcfg 0x5F" "$CALL_LOG"
check "T44 committed mode != live → bandcfg reapply" 0 "$rc" $?

# T45: committed mode가 라이브와 같음 → bandcfg 생략 (no disconnect)
# stub bandcfg GET=0x35f(ax). committed mode=ax(0x35F) → normalize 일치 → bw-only.
fresh_json
jq '.mlan0.radio = {"mode":"ax","bw":"40"}' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
! grep -q "disconnect" "$CALL_LOG" && grep -q "reassociate" "$CALL_LOG" && grep -q "htcapinfo 0x05c20000" "$CALL_LOG"
check "T45 committed mode == live → bw-only reassoc" 0 "$rc" $?

# T46: committed mode 라이브 일치 + bw 없음 → nothing-to-apply, reassoc 없음
fresh_json
jq '.mlan0.radio = {"mode":"ax"}' "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
echo "$out" | grep -q "nothing to apply" && ! grep -q "reassociate" "$CALL_LOG" && ! grep -q "disconnect" "$CALL_LOG"
check "T46 mode live + no bw → nothing-to-apply (no reassoc)" 0 "$rc" $?

# T47: wifi ip get (apply 아님) → usage exit, systemctl 미호출
fresh_json
rm -f "$STATE_DIR/ip_calls.log"
bash "$WIFI_SH" ip get >/dev/null 2>&1; rc=$?
[ ! -f "$STATE_DIR/ip_calls.log" ] || ! grep -q "systemctl" "$STATE_DIR/ip_calls.log"
[ "$rc" != "0" ] && check "T47 ip get → non-zero (usage), no systemctl" "$rc" "$rc" $? || check "T47 ip get → non-zero" 1 "$rc" 1

# T48: wifi ip apply → systemctl restart systemd-networkd 호출 + exit 0
fresh_json
rm -f "$STATE_DIR/ip_calls.log" "$STATE_DIR/networkd_fail"
bash "$WIFI_SH" ip apply >/dev/null 2>&1; rc=$?
grep -q "systemctl restart systemd-networkd" "$STATE_DIR/ip_calls.log" 2>/dev/null
check "T48 ip apply → systemctl restart + exit 0" 0 "$rc" $?

# T49: ip apply + networkd restart 실패 → exit 1
fresh_json
rm -f "$STATE_DIR/ip_calls.log"
touch "$STATE_DIR/networkd_fail"
bash "$WIFI_SH" ip apply >/dev/null 2>&1; check "T49 ip apply networkd fail → 1" 1 $?

# T50: 외부 scan/connect가 transition lock을 소유하면 radio-apply는 live FW/WPA를
# 건드리기 전에 fail-closed 해야 한다.
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
export WIFI_RUN_DIR="$TD/run"
export WIFI_SCAN_TRANSITION_LOCK_TIMEOUT=0
mkdir -p "$WIFI_RUN_DIR"
flock "$WIFI_RUN_DIR/mlan0.scan-transition.lock" -c 'sleep 10' &
_holder=$!
sleep 0.1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
kill "$_holder" 2>/dev/null || true
wait "$_holder" 2>/dev/null || true
[ "$rc" -ne 0 ] && [ ! -s "$CALL_LOG" ]
check "T50 held transition lock blocks radio-apply before live calls" "$rc" "$rc" $?
unset WIFI_SCAN_TRANSITION_LOCK_TIMEOUT

# T51: FD7 직전에 시작돼 비동기로 남은 native scan은 OK→FAIL quiesce 뒤에만
# radio live transaction을 시작한다.
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
echo 1 > "$STATE_DIR/abort_ok_remaining"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
[ "$(grep -c 'abort_scan' "$CALL_LOG")" -eq 2 ]
_abort_line=$(grep -n 'abort_scan' "$CALL_LOG" | tail -1 | cut -d: -f1)
_live_line=$(grep -nE 'mlanutl mlan0 (bandcfg|htcapinfo)|wpa_cli -i mlan0 (disconnect|reassociate)' "$CALL_LOG" | head -1 | cut -d: -f1)
[ -n "$_abort_line" ] && [ -n "$_live_line" ] && [ "$_abort_line" -lt "$_live_line" ]
check "T51 radio-apply quiesces native scan before live calls" 0 "$rc" $?

# ===== #510: ax 에서 bw 20 이 HE 5 GHz 폭 비트(PHY byte0 B2)도 내린다 =====
he_b0() { awk '{print $13}' "$STATE_DIR/he" 2>/dev/null; }
json_edit() { jq "$1" "$WIFI_INIT_CONF_JSON" > "$WIFI_INIT_CONF_JSON.t" && mv "$WIFI_INIT_CONF_JSON.t" "$WIFI_INIT_CONF_JSON"; }

# T52: STANDARD ax + bw 20 → B2 해제, MCS 맵 보존
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "mlanutl mlan0 11axcfg /" "$CALL_LOG" && [ "$(he_b0)" = "00" ] && \
  [ "$(awk '{print $24 $25 $26 $27}' "$STATE_DIR/he")" = "f0fff0ff" ]
check "T52 ax bw20 → HE B2 cleared, MCS map kept" 0 "$rc" $?

# T53: bw default → B2 원래 값(1) + radio.bw 삭제
fresh_json
json_edit '.mlan0.STANDARD = "ax" | .mlan0.radio.bw = "20"'
printf '%s\n' "$HE_ORIG" | awk '{$13 = "00"; print}' > "$STATE_DIR/he"
bash "$WIFI_SH" 0 bw default >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
[ "$(he_b0)" = "04" ] && [ "$(jq -r '.mlan0.radio.bw // "DELETED"' "$WIFI_INIT_CONF_JSON")" = "DELETED" ]
check "T53 bw default → HE B2 restored" 0 "$rc" $?

# T54: STANDARD ac(11ax 비활성) → 11axcfg 를 부르지 않는다
fresh_json
json_edit '.mlan0.STANDARD = "ac"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
! grep -q "11axcfg" "$CALL_LOG"
check "T54 STANDARD ac → no 11axcfg" 0 "$rc" $?

# T55: reassociate 실패 → exit 7 + 적용 전 HE 레코드 전체 복원
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
touch "$STATE_DIR/reassoc_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
[ "$(cat "$STATE_DIR/he")" = "$HE_ORIG" ] && [ "$(grep -c 'mlanutl mlan0 11axcfg /' "$CALL_LOG")" -ge 2 ]
check "T55 reassoc fail → 7 + HE record restored" 7 "$rc" $?

# T56: HE SET 실패 → exit 12 + 롤백(htcapinfo 복원, staged 보존)
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
touch "$STATE_DIR/he_set_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "htcapinfo 0x05c20000 1" "$CALL_LOG" && [ "$(cat "$STATE_DIR/he")" = "$HE_ORIG" ] && [ -f "$PD/.radio_pending_mlan0.bw" ]
check "T56 HE SET fail → 12 + rollback" 12 "$rc" $?

# T57: mlan1 + bw 20 → 11axcfg 를 부르지 않는다(mlan1 은 ax 미지원)
fresh_json
bash "$WIFI_SH" 1 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 1 radio-apply 5 >/dev/null 2>&1; rc=$?
! grep -q "11axcfg" "$CALL_LOG"
check "T57 mlan1 bw20 → no 11axcfg" 0 "$rc" $?

# T58: ax bw 20 인데 HE 레코드를 못 읽으면(결합 전 빈 HE TLV 등) HT·VHT 만 적용 — rc 0, 출력·로그 경고(#510 A-R1-001)
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
printf '%s\n' "$HE_ORIG" | awk '{for (i = 4; i <= NF; i++) $i = "00"; print}' > "$STATE_DIR/he"
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
printf '%s\n' "$out" | grep -q '11axcfg unreadable' && grep -q 'htcapinfo 0x05c00000' "$CALL_LOG" \
  && ! grep -q 'mlanutl mlan0 11axcfg /' "$CALL_LOG" && grep -q 'warning.*11axcfg HE capability unreadable' "$STATE_DIR/logger.log"
check "T58 ax bw20 + unreadable HE record → 0, HT/VHT applied, warning" 0 "$rc" $?

# T59: 롤백 때 HE 복원 SET 이 반영되지 않으면(다시 읽은 B2 불일치) 경고 — 종료 코드는 원래 실패(7) 그대로(#510 A-R1-001)
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
touch "$STATE_DIR/reassoc_fail" "$STATE_DIR/he_set_ignore_after_first"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -qF '11axcfg (HE capability) restore failed' "$STATE_DIR/logger.log" && [ "$(awk '{print $13}' "$STATE_DIR/he")" = 00 ]
check "T59 rollback HE restore not reflected → warning, 7" 7 "$rc" $?

# ===== #513: bw-only 성공은 reassociate 뒤 새 결합 이벤트(CONNECTED)로 확인한다 =====
# 데몬은 TERM 뒤 비동기로 끝나므로 잠깐 기다린다. 끝났지만 회수되지 않은 좀비(Z)는 남은 데몬이 아니다 —
# 고아를 회수하지 않는 부모 아래에서 돌면 kill -0 이 좀비에도 성공해 정상 정리를 실패로 오인한다.
pid_running() {
  local st
  [ -r "/proc/$1/stat" ] || return 1
  st=$(sed -E 's/^.*\) ([A-Za-z]).*$/\1/' "/proc/$1/stat" 2>/dev/null)
  [ -n "$st" ] && [ "$st" != Z ] && [ "$st" != X ]
}
no_stray_daemon() {
  local i p alive
  for i in 1 2 3 4 5 6 7 8 9 10; do
    alive=0
    if [ -f "$DAEMON_PIDS" ]; then
      while read -r p; do pid_running "$p" && alive=1; done < "$DAEMON_PIDS"
    fi
    [ "$alive" = 0 ] && return 0
    sleep 0.1
  done
  return 1
}

# T60: 이미 COMPLETED 인데 reassociate 뒤 CONNECTED 가 없으면(재결합 없음) 성공이 아니다
#      → 8, 미저장, staged 유지, 능력 롤백, 데몬 남지 않음
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
touch "$STATE_DIR/no_reassoc_event"
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 2 2>&1); rc=$?
[ "$(jq -r '.mlan0.radio.bw // "none"' "$WIFI_INIT_CONF_JSON")" = "none" ] && \
  [ -f "$PD/.radio_pending_mlan0.bw" ] && \
  grep -q "mlanutl mlan0 htcapinfo 0x05c20000 1" "$CALL_LOG" && \
  [ "$(grep -c "wpa_cli -i mlan0 reassociate" "$CALL_LOG")" = 2 ] && \
  printf '%s' "$out" | grep -q "no new association" && \
  no_stray_daemon
# reassociate 2회 = 적용 + 롤백. 롤백의 wpa_cli 가 지난 대기 마감에 막히면 1회가 된다.
check "T60 COMPLETED + no reassoc event → 8, no commit, rollback (reassociate again)" 8 "$rc" $?

# T61: 정상 재결합(CONNECTED 도착) → 0 + commit. 감시기는 reassociate 전에 붙고 arm 돼 있어야 하며
#      끝나면 데몬이 남지 않는다
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
mon_line=$(grep -n -- "wpa_cli -i mlan0 -a " "$CALL_LOG" | head -1 | cut -d: -f1)
re_line=$(grep -n "wpa_cli -i mlan0 reassociate" "$CALL_LOG" | head -1 | cut -d: -f1)
[ -n "$mon_line" ] && [ -n "$re_line" ] && [ "$mon_line" -lt "$re_line" ] && \
  grep -q "armed-at-reassociate" "$CALL_LOG" && \
  [ "$(jq -r '.mlan0.radio.bw' "$WIFI_INIT_CONF_JSON")" = "40" ] && \
  no_stray_daemon
check "T61 reassoc event → 0 + commit, monitor armed before reassociate, no stray daemon" 0 "$rc" $?

# T62: 재결합이 없고 현재 freq 가 freq_list 밖이면 원인을 출력과 로그로 알린다
fresh_json
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
touch "$STATE_DIR/no_reassoc_event"
echo 5240 > "$STATE_DIR/freq"; echo 5180 > "$STATE_DIR/global_freq_list"
out=$(bash "$WIFI_SH" 0 radio-apply 2 2>&1); rc=$?
printf '%s' "$out" | grep -q "5240 is outside freq_list" && \
  grep -q "outside freq_list" "$STATE_DIR/logger.log"
check "T62 no reassoc + freq outside freq_list → 8 + cause shown/logged" 8 "$rc" $?

# T63: 결합 대기는 실제 시간으로 끝난다 — status 응답이 0.5 s 씩 걸리면 timeout 2 s 안에 물을 수 있는 것은
#      많아야 4번이다. 횟수로 세면 20번 묻는다. 걸린 시간은 PC 부하에 따라 달라져 판정에 쓰지 않는다.
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
echo SCANNING > "$STATE_DIR/wpa_state"; echo 0.5 > "$STATE_DIR/status_delay"
touch "$STATE_DIR/no_reassoc_event"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 2 >/dev/null 2>&1; rc=$?
# 첫 reassociate(적용)와 둘째 reassociate(롤백) 사이의 status 만 센다.
polls=$(awk '/^wpa_cli -i mlan0 reassociate/ { n++ } n == 1 && /^wpa_cli -i mlan0 status/ { c++ } END { print c + 0 }' "$CALL_LOG")
[ "$polls" -ge 1 ] && [ "$polls" -le 4 ]
check "T63 wall-clock deadline with slow status → 8 after at most 4 polls (polled ${polls})" 8 "$rc" $?

# T64: 결합이 진행 중(ASSOCIATING)이면 능력을 바꾸지 않고 기다린다 — 끝까지 안정되지 않으면 적용 없이 8
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
echo ASSOCIATING > "$STATE_DIR/wpa_state"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 2 >/dev/null 2>&1; rc=$?
! grep -q "mlanutl mlan0 htcapinfo 0x05c20000$" "$CALL_LOG" && \
  ! grep -q "reassociate" "$CALL_LOG" && \
  [ -f "$PD/.radio_pending_mlan0.bw" ]
check "T64 association in progress → 8, no cap change, no reassociate" 8 "$rc" $?

# T65: 연결 안 된 상태(SCANNING)에서 결합이 안 되면 지금처럼 8, 롤백, 미저장, staged 유지(보존 시험)
fresh_json
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
echo SCANNING > "$STATE_DIR/wpa_state"; touch "$STATE_DIR/no_reassoc_event"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 2 >/dev/null 2>&1; rc=$?
grep -q "mlanutl mlan0 htcapinfo 0x05c20000 1" "$CALL_LOG" && \
  [ "$(jq -r '.mlan0.radio.bw // "none"' "$WIFI_INIT_CONF_JSON")" = "none" ] && \
  [ -f "$PD/.radio_pending_mlan0.bw" ] && \
  no_stray_daemon
check "T65 not connected → 8 + rollback + no commit (preserved)" 8 "$rc" $?

# T66: 이벤트 감시기를 붙이지 못하면 reassociate 하지 않고 7 + 롤백, staged 유지
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
touch "$STATE_DIR/monitor_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 2 >/dev/null 2>&1; rc=$?
! grep -q "wpa_cli -i mlan0 reassociate" "$CALL_LOG" || \
  [ "$(grep -c "wpa_cli -i mlan0 reassociate" "$CALL_LOG")" = 1 ]
cond1=$?
grep -q "mlanutl mlan0 htcapinfo 0x05c20000 1" "$CALL_LOG" && [ -f "$PD/.radio_pending_mlan0.bw" ] && [ "$cond1" = 0 ]
check "T66 monitor attach fail → 7 + rollback, staged kept" 7 "$rc" $?

# T67: 롤백 때 HE 복원 SET 뒤 GET 을 못 읽으면 '확인 불가' 경고만 남긴다 — '복원 실패' 로 떨어지지 않는다
#      (#513 완료 조건: 그 분기를 지우면 이 시험이 실패해야 한다). SET 1회째 = 적용, 2회째 = 롤백 복원.
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
touch "$STATE_DIR/reassoc_fail"
echo 2 > "$STATE_DIR/he_get_fail_after_sets"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
[ "$(cat "$STATE_DIR/he_set_count" 2>/dev/null)" = 2 ] && \
  grep -qF '11axcfg (HE capability) restore unverified' "$STATE_DIR/logger.log" && \
  ! grep -qF '11axcfg (HE capability) restore failed' "$STATE_DIR/logger.log"
check "T67 rollback HE restore GET unreadable → 'unverified' warning (not 'failed'), 7" 7 "$rc" $?

# T68: 결합이 끝까지 진행 중인데 마지막 status 가 마감에 잘려 빈 응답이 되어도 '진행 중 아님'으로 보지 않는다
#      — 능력을 바꾸지 않고 8 (A-R1-001). status 1.2 s, 마감 2 s 면 두 번째 status 가 timeout 에 잘린다.
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
echo ASSOCIATING > "$STATE_DIR/wpa_state"; echo 1.2 > "$STATE_DIR/status_delay"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 2 >/dev/null 2>&1; rc=$?
! grep -q "mlanutl mlan0 htcapinfo 0x05c20000$" "$CALL_LOG" && \
  ! grep -q "reassociate" "$CALL_LOG" && \
  [ -f "$PD/.radio_pending_mlan0.bw" ]
check "T68 association in progress + deadline-cut empty status → 8, no cap change, no reassociate" 8 "$rc" $?

# T69: 데몬 잔존 검사는 끝났지만 회수되지 않은 좀비를 남은 데몬으로 세지 않는다
#      (고아를 회수하지 않는 부모 아래에서 돌면 스텁 데몬이 좀비로 남는다).
saved_pids="$DAEMON_PIDS"
export DAEMON_PIDS="$TD/zombie.pids"
( sleep 0.1 & echo $! > "$TD/zombie.pid"; exec sleep 3 ) &
zparent=$!
sleep 0.5
zpid=$(cat "$TD/zombie.pid" 2>/dev/null)
echo "$zpid" > "$DAEMON_PIDS"
zstate=$(sed -E 's/^.*\) ([A-Za-z]).*$/\1/' "/proc/$zpid/stat" 2>/dev/null)
no_stray_daemon; zrc=$?
kill "$zparent" 2>/dev/null; wait "$zparent" 2>/dev/null
export DAEMON_PIDS="$saved_pids"
[ "$zstate" = Z ]
check "T69 no_stray_daemon ignores an exited-but-unreaped zombie (state=${zstate:-none})" 0 "$zrc" $?

# T70·T71(#507): radio JSON 잠금 — 다른 트랜잭션이 잡고 있으면 busy, 잠금 파일을 열 수 없으면
# 원인을 알린다. 둘 다 live 호출 전에 exit 9 로 멈춘다.
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
mkdir -p "$WIFI_RUN_DIR"
flock "$WIFI_RUN_DIR/radio-json.lock" -c 'sleep 10' &
_holder=$!
sleep 0.1
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
kill "$_holder" 2>/dev/null || true
wait "$_holder" 2>/dev/null || true
printf '%s\n' "$out" | grep -qx 'Error: radio JSON transaction busy' && [ ! -s "$CALL_LOG" ]
check "T70 held radio JSON lock → 9 busy before live calls" 9 "$rc" $?
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
rm -f "$WIFI_RUN_DIR/radio-json.lock"
mkdir -p "$WIFI_RUN_DIR/radio-json.lock"
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
rmdir "$WIFI_RUN_DIR/radio-json.lock"
printf '%s\n' "$out" | grep -qx "Error: radio JSON lock unavailable (cannot open $WIFI_RUN_DIR/radio-json.lock)" \
  && ! printf '%s\n' "$out" | grep -q 'transaction busy' && [ ! -s "$CALL_LOG" ]
check "T71 unopenable radio JSON lock → 9 with the cause, not busy" 9 "$rc" $?

# T72: bw-only 롤백은 바꾸지 않은 bandcfg 를 다시 SET 하지 않는다(#516) — 연결 중 SET 은 드라이버가
#      거부해(woal_setget_priv_bandcfg -EOPNOTSUPP) 거짓 'restore failed' 경고만 남겼다. htcapinfo 는 복원한다.
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
touch "$STATE_DIR/reassoc_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "mlanutl mlan0 htcapinfo 0x05c20000 1" "$CALL_LOG" && \
  ! grep -qE '^mlanutl mlan0 bandcfg [0-9]' "$CALL_LOG" && \
  ! grep -qF 'rollback: bandcfg' "$STATE_DIR/logger.log" 2>/dev/null
check "T72 bw-only rollback leaves bandcfg alone (no SET, no warning), 7" 7 "$rc" $?

# T73: bw-only 에서 bandcfg 를 못 읽어도(SNAP_BAND 빈 값) 되돌릴 것이 없으니 'SNAP_BAND empty' 경고가 없다(#516)
fresh_json
bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
touch "$STATE_DIR/reassoc_fail" "$STATE_DIR/bandcfg_get_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "mlanutl mlan0 htcapinfo 0x05c20000 1" "$CALL_LOG" && \
  ! grep -qF 'SNAP_BAND empty' "$STATE_DIR/logger.log" 2>/dev/null
check "T73 bw-only rollback with unreadable bandcfg → no SNAP_BAND warning, 7" 7 "$rc" $?

# T74: mode 경로 롤백의 bandcfg 복원이 실패하면 mlanutl 출력을 같은 경고 줄에 남긴다(#516).
#      SET 1회째 = 적용(성공), 2회째 = 롤백 복원(실패).
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
touch "$STATE_DIR/reconn_fail"
echo 2 > "$STATE_DIR/bandcfg_fail_from"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -q "mlanutl mlan0 bandcfg 0x35f" "$CALL_LOG" && \
  grep -F 'rollback: bandcfg 0x35f restore failed' "$STATE_DIR/logger.log" 2>/dev/null | grep -qF 'stub bandcfg rejected (connected)'
check "T74 mode-path bandcfg restore failure logs mlanutl output, 7" 7 "$rc" $?

# T75: mode 경로에서 bandcfg 를 못 읽었으면 지금처럼 'SNAP_BAND empty' 경고를 남긴다(보존 시험)
fresh_json
bash "$WIFI_SH" 0 mode ac >/dev/null 2>&1
touch "$STATE_DIR/reconn_fail" "$STATE_DIR/bandcfg_get_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
grep -qF 'SNAP_BAND empty' "$STATE_DIR/logger.log" 2>/dev/null
check "T75 mode-path rollback with unreadable bandcfg keeps the SNAP_BAND warning (preserved), 7" 7 "$rc" $?

# T76~T78: 설정이 JSON 객체 하나가 아니면 앞단 검사가 라이브 변경 전에 9 로 거부한다(#540). 예전 앞단
#      `jq -e .` 는 문서 두 개를 jq 1.6·1.7 모두, 공백·빈 설정을 jq 1.6 이 통과시켜, 능력을 라이브로
#      바꾸고 재결합한 뒤에야 커밋 판정(#536)이 9 로 거부했다 — 동작 중 상태와 저장된 설정이 어긋난다.
#      mlanutl·wpa_cli·iw 스텁은 모두 CALL_LOG 에 남기므로 빈 CALL_LOG 가 '라이브 호출 없음'이다(T70 과 같다).
# radio_apply_refused <설정 내용> <이름>: 앞단 거부·설정·staged bw·임시 파일·라이브 호출 없음을 확인한다.
radio_apply_refused() {
  local rc out
  fresh_json
  bash "$WIFI_SH" 0 bw 40 >/dev/null 2>&1
  printf '%s' "$1" > "$WIFI_INIT_CONF_JSON"
  cp "$WIFI_INIT_CONF_JSON" "$TD/conf.before"
  : > "$CALL_LOG"
  out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
  cmp -s "$TD/conf.before" "$WIFI_INIT_CONF_JSON" && \
    [ "$(cat "$PD/.radio_pending_mlan0.bw" 2>/dev/null)" = "40" ] && \
    [ -z "$(find "$TD" -maxdepth 1 -name 'conf.json.tmp*')" ] && \
    printf '%s\n' "$out" | grep -qFx "Error: invalid JSON in $WIFI_INIT_CONF_JSON" && \
    ! printf '%s\n' "$out" | grep -qF 'JSON commit failed' && \
    [ ! -s "$CALL_LOG" ]
  check "$2: refused before live calls, config and staged bw kept, 9" 9 "$rc" $?
}
radio_apply_refused $'{"mlan0":{},"mlan1":{},"global":{}}\n{"mlan0":{},"mlan1":{},"global":{}}\n' \
  "T76 two-document config"
radio_apply_refused $'  \n' "T77 whitespace config"
radio_apply_refused '' "T78 empty config"

# T79: pending 디렉터리는 지정하지 않거나 빈 값이면 제품 경로 /tmp 그대로, 지정하면 그 디렉터리(#543).
PENDING_DEFS=$(sed -n '/^WIFI_RADIO_PENDING_DIR=/p; /^radio_pending_path() {/,/^}/p' "$WIFI_SH")
p_unset=$(unset WIFI_RADIO_PENDING_DIR; eval "$PENDING_DEFS"; radio_pending_path mlan0 mode)
p_empty=$(WIFI_RADIO_PENDING_DIR=''; eval "$PENDING_DEFS"; radio_pending_path mlan0 mode)
p_set=$(eval "$PENDING_DEFS"; radio_pending_path mlan1 bw)
[ "$p_unset" = /tmp/.radio_pending_mlan0.mode ] && [ "$p_empty" = /tmp/.radio_pending_mlan0.mode ] && \
  [ "$p_set" = "$PD/.radio_pending_mlan1.bw" ]
check "T79 pending dir: unset/empty -> /tmp, set -> that dir" 0 0 $?

# T80: 없는 pending 디렉터리를 지정하면 stage 를 못 써서 9 로 끝난다(다른 곳으로 몰래 돌리지 않는다, #543).
fresh_json
out=$(WIFI_RADIO_PENDING_DIR="$TD/missing" bash "$WIFI_SH" 0 mode ac 2>&1); rc=$?
[ ! -e "$TD/missing" ] && printf '%s\n' "$out" | grep -qF 'stage write failed'
check "T80 missing pending dir: stage write failed, 9" 9 "$rc" $?

# ===== #510: bw 20 은 보드 송신도 20 MHz 로 묶는다(httxcfg Bit 1) =====
httx_now() { cat "$STATE_DIR/httx" 2>/dev/null || echo "0x00000063 0x00000063"; }

# T81: ax bw 20 → httxcfg 두 대역 0x61(20 MHz 송신만), 결과 메시지에 남긴다
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
[ "$(httx_now)" = "0x00000061 0x00000061" ] && printf '%s\n' "$out" | grep -q 'httxcfg 0x00000061'
check "T81 ax bw20 → httxcfg bit1 cleared (TX 20 MHz only)" 0 "$rc" $?

# T82: ax bw default → httxcfg 부팅 기본값(0x63)으로 돌아온다
fresh_json
json_edit '.mlan0.STANDARD = "ax" | .mlan0.radio.bw = "20"'
echo "0x00000061 0x00000061" > "$STATE_DIR/httx"
bash "$WIFI_SH" 0 bw default >/dev/null 2>&1
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
[ "$(httx_now)" = "0x00000063 0x00000063" ]
check "T82 ax bw default → httxcfg boot default" 0 "$rc" $?

# T83: STANDARD ac 의 bw 20 → httxcfg 를 바꾸지 않는다(n·ac 송신 처리는 그대로)
fresh_json
json_edit '.mlan0.STANDARD = "ac"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
! grep -q 'mlanutl mlan0 httxcfg 0x' "$CALL_LOG" && [ "$(httx_now)" = "0x00000063 0x00000063" ]
check "T83 STANDARD ac bw20 → httxcfg unchanged" 0 "$rc" $?

# T84: mlan1 bw 20 → httxcfg 를 부르지 않는다
fresh_json
bash "$WIFI_SH" 1 bw 20 >/dev/null 2>&1
: > "$CALL_LOG"
bash "$WIFI_SH" 1 radio-apply 5 >/dev/null 2>&1; rc=$?
! grep -q 'httxcfg' "$CALL_LOG"
check "T84 mlan1 bw20 → no httxcfg" 0 "$rc" $?

# T85: reassociate 실패 → 7 + httxcfg 를 적용 전 값으로 대역별 복원
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
touch "$STATE_DIR/reassoc_fail"
: > "$CALL_LOG"
bash "$WIFI_SH" 0 radio-apply 5 >/dev/null 2>&1; rc=$?
[ "$(httx_now)" = "0x00000063 0x00000063" ] && grep -q 'mlanutl mlan0 httxcfg 0x00000061$' "$CALL_LOG" && \
  grep -q 'mlanutl mlan0 httxcfg 0x00000063 1$' "$CALL_LOG" && grep -q 'mlanutl mlan0 httxcfg 0x00000063 2$' "$CALL_LOG"
check "T85 reassoc fail → 7 + httxcfg restored per band" 7 "$rc" $?

# T86: httxcfg SET 실패는 bw 적용을 막지 않는다 — rc 0, HT/VHT/HE 는 적용, 출력·로그 경고
fresh_json
json_edit '.mlan0.STANDARD = "ax"'
bash "$WIFI_SH" 0 bw 20 >/dev/null 2>&1
touch "$STATE_DIR/httx_set_fail"
: > "$CALL_LOG"
out=$(bash "$WIFI_SH" 0 radio-apply 5 2>&1); rc=$?
printf '%s\n' "$out" | grep -q 'httxcfg unchanged' && grep -q 'warning.*httxcfg' "$STATE_DIR/logger.log" && \
  grep -q 'htcapinfo 0x05c00000' "$CALL_LOG" && [ "$(he_b0)" = 00 ]
check "T86 httxcfg SET fail → 0, caps applied, warning" 0 "$rc" $?

echo ""
echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ]
