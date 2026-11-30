#!/bin/bash
# wifi.sh br txq CLI regression tests (#508). Hardware is not required.
# ip/iw/systemctl/logger are PATH stubs that record calls.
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

# ip: `-o link show dev X` prints qlen from $WORK/qlen (missing file = no such device),
#     `link set` is recorded and fails when $WORK/ip_set_fail exists.
cat > "$STUBS/ip" <<STUB
#!/bin/bash
echo "ip \$*" >> "$CALLS"
case "\$*" in
    "-o link show dev "*)
        [ -f "$WORK/qlen" ] || exit 1
        echo "3: mlan0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc pfifo_fast state UP mode DEFAULT group default qlen \$(cat "$WORK/qlen")\\    link/ether 02:00:00:00:00:01 brd ff:ff:ff:ff:ff:ff"
        exit 0 ;;
    "link set "*) [ -f "$WORK/ip_set_fail" ] && exit 2; exit 0 ;;
esac
exit 0
STUB
cat > "$STUBS/iw" <<STUB
#!/bin/bash
echo "iw \$*" >> "$CALLS"
echo "Interface mlan0"
echo "	type \$(cat "$WORK/iwtype")"
STUB
cat > "$STUBS/systemctl" <<STUB
#!/bin/bash
echo "systemctl \$*" >> "$CALLS"
case "\$1" in
    is-active) [ -f "$WORK/unit_inactive" ] && exit 3; exit 0 ;;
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

# fresh <engine> <bridge_iface> <optimize.enabled> [txq-json]
fresh() {
    local txq=${4:-}
    jq -n --arg e "$1" --arg b "$2" --argjson o "$3" --arg t "$txq" '{
        wbridge: {
            engine: $e, bridge_iface: $b,
            optimize: ({enabled: $o, mode: "normal"} + (if $t == "" then {} else {wlan_txqueuelen: ($t|tonumber)} end)),
            operator_note: "preserve"
        }
    }' > "$WIFI_INIT_CONF_JSON"
    rm -f "${WIFI_INIT_CONF_JSON}.tmp" "$WORK/ip_set_fail" "$WORK/unit_inactive"
    echo managed > "$WORK/iwtype"
    echo 10000 > "$WORK/qlen"
    : > "$CALLS"
}

setcalls() { grep -c '^ip link set dev mlan0 txqueuelen ' "$CALLS"; }
sha() { sha256sum "$WIFI_INIT_CONF_JSON" | awk '{print $1}'; }
txqval() { jq -c '.wbridge.optimize.wlan_txqueuelen' "$WIFI_INIT_CONF_JSON"; }

run() {
    out=$(bash "$WIFI_SH" "$@" 2>&1)
    rc=$?
}

# --- show form ---
fresh moal mlan0 true 512
before=$(sha)
run mlan0 br txq
if [ "$rc" -eq 0 ] && echo "$out" | grep -Fq '= 512 (config)' && echo "$out" | grep -Fq 'runtime: 10000' && \
   echo "$out" | grep -Fq 'Note: runtime differs from config; applied at bridge start (engine=moal, optimize enabled, STA)' && \
   [ "$(setcalls)" -eq 0 ] && [ "$before" = "$(sha)" ]; then
    pass "show prints config 512, runtime 10000, differing-value note, no write"
else
    fail "show form with differing values (rc=$rc out=$out)"
fi

fresh moal mlan0 true 512
echo 512 > "$WORK/qlen"
run mlan0 br txq
if [ "$rc" -eq 0 ] && echo "$out" | grep -Fq 'runtime: 512' && ! echo "$out" | grep -Fq 'Note:'; then
    pass "show with equal values has no note"
else
    fail "show form with equal values (rc=$rc out=$out)"
fi

fresh moal mlan0 true
run mlan0 br txq
if [ "$rc" -eq 0 ] && echo "$out" | grep -Fq '= unset (config)'; then
    pass "show prints unset when the key is missing"
else
    fail "show form with missing key (rc=$rc out=$out)"
fi

fresh moal mlan0 true 512
rm -f "$WORK/qlen"
run mlan0 br txq
if [ "$rc" -eq 0 ] && echo "$out" | grep -Fq 'runtime: n/a'; then
    pass "show prints runtime n/a when the interface is missing"
else
    fail "show form without interface (rc=$rc out=$out)"
fi

# The read-only form is exempt from the change guard; the set form is not.
# Hold the exclusive guard lock and check show works while set is refused.
fresh moal mlan0 true 512
mkdir -p "$WIFI_RUN_DIR"
exec 5>"$WIFI_RUN_DIR/mlan0.change.lock"
flock -x 5
before=$(sha)
run 0 br txq
show_rc=$rc
run 0 br txq 700
if [ "$show_rc" -eq 0 ] && [ "$rc" -ne 0 ] && echo "$out" | grep -Fq 'busy' && \
   [ "$before" = "$(sha)" ] && [ "$(setcalls)" -eq 0 ]; then
    pass "show form is change-guard exempt (alias 0); set form is refused while guard is held"
