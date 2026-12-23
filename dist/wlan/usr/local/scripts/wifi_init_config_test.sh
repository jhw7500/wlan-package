#!/bin/bash
set -euo pipefail

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
LIB="$SCRIPT_DIR/wifi_init_config_lib.sh"
WIFI_INIT_SH="$SCRIPT_DIR/wifi_init.sh"
WIFI_SH="$SCRIPT_DIR/wifi.sh"
FACTORY_RESET_SH="$SCRIPT_DIR/factory_reset.sh"
POSTINST="$SCRIPT_DIR/../../../DEBIAN/postinst"
LEGACY_CONFIG_TEMPLATE="$SCRIPT_DIR/../../../opt/wlan/config/config.json"
GUIDE="$SCRIPT_DIR/../../../../../docs/wifi_init_conf_guide.md"
HANDOFF="$SCRIPT_DIR/../../../../../docs/wifi_init_conf_webui_handoff.md"
WPA_TEMPLATE0="$SCRIPT_DIR/../../../opt/wlan/config/wpa_supplicant/wpa_supplicant-mlan0.conf"
WPA_TEMPLATE1="$SCRIPT_DIR/../../../opt/wlan/config/wpa_supplicant/wpa_supplicant-mlan1.conf"

PASS_COUNT=0
FAIL_COUNT=0

log_pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    echo "[PASS] $*"
}

log_fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    echo "[FAIL] $*"
}

# conf 의 모든 network 블록 ssid= 를 **표기와 무관하게** 정체성으로 되돌려
# 한 줄씩 출력한다. 표기를 grep 으로 고정하면 직렬화 정책이 바뀔 때마다 깨지고,
# 정작 지켜야 할 것(바이트 정확한 SSID)은 검증되지 않는다.
conf_ssid_identities() {
    python3 - "$1" <<'PYCODE'
import re, sys
in_net = False
for raw in open(sys.argv[1], encoding="utf-8", errors="surrogateescape"):
    line = raw.strip()
    if re.match(r"^network\s*=\s*\{", line):
        in_net = True
        continue
    if in_net and line.startswith("}"):
        in_net = False
        continue
    if in_net and line.startswith("ssid="):
        token = line.split("=", 1)[1].strip()
        if len(token) >= 2 and token[0] == '"' and token[-1] == '"':
            print(token[1:-1])
        else:
            print(bytes.fromhex(token).decode("utf-8"))
PYCODE
}

expect_equal() {
    local desc="$1"
    local got="$2"
    local expected="$3"

    if [ "$got" = "$expected" ]; then
        log_pass "$desc"
    else
        log_fail "$desc (expected=$expected got=$got)"
    fi
}

expect_file_contains() {
    local desc="$1"
    local file="$2"
    local pattern="$3"

    if grep -q "$pattern" "$file"; then
        log_pass "$desc"
    else
        log_fail "$desc (missing pattern: $pattern)"
    fi
}

expect_file_not_contains() {
    local desc="$1"
    local file="$2"
    local pattern="$3"

    if grep -q "$pattern" "$file"; then
        log_fail "$desc (unexpected pattern: $pattern)"
    else
        log_pass "$desc"
    fi
}

expect_path_absent() {
    local desc="$1"
    local path="$2"

    if [ -e "$path" ] || [ -L "$path" ]; then
        log_fail "$desc (unexpected path: $path)"
    else
        log_pass "$desc"
    fi
}

expect_file_exists() {
    local desc="$1"
    local path="$2"

    if [ -f "$path" ]; then
        log_pass "$desc"
    else
        log_fail "$desc (missing file: $path)"
    fi
}

make_json_files() {
    local conf_json="$1"
    local overlay_json="$2"
    local conf_body="$3"
    local overlay_body="$4"

    printf '%s\n' "$conf_body" > "$conf_json"
    if [ -n "$overlay_body" ]; then
        printf '%s\n' "$overlay_body" > "$overlay_json"
    fi
}

run_case() {
    local name="$1"
    local conf_body="$2"
    local overlay_body="$3"
    local expected_enabled="$4"
    local expected_frequency="$5"

    local tmpdir
    tmpdir=$(mktemp -d)
    local conf_json="$tmpdir/wifi_init_conf.json"
    local overlay_json="$tmpdir/config.json"

    make_json_files "$conf_json" "$overlay_json" "$conf_body" "$overlay_body"

    WIFI_INIT_CONF_JSON="$conf_json" \
    JSON_FILE="$overlay_json" \
    bash -c '
        set -euo pipefail
        source "$1"
        enabled=$(wifi_init_get_iface_enabled mlan0)
        frequency=$(wifi_init_get_iface_frequency mlan0)
        printf "%s\n%s\n" "$enabled" "$frequency"
    ' _ "$LIB" > "$tmpdir/output.txt"

    local enabled
    local frequency
    enabled=$(sed -n '1p' "$tmpdir/output.txt")
    frequency=$(sed -n '2p' "$tmpdir/output.txt")

    expect_equal "$name enabled" "$enabled" "$expected_enabled"
    expect_equal "$name frequency" "$frequency" "$expected_frequency"

    rm -rf "$tmpdir"
}

if [ ! -f "$LIB" ]; then
    echo "missing library: $LIB" >&2
    exit 1
fi

expect_file_contains "wifi_init.sh defines read_mac_from_json" "$WIFI_INIT_SH" '^read_mac_from_json() {'
expect_file_contains "wifi_init.sh defines resolve_mac" "$WIFI_INIT_SH" '^resolve_mac() {'
# 인터페이스별 MAC 쓰기는 한 지점이어야 한다 (base→override 이중 쓰기/불필요한 백업 회전 방지).
# 호출 앞의 환경변수 대입(예: MAC_SOURCE=...)은 허용한다 — 세는 대상은 "쓰기 지점의
# 개수"이지 호출 줄의 글자 모양이 아니다. 리터럴로 고정했더니 #268 이 MAC_SOURCE 를
# 붙이는 순간 0 이 되어 릴리스 게이트를 막았다.
expect_equal \
    "wifi_init.sh has one update_mac write point" \
    "$(grep -cE '^[[:space:]]*if ([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*/usr/local/scripts/update_mac\.sh "\$iface" "\$mac" ' "$WIFI_INIT_SH")" \
    "1"
# 쓸 MAC이 없을 때의 클론 폐기(--clear)도 한 지점 — 쓰기 경로와 상호 배타적이어야 한다.
expect_equal \
    "wifi_init.sh has one update_mac clear point" \
    "$(grep -c '^[[:space:]]*if /usr/local/scripts/update_mac.sh "\$iface" --clear' "$WIFI_INIT_SH")" \
    "1"

expect_file_not_contains "wifi_init.sh has no legacy config path" "$WIFI_INIT_SH" '/usr/local/etc/config.json'
expect_file_not_contains "wifi.sh has no legacy config path" "$WIFI_SH" '/usr/local/etc/config.json'
expect_file_not_contains "config library has no overlay branch" "$LIB" 'overlay_json'
expect_file_not_contains "factory reset does not restore legacy config" "$FACTORY_RESET_SH" '/opt/wlan/config/config.json'
expect_path_absent "legacy config template is not packaged" "$LEGACY_CONFIG_TEMPLATE"
expect_file_contains "upgrade removes retired active config" "$POSTINST" 'rm -f -- /usr/local/etc/config.json'
expect_file_not_contains "postinst JSON merge never truncates active" "$POSTINST" 'echo "$merged" > "$active"'
expect_file_contains "postinst JSON merge uses atomic helper" "$POSTINST" 'atomic_json_install "$merged" "$active"'
expect_file_exists "operator guide is available to the source validation" "$GUIDE"
expect_file_exists "WebUI handoff is available to the source validation" "$HANDOFF"
expect_file_not_contains "guide has no legacy active config path" "$GUIDE" '/usr/local/etc/config.json'
expect_file_not_contains "guide has no legacy template path" "$GUIDE" '/opt/wlan/config/config.json'
expect_file_not_contains "handoff has no legacy active config path" "$HANDOFF" '/usr/local/etc/config.json'
expect_file_not_contains "handoff has no legacy template path" "$HANDOFF" '/opt/wlan/config/config.json'

run_case \
    "base values" \
    '{"mlan0":{"enabled":false,"Frequency":"5GHz"}}' \
    '' \
    "false" \
    "5GHz"

run_case \
    "legacy overlay is ignored" \
    '{"mlan0":{"enabled":false,"Frequency":"5GHz"}}' \
    '{"mlan0":{"enabled":true,"Frequency":"2.4GHz"}}' \
    "false" \
    "5GHz"

run_case \
    "legacy partial overlay is ignored" \
    '{"mlan0":{"enabled":false,"Frequency":"5GHz"}}' \
    '{"mlan0":{"enabled":true}}' \
    "false" \
    "5GHz"

# --- radio mode/bw helper tests ---

echo ""
echo "=== radio mode/bw helpers ==="

# shellcheck source=./wifi_init_config_lib.sh
source "$LIB"

echo ""
echo "=== shared SSID encoding fast path ==="

for _ssid_case in 'cantops' 'guest ap' 'a"b#c' '게스트\망'; do
    _ssid_combined=$(wifi_ssid_encode_values "$_ssid_case") || {
        log_fail "combined SSID encoder accepts [$_ssid_case]"
        continue
    }
    _ssid_expected=$(printf '%s\n%s' \
        "$(wifi_ssid_to_conf_value "$_ssid_case")" \
        "$(wifi_ssid_to_wpa_text "$_ssid_case")")
    expect_equal "combined SSID encoder preserves both representations [$_ssid_case]" \
        "$_ssid_combined" "$_ssid_expected"
done

if wifi_ssid_encode_values $'bad\nname' >/dev/null 2>&1; then
    log_fail "combined SSID encoder rejects control bytes"
else
    log_pass "combined SSID encoder rejects control bytes"
fi

# 영문·숫자·`_` `.` `-`·공백 SSID 는 python3 를 띄우지 않는다(타깃 기동 ~190ms).
# 그 밖의 SSID 는 계속 python 이 판정한다. python3 를 호출 기록 래퍼로 가려 확인한다.
_enc_tmpd=$(mktemp -d)
printf '#!/bin/sh\necho call >> "%s/calls"\nexec "%s" "$@"\n' \
    "$_enc_tmpd" "$(command -v python3)" > "$_enc_tmpd/python3"
chmod +x "$_enc_tmpd/python3"
_enc_saved_path=$PATH
PATH="$_enc_tmpd:$PATH"
for _ssid_case in 'jhw_wlan_' ' -n ' 'Guest-AP.2 ' 'abcdefghijklmnopqrstuvwxyzABCDEF'; do
    expect_equal "plain SSID keeps both representations [$_ssid_case]" \
        "$(wifi_ssid_encode_values "$_ssid_case")" \
        "$(printf '"%s"\n%s' "$_ssid_case" "$_ssid_case")"
done
if [ -e "$_enc_tmpd/calls" ]; then
    log_fail "plain SSIDs are encoded without starting python3"
else
    log_pass "plain SSIDs are encoded without starting python3"
fi
for _ssid_case in 'a"b' $'caf\xc3\xa9' 'a\b' 'x#y' 'abcdefghijklmnopqrstuvwxyzABCDEFG'; do
    rm -f "$_enc_tmpd/calls"
    wifi_ssid_encode_values "$_ssid_case" >/dev/null 2>&1 || :
    if [ -e "$_enc_tmpd/calls" ]; then
        log_pass "python3 still judges [$_ssid_case]"
    else
        log_fail "python3 still judges [$_ssid_case]"
    fi
done
# runtime-only 전환은 live SSID(`get_network ssid`, conf 표기)를 wpa 텍스트로 되돌린다.
# 정확히 `"<플레인 1~32자>"` 형태면 셸이 끝내고, hex·`"`·비ASCII·앞뒤 공백·길이 초과는
# 계속 python 이 판정한다. 두 경로의 결과가 같아야 한다.
for _ssid_case in 'jhw_wlan_' ' -n ' 'Guest-AP.2 ' 'abcdefghijklmnopqrstuvwxyzABCDEF'; do
    rm -f "$_enc_tmpd/calls"
    expect_equal "quoted plain conf SSID decodes to wpa text [$_ssid_case]" \
        "$(wifi_ssid_conf_to_wpa_text "\"$_ssid_case\"")" "$_ssid_case"
    if [ -e "$_enc_tmpd/calls" ]; then
        log_fail "quoted plain conf SSID decodes without starting python3 [$_ssid_case]"
    else
        log_pass "quoted plain conf SSID decodes without starting python3 [$_ssid_case]"
    fi
