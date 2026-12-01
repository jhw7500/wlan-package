#!/bin/bash
set -uo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
LIB="$SCRIPT_DIR/wifi_fw_config_lib.sh"
WIFI_INIT="$SCRIPT_DIR/wifi_init.sh"
WIFI_CLI="$SCRIPT_DIR/wifi.sh"
WIFI_EVENT="$SCRIPT_DIR/wifi_event.sh"
WIFI_CHECKER="$SCRIPT_DIR/wifi_checker.sh"
POSTINST="$SCRIPT_DIR/../../../DEBIAN/postinst"
BOARD_CONFIG="$SCRIPT_DIR/wifi_board_config.sh"
WIFI_INIT_UNIT="$SCRIPT_DIR/../../../etc/systemd/system/wifi_init.service"
EMERGENCY_UNIT="$SCRIPT_DIR/../../../etc/systemd/system/wlan_emergency_reboot.service"
TEMPLATE="$SCRIPT_DIR/../../../opt/wlan/config/wifi_init_conf.json"
PASS=0
FAIL=0
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
LOGGER_BIN="$WORK/logger-bin"
MODULE_LOG="$WORK/module-identity.log"
mkdir -p "$LOGGER_BIN"
cat > "$LOGGER_BIN/logger" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$LOGGER_CAPTURE"
EOF
chmod +x "$LOGGER_BIN/logger"
export PATH="$LOGGER_BIN:$PATH"
export LOGGER_CAPTURE="$MODULE_LOG"

pass() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1" >&2; }
expect_rc() {
    local name="$1" expected="$2"
    shift 2
    "$@" >/dev/null 2>&1
    local actual=$?
    [ "$actual" -eq "$expected" ] && pass "$name" || fail "$name (expected rc=$expected actual=$actual)"
}
expect_eq() {
    local name="$1" expected="$2" actual="$3"
    [ "$expected" = "$actual" ] && pass "$name" || fail "$name (expected=[$expected] actual=[$actual])"
}

if [ ! -r "$LIB" ]; then
    fail "FW config library exists"
    printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
    exit 1
fi

LOG="$WORK/log"
STATE="$WORK/state"
FAKE="$WORK/mlanutl"
: > "$LOG"
mkdir -p "$STATE"

cat > "$FAKE" <<'EOF'
#!/bin/bash
iface="$1" cmd="$2"; shift 2
case "$cmd" in
    rate_adapt_cfg)
        if [ $# -gt 0 ]; then printf '%s %s %s %s\n' "$@" > "$STATE/$iface.rate"; exit 0; fi
        read -r mode low high interval < "$STATE/$iface.rate"
        if [ "$mode" = 1 ]; then
            printf 'Rate Adapt Cfg:\n SR RateAdapt Enabled\n    Low   : %s\n    High  : %s\nEval Timer interval  : %s  i.e. %sms\n' \
                "$low" "$high" "$interval" "$((interval * 10))"
        else
            printf 'Rate Adapt Cfg:\n Legacy RateAdapt Enabled\n'
        fi
        ;;
    antcfg)
        if [ $# -gt 0 ]; then printf '%s\n' "$*" > "$STATE/$iface.ant"; exit 0; fi
        if [ -e "$STATE/$iface.ant" ]; then
            read -r m n < "$STATE/$iface.ant"
        else
            m=0x3; n=0x3
        fi
        printf 'Mode of Tx path is %s\n' "${ANTCFG_GET_TX:-$m}"
        printf 'Mode of Rx path is %s\n' "${ANTCFG_GET_RX:-${n:-$m}}"
        # 실기 mlanutl 은 antcfg GET 에서 이 줄을 항상 낸다. user_htstream 은
        # antcfgnss SET 이 갱신한 값을 반영한다 — antcfgnss 검증의 read-back 소스다.
        # ANTCFG_NO_USER_HTSTREAM=1 은 이 줄조차 없는 드라이버(=read-back 불가) 재현.
        if [ "${ANTCFG_NO_USER_HTSTREAM:-0}" != 1 ]; then
            nss=$(cat "$STATE/$iface.nss" 2>/dev/null || echo 0x2121)
            printf 'NSS limit (antcfg): 2G rx=1 tx=2, 5G rx=1 tx=2  [user_htstream=%s]\n' \
                "${ANTCFG_GET_USER_HTSTREAM:-${ANTCFGNSS_GET_OVERRIDE:-$nss}}"
        fi
        ;;
    antcfgnss)
        # driver#41 host 전용 knob. 실기 mlanutl 에서 antcfgnss 는 **SET 전용**이다 —
        # 인자 없이 부르면 값이 아니라 "antcfgnss command response received: !!" 만
        # 돌아온다(실측). user_htstream read-back 은 antcfg 가 담당한다.
        # UNSUPPORTED=명령 자체 부재(구버전), SET_FAILS=SET 인자만 거부.
        [ "${ANTCFGNSS_UNSUPPORTED:-0}" = 1 ] && exit 1
        if [ $# -gt 0 ]; then
            [ "${ANTCFGNSS_SET_FAILS:-0}" = 1 ] && exit 1
            printf '%s\n' "$1" > "$STATE/$iface.nss"
            exit 0
        fi
        printf 'antcfgnss command response received: !!\n'
        exit 0
        ;;
    mcstiercfg)
        if [ $# -gt 0 ]; then
            count_file="$STATE/$iface.mcs_set_count"
            count=$(cat "$count_file" 2>/dev/null || echo 0); count=$((count + 1)); echo "$count" > "$count_file"
            # 첫 SET은 FW success처럼 0을 반환하지만 실제 map은 바꾸지 않는 냉부팅 race 재현.
            if [ "$count" -ge "${MCS_ACCEPT_ON_ATTEMPT:-1}" ]; then
                printf '%s\n' "$*" > "$STATE/$iface.mcs"
            fi
            [ "${MCS_CONNECTED_SET_RECOVERS:-0}" = 1 ] && rm -f "$STATE/$iface.he_default"
            exit 0
        fi
        args=$(cat "$STATE/$iface.mcs" 2>/dev/null || echo 'ht 15 vht 9 he both 11')
        ht=$(printf '%s\n' "$args" | sed -n 's/.*ht \([0-9]*\).*/\1/p')
        vht=$(printf '%s\n' "$args" | sed -n 's/.*vht \([0-9]*\).*/\1/p')
        he=$(printf '%s\n' "$args" | sed -n 's/.*he both \([0-9]*\).*/\1/p')
        map() { case "$1" in 7) echo FFF0;; 8|9) [ "$1" = 8 ] && echo FFF5 || echo FFFA;; 11) echo FFFA;; esac; }
        vm=$(map "$vht"); hm=$(map "${he:-11}")
        [ "${MCS_HE_UNAVAILABLE:-0}" = 1 ] && hm=0000
        [ "${MCS_HE_WRONG:-0}" = 1 ] && hm=FFFA
        [ -e "$STATE/$iface.he_default" ] && hm=FFFA
        printf 'MCS Tier Capability Configuration (association)\n'
        printf '  HT  (11n)  : 1x1 (MCS 0~%s)\n' "$ht"
        printf '  VHT Tx: 0x%s\n  VHT Rx: 0x%s\n' "$vm" "$vm"
        printf '  HE Tx: 0x%s\n  HE Rx: 0x%s\n' "$hm" "$hm"
        ;;
    11axcfg)
        args=$(cat "$STATE/$iface.mcs" 2>/dev/null || echo 'he both 11')
        he=$(printf '%s\n' "$args" | sed -n 's/.*he both \([0-9]*\).*/\1/p')
        case "${he:-11}" in 7) bytes='f0 ff f0 ff';; 9|11) bytes='fa ff fa ff';; esac
        [ "${MCS_HE_UNAVAILABLE:-0}" = 1 ] && bytes='00 00 00 00'
        [ "${MCS_HE_WRONG:-0}" = 1 ] && bytes='fa ff fa ff'
        [ -e "$STATE/$iface.he_default" ] && bytes='fa ff fa ff'
        printf '11axcfg: len=55\n02 ff 00 19 00 23 03 08 00 02 00 00 04 30 72 c9 fd 01 a0 0a 00 3d 00 %s a1\n' "$bytes"
        ;;
esac
EOF
chmod +x "$FAKE"

export WIFI_FW_LOGGER="$WORK/logger"
cat > "$WIFI_FW_LOGGER" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$LOG_CAPTURE"
EOF
chmod +x "$WIFI_FW_LOGGER"
export LOG_CAPTURE="$LOG" STATE
export WIFI_MLANUTL="$FAKE"
export WIFI_WPA_CLI="$WORK/wpa_cli"
cat > "$WIFI_WPA_CLI" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$STATE/wpa_calls"
exit 0
EOF
chmod +x "$WIFI_WPA_CLI"
export WIFI_COMMAND="$WORK/wifi"
cat > "$WIFI_COMMAND" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$STATE/wifi_calls"
exit 0
EOF
chmod +x "$WIFI_COMMAND"
export WIFI_MCS_VERIFY_DELAY_SEC=0
export WIFI_MCS_VERIFY_ATTEMPTS=3
export WIFI_MCS_PENDING_DIR="$WORK/pending"
export WIFI_FW_VERIFY_DELAY_SEC=0
export WIFI_FW_VERIFY_ATTEMPTS=3
export WIFI_FW_UNAPPLIED_DIR="$WORK/unapplied"

# shellcheck source=./wifi_fw_config_lib.sh
. "$LIB"

CONF="$WORK/conf.json"
cat > "$CONF" <<'EOF'
{
  "mlan0":{"STANDARD":"ax","rate_adapt":{"mode":1,"low_thresh":70,"high_thresh":90,"interval_ms":100},"mcs_tier":{"enabled":true,"ht":"7","vht":"7","he":"both 7"}},
  "mlan1":{"STANDARD":"ac","rate_adapt":{"mode":1,"low_thresh":255,"high_thresh":255,"interval_ms":200},"mcs_tier":{"enabled":true,"ht":"7","vht":"7","he":""}}
}
EOF

LEGACY_MCS="$WORK/legacy-mcs.json"
NORMALIZED_MCS="$WORK/normalized-mcs.json"
jq '
  .mlan0.mcs_tier = {enabled:true,ht:7,vht:9,he:11}
  | .mlan1.mcs_tier = {enabled:true,ht:15,vht:8,he:"both 7"}
' "$CONF" > "$LEGACY_MCS"
if declare -F wifi_fw_normalize_legacy_mcs_json >/dev/null 2>&1 \
   && wifi_fw_normalize_legacy_mcs_json "$LEGACY_MCS" > "$NORMALIZED_MCS"; then
    pass "legacy numeric MCS normalization succeeds"
else
    : > "$NORMALIZED_MCS"
    fail "legacy numeric MCS normalization succeeds"
fi
expect_eq "legacy mlan0 HT becomes canonical string" string \
    "$(jq -r '.mlan0.mcs_tier.ht | type' "$NORMALIZED_MCS" 2>/dev/null)"
expect_eq "legacy mlan0 VHT value preserved" 9 \
    "$(jq -r '.mlan0.mcs_tier.vht' "$NORMALIZED_MCS" 2>/dev/null)"
expect_eq "legacy mlan0 HE becomes bidirectional string" 'both 11' \
    "$(jq -r '.mlan0.mcs_tier.he' "$NORMALIZED_MCS" 2>/dev/null)"
expect_eq "legacy mlan1 HT becomes canonical string" string \
    "$(jq -r '.mlan1.mcs_tier.ht | type' "$NORMALIZED_MCS" 2>/dev/null)"
expect_eq "legacy mlan1 VHT value preserved" 8 \
    "$(jq -r '.mlan1.mcs_tier.vht' "$NORMALIZED_MCS" 2>/dev/null)"
expect_eq "legacy mlan1 unsupported HE is cleared" '' \
    "$(jq -r '.mlan1.mcs_tier.he' "$NORMALIZED_MCS" 2>/dev/null)"
jq '.mlan1.mcs_tier.he = 9' "$LEGACY_MCS" > "$WORK/legacy-mcs-numeric-he.json"
wifi_fw_normalize_legacy_mcs_json "$WORK/legacy-mcs-numeric-he.json" \
    > "$WORK/normalized-mcs-numeric-he.json"
expect_eq "legacy mlan1 numeric HE is cleared" '' \
    "$(jq -r '.mlan1.mcs_tier.he' "$WORK/normalized-mcs-numeric-he.json" 2>/dev/null)"
expect_rc "normalized AX MCS config is valid" 0 wifi_fw_validate_mcs_config "$NORMALIZED_MCS" mlan0
expect_rc "normalized AC MCS config is valid" 0 wifi_fw_validate_mcs_config "$NORMALIZED_MCS" mlan1
wifi_fw_normalize_legacy_mcs_json "$NORMALIZED_MCS" > "$WORK/normalized-mcs-twice.json"
expect_eq "MCS normalization is idempotent" \
    "$(jq -S -c . "$NORMALIZED_MCS")" \
    "$(jq -S -c . "$WORK/normalized-mcs-twice.json")"
jq '.mlan0.mcs_tier.ht = 6' "$LEGACY_MCS" > "$WORK/invalid-legacy-mcs.json"
wifi_fw_normalize_legacy_mcs_json "$WORK/invalid-legacy-mcs.json" > "$WORK/invalid-normalized-mcs.json"
expect_eq "unknown legacy MCS value is not coerced" number \
    "$(jq -r '.mlan0.mcs_tier.ht | type' "$WORK/invalid-normalized-mcs.json")"
expect_rc "unknown legacy MCS remains invalid" 1 \
    wifi_fw_validate_mcs_config "$WORK/invalid-normalized-mcs.json" mlan0
grep -q 'normalize_legacy_mcs_tier /usr/local/etc/wifi_init_conf.json || exit 1' "$POSTINST" \
    && pass "postinst migrates legacy numeric MCS after merge" \
    || fail "postinst does not migrate legacy numeric MCS after merge"

grep -Fq 'if ! _board_facts=$("$BOARD_CONFIG_SH" --detect)' "$POSTINST" \
    && pass "postinst fails closed through canonical detector" \
    || fail "postinst does not check canonical detector status"

if grep -q 'SOC_ID=$(cat /sys/devices/soc0/soc_id' "$POSTINST"; then
    fail "postinst retains duplicate inline SoC detection"
else
    pass "postinst has no duplicate inline SoC detection"
fi

if grep -q 'board_applied=' "$POSTINST"; then
    fail "postinst retains permissive board-apply fallback"
else
    pass "postinst board normalization is fail closed"
fi

FACTORY_LIB="$SCRIPT_DIR/wifi_factory_reset_lib.sh"
grep -q 'FACTORY_BOARD_CONFIG_SH' "$FACTORY_LIB" \
    && pass "factory reset uses canonical board helper" \
    || fail "factory reset does not use canonical board helper"

GUIDE="$SCRIPT_DIR/../../../../../docs/wifi_init_conf_guide.md"
grep -q 'BOARD_TYPE.*read-only\|BOARD_TYPE.*감지' "$GUIDE" \
    && pass "guide documents detected BOARD_TYPE ownership" \
    || fail "guide does not document BOARD_TYPE ownership"