else
    fail "change guard behaviour (show_rc=$show_rc set_rc=$rc out=$out)"
fi
exec 5>&-

# --- valid set, applied ---
fresh moal mlan0 true 10000
run mlan0 br txq 512
if [ "$rc" -eq 0 ] && [ "$(txqval)" = "512" ] && echo "$out" | grep -Fq '10000 -> 512 (persist)' && \
   echo "$out" | grep -Fq 'runtime applied' && [ "$(grep -c '^ip link set dev mlan0 txqueuelen 512$' "$CALLS")" -eq 1 ] && \
   [ "$(setcalls)" -eq 1 ] && jq -e '.wbridge.operator_note == "preserve" and (.wbridge.optimize.wlan_txqueuelen|type) == "number"' "$WIFI_INIT_CONF_JSON" >/dev/null; then
    pass "set 512 persists as JSON number and applies once at runtime"
else
    fail "valid set (rc=$rc json=$(txqval) out=$out)"
fi

# --- boundaries ---
for v in 64 10000; do
    fresh moal mlan0 true 512
    run mlan0 br txq "$v"
    if [ "$rc" -eq 0 ] && [ "$(txqval)" = "$v" ] && [ "$(grep -c "^ip link set dev mlan0 txqueuelen $v\$" "$CALLS")" -eq 1 ]; then
        pass "boundary $v accepted and applied"
    else
        fail "boundary $v (rc=$rc json=$(txqval) out=$out)"
    fi
done

# --- rejected values ---
# 앞자리 0(0064·0100·09999)은 ip 가 8진수로 읽으므로 범위 안의 10진수처럼 보여도 거부해야 한다.
# 개행이 붙은 값($'5\n' 등)은 줄 단위 검사를 지나 그대로 저장되던 경로라 함께 본다(64 미만 값 포함).
for v in 63 10001 abc -1 512x 5.12 99999999999999999999 0064 0100 09999 0 $'5\n' $'512\n' $'\n512'; do
    fresh moal mlan0 true 512
    before=$(sha)
    run mlan0 br txq "$v"
    if [ "$rc" -eq 1 ] && [ "$before" = "$(sha)" ] && [ "$(setcalls)" -eq 0 ] && echo "$out" | grep -Fq 'Error'; then
        pass "value $(printf %q "$v") rejected, config untouched, no ip link set"
    else
        fail "value $(printf %q "$v") not rejected cleanly (rc=$rc calls=$(setcalls) out=$out)"
    fi
done

# --- persisted but not applied ---
check_not_applied() {
    local label=$1 reason=$2
    if [ "$rc" -eq 0 ] && [ "$(txqval)" = "700" ] && [ "$(setcalls)" -eq 0 ] && \
       echo "$out" | grep -Fq "runtime: not applied ($reason) — saved; applied at bridge start (engine=moal, optimize enabled, STA)"; then
        pass "$label: persisted, not applied"
    else
        fail "$label (rc=$rc json=$(txqval) calls=$(setcalls) out=$out)"
    fi
}

fresh pcap mlan0 true 512
run mlan0 br txq 700
check_not_applied "engine!=moal" "engine is not moal"

fresh moal mlan1 true 512
run mlan0 br txq 700
check_not_applied "bridge_iface!=iface" "bridge_iface is not mlan0"

fresh moal mlan0 false 512
run mlan0 br txq 700
check_not_applied "optimize disabled" "optimize disabled"

fresh moal mlan0 true 512
echo AP > "$WORK/iwtype"
run mlan0 br txq 700
check_not_applied "iface type AP" "interface is not STA"

fresh moal mlan0 true 512
touch "$WORK/unit_inactive"
run mlan0 br txq 700
check_not_applied "bridge unit inactive" "bridge not running"

# --- apply failure ---
fresh moal mlan0 true 512
touch "$WORK/ip_set_fail"
run mlan0 br txq 700
if [ "$rc" -ne 0 ] && [ "$(txqval)" = "700" ] && echo "$out" | grep -Fq 'saved but not applied' && [ "$(setcalls)" -eq 1 ]; then
    pass "ip link set failure exits non-zero and reports saved-but-not-applied"
else
    fail "apply failure (rc=$rc json=$(txqval) out=$out)"
fi

# --- non-mlan interface ---
fresh moal mlan0 true 512
before=$(sha)
run eth0 br txq 512
if [ "$rc" -eq 1 ] && echo "$out" | grep -Fq 'mlan0/mlan1 only' && [ "$before" = "$(sha)" ] && [ "$(setcalls)" -eq 0 ]; then
    pass "eth0 rejected"
else
    fail "eth0 not rejected (rc=$rc out=$out)"
fi

echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