done
for _ssid_case in '6a68775f776c616e5f' '"a"b"' $'"caf\xc3\xa9"' ' "jhw_wlan_"' \
    '"abcdefghijklmnopqrstuvwxyzABCDEFG"' '""' '"'; do
    rm -f "$_enc_tmpd/calls"
    wifi_ssid_conf_to_wpa_text "$_ssid_case" >/dev/null 2>&1 || :
    if [ -e "$_enc_tmpd/calls" ]; then
        log_pass "python3 still judges conf SSID [$_ssid_case]"
    else
        log_fail "python3 still judges conf SSID [$_ssid_case]"
    fi
done
expect_equal "hex conf SSID decodes to wpa text" \
    "$(wifi_ssid_conf_to_wpa_text '6a68775f776c616e5f')" 'jhw_wlan_'
expect_equal "surrounding whitespace around a quoted conf SSID is stripped" \
    "$(wifi_ssid_conf_to_wpa_text ' "jhw_wlan_" ')" 'jhw_wlan_'
expect_equal "non-ASCII conf SSID decodes to escaped wpa text" \
    "$(wifi_ssid_conf_to_wpa_text $'"caf\xc3\xa9"')" 'caf\xc3\xa9'
for _ssid_case in '""' '"abcdefghijklmnopqrstuvwxyzABCDEFG"' 'jhw_wlan_' '"'; do
    if wifi_ssid_conf_to_wpa_text "$_ssid_case" >/dev/null 2>&1; then
        log_fail "conf SSID decoder rejects [$_ssid_case]"
    else
        log_pass "conf SSID decoder rejects [$_ssid_case]"
    fi
done
PATH=$_enc_saved_path
rm -rf "$_enc_tmpd"

_policy_fast_tmpd=$(mktemp -d)
cat > "$_policy_fast_tmpd/empty.json" <<'EOF'
{"version":1,"iface":"mlan0","roaming_enabled":true,"bgscan_enabled":true,"generate_network_blocks":false,"extra_ssids":[]}
EOF
cat > "$_policy_fast_tmpd/nonempty.json" <<'EOF'
{"version":1,"iface":"mlan0","roaming_enabled":true,"bgscan_enabled":true,"generate_network_blocks":false,"extra_ssids":["Office"]}
EOF
if (
    wifi_ssid_array_validate_json() { return 91; }
    wifi_roam_policy_validate_file "$_policy_fast_tmpd/empty.json" mlan0
); then
    log_pass "empty policy skips SSID Python validation after schema validation"
else
    log_fail "empty policy must not invoke SSID Python validation"
fi
if (
    wifi_ssid_array_validate_json() { return 91; }
    wifi_roam_policy_validate_file "$_policy_fast_tmpd/nonempty.json" mlan0
); then
    log_fail "non-empty policy must retain SSID byte validation"
else
    log_pass "non-empty policy retains SSID byte validation"
fi
if wifi_roam_policy_validate_file "$_policy_fast_tmpd/empty.json" mlan1; then
    log_fail "empty policy fast path still validates the interface"
else
    log_pass "empty policy fast path still validates the interface"
fi
rm -rf "$_policy_fast_tmpd"

_atomic_bin=$(mktemp -d)
cat > "$_atomic_bin/mv" <<'EOF'
#!/bin/sh
dst=
for arg in "$@"; do dst=$arg; done
if [ "${WIFI_ATOMIC_FAULT:-}" = mv ] && [ "$dst" = "${WIFI_ATOMIC_CONF:-}" ]; then
    exit 1
fi
exec /bin/mv "$@"
EOF
cat > "$_atomic_bin/sync" <<'EOF'
#!/bin/sh
state=${WIFI_ATOMIC_STATE:?}
if [ "$#" -eq 0 ] && [ -f "$state/fallback-pending" ]; then
    rm -f "$state/fallback-pending"
    exit 1
fi
arg=${1:-}
actual=
case "$arg" in
    "${WIFI_ATOMIC_CONF}".*) actual=stage ;;
    "${WIFI_ATOMIC_CONF}")   actual=installed ;;
    "${WIFI_ATOMIC_DIR}")    actual=dir ;;
esac
if [ "${WIFI_ATOMIC_FAULT:-}" = "$actual" ]; then
    : > "$state/fallback-pending"
    exit 1
fi
exit 0
EOF
chmod +x "$_atomic_bin/mv" "$_atomic_bin/sync"

run_boot_atomic_fault_case() {
    local operation="$1" fault="$2" case_dir conf json rc=0
    case_dir=$(mktemp -d)
    mkdir -p "$case_dir/run" "$case_dir/latches" "$case_dir/state"
    conf="$case_dir/wpa_supplicant-mlan0.conf"
    json="$case_dir/wifi_init_conf.json"
    cat > "$conf" <<'EOF'
update_config=1
network={
    ssid="base"
    key_mgmt=WPA-PSK
    psk="12345678"
    scan_freq=5180
}
EOF
    case "$operation" in
        normalize|set-global)
            printf '{"mlan0":{"roaming":{"generate_network_blocks":false,"extra_ssids":[]}}}\n' > "$json"
            ;;
        generate)
            printf '{"mlan0":{"roaming":{"generate_network_blocks":true,"extra_ssids":["office"]}}}\n' > "$json"
            ;;
        remove-empty|remove-mode-b|remove-missing-template)
            cat >> "$conf" <<'EOF'
# >>> wifi_extra_ssid auto-generated (do not edit) >>>
network={
    ssid="old-extra"
    key_mgmt=WPA-PSK
    psk="12345678"
}
# <<< wifi_extra_ssid auto-generated <<<
EOF
            case "$operation" in
                remove-empty)
                    printf '{"mlan0":{"roaming":{"generate_network_blocks":true,"extra_ssids":[]}}}\n' > "$json" ;;
                remove-mode-b)
                    printf '{"mlan0":{"roaming":{"generate_network_blocks":false,"extra_ssids":["ignored"]}}}\n' > "$json" ;;
                remove-missing-template)
                    # Remove only the base credential so the required-template branch strips generated blocks.
                    awk 'BEGIN{base=1} /^# >>> wifi_extra_ssid/{base=0} !(base && /psk="12345678"/)' "$conf" > "$conf.no-psk"
                    mv "$conf.no-psk" "$conf"
                    printf '{"mlan0":{"roaming":{"generate_network_blocks":true,"extra_ssids":["office"]}}}\n' > "$json" ;;
            esac
            ;;
    esac
    cp "$conf" "$case_dir/original.conf"
    rm -f "$case_dir/state/fallback-pending"
    if PATH="$_atomic_bin:$PATH" \
       WIFI_ATOMIC_FAULT="$fault" WIFI_ATOMIC_CONF="$conf" \
       WIFI_ATOMIC_DIR="$case_dir" WIFI_ATOMIC_STATE="$case_dir/state" \
       WIFI_INIT_CONF_JSON="$json" WIFI_RUN_DIR="$case_dir/run" \
       WIFI_ROAM_POLICY_LATCH_DIR="$case_dir/latches" \
       bash -c '
          set -u
          . "$1"
          case "$2" in
            normalize) wifi_wpa_conf_normalize_file "$3" ;;
            set-global) wifi_wpa_conf_set_global "$3" scan_res_valid_for_connect 180 ;;
            *) wifi_init_sync_extra_ssid_blocks mlan0 "$3" ;;
          esac
       ' _ "$LIB" "$operation" "$conf"; then
        rc=0
    else
        rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        log_pass "$operation propagates $fault install boundary failure"
    else
        log_fail "$operation must propagate $fault install boundary failure"
    fi
    if [ "$fault" = stage ] || [ "$fault" = mv ]; then
        if cmp -s "$case_dir/original.conf" "$conf"; then
            log_pass "$operation $fault failure leaves original byte-exact"
        else
            log_fail "$operation $fault failure must leave original byte-exact"
        fi
    fi
    rm -rf "$case_dir"
}

expect_equal "mask b"  "$(wifi_init_mode_to_bandcfg_mask b)"  "0x1"
expect_equal "mask g"  "$(wifi_init_mode_to_bandcfg_mask g)"  "0x3"
expect_equal "mask a"  "$(wifi_init_mode_to_bandcfg_mask a)"  "0x7"
expect_equal "mask n"  "$(wifi_init_mode_to_bandcfg_mask n)"  "0x1F"
expect_equal "mask ac" "$(wifi_init_mode_to_bandcfg_mask ac)" "0x5F"
expect_equal "mask ax" "$(wifi_init_mode_to_bandcfg_mask ax)" "0x35F"
expect_equal "mask invalid → empty" "$(wifi_init_mode_to_bandcfg_mask zz || true)" ""

expect_equal "htcap 20"   "$(wifi_init_bw_to_htcap 20)"   "0x05c00000"
expect_equal "htcap 40"   "$(wifi_init_bw_to_htcap 40)"   "0x05c20000"
expect_equal "htcap 80"   "$(wifi_init_bw_to_htcap 80)"   "0x05c20000"
expect_equal "htcap auto" "$(wifi_init_bw_to_htcap auto)" "0x05c20000"
expect_equal "htcap invalid → empty" "$(wifi_init_bw_to_htcap 160 || true)" ""

expect_equal "vhtbw 20"   "$(wifi_init_bw_to_vhtbw 20)"   "0"
expect_equal "vhtbw 40"   "$(wifi_init_bw_to_vhtbw 40)"   "0"
expect_equal "vhtbw 80"   "$(wifi_init_bw_to_vhtbw 80)"   "1"
expect_equal "vhtbw auto" "$(wifi_init_bw_to_vhtbw auto)" "1"
expect_equal "vhtbw invalid → empty" "$(wifi_init_bw_to_vhtbw 160 || true)" ""

# httxcfg(HT Tx cfg) — 20 은 Bit 1(20/40 송신) 해제, 그 밖의 값은 부팅 기본값(#510).
expect_equal "httx 20"   "$(wifi_init_bw_to_httx 20)"   "0x00000061"
expect_equal "httx 40"   "$(wifi_init_bw_to_httx 40)"   "0x00000063"
expect_equal "httx 80"   "$(wifi_init_bw_to_httx 80)"   "0x00000063"
expect_equal "httx auto" "$(wifi_init_bw_to_httx auto)" "0x00000063"
expect_equal "httx invalid → empty" "$(wifi_init_bw_to_httx 160 || true)" ""
# 40·80·auto 값은 부팅 기본값(apply_iface_radio_defaults 의 httxcfg)과 같아야 한다 — 둘이 어긋나면
# bw 를 되돌려도 부팅 때와 다른 송신 설정이 남는다.
expect_equal "httx default matches the boot default" \
    "$(grep -c "mlanutl \"\$iface\" httxcfg $(wifi_init_bw_to_httx 40) " "$SCRIPT_DIR/wifi_radio_setup_lib.sh")" 1

# --- wpa_supplicant common frequency resolver ---

echo ""
echo "=== wpa common frequency resolver ==="

_wpa_tmpd=$(mktemp -d)
cat > "$_wpa_tmpd/global.conf" <<'EOF'
freq_list=5180 5200
network={
    ssid="base"
    freq_list=2412
    scan_freq=2437
}
EOF
cat > "$_wpa_tmpd/base-list.conf" <<'EOF'
network={
    ssid="base"
    freq_list=2412 2437
    scan_freq=5180
}
network={
    ssid="extra"
    freq_list=5200
}
EOF
cat > "$_wpa_tmpd/base-scan.conf" <<'EOF'
network={
    ssid="base"
    scan_freq=5220 5240 # legacy base list
}
EOF
cat > "$_wpa_tmpd/unrestricted.conf" <<'EOF'
network={
    ssid="base"
}
EOF

if declare -F wifi_wpa_conf_common_freqs >/dev/null; then
    expect_equal "common freq global wins" \
        "$(wifi_wpa_conf_common_freqs "$_wpa_tmpd/global.conf")" "5180 5200"
    expect_equal "common freq base freq_list fallback" \
        "$(wifi_wpa_conf_common_freqs "$_wpa_tmpd/base-list.conf")" "2412 2437"
    expect_equal "common freq base scan_freq legacy fallback" \
        "$(wifi_wpa_conf_common_freqs "$_wpa_tmpd/base-scan.conf")" "5220 5240"
    expect_equal "common freq unrestricted" \
        "$(wifi_wpa_conf_common_freqs "$_wpa_tmpd/unrestricted.conf")" ""
else
    log_fail "wifi_wpa_conf_common_freqs is defined"
fi

cat > "$_wpa_tmpd/legacy-render.conf" <<'EOF'
# preserve this comment
update_config=1
country=KR
freq_list=2412
network={
    ssid="base"
    scan_freq=2412 2437
    freq_list=2412 2437
}
network={
    ssid="extra"
    scan_freq=5180
    freq_list=5180
}
EOF