# JSON deep merge는 active 값을 보존하므로 템플릿 기본만 바꾸면 기존 장비의 구형
# antcfg(false/empty) 또는 알려진 문제값(physical 1x1)이 남는다. 정확히 그 제품 이력만
# 새 비대칭 계약으로 승격하고 운영자가 정한 다른 값은 건드리지 않아야 한다.
jq '.mlan0.antcfg={_comment:["keep"],enabled:false,tx:"",rx:"",operator_note:"preserve"}' \
    "$CONF" > "$WORK/legacy-antcfg-off.json"
if declare -F wifi_fw_migrate_product_antcfg_json >/dev/null 2>&1 \
   && wifi_fw_migrate_product_antcfg_json "$WORK/legacy-antcfg-off.json" \
        > "$WORK/migrated-antcfg-off.json"; then
    pass "legacy product antcfg migration succeeds"
else
    : > "$WORK/migrated-antcfg-off.json"
    fail "legacy product antcfg migration succeeds"
fi
expect_eq "legacy disabled antcfg stays emptied and gains antcfgnss contract" \
    'false - - false true 0x1111 0x1111' \
    "$(jq -r '[.mlan0.antcfg.enabled, .mlan0.antcfg.tx, .mlan0.antcfg.rx,
               (.mlan0.antcfg.verify != null), .mlan0.antcfgnss.enabled,
               .mlan0.antcfgnss.value, .mlan0.antcfgnss.verify.user_htstream]
              | map(tostring | if . == "" then "-" else . end) | join(" ")' \
        "$WORK/migrated-antcfg-off.json" 2>/dev/null)"
# 퇴역 키 정리 — 기존 기기 설정에 남아 있는 fallback_antcfg 를 마이그레이션이 지운다.
jq '.mlan0.antcfgnss = {enabled:true, value:"0x2121", verify:{user_htstream:"0x2121"},
                        fallback_antcfg:{tx:"0x0303", rx:"0x0101"}}' "$CONF" \
    > "$WORK/legacy-with-fallback.json"
if wifi_fw_migrate_product_antcfg_json "$WORK/legacy-with-fallback.json" \
        > "$WORK/migrated-no-fallback.json" 2>/dev/null; then
    expect_eq "migration drops retired fallback_antcfg" 'null' \
        "$(jq -r '.mlan0.antcfgnss.fallback_antcfg | tostring' "$WORK/migrated-no-fallback.json")"
    # 값이 일부러 레거시(0x2121)다 — 이 config 의 antcfg 는 알려진 트리거 모양이
    # 아니므로 주입 분기가 타지 않아야 하고, 따라서 운영자 값이 그대로 남는 것이
    # 정답이다. 현행 제품값(0x1111)을 넣으면 "보존" 과 "재주입" 이 구별되지 않는다.
    expect_eq "migration keeps the antcfgnss contract intact" 'true 0x2121 0x2121' \
        "$(jq -r '.mlan0.antcfgnss | [.enabled, .value, .verify.user_htstream] | map(tostring) | join(" ")' \
            "$WORK/migrated-no-fallback.json")"
else
    fail "migration drops retired fallback_antcfg"
fi

expect_eq "antcfg migration preserves comments and unrelated operator metadata" 'keep preserve' \
    "$(jq -r '.mlan0.antcfg | "\(._comment[0]) \(.operator_note)"' \
        "$WORK/migrated-antcfg-off.json" 2>/dev/null)"

jq '.mlan0.antcfg={enabled:true,tx:"0x0101",rx:""}' "$CONF" \
    > "$WORK/legacy-antcfg-1x1.json"
wifi_fw_migrate_product_antcfg_json "$WORK/legacy-antcfg-1x1.json" \
    > "$WORK/migrated-antcfg-1x1.json" 2>/dev/null
expect_eq "known physical 1x1 trigger migrates to emptied antcfg + antcfgnss" \
    'false - true 0x1111' \
    "$(jq -r '[.mlan0.antcfg.enabled, .mlan0.antcfg.tx,
               .mlan0.antcfgnss.enabled, .mlan0.antcfgnss.value]
              | map(tostring | if . == "" then "-" else . end) | join(" ")' \
        "$WORK/migrated-antcfg-1x1.json" 2>/dev/null)"

jq '.mlan0.antcfg={enabled:true,tx:"0x0303",rx:"0x0303",operator_note:"custom"}' \
    "$CONF" > "$WORK/custom-antcfg.json"
wifi_fw_migrate_product_antcfg_json "$WORK/custom-antcfg.json" \
    > "$WORK/custom-antcfg-after.json" 2>/dev/null
expect_eq "explicit custom antcfg remains unchanged" \
    "$(jq -S -c . "$WORK/custom-antcfg.json")" \
    "$(jq -S -c . "$WORK/custom-antcfg-after.json" 2>/dev/null)"

# 실제 postinst 순서는 template*active deep merge 후 migration이다. 구 active에 verify가
# 없었어도 템플릿 하위 객체가 custom Tx/Rx에 주입될 수 있으므로 제품 기본 verify만 제거해
# 종전의 log-only custom 동작을 보존해야 한다.
jq '.mlan0.antcfg.verify={physical_tx:"0x0303",physical_rx:"0x0303",user_htstream:"0x2121"}' \
    "$WORK/custom-antcfg.json" > "$WORK/custom-antcfg-merged.json"
wifi_fw_migrate_product_antcfg_json "$WORK/custom-antcfg-merged.json" \
    > "$WORK/custom-antcfg-merged-after.json" 2>/dev/null
expect_eq "post-merge custom mlan0 removes injected product verification" \
    '0x0303 0x0303 custom false' \
    "$(jq -r '.mlan0.antcfg | "\(.tx) \(.rx) \(.operator_note) \(.verify != null)"' \
        "$WORK/custom-antcfg-merged-after.json" 2>/dev/null)"

jq '.mlan1.antcfg={enabled:true,tx:"0x202",rx:"",verify:{physical_tx:"",physical_rx:"",user_htstream:""}}' \
    "$CONF" > "$WORK/custom-antcfg-mlan1-merged.json"
wifi_fw_migrate_product_antcfg_json "$WORK/custom-antcfg-mlan1-merged.json" \
    > "$WORK/custom-antcfg-mlan1-after.json" 2>/dev/null
expect_eq "post-merge custom mlan1 removes injected empty verification" \
    'true 0x202  false' \
    "$(jq -r '.mlan1.antcfg | "\(.enabled) \(.tx) \(.rx) \(.verify != null)"' \
        "$WORK/custom-antcfg-mlan1-after.json" 2>/dev/null)"

wifi_fw_migrate_product_antcfg_json "$WORK/migrated-antcfg-off.json" \
    > "$WORK/migrated-antcfg-twice.json" 2>/dev/null
expect_eq "product antcfg migration is idempotent" \
    "$(jq -S -c . "$WORK/migrated-antcfg-off.json" 2>/dev/null)" \
    "$(jq -S -c . "$WORK/migrated-antcfg-twice.json" 2>/dev/null)"

# 운영자가 정한 antcfgnss(`wifi <iface> nss`, #504)는 패키지 설치·업그레이드가 덮지 않는다.
# 제품 기본 antcfg(꺼짐·빈 값)가 승격 트리거여도 antcfgnss 에 값이 있으면 그대로 두고,
# 비어 있을 때만 제품 계약값을 채운다.
jq '.mlan0.antcfg={enabled:false,tx:"",rx:""}
    | .mlan0.antcfgnss={enabled:true,value:"0x2222",verify:{user_htstream:"0x2222"}}' \
    "$CONF" > "$WORK/operator-nss.json"
wifi_fw_migrate_product_antcfg_json "$WORK/operator-nss.json" \
    > "$WORK/operator-nss-after.json" 2>/dev/null
expect_eq "migration keeps an operator antcfgnss value under the default antcfg" \
    "$(jq -S -c '.mlan0.antcfgnss' "$WORK/operator-nss.json")" \
    "$(jq -S -c '.mlan0.antcfgnss' "$WORK/operator-nss-after.json" 2>/dev/null)"
jq '.mlan0.antcfg={enabled:false,tx:"",rx:""}
    | .mlan0.antcfgnss={enabled:false,value:"0x1111",verify:{user_htstream:"0x1111"}}' \
    "$CONF" > "$WORK/operator-nss-off.json"
wifi_fw_migrate_product_antcfg_json "$WORK/operator-nss-off.json" \
    > "$WORK/operator-nss-off-after.json" 2>/dev/null
expect_eq "migration keeps an operator-disabled antcfgnss disabled" 'false 0x1111' \
    "$(jq -r '.mlan0.antcfgnss | "\(.enabled) \(.value)"' "$WORK/operator-nss-off-after.json" 2>/dev/null)"
jq '.mlan0.antcfg={enabled:false,tx:"",rx:""} | .mlan0.antcfgnss={enabled:false,value:""}' \
    "$CONF" > "$WORK/empty-nss.json"
wifi_fw_migrate_product_antcfg_json "$WORK/empty-nss.json" \
    > "$WORK/empty-nss-after.json" 2>/dev/null
expect_eq "migration still fills an empty antcfgnss with the product contract" 'true 0x1111 0x1111' \
    "$(jq -r '.mlan0.antcfgnss | "\(.enabled) \(.value) \(.verify.user_htstream)"' \
        "$WORK/empty-nss-after.json" 2>/dev/null)"
# #220 후보 빌드의 0x2121 은 출하 패키지에 들어간 적이 없고(6d061c1), `wifi 0 nss 0x2121` 로
# 정한 운영자 값과 모양이 같아 구별할 수 없다 — 다른 운영자 값처럼 보존한다.
jq '.mlan0.antcfg={enabled:false,tx:"",rx:""}
    | .mlan0.antcfgnss={enabled:true,value:"0x2121",verify:{user_htstream:"0x2121"}}' \
    "$CONF" > "$WORK/nss-2121.json"
wifi_fw_migrate_product_antcfg_json "$WORK/nss-2121.json" \
    > "$WORK/nss-2121-after.json" 2>/dev/null
expect_eq "migration keeps 0x2121 like any other operator value" 'true 0x2121 0x2121' \
    "$(jq -r '.mlan0.antcfgnss | "\(.enabled) \(.value) \(.verify.user_htstream)"' \
        "$WORK/nss-2121-after.json" 2>/dev/null)"

# p149.115/antcfgnss 계약은 현재 imx93 543.p18 조합에만 qualification 됐다.
# imx8의 505.p14 utility는 user_htstream GET ABI가 없으므로 legacy disabled나
# 중간 후보 패키지가 주입한 exact product profile을 엄격 verify로 승격하면 안 된다.
wifi_fw_migrate_product_antcfg_json "$WORK/legacy-antcfg-off.json" imx8mm \
    > "$WORK/migrated-antcfg-imx8.json" 2>/dev/null
expect_eq "imx8 legacy disabled antcfg remains disabled" \
    'false   false' \
    "$(jq -r '.mlan0.antcfg | "\(.enabled) \(.tx) \(.rx) \(.verify != null)"' \
        "$WORK/migrated-antcfg-imx8.json" 2>/dev/null)"

wifi_fw_migrate_product_antcfg_json "$TEMPLATE" imx8mm \
    > "$WORK/migrated-product-antcfg-imx8.json" 2>/dev/null
expect_eq "imx8 candidate upgrade neutralizes injected strict product profile" \
    'false   false' \
    "$(jq -r '.mlan0.antcfg | "\(.enabled) \(.tx) \(.rx) \(.verify != null)"' \
        "$WORK/migrated-product-antcfg-imx8.json" 2>/dev/null)"
expect_eq "imx8 candidate upgrade neutralizes injected product antcfgnss" 'false' \
    "$(jq -r '.mlan0.antcfgnss.enabled' \
        "$WORK/migrated-product-antcfg-imx8.json" 2>/dev/null)"

# --- antcfgnss 적용 경로 (driver#41: RF_ANTENNA 미발행 host 전용 knob) ---
NSS_CONF="$WORK/antcfgnss.json"
jq '.mlan0.antcfgnss = {
        enabled: true, value: "0x2121",
        verify: {user_htstream: "0x2121"}
    }' "$CONF" > "$NSS_CONF"
rm -f "$STATE/mlan0.nss"; : > "$LOG"
expect_rc "antcfgnss applies and verifies on capable driver" 0 \
    wifi_fw_apply_antcfgnss "$NSS_CONF" mlan0
expect_eq "success clears any previous unapplied marker" 'absent' \
    "$([ -e "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" ] && echo present || echo absent)"
expect_eq "antcfgnss SET reached the utility" '0x2121' \
    "$(cat "$STATE/mlan0.nss" 2>/dev/null)"
grep -q 'antcfgnss verified on attempt 1: user_htstream=0x2121' "$LOG" \
    && pass "antcfgnss verify marker logged (with attempt number)" \
    || fail "antcfgnss verify marker logged (with attempt number)"

: > "$LOG"
export ANTCFGNSS_GET_OVERRIDE=0x1111
rm -rf "$WIFI_FW_UNAPPLIED_DIR"; : > "$LOG"
expect_rc "antcfgnss mismatch no longer blocks boot" 0 \
    wifi_fw_apply_antcfgnss "$NSS_CONF" mlan0
unset ANTCFGNSS_GET_OVERRIDE
grep -q 'antcfgnss NOT applied after' "$LOG" \
    && pass "antcfgnss mismatch reported as err" \
    || fail "antcfgnss mismatch reported as err"
expect_eq "mismatch retried up to the configured attempts" '3' \
    "$(grep -c 'antcfgnss not yet applied' "$LOG")"
expect_eq "mismatch recorded in the unapplied marker" 'antcfgnss=expected=0x2121 actual=0x1111' \
    "$(cat "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null)"

# SET 미지원 구버전 드라이버 → 재시도 후 부팅은 계속하고 미반영으로 남긴다.
# 레거시 antcfg 위임은 제거됐다(RF_ANTENNA 를 발행하고도 결국 실패했다).
rm -f "$STATE/mlan0.ant"; rm -rf "$WIFI_FW_UNAPPLIED_DIR"; : > "$LOG"
export ANTCFGNSS_SET_FAILS=1 ANTCFG_GET_RX=0x0303
expect_rc "unsupported antcfgnss SET does not block boot" 0 \
    wifi_fw_apply_antcfgnss "$NSS_CONF" mlan0
unset ANTCFGNSS_SET_FAILS ANTCFG_GET_RX
expect_eq "SET failure retried up to the configured attempts" '3' \
    "$(grep -c 'antcfgnss SET failed on attempt' "$LOG")"
grep -q 'antcfgnss NOT applied after' "$LOG" \
    && pass "antcfgnss SET failure reported as err" \
    || fail "antcfgnss SET failure reported as err"
expect_eq "no RF_ANTENNA emitted on unsupported SET" '' \
    "$(cat "$STATE/mlan0.ant" 2>/dev/null)"
