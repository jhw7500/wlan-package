#!/bin/bash
# wifi.sh roam th / roam diff 값 검사 회귀 시험(#520). 하드웨어 없이 돈다.
# systemctl 은 호출을 기록하는 PATH 스텁이다.
set -u

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
WIFI_SH="$SCRIPT_DIR/wifi.sh"
WORK=$(mktemp -d)
export WIFI_RUN_DIR="$WORK/run"
export WIFI_INIT_CONF_JSON="$WORK/wifi_init_conf.json"
trap 'rm -rf "$WORK"' EXIT

CALLS="$WORK/calls.log"
STUBS="$WORK/bin"
mkdir -p "$STUBS"

# systemctl: is-active 는 $WORK/roam_active 가 있으면 0(데몬 실행 중), 없으면 3. 나머지는 기록만 한다.
cat > "$STUBS/systemctl" <<STUB
#!/bin/bash
echo "systemctl \$*" >> "$CALLS"
case "\$1" in
    is-active) [ -f "$WORK/roam_active" ] && exit 0; exit 3 ;;
esac
exit 0
STUB
cat > "$STUBS/logger" <<STUB
#!/bin/bash
exit 0
STUB
chmod +x "$STUBS"/*
export PATH="$STUBS:$PATH"

PASS=0
FAIL=0

pass() {
    PASS=$((PASS + 1))
    echo "PASS: $*"
}

fail() {
    FAIL=$((FAIL + 1))
    echo "FAIL: $*"
}

fresh() {
    jq -n '{mlan0: {roaming: {DEFAULT_TH_2G: -75, DEFAULT_TH_5G: -75, DIFF_TH: 8}, operator_note: "keep"}}' > "$WIFI_INIT_CONF_JSON"
    rm -f "${WIFI_INIT_CONF_JSON}.tmp" "$WORK/roam_active"
    : > "$CALLS"
}

sha() { sha256sum "$WIFI_INIT_CONF_JSON" | awk '{print $1}'; }
val() { jq -c ".mlan0.roaming.$1" "$WIFI_INIT_CONF_JSON"; }
hups() { grep -c '^systemctl kill --kill-who=main -s SIGHUP wifi_roam@mlan0$' "$CALLS"; }

run() {
    out=$(bash "$WIFI_SH" "$@" 2>&1)
    rc=$?
}

# --- roam th: 범위 안 값은 숫자로 저장된다 ---
for c in "5G DEFAULT_TH_5G -70" "2G DEFAULT_TH_2G -70" "5G DEFAULT_TH_5G -100" "5G DEFAULT_TH_5G -1"; do
    read -r band key v <<<"$c"
    fresh
    run mlan0 roam th "$band" "$v"
    if [ "$rc" -eq 0 ] && [ "$(val "$key")" = "$v" ] && \
       jq -e ".mlan0.roaming.$key | type == \"number\"" "$WIFI_INIT_CONF_JSON" >/dev/null && \
       [ "$(jq -r '.mlan0.operator_note' "$WIFI_INIT_CONF_JSON")" = keep ] && [ "$(hups)" -eq 0 ]; then
        pass "roam th $band $v persisted as a number (daemon inactive, no SIGHUP)"
    else
        fail "roam th $band $v (rc=$rc $key=$(val "$key") out=$out)"
    fi
done

# 데몬이 돌면 저장 뒤 SIGHUP 을 한 번 보낸다(지금과 같은 반영 경로).
fresh
touch "$WORK/roam_active"
run mlan0 roam th 5G -70
if [ "$rc" -eq 0 ] && [ "$(val DEFAULT_TH_5G)" = -70 ] && [ "$(hups)" -eq 1 ]; then
    pass "roam th with the daemon running persists and sends one SIGHUP"
else
    fail "roam th SIGHUP path (rc=$rc hups=$(hups) out=$out)"
fi

# --- roam th: 거부되는 값은 JSON 을 바꾸지 않고 SIGHUP 도 보내지 않는다 ---
# 개행이 붙은 값과 자릿수 초과 값은 || 로 이은 [ 오류가 '범위 안'으로 읽혀 저장되던 경로다.
for v in -101 0 -0 5 abc -7x $'-150\n' $'-70\n' $'\n-70' -99999999999999999999; do
    fresh
    touch "$WORK/roam_active"
    before=$(sha)
    run mlan0 roam th 5G "$v"
    if [ "$rc" -eq 1 ] && [ "$before" = "$(sha)" ] && [ "$(hups)" -eq 0 ] && \
       echo "$out" | grep -Fq 'Error: rssi must be a negative integer in -100..-1'; then
        pass "roam th value $(printf %q "$v") rejected, config untouched, no SIGHUP"
    else
        fail "roam th value $(printf %q "$v") not rejected cleanly (rc=$rc hups=$(hups) out=$out)"
    fi
done

# 앞자리 0 은 지금처럼 10진수로 받는다(-070 → -70).
fresh
run mlan0 roam th 5G -070
if [ "$rc" -eq 0 ] && [ "$(val DEFAULT_TH_5G)" = -70 ]; then
    pass "roam th leading zero -070 is still accepted as -70"
else
    fail "roam th leading zero (rc=$rc DEFAULT_TH_5G=$(val DEFAULT_TH_5G) out=$out)"
fi

# --- roam diff: 범위 안 값은 숫자로 저장된다 ---
for v in 0 3 30; do
    fresh
    run mlan0 roam diff "$v"
    if [ "$rc" -eq 0 ] && [ "$(val DIFF_TH)" = "$v" ] && \
       jq -e '.mlan0.roaming.DIFF_TH | type == "number"' "$WIFI_INIT_CONF_JSON" >/dev/null && [ "$(hups)" -eq 0 ]; then
        pass "roam diff $v persisted as a number (daemon inactive, no SIGHUP)"
    else
        fail "roam diff $v (rc=$rc DIFF_TH=$(val DIFF_TH) out=$out)"
    fi
done

# 1 이하는 지금처럼 시험용 설정 경고를 낸다.
fresh
run mlan0 roam diff 1
if [ "$rc" -eq 0 ] && [ "$(val DIFF_TH)" = 1 ] && echo "$out" | grep -Fq 'test-only setting'; then
    pass "roam diff 1 persists and warns that it is a test-only setting"
else
    fail "roam diff 1 warning (rc=$rc out=$out)"
fi

fresh
touch "$WORK/roam_active"
run mlan0 roam diff 3
if [ "$rc" -eq 0 ] && [ "$(val DIFF_TH)" = 3 ] && [ "$(hups)" -eq 1 ]; then
    pass "roam diff with the daemon running persists and sends one SIGHUP"
else
    fail "roam diff SIGHUP path (rc=$rc hups=$(hups) out=$out)"
fi

# --- roam diff: 거부되는 값 ---
for v in 31 -1 abc 3.5 $'99\n' $'3\n' $'\n3' 99999999999999999999; do
    fresh
    touch "$WORK/roam_active"
    before=$(sha)
    run mlan0 roam diff "$v"
    if [ "$rc" -eq 1 ] && [ "$before" = "$(sha)" ] && [ "$(hups)" -eq 0 ] && \
       echo "$out" | grep -Fq 'Error: diff must be an integer in 0..30'; then
        pass "roam diff value $(printf %q "$v") rejected, config untouched, no SIGHUP"
    else
        fail "roam diff value $(printf %q "$v") not rejected cleanly (rc=$rc hups=$(hups) out=$out)"
    fi
done

fresh
# 픽스처 초기값(8)과 다른 값을 써야 "저장하지 않음"과 구분된다.
run mlan0 roam diff 09
if [ "$rc" -eq 0 ] && [ "$(val DIFF_TH)" = 9 ]; then
    pass "roam diff leading zero 09 is still accepted as 9"
else
    fail "roam diff leading zero (rc=$rc DIFF_TH=$(val DIFF_TH) out=$out)"
fi

# --- 조회형은 JSON 을 바꾸지 않는다 ---
fresh
before=$(sha)
run mlan0 roam th
th_rc=$rc
th_out=$out
run mlan0 roam diff
if [ "$th_rc" -eq 0 ] && echo "$th_out" | grep -Fq '2G=-75 5G=-75' && [ "$rc" -eq 0 ] && \
   echo "$out" | grep -Fq 'roaming.DIFF_TH = 8' && [ "$before" = "$(sha)" ] && [ "$(hups)" -eq 0 ]; then
    pass "show forms print current values without writing"
else
    fail "show forms (th_rc=$th_rc rc=$rc th_out=$th_out out=$out)"
fi

echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