if declare -F wifi_wpa_conf_render_canonical >/dev/null; then
    if wifi_wpa_conf_render_canonical \
        "$_wpa_tmpd/legacy-render.conf" "$_wpa_tmpd/rendered.conf" "5180 5200"; then
        expect_equal "canonical has one global freq_list" \
            "$(awk '
                /^[[:space:]]*#/ { next }
                /^[[:space:]]*network[[:space:]]*=/ { in_net=1 }
                !in_net && /^[[:space:]]*freq_list[[:space:]]*=/ { n++ }
                in_net && /^[[:space:]]*}/ { in_net=0 }
                END { print n+0 }
            ' "$_wpa_tmpd/rendered.conf")" "1"
        expect_equal "canonical copies freq_list to every block" \
            "$(awk '
                /^[[:space:]]*network[[:space:]]*=/ { in_net=1; next }
                in_net && /^[[:space:]]*freq_list=5180 5200$/ { n++ }
                in_net && /^[[:space:]]*}/ { in_net=0 }
                END { print n+0 }
            ' "$_wpa_tmpd/rendered.conf")" "2"
        expect_equal "canonical removes active scan_freq" \
            "$(grep -Ec '^[[:space:]]*scan_freq[[:space:]]*=' "$_wpa_tmpd/rendered.conf" || true)" "0"
        expect_equal "canonical forces one update_config=0" \
            "$(grep -Ec '^update_config=0$' "$_wpa_tmpd/rendered.conf" || true)" "1"
        expect_file_contains "canonical preserves unrelated comments" \
            "$_wpa_tmpd/rendered.conf" '^# preserve this comment$'

        wifi_wpa_conf_render_canonical \
            "$_wpa_tmpd/rendered.conf" "$_wpa_tmpd/rendered-again.conf" "5180 5200"
        if cmp -s "$_wpa_tmpd/rendered.conf" "$_wpa_tmpd/rendered-again.conf"; then
            log_pass "canonical render is idempotent"
        else
            log_fail "canonical render is idempotent"
        fi

        wifi_wpa_conf_render_canonical \
            "$_wpa_tmpd/legacy-render.conf" "$_wpa_tmpd/unrestricted-render.conf" ""
        expect_equal "unrestricted removes all active freq_list" \
            "$(grep -Ec '^[[:space:]]*freq_list[[:space:]]*=' "$_wpa_tmpd/unrestricted-render.conf" || true)" "0"
        expect_equal "unrestricted removes all active scan_freq" \
            "$(grep -Ec '^[[:space:]]*scan_freq[[:space:]]*=' "$_wpa_tmpd/unrestricted-render.conf" || true)" "0"
    else
        log_fail "canonical renderer accepts network config"
    fi
else
    log_fail "wifi_wpa_conf_render_canonical is defined"
fi

cp "$_wpa_tmpd/legacy-render.conf" "$_wpa_tmpd/in-place.conf"
chmod 0640 "$_wpa_tmpd/in-place.conf"
_metadata_uid=$(id -u)
_metadata_gid=$(id -g)
if [ "$_metadata_uid" -eq 0 ]; then
    _metadata_uid=12345
    _metadata_gid=12346
    chown "$_metadata_uid:$_metadata_gid" "$_wpa_tmpd/in-place.conf"
fi
if declare -F wifi_wpa_conf_normalize_file >/dev/null; then
    if wifi_wpa_conf_normalize_file "$_wpa_tmpd/in-place.conf"; then
        expect_equal "in-place normalizer preserves mode" \
            "$(stat -c '%a' "$_wpa_tmpd/in-place.conf")" "640"
        expect_equal "in-place normalizer preserves uid/gid" \
            "$(stat -c '%u:%g' "$_wpa_tmpd/in-place.conf")" \
            "$_metadata_uid:$_metadata_gid"
        expect_equal "in-place normalizer uses resolved global list" \
            "$(wifi_wpa_conf_common_freqs "$_wpa_tmpd/in-place.conf")" "2412"
        cp "$_wpa_tmpd/in-place.conf" "$_wpa_tmpd/in-place.once"
        wifi_wpa_conf_normalize_file "$_wpa_tmpd/in-place.conf"
        if cmp -s "$_wpa_tmpd/in-place.once" "$_wpa_tmpd/in-place.conf"; then
            log_pass "in-place normalization is idempotent"
        else
            log_fail "in-place normalization is idempotent"
        fi
    else
        log_fail "in-place normalizer accepts valid conf"
    fi

    printf 'country=KR\n' > "$_wpa_tmpd/no-network.conf"
    cp "$_wpa_tmpd/no-network.conf" "$_wpa_tmpd/no-network.before"
    if wifi_wpa_conf_normalize_file "$_wpa_tmpd/no-network.conf"; then
        log_fail "in-place normalizer rejects missing network block"
    elif cmp -s "$_wpa_tmpd/no-network.before" "$_wpa_tmpd/no-network.conf"; then
        log_pass "in-place normalizer rejects missing network without damage"
    else
        log_fail "in-place normalizer rejects missing network without damage"
    fi
else
    log_fail "wifi_wpa_conf_normalize_file is defined"
fi

# Even without privilege, exercise the shared helper against files owned by the
# test user.  Root additionally uses a non-default numeric UID/GID fixture.
printf 'source\n' > "$_wpa_tmpd/metadata-source.conf"
printf 'target\n' > "$_wpa_tmpd/metadata-target.conf"
chmod 0640 "$_wpa_tmpd/metadata-source.conf"
chmod 0600 "$_wpa_tmpd/metadata-target.conf"
if [ "$(id -u)" -eq 0 ]; then
    chown "$_metadata_uid:$_metadata_gid" "$_wpa_tmpd/metadata-source.conf"
fi
if declare -F wifi_wpa_conf_preserve_metadata >/dev/null \
   && wifi_wpa_conf_preserve_metadata \
        "$_wpa_tmpd/metadata-source.conf" "$_wpa_tmpd/metadata-target.conf"; then
    expect_equal "shared metadata helper copies mode" \
        "$(stat -c '%a' "$_wpa_tmpd/metadata-target.conf")" "640"
    expect_equal "shared metadata helper copies uid/gid" \
        "$(stat -c '%u:%g' "$_wpa_tmpd/metadata-target.conf")" \
        "$_metadata_uid:$_metadata_gid"
else
    log_fail "shared metadata helper applies required mode and uid/gid"
fi

cat > "$_wpa_tmpd/generated.conf" <<'EOF'
update_config=0
freq_list=5180 5200
network={
    ssid="base"
    key_mgmt=WPA-PSK
    psk="12345678"
    freq_list=5180 5200
}
EOF
chmod 0640 "$_wpa_tmpd/generated.conf"
if [ "$(id -u)" -eq 0 ]; then
    chown "$_metadata_uid:$_metadata_gid" "$_wpa_tmpd/generated.conf"
fi
cat > "$_wpa_tmpd/wifi_init_conf.json" <<'EOF'
{
  "mlan0": {
    "roaming": {
      "generate_network_blocks": true,
      "extra_ssids": ["office", "guest"]
    }
  }
}
EOF
if WIFI_INIT_CONF_JSON="$_wpa_tmpd/wifi_init_conf.json" \
    wifi_init_sync_extra_ssid_blocks mlan0 "$_wpa_tmpd/generated.conf"; then
    expect_equal "generated mode A has three network blocks" \
        "$(grep -Ec '^[[:space:]]*network[[:space:]]*=' "$_wpa_tmpd/generated.conf")" "3"
    expect_equal "generated mode A copies common block filter" \
        "$(grep -Ec '^[[:space:]]+freq_list=5180 5200$' "$_wpa_tmpd/generated.conf")" "3"
    expect_equal "generated mode A has no scan_freq" \
        "$(grep -Ec '^[[:space:]]*scan_freq[[:space:]]*=' "$_wpa_tmpd/generated.conf" || true)" "0"
    expect_equal "generated SSIDs keep their exact identity" \
        "$(conf_ssid_identities "$_wpa_tmpd/generated.conf" | grep -Ecx 'office|guest')" "2"
    expect_equal "generated mode A preserves mode" \
        "$(stat -c '%a' "$_wpa_tmpd/generated.conf")" "640"
    expect_equal "generated mode A preserves uid/gid" \
        "$(stat -c '%u:%g' "$_wpa_tmpd/generated.conf")" \
        "$_metadata_uid:$_metadata_gid"
else
    log_fail "generated mode A sync accepts canonical base"
fi

cat > "$_wpa_tmpd/remove-extra.json" <<'EOF'
{
  "mlan0": {
    "roaming": {
      "generate_network_blocks": true,
      "extra_ssids": []
    }
  }
}
EOF
if WIFI_INIT_CONF_JSON="$_wpa_tmpd/remove-extra.json" \
    wifi_init_sync_extra_ssid_blocks mlan0 "$_wpa_tmpd/generated.conf"; then
    expect_equal "Mode A extra-block removal leaves one network" \
        "$(grep -Ec '^[[:space:]]*network[[:space:]]*=' "$_wpa_tmpd/generated.conf")" "1"
    expect_equal "Mode A extra-block removal preserves mode" \
        "$(stat -c '%a' "$_wpa_tmpd/generated.conf")" "640"
    expect_equal "Mode A extra-block removal preserves uid/gid" \
        "$(stat -c '%u:%g' "$_wpa_tmpd/generated.conf")" \
        "$_metadata_uid:$_metadata_gid"
else
    log_fail "Mode A extra-block removal succeeds"
fi

cat > "$_wpa_tmpd/empty-extra.json" <<'EOF'
{
  "mlan0": {
    "roaming": {
      "enabled": true,
      "generate_network_blocks": true,
      "extra_ssids": []
    },
    "bgscan": {"enabled": true}
  }
}
EOF
cat > "$_wpa_tmpd/empty-extra.conf" <<'EOF'
update_config=0
network={
    ssid="base"
    key_mgmt=WPA-PSK
    psk="12345678"
}
EOF
if WIFI_INIT_CONF_JSON="$_wpa_tmpd/empty-extra.json" \
    wifi_wpa_conf_is_multi_topology mlan0 "$_wpa_tmpd/empty-extra.conf"; then
    log_pass "Mode A identity survives an empty extra_ssids list"
else
    log_fail "Mode A identity survives an empty extra_ssids list"
fi

mkdir -p "$_wpa_tmpd/run"
cat > "$_wpa_tmpd/run/mlan0.roam-policy.json" <<'EOF'
{"version":1,"iface":"mlan0","roaming_enabled":true,"bgscan_enabled":true,"generate_network_blocks":true,"extra_ssids":[]}
EOF
cat > "$_wpa_tmpd/live-mode-b.json" <<'EOF'
{"mlan0":{"roaming":{"generate_network_blocks":false},"bgscan":{"enabled":false}}}
EOF
if WIFI_RUN_DIR="$_wpa_tmpd/run" WIFI_INIT_CONF_JSON="$_wpa_tmpd/live-mode-b.json" \
    wifi_wpa_conf_is_multi_topology mlan0 "$_wpa_tmpd/empty-extra.conf"; then
    log_pass "boot snapshot wins over runtime topology JSON edits"
else
    log_fail "boot snapshot wins over runtime topology JSON edits"
fi

# snapshot이 이미 생성된 boot에서 파일만 삭제되면 live JSON으로
# topology를 재해석하지 않고 writer도 보수적 multi 판정으로 fail-closed한다.
rm -f "$_wpa_tmpd/run/mlan0.roam-policy.json"
: > "$_wpa_tmpd/.mlan0.roam-policy.latched"
if WIFI_RUN_DIR="$_wpa_tmpd/run" WIFI_INIT_CONF_JSON="$_wpa_tmpd/live-mode-b.json" \
    wifi_wpa_conf_is_multi_topology mlan0 "$_wpa_tmpd/empty-extra.conf"; then
    log_pass "deleted boot snapshot blocks live topology fallback"
else
    log_fail "deleted boot snapshot blocks live topology fallback"
fi
cp "$_wpa_tmpd/empty-extra.conf" "$_wpa_tmpd/deleted-snapshot-sync.conf"
if WIFI_RUN_DIR="$_wpa_tmpd/run" WIFI_INIT_CONF_JSON="$_wpa_tmpd/live-mode-b.json" \
    wifi_init_sync_extra_ssid_blocks mlan0 "$_wpa_tmpd/deleted-snapshot-sync.conf"; then
    log_fail "deleted boot snapshot blocks extra-block writer fallback"
elif cmp -s "$_wpa_tmpd/empty-extra.conf" "$_wpa_tmpd/deleted-snapshot-sync.conf"; then
    log_pass "deleted boot snapshot blocks extra-block writer fallback"