grep -q '^antcfgnss=' "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null \
    && pass "SET failure recorded in the unapplied marker" \
    || fail "SET failure recorded in the unapplied marker"

# antcfg read-back 이 user_htstream 을 담지 않는 드라이버 → 확인은 못 하지만 부팅은
# 계속한다. 미반영 사실은 로그와 마커로 남는다.
rm -f "$STATE/mlan0.ant"; rm -rf "$WIFI_FW_UNAPPLIED_DIR"; : > "$LOG"
export ANTCFG_NO_USER_HTSTREAM=1 ANTCFG_GET_RX=0x0303
expect_rc "unreadable user_htstream does not block boot" 0 \
    wifi_fw_apply_antcfgnss "$NSS_CONF" mlan0
unset ANTCFG_NO_USER_HTSTREAM ANTCFG_GET_RX
grep -q 'antcfgnss NOT applied after' "$LOG" \
    && pass "unreadable read-back reported as err" \
    || fail "unreadable read-back reported as err"
expect_eq "no RF_ANTENNA emitted when read-back is unusable" '' \
    "$(cat "$STATE/mlan0.ant" 2>/dev/null)"
expect_eq "unreadable read-back recorded as missing" 'antcfgnss=expected=0x2121 actual=<missing>' \
    "$(cat "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null)"

# disabled/absent 는 조용히 skip — 부팅을 막지 않는다.
jq '.mlan0.antcfgnss.enabled=false' "$NSS_CONF" > "$WORK/antcfgnss-off.json"
expect_rc "disabled antcfgnss skips without failing boot" 0 \
    wifi_fw_apply_antcfgnss "$WORK/antcfgnss-off.json" mlan0
expect_rc "absent antcfgnss skips without failing boot" 0 \
    wifi_fw_apply_antcfgnss "$CONF" mlan0
jq '.mlan0.antcfgnss={enabled:true,value:"2121"}' "$CONF" \
    > "$WORK/antcfgnss-badvalue.json"
expect_rc "antcfgnss value without 0x prefix is rejected by validation" 1 \
    wifi_fw_validate_antcfgnss_config "$WORK/antcfgnss-badvalue.json" mlan0

SOC_IMX93="$WORK/soc-imx93"
SOC_IMX8="$WORK/soc-imx8"
SOC_UNKNOWN="$WORK/soc-unknown"
SOC_EMPTY="$WORK/soc-empty"
SOC_UNSAFE="$WORK/soc-unsafe"
SOC_SUFFIX="$WORK/soc-suffix"
printf 'i.MX93\n' > "$SOC_IMX93"
printf 'i.MX8MM\n' > "$SOC_IMX8"
printf 'not-an-imx-board\n' > "$SOC_UNKNOWN"
: > "$SOC_EMPTY"
printf 'i.MX9/3\n' > "$SOC_UNSAFE"
printf 'i.MX930\n' > "$SOC_SUFFIX"