else
    log_fail "deleted boot snapshot failure leaves extra-block conf unchanged"
fi

cat > "$_wpa_tmpd/run/mlan0.roam-policy.json" <<'EOF'
{"version":1,"iface":"mlan0","roaming_enabled":true,"bgscan_enabled":true,"generate_network_blocks":true,"extra_ssids":["BootOffice"]}
EOF
cp "$_wpa_tmpd/empty-extra.conf" "$_wpa_tmpd/snapshot-sync.conf"
if WIFI_RUN_DIR="$_wpa_tmpd/run" WIFI_INIT_CONF_JSON="$_wpa_tmpd/live-mode-b.json" \
    wifi_init_sync_extra_ssid_blocks mlan0 "$_wpa_tmpd/snapshot-sync.conf"; then
    expect_equal "extra block sync uses boot snapshot after service restart" \
        "$(grep -Ec '^[[:space:]]*network[[:space:]]*=' "$_wpa_tmpd/snapshot-sync.conf")" "2"
    expect_equal "extra block sync ignores mutated live JSON" \
        "$(conf_ssid_identities "$_wpa_tmpd/snapshot-sync.conf" | grep -cx 'BootOffice')" "1"
else
    log_fail "extra block sync uses boot snapshot after service restart"
fi

# Shared SSID identity contract: valid leading/trailing spaces, UTF-8,
# backslash, and quote bytes survive the writer byte-exactly. 직렬화 표기는
# wifi_ssid_to_conf_value 가 고른다(안전하면 따옴표, `"` 포함 시 hex).
cat > "$_wpa_tmpd/special-ssid.json" <<'EOF'
{"mlan0":{"roaming":{"generate_network_blocks":true,"extra_ssids":["  게스트 \\ \" exact  "]}}}
EOF
cp "$_wpa_tmpd/empty-extra.conf" "$_wpa_tmpd/special-ssid.conf"
_special_ssid='  게스트 \ " exact  '
_special_hex=$(python3 -c 'import sys; print(sys.argv[1].encode("utf-8").hex())' "$_special_ssid")
if WIFI_INIT_CONF_JSON="$_wpa_tmpd/special-ssid.json" \
   WIFI_RUN_DIR="$_wpa_tmpd/special-run" \
   WIFI_ROAM_POLICY_LATCH_DIR="$_wpa_tmpd/special-latch" \
   wifi_init_sync_extra_ssid_blocks mlan0 "$_wpa_tmpd/special-ssid.conf"; then
    expect_equal "extra SSID special bytes serialize as exact hex" \
        "$(grep -Ec "^[[:space:]]+ssid=${_special_hex}$" "$_wpa_tmpd/special-ssid.conf")" "1"
else
    log_fail "valid special UTF-8 extra SSID is accepted"
fi

cat > "$_wpa_tmpd/dedup-extra.json" <<'EOF'
{"mlan0":{"roaming":{"generate_network_blocks":true,"extra_ssids":["base","office","office","guest","base"]}}}
EOF
cp "$_wpa_tmpd/empty-extra.conf" "$_wpa_tmpd/dedup-extra.conf"
if WIFI_INIT_CONF_JSON="$_wpa_tmpd/dedup-extra.json" \
   WIFI_RUN_DIR="$_wpa_tmpd/dedup-run" \
   WIFI_ROAM_POLICY_LATCH_DIR="$_wpa_tmpd/dedup-latch" \
   wifi_init_sync_extra_ssid_blocks mlan0 "$_wpa_tmpd/dedup-extra.conf"; then
    expect_equal "base and repeated extras are removed in stable order" \
        "$(conf_ssid_identities "$_wpa_tmpd/dedup-extra.conf")" \
        "$(printf 'base\noffice\nguest')"
else
    log_fail "base and repeated extra SSIDs are accepted for deduplication"
fi

for _invalid_extra_json in \
    '[""]' \
    '["bad\u007f"]' \
    '["가가가가가가가가가가가"]'; do
    printf '{"mlan0":{"roaming":{"generate_network_blocks":true,"extra_ssids":%s}}}\n' \
        "$_invalid_extra_json" > "$_wpa_tmpd/invalid-extra.json"
    cp "$_wpa_tmpd/empty-extra.conf" "$_wpa_tmpd/invalid-extra.conf"
    cp "$_wpa_tmpd/invalid-extra.conf" "$_wpa_tmpd/invalid-extra.before"
    if WIFI_INIT_CONF_JSON="$_wpa_tmpd/invalid-extra.json" \
       WIFI_RUN_DIR="$_wpa_tmpd/invalid-run" \
       WIFI_ROAM_POLICY_LATCH_DIR="$_wpa_tmpd/invalid-latch" \
       wifi_init_sync_extra_ssid_blocks mlan0 "$_wpa_tmpd/invalid-extra.conf"; then
        log_fail "invalid SSID list must be rejected: $_invalid_extra_json"
    elif cmp -s "$_wpa_tmpd/invalid-extra.before" "$_wpa_tmpd/invalid-extra.conf"; then
        log_pass "invalid SSID rejection is non-mutating: $_invalid_extra_json"
    else
        log_fail "invalid SSID rejection mutated conf: $_invalid_extra_json"
    fi
    rm -rf "$_wpa_tmpd/invalid-run" "$_wpa_tmpd/invalid-latch"
done

_wpa_parser=$(command -v wpa_supplicant || true)
if [ -n "$_wpa_parser" ]; then
    _parser_log="$_wpa_tmpd/wpa-parser.log"
    "$_wpa_parser" -D none -i wlanpkgtest0 -c "$_wpa_tmpd/special-ssid.conf" -dd \
        >"$_parser_log" 2>&1 || true
    if grep -q 'Successfully initialized wpa_supplicant' "$_parser_log" \
       && ! grep -q 'Failed to read or parse configuration' "$_parser_log"; then
        log_pass "real wpa_supplicant parser accepts generated hex SSID config"
    else
        log_fail "real wpa_supplicant parser must accept generated hex SSID config"
    fi
else
    log_fail "real wpa_supplicant parser is required for SSID serialization coverage"
fi

cat > "$_wpa_tmpd/manual-multi.conf" <<'EOF'
network={
    ssid="one"
}
network={
    ssid="two"
}
EOF
cat > "$_wpa_tmpd/run/mlan0.roam-policy.json" <<'EOF'
{"version":1,"iface":"mlan0","roaming_enabled":false,"bgscan_enabled":true,"generate_network_blocks":false,"extra_ssids":[]}
EOF
if WIFI_RUN_DIR="$_wpa_tmpd/run" \
    wifi_wpa_conf_is_multi_topology mlan0 "$_wpa_tmpd/manual-multi.conf"; then
    log_pass "manual multi-block conf is protected from single-SSID writers"
else
    log_fail "manual multi-block conf is protected from single-SSID writers"
fi

# 구성 검사는 boot snapshot을 jq 한 번으로 검증하면서 generate_network_blocks도
# 읽는다. jq를 호출 기록 래퍼로 가려 횟수를 보고, 경우별 판정을 고정한다.
cat > "$_wpa_tmpd/single.conf" <<'EOF'
network={
    ssid="one"
}
EOF
{ cat "$_wpa_tmpd/single.conf"
  echo '# >>> wifi_extra_ssid auto-generated (do not edit) >>>'; } > "$_wpa_tmpd/sentinel.conf"
_topo_jq=$(mktemp -d)
printf '#!/bin/sh\necho call >> "%s/calls"\nexec "%s" "$@"\n' \
    "$_topo_jq" "$(command -v jq)" > "$_topo_jq/jq"
chmod +x "$_topo_jq/jq"
_topo_policy() {
    printf '{"version":1,"iface":"%s","roaming_enabled":true,"bgscan_enabled":true,"generate_network_blocks":%s,"extra_ssids":%s}\n' \
        "$1" "$2" "$3"
}
_topo_case() {
    printf '%s\n' "$3" > "$_wpa_tmpd/run/mlan0.roam-policy.json"
    rm -f "$_topo_jq/calls"
    if PATH="$_topo_jq:$PATH" WIFI_RUN_DIR="$_wpa_tmpd/run" \
        wifi_wpa_conf_is_multi_topology mlan0 "$4"; then
        _topo_got=multi
    else
        _topo_got=single
    fi
    expect_equal "topology check: $1" "$_topo_got" "$2"
    _topo_calls=0
    [ -e "$_topo_jq/calls" ] && _topo_calls=$(wc -l < "$_topo_jq/calls")
    expect_equal "topology check reads the snapshot with one jq call: $1" "$_topo_calls" "1"
}
_topo_case "Mode B on one block" single "$(_topo_policy mlan0 false '[]')" "$_wpa_tmpd/single.conf"
_topo_case "Mode B with valid extras" single \
    "$(_topo_policy mlan0 false '["office","guest net"]')" "$_wpa_tmpd/single.conf"
_topo_case "Mode B with an empty extra SSID" multi \
    "$(_topo_policy mlan0 false '[""]')" "$_wpa_tmpd/single.conf"
_topo_case "Mode A snapshot on one block" multi "$(_topo_policy mlan0 true '[]')" "$_wpa_tmpd/single.conf"
_topo_case "snapshot of another interface" multi "$(_topo_policy mlan1 false '[]')" "$_wpa_tmpd/single.conf"
_topo_case "Mode B with the extra-SSID sentinel" multi \
    "$(_topo_policy mlan0 false '[]')" "$_wpa_tmpd/sentinel.conf"
_topo_case "Mode B on two blocks" multi "$(_topo_policy mlan0 false '[]')" "$_wpa_tmpd/manual-multi.conf"
if [ "$(id -u)" != 0 ]; then
    cp "$_wpa_tmpd/single.conf" "$_wpa_tmpd/unreadable.conf"
    chmod 000 "$_wpa_tmpd/unreadable.conf"
    _topo_case "unreadable conf" multi "$(_topo_policy mlan0 false '[]')" "$_wpa_tmpd/unreadable.conf"
    chmod 600 "$_wpa_tmpd/unreadable.conf"
fi
rm -rf "$_topo_jq"
rm -rf "$_wpa_tmpd"

echo ""
echo "=== checked boot topology atomic install failures ==="
for _boot_operation in normalize generate remove-empty remove-mode-b remove-missing-template set-global; do
    for _boot_fault in stage mv installed dir; do
        run_boot_atomic_fault_case "$_boot_operation" "$_boot_fault"
    done
done

# Required topology transforms are bounded by their stable section comments, not
# source line numbers. Every fail guard in that section must terminate wifi_init
# before the later bgscan/supplicant continuation can run.
_boot_transform_region=$(awk '
    index($0, "# backup_file") && index($0, "scan_freq/freq_list") { in_topology=1 }
    in_topology && /^# bgscan/ { exit }
    in_topology { print }
' "$WIFI_INIT_SH")
if printf '%s\n' "$_boot_transform_region" | grep -Fq 'wifi_wpa_conf_normalize_file' \
   && printf '%s\n' "$_boot_transform_region" | grep -Fq 'wifi_init_sync_extra_ssid_blocks' \
   && printf '%s\n' "$_boot_transform_region" | awk '
        /^[[:space:]]*if ! / { guards++; waiting=1; next }
        waiting && /^[[:space:]]*exit 1$/ { exits++; waiting=0; next }
        waiting && /^[[:space:]]*fi$/ { missing++; waiting=0 }
        END { exit !(guards > 0 && exits == guards && missing == 0) }
    ';
then
    log_pass "wifi_init fails closed when required wpa topology preparation fails"
else
    log_fail "wifi_init must exit before supplicant continuation on topology failure"
fi
rm -rf "$_atomic_bin"

_fb_tmpd=$(mktemp -d)
printf 'network={\n    freq_list=5180 5200\n    scan_freq=5180 5200\n}\n' > "$_fb_tmpd/c1.conf"
expect_equal "freq_bands 5G-only" "$(wifi_init_conf_freq_bands "$_fb_tmpd/c1.conf")" "5G"
printf 'network={\n    freq_list=2412 5180\n}\n' > "$_fb_tmpd/c2.conf"
expect_equal "freq_bands mixed" "$(wifi_init_conf_freq_bands "$_fb_tmpd/c2.conf")" "2G 5G"
printf 'network={\n    scan_freq=2412 # home only\n}\n' > "$_fb_tmpd/c3.conf"
expect_equal "freq_bands 2G + comment tokens" "$(wifi_init_conf_freq_bands "$_fb_tmpd/c3.conf")" "2G"
printf 'network={\n    ssid="x"\n}\n' > "$_fb_tmpd/c4.conf"
expect_equal "freq_bands no restriction" "$(wifi_init_conf_freq_bands "$_fb_tmpd/c4.conf")" ""
printf 'freq_list=5180 5200\nnetwork={\n    freq_list=2412\n    scan_freq=2437\n}\n' > "$_fb_tmpd/c5.conf"
expect_equal "freq_bands uses canonical global precedence" \
    "$(wifi_init_conf_freq_bands "$_fb_tmpd/c5.conf")" "5G"
expect_equal "freq_bands missing file" "$(wifi_init_conf_freq_bands "$_fb_tmpd/none.conf")" ""
rm -rf "$_fb_tmpd"

# 부팅은 backup_file 복원 후 canonical 정규화, 그 다음 extra block 생성 순서다.
_normalize_line=$(grep -n 'wifi_wpa_conf_normalize_file.*wpa_supplicant-mlan0' "$WIFI_INIT_SH" | head -1 | cut -d: -f1 || true)
_generate_line=$(grep -n 'wifi_init_sync_extra_ssid_blocks mlan0' "$WIFI_INIT_SH" | head -1 | cut -d: -f1 || true)
if [ -n "$_normalize_line" ] && [ -n "$_generate_line" ] && [ "$_normalize_line" -lt "$_generate_line" ]; then
    log_pass "wifi_init normalizes mlan0 before generating blocks"
else
    log_fail "wifi_init normalizes mlan0 before generating blocks"
fi

for _template in "$WPA_TEMPLATE0" "$WPA_TEMPLATE1"; do
    expect_equal "$(basename "$_template") uses update_config=0" \
        "$(grep -Ec '^update_config=0$' "$_template" || true)" "1"
    expect_equal "$(basename "$_template") has one global freq_list" \
        "$(awk '
            /^[[:space:]]*#/ { next }
            /^[[:space:]]*network[[:space:]]*=/ { in_net=1 }
            !in_net && /^[[:space:]]*freq_list[[:space:]]*=/ { n++ }
            in_net && /^[[:space:]]*}/ { in_net=0 }
            END { print n+0 }
        ' "$_template")" "1"
    expect_equal "$(basename "$_template") has no scan_freq" \
        "$(grep -Ec '^[[:space:]]*scan_freq[[:space:]]*=' "$_template" || true)" "0"
done

echo ""
echo "=== wifi_init_conf_status: JSON 객체 하나만 읽을 수 있는 설정이다 (#542) ==="
# 빈·공백·문서 두 개는 `jq empty` 를 통과해 0(읽을 수 있음)이었고, 호출자가 키 부재 기본값을 적용했다.
_cs_tmpd=$(mktemp -d)
conf_status_of() {
    local rc=0
    wifi_init_conf_status "$1" || rc=$?
    printf '%s' "$rc"
}
printf '{"mlan0":{}}\n' > "$_cs_tmpd/one.json"
printf '{"mlan0":' > "$_cs_tmpd/broken.json"
: > "$_cs_tmpd/empty.json"
printf '  \n' > "$_cs_tmpd/whitespace.json"
printf '{"mlan0":{}}\n{"mlan0":{}}\n' > "$_cs_tmpd/two-docs.json"
expect_equal "conf status: one object is readable" "$(conf_status_of "$_cs_tmpd/one.json")" "0"
expect_equal "conf status: missing file" "$(conf_status_of "$_cs_tmpd/missing.json")" "1"
for _cs in broken empty whitespace two-docs; do
    expect_equal "conf status: $_cs config is unreadable" "$(conf_status_of "$_cs_tmpd/$_cs.json")" "3"
done
rm -rf "$_cs_tmpd"

echo ""
echo "=== wpa_supplicant scan_res_valid_for_connect ==="
_sv_tmpd=$(mktemp -d)

# JSON 값 해석: 값 / 키 부재 기본값 / 범위 밖 기본값(rc 2) / 읽기 실패(rc 1, 출력 없음)
sv_resolve() {
    local out rc=0
    out=$(WIFI_INIT_CONF_JSON="$_sv_tmpd/conf.json" wifi_init_get_scan_res_valid_for_connect "$1") || rc=$?
    printf '%s rc=%s' "$out" "$rc"
}
printf '{"mlan0":{"wpa_supplicant":{"enabled":true,"scan_res_valid_for_connect":30}},"mlan1":{"wpa_supplicant":{"enabled":true}}}\n' \
    > "$_sv_tmpd/conf.json"
expect_equal "scan validity reads mlan0 value" "$(sv_resolve mlan0)" "30 rc=0"
expect_equal "scan validity defaults when key is absent" "$(sv_resolve mlan1)" "180 rc=0"
for _sv_case in 0:0 3600:3600; do
    printf '{"mlan0":{"wpa_supplicant":{"scan_res_valid_for_connect":%s}}}\n' "${_sv_case%%:*}" > "$_sv_tmpd/conf.json"
    expect_equal "scan validity accepts ${_sv_case%%:*}" "$(sv_resolve mlan0)" "${_sv_case#*:} rc=0"
done
for _sv_bad in 3601 -1 12.5 '"180"' true; do
    printf '{"mlan0":{"wpa_supplicant":{"scan_res_valid_for_connect":%s}}}\n' "$_sv_bad" > "$_sv_tmpd/conf.json"
    expect_equal "scan validity rejects $_sv_bad with default" "$(sv_resolve mlan0)" "180 rc=2"
done
printf '{"mlan0":' > "$_sv_tmpd/conf.json"
expect_equal "scan validity reports unreadable config" "$(sv_resolve mlan0)" " rc=1"
# 빈·공백·문서 두 개도 읽기 실패다 — 예전에는 빈 값(또는 두 줄)을 0 으로 내 conf 에 그대로 적혔다(#542).
for _sv_bad in empty whitespace two-docs; do
    case "$_sv_bad" in
        empty) : > "$_sv_tmpd/conf.json" ;;
        whitespace) printf '  \n' > "$_sv_tmpd/conf.json" ;;
        two-docs) printf '{"mlan0":{"wpa_supplicant":{"scan_res_valid_for_connect":30}}}\n{}\n' \
            > "$_sv_tmpd/conf.json" ;;
    esac
    expect_equal "scan validity reports $_sv_bad config as unreadable" "$(sv_resolve mlan0)" " rc=1"
done
rm -f "$_sv_tmpd/conf.json"
expect_equal "scan validity reports missing config" "$(sv_resolve mlan0)" " rc=1"

# conf 전역 줄: 첫 update_config 앞에 하나, 멱등, 기존 줄 갱신·중복 제거
cp "$WPA_TEMPLATE0" "$_sv_tmpd/wpa.conf"
wifi_wpa_conf_normalize_file "$_sv_tmpd/wpa.conf"
cp "$_sv_tmpd/wpa.conf" "$_sv_tmpd/normalized.conf"
wifi_wpa_conf_set_global "$_sv_tmpd/wpa.conf" scan_res_valid_for_connect 180
expect_equal "global line is inserted once" \
    "$(grep -c '^scan_res_valid_for_connect=180$' "$_sv_tmpd/wpa.conf" || true)" "1"
expect_equal "global line precedes update_config" \
    "$(grep -A1 '^scan_res_valid_for_connect=' "$_sv_tmpd/wpa.conf" | tail -1)" "update_config=0"
expect_equal "global line changes nothing else" \
    "$(diff "$_sv_tmpd/normalized.conf" "$_sv_tmpd/wpa.conf" | grep -c '^[<>]' || true)" "1"
cp "$_sv_tmpd/wpa.conf" "$_sv_tmpd/once.conf"
wifi_wpa_conf_set_global "$_sv_tmpd/wpa.conf" scan_res_valid_for_connect 180
if cmp -s "$_sv_tmpd/once.conf" "$_sv_tmpd/wpa.conf"; then
    log_pass "global line update is idempotent"
else
    log_fail "global line update is idempotent"
fi
{ printf 'scan_res_valid_for_connect=5\n# scan_res_valid_for_connect=1\n'; cat "$_sv_tmpd/normalized.conf"; } \
    > "$_sv_tmpd/stale.conf"
sed -i 's/^update_config=0$/scan_res_valid_for_connect=7\nupdate_config=0/' "$_sv_tmpd/stale.conf"
wifi_wpa_conf_set_global "$_sv_tmpd/stale.conf" scan_res_valid_for_connect 60
expect_equal "global line replaces every stale copy" \
    "$(grep -c '^scan_res_valid_for_connect=' "$_sv_tmpd/stale.conf" || true)" "1"
expect_equal "global line keeps comments" \
    "$(grep -c '^# scan_res_valid_for_connect=1$' "$_sv_tmpd/stale.conf" || true)" "1"
expect_equal "global line carries the new value" \
    "$(grep -A1 '^scan_res_valid_for_connect=' "$_sv_tmpd/stale.conf")" \
    "$(printf 'scan_res_valid_for_connect=60\nupdate_config=0')"

# 다른 writer: canonical 재렌더와 extra SSID 블록 생성을 거쳐도 다시 적용하면 바뀌지 않는다
wifi_wpa_conf_render_canonical "$_sv_tmpd/wpa.conf" "$_sv_tmpd/rendered.conf" "5180 5200 5220 5240"
if cmp -s "$_sv_tmpd/wpa.conf" "$_sv_tmpd/rendered.conf"; then
    log_pass "canonical render keeps the global line in place"
else
    log_fail "canonical render keeps the global line in place"
fi
mkdir -p "$_sv_tmpd/run" "$_sv_tmpd/latches"
printf '{"mlan0":{"roaming":{"generate_network_blocks":true,"extra_ssids":["office"]}}}\n' > "$_sv_tmpd/extra.json"
if WIFI_INIT_CONF_JSON="$_sv_tmpd/extra.json" WIFI_RUN_DIR="$_sv_tmpd/run" \
   WIFI_ROAM_POLICY_LATCH_DIR="$_sv_tmpd/latches" \
   wifi_init_sync_extra_ssid_blocks mlan0 "$_sv_tmpd/wpa.conf"; then
    cp "$_sv_tmpd/wpa.conf" "$_sv_tmpd/extra.conf"
    wifi_wpa_conf_set_global "$_sv_tmpd/wpa.conf" scan_res_valid_for_connect 180
    if grep -q 'ssid="office"' "$_sv_tmpd/extra.conf" \
       && cmp -s "$_sv_tmpd/extra.conf" "$_sv_tmpd/wpa.conf"; then
        log_pass "extra SSID blocks keep the global line in place"
    else
        log_fail "extra SSID blocks keep the global line in place"
    fi
else
    log_fail "extra SSID sync accepts conf with the global line"
fi

printf 'country=KR\n' > "$_sv_tmpd/no-network.conf"
wifi_wpa_conf_set_global "$_sv_tmpd/no-network.conf" scan_res_valid_for_connect 180
expect_equal "global line is appended without network block" \
    "$(cat "$_sv_tmpd/no-network.conf")" "$(printf 'country=KR\nscan_res_valid_for_connect=180')"
if wifi_wpa_conf_set_global "$_sv_tmpd/absent.conf" scan_res_valid_for_connect 180 \
   && [ ! -e "$_sv_tmpd/absent.conf" ]; then
    log_pass "global line skips a missing conf"
else
    log_fail "global line skips a missing conf"
fi