case "$(command -v logger)" in
    "$WORK"/*) pass "detector failure fixtures use test-owned logger" ;;
    *) fail "detector failure fixtures can reach host logger" ;;
esac

_detected=$(WIFI_SOC_ID_PATH="$SOC_IMX93" "$BOARD_CONFIG" --detect 2>/dev/null)
expect_eq "detect maps i.MX93 to canonical identity" \
    "imx93 sdio" \
    "$(printf '%s\n' "$_detected" |
       sed -n "s/^BOARD_TYPE='\\([^']*\\)'/\\1/p; s/^BUS_TYPE='\\([^']*\\)'/\\1/p" |
       paste -sd ' ' -)"

_detected=$(WIFI_SOC_ID_PATH="$SOC_IMX8" "$BOARD_CONFIG" --detect 2>/dev/null)
expect_eq "detect maps i.MX8MM to canonical identity" \
    "imx8mm pcie" \
    "$(printf '%s\n' "$_detected" |
       sed -n "s/^BOARD_TYPE='\\([^']*\\)'/\\1/p; s/^BUS_TYPE='\\([^']*\\)'/\\1/p" |
       paste -sd ' ' -)"

expect_rc "detect rejects unsupported SoC" 1 \
    env WIFI_SOC_ID_PATH="$SOC_UNKNOWN" "$BOARD_CONFIG" --detect
expect_rc "detect rejects empty SoC source" 1 \
    env WIFI_SOC_ID_PATH="$SOC_EMPTY" "$BOARD_CONFIG" --detect
expect_rc "detect rejects missing SoC source" 1 \
    env WIFI_SOC_ID_PATH="$WORK/missing-soc-id" "$BOARD_CONFIG" --detect
expect_rc "detect rejects SoC identity changed by safety normalization" 1 \
    env WIFI_SOC_ID_PATH="$SOC_UNSAFE" "$BOARD_CONFIG" --detect
expect_rc "detect rejects SoC identity with canonical prefix only" 1 \
    env WIFI_SOC_ID_PATH="$SOC_SUFFIX" "$BOARD_CONFIG" --detect

KO_DIR="$WORK/ko"
SYS_MODULE="$WORK/sys-module"
mkdir -p "$KO_DIR" "$SYS_MODULE/mlan" "$SYS_MODULE/moal"
printf '\377\376binary-noise\0version=543.p18\0srcversion=MLAN93SRC\0' > "$KO_DIR/mlan_imx93.ko"
printf '\377\376binary-noise\0version=543.p18\0srcversion=MOAL93SRC\0' > "$KO_DIR/moal_imx93.ko"
printf '543.p18\n' > "$SYS_MODULE/mlan/version"
printf 'MLAN93SRC\n' > "$SYS_MODULE/mlan/srcversion"
printf '543.p18\n' > "$SYS_MODULE/moal/version"
printf 'MOAL93SRC\n' > "$SYS_MODULE/moal/srcversion"

MODULE_VERIFY_STDERR="$WORK/module-verify.stderr"
LC_ALL=C.UTF-8 env WIFI_SYS_MODULE_ROOT="$SYS_MODULE" \
    "$BOARD_CONFIG" --verify-loaded imx93 \
    "$KO_DIR/mlan_imx93.ko" "$KO_DIR/moal_imx93.ko" \
    >/dev/null 2>"$MODULE_VERIFY_STDERR"
_verify_rc=$?
[ "$_verify_rc" -eq 0 ] \
    && pass "loaded imx93 modules match selected KO metadata" \
    || fail "loaded imx93 module verification failed (rc=$_verify_rc)"
[ ! -s "$MODULE_VERIFY_STDERR" ] \
    && pass "module metadata scan emits no locale warning" \
    || fail "module metadata scan wrote stderr: $(tr '\n' ' ' < "$MODULE_VERIFY_STDERR")"
expect_rc "module verifier rejects board/basename mismatch" 1 \
    env WIFI_SYS_MODULE_ROOT="$SYS_MODULE" "$BOARD_CONFIG" --verify-loaded imx8mm \
        "$KO_DIR/mlan_imx93.ko" "$KO_DIR/moal_imx93.ko"

printf 'WRONGVERSION\n' > "$SYS_MODULE/mlan/version"
expect_rc "module verifier rejects loaded version mismatch" 1 \
    env WIFI_SYS_MODULE_ROOT="$SYS_MODULE" "$BOARD_CONFIG" --verify-loaded imx93 \
        "$KO_DIR/mlan_imx93.ko" "$KO_DIR/moal_imx93.ko"
grep -Fq 'field=version expected=543.p18 actual=WRONGVERSION' "$MODULE_LOG" \
    && pass "module mismatch log includes expected and actual metadata" \
    || fail "module mismatch log omits expected or actual metadata"
printf '543.p18\n' > "$SYS_MODULE/mlan/version"

printf 'WRONGSRC\n' > "$SYS_MODULE/moal/srcversion"
expect_rc "module verifier rejects loaded srcversion mismatch" 1 \
    env WIFI_SYS_MODULE_ROOT="$SYS_MODULE" "$BOARD_CONFIG" --verify-loaded imx93 \
        "$KO_DIR/mlan_imx93.ko" "$KO_DIR/moal_imx93.ko"
printf 'MOAL93SRC\n' > "$SYS_MODULE/moal/srcversion"

BAD_KO_DIR="$WORK/bad-ko"
mkdir -p "$BAD_KO_DIR"
cp "$KO_DIR/mlan_imx93.ko" "$BAD_KO_DIR/mlan_imx93.ko"
printf 'version=543.p18\0' > "$BAD_KO_DIR/moal_imx93.ko"
expect_rc "module verifier rejects missing KO metadata" 1 \
    env WIFI_SYS_MODULE_ROOT="$SYS_MODULE" "$BOARD_CONFIG" --verify-loaded imx93 \
        "$BAD_KO_DIR/mlan_imx93.ko" "$BAD_KO_DIR/moal_imx93.ko"
printf 'version=543.p18\0version=duplicate\0srcversion=MOAL93SRC\0' \
    > "$BAD_KO_DIR/moal_imx93.ko"
expect_rc "module verifier rejects duplicate KO metadata" 1 \
    env WIFI_SYS_MODULE_ROOT="$SYS_MODULE" "$BOARD_CONFIG" --verify-loaded imx93 \
        "$BAD_KO_DIR/mlan_imx93.ko" "$BAD_KO_DIR/moal_imx93.ko"
printf 'version=543.p18\0version=\0srcversion=MOAL93SRC\0' \
    > "$BAD_KO_DIR/moal_imx93.ko"
expect_rc "module verifier rejects trailing-empty duplicate KO metadata" 1 \
    env WIFI_SYS_MODULE_ROOT="$SYS_MODULE" "$BOARD_CONFIG" --verify-loaded imx93 \
        "$BAD_KO_DIR/mlan_imx93.ko" "$BAD_KO_DIR/moal_imx93.ko"

jq '.global.BOARD_TYPE="imx93"
    | .global.BUS_TYPE="sdio"
    | .mcp.iio_device="/tmp/stale-iio"' \
    "$TEMPLATE" > "$WORK/board-imx8.json"
BOARD_CONF_UID=$(id -u)
BOARD_CONF_GID=$(id -g)
chmod 0644 "$WORK/board-imx8.json"
if [ "$BOARD_CONF_UID" -eq 0 ]; then
    BOARD_CONF_UID=12345
    BOARD_CONF_GID=12346
    chown "$BOARD_CONF_UID:$BOARD_CONF_GID" "$WORK/board-imx8.json"
fi
if WIFI_SOC_ID_PATH="$SOC_IMX8" \
   "$BOARD_CONFIG" "$WORK/board-imx8.json" >/dev/null 2>&1; then
    pass "imx8 board config succeeds on package template"
else
    fail "imx8 board config succeeds on package template"
fi
expect_eq "detected imx8 identity replaces stale persisted board facts" \
    'imx8mm pcie' \
    "$(jq -r '.global | "\(.BOARD_TYPE) \(.BUS_TYPE)"' \
        "$WORK/board-imx8.json" 2>/dev/null)"
if [ "$(jq -r '.mcp.iio_device' "$WORK/board-imx8.json" 2>/dev/null)" != "/tmp/stale-iio" ]; then
    pass "detected IIO path replaces stale persisted path"
else
    fail "detected IIO path replaces stale persisted path"
fi
expect_eq "board normalization preserves existing mode" \
    '644' "$(stat -c '%a' "$WORK/board-imx8.json")"
expect_eq "board normalization preserves existing uid/gid" \
    "$BOARD_CONF_UID:$BOARD_CONF_GID" \
    "$(stat -c '%u:%g' "$WORK/board-imx8.json")"

# factory reset은 postinst migrate 없이 template+board stage만 타므로, 제품
# antcfgnss(현행 0x1111) 중화는 board normalization에서도 일어나야 한다 (#221 P1).
expect_eq "board normalization disables product antcfgnss on imx8" \
    'false' "$(jq -r '.mlan0.antcfgnss.enabled' "$WORK/board-imx8.json" 2>/dev/null)"
expect_eq "board normalization keeps neutralized antcfgnss value (log-only)" \
    '0x1111' "$(jq -r '.mlan0.antcfgnss.value' "$WORK/board-imx8.json" 2>/dev/null)"
jq '.mlan0.antcfgnss = {enabled: true, value: "0x2211"}' \
    "$TEMPLATE" > "$WORK/board-imx8-custom-nss.json"
if WIFI_SOC_ID_PATH="$SOC_IMX8" \
   "$BOARD_CONFIG" "$WORK/board-imx8-custom-nss.json" >/dev/null 2>&1; then
    pass "imx8 board config succeeds on custom antcfgnss"
else
    fail "imx8 board config succeeds on custom antcfgnss"
fi
expect_eq "board normalization preserves custom antcfgnss on imx8" \
    'true 0x2211' \
    "$(jq -r '.mlan0.antcfgnss | "\(.enabled) \(.value)"' \
        "$WORK/board-imx8-custom-nss.json" 2>/dev/null)"
cp "$TEMPLATE" "$WORK/board-imx93-nss.json"
if WIFI_SOC_ID_PATH="$SOC_IMX93" \
   "$BOARD_CONFIG" "$WORK/board-imx93-nss.json" >/dev/null 2>&1; then
    pass "imx93 board config succeeds on package template"
else
    fail "imx93 board config succeeds on package template"
fi
expect_eq "board normalization keeps product antcfgnss enabled on imx93" \
    'true 0x1111' \
    "$(jq -r '.mlan0.antcfgnss | "\(.enabled) \(.value)"' \
        "$WORK/board-imx93-nss.json" 2>/dev/null)"

MV_FAULT_BIN="$WORK/mv-fault-bin"
MV_FAULT_DIR="$WORK/board-mv-fault"
MV_CAPTURE="$WORK/mv-fault.log"
MV_FAULT_CONF="$MV_FAULT_DIR/wifi_init_conf.json"
MV_FAULT_ORIGINAL="$WORK/board-mv-fault.original.json"
mkdir -p "$MV_FAULT_BIN" "$MV_FAULT_DIR"
cat > "$MV_FAULT_BIN/mv" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$MV_CAPTURE"
exit 1
EOF
chmod +x "$MV_FAULT_BIN/mv"
cp "$TEMPLATE" "$MV_FAULT_CONF"
cp "$MV_FAULT_CONF" "$MV_FAULT_ORIGINAL"
expect_rc "board normalization fails closed when atomic rename fails" 1 \
    env PATH="$MV_FAULT_BIN:$PATH" MV_CAPTURE="$MV_CAPTURE" \
        WIFI_SOC_ID_PATH="$SOC_IMX8" "$BOARD_CONFIG" "$MV_FAULT_CONF"
if [ -s "$MV_CAPTURE" ]; then
    pass "rename-fault fixture reaches test-local failing mv"
else
    fail "rename-fault fixture does not reach test-local failing mv"
fi
if cmp -s "$MV_FAULT_ORIGINAL" "$MV_FAULT_CONF"; then
    pass "rename failure preserves original JSON byte-for-byte"
else
    fail "rename failure changes original JSON"
fi
expect_eq "rename failure removes only its temporary output" '' \
    "$(find "$MV_FAULT_DIR" -mindepth 1 -maxdepth 1 ! -name 'wifi_init_conf.json' -print)"

expect_rc "imx93 product scan profile accepts shipped defaults" 0 \
    wifi_fw_validate_product_scan_profile "$TEMPLATE" imx93
jq '.mlan0.antcfg.enabled=true | .mlan0.antcfg.tx="0x0303" | .mlan0.antcfg.rx="0x0101"' \
    "$TEMPLATE" > "$WORK/unsafe-antcfg.json"
expect_rc "imx93 product scan profile rejects re-enabled physical antcfg" 1 \
    wifi_fw_validate_product_scan_profile "$WORK/unsafe-antcfg.json" imx93
# 아래 두 축은 게이트 대상이 아니다 — 광고 Rx NSS 1SS 단독으로는 wedge 가 재현되지
# 않았고(docs/ant_rx_nss_scan_gate_2026-08-25.md:100), antcfgnss 는 apply 단계에서
# FW read-back 으로 이미 fail-closed 검증된다. 현장 튜닝을 막지 않는지 고정한다.
jq '.mlan0.antcfgnss.enabled=false' "$TEMPLATE" > "$WORK/tuned-nss-off.json"
expect_rc "imx93 product scan profile allows field-disabled antcfgnss" 0 \
    wifi_fw_validate_product_scan_profile "$WORK/tuned-nss-off.json" imx93
jq '.mlan0.antcfgnss.value="0x2222"' "$TEMPLATE" > "$WORK/tuned-nss-value.json"
expect_rc "imx93 product scan profile allows field-tuned antcfgnss value" 0 \
    wifi_fw_validate_product_scan_profile "$WORK/tuned-nss-value.json" imx93
jq '.mlan1.antcfgnss={enabled:true,value:"0x1111"}' "$TEMPLATE" \
    > "$WORK/unsafe-mlan1-nss.json"
expect_rc "imx93 product scan profile rejects adapter overwrite from mlan1 antcfgnss" 1 \
    wifi_fw_validate_product_scan_profile "$WORK/unsafe-mlan1-nss.json" imx93
# mcs_tier 는 MCS/NSS 튜닝 값이고 wedge 와 인과가 없다 — 게이트가 막지 않아야 한다.
jq '.mlan0.mcs_tier.he="both 9" | .mlan0.mcs_tier.ht="7"' "$TEMPLATE" \
    > "$WORK/tuned-mcs.json"
expect_rc "imx93 product scan profile allows field-tuned mcs_tier" 0 \
    wifi_fw_validate_product_scan_profile "$WORK/tuned-mcs.json" imx93
jq '.mlan1.antcfg.enabled=true' "$TEMPLATE" > "$WORK/unsafe-mlan1-antcfg.json"
expect_rc "imx93 product scan profile rejects adapter overwrite from mlan1" 1 \
    wifi_fw_validate_product_scan_profile "$WORK/unsafe-mlan1-antcfg.json" imx93
expect_rc "imx93 variant board name cannot bypass product scan profile" 1 \
    wifi_fw_validate_product_scan_profile "$WORK/unsafe-antcfg.json" imx93-revA
expect_rc "imx8 skips imx93-only product scan profile" 0 \
    wifi_fw_validate_product_scan_profile "$WORK/custom-antcfg.json" imx8mm

grep -q 'migrate_product_antcfg /usr/local/etc/wifi_init_conf.json "$BOARD_TYPE" || exit 1' "$POSTINST" \
    && pass "postinst gates product antcfg migration by detected board" \
    || fail "postinst does not gate product antcfg migration by detected board"

# ===== postinst 마이그레이션 세 곳은 바꿀 것이 없으면 쓰지도 기록하지도 않는다(#507 항목 2) =====
# json_merge 가 설치마다 설치본을 다시 쓰므로 "쓰기 없음"은 postinst 함수 단위로만 볼 수 있다.
# postinst 의 함수 원문을 꺼내 돌린다. 바꾸는 것은 lib 경로(호스트에 /usr/local/scripts 가 없다)와
# chown·sync 대역(root 가 아니면 chown root 가 실패한다)뿐이다. 세 함수 모두 임시 파일을 mv 해
# 쓰므로 썼다면 inode 가 바뀐다. 바꿀 것이 있는 입력의 경우가 이 검출의 양성 대조다.
PI_DEFS="$WORK/postinst-migrations.sh"
PI_LIB_PATH=/usr/local/scripts/wifi_fw_config_lib.sh
pi_fn() {
    awk -v head="$1() {" '$0 == head {p = 1} p {print} p && $0 == "}" {exit}' "$POSTINST"
}
for _fn in json_content_unchanged json_object_ok atomic_json_install migrate_product_antcfg \
           normalize_legacy_mcs_tier cleanup_retired_roaming_keys; do
    pi_fn "$_fn"
done | sed "s#$PI_LIB_PATH#$LIB#g" > "$PI_DEFS"
for _fn in json_object_ok atomic_json_install migrate_product_antcfg normalize_legacy_mcs_tier \
           cleanup_retired_roaming_keys; do
    grep -q "^$_fn() {" "$PI_DEFS" \
        && pass "postinst function extracted: $_fn" \
        || fail "postinst function extracted: $_fn"
done
expect_eq "postinst migrations source the repo lib in the test" 2 \
    "$(grep -c "^  \. $LIB\$" "$PI_DEFS")"

# pi_run <로그 파일> <함수> <인자...>: 대역을 깐 bash 에서 꺼낸 함수를 돌리고 종료 코드를 돌려준다.
pi_run() {
    local capture="$1"
    shift
    LOGGER_CAPTURE="$capture" bash -c \
        'tag=postinst; KEY=PKG; chown() { :; }; sync() { :; }; . "$1"; shift; "$@"' \
        _ "$PI_DEFS" "$@" >/dev/null 2>&1
}
# pi_setup <경우> <jq 식>: 템플릿에 식을 적용한 설치본을 경우마다 다른 디렉터리에 만든다.
pi_setup() {
    local dir="$WORK/pi/$1"
    mkdir -p "$dir"
    jq "$2" "$TEMPLATE" > "$dir/wifi_init_conf.json" && printf '%s\n' "$dir/wifi_init_conf.json"
}
# pi_case <이름> <함수> <설치본> <바뀌어야 하면 1> <바꿨을 때의 로그 문구> [함수의 나머지 인자...]
pi_case() {
    local name="$1" fn="$2" file="$3" changes="$4" msg="$5" log rc ino0 sum0 ino1 sum1
    shift 5
    log="$file.logger"
    : > "$log"
    ino0=$(stat -c %i "$file"); sum0=$(sha256sum < "$file")
    pi_run "$log" "$fn" "$file" "$@"
    rc=$?
    ino1=$(stat -c %i "$file"); sum1=$(sha256sum < "$file")
    expect_eq "$name: rc" 0 "$rc"
    if [ "$changes" = 1 ]; then
        [ "$ino1" != "$ino0" ] && [ "$sum1" != "$sum0" ] \
            && pass "$name: rewrites the installed file" \
            || fail "$name: rewrites the installed file"
        grep -Fq "$msg" "$log" \
            && pass "$name: logs the change" \
            || fail "$name: logs the change"
    else
        [ "$ino1" = "$ino0" ] && [ "$sum1" = "$sum0" ] \
            && pass "$name: leaves the installed file untouched" \
            || fail "$name: leaves the installed file untouched (inode $ino0 -> $ino1)"
        [ -s "$log" ] \
            && fail "$name: logs nothing (got: $(head -n 1 "$log"))" \
            || pass "$name: logs nothing"
    fi
    expect_eq "$name: no temporary file left" 1 \
        "$(find "$(dirname "$file")" -maxdepth 1 -name 'wifi_init_conf.json*' ! -name '*.logger' | wc -l)"
}

PI_FILE=$(pi_setup antcfg-done-imx93 '.')
wifi_fw_migrate_product_antcfg_json "$TEMPLATE" imx93 > "$PI_FILE"
pi_case "postinst antcfg migration, already migrated (imx93)" migrate_product_antcfg "$PI_FILE" 0 \
    "migrated product antcfg compatibility values" imx93
PI_FILE=$(pi_setup antcfg-done-imx8mm '.')
wifi_fw_migrate_product_antcfg_json "$TEMPLATE" imx8mm > "$PI_FILE"
pi_case "postinst antcfg migration, already migrated (imx8mm)" migrate_product_antcfg "$PI_FILE" 0 \
    "migrated product antcfg compatibility values" imx8mm
PI_FILE=$(pi_setup antcfg-legacy '.mlan0.antcfg = {enabled: true, tx: "0x0101", rx: "0x0101"}')
pi_case "postinst antcfg migration, legacy physical 1x1" migrate_product_antcfg "$PI_FILE" 1 \
    "migrated product antcfg compatibility values" imx93
expect_eq "postinst antcfg migration, legacy physical 1x1: antcfg cleared" 'false  ' \
    "$(jq -r '.mlan0.antcfg | "\(.enabled) \(.tx) \(.rx)"' "$PI_FILE")"

PI_FILE=$(pi_setup mcs-done '.')
wifi_fw_normalize_legacy_mcs_json "$TEMPLATE" > "$PI_FILE"
pi_case "postinst MCS normalization, already normalized" normalize_legacy_mcs_tier "$PI_FILE" 0 \
    "normalized legacy numeric MCS values"
PI_FILE=$(pi_setup mcs-legacy '.mlan0.mcs_tier.ht = 7')
pi_case "postinst MCS normalization, legacy numeric ht" normalize_legacy_mcs_tier "$PI_FILE" 1 \
    "normalized legacy numeric MCS values"
expect_eq "postinst MCS normalization, legacy numeric ht: ht is a string" 'string 7' \
    "$(jq -r '.mlan0.mcs_tier.ht | "\(type) \(.)"' "$PI_FILE")"

PI_FILE=$(pi_setup roam-clean '.')
pi_case "postinst roaming cleanup, no retired key" cleanup_retired_roaming_keys "$PI_FILE" 0 \
    "removed retired roaming keys"
PI_FILE=$(pi_setup roam-retired '.mlan0.roaming.LOAD_BASED_ROAM = true')
pi_case "postinst roaming cleanup, retired key present" cleanup_retired_roaming_keys "$PI_FILE" 1 \
    "removed retired roaming keys"
expect_eq "postinst roaming cleanup, retired key present: key removed" false \
    "$(jq -r '.mlan0.roaming | has("LOAD_BASED_ROAM")' "$PI_FILE")"

# ===== postinst 는 비었거나 JSON 객체 하나가 아닌 내용으로 설치본을 바꾸지 않는다(#536) =====
# jq 1.6 의 `jq empty` 는 빈 파일·공백·개행·문서 두 개에 0 을 돌려준다. 설치본이 비었거나 공백뿐이면
# 마이그레이션이 빈 결과를 종료 코드 0 으로 내고, atomic_json_install 은 그것을 개행 하나로 썼으며
# cleanup_retired_roaming_keys 는 빈 결과를 "바뀜"으로 보고 설치본을 덮었다.
# pi_keep <이름> <설치본> <기대 rc> <함수와 인자...>: 설치본의 inode·내용이 그대로이고 임시 파일이 없는지 본다.
pi_keep() {
    local name="$1" file="$2" want="$3" log rc ino0 sum0
    shift 3
    log="$file.logger"
    : > "$log"
    ino0=$(stat -c %i "$file"); sum0=$(sha256sum < "$file")
    pi_run "$log" "$@"
    rc=$?
    expect_eq "$name: rc" "$want" "$rc"
    [ "$(stat -c %i "$file")" = "$ino0" ] && [ "$(sha256sum < "$file")" = "$sum0" ] \
        && pass "$name: keeps the installed file" \
        || fail "$name: keeps the installed file"
    expect_eq "$name: no temporary file left" 1 \
        "$(find "$(dirname "$file")" -maxdepth 1 -name 'wifi_init_conf.json*' ! -name '*.logger' | wc -l)"
}
PI_FILE=$(pi_setup install-guard '.')
for _bad in empty whitespace two-docs; do
    case "$_bad" in
        empty) _content='' ;;
        whitespace) _content='   ' ;;
        two-docs) _content=$(printf '{}\n{}') ;;
    esac
    pi_keep "postinst atomic_json_install, $_bad content" "$PI_FILE" 1 \
        atomic_json_install "$_content" "$PI_FILE"
done
# 양성 대조: 객체 하나는 지금처럼 쓴다(inode 가 바뀌고 내용이 그 객체다).
_ino0=$(stat -c %i "$PI_FILE")
pi_run "$PI_FILE.logger" atomic_json_install '{"a": 1}' "$PI_FILE"
expect_eq "postinst atomic_json_install, one object: rc" 0 "$?"
expect_eq "postinst atomic_json_install, one object: written" '{"a":1} changed' \
    "$(jq -c . "$PI_FILE") $([ "$(stat -c %i "$PI_FILE")" != "$_ino0" ] && echo changed)"
for _bad in empty whitespace; do
    PI_FILE=$(pi_setup "guard-$_bad" '.')
    if [ "$_bad" = empty ]; then : > "$PI_FILE"; else printf '  \n' > "$PI_FILE"; fi
    pi_keep "postinst antcfg migration, $_bad installed file" "$PI_FILE" 1 \
        migrate_product_antcfg "$PI_FILE" imx93
    pi_keep "postinst MCS normalization, $_bad installed file" "$PI_FILE" 1 \
        normalize_legacy_mcs_tier "$PI_FILE"
    pi_keep "postinst roaming cleanup, $_bad installed file" "$PI_FILE" 0 \
        cleanup_retired_roaming_keys "$PI_FILE"
    grep -Fq "keep existing $PI_FILE" "$PI_FILE.logger" \
        && pass "postinst roaming cleanup, $_bad installed file: logs that it kept the file" \
        || fail "postinst roaming cleanup, $_bad installed file: logs that it kept the file"
done

# ===== postinst 의 JSON 객체 판정은 json_object_ok 한 곳이고 lib 의 wifi_json_object_ok 와 같은 식이다(#540) =====
# postinst 는 wifi_init_config_lib.sh 를 source 하지 않아 식을 따로 적는다. 두 원문에서 jq 호출
# (옵션과 프로그램)을 꺼내 바이트 단위로 비교하고, postinst 가 그 프로그램을 helper 밖에 다시 적지 않는지 본다.
# jq_call_of <파일> <함수>: 함수 본문의 jq 호출(`jq <옵션> '<프로그램>'`)을 한 줄에 하나씩 낸다.
jq_call_of() {
    awk -v head="$2() {" '$0 == head {p = 1} p {print} p && $0 == "}" {exit}' "$1" \
        | grep -o "jq [^']*'[^']*'"
}
_lib_call=$(jq_call_of "$SCRIPT_DIR/wifi_init_config_lib.sh" wifi_json_object_ok)
_pi_call=$(jq_call_of "$POSTINST" json_object_ok)
expect_eq "postinst json_object_ok and lib wifi_json_object_ok: one jq call each" "1 1" \
    "$(printf '%s\n' "$_lib_call" | grep -c '^jq ') $(printf '%s\n' "$_pi_call" | grep -c '^jq ')"
[ -n "$_lib_call" ] && [ "$_pi_call" = "$_lib_call" ] \
    && pass "postinst json_object_ok uses the jq call of wifi_json_object_ok byte for byte" \
    || fail "postinst json_object_ok uses the jq call of wifi_json_object_ok byte for byte (lib: $_lib_call; postinst: $_pi_call)"
_prog=${_lib_call#*\'}
_prog=${_prog%\'}
expect_eq "postinst writes the object-check jq program only in json_object_ok" 1 \
    "$(grep -cF -- "$_prog" "$POSTINST")"
# 판정 자체: 빈·공백·문서 두 개는 거부하고 객체 하나는 통과한다(jq 버전과 무관해야 한다).
_dir="$WORK/pi/object-ok"
mkdir -p "$_dir"
for _case in empty whitespace two-docs one-object; do
    case "$_case" in
        empty) : > "$_dir/$_case.json"; _want=1 ;;
        whitespace) printf '  \n' > "$_dir/$_case.json"; _want=1 ;;
        two-docs) printf '{}\n{}\n' > "$_dir/$_case.json"; _want=1 ;;
        one-object) printf '{"a": 1}\n' > "$_dir/$_case.json"; _want=0 ;;
    esac
    pi_run "$_dir/$_case.logger" json_object_ok "$_dir/$_case.json"
    expect_eq "postinst json_object_ok, $_case: rc" "$_want" "$?"
done

# ===== 설정 객체 판정의 사본도 모두 lib 의 wifi_json_object_ok 와 같은 jq 호출이다(#542) =====
# lib 을 source 하지 않는 스크립트 다섯도 postinst 처럼 json_object_ok 사본을 둔다. 사본마다 jq 호출이
# 하나이고 lib 과 바이트 단위로 같으며 그 프로그램을 함수 밖에 다시 적지 않는지 본다. dist/wlan 에서
# 그 프로그램이 나오는 파일은 lib·postinst·이 다섯뿐이어야 한다(새 사본은 OBJ_COPIES 에 넣어야 한다).
DIST_WLAN=$(CDPATH= cd -- "$SCRIPT_DIR/../../.." && pwd)
OBJ_COPIES="usr/local/scripts/wifi_acl.sh usr/local/scripts/wifi_cal_backup.sh
usr/local/scripts/wifi_conf_preserve.sh usr/local/scripts/wifi_config_backup.sh
usr/local/scripts/wifi_factory_reset_lib.sh"
for _copy in $OBJ_COPIES; do
    _call=$(jq_call_of "$DIST_WLAN/$_copy" json_object_ok)
    expect_eq "$_copy json_object_ok: one jq call" 1 "$(printf '%s\n' "$_call" | grep -c '^jq ')"
    [ -n "$_lib_call" ] && [ "$_call" = "$_lib_call" ] \
        && pass "$_copy json_object_ok uses the jq call of wifi_json_object_ok byte for byte" \
        || fail "$_copy json_object_ok uses the jq call of wifi_json_object_ok byte for byte (lib: $_lib_call; copy: $_call)"
    expect_eq "$_copy writes the object-check jq program only in json_object_ok" 1 \
        "$(grep -cF -- "$_prog" "$DIST_WLAN/$_copy")"
done
expect_eq "lib writes the object-check jq program only in wifi_json_object_ok" 1 \
    "$(grep -cF -- "$_prog" "$SCRIPT_DIR/wifi_init_config_lib.sh")"
expect_eq "dist/wlan files that write the object-check jq program" \
    "$(printf '%s\n' DEBIAN/postinst usr/local/scripts/wifi_init_config_lib.sh $OBJ_COPIES | LC_ALL=C sort)" \
    "$(cd "$DIST_WLAN" && grep -rlF --exclude='*_test.sh' --exclude-dir=tests -- "$_prog" . \
        | sed 's#^\./##' | LC_ALL=C sort)"
# 이 파일들에 jq 종료 코드만 보는 옛 유효성 게이트(`jq empty`·`jq -e .`·`jq -e 'type == "object"'`)가
# 다시 생기면 실패한다. 주석 줄은 보지 않는다. 허용 목록은 logger update_policy 의 `jq empty` 하나다
# (빈 렌더 결과는 바로 뒤 wifi_json_object_ok 가 막는다, #536).
_old_gates=$(cd "$DIST_WLAN" && for _f in DEBIAN/postinst usr/local/scripts/wifi_init_config_lib.sh \
        usr/local/scripts/wifi_logger_control.sh $OBJ_COPIES; do
    awk -v f="$_f" '!/^[[:space:]]*#/ && /jq empty|jq -e ["'\'']?\.["'\'']?([[:space:]]|$)|jq -e '\''type == "object"'\''/ {
        sub(/^[[:space:]]+/, ""); print f ": " $0 }' "$_f"
done)
expect_eq "object-check files have no jq exit-code-only validity gate outside the allow-list" \
    'usr/local/scripts/wifi_logger_control.sh: jq empty "$JSON" 2>/dev/null || {' "$_old_gates"

# ===== wifi_acl.sh apply 는 빈·공백·문서 두 개 설정에서 규칙을 그대로 두고 1 로 끝난다(#542) =====
# 예전 게이트(`jq -e .`)는 그 입력을 통과시켜(빈·공백은 jq 1.6, 문서 두 개는 두 버전) enabled 를 false 로
# 읽고 적용 중인 nft 테이블을 지웠다. nft 대역은 호출 인자를 기록한다. 깨진 JSON 은 예전부터 malformed
# 경로였고(보존 확인), 정상 설정이 nft 를 부르는 경우가 대역의 양성 대조다.
ACL_DIR="$WORK/acl"
mkdir -p "$ACL_DIR/bin"
printf '#!/bin/sh\nexit 0\n' > "$ACL_DIR/bin/logger"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$ACL_NFT_CALLS"\ncat >/dev/null\nexit 0\n' > "$ACL_DIR/nft"
chmod +x "$ACL_DIR/bin/logger" "$ACL_DIR/nft"
acl_apply() {
    : > "$ACL_DIR/nft.calls"
    PATH="$ACL_DIR/bin:$PATH" WIFI_INIT_CONF_JSON="$ACL_DIR/conf.json" WIFI_ACL_NFT="$ACL_DIR/nft" \
        ACL_NFT_CALLS="$ACL_DIR/nft.calls" bash "$SCRIPT_DIR/wifi_acl.sh" apply 2> "$ACL_DIR/stderr"
}
for _case in broken empty whitespace two-docs; do
    case "$_case" in
        broken) printf '{' > "$ACL_DIR/conf.json" ;;
        empty) : > "$ACL_DIR/conf.json" ;;
        whitespace) printf '  \n' > "$ACL_DIR/conf.json" ;;
        two-docs) printf '{"mgmt_acl":{"enabled":false}}\n{"mgmt_acl":{"enabled":false}}\n' > "$ACL_DIR/conf.json" ;;
    esac
    acl_apply
    expect_eq "wifi_acl apply, $_case config: rc 1, nft untouched, malformed logged" "1 0 1" \
        "$? $(wc -l < "$ACL_DIR/nft.calls") $(grep -c 'parse failed (malformed) - rules unchanged' "$ACL_DIR/stderr")"
done
printf '{"mgmt_acl":{"enabled":false}}\n' > "$ACL_DIR/conf.json"
acl_apply
expect_eq "wifi_acl apply, valid disabled config: rc 0, clears its table once" "0 -f -" \
    "$? $(cat "$ACL_DIR/nft.calls")"

# ===== 실제 설치 순서(json_merge → 세 마이그레이션)에서도 재설치가 쓰지도 기록하지도 않는다(#507) =====
# 위 경우들은 json_merge 를 거치지 않는다. postinst 는 json_merge 로 템플릿을 설치본에 깊게 병합한 뒤
# 마이그레이션을 부르므로, 템플릿이 마이그레이션이 지우는 키를 가지면 병합이 매번 되살리고
# 마이그레이션이 매번 지워 같은 내용을 다시 쓴다. json_merge 는 내용이 같아도 매번 다시 쓰므로
# 판정은 마이그레이션 호출마다 그 직전·직후로 한다. 출하 템플릿과 postinst 원문을 쓴다.
{
    sed -n "/^JSON_MERGE_JQ='/,/^'\$/p" "$POSTINST"
    pi_fn json_merge
} | sed "s#$PI_LIB_PATH#$LIB#g" >> "$PI_DEFS"
expect_eq "postinst JSON_MERGE_JQ extracted" "1 1" \
    "$(grep -c "^JSON_MERGE_JQ='" "$PI_DEFS") $(grep -c 'def cpaths' "$PI_DEFS")"
grep -q '^json_merge() {' "$PI_DEFS" \
    && pass "postinst function extracted: json_merge" \
    || fail "postinst function extracted: json_merge"

# pi_install <설치본> <보드>: json_merge 와 세 마이그레이션을 postinst 순서로 돌리고, 마이그레이션마다
# "<함수> kept|rewritten <로그 줄 수>" 를 한 줄씩 출력한다.
pi_install() {
    local file="$1" board="$2" fn log ino0 ino1 sum0 sum1
    pi_run "$file.merge.log" json_merge "$TEMPLATE" "$file" || { echo "json_merge failed"; return 1; }
    for fn in migrate_product_antcfg normalize_legacy_mcs_tier cleanup_retired_roaming_keys; do
        log="$file.$fn.log"
        : > "$log"
        ino0=$(stat -c %i "$file"); sum0=$(sha256sum < "$file")
        if [ "$fn" = migrate_product_antcfg ]; then
            pi_run "$log" "$fn" "$file" "$board"
        else
            pi_run "$log" "$fn" "$file"
        fi
        ino1=$(stat -c %i "$file"); sum1=$(sha256sum < "$file")
        if [ "$ino0" = "$ino1" ] && [ "$sum0" = "$sum1" ]; then
            printf '%s kept %s\n' "$fn" "$(wc -l < "$log")"
        else
            printf '%s rewritten %s\n' "$fn" "$(wc -l < "$log")"
        fi
    done
}
for _board in imx93 imx8mm; do
    _dir="$WORK/pi-order/$_board"
    mkdir -p "$_dir"
    pi_install "$_dir/wifi_init_conf.json" "$_board" > "$_dir/install1.txt"
    pi_install "$_dir/wifi_init_conf.json" "$_board" > "$_dir/install2.txt"
    for _fn in migrate_product_antcfg normalize_legacy_mcs_tier cleanup_retired_roaming_keys; do
        expect_eq "postinst install order, reinstall ($_board): $_fn keeps the file and logs nothing" \
            "$_fn kept 0" "$(grep "^$_fn " "$_dir/install2.txt")"
    done
done
_dir="$WORK/pi-order/stale-empty-verify"
mkdir -p "$_dir"
jq '.mlan1.antcfg.verify = {physical_tx: "", physical_rx: "", user_htstream: ""}' \
    "$WORK/pi-order/imx93/wifi_init_conf.json" > "$_dir/wifi_init_conf.json"
pi_install "$_dir/wifi_init_conf.json" imx93 > "$_dir/install1.txt"
pi_install "$_dir/wifi_init_conf.json" imx93 > "$_dir/install2.txt"
expect_eq "postinst install order, stale empty mlan1 verify: antcfg rewrites once" \
    "migrate_product_antcfg rewritten 1" "$(grep '^migrate_product_antcfg ' "$_dir/install1.txt")"
expect_eq "postinst install order, stale empty mlan1 verify: then settles" \
    "migrate_product_antcfg kept 0" "$(grep '^migrate_product_antcfg ' "$_dir/install2.txt")"
# 템플릿이 마이그레이션이 지우는 경로를 가지면 위의 왕복이 생긴다. 어느 경로가 문제인지 바로 보이게 한다.
for _board in imx93 imx8mm; do
    expect_eq "antcfg migration removes no path of the shipped template ($_board)" '[]' \
        "$(wifi_fw_migrate_product_antcfg_json "$TEMPLATE" "$_board" \
            | jq -c --slurpfile t "$TEMPLATE" '($t[0] | [path(..)]) - [path(..)]')"
done
awk '/wifi_fw_apply_antcfg /{a=NR} /wifi_fw_apply_antcfgnss /{b=NR} END{exit !(a && b && b>a)}' \
    "$WIFI_INIT" \
    && pass "wifi_init applies antcfgnss after antcfg (ordering constraint)" \
    || fail "wifi_init applies antcfgnss after antcfg (ordering constraint)"
grep -q 'wifi_fw_validate_product_scan_profile "$WIFI_INIT_CONF_JSON" "$BOARD_TYPE"' "$WIFI_INIT" \
    && pass "wifi_init enforces board-qualified product scan profile" \
    || fail "wifi_init does not enforce board-qualified product scan profile"

expect_rc "static rate config valid" 0 wifi_fw_validate_rate_config "$CONF" mlan0
expect_rc "dynamic rate config valid" 0 wifi_fw_validate_rate_config "$CONF" mlan1
expect_rc "rate apply succeeds" 0 wifi_fw_apply_rate "$CONF" mlan0
expect_eq "rate SET uses configured values" '1 70 90 10' "$(cat "$STATE/mlan0.rate")"

jq '.mlan0.rate_adapt |= del(.high_thresh)' "$CONF" > "$WORK/partial.json"
expect_rc "partial rate section rejected" 1 wifi_fw_validate_rate_config "$WORK/partial.json" mlan0
rm -f "$STATE/mlan0.rate"
expect_rc "partial rate section is skipped without fallback" 0 wifi_fw_apply_rate "$WORK/partial.json" mlan0
expect_eq "partial rate emitted no SET" 'no' "$([ -e "$STATE/mlan0.rate" ] && echo yes || echo no)"

jq '.mlan0.rate_adapt.low_thresh=90 | .mlan0.rate_adapt.high_thresh=70' "$CONF" > "$WORK/bad-order.json"
expect_rc "rate low must be less than high" 1 wifi_fw_validate_rate_config "$WORK/bad-order.json" mlan0
jq '.mlan0.rate_adapt.low_thresh=255 | .mlan0.rate_adapt.high_thresh=90' "$CONF" > "$WORK/half-dynamic.json"
expect_rc "dynamic rate requires both thresholds 255" 1 wifi_fw_validate_rate_config "$WORK/half-dynamic.json" mlan0
jq '.mlan0.rate_adapt.interval_ms=105' "$CONF" > "$WORK/bad-interval.json"
expect_rc "rate interval must be 10ms multiple" 1 wifi_fw_validate_rate_config "$WORK/bad-interval.json" mlan0
# moal 은 SR(mode 1)에서 10 ms 단위 주기 10..0xffff 만 받는다 — ms 로 100..655350. 범위 밖
# 값은 SET 이 거부돼 임계값까지 섹션 전체가 FW 기본값으로 남으므로 저장·부팅 검증에서
# 막는다(#461). $CONF 의 mlan0 은 mode 1 이다.
for _iv in 10 90 655360; do
    jq ".mlan0.rate_adapt.interval_ms=$_iv" "$CONF" > "$WORK/interval-$_iv.json"
    expect_rc "rate interval ${_iv}ms outside driver range rejected" 1 \
        wifi_fw_validate_rate_config "$WORK/interval-$_iv.json" mlan0
done
for _iv in 100 655350; do
    jq ".mlan0.rate_adapt.interval_ms=$_iv" "$CONF" > "$WORK/interval-$_iv.json"
    expect_rc "rate interval ${_iv}ms at driver boundary accepted" 0 \
        wifi_fw_validate_rate_config "$WORK/interval-$_iv.json" mlan0
done
# legacy(mode 0)에서는 드라이버가 임계값·주기를 검사하지도 쓰지도 않는다(SR 블록 밖).
# 범위 검사를 걸면 종전에 받던 저장 설정이 업그레이드 뒤 부팅에서 섹션째 건너뛰어지므로
# mode 0 은 종전 규칙(양수·10 ms 배수)만 본다(#461 리뷰 A-R1-001).
for _iv in 10 90 655360; do
    jq ".mlan0.rate_adapt.mode=0 | .mlan0.rate_adapt.interval_ms=$_iv" "$CONF" > "$WORK/legacy-interval-$_iv.json"
    expect_rc "legacy rate interval ${_iv}ms keeps the pre-range rule" 0 \
        wifi_fw_validate_rate_config "$WORK/legacy-interval-$_iv.json" mlan0
done
for _iv in 0 105; do
    jq ".mlan0.rate_adapt.mode=0 | .mlan0.rate_adapt.interval_ms=$_iv" "$CONF" > "$WORK/legacy-interval-$_iv.json"
    expect_rc "legacy rate interval ${_iv}ms still needs a positive 10ms multiple" 1 \
        wifi_fw_validate_rate_config "$WORK/legacy-interval-$_iv.json" mlan0
done
rm -f "$STATE/mlan0.rate"
expect_rc "legacy rate with 10ms interval applies at boot" 0 wifi_fw_apply_rate "$WORK/legacy-interval-10.json" mlan0
expect_eq "legacy rate section is SET, not skipped" '0 70 90 1' "$(cat "$STATE/mlan0.rate" 2>/dev/null)"

# ── rate_adapt.enabled 게이트 ──────────────────────────────────────────────
# 기본 true(키 부재 = 종전 동작). false면 SET 자체를 하지 않으며, 남는 값은 FW 기본값이
# 아니라 마지막 SET값이다(콜드부팅 후에만 FW 기본값 — 2026-08-28 실측).
# 값 검증은 enabled 와 독립이어야 한다 — 아니면 꺼둔 iface 에 대해 `wifi <iface> rate`가
# 유효한 값을 거부한다(CLI 가 같은 validate 를 공유하므로).
rm -f "$STATE/mlan0.rate"
expect_rc "absent enabled defaults to on" 0 wifi_fw_apply_rate "$CONF" mlan0
expect_eq "absent enabled emitted SET" '1 70 90 10' "$(cat "$STATE/mlan0.rate" 2>/dev/null)"

rm -f "$STATE/mlan0.rate"
jq '.mlan0.rate_adapt.enabled=true' "$CONF" > "$WORK/rate-on.json"
expect_rc "explicitly enabled rate applies" 0 wifi_fw_apply_rate "$WORK/rate-on.json" mlan0
expect_eq "enabled rate emitted SET" '1 70 90 10' "$(cat "$STATE/mlan0.rate" 2>/dev/null)"

rm -f "$STATE/mlan0.rate"
jq '.mlan0.rate_adapt.enabled=false' "$CONF" > "$WORK/rate-off.json"
expect_rc "disabled rate section applies cleanly" 0 wifi_fw_apply_rate "$WORK/rate-off.json" mlan0
expect_eq "disabled rate emitted no SET" 'no' "$([ -e "$STATE/mlan0.rate" ] && echo yes || echo no)"
expect_rc "disabled rate still validates values" 0 wifi_fw_validate_rate_config "$WORK/rate-off.json" mlan0

rm -f "$STATE/mlan0.rate"
jq '.mlan0.rate_adapt.enabled=0' "$CONF" > "$WORK/rate-zero.json"
expect_rc "non-true enabled treated as off" 0 wifi_fw_apply_rate "$WORK/rate-zero.json" mlan0
expect_eq "non-true enabled emitted no SET" 'no' "$([ -e "$STATE/mlan0.rate" ] && echo yes || echo no)"

expect_eq "template ships mlan0 rate_adapt.enabled" 'true' "$(jq -r '.mlan0.rate_adapt.enabled' "$TEMPLATE")"
expect_eq "template ships mlan1 rate_adapt.enabled" 'true' "$(jq -r '.mlan1.rate_adapt.enabled' "$TEMPLATE")"

# CLI 의 rate 쓰기는 통째 대입이면 동거 키(_comment/enabled)를 지운다 — 병합이어야 한다.
grep -qF '.[$iface].rate_adapt = ((.[$iface].rate_adapt // {}) + {' "$WIFI_CLI" \
    && pass "CLI merges rate_adapt instead of replacing" \
    || fail "CLI replaces rate_adapt object (동거 키 _comment/enabled 유실)"

_rate_merged=$(jq --arg iface mlan0 --argjson mode 0 --argjson low 10 \
        --argjson high 20 --argjson interval 50 '
        .[$iface].rate_adapt = ((.[$iface].rate_adapt // {}) + {
            mode: $mode, low_thresh: $low, high_thresh: $high, interval_ms: $interval
        })' "$TEMPLATE")
expect_eq "rate merge keeps enabled" 'true' \
    "$(printf '%s' "$_rate_merged" | jq -r '.mlan0.rate_adapt.enabled')"
expect_eq "rate merge keeps _comment" 'true' \
    "$(printf '%s' "$_rate_merged" | jq -r '(.mlan0.rate_adapt._comment | type) == "array"')"
expect_eq "rate merge updates values" '0 10 20 50' \
    "$(printf '%s' "$_rate_merged" | jq -r '.mlan0.rate_adapt | "\(.mode) \(.low_thresh) \(.high_thresh) \(.interval_ms)"')"

# ── antcfg (FW Tx/Rx 안테나 경로) ────────────────────────────────────────────
# mcs_tier 와 같은 opt-in — 지금까지 적용하지 않던 설정이라 기본으로 켜면 출하 기기의
# RF 경로가 통째로 바뀐다. 꺼져 있으면 SET 자체를 하지 않는다.
_ant() { jq --arg t "$2" --arg r "$3" ".mlan0.antcfg={enabled:$1, tx:\$t, rx:\$r}" "$CONF"; }
_ant_verified() {
    jq --arg t "$1" --arg r "$2" --arg ptx "$3" --arg prx "$4" --arg hs "$5" '
        .mlan0.antcfg={
            enabled:true,
            tx:$t,
            rx:$r,
            verify:{physical_tx:$ptx,physical_rx:$prx,user_htstream:$hs}
        }
    ' "$CONF"
}

rm -f "$STATE/mlan0.ant"
expect_rc "antcfg absent section skips" 0 wifi_fw_apply_antcfg "$CONF" mlan0
expect_eq "antcfg absent emitted no SET" 'no' "$([ -e "$STATE/mlan0.ant" ] && echo yes || echo no)"

_ant false 0x303 '' > "$WORK/ant-off.json"
expect_rc "antcfg disabled is not an error" 0 wifi_fw_apply_antcfg "$WORK/ant-off.json" mlan0
expect_eq "antcfg disabled emitted no SET" 'no' "$([ -e "$STATE/mlan0.ant" ] && echo yes || echo no)"
expect_rc "antcfg disabled reports rc=2 to validator" 2 wifi_fw_validate_antcfg_config "$WORK/ant-off.json" mlan0

_ant true 0x303 '' > "$WORK/ant-tx.json"
expect_rc "antcfg tx-only valid" 0 wifi_fw_validate_antcfg_config "$WORK/ant-tx.json" mlan0
rm -f "$STATE/mlan0.ant"
expect_rc "antcfg tx-only applies" 0 wifi_fw_apply_antcfg "$WORK/ant-tx.json" mlan0
expect_eq "antcfg tx-only omits rx arg" '0x303' "$(cat "$STATE/mlan0.ant" 2>/dev/null)"

_ant true 0x103 0x303 > "$WORK/ant-txrx.json"
rm -f "$STATE/mlan0.ant"
expect_rc "antcfg tx+rx applies" 0 wifi_fw_apply_antcfg "$WORK/ant-txrx.json" mlan0
expect_eq "antcfg tx+rx passes both args" '0x103 0x303' "$(cat "$STATE/mlan0.ant" 2>/dev/null)"

# 9098 FW는 비대칭 0x0303/0x0101 요청을 physical 0x0303/0x0303으로 정규화하고,
# 실제 Rx NSS 제한 의도는 user_htstream=0x2121에 보존한다. 요청값과 physical GET을
# 단순 비교하면 정상 상태를 실패로 판정하므로 세 값을 독립적으로 검증한다.
_ant_verified 0x0303 0x0101 0x0303 0x0303 0x2121 > "$WORK/ant-verified.json"
export ANTCFG_GET_TX=0x303 ANTCFG_GET_RX=0x303
export ANTCFG_GET_USER_HTSTREAM=0x2121
rm -f "$STATE/mlan0.ant"
expect_rc "antcfg accepts normalized physical paths with matching host NSS intent" 0 \
    wifi_fw_apply_antcfg "$WORK/ant-verified.json" mlan0

# 검증 불일치는 더 이상 부팅을 막지 않는다 — 재시도 후 err 로그와 미반영 마커로 남긴다.
export ANTCFG_GET_USER_HTSTREAM=0x2222
rm -rf "$WIFI_FW_UNAPPLIED_DIR"; : > "$LOG"
expect_rc "antcfg wrong host NSS intent does not block boot" 0 \
    wifi_fw_apply_antcfg "$WORK/ant-verified.json" mlan0
expect_eq "wrong intent retried up to the configured attempts" '3' \
    "$(grep -c 'antcfg not yet applied' "$LOG")"
expect_eq "wrong intent recorded in the unapplied marker" \
    'antcfg=user_htstream expected=0x2121 actual=0x2222' \
    "$(cat "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null)"

export ANTCFG_GET_USER_HTSTREAM=0x2121 ANTCFG_GET_RX=0x101
rm -rf "$WIFI_FW_UNAPPLIED_DIR"; : > "$LOG"
expect_rc "antcfg unexpected physical Rx does not block boot" 0 \
    wifi_fw_apply_antcfg "$WORK/ant-verified.json" mlan0
expect_eq "unexpected Rx recorded in the unapplied marker" \
    'antcfg=physical_rx expected=0x0303 actual=0x101' \
    "$(cat "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null)"

export ANTCFG_GET_RX=0x303 ANTCFG_NO_USER_HTSTREAM=1
rm -rf "$WIFI_FW_UNAPPLIED_DIR"; : > "$LOG"
expect_rc "antcfg missing host NSS intent does not block boot" 0 \
    wifi_fw_apply_antcfg "$WORK/ant-verified.json" mlan0
expect_eq "missing intent recorded as <missing>" \
    'antcfg=user_htstream expected=0x2121 actual=<missing>' \
    "$(cat "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null)"
grep -q 'antcfg NOT applied after' "$LOG" \
    && pass "antcfg final failure reported as err" \
    || fail "antcfg final failure reported as err"
unset ANTCFG_GET_TX ANTCFG_GET_RX ANTCFG_NO_USER_HTSTREAM ANTCFG_GET_USER_HTSTREAM

jq '.mlan0.antcfg.verify.user_htstream="invalid"' "$WORK/ant-verified.json" \
    > "$WORK/ant-verify-invalid.json"
expect_rc "antcfg rejects invalid verification contract" 1 \
    wifi_fw_validate_antcfg_config "$WORK/ant-verify-invalid.json" mlan0

_ant true 3 '' > "$WORK/ant-dec.json"
expect_rc "antcfg accepts decimal" 0 wifi_fw_validate_antcfg_config "$WORK/ant-dec.json" mlan0
_ant true 0xFFFF 0x1770 > "$WORK/ant-sad.json"
expect_rc "antcfg accepts SAD diversity form" 0 wifi_fw_validate_antcfg_config "$WORK/ant-sad.json" mlan0

# 0 은 어떤 경로도 선택하지 않아 RF 가 죽는다 — 무선이 유일한 접속 경로라 반드시 거부.
_ant true 0 '' > "$WORK/ant-zero.json"
expect_rc "antcfg rejects zero tx" 1 wifi_fw_validate_antcfg_config "$WORK/ant-zero.json" mlan0
_ant true 0x303 0 > "$WORK/ant-zero-rx.json"
expect_rc "antcfg rejects zero rx" 1 wifi_fw_validate_antcfg_config "$WORK/ant-zero-rx.json" mlan0
_ant true 0x10000 '' > "$WORK/ant-over.json"
expect_rc "antcfg rejects out-of-range tx" 1 wifi_fw_validate_antcfg_config "$WORK/ant-over.json" mlan0
_ant true 0xZZ '' > "$WORK/ant-hex.json"
expect_rc "antcfg rejects non-hex tx" 1 wifi_fw_validate_antcfg_config "$WORK/ant-hex.json" mlan0
# 선행 0 10진수 거부: bash 산술이 8진수로 읽어(010→8) 검증한 값과 mlanutl 에 전달되는
# 문자열("010")이 갈린다. hex(0x…)는 정상 경로이므로 함께 고정한다.
_ant true 010 '' > "$WORK/ant-oct.json"
expect_rc "antcfg rejects leading-zero decimal tx" 1 wifi_fw_validate_antcfg_config "$WORK/ant-oct.json" mlan0
_ant true 0x303 0377 > "$WORK/ant-oct-rx.json"
expect_rc "antcfg rejects leading-zero decimal rx" 1 wifi_fw_validate_antcfg_config "$WORK/ant-oct-rx.json" mlan0
_ant true 0x0303 '' > "$WORK/ant-hex-lead0.json"
expect_rc "antcfg still accepts 0x-prefixed hex" 0 wifi_fw_validate_antcfg_config "$WORK/ant-hex-lead0.json" mlan0
# 0x00303 은 값(771)이 범위 안이라 **자릿수 가드만이** 거부할 수 있다 — 0x10303 처럼
# 범위를 넘는 값으로는 범위 검사와 구분되지 않아 가드를 검증하지 못한다.
_ant true 0x00303 '' > "$WORK/ant-hex-long.json"
expect_rc "antcfg rejects hex wider than 16 bits" 1 wifi_fw_validate_antcfg_config "$WORK/ant-hex-long.json" mlan0
_ant true 0x10303 '' > "$WORK/ant-hex-over.json"
expect_rc "antcfg rejects hex above 0xFFFF" 1 wifi_fw_validate_antcfg_config "$WORK/ant-hex-over.json" mlan0
_ant true 0xFFFF '' > "$WORK/ant-hex-max.json"
expect_rc "antcfg accepts 4-digit hex boundary" 0 wifi_fw_validate_antcfg_config "$WORK/ant-hex-max.json" mlan0
_ant true '' '' > "$WORK/ant-empty.json"
expect_rc "antcfg rejects empty tx when enabled" 1 wifi_fw_validate_antcfg_config "$WORK/ant-empty.json" mlan0

rm -f "$STATE/mlan0.ant"
expect_rc "invalid antcfg is skipped without fallback" 0 wifi_fw_apply_antcfg "$WORK/ant-zero.json" mlan0
expect_eq "invalid antcfg emitted no SET" 'no' "$([ -e "$STATE/mlan0.ant" ] && echo yes || echo no)"

# 어댑터 단위 설정이므로 두 iface 값이 다르면 경고를 남긴다
jq '.mlan0.antcfg={enabled:true,tx:"0x303",rx:""} | .mlan1.antcfg={enabled:true,tx:"0x202",rx:""}' \
    "$CONF" > "$WORK/ant-conflict.json"
: > "$LOG"
rm -f "$STATE/mlan0.ant"
wifi_fw_apply_antcfg "$WORK/ant-conflict.json" mlan0 >/dev/null 2>&1
grep -q 'adapter-level setting' "$LOG" \
    && pass "antcfg warns when two ifaces disagree" \
    || fail "antcfg does not warn on adapter-level conflict"

jq '.mlan0.antcfg={enabled:true,tx:"0x303",rx:""} | .mlan1.antcfg={enabled:true,tx:"0x303",rx:""}' \
    "$CONF" > "$WORK/ant-same.json"
: > "$LOG"
wifi_fw_apply_antcfg "$WORK/ant-same.json" mlan0 >/dev/null 2>&1
grep -q 'adapter-level setting' "$LOG" \
    && fail "antcfg warns even when values match (오탐)" \
    || pass "antcfg does not warn when values match"

expect_eq "template ships mlan0 antcfg emptied (no RF_ANTENNA on boot)" 'false - - false' \
    "$(jq -r '[.mlan0.antcfg.enabled, .mlan0.antcfg.tx, .mlan0.antcfg.rx,
               (.mlan0.antcfg.verify != null)]
              | map(tostring | if . == "" then "-" else . end) | join(" ")' "$TEMPLATE")"
expect_eq "template ships mlan0 antcfgnss product contract" \
    'true 0x1111 0x1111' \
    "$(jq -r '.mlan0.antcfgnss
              | [.enabled, .value, .verify.user_htstream]
              | map(tostring) | join(" ")' "$TEMPLATE")"
expect_eq "template no longer ships fallback_antcfg" 'null' \
    "$(jq -r '.mlan0.antcfgnss.fallback_antcfg | tostring' "$TEMPLATE")"
expect_eq "template ships mlan1 antcfg disabled" 'false' "$(jq -r '.mlan1.antcfg.enabled' "$TEMPLATE")"
expect_eq "template ships mlan1 antcfgnss disabled" 'false' "$(jq -r '.mlan1.antcfgnss.enabled' "$TEMPLATE")"
grep -q 'wifi_fw_apply_antcfg "$WIFI_INIT_CONF_JSON" "$iface"' "$WIFI_INIT" \
    && pass "wifi_init delegates antcfg apply" \
    || fail "wifi_init does not delegate antcfg apply"
grep -Eq 'wifi_fw_apply_antcfg "\$WIFI_INIT_CONF_JSON" "\$iface"[[:space:]]*\|\|[[:space:]]*return 1' "$WIFI_INIT" \
    && pass "wifi_init stops before association when verified antcfg fails" \
    || fail "wifi_init ignores verified antcfg failure"

expect_rc "ax MCS config valid" 0 wifi_fw_validate_mcs_config "$CONF" mlan0
expect_rc "ac MCS config valid without HE" 0 wifi_fw_validate_mcs_config "$CONF" mlan1
jq '.mlan0.mcs_tier |= del(.vht)' "$CONF" > "$WORK/partial-mcs.json"
expect_rc "partial enabled MCS rejected" 1 wifi_fw_validate_mcs_config "$WORK/partial-mcs.json" mlan0

rm -f "$STATE/mlan0.mcs" "$STATE/mlan0.mcs_set_count"
export MCS_ACCEPT_ON_ATTEMPT=2
expect_rc "MCS retries until GET matches" 0 wifi_fw_apply_mcs_verified "$CONF" mlan0
expect_eq "MCS required two SET attempts" 2 "$(cat "$STATE/mlan0.mcs_set_count")"

rm -f "$STATE/mlan0.mcs" "$STATE/mlan0.mcs_set_count"
export MCS_ACCEPT_ON_ATTEMPT=99
rm -rf "$WIFI_FW_UNAPPLIED_DIR"; : > "$LOG"
expect_rc "MCS exhausting attempts does not block boot" 0 wifi_fw_apply_mcs_verified "$CONF" mlan0
grep -q 'mcstiercfg NOT applied after' "$LOG" \
    && pass "MCS exhaustion reported as err" \
    || fail "MCS exhaustion reported as err"
grep -q '^mcs_tier=' "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null \
    && pass "MCS exhaustion recorded in the unapplied marker" \
    || fail "MCS exhaustion recorded in the unapplied marker"
# 로그 심각도와 실제 동작이 어긋나면 안 된다. 부팅을 계속하는 경로에서 emerg 를 쓰면
# emerg 를 재부팅 트리거로 삼는 운영 자동화가 이 PR 이 없앤 루프를 되살린다.
expect_eq "fail-open path does not emit emerg" '0' \
    "$(grep -c 'local0.emerg' "$LOG")"
grep -q 'association must not start' "$LOG" \
    && fail "log must not claim association was blocked" \
    || pass "log must not claim association was blocked"
expect_eq "MCS attempts are bounded" 3 "$(cat "$STATE/mlan0.mcs_set_count")"

# 88W9098은 association 전 mcstiercfg GET에서 HT/VHT는 적용값을 반환하면서 HE만
# 0x0000으로 보일 수 있다. 이 상태를 persistent SET 실패로 오인하면 supplicant 시작 전
# wifi_init 재시작/비상 reboot 순환이 생긴다. HE만 미확정이면 연결 후 검증으로 defer한다.
rm -rf "$WIFI_MCS_PENDING_DIR"
rm -f "$STATE/mlan0.mcs" "$STATE/mlan0.mcs_set_count"
export MCS_ACCEPT_ON_ATTEMPT=1 MCS_HE_UNAVAILABLE=1
expect_rc "pre-association HE-only mismatch is deferred" 0 wifi_fw_apply_mcs_verified "$CONF" mlan0
expect_eq "deferred HE verification creates per-iface pending marker" yes \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_verify_pending_mlan0" ] && echo yes || echo no)"
deferred_set_count=$(cat "$STATE/mlan0.mcs_set_count")

unset MCS_HE_UNAVAILABLE
expect_rc "connected verification accepts deferred HE map" 0 wifi_fw_verify_mcs_connected "$CONF" mlan0
expect_eq "connected verification never re-applies MCS" "$deferred_set_count" "$(cat "$STATE/mlan0.mcs_set_count")"
expect_eq "successful connected verification clears pending marker" no \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_verify_pending_mlan0" ] && echo yes || echo no)"

rm -rf "$WIFI_MCS_PENDING_DIR"
rm -f "$STATE/mlan0.mcs" "$STATE/mlan0.mcs_set_count"
export MCS_HE_UNAVAILABLE=1
expect_rc "second HE-only mismatch is still deferred without blocking boot" 0 wifi_fw_apply_mcs_verified "$CONF" mlan0
connected_failure_set_count=$(cat "$STATE/mlan0.mcs_set_count")
expect_rc "connected mismatch is observable but non-destructive to caller" 1 wifi_fw_verify_mcs_connected "$CONF" mlan0
expect_eq "failed connected recovery performs one bounded SET" "$((connected_failure_set_count + 1))" "$(cat "$STATE/mlan0.mcs_set_count")"
expect_eq "failed connected recovery does not reassociate" 0 \
    "$([ -f "$STATE/wpa_calls" ] && wc -l < "$STATE/wpa_calls" || echo 0)"
expect_eq "failed connected verification remains pending for next link event" yes \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_verify_pending_mlan0" ] && echo yes || echo no)"
unset MCS_HE_UNAVAILABLE

# 실제 로드된 SDIO p149.115 실기: 첫 association에서 HE가 FW 기본(0xFFFA)으로 되돌아간다. connected SET은
# 링크를 끊지 않고 다음 association 값을 저장하므로 1회 reassociate 후 GET으로 확정한다.
rm -rf "$WIFI_MCS_PENDING_DIR"
rm -f "$STATE/mlan0.mcs" "$STATE/mlan0.mcs_set_count" "$STATE/wpa_calls"
export MCS_HE_UNAVAILABLE=1 MCS_ACCEPT_ON_ATTEMPT=1
expect_rc "pre-association HE visibility creates recovery pending" 0 wifi_fw_apply_mcs_verified "$CONF" mlan0
unset MCS_HE_UNAVAILABLE
touch "$STATE/mlan0.he_default"
export MCS_CONNECTED_SET_RECOVERS=1
connected_recovery_set_count=$(cat "$STATE/mlan0.mcs_set_count")
expect_rc "connected default HE schedules bounded recovery" 0 wifi_fw_verify_mcs_connected "$CONF" mlan0
expect_eq "connected recovery SET runs exactly once" "$((connected_recovery_set_count + 1))" "$(cat "$STATE/mlan0.mcs_set_count")"
expect_eq "connected recovery uses serialized wifi connect wrapper" 'mlan0 connect' \
    "$(cat "$STATE/wifi_calls")"
expect_eq "connected recovery bypasses no transition lock with direct wpa_cli" 0 \
    "$(cat "$STATE/wpa_calls" 2>/dev/null | wc -l)"
expect_eq "reassociation keeps verification pending" yes \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_verify_pending_mlan0" ] && echo yes || echo no)"
expect_eq "reassociation attempt marker is present" yes \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_reassociate_once_mlan0" ] && echo yes || echo no)"
expect_rc "post-reassociation GET verifies stored MCS" 0 wifi_fw_verify_mcs_connected "$CONF" mlan0
expect_eq "post-reassociation verification performs no extra SET" "$((connected_recovery_set_count + 1))" "$(cat "$STATE/mlan0.mcs_set_count")"
expect_eq "post-reassociation verification performs no extra wifi connect" 1 \
    "$(wc -l < "$STATE/wifi_calls")"
expect_eq "post-reassociation verification clears pending" no \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_verify_pending_mlan0" ] && echo yes || echo no)"
expect_eq "post-reassociation verification clears attempt marker" no \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_reassociate_once_mlan0" ] && echo yes || echo no)"
unset MCS_CONNECTED_SET_RECOVERS

# 명확한 비영(非零) HE 오설정은 association-dependent visibility가 아니다.
# HT/VHT가 맞더라도 pending으로 완화하지 않는다. 다만 부팅은 막지 않는다 —
# HE 불일치는 재부팅으로 낫지 않고, 미반영 사실은 마커로 관측 가능하다.
rm -rf "$WIFI_MCS_PENDING_DIR" "$WIFI_FW_UNAPPLIED_DIR"
rm -f "$STATE/mlan0.mcs" "$STATE/mlan0.mcs_set_count"
export MCS_HE_WRONG=1
: > "$LOG"
expect_rc "definite non-zero HE mismatch does not block boot" 0 wifi_fw_apply_mcs_verified "$CONF" mlan0
grep -q '^mcs_tier=' "$WIFI_FW_UNAPPLIED_DIR/fwcfg_unapplied_mlan0" 2>/dev/null \
    && pass "HE mismatch recorded in the unapplied marker" \
    || fail "HE mismatch recorded in the unapplied marker"
expect_eq "definite HE mismatch creates no pending marker" no \
    "$([ -e "$WIFI_MCS_PENDING_DIR/mcs_verify_pending_mlan0" ] && echo yes || echo no)"
unset MCS_HE_WRONG

rm -f "$STATE/mlan1.mcs" "$STATE/mlan1.mcs_set_count"
export MCS_ACCEPT_ON_ATTEMPT=1
expect_rc "AC iface applies only HT/VHT" 0 wifi_fw_apply_mcs_verified "$CONF" mlan1
expect_eq "AC iface SET excludes HE" 'ht 7 vht 7' "$(cat "$STATE/mlan1.mcs")"

# --- mcs_tier HE 판정은 init lib 의 wifi_iface_he_applicable 한 곳을 쓴다(#516) ---
# iface STANDARD 가 빈 문자열이면 global → DEV_CAP_MASK 순, mlan1 은 늘 HE 없음.
he_reset() { rm -rf "$WIFI_MCS_PENDING_DIR" "$WIFI_FW_UNAPPLIED_DIR"; rm -f "$STATE"/mlan*.mcs "$STATE"/mlan*.mcs_set_count "$STATE"/mlan*.he_default; : > "$LOG"; }
export MCS_ACCEPT_ON_ATTEMPT=1

CONF_GAX="$WORK/conf-global-ax.json"
jq '.global.STANDARD = "ax" | .mlan0.STANDARD = ""' "$CONF" > "$CONF_GAX"
jq '.mlan0.mcs_tier.he = ""' "$CONF_GAX" > "$WORK/conf-global-ax-nohe.json"
expect_rc "global ax + mlan0 empty: validator requires HE" 1 \
    wifi_fw_validate_mcs_config "$WORK/conf-global-ax-nohe.json" mlan0
expect_rc "global ax + mlan0 empty: validator accepts valid HE" 0 wifi_fw_validate_mcs_config "$CONF_GAX" mlan0
he_reset
expect_rc "global ax + mlan0 empty: apply succeeds" 0 wifi_fw_apply_mcs_verified "$CONF_GAX" mlan0
expect_eq "global ax + mlan0 empty: apply passes he to mcstiercfg" 'ht 7 vht 7 he both 7' \
    "$(cat "$STATE/mlan0.mcs" 2>/dev/null)"
he_reset
wifi_fw_apply_mcs_verified "$CONF_GAX" mlan0 >/dev/null 2>&1
wifi_fw_mcs_defer mlan0
export MCS_HE_WRONG=1
expect_rc "global ax + mlan0 empty: connected verify checks HE" 1 wifi_fw_verify_mcs_connected "$CONF_GAX" mlan0
unset MCS_HE_WRONG

CONF_NOSTD="$WORK/conf-nostd.json"
jq '.global.STANDARD = "" | .mlan0.STANDARD = "" | .global.DEV_CAP_MASK = "0xfffcffff"' "$CONF" > "$CONF_NOSTD"
he_reset
expect_rc "both STANDARD empty + 11ax-off mask: apply succeeds" 0 wifi_fw_apply_mcs_verified "$CONF_NOSTD" mlan0
expect_eq "both STANDARD empty + 11ax-off mask: no he in SET" 'ht 7 vht 7' "$(cat "$STATE/mlan0.mcs" 2>/dev/null)"
grep -q 'STANDARD= has no HE support; ignoring configured he=' "$LOG" \
    && pass "both STANDARD empty + 11ax-off mask: warns HE skipped" \
    || fail "both STANDARD empty + 11ax-off mask: warns HE skipped"
jq '.global.DEV_CAP_MASK = "0xffffffff"' "$CONF_NOSTD" > "$WORK/conf-nostd-on.json"
he_reset
wifi_fw_apply_mcs_verified "$WORK/conf-nostd-on.json" mlan0 >/dev/null 2>&1
expect_eq "both STANDARD empty + 11ax-on mask: he applied" 'ht 7 vht 7 he both 7' "$(cat "$STATE/mlan0.mcs" 2>/dev/null)"
# 5 GHz 를 끄는 값(bit 10 = 0)은 11ax 가 켜져도 HE 를 다루지 않는다 — 5 GHz HE 레코드 SET 이 무시돼(보드 1 실기)
# 그 레코드로 하는 HE 확인이 실패하므로 PR-B 전처럼 HE 를 건너뛰고 경고한다.
jq '.global.DEV_CAP_MASK = "0xfffffbff"' "$CONF_NOSTD" > "$WORK/conf-nostd-no5g.json"
he_reset
: > "$LOG"
expect_rc "both STANDARD empty + 5 GHz-off mask: apply succeeds" 0 wifi_fw_apply_mcs_verified "$WORK/conf-nostd-no5g.json" mlan0
expect_eq "both STANDARD empty + 5 GHz-off mask: no he in SET" 'ht 7 vht 7' "$(cat "$STATE/mlan0.mcs" 2>/dev/null)"
grep -q 'STANDARD= has no HE support; ignoring configured he=' "$LOG" \
    && pass "both STANDARD empty + 5 GHz-off mask: warns HE skipped" \
    || fail "both STANDARD empty + 5 GHz-off mask: warns HE skipped"

CONF_M1AX="$WORK/conf-mlan1-ax.json"
jq '.mlan1.STANDARD = "ax"' "$CONF" > "$CONF_M1AX"
expect_rc "mlan1 STANDARD=ax: validator needs no HE" 0 wifi_fw_validate_mcs_config "$CONF_M1AX" mlan1
he_reset
wifi_fw_apply_mcs_verified "$CONF_M1AX" mlan1 >/dev/null 2>&1
expect_eq "mlan1 STANDARD=ax: HE skipped" 'ht 7 vht 7' "$(cat "$STATE/mlan1.mcs" 2>/dev/null)"

# fw lib 단독 source(wifi_event.sh·postinst 경로): 같은 디렉터리의 init lib 을 지연 로드한다.
LAZY_DIR="$WORK/lazy"
mkdir -p "$LAZY_DIR"
cp "$LIB" "$LAZY_DIR/wifi_fw_config_lib.sh"
cp "$SCRIPT_DIR/wifi_init_config_lib.sh" "$LAZY_DIR/wifi_init_config_lib.sh"
he_reset
bash -c '. "$1"; wifi_fw_apply_mcs_verified "$2" mlan0' _ "$LAZY_DIR/wifi_fw_config_lib.sh" "$CONF_GAX" >/dev/null 2>&1
expect_eq "fw lib alone: sibling init lib is lazy-loaded (global ax → he)" 'ht 7 vht 7 he both 7' \
    "$(cat "$STATE/mlan0.mcs" 2>/dev/null)"

# 로드 실패 시 안전하게: HE 미적용 + 경고. /usr/local/scripts 대체 경로가 이 호스트에 없어야 한다.
SOLO_DIR="$WORK/solo"
mkdir -p "$SOLO_DIR"
cp "$LIB" "$SOLO_DIR/wifi_fw_config_lib.sh"
if [ -e /usr/local/scripts/wifi_init_config_lib.sh ]; then
    pass "fail-safe case skipped: /usr/local/scripts fallback exists on this host"
else
    he_reset
    bash -c '. "$1"; wifi_fw_apply_mcs_verified "$2" mlan0' _ "$SOLO_DIR/wifi_fw_config_lib.sh" "$CONF" >/dev/null 2>&1
    expect_eq "fw lib alone without init lib: HE not applied" 'ht 7 vht 7' "$(cat "$STATE/mlan0.mcs" 2>/dev/null)"
    grep -q 'wifi_init_config_lib.sh' "$LOG" \
        && pass "fw lib alone without init lib: warning logged" \
        || fail "fw lib alone without init lib: warning logged"
fi

COLD_FLAG="$WORK/mcs-cold-retry"
first_cold_rc=$(wifi_fw_mcs_cold_failure_code "$COLD_FLAG" 2>/dev/null || true)
expect_eq "first cold MCS mismatch requests transitional status" 75 "$first_cold_rc"
expect_eq "first cold MCS mismatch creates retry marker" yes "$([ -e "$COLD_FLAG" ] && echo yes || echo no)"
second_cold_rc=$(wifi_fw_mcs_cold_failure_code "$COLD_FLAG" 2>/dev/null || true)
expect_eq "second MCS mismatch escalates to ordinary failure" 1 "$second_cold_rc"
wifi_fw_mcs_cold_success "$COLD_FLAG" 2>/dev/null || true
expect_eq "successful MCS verification clears cold marker" no "$([ -e "$COLD_FLAG" ] && echo yes || echo no)"

grep -q 'wifi_fw_config_lib.sh' "$WIFI_INIT" && pass "wifi_init sources FW config library" || fail "wifi_init does not source FW config library"
grep -q 'wifi_fw_apply_rate' "$WIFI_INIT" && pass "wifi_init delegates rate apply" || fail "wifi_init does not delegate rate apply"
grep -q 'wifi_fw_apply_mcs_verified' "$WIFI_INIT" && pass "wifi_init verifies MCS" || fail "wifi_init does not verify MCS"
grep -q 'wifi_fw_config_lib.sh' "$WIFI_EVENT" \
    && pass "wifi_event sources FW config library" \
    || fail "wifi_event does not source FW config library"
grep -q 'wifi_fw_verify_mcs_connected' "$WIFI_EVENT" \
    && pass "wifi_event verifies deferred MCS after connection" \
    || fail "wifi_event does not verify deferred MCS after connection"
if grep -Eq 'wpa_cli[^\n]*reassociate' "$WIFI_CHECKER"; then
    fail "wifi_checker bypasses transition lock with direct reassociate"
elif [ "$(grep -c 'wifi "\$IFACE" connect' "$WIFI_CHECKER" || true)" -eq 2 ]; then
    pass "wifi_checker routes both lightweight recovery paths through wifi connect"
else
    fail "wifi_checker does not route both lightweight recovery paths through wifi connect"
fi
expect_eq "wifi_checker reserves serialized wifi restart for station dump faults" 1 \
    "$(grep -Ec 'wifi "?\$IFACE"? restart' "$WIFI_CHECKER" || true)"
if grep -q '^apply_mcs_tier()' "$WIFI_INIT"; then fail "legacy unverified MCS apply remains"; else pass "legacy unverified MCS apply removed"; fi
expect_eq "mlan1 HE template is empty" '' "$(jq -r '.mlan1.mcs_tier.he' "$TEMPLATE")"
if grep -q 'Applied live.*reconnect to take effect' "$WIFI_CLI"; then
    fail "CLI still claims connected live MCS changes association capability"
else
    pass "CLI does not claim connected live MCS association change"
fi
grep -q '^  rate)' "$WIFI_CLI" && pass "CLI exposes rate command" || fail "CLI rate command missing"
grep -q 'wifi_fw_validate_rate_config' "$WIFI_CLI" && pass "CLI shares rate validation" || fail "CLI does not share rate validation"
# 거부 경로는 실제로 실행해서 확인한다 — SR(mode 1)에서 드라이버 최소 주기 미만은 저장 전에 막히고
# 오류 문구가 허용 범위를 알려야 한다(#461). 저장 단계의 `install -o root` 는 비 root 에서
# 실패하므로 -o/-g 만 버리는 스텁을 앞세운다. 검증을 통과한 값이면 파일이 실제로 바뀐다.
mkdir -p "$WORK/cli-bin"
cat > "$WORK/cli-bin/install" <<'EOF'
#!/bin/bash
args=()
while [ "$#" -gt 0 ]; do
    case "$1" in -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac
done
exec "$CLI_REAL_INSTALL" "${args[@]}"
EOF
chmod +x "$WORK/cli-bin/install"
CLI_REAL_INSTALL=$(command -v install)
cp "$TEMPLATE" "$WORK/cli-rate.json"
CLI_RATE_BEFORE=$(sha256sum < "$WORK/cli-rate.json")
CLI_RATE_ERR=$(CLI_REAL_INSTALL="$CLI_REAL_INSTALL" PATH="$WORK/cli-bin:$PATH" \
    WIFI_RUN_DIR="$WORK/cli-run" WIFI_INIT_CONF_JSON="$WORK/cli-rate.json" \
    timeout 30 bash "$WIFI_CLI" mlan0 rate 1 40 65 10 2>&1 >/dev/null)
CLI_RATE_RC=$?
case "$CLI_RATE_RC:$CLI_RATE_ERR" in
    0:*) fail "wifi rate rejects interval below driver minimum (rc=0)" ;;
    *"interval 100..655350 ms"*) pass "wifi rate rejects interval below driver minimum and names the range" ;;
    *) fail "wifi rate rejects interval below driver minimum and names the range (rc=$CLI_RATE_RC)" ;;
esac
expect_eq "rejected wifi rate leaves config unchanged" "$CLI_RATE_BEFORE" "$(sha256sum < "$WORK/cli-rate.json")"
# legacy(mode 0)의 짧은 주기는 같은 하네스로 저장된다(A-R1-001). 위 무변경 단언이 하네스가
# 파일을 못 써서 통과한 것이 아님을 보이는 양성 대조이기도 하다.
CLI_REAL_INSTALL="$CLI_REAL_INSTALL" PATH="$WORK/cli-bin:$PATH" \
    WIFI_RUN_DIR="$WORK/cli-run" WIFI_INIT_CONF_JSON="$WORK/cli-rate.json" \
    timeout 30 bash "$WIFI_CLI" mlan0 rate 0 40 65 10 >/dev/null 2>&1
CLI_LEGACY_RC=$?
expect_eq "wifi rate stores legacy mode with 10ms interval (rc=$CLI_LEGACY_RC)" '0 40 65 10' \
    "$(jq -r '.mlan0.rate_adapt | "\(.mode) \(.low_thresh) \(.high_thresh) \(.interval_ms)"' "$WORK/cli-rate.json")"
if grep -q 'mlanutl "$IFACE" rate_adapt_cfg "$' "$WIFI_CLI"; then
    fail "CLI performs ineffective connected rate SET"
else
    pass "CLI rate SET is persist-only"
fi
grep -q '^ExecStart=/usr/local/scripts/wifi_init.sh$' "$WIFI_INIT_UNIT" \
    && pass "wifi_init uses systemd lifecycle retry boundary" \
    || fail "wifi_init unit bypasses direct lifecycle retry boundary"
grep -q 'ExecCondition=.*ExecMainStatus.*75' "$EMERGENCY_UNIT" \
    && pass "emergency reboot skips transitional MCS status" \
    || fail "emergency reboot does not skip transitional MCS status"

_detect_line=$(grep -n -- '--detect' "$WIFI_INIT" | head -1 | cut -d: -f1)
_json_line=$(grep -n 'MOD_PARA=$(jq' "$WIFI_INIT" | head -1 | cut -d: -f1)
[ -n "$_detect_line" ] && [ -n "$_json_line" ] &&
    [ "$_detect_line" -lt "$_json_line" ] \
    && pass "wifi_init detects hardware before reading JSON settings" \
    || fail "wifi_init does not detect hardware before JSON settings"

if grep -q 'BOARD_TYPE=$(jq' "$WIFI_INIT"; then
    fail "wifi_init still trusts persisted BOARD_TYPE"
else
    pass "wifi_init does not trust persisted BOARD_TYPE"
fi

grep -q -- '--verify-loaded "$BOARD_TYPE"' "$WIFI_INIT" \
    && pass "wifi_init verifies loaded board-qualified modules" \
    || fail "wifi_init does not verify loaded modules"
grep -q 'persisted hardware identity mismatch' "$WIFI_INIT" \
    && pass "wifi_init logs persisted identity drift" \
    || fail "wifi_init does not log identity drift"

# --- 미반영 마커 관측 경로 (wifi_fw_unapplied_read + wifi info) ---
# 마커는 부팅을 막지 않는 대신 "지금 이 보드가 의도한 RF 설정인가" 를 물을 수 있는
# 상태여야 한다. 읽는 경로가 없으면 기록은 아무 데도 닿지 않는다.
rm -rf "$WIFI_FW_UNAPPLIED_DIR"
if wifi_fw_unapplied_read mlan0 >/dev/null 2>&1; then
    fail "unapplied read reports success without a marker"
else
    pass "unapplied read fails when no marker exists"
fi
expect_eq "unapplied read prints nothing without a marker" '' \
    "$(wifi_fw_unapplied_read mlan0 2>/dev/null)"

wifi_fw_mark_unapplied mlan0 product_scan_profile "config does not match the imx93 contract"
wifi_fw_mark_unapplied mlan0 antcfgnss "expected=0x1111 actual=0x2222"
expect_eq "unapplied read returns every recorded axis" 'antcfgnss product_scan_profile' \
    "$(wifi_fw_unapplied_read mlan0 | cut -d= -f1 | sort | tr '\n' ' ' | sed 's/ $//')"

# CLI 는 실제로 실행해서 확인한다 — 소스 grep 은 출력이 실제로 나오는지 증명하지 못한다.
CLI_INFO_OUT=$(timeout 30 bash "$WIFI_CLI" mlan0 info 2>/dev/null)
case "$CLI_INFO_OUT" in
    *"[FW Config Unapplied]"*) pass "wifi info renders the unapplied section" ;;
    *) fail "wifi info renders the unapplied section" ;;
esac
case "$CLI_INFO_OUT" in
    *"product_scan_profile=config does not match the imx93 contract"*)
        pass "wifi info surfaces the recorded product_scan_profile axis" ;;
    *) fail "wifi info surfaces the recorded product_scan_profile axis" ;;
esac
case "$CLI_INFO_OUT" in
    *"antcfgnss=expected=0x1111 actual=0x2222"*)
        pass "wifi info surfaces the recorded antcfgnss axis" ;;
    *) fail "wifi info surfaces the recorded antcfgnss axis" ;;
esac

rm -rf "$WIFI_FW_UNAPPLIED_DIR"
CLI_INFO_CLEAN=$(timeout 30 bash "$WIFI_CLI" mlan0 info 2>/dev/null)
case "$CLI_INFO_CLEAN" in
    *"[FW Config Unapplied]"*none*) pass "wifi info reports none when every axis applied" ;;
    *) fail "wifi info reports none when every axis applied" ;;
esac

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