# wifi_init.sh 의 실제 부팅 블록을 임시 conf 경로로 실행한다.
_sv_block=$(awk '
    /^# mlanN\.wpa_supplicant\.scan_res_valid_for_connect/ { on = 1 }
    on { print }
    on && /^unset _sv_iface/ { exit }
' "$WIFI_INIT_SH")
run_sv_boot_block() {
    local json="$1" override="${2:-}"
    WIFI_INIT_CONF_JSON="$json" bash -c '
        set -euo pipefail
        . "$1"
        log_file="$2/logger.log"
        logger() { printf "%s\n" "$*" >> "$log_file"; }
        tag=wifi_init
        eval "$3"
        eval "$4"
        echo reached
    ' _ "$LIB" "$_sv_tmpd" "$override" "${_sv_block//\/etc\/wpa_supplicant/$_sv_tmpd/boot}"
}
mkdir -p "$_sv_tmpd/boot"
cp "$_sv_tmpd/normalized.conf" "$_sv_tmpd/boot/wpa_supplicant-mlan0.conf"
cp "$_sv_tmpd/normalized.conf" "$_sv_tmpd/boot/wpa_supplicant-mlan1.conf"
printf '{"mlan0":{"wpa_supplicant":{"scan_res_valid_for_connect":45}},"mlan1":{"wpa_supplicant":{"scan_res_valid_for_connect":"x"}}}\n' \
    > "$_sv_tmpd/boot.json"
: > "$_sv_tmpd/logger.log"
expect_equal "boot block runs to completion" "$(run_sv_boot_block "$_sv_tmpd/boot.json")" "reached"
expect_equal "boot block applies mlan0 value" \
    "$(grep '^scan_res_valid_for_connect=' "$_sv_tmpd/boot/wpa_supplicant-mlan0.conf")" "scan_res_valid_for_connect=45"
expect_equal "boot block applies default for invalid mlan1 value" \
    "$(grep '^scan_res_valid_for_connect=' "$_sv_tmpd/boot/wpa_supplicant-mlan1.conf")" "scan_res_valid_for_connect=180"
expect_file_contains "boot block warns about the invalid value" "$_sv_tmpd/logger.log" \
    'local0.warning .*\[mlan1\] wpa_supplicant.scan_res_valid_for_connect must be an integer'
cp "$_sv_tmpd/boot/wpa_supplicant-mlan0.conf" "$_sv_tmpd/boot-before.conf"
printf '{"mlan0":' > "$_sv_tmpd/broken.json"
: > "$_sv_tmpd/logger.log"
expect_equal "boot block continues with unreadable config" "$(run_sv_boot_block "$_sv_tmpd/broken.json")" "reached"
if cmp -s "$_sv_tmpd/boot-before.conf" "$_sv_tmpd/boot/wpa_supplicant-mlan0.conf"; then
    log_pass "unreadable config keeps the existing conf value"
else
    log_fail "unreadable config keeps the existing conf value"
fi
expect_file_contains "boot block warns about unreadable config" "$_sv_tmpd/logger.log" \
    'config unreadable - keeping scan_res_valid_for_connect'
: > "$_sv_tmpd/logger.log"
expect_equal "boot block continues when conf update fails" \
    "$(run_sv_boot_block "$_sv_tmpd/boot.json" 'wifi_wpa_conf_set_global() { return 1; }')" "reached"
expect_file_contains "boot block logs the failed conf update" "$_sv_tmpd/logger.log" \
    'local0.err .*\[mlan0\] wpa conf scan_res_valid_for_connect update failed'

_sv_extra_line=$(grep -n 'wifi_init_sync_extra_ssid_blocks mlan1' "$WIFI_INIT_SH" | head -1 | cut -d: -f1 || true)
_sv_apply_line=$(grep -n 'wifi_wpa_conf_set_global' "$WIFI_INIT_SH" | head -1 | cut -d: -f1 || true)
if [ -n "$_sv_extra_line" ] && [ -n "$_sv_apply_line" ] && [ "$_sv_extra_line" -lt "$_sv_apply_line" ]; then
    log_pass "wifi_init applies scan validity after the conf topology transforms"
else
    log_fail "wifi_init applies scan validity after the conf topology transforms"
fi
rm -rf "$_sv_tmpd"

# --- HE capability width (11axcfg) helpers (#510) ---
# 5 GHz HE PHY capability byte0 B2(40/80 MHz)를 bw 에 맞추는 헬퍼. mlanutl 은 상태 파일로
# GET/SET 을 흉내 낸다: GET 은 실기처럼 헤더 한 줄 뒤 16바이트씩, SET 은 conf 의
# [Band]·[HECap] 바이트를 읽어 55바이트로 채운다(2026-11-28 보드 1 프로브 출력 형식).
echo ""
echo "=== HE capability width helpers (#510) ==="

_he_tmpd=$(mktemp -d)
export HE_FAKE_DIR="$_he_tmpd"
_he_orig='02 ff 00 19 00 23 03 08 00 02 00 00 04 30 72 c9 fd 01 a0 0a 00 3d 00 f0 ff f0 ff a1 ff 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00'
_he_b2off=$(printf '%s\n' "$_he_orig" | awk '{$13 = "00"; print}')
_he_json_ax='{"mlan0":{"STANDARD":"ax"},"mlan1":{"STANDARD":"ac"},"global":{}}'
mkdir -p "$_he_tmpd/bin"
cat > "$_he_tmpd/bin/mlanutl" <<'EOF'
#!/bin/bash
st="$HE_FAKE_DIR"
echo "mlanutl $*" >> "$st/calls"
# httxcfg: 상태 파일 "BG A". GET 은 실기 형식(2026-12-02 보드 1), SET 은 대역 인자(1=BG, 2=A, 없으면 둘 다).
if [ "${2:-}" = httxcfg ]; then
    read -r bg a < "$st/httx"
    if [ $# -eq 2 ]; then
        [ -f "$st/httx_get_fail" ] && exit 1
        printf 'HT Tx cfg: \n    BG band:  %s\n     A band:  %s\n' "$bg" "$a"
        exit 0
    fi
    [ -f "$st/httx_set_fail" ] && exit 1
    [ -f "$st/httx_set_ignore" ] && exit 0
    case "${4:-}" in 1) bg=$3 ;; 2) a=$3 ;; *) bg=$3; a=$3 ;; esac
    echo "$bg $a" > "$st/httx"
    exit 0
fi
[ "${2:-}" = 11axcfg ] || exit 0
if [ $# -eq 2 ]; then
    [ -f "$st/get_fail" ] && exit 1
    echo "11axcfg: len=55"
    awk '{for (i = 1; i <= NF; i++) printf "%s%s", $i, (i % 16 == 0 || i == NF) ? "\n" : " "}' "$st/he"
    exit 0
fi
[ -f "$st/set_fail" ] && exit 1
[ -f "$st/set_ignore" ] && exit 0
awk '/^\[Band\]/ {s = 1; next} /^\[\/Band\]/ {s = 0; next}
     /^\[HECap\]/ {s = 1; next} /^\[\/HECap\]/ {s = 0; next}
     s && !/^#/ {for (i = 1; i <= NF; i++) t[n++] = $i}
     END {while (n < 55) t[n++] = "00"; for (i = 0; i < 55; i++) printf "%s%s", t[i], (i < 54) ? " " : "\n"}' "$3" > "$st/he.new"
if [ -f "$st/set_corrupt_mcs" ]; then
    awk '{$24 = "fa"; print}' "$st/he.new" > "$st/he.c" && mv "$st/he.c" "$st/he.new"
fi
mv "$st/he.new" "$st/he"
EOF
chmod +x "$_he_tmpd/bin/mlanutl"
_he_saved_path=$PATH
PATH="$_he_tmpd/bin:$PATH"
_he_saved_json_set=${WIFI_INIT_CONF_JSON+set}
_he_saved_json=${WIFI_INIT_CONF_JSON-}
export WIFI_INIT_CONF_JSON="$_he_tmpd/conf.json"

he_reset() { # [$1 = JSON]
    printf '%s\n' "$_he_orig" > "$_he_tmpd/he"
    echo "0x00000063 0x00000063" > "$_he_tmpd/httx"
    rm -f "$_he_tmpd/calls" "$_he_tmpd/get_fail" "$_he_tmpd/set_fail" "$_he_tmpd/set_ignore" "$_he_tmpd/set_corrupt_mcs" \
          "$_he_tmpd/httx_get_fail" "$_he_tmpd/httx_set_fail" "$_he_tmpd/httx_set_ignore"
    printf '%s\n' "${1:-$_he_json_ax}" > "$WIFI_INIT_CONF_JSON"
}
httx_state() { cat "$_he_tmpd/httx"; }
he_state() { cat "$_he_tmpd/he"; }
he_b0() { awk '{print $13}' "$_he_tmpd/he"; }
he_count() { # $1 pattern → 호출 기록에서 일치하는 줄 수
    local n
    n=$(grep -c -- "$1" "$_he_tmpd/calls" 2>/dev/null || true)
    echo "${n:-0}"
}
he_edit() { # $1 awk 문 — 상태 레코드를 바꾼다
    awk "$1" "$_he_tmpd/he" > "$_he_tmpd/he.t" && mv "$_he_tmpd/he.t" "$_he_tmpd/he"
}

# 매핑: 스키마 bw enum 과 같은 입력만 받는다(20=B2 해제, 그 외=B2 설정).
for _he_case in 20:0 40:1 80:1 auto:1; do
    expect_equal "he b2 mapping ${_he_case%%:*}" "$(wifi_init_bw_to_he_b2 "${_he_case%%:*}")" "${_he_case##*:}"
done
if wifi_init_bw_to_he_b2 160 >/dev/null 2>&1; then
    log_fail "he b2 mapping rejects 160"
else
    log_pass "he b2 mapping rejects 160"
fi

# conf: GET 토큰의 TLV 길이(0x19)만큼만 쓰고 PHY byte0 만 바꾼다(출하 conf 와 같은 절 형식).
_he_conf_expected='[Band]
02
[/Band]
[HECap]
ff 00
19 00
23
03 08 00 02 00 00
00 30 72 c9 fd 01 a0 0a 00 3d 00
f0 ff f0 ff
a1 ff 01
[/HECap]'
expect_equal "he cap conf clears only B2 within the TLV length" "$(wifi_he_cap_conf "$_he_orig" 0)" "$_he_conf_expected"
expect_equal "he cap conf without a target keeps byte0" "$(wifi_he_cap_conf "$_he_orig" | sed -n '9p')" "04 30 72 c9 fd 01 a0 0a 00 3d 00"

# bw 20 → B2 해제, 나머지(MCS 맵 포함) 보존, SET 1회.
he_reset
_rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
expect_equal "he bw20 applies (rc)" "$_rc" 0
expect_equal "he bw20 clears B2 and keeps every other byte" "$(he_state)" "$_he_b2off"
expect_equal "he bw20 issues one SET" "$(he_count 'mlan0 11axcfg /')" 1

# 이미 같으면 SET 하지 않는다.
: > "$_he_tmpd/calls"
_rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
expect_equal "he bw20 again is a no-op (rc)" "$_rc" 0
expect_equal "he bw20 again issues no SET" "$(he_count 'mlan0 11axcfg /')" 0

# 40/80/auto 는 B2 를 원래 값(1)으로 되돌린다.
for _bw in 80 40 auto; do
    he_reset
    printf '%s\n' "$_he_b2off" > "$_he_tmpd/he"
    _rc=0; wifi_init_apply_he_bw mlan0 "$_bw" || _rc=$?
    expect_equal "he bw$_bw restores B2 (rc)" "$_rc" 0
    expect_equal "he bw$_bw restores the original record" "$(he_state)" "$_he_orig"
done

# 적용 대상이 아니면 11axcfg 를 부르지 않고 3 을 돌려준다.
for _he_json in '{"mlan0":{"STANDARD":"ac"},"global":{}}' '{"mlan0":{},"global":{"STANDARD":"n"}}'; do
    he_reset "$_he_json"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he not applicable for $_he_json (rc)" "$_rc" 3
    expect_equal "he not applicable for $_he_json (no 11axcfg call)" "$(he_count 11axcfg)" 0
done
# mlan1 은 STANDARD 가 ax 여도 다루지 않는다(제품에서 ax 미지원) — STANDARD 판정과 따로 본다.
he_reset '{"mlan0":{"STANDARD":"ax"},"mlan1":{"STANDARD":"ax"},"global":{}}'
_rc=0; wifi_init_apply_he_bw mlan1 20 || _rc=$?
expect_equal "he not applicable on mlan1 (rc)" "$_rc" 3
expect_equal "he not applicable on mlan1 (no 11axcfg call)" "$(he_count 11axcfg)" 0

# STANDARD 가 없거나(칩 최대) ax·6 이면 적용한다(전역 값으로도).
for _he_json in '{"mlan0":{},"global":{}}' '{"mlan0":{"STANDARD":"6"},"global":{}}' '{"mlan0":{},"global":{"STANDARD":"AX"}}'; do
    he_reset "$_he_json"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he applicable for $_he_json (rc)" "$_rc" 0
    expect_equal "he applicable for $_he_json (B2 cleared)" "$(he_b0)" 00
done

# STANDARD 해석은 wifi_init.sh 의 _apply_dev_cap_mask 와 같다(A-R1-002): iface 값이 비면 global,
# 4·5·6 은 n·ac·ax 별칭, n·ac 만 dev_cap_mask 로 11ax 를 끈다(미지정·잘못된 값은 칩 기본 = 11ax).
for _he_json in '{"mlan0":{"STANDARD":""},"global":{"STANDARD":"ac"}}' \
                '{"mlan0":{"STANDARD":"5"},"global":{}}' \
                '{"mlan0":{"STANDARD":"4"},"global":{"STANDARD":"ax"}}'; do
    he_reset "$_he_json"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he STANDARD rule: not applicable for $_he_json (rc)" "$_rc" 3
    expect_equal "he STANDARD rule: no 11axcfg for $_he_json" "$(he_count 11axcfg)" 0
done
for _he_json in '{"mlan0":{"STANDARD":""},"global":{"STANDARD":"ax"}}' \
                '{"mlan0":{"STANDARD":"bogus"},"global":{"STANDARD":"ac"}}'; do
    he_reset "$_he_json"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he STANDARD rule: applicable for $_he_json (rc)" "$_rc" 0
    expect_equal "he STANDARD rule: B2 cleared for $_he_json" "$(he_b0)" 00
done

# 두 STANDARD 가 모두 비면 _apply_dev_cap_mask 처럼 global.DEV_CAP_MASK 원시값을 본다(#513 보드 실기):
# dev_cap_mask bit 16 이 0 이면 드라이버가 11ax 를 끈다. 그때도 GET 은 5 GHz 레코드를 주지만 SET 은
# 종료 코드 0 으로 반영되지 않아(set_ignore) 적용하면 실패(1)가 된다 — 해당 없음(3)으로 두고 부르지 않는다.
# 드라이버(moal)는 값의 공백·탭을 모두 지우고 읽으므로 공백이 든 값도 11ax 를 끈다(#516 A-R1-001).
# bit 10 이 0 이면 드라이버가 5 GHz(BAND_A)를 빼 5G HE SET 을 거부한다 — 이것도 해당 없음(#516 A-R1-002).
for _he_json in '{"mlan0":{"STANDARD":""},"global":{"STANDARD":"","DEV_CAP_MASK":"0xfffcffff"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xFFFCDFFF"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffeffff"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"-196609"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"4294770687"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffcffff "}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":" 0xfffcffff"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffc ffff"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffcffff\t"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":" -196609 "}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffffbff"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"4294966271"}}'; do
    he_reset "$_he_json"; touch "$_he_tmpd/set_ignore"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he DEV_CAP_MASK rule: not applicable for $_he_json (rc)" "$_rc" 3
    expect_equal "he DEV_CAP_MASK rule: no 11axcfg for $_he_json" "$(he_count 11axcfg)" 0
done
# bit 16 이 1 이면(bit 17 = 6 GHz 만 끈 값 포함) 11ax 는 켜져 있다. 값이 없거나 숫자로 못 읽으면 원시값을
# 판단에 쓰지 않고, STANDARD 가 있으면 _apply_dev_cap_mask 처럼 원시값을 쓰지 않는다 — 모두 적용한다.
for _he_json in '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xffffffff"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffdffff"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":""}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"bogus"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0XFFFCFFFF"}}' \
                '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xffffdfff"}}' \
                '{"mlan0":{"STANDARD":"ax"},"global":{"DEV_CAP_MASK":"0xfffcffff"}}' \
                '{"mlan0":{"STANDARD":"ax"},"global":{"DEV_CAP_MASK":"0xfffffbff"}}' \
                '{"mlan0":{},"global":{"STANDARD":"ax","DEV_CAP_MASK":"0xfffcffff"}}'; do
    he_reset "$_he_json"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he DEV_CAP_MASK rule: applicable for $_he_json (rc)" "$_rc" 0
    expect_equal "he DEV_CAP_MASK rule: B2 cleared for $_he_json" "$(he_b0)" 00
done
he_reset '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffcffff"}}'
expect_equal "he DEV_CAP_MASK rule: snapshot is empty when 11ax is masked off" "$(wifi_init_he_bw_snapshot mlan0)" ""
he_reset '{"mlan0":{},"global":{"DEV_CAP_MASK":"0xfffffbff "}}'
expect_equal "he DEV_CAP_MASK rule: snapshot is empty when 5 GHz is masked off" "$(wifi_init_he_bw_snapshot mlan0)" ""

# 적용 대상인데 GET 불가·5 GHz HE 레코드가 아니면(결합 전 빈 HE TLV 포함) 못 읽음(4) — 해당 없음(3)과
# 구분해 호출자가 경고를 남긴다(A-R1-001). SET 은 하지 않는다.
he_reset; touch "$_he_tmpd/get_fail"
_rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
expect_equal "he GET failure is unreadable (rc)" "$_rc" 4
for _he_bad in '{$1 = "01"; print}' '{$6 = "24"; print}' '{$2 = "fe"; print}' '{NF = 54; print}' \
               '{for (i = 4; i <= NF; i++) $i = "00"; print}' '{NF = 5; print}'; do
    he_reset; he_edit "$_he_bad"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he invalid record [$_he_bad] is unreadable (rc)" "$_rc" 4
    expect_equal "he invalid record [$_he_bad] issues no SET" "$(he_count 'mlan0 11axcfg /')" 0
done

# SET 실패·반영 안 됨·MCS 맵 변경은 실패(1).
for _he_fault in set_fail set_ignore set_corrupt_mcs; do
    he_reset; touch "$_he_tmpd/$_he_fault"
    _rc=0; wifi_init_apply_he_bw mlan0 20 || _rc=$?
    expect_equal "he $_he_fault fails (rc)" "$_rc" 1
done

# 스냅샷과 전체 레코드 복원(롤백 경로).
he_reset
_he_snap=$(wifi_init_he_bw_snapshot mlan0)
expect_equal "he snapshot returns the 5 GHz record" "$_he_snap" "$_he_orig"
printf '%s\n' "$_he_b2off" > "$_he_tmpd/he"
_rc=0; wifi_he_cap_set mlan0 "$_he_snap" || _rc=$?
expect_equal "he full-record restore (rc)" "$_rc" 0
expect_equal "he full-record restore brings back the snapshot" "$(he_state)" "$_he_orig"
he_reset '{"mlan0":{"STANDARD":"ac"},"global":{}}'
expect_equal "he snapshot is empty when not applicable" "$(wifi_init_he_bw_snapshot mlan0)" ""
expect_equal "he snapshot does not call 11axcfg when not applicable" "$(he_count 11axcfg)" 0

# 복원 확인(롤백·OPC 복원, A-R1-001): SET 뒤 GET 의 B2·HE-MCS 맵이 스냅샷과 같으면 0,
# SET 실패·불일치는 1, SET 뒤 GET 을 못 읽으면 확인 불가 2(호출자는 경고만 남긴다).
he_reset; printf '%s\n' "$_he_b2off" > "$_he_tmpd/he"
_rc=0; wifi_he_cap_restore mlan0 "$_he_orig" || _rc=$?
expect_equal "he restore verified (rc)" "$_rc" 0
expect_equal "he restore brings back the snapshot" "$(he_state)" "$_he_orig"
for _he_fault in set_fail set_ignore set_corrupt_mcs; do
    he_reset; printf '%s\n' "$_he_b2off" > "$_he_tmpd/he"; touch "$_he_tmpd/$_he_fault"
    _rc=0; wifi_he_cap_restore mlan0 "$_he_orig" || _rc=$?
    expect_equal "he restore with $_he_fault fails (rc)" "$_rc" 1
done
he_reset; printf '%s\n' "$_he_b2off" > "$_he_tmpd/he"; touch "$_he_tmpd/get_fail"
_rc=0; wifi_he_cap_restore mlan0 "$_he_orig" || _rc=$?
expect_equal "he restore whose GET fails is unverified (rc)" "$_rc" 2
expect_equal "he restore whose GET fails still issued the SET" "$(he_state)" "$_he_orig"

# --- httxcfg(보드 송신 20/40) helpers (#510) ---
# 실기 형식 GET 을 두 대역 값으로 읽는다.
he_reset
expect_equal "httx get parses both bands" "$(wifi_httx_get mlan0)" "0x00000063 0x00000063"
touch "$_he_tmpd/httx_get_fail"
_rc=0; wifi_httx_get mlan0 >/dev/null || _rc=$?
expect_equal "httx get fails when GET fails (rc)" "$_rc" 1

# mlan0 의 11ax: bw 20 → 0x61(두 대역), SET 1회. 이미 같으면 SET 하지 않는다.
he_reset
_rc=0; wifi_init_apply_httx_bw mlan0 20 || _rc=$?
expect_equal "httx ax bw20 applies (rc)" "$_rc" 0
expect_equal "httx ax bw20 clears bit1 on both bands" "$(httx_state)" "0x00000061 0x00000061"
expect_equal "httx ax bw20 issues one SET" "$(he_count 'mlan0 httxcfg 0x')" 1
: > "$_he_tmpd/calls"
_rc=0; wifi_init_apply_httx_bw mlan0 20 || _rc=$?
expect_equal "httx ax bw20 again is a no-op (rc)" "$_rc" 0
expect_equal "httx ax bw20 again issues no SET" "$(he_count 'mlan0 httxcfg 0x')" 0
for _bw in 40 80 auto; do
    he_reset; echo "0x00000061 0x00000061" > "$_he_tmpd/httx"
    _rc=0; wifi_init_apply_httx_bw mlan0 "$_bw" || _rc=$?
    expect_equal "httx ax bw$_bw restores the boot default (rc)" "$_rc" 0
    expect_equal "httx ax bw$_bw restores the boot default" "$(httx_state)" "0x00000063 0x00000063"
done

# mlan0 의 n·ac 는 bw 와 무관하게 부팅 기본값을 둔다 — 송신 처리는 지금과 같고, 앞선 ax bw 20 이 남긴
# 0x61 은 기본값으로 돌린다.
he_reset '{"mlan0":{"STANDARD":"ac"},"global":{}}'
_rc=0; wifi_init_apply_httx_bw mlan0 20 || _rc=$?
expect_equal "httx ac bw20 keeps the boot default (rc)" "$_rc" 0
expect_equal "httx ac bw20 keeps the boot default (no SET)" "$(he_count 'mlan0 httxcfg 0x')" 0
he_reset '{"mlan0":{"STANDARD":"n"},"global":{}}'; echo "0x00000061 0x00000061" > "$_he_tmpd/httx"
_rc=0; wifi_init_apply_httx_bw mlan0 40 || _rc=$?
expect_equal "httx n after an ax bw20 returns to the boot default (rc)" "$_rc" 0
expect_equal "httx n after an ax bw20 returns to the boot default" "$(httx_state)" "0x00000063 0x00000063"

# mlan1 은 다루지 않는다(3, 호출 없음).
he_reset '{"mlan0":{"STANDARD":"ax"},"mlan1":{"STANDARD":"ax"},"global":{}}'
_rc=0; wifi_init_apply_httx_bw mlan1 20 || _rc=$?
expect_equal "httx not applicable on mlan1 (rc)" "$_rc" 3
expect_equal "httx not applicable on mlan1 (no httxcfg call)" "$(he_count httxcfg)" 0

# GET·SET 실패, SET 이 반영되지 않음(다시 읽은 값이 다름)은 1.
for _httx_fault in httx_get_fail httx_set_fail httx_set_ignore; do
    he_reset; touch "$_he_tmpd/$_httx_fault"
    _rc=0; wifi_init_apply_httx_bw mlan0 20 || _rc=$?
    expect_equal "httx ax bw20 with $_httx_fault fails (rc)" "$_rc" 1
done

# 스냅샷: mlan0 이면 지금 두 대역 값, mlan1·GET 실패면 빈 출력.
he_reset; echo "0x00000063 0x00000061" > "$_he_tmpd/httx"
expect_equal "httx snapshot on mlan0" "$(wifi_httx_snapshot mlan0)" "0x00000063 0x00000061"
expect_equal "httx snapshot on mlan1 is empty" "$(wifi_httx_snapshot mlan1)" ""
touch "$_he_tmpd/httx_get_fail"
expect_equal "httx snapshot with an unreadable GET is empty" "$(wifi_httx_snapshot mlan0)" ""

# 복원: 대역별로 SET 하고 다시 읽어 스냅샷과 같은지 본다.
he_reset; echo "0x00000061 0x00000061" > "$_he_tmpd/httx"
_rc=0; wifi_httx_restore mlan0 "0x00000063 0x00000061" || _rc=$?
expect_equal "httx restore per band (rc)" "$_rc" 0
expect_equal "httx restore per band" "$(httx_state)" "0x00000063 0x00000061"
expect_equal "httx restore sets each band" "$(he_count 'mlan0 httxcfg 0x00000063 1')$(he_count 'mlan0 httxcfg 0x00000061 2')" 11
for _httx_fault in httx_set_fail httx_set_ignore httx_get_fail; do
    he_reset; echo "0x00000061 0x00000061" > "$_he_tmpd/httx"; touch "$_he_tmpd/$_httx_fault"
    _rc=0; wifi_httx_restore mlan0 "0x00000063 0x00000063" || _rc=$?
    expect_equal "httx restore with $_httx_fault fails (rc)" "$_rc" 1
done

# 부팅 경로: wifi_init.sh 가 쓰는 apply_radio_mode_bw 본문을 그대로 꺼내 실행한다.
_he_fn=$(awk '/^apply_radio_mode_bw\(\) \{$/ {f = 1} f {print} f && /^\}$/ {exit}' "$SCRIPT_DIR/wifi_radio_setup_lib.sh")
if [ -z "$_he_fn" ]; then
    log_fail "boot: apply_radio_mode_bw extracted from wifi_radio_setup_lib.sh"
else
    eval "$_he_fn"
    tag=he-test
    wlan_is_connected() { [ -f "$_he_tmpd/connected" ]; }
    logger() { printf '%s\n' "$*" >> "$_he_tmpd/log"; }
    sleep() { :; }
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"20"}},"global":{}}'
    apply_radio_mode_bw mlan0
    expect_equal "boot: radio.bw 20 clears HE B2 before association" "$(he_b0)" 00
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"80"}},"global":{}}'
    printf '%s\n' "$_he_b2off" > "$_he_tmpd/he"
    apply_radio_mode_bw mlan0
    expect_equal "boot: radio.bw 80 restores HE B2" "$(he_b0)" 04
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{}},"global":{}}'
    apply_radio_mode_bw mlan0
    expect_equal "boot: no radio.bw leaves 11axcfg alone" "$(he_count 11axcfg)" 0
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"20"}},"global":{}}'
    touch "$_he_tmpd/connected"
    apply_radio_mode_bw mlan0
    rm -f "$_he_tmpd/connected"
    expect_equal "boot: connected skips 11axcfg" "$(he_count 11axcfg)" 0
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"20"}},"global":{}}'
    touch "$_he_tmpd/set_fail"
    _rc=0; apply_radio_mode_bw mlan0 || _rc=$?
    expect_equal "boot: HE SET failure does not fail the boot step" "$_rc" 0
    # 결합 전 GET 에 HE 레코드가 없으면 조용히 넘기지 않고 warn 을 남긴다.
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"20"}},"global":{}}'
    touch "$_he_tmpd/get_fail"; : > "$_he_tmpd/log"
    _rc=0; apply_radio_mode_bw mlan0 || _rc=$?
    expect_equal "boot: unreadable HE record does not fail the boot step" "$_rc" 0
    expect_equal "boot: unreadable HE record leaves one warning" "$(grep -c 'local0\.warn .*11axcfg.*unreadable' "$_he_tmpd/log")" 1
    # DEV_CAP_MASK 원시값이 11ax 를 끄면(#513) 부팅도 11axcfg 를 부르지 않고 HE 경고를 남기지 않는다.
    he_reset '{"mlan0":{"STANDARD":"","radio":{"bw":"20"}},"global":{"STANDARD":"","DEV_CAP_MASK":"0xfffcffff"}}'
    touch "$_he_tmpd/set_ignore"; : > "$_he_tmpd/log"
    _rc=0; apply_radio_mode_bw mlan0 || _rc=$?
    expect_equal "boot: DEV_CAP_MASK 11ax off keeps the boot step ok" "$_rc" 0
    expect_equal "boot: DEV_CAP_MASK 11ax off skips 11axcfg" "$(he_count 11axcfg)" 0
    expect_equal "boot: DEV_CAP_MASK 11ax off leaves no 11axcfg warning" "$(grep -c '11axcfg' "$_he_tmpd/log")" 0
    # httxcfg(보드 송신 20/40, #510): ax bw 20 은 0x61, 80 은 부팅 기본값, n·ac·연결 중·bw 없음은 건드리지 않는다.
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"20"}},"global":{}}'
    apply_radio_mode_bw mlan0
    expect_equal "boot: ax radio.bw 20 clears httxcfg bit1" "$(httx_state)" "0x00000061 0x00000061"
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"80"}},"global":{}}'
    echo "0x00000061 0x00000061" > "$_he_tmpd/httx"
    apply_radio_mode_bw mlan0
    expect_equal "boot: ax radio.bw 80 keeps the httxcfg boot default" "$(httx_state)" "0x00000063 0x00000063"
    he_reset '{"mlan0":{"STANDARD":"ac","radio":{"bw":"20"}},"global":{}}'
    apply_radio_mode_bw mlan0
    expect_equal "boot: ac radio.bw 20 leaves httxcfg at the boot default" "$(httx_state)" "0x00000063 0x00000063"
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{}},"global":{}}'
    apply_radio_mode_bw mlan0
    expect_equal "boot: no radio.bw leaves httxcfg alone" "$(he_count httxcfg)" 0
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"20"}},"global":{}}'
    touch "$_he_tmpd/connected"
    apply_radio_mode_bw mlan0
    rm -f "$_he_tmpd/connected"
    expect_equal "boot: connected skips httxcfg" "$(he_count httxcfg)" 0
    he_reset '{"mlan0":{"STANDARD":"ax","radio":{"bw":"20"}},"global":{}}'
    touch "$_he_tmpd/httx_set_fail"; : > "$_he_tmpd/log"
    _rc=0; apply_radio_mode_bw mlan0 || _rc=$?
    expect_equal "boot: httxcfg failure does not fail the boot step" "$_rc" 0
    expect_equal "boot: httxcfg failure leaves one error" "$(grep -c 'local0\.err .*httxcfg' "$_he_tmpd/log")" 1
    unset -f wlan_is_connected logger sleep apply_radio_mode_bw
fi

PATH=$_he_saved_path
if [ "$_he_saved_json_set" = set ]; then
    export WIFI_INIT_CONF_JSON="$_he_saved_json"
else
    unset WIFI_INIT_CONF_JSON
fi
rm -rf "$_he_tmpd"

# ===== #507: radio JSON 잠금은 충돌(1)과 준비 실패(2, 원인)를 가른다 =====
# 진입점(nss·radio-apply·OPC)은 같은 run 디렉터리·flock 을 쓰는 앞 잠금에서 먼저 걸리므로,
# 디렉터리·flock 실패는 함수 단위로 고정한다. 별도 프로세스라 fd 8·PATH 가 새지 않는다.
_rj_tmpd=$(mktemp -d)
rj_probe() { # $1=run dir, $2=normal|flock65|noflock → "rc=N reason=R text=T"
    bash -c '
        . "$1"
        export WIFI_RUN_DIR="$2"
        case "$3" in
            flock65) mkdir -p "$4/stub" && printf "#!/bin/sh\nexit 65\n" > "$4/stub/flock" \
                       && chmod +x "$4/stub/flock" && PATH="$4/stub:$PATH" ;;
            noflock) mkdir -p "$4/nobin" && ln -sf "$(command -v mkdir)" "$4/nobin/mkdir" && PATH="$4/nobin" ;;
        esac
        rc=0
        wifi_radio_json_lock_acquire || rc=$?
        printf "rc=%s reason=%s text=%s\n" "$rc" "$WIFI_RADIO_JSON_LOCK_ERROR" \
            "$([ "$rc" = 0 ] || wifi_radio_json_lock_failure "$rc")"
    ' _ "$LIB" "$1" "$2" "$_rj_tmpd"
}
mkdir -p "$_rj_tmpd/run-ok"
expect_equal "radio JSON lock: a free lock → 0" \
    "$(rj_probe "$_rj_tmpd/run-ok" normal)" "rc=0 reason= text="
mkdir -p "$_rj_tmpd/run-busy"
flock "$_rj_tmpd/run-busy/radio-json.lock" -c 'sleep 5' &
_rj_holder=$!
sleep 0.2
expect_equal "radio JSON lock: held by another transaction → 1 busy" \
    "$(rj_probe "$_rj_tmpd/run-busy" normal)" "rc=1 reason= text=radio JSON transaction busy"
kill "$_rj_holder" 2>/dev/null || true
wait "$_rj_holder" 2>/dev/null || true
mkdir -p "$_rj_tmpd/run-dir/radio-json.lock"
expect_equal "radio JSON lock: an unopenable lock file → 2 with its path" \
    "$(rj_probe "$_rj_tmpd/run-dir" normal 2>/dev/null)" \
    "rc=2 reason=cannot open $_rj_tmpd/run-dir/radio-json.lock text=radio JSON lock unavailable (cannot open $_rj_tmpd/run-dir/radio-json.lock)"
: > "$_rj_tmpd/file"
expect_equal "radio JSON lock: a run directory that cannot be created → 2" \
    "$(rj_probe "$_rj_tmpd/file/run" normal 2>/dev/null)" \
    "rc=2 reason=cannot create $_rj_tmpd/file/run text=radio JSON lock unavailable (cannot create $_rj_tmpd/file/run)"
mkdir -p "$_rj_tmpd/run-65"
expect_equal "radio JSON lock: a flock error other than a conflict → 2" \
    "$(rj_probe "$_rj_tmpd/run-65" flock65)" \
    "rc=2 reason=flock failed (exit 65) text=radio JSON lock unavailable (flock failed (exit 65))"
mkdir -p "$_rj_tmpd/run-noflock"
expect_equal "radio JSON lock: no flock → 2" \
    "$(rj_probe "$_rj_tmpd/run-noflock" noflock)" \
    "rc=2 reason=flock not found text=radio JSON lock unavailable (flock not found)"
rm -rf "$_rj_tmpd"

# --- HE 판정 단일 함수 wifi_iface_he_applicable (#516) ---
# 부팅 _apply_dev_cap_mask 와 같은 규칙: mlan0 만, iface → global(빈 값 건너뜀) → DEV_CAP_MASK bit 16·10.
_ax_tmpd=$(mktemp -d)
ax_case() { # $1 iface, $2 mlan0.STANDARD, $3 global.STANDARD, $4 DEV_CAP_MASK(없으면 키 생략), $5 mlan1.STANDARD
    jq -n --arg s0 "$2" --arg g "$3" --arg d "${4-__none__}" --arg s1 "${5-}" '
        {mlan0:{STANDARD:$s0}, mlan1:{STANDARD:$s1}, global:{STANDARD:$g}}
        | if $d != "__none__" then .global.DEV_CAP_MASK = $d else . end' > "$_ax_tmpd/c.json"
    if declare -F wifi_iface_he_applicable >/dev/null 2>&1 \
       && wifi_iface_he_applicable "$1" "$_ax_tmpd/c.json"; then
        echo 0
    else
        echo 1
    fi
}
expect_equal "11ax: mlan0 STANDARD=ax → 11ax"            "$(ax_case mlan0 ax "" __none__)" 0
expect_equal "11ax: mlan0 empty + global ax → 11ax"      "$(ax_case mlan0 "" ax __none__)" 0
expect_equal "11ax: mlan0 empty + global AX(대문자)"     "$(ax_case mlan0 "" AX __none__)" 0
expect_equal "11ax: mlan0 empty + global ac → no"        "$(ax_case mlan0 "" ac __none__)" 1
expect_equal "11ax: both empty + mask 11ax off → no"     "$(ax_case mlan0 "" "" 0xfffcffff)" 1
expect_equal "11ax: both empty + mask 11ax on → 11ax"    "$(ax_case mlan0 "" "" 0xffffffff)" 0
expect_equal "11ax: both empty + no mask → chip default" "$(ax_case mlan0 "" "" __none__)" 0
expect_equal "11ax: both empty + mask 5 GHz off → no HE" "$(ax_case mlan0 "" "" 0xfffffbff)" 1
expect_equal "11ax: mlan0 ax + mask 5 GHz off → HE (mask unused)" "$(ax_case mlan0 ax "" 0xfffffbff)" 0
expect_equal "11ax: mlan0 n → no"                        "$(ax_case mlan0 n ax __none__)" 1
expect_equal "11ax: mlan0 ac → no"                       "$(ax_case mlan0 ac ax __none__)" 1
expect_equal "11ax: mlan0 4 → no"                        "$(ax_case mlan0 4 ax __none__)" 1
expect_equal "11ax: mlan0 5 → no"                        "$(ax_case mlan0 5 ax __none__)" 1
expect_equal "11ax: mlan0 6 → 11ax"                      "$(ax_case mlan0 6 "" __none__)" 0
expect_equal "11ax: mlan0 unknown value → chip default"  "$(ax_case mlan0 bogus "" 0xfffcffff)" 0
expect_equal "11ax: mlan1 ac → no"                       "$(ax_case mlan1 "" "" __none__ ac)" 1
expect_equal "11ax: mlan1 ax → no (mlan1 has no 11ax)"   "$(ax_case mlan1 "" "" __none__ ax)" 1
expect_equal "11ax: mlan1 empty + global ax → no"        "$(ax_case mlan1 "" ax __none__ "")" 1
rm -rf "$_ax_tmpd"

echo "PASS: $PASS_COUNT"
echo "FAIL: $FAIL_COUNT"

if [ "$FAIL_COUNT" -gt 0 ]; then
    exit 1
fi
