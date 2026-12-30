#!/bin/bash
if [ "${2:-}" = connectraw ] \
   && ! [[ "${WIFI_RAW_TRACE_START_MS:-}" =~ ^(0|[1-9][0-9]{0,13})$ \
           && "${WIFI_RAW_TRACE_ID:-}" =~ ^${WIFI_RAW_TRACE_START_MS:-none}-[0-9]{1,10}$ ]]; then
    if IFS=' .' read -r _raw_sec _raw_centi _raw_rest < /proc/uptime; then
        case "$_raw_sec:$_raw_centi" in
            *[!0-9:]*|:*) ;;
            *)
                _raw_centi=${_raw_centi#0}
                WIFI_RAW_TRACE_START_MS=$((_raw_sec * 1000 + ${_raw_centi:-0} * 10))
                WIFI_RAW_TRACE_ID="$WIFI_RAW_TRACE_START_MS-$$"
                export WIFI_RAW_TRACE_START_MS WIFI_RAW_TRACE_ID
                ;;
        esac
    fi
fi
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# The fast path owns its change guard and reply. Dispatch before the regular
# initialization and EXIT sync so FTP and local commands have the same cost.
if [ "${2:-}" = connectraw ]; then
    if [ -x "$SCRIPT_DIR/wifi_connect_raw.sh" ]; then
        RAW_CONNECT_HELPER="$SCRIPT_DIR/wifi_connect_raw.sh"
    else
        RAW_CONNECT_HELPER=/usr/local/scripts/wifi_connect_raw.sh
    fi
    RAW_CONNECT_IFACE=${1:-}
    shift 2
    exec "$RAW_CONNECT_HELPER" "$RAW_CONNECT_IFACE" "$@"
fi

# Prefer the sibling library for package/development invocation; the installed
# `/usr/local/bin/wifi` has no sibling and therefore uses the installed copy.
if [ -r "$SCRIPT_DIR/wifi_init_config_lib.sh" ]; then
    . "$SCRIPT_DIR/wifi_init_config_lib.sh"
else
    # shellcheck source=./wifi_init_config_lib.sh
    . "/usr/local/scripts/wifi_init_config_lib.sh"
fi
# 설치 전 환경(개발/테스트)에서는 스크립트 옆의 lib로 보충.
# 타깃은 /usr/local/bin/wifi 심볼릭 링크라 SCRIPT_DIR을 1차 경로로 못 쓴다.
if ! declare -f wifi_init_mode_to_bandcfg_mask >/dev/null 2>&1; then
    # 파일 존재 시에만 source — 없으면 조용히 skip(정상), 있으면 source의
    # syntax error는 그대로 노출(2>/dev/null로 삼키지 않음).
    [ -f "$SCRIPT_DIR/wifi_init_config_lib.sh" ] && . "$SCRIPT_DIR/wifi_init_config_lib.sh"
fi
# Development/test entry points can have an older installed library even though
# this sibling script is the package under test.  Load the sibling only when
# the new live-operation primitive is absent; installed images already carry it.
if ! declare -f wifi_scan_transition_lock_acquire >/dev/null 2>&1; then
    [ -f "$SCRIPT_DIR/wifi_init_config_lib.sh" ] && . "$SCRIPT_DIR/wifi_init_config_lib.sh"
fi
# shellcheck source=./wifi_fw_config_lib.sh
if [ -r /usr/local/scripts/wifi_fw_config_lib.sh ]; then
    . /usr/local/scripts/wifi_fw_config_lib.sh
elif [ -r "$SCRIPT_DIR/wifi_fw_config_lib.sh" ]; then
    . "$SCRIPT_DIR/wifi_fw_config_lib.sh"
fi
if [ -r "$SCRIPT_DIR/wifi_connect_fallback_lib.sh" ]; then
    . "$SCRIPT_DIR/wifi_connect_fallback_lib.sh"
else
    . /usr/local/scripts/wifi_connect_fallback_lib.sh
fi

tag=wifi.sh
IFACE=mlan
NUM=""
WPA_CONF_DIR="${WPA_CONF_DIR:-/etc/wpa_supplicant}"
WIFI_RUN_DIR="${WIFI_RUN_DIR:-/run/wifi}"
# 미커밋 radio stage(mode/bw) 디렉터리. 제품은 /tmp(재부팅 때 소멸), 시험은 자기 디렉터리를 지정한다(#543).
WIFI_RADIO_PENDING_DIR="${WIFI_RADIO_PENDING_DIR:-/tmp}"
# OPC ChangeIp 가 바꾼 ESSID 를 재부팅 때 되돌리기 위한 표식(wlan-opc#161, opcd essid_marker.h).
# 운영자가 mlan0 의 SSID 를 영구 변경(ssid/connect <ssid>)하면 지워 ChangeIp 체인을 끝낸다(#362).
OPC_ESSID_MARKER="${OPC_ESSID_MARKER:-/usr/local/opc/etc/changeip_essid.restore}"
RADIO_JSON_LOCKED=0

if [ "${1:-}" == "0" ] || [ "${1:-}" == "mlan0" ]; then
    IFACE=mlan0
    NUM=0
elif [ "${1:-}" == "1" ] || [ "${1:-}" == "mlan1" ]; then
    IFACE=mlan1
    NUM=1
elif [ "${1:-}" == "2" ] || [ "${1:-}" == "eth0" ]; then
    IFACE=eth0
    NUM=2
fi

# 비밀번호가 뒤따르는 이름(소문자로 비교한다).
is_secret_name() {
    case "${1,,}" in
        psk|stage-psk|key|pw|pass|passwd|password|passphrase|wpa_passphrase|sae_password) return 0 ;;
    esac
    return 1
}

# 시스템 로그에 남길 명령(#651). 비밀번호를 엉뚱한 자리에 쳐도 로그에 남지 않게 한다.
# - 모르는 명령은 단어를 하나도 남기지 않는다.
# - 비밀번호 이름 뒤는 모두 가린다. key 의 값은 인증 방식이지만 이름 때문에 비밀번호를 넣기 쉽다.
# - WPA 비밀번호는 8바이트 이상이므로 그보다 긴 단어는 주소·16진수·파일 이름과 아래 선택어만 남긴다. 주파수 목록은
#   주파수를 받는 명령에서만, 시각과 경로는 log 에서만, 긴 키 이름은 config 에서만 남긴다.
# - SSID 자리의 단어는 남긴다. 그 자리에 비밀번호를 치면 SSID 와 구별할 수 없다.
# 명령이나 8바이트 이상인 선택어를 새로 만들면 여기에도 넣는다(tests/test_wifi_command_log.py).
cmd_log_text() {
    local LC_ALL=C text=wifi cmd="${1:-}" word name=0 numbers=0 count=4
    local plain='^(([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?|([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}'
    plain+='|0x[0-9A-Fa-f]{1,8}|[A-Za-z0-9._/-]+\.(conf|bin|bin\.se)'
    plain+='|internal|external|interval|compress|mlan0-ip|peer-route|factory-profile'
    plain+='|--no-save|--current|--summary-lines|--roam-display'
    [ $# -gt 0 ] || { echo wifi; return; }
    case "$cmd" in
        0|1|2|mlan0|mlan1|eth0)
            text="wifi $cmd"
            shift
            [ $# -gt 0 ] || { echo "$text"; return; }
            cmd="$1" count=3
            case "$cmd" in
                info|restart|start|up|stop|down|status|br|roam|stat|mon|txpwr|txpwrlimit|config|mac|cal|mfg|spoof|scan \
                |mscan|rate|mcs|nss|antcfg|standard|mode|bw|radio-discard|radio_discard|radio-apply|radio_apply|log|ip|gt \
                |net|ssid|connect|freq|psk|stage-psk|key) ;;
                *) echo "$text [unknown command]"; return ;;
            esac
            ;;
        info|help|-h|--help|set|mfg|cal|txpwr|txpwrlimit|ant|stand|net|ip|log|backup) ;;
        *) echo "wifi [unknown command]"; return ;;
    esac
    case "$cmd" in
        ssid|connect|config) name=1 ;;&
        freq) count=$# ;;&
        ssid|connect|freq|scan|mscan) plain+='|([0-9]{1,3}|[2567][0-9]{3})([ ,]+([0-9]{1,3}|[2567][0-9]{3}))+' ;;
        log) plain+='|([0-9]{4}-[0-9]{2}-[0-9]{2}[ T]?)?([0-9]{2}:[0-9]{2}(:[0-9]{2})?)?|\.{0,2}(/[A-Za-z0-9._-]+)+/?' ;;
    esac
    plain+=')$'
    text="$text $cmd"
    is_secret_name "$cmd" && { echo "$text [redacted]"; return; }
    for word in "${@:2:count-1}"; do
        if is_secret_name "$word"; then
            text="$text $word [redacted]"
            break
        elif [ "$name" = 1 ]; then
            case "$cmd:$word" in
                connect:--|connect:--save|connect:--no-save|ssid:--) ;;
                ssid:*|connect:*) name=0 numbers=1 ;;
                config:*) name=0; [ "${#word}" -lt 8 ] || [[ "$word" =~ ^[a-z][a-z0-9]*(_[a-z0-9]+)+$ ]] || word="[redacted]" ;;
                *) name=0 ;;  # scan·mscan 의 --ssid 다음 단어
            esac
        elif [ "$numbers" = 1 ] && [[ "$word" == *[!0-9\ ,]* ]]; then
            word="[redacted]"
        elif [[ "$cmd:$word" == @(scan|mscan):--ssid ]]; then
            name=1
        elif [ "${#word}" -ge 8 ] && ! [[ "$word" =~ $plain ]]; then
            word="[redacted]"
        fi
        text="$text $word"
    done
    echo "$text"
}
logger -p local0.info "[$tag:$LINENO] [$IFACE] cmd : $(cmd_log_text "$@")"
trap 'wifi_wpa_run_child sync 2>/dev/null || true' EXIT

# `wconnect` exports one monotonic start and trace id.  Keep ordinary local
# invocations quiet; only FTP-triggered connects emit these phase timings.
ftpcmd_trace_log() {
    local phase="$1" now_ms elapsed_ms sec centi rest
    shift
    [[ "${FTPCMD_TRACE_START_MS:-}" =~ ^[0-9]+$ ]] || return 0
    [[ "${FTPCMD_TRACE_ID:-}" =~ ^[A-Za-z0-9._-]+$ ]] || return 0
    IFS=' .' read -r sec centi rest < /proc/uptime || return 0
    [[ "$sec" =~ ^[0-9]+$ && "$centi" =~ ^[0-9]+$ ]] || return 0
    centi=${centi#0}
    [ -n "$centi" ] || centi=0
    now_ms=$((sec * 1000 + centi * 10))
    elapsed_ms=$((now_ms - FTPCMD_TRACE_START_MS))
    [ "$elapsed_ms" -ge 0 ] || elapsed_ms=0
    logger -p local0.info \
        "[$tag:$LINENO] ftpcmd_timing trace=$FTPCMD_TRACE_ID phase=$phase elapsed_ms=$elapsed_ms iface=$IFACE $*" \
        >/dev/null 2>&1 || true
}

# ----- safe file update helpers -----
sync_path_or_global() {
    # BusyBox sync builds without -f may reject a path operand.  A successful
    # global sync is an acceptable durability fallback; failure of both is not.
    sync "$1" 2>/dev/null || sync 2>/dev/null
}

safe_install_sync() {
    # $1: src(tmp), $2: dst(real)
    local src="$1" dst="$2" mode="${3:-0644}" stage dst_dir
    case "$dst" in
        */wpa_supplicant-*.conf) mode=0600 ;;
    esac
    # install(1)을 dst에 직접 호출하면 unlink+copy라 power loss/동시 reader가 partial
    # 파일을 볼 수 있다. 같은 directory stage에 metadata까지 완성한 뒤 rename한다.
    stage=$(mktemp "${dst}.install.XXXXXX") || return 1
    if ! install -o root -g root -m "$mode" "$src" "$stage"; then
        rm -f "$stage"
        return 1
    fi
    if ! sync_path_or_global "$stage"; then
        rm -f "$stage"
        return 1
    fi
    if ! mv -f "$stage" "$dst"; then
        rm -f "$stage"
        return 1
    fi
    sync_path_or_global "$dst" || return 1
    dst_dir=${dst%/*}
    if [ "$dst_dir" != "$dst" ]; then
        sync_path_or_global "$dst_dir" || return 1
    fi
    return 0
}

safe_tmp_for() {
    # $1: target path
    mktemp "$1.tmp.XXXXXX"
}

# ----- nss / antcfg CLI (#504) -----
# .<iface>.antcfg / .antcfgnss 는 JSON 만 원자 갱신한다. 적용은 다음 wifi_init 시작의
# association 전 apply·verify 경로(wifi_fw_apply_antcfg / wifi_fw_apply_antcfgnss)가 맡는다.
# 라이브 SET 은 하지 않는다 — antcfg SET 은 RF_ANTENNA HostCmd 를 발행하고, antcfgnss SET 은
# 현재 association 을 바꾸지 못한다.

# 실제 SoC 기준 보드 종류(imx93). wifi_init 과 같은 판정(wifi_board_config.sh --detect)을
# 쓴다. 설치본 /usr/local/bin/wifi 는 심볼릭 링크라 SCRIPT_DIR 에 없으면 설치 경로를 쓴다.
fwcfg_board_type() {
    local helper=/usr/local/scripts/wifi_board_config.sh facts
    [ -x "$SCRIPT_DIR/wifi_board_config.sh" ] && helper="$SCRIPT_DIR/wifi_board_config.sh"
    facts=$("$helper" --detect 2>/dev/null) || return 1
    printf '%s\n' "$facts" | sed -n "s/^BOARD_TYPE='\([A-Za-z0-9._-]*\)'\$/\1/p" | grep .
}

# 후보 JSON 에서 이 섹션만 떼어 imx93 부팅 게이트(wifi_fw_validate_product_scan_profile)를
# 돌린다. 다른 섹션의 기존 위반과 섞지 않고 "이번 변경이 게이트 대상 키를 켜는가"만 본다 —
# 대상 키 목록은 lib 한 곳에 둔다. 0=걸림, 1=안 걸림, 2=판정 불가.
fwcfg_trips_scan_gate() {
    local candidate="$1" section="$2" board="$3" probe rc
    probe=$(mktemp) || return 2
    if ! jq --arg i "$IFACE" --arg s "$section" '{($i): {($s): .[$i][$s]}}' \
            "$candidate" > "$probe" 2>/dev/null; then
        rm -f -- "$probe"
        return 2
    fi
    wifi_fw_validate_product_scan_profile "$probe" "$board"
    rc=$?
    rm -f -- "$probe"
    [ "$rc" -ne 0 ] && return 0
    return 1
}

# #507: nss·antcfg 인자에서 --force 를 위치와 무관하게 떼어 낸다. 값(1·2·0xHHHH·on·off·마스크)은
# '-' 로 시작하지 않으므로, 그 밖의 '-' 인자는 값 검증으로 넘기지 않고 모르는 옵션으로 거부한다.
# $1=섹션(메시지용) 나머지=인자. 결과는 FWCFG_FORCE(0|1)와 FWCFG_ARGS. 0=정상, 1=모르는 옵션.
fwcfg_take_args() {
    local section="$1" a
    shift
    FWCFG_FORCE=0
    FWCFG_ARGS=()
    for a in "$@"; do
        case "$a" in
            --force) FWCFG_FORCE=1 ;;
            -*)
                echo "Error: unknown option '$a' (only --force is accepted); $IFACE.$section not changed" >&2
                return 1
                ;;
            *) FWCFG_ARGS+=("$a") ;;
        esac
    done
}

# #507: 드라이버(7ed1efd)는 user_htstream 니블마다 1..하드웨어 상한만 받는다(mlan_misc.c:4926).
# 88W9098(2x2)의 상한은 2 다 — 0.8.10 보드 실측에서 0x3222·0x2322·0x2232·0x2223·0x1101 은 SET 이
# 거부됐고 0x2222·0x1111 은 받았다. 형식이 틀린 값은 1 을 돌려준다(산술 평가 전에 거른다).
FWCFG_NSS_NIBBLE_MAX=2
fwcfg_nss_nibbles_ok() {
    local v shift_bits n
    _wifi_fw_is_user_htstream_value "$1" || return 1
    v=$(( $1 ))
    for shift_bits in 0 4 8 12; do
        n=$(( (v >> shift_bits) & 15 ))
        [ "$n" -ge 1 ] && [ "$n" -le "$FWCFG_NSS_NIBBLE_MAX" ] || return 1
    done
}

# 후보 JSON 을 만들어 wifi_init 과 같은 검증(wifi_fw_validate_<섹션>_config)과 imx93 게이트를
# 통과할 때만 원자 기록한다. 값 형식 검사는 그 검증 함수가 쓰는 _wifi_fw_is_ant_path /
# _wifi_fw_is_user_htstream_value 에 맡긴다 — CLI 와 소비자가 같은 형식 판정을 쓴다.
# antcfgnss 는 CLI 만 니블 범위(fwcfg_nss_nibbles_ok)를 더 본다(#507). 부팅 검증은 형식만 보고,
# 범위 밖 값은 드라이버 SET 이 거부해 미반영 마커로 드러난다 — 기존 기기의 부팅 동작은 그대로 둔다.
# $1=섹션(antcfg|antcfgnss) $2=동작(off|enable) $3=jq 필터($i,$v1,$v2) $4,$5=필터 값
# 0=기록함, 1=거부·실패(JSON 불변). FWCFG_FORCE=1 이면 게이트 대상 키도 기록하고
# FWCFG_GATE_FORCED=1 로 알린다. off 는 보드·검증·게이트를 보지 않는다(끄는 쪽은 항상 허용).
fwcfg_update() {
    local section="$1" action="$2" filter="$3" board="" tmp rc nss_value
    FWCFG_GATE_FORCED=0
    FWCFG_VERIFY_DROPPED=0
    if [ "$action" = enable ]; then
        if ! board=$(fwcfg_board_type); then
            echo "Error: cannot detect the board (wifi_board_config.sh --detect); $IFACE.$section not changed" >&2
            return 1
        fi
        if [ "$section" = antcfgnss ]; then
            case "$board" in
                imx93*) ;;
                *)
                    echo "Error: $board has no antcfgnss (user_htstream) ABI; $IFACE.antcfgnss not changed" >&2
                    return 1
                    ;;
            esac
        fi
    fi
    # OPC·라디오 CLI 도 이 파일을 읽고 고쳐 쓴다(FD8 radio-json.lock). 읽기~기록 구간이 겹치면
    # 한쪽 변경이 사라지므로 같은 잠금을 잡는다(비차단, 프로세스 끝까지 유지).
    wifi_radio_json_lock_acquire
    rc=$?
    if [ "$rc" -ne 0 ]; then
        exec 8>&-
        echo "Error: $(wifi_radio_json_lock_failure "$rc"); $IFACE.$section not changed" >&2
        return 1
    fi
    tmp=$(safe_tmp_for "$WIFI_INIT_CONF_JSON") || return 1
    if ! jq --arg i "$IFACE" --arg v1 "${4:-}" --arg v2 "${5:-}" "$filter" \
            "$WIFI_INIT_CONF_JSON" > "$tmp" 2>/dev/null; then
        rm -f -- "$tmp"
        echo "Error: cannot update $IFACE.$section in $WIFI_INIT_CONF_JSON; not changed" >&2
        return 1
    fi
    # 이번 기록이 기존 verify 를 지우는가 — 잠금 안에서 기록 전후로 판정한다(안내 출력용).
    if jq -e --arg i "$IFACE" --arg s "$section" '.[$i][$s] | type == "object" and has("verify")' \
            "$WIFI_INIT_CONF_JSON" >/dev/null 2>&1 \
       && ! jq -e --arg i "$IFACE" --arg s "$section" '.[$i][$s] | type == "object" and has("verify")' \
            "$tmp" >/dev/null 2>&1; then
        FWCFG_VERIFY_DROPPED=1
    fi
    if [ "$action" = enable ]; then
        if ! "wifi_fw_validate_${section}_config" "$tmp" "$IFACE"; then
            rm -f -- "$tmp"
            case "$section" in
                antcfg) echo "Error: $IFACE.antcfg would be invalid for wifi_init (tx/rx and verify paths: 1..0xFFFF as decimal without a leading zero or 0x hex; rx may be empty); not changed" >&2 ;;
                *) echo "Error: $IFACE.antcfgnss would be invalid for wifi_init (value: 0x-prefixed hex 0x1..0xFFFF, or 1/2); not changed" >&2 ;;
            esac
            return 1
        fi
        if [ "$section" = antcfgnss ]; then
            nss_value=$(jq -r --arg i "$IFACE" '.[$i].antcfgnss.value // ""' "$tmp" 2>/dev/null)
            if ! fwcfg_nss_nibbles_ok "$nss_value"; then
                rm -f -- "$tmp"
                echo "Error: $IFACE.antcfgnss value $nss_value needs every nibble (2G rx/tx, 5G rx/tx) in 1..$FWCFG_NSS_NIBBLE_MAX, the range the driver accepts; not changed" >&2
                return 1
            fi
        fi
        fwcfg_trips_scan_gate "$tmp" "$section" "$board"
        rc=$?
        if [ "$rc" -eq 0 ] && [ "${FWCFG_FORCE:-0}" = 1 ]; then
            FWCFG_GATE_FORCED=1
        elif [ "$rc" -eq 0 ]; then
            rm -f -- "$tmp"
            echo "Error: enabling $IFACE.$section trips the $board boot scan-profile gate (p149.115 scan wedge); not changed (add --force to write it anyway)" >&2
            return 1
        elif [ "$rc" -ne 1 ]; then
            rm -f -- "$tmp"
            echo "Error: cannot evaluate the boot scan-profile gate; $IFACE.$section not changed" >&2
            return 1
        fi
    fi
    if ! wifi_json_object_ok "$tmp"; then
        rm -f -- "$tmp"
        echo "Error: $IFACE.$section not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
        return 1
    fi
    if ! safe_install_sync "$tmp" "$WIFI_INIT_CONF_JSON"; then
        rm -f -- "$tmp"
        echo "Error: failed to write $WIFI_INIT_CONF_JSON; $IFACE.$section not changed" >&2
        return 1
    fi
    rm -f -- "$tmp"
    return 0
}

# wifi_init 이 적용하는(wifi_fw_validate_mcs_config 통과) mcs_tier 의 ht 티어 NSS(ht 7 → 1,
# 15 → 2). 꺼져 있거나 무효라 wifi_init 이 건너뛰는 섹션이면 출력하지 않는다.
fwcfg_ht_tier() {
    wifi_fw_validate_mcs_config "$WIFI_INIT_CONF_JSON" "$IFACE" || return 0
    case "$(jq -r --arg i "$IFACE" '.[$i].mcs_tier.ht // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null)" in
        7) echo 1 ;;
        15) echo 2 ;;
    esac
}

# user_htstream 값의 밴드별 실효 TX NSS 상한 = min(ht 티어, Tx 니블, Rx 니블)(driver-v2#41 실측,
# docs/wifi_init_conf_guide.md §11.4c). 니블: [15:12]=5G Tx, [11:8]=5G Rx, [7:4]=2.4G Tx,
# [3:0]=2.4G Rx. $1=검증된 0x 16진 값, $2=ht 티어 NSS(비면 미적용).
fwcfg_nss_cap() {
    local v=$(($1)) tier="${2:-}" c5 c2
    c5=$(((v >> 12) & 15))
    [ $(((v >> 8) & 15)) -lt "$c5" ] && c5=$(((v >> 8) & 15))
    c2=$(((v >> 4) & 15))
    [ $((v & 15)) -lt "$c2" ] && c2=$((v & 15))
    if [ -n "$tier" ]; then
        [ "$tier" -lt "$c5" ] && c5=$tier
        [ "$tier" -lt "$c2" ] && c2=$tier
    fi
    echo "5G $c5, 2.4G $c2"
}

fwcfg_show_nss() {
    local sec tier live v rc
    sec=$(jq -c --arg i "$IFACE" \
        '.[$i].antcfgnss // "(not configured)" | if type == "object" then del(._comment) else . end' \
        "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    echo "antcfgnss (JSON $WIFI_INIT_CONF_JSON, $IFACE): $sec"
    tier=$(fwcfg_ht_tier)
    echo "mcs_tier (JSON): enabled=$(jq -r --arg i "$IFACE" '.[$i].mcs_tier.enabled // false' "$WIFI_INIT_CONF_JSON" 2>/dev/null) ht=$(jq -r --arg i "$IFACE" '.[$i].mcs_tier.ht // "-"' "$WIFI_INIT_CONF_JSON" 2>/dev/null) -> $(if [ -n "$tier" ]; then echo "ht tier NSS $tier"; else echo "ht tier not applied"; fi)"
    # wifi_init 의 read-back(wifi_fw_apply_antcfgnss)과 같은 명령·파싱: 인자 없는 antcfg 의 user_htstream=.
    live=$(mlanutl "$IFACE" antcfg 2>/dev/null \
        | sed -n 's/.*user_htstream=\(0[xX][0-9A-Fa-f][0-9A-Fa-f]*\).*/\1/p' | tail -1)
    _wifi_fw_is_user_htstream_value "$live" || live=""
    echo "user_htstream (live, mlanutl $IFACE antcfg): ${live:-(not available)}"
    echo "TX NSS cap = min(ht tier, Tx nibble, Rx nibble), per band:"
    wifi_fw_validate_antcfgnss_config "$WIFI_INIT_CONF_JSON" "$IFACE"
    rc=$?
    case "$rc" in
        0)
            v=$(jq -r --arg i "$IFACE" '.[$i].antcfgnss.value' "$WIFI_INIT_CONF_JSON")
            echo "  configured $v (next wifi_init start): $(fwcfg_nss_cap "$v" "$tier")"
            ;;
        2) echo "  configured: antcfgnss disabled (driver default host NSS intent)" ;;
        *) echo "  configured: antcfgnss section invalid (wifi_init skips it)" ;;
    esac
    if [ -n "$live" ]; then
        echo "  live $live: $(fwcfg_nss_cap "$live" "$tier")"
    else
        echo "  live: user_htstream not available"
    fi
    fwcfg_note_disabled_iface
}

fwcfg_show_antcfg() {
    echo "antcfg (JSON $WIFI_INIT_CONF_JSON, $IFACE): $(jq -c --arg i "$IFACE" \
        '.[$i].antcfg // "(not configured)" | if type == "object" then del(._comment) else . end' \
        "$WIFI_INIT_CONF_JSON" 2>/dev/null)"
    echo "--- Live antcfg ($IFACE, read-only GET) ---"
    mlanutl "$IFACE" antcfg 2>/dev/null || echo "(antcfg not available)"
    fwcfg_note_disabled_iface
}

# wifi_init 은 꺼진 인터페이스의 라디오 기본값을 통째로 건너뛴다(apply_iface_radio_defaults).
# 같은 판정 함수·기본값(설정이 유효하면 키가 없을 때 false — wifi_init.sh IFACE_ENABLED_DEFAULT)으로
# 확인해, 켤 때까지 적용되지 않는다고 알린다.
fwcfg_note_disabled_iface() {
    local default=false
    wifi_init_conf_status "$WIFI_INIT_CONF_JSON" || default=true
    [ "$(wifi_init_get_iface_enabled "$IFACE" "$default")" = false ] || return 0
    echo "Note: $IFACE is disabled (.$IFACE.enabled is not true); wifi_init skips its radio defaults, so this setting is applied only after the interface is enabled"
}

fwcfg_report_forced() {
    [ "${FWCFG_GATE_FORCED:-0}" = 1 ] || return 0
    echo "Warning: --force: $IFACE.$1 is checked by the imx93 boot scan-profile gate; every wifi_init start will log local0.err and record product_scan_profile in /run/wifi/fwcfg_unapplied_mlan0 (shown by 'wifi 0 info')"
    echo "Warning: the gate guards against physical 1-path antenna settings, a p149.115 scan wedge cofactor (docs/wifi_init_conf_guide.md §11.4b)"
}

# nss 기록 뒤: 기록값, 적용 시점, ht 7 경고(Tx 니블 2 이상인데 ht 티어가 1), --force 경고.
fwcfg_report_nss() {
    local v verify n
    v=$(jq -r --arg i "$IFACE" '.[$i].antcfgnss.value' "$WIFI_INIT_CONF_JSON")
    verify=$(jq -r --arg i "$IFACE" '.[$i].antcfgnss.verify.user_htstream // "-"' "$WIFI_INIT_CONF_JSON")
    echo "antcfgnss updated for $IFACE: enabled=true value=$v verify.user_htstream=$verify"
    echo "Apply: next wifi_init start (including reboot), before association (antcfgnss SET + antcfg read-back)"
    fwcfg_note_disabled_iface
    n=$((v))
    if [ "$(fwcfg_ht_tier)" = 1 ] && { [ $(((n >> 12) & 15)) -ge 2 ] || [ $(((n >> 4) & 15)) -ge 2 ]; }; then
        echo "Warning: mcs_tier.ht=7 keeps the effective TX NSS of $IFACE at 1 (Tx nibble >= 2 has no effect); use 'wifi $IFACE mcs ht 15' to allow TX NSS 2"
    fi
    fwcfg_report_forced antcfgnss
}

# antcfg 기록 뒤: 기록값, 적용 시점, verify 제거 안내(fwcfg_update 가 판정), antcfgnss 와의 적용
# 순서, --force 경고.
fwcfg_report_antcfg() {
    echo "antcfg updated for $IFACE: enabled=true tx=$(jq -r --arg i "$IFACE" '.[$i].antcfg.tx' "$WIFI_INIT_CONF_JSON") rx=$(jq -r --arg i "$IFACE" '.[$i].antcfg.rx' "$WIFI_INIT_CONF_JSON")"
    echo "Apply: next wifi_init start (including reboot), before association (antcfg SET + GET)"
    fwcfg_note_disabled_iface
    if [ "${FWCFG_VERIFY_DROPPED:-0}" = 1 ]; then
        echo "Note: $IFACE.antcfg.verify removed because tx/rx changed (log-only: SET + GET are logged, not compared)"
    fi
    if wifi_fw_validate_antcfgnss_config "$WIFI_INIT_CONF_JSON" "$IFACE"; then
        echo "Note: $IFACE.antcfgnss is also enabled; wifi_init applies antcfg first and then antcfgnss, so user_htstream ends at the antcfgnss value $(jq -r --arg i "$IFACE" '.[$i].antcfgnss.value' "$WIFI_INIT_CONF_JSON")"
    fi
    fwcfg_report_forced antcfg
}

stage_custom_calibration() {
    # 사용자 파일을 /lib/firmware/cts에 원자적으로 반입하고 즉시 정상본을 만든다.
    local src="$1" basename dst tmp
    if [ ! -f "$src" ]; then
        echo "Error: cal conf not found: '$src'" >&2
        return 1
    fi
    basename=$(basename "$src")
    dst="$WIFI_CTS_DIR/$basename"

    if [ ! -x "$WIFI_CAL_BACKUP_SH" ]; then
        echo "Error: calibration backup helper not found: $WIFI_CAL_BACKUP_SH" >&2
        return 1
    fi

    if [ ! "$src" -ef "$dst" ]; then
        tmp=$(safe_tmp_for "$dst") || return 1
        if [ "$(id -u)" -eq 0 ]; then
            if ! install -o root -g root -m 0644 "$src" "$tmp"; then
                rm -f "$tmp"
                echo "Error: failed to stage '$src' into $WIFI_CTS_DIR" >&2
                return 1
            fi
        else
            if ! install -m 0644 "$src" "$tmp"; then
                rm -f "$tmp"
                echo "Error: failed to stage '$src' into $WIFI_CTS_DIR" >&2
                return 1
            fi
        fi
        if ! "$WIFI_CAL_BACKUP_SH" check "$tmp"; then
            rm -f "$tmp"
            echo "Error: invalid calibration: '$src'" >&2
            return 1
        fi
        if ! mv -f "$tmp" "$dst"; then
            rm -f "$tmp"
            echo "Error: failed to stage '$src' into $WIFI_CTS_DIR" >&2
            return 1
        fi
        sync "$dst" 2>/dev/null || sync
    fi

    if ! "$WIFI_CAL_BACKUP_SH" mark "$dst"; then
        echo "Error: failed to protect custom calibration: '$dst'" >&2
        return 1
    fi
    printf 'cts/%s\n' "$basename"
}

# sed -i 대신에도 통일하고 싶으면 사용(권한 보장)
apply_sed_update() {
    local target="$1"
    shift
    local tmp
    tmp="$(safe_tmp_for "$target")"
    trap 'rm -f "$tmp"' RETURN
    sed "$@" "$target" > "$tmp"
    safe_install_sync "$tmp" "$target"
    rm -f "$tmp"
    trap - RETURN
}

# ------------------------------------

WIFI_INIT_CONF_JSON="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
WIFI_CAL_BACKUP_SH="${WIFI_CAL_BACKUP_SH:-/usr/local/scripts/wifi_cal_backup.sh}"
WIFI_CTS_DIR="${WIFI_CTS_DIR:-/lib/firmware/cts}"
WIFI_LOGGER_CONTROL_SH="${WIFI_LOGGER_CONTROL_SH:-/usr/local/scripts/wifi_logger_control.sh}"
# 부팅 때 wired_mac_ip_get.py 가 찾아 둔 유선 peer MAC. `spoof static` 은 이 값을 target 으로 쓰지 않고
# 지금 관찰한 값과 다를 때 알림과 거부 안내에만 보인다(#597, #603).
WIFI_ETH_CLIENT_MAC_FILE="${WIFI_ETH_CLIENT_MAC_FILE:-/tmp/eth0_client_mac}"

# wpa assoc 완료(wpa_state=COMPLETED) 대기 상한(초) — connect / radio-apply 공통 기본값.
# radio-apply는 인자($3)로 케이스별 override 가능하며, 미지정 시 이 값을 따른다.
ASSOC_TIMEOUT_DEFAULT="${ASSOC_TIMEOUT_DEFAULT:-15}"
# env override가 비정수/빈값/0/음수면 connect·radio-apply 폴링 산술이 깨지므로 안전 기본값으로 보정.
case "$ASSOC_TIMEOUT_DEFAULT" in ''|*[!0-9]*) ASSOC_TIMEOUT_DEFAULT=15 ;; esac
ASSOC_TIMEOUT_DEFAULT=$((10#$ASSOC_TIMEOUT_DEFAULT))   # 선행 0(00/08 등) 10진수 정규화 → 8진수 산술에러·zero 방지
[ "$ASSOC_TIMEOUT_DEFAULT" -ge 1 ] || ASSOC_TIMEOUT_DEFAULT=15

# 설정 파일을 읽고 고쳐 쓰는 CLI 경로는 라디오 쓰기·OPC 와 같은 radio-json 잠금(FD8, 비차단)을 잡는다
# (#604). 읽기~기록 구간이 겹치면 한쪽 변경이 사라지기 때문이다. radio-apply 처럼 이미 잡은 경우
# (RADIO_JSON_LOCKED=1)와 이 프로세스가 이미 잡은 경우는 다시 잡지 않는다. 실패하면 FD8 을 닫고
# fwcfg_update 와 같은 문구를 stderr 에 낸 뒤 1 을 돌려준다. 잡은 쪽은 기록 직후 wifi_conf_json_unlock 으로
# 풀고, 기록에 실패하면 호출부가 곧 끝나 프로세스와 함께 풀린다. 기록 전에 FW 적용·파일 반입 같은 부작용이
# 있는 명령은 그 앞에서 미리 잡는다(이때 update_json_* 는 다시 잡지 않고 기록 뒤 푼다).
WIFI_CONF_JSON_LOCK_OWNED=0
wifi_conf_json_lock() {
    local rc
    [ "${RADIO_JSON_LOCKED:-0}" != 1 ] || return 0
    [ "$WIFI_CONF_JSON_LOCK_OWNED" != 1 ] || return 0
    wifi_radio_json_lock_acquire
    rc=$?
    if [ "$rc" -ne 0 ]; then
        exec 8>&-
        echo "Error: $(wifi_radio_json_lock_failure "$rc"); $1 not changed" >&2
        return 1
    fi
    WIFI_CONF_JSON_LOCK_OWNED=1
}

wifi_conf_json_unlock() {
    [ "$WIFI_CONF_JSON_LOCK_OWNED" = 1 ] || return 0
    exec 8>&-
    WIFI_CONF_JSON_LOCK_OWNED=0
}

# JSON mac 설정 수정 함수 (.mac.<iface>.<key>)
update_json_mac() {
    local iface="$1"
    local key="$2"
    local value="$3"

    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found"
        return 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed"
        return 1
    fi

    local rc
    wifi_conf_json_lock "mac.${iface}.${key}" || return 1
    if jq --arg v "$value" ".mac.${iface}.${key} = \$v" "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
        if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: mac.${iface}.${key} not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
        rc=$?
        wifi_conf_json_unlock
        return "$rc"
    else
        rm -f "${WIFI_INIT_CONF_JSON}.tmp"
        echo "Error: JSON update failed for ${iface}.${key}" >&2
        return 1
    fi
}

# 부팅 때 MAC override 를 받는 브리지 iface. wifi_init.sh 의 BRIDGE_IFACE 판정(91·261~273행)과
# 같게 빈 값·알 수 없는 값은 mlan0, none 은 브리지 없음으로 본다. 설정을 읽지 못하면 1.
wifi_mac_bridge_iface() {
    local raw
    raw=$(jq -r '.wbridge.bridge_iface // .global.BRIDGE_IFACE // "mlan0"' "$WIFI_INIT_CONF_JSON" 2>/dev/null) || return 1
    case "$raw" in
        none|mlan0|mlan1) echo "$raw" ;;
        *) echo "mlan0" ;;
    esac
}

# 부팅 때 쓰이는 MAC 결정 방식. wifi_init.sh 93·275~278행과 같게 알 수 없는 값은 default.
wifi_mac_mode() {
    local raw
    raw=$(jq -r '.wbridge.mac_mode // .global.MAC_MODE // "default"' "$WIFI_INIT_CONF_JSON" 2>/dev/null) || return 1
    case "$raw" in
        default|dynamic|static) echo "$raw" ;;
        *) echo "default" ;;
    esac
}

# 부팅 때 브리지 MAC override 가 실제로 도는지. wifi_init.sh 와 같게 wbridge.enabled(92·262·264행)와
# 브리지 iface 의 enabled(250~254·1154행: 설정을 읽을 수 있는데 키가 없으면 false)를 본다.
wifi_mac_bridge_active() {
    local iface="$1" enabled default=false
    enabled=$(jq -r 'if .wbridge.enabled then "true" else "false" end' "$WIFI_INIT_CONF_JSON" 2>/dev/null) || enabled=true
    [ "${enabled:-true}" != "false" ] || return 1
    wifi_init_conf_status "$WIFI_INIT_CONF_JSON" || default=true
    wifi_init_iface_is_enabled "$iface" "$default"
}

# 저장한 MAC 설정이 부팅 때 쓰이지 않으면 알리고(#597), 쓰이면 적용 시점을 알린다(#650).
# 저장 동작과 종료 코드는 바꾸지 않는다.
# $1=iface $2=브리지 iface(wifi_mac_bridge_iface) $3=mac_mode(wifi_mac_mode, 비우면 보지 않는다)
wifi_mac_target_notice() {
    local iface="$1" bridge="$2" mode="$3" unused=0
    if [ "$bridge" != "$iface" ]; then
        echo "Note: $iface 는 브리지 인터페이스가 아니어서(wbridge.bridge_iface=$bridge) mac.$iface.target 은 부팅 때 쓰이지 않는다" >&2
        return 0
    fi
    if [ -n "$mode" ] && [ "$mode" != "static" ]; then
        echo "Note: wbridge.mac_mode=$mode 라서 target 은 부팅 때 쓰이지 않는다. target 은 mac_mode=static 일 때만 쓰인다(Web UI 또는 설정 파일에서 바꾼다)" >&2
        unused=1
    fi
    if ! wifi_mac_bridge_active "$iface"; then
        echo "Note: 브리지가 꺼져 있어(wbridge.enabled 또는 $iface.enabled 가 true 가 아님) 부팅 때 $iface MAC 을 바꾸지 않고 base 를 쓴다. 설정은 저장했고 브리지를 켜면 적용된다" >&2
        unused=1
    fi
    [ "$unused" = 1 ] || note_apply "reboot."
}

# spoof 기록(#597): mac.<iface>.target 과, iface 가 브리지 iface 면 wbridge.mac_mode 까지 jq 한 번으로
# 쓴다. 둘 다 바뀌거나 하나도 바뀌지 않는다. 브리지 iface 가 아니면 target 만 쓴다.
# 판정한 브리지 iface 는 SPOOF_BRIDGE_IFACE 에 남긴다.
update_json_spoof() {
    local iface="$1" target="$2" mode="$3"

    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
        return 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed" >&2
        return 1
    fi
    local rc
    wifi_conf_json_lock "mac.${iface}.target" || return 1
    if ! SPOOF_BRIDGE_IFACE=$(wifi_mac_bridge_iface); then
        echo "Error: cannot read wbridge.bridge_iface; $WIFI_INIT_CONF_JSON left unchanged" >&2
        return 1
    fi
    [ "$SPOOF_BRIDGE_IFACE" = "$iface" ] || mode=""

    if jq --arg i "$iface" --arg t "$target" --arg m "$mode" \
        '.mac[$i].target = $t | if $m == "" then . else .wbridge.mac_mode = $m end' \
        "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
        if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: mac.${iface}.target not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
        rc=$?
        wifi_conf_json_unlock
        return "$rc"
    else
        rm -f "${WIFI_INIT_CONF_JSON}.tmp"
        echo "Error: JSON update failed for ${iface}.target" >&2
        return 1
    fi
}

# spoof static 이 고정할 MAC(#603): 부팅 때 남은 파일이 아니라 지금 eth0 에 보이는 유선 장치를 쓴다.
# `mac find` 듣기와 같은 헬퍼(_bridge_peer, 기본 3초)로 한 번 관찰해 후보가 정확히 하나면 SPOOF_MAC 에 남기고
# 0 을 돌려준다. 후보가 0개·여럿이거나 링크 down·오류면 이유와 고정 방법을 stderr 에 적고 1 을 돌려준다.
# 부팅 때 찾은 값($WIFI_ETH_CLIENT_MAC_FILE)은 출처로 쓰지 않고, 관찰과 다를 때 알림과 거부 안내에만 보인다.
# 관찰하는 동안 호출부가 쥔 설정 변경 잠금(shared)을 그대로 쥔다.
spoof_static_peer_mac() {
    local iface="$1" boot="" out rc mac bad=0 reason bridge
    local -a peers=()
    SPOOF_MAC=""
    if [ -f "$WIFI_ETH_CLIENT_MAC_FILE" ]; then
        boot=$(cat "$WIFI_ETH_CLIENT_MAC_FILE" 2>/dev/null) || boot=""
        if is_valid_mac "$boot"; then boot="${boot,,}"; else boot=""; fi
    fi
    if out=$(_bridge_peer); then rc=0; else rc=$?; fi
    if [ "$rc" -eq 0 ]; then
        [ -z "$out" ] || mapfile -t peers <<<"$out"
        [ "${#peers[@]}" -gt 0 ] || bad=1
        for mac in "${peers[@]}"; do
            is_valid_mac "$mac" || bad=1
        done
    fi
    if [ "$rc" -eq 0 ] && [ "$bad" -eq 0 ] && [ "${#peers[@]}" -eq 1 ]; then
        SPOOF_MAC="${peers[0],,}"
        if [ -n "$boot" ] && [ "$boot" != "$SPOOF_MAC" ]; then
            echo "Note: 부팅 때 찾은 유선 장치 MAC($boot)과 달라 지금 eth0 에 보이는 $SPOOF_MAC 으로 고정한다" >&2
        fi
        return 0
    fi
    if [ "$rc" -eq 0 ] && [ "$bad" -eq 1 ]; then
        reason="관찰 결과가 MAC 형식이 아니다"
    else
        case "$rc" in
            0) reason="후보가 ${#peers[@]}개라 하나를 고를 수 없다(관찰한 프레임이 많은 순): ${peers[*]}" ;;
            1) reason="관찰 시간 동안 아무것도 보내지 않은 장치는 찾지 못한다. 유선 장치에서 트래픽(예: ping)을 일으킨 뒤 다시 실행한다" ;;
            3) reason="eth0 링크가 down 이다" ;;
            *) reason="관찰에 실패했다(종료 코드 $rc)" ;;
        esac
    fi
    echo "Error: eth0 에서 유선 장치 MAC 을 하나로 정하지 못해 $iface 설정을 바꾸지 않았다 — $reason" >&2
    if [ -n "$boot" ]; then
        echo "Note: 부팅 때 찾은 유선 장치 MAC 은 $boot 이다(지금 연결된 장치인지는 확인하지 않았다)" >&2
    fi
    # 브리지 iface 가 아니면 target 이 부팅 때 쓰이지 않으므로 고정 방법 대신 그 사실만 알린다. mac_mode 를
    # 바꾸라고 하면 이 iface 는 고정되지 않고 브리지 iface 의 부팅 MAC 만 바뀐다(Tribunal A-R1-001).
    # 이미 static 인 브리지 iface 는 target 만 바꾸면 부팅 때 쓰인다. 아니면 mac_mode 도 함께 바꿔야 한다.
    bridge=$(wifi_mac_bridge_iface 2>/dev/null) || bridge=""
    if [ -n "$bridge" ] && [ "$bridge" != "$iface" ]; then
        wifi_mac_target_notice "$iface" "$bridge" ""
    elif [ "$bridge" = "$iface" ] && [ "$(wifi_mac_mode 2>/dev/null)" = "static" ]; then
        echo "Note: 특정 MAC 으로 고정하려면 'wifi $iface mac target <MAC>' 을 실행한다(지금 wbridge.mac_mode=static 이라 target 이 부팅 때 쓰인다)" >&2
    else
        echo "Note: 특정 MAC 으로 고정하려면 Web UI 또는 설정 파일에서 mac.$iface.target 과 wbridge.mac_mode=static 을 함께 저장한다. 'wifi $iface mac target <MAC>' 은 mac_mode 를 바꾸지 않아 그것만으로는 고정되지 않는다" >&2
    fi
    return 1
}

# JSON global 설정 수정 함수 — update_json_global <key> <value> [<key> <value> ...]
# 쌍을 여럿 주면 jq 한 번으로 함께 쓴다: 모두 바뀌거나 하나도 바뀌지 않는다(#540).
update_json_global() {
    local key="" filter="." n=0
    local -a jq_args=()

    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found"
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed"
        return 1
    fi

    while [ "$#" -ge 2 ]; do
        key="${key:+$key,}$1"
        jq_args+=(--arg "k$n" "$1" --arg "v$n" "$2")
        filter="$filter | .global[\$k$n] = \$v$n"
        n=$((n + 1))
        shift 2
    done

    local rc
    wifi_conf_json_lock "global.${key}" || return 1
    if jq "${jq_args[@]}" "$filter" "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
        if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: global.${key} not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
        rc=$?
        wifi_conf_json_unlock
        return "$rc"
    else
        rm -f "${WIFI_INIT_CONF_JSON}.tmp"
        echo "Error: JSON global update failed for ${key}" >&2
        return 1
    fi
}

update_json_iface() {
    local iface="$1"
    local key="$2"
    local value="$3"

    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found"
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed"
        return 1
    fi

    local rc
    wifi_conf_json_lock "${iface}.${key}" || return 1
    if jq --arg i "$iface" --arg k "$key" --arg v "$value" '.[$i][$k] = $v' "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
        if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: ${iface}.${key} not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
        rc=$?
        wifi_conf_json_unlock
        return "$rc"
    else
        rm -f "${WIFI_INIT_CONF_JSON}.tmp"
        echo "Error: JSON iface update failed for ${iface}.${key}" >&2
        return 1
    fi
}

# JSON roaming.* 정수 설정 수정 (중첩 키 + --argjson 숫자 타입 — schema integer 유지)
update_json_roaming_int() {
    local iface="$1"
    local key="$2"
    local value="$3"

    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found"
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed"
        return 1
    fi

    local rc
    wifi_conf_json_lock "${iface}.roaming.${key}" || return 1
    if jq --arg i "$iface" --arg k "$key" --argjson v "$value" '.[$i].roaming[$k] = $v' "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
        if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: ${iface}.roaming.${key} not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
        rc=$?
        wifi_conf_json_unlock
        return "$rc"
    else
        rm -f "${WIFI_INIT_CONF_JSON}.tmp"
        echo "Error: JSON roaming update failed for ${iface}.roaming.${key}" >&2
        return 1
    fi
}

# JSON wbridge.optimize.wlan_txqueuelen 정수 설정 수정 (--argjson 숫자 타입 — schema integer 유지)
update_json_wbridge_txq() {
    local value="$1"

    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed" >&2
        return 1
    fi

    local rc
    wifi_conf_json_lock "wbridge.optimize.wlan_txqueuelen" || return 1
    if jq --argjson v "$value" '.wbridge.optimize.wlan_txqueuelen = $v' "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
        if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: wbridge.optimize.wlan_txqueuelen not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
        rc=$?
        wifi_conf_json_unlock
        return "$rc"
    else
        rm -f "${WIFI_INIT_CONF_JSON}.tmp"
        echo "Error: JSON wbridge update failed for wbridge.optimize.wlan_txqueuelen" >&2
        return 1
    fi
}

# GOOD_SIGNAL_RESET_GATE 의 코드 정책 사본. enable만 JSON 설정이고 delta/grace는 고정값이다.
# tests/test_roam_goodsignal_gate.py가 Python 상수와의 drift를 차단한다.
GATE_DEF_ENABLE=true
GATE_FIXED_DELTA_DB=2
GATE_FIXED_GRACE_SEC=40

# GOOD_SIGNAL_RESET_GATE 키의 **적용 중인 값**을 출처와 함께 출력.
# JSON 에 있으면 그 값(false 포함), 없으면 `<기본값>(default)`. jq 실패는 비0 으로 전파해 호출부가
# "읽기 실패"와 "키 없음"을 구분할 수 있게 한다.
gate_effective() {
    local iface="$1"
    local key="$2"
    local fallback="$3"
    local v

    # iface/key 를 필터 문자열에 보간하지 않고 --arg 로 넘긴다 —
    # update_json_roaming_section 과 같은 방식(같은 파일 안에서 패턴이 갈리면 복사·재사용 시
    # 취약해진다). 현재 IFACE 는 mlan0/mlan1 로 제한돼 실제 인젝션 위험은 없다.
    # jq의 `a // b`는 null뿐 아니라 false도 b로 대체한다. enable=false를 "키 없음"으로
    # 오인하지 않도록 has()로 존재 여부를 먼저 판정한다.
    v=$(jq -r --arg i "$iface" --arg k "$key" \
          '(.[$i].roaming.GOOD_SIGNAL_RESET_GATE // {}) as $g |
           if ($g | has($k)) then ($g[$k] | tostring) else empty end' \
          "$WIFI_INIT_CONF_JSON") || return 1
    if [ -z "$v" ]; then
        echo "${fallback}(default)"
    else
        echo "$v"
    fi
}

# roaming 하위 **섹션 블록**의 키를 갱신(예: GOOD_SIGNAL_RESET_GATE.enable).
# update_json_roaming_int 는 `.roaming[key]` 1단계만 다루므로 중첩 블록용으로 분리했다.
# value 는 --argjson 이라 bool(true/false)·정수 모두 그대로 넣을 수 있다.
update_json_roaming_section() {
    local iface="$1"
    local section="$2"
    local key="$3"
    local value="$4"

    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed" >&2
        return 1
    fi
    # 섹션이 없을 수도 있다(구버전 config) → `// {}` 로 만들어 넣는다.
    local rc
    wifi_conf_json_lock "${iface}.roaming.${section}.${key}" || return 1
    if jq --arg i "$iface" --arg s "$section" --arg k "$key" --argjson v "$value" \
         '.[$i].roaming[$s] = ((.[$i].roaming[$s] // {}) | .[$k] = $v)' \
         "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
        if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: ${iface}.roaming.${section}.${key} not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
        rc=$?
        wifi_conf_json_unlock
        return "$rc"
    else
        rm -f "${WIFI_INIT_CONF_JSON}.tmp"
        echo "Error: JSON roaming update failed for ${iface}.roaming.${section}.${key}" >&2
        return 1
    fi
}

# roaming.* JSON 변경을 wifi_roam 데몬에 무재시작 반영.
# SIGHUP으로 데몬이 즉시 재읽어 반영 — 재시작 없이 데몬 상태(핑퐁 이력·backoff·cooldown)
# 보존. 폴링이 아니라 신호 트리거라 평시 비용 0. roam th / roam diff 가 공유한다.
reload_roam_daemon() {
    local iface="$1"

    if systemctl is-active --quiet "wifi_roam@${iface}" 2>/dev/null; then
        if systemctl kill --kill-who=main -s SIGHUP "wifi_roam@${iface}"; then
            echo "wifi_roam@${iface} reloaded via SIGHUP (applied, no restart)"
        else
            # SIGHUP 전달 실패(권한/구버전 systemd 등, 에러는 위에 노출) → restart 폴백으로
            # 반드시 반영(무음 미적용 방지). 재시작은 연결 무영향.
            echo "Warning: SIGHUP failed; falling back to restart" >&2
            if systemctl restart "wifi_roam@${iface}"; then
                echo "wifi_roam@${iface} restarted (applied)"
            else
                # 여기까지 오면 JSON 은 persist 됐지만 데몬은 옛 값을 계속 쓴다.
                # 조용히 성공(exit 0)으로 보고하면 자동화가 부분 적용을 감지하지 못한다.
                echo "Error: wifi_roam@${iface} restart failed — JSON persisted but the running daemon still uses the old value" >&2
                return 1
            fi
        fi
    else
        echo "wifi_roam@${iface} inactive (applies on next start)"
    fi
}

ensure_wifi_init_conf() {
    # JSON config is managed by postinst, no action needed here
    :
}

# ----- radio mode/bw helpers -----
# bandcfg 마스크 테이블은 wifi_init.sh와 공용 —
# wifi_init_config_lib.sh:wifi_init_mode_to_bandcfg_mask() 사용 (단일 정의).

# 모드 세대 비교용 랭크 (STANDARD n/ac/ax와 radio.mode 모순 감지)
mode_rank() {
    case "$1" in
        b) echo 1 ;; g) echo 2 ;; a) echo 3 ;; n) echo 4 ;; ac) echo 5 ;; ax) echo 6 ;;
        *) echo 0 ;;
    esac
}

# 5G association용 VHT cap GET ("0x........" 또는 빈 문자열)
get_vht_assoc_cap() {
    mlanutl "$1" vhtcfg 2 2 2>/dev/null | awk '/VHT Capabilities Info/ {print $NF; exit}'
}

# bw에 맞춰 htcapinfo(HT40 enable 비트) + vhtcfg(bwcfg)를 적용하고, mlan0 ax 면
# 11axcfg HE 5 GHz 40/80 비트(PHY byte0 B2)도 맞춘다(#510).
# 실기 검증(2026-06-15, 9098): 20=0x05c00000/bwcfg0, 40=0x05c20000/bwcfg0,
# 80=0x05c20000/bwcfg1 조합이 HE 링크에서 reassociate로 양방향 전환됨.
# stdout=결과 메시지, return: 0 ok / 2 invalid bw / 5 htcapinfo / 6 vhtcfg / 12 11axcfg
# (6은 VHT cap GET 실패와 vhtcfg SET 실패 둘 다 포함 — 호출자 로그로 구분)
apply_bw_caps() { # $1 iface, $2 bw
    local iface="$1" bw="$2" htcap vhtbw vhtcap msg he_rc httx_rc
    htcap=$(wifi_init_bw_to_htcap "$bw")
    vhtbw=$(wifi_init_bw_to_vhtbw "$bw")
    { [ -z "$htcap" ] || [ -z "$vhtbw" ]; } && return 2
    mlanutl "$iface" htcapinfo "$htcap" >/dev/null 2>&1 || return 5
    vhtcap=$(get_vht_assoc_cap "$iface")
    if [ -z "$vhtcap" ]; then
        # bwcfg=1(80/auto/default)은 VHT cap이 필수인데 GET 실패 — 원인 명시
        if [ "$vhtbw" != "0" ]; then
            echo "vhtcfg skipped: VHT cap GET failed (bw=$bw needs bwcfg=1)"
            return 6
        fi
        # VHT cap GET 불가 + 20/40(bwcfg=0)이면 11N htcapinfo만으로 충분
        msg="htcapinfo $htcap applied (bw=$bw; VHT cap unavailable, vhtcfg skipped)"
    else
        mlanutl "$iface" vhtcfg 2 2 "$vhtbw" "$vhtcap" >/dev/null 2>&1 || return 6
        msg="htcapinfo $htcap / vhtcfg bwcfg=$vhtbw applied (bw=$bw)"
    fi
    # HE 능력 폭(11axcfg 5 GHz PHY byte0 B2)도 맞춘다 — 20 이면 AP→보드 폭을 결합 요청의
    # 운영 모드 통지뿐 아니라 능력 수준에서도 묶는다. 해당 없음(3)은 건너뛰고, 적용 대상인데 HE
    # 레코드를 못 읽으면(4) HT·VHT 제한은 그대로 두고 메시지·경고만 남긴다 — 실패(12)로 치면
    # 되던 bw 변경까지 롤백된다(#510).
    he_rc=0
    wifi_init_apply_he_bw "$iface" "$bw" || he_rc=$?
    case "$he_rc" in
        0) msg="$msg / HE 5G 40/80 bit=$(wifi_init_bw_to_he_b2 "$bw")" ;;
        3) ;;
        4) msg="$msg / HE 5G 40/80 bit unchanged (11axcfg unreadable)"
           logger -p local0.warning "[$tag:$LINENO] [$iface] 11axcfg HE capability unreadable - HE 5G 40/80 bit not changed (bw=$bw)" ;;
        *) echo "$msg"; echo "11axcfg: HE capability width not applied (bw=$bw)"; return 12 ;;
    esac
    # 보드 송신 폭(httxcfg Bit 1, #510) — 위 능력 값만으로는 HE 연결의 보드 송신이 40 MHz 로 남는다.
    # 해당 없음(3)은 건너뛰고, 실패해도 bw 변경은 롤백하지 않고 메시지·경고만 남긴다(AP→보드 폭은
    # 위 능력 값으로 이미 묶였다).
    httx_rc=0
    wifi_init_apply_httx_bw "$iface" "$bw" || httx_rc=$?
    case "$httx_rc" in
        0) msg="$msg / httxcfg $(wifi_init_httx_target "$iface" "$bw")" ;;
        3) ;;
        *) msg="$msg / httxcfg unchanged (TX 20/40 setting not applied)"
           logger -p local0.warning "[$tag:$LINENO] [$iface] httxcfg TX 20/40 setting not applied (bw=$bw)" ;;
    esac
    echo "$msg"
    return 0
}

# apply_bw_caps 호출 + 결과 메시지 + 실패 시 rollback/exit를 일원화.
# mode 경로와 bw-only 경로의 중복 case 블록을 단일 정의로 통합한다.
# 성공 시 반환, 실패 시 적절한 exit 코드로 스크립트 종료(같은 셸, subshell 아님).
apply_bw_or_exit() { # $1 iface, $2 bw_cap
    local iface="$1" bw_cap="$2" msg rc
    msg=$(wifi_wpa_child_call apply_bw_caps "$iface" "$bw_cap"); rc=$?
    [ -n "$msg" ] && echo "$msg"
    case "$rc" in
        0) return 0 ;;
        2) echo "Error: invalid radio.bw '$R_BW'" >&2; rollback_radio_live "$iface"; exit 2 ;;
        5) echo "Error: htcapinfo failed for $iface" >&2; wifi_wpa_run_child logger -p local0.err "[$tag:$LINENO] [$iface] htcapinfo failed"; rollback_radio_live "$iface"; exit 5 ;;
        6) echo "Error: vhtcfg failed for $iface" >&2; wifi_wpa_run_child logger -p local0.err "[$tag:$LINENO] [$iface] vhtcfg failed"; rollback_radio_live "$iface"; exit 6 ;;
        12) echo "Error: 11axcfg (HE capability width) failed for $iface" >&2; wifi_wpa_run_child logger -p local0.err "[$tag:$LINENO] [$iface] 11axcfg HE width failed"; rollback_radio_live "$iface"; exit 12 ;;
        *) echo "Error: apply_bw_caps unexpected rc=$rc for $iface" >&2; rollback_radio_live "$iface"; exit 6 ;;
    esac
}

# wpa_cli는 데몬 응답이 FAIL이어도 exit 0일 수 있다. 반대로 transport/wrapper가
# stdout에 OK를 남기고 nonzero로 끝나는 경우도 실패이므로 rc와 reply를 모두 확인한다.
wpa_cli_ok() {
    local iface="$1" reply
    shift
    if ! reply=$(wifi_wpa_child_exec wpa_cli -i "$iface" "$@" 2>/dev/null); then
        return 1
    fi
    [ "$reply" = "OK" ]
}

# service start/restart 뒤 process active만으로 association 완료를 주장하지 않는다.
# 새 supplicant 인스턴스의 COMPLETED를 bounded polling하고 그동안 parent가 FD7을 유지한다.
wifi_wpa_wait_completed_under_transition() {
    local iface="$1" polls reply line state="" i
    polls=$((ASSOC_TIMEOUT_DEFAULT * 10))
    for ((i = 1; i <= polls; i++)); do
        reply=$(wifi_wpa_child_exec wpa_cli -i "$iface" status 2>/dev/null) || reply=""
        state=""
        while IFS= read -r line; do
            case "$line" in wpa_state=*) state=${line#wpa_state=} ;; esac
        done <<< "$reply"
        [ "$state" = COMPLETED ] && return 0
        [ "$i" -lt "$polls" ] && wifi_wpa_run_child sleep 0.1
    done
    return 1
}

# Store a live process's /proc start-time token in the named caller variable.
# This liveness path is shell-builtin only: the SIGKILL watchdog must never
# wait behind a schedulable `cat`/`tr` child before it can enforce its cleanup
# bound.  Field parsing starts after the final ") " to tolerate spaces in the
# kernel comm field.
connect_monitor_proc_start_into() {
    local output_name="$1" pid="$2" stat rest
    printf -v "$output_name" '%s' ""
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$pid" -gt 1 ] || return 1
    if [ "${CONNECT_MONITOR_PROC_LOCAL:-1}" != "1" ]; then
        # Foreign /proc (see connect_monitor_proc_is_local): a start token read
        # here would describe an unrelated host process, so the reuse guard it
        # normally provides is unobtainable and must not be faked.  Fall back to
        # liveness.  `kill` resolves in this namespace, so both the probe and any
        # later signal stay confined to processes this namespace owns.
        kill -0 "$pid" 2>/dev/null || return 1
        printf -v "$output_name" '%s' "ns"
        return 0
    fi
    [ -r "/proc/$pid/stat" ] || return 1
    IFS= read -r stat < "/proc/$pid/stat" 2>/dev/null || return 1
    rest=${stat##*) }
    set -- $rest
    [ $# -ge 20 ] && [ "${1:-}" != "Z" ] || return 1
    printf -v "$output_name" '%s' "${20}"
}

# vsftpd runs ftpcmd handlers inside a private PID namespace while /proc stays
# the host's, so `$$` and the PID /proc reports for this very shell disagree.
# Read it with a redirection on a builtin: a command substitution would report
# its own child and make every run look foreign.
connect_monitor_proc_is_local() {
    local stat
    [ -r /proc/self/stat ] || return 1
    IFS= read -r stat < /proc/self/stat 2>/dev/null || return 1
    [ "${stat%% *}" = "$$" ]
}

connect_monitor_pid_matches() {
    local pid="$1" expected="$2" current
    [ -n "$expected" ] || return 1
    connect_monitor_proc_start_into current "$pid" || return 1
    [ "$current" = "$expected" ]
}

connect_monitor_pid_is_wpa_cli() {
    local pid="$1" arg
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$pid" -gt 1 ] || return 1
    if [ "${CONNECT_MONITOR_PROC_LOCAL:-1}" != "1" ]; then
        # Foreign /proc: cmdline would belong to a host process.  Recovering the
        # PID from our own mode-0700 directory plus liveness is all that remains.
        kill -0 "$pid" 2>/dev/null
        return
    fi
    [ -r "/proc/$pid/cmdline" ] || return 1
    while IFS= read -r -d '' arg; do
        case "$arg" in wpa_cli|*/wpa_cli) return 0 ;; esac
    done < "/proc/$pid/cmdline" 2>/dev/null
    return 1
}

connect_event_monitor_cleanup() {
    local pid start pinned watchdog_pid watchdog_start _i
    watchdog_pid="${CONNECT_MONITOR_WATCHDOG_PID:-}"
    watchdog_start="${CONNECT_MONITOR_WATCHDOG_START:-}"
    pid="${CONNECT_MONITOR_PID:-}"
    start="${CONNECT_MONITOR_START:-}"
    pinned="$start"
    # A signal can arrive after wpa_cli writes its private pidfile but before
    # start() records the identity.  Recover only a live wpa_cli identity from
    # our mode-0700 directory; arbitrary/stale numeric PIDs remain unsignalled.
    if [ -z "$start" ] && [ -n "${CONNECT_MONITOR_DIR:-}" ]; then
        pid=""
        if [ -r "$CONNECT_MONITOR_DIR/wpa_cli.pid" ]; then
            IFS= read -r pid < "$CONNECT_MONITOR_DIR/wpa_cli.pid" || pid=""
        fi
        if connect_monitor_pid_is_wpa_cli "$pid"; then
            connect_monitor_proc_start_into start "$pid" 2>/dev/null || start=""
        fi
    fi
    if [ -z "$pinned" ] && [ -n "${CONNECT_MONITOR_ATTACHED:-}" ] \
       && ! connect_monitor_pid_matches "$pid" "$start" \
       && connect_monitor_pid_matches "$watchdog_pid" "$watchdog_start"; then
        # A daemon attached but never became identifiable -- its pidfile has not
        # landed yet.  The watchdog polls that pidfile for 10 x 0.1s where we
        # read it once, so hand the reap over.  Clearing CONNECT_MONITOR_DIR
        # skips the removal in the shared tail below, deliberately: the
        # directory's existence is the watchdog's ownership signal, so removing
        # it would tell the watchdog a monitor nobody reaped was already handled.
        # Do not wait() either -- that costs the caller the whole watchdog budget
        # (measured 35.7s at ASSOC_TIMEOUT_DEFAULT=30).  The trade is that a
        # watchdog dying before its reap phase leaks this directory in tmpfs
        # instead of leaking a wpa_cli daemon holding a ctrl socket.
        CONNECT_MONITOR_DIR=""
    else
        # Every other path reaps here, so retire the watchdog before waiting on
        # it: it waits for exactly this shell to exit, so waiting on a live one
        # blocks until its own tick budget expires.
        if connect_monitor_pid_matches "$watchdog_pid" "$watchdog_start"; then
            kill -TERM "$watchdog_pid" 2>/dev/null || true
        fi
        [ -z "$watchdog_pid" ] || wait "$watchdog_pid" 2>/dev/null || true
        if connect_monitor_pid_matches "$pid" "$start"; then
            kill -TERM "$pid" 2>/dev/null || true
            if [ "${CONNECT_MONITOR_PROC_LOCAL:-1}" = "1" ]; then
                # wpa_cli leaves within a few ms of TERM (under 8 ms on the lab
                # board), so check every 10 ms; about 1 s in all before KILL.
                for ((_i = 0; _i < 60; _i++)); do
                    connect_monitor_pid_matches "$pid" "$start" || break
                    wifi_wpa_run_child sleep 0.01
                done
            else
                # In the vsftpd PID namespace /proc belongs to the host, so we
                # cannot distinguish a live daemon from an unreaped namespace
                # zombie: kill -0 remains true for both and the old ten-probe
                # loop added a fixed ~1s to every FTP reply.  The PID is already
                # pinned from our private mode-0700 pidfile and kill is namespace
                # confined.  wpa_cli leaves within a few ms of TERM (under 8 ms
                # on the lab board), so give it 20 ms, then force cleanup.
                wifi_wpa_run_child sleep 0.02
            fi
            if connect_monitor_pid_matches "$pid" "$start"; then
                kill -KILL "$pid" 2>/dev/null || true
            fi
        fi
    fi
    [ -z "${CONNECT_MONITOR_DIR:-}" ] \
        || wifi_wpa_run_child rm -rf -- "$CONNECT_MONITOR_DIR"
    CONNECT_MONITOR_DIR=""
    CONNECT_MONITOR_PID=""
    CONNECT_MONITOR_START=""
    CONNECT_MONITOR_ATTACHED=""
    CONNECT_MONITOR_WATCHDOG_PID=""
    CONNECT_MONITOR_WATCHDOG_START=""
}

connect_event_monitor_start() { # $1 iface, $2 association timeout seconds
    local iface="$1" timeout="$2" action pidfile pid start parent_pid parent_start
    local watchdog_ticks watchdog_pid watchdog_start _i

    # Decide once, before any identity is pinned, whether /proc describes this
    # process tree.  The watchdog subshell inherits the answer.
    if connect_monitor_proc_is_local; then
        CONNECT_MONITOR_PROC_LOCAL=1
    else
        CONNECT_MONITOR_PROC_LOCAL=0
    fi
    [ -d "$WIFI_RUN_DIR" ] || wifi_wpa_run_child mkdir -p "$WIFI_RUN_DIR" 2>/dev/null || return 1
    # mktemp -d creates the directory 0700 (mkdtemp), so no chmod is needed.
    CONNECT_MONITOR_DIR=$(wifi_wpa_child_exec mktemp -d "$WIFI_RUN_DIR/${iface}.connect-monitor.XXXXXX") \
        || return 1
    action="$CONNECT_MONITOR_DIR/action.sh"
    pidfile="$CONNECT_MONITOR_DIR/wpa_cli.pid"
    # Nothing writes to this FIFO; connect_wait_poll_slot times out on it.
    wifi_wpa_run_child mkfifo -m 600 "$CONNECT_MONITOR_DIR/tick" 2>/dev/null || true
    wifi_wpa_run_child cat > "$action" <<'EOF'
#!/bin/sh
exec 6>&- 7>&- 8>&- 9>&-
monitor_dir=${0%/*}
[ -f "$monitor_dir/armed" ] || exit 0

ftpcmd_trace_event() {
    _phase=$1
    _iface=${2:-unknown}
    case "${FTPCMD_TRACE_START_MS:-}" in ''|*[!0-9]*) return 0 ;; esac
    case "${FTPCMD_TRACE_ID:-}" in ''|*[!A-Za-z0-9._-]*) return 0 ;; esac
    IFS=' .' read -r _sec _centi _rest < /proc/uptime || return 0
    case "$_sec:$_centi" in *[!0-9:]*|:*) return 0 ;; esac
    _centi=${_centi#0}
    [ -n "$_centi" ] || _centi=0
    _now_ms=$((_sec * 1000 + _centi * 10))
    _elapsed_ms=$((_now_ms - FTPCMD_TRACE_START_MS))
    [ "$_elapsed_ms" -ge 0 ] || _elapsed_ms=0
    logger -p local0.info \
        "[${0##*/}:$LINENO] ftpcmd_timing trace=$FTPCMD_TRACE_ID phase=$_phase elapsed_ms=$_elapsed_ms iface=$_iface" \
        >/dev/null 2>&1 || true
}

case "${2:-}" in
    DISCONNECTED)
        ftpcmd_trace_event disconnected_event "$1"
        exit 0
        ;;
    CONNECTED)
        ;;
    *)
        exit 0
        ;;
esac
case "${WPA_ID:-}" in ''|*[!0-9]*) exit 0 ;; esac
# Record the event before logging it: the connect waits on this file.
tmp="$monitor_dir/connected-id.tmp.$$"
(umask 077; printf '%s\n' "$WPA_ID" > "$tmp") || exit 1
mv -f "$tmp" "$monitor_dir/connected-id"
ftpcmd_trace_event connected_event "$1"
EOF
    wifi_wpa_run_child chmod 0700 "$action" 2>/dev/null || {
        connect_event_monitor_cleanup
        return 1
    }

    # EXIT/signal traps cannot run after SIGKILL.  Start the watchdog before
    # daemon attachment so even the small pidfile/setup window is covered.
    # It recovers only a live wpa_cli from our private directory, then pins its
    # /proc start token before sending any signal.
    parent_pid=$$
    connect_monitor_proc_start_into parent_start "$parent_pid" || {
        connect_event_monitor_cleanup
        return 1
    }
    watchdog_ticks=$((timeout * 10 + 50))
    (
        exec 6>&- 7>&- 8>&- 9>&-
        # Survive shell/job-control hangup propagation if the owning command
        # is killed before its EXIT trap can stop this watchdog.
        trap '' HUP
        for ((_i = 1; _i <= watchdog_ticks; _i++)); do
            [ -d "$CONNECT_MONITOR_DIR" ] || exit 0
            connect_monitor_pid_matches "$parent_pid" "$parent_start" || break
            wifi_wpa_run_child sleep 0.1
        done
        [ -d "$CONNECT_MONITOR_DIR" ] || exit 0
        pid=""; start=""
        for _i in 1 2 3 4 5 6 7 8 9 10; do
            pid=""
            if [ -r "$pidfile" ]; then
                IFS= read -r pid < "$pidfile" || pid=""
            fi
            if connect_monitor_pid_is_wpa_cli "$pid"; then
                connect_monitor_proc_start_into start "$pid" 2>/dev/null || start=""
                [ -n "$start" ] && break
            fi
            wifi_wpa_run_child sleep 0.1
        done
        if connect_monitor_pid_matches "$pid" "$start"; then
            kill -TERM "$pid" 2>/dev/null || true
            # The parent is already gone (normally SIGKILL), so there is no
            # caller left to benefit from a long graceful-daemon wait.  Bound
            # orphan cleanup tightly, then force release of private resources.
            for _i in 1 2 3; do
                connect_monitor_pid_matches "$pid" "$start" || break
                wifi_wpa_run_child sleep 0.1
            done
            if connect_monitor_pid_matches "$pid" "$start"; then
                kill -KILL "$pid" 2>/dev/null || true
            fi
        fi
        wifi_wpa_run_child rm -rf -- "$CONNECT_MONITOR_DIR"
    ) >/dev/null 2>&1 &
    watchdog_pid=$!
    # Publish the PID only together with its start token.  A PID visible without
    # one is unsignallable by connect_monitor_pid_matches yet still wait()-able,
    # so cleanup would block on a watchdog it never retired.
    connect_monitor_proc_start_into watchdog_start "$watchdog_pid" || {
        kill -TERM "$watchdog_pid" 2>/dev/null || true
        wait "$watchdog_pid" 2>/dev/null || true
        connect_event_monitor_cleanup
        return 1
    }
    # Token first: a trap can run between two simple commands, and the residue of
    # this order -- token without PID -- is one cleanup ignores.
    CONNECT_MONITOR_WATCHDOG_START="$watchdog_start"
    CONNECT_MONITOR_WATCHDOG_PID="$watchdog_pid"

    # Daemon mode's stdout is not part of the request/reply protocol; its rc
    # plus a live private pidfile prove successful attachment.
    # A daemon exists from the moment wpa_cli forks, i.e. during this call, not
    # after it returns: bash defers a pending trap until the foreground child
    # completes and runs it before the next assignment, so a flag set afterwards
    # would be invisible to a cleanup reached from that trap.  Set it first and
    # clear it again when the attach itself failed, so paths with nothing to
    # hand off still tear down synchronously.
    CONNECT_MONITOR_ATTACHED=1
    if ! wifi_wpa_run_child wpa_cli -i "$iface" -a "$action" -B -P "$pidfile" \
        >/dev/null 2>&1; then
        CONNECT_MONITOR_ATTACHED=""
        connect_event_monitor_cleanup
        return 1
    fi
    pid=""
    for _i in 1 2 3 4 5 6 7 8 9 10; do
        pid=""
        if [ -r "$pidfile" ]; then
            IFS= read -r pid < "$pidfile" || pid=""
        fi
        # cleanup later kill -TERM/-KILL's whatever this pins, so apply the
        # identity gate both recovery paths already apply: without it a PID is
        # signalled on the strength of the pidfile's contents alone.
        if connect_monitor_pid_is_wpa_cli "$pid"; then
            connect_monitor_proc_start_into start "$pid" 2>/dev/null || start=""
            [ -n "$start" ] && break
        fi
        wifi_wpa_run_child sleep 0.1
    done
    if [ -z "${start:-}" ]; then
        connect_event_monitor_cleanup
        return 1
    fi
    CONNECT_MONITOR_PID="$pid"
    CONNECT_MONITOR_START="$start"
    return 0
}

connect_event_monitor_arm() {
    [ -n "${CONNECT_MONITOR_DIR:-}" ] || return 1
    wifi_wpa_run_child rm -f "$CONNECT_MONITOR_DIR/connected-id" \
        "$CONNECT_MONITOR_DIR"/connected-id.tmp.*
    : > "$CONNECT_MONITOR_DIR/armed"
}

# Read fresh event evidence before status so an accepted COMPLETED snapshot is
# necessarily subsequent to the CONNECTED epoch.  The connect command sets the
# target globals before invoking this helper.
connect_association_poll_matches() {
    FRESH_EVENT_ID=""
    { IFS= read -r FRESH_EVENT_ID || :; } 2>/dev/null < "$CONNECT_MONITOR_DIR/connected-id" || :
    WPA_STATUS=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" status 2>/dev/null) || WPA_STATUS=""
    WPA_STATE=""; CUR_SSID=""; CUR_FREQ=""; CUR_ID=""; ASSOC_MATCH=0
    while IFS='=' read -r _key _value; do
        case "$_key" in
            wpa_state) WPA_STATE="$_value" ;;
            ssid)      CUR_SSID="$_value" ;;
            freq)      CUR_FREQ="$_value" ;;
            id)        CUR_ID="$_value" ;;
        esac
    done <<< "$WPA_STATUS"

    if [ "$WPA_STATE" = "COMPLETED" ]; then
        if [ "$HAS_TARGET_ID" = "1" ]; then
            [ "$FRESH_EVENT_ID" = "$TARGET_ID" ] \
                && [ "$CUR_ID" = "$TARGET_ID" ] && ASSOC_MATCH=1
        elif [ "$HAS_TARGET" = "0" ]; then
            [[ "$FRESH_EVENT_ID" =~ ^[0-9]+$ ]] \
                && [ "$CUR_ID" = "$FRESH_EVENT_ID" ] && ASSOC_MATCH=1
        elif [ "$CUR_SSID" = "$TARGET_SSID_WPA_TEXT" ]; then
            if [[ "$FRESH_EVENT_ID" =~ ^[0-9]+$ ]] \
               && [ "$FRESH_EVENT_ID" = "$CUR_ID" ]; then
                if [ "$SET_FREQ" = "0" ]; then
                    ASSOC_MATCH=1
                else
                    case " $FREQ_STR " in
                        *" $CUR_FREQ "*) ASSOC_MATCH=1 ;;
                    esac
                fi
            fi
        fi
    fi
    [ "$ASSOC_MATCH" = "1" ]
}

# Wait one 0.1 s association poll slot. The monitor writes connected-id a few
# tens of ms after CONNECTED, often just after a poll that already saw
# COMPLETED, and that poll used to cost a whole slot. Wake early only when the
# file holds an id the last poll did not see, so a record left from an earlier
# event cannot shorten the wait, and end the slot by the clock so poll counts
# keep their time budget. The 20 ms ticks block in read -t on the monitor's
# FIFO instead of forking sleep.
#
# connect's HUP/INT/TERM traps exit through connect_signal_exit. A trap that
# exits while read -t is waiting skips bash's timeout cleanup, and the EXIT trap
# that follows can then crash with SIGSEGV halfway through the fallback
# restore. During the read the trap only records the status; the slot exits
# with it once read has returned. A signal landing as the timeout fires can
# also cost read its timeout, leaving it blocked on the FIFO, so the trap
# writes a newline there for read to return on. The runtime-only and staged-PSK
# paths install their own rollback handlers; they defer the same way and name
# themselves in CONNECT_SLOT_SIGNAL_EXIT, so the slot hands the status to that
# handler instead of exiting (#437). $1 of the slot is the id the last poll saw.
connect_slot_defer_signal() {
    [ "${CONNECT_SLOT_READING:-0}" = 1 ] || return 1
    CONNECT_SLOT_EXIT_STATUS="$1"
    { printf '\n' 1<> "$CONNECT_MONITOR_DIR/tick"; } 2>/dev/null || :
}

connect_signal_exit() {
    connect_slot_defer_signal "$1" && return 0
    exit "$1"
}

connect_wait_poll_slot() {
    local tick="${CONNECT_MONITOR_DIR:-}/tick" id sec centi rest start now junk status
    local last_seen="${1-${FRESH_EVENT_ID:-}}"
    if [ -z "${CONNECT_MONITOR_DIR:-}" ] || [ ! -p "$tick" ] \
       || ! IFS=' .' read -r sec centi rest < /proc/uptime; then
        wifi_wpa_run_child sleep 0.1
        return 0
    fi
    start=$((sec * 100 + 10#$centi))
    while :; do
        id=""
        { IFS= read -r id || :; } 2>/dev/null < "$CONNECT_MONITOR_DIR/connected-id" || :
        [ -n "$id" ] && [ "$id" != "$last_seen" ] && return 0
        IFS=' .' read -r sec centi rest < /proc/uptime || return 0
        now=$((sec * 100 + 10#$centi))
        [ $((now - start)) -lt 10 ] || return 0
        CONNECT_SLOT_READING=1
        { IFS= read -r -t 0.02 junk || :; } 2>/dev/null <> "$tick" || :
        CONNECT_SLOT_READING=0
        if [ -n "${CONNECT_SLOT_EXIT_STATUS:-}" ]; then
            # Clear it first: the fallback restore in the EXIT trap waits here too.
            status="$CONNECT_SLOT_EXIT_STATUS"
            CONNECT_SLOT_EXIT_STATUS=""
            "${CONNECT_SLOT_SIGNAL_EXIT:-exit}" "$status"
        fi
    done
}

# An FTP SSID switch may be applied in supplicant memory only while the running
# profile equals the stored one: the same SSID and global/network frequency
# lists live and on disk (a staged wssid/wfreq edit fails this), and the newly
# rendered file differs from the stored one only in its ssid line. Staged
# credentials are covered by the credential-pending marker. $1 stored, $2 rendered.
connect_cache_profile_matches() {
    local stored_ssid
    # One awk: fail unless both files agree outside ssid lines, then print the
    # stored first-block ssid value.
    stored_ssid=$(wifi_wpa_run_child awk '
        FNR == 1 { file++ }
        !/^[[:space:]]*ssid[[:space:]]*=/ { rest[file] = rest[file] $0 "\n" }
        file == 1 && !done && /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { in_net = 1 }
        file == 1 && in_net && /^[[:space:]]*\}/ { in_net = 0; done = 1 }
        file == 1 && in_net && !done && /^[[:space:]]*ssid[[:space:]]*=/ {
            value = $0
            sub(/^[[:space:]]*ssid[[:space:]]*=[[:space:]]*/, "", value)
            sub(/[[:space:]]+$/, "", value)
            done = 1
        }
        END {
            if (file != 2 || rest[1] != rest[2]) exit 1
            print value
        }
    ' "$1" "$2" 2>/dev/null) || return 1
    # The live values stay in CACHE_LIVE_* so the cache switch can restore
    # them without reading the profile again (#435).
    CACHE_LIVE_SSID=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" ssid 2>/dev/null) || return 1
    [ -n "$stored_ssid" ] && [ "$stored_ssid" = "$CACHE_LIVE_SSID" ] || return 1
    CACHE_LIVE_GLOBAL_FREQ=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" get freq_list 2>/dev/null) \
        || return 1
    CACHE_LIVE_NETWORK_FREQ=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" freq_list 2>/dev/null) || return 1
    [ "$CACHE_LIVE_GLOBAL_FREQ" != FAIL ] || CACHE_LIVE_GLOBAL_FREQ=""
    [ "$CACHE_LIVE_NETWORK_FREQ" != FAIL ] || CACHE_LIVE_NETWORK_FREQ=""
    [ "$FREQ_STR" = "$CACHE_LIVE_GLOBAL_FREQ" ] && [ "$FREQ_STR" = "$CACHE_LIVE_NETWORK_FREQ" ]
}

# The cached path pays off only if the last scan saw the target and is younger
# than the live scan_res_valid_for_connect. BSS ages show when each entry was
# last seen; the youngest marks the last scan, and the entries of one scan
# differ by the time it took to cover its channels. A scan that directs probes
# at the current SSID (bgscan.ssid_filter=true, the default) leaves other
# SSIDs' entries older than that; a miss would otherwise cost the checks above
# on top of the same scan that RECONFIGURE does.
CONNECT_CACHE_SCAN_SPREAD_SEC=5
connect_cache_target_recent() {
    local valid reply line age="" newest="" target=""
    valid=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" get scan_res_valid_for_connect 2>/dev/null) \
        || return 1
    [[ "$valid" =~ ^[0-9]+$ ]] || return 1
    reply=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" bss RANGE=ALL MASK=0x1201 2>/dev/null) || return 1
    while IFS= read -r line; do
        case "$line" in
            age=*)
                age=${line#age=}
                [[ "$age" =~ ^[0-9]+$ ]] || return 1
                if [ -z "$newest" ] || [ "$age" -lt "$newest" ]; then newest=$age; fi
                ;;
            ssid=*)
                if [ "${line#ssid=}" = "$TARGET_SSID_WPA_TEXT" ] \
                   && { [ -z "$target" ] || [ "$age" -lt "$target" ]; }; then
                    target=$age
                fi
                ;;
        esac
    done <<< "$reply"
    [ -n "$target" ] && [ "$target" -lt "$valid" ] \
        && [ "$target" -le $((newest + CONNECT_CACHE_SCAN_SPREAD_SEC)) ]
}

# RECONFIGURE always rescans. With only the SSID changed, set it in memory and
# reassociate: the supplicant then connects from its last scan results if they
# are younger than scan_res_valid_for_connect (the conf line wifi_init.sh
# writes from wpa_supplicant.scan_res_valid_for_connect) and contain the
# target, and otherwise starts a normal scan at once. Nonzero means a control
# command failed and the caller reloads the stored profile instead. Disconnect
# before changing the SSID: stopping in between would otherwise leave COMPLETED
# on the old AP reported under the new SSID, which the next wconnect takes as done.
connect_cache_reassociate() {
    wpa_cli_ok "$IFACE" disconnect || return 1
    wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" ssid "$SSID_CONF_VALUE" || return 1
    connect_event_monitor_arm || return 1
    wpa_cli_ok "$IFACE" reassociate
}

# Install the rendered profile and announce it. A persistent SSID change also
# drops the OPC ChangeIp ESSID restore marker when no fallback owns it (#362).
connect_install_rendered_profile() {
    wifi_wpa_run_child_call safe_install_sync "$TMP_FILE" "$CONF"
    wifi_wpa_run_child rm -f "$CANON_FILE" "$TMP_FILE"
    if [ "$IFACE" = "mlan0" ] && [ "$CONNECT_FALLBACK_ENABLED" != 1 ]; then
        wifi_wpa_run_child rm -f "$OPC_ESSID_MARKER"
    fi
    if [ "$SET_FREQ" = "1" ]; then
        echo "conf updated: ssid=\"$NEW_SSID\" global/block freq_list=$FREQ_STR in $CONF"
    elif [ -n "$FREQ_STR" ]; then
        echo "conf updated: ssid=\"$NEW_SSID\" (global/block freq_list kept: $FREQ_STR) in $CONF"
    else
        echo "conf updated: ssid=\"$NEW_SSID\" (no frequency restriction) in $CONF"
    fi
}

# FTP cache switch that saves the profile (#435): change the SSID in supplicant
# memory first, verify the exact target association on the live network id,
# and only then install the rendered profile. The stored profile is untouched
# until that point. A control error before the switch returns 2 and the caller
# installs and reloads the profile as before; a timeout or an install failure
# restores the live SSID through the no-save rollback and fails without
# persisting the target. The live values come from the cache check.
connect_cache_save_execute() {
    local attempt_deadline
    RUNTIME_ORIGINAL_LIVE_SSID=$CACHE_LIVE_SSID
    RUNTIME_ORIGINAL_SSID_WPA_TEXT=$LIVE_SSID_WPA_TEXT
    RUNTIME_ORIGINAL_GLOBAL_FREQ=$CACHE_LIVE_GLOBAL_FREQ
    RUNTIME_ORIGINAL_NETWORK_FREQ=$CACHE_LIVE_NETWORK_FREQ
    RUNTIME_ORIGINAL_PROOF_FREQS=$CACHE_LIVE_NETWORK_FREQ
    RUNTIME_ORIGINAL_WAS_COMPLETED=1
    RUNTIME_PSK_CHANGED=0
    RUNTIME_FREQ_CHANGED=0
    CACHE_SAVE_PREVIOUS_DEADLINE_MS=${WIFI_WPA_DEADLINE_MS:-}
    # One budget for the attempt and the rollback; no fallback deadline exists here.
    RUNTIME_OPERATION_DEADLINE_MS=$(($(wifi_wpa_monotonic_ms) \
        + (CONNECT_TIMEOUT + CONNECT_ROLLBACK_TIMEOUT) * 1000))
    attempt_deadline=$(runtime_switch_poll_deadline "$CONNECT_TIMEOUT" \
        "$((CONNECT_ROLLBACK_TIMEOUT * 1000))") || return 2
    trap 'connect_cache_save_signal_exit 129' HUP
    trap 'connect_cache_save_signal_exit 130' INT
    trap 'connect_cache_save_signal_exit 143' TERM
    CONNECT_SLOT_SIGNAL_EXIT=connect_cache_save_signal_exit
    WIFI_WPA_DEADLINE_MS=$attempt_deadline
    if ! connect_cache_reassociate; then
        connect_cache_save_traps_off
        return 2
    fi
    ftpcmd_trace_log cache_connect_requested \
        "live_id=$LIVE_NETWORK_ID prescan=$CONNECT_PRESCAN_RC"
    echo "wpa_cli set_network/reassociate OK ($IFACE)"
    if ! runtime_switch_wait_exact "$TARGET_SSID_WPA_TEXT" "$LIVE_NETWORK_ID" \
        "$FREQ_STR" "$attempt_deadline"; then
        echo "Warning: requested association not completed within ${CONNECT_TIMEOUT}s" >&2
        connect_cache_save_fail 8
        return $?
    fi
    WIFI_WPA_DEADLINE_MS=$RUNTIME_OPERATION_DEADLINE_MS
    ftpcmd_trace_log association_verified "path=cache id=$RUNTIME_POLL_ID"
    # safe_install_sync can fail after its rename; the failure paths check
    # whether the profile was committed before touching the live association.
    if ! wifi_wpa_run_child_call safe_install_sync "$TMP_FILE" "$CONF"; then
        echo "Error: failed to update $CONF after the switch" >&2
        connect_cache_save_fail 1
        return $?
    fi
    # The stored profile is the target from here. This body runs with errexit
    # off (the caller uses `&& exit 0`), so check the marker removal explicitly.
    if [ "$IFACE" = "mlan0" ] && ! wifi_wpa_run_child rm -f "$OPC_ESSID_MARKER"; then
        # 영구 SSID 변경 — OPC ChangeIp ESSID 복원 표식을 지운다(#362, ssid 와 동일).
        echo "Error: saved $CONF but could not remove $OPC_ESSID_MARKER" >&2
        connect_cache_save_traps_off
        wifi_wpa_run_child rm -f "$CANON_FILE" "$TMP_FILE"
        return 1
    fi
    connect_cache_save_traps_off
    wifi_wpa_run_child rm -f "$CANON_FILE" "$TMP_FILE"
    ftpcmd_trace_log profile_saved "path=cache"
    echo "associated by cache: ssid=\"$RUNTIME_POLL_SSID\" freq=$RUNTIME_POLL_FREQ id=$RUNTIME_POLL_ID"
    echo "conf saved: ssid=\"$NEW_SSID\" in $CONF"
    return 0
}

connect_cache_save_traps_off() {
    trap 'connect_signal_exit 129' HUP
    trap 'connect_signal_exit 130' INT
    trap 'connect_signal_exit 143' TERM
    CONNECT_SLOT_SIGNAL_EXIT=""
    WIFI_WPA_DEADLINE_MS=$CACHE_SAVE_PREVIOUS_DEADLINE_MS
}

# The rendered profile is kept until the switch ends, so the stored profile
# already equals it exactly when the rename happened. Then the target is
# committed and the live association stays; otherwise the live SSID is restored.
connect_cache_save_committed() {
    [ -f "$TMP_FILE" ] && [ "$(< "$TMP_FILE")" = "$(< "$CONF")" ]
}

connect_cache_save_fail() {
    local rc="$1"
    if connect_cache_save_committed; then
        echo "Error: $CONF already holds the target; the live association is kept" >&2
    else
        runtime_no_save_restore \
            || echo "Error: could not restore the original association after the failed switch" >&2
    fi
    connect_cache_save_traps_off
    return "$rc"
}

connect_cache_save_signal_exit() {
    local rc="$1"
    connect_slot_defer_signal "$rc" && return 0
    trap - HUP INT TERM
    if ! connect_cache_save_committed; then
        runtime_no_save_restore \
            || echo "Error: could not restore the original association after the interrupted switch" >&2
    fi
    exit "$rc"
}

# Runtime-first credential switching is intentionally separate from the
# persistence-first `psk` command.  The staged secret stays under /run and is
# claimed only after the connect transaction owns FD6/FD9/FD7.
runtime_switch_stage_metadata_ok() {
    local path="$1" caller_uid expected_uid=0
    caller_uid=$(wifi_wpa_child_exec id -u) || return 1
    if [ "$caller_uid" != 0 ]; then
        expected_uid="${WIFI_RUNTIME_STAGE_EXPECT_UID:-0}"
    fi
    case "$expected_uid" in ''|*[!0-9]*) return 1 ;; esac
    [ -f "$path" ] && [ ! -L "$path" ] \
        && [ "$(wifi_wpa_child_exec stat -c '%u:%a' "$path" 2>/dev/null)" = "$expected_uid:600" ]
}

runtime_switch_dir_metadata_ok() {
    local path="$1" caller_uid expected_uid=0 owner mode
    caller_uid=$(wifi_wpa_child_exec id -u) || return 1
    if [ "$caller_uid" != 0 ]; then
        expected_uid="${WIFI_RUNTIME_STAGE_EXPECT_UID:-0}"
    fi
    case "$expected_uid" in ''|*[!0-9]*) return 1 ;; esac
    [ -d "$path" ] && [ ! -L "$path" ] || return 1
    owner=$(wifi_wpa_child_exec stat -c %u "$path" 2>/dev/null) || return 1
    mode=$(wifi_wpa_child_exec stat -c %a "$path" 2>/dev/null) || return 1
    [ "$owner" = "$expected_uid" ] && [[ "$mode" =~ ^[0-7]*[0145][0145]$ ]]
}

# The record read before status stays in RUNTIME_POLL_EVENT_ID so the slot wait
# can tell a new one from it.
runtime_switch_exact_poll() {
    local expected_ssid="$1" expected_id="$2" freqs="$3" status key value
    RUNTIME_POLL_EVENT_ID=""
    { IFS= read -r RUNTIME_POLL_EVENT_ID || :; } 2>/dev/null < "$CONNECT_MONITOR_DIR/connected-id" || :
    status=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" status 2>/dev/null) || status=""
    RUNTIME_POLL_STATE=""; RUNTIME_POLL_SSID=""; RUNTIME_POLL_FREQ=""; RUNTIME_POLL_ID=""
    while IFS='=' read -r key value; do
        case "$key" in
            wpa_state) RUNTIME_POLL_STATE=$value ;;
            ssid) RUNTIME_POLL_SSID=$value ;;
            freq) RUNTIME_POLL_FREQ=$value ;;
            id) RUNTIME_POLL_ID=$value ;;
        esac
    done <<< "$status"
    [ "$RUNTIME_POLL_STATE" = COMPLETED ] \
        && [[ "$RUNTIME_POLL_EVENT_ID" =~ ^[0-9]+$ ]] \
        && [ "$RUNTIME_POLL_EVENT_ID" = "$RUNTIME_POLL_ID" ] \
        && [ "$RUNTIME_POLL_SSID" = "$expected_ssid" ] || return 1
    [ -z "$expected_id" ] || [ "$RUNTIME_POLL_ID" = "$expected_id" ] || return 1
    if [ -n "$freqs" ]; then
        case " $freqs " in *" $RUNTIME_POLL_FREQ "*) ;; *) return 1 ;; esac
    fi
}

# Status calls can outlast the 100 ms poll interval; the loop and each call
# must share the same deadline to leave the reserved rollback time intact. A
# CONNECTED record the last poll did not see ends a slot early (#437).
runtime_switch_wait_exact() {
    local expected_ssid="$1" expected_id="$2" freqs="$3" deadline_ms="$4" now
    local WIFI_WPA_DEADLINE_MS="$deadline_ms"
    while :; do
        now=$(wifi_wpa_monotonic_ms) || return 1
        [ "$now" -lt "$deadline_ms" ] || return 1
        if runtime_switch_exact_poll "$expected_ssid" "$expected_id" "$freqs"; then
            now=$(wifi_wpa_monotonic_ms) || return 1
            [ "$now" -lt "$deadline_ms" ] && return 0
            return 1
        fi
        now=$(wifi_wpa_monotonic_ms) || return 1
        [ "$now" -lt "$deadline_ms" ] || return 1
        connect_wait_poll_slot "$RUNTIME_POLL_EVENT_ID"
    done
}

runtime_switch_poll_deadline() {
    local cap_seconds="$1" reserve_ms="$2" now remaining cap_ms
    now=$(wifi_wpa_monotonic_ms) || return 1
    remaining=$((${RUNTIME_OPERATION_DEADLINE_MS:-0} - now - reserve_ms))
    [ "$remaining" -ge 100 ] || return 1
    cap_ms=$((cap_seconds * 1000))
    [ "$remaining" -le "$cap_ms" ] || remaining=$cap_ms
    printf '%s\n' "$((now + remaining))"
}

runtime_switch_restore_original() {
    local restored=0 restore_deadline cleanup_paths=()
    [ -n "${RUNTIME_ORIGINAL_CONF:-}" ] && [ -f "$RUNTIME_ORIGINAL_CONF" ] || return 1
    if wifi_wpa_run_child_call safe_install_sync "$RUNTIME_ORIGINAL_CONF" "$CONF"; then
        if [ "$IFACE" = mlan0 ]; then
            if [ "${RUNTIME_ORIGINAL_MARKER_PRESENT:-0}" = 1 ]; then
                wifi_wpa_run_child_call safe_install_sync "$RUNTIME_ORIGINAL_MARKER" \
                    "$OPC_ESSID_MARKER" "${RUNTIME_ORIGINAL_MARKER_MODE:-0600}" || return 1
            else
                wifi_wpa_run_child rm -f "$OPC_ESSID_MARKER" || return 1
            fi
        fi
        : > "$WIFI_RUN_DIR/${IFACE}.reconfigure-grace" 2>/dev/null || true
        restore_deadline=$(runtime_switch_poll_deadline 5 0) || restore_deadline=0
        WIFI_WPA_DEADLINE_MS=$restore_deadline
        if [ "$restore_deadline" -gt 0 ] \
           && connect_event_monitor_arm && wpa_cli_ok "$IFACE" reconfigure \
           && runtime_switch_wait_exact "$RUNTIME_ORIGINAL_SSID" "" \
                "$RUNTIME_ORIGINAL_FREQS" "$restore_deadline"; then
            restored=1
        fi
        WIFI_WPA_DEADLINE_MS=${RUNTIME_OPERATION_DEADLINE_MS:-}
    fi
    # The staged/candidate credential is never needed for recovery.  Keep the
    # original snapshots and in-progress marker until restoration is verified,
    # so a later wconnect can finish recovery after a sync/control failure.
    [ -z "${RUNTIME_STAGE:-}" ] || cleanup_paths+=("$RUNTIME_STAGE")
    [ -z "${RUNTIME_ACTIVE_STAGE:-}" ] || cleanup_paths+=("$RUNTIME_ACTIVE_STAGE")
    [ -z "${RUNTIME_CANDIDATE_CONF:-}" ] || cleanup_paths+=("$RUNTIME_CANDIDATE_CONF")
    [ "${#cleanup_paths[@]}" -eq 0 ] \
        || wifi_wpa_run_child rm -f "${cleanup_paths[@]}" 2>/dev/null \
        || true
    [ "$restored" = 1 ]
}

runtime_switch_restore_checkpoint() {
    local tmp
    if [ "${RUNTIME_ORIGINAL_CHECKPOINT_PRESENT:-0}" = 1 ]; then
        runtime_switch_stage_metadata_ok "$RUNTIME_ORIGINAL_CHECKPOINT" || return 1
        tmp=$(wifi_wpa_child_exec mktemp "$CONNECT_LAST_GOOD.runtime-restore.XXXXXX") || return 1
        if ! wifi_wpa_run_child cp "$RUNTIME_ORIGINAL_CHECKPOINT" "$tmp" \
           || ! wifi_wpa_run_child chmod 0600 "$tmp" \
           || ! wifi_wpa_run_child mv -f "$tmp" "$CONNECT_LAST_GOOD"; then
            wifi_wpa_run_child rm -f "$tmp"
            return 1
        fi
    else
        wifi_wpa_run_child rm -f "$CONNECT_LAST_GOOD" || return 1
    fi
    if [ -n "${CONNECT_ROLLBACK_SOURCE:-}" ]; then
        wifi_wpa_run_child rm -f "$CONNECT_ROLLBACK_SOURCE" || return 1
        CONNECT_ROLLBACK_SOURCE=""
    fi
    CONNECT_FALLBACK_ARMED=0
}

runtime_switch_recovery_cleanup() {
    local cleanup_paths=()
    [ -z "${RUNTIME_STAGE:-}" ] || cleanup_paths+=("$RUNTIME_STAGE")
    [ -z "${RUNTIME_ACTIVE_STAGE:-}" ] || cleanup_paths+=("$RUNTIME_ACTIVE_STAGE")
    [ -z "${RUNTIME_CANDIDATE_CONF:-}" ] || cleanup_paths+=("$RUNTIME_CANDIDATE_CONF")
    [ "${#cleanup_paths[@]}" -eq 0 ] \
        || wifi_wpa_run_child rm -f "${cleanup_paths[@]}" \
        || return 1
    # Once the marker is gone, either the restored or committed checkpoint is
    # self-consistent. Remaining private snapshots are harmless preparation
    # residue and the next runtime transaction removes them before mutation.
    wifi_wpa_run_child rm -f "$RUNTIME_IN_PROGRESS" || return 1
    wifi_wpa_run_child rm -f "$RUNTIME_ORIGINAL_CONF" \
        "${RUNTIME_ORIGINAL_MARKER:-}" "${RUNTIME_ORIGINAL_CHECKPOINT:-}" \
        2>/dev/null || true
}

runtime_switch_discard_snapshots() {
    local cleanup_paths=()
    [ -z "${RUNTIME_ORIGINAL_CONF:-}" ] || cleanup_paths+=("$RUNTIME_ORIGINAL_CONF")
    [ -z "${RUNTIME_ORIGINAL_MARKER:-}" ] || cleanup_paths+=("$RUNTIME_ORIGINAL_MARKER")
    [ -z "${RUNTIME_ORIGINAL_CHECKPOINT:-}" ] || cleanup_paths+=("$RUNTIME_ORIGINAL_CHECKPOINT")
    [ -z "${RUNTIME_CANDIDATE_CONF:-}" ] || cleanup_paths+=("$RUNTIME_CANDIDATE_CONF")
    [ "${#cleanup_paths[@]}" -eq 0 ] \
        || wifi_wpa_run_child rm -f "${cleanup_paths[@]}" 2>/dev/null \
        || true
    RUNTIME_ORIGINAL_CONF=""; RUNTIME_ORIGINAL_MARKER=""
    RUNTIME_ORIGINAL_CHECKPOINT=""; RUNTIME_CANDIDATE_CONF=""
}

runtime_switch_fail() {
    local rc="$1"
    if ! runtime_switch_restore_original; then
        echo "Error: runtime switch rollback could not verify the original association" >&2
    elif ! runtime_switch_restore_checkpoint; then
        echo "Error: runtime switch rollback could not restore the previous checkpoint" >&2
    elif ! runtime_switch_recovery_cleanup; then
        echo "Error: runtime switch rollback cleanup is incomplete" >&2
    fi
    return "$rc"
}

runtime_switch_signal_exit() {
    local rc="$1"
    connect_slot_defer_signal "$rc" && return 0
    trap - HUP INT TERM
    # Removing the in-progress marker publishes a complete target commit. If
    # the signal lands in the following shell-command boundary, preserve that
    # target instead of replaying the original snapshots.
    if [ -n "${RUNTIME_IN_PROGRESS:-}" ] \
       && [ ! -e "$RUNTIME_IN_PROGRESS" ] && [ ! -L "$RUNTIME_IN_PROGRESS" ]; then
        CONNECT_FALLBACK_ARMED=0
        runtime_switch_discard_snapshots
        exit "$rc"
    fi
    if runtime_switch_restore_original; then
        if runtime_switch_restore_checkpoint; then
            runtime_switch_recovery_cleanup || \
                echo "Error: runtime switch rollback cleanup is incomplete" >&2
        else
            echo "Error: runtime switch rollback could not restore the previous checkpoint" >&2
        fi
    else
        echo "Error: runtime switch rollback could not verify the original association" >&2
    fi
    exit "$rc"
}

runtime_switch_recover_stale() {
    local raw expected_ssid freqs recovery_deadline marker_state marker_mode checkpoint_state
    if [ ! -e "$RUNTIME_IN_PROGRESS" ] && [ ! -L "$RUNTIME_IN_PROGRESS" ]; then
        [ ! -e "$RUNTIME_ACTIVE_STAGE" ] && [ ! -L "$RUNTIME_ACTIVE_STAGE" ] || {
            echo "Error: active runtime credential has no recovery marker" >&2
            return 1
        }
        return 0
    fi
    runtime_switch_stage_metadata_ok "$RUNTIME_IN_PROGRESS" || {
        echo "Error: unsafe runtime switch recovery marker" >&2
        return 1
    }
    wifi_wpa_run_child rm -f "$RUNTIME_ACTIVE_STAGE" 2>/dev/null || true
    RUNTIME_ORIGINAL_CONF="$WIFI_RUN_DIR/${IFACE}.runtime-original.conf"
    RUNTIME_ORIGINAL_MARKER="$WIFI_RUN_DIR/${IFACE}.runtime-original.marker"
    RUNTIME_ORIGINAL_CHECKPOINT="$WIFI_RUN_DIR/${IFACE}.runtime-original.last-good"
    runtime_switch_stage_metadata_ok "$RUNTIME_ORIGINAL_CONF" || return 1
    {
        IFS= read -r marker_state || return 1
        IFS= read -r checkpoint_state || return 1
    } < "$RUNTIME_IN_PROGRESS"
    case "$marker_state" in
        marker=unmanaged)
            [ "$IFACE" = mlan1 ] || return 1
            wifi_wpa_run_child_call safe_install_sync "$RUNTIME_ORIGINAL_CONF" "$CONF" || return 1
            ;;
        marker=absent)
            wifi_wpa_run_child_call safe_install_sync "$RUNTIME_ORIGINAL_CONF" "$CONF" || return 1
            if [ "$IFACE" = mlan0 ]; then
                wifi_wpa_run_child rm -f "$OPC_ESSID_MARKER" || return 1
            fi
            ;;
        marker=present:*)
            marker_mode=${marker_state#marker=present:}
            case "$marker_mode" in ''|*[!0-7]*) return 1 ;; esac
            if [ "$IFACE" = mlan0 ]; then
                runtime_switch_stage_metadata_ok "$RUNTIME_ORIGINAL_MARKER" || return 1
            fi
            wifi_wpa_run_child_call safe_install_sync "$RUNTIME_ORIGINAL_CONF" "$CONF" || return 1
            if [ "$IFACE" = mlan0 ]; then
                wifi_wpa_run_child_call safe_install_sync "$RUNTIME_ORIGINAL_MARKER" \
                    "$OPC_ESSID_MARKER" "$marker_mode" || return 1
            fi
            ;;
        *) return 1 ;;
    esac
    case "$checkpoint_state" in
        checkpoint=absent) RUNTIME_ORIGINAL_CHECKPOINT_PRESENT=0 ;;
        checkpoint=present)
            RUNTIME_ORIGINAL_CHECKPOINT_PRESENT=1
            runtime_switch_stage_metadata_ok "$RUNTIME_ORIGINAL_CHECKPOINT" || return 1
            ;;
        *) return 1 ;;
    esac
    raw=$(wifi_wpa_run_child awk '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*ssid[[:space:]]*=/ {
            sub(/^[[:space:]]*ssid[[:space:]]*=[[:space:]]*/, "");
            sub(/[[:space:]]+$/, ""); print; exit
        }' "$CONF") || return 1
    expected_ssid=$(wifi_wpa_child_call wifi_ssid_conf_to_wpa_text "$raw") || return 1
    freqs=$(wifi_wpa_child_call wifi_wpa_conf_common_freqs "$CONF") || return 1
    : > "$WIFI_RUN_DIR/${IFACE}.reconfigure-grace" 2>/dev/null || true
    recovery_deadline=$(runtime_switch_poll_deadline 8 6000) || return 1
    WIFI_WPA_DEADLINE_MS=$recovery_deadline
    connect_event_monitor_arm && wpa_cli_ok "$IFACE" reconfigure \
        && runtime_switch_wait_exact "$expected_ssid" "" "$freqs" \
            "$recovery_deadline" || return 1
    WIFI_WPA_DEADLINE_MS=$RUNTIME_OPERATION_DEADLINE_MS
    runtime_switch_restore_checkpoint || return 1
    runtime_switch_recovery_cleanup
}

runtime_switch_execute() {
    local key_mgmt stored_psk live_psk psk_len canon marker_tmp marker_state checkpoint_state snapshot_tmp
    local preflight_deadline attempt_deadline
    RUNTIME_STAGE="$WIFI_RUN_DIR/${IFACE}.runtime-psk"
    RUNTIME_ACTIVE_STAGE="$WIFI_RUN_DIR/${IFACE}.runtime-psk.active"
    RUNTIME_IN_PROGRESS="$WIFI_RUN_DIR/${IFACE}.runtime-switch-in-progress"
    RUNTIME_ORIGINAL_CONF="$WIFI_RUN_DIR/${IFACE}.runtime-original.conf"
    RUNTIME_ORIGINAL_MARKER="$WIFI_RUN_DIR/${IFACE}.runtime-original.marker"
    RUNTIME_ORIGINAL_CHECKPOINT="$WIFI_RUN_DIR/${IFACE}.runtime-original.last-good"
    runtime_switch_dir_metadata_ok "$WIFI_RUN_DIR" || {
        echo "Error: unsafe runtime credential directory" >&2
        return 1
    }
    runtime_switch_stage_metadata_ok "$RUNTIME_STAGE" || {
        echo "Error: staged runtime credential is missing or unsafe" >&2
        return 1
    }
    [ "$(wifi_wpa_child_call wifi_wpa_conf_network_count "$CONF")" = 1 ] || {
        echo "Error: runtime credential switch requires one network block" >&2
        return 1
    }
    [ -n "$LIVE_NETWORK_ID" ] && [ "$PRE_WPA_STATE" = COMPLETED ] || {
        echo "Error: runtime credential switch requires a known associated network" >&2
        return 1
    }
    [ ! -e "$WIFI_RUN_DIR/${IFACE}.credential-pending" ] || {
        echo "Error: persisted credential edit is already pending" >&2
        return 1
    }
    [ ! -e "$RUNTIME_ACTIVE_STAGE" ] && [ ! -L "$RUNTIME_ACTIVE_STAGE" ] \
        && [ ! -e "$RUNTIME_IN_PROGRESS" ] && [ ! -L "$RUNTIME_IN_PROGRESS" ] || {
        echo "Error: runtime switch state requires recovery" >&2
        return 1
    }
    # A kill before publication of the in-progress marker cannot have changed
    # supplicant or persistence.  Such private preparation residue is safe to
    # discard; once the marker exists, stale recovery above owns these files.
    wifi_wpa_run_child rm -f "$RUNTIME_ORIGINAL_CONF" "$RUNTIME_ORIGINAL_MARKER" \
        "$RUNTIME_ORIGINAL_CHECKPOINT" || return 1
    key_mgmt=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" key_mgmt 2>/dev/null) || return 1
    case " $key_mgmt " in
        *" WPA-PSK "*|*" WPA-PSK-SHA256 "*|*" FT-PSK "*) ;;
        *) echo "Error: runtime credential switch requires PSK authentication" >&2; return 1 ;;
    esac
    stored_psk=$(wifi_wpa_run_child awk '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { in_net = 1; next }
        in_net && /^[[:space:]]*\}/ { exit }
        in_net && /^[[:space:]]*psk[[:space:]]*=/ {
            sub(/^[[:space:]]*psk[[:space:]]*=[[:space:]]*/, "");
            sub(/[[:space:]]+$/, ""); print; exit
        }' "$CONF") || return 1
    live_psk=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" psk 2>/dev/null) || return 1
    FREQ_STR=$(wifi_wpa_child_call wifi_wpa_conf_common_freqs "$CONF") || return 1
    connect_cache_profile_matches "$CONF" "$CONF" || {
        echo "Error: stored and live profiles do not match" >&2
        return 1
    }
    if [ "$live_psk" = "*" ]; then
        # Deployed wpa_supplicant masks GET_NETWORK psk.  A fresh association
        # from the unchanged stored profile is the only available proof that
        # its credential can restore the source AP; do it before snapshots or
        # runtime mutation, then continue with the newly assigned network ID.
        preflight_deadline=$(runtime_switch_poll_deadline 7 12000) || {
            echo "Error: insufficient time to verify stored credentials" >&2
            return 1
        }
        WIFI_WPA_DEADLINE_MS=$preflight_deadline
        : > "$WIFI_RUN_DIR/${IFACE}.reconfigure-grace" 2>/dev/null || true
        if ! connect_event_monitor_arm || ! wpa_cli_ok "$IFACE" reconfigure \
           || ! runtime_switch_wait_exact "$LIVE_SSID_WPA_TEXT" "" "$FREQ_STR" \
                "$preflight_deadline"; then
            echo "Error: stored credential could not re-associate the source profile" >&2
            return 1
        fi
        WIFI_WPA_DEADLINE_MS=$RUNTIME_OPERATION_DEADLINE_MS
        LIVE_NETWORK_ID=$RUNTIME_POLL_ID
        LIVE_SSID_WPA_TEXT=$RUNTIME_POLL_SSID
        LIVE_FREQ=$RUNTIME_POLL_FREQ
        PRE_WPA_STATE=COMPLETED
        connect_cache_profile_matches "$CONF" "$CONF" || {
            echo "Error: reloaded source profile does not match storage" >&2
            return 1
        }
    elif [ -z "$stored_psk" ] || [ "$live_psk" = FAIL ] || [ "$stored_psk" != "$live_psk" ]; then
        echo "Error: stored and live credentials do not match" >&2
        return 1
    fi

    RUNTIME_ORIGINAL_ID=$LIVE_NETWORK_ID
    RUNTIME_ORIGINAL_SSID=$LIVE_SSID_WPA_TEXT
    RUNTIME_ORIGINAL_FREQS=$FREQ_STR
    RUNTIME_ORIGINAL_MARKER_PRESENT=0
    RUNTIME_ORIGINAL_MARKER_MODE=0600
    snapshot_tmp=$(wifi_wpa_child_exec mktemp \
        "$WIFI_RUN_DIR/.${IFACE}.runtime-original.XXXXXX") || return 1
    if ! wifi_wpa_run_child cp "$CONF" "$snapshot_tmp" \
       || ! wifi_wpa_run_child chmod 0600 "$snapshot_tmp" \
       || ! wifi_wpa_run_child mv -f "$snapshot_tmp" "$RUNTIME_ORIGINAL_CONF"; then
        wifi_wpa_run_child rm -f "$snapshot_tmp" "$RUNTIME_ORIGINAL_CONF"
        return 1
    fi
    if [ "$IFACE" = mlan0 ] \
       && { [ -e "$OPC_ESSID_MARKER" ] || [ -L "$OPC_ESSID_MARKER" ]; }; then
        [ -f "$OPC_ESSID_MARKER" ] && [ ! -L "$OPC_ESSID_MARKER" ] || {
            runtime_switch_discard_snapshots; return 1;
        }
        RUNTIME_ORIGINAL_MARKER_PRESENT=1
        RUNTIME_ORIGINAL_MARKER_MODE=$(wifi_wpa_child_exec stat -c %a "$OPC_ESSID_MARKER") || {
            runtime_switch_discard_snapshots; return 1;
        }
        snapshot_tmp=$(wifi_wpa_child_exec mktemp \
            "$WIFI_RUN_DIR/.${IFACE}.runtime-marker.XXXXXX") || {
            runtime_switch_discard_snapshots; return 1;
        }
        wifi_wpa_run_child cp "$OPC_ESSID_MARKER" "$snapshot_tmp" \
            && wifi_wpa_run_child chmod 0600 "$snapshot_tmp" \
            && wifi_wpa_run_child mv -f "$snapshot_tmp" "$RUNTIME_ORIGINAL_MARKER" || {
            wifi_wpa_run_child rm -f "$snapshot_tmp"
            runtime_switch_discard_snapshots; return 1;
        }
    fi
    RUNTIME_ORIGINAL_CHECKPOINT_PRESENT=0
    if [ -e "$CONNECT_LAST_GOOD" ] || [ -L "$CONNECT_LAST_GOOD" ]; then
        [ -f "$CONNECT_LAST_GOOD" ] && [ ! -L "$CONNECT_LAST_GOOD" ] || {
            runtime_switch_discard_snapshots; return 1;
        }
        snapshot_tmp=$(wifi_wpa_child_exec mktemp \
            "$WIFI_RUN_DIR/.${IFACE}.runtime-last-good.XXXXXX") || {
            runtime_switch_discard_snapshots; return 1;
        }
        if ! wifi_wpa_run_child cp "$CONNECT_LAST_GOOD" "$snapshot_tmp" \
           || ! wifi_wpa_run_child chmod 0600 "$snapshot_tmp" \
           || ! wifi_wpa_run_child mv -f "$snapshot_tmp" "$RUNTIME_ORIGINAL_CHECKPOINT"; then
            wifi_wpa_run_child rm -f "$snapshot_tmp"
            runtime_switch_discard_snapshots
            return 1
        fi
        RUNTIME_ORIGINAL_CHECKPOINT_PRESENT=1
    fi

    marker_tmp=$(wifi_wpa_child_exec mktemp \
        "$WIFI_RUN_DIR/.${IFACE}.runtime-switch.XXXXXX") || {
        runtime_switch_discard_snapshots; return 1;
    }
    if [ "$IFACE" = mlan1 ]; then
        marker_state=marker=unmanaged
    elif [ "$RUNTIME_ORIGINAL_MARKER_PRESENT" = 1 ]; then
        marker_state="marker=present:$RUNTIME_ORIGINAL_MARKER_MODE"
    else
        marker_state=marker=absent
    fi
    if [ "$RUNTIME_ORIGINAL_CHECKPOINT_PRESENT" = 1 ]; then
        checkpoint_state=checkpoint=present
    else
        checkpoint_state=checkpoint=absent
    fi
    if ! printf '%s\n%s\n' "$marker_state" "$checkpoint_state" > "$marker_tmp" \
       || ! wifi_wpa_run_child chmod 0600 "$marker_tmp" \
       || ! wifi_wpa_run_child mv -f "$marker_tmp" "$RUNTIME_IN_PROGRESS" \
       || ! wifi_wpa_run_child mv -f "$RUNTIME_STAGE" "$RUNTIME_ACTIVE_STAGE" \
       || ! runtime_switch_stage_metadata_ok "$RUNTIME_ACTIVE_STAGE"; then
        wifi_wpa_run_child rm -f "$marker_tmp" "$RUNTIME_ACTIVE_STAGE"
        runtime_switch_fail 1
        return $?
    fi
    RUNTIME_PSK=$(<"$RUNTIME_ACTIVE_STAGE")
    psk_len=$(wifi_wpa_child_call byte_len "$RUNTIME_PSK") || {
        runtime_switch_fail 1; return $?;
    }
    if [ "$psk_len" -lt 8 ] || [ "$psk_len" -gt 63 ]; then
        runtime_switch_fail 1
        return $?
    fi

    canon=$(wifi_wpa_child_exec mktemp) || {
        runtime_switch_fail 1; return $?;
    }
    RUNTIME_CANDIDATE_CONF=$(wifi_wpa_child_exec mktemp \
        "$WIFI_RUN_DIR/.${IFACE}.runtime-candidate.XXXXXX") || {
        wifi_wpa_run_child rm -f "$canon"
        runtime_switch_fail 1
        return $?
    }
    if ! wifi_wpa_run_child_call wifi_wpa_conf_render_canonical "$CONF" "$canon" "$FREQ_STR" \
       || ! CONNECT_SSID_CONF="$SSID_CONF_VALUE" CONNECT_PSK="$RUNTIME_PSK" \
            wifi_wpa_run_child awk '
        BEGIN { in_net = 0; blocks = 0; ssid = ENVIRON["CONNECT_SSID_CONF"]; psk = ENVIRON["CONNECT_PSK"] }
        /^[[:space:]]*#/ { print; next }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ {
            in_net = 1; blocks++; done_ssid = 0; done_psk = 0; print; next
        }
        in_net && /^[[:space:]]*\}/ {
            if (!done_ssid) print "    ssid=" ssid
            if (!done_psk) print "    psk=\"" psk "\""
            in_net = 0; print; next
        }
        in_net && /^[[:space:]]*ssid[[:space:]]*=/ {
            if (!done_ssid) { print "    ssid=" ssid; done_ssid = 1 } next
        }
        in_net && /^[[:space:]]*psk[[:space:]]*=/ {
            if (!done_psk) { print "    psk=\"" psk "\""; done_psk = 1 } next
        }
        { print }
        END { if (blocks != 1) exit 1 }
    ' "$canon" > "$RUNTIME_CANDIDATE_CONF"; then
        wifi_wpa_run_child rm -f "$canon"
        runtime_switch_fail 1
        return $?
    fi
    wifi_wpa_run_child rm -f "$canon"
    wifi_wpa_run_child chmod 0600 "$RUNTIME_CANDIDATE_CONF" || {
        runtime_switch_fail 1; return $?;
    }

    RUNTIME_LAST_GOOD_EXISTED=0
    [ -f "$CONNECT_LAST_GOOD" ] && RUNTIME_LAST_GOOD_EXISTED=1
    wifi_connect_fallback_arm || {
        runtime_switch_fail 1; return $?;
    }

    trap 'runtime_switch_signal_exit 129' HUP
    trap 'runtime_switch_signal_exit 130' INT
    trap 'runtime_switch_signal_exit 143' TERM
    CONNECT_SLOT_SIGNAL_EXIT=runtime_switch_signal_exit
    attempt_deadline=$(runtime_switch_poll_deadline "$CONNECT_TIMEOUT" 6000) || {
        runtime_switch_fail 8; return $?;
    }
    WIFI_WPA_DEADLINE_MS=$attempt_deadline
    if ! wpa_cli_ok "$IFACE" disconnect \
       || ! wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" ssid "$SSID_CONF_VALUE" \
       || ! wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" psk "\"$RUNTIME_PSK\"" \
       || ! connect_event_monitor_arm \
       || ! wpa_cli_ok "$IFACE" reassociate; then
        runtime_switch_fail 7
        return $?
    fi
    if ! runtime_switch_wait_exact "$TARGET_SSID_WPA_TEXT" "$LIVE_NETWORK_ID" "$FREQ_STR" \
        "$attempt_deadline"; then
        runtime_switch_fail 8
        return $?
    fi
    WIFI_WPA_DEADLINE_MS=$RUNTIME_OPERATION_DEADLINE_MS
    if ! wifi_wpa_run_child_call safe_install_sync "$RUNTIME_CANDIDATE_CONF" "$CONF"; then
        runtime_switch_fail 1
        return $?
    fi
    if [ "$IFACE" = mlan0 ] && ! wifi_wpa_run_child rm -f "$OPC_ESSID_MARKER"; then
        runtime_switch_fail 1
        return $?
    fi
    if ! wifi_connect_fallback_commit \
       || ! wifi_wpa_run_child rm -f "$RUNTIME_ACTIVE_STAGE" "$RUNTIME_CANDIDATE_CONF" \
       || ! wifi_wpa_run_child rm -f "$RUNTIME_IN_PROGRESS"; then
        runtime_switch_fail 1
        return $?
    fi
    # Marker removal publishes a complete commit: conf, live association, OPC
    # marker, and last-good now all describe the target. The signal handler
    # observes the missing marker and preserves this committed state.
    CONNECT_FALLBACK_ARMED=0
    wifi_wpa_run_child rm -f "$RUNTIME_ORIGINAL_CONF" "$RUNTIME_ORIGINAL_MARKER" \
        "$RUNTIME_ORIGINAL_CHECKPOINT" 2>/dev/null || true
    RUNTIME_ORIGINAL_CONF=""; RUNTIME_ORIGINAL_MARKER=""
    RUNTIME_ORIGINAL_CHECKPOINT=""; RUNTIME_CANDIDATE_CONF=""
    ftpcmd_trace_log association_verified "path=runtime-first id=$RUNTIME_POLL_ID"
    echo "associated by runtime-first: ssid=\"$RUNTIME_POLL_SSID\" freq=$RUNTIME_POLL_FREQ id=$RUNTIME_POLL_ID"
    return 0
}

# Runtime-only normal connect.  The canonical profile and OPC marker are never
# used as rollback media: capture the live network values before mutation and
# restore them through the control interface on every failed attempt.
runtime_no_save_restore() {
    local restore_deadline
    WIFI_WPA_DEADLINE_MS=${RUNTIME_OPERATION_DEADLINE_MS:-}
    wpa_cli_ok "$IFACE" disconnect || return 1
    wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" ssid "$RUNTIME_ORIGINAL_LIVE_SSID" \
        || return 1
    if [ "${RUNTIME_PSK_CHANGED:-0}" = 1 ]; then
        wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" psk "$RUNTIME_ORIGINAL_LIVE_PSK" \
            || return 1
    fi
    if [ "${RUNTIME_FREQ_CHANGED:-0}" = 1 ]; then
        wpa_cli_ok "$IFACE" set freq_list "$RUNTIME_ORIGINAL_GLOBAL_FREQ" || return 1
        wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" freq_list \
            "$RUNTIME_ORIGINAL_NETWORK_FREQ" || return 1
    fi
    if [ "${RUNTIME_ORIGINAL_WAS_COMPLETED:-0}" != 1 ]; then
        runtime_no_save_live_fields_match
        return $?
    fi
    restore_deadline=$(runtime_switch_poll_deadline "$CONNECT_ROLLBACK_TIMEOUT" 0) || return 1
    WIFI_WPA_DEADLINE_MS=$restore_deadline
    connect_event_monitor_arm && wpa_cli_ok "$IFACE" reassociate \
        && runtime_switch_wait_exact "$RUNTIME_ORIGINAL_SSID_WPA_TEXT" "$LIVE_NETWORK_ID" \
            "$RUNTIME_ORIGINAL_PROOF_FREQS" "$restore_deadline"
}

runtime_no_save_live_fields_match() {
    local ssid psk global_freq network_freq
    ssid=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" ssid 2>/dev/null) || return 1
    [ "$ssid" = "$RUNTIME_ORIGINAL_LIVE_SSID" ] || return 1
    if [ "${RUNTIME_PSK_CHANGED:-0}" = 1 ]; then
        psk=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
            get_network "$LIVE_NETWORK_ID" psk 2>/dev/null) || return 1
        [ "$psk" = "$RUNTIME_ORIGINAL_LIVE_PSK" ] || return 1
    fi
    if [ "${RUNTIME_FREQ_CHANGED:-0}" = 1 ]; then
        global_freq=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" get freq_list 2>/dev/null) \
            || return 1
        network_freq=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
            get_network "$LIVE_NETWORK_ID" freq_list 2>/dev/null) || return 1
        [ "$global_freq" != FAIL ] || global_freq=""
        [ "$network_freq" != FAIL ] || network_freq=""
        [ "$global_freq" = "$RUNTIME_ORIGINAL_GLOBAL_FREQ" ] \
            && [ "$network_freq" = "$RUNTIME_ORIGINAL_NETWORK_FREQ" ] || return 1
    fi
}

runtime_no_save_cleanup_stage() {
    [ -z "${RUNTIME_ACTIVE_STAGE:-}" ] \
        || wifi_wpa_run_child rm -f "$RUNTIME_ACTIVE_STAGE" 2>/dev/null
}

runtime_no_save_cancel_raw_commit() {
    local request="$WIFI_RUN_DIR/${IFACE}.raw-commit"
    if { [ -e "$request" ] || [ -L "$request" ]; } \
       && ! wifi_wpa_run_child rm -f "$request"; then
        echo "Error: cannot cancel pending raw persistence request" >&2
        return 1
    fi
}

runtime_no_save_fail() {
    local rc="$1"
    if ! runtime_no_save_restore; then
        echo "Error: runtime-only rollback could not verify the original association" >&2
    fi
    runtime_no_save_cleanup_stage \
        || echo "Error: runtime-only credential cleanup is incomplete" >&2
    return "$rc"
}

runtime_no_save_signal_exit() {
    local rc="$1"
    connect_slot_defer_signal "$rc" && return 0
    trap - HUP INT TERM
    runtime_no_save_restore \
        || echo "Error: runtime-only rollback could not verify the original association" >&2
    runtime_no_save_cleanup_stage \
        || echo "Error: runtime-only credential cleanup is incomplete" >&2
    exit "$rc"
}

runtime_no_save_execute() {
    local attempt_deadline staged_psk="" psk_len staged_psk_present=0
    RUNTIME_ACTIVE_STAGE="$WIFI_RUN_DIR/${IFACE}.runtime-psk.active"
    RUNTIME_PSK_CHANGED=0
    RUNTIME_FREQ_CHANGED=0
    [ -n "$LIVE_NETWORK_ID" ] || {
        echo "Error: runtime-only switch requires one selected live network" >&2
        return 1
    }
    RUNTIME_ORIGINAL_WAS_COMPLETED=0
    [ "$PRE_WPA_STATE" != COMPLETED ] || RUNTIME_ORIGINAL_WAS_COMPLETED=1
    RUNTIME_ORIGINAL_LIVE_SSID=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" ssid 2>/dev/null) || return 1
    RUNTIME_ORIGINAL_SSID_WPA_TEXT=$(wifi_wpa_child_call \
        wifi_ssid_conf_to_wpa_text "$RUNTIME_ORIGINAL_LIVE_SSID") || return 1
    if [ "$RUNTIME_ORIGINAL_WAS_COMPLETED" = 1 ] \
       && [ "$RUNTIME_ORIGINAL_SSID_WPA_TEXT" != "$LIVE_SSID_WPA_TEXT" ]; then
        echo "Error: selected network does not match the associated runtime profile" >&2
        return 1
    fi
    RUNTIME_ORIGINAL_LIVE_PSK=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" psk 2>/dev/null) || return 1
    RUNTIME_ORIGINAL_GLOBAL_FREQ=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get freq_list 2>/dev/null) || return 1
    RUNTIME_ORIGINAL_NETWORK_FREQ=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
        get_network "$LIVE_NETWORK_ID" freq_list 2>/dev/null) || return 1
    [ "$RUNTIME_ORIGINAL_GLOBAL_FREQ" != FAIL ] || RUNTIME_ORIGINAL_GLOBAL_FREQ=""
    [ "$RUNTIME_ORIGINAL_NETWORK_FREQ" != FAIL ] || RUNTIME_ORIGINAL_NETWORK_FREQ=""
    RUNTIME_ORIGINAL_PROOF_FREQS=$RUNTIME_ORIGINAL_NETWORK_FREQ

    if [ -e "$RUNTIME_STAGE" ] || [ -L "$RUNTIME_STAGE" ]; then
        runtime_switch_stage_metadata_ok "$RUNTIME_STAGE" || {
            echo "Error: staged runtime credential is unsafe" >&2
            return 1
        }
        [ "$RUNTIME_ORIGINAL_LIVE_PSK" != "*" ] && [ "$RUNTIME_ORIGINAL_LIVE_PSK" != FAIL ] \
            && [ -n "$RUNTIME_ORIGINAL_LIVE_PSK" ] || {
            echo "Error: current runtime credential cannot be captured for rollback" >&2
            return 1
        }
        staged_psk=$(<"$RUNTIME_STAGE")
        psk_len=$(wifi_wpa_child_call byte_len "$staged_psk") || {
            return 1;
        }
        if [ "$psk_len" -lt 8 ] || [ "$psk_len" -gt 63 ]; then
            return 1
        fi
        staged_psk_present=1
    fi
    RUNTIME_PSK_CHANGED=$staged_psk_present
    [ "$SET_FREQ" = 0 ] || RUNTIME_FREQ_CHANGED=1

    attempt_deadline=$(runtime_switch_poll_deadline "$CONNECT_TIMEOUT" \
        "$((CONNECT_ROLLBACK_TIMEOUT * 1000))") || {
        return 8
    }
    runtime_no_save_cancel_raw_commit || return 1
    # mv may rename the stage before its child fails or a signal is handled.
    # Own cleanup before publishing the active name, not just before ctrl writes.
    trap 'runtime_no_save_signal_exit 129' HUP
    trap 'runtime_no_save_signal_exit 130' INT
    trap 'runtime_no_save_signal_exit 143' TERM
    CONNECT_SLOT_SIGNAL_EXIT=runtime_no_save_signal_exit
    if [ "$staged_psk_present" = 1 ]; then
        if ! wifi_wpa_run_child mv -f "$RUNTIME_STAGE" "$RUNTIME_ACTIVE_STAGE" \
           || ! runtime_switch_stage_metadata_ok "$RUNTIME_ACTIVE_STAGE"; then
            runtime_no_save_cleanup_stage \
                || echo "Error: runtime-only credential cleanup is incomplete" >&2
            return 1
        fi
    fi
    WIFI_WPA_DEADLINE_MS=$attempt_deadline
    if ! wpa_cli_ok "$IFACE" disconnect \
       || ! wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" ssid "$SSID_CONF_VALUE"; then
        runtime_no_save_fail 7
        return $?
    fi
    if [ "$RUNTIME_PSK_CHANGED" = 1 ] \
       && ! wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" psk "\"$staged_psk\""; then
        runtime_no_save_fail 7
        return $?
    fi
    if [ "$RUNTIME_FREQ_CHANGED" = 1 ] \
       && { ! wpa_cli_ok "$IFACE" set freq_list "$FREQ_STR" \
            || ! wpa_cli_ok "$IFACE" set_network "$LIVE_NETWORK_ID" freq_list "$FREQ_STR"; }; then
        runtime_no_save_fail 7
        return $?
    fi
    if ! connect_event_monitor_arm || ! wpa_cli_ok "$IFACE" reassociate; then
        runtime_no_save_fail 7
        return $?
    fi
    if ! runtime_switch_wait_exact "$TARGET_SSID_WPA_TEXT" "$LIVE_NETWORK_ID" \
        "$FREQ_STR" "$attempt_deadline"; then
        runtime_no_save_fail 8
        return $?
    fi
    if ! runtime_no_save_cleanup_stage; then
        runtime_no_save_fail 1
        return $?
    fi
    trap - HUP INT TERM
    ftpcmd_trace_log association_verified "path=runtime-only id=$RUNTIME_POLL_ID"
    echo "associated by runtime-only: ssid=\"$RUNTIME_POLL_SSID\" freq=$RUNTIME_POLL_FREQ id=$RUNTIME_POLL_ID"
    return 0
}

# A switch whose target is not in the last scan used to RECONFIGURE, which
# disconnects first and then scans while the link is down (~0.5 s on the
# board). Scanning for the target while still connected (~270 ms for 4
# channels) overlaps with the rest of the connect preparation, and the cache
# path then needs only the association (#399). Only FTP switches that can take
# the cache path start one; the scan-transition lock the connect holds keeps
# bgscan and roaming scans out. The integer cap also suits BusyBox timeout.
CONNECT_PRESCAN_PID=""
CONNECT_PRESCAN_RC=none
CONNECT_TARGET_RECENT=""
connect_prescan_start() {
    local common freqs cap
    [ "$#" -eq 1 ] && [ "$APPLY_STORED_CONF" = "1" ] && [ "$CONNECT_FALLBACK_ENABLED" != 1 ] \
        && [ "${FTPCMD_RUNTIME_PSK:-0}" != 1 ] \
        && [ "$PRE_WPA_STATE" = "COMPLETED" ] && [ -n "$LIVE_NETWORK_ID" ] \
        && [ "$TARGET_SSID_WPA_TEXT" != "$LIVE_SSID_WPA_TEXT" ] \
        && [ ! -e "$WIFI_RUN_DIR/${IFACE}.credential-pending" ] && [ -f "$CONF" ] \
        || return 0
    common=$(wifi_wpa_child_call wifi_wpa_conf_common_freqs "$CONF") || return 0
    read -r -a freqs <<< "$common"
    [ "${#freqs[@]}" -gt 0 ] || return 0
    if connect_cache_target_recent; then
        CONNECT_TARGET_RECENT=1
        return 0
    fi
    cap=$(((${#freqs[@]} * 150 + 300 + 999) / 1000))
    ( wifi_wpa_child_exec timeout -k 1 "$cap" iw "$IFACE" scan freq "${freqs[@]}" ssid "$1" ) \
        >/dev/null 2>&1 &
    CONNECT_PRESCAN_PID=$!
}

# The supplicant must not scan or associate while the background scan runs.
connect_prescan_wait() {
    [ -n "$CONNECT_PRESCAN_PID" ] || return 0
    CONNECT_PRESCAN_RC=0
    wait "$CONNECT_PRESCAN_PID" || CONNECT_PRESCAN_RC=$?
    CONNECT_PRESCAN_PID=""
}

connect_prescan_stop() {
    [ -n "${CONNECT_PRESCAN_PID:-}" ] || return 0
    kill -TERM "$CONNECT_PRESCAN_PID" 2>/dev/null || :
    wait "$CONNECT_PRESCAN_PID" 2>/dev/null || :
    CONNECT_PRESCAN_PID=""
}

# ----- radio staged-apply helpers -----
# mode/bw는 /tmp(휘발)에 stage하고 radio-apply 성공 시에만 JSON에 commit한다.
# 미커밋 stage는 재부팅 시 자동 소멸 (mcstier 마커와 동일한 /tmp 관례) —
# 검증 안 된 설정이 부팅 재적용 경로에 들어가 기기가 고립되는 것을 방지.
radio_pending_path() {
    echo "${WIFI_RADIO_PENDING_DIR}/.radio_pending_${1}.${2}"
}

radio_stage_set() { # $1 iface, $2 key, $3 value
    local f
    f="$(radio_pending_path "$1" "$2")"
    printf '%s\n' "$3" > "${f}.tmp" && mv "${f}.tmp" "$f"
}

radio_stage_get() { # $1 iface, $2 key → stdout (없으면 빈값)
    cat "$(radio_pending_path "$1" "$2")" 2>/dev/null
}

# radio-apply 실패 시 적용 전 스냅샷으로 라이브 설정 복원 + 재연결 (best-effort).
# SNAP_* 전역은 radio-apply가 disconnect 전에 GET으로 채운다.
# 스냅샷이 비었거나 복원 호출이 실패하면 부분 롤백 — logger로 추적 가능하게 남긴다.
# HE cap(11axcfg 5 GHz 레코드)은 SNAP_HE 가 있을 때(mlan0·11ax) 적용 전 레코드 전체를
# 그대로 SET 해 되돌린다 — B2 만 되돌리면 실패한 적용이 남긴 다른 바이트가 남는다. SET 뒤 다시
# GET 해 B2·HE-MCS 맵이 스냅샷과 다르면 복원 실패, GET 을 못 읽으면 확인 불가로 경고한다(#510).
rollback_radio_live() { # $1 iface
    local he_rc band_out
    wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] radio-apply: rolling back to pre-apply settings"
    echo "rolling back to pre-apply settings..." >&2
    # bandcfg 는 mode 경로(APPLY_MODE)만 바꾼다. bw-only 는 바꾸지 않았으니 되돌리지 않는다 — 연결 중
    # bandcfg SET 은 드라이버가 거부해(moal woal_setget_priv_bandcfg -EOPNOTSUPP) 거짓 경고만 남았다(#516).
    if [ -z "${APPLY_MODE:-}" ]; then
        :
    elif [ -n "${SNAP_BAND:-}" ]; then
        if ! band_out=$(wifi_wpa_run_child mlanutl "$1" bandcfg "$SNAP_BAND" 2>&1); then
            band_out=$(printf '%s' "$band_out" | tr -s '\n' ' ')
            wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: bandcfg $SNAP_BAND restore failed${band_out:+: $band_out}"
        fi
    else
        wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: SNAP_BAND empty — bandcfg not restored"
    fi
    if [ -n "${SNAP_HT_BG:-}" ] && [ -n "${SNAP_HT_A:-}" ]; then
        # A && B || C: BG 복원(A) 실패 시 B 건너뛰고 C(logger), 또는 A 성공+B 실패 시 C.
        # 즉 두 밴드 중 하나라도 복원 실패하면 경고 — 의도된 동작.
        wifi_wpa_run_child mlanutl "$1" htcapinfo "$SNAP_HT_BG" 1 >/dev/null 2>&1 && \
        wifi_wpa_run_child mlanutl "$1" htcapinfo "$SNAP_HT_A" 2 >/dev/null 2>&1 || \
            wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: htcapinfo restore failed"
    else
        wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: htcapinfo snapshot incomplete (BG=${SNAP_HT_BG:-none} A=${SNAP_HT_A:-none}) — not restored"
    fi
    if [ -n "${SNAP_VHTBW:-}" ] && [ -n "${SNAP_VHTCAP:-}" ]; then
        wifi_wpa_run_child mlanutl "$1" vhtcfg 2 2 "$SNAP_VHTBW" "$SNAP_VHTCAP" >/dev/null 2>&1 || \
            wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: vhtcfg restore failed"
    else
        wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: vht snapshot incomplete — vhtcfg not restored"
    fi
    if [ -n "${SNAP_HE:-}" ]; then
        he_rc=0
        wifi_wpa_run_child_call wifi_he_cap_restore "$1" "$SNAP_HE" >/dev/null 2>&1 || he_rc=$?
        case "$he_rc" in
            0) ;;
            2) wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: 11axcfg (HE capability) restore unverified - GET unreadable after SET" ;;
            *) wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: 11axcfg (HE capability) restore failed" ;;
        esac
    fi
    if [ -n "${SNAP_HTTX:-}" ]; then
        wifi_wpa_run_child_call wifi_httx_restore "$1" "$SNAP_HTTX" >/dev/null 2>&1 || \
            wifi_wpa_run_child logger -p local0.warning "[$tag:$LINENO] [$1] rollback: httxcfg (TX 20/40) restore failed"
    fi
    # reassociate가 reconnect보다 부드럽고 cap 변경 반영이 확실 (실기 검증)
    wifi_wpa_run_child wpa_cli -i "$1" reassociate >/dev/null 2>&1 || wifi_wpa_run_child wpa_cli -i "$1" reconnect >/dev/null 2>&1
}

# radio-apply bw-only: 결합이 진행 중(인증~그룹 키)이면 끝날 때까지 기다린다. 진행 중이던 결합이
# 옛 능력으로 끝나 arm 뒤 CONNECTED 로 잘못 인정되지 않게 한다(#513). $2 = 마감(단조 ms).
# 0 = 진행 중 아님, 1 = 마감까지 진행 중. 한 번이라도 기다렸으면 RADIO_SETTLE_WAITED=1.
radio_apply_wait_settled() { # $1 iface, $2 deadline_ms
    local st
    RADIO_SETTLE_WAITED=""
    while :; do
        st=$(WIFI_WPA_DEADLINE_MS="$2" wifi_wpa_child_exec wpa_cli -i "$1" status 2>/dev/null | sed -n 's/^wpa_state=//p')
        case "$st" in
            AUTHENTICATING|ASSOCIATING|ASSOCIATED|4WAY_HANDSHAKE|GROUP_HANDSHAKE) ;;
            '')
                # 빈 응답은 마감에 잘렸을 수 있다(남은 시간 0 이하면 124, 아니면 timeout 이 자름).
                # 마감이 지났으면 '진행 중 아님'으로 보지 않고 1 — 진행 중이던 결합 위에 능력을 바꾸지 않는다(A-R1-001).
                [ "$(wifi_wpa_monotonic_ms)" -lt "$2" ] || return 1
                return 0 ;;
            *) return 0 ;;
        esac
        RADIO_SETTLE_WAITED=1
        wifi_wpa_run_child sleep 0.1
        [ "$(wifi_wpa_monotonic_ms)" -lt "$2" ] || return 1
    done
}

# radio-apply: 새 결합이 확인되지 않았을 때의 원인 힌트. 현재 freq 가 네트워크·전역 freq_list 밖이면
# wpa_supplicant 는 그 BSS 로 다시 붙지 않는다('skip - frequency not allowed', 2026-11-28 실측).
# stdout = 한 줄(해당 없으면 빈값).
radio_apply_freq_hint() { # $1 iface, $2 network id, $3 current freq
    local net_list global_list list
    case "$3" in ''|*[!0-9]*) return 0 ;; esac
    net_list=""
    case "$2" in
        ''|*[!0-9]*) ;;
        *) net_list=$(wifi_wpa_child_close; wpa_cli -i "$1" get_network "$2" freq_list 2>/dev/null) ;;
    esac
    global_list=$(wifi_wpa_child_close; wpa_cli -i "$1" dump 2>/dev/null | sed -n 's/^freq_list=//p' | head -1)
    for list in "$net_list" "$global_list"; do
        case "$list" in ''|FAIL*) continue ;; esac
        case " $list " in
            *" $3 "*) ;;
            *) printf 'current freq %s is outside freq_list (%s)' "$3" "$list"; return 0 ;;
        esac
    done
}
# ------------------------------------

# .{iface}.radio.{mode,bw}를 단일 jq 호출로 원자 commit (빈 인자는 생략).
# 두 키를 별도 호출로 쓰면 첫 키만 기록되고 둘째가 실패하는 부분 커밋
# 윈도우가 생기므로 한 번에 기록한다.
update_json_radio() {
    local iface="$1" mode="$2" bw="$3" tmp filter own_json_lock=0 lock_rc
    [ -z "$mode" ] && [ -z "$bw" ] && return 0
    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
        return 1
    fi
    if ! command -v jq >/dev/null 2>&1; then
        echo "Error: jq not installed" >&2
        return 1
    fi
    # radio-apply already owns FD8 before reading/applying settings. Other
    # direct callers acquire the same lock here before their JSON read.
    if [ "${RADIO_JSON_LOCKED:-0}" != 1 ]; then
        wifi_radio_json_lock_acquire
        lock_rc=$?
        if [ "$lock_rc" -ne 0 ]; then
            exec 8>&-
            echo "Error: $(wifi_radio_json_lock_failure "$lock_rc")" >&2
            return 1
        fi
        own_json_lock=1
    fi
    filter="."
    [ -n "$mode" ] && filter="$filter | .[\$i].radio.mode = \$m"
    if [ "$bw" = "__del__" ]; then
        filter="$filter | del(.[\$i].radio.bw)"   # bw default → committed 제거(AP 따라)
    elif [ -n "$bw" ]; then
        filter="$filter | .[\$i].radio.bw = \$b"
    fi
    # 고정 .tmp 대신 고유 tmp — 동시 호출(wifi 0 ... + wifi 1 ...) 시 파손 방지.
    # EXIT trap은 22행의 글로벌 sync trap을 덮어쓰므로 RETURN trap 사용
    # (apply_sed_update와 동일 패턴).
    trap 'wifi_wpa_run_child rm -f "${tmp:-}"; if [ "$own_json_lock" = 1 ]; then exec 8>&-; fi' RETURN
    tmp="$(wifi_wpa_child_call safe_tmp_for "$WIFI_INIT_CONF_JSON")" || return 1
    if wifi_wpa_run_child jq --arg i "$iface" --arg m "$mode" --arg b "$bw" "$filter" \
        "$WIFI_INIT_CONF_JSON" > "$tmp"; then
        # 실패하면 위 RETURN trap 이 tmp 를 지우고 잠금을 푼다(아래 mv 실패와 같은 경로).
        if ! wifi_wpa_run_child_call wifi_json_object_ok "$tmp"; then
            echo "Error: ${iface}.radio not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            return 1
        fi
        wifi_wpa_run_child chmod 0644 "$tmp" 2>/dev/null
        if ! wifi_wpa_run_child mv "$tmp" "$WIFI_INIT_CONF_JSON"; then
            return 1
        fi
        wifi_wpa_run_child sync "$WIFI_INIT_CONF_JSON" 2>/dev/null || wifi_wpa_run_child sync
        trap - RETURN
        [ "$own_json_lock" != 1 ] || exec 8>&-
    else
        wifi_wpa_run_child rm -f "$tmp"
        trap - RETURN
        [ "$own_json_lock" != 1 ] || exec 8>&-
        echo "Error: JSON radio commit failed for ${iface} (mode=${mode:-keep} bw=${bw:-keep})" >&2
        return 1
    fi
}
# ------------------------------------

txpwr_runtime_usage() {
    echo "       wifi {0|1|mlan0|mlan1} txpwr set <dBm> [--current|legacy|ht|vht|he|all] : runtime only"
    echo "         wifi 0 txpwr set 10             # 현재 링크 PHY 그룹에 10 dBm 요청 (기본값)"
    echo "         wifi 0 txpwr set 10 --current   # 위와 동일"
    echo "         wifi 0 txpwr set 10 he          # HE 그룹 전체에 10 dBm 요청"
    echo "         wifi 0 txpwr status             # 현재 링크 및 송신 출력 상태 조회"
    echo "         wifi 0 txpwr auto               # 펌웨어 자동 출력으로 복원"
}

txpwr_runtime() {
    local helper=/usr/local/scripts/txpower_family_set.sh
    [ -x "$SCRIPT_DIR/txpower_family_set.sh" ] && helper="$SCRIPT_DIR/txpower_family_set.sh"

    if [[ "$1" == set && $# == 2 ]]; then
        set -- "$@" --current
    fi

    # Keep helper options out of the PHY argument. A set starts with a reset.
    if [[ "$IFACE" != mlan[01] ]]; then
        echo "Error: txpwr requires mlan0 or mlan1" >&2
        return 1
    elif [[ "$1" == set && $# == 3 && "$2" =~ ^-?[0-9]+$ &&
            "$3" =~ ^(--current|legacy|ht|vht|he|all)$ ]]; then
        set -- -p "$2" "$3"
    elif [[ $# == 1 && ( "$1" == status || "$1" == auto ) ]]; then
        set -- "--$1"
    else
        txpwr_runtime_usage >&2
        return 1
    fi
    wifi_wpa_run_child "$helper" -i "$IFACE" "$@"
}

usage_text() {
    echo "Usage: wifi {0|1|2|mlan0|mlan1|eth0} {start|up|stop|down|restart|status} : runtime"
    echo "         start/up: active=no-op (scan/association unchanged, exit 0); inactive=quiesce+start+COMPLETED (6=busy 7=start 8=assoc-timeout)"
    echo "       wifi {0|1|2|mlan0|mlan1|eth0} info : show current configuration and status"
    echo "       wifi {0|1|2|mlan0|mlan1|eth0} ip {address/netmask|0} : persist (0=Address 삭제, netmask 생략 시 /24)"
    echo "       wifi [0|1|2|mlan0|mlan1|eth0] net apply : runtime — 저장된 .network 변경 반영(저장만 해 둔 다른 iface 변경도 함께). iface 지정 시 그 링크는 변경이 없어도 reconfigure; systemd<244면 전체 재시작 폴백"
    echo "       wifi net restart : runtime (systemctl restart systemd-networkd — 전체 networkd 관리 인터페이스 일시 중단; 실패 시 exit 1)"
    echo "       wifi [0|1|2|mlan0|mlan1|eth0] net status : persist(.network) vs runtime 주소/게이트웨이 대조, iface 없으면 전체 (읽기 전용)"
    echo "       wifi ip apply : deprecated → wifi net restart 와 동일 (별칭 유지)"
    echo "       wifi {0|1|2|mlan0|mlan1|eth0} gt {address|0} : persist (0=Gateway 삭제, netmask 없는 순수 주소)"
    echo "       wifi {0|1|2|mlan0|mlan1|eth0} mac {0|1|base|target} {mac_address} : persist"
    echo "       wifi {2|eth0} mac find [2..10] | find {0|ip} [IP] | find {1|link} [1..10] : eth0 에 직결된 유선 장치 MAC 찾기 (옵션 없음=듣기 기본 3초, ip=ARP(대상: IP → wbridge.eth_client_ip), link=eth0 1초 재연결 후 기본 10초 관찰·경로 복원; 등록은 mac target, 0=있음 1=없음 2=인자 오류 3=링크 down 4=오류)"
    echo "       wifi {0|1|mlan0|mlan1} br {up|down|start|stop|restart} : runtime"
    echo "       wifi {0|1|mlan0|mlan1} br status : peer_route/hairpin/브릿지 설정·런타임·정합성 진단 (읽기 전용)"
    echo "       wifi {0|1|mlan0|mlan1} br profile {mlan0-ip|hairpin|dual|peer-route|eth0-ip} [apply] : 연계 설정 묶음 조회/적용 (dry-run 기본)"
    echo "       wifi {0|1|mlan0|mlan1} br factory-profile [show|eth0-ip|peer-route] [apply] : 공장 초기화 토폴로지 조회/설정 (dry-run 기본)"
    echo "       wifi {0|1|mlan0|mlan1} br route {find [<subnet>]|set <ip>|auto [<subnet>]} : eth 지연연결 후 peer host route 탐색/등록"
    echo "       wifi {0|1|mlan0|mlan1} br {moal|pcap|tpacket} : wbridge engine+bridge_iface persist"
    echo "       wifi {0|1|mlan0|mlan1} br txq [64..10000] : moal STA 브리지 무선 송신 큐 길이 조회/설정 (persist+runtime)"
    echo "       wifi {0|1|mlan0|mlan1} txpwr {0|1|2|3|no|default|low|test|*.conf} : persist+runtime"
    txpwr_runtime_usage
    echo "       wifi {0|1|mlan0|mlan1} config {conf} {value} : persist"
    echo "       wifi {0|1|mlan0|mlan1} spoof {0|1|dynamic|static} : persist (브리지 iface 면 wbridge.mac_mode 도 함께, static=지금 eth0 에 보이는 유선 장치 MAC(mac find 듣기와 같은 3초 관찰, 후보가 하나일 때만) 고정, 다음 부팅 적용)"
    echo "       wifi {0|1|mlan0|mlan1} standard {n|ac|ax|4|5|6} : persist (mlan1은 ax 불가)"
    echo "       wifi {0|1|mlan0|mlan1} cal {0|1|2|none|WlanCalData_ext.conf|*} : persist (인터페이스별)"
    echo "       wifi {0|1|mlan0|mlan1} log {cp [dir]|compress} : 로그 복사/압축(현재 디렉터리)"
    echo "       wifi {0|1|mlan0|mlan1} log extract <start> <end> [dir] : 시간 범위 로그 추출(HH:MM[:SS]는 당일, 전체 날짜·시간은 따옴표 사용)"
    echo "       wifi {0|1|mlan0|mlan1} log reset : iface 로그 truncate (rsyslog HUP). 통계 누적 초기화는 stat reset"
    echo "       wifi {0|1|mlan0|mlan1} ssid {id} : persist"
    echo "       wifi {0|1|mlan0|mlan1} psk {password} : persist"
    echo "       wifi {0|1|mlan0|mlan1} key {0|1|NONE|WPA-PSK|SAE|OWE|FT-PSK|WPA-EAP|...} : persist (wpa_supplicant 인식 토큰만; 공백구분 다중 지정 가능)"
    echo "       wifi {0|1|mlan0|mlan1} freq {freq_list|channel_list} : persist"
    echo "       wifi {0|1|mlan0|mlan1} connectraw <ssid> : 빠른 SSID 전환 요청(기존 PSK), 연결 성공 시 비동기 SSID 저장"
    echo "       wifi {0|1|mlan0|mlan1} connect [--save|--no-save] [--] [ssid [freq_list|channel_list]] : 기본은 저장 후 연결; --no-save는 runtime만 변경"
    echo "       wifi {0|1|mlan0|mlan1} scan [--ssid <ssid>] [freq_list|channel_list|2G|5G] : runtime (--ssid permits full-band scan without a frequency list)"
    echo "       wifi {0|1|mlan0|mlan1} mscan {get|[--ssid <ssid>] [channel_list|2G|5G]} : runtime (setuserscan/getscantable; 채널을 안 주면 전체 스캔)"
    echo "         국가 설정이 막은 채널은 전체 스캔에서 빠진다. 번호로 지정해도 돌지 않는 채널이 있으니 출력 끝의 채널 통계로 확인한다"
    echo "         AP 에 연결된 채로 여러 채널을 돌면 통신이 약 3초 끊긴다. 통신 중이면 scan --ssid 를 쓴다"
    echo "       wifi {0|1|mlan0|mlan1} roam [0|1..N] : same-SSID BSS 전환 (0=auto best, N=Nth AP, RSSI order)"
    echo "       wifi {0|1|mlan0|mlan1} roam th [2G|5G] [rssi] : 로밍 RSSI 임계값 표시/설정 (persist, SIGHUP 무재시작 반영)"
    echo "       wifi {0|1|mlan0|mlan1} roam diff [dB] : 후보 AP 최소 RSSI 이득 표시/설정 (persist, SIGHUP 무재시작 반영)"
    echo "       wifi {0|1|mlan0|mlan1} roam gate [on|off] : good-signal 리셋 게이트 표시/설정 (delta=2dB, grace=40s 고정)"
    echo "       wifi {0|1|mlan0|mlan1} stat reset [mac] : reset stat accumulation of all APs on this iface, or of one AP (MAC, any case); applied at the next connected cycle"
    echo "       wifi {0|1|mlan0|mlan1} stat interval {seconds} : set stat reset interval (persist)"
    echo "       wifi {0|1|mlan0|mlan1} mon [c|compact] [interval] [--summary-lines N] [--roam-display N]"
    echo "       wifi {0|1|mlan0|mlan1} mon c help : compact 화면의 업스트림 지표·장애 판독 도움말(오프라인)"
    echo "       wifi {0|1|mlan0|mlan1} mcs [on|off|reset|ht <7|15> vht <7|8|9> he <7|9|11>] : persist (다음 부팅의 연결 전 적용)"
    echo "       wifi {0|1|mlan0|mlan1} nss [1|2|0xHHHH|on|off] [--force] : 인자 없으면 조회(JSON antcfgnss, live user_htstream, 실효 TX NSS 상한), 그 밖은 persist(다음 wifi_init 시작의 association 전 적용, imx93 전용, 0xHHHH 는 니블마다 1..2)"
    echo "       wifi {0|1|mlan0|mlan1} antcfg [<tx> [<rx>]|on|off] [--force] : 인자 없으면 조회(JSON antcfg, live antcfg GET), 그 밖은 persist(imx93 부팅 게이트 대상 키는 --force 필요)"
    echo "       wifi {0|1|mlan0|mlan1} rate [<mode> <low> <high> <interval_ms>] : configured/live 조회 또는 다음 부팅값 persist"
    echo "       wifi {0|1|mlan0|mlan1} mode [b|g|a|n|ac|ax] : stage (radio-apply 성공 시 persist, mlan1은 ax 불가)"
    echo "       wifi {0|1|mlan0|mlan1} bw [20|40|80|auto|default] : stage (radio-apply 성공 시 persist; default=AP 따라)"
    echo "       wifi {0|1|mlan0|mlan1} radio-apply [timeout_s] : runtime (새 결합 확인 시 commit, 실패 시 라이브 롤백+재연결; timeout_s = 재결합 요청 뒤 실제 시간, 기본 15)"
    echo "         radio-apply exit: 0=ok 2=usage 3=env 4=bandcfg 5=htcapinfo 6=vhtcfg 7=wpa_cli 8=assoc-timeout/no-new-assoc 9=json/commit 11=b/g+5G-freq 12=11axcfg"
    echo "       wifi {0|1|mlan0|mlan1} radio-discard : staged mode/bw 변경 취소"
    echo "       wifi txpwr {0|1|2|3|no|default|low|test|*.conf} : persist"
    echo "       wifi cal {0|1|2|None|WlanCalData_ext.conf|WlanCalData_ext_RD.conf|*} : persist"
    echo "       wifi mfg {0|1|off|on} : persist (재부팅해야 적용)"
    echo "       wifi ant {0|1|internal|external} : runtime"
    echo "       wifi set {fem|azure} : apply preset configuration profile"
    echo "       wifi stand {n|ac|ax|4|5|6} : persist"
    echo "       wifi log dump [all|today] : all(기본) /var/log/cantops 전체(backup/·예전 묶음 제외), today 오늘 레코드만 압축(현재 디렉터리)"
    echo "       wifi log clear [today|all] : 대상 로그(logrotate.rsyslog cantops 항목+전역 ping.log) 비움, all 은 회전본·압축본도 삭제"
    echo "       wifi log reset : 전체 로그 초기화(clear all + journald 날짜별 스냅샷·err 삭제, 상태 파일·커서 유지)"
    echo "       wifi log system {start|stop|restart|status|enable|disable} : 시스템 로거 그룹 제어"
    echo "       wifi {0|1|2|mlan0|mlan1|eth0} log {start|stop|restart|status|enable|disable} : iface 로거 그룹 제어"
    echo "       wifi backup : 로그·설정 백업(/var/log/cantops/backup)"
    echo "       wifi help : 이 도움말"
}

usage() {
    usage_text
    exit 1
}

# 도움말에서 그 명령의 줄과 이어지는 설명 줄만 찍는다. 인터페이스가 앞에 오는 형식과 전역 형식을 모두 찾는다.
usage_lines() {
    case "$1" in ''|*[!a-z-]*) return 0 ;; esac
    usage_text | awk -v cmd="$1" '
        { line = $0; sub(/^Usage:/, "", line); sub(/^ +/, "", line) }
        line ~ /^wifi / {
            split(line, w, " ")
            word = (w[2] ~ /^([[{]|[0-2]$)/) ? w[3] : w[2]
            gsub(/[][{}]/, "", word)
            show = index("|" word "|", "|" cmd "|") > 0
        }
        show { print }
    '
}

# 틀린 말과 그 명령의 도움말만 표준 오류로 알리고 1 로 끝난다(#650). 전체 도움말은 `wifi help` 가 낸다.
# $1=틀린 점 $2=명령
usage_error() {
    echo "Error: $1" >&2
    usage_lines "${2:-}" >&2
    echo "Run 'wifi help' to see every command." >&2
    exit 1
}

# $1=명령 $2=받은 값(없으면 빈 문자열)
usage_bad_value() {
    if [ -n "${2:-}" ]; then usage_error "invalid value '$2' for '$1'" "$1"; fi
    usage_error "missing value for '$1'" "$1"
}

# 저장만 한 설정이 언제 적용되는지 알린다(#650). 표준 출력은 Web UI 와 스크립트가 읽을 수 있어 쓰지 않는다.
note_apply() {
    echo "Apply: $1" >&2
}

# 부팅이 인터페이스를 켜는지. 판정 함수와 기본값은 fwcfg_note_disabled_iface 와 같다. $1=iface
note_iface_enabled() {
    local default=false
    wifi_init_conf_status "$WIFI_INIT_CONF_JSON" || default=true
    [ "$(wifi_init_get_iface_enabled "$1" "$default")" = true ]
}

# wpa_supplicant 설정. 부팅은 두 키가 모두 켜져 있을 때만 supplicant 를 시작한다(wifi_init.sh, wifi_apply_enabled.sh).
# $1=로밍 데몬이 새 값을 먼저 쓰는 경우의 설명(wifi_roam.py reload_supplicant_conf_if_changed). 없으면 빈 문자열
note_wpa_apply() {
    local key=".$IFACE.wpa_supplicant.enabled" value="" off=""
    note_iface_enabled "$IFACE" || off=".$IFACE.enabled"
    if wifi_init_json_key_exists "$WIFI_INIT_CONF_JSON" "$key"; then
        value=$(wifi_init_json_read_raw "$WIFI_INIT_CONF_JSON" "$key") || value=""
    fi
    [ "$(wifi_init_normalize_bool "$value" true)" = true ] || off="${off:+$off and }$key"
    if [ -z "$off" ]; then
        note_apply "'wifi $NUM restart' or reboot.${1:+ $1}"
    else
        note_apply "'wifi $NUM restart', or reboot after setting $off to true.${1:+ $1}"
    fi
}

# 인터페이스 CAL·STANDARD. 부팅은 mlan0·mlan1 의 값만 읽는다(wifi_init.sh apply_mod_para_from_json).
note_iface_radio_apply() {
    case "$IFACE" in
        mlan0|mlan1) note_apply "reboot." ;;
        *) echo "Note: $IFACE is not a wireless interface, so this value is not used." >&2 ;;
    esac
}

# 전역 값은 인터페이스에 자기 값이 없을 때만 부팅에 쓰인다(wifi_init.sh, wifi_radio_setup_lib.sh).
# 송신 출력은 꺼진 인터페이스에 넣지 않는다(apply_iface_txpwrlimit).
# 인자는 (설정 키, 인터페이스 값을 바꾸는 명령)의 반복. 쓰는 인터페이스가 하나라도 있으면 적용 시점도 알린다.
note_global_apply() {
    local num own used=0 kept=""
    while [ $# -ge 2 ]; do
        for num in 0 1; do
            if [ "$1" = TXPWRLIMIT_PATH ] && ! note_iface_enabled "mlan$num"; then continue; fi
            own=$(jq -r --arg i "mlan$num" --arg k "$1" '.[$i][$k] // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null) || own=""
            if [ -z "$own" ]; then
                used=1
            else
                kept="${kept}Note: mlan$num keeps its own $1=$own. To change it: wifi $num $2 <value>"$'\n'
            fi
        done
        shift 2
    done
    if [ "$used" = 1 ]; then
        note_apply "reboot."
    elif [ -z "$kept" ]; then
        note_apply "reboot after mlan0 or mlan1 is enabled."
    fi
    printf '%s' "$kept" >&2
}

# base MAC 은 브리지 인터페이스에서 dynamic(유선 장치 MAC)이나 static(target)이 정해지지 않을 때만 쓰인다
# (wifi_init.sh resolve_mac). $1=iface
note_base_mac_apply() {
    local mode=""
    if [ "$(wifi_mac_bridge_iface)" = "$1" ] && wifi_mac_bridge_active "$1"; then mode=$(wifi_mac_mode) || mode=""; fi
    if [ "$mode" = static ] && [ -z "$(jq -r --arg i "$1" '.mac[$i].target // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null)" ]; then
        mode=""
    fi
    case "$mode" in
        dynamic) note_apply "reboot. mac_mode=dynamic uses the wired device MAC; base is only the fallback." ;;
        static) note_apply "reboot. mac_mode=static uses target; base is only the fallback." ;;
        *) note_apply "reboot." ;;
    esac
}

# === wifi log 대상 로그(#462) ===
# 대상 = logrotate.rsyslog 의 /var/log/cantops/ 항목(글롭 포함) + 전역 ping.log.
# 목록의 정본은 logrotate 설정이다. 새 로그는 그 설정에만 등록하면 dump today·clear·reset 대상이 된다.
WIFI_LOG_CONF_PREFIX=/var/log/cantops/
WIFI_LOG_DATE_GLOB='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]'
# 회전본 접미사: 지금 형식(-YYYYMMDD-HHMMSS, #627)과 옛 형식(-YYYYMMDD).
WIFI_LOG_ROTATED_GLOBS=("$WIFI_LOG_DATE_GLOB-[0-9][0-9][0-9][0-9][0-9][0-9]" "$WIFI_LOG_DATE_GLOB")

# stdout: LOG_BASE 기준 상대 패턴 한 줄씩. 설정을 못 읽거나 cantops 항목이 없으면 1.
wifi_log_target_patterns() {
    local conf="${WIFI_LOGROTATE_CONF:-/etc/logrotate.d/logrotate.rsyslog}" found=""
    if [ ! -r "$conf" ]; then
        echo "Error: log targets unavailable: cannot read $conf" >&2
        return 1
    fi
    found=$(awk -v pfx="$WIFI_LOG_CONF_PREFIX" '
        {
            sub(/#.*/, "")
            gsub(/[{]/, " { ")
            gsub(/[}]/, " } ")
            n = split($0, w, /[ \t]+/)
            first = ""
            for (i = 1; i <= n; i++) if (w[i] != "") { first = w[i]; break }
            if (inscript) { if (first == "endscript") inscript = 0; next }
            if (depth > 0 && first ~ /^(postrotate|prerotate|firstaction|lastaction|preremove)$/) { inscript = 1; next }
            for (i = 1; i <= n; i++) {
                if (w[i] == "") continue
                if (w[i] == "{") { depth++; continue }
                if (w[i] == "}") { if (depth > 0) depth--; continue }
                if (depth > 0 || index(w[i], pfx) != 1) continue
                rel = substr(w[i], length(pfx) + 1)
                if (rel == "" || rel ~ /(^|\/)\.\.(\/|$)/ || seen[rel]++) continue
                print rel
            }
        }' "$conf")
    if [ -z "$found" ]; then
        echo "Error: log targets unavailable: no ${WIFI_LOG_CONF_PREFIX} entries in $conf" >&2
        return 1
    fi
    printf '%s\n' "$found"
    printf '%s\n' "$found" | grep -qx 'ping.log' || echo ping.log
}

# $@ = 상대 패턴. stdout: 그 패턴에 맞는 현재 로그 파일(일반 파일, 심볼릭 링크·회전본 제외).
wifi_log_current_files() {
    local p f g
    for p in "$@"; do
        while IFS= read -r f; do
            for g in "${WIFI_LOG_ROTATED_GLOBS[@]}"; do
                case "$f" in *-$g|*-$g.gz) continue 2 ;; esac
            done
            [ -f "$f" ] && [ ! -L "$f" ] && printf '%s\n' "$f"
        done < <(compgen -G "$LOG_BASE/$p" || true)
    done | awk '!seen[$0]++'
}

# $@ = 상대 패턴. stdout: 그 패턴의 회전본(두 이름 형식, .gz 포함). 현재 파일이 없어도 찾는다.
wifi_log_rotated_files() {
    local p f g
    for p in "$@"; do
        while IFS= read -r f; do
            [ -f "$f" ] && [ ! -L "$f" ] && printf '%s\n' "$f"
        done < <(for g in "${WIFI_LOG_ROTATED_GLOBS[@]}"; do
                     compgen -G "$LOG_BASE/$p-$g" || true
                     compgen -G "$LOG_BASE/$p-$g.gz" || true
                 done)
    done | awk '!seen[$0]++'
}

# fd 9 에 journald 스냅샷 잠금 파일을 열어 두고 부른다. stdout: 지운 날짜별 스냅샷 수.
# 스냅샷(journald_snapshot.sh)이 쓰는 중이면 10초까지 기다리고, 그래도 못 잡으면 1.
wifi_log_remove_snapshots() {
    local d n=0 rc=0
    if ! flock -w 10 9; then
        echo "Warning: journald snapshot lock busy — snapshots kept" >&2
        return 1
    fi
    for d in "$LOG_BASE"/journald/$WIFI_LOG_DATE_GLOB; do
        [ -d "$d" ] && [ ! -L "$d" ] || continue
        if rm -rf -- "$d"; then n=$((n + 1)); else echo "Warning: remove failed: ${d#"$LOG_BASE"/}" >&2; rc=1; fi
    done
    echo "$n"
    return "$rc"
}

# $1 = today|all|reset. 대상 로그의 현재 파일을 비우고, all·reset 은 회전본을, reset 은 journald
# 날짜별 스냅샷(스냅샷과 같은 잠금 아래)과 err/ 파일도 지운다. 상태 파일(json/, base_mac,
# .fake-hwclock.data, journald/.cursor*)은 건드리지 않는다. 순서: 비움 → 삭제 → rsyslog HUP.
wifi_log_clear() {
    local scope=$1 patterns f out rc=0 cleared=0 removed=0 snaps=0 errs=0 summary
    local lock="${WIFI_JOURNALD_LOCK:-/run/journald_snapshot.lock}"
    local -a pats=()
    patterns=$(wifi_log_target_patterns) || return 1
    mapfile -t pats <<< "$patterns"
    while IFS= read -r f; do
        if : > "$f"; then cleared=$((cleared + 1)); else echo "Warning: truncate failed: ${f#"$LOG_BASE"/}" >&2; rc=1; fi
    done < <(wifi_log_current_files "${pats[@]}")
    summary="Cleared $cleared log(s)"
    if [ "$scope" != today ]; then
        while IFS= read -r f; do
            if rm -f -- "$f"; then removed=$((removed + 1)); else echo "Warning: remove failed: ${f#"$LOG_BASE"/}" >&2; rc=1; fi
        done < <(wifi_log_rotated_files "${pats[@]}")
        summary="$summary, removed $removed rotated file(s)"
    fi
    if [ "$scope" = reset ]; then
        if [ -d "$LOG_BASE/journald" ]; then
            if out=$(wifi_log_remove_snapshots 9>"$lock"); then snaps=$out; else snaps=${out:-0}; rc=1; fi
        fi
        for f in "$LOG_BASE"/err/*; do
            [ -f "$f" ] && [ ! -L "$f" ] || continue
            if rm -f -- "$f"; then errs=$((errs + 1)); else echo "Warning: remove failed: ${f#"$LOG_BASE"/}" >&2; rc=1; fi
        done
        summary="$summary, removed $snaps journald snapshot(s), $errs err file(s)"
    fi
    if systemctl kill -s HUP rsyslog 2>/dev/null; then
        echo "$summary (rsyslog reopened, HUP)"
    else
        echo "$summary"
        echo "Warning: rsyslog HUP failed — rsyslog-owned logs may need manual reopen" >&2
    fi
    return "$rc"
}

# stdout: wifi_log_extract.py 경로. 설치본이 없으면 스크립트 옆 사본(개발 트리).
wifi_log_extract_script() {
    local script="${WIFI_LOG_EXTRACT_SCRIPT:-/usr/local/scripts/wifi_log_extract.py}"
    [ -f "$script" ] || script="$SCRIPT_DIR/wifi_log_extract.py"
    if [ ! -f "$script" ]; then
        echo "Error: wifi_log_extract.py not found" >&2
        return 1
    fi
    printf '%s\n' "$script"
}

# 오늘(보드 로컬 날짜) 레코드만 현재 디렉터리의 cantops_log_today_<시각>.tar.gz 로 묶는다.
# 대상 로그의 현재 파일·회전본과 오늘 journald 스냅샷을 넘기고, 어느 회전본을 읽을지는
# wifi_log_extract.py 가 이름 날짜·mtime 으로 정한다.
wifi_log_dump_today() {
    local patterns script today stamp ymd f
    local -a pats=() files=()
    patterns=$(wifi_log_target_patterns) || return 1
    mapfile -t pats <<< "$patterns"
    script=$(wifi_log_extract_script) || return 1
    read -r today stamp <<< "$(date '+%F %Y%m%d_%H%M%S')"
    case "$today" in
        [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
        *) echo "Error: cannot read today's date" >&2; return 1 ;;
    esac
    ymd=${today//-/}
    mapfile -t files < <(wifi_log_current_files "${pats[@]}"; wifi_log_rotated_files "${pats[@]}")
    for f in "$LOG_BASE/journald/$ymd/journal.log" "$LOG_BASE/journald/$ymd/journal.log.gz"; do
        [ -f "$f" ] && [ ! -L "$f" ] && files+=("$f")
    done
    python3 "$script" today-archive --base "$LOG_BASE" --date "$today" \
        --archive "$(pwd)/cantops_log_today_${stamp}.tar.gz" -- "${files[@]}"
}

# === 입력 검증 헬퍼 ===
# persist 계열 커맨드가 오타/범위오류 값을 conf에 그대로 쓰는 것을 막는 공용 어휘.
# 새 가드는 정규식을 재정의하지 말고 여기를 호출한다. 반환 0=유효.

# wpa_supplicant는 SSID/passphrase를 바이트 길이로 검사한다(os_strlen).
# ${#var}는 UTF-8 로케일에서 문자 수를 세어 바이트 수와 어긋나므로(한글 1자=3바이트)
# LC_ALL=C로 고정해 바이트로 센다. ssh가 LANG을 forward하면 같은 명령이 로케일에
# 따라 다르게 동작하는 것을 막는다.
byte_len() {
    local LC_ALL=C
    printf '%s' "${#1}"
}

is_valid_ipv4() {
    local ip="$1" o
    local -a octets
    [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    IFS='.' read -r -a octets <<< "$ip"
    for o in "${octets[@]}"; do
        # leading zero(010.011.1.1)를 거부한다 — systemd는 inet_pton으로 파싱하고
        # inet_pton은 leading zero octet을 거부하므로, 통과시키면 networkd가 그
        # 줄을 조용히 버려서 가드가 막으려던 바로 그 상태가 된다.
        [[ "$o" =~ ^(0|[1-9][0-9]{0,2})$ ]] || return 1
        [ "$o" -le 255 ] || return 1
    done
    return 0
}

# A.B.C.D/0-32 형식. Address=는 prefix 필수(호출부에서 기본 /24를 붙인다).
is_valid_ipv4_cidr() {
    local v="$1" addr prefix
    case "$v" in
        */*/*) return 1 ;;
        */*)   addr="${v%/*}"; prefix="${v#*/}" ;;
        *)     return 1 ;;
    esac
    is_valid_ipv4 "$addr" || return 1
    # prefix도 동일하게 leading zero 거부(/08) — 주소부와 규칙을 맞춘다.
    [[ "$prefix" =~ ^(0|[1-9][0-9]?)$ ]] || return 1
    [ "$prefix" -le 32 ] || return 1
    return 0
}

is_valid_mac() {
    local mac="${1,,}" first last_nibble
    [[ "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || return 1
    [ "$mac" != "00:00:00:00:00:00" ] || return 1
    [ "$mac" != "ff:ff:ff:ff:ff:ff" ] || return 1
    first="${mac%%:*}"
    last_nibble="${first:1:1}"
    case "$last_nibble" in
      0|2|4|6|8|a|c|e) return 0 ;;
      *) return 1 ;;
    esac
}

# iface 셀렉터(0|1|2|mlan0|mlan1|eth0) → 커널 iface 이름.
# 최상단 $1 해석과 같은 매핑이지만, net 커맨드는 옛 형식(`net apply <iface>`)의 $3도 받으므로
# 위치에 묶이지 않은 해석기가 따로 필요하다. 알 수 없으면 출력 없이 rc=1.
resolve_iface() {
    case "$1" in
        0|mlan0) echo mlan0 ;;
        1|mlan1) echo mlan1 ;;
        2|eth0)  echo eth0 ;;
        *)       return 1 ;;
    esac
}

# mfg_mode 와 fw_name 을 함께 기록한다. $1=wifi_config.py 대상 $2=mfg_mode 값 $3=fw_name.
wifi_mfg_write() {
    python3 /usr/local/logger/wifi_config.py "$1" mfg_mode "$2" \
        && python3 /usr/local/logger/wifi_config.py "$1" fw_name "$3" && return 0
    echo "Error: mfg settings not fully written (mfg_mode=$2, fw_name=$3); some of them may have changed" >&2
    return 1
}

# 드라이버만 다시 올리면 칩에 있던 펌웨어가 그대로 남는다(#630).
wifi_mfg_reboot_note() {
    echo "Reboot to apply: restarting wifi_init keeps the firmware already on the chip."
}

# iface에 해당하는 .network 파일 경로. 같은 iface에 여러 개면 가장 최근(mtime) 것 —
# ip/gt/net status가 같은 규약을 복제하고 있어 한 곳으로 모은다.
# glob+루프를 쓰는 이유: `ls -ptr ... | grep -v '/$' | tail -1`은 glob 미매치 시
# 빈 경로를 흘려 "not found: " 같은 메시지를 냈다. 없으면 출력 없이 rc=1.
find_network_conf() {
    local iface="$1" f newest=""
    for f in /etc/systemd/network/*"$iface"*.network; do
        [ -f "$f" ] || continue
        if [ -z "$newest" ] || [ "$f" -nt "$newest" ]; then
            newest="$f"
        fi
    done
    [ -n "$newest" ] || return 1
    echo "$newest"
}

# MHz 값이 9098이 지원하는 대역(2.4G/5G) 안에 있는지 검사.
# to_freq_mhz는 1000 미만 정수를 무조건 5000+5*v로 매핑하므로(예: 200→6000,
# 0→5000) 변환 후 이 검사가 없으면 존재하지 않는 채널이 conf에 박힌다.
# 대역 범위만 보는 이유: 채널별 허용 여부는 regdomain이 결정하므로 여기서
# 좁히면 정상 채널을 거부하게 된다.
is_valid_wifi_freq() {
    local f="$1"
    [[ "$f" =~ ^[0-9]+$ ]] || return 1
    (( f >= 2412 && f <= 2484 )) && return 0
    (( f >= 5180 && f <= 5825 )) && return 0
    return 1
}

# 채널/MHz 토큰 하나를 MHz로 정규화하며 검증. 유효하면 MHz를 stdout으로,
# 아니면 메시지를 stderr로 내고 1을 반환(mscan:1746의 convert-then-recheck 규약).
to_freq_mhz_checked() {
    local arg="$1" f
    f="$(to_freq_mhz "$arg")"
    if ! [[ "$f" =~ ^[0-9]+$ ]]; then
        echo "Error: invalid channel/freq '$arg'" >&2
        return 1
    fi
    if ! is_valid_wifi_freq "$f"; then
        echo "Error: channel/freq '$arg' resolves to ${f}MHz — outside 2.4G(2412-2484)/5G(5180-5825)" >&2
        return 1
    fi
    echo "$f"
}

freq_to_channel() {
    local f="$1"
    if ! [[ "$f" =~ ^[0-9]+$ ]]; then
        echo "$f"
        return
    fi
    if (( f == 2484 )); then
        echo 14
    elif (( f >= 2412 && f <= 2472 )); then
        echo $(( (f - 2407) / 5 ))
    elif (( f >= 5000 && f <= 5995 )); then
        echo $(( (f - 5000) / 5 ))
    else
        echo "$f"
    fi
}

freqs_with_channels() {
    local freqs="$1"
    local result=""
    for f in $freqs; do
        local ch
        ch=$(freq_to_channel "$f")
        if [ "$ch" != "$f" ]; then
            result="${result:+$result }${f}(ch${ch})"
        else
            result="${result:+$result }${f}"
        fi
    done
    echo "$result"
}

to_freq_mhz() {
    local v="$1"
    if ! [[ "$v" =~ ^[0-9]+$ ]]; then
        echo "$v"
        return
    fi
    if (( v < 1000 )); then
        if (( v >= 1 && v <= 13 )); then
            echo $((2407 + 5 * v))
            return
        elif (( v == 14 )); then
            echo 2484
            return
        else
            echo $((5000 + 5 * v))
            return
        fi
    else
        echo "$v"
        return
    fi
}

# Expand a band shortcut (2G/5G) to its channel center frequencies (MHz).
# Empty output means the token is not a band shortcut.
band_freqs() {
    case "$1" in
        2G|2g|2.4G|2.4g)
            echo "2412 2417 2422 2427 2432 2437 2442 2447 2452 2457 2462 2467 2472 2484" ;;
        5G|5g)
            echo "5180 5200 5220 5240 5260 5280 5300 5320 5500 5520 5540 5560 5580 5600 5620 5640 5660 5680 5700 5720 5745 5765 5785 5805 5825" ;;
    esac
}

# Expand a band shortcut (2G/5G) to a setuserscan whole-band chan token.
# chan=0g/0a tells the driver to scan all channels of that band (avoids the
# MAX_CHAN_SCRATCH=100 char limit that an explicit channel list would hit).
# Empty output means not a band shortcut.
band_chans() {
    case "$1" in
        2G|2g|2.4G|2.4g)
            echo "0g" ;;
        5G|5g)
            echo "0a" ;;
    esac
}

wifi_info_package_version() {
    local record state version
    record=$(dpkg-query -W -f='${db:Status-Abbrev} ${Version}' "$1" 2>/dev/null) || record=""
    read -r state version <<< "$record"
    if [ "${state:1:1}" = i ] && [ -n "$version" ]; then
        printf '%s' "$version"
    else
        printf '없음'
    fi
}

wifi_info_show_versions() {
    local iface="$1" mlanutl_bin=/usr/local/bin/mlanutl
    local mlanutl_version=없음 fw_version=없음 driver_version=없음 output

    [ -x "$mlanutl_bin" ] || mlanutl_bin=$(command -v mlanutl 2>/dev/null || true)
    if [ -n "$mlanutl_bin" ]; then
        if output=$("$mlanutl_bin" -v 2>/dev/null); then
            output=${output%%$'\n'*}
            case "$output" in
                'NXP mlanutl version '*) mlanutl_version=${output#NXP mlanutl version } ;;
            esac
        fi
        if output=$("$mlanutl_bin" "$iface" version 2>/dev/null) \
            && [[ "$output" =~ ([0-9]+\.[0-9]+\.[0-9]+\.p[0-9]+(\.[0-9]+)?) ]]; then
            fw_version=${BASH_REMATCH[1]}
        fi
    fi
    if [ -r /sys/module/moal/version ]; then
        driver_version=$(cat /sys/module/moal/version 2>/dev/null) || driver_version=없음
        [ -n "$driver_version" ] || driver_version=없음
    fi

    echo "[Versions]"
    printf '  %-14s %s\n' 'wlan-proc:' "$(wifi_info_package_version wlan-proc)"
    printf '  %-14s %s\n' 'wifi-manager:' "$(wifi_info_package_version wifi-manager)"
    printf '  %-14s %s\n' 'WLAN F/W:' "$fw_version"
    printf '  %-14s %s\n' 'WLAN driver:' "$driver_version"
    printf '  %-14s %s\n' 'mlanutl:' "$mlanutl_version"
    echo ""
}

show_info() {
    local only_iface="${1:-all}"

    echo "=========================================================="
    echo "  WLAN System Information & Status"
    echo "=========================================================="

    if [ "$only_iface" != "eth0" ]; then
        if [ "$only_iface" = "mlan1" ]; then
            wifi_info_show_versions mlan1
        else
            wifi_info_show_versions mlan0
        fi
    fi

    # 1. Interface Status
    echo "[Network Interfaces]"
    local devs=()
    if [ "$only_iface" = "all" ]; then
        devs=(eth0 mlan0 mlan1)
    else
        devs=("$only_iface")
    fi

    for dev in "${devs[@]}"; do
        if [ -d "/sys/class/net/$dev" ]; then
            cidr=$(ip -4 addr show "$dev" 2>/dev/null | grep -oP '(?<=inet\s)\d+(\.\d+){3}/\d+')
            mac=$(cat /sys/class/net/"$dev"/address 2>/dev/null)
            carrier=$(cat /sys/class/net/"$dev"/carrier 2>/dev/null || echo "0")
            state=$(ip link show "$dev" | grep -oP '(?<=state\s)\w+')
            gw=$(ip -4 route show default dev "$dev" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
            # Read configured IP from .network file
            cfg_ip=""
            for nf in /etc/systemd/network/*.network; do
                [ -f "$nf" ] || continue
                if grep -q "^Name=${dev}$" "$nf" 2>/dev/null; then
                    cfg_ip=$(grep -oP '(?<=^Address=)\S+' "$nf" 2>/dev/null)
                    break
                fi
            done
            if [ "$only_iface" = "all" ]; then
                printf "  %-6s: %-18s [%s] MAC:%s Carrier:%s GW:%s Conf:%s\n" \
                    "$dev" "${cidr:-N/A}" "$state" "$mac" "$carrier" "${gw:-N/A}" "${cfg_ip:-N/A}"
            else
                printf "  %-18s [%s] MAC:%s Carrier:%s GW:%s Conf:%s\n" \
                    "${cidr:-N/A}" "$state" "$mac" "$carrier" "${gw:-N/A}" "${cfg_ip:-N/A}"
            fi
        fi
    done
    echo ""

    if [ "$only_iface" = "eth0" ]; then
        :
    else
        # Per-interface config from wifi_init_conf.json
        show_iface_config() {
            local iface="$1"
            if [ -f "$WIFI_INIT_CONF_JSON" ] && command -v jq >/dev/null 2>&1; then
                local iface_json
                iface_json=$(jq --arg i "$iface" '.[$i]' "$WIFI_INIT_CONF_JSON")
                if [ -z "$iface_json" ] || [ "$iface_json" = "null" ]; then
                    echo "  [${iface}] (no JSON config)"
                    return
                fi

                local enabled freq net_rx bgscan_interval
                local roam_th_2g roam_th_5g roam_diff roam_check
                local pred_en load_en pingpong_en adaptive_en

                enabled=$(echo "$iface_json" | jq -r 'if .enabled == null then true else .enabled end')
                freq=$(echo "$iface_json" | jq -r '.Frequency // "auto"')
                net_rx=$(echo "$iface_json" | jq -r '.net_rx // 0')
                bgscan_interval=$(echo "$iface_json" | jq -r '.bgscan.interval // 60')
                roam_th_2g=$(echo "$iface_json" | jq -r '.roaming.DEFAULT_TH_2G // -75')
                roam_th_5g=$(echo "$iface_json" | jq -r '.roaming.DEFAULT_TH_5G // -75')
                roam_diff=$(echo "$iface_json" | jq -r '.roaming.DIFF_TH // 7')
                roam_check=$(echo "$iface_json" | jq -r '.roaming.CHECK_INTERVAL // 1')
                pred_en=$(echo "$iface_json" | jq -r 'if .roaming.PREDICTIVE_ROAM.enable == null then false else .roaming.PREDICTIVE_ROAM.enable end')
                pingpong_en=$(echo "$iface_json" | jq -r 'if .roaming.PING_PONG_PREVENTION.enable == null then true else .roaming.PING_PONG_PREVENTION.enable end')

                if [ "$only_iface" = "all" ]; then
                    echo "  [${iface}]"
                    echo "    enabled=$enabled  Frequency=$freq  net_rx=$net_rx"
                    echo "    bgscan_interval=${bgscan_interval}s"
                    echo "    roaming: TH_2G=${roam_th_2g} TH_5G=${roam_th_5g} DIFF=${roam_diff} CHECK=${roam_check}s"
                    echo "    features: predictive=$pred_en pingpong=$pingpong_en"
                else
                    echo "  enabled=$enabled  Frequency=$freq  net_rx=$net_rx"
                    echo "  bgscan_interval=${bgscan_interval}s"
                    echo "  roaming: TH_2G=${roam_th_2g} TH_5G=${roam_th_5g} DIFF=${roam_diff} CHECK=${roam_check}s"
                    echo "  features: predictive=$pred_en pingpong=$pingpong_en"
                fi
            else
                echo "  [${iface}] (no JSON config)"
            fi
        }

        echo "[Interface Config]"
        if [ "$only_iface" = "all" ]; then
            show_iface_config "mlan0"
            show_iface_config "mlan1"
        else
            show_iface_config "$only_iface"
        fi
        echo ""

        # 부팅은 mlanN 값이 있으면 전역 값 대신 쓴다(wifi_init.sh). 표시도 같은 순서로 고른다.
        # $1=표시 이름 $2=JSON 키 $3=전역 값
        show_driver_file() {
            local _if _val
            if [ "$only_iface" != "all" ]; then
                _val=$(jq -r --arg i "$only_iface" --arg k "$2" '.[$i][$k] // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null)
                printf '  %-14s: %s\n' "$1" "${_val:-$3}"
                return
            fi
            printf '  %-14s: %s\n' "$1" "$3"
            for _if in mlan0 mlan1; do
                _val=$(jq -r --arg i "$_if" --arg k "$2" '.[$i][$k] // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null)
                [ -z "$_val" ] || printf '    %-12s: %s (overrides global)\n' "$_if" "$_val"
            done
        }

        echo "[Driver Config]"
        if [ -f "$WIFI_INIT_CONF_JSON" ] && command -v jq >/dev/null 2>&1; then
            BUS_TYPE=$(jq -r '.global.BUS_TYPE // "sdio"' "$WIFI_INIT_CONF_JSON")
            MOD_PARA=$(jq -r '.global.MOD_PARA // "cts/wifi_mod_para.conf"' "$WIFI_INIT_CONF_JSON")
            CAL_DATA_CFG=$(jq -r '.global.CAL_DATA_CFG // ""' "$WIFI_INIT_CONF_JSON")
            TXPWRLIMIT_PATH=$(jq -r '.global.TXPWRLIMIT_PATH // "/lib/firmware/cts/txpwrlimit_cfg_9098.conf"' "$WIFI_INIT_CONF_JSON")
            echo "  BUS_TYPE      : $BUS_TYPE"
            echo "  MOD_PARA      : $MOD_PARA"
            show_driver_file CAL_DATA_CFG CAL_DATA_CFG "${CAL_DATA_CFG:-none}"
            show_driver_file TXPWRLIMIT TXPWRLIMIT_PATH "$TXPWRLIMIT_PATH"
        else
            echo "  (no JSON config)"
        fi
        echo ""

        # MFG 상태 — SoT는 mod_para.conf의 mfg_mode= (wifi_init.sh 등 정책 스크립트와 동일
        # 라인앵커 grep). fw_name은 활성 버스 블록(_0)에서, mfg_loaded flag는 "현재 드라이버가
        # mfg 모드로 로드됨"(wifi_init.sh 멱등 가드 기준)을 뜻한다. chip_fw는 칩에 마지막으로
        # 내려받은 펌웨어이고, fw_name과 다르면 재부팅해야 설정이 적용된다(#630).
        echo "[MFG]"
        local _mfg_mp _mfg_mode _mfg_blk _mfg_fw _mfg_loaded _chip_fw _fw_note=""
        _mfg_mp="cts/wifi_mod_para.conf"
        if [ -f "$WIFI_INIT_CONF_JSON" ] && command -v jq >/dev/null 2>&1; then
            _mfg_mp=$(jq -r '.global.MOD_PARA // "cts/wifi_mod_para.conf"' "$WIFI_INIT_CONF_JSON" 2>/dev/null) || _mfg_mp="cts/wifi_mod_para.conf"
            [ -n "$_mfg_mp" ] || _mfg_mp="cts/wifi_mod_para.conf"
        fi
        _mfg_mode=$(grep -m1 '^[[:space:]]*mfg_mode=' "/lib/firmware/$_mfg_mp" 2>/dev/null | sed 's/.*mfg_mode=//' | tr -d ' ')
        _mfg_mode=${_mfg_mode:-0}
        _mfg_blk="SD9098"  # i.MX93(SDIO) 전용(#551)
        _mfg_fw=$(grep -A20 "^${_mfg_blk}_0 " "/lib/firmware/$_mfg_mp" 2>/dev/null | grep -m1 'fw_name=' | sed 's/.*fw_name=//' | tr -d ' ')
        _mfg_loaded="no"
        [ -f /run/wifi/mfg_loaded ] && _mfg_loaded="yes"
        _chip_fw=$(wifi_chip_fw_read) || _chip_fw=""
        if [ -n "$_chip_fw" ] && [ -n "$_mfg_fw" ] && [ "$_chip_fw" != "$_mfg_fw" ]; then
            _fw_note=" — 재부팅 필요(칩에 다른 펌웨어가 있음)"
        fi
        echo "  mfg_mode      : $_mfg_mode (SoT: /lib/firmware/$_mfg_mp)"
        echo "  fw_name       : ${_mfg_fw:-N/A} (${_mfg_blk}_0)"
        echo "  chip_fw       : ${_chip_fw:-N/A} (마지막으로 내려받은 펌웨어)"
        echo "  mfg_loaded    : $_mfg_loaded (/run/wifi/mfg_loaded)"
        if [ "$_mfg_mode" == "1" ]; then
            echo "  profile       : MFG — STA/FW 유닛 disable+stop, checker idle, 재부팅 정책 거부(비상/과열 제외)$_fw_note"
        else
            echo "  profile       : normal$_fw_note"
        fi
        echo ""
    fi

    if [ "$only_iface" = "eth0" ]; then
        :
    else
        echo "[wpa_supplicant Settings]"
    wpa_field() {
        local file="$1" key="$2"
        awk -v key="$key" '
            /^[[:space:]]*#/ { next }
            {
                k = key "="
                if (index($0, k) == 1 || match($0, "^[[:space:]]+" k)) {
                    line = $0
                    sub(/^[[:space:]]+/, "", line)
                    sub(k, "", line)
                    gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
                    gsub(/^\"|\"$/, "", line)
                    print line
                    exit 0
                }
            }
        ' "$file" 2>/dev/null
    }

        local wpa_devs=()
        if [ "$only_iface" = "all" ]; then
            wpa_devs=(mlan0 mlan1)
        else
            wpa_devs=("$only_iface")
        fi

    for dev in "${wpa_devs[@]}"; do
        conf="$WPA_CONF_DIR/wpa_supplicant-${dev}.conf"
        if [ ! -f "$conf" ]; then
            echo "  $dev: not found ($conf)"
            continue
        fi
        country=$(wpa_field "$conf" "country")
        ssid=$(wpa_field "$conf" "ssid")
        psk=$(wpa_field "$conf" "psk")
        psk_display="N/A"
        [ -n "${psk:-}" ] && psk_display="********"
        key_mgmt=$(wpa_field "$conf" "key_mgmt")
        freq_list=$(wpa_field "$conf" "freq_list")
        if [ "$only_iface" = "all" ]; then
            local prefix="  ${dev}: "
            local pad
            pad=$(printf '%*s' ${#prefix} "")
            echo "${prefix}country=${country:-N/A} ssid=${ssid:-N/A} psk=${psk_display} key_mgmt=${key_mgmt:-N/A}"
        else
            local pad="  "
            echo "  country=${country:-N/A} ssid=${ssid:-N/A} psk=${psk_display} key_mgmt=${key_mgmt:-N/A}"
        fi
        if [ -n "${freq_list:-}" ]; then
            echo "${pad}freq_list=$(freqs_with_channels "${freq_list// / }")"
        fi
    done
    echo ""
    fi

    # FW 설정 축은 미반영이어도 부팅을 막지 않는다(로그는 흘러간다). 지금 이 보드가
    # 의도한 RF 설정으로 도는지 물을 수 있어야 하므로 상태로 노출한다.
    echo "[FW Config Unapplied]"
    if declare -F wifi_fw_unapplied_read >/dev/null 2>&1; then
        local unapplied_ifaces=() unapplied_dev unapplied_lines unapplied_line
        local unapplied_any=0
        if [ "$only_iface" = "all" ]; then
            unapplied_ifaces=(mlan0 mlan1)
        else
            unapplied_ifaces=("$only_iface")
        fi
        for unapplied_dev in "${unapplied_ifaces[@]}"; do
            unapplied_lines=$(wifi_fw_unapplied_read "$unapplied_dev") || continue
            while IFS= read -r unapplied_line; do
                [ -n "$unapplied_line" ] || continue
                unapplied_any=1
                printf "  %-6s %s\n" "${unapplied_dev}:" "$unapplied_line"
            done <<< "$unapplied_lines"
        done
        [ "$unapplied_any" -eq 1 ] || echo "  none (all FW config axes applied)"
    else
        echo "  (reader unavailable)"
    fi
    echo ""

    echo "[Services]"
    if command -v systemctl >/dev/null 2>&1; then
        local svc_list=()

        # Non-wifi services
        svc_list+=(switchd)
        svc_list+=("journald-snapshot.timer" "fake-hwclock.timer" "log-watchdog.timer")

        # WiFi global services
        svc_list+=(wifi_init wifi_logger wifi_ping_monitor)
        svc_list+=("wifi_mgmt_log.timer" "wifi_thermal_state.timer")

        # 부가 데몬 (SNMP 관리 / OPC 제어 — MFG 프로파일 disable+stop 대상)
        svc_list+=(snmpd opcd)

        add_iface_svcs() {
            local iface="$1"
            if [ "$iface" = "mlan0" ] || [ "$iface" = "mlan1" ]; then
                svc_list+=("wpa_supplicant@${iface}")
            fi
            svc_list+=("wifi_logger@${iface}" "wifi_led@${iface}")
            svc_list+=("wifi_checker@${iface}" "wifi_event@${iface}")
            svc_list+=("wifi_bridge@${iface}" "wifi_arping@${iface}" "wifi_bgscan@${iface}" "wifi_roam@${iface}" "wifi_periodic_roam@${iface}")
        }

        if [ "$only_iface" = "all" ]; then
            add_iface_svcs eth0
            add_iface_svcs mlan0
            add_iface_svcs mlan1
        else
            add_iface_svcs "$only_iface"
        fi

        for svc in "${svc_list[@]}"; do
            state=$(systemctl is-active "$svc" 2>/dev/null || true)
            [ -z "$state" ] && state="unknown"
            printf "  %-34s %s\n" "$svc:" "${state^^}"
        done
    else
        echo "  systemctl not available"
    fi
    echo "=========================================================="
}

# wifi <0|1|mlan0|mlan1> br status : peer_route/브릿지 설정·런타임·정합성 진단 (읽기 전용, 어떤 값도 변경 안 함)
_bridge_status() {
    local iface="${1:-mlan0}"
    local eth="eth0"
    local J="$WIFI_INIT_CONF_JSON"
    local have_jq=0
    command -v jq >/dev/null 2>&1 && [ -f "$J" ] && have_jq=1

    echo "=========================================================="
    echo "  WiFi Bridge / peer_route Status"
    echo "=========================================================="

    local engine bridge_iface mac_mode ip_disc sweep client_ip enabled enabled_raw pr_raw pr aia_raw aia lhp_raw
    if [ "$have_jq" = "1" ]; then
        engine=$(jq -r '.wbridge.engine // "pcap"' "$J")
        bridge_iface=$(jq -r '.wbridge.bridge_iface // "mlan0"' "$J")
        mac_mode=$(jq -r '.wbridge.mac_mode // "dynamic"' "$J")
        ip_disc=$(jq -r '.wbridge.ip_discovery // false' "$J")
        sweep=$(jq -r '.wbridge.eth_sweep_subnet // ""' "$J")
        client_ip=$(jq -r '.wbridge.eth_client_ip // ""' "$J")
        enabled_raw=$(jq -r '.wbridge.enabled' "$J")
        pr_raw=$(jq -r '.wbridge.peer_route.enabled' "$J")
        aia_raw=$(jq -r '.wbridge.arp_ignore_always.enabled' "$J")
        lhp_raw=$(jq -r '.wbridge.moal.local_hairpin // ""' "$J")
        ra_raw=$(jq -r '.wbridge.moal.roam_announce // ""' "$J")
    else
        echo "  (no jq or $J — config fields unavailable, runtime only)"
        engine="?"; bridge_iface="mlan0"; mac_mode="?"; ip_disc="?"; sweep=""; client_ip=""; enabled_raw="?"
        pr_raw="?"; aia_raw="?"; lhp_raw="?"; ra_raw="?"
    fi
    # wbridge.enabled 실효값 (기본 true). jq의 //는 false도 흡수하므로(`false // true` → true)
    # raw로 읽어 case로 분기 — enabled=false 상태를 진단에서 정확히 표기.
    case "$enabled_raw" in
        false)   enabled=false ;;
        true)    enabled=true ;;
        null|"") enabled=true ;;
        *)       enabled="$enabled_raw" ;;
    esac
    # peer_route 실효값 (wifi_init.sh와 동일: true/false 외 invalid/missing → factory default true)
    case "$pr_raw" in
        true|false) pr="$pr_raw" ;;
        *)          pr="true" ;;
    esac
    # arp_ignore_always 실효값 (출하 템플릿 true, 누락/invalid degraded fallback false)
    case "$aia_raw" in
        true) aia="true" ;;
        *)    aia="false" ;;
    esac
    # br status는 무선 브릿지 iface 기준. eth0 등으로 불리면 JSON bridge_iface로 대체.
    if [ "$iface" != "mlan0" ] && [ "$iface" != "mlan1" ]; then
        iface="$bridge_iface"
    fi

    echo "[Config: wbridge]  (source: $J)"
    printf "  %-24s %s\n" "enabled:"            "$enabled"
    printf "  %-24s %s\n" "engine:"             "$engine"
    printf "  %-24s %s\n" "bridge_iface:"       "$bridge_iface"
    printf "  %-24s %s\n" "mac_mode:"           "$mac_mode"
    printf "  %-24s %s\n" "peer_route.enabled:" "$pr (json=$pr_raw)"
    printf "  %-24s %s\n" "ip_discovery:"       "$ip_disc"
    printf "  %-24s %s\n" "arp_ignore_always:"  "$aia (json=$aia_raw)"
    printf "  %-24s %s\n" "moal.local_hairpin:" "${lhp_raw:-default(0)}"
    printf "  %-24s %s\n" "moal.roam_announce:" "${ra_raw:-<empty>=driver default 0}"
    printf "  %-24s %s\n" "eth_fallback:"       "$([ "$have_jq" = "1" ] && jq -r '.wbridge.eth_fallback.enabled // false' "$J" || echo "?")"
    printf "  %-24s %s\n" "eth_sweep_subnet:"   "${sweep:-<empty>}"
    printf "  %-24s %s\n" "eth_client_ip:"      "${client_ip:-<empty>}"
    echo ""

    # --- Runtime (measured; peer_route on일 때 wifi_init.sh가 부여한 것) ---
    local mlan_inet eth_mirror rule_cnt arp_ignore host_route t100_cnt topo lhp_rt rpf_eth hp_stats ra_rt an_stats
    mlan_inet=$(ip -4 addr show "$iface" 2>/dev/null | grep -oP '(?<=inet\s)\d+(\.\d+){3}/\d+' | head -1)
    eth_mirror=$(ip -4 addr show "$eth" 2>/dev/null | grep -oP '(?<=inet\s)\d+(\.\d+){3}/32' | head -1)
    rule_cnt=$(ip rule show 2>/dev/null | grep -c "iif $eth")
    arp_ignore=$(sysctl -n net.ipv4.conf.all.arp_ignore 2>/dev/null || echo "?")
    host_route=$(ip -4 route show dev "$eth" 2>/dev/null | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/{print $1; exit}')
    t100_cnt=$(ip route show table 100 2>/dev/null | grep -c .)
    # local hairpin runtime: param 파일 부재("-")는 moal 미로드 또는 구버전 드라이버
    lhp_rt=$(cat /sys/module/moal/parameters/bridge_local_hairpin 2>/dev/null || echo "-")
    rpf_eth=$(sysctl -n net.ipv4.conf.$eth.rp_filter 2>/dev/null || echo "?")
    arp_ignore_if=$(sysctl -n net.ipv4.conf.$iface.arp_ignore 2>/dev/null || echo "?")
    hp_stats=$(grep '^hairpin' /sys/kernel/moal_bridge/stats 2>/dev/null || echo "-")
    # roam announce runtime: param 파일 부재("-")는 moal 미로드 또는 구버전 드라이버
    ra_rt=$(cat /sys/module/moal/parameters/bridge_roam_announce 2>/dev/null || echo "-")
    an_stats=$(grep '^announce' /sys/kernel/moal_bridge/stats 2>/dev/null || echo "-")

    echo "[Runtime: measured]"
    printf "  %-24s %s\n" "$iface inet:"        "${mlan_inet:-<none>}"
    printf "  %-24s %s\n" "$eth /32 mirror:"    "${eth_mirror:-<none>}"
    printf "  %-24s %s\n" "ip rule iif $eth:"   "$([ "${rule_cnt:-0}" -gt 0 ] && echo present || echo absent)"
    printf "  %-24s %s\n" "arp_ignore(all):"    "$arp_ignore"
    printf "  %-24s %s\n" "arp_ignore($iface):" "$arp_ignore_if"
    printf "  %-24s %s\n" "rp_filter($eth):"    "$rpf_eth"
    printf "  %-24s %s\n" "peer host route:"    "${host_route:-<none>}"
    printf "  %-24s %s\n" "table 100 routes:"   "${t100_cnt:-0}"
    printf "  %-24s %s\n" "local_hairpin(rt):"  "$lhp_rt"
    printf "  %-24s %s\n" "hairpin counters:"   "$hp_stats"
    printf "  %-24s %s\n" "roam_announce(rt):"  "$ra_rt"
    printf "  %-24s %s\n" "announce counters:"  "$an_stats"
    printf "  %-24s %s\n" "fallback route(m200):" "$(ip route show dev "$eth" 2>/dev/null | grep -q "metric 200" && echo present || echo absent)"
    echo ""

    # 토폴로지 판정 — JSON 의도 우선. IP 배치만으로는 [mlan0-IP + eth0 관리IP]와
    # [eth0-IP + mlan0 관리IP(타서브넷)]가 대칭이라 원리적으로 구분 불가하므로
    # (docs/bridge-eth0-ip-topology.md §1: eth0-IP 토폴로지의 mlan0 = "무IP 또는
    # 타서브넷 IP"), 토폴로지 전용 옵트인 키를 확정 신호로 쓴다:
    #   mlan0-IP 계열 전용 = hairpin / eth_fallback / peer_route,
    #   eth0-IP 전용 = arp_ignore_always.
    # topo_det("mlan0-IP"|"eth0-IP"|"")는 아래 Consistency 규칙의 게이트 —
    # 구버전은 "mlan0 inet 존재"만으로 판정해 관리IP 변형에서 WARN 오탐을 냈다.
    local warn=0 hp_on=0 lhp_exp ef_json ef_rt topo_det="" eth_inet
    ef_json=$([ "$have_jq" = "1" ] && jq -r '.wbridge.eth_fallback.enabled // false' "$J" || echo "?")
    eth_inet=$(ip -4 addr show "$eth" 2>/dev/null | grep -oP '(?<=inet\s)\d+(\.\d+){3}/\d+' | grep -v '/32$' | head -1)
    if [ "$lhp_raw" = "1" ] || [ "$ef_json" = "true" ] || [ "$pr" = "true" ]; then
        topo_det="mlan0-IP"; topo="mlan0-IP (json: hairpin/eth_fallback/peer_route)"
    elif [ "$aia" = "true" ]; then
        topo_det="eth0-IP"; topo="eth0-IP (json: arp_ignore_always)"
    elif [ -n "$mlan_inet" ] && [ -z "$eth_inet" ]; then
        topo_det="mlan0-IP"; topo="mlan0-IP (est: $iface has inet, $eth none)"
    elif [ -z "$mlan_inet" ] && [ -n "$eth_inet" ]; then
        topo_det="eth0-IP"; topo="eth0-IP (est: $eth has inet, $iface none)"
    elif [ -n "$mlan_inet" ]; then
        topo="ambiguous (both $iface/$eth have inet, no json signal)"
    else
        topo="unknown (no inet on $iface/$eth)"
    fi
    printf "  %-24s %s\n" "topology:" "$topo"
    echo ""

    # --- Consistency (진단만; 사람이 판단. 자동 교정 없음) ---
    echo "[Consistency]"
    # eth_fallback 런타임 상태 — /32 소유 판정 등이 참조 (ef_json은 토폴로지 판정에서 확보)
    ef_rt=$(ip route show dev "$eth" 2>/dev/null | grep -c "metric 200")
    # hairpin 실효값: runtime param 기준 (JSON은 부팅 시 전달 여부일 뿐)
    [ "$lhp_rt" = "1" ] && hp_on=1
    if [ "$topo_det" = "mlan0-IP" ] && [ "$aia" = "true" ] && [ "$pr" = "false" ] && [ -n "$mlan_inet" ]; then
        echo "  [WARN] arp_ignore_always=on + peer_route=off on mlan0-IP -> wired->BD ARP UNANSWERED."
        echo "         Fix: wifi {0|1} br profile {hairpin|peer-route} apply"
        warn=1
    fi
    # 동일 서브넷 병존 — 어느 토폴로지에서도 비정상 (라우팅 모호·weak-host 재개방).
    # 관리 IP 병존은 반드시 타서브넷이어야 함 (docs/bridge-eth0-ip-topology.md §1).
    if [ -n "$mlan_inet" ] && [ -n "$eth_inet" ] && command -v python3 >/dev/null 2>&1; then
        if [ "$(python3 -c "import ipaddress,sys; print(int(ipaddress.ip_interface(sys.argv[1]).network==ipaddress.ip_interface(sys.argv[2]).network))" "$mlan_inet" "$eth_inet" 2>/dev/null)" = "1" ]; then
            echo "  [WARN] $iface($mlan_inet) / $eth($eth_inet) 동일 서브넷 병존 -> 어느 토폴로지에서도 비정상 (라우팅 모호). 관리 IP는 타서브넷으로."
            warn=1
        fi
    fi
    # eth0-IP 의도인데 eth0 무IP — 유선측 BD 접근 IP 부재 (IP 이설 미완 상태)
    if [ "$topo_det" = "eth0-IP" ] && [ -z "$eth_inet" ]; then
        echo "  [WARN] eth0-IP intent (arp_ignore_always=on) but $eth has no inet -> 유선측 BD 접근 IP 부재."
        echo "         Fix: $eth 에 공유 서브넷 IP 부여 (IP 이설 미완 상태)"
        warn=1
    fi
    if [ "$pr" = "true" ] && [ "$ip_disc" != "true" ]; then
        if [ "$hp_on" = "1" ]; then
            echo "  [INFO] peer_route=on + ip_discovery=off: host route는 미등록이지만 local_hairpin이 BD->peer를 커버."
        else
            echo "  [WARN] peer_route=on but ip_discovery=off -> BD->peer host route not registered (one-way)."
            echo "         Fix: wbridge.ip_discovery=true  또는 wifi {0|1} br profile hairpin apply"
            warn=1
        fi
    fi
    # --- local hairpin 정합성 (moal 전용 기능) ---
    if [ "$lhp_raw" = "1" ] && [ "$engine" != "moal" ]; then
        echo "  [WARN] local_hairpin=1 but engine=$engine -> ineffective (hairpin은 moal 전용, pcap은 tap이라 TX 가로채기 불가)."
        echo "         Fix: wifi {0|1} br moal  후 재부팅, 또는 profile peer-route apply"
        warn=1
    fi
    if [ "$hp_on" = "1" ] && [ -z "$mlan_inet" ]; then
        echo "  [WARN] local_hairpin active but $iface has no inet -> ARP REPLY inject(tip==self) 판정 불발, BD->peer ARP 미해소."
        echo "         Fix: $iface 에 공유 서브넷 IP 부여 (wifi $iface ip <addr/mask>)"
        warn=1
    fi
    if [ "$topo_det" = "mlan0-IP" ] && [ "$pr" = "false" ] && [ "$ip_disc" != "true" ] && [ "$hp_on" = "0" ] && [ -n "$mlan_inet" ]; then
        echo "  [WARN] peer_route=off + ip_discovery=off + hairpin off on mlan0-IP -> BD<->wired peer IP 통신 경로 없음."
        echo "         Fix: wifi {0|1} br profile {hairpin|peer-route} apply"
        warn=1
    fi
    if [ "$engine" = "moal" ] && [ "$lhp_raw" != "?" ]; then
        if [ "$lhp_rt" = "-" ]; then
            # param 파일 부재 = 로드된 .ko 가 bridge_local_hairpin 미선언(구버전 드라이버).
            # wifi_init.sh parmtype 게이트가 인자를 skip 하므로 부팅은 무사하나 hairpin 미적용.
            if [ "$lhp_raw" = "1" ]; then
                echo "  [WARN] local_hairpin=1(JSON) but loaded driver lacks the param (구버전 .ko) -> hairpin 미적용."
                echo "         Fix: hairpin 지원 드라이버(.ko) 배포 후 재부팅 (parmtype 게이트가 현재 인자를 skip 중)"
                warn=1
            fi
        else
            lhp_exp="${lhp_raw:-0}"
            if [ "$lhp_exp" != "$lhp_rt" ]; then
                echo "  [WARN] local_hairpin JSON(${lhp_raw:-default(0)}) != runtime($lhp_rt) -> 재부팅 미반영 또는 runtime 수동 토글 상태."
                warn=1
            fi
        fi
    fi
    if [ "$engine" = "moal" ] && [ "$ra_raw" != "?" ]; then
        if [ "$ra_rt" = "-" ]; then
            # param 파일 부재 = 로드된 .ko 가 bridge_roam_announce 미선언(구버전 드라이버).
            # wifi_init.sh parmtype 게이트가 인자를 skip 하므로 부팅은 무사하나 announce 미적용.
            if [ "$ra_raw" = "1" ]; then
                echo "  [WARN] roam_announce=1(JSON) but loaded driver lacks the param (구버전 .ko) -> announce 미적용."
                echo "         Fix: announce 지원 드라이버(.ko) 배포 후 재부팅 (parmtype 게이트가 현재 인자를 skip 중)"
                warn=1
            fi
        else
            ra_exp="${ra_raw:-0}"
            if [ "$ra_exp" != "$ra_rt" ]; then
                echo "  [WARN] roam_announce JSON(${ra_raw:-<empty>=0}) != runtime($ra_rt) -> 재부팅 미반영 또는 runtime 수동 토글 상태."
                warn=1
            fi
        fi
    fi
    if [ "$topo_det" = "mlan0-IP" ] && [ "$pr" = "false" ] && [ -n "$mlan_inet" ] && [ "$rpf_eth" = "1" ]; then
        echo "  [WARN] $eth rp_filter=1(strict) + peer_route=off -> wired->BD($iface IP행) inbound martian drop 위험."
        echo "         Fix: sysctl net.ipv4.conf.$eth.rp_filter=2"
        warn=1
    fi
    # 무선 weak-host ARP 개방: 실효 arp_ignore(max(all,iface))가 0이면 무선발
    # who-has <eth0-IP>에 클론 MAC으로 응답 — 플릿(공통 관리IP+플랫 L2)에서
    # 중복 IP/DAI 위반 위험. per-interface 봉인(wifi_init.sh)이 적용되면 항상 ≥1.
    if [ "$arp_ignore" = "0" ] && [ "$arp_ignore_if" = "0" ]; then
        echo "  [WARN] $iface weak-host ARP 개방 (arp_ignore all=0, $iface=0) -> 무선발 eth0-IP ARP에 클론 MAC 응답 위험(플릿 DAI)."
        echo "         Fix: 구버전 wifi_init.sh 의심 — per-interface 봉인 포함 버전 배포 후 재부팅, 임시: sysctl net.ipv4.conf.$iface.arp_ignore=1"
        warn=1
    fi
    # eth_fallback(B-2) 정합성: JSON on인데 fallback route(metric 200) 부재면 미반영
    if [ "$ef_json" = "true" ] && [ "${ef_rt:-0}" -eq 0 ]; then
        echo "  [WARN] eth_fallback=on(JSON) but no metric-200 route on $eth -> 미반영 (재부팅 필요) — 무선 down 시 유선 절체 불가 상태."
        warn=1
    fi
    if [ "$hp_on" = "1" ] && [ "$ef_json" != "true" ] && [ -n "$mlan_inet" ]; then
        echo "  [INFO] hairpin on + eth_fallback off: 무선 down 중 유선 BD<->peer 통신 코너 열림 (G2). 필요 시 profile {hairpin|dual} apply."
    fi
    if [ "$pr" = "true" ] && [ "$aia" = "true" ]; then
        echo "  [INFO] arp_ignore_always redundant (peer_route=on already applies arp_ignore=1)."
    fi
    # #597 부터 부팅 탐색은 ip_discovery=true 면 mac_mode 와 상관없이 돈다(wifi_init.sh 1166행, #604).
    if [ "$ip_disc" = "true" ] && [ -z "$sweep" ]; then
        echo "  [INFO] eth_sweep_subnet empty -> last-resort sweep falls back to $iface net (${mlan_inet:-<none>}). Set it to pin the range."
    fi
    if [ "$pr" = "true" ] && [ -z "$eth_mirror" ]; then
        echo "  [WARN] peer_route=on but no /32 mirror on $eth (runtime). Reboot to apply the saved profile."
        echo "         'wifi <0|1> br restart' restarts only the bridge service; it does not apply IP addresses or routes."
        warn=1
    fi
    if [ "$pr" = "false" ] && [ -n "$eth_mirror" ] && [ "$ef_json" != "true" ] && [ "$lhp_raw" != "1" ]; then
        # eth_fallback=on 또는 local_hairpin=1 이면 /32 는 정당한 산출물 — stale 아님
        # (wifi_init.sh가 hairpin 구성에서도 eth0 대표주소=무선 IP 미러를 부여한다)
        echo "  [WARN] peer_route=off but /32 mirror present on $eth ($eth_mirror). Stale; reboot to revert."
        warn=1
    fi
    [ "$warn" = "0" ] && echo "  [OK] no blocking issues detected."
    echo "=========================================================="
}

# wifi <0|1> br profile [<name> [apply]] : 연계 설정 묶음(프로파일) 조회/적용
# peer_route/ip_discovery/arp_ignore_always/moal.local_hairpin 은 서로 함정 조합이
# 있어(예: aia=on+peer_route=off → 유선→BD ARP 무응답) 개별 수정 시 실수하기 쉽다.
# 검증된 조합만 원자적으로 기록한다. 기본 dry-run — 'apply'를 붙여야 실제 기록.
# 적용 후 정합성은 br status 로 확인.
_bridge_profile() {
    local name="${1:-}" do_apply="${2:-}"
    local J="$WIFI_INIT_CONF_JSON"
    local pr disc aia lhp ef engine lhp_disp
    if ! command -v jq >/dev/null 2>&1 || [ ! -f "$J" ]; then
        echo "Error: jq or $J not found" >&2; return 1
    fi
    # ef(eth_fallback/B-2): mlan0 IP를 eth0에 병행 부여 — 무선 down 시 eth0 직결 자동
    # 절체 (G2 무선단절 유선 VHL 해소). hairpin/dual에 기본 포함.
    case "$name" in
        mlan0-ip)   pr=false; disc=false; aia=false; lhp=""; ef=false ;;
        hairpin)    pr=false; disc=false; aia=false; lhp=1;  ef=true ;;
        dual)       pr=true;  disc=true;  aia=false; lhp=1;  ef=true ;;
        peer-route) pr=true;  disc=true;  aia=false; lhp=""; ef=false ;;
        eth0-ip)    pr=false; disc=false; aia=true;  lhp=""; ef=false ;;
        ""|show|list)
            echo "Usage: wifi {0|1} br profile {mlan0-ip|hairpin|dual|peer-route|eth0-ip} [apply]"
            echo "  (apply 없으면 dry-run — 변경될 값만 표시. 적용은 다음 부팅부터)"
            echo ""
            echo "  mlan0-ip   : peer_route=off disc=off aia=off hairpin=default(0) ethfb=off — 기본 mlan0-IP (IP 배치는 별도, BD↔유선peer 직접 IP 경로 없음)"
            echo "  hairpin    : peer_route=off disc=off aia=off hairpin=1 ethfb=on  — peer IP 인지 불요 + 무선down 유선 절체 (moal 전용)"
            echo "  dual       : peer_route=on  disc=on  aia=off hairpin=1 ethfb=on  — 기존 방식 + hairpin 보험 + 절체 (moal 전용, 권장)"
            echo "  peer-route : peer_route=on  disc=on  aia=off hairpin=default(0) ethfb=off — 기존 방식 (엔진 무관)"
            echo "  eth0-ip    : peer_route=off disc=off aia=on  hairpin=default(0) ethfb=off — eth0-IP 토폴로지 (docs/bridge-eth0-ip-topology.md §6)"
            echo ""
            echo "[Current]"
            jq -r '.wbridge | "  engine=\(.engine // "pcap") peer_route=\(.peer_route.enabled) ip_discovery=\(.ip_discovery) arp_ignore_always=\(.arp_ignore_always.enabled) local_hairpin=\(if .moal.local_hairpin == "" or .moal.local_hairpin == null then "default(0)" else .moal.local_hairpin end) eth_fallback=\(.eth_fallback.enabled // "-")"' "$J"
            return 0 ;;
        *)  echo "Error: unknown profile '$name' (mlan0-ip|hairpin|dual|peer-route|eth0-ip)" >&2; return 1 ;;
    esac
    engine=$(jq -r '.wbridge.engine // "pcap"' "$J")
    # hairpin 계열은 moal 엔진 전제 — pcap 은 tap 이라 TX 가로채기 불가
    if [ -n "$lhp" ] && [ "$engine" != "moal" ]; then
        echo "Error: profile '$name' requires engine=moal (current: $engine)." >&2
        echo "       switch first: wifi {0|1} br moal" >&2
        return 1
    fi
    lhp_disp="${lhp:-default(0)}"
    echo "[Profile: $name]  ($J)"
    printf "  %-24s %s -> %s\n" "peer_route.enabled:" "$(jq -r '.wbridge.peer_route.enabled' "$J")" "$pr"
    printf "  %-24s %s -> %s\n" "ip_discovery:"       "$(jq -r '.wbridge.ip_discovery' "$J")" "$disc"
    printf "  %-24s %s -> %s\n" "arp_ignore_always:"  "$(jq -r '.wbridge.arp_ignore_always.enabled' "$J")" "$aia"
    printf "  %-24s %s -> %s\n" "moal.local_hairpin:" "$(jq -r 'if .wbridge.moal.local_hairpin == "" then "default(0)" else (.wbridge.moal.local_hairpin // "default(0)") end' "$J")" "$lhp_disp"
    printf "  %-24s %s -> %s\n" "eth_fallback:"       "$(jq -r '.wbridge.eth_fallback.enabled // "-"' "$J")" "$ef"
    if [ "$do_apply" != "apply" ]; then
        echo "  (dry-run — 적용: wifi {0|1} br profile $name apply)"
        return 0
    fi
    wifi_conf_json_lock "wbridge profile $name" || return 1
    cp "$J" "${J}.bak-profile" 2>/dev/null || true
    if jq --argjson pr "$pr" --argjson disc "$disc" --argjson aia "$aia" --arg lhp "$lhp" \
        --argjson ef "$ef" \
        '.wbridge.peer_route.enabled=$pr | .wbridge.ip_discovery=$disc |
         .wbridge.arp_ignore_always.enabled=$aia |
         .wbridge.moal.local_hairpin=(if $lhp=="" then "" else ($lhp|tonumber) end) |
         .wbridge.eth_fallback.enabled=$ef' \
        "$J" > "${J}.tmp"; then
        if ! wifi_json_object_ok "${J}.tmp"; then
            rm -f "${J}.tmp"
            echo "Error: profile '$name' not applied: jq output is not a single JSON object; $J left unchanged" >&2
            return 1
        fi
        mv "${J}.tmp" "$J"
        wifi_conf_json_unlock
        echo "  applied (backup: ${J}.bak-profile). 다음 부팅 시 적용."
        echo "  hairpin 은 runtime 즉시 반영 가능: echo ${lhp:-0} > /sys/module/moal/parameters/bridge_local_hairpin"
        echo "  적용 후 점검: wifi {0|1} br status"
    else
        rm -f "${J}.tmp"
        echo "Error: JSON update failed (config unchanged)" >&2
        return 1
    fi
}

# 공장 초기화 때 사용할 영구 토폴로지 selector만 다룬다. runtime profile과
# active wifi_init_conf.json은 건드리지 않으며, 명시적인 apply에만 기록한다.
_factory_profile() {
    local name="${1:-show}" action="${2:-}" extra="${3:-}"
    local selector="${WIFI_FACTORY_TOPOLOGY_PATH:-/usr/local/etc/wifi_factory_topology.json}"
    local helper="${WIFI_FACTORY_TOPOLOGY_SCRIPT:-}"
    local -a owner_args=()

    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: br factory-profile supports mlan0/mlan1 only" >&2
        return 2
    fi
    if [ -z "$helper" ]; then
        if [ -r /usr/local/scripts/wifi_factory_topology.py ]; then
            helper=/usr/local/scripts/wifi_factory_topology.py
        elif [ -r "$SCRIPT_DIR/wifi_factory_topology.py" ]; then
            helper="$SCRIPT_DIR/wifi_factory_topology.py"
        else
            echo "Error: wifi_factory_topology.py not found" >&2
            return 1
        fi
    fi
    if [ ! -r "$helper" ]; then
        echo "Error: factory topology helper is not readable: $helper" >&2
        return 1
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo "Error: python3 not installed" >&2
        return 1
    fi
    if [ -n "${WIFI_FACTORY_TOPOLOGY_OWNER_UID:-}" ]; then
        owner_args+=(--owner-uid "$WIFI_FACTORY_TOPOLOGY_OWNER_UID")
    fi
    if [ -n "${WIFI_FACTORY_TOPOLOGY_OWNER_GID:-}" ]; then
        owner_args+=(--owner-gid "$WIFI_FACTORY_TOPOLOGY_OWNER_GID")
    fi

    case "$name" in
        ""|show)
            if [ -n "$action" ] || [ -n "$extra" ]; then
                echo "Usage: wifi {0|1} br factory-profile [show|eth0-ip|peer-route] [apply]" >&2
                return 2
            fi
            python3 "$helper" read --path "$selector" "${owner_args[@]}"
            ;;
        eth0-ip|peer-route)
            if [ -n "$extra" ] || { [ -n "$action" ] && [ "$action" != "apply" ]; }; then
                echo "Usage: wifi {0|1} br factory-profile [show|eth0-ip|peer-route] [apply]" >&2
                return 2
            fi
            if [ "$action" != "apply" ]; then
                echo "$name (dry-run; selector unchanged)"
                return 0
            fi
            python3 "$helper" set --path "$selector" --topology "$name" "${owner_args[@]}"
            ;;
        *)
            echo "Error: unknown factory profile '$name' (eth0-ip|peer-route)" >&2
            return 2
            ;;
    esac
}

# wifi <0|1|mlan0|mlan1> br route {find|set|auto} : eth 유선 peer host route 탐색/등록
# peer_route=on인데 eth 미연결로 부팅해 누락된 peer host route(<peer>/32 dev eth0)를
# 이후 eth 연결 시 사후 등록한다. 두 독립 스크립트(탐색기/등록기)에 위임한다.
#   find [<subnet>] : peer IP 탐색만 (출력, route 무변경)
#   set  <ip>       : 주어진 IP로 route 등록
#   auto [<subnet>] : 탐색 후 정확히 1건이면 등록 (0/2+는 에러)
_bridge_route() {
    local verb="$1" arg="$2" iface="$3"
    local sdir="${WIFI_PEER_SCRIPT_DIR:-/usr/local/scripts}"
    local finder="$sdir/wifi_eth_peer_find.sh"
    local setter="$sdir/wifi_eth_peer_route.sh"
    case "$verb" in
        find)
            "$finder" "$arg" "$iface"
            ;;
        set)
            if [ -z "$arg" ]; then
                echo "Usage: wifi ${NUM:-0} br route set <ip>" >&2
                return 2
            fi
            "$setter" "$arg" "$iface"
            ;;
        auto)
            local peers frc cnt
            peers=$("$finder" "$arg" "$iface"); frc=$?
            # 탐색기 종료코드 구분: 0/1=정상(발견/미발견), 2/3=usage·링크down(이미 stderr 출력),
            # 그 외(127 스크립트 부재·126 권한 등)=비정상 → '미발견'으로 감추지 말고 원인 노출.
            case "$frc" in
                0|1) : ;;
                2|3) return "$frc" ;;
                *)   echo "br route auto: finder 오류 (exit $frc) — 스크립트/권한 확인" >&2; return "$frc" ;;
            esac
            cnt=$(printf '%s\n' "$peers" | grep -c .)
            if [ "$cnt" -eq 0 ]; then
                echo "br route auto: peer 미발견 (sweep 결과 없음). eth 링크/서브넷 확인 후 재시도하거나 'wifi ${NUM:-0} br route set <ip>'로 직접 지정하세요." >&2
                return 1
            elif [ "$cnt" -gt 1 ]; then
                echo "br route auto: 모호함 — $cnt개 발견. 하나를 골라 'wifi ${NUM:-0} br route set <ip>'로 지정하세요:" >&2
                printf '%s\n' "$peers" | sed 's/^/  /' >&2
                return 1
            fi
            "$setter" "$peers" "$iface"
            ;;
        *)
            echo "Usage: wifi {0|1|mlan0|mlan1} br route {find [<subnet>]|set <ip>|auto [<subnet>]}" >&2
            return 2
            ;;
    esac
}

# eth0 유선 장치 MAC 찾기 헬퍼를 부른다. $1=헬퍼 파일 이름, 나머지 인자는 받은 그대로(빈 문자열 포함)
# 넘겨 헬퍼가 판정하게 한다. 헬퍼·python3 가 없으면 4, 그 밖에는 헬퍼의 종료 코드를 그대로 돌려준다.
_peer_helper() {
    local helper="${WIFI_PEER_SCRIPT_DIR:-/usr/local/scripts}/$1"
    shift
    if [ ! -r "$helper" ]; then
        echo "Error: $helper not found" >&2
        return 4
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo "Error: python3 not installed" >&2
        return 4
    fi
    python3 "$helper" "$@"
}

# 듣기(#600): wired_peer_mac.py 가 eth0 수신 프레임만 관찰하며 링크·라우트·/tmp 파일을 바꾸지 않는다.
# `mac find` 의 기본 방식이고 spoof static 도 쓴다. 종료 코드는 헬퍼 것을 그대로 돌려준다:
#   0=후보 있음(stdout 한 줄 한 MAC), 1=없음(stdout 비어 있음), 2=사용법, 3=eth0 링크 down, 4=오류
_bridge_peer() {
    _peer_helper wired_peer_mac.py "$@"
}

MAC_FIND_USAGE="Usage: wifi {2|eth0} mac find [2..10] | mac find {0|ip} [IP] | mac find {1|link} [1..10]"

# wifi 2 mac find ... (#611): eth0 에 직결된 유선 장치 MAC 을 찾아 한 줄에 하나씩 출력한다. 등록은 `mac target` 이 따로 한다.
#   (옵션 없음)|[초]  듣기만 한다(기본 3초). 0·1 은 방식 선택이라 초로는 2..10 을 쓴다.
#   0|ip [IP]       ARP 로 찾는다(대상: 인자 → wbridge.eth_client_ip). 링크를 바꾸지 않는다.
#   1|link [초]     eth0 를 1초 내렸다 올려 장치가 알리게 하고, 캐리어부터 관찰한다(기본 10초).
#                   eth0 change lock 을 배타로 잡는다. 지워진 경로·고정 neigh 는 헬퍼(wired_peer_find.py)가 되돌린다.
# 종료 코드: 0=찾음 1=없음 2=사용법 3=eth0 링크 down 4=오류(link 가 이미 실행 중이면 busy 로 4).
_mac_find() {
    local mode="" rc net_dir flags up_before
    if [ "$IFACE" != eth0 ]; then
        echo "$MAC_FIND_USAGE (eth0 only)" >&2
        return 2
    fi
    if [ "$#" -ge 1 ]; then
        case "$1" in
            0|ip) mode=ip ;;
            1|link) mode=link ;;
        esac
    fi
    if [ -z "$mode" ]; then
        if [ "$#" -gt 1 ]; then
            echo "$MAC_FIND_USAGE" >&2
            return 2
        fi
        _bridge_peer "$@"
        return
    fi
    shift
    if [ "$#" -gt 1 ]; then
        echo "$MAC_FIND_USAGE" >&2
        return 2
    fi
    if [ "$mode" = ip ]; then
        _peer_helper wired_peer_find.py ip "$@"
        return
    fi
    if ! wifi_change_guard_acquire eth0 exclusive; then
        echo "Error: eth0 link change busy (another 'mac find link' is running)" >&2
        return 4
    fi
    # 헬퍼가 링크를 내린 채 죽었을 때(SIGKILL 등)를 대비해 실행 전후의 IFF_UP 을 본다. 실행 전에 올라가 있던
    # 링크만 올린다(운영자가 내려 둔 eth0 는 그대로 둔다). 경로·neigh 복원은 헬퍼 몫이다.
    net_dir="${WIRED_PEER_MAC_NET_DIR:-/sys/class/net}"
    up_before=0
    flags=$(cat "$net_dir/eth0/flags" 2>/dev/null) || flags=""
    if [[ "$flags" =~ ^0x[0-9a-fA-F]+$ ]] && [ $(( flags & 1 )) -eq 1 ]; then up_before=1; fi
    if _peer_helper wired_peer_find.py link "$@"; then rc=0; else rc=$?; fi
    flags=$(cat "$net_dir/eth0/flags" 2>/dev/null) || flags=""
    if [ "$up_before" = 1 ] && [[ "$flags" =~ ^0x[0-9a-fA-F]+$ ]] && [ $(( flags & 1 )) -eq 0 ]; then
        echo "Warning: eth0 was left down; bringing it up. eth0 routes (table 100, peer route) may stay missing until reboot" >&2
        ip link set eth0 up || true
    fi
    return "$rc"
}

# `wifi <iface> mon c help` (#577): 현장용 한국어 사용법. curses·장치 조회 없이 출력만 한다.
mon_compact_help() {
    cat <<'EOF'
wifi <0|1> mon c [초]   : 압축 모니터 (기본 1초마다 갱신, Ctrl-C 로 종료)
wifi <0|1> mon c help   : 이 도움말 (링크·인터넷 없이 읽을 수 있다)

[화면 순서] 위에서 아래로
  1) 헤더: 시각, RT(모니터를 켠 뒤 지난 시간)
  2) 링크: MAC/IP/GW, AP/BW/SSID/CH, TX/RX 전송률,
     RSSI, TX_FAIL·TX_RETRY(누적)
  3) 보드: ChUtil, Temp/Usage, Bridge 모드, MoalBr w2p/p2w(누적), IRQ
  4) [Upstream]: 유선 입력 -> 브리지 -> 무선 송신 큐 -> FW 송신 (아래)
  5) Scan/Down/Assoc/4-Way, beacon count, RoamAP
  6) Summary Log, Ping Log (장애 상세를 열면 이 자리에 상세가 나온다)
     터미널이 작아 Summary 를 놓을 자리가 없으면 Summary 앞 구분선 자리에
     '[Summary Log] hidden: terminal too small, need N rows' 한 줄로 접는다.
     N 행 이상으로 키우면 다시 보인다. MoalBr·IRQ 줄이 나오는 브리지 보드는
     80x24 콘솔에서 접힌다.

[Upstream 줄] 번호 1~4 는 업스트림 데이터가 지나가는 순서다.
  1 Wired RX <유선> : 유선 인터페이스 수신 pkt/s, Mbps (초당)
                      인터페이스 전체 트래픽이다(브리지 외 트래픽 포함).
  2 Bridge p2w      : 유선 -> 무선 방향 브리지 fwd/err/drop (초당)
                      act=1 이면 브리지 active
  3 TX qdisc <무선> : backlog = 지금 송신 큐에 쌓인 패킷 수 (현재값)
                      dropped = 큐가 가득 차서 버린 패킷 (초당)
    qdisc drops     : 최근 60초 qdisc 드롭 합계(pkt), 마지막으로
                      드롭이 늘어난 시각과 그때 늘어난 건수
  4 FW TX <무선>    : 펌웨어 송신 tx/retry/fail (초당)
                      wifi_logger 가 쓰는 link.json 의 mwlan_log 값이다.
  누적  = 드라이버 적재(부팅) 뒤의 합계
  초당  = 직전 표본과의 차이를 실제로 지난 시간으로 나눈 값
  현재값 = 읽은 순간의 값

[숫자 대신 나오는 표시]
  0      실제로 0 (변화 없음). 10 미만은 소수 한 자리로 보인다.
  wait   첫 표본이라 아직 초당 값이 없다
  reset  카운터가 줄었다(드라이버 재적재 등). 다음 표본부터 다시 계산
  stale  link.json 이 5초 넘게 갱신되지 않았다 -> wifi_logger 를 확인
  n/a    읽기 실패 (파일·명령 없음, 미연결, 형식이 다름)
  'in last Ns' 는 실제로 본 구간이다. 켠 지 60초가 안 됐거나 qdisc 읽기 실패·
  카운터 리셋 뒤에는 그때부터 다시 세므로 60보다 작다. 읽기 실패 중에는 n/a 다.

[최근 드롭 읽는 법]
  qdisc drops 의 합계가 0 이 아니면 최근 60초 안에 송신 큐 폐기가 있었다.
  'last drop' 시각을 수신 PC 의 손실 시각과 맞춰 본다. 이 값은 모니터를
  켜 둔 동안만 센다(켜기 전의 폐기는 누적 카운터에만 남는다).

[장애 상세] d 키로 열고, 다시 d 키로 닫는다.
  드라이버 debug(/proc/mwlan/.../debug)를 연 순간과 그 뒤 5초마다 읽는다.
  BE tx pending (q2) : 드라이버의 BE 송신 대기 패킷 (현재값)
                       기본 WMM 순서에서 q2 가 BE 다. q0..q3 원값을 함께 보인다.
  host->card tx fail : 호스트 -> 무선 카드 송신 실패 (누적, +N 은 직전 읽기 대비)
  FW cmd timeout     : FW 명령 타임아웃 (누적)
  타임아웃이 한 번이라도 기록된 상태에서는 debug 를 읽을 때마다 드라이버가
  커널 로그(dmesg)에 오류 줄을 남긴다. 상세는 필요할 때만 열어 둔다.
  자리가 모자라면 상세가 위로 올라와 Scan·Roam 줄과 [Upstream] 끝부분을
  덮는다. 링크·보드 줄까지 덮어야 하는 작은 터미널에서는
  '[Detail] terminal too small' 한 줄만 보이고 debug 를 읽지 않는다.
  d 외의 키는 무시한다. 키를 눌러도 갱신 주기(초당 값의 기준)는 그대로다.
  창 크기를 바꾸면 값을 다시 읽지 않고 화면만 바로 다시 그린다.

[카운터를 세는 곳]
  qdisc dropped : 커널 무선 송신 큐(tc qdisc)가 버린 패킷.
                  보드 자신의 송신 등 브리지 외 트래픽도 포함한다.
  P2W err       : 브리지가 무선 송신 큐에 넣지 못한 패킷. 큐가 가득 차서
                  버린 패킷은 qdisc dropped 와 P2W err 에 함께 잡히므로
                  두 값을 더하지 않는다.
  P2W drop      : 브리지가 큐에 넣기 전에 스스로 버린 패킷(브리지 비활성 등)
  TX_RETRY      : 펌웨어 재전송 횟수(dot11RetryCount). 재시도 뒤 성공할 수
                  있으므로 손실과 같지 않다.
  TX_FAIL       : 재시도 끝에 보내지 못한 프레임. 링크 줄의 TX_FAIL 은
                  iw station 의 tx failed, Upstream 4 의 fail 은 FW 의
                  dot11FailedCount 다.
  P2W fwd, FW tx: 보드가 큐에 넣거나 펌웨어가 보낸 개수일 뿐이다. 어느
                  데이터(순번)인지 알 수 없고, AP 가 그 프레임을 받아
                  유선으로 넘겼는지도 보드에서는 확인할 수 없다.

[판독 예시] 손실 시점에 보이는 값 -> 의미와 다음 확인
  1) 송신 PC 는 보내는데 1 Wired RX pkt/s 가 거의 0
     -> 송신 PC, 유선 케이블·포트, 보드 유선 입력을 확인한다.
        Wired RX 는 인터페이스 전체 트래픽이다.
  2) Wired RX 는 유지되는데 2 Bridge fwd 가 급감
     -> 브리지 act 와 P2W drop·err 를 확인한다.
  3) FW retry/s 가 늘고 qdisc backlog 가 쌓인 뒤 dropped 가 증가
     -> 보드 무선 송신 큐에서 실제 폐기가 발생했다. 같은 시각의 P2W err 와
        대조하고 두 값을 중복 합산하지 않는다.
  4) P2W fwd 와 FW tx 가 계속 늘고 큐 드롭은 0 인데 수신 PC 가 멈춤
     -> 시각을 기록한다. AP 의 무선 수신은 해당 데이터 순번의 Block Ack 로,
        유선 전달은 AP LAN 포트 미러에서 같은 iperf UDP 순번으로 확인한다.
EOF
}

# `wifi <iface> net ...` — iface를 떼어 두고 아래 net 분기로 넘긴다. iface가 없으면 전체 대상이다.
NET_IFACE=""
if [ "${2:-}" = net ] && NET_IFACE=$(resolve_iface "$1"); then
    shift
fi

case "$1" in
  0 | mlan0)
    IFACE="mlan0"
    NFACE="mlan1"
    NUM=0
    ;;
  1 | mlan1)
    IFACE="mlan1"
    NFACE="mlan0"
    NUM=1
    ;;
  2 | eth0)
    IFACE="eth0"
    NFACE=""
    NUM=2
    ;;
  info)
    show_info all
    exit 0
    ;;
  help | -h | --help)
    usage_text
    exit 0
    ;;
  set)
    case "$2" in
      fem)
        CAL_VAL="cts/WlanCalData_ext_a0.conf"
        PWR_VAL="/lib/firmware/cts/txpwrlimit_cfg_9098_a0.conf"
        ;;
      azure)
        CAL_VAL="cts/azure/cal_data.conf"
        PWR_VAL="/lib/firmware/cts/azure/txpwrlimit_cfg_9098.conf"
        ;;
      *)
        usage_bad_value set "$2"
        ;;
    esac
    echo "Updating configuration to $2 profile..."
    update_json_global "CAL_DATA_CFG" "$CAL_VAL" "TXPWRLIMIT_PATH" "$PWR_VAL" || exit 1
    echo "Updated in $WIFI_INIT_CONF_JSON:"
    echo "  CAL_DATA_CFG    = $CAL_VAL"
    echo "  TXPWRLIMIT_PATH = $PWR_VAL"
    note_global_apply CAL_DATA_CFG cal TXPWRLIMIT_PATH txpwr
    exit 0
    ;;
  mfg)
    BUS_TYPE=sdio  # i.MX93(SDIO) 전용(#551): 펌웨어는 SD9098 계열만 있다
    BT=$(jq -r '.global.BLUETOOTH.enable // false' "$WIFI_INIT_CONF_JSON" 2>/dev/null || echo "false")
    if [ "$2" == "0" ] || [ "$2" == "off" ]; then
        if [ "$BT" == "true" ]; then FW_NAME="cts/sduart9098_combo_v1.bin"
        else FW_NAME="cts/sd9098_wlan_v1.bin"; fi
        wifi_mfg_write 2 0 "$FW_NAME" || exit 1
    elif [ "$2" == "1" ] || [ "$2" == "on" ]; then
        if [ "$BT" == "true" ]; then FW_NAME="cts/sduart9098_combo.bin"
        else FW_NAME="cts/sd9098_wlan.bin"; fi
        wifi_mfg_write 2 1 "$FW_NAME" || exit 1
    else
        usage_bad_value mfg "$2"
    fi
    echo "Updated (BUS_TYPE=$BUS_TYPE, BLUETOOTH=$BT):"
    echo "  fw_name=${FW_NAME}"
    echo "  mfg_mode=$2"
    wifi_mfg_reboot_note
    exit 0
    ;;
  cal)
    # 반입·FW 적용·출력보다 설정 잠금을 먼저 잡는다(#604). 바쁘면 아무것도 바꾸지 않고 끝난다.
    wifi_conf_json_lock "global.CAL_DATA_CFG" || exit 1
    CAL_DATA_CFG=$2
    if [[ "$CAL_DATA_CFG" == *.conf ]]; then
        CAL_DATA_CFG=$(stage_custom_calibration "$CAL_DATA_CFG") || exit 1
    elif [[ "$CAL_DATA_CFG" == "2" ]]; then
        CAL_DATA_CFG="cts/WlanCalData_ext_RD.conf"
    elif [[ "$CAL_DATA_CFG" == "1" ]]; then
        CAL_DATA_CFG="cts/WlanCalData_ext.conf"
    elif [[ "$CAL_DATA_CFG" == "0" ]]; then
        CAL_DATA_CFG=""
    else
        usage_bad_value cal "$2"
    fi
    echo "Updated:"
    echo "  CAL_DATA_CFG=$CAL_DATA_CFG"
    # 종전엔 성공/실패 무관하게 exit 1이라 종료코드가 아무것도 구분하지 못했다 →
    # update_json_global의 실제 결과를 전파한다.
    update_json_global "CAL_DATA_CFG" "$CAL_DATA_CFG" || exit 1
    note_global_apply CAL_DATA_CFG cal
    exit 0
    ;;
  txpwr | txpwrlimit)
    # 반입·FW 적용·출력보다 설정 잠금을 먼저 잡는다(#604). 바쁘면 아무것도 바꾸지 않고 끝난다.
    wifi_conf_json_lock "global.TXPWRLIMIT_PATH" || exit 1
    if [ "$2" == "no" ] || [ "$2" == "0" ]; then
        TXPWRLIMIT_PATH=""
    elif [ "$2" == "default" ] || [ "$2" == "1" ]; then
        TXPWRLIMIT_PATH="/lib/firmware/cts/txpwrlimit_cfg_9098.conf"
    elif [ "$2" == "low" ] || [ "$2" == "2" ]; then
        TXPWRLIMIT_PATH="/lib/firmware/cts/txpwrlimit_cfg_9098_low.conf"
    elif [ "$2" == "test" ] || [ "$2" == "3" ]; then
        TXPWRLIMIT_PATH="/lib/firmware/cts/txpwrlimit_cfg_9098_org.conf"
    elif [[ "$2" == *.conf ]]; then
        # cp 실패를 무시하면 없는 파일을 가리키는 송신출력 정책이 persist된다.
        if [ ! -f "$2" ]; then
            echo "Error: txpwrlimit conf not found: '$2'" >&2
            exit 1
        fi
        _txpwr_basename=$(basename "$2")
        # 이미 /lib/firmware/cts 안의 파일이면 cp가 "same file"로 1을 반환 → -ef로 제외.
        if [ ! "$2" -ef "/lib/firmware/cts/$_txpwr_basename" ] \
            && ! cp "$2" "/lib/firmware/cts/$_txpwr_basename"; then
            echo "Error: failed to stage '$2' into /lib/firmware/cts" >&2
            exit 1
        fi
        TXPWRLIMIT_PATH="/lib/firmware/cts/$_txpwr_basename"
    else
        usage_bad_value txpwr "$2"
    fi
    echo "Updated:"
    echo "  TXPWRLIMIT_PATH=$TXPWRLIMIT_PATH"
    # 종전엔 성공/실패 무관하게 exit 1 → 실제 결과를 전파한다.
    update_json_global "TXPWRLIMIT_PATH" "$TXPWRLIMIT_PATH" || exit 1
    note_global_apply TXPWRLIMIT_PATH txpwr
    # 새 정책의 .bak을 즉시 동기화하여 다음 부팅의 self-healing 사각지대 제거
    if [ -n "$TXPWRLIMIT_PATH" ] && [ -s "$TXPWRLIMIT_PATH" ]; then
        cp "$TXPWRLIMIT_PATH" "${TXPWRLIMIT_PATH}.bak" 2>/dev/null \
            && sync "${TXPWRLIMIT_PATH}.bak" 2>/dev/null || sync
    fi
    exit 0
    ;;
  ant)
    if [ "$2" == "internal" ] || [ "$2" == "0" ]; then
        wifi 0 down
        wifi 1 down
        sleep 1
        echo "set to internal antenna mode"
        echo 0 > /sys/class/leds/SW_SEL1/brightness
        echo 1 > /sys/class/leds/SW_SEL2/brightness
    elif [ "$2" == "external" ] || [ "$2" == "1" ]; then
        wifi 0 down
        wifi 1 down
        sleep 1
        echo "set to external antenna mode"
        echo 1 > /sys/class/leds/SW_SEL1/brightness
        echo 0 > /sys/class/leds/SW_SEL2/brightness
    else
        usage_bad_value ant "$2"
    fi
    exit 0
    ;;
  stand)
    if [[ "$2" == "4" ]] || [[ "$2" == "n" ]] || [[ "$2" == "N" ]] || [[ "$2" == "ht" ]] || [[ "$2" == "HT" ]]; then
        VAL="n"
    elif [[ "$2" == "5" ]] || [[ "$2" == "ac" ]] || [[ "$2" == "AC" ]] || [[ "$2" == "vht" ]] || [[ "$2" == "VHT" ]]; then
        VAL="ac"
    elif [[ "$2" == "6" ]] || [[ "$2" == "ax" ]] || [[ "$2" == "AX" ]] || [[ "$2" == "he" ]] || [[ "$2" == "HE" ]]; then
        VAL="ax"
    else
        usage_bad_value stand "$2"
    fi

    # 종전엔 성공/실패 무관하게 exit 1 → 실제 결과를 전파한다.
    update_json_global "STANDARD" "$VAL" || exit 1
    echo "STANDARD updated to $VAL in $WIFI_INIT_CONF_JSON"
    note_global_apply STANDARD standard
    exit 0
    ;;
  net)
    # 'ip'가 전역(ip apply)과 per-iface(ip <addr>)로 중복돼 'wifi 0 ip apply'가
    # 주소 슬롯으로 떨어지던 문제를 네임스페이스 분리로 해소한다.
    case "${2:-}" in
      apply|status)
        if [ -n "${3:-}" ]; then
            if [ -n "$NET_IFACE" ]; then
                echo "Error: unexpected argument '$3' — wifi <iface> net $2" >&2
                exit 1
            fi
            NET_IFACE=$(resolve_iface "$3") || {
                echo "Error: unknown iface '$3' (0|1|2|mlan0|mlan1|eth0)" >&2
                exit 1
            }
            echo "Notice: 'wifi net $2 $3'는 deprecated — 'wifi $3 net $2'(동일 동작)를 사용하세요." >&2
        fi
        ;;
      restart)
        if [ -n "$NET_IFACE" ]; then
            echo "Error: net restart는 전체 대상이다 — 'wifi net restart' 또는 'wifi <iface> net apply'" >&2
            exit 1
        fi
        ;;
    esac
    case "${2:-}" in
      apply)
        # networkctl reload로 .network를 다시 읽고, 지정한 iface는 변경이 없어도
        # reconfigure한다. reload는 .network가 바뀐 다른 인터페이스도 함께 reconfigure한다
        # (systemd 254 보드에서 확인). 바뀐 것이 없는 인터페이스는 전체 재시작(net restart)과
        # 달리 끊기지 않는다(무선으로 붙어 작업 중일 때 스스로 끊기는 사고 방지).
        # networkctl reconfigure는 systemd v244+ — 구버전에서 무작정 부르면 실패하므로
        # capability-gate 후 전체 재시작으로 폴백한다.
        if command -v networkctl >/dev/null 2>&1 \
            && networkctl --help 2>&1 | grep -q reconfigure; then
            if ! networkctl reload; then
                echo "Error: networkctl reload failed" >&2
                exit 1
            fi
            if [ -n "$NET_IFACE" ]; then
                if networkctl reconfigure "$NET_IFACE"; then
                    echo "$NET_IFACE reconfigured (saved .network changes of other interfaces are applied too)"
                    exit 0
                fi
                echo "Error: networkctl reconfigure $NET_IFACE failed" >&2
                exit 1
            fi
            echo "networkd config reloaded (saved .network changes are applied to their interfaces — use 'wifi <iface> net apply' to reconfigure an unchanged link)"
            exit 0
        fi
        echo "Notice: networkctl reconfigure unavailable (systemd < 244) — falling back to full restart" >&2
        echo "Notice: all networkd-managed interfaces will be briefly interrupted" >&2
        if systemctl restart systemd-networkd; then
            echo "systemd-networkd restarted"
            exit 0
        fi
        echo "Error: systemd-networkd restart failed" >&2
        exit 1
        ;;
      restart)
        echo "Notice: all networkd-managed interfaces will be briefly interrupted" >&2
        echo "restarting systemd-networkd to apply ip configuration..."
        if systemctl restart systemd-networkd; then
            echo "systemd-networkd restarted"
            exit 0
        fi
        echo "Error: systemd-networkd restart failed" >&2
        exit 1
        ;;
      status)
        # persist(.network) vs runtime 대조 — 이 둘이 어긋나는 것이 ip/gt 오타의
        # 증상이다(파일에는 써졌지만 networkd가 무효값이라 버린 상태).
        for _if in ${NET_IFACE:-mlan0 mlan1 eth0}; do
            _nconf=$(find_network_conf "$_if") || _nconf=""
            _p_addr=""; _p_gw=""
            if [ -n "$_nconf" ]; then
                _p_addr=$(grep -oP '(?<=^Address=).*' "$_nconf" 2>/dev/null | head -1)
                _p_gw=$(grep -oP '(?<=^Gateway=).*' "$_nconf" 2>/dev/null | head -1)
            fi
            _r_addr=$(ip -4 addr show "$_if" 2>/dev/null | grep -oP '(?<=inet\s)\d+(\.\d+){3}/\d+' | head -1)
            _r_gw=$(ip -4 route show default dev "$_if" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="via") {print $(i+1); exit}}')
            echo "$_if:"
            printf "  %-8s persist=%-22s runtime=%s\n" "Address" "${_p_addr:--}" "${_r_addr:--}"
            printf "  %-8s persist=%-22s runtime=%s\n" "Gateway" "${_p_gw:--}" "${_r_gw:--}"
            if [ -n "$_p_addr" ] && ! is_valid_ipv4_cidr "$_p_addr"; then
                echo "  WARN     persist된 Address '$_p_addr'는 유효하지 않음 — networkd가 이 줄을 버린다"
            fi
            if [ -n "$_p_gw" ] && ! is_valid_ipv4 "$_p_gw"; then
                echo "  WARN     persist된 Gateway '$_p_gw'는 유효하지 않음 — networkd가 이 줄을 버린다"
            fi
        done
        exit 0
        ;;
      *)
        echo "Usage: wifi [iface] net apply  : 저장된 .network 변경 반영 — 저장만 해 둔 다른 iface 변경도 함께 (systemd<244면 전체 재시작 폴백)" >&2
        echo "       wifi net restart        : systemd-networkd 전체 재시작 (전체 networkd 관리 인터페이스 일시 중단)" >&2
        echo "       wifi [iface] net status : persist(.network) vs runtime 주소/게이트웨이 대조" >&2
        exit 1
        ;;
    esac
    ;;
  ip)
    # wifi N ip {addr}로 persist한 .network 설정을 실제 반영
    if [ "$2" = "apply" ]; then
        # net 네임스페이스로 이관됨 — 기존 스크립트/손버릇이 깨지지 않도록 별칭 유지.
        # 동작은 종전과 동일한 전체 재시작(= net restart)이다.
        echo "Notice: 'wifi ip apply'는 deprecated — 'wifi net restart'(동일 동작) 또는" >&2
        echo "        'wifi <iface> net apply'(저장된 변경이 없는 다른 iface는 안 끊김)를 사용하세요." >&2
        echo "Notice: all networkd-managed interfaces will be briefly interrupted" >&2
        echo "restarting systemd-networkd to apply ip configuration..."
        if systemctl restart systemd-networkd; then
            echo "systemd-networkd restarted"
            exit 0
        else
            echo "Error: systemd-networkd restart failed" >&2
            exit 1
        fi
    else
        # 자체 exit 1 하지만, 명시적 exit로 의도를 못박는다
        usage_bad_value ip "$2"
        exit 2
    fi
    ;;
  log)
    LOG_BASE="${WIFI_LOG_BASE:-/var/log/cantops}"
    if [ "${2:-}" == "system" ]; then
        exec "$WIFI_LOGGER_CONTROL_SH" system "${3:-}"
    elif [ "$2" == "dump" ]; then
        if [ ! -d "$LOG_BASE" ]; then
            echo "Error: $LOG_BASE not found" >&2
            exit 1
        fi
        case "${3:-all}" in
            all) ;;
            today) wifi_log_dump_today; exit $? ;;
            *) echo "Error: invalid log dump scope '$3' (expected: all|today)" >&2; exit 1 ;;
        esac
        if ! command -v tar >/dev/null 2>&1; then
            echo "Error: tar not installed" >&2
            exit 1
        fi
        ARCHIVE="$(pwd)/cantops_log_$(date +%Y%m%d_%H%M%S).tar.gz"
        # backup/ 은 `wifi backup` 이 만든 /etc·/usr/local 사본이라 무선 비밀번호가 들어 있다.
        # 로그를 넘길 때 함께 나가지 않게 뺀다. 로그 폴더에 남은 예전 묶음도 0.8.18 까지는 backup/ 을
        # 담았으므로 뺀다(파일은 그대로 둔다). 이 패턴은 pwd 가 로그 폴더일 때 만드는 중인 묶음도 뺀다.
        LOG_NAME="$(basename "$LOG_BASE")"
        tar -czf "$ARCHIVE" --exclude='cantops_log_*.tar.gz' --exclude="$LOG_NAME/backup" \
            -C "$(dirname "$LOG_BASE")" "$LOG_NAME"
        rc=$?
        # rc=1: GNU tar 는 읽는 중에 파일이 바뀐 경고(pwd가 cantops 하위일 때 등)라 아카이브가 정상이고,
        # 보드의 BusyBox tar 는 쓰기 실패도, 읽는 중에 파일이 줄어 중간에 그만둔 것도 1 이다. 뒤의 경우는
        # 압축이 정상으로 닫혀 gzip -t 로는 모른다. 묶음을 끝까지 읽어 보고 가른다.
        if [ "$rc" -eq 0 ] || { [ "$rc" -eq 1 ] && tar -tzf "$ARCHIVE" >/dev/null 2>&1; }; then
            echo "Compressed $LOG_BASE to $ARCHIVE"
            if [ -d "$LOG_BASE/backup" ]; then
                echo "Skipped $LOG_BASE/backup (config backups may contain passwords)"
            fi
            if [ -n "$(find "$LOG_BASE/" -name 'cantops_log_*.tar.gz' ! -name "${ARCHIVE##*/}")" ]; then
                echo "Skipped earlier dumps in $LOG_BASE (cantops_log_*.tar.gz may contain passwords)"
            fi
            exit 0
        else
            rm -f "$ARCHIVE"
            echo "Error: tar failed (rc=$rc)" >&2
            exit 1
        fi
    elif [ "$2" == "clear" ]; then
        # 대상 로그(#462) 비우기. today(기본)=현재 파일 truncate, all=회전본·압축본도 삭제.
        # rsyslog 소유 로그는 truncate 뒤 HUP으로 재오픈해야 sparse hole 없이 비워진다.
        case "${3:-today}" in
            today|all) wifi_log_clear "${3:-today}"; exit $? ;;
            *) echo "Error: invalid log clear scope '$3' (expected: today|all)" >&2; exit 1 ;;
        esac
    elif [ "$2" == "reset" ]; then
        # 전체 로그 초기화(#462): clear all + journald 날짜별 스냅샷·err/ 삭제.
        # 상태 파일(json/, base_mac, .fake-hwclock.data)과 journald 커서는 남긴다.
        wifi_log_clear reset
        exit $?
    else
        usage_bad_value log "$2"
    fi
    ;;
  backup)
    BACKUP_DIR=/var/log/cantops/backup
    echo "backup to $BACKUP_DIR..."
    /usr/local/scripts/backup.sh "$BACKUP_DIR"
    exit $?
    ;;
  "")
    usage
    ;;
  *)
    usage_error "unknown command or interface '$1'" "$1"
    ;;
esac

if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ] && [ "$IFACE" != "eth0" ]; then
    usage
fi

# Queries remain available during a manual fallback. Runtime mutations share a
# gate with OPC; the connect owning fallback holds it exclusively until cleanup.
if [ "$IFACE" = mlan0 ] || [ "$IFACE" = mlan1 ]; then
    CHANGE_GUARD=1
    CHANGE_GUARD_MODE=shared
    case "${2:-}" in
        connect|freq|ssid|psk|stage-psk|key)
            wifi_connect_fallback_load "$IFACE" || exit 1
            CHANGE_GUARD=1
            if [ "$2" = stage-psk ] || [ "$2" = psk ] || [ "$2" = key ]; then
                CHANGE_GUARD_MODE=exclusive
            elif [ "$2" = connect ] && [ "${3:-}" = --no-save ]; then
                CHANGE_GUARD_MODE=exclusive
            elif [ "$2" = connect ] \
               && { [ "$CONNECT_FALLBACK_ENABLED" = 1 ] \
                    || [ "${FTPCMD_RUNTIME_PSK:-0}" = 1 ] \
                    || [ -e "$WIFI_RUN_DIR/${IFACE}.runtime-switch-in-progress" ] \
                    || [ -L "$WIFI_RUN_DIR/${IFACE}.runtime-switch-in-progress" ] \
                    || [ -e "$WIFI_RUN_DIR/${IFACE}.runtime-psk.active" ] \
                    || [ -L "$WIFI_RUN_DIR/${IFACE}.runtime-psk.active" ]; }; then
                CHANGE_GUARD_MODE=exclusive
            fi
            ;;
        info|status|mon|'') CHANGE_GUARD=0 ;;
        txpwr|txpwrlimit)
            case "${3:-}" in
                status) CHANGE_GUARD=0 ;;
                # Serialize the reset, per-rate writes and per-interface state update.
                set|auto) CHANGE_GUARD_MODE=exclusive ;;
            esac ;;
        mode|bw|rate|mcs|nss|antcfg|standard|ip)
            case "${3:-}" in ''|get) CHANGE_GUARD=0 ;; esac ;;
        mscan)
            [ "${3:-}" != get ] || CHANGE_GUARD=0 ;;
        mac)
            # mac find 는 eth0 전용이라 무선 iface 에서는 사용법 오류로 끝난다(#611).
            [ "${3:-}" != find ] || CHANGE_GUARD=0 ;;
        roam)
            case "${3:-}" in
                '') CHANGE_GUARD=0 ;;
                th) [ -n "${5:-}" ] || CHANGE_GUARD=0 ;;
                diff|gate) [ -n "${4:-}" ] || CHANGE_GUARD=0 ;;
            esac ;;
        br)
            case "${3:-}" in
                status) CHANGE_GUARD=0 ;;
                txq) [ -n "${4:-}" ] || CHANGE_GUARD=0 ;;
                profile|factory-profile)
                    [ "${5:-}" = apply ] || CHANGE_GUARD=0 ;;
                route)
                    case "${4:-}" in ''|get|show|status|find) CHANGE_GUARD=0 ;; esac ;;
            esac ;;
        log)
            case "${3:-}" in ''|status) CHANGE_GUARD=0 ;; esac ;;
    esac
    if [ "$CHANGE_GUARD" = 1 ] && ! wifi_change_guard_acquire "$IFACE" "$CHANGE_GUARD_MODE"; then
        echo "Error: configuration/connection change busy for $IFACE" >&2
        exit 6
    fi
    case "${2:-}" in
        psk|key)
            for _stage_state in runtime-psk runtime-psk.active runtime-switch-in-progress; do
                if [ -e "$WIFI_RUN_DIR/${IFACE}.${_stage_state}" ] \
                   || [ -L "$WIFI_RUN_DIR/${IFACE}.${_stage_state}" ]; then
                    echo "Error: runtime credential transaction is pending for $IFACE" >&2
                    exit 6
                fi
            done
            ;;
    esac
fi

case "$2" in
  info)
    show_info "$IFACE"
    exit 0
    ;;
  "")
    show_info "$IFACE"
    exit 0
    ;;
  restart)
    echo "restart WPA service for $IFACE..."
    wifi_scan_transition_lock_acquire "$IFACE" \
        || { echo "Error: scan/association transition busy for $IFACE" >&2; exit 6; }
    # 이미 accepted된 native scan은 먼저 취소한다. supplicant wedge로 quiesce가
    # 불가능해도 heavy recovery 자체를 막지 않는다; FD7 아래 stop이 scan owner를 종료한다.
    wifi_wpa_abort_scan_quiesce "$IFACE" \
        || logger -p local0.warning "[$tag:$LINENO] [$IFACE] native scan did not quiesce before forced WPA restart"
    wifi_wpa_run_child systemctl stop "wpa_supplicant@$IFACE" \
        || { echo "Error: failed to stop WPA service for $IFACE" >&2; exit 7; }
    wifi_wpa_run_child sleep 1
    # 앞서 센 시작 횟수를 지운다. 틀린 설정으로 한도에 걸린 유닛도 고친 뒤 바로 시작된다(#679).
    # systemd 가 이미 내려놓은 유닛이면 지울 것이 없어 실패한다. 그때도 시작은 한다.
    wifi_wpa_run_child systemctl reset-failed "wpa_supplicant@$IFACE" 2>/dev/null || true
    wifi_wpa_run_child systemctl start "wpa_supplicant@$IFACE" \
        || { echo "Error: failed to start WPA service for $IFACE" >&2; exit 7; }
    wifi_wpa_wait_completed_under_transition "$IFACE" \
        || { echo "Error: WPA association not completed after restart for $IFACE" >&2; exit 8; }
    exit 0
    ;;
  start | up)
    echo "Starting WPA service for $IFACE..."
    wifi_scan_transition_lock_acquire "$IFACE" \
        || { echo "Error: scan/association transition busy for $IFACE" >&2; exit 6; }
    # start/up is idempotent for an already-running supplicant.  The activity
    # decision is made under FD7, and this path deliberately leaves any native
    # scan and the current association epoch untouched.  Recovery callers use
    # `wifi connect` (lightweight) or `wifi restart` (heavyweight) instead.
    if wifi_wpa_run_child systemctl is-active --quiet "wpa_supplicant@$IFACE"; then
        echo "WPA service already active for $IFACE; scan/association unchanged"
        exit 0
    fi
    wifi_wpa_abort_scan_quiesce "$IFACE" \
        || logger -p local0.warning "[$tag:$LINENO] [$IFACE] native scan quiesce unavailable before WPA start"
    # restart 와 같은 이유로 센 횟수를 지운다(#679).
    wifi_wpa_run_child systemctl reset-failed "wpa_supplicant@$IFACE" 2>/dev/null || true
    wifi_wpa_run_child systemctl start "wpa_supplicant@$IFACE" \
        || { echo "Error: failed to start WPA service for $IFACE" >&2; exit 7; }
    wifi_wpa_wait_completed_under_transition "$IFACE" \
        || { echo "Error: WPA association not completed after start for $IFACE" >&2; exit 8; }
    exit 0
    ;;
  stop | down)
    echo "Stopping WPA service for $IFACE..."
    wifi_scan_transition_lock_acquire "$IFACE" \
        || { echo "Error: scan/association transition busy for $IFACE" >&2; exit 6; }
    wifi_wpa_abort_scan_quiesce "$IFACE" \
        || logger -p local0.warning "[$tag:$LINENO] [$IFACE] native scan did not quiesce before forced WPA stop"
    wifi_wpa_run_child systemctl stop "wpa_supplicant@$IFACE" \
        || { echo "Error: failed to stop WPA service for $IFACE" >&2; exit 7; }
    exit 0
    ;;
  status)
    systemctl status wpa_supplicant@$IFACE
    ;;
  br)
    if [ "$3" == "0" ] || [ "$3" == "down" ] || [ "$3" == "stop" ]; then
        echo "stop bridge for $IFACE..."
        systemctl stop wifi_bridge@$IFACE
    elif [ "$3" == "1" ] || [ "$3" == "up" ] || [ "$3" == "start" ]; then
        echo "start bridge for $IFACE..."
        # 5분에 3번이라는 시작 한도에 걸리지 않게 앞서 센 횟수를 지운다(#679). restart 도 같다.
        systemctl reset-failed wifi_bridge@$IFACE 2>/dev/null
        systemctl start wifi_bridge@$IFACE
    elif [ "$3" == "restart" ]; then
        echo "restart bridge for $IFACE..."
        systemctl reset-failed wifi_bridge@$IFACE 2>/dev/null
        systemctl restart wifi_bridge@$IFACE
    elif [ "$3" == "status" ]; then
        _bridge_status "$IFACE"
    elif [ "$3" == "profile" ]; then
        _bridge_profile "${4:-}" "${5:-}"
    elif [ "$3" == "factory-profile" ]; then
        _factory_profile "${4:-}" "${5:-}" "${6:-}"
    elif [ "$3" == "route" ]; then
        _bridge_route "${4:-}" "${5:-}" "$IFACE"
    elif [ "$3" == "txq" ]; then
        # wifi 0 br txq     → 설정값(wbridge.optimize.wlan_txqueuelen)과 현재 큐 길이 표시
        # wifi 0 br txq 512 → persist + 조건이 맞으면 무재시작 runtime 적용
        if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
            echo "Error: br txq supports mlan0/mlan1 only" >&2
            exit 1
        fi
        if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
            echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
            exit 1
        fi
        if ! command -v jq >/dev/null 2>&1; then
            echo "Error: jq not installed" >&2
            exit 1
        fi
        TXQ="${4:-}"
        if ! TXQ_OLD=$(jq -r '.wbridge.optimize.wlan_txqueuelen // "unset"' "$WIFI_INIT_CONF_JSON"); then
            echo "Error: failed to read wbridge.optimize.wlan_txqueuelen from $WIFI_INIT_CONF_JSON" >&2
            exit 1
        fi
        if [ -z "$TXQ" ]; then
            TXQ_RT=$(ip -o link show dev "$IFACE" 2>/dev/null | sed -n 's/.* qlen \([0-9][0-9]*\).*/\1/p' | head -n 1)
            echo "$IFACE wbridge.optimize.wlan_txqueuelen = ${TXQ_OLD} (config)"
            if [ -z "$TXQ_RT" ]; then
                echo "runtime: n/a"
            else
                echo "runtime: ${TXQ_RT}"
                if [ "$TXQ_OLD" != "$TXQ_RT" ]; then
                    echo "Note: runtime differs from config; applied at bridge start (engine=moal, optimize enabled, STA) or by 'wifi $IFACE br txq <N>'"
                fi
            fi
            exit 0
        fi
        # 문자열 전체를 [[ =~ ]] 로 본다 — grep 은 줄 단위라 개행이 붙은 값('5\n')을 통과시키고,
        # 그러면 뒤의 숫자 비교가 오류로 거짓이 되어 64 미만 값이 저장됐다.
        # 앞자리 0 은 거부한다 — 범위 검사는 10진수로 읽지만 ip 는 8진수로 읽는다(0064 → 52).
        if ! [[ "$TXQ" =~ ^[1-9][0-9]*$ ]] || [ "${#TXQ}" -gt 5 ] || [ "$TXQ" -lt 64 ] || [ "$TXQ" -gt 10000 ]; then
            echo "Error: txq must be an integer in 64..10000 (got '$TXQ')" >&2
            exit 1
        fi
        update_json_wbridge_txq "$TXQ" || exit 1
        echo "$IFACE wbridge.optimize.wlan_txqueuelen: ${TXQ_OLD} -> ${TXQ} (persist)"
        # runtime 은 moal STA 브리지가 실제로 도는 경우에만 건드린다 — 그 밖엔 다음 브리지 시작 때 적용.
        TXQ_WHY=""
        TXQ_ENGINE=$(jq -r '.wbridge.engine // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null)
        TXQ_BRIF=$(jq -r '.wbridge.bridge_iface // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null)
        TXQ_OPT=$(jq -r '.wbridge.optimize.enabled // false' "$WIFI_INIT_CONF_JSON" 2>/dev/null)
        if [ "$TXQ_ENGINE" != "moal" ]; then
            TXQ_WHY="engine is not moal"
        elif [ "$TXQ_BRIF" != "$IFACE" ]; then
            TXQ_WHY="bridge_iface is not $IFACE"
        elif [ "$TXQ_OPT" != "true" ]; then
            TXQ_WHY="optimize disabled"
        elif [[ "$(iw dev "$IFACE" info 2>/dev/null)" != *"type managed"* ]]; then
            TXQ_WHY="interface is not STA"
        elif ! systemctl is-active --quiet "wifi_bridge@$IFACE"; then
            TXQ_WHY="bridge not running"
        fi
        if [ -n "$TXQ_WHY" ]; then
            echo "runtime: not applied (${TXQ_WHY}) — saved; applied at bridge start (engine=moal, optimize enabled, STA)"
            exit 0
        fi
        if ip link set dev "$IFACE" txqueuelen "$TXQ"; then
            echo "runtime applied: $IFACE txqueuelen=${TXQ}"
            exit 0
        fi
        echo "Error: wbridge.optimize.wlan_txqueuelen=${TXQ} saved but not applied (ip link set failed)" >&2
        exit 1
    elif [ "$3" == "moal" ] || [ "$3" == "pcap" ] || [ "$3" == "tpacket" ]; then
        if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
            echo "Error: br {moal|pcap|tpacket} supports mlan0/mlan1 only" >&2
            exit 1
        fi
        if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
            echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
            exit 1
        fi
        if ! command -v jq >/dev/null 2>&1; then
            echo "Error: jq not installed" >&2
            exit 1
        fi
        wifi_conf_json_lock "wbridge.engine" || exit 1
        if jq --arg i "$IFACE" --arg e "$3" '.wbridge.bridge_iface = $i | .wbridge.engine = $e' "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp"; then
            if ! wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp"; then
                rm -f "${WIFI_INIT_CONF_JSON}.tmp"
                echo "Error: wbridge.engine not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
                exit 1
            fi
            mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"
            wifi_conf_json_unlock
            echo "wbridge updated: bridge_iface=$IFACE engine=$3 (다음 wifi up/부팅 시 적용)"
        else
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: wbridge JSON update failed" >&2
            exit 1
        fi
    else
        usage_bad_value br "$3"
    fi
    ;;
  roam)
    # 같은 SSID 안의 BSS 전환 전용(wpa_cli roam, 무중단). 다른 SSID 로의 망 전환은
    # 재연결을 동반하므로 `wifi <iface> connect <ssid>` 의 역할이고 여기서 하지 않는다.
    # wifi 0 roam            → 현재 SSID의 AP 리스트만 표시
    # wifi 0 roam 0          → 현재 AP 제외 최고 RSSI로 자동 로밍
    # wifi 0 roam 1~N        → RSSI 순서 N번째 AP로 로밍
    # wifi 0 roam th         → 로밍 RSSI 임계값 표시 (2G/5G)
    # wifi 0 roam th 5G -70  → roaming.DEFAULT_TH_5G=-70 (persist) + SIGHUP 즉시 반영(무재시작)
    # wifi 0 roam th 2G -70  → roaming.DEFAULT_TH_2G=-70
    # wifi 0 roam diff       → 후보 AP 최소 RSSI 이득(DIFF_TH) 표시
    # wifi 0 roam diff 3     → roaming.DIFF_TH=3 (persist) + SIGHUP 즉시 반영(무재시작)
    # wifi 0 roam gate       → good-signal 리셋 게이트 현재값 표시
    # wifi 0 roam gate on    → GOOD_SIGNAL_RESET_GATE.enable=true (현장 kill-switch)
    ROAM_ARG="${3:-}"
    if [ "$ROAM_ARG" = "th" ]; then
        if [ "$IFACE" = "eth0" ]; then
            echo "Error: roam th is for wlan interfaces (mlan0/mlan1)" >&2
            exit 1
        fi
        # 표시 경로도 파일 부재를 "unset"으로 오인하지 않도록 선확인 (파손 시 jq 파스 에러는 가시화)
        if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
            echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
            exit 1
        fi
        BAND=$(echo "${4:-}" | tr 'a-z' 'A-Z')
        case "$BAND" in
            2G|2) TH_KEY="DEFAULT_TH_2G" ;;
            5G|5) TH_KEY="DEFAULT_TH_5G" ;;
            "")
                # 밴드 미지정 → 현재값 모두 표시
                th2=$(jq -r ".${IFACE}.roaming.DEFAULT_TH_2G // \"unset\"" "$WIFI_INIT_CONF_JSON")
                th5=$(jq -r ".${IFACE}.roaming.DEFAULT_TH_5G // \"unset\"" "$WIFI_INIT_CONF_JSON")
                echo "$IFACE roam threshold: 2G=${th2} 5G=${th5} (dBm)"
                exit 0
                ;;
            *)
                echo "Usage: wifi {0|1|mlan0|mlan1} roam th {2G|5G} [rssi]" >&2
                exit 1
                ;;
        esac
        RSSI="${5:-}"
        if [ -z "$RSSI" ]; then
            cur=$(jq -r ".${IFACE}.roaming.${TH_KEY} // \"unset\"" "$WIFI_INIT_CONF_JSON")
            echo "$IFACE roaming.${TH_KEY} = ${cur} (dBm)"
            exit 0
        fi
        # 음수 정수 -100..-1 만 허용 (양수/비정수/범위밖 거부)
        # 문자열 전체를 [[ =~ ]] 로 보고 범위 조건은 && 로 잇는다. grep 은 줄 단위라 개행이 붙은
        # 값('-150\n')을 통과시켰고, || 로 이으면 [ 가 정수로 못 읽는 값(개행·자릿수 초과)의
        # 오류가 '범위 안'으로 읽혀 그대로 저장됐다(#520). && 에서는 그 오류가 거부가 된다.
        if ! { [[ "$RSSI" =~ ^-[0-9]+$ ]] && [ "$RSSI" -ge -100 ] 2>/dev/null && [ "$RSSI" -le -1 ] 2>/dev/null; }; then
            echo "Error: rssi must be a negative integer in -100..-1 (got '$RSSI')" >&2
            exit 1
        fi
        # 표시용 이전값도 조회 실패를 구분한다 — 파손 JSON 에서 빈 값이 되면 출력이
        # " -> -70 (persist)" 처럼 이전값 없이 찍혀 혼란스럽다(roam diff 와 동일 패턴).
        if ! OLD=$(jq -r ".${IFACE}.roaming.${TH_KEY} // \"unset\"" "$WIFI_INIT_CONF_JSON"); then
            echo "Error: failed to read ${IFACE}.roaming.${TH_KEY} from $WIFI_INIT_CONF_JSON" >&2
            exit 1
        fi
        update_json_roaming_int "$IFACE" "$TH_KEY" "$RSSI" || exit 1
        echo "$IFACE roaming.${TH_KEY}: ${OLD} -> ${RSSI} (persist)"
        # 종전엔 여기서 wpa_supplicant conf 의 `#!TH_` 마커가 JSON 을 덮어쓴다고 경고했다.
        # wifi_roam.py 가 그 마커를 더는 읽지 않으므로(임계 소스 = JSON 단일) 경고를 제거한다
        # — 남겨두면 이제는 사실이 아닌 안내가 된다.
        # 반영 실패(SIGHUP+restart 모두 실패)는 persist 성공과 별개로 비0 종료 —
        # 자동화가 "저장됐으나 미반영" 상태를 감지할 수 있어야 한다.
        reload_roam_daemon "$IFACE" || exit 1
        exit 0
    fi
    if [ "$ROAM_ARG" = "diff" ]; then
        if [ "$IFACE" = "eth0" ]; then
            echo "Error: roam diff is for wlan interfaces (mlan0/mlan1)" >&2
            exit 1
        fi
        # 표시 경로도 파일 부재를 "unset"으로 오인하지 않도록 선확인 (파손 시 jq 파스 에러는 가시화)
        if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
            echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
            exit 1
        fi
        DIFF="${4:-}"
        if [ -z "$DIFF" ]; then
            # jq 실패(파손 JSON·읽기 불가)를 "unset" 과 구분한다 — 실패인데 빈 값을
            # 정상 출력하고 exit 0 이면 조회 실패를 호출자가 감지할 수 없다.
            if ! cur=$(jq -r ".${IFACE}.roaming.DIFF_TH // \"unset\"" "$WIFI_INIT_CONF_JSON"); then
                echo "Error: failed to read ${IFACE}.roaming.DIFF_TH from $WIFI_INIT_CONF_JSON" >&2
                exit 1
            fi
            echo "$IFACE roaming.DIFF_TH = ${cur} (dB)"
            # 조회 시에도 위험 설정이면 환기 — 시험 후 되돌리지 않은 상태를 알아채게 한다.
            if [ "$cur" -le 1 ] 2>/dev/null; then
                echo "Warning: DIFF_TH=${cur} is a test-only setting (roam thrashing); revert after testing" >&2
            fi
            exit 0
        fi
        # 0..30 정수만 허용 (음수/비정수/범위밖 거부). DIFF_TH 는 '현재 AP 대비 최소 RSSI
        # 이득'이라 음수는 의미가 없고(더 나쁜 AP로 로밍), 30 이상은 사실상 로밍 금지다.
        # 문자열 전체 검사와 && 조건은 roam th 와 같은 이유다(#520).
        if ! { [[ "$DIFF" =~ ^[0-9]+$ ]] && [ "$DIFF" -le 30 ] 2>/dev/null; }; then
            echo "Error: diff must be an integer in 0..30 (got '$DIFF')" >&2
            exit 1
        fi
        # 표시용 이전값도 조회 실패를 구분한다 — 파손 JSON 에서 빈 값이 되면 출력이
        # " -> 3 (persist)" 처럼 이전값 없이 찍혀 혼란스럽다(조회 경로와 동일 패턴).
        if ! OLD=$(jq -r ".${IFACE}.roaming.DIFF_TH // \"unset\"" "$WIFI_INIT_CONF_JSON"); then
            echo "Error: failed to read ${IFACE}.roaming.DIFF_TH from $WIFI_INIT_CONF_JSON" >&2
            exit 1
        fi
        update_json_roaming_int "$IFACE" "DIFF_TH" "$DIFF" || exit 1
        echo "$IFACE roaming.DIFF_TH: ${OLD} -> ${DIFF} (persist)"
        # 반영 실패(SIGHUP+restart 모두 실패)는 persist 성공과 별개로 비0 종료 —
        # 자동화가 "저장됐으나 미반영" 상태를 감지할 수 있어야 한다.
        reload_roam_daemon "$IFACE" || exit 1
        # 낮은 값은 측정 요동(동일 AP 연속 관측 |ΔRSSI| p90=1dB)과 구분되지 않는 이득으로도
        # 로밍해 진동이 급증한다 — 실측 재생 기준 DIFF_TH=1 은 8 대비 로밍 2.28배, 10초 미만
        # 간격 로밍 0→54건. 시험용 설정이므로 되돌리기를 잊지 않도록 경고한다.
        # 반영까지 성공한 뒤에 출력한다 — 미반영으로 종료하는 경우엔 이 경고가 오히려
        # "적용됐다"는 오해를 준다.
        if [ "$DIFF" -le 1 ]; then
            echo "Warning: DIFF_TH=${DIFF} is a test-only setting (roam thrashing); revert after testing" >&2
        fi
        exit 0
    fi
    if [ "$ROAM_ARG" = "gate" ]; then
        # good-signal 리셋 게이트 — 신호 양호 분기에서 backoff streak 리셋을
        # "위치가 실제로 변했을 때만" 허용한다(GOOD_SIGNAL_RESET_GATE).
        if [ "$IFACE" = "eth0" ]; then
            echo "Error: roam gate is for wlan interfaces (mlan0/mlan1)" >&2
            exit 1
        fi
        if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
            echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
            exit 1
        fi
        GATE_SUB="${4:-}"
        if [ -z "$GATE_SUB" ]; then
            # JSON 에 키가 없으면 데몬은 wifi_roam.py 의 기본값을 쓴다. 종전엔 그 경우를
            # "unset" 으로만 찍어 **실제 적용값을 알 수 없었다**(gate on 은 enable 만 넣으므로
            # 흔한 상태다). 적용 중인 값과 그 출처를 함께 보여준다.
            if ! GEN=$(gate_effective "$IFACE" enable "$GATE_DEF_ENABLE"); then
                echo "Error: failed to read ${IFACE}.roaming.GOOD_SIGNAL_RESET_GATE from $WIFI_INIT_CONF_JSON" >&2
                exit 1
            fi
            echo "$IFACE roam gate: enable=${GEN} delta_db=${GATE_FIXED_DELTA_DB}(fixed) post_roam_grace_sec=${GATE_FIXED_GRACE_SEC}(fixed)"
            exit 0
        fi
        case "$GATE_SUB" in
            on|off)
                [ "$GATE_SUB" = "on" ] && GVAL=true || GVAL=false
                update_json_roaming_section "$IFACE" "GOOD_SIGNAL_RESET_GATE" "enable" "$GVAL" || exit 1
                echo "$IFACE roaming.GOOD_SIGNAL_RESET_GATE.enable = ${GVAL} (persist)"
                ;;
            *)
                echo "Usage: wifi {0|1|mlan0|mlan1} roam gate [on|off] (delta=2dB, grace=40s fixed)" >&2
                exit 1
                ;;
        esac
        reload_roam_daemon "$IFACE" || exit 1
        exit 0
    fi
    if [ -z "$ROAM_ARG" ]; then
        python3 /usr/local/logger/passive_roam.py --iface $IFACE
    else
        python3 /usr/local/logger/passive_roam.py $ROAM_ARG --iface $IFACE
    fi
    ;;
  stat)
    # stat 로거(wifi_logger_stat@)는 mlan0·mlan1 에만 있다 — 다른 iface 의 플래그·설정은 읽는 쪽이 없다.
    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: stat reset/interval supports mlan0/mlan1 only" >&2
        exit 1
    fi
    case "${3:-}" in
      reset)
        # wifi_logger_stat.py 가 연결된 주기마다 플래그를 보고 처리한 뒤 지운다(끊겨 있으면 다음 연결 때).
        # iface 플래그는 그 iface 로거의 AP 전체, MAC 플래그는 그 AP 만 비운다. 로거는 소문자 MAC 으로 찾는다.
        _stat_flag_dir="${WIFI_STAT_FLAG_DIR:-/tmp}"
        TARGET_MAC="${4:-}"
        if [ -n "$TARGET_MAC" ]; then
            if ! [[ "$TARGET_MAC" =~ ^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$ ]]; then
                echo "Error: invalid MAC address '$TARGET_MAC'" >&2; exit 1
            fi
            TARGET_MAC="${TARGET_MAC,,}"
            touch "$_stat_flag_dir/wifi_stat_reset_${TARGET_MAC}"
            echo "stat reset requested for MAC $TARGET_MAC on $IFACE"
        else
            touch "$_stat_flag_dir/wifi_stat_init_f_$IFACE"
            echo "stat reset requested for all APs on $IFACE"
        fi
        ;;
      interval)
        if [ -z "${4:-}" ]; then
            echo "Usage: wifi <iface> stat interval <seconds>"
            exit 1
        fi
        INTERVAL_SEC="$4"
        # 0은 매 iteration마다 통계를 리셋시켜 stat.log가 영영 누적되지 않는다
        # ("positive"라고 안내하면서 0을 통과시키던 버그). 10#은 08 같은 8진수 오인 방지.
        # 범위는 산술이 아니라 [ 로 보고 && 로 잇는다. 산술은 64비트에서 값이 돌아
        # 2^64+1 이 1초로 저장됐고(#521), [ 는 넘치는 값을 오류로 내므로 거부가 된다.
        # 상한 2147483647초(약 68년)는 '사실상 리셋 안 함'으로 쓰기에 충분하다.
        if ! { [[ "$INTERVAL_SEC" =~ ^[0-9]+$ ]] && [ "$INTERVAL_SEC" -ge 1 ] 2>/dev/null && [ "$INTERVAL_SEC" -le 2147483647 ] 2>/dev/null; }; then
            echo "Error: interval must be an integer in 1..2147483647 (seconds)" >&2
            exit 1
        fi
        INTERVAL_SEC=$((10#$INTERVAL_SEC))
        # jq 나 mv 가 실패하면(깨진·없는 설정, 임시 파일을 못 씀) 원래 파일을 그대로 두고
        # 실패를 알린다. 결과를 보지 않고 mv 하면 빈 출력이 설정 파일 전체를 덮었다(#525).
        # 빈 설정·공백뿐인 설정은 jq 가 아무것도 내지 않고 0 으로 끝나므로 출력이 비었는지도 본다.
        # 문서가 둘인 설정은 출력도 둘이라 `[ -s ]` 를 지나므로 JSON 객체 하나인지도 본다(#536).
        wifi_conf_json_lock "$IFACE.logger.stat_reset_interval_sec" || exit 1
        if jq --argjson v "$INTERVAL_SEC" \
                --arg iface "$IFACE" \
                '.[$iface].logger.stat_reset_interval_sec = $v' \
                "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp" \
           && [ -s "${WIFI_INIT_CONF_JSON}.tmp" ] \
           && wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp" \
           && mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"; then
            wifi_conf_json_unlock
            echo "stat_reset_interval_sec set to ${INTERVAL_SEC}s for $IFACE in $WIFI_INIT_CONF_JSON"
        else
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: failed to update stat_reset_interval_sec in $WIFI_INIT_CONF_JSON" >&2
            exit 1
        fi
        ;;
      *)
        echo "Usage: wifi <iface> stat reset [mac]"
        echo "       wifi <iface> stat interval <seconds>"
        exit 1
        ;;
    esac
    ;;
  mon)
    shift 2
    if [ $# -eq 2 ] && { [ "$1" = c ] || [ "$1" = compact ]; } && [ "$2" = help ]; then
        mon_compact_help
        exit 0
    fi
    MON_ARGS=""
    MON_COMPACT=""
    MON_INTERVAL="1"
    while [ $# -gt 0 ]; do
        case "$1" in
            c|compact)   MON_COMPACT="--compact" ;;
            # 띄어 쓴 값(--roam-display 10)을 갱신 주기로 읽지 않게 옵션과 함께 넘긴다.
            --path|--interval|--summary-lines|--ping-lines|--roam-display)
                MON_ARGS="$MON_ARGS $1"
                if [ $# -gt 1 ]; then
                    MON_ARGS="$MON_ARGS $2"
                    shift
                fi
                ;;
            [0-9]*)      MON_INTERVAL="$1" ;;
            -*)          MON_ARGS="$MON_ARGS $1" ;;
            *)           MON_ARGS="$MON_ARGS $1" ;;
        esac
        shift
    done
    echo "monitor link for $IFACE with interval $MON_INTERVAL sec ${MON_COMPACT:+(compact)}"
    python3 /usr/local/logger/wifi_link_monitor.py $IFACE --interval $MON_INTERVAL $MON_COMPACT $MON_ARGS
    ;;
  txpwr | txpwrlimit)
    case "${3:-}" in
        set|status|auto)
            txpwr_runtime "${@:3}"
            exit $?
            ;;
    esac
    # 반입·FW 적용·출력보다 설정 잠금을 먼저 잡는다(#604). 바쁘면 아무것도 바꾸지 않고 끝난다.
    wifi_conf_json_lock "$IFACE.TXPWRLIMIT_PATH" || exit 1
    if [ "$3" == "no" ] || [ "$3" == "0" ]; then
        echo "no txpwrlimit for $IFACE"
        CONF=""; TXPWR_PERSIST="none"
    elif [ "$3" == "default" ] || [ "$3" == "1" ]; then
        echo "default txpwrlimit for $IFACE"
        CONF=/lib/firmware/cts/txpwrlimit_cfg_9098.conf; TXPWR_PERSIST="$CONF"
    elif [ "$3" == "low" ] || [ "$3" == "2" ]; then
        echo "low txpwrlimit for $IFACE"
        CONF=/lib/firmware/cts/txpwrlimit_cfg_9098_low.conf; TXPWR_PERSIST="$CONF"
    elif [ "$3" == "test" ] || [ "$3" == "3" ]; then
        echo "test txpwrlimit for $IFACE"
        CONF=/lib/firmware/cts/txpwrlimit_cfg_9098_org.conf; TXPWR_PERSIST="$CONF"
    elif [[ "$3" == *.conf ]]; then
        # cp 실패를 무시하면 없는 파일을 가리키는 송신출력 정책이 persist된다.
        if [ ! -f "$3" ]; then
            echo "Error: txpwrlimit conf not found: '$3'" >&2
            exit 1
        fi
        _txpwr_basename=$(basename "$3")
        # 이미 /lib/firmware/cts 안의 파일이면 cp가 "same file"로 1을 반환 → -ef로 제외.
        if [ ! "$3" -ef "/lib/firmware/cts/$_txpwr_basename" ] \
            && ! cp "$3" "/lib/firmware/cts/$_txpwr_basename"; then
            echo "Error: failed to stage '$3' into /lib/firmware/cts" >&2
            exit 1
        fi
        CONF="/lib/firmware/cts/$_txpwr_basename"; TXPWR_PERSIST="$CONF"
    else
        usage_bad_value txpwr "$3"
    fi
    if [ -n "$CONF" ]; then
        echo "txpwrlimit set to $CONF for $IFACE"
        mlanutl "$IFACE" hostcmd "$CONF" txpwrlimit_2g_cfg_set > /dev/null 2>&1
        mlanutl "$IFACE" hostcmd "$CONF" txpwrlimit_5g_cfg_set_sub0 > /dev/null 2>&1
        mlanutl "$IFACE" hostcmd "$CONF" txpwrlimit_5g_cfg_set_sub1 > /dev/null 2>&1
        mlanutl "$IFACE" hostcmd "$CONF" txpwrlimit_5g_cfg_set_sub2 > /dev/null 2>&1
        mlanutl "$IFACE" hostcmd "$CONF" txpwrlimit_5g_cfg_set_sub3 > /dev/null 2>&1
    fi
    update_json_iface "$IFACE" "TXPWRLIMIT_PATH" "$TXPWR_PERSIST" || exit 1
    echo "TXPWRLIMIT_PATH persisted as '$TXPWR_PERSIST' for $IFACE"
    # 새 정책의 .bak을 즉시 동기화하여 다음 부팅 self-healing 사각지대 제거
    if [ -n "$CONF" ] && [ -s "$CONF" ]; then
        cp "$CONF" "${CONF}.bak" 2>/dev/null && sync "${CONF}.bak" 2>/dev/null || sync
    fi
    ;;
  config)
    # 임의 moal 파라미터를 쓰는 탈출구라 키 allowlist는 두지 않는다(미지의 키는
    # 드라이버 conf 파서가 조용히 무시하므로 부팅을 깨지 않는다). 형식 오타만 잡는다.
    _CFG_KEY="${3:-}"; _CFG_VAL="${4:-}"
    if [ -z "$_CFG_KEY" ] || [ -z "$_CFG_VAL" ]; then
        echo "Usage: wifi <iface> config <key> <value>" >&2
        exit 1
    fi
    if ! [[ "$_CFG_KEY" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
        echo "Error: invalid config key '$_CFG_KEY' (expected identifier: [a-zA-Z_][a-zA-Z0-9_]*)" >&2
        exit 1
    fi
    # 값의 개행 거부 — wifi_config.py가 "{key}={val}\n"으로 그대로 삽입하므로,
    # 값에 개행이 있으면 임의의 moal 파라미터 줄이 추가로 박힌다(아래 mfg_mode
    # 차단을 값 쪽으로 우회하는 경로).
    case "$_CFG_VAL" in
        *[$'\n\r']*) echo "Error: config value에 개행 문자 불가" >&2; exit 1 ;;
    esac
    # mfg_mode는 fw_name과 반드시 짝을 맞춰야 한다. 단독으로 켜면 MFG 프로파일
    # 가드(wifi_checker/services/apply_enabled/reboot_policy)가 정상 펌웨어 상태에서
    # 발동해 STA가 조용히 죽는다 — 짝을 맞춰주는 전용 커맨드로 유도.
    if is_secret_name "$_CFG_KEY"; then
        echo "Error: '$_CFG_KEY' is not a driver parameter; use 'wifi $1 psk <password>' to set the Wi-Fi password" >&2
        exit 1
    fi
    if [ "$_CFG_KEY" == "mfg_mode" ]; then
        echo "Error: use 'wifi $1 mfg {on|off}' instead — setting mfg_mode alone desyncs fw_name" >&2
        exit 1
    fi
    if ! python3 /usr/local/logger/wifi_config.py "$1" "$_CFG_KEY" "$_CFG_VAL"; then
        echo "Error: config $_CFG_KEY not written for $IFACE" >&2
        exit 1
    fi
    echo "config $_CFG_KEY value set to $_CFG_VAL for $IFACE"
    # wifi_init.sh apply_mod_para_from_json 이 드라이버를 올리기 전에 다시 쓰는 키. fw_name 은 SD9098_0 이 다를 때만 고친다.
    case "$_CFG_KEY:$NUM" in
        net_rx:*|mgmt_hex_dump:*|bridge_mode:*|dev_cap_mask:*|cal_data_cfg:*|fw_name:[02])
            echo "Note: wifi_init rewrites $_CFG_KEY from wifi_init_conf.json at every start, so this value is not used." >&2
            ;;
        *) note_apply "reboot." ;;
    esac
    ;;
  mac)
    if [ "$3" == "base" ] || [ "$3" == "0" ]; then
        # write_mac.sh:26도 같은 검사를 하지만, 오타는 여기서 먼저 잡아야
        # 아래 성공 메시지가 거짓말을 하지 않는다.
        if ! is_valid_mac "${4:-}"; then
            echo "Error: invalid MAC address '${4:-}' (expected unicast XX:XX:XX:XX:XX:XX)" >&2
            exit 1
        fi
        # 성공 보고는 실제 기록 이후에 — write_mac.sh는 .link 기록 실패 등으로도
        # 1을 반환하므로 그 결과를 삼키지 않는다.
        if ! /usr/local/scripts/write_mac.sh "$IFACE" "$4"; then
            echo "Error: write_mac.sh failed for $IFACE (base mac not written)" >&2
            exit 1
        fi
        echo "base mac set to $4 for $IFACE"
        note_base_mac_apply "$IFACE"
    elif [ "$3" == "target" ] || [ "$3" == "1" ]; then
        if [ "$IFACE" == "eth0" ]; then
            echo "Error: eth0 does not support target mac"
            exit 1
        fi
        # 이 경로는 무검증이었다: 빈 값은 spoof dynamic과 같은 상태를 만들고,
        # 쓰레기 값은 설정 JSON 에 그대로 저장됐다(부팅 때 wifi_init.sh 가 형식 검사로
        # 버리고 base 로 폴백한다).
        if ! is_valid_mac "${4:-}"; then
            echo "Error: invalid MAC address '${4:-}' (expected unicast XX:XX:XX:XX:XX:XX)" >&2
            # 브리지 iface 가 아니면 spoof dynamic 은 target 만 비우고 mac_mode 는 그대로다. 그런 iface 는
            # 부팅 때 target 대신 base MAC 을 쓴다(wifi_init.sh 1152·1153행, #604).
            MAC_HINT_BRIDGE=$(wifi_mac_bridge_iface 2>/dev/null) || MAC_HINT_BRIDGE=""
            if [ "$MAC_HINT_BRIDGE" = "$IFACE" ]; then
                echo "       target 을 비우고 동적 복제(mac_mode=dynamic)로 되돌리려면: wifi $1 spoof dynamic" >&2
            elif [ -n "$MAC_HINT_BRIDGE" ]; then
                echo "       $IFACE 는 브리지 인터페이스가 아니어서(wbridge.bridge_iface=$MAC_HINT_BRIDGE) 부팅 때 target 을 쓰지 않고 base MAC 을 쓴다. 저장된 target 을 비우려면: wifi $1 spoof dynamic" >&2
            else
                echo "       저장된 target 을 비우려면: wifi $1 spoof dynamic" >&2
            fi
            exit 1
        fi
        update_json_mac "$IFACE" "target" "$4" || exit 1
        echo "target mac set to $4 for $IFACE"
        # target 만 저장한다. 부팅 때 쓰이지 않는 설정이면 알린다(#597).
        if MAC_NOTE_BRIDGE=$(wifi_mac_bridge_iface) && MAC_NOTE_MODE=$(wifi_mac_mode); then
            wifi_mac_target_notice "$IFACE" "$MAC_NOTE_BRIDGE" "$MAC_NOTE_MODE"
        fi
    elif [ "$3" == "find" ]; then
        _mac_find "${@:4}"
        exit $?
    else
        usage_bad_value mac "$3"
    fi
    ;;
  cal)
    # 반입·FW 적용·출력보다 설정 잠금을 먼저 잡는다(#604). 바쁘면 아무것도 바꾸지 않고 끝난다.
    wifi_conf_json_lock "$IFACE.CAL_DATA_CFG" || exit 1
    CAL_VAL="$3"
    if [[ "$CAL_VAL" == *.conf ]]; then
        CAL_VAL=$(stage_custom_calibration "$CAL_VAL") || exit 1
    elif [[ "$CAL_VAL" == "2" ]]; then
        CAL_VAL="cts/WlanCalData_ext_RD.conf"
    elif [[ "$CAL_VAL" == "1" ]]; then
        CAL_VAL="cts/WlanCalData_ext.conf"
    elif [[ "$CAL_VAL" == "0" ]] || [[ "$CAL_VAL" == "none" ]] || [[ "$CAL_VAL" == "None" ]]; then
        CAL_VAL="none"
    else
        usage_bad_value cal "$3"
    fi
    update_json_iface "$IFACE" "CAL_DATA_CFG" "$CAL_VAL" || exit 1
    echo "CAL_DATA_CFG updated to '$CAL_VAL' for $IFACE in $WIFI_INIT_CONF_JSON"
    note_iface_radio_apply
    ;;
  mfg)
    BUS_TYPE=sdio  # i.MX93(SDIO) 전용(#551): 펌웨어는 SD9098 계열만 있다
    BT=$(jq -r '.global.BLUETOOTH.enable // false' "$WIFI_INIT_CONF_JSON" 2>/dev/null || echo "false")
    if [ "$3" == "off" ] || [ "$3" == "0" ]; then
        if [ "$BT" == "true" ]; then FW_NAME="cts/sduart9098_combo_v1.bin"
        else FW_NAME="cts/sd9098_wlan_v1.bin"; fi
        wifi_mfg_write "$1" 0 "$FW_NAME" || exit 1
        echo "mfg_mode set to off for $IFACE (BUS_TYPE=$BUS_TYPE, BLUETOOTH=$BT)"
        wifi_mfg_reboot_note
    elif [ "$3" == "on" ] || [ "$3" == "1" ]; then
        if [ "$BT" == "true" ]; then FW_NAME="cts/sduart9098_combo.bin"
        else FW_NAME="cts/sd9098_wlan.bin"; fi
        wifi_mfg_write "$1" 1 "$FW_NAME" || exit 1
        echo "mfg_mode set to on for $IFACE (BUS_TYPE=$BUS_TYPE, BLUETOOTH=$BT)"
        wifi_mfg_reboot_note
    else
        usage_bad_value mfg "$3"
    fi
    ;;
  spoof)
    # 부팅 때 MAC 결정 방식은 wbridge.mac_mode 가 정한다. target 만 바꾸면 출력과 달리 방식은
    # 그대로였다(#597). 브리지 iface 면 둘을 함께 쓴다.
    # eth0 는 부팅 때 base MAC 만 쓰므로 mac target 처럼 받지 않는다(#604). 관찰도 하지 않는다.
    if [ "$IFACE" == "eth0" ]; then
        echo "Error: eth0 does not support spoof (eth0 uses its base MAC at boot)" >&2
        exit 1
    fi
    if [ "$3" == "dynamic" ] || [ "$3" == "0" ]; then
        update_json_spoof "$IFACE" "" "dynamic" || exit 1
        echo "spoofing mode set to dynamic for $IFACE"
    elif [ "$3" == "static" ] || [ "$3" == "1" ]; then
        # 부팅 때 남은 파일은 부팅 탐색을 하지 않는 장치에는 없고, 부팅 뒤 장치를 바꾸면 낡는다(#603).
        # 지금 eth0 에 보이는 유선 장치가 정확히 하나일 때만 기록한다.
        spoof_static_peer_mac "$IFACE" || exit 1
        update_json_spoof "$IFACE" "$SPOOF_MAC" "static" || exit 1
        echo "spoofing mode set to static for $IFACE (mac=$SPOOF_MAC)"
    else
        usage_bad_value spoof "$3"
    fi
    wifi_mac_target_notice "$IFACE" "$SPOOF_BRIDGE_IFACE" ""
    ;;
  freq)
    set -euo pipefail
    shift 2
    CONF="$WPA_CONF_DIR/wpa_supplicant-${IFACE}.conf"
    if [ ! -f "$CONF" ]; then echo "not found: $CONF" >&2; exit 1; fi
    wifi_wpa_conf_lock_acquire "$IFACE" \
        || { echo "Error: failed to lock $CONF" >&2; exit 1; }
    wifi_connect_fallback_capture "$IFACE" "$CONF" || exit 1
    FREQS=()
    # to_freq_mhz는 비숫자 토큰을 그대로 되돌려주고 1000 미만 정수를 5000+5*v로
    # 매핑한다 → 재검사가 없으면 freq_list=abc(파싱 실패로 주파수 핀 해제) 나
    # freq_list=6000(존재하지 않는 채널)이 conf에 박힌 채 부팅을 넘긴다.
    for arg in "$@"; do
        _f="$(wifi_wpa_child_call to_freq_mhz_checked "$arg")" || exit 1
        FREQS+=( "$_f" )
    done
    [ ${#FREQS[@]} -eq 0 ] && { echo "configure freq not exist" >&2; exit 1; }
    FREQ_STR="${FREQS[*]}"
    TMP_FILE="$(wifi_wpa_child_exec mktemp)"
    trap 'wifi_wpa_run_child rm -f "$TMP_FILE"; wifi_wpa_run_child sync 2>/dev/null || true' EXIT
    if ! wifi_wpa_run_child_call wifi_wpa_conf_render_canonical "$CONF" "$TMP_FILE" "$FREQ_STR"; then
        echo "Error: failed to render canonical frequency policy in $CONF" >&2
        exit 1
    fi
    wifi_wpa_run_child_call safe_install_sync "$TMP_FILE" "$CONF"
    echo "global/block freq_list configured $FREQ_STR in $CONF"
    note_wpa_apply "Until then roaming already scans the new list."
    ;;
  ssid)
    set -euo pipefail
    shift 2
    CONF="$WPA_CONF_DIR/wpa_supplicant-${IFACE}.conf"
    if [ ! -f "$CONF" ]; then echo "not found: $CONF" >&2; exit 1; fi
    wifi_wpa_conf_lock_acquire "$IFACE" \
        || { echo "Error: failed to lock $CONF" >&2; exit 1; }
    wifi_connect_fallback_capture "$IFACE" "$CONF" || exit 1
    if [ $# -lt 1 ]; then echo "usage: wifi <iface> ssid <NEW_SSID>" >&2; exit 1; fi
    if wifi_wpa_run_child_call wifi_wpa_conf_is_multi_topology "$IFACE" "$CONF"; then
        echo "Error: $CONF 는 Mode A 또는 다중 network topology입니다." >&2
        echo "       SSID 전환은 boot-latched owner policy에 따라 자동 처리됩니다." >&2
        echo "       SSID 없이 'wifi <iface> connect'를 실행하면 현재 network 재연결을 요청합니다." >&2
        exit 1
    fi
    NEW_SSID="$1"
    SSID_CONF_VALUE=$(wifi_wpa_child_call wifi_ssid_to_conf_value "$NEW_SSID") || {
        echo "Error: SSID must be valid UTF-8, 1-32 bytes, without C0 controls or DEL" >&2
        exit 1
    }
    # busybox awk가 ENVIRON 미지원이면 SSID가 ""로 silent 손상(awk exit 0 → 성공 오인)
    # → 적용 전 ENVIRON 지원을 사전 검증(connect 경로와 동일 규약).
    SSID_ENVIRON_PROBE=ok wifi_wpa_run_child awk 'BEGIN { exit(ENVIRON["SSID_ENVIRON_PROBE"] == "ok" ? 0 : 1) }' </dev/null \
        || { echo "Error: awk lacks ENVIRON support — cannot apply ssid safely" >&2; exit 1; }
    TMP_FILE="$(wifi_wpa_child_exec mktemp)"
    # active ssid= → 치환 / #ssid=(주석)만 있으면 주석 해제 후 설정 / 둘 다 없으면 network 블록 끝에 append.
    # (블록 인지 방식은 connect 경로와 동일 — 주석처리된 설정도 확실히 반영. 블록당 done 1회.)
    # 직렬화는 wifi_ssid_to_conf_value 가 고른다 — 안전하면 따옴표(사람이 읽는다),
    # SSID 에 `"` 가 있으면 hex(그 문자가 인용 패리티를 깨 `#` 이 주석이 된다).
    if WIFI_NEW_SSID_CONF="$SSID_CONF_VALUE" wifi_wpa_run_child awk '
        BEGIN { in_net = 0; changed = 0; new_ssid = ENVIRON["WIFI_NEW_SSID_CONF"] }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { in_net = 1; done = 0; print; next }
        in_net && /^[[:space:]]*\}/ {
            if (!done) { print "    ssid=" new_ssid; changed = 1; done = 1 }
            in_net = 0; print; next
        }
        in_net && /^[[:space:]]*ssid[[:space:]]*=/ {
            if (!done) { print "    ssid=" new_ssid; changed = 1; done = 1 } next
        }
        in_net && /^[[:space:]]*#[[:space:]]*ssid[[:space:]]*=/ {
            if (!done) { print "    ssid=" new_ssid; changed = 1; done = 1; next }
            print; next
        }
        /^[[:space:]]*#/ { print; next }
        { print }
        END { if (!changed) exit 1 }
    ' "$CONF" > "$TMP_FILE"; then
        wifi_wpa_run_child_call safe_install_sync "$TMP_FILE" "$CONF"
        wifi_wpa_run_child rm -f "$TMP_FILE"
        if [ "$IFACE" = "mlan0" ]; then
            # 영구 SSID 변경 — OPC ChangeIp ESSID 복원 표식을 지워 다음 부팅의 opcd -R 이
            # 이 값을 되돌리지 않게 한다(#362). 표식은 mlan0 conf 에만 있다.
            wifi_wpa_run_child rm -f "$OPC_ESSID_MARKER"
        fi
        echo "ssid changed to \"$NEW_SSID\" in $CONF"
        note_wpa_apply "Until then roaming also searches for the new SSID."
    else echo "no network={ block found, nothing changed in $CONF" >&2; wifi_wpa_run_child rm -f "$TMP_FILE"; exit 1; fi
    ;;
  stage-psk)
    set -euo pipefail
    shift 2
    [ "$IFACE" = mlan0 ] || [ "$IFACE" = mlan1 ] \
        || { echo "Error: stage-psk supports mlan0/mlan1 only" >&2; exit 1; }
    [ "$#" -eq 1 ] || { echo "usage: wifi <iface> stage-psk <NEW_PSK>" >&2; exit 1; }
    NEW_PSK=$1
    _PSK_LEN=$(wifi_wpa_child_call byte_len "$NEW_PSK")
    if [ "$_PSK_LEN" -lt 8 ] || [ "$_PSK_LEN" -gt 63 ]; then
        echo "Error: psk must be 8-63 bytes (got $_PSK_LEN)" >&2
        exit 1
    fi
    case "$NEW_PSK" in
        *[$'\n\r\t']*) echo "Error: psk에 개행/탭 문자 불가" >&2; exit 1 ;;
    esac
    # The runtime renderer deliberately accepts the same printable subset as
    # the FTP dispatcher.  This keeps both wpa_supplicant.conf quoting and the
    # SET_NETWORK ctrl argument unambiguous without logging the credential.
    if [[ ! "$NEW_PSK" =~ ^[A-Za-z0-9_.:,=+@/\ -]+$ ]]; then
        echo "Error: staged psk contains characters outside the FTP command set" >&2
        exit 1
    fi
    _STAGE_CALLER_UID=$(wifi_wpa_child_exec id -u) || exit 1
    _STAGE_EXPECT_UID=0
    if [ "$_STAGE_CALLER_UID" != 0 ]; then
        _STAGE_EXPECT_UID=${WIFI_RUNTIME_STAGE_EXPECT_UID:-0}
    fi
    case "$_STAGE_EXPECT_UID" in ''|*[!0-9]*) exit 1 ;; esac
    _STAGE_DIR=$WIFI_RUN_DIR
    if [ ! -d "$_STAGE_DIR" ]; then
        wifi_wpa_run_child mkdir -p "$_STAGE_DIR" || exit 1
    fi
    _STAGE_DIR_MODE=$(wifi_wpa_child_exec stat -c %a "$_STAGE_DIR" 2>/dev/null) || exit 1
    [ ! -L "$_STAGE_DIR" ] \
        && [ "$(wifi_wpa_child_exec stat -c %u "$_STAGE_DIR" 2>/dev/null)" = "$_STAGE_EXPECT_UID" ] \
        && [[ "$_STAGE_DIR_MODE" =~ ^[0-7]*[0145][0145]$ ]] \
        || { echo "Error: unsafe runtime credential directory" >&2; exit 1; }
    _STAGE_PATH="$_STAGE_DIR/${IFACE}.runtime-psk"
    _STAGE_ACTIVE="$_STAGE_DIR/${IFACE}.runtime-psk.active"
    _STAGE_MARKER="$_STAGE_DIR/${IFACE}.runtime-switch-in-progress"
    [ ! -e "$_STAGE_DIR/${IFACE}.credential-pending" ] \
        && [ ! -L "$_STAGE_DIR/${IFACE}.credential-pending" ] \
        || { echo "Error: persisted credential edit is pending" >&2; exit 6; }
    [ ! -e "$_STAGE_ACTIVE" ] && [ ! -L "$_STAGE_ACTIVE" ] \
        && [ ! -e "$_STAGE_MARKER" ] && [ ! -L "$_STAGE_MARKER" ] \
        || { echo "Error: runtime credential transaction is active" >&2; exit 6; }
    if [ -e "$_STAGE_PATH" ] || [ -L "$_STAGE_PATH" ]; then
        [ ! -L "$_STAGE_PATH" ] && [ -f "$_STAGE_PATH" ] \
            && [ "$(wifi_wpa_child_exec stat -c '%u:%a' "$_STAGE_PATH" 2>/dev/null)" = "$_STAGE_EXPECT_UID:600" ] \
            || { echo "Error: unsafe existing staged credential" >&2; exit 1; }
    fi
    _STAGE_TMP=$(wifi_wpa_child_exec mktemp "$_STAGE_DIR/.${IFACE}.runtime-psk.XXXXXX") \
        || exit 1
    # /run is volatile; this branch overrides the script-wide persistence sync
    # and only removes an unpublished temp file on exit.
    trap 'wifi_wpa_run_child rm -f "${_STAGE_TMP:-}"' EXIT
    if ! printf '%s' "$NEW_PSK" > "$_STAGE_TMP" \
       || ! wifi_wpa_run_child chmod 0600 "$_STAGE_TMP" \
       || ! wifi_wpa_run_child mv -f "$_STAGE_TMP" "$_STAGE_PATH"; then
        echo "Error: failed to stage runtime credential" >&2
        exit 1
    fi
    _STAGE_TMP=
    [ ! -L "$_STAGE_PATH" ] && [ -f "$_STAGE_PATH" ] \
        && [ "$(wifi_wpa_child_exec stat -c '%u:%a' "$_STAGE_PATH" 2>/dev/null)" = "$_STAGE_EXPECT_UID:600" ] \
        || { wifi_wpa_run_child rm -f "$_STAGE_PATH"; echo "Error: unsafe staged credential" >&2; exit 1; }
    echo "runtime psk staged for $IFACE"
    ;;
  psk)
    set -euo pipefail
    shift 2
    CONF="$WPA_CONF_DIR/wpa_supplicant-${IFACE}.conf"
    if [ ! -f "$CONF" ]; then echo "not found: $CONF" >&2; exit 1; fi
    wifi_wpa_conf_lock_acquire "$IFACE" \
        || { echo "Error: failed to lock $CONF" >&2; exit 1; }
    if [ $# -lt 1 ]; then echo "usage: wifi <iface> psk <NEW_PSK>" >&2; exit 1; fi
    wifi_connect_fallback_capture "$IFACE" "$CONF" || exit 1
    NEW_PSK="$1"
    # wpa_supplicant는 따옴표 passphrase를 8..63자로 제한한다. 벗어나면 해당 network
    # 블록만 버리는 게 아니라 conf 전체 로드에 실패해 supplicant가 아예 뜨지 않는다.
    # (이 핸들러는 항상 psk="..."로 쓰므로 64자 hex PMK는 지원 대상이 아니다.)
    # 길이는 바이트로 센다 — wpa_supplicant가 os_strlen(바이트)로 검사하므로
    # ${#var}(UTF-8 로케일에서 문자 수)로 재면 한글 passphrase가 양방향으로 어긋난다.
    _PSK_LEN=$(wifi_wpa_child_call byte_len "$NEW_PSK")
    if [ "$_PSK_LEN" -lt 8 ] || [ "$_PSK_LEN" -gt 63 ]; then
        echo "Error: psk must be 8-63 bytes (got $_PSK_LEN)" >&2
        exit 1
    fi
    # 개행·탭은 awk 멀티라인 injection으로 key_mgmt=NONE 같은 임의 directive를 주입한다.
    case "$NEW_PSK" in
        *[$'\n\r\t']*) echo "Error: psk에 개행/탭 문자 불가" >&2; exit 1 ;;
    esac
    # busybox awk가 ENVIRON 미지원이면 psk가 ""로 silent 손상 → 사전 검증(connect 규약).
    PSK_ENVIRON_PROBE=ok wifi_wpa_run_child awk 'BEGIN { exit(ENVIRON["PSK_ENVIRON_PROBE"] == "ok" ? 0 : 1) }' </dev/null \
        || { echo "Error: awk lacks ENVIRON support — cannot apply psk safely" >&2; exit 1; }
    TMP_FILE="$(wifi_wpa_child_exec mktemp)"
    # active psk= → 치환 / #psk=(주석)만 있으면 주석 해제 후 설정 / 둘 다 없으면 network 블록 끝에 append.
    # (블록 인지 방식은 connect 경로와 동일 — 주석처리된 설정도 확실히 반영. 블록당 done 1회.)
    # psk는 ENVIRON으로 raw 전달 — awk -v는 값의 \X를 C-escape로 해석해 손상시킨다.
    # 값은 이스케이프하지 않고 그대로 쓴다: wpa_supplicant의 따옴표 형식 psk="..."는
    # raw 바이트다(wpa_config_parse_psk가 os_strrchr로 마지막 "까지를 그대로 취함).
    # \를 \\로 바꿔 쓰면 리터럴 백슬래시가 저장되고, 위 byte_len은 이스케이프 전
    # 길이를 재므로 63바이트 경계에서 conf 전체 로드가 깨진다.
    if WIFI_NEW_PSK="$NEW_PSK" wifi_wpa_run_child awk '
        BEGIN { in_net = 0; changed = 0; new_psk = ENVIRON["WIFI_NEW_PSK"] }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { in_net = 1; done = 0; print; next }
        in_net && /^[[:space:]]*\}/ {
            if (!done) { print "    psk=\"" new_psk "\""; changed = 1; done = 1 }
            in_net = 0; print; next
        }
        in_net && /^[[:space:]]*psk[[:space:]]*=/ {
            if (!done) { print "    psk=\"" new_psk "\""; changed = 1; done = 1 } next
        }
        in_net && /^[[:space:]]*#[[:space:]]*psk[[:space:]]*=/ {
            if (!done) { print "    psk=\"" new_psk "\""; changed = 1; done = 1; next }
            print; next
        }
        /^[[:space:]]*#/ { print; next }
        { print }
        END { if (!changed) exit 1 }
    ' "$CONF" > "$TMP_FILE"; then
        wifi_wpa_run_child touch "$WIFI_RUN_DIR/${IFACE}.credential-pending" \
            || { wifi_wpa_run_child rm -f "$TMP_FILE"; echo "Error: cannot mark pending credential change for $IFACE" >&2; exit 1; }
        wifi_wpa_run_child_call safe_install_sync "$TMP_FILE" "$CONF"
        wifi_wpa_run_child rm -f "$TMP_FILE"
        echo "psk changed in $CONF"
        note_wpa_apply ""
    else echo "no network={ block found, nothing changed in $CONF" >&2; wifi_wpa_run_child rm -f "$TMP_FILE"; exit 1; fi
    ;;
  key)
    set -euo pipefail
    shift 2
    CONF="$WPA_CONF_DIR/wpa_supplicant-${IFACE}.conf"
    if [ ! -f "$CONF" ]; then echo "not found: $CONF" >&2; exit 1; fi
    wifi_wpa_conf_lock_acquire "$IFACE" \
        || { echo "Error: failed to lock $CONF" >&2; exit 1; }
    if [ $# -lt 1 ]; then echo "usage: wifi <iface> key <0|1|NONE|WPA-PSK>" >&2; exit 1; fi
    wifi_connect_fallback_capture "$IFACE" "$CONF" || exit 1
    NEW_KEY="$1"
    [ "$NEW_KEY" = "0" ] && NEW_KEY="NONE"
    [ "$NEW_KEY" = "1" ] && NEW_KEY="WPA-PSK"
    # 오타 검사 — wpa_supplicant는 미지의 key_mgmt 토큰을 만나면 그 줄만 버리는 게
    # 아니라 conf 전체 파싱에 실패해 supplicant가 뜨지 않는다(WPA-PSK를 WPAPSK로
    # 치는 오타가 대표적). key_mgmt는 공백구분 다중 지정이 유효하므로 토큰별로 검사.
    # usage의 '*'는 임의 문자열이 아니라 아래 wpa_supplicant 인식 토큰 집합을 뜻한다.
    # 개행 먼저 거부 — read -r -a는 here-string의 첫 줄만 읽으므로, 개행 뒤 토큰은
    # allowlist를 통째로 우회하면서 awk는 여러 줄 전체를 conf에 써버린다(directive 주입).
    case "$NEW_KEY" in
        *[$'\n\r\t']*) echo "Error: key_mgmt에 개행/탭 문자 불가" >&2; exit 1 ;;
    esac
    read -r -a _KEY_TOKENS <<< "$NEW_KEY"
    [ ${#_KEY_TOKENS[@]} -eq 0 ] && { echo "Error: key_mgmt must not be empty" >&2; exit 1; }
    for _k in "${_KEY_TOKENS[@]}"; do
        case "$_k" in
            NONE|WPA-NONE|WPA-PSK|WPA-PSK-SHA256|WPA-EAP|WPA-EAP-SHA256|WPA-EAP-SUITE-B|WPA-EAP-SUITE-B-192) ;;
            IEEE8021X|SAE|FT-PSK|FT-EAP|FT-EAP-SHA384|FT-SAE|OWE|DPP|OSEN) ;;
            FILS-SHA256|FILS-SHA384|FT-FILS-SHA256|FT-FILS-SHA384) ;;
            *)
                echo "Error: invalid key_mgmt '$_k' (NONE|WPA-PSK|WPA-EAP|SAE|OWE|FT-PSK|FT-EAP|IEEE8021X|...)" >&2
                exit 1
                ;;
        esac
    done
    TMP_FILE="$(wifi_wpa_child_exec mktemp)"
    # active key_mgmt= → 치환 / #key_mgmt=(주석)만 있으면 주석 해제 후 설정 / 둘 다 없으면 network 블록 끝에 append.
    # (블록 인지 방식은 connect 경로와 동일 — 주석처리된 설정도 확실히 반영. 블록당 done 1회.)
    if wifi_wpa_run_child awk -v new_key="$NEW_KEY" '
        BEGIN { in_net = 0; changed = 0 }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { in_net = 1; done = 0; print; next }
        in_net && /^[[:space:]]*\}/ {
            if (!done) { print "    key_mgmt=" new_key; changed = 1; done = 1 }
            in_net = 0; print; next
        }
        in_net && /^[[:space:]]*key_mgmt[[:space:]]*=/ {
            if (!done) { print "    key_mgmt=" new_key; changed = 1; done = 1 } next
        }
        in_net && /^[[:space:]]*#[[:space:]]*key_mgmt[[:space:]]*=/ {
            if (!done) { print "    key_mgmt=" new_key; changed = 1; done = 1; next }
            print; next
        }
        /^[[:space:]]*#/ { print; next }
        { print }
        END { if (!changed) exit 1 }
    ' "$CONF" > "$TMP_FILE"; then
        wifi_wpa_run_child touch "$WIFI_RUN_DIR/${IFACE}.credential-pending" \
            || { wifi_wpa_run_child rm -f "$TMP_FILE"; echo "Error: cannot mark pending credential change for $IFACE" >&2; exit 1; }
        wifi_wpa_run_child_call safe_install_sync "$TMP_FILE" "$CONF"
        wifi_wpa_run_child rm -f "$TMP_FILE"
        echo "key_mgmt changed to $NEW_KEY in $CONF"
        note_wpa_apply ""
    else echo "no network={ block found, nothing changed in $CONF" >&2; wifi_wpa_run_child rm -f "$TMP_FILE"; exit 1; fi
    ;;
  connect)
    # 인자 있음(Mode B): ssid(+공통 freq_list)를 canonical conf에 기록한 뒤
    #                     reconfigure로 전체 프로필을 runtime에 다시 적재한다.
    #                     freq 생략 시 기존 공통 목록을 유지하되 legacy scan_freq는 제거.
    # 인자 없음: 일반 CLI는 강제 재연결; FTP wconnect는 이미 연결된 프로필이
    #            저장된 설정과 일치하면 유지하고, 아니면 conf를 다시 적재한다.
    # 연결이 필요하면 reassociate 우선, 실패 시 reconnect fallback 후 assoc 대기.
    # exit: 0=target connected 1=usage/env 6=busy 7=wpa_cli 8=assoc-timeout
    # Default: failed switches retain the new persisted profile. Optional manual
    # fallback restores the last verified profile but preserves the failure rc.
    set -euo pipefail
    shift 2
    CONNECT_SAVE_PROFILE=1
    CONNECT_POLICY_SEEN=0
    case "${1:-}" in
        --save) CONNECT_POLICY_SEEN=1; shift ;;
        --no-save) CONNECT_POLICY_SEEN=1; CONNECT_SAVE_PROFILE=0; shift ;;
        --) shift ;;
        --*) echo "Error: unknown connect option '$1'" >&2; exit 2 ;;
    esac
    if [ "$CONNECT_POLICY_SEEN" = 1 ]; then
        case "${1:-}" in
            --) shift ;;
            --*) echo "Error: duplicate or conflicting connect save policy '$1'" >&2; exit 2 ;;
        esac
    fi
    CONNECT_EXPLICIT_SSID=0
    [ "$#" -eq 0 ] || CONNECT_EXPLICIT_SSID=1
    ftpcmd_trace_log wifi_connect_entered
    HAS_TARGET=0
    TARGET_SSID=""
    TARGET_SSID_WPA_TEXT=""
    HAS_TARGET_ID=0
    TARGET_ID=""
    APPLY_STORED_CONF=0
    if [ "${FTPCMD_APPLY_CONF:-0}" = "1" ]; then APPLY_STORED_CONF=1; fi
    RUNTIME_SWITCH_REQUESTED=${FTPCMD_RUNTIME_PSK:-0}
    case "$RUNTIME_SWITCH_REQUESTED" in 0|1) ;; *) echo "Error: invalid runtime switch request" >&2; exit 1 ;; esac
    LIVE_NETWORK_ID=""
    PRE_WPA_STATE=""
    LIVE_SSID_WPA_TEXT=""
    LIVE_FREQ=""
    MULTI_TOPOLOGY=0
    MULTI_INITIAL_ID=""
    SET_FREQ=0
    FREQ_STR=""
    CACHE_CONNECT=0
    CONNECT_TIMEOUT="$ASSOC_TIMEOUT_DEFAULT"
    TOTAL_POLLS=$((CONNECT_TIMEOUT * 10))
    REMAINING_POLLS="$TOTAL_POLLS"
    SSID_ENCODING_OUTPUT=""
    SSID_ENCODINGS=()
    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: connect supports mlan0/mlan1 only" >&2; exit 1
    fi
    if ! command -v wpa_cli >/dev/null 2>&1; then
        echo "Error: wpa_cli not found" >&2; exit 1
    fi
    CONF="$WPA_CONF_DIR/wpa_supplicant-${IFACE}.conf"
    RUNTIME_STAGE="$WIFI_RUN_DIR/${IFACE}.runtime-psk"
    RUNTIME_ACTIVE_STAGE="$WIFI_RUN_DIR/${IFACE}.runtime-psk.active"
    RUNTIME_IN_PROGRESS="$WIFI_RUN_DIR/${IFACE}.runtime-switch-in-progress"
    RUNTIME_STALE=0
    if [ -e "$RUNTIME_IN_PROGRESS" ] || [ -L "$RUNTIME_IN_PROGRESS" ] \
       || [ -e "$RUNTIME_ACTIVE_STAGE" ] || [ -L "$RUNTIME_ACTIVE_STAGE" ]; then
        RUNTIME_STALE=1
        # Recovery owns a pending stage whenever the transaction marker was
        # published before the stage-to-active rename. Do not validate or run
        # it as a new runtime switch after stale recovery.
        RUNTIME_SWITCH_REQUESTED=0
    fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] \
       && { [ "$RUNTIME_STALE" = 1 ] \
            || [ -e "$WIFI_RUN_DIR/${IFACE}.credential-pending" ] \
            || [ -L "$WIFI_RUN_DIR/${IFACE}.credential-pending" ]; }; then
        echo "Error: runtime-only connect is blocked by a pending transaction" >&2
        exit 6
    fi
    # wifi_checker 의 송신 멈춤 복구(#631)는 잠금을 기다리지 않는다. 기다렸다가 재연결하면 방금 맺은 연결을 끊는다.
    if [ "$CONNECT_FALLBACK_ENABLED" = 1 ] \
       || [ "${WIFI_CONNECT_ORIGIN:-manual}:${WIFI_SCAN_TRANSITION_LOCK_TIMEOUT:-}" = checker:0 ]; then
        wifi_wpa_conf_lock_acquire "$IFACE" try \
            && wifi_scan_transition_lock_acquire "$IFACE" 0 \
            || { echo "Error: configuration/connection change busy for $IFACE" >&2; exit 6; }
    else
        wifi_wpa_conf_lock_acquire "$IFACE" \
            || { echo "Error: failed to lock $CONF" >&2; exit 1; }
        wifi_scan_transition_lock_acquire "$IFACE" \
            || { echo "Error: failed to lock scan transition for $IFACE" >&2; exit 1; }
    fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] \
       && { [ -e "$WIFI_RUN_DIR/${IFACE}.credential-pending" ] \
            || [ -L "$WIFI_RUN_DIR/${IFACE}.credential-pending" ] \
            || [ -e "$RUNTIME_IN_PROGRESS" ] || [ -L "$RUNTIME_IN_PROGRESS" ] \
            || [ -e "$RUNTIME_ACTIVE_STAGE" ] || [ -L "$RUNTIME_ACTIVE_STAGE" ]; }; then
        echo "Error: runtime-only connect is blocked by a pending transaction" >&2
        exit 6
    fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ]; then
        # Preserve the configured attempt/rollback budgets, but never arm the
        # file-backed fallback for a runtime-only transaction.
        CONNECT_TIMEOUT=$CONNECT_ATTEMPT_TIMEOUT
        TOTAL_POLLS=$((CONNECT_TIMEOUT * 10))
        REMAINING_POLLS=$TOTAL_POLLS
        CONNECT_FALLBACK_ENABLED=0
        APPLY_STORED_CONF=0
        RUNTIME_SWITCH_REQUESTED=0
        RUNTIME_OPERATION_DEADLINE_MS=$(($(wifi_wpa_monotonic_ms) + 25000))
        WIFI_WPA_DEADLINE_MS=$RUNTIME_OPERATION_DEADLINE_MS
    else
        wifi_connect_fallback_start
    fi
    if [ "$RUNTIME_SWITCH_REQUESTED" = 1 ] || [ "$RUNTIME_STALE" = 1 ]; then
        RUNTIME_OPERATION_DEADLINE_MS=$(($(wifi_wpa_monotonic_ms) + 25000))
        if [ -n "${CONNECT_OPERATION_DEADLINE_MS:-}" ] \
           && [ "$CONNECT_OPERATION_DEADLINE_MS" -lt "$RUNTIME_OPERATION_DEADLINE_MS" ]; then
            RUNTIME_OPERATION_DEADLINE_MS=$CONNECT_OPERATION_DEADLINE_MS
        fi
        WIFI_WPA_DEADLINE_MS=$RUNTIME_OPERATION_DEADLINE_MS
    fi
    if [ "$RUNTIME_STALE" != 1 ]; then
        wifi_connect_fallback_capture "$IFACE" "$CONF" || exit 1
    fi
    if [ "$#" -ge 1 ]; then
        NEW_SSID="$1"
        SSID_ENCODING_OUTPUT=$(wifi_wpa_child_call wifi_ssid_encode_values "$NEW_SSID") || {
            echo "Error: SSID must be valid UTF-8, 1-32 bytes, without C0 controls or DEL" >&2
            exit 1
        }
        mapfile -t SSID_ENCODINGS <<< "$SSID_ENCODING_OUTPUT"
        if [ "${#SSID_ENCODINGS[@]}" -ne 2 ] \
           || [ -z "${SSID_ENCODINGS[0]}" ] || [ -z "${SSID_ENCODINGS[1]}" ]; then
            echo "Error: cannot encode SSID for exact association proof" >&2
            exit 1
        fi
        SSID_CONF_VALUE="${SSID_ENCODINGS[0]}"
        TARGET_SSID_WPA_TEXT="${SSID_ENCODINGS[1]}"
        if [ "$CONNECT_SAVE_PROFILE" = 0 ]; then
            FREQS=()
            for arg in "${@:2}"; do
                _f="$(wifi_wpa_child_call to_freq_mhz_checked "$arg")" || exit 1
                FREQS+=( "$_f" )
            done
            if [ "${#FREQS[@]}" -gt 0 ]; then
                SET_FREQ=1
                FREQ_STR="${FREQS[*]}"
            fi
        fi
    fi
    # Capture the current id before any live mutation.  Explicit Mode B reports
    # it in timing diagnostics; no-argument reconnect pins it for exact landing proof.
    WPA_STATUS=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" status 2>/dev/null) || WPA_STATUS=""
    while IFS='=' read -r _key _value; do
        [ "$_key" = "id" ] && LIVE_NETWORK_ID="$_value"
        [ "$_key" = "wpa_state" ] && PRE_WPA_STATE="$_value"
        [ "$_key" = "ssid" ] && LIVE_SSID_WPA_TEXT="$_value"
        [ "$_key" = "freq" ] && LIVE_FREQ="$_value"
    done <<< "$WPA_STATUS"
    if [[ ! "$LIVE_NETWORK_ID" =~ ^[0-9]+$ ]]; then LIVE_NETWORK_ID=""; fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] && [ "$#" -ge 1 ] \
       && [ -z "$LIVE_NETWORK_ID" ]; then
        LIVE_NETWORKS=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" list_networks 2>/dev/null) \
            || LIVE_NETWORKS=""
        LIVE_NETWORK_ID=$(printf '%s\n' "$LIVE_NETWORKS" | wifi_wpa_run_child awk -F '\t' '
            $1 ~ /^[0-9]+$/ {
                if ($4 ~ /\[CURRENT\]/) { current = $1; current_count++ }
                if ($4 !~ /\[DISABLED\]/) { enabled = $1; enabled_count++ }
            }
            END {
                if (current_count == 1) print current
                else if (current_count == 0 && enabled_count == 1) print enabled
            }
        ')
        if [[ ! "$LIVE_NETWORK_ID" =~ ^[0-9]+$ ]]; then
            echo "Error: runtime-only switch cannot select one live network" >&2
            exit 1
        fi
    fi
    if [ "$#" -eq 0 ] && [ -n "$LIVE_NETWORK_ID" ]; then
        TARGET_ID="$LIVE_NETWORK_ID"
        HAS_TARGET_ID=1
    fi
    # Mode A/실제 다중블록 거부 가드: boot snapshot을 우선하고 sentinel/block 수를
    # fail-safe 보조로 써 ssid 일괄교체를 차단한다. ssid 인자가 있을 때만 거부 — 인자 없는
    # 강제 재연결(reassociate)은 conf를 건드리지 않으므로 허용.
    if [ -f "$CONF" ] \
       && wifi_wpa_run_child_call wifi_wpa_conf_is_multi_topology "$IFACE" "$CONF"; then
        if [ $# -ge 1 ]; then
            echo "Error: $CONF 는 Mode A 또는 다중 network topology입니다." >&2
            echo "       SSID 전환은 boot-latched owner policy에 따라 자동 처리됩니다." >&2
            echo "       SSID 없이 'wifi <iface> connect'를 실행하면 재연결(reassociate)만 요청하며," >&2
            echo "       enable된 network 블록 중 supplicant가 고른 곳에 붙습니다." >&2
            exit 1
        fi
        # 다중 블록에서는 REASSOCIATE 뒤 supplicant가 enable된 모든 블록 중 best BSS를
        # 고른다(로밍 데몬이 cross-SSID select_network 뒤 enable_network all로 복원하므로
        # 시작 시점 id에 머문다는 보장이 없다 — #293). 그 id를 target으로 못 박지 않고,
        # fresh CONNECTED event가 가리킨 id의 COMPLETED로 착지를 증명한다(broad 경로).
        # disconnected/no-id 복구도 같은 경로다.
        MULTI_TOPOLOGY=1
        CONNECT_FALLBACK_ENABLED=0
        WIFI_WPA_DEADLINE_MS=""
        MULTI_INITIAL_ID="$TARGET_ID"
        HAS_TARGET_ID=0
        TARGET_ID=""
    fi
    if [ "$#" -eq 0 ] && [ "$APPLY_STORED_CONF" = "1" ]; then
        # RECONFIGURE may renumber or reselect a network. Prove the fresh
        # CONNECTED event's ID instead of pinning the pre-reload status ID.
        HAS_TARGET_ID=0
        TARGET_ID=""
    fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] && [ "$#" -ge 1 ]; then
        [ "$(wifi_wpa_child_call wifi_wpa_conf_network_count "$CONF")" = 1 ] || {
            echo "Error: runtime-only SSID switch requires one network block" >&2
            exit 1
        }
    fi
    if [ "$RUNTIME_SWITCH_REQUESTED" = 1 ] \
       && { [ "$APPLY_STORED_CONF" != 1 ] || [ "$#" -ne 1 ]; }; then
        echo "Error: runtime credential switch requires FTP wconnect with one explicit SSID" >&2
        exit 1
    fi
    # FTP wconnect is idempotent when the already-associated single network
    # matches both the stored SSID and the live global/network frequency policy.
    # Explicit legacy frequency arguments must reach validation and the conf
    # update below, even when the current profile otherwise matches.
    # A staged wssid/wfreq change fails this comparison and takes the normal
    # reconfigure path. Ordinary `wifi connect` keeps its force-reconnect API.
    # An explicit SSID can only match when it equals the live SSID, so a real
    # switch skips the conf/wpa_cli probes below instead of failing them.
    if [ "$APPLY_STORED_CONF" = "1" ] \
       && [ "$RUNTIME_SWITCH_REQUESTED" != 1 ] \
       && [ "$RUNTIME_STALE" != 1 ] \
       && [ "$#" -le 1 ] \
       && { [ "$#" -eq 0 ] || [ "$TARGET_SSID_WPA_TEXT" = "$LIVE_SSID_WPA_TEXT" ]; } \
       && [ "$PRE_WPA_STATE" = "COMPLETED" ] \
       && [ "$MULTI_TOPOLOGY" = "0" ] \
       && [ -n "$LIVE_NETWORK_ID" ] \
       && [ -n "$LIVE_SSID_WPA_TEXT" ] \
       && [[ "$LIVE_FREQ" =~ ^[0-9]+$ ]] \
       && [ ! -e "$WIFI_RUN_DIR/${IFACE}.credential-pending" ] \
       && [ -f "$CONF" ]; then
        CONF_SSID_RAW=$(wifi_wpa_run_child awk '
            /^[[:space:]]*#/ { next }
            /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ {
                if (!seen) { seen = 1; in_net = 1 }
                next
            }
            in_net && /^[[:space:]]*\}/ { exit }
            in_net && /^[[:space:]]*ssid[[:space:]]*=/ {
                value = $0
                sub(/^[[:space:]]*ssid[[:space:]]*=[[:space:]]*/, "", value)
                sub(/[[:space:]]+$/, "", value)
                print value
                exit
            }
        ' "$CONF" 2>/dev/null) || CONF_SSID_RAW=""
        LIVE_NETWORK_SSID_RAW=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
            get_network "$LIVE_NETWORK_ID" ssid 2>/dev/null) || LIVE_NETWORK_SSID_RAW=""
        PROFILE_FREQ_QUERY_OK=1
        CONF_FREQ_STR=$(wifi_wpa_child_call wifi_wpa_conf_common_freqs "$CONF" 2>/dev/null) \
            || PROFILE_FREQ_QUERY_OK=0
        LIVE_GLOBAL_FREQ=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" get freq_list 2>/dev/null) \
            || PROFILE_FREQ_QUERY_OK=0
        LIVE_NETWORK_FREQ=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" \
            get_network "$LIVE_NETWORK_ID" freq_list 2>/dev/null) || PROFILE_FREQ_QUERY_OK=0
        if [ "$LIVE_GLOBAL_FREQ" = FAIL ]; then LIVE_GLOBAL_FREQ=""; fi
        if [ "$LIVE_NETWORK_FREQ" = FAIL ]; then LIVE_NETWORK_FREQ=""; fi
        CONFIGURED_SSID_WPA_TEXT=""
        if [ "$#" -gt 0 ]; then
            if [ "$CONF_SSID_RAW" = "$SSID_CONF_VALUE" ]; then
                CONFIGURED_SSID_WPA_TEXT="$TARGET_SSID_WPA_TEXT"
            fi
        else
            case "$CONF_SSID_RAW" in
                '"'*'"')
                    CONFIGURED_SSID=${CONF_SSID_RAW#\"}
                    CONFIGURED_SSID=${CONFIGURED_SSID%\"}
                    CONFIGURED_SSID_WPA_TEXT=$(wifi_wpa_child_call \
                        wifi_ssid_to_wpa_text "$CONFIGURED_SSID" 2>/dev/null) \
                        || CONFIGURED_SSID_WPA_TEXT=""
                    ;;
                *)
                    if [[ "$CONF_SSID_RAW" =~ ^([[:xdigit:]]{2}){1,32}$ ]]; then
                        CONFIGURED_SSID=""
                        _CONF_HEX_REST=$CONF_SSID_RAW
                        while [ -n "$_CONF_HEX_REST" ]; do
                            printf -v _CONF_HEX_BYTE '%b' "\\x${_CONF_HEX_REST:0:2}"
                            if [ -z "$_CONF_HEX_BYTE" ]; then
                                CONFIGURED_SSID=""
                                break
                            fi
                            CONFIGURED_SSID+=$_CONF_HEX_BYTE
                            _CONF_HEX_REST=${_CONF_HEX_REST:2}
                        done
                        if [ -n "$CONFIGURED_SSID" ]; then
                            CONFIGURED_SSID_WPA_TEXT=$(wifi_wpa_child_call \
                                wifi_ssid_to_wpa_text "$CONFIGURED_SSID" 2>/dev/null) \
                                || CONFIGURED_SSID_WPA_TEXT=""
                        fi
                    fi
                    ;;
            esac
        fi
        LIVE_FREQ_ALLOWED=0
        if [ -z "$CONF_FREQ_STR" ]; then
            LIVE_FREQ_ALLOWED=1
        else
            case " $CONF_FREQ_STR " in
                *" $LIVE_FREQ "*) LIVE_FREQ_ALLOWED=1 ;;
            esac
        fi
        if [ "$PROFILE_FREQ_QUERY_OK" = "1" ] \
           && [ -n "$CONF_SSID_RAW" ] \
           && [ "$CONF_SSID_RAW" = "$LIVE_NETWORK_SSID_RAW" ] \
           && [ "$CONFIGURED_SSID_WPA_TEXT" = "$LIVE_SSID_WPA_TEXT" ] \
           && [ "$CONF_FREQ_STR" = "$LIVE_GLOBAL_FREQ" ] \
           && [ "$CONF_FREQ_STR" = "$LIVE_NETWORK_FREQ" ] \
           && [ "$LIVE_FREQ_ALLOWED" = "1" ]; then
            ftpcmd_trace_log association_verified \
                "path=already_connected id=$LIVE_NETWORK_ID"
            echo "already associated: ssid=\"$LIVE_SSID_WPA_TEXT\" freq=$LIVE_FREQ id=$LIVE_NETWORK_ID"
            wifi_connect_fallback_commit || exit 1
            exit 0
        fi
    fi
    if [ "$CONNECT_FALLBACK_ENABLED" = 1 ]; then
        CONNECT_TIMEOUT="$CONNECT_ATTEMPT_TIMEOUT"
        TOTAL_POLLS=$((CONNECT_TIMEOUT * 10))
        REMAINING_POLLS="$TOTAL_POLLS"
    fi
    trap 'wifi_connect_cleanup' EXIT
    if ! wifi_wpa_abort_scan_quiesce "$IFACE"; then
        echo "Error: cannot quiesce scan for $IFACE" >&2; exit 7
    fi
    trap 'connect_signal_exit 129' HUP
    trap 'connect_signal_exit 130' INT
    trap 'connect_signal_exit 143' TERM
    connect_prescan_start "$@"
    MONITOR_TIMEOUT="$CONNECT_TIMEOUT"
    [ "$CONNECT_FALLBACK_ENABLED" != 1 ] || MONITOR_TIMEOUT=$((CONNECT_TIMEOUT + CONNECT_ROLLBACK_TIMEOUT))
    # A cache switch may still restore the live SSID after its attempt (#435).
    if [ "$APPLY_STORED_CONF" = 1 ] && [ "$#" -ge 1 ] && [ "$CONNECT_FALLBACK_ENABLED" != 1 ]; then
        MONITOR_TIMEOUT=$((CONNECT_TIMEOUT + CONNECT_ROLLBACK_TIMEOUT))
    fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] \
       || [ "$RUNTIME_SWITCH_REQUESTED" = 1 ] || [ "$RUNTIME_STALE" = 1 ]; then
        # Runtime snapshots can outlive a short attempt+rollback budget.
        # Keep the watchdog through the full runtime deadline and cleanup grace.
        MONITOR_NOW_MS=$(wifi_wpa_monotonic_ms) || exit 7
        MONITOR_REMAINING_MS=$((RUNTIME_OPERATION_DEADLINE_MS - MONITOR_NOW_MS))
        if [ "$MONITOR_REMAINING_MS" -gt 0 ]; then
            MONITOR_RUNTIME_TIMEOUT=$(((MONITOR_REMAINING_MS + 999) / 1000))
            [ "$MONITOR_TIMEOUT" -ge "$MONITOR_RUNTIME_TIMEOUT" ] \
                || MONITOR_TIMEOUT=$MONITOR_RUNTIME_TIMEOUT
        fi
    fi
    if ! connect_event_monitor_start "$IFACE" "$MONITOR_TIMEOUT"; then
        echo "Error: failed to attach reconnect event monitor for $IFACE" >&2
        exit 7
    fi
    if [ "$RUNTIME_STALE" = 1 ]; then
        if ! runtime_switch_recover_stale; then
            echo "Error: could not recover an interrupted runtime switch" >&2
            exit 7
        fi
        if [ "$CONNECT_EXPLICIT_SSID" = 1 ]; then
            echo "Error: interrupted runtime switch was restored; stage the PSK again before retrying the SSID" >&2
            exit 7
        fi
        RUNTIME_STALE=0
        WPA_STATUS=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" status 2>/dev/null) || WPA_STATUS=""
        LIVE_NETWORK_ID=""; PRE_WPA_STATE=""; LIVE_SSID_WPA_TEXT=""; LIVE_FREQ=""
        while IFS='=' read -r _key _value; do
            [ "$_key" = id ] && LIVE_NETWORK_ID="$_value"
            [ "$_key" = wpa_state ] && PRE_WPA_STATE="$_value"
            [ "$_key" = ssid ] && LIVE_SSID_WPA_TEXT="$_value"
            [ "$_key" = freq ] && LIVE_FREQ="$_value"
        done <<< "$WPA_STATUS"
        [[ "$LIVE_NETWORK_ID" =~ ^[0-9]+$ ]] || LIVE_NETWORK_ID=""
        if [ "$CONNECT_EXPLICIT_SSID" != 1 ]; then
            TARGET_ID=""
            HAS_TARGET_ID=0
            # An ordinary reconnect pins the network selected by stale
            # recovery. APPLY_STORED_CONF may reconfigure once more below, so
            # retain its existing broad fresh-event proof instead.
            if [ "$APPLY_STORED_CONF" != 1 ] && [ -n "$LIVE_NETWORK_ID" ]; then
                TARGET_ID=$LIVE_NETWORK_ID
                HAS_TARGET_ID=1
            fi
        fi
        wifi_connect_fallback_capture "$IFACE" "$CONF" || exit 1
    fi
    if [ "$RUNTIME_SWITCH_REQUESTED" = 1 ]; then
        if runtime_switch_execute; then
            exit 0
        else
            RUNTIME_SWITCH_RC=$?
            exit "$RUNTIME_SWITCH_RC"
        fi
    fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] && [ "$#" -ge 1 ]; then
        HAS_TARGET=1
        TARGET_SSID=$NEW_SSID
        if runtime_no_save_execute; then
            exit 0
        else
            RUNTIME_NO_SAVE_RC=$?
            exit "$RUNTIME_NO_SAVE_RC"
        fi
    fi
    wifi_connect_fallback_arm || exit 1
    if [ $# -ge 1 ]; then
        # === conf 편집 경로: ssid(+freq) 영구 기록 → 전체 프로필 reconfigure ===
        if [ ! -f "$CONF" ]; then echo "not found: $CONF" >&2; exit 1; fi
        # Identity validation and byte-exact encoding happened before any live
        # ctrl mutation, while both writer locks were held.
        shift
        HAS_TARGET=1
        TARGET_SSID="$NEW_SSID"
        # busybox awk가 ENVIRON 미지원이면 SSID가 ""로 silent 손상(awk exit 0 → 성공 오인)
        # → SSID 적용 전 ENVIRON 지원을 사전 검증(opc_wlan_apply.sh와 동일 규약).
        CONNECT_ENVIRON_PROBE=ok wifi_wpa_run_child awk \
            'BEGIN { exit(ENVIRON["CONNECT_ENVIRON_PROBE"] == "ok" ? 0 : 1) }' </dev/null \
            || { echo "Error: awk lacks ENVIRON support — cannot apply ssid safely" >&2; exit 1; }
        # freq 인자는 freq 명령과 동일하게 채널/MHz 모두 허용(to_freq_mhz로 MHz 정규화)
        # + 동일한 재검사 — SSID는 이 아래에서 두텁게 가드되는데 freq만 무검증이었다.
        FREQS=()
        for arg in "$@"; do
            _f="$(wifi_wpa_child_call to_freq_mhz_checked "$arg")" || exit 1
            FREQS+=( "$_f" )
        done
        if [ ${#FREQS[@]} -gt 0 ]; then SET_FREQ=1; FREQ_STR="${FREQS[*]}"; fi
        # freq 생략 시에도 legacy conf를 canonical 형식으로 이행하면서 기존 공통 목록을
        # 보존한다(전역 > 첫 블록 freq_list > 첫 블록 legacy scan_freq fallback 우선순위).
        if [ "$SET_FREQ" = "0" ]; then
            if ! FREQ_STR="$(wifi_wpa_child_call wifi_wpa_conf_common_freqs "$CONF")"; then
                echo "Error: failed to resolve common frequency policy in $CONF" >&2
                exit 1
            fi
        fi

        # canonical 변환과 SSID 치환을 두 임시파일에서 완료한 뒤 최종 결과만 한 번
        # install한다. 중간 형식이 실제 conf에 노출되지 않아 reconfigure와 경쟁하지 않는다.
        CANON_FILE="$(wifi_wpa_child_exec mktemp)"
        TMP_FILE="$(wifi_wpa_child_exec mktemp)"
        if ! wifi_wpa_run_child_call wifi_wpa_conf_render_canonical \
            "$CONF" "$CANON_FILE" "$FREQ_STR"; then
            echo "Error: failed to render canonical frequency policy in $CONF" >&2
            exit 1
        fi
        # 직렬화는 wifi_ssid_to_conf_value 가 고른다(따옴표 우선, `"` 포함 시 hex).
        if CONNECT_SSID_CONF="$SSID_CONF_VALUE" wifi_wpa_run_child awk '
            BEGIN { in_net = 0; blocks = 0; new_ssid = ENVIRON["CONNECT_SSID_CONF"] }
            /^[[:space:]]*#/ { print; next }
            /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ {
                in_net = 1; blocks++; done_ssid = 0; print; next
            }
            in_net && /^[[:space:]]*\}/ {
                if (!done_ssid) { print "    ssid=" new_ssid; done_ssid = 1 }
                in_net = 0; print; next
            }
            in_net && /^[[:space:]]*ssid[[:space:]]*=/ {
                if (!done_ssid) { print "    ssid=" new_ssid; done_ssid = 1 } next
            }
            { print }
            END { if (blocks == 0) { print "error: no network={ block in config" > "/dev/stderr"; exit 1 } }
        ' "$CANON_FILE" > "$TMP_FILE"; then
            # Compare profiles before the install, while the stored profile is
            # still the one the supplicant loaded (#388). Whether the last scan
            # saw the target is checked just before the switch, after any
            # background scan (#399). Ordinary `wifi connect` keeps the full
            # profile reload.
            if [ "$APPLY_STORED_CONF" = "1" ] && [ "$SET_FREQ" = "0" ] \
               && [ "$PRE_WPA_STATE" = "COMPLETED" ] && [ "$MULTI_TOPOLOGY" = "0" ] \
               && [ "$CONNECT_FALLBACK_ENABLED" != 1 ] && [ -n "$LIVE_NETWORK_ID" ] \
               && [ ! -e "$WIFI_RUN_DIR/${IFACE}.credential-pending" ] \
               && connect_cache_profile_matches "$CONF" "$TMP_FILE"; then
                CACHE_CONNECT=1
            fi
            # The cache switch saves after the association is verified (#435);
            # every other path installs the rendered profile first, as before.
            if [ "$CACHE_CONNECT" != 1 ]; then
                connect_install_rendered_profile
            fi
        else
            wifi_wpa_run_child rm -f "$CANON_FILE" "$TMP_FILE"
            echo "Error: failed to update $CONF (no network={ block?)" >&2
            exit 1
        fi
    else
        # === 인자 없음: 현재 설정으로 연결 ===
        # stdout 첫 줄은 ftpcmd `wconnect`의 200 응답 본문이 되므로 ASCII만 쓴다(#292).
        if [ "$APPLY_STORED_CONF" = "1" ]; then
            echo "no ssid given - reloading stored profile and reassociating $IFACE..."
        elif [ "$MULTI_TOPOLOGY" = "1" ]; then
            echo "no ssid given - reassociating $IFACE (multi-network topology: current id=${MULTI_INITIAL_ID:-none}, supplicant selects among enabled networks)..."
        elif [ "$HAS_TARGET_ID" = "1" ]; then
            echo "no ssid given - reassociating current network id=$TARGET_ID on $IFACE..."
        else
            echo "no ssid/current id given - reassociating $IFACE with current conf..."
        fi
    fi
    wifi_connect_fallback_attempt_start
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] && [ "$#" -eq 0 ]; then
        # No file-backed fallback is armed, so give the runtime reconnect its
        # own attempt deadline after preflight and before the first request.
        WIFI_WPA_DEADLINE_MS=$(runtime_switch_poll_deadline "$CONNECT_TIMEOUT" 0) || {
            echo "Warning: requested association not completed within ${CONNECT_TIMEOUT}s" >&2
            exit 8
        }
    fi
    if [ "$HAS_TARGET" = "1" ] || [ "$APPLY_STORED_CONF" = "1" ]; then
        # Reload the whole persisted profile. SET_NETWORK alone would leave
        # pending SSID, credentials, or frequency edits stale in supplicant;
        # it is used only when connect_cache_profile_matches ruled those out.
        if [ ! -f "$CONF" ]; then echo "not found: $CONF" >&2; exit 1; fi
        # wifi_checker treats a long-standing SCANNING state as stalled. Give
        # this explicit profile reload its existing grace window so the
        # checker does not queue a competing reconnect or restart.
        : > "$WIFI_RUN_DIR/${IFACE}.reconfigure-grace" 2>/dev/null || true
        connect_prescan_wait
        if [ "$CACHE_CONNECT" = "1" ] \
           && { [ "$CONNECT_TARGET_RECENT" = 1 ] || connect_cache_target_recent; }; then
            # Status 2 means the switch was refused before it started; every
            # other failure already restored the live SSID and ends here.
            connect_cache_save_execute && exit 0
            CACHE_SAVE_RC=$?
            [ "$CACHE_SAVE_RC" = 2 ] || exit "$CACHE_SAVE_RC"
        fi
        if [ "$CACHE_CONNECT" = "1" ]; then
            # The switch was refused before it started, or the last scan did
            # not see the target: install the profile now and reload it.
            connect_install_rendered_profile
        fi
        if ! connect_event_monitor_arm || ! wpa_cli_ok "$IFACE" reconfigure; then
            echo "Error: wpa_cli reconfigure failed for $IFACE (wpa_supplicant 미동작 또는 conf 문법 오류 확인)" >&2
            exit 7
        fi
        ftpcmd_trace_log reconfigure_requested \
            "profile_sync=1 live_id=${LIVE_NETWORK_ID:-none} prescan=$CONNECT_PRESCAN_RC"
        echo "wpa_cli reconfigure OK ($IFACE)"
        PROFILE_CONNECT_PATH=reconfigure
        # A disconnected supplicant may be running sched_scan. On the target,
        # ABORT_SCAN returned FAIL (no ordinary scan) while RECONFIGURE and
        # REASSOCIATE kept rescheduling a new scan behind that sched_scan.
        # A manual SCAN cancels sched_scan and requests a full scan using the
        # freshly loaded frequency list. If an ordinary scan is already active,
        # SCAN can return FAIL-BUSY; the reassociate fallback below still runs.
        if [ "$PRE_WPA_STATE" != "COMPLETED" ]; then
            connect_association_poll_matches || true
            case "$WPA_STATE" in
                SCANNING|DISCONNECTED)
                    if wpa_cli_ok "$IFACE" scan; then
                        PROFILE_CONNECT_PATH=scan
                        ftpcmd_trace_log scan_requested "after=reconfigure"
                    else
                        ftpcmd_trace_log scan_unavailable "after=reconfigure"
                    fi
                    ;;
            esac
        fi
        # Reconfigure gets a bounded grace share of the one association budget.
        # If it does not prove landing, the common recovery below re-arms the
        # monitor and requests one reassociation.
        GRACE_POLLS=$((TOTAL_POLLS / 3))
        [ "$GRACE_POLLS" -ge 1 ] || GRACE_POLLS=1
        [ "$GRACE_POLLS" -le 20 ] || GRACE_POLLS=20
        if [ "$GRACE_POLLS" -ge "$TOTAL_POLLS" ]; then
            GRACE_POLLS=$((TOTAL_POLLS - 1))
        fi
        for ((_i = 1; _i <= GRACE_POLLS && REMAINING_POLLS > 0; _i++)); do
            wifi_connect_fallback_time_left || break
            if connect_association_poll_matches; then
                ASSOC_MATCH=1
            fi
            REMAINING_POLLS=$((REMAINING_POLLS - 1))
            if [ "$ASSOC_MATCH" = "1" ]; then
                wifi_wpa_run_child rm -f "$WIFI_RUN_DIR/${IFACE}.credential-pending" 2>/dev/null || true
                ftpcmd_trace_log association_verified "path=$PROFILE_CONNECT_PATH id=${CUR_ID:-N/A}"
                echo "associated by $PROFILE_CONNECT_PATH: ssid=\"$CUR_SSID\" freq=$CUR_FREQ id=$CUR_ID"
                wifi_connect_fallback_commit || exit 1
                exit 0
            fi
            if [ "$_i" -lt "$GRACE_POLLS" ] && [ "$REMAINING_POLLS" -gt 0 ]; then
                connect_wait_poll_slot
            fi
        done
    fi
    # --- 공통: owner-neutral 강제 재연결(reassociate 우선, 실패 시 reconnect) → assoc 대기 ---
    # Mode A도 다른 network 블록의 enabled 상태를 바꾸지 않는다. 단일 블록은 최초에 캡처한
    # id를, 다중 블록은 fresh CONNECTED event가 가리킨 id를 그 이후 COMPLETED 폴링으로 증명한다.
    if ! wifi_connect_fallback_time_left; then
        echo "Warning: requested association not completed within ${CONNECT_TIMEOUT}s" >&2
        exit 8
    fi
    if ! connect_event_monitor_arm; then
        echo "Error: failed to arm reconnect event monitor for $IFACE" >&2
        exit 7
    fi
    if [ "$HAS_TARGET" = "1" ] || [ "$APPLY_STORED_CONF" = "1" ]; then
        # The grace starts before reconfigure, which can itself take time.
        # Refresh it for the association wait (15s by default).
        : > "$WIFI_RUN_DIR/${IFACE}.reconfigure-grace" 2>/dev/null || true
    fi
    if [ "$CONNECT_SAVE_PROFILE" = 0 ] && [ "$#" -eq 0 ]; then
        # Monitor attachment/arming and all no-SSID reconnect preflight
        # succeeded. Cancel the older asynchronous save immediately before the
        # first reassociation request, while the exclusive guard is held.
        runtime_no_save_cancel_raw_commit || exit 1
    fi
    CONNECT_TRIGGER=reassociate
    if wpa_cli_ok "$IFACE" reassociate; then
        :
    elif wpa_cli_ok "$IFACE" reconnect; then
        CONNECT_TRIGGER=reconnect
    else
        echo "Error: wpa_cli reassociate/reconnect failed for $IFACE" >&2
        exit 7
    fi
    ftpcmd_trace_log reconnect_requested "method=$CONNECT_TRIGGER"
    # 연결 완료 대기(best-effort, 최대 15s) — 0.1s grid 폴링으로 COMPLETED를 빨리 감지.
    # (실제 association 시간은 물리 과정이라 불변; 폴링 grid만 줄여 끝맺음 반응성 개선)
    WPA_STATE=""; CUR_SSID=""; CUR_FREQ=""; CUR_ID=""
    FRESH_EVENT_ID=""; ASSOC_MATCH=0
    # Plain no-argument reconnects arrive with the full budget. Profile reloads
    # use only the remainder after grace; neither phase resets the counter.
    while [ "$REMAINING_POLLS" -gt 0 ]; do
        wifi_connect_fallback_time_left || break
        if connect_association_poll_matches; then
            ASSOC_MATCH=1
        fi
        # A slow status call may finish after its whole-second timeout rounded
        # past the deadline. Such a late proof cannot complete this attempt.
        if ! wifi_connect_fallback_time_left; then
            ASSOC_MATCH=0
            break
        fi
        REMAINING_POLLS=$((REMAINING_POLLS - 1))
        [ "$ASSOC_MATCH" = "1" ] && break
        [ "$REMAINING_POLLS" -gt 0 ] && connect_wait_poll_slot
    done
    if [ "$ASSOC_MATCH" = "1" ]; then
        if [ "$HAS_TARGET" = "1" ] || [ "$APPLY_STORED_CONF" = "1" ]; then
            wifi_wpa_run_child rm -f "$WIFI_RUN_DIR/${IFACE}.credential-pending" 2>/dev/null || true
        fi
        ftpcmd_trace_log association_verified "path=$CONNECT_TRIGGER id=${CUR_ID:-N/A}"
        echo "associated: ssid=\"${CUR_SSID:-N/A}\" freq=${CUR_FREQ:-N/A} id=${CUR_ID:-N/A} (wpa_state=COMPLETED)"
        wifi_connect_fallback_commit || exit 1
        exit 0
    else
        ftpcmd_trace_log association_timeout "path=$CONNECT_TRIGGER state=${WPA_STATE:-unknown}"
        echo "Warning: requested association not completed within ${CONNECT_TIMEOUT}s" >&2
        echo "         target_id=${TARGET_ID:-any} event_id=${FRESH_EVENT_ID:-none} target_ssid=${TARGET_SSID:-any} target_freq=${FREQ_STR:-any} state=${WPA_STATE:-unknown} id=${CUR_ID:-N/A} ssid=${CUR_SSID:-N/A} freq=${CUR_FREQ:-N/A}" >&2
        echo "         'wifi $NUM scan' / 'wifi $NUM info'로 AP 가용성/대역 점검" >&2
        exit 8
    fi
    ;;
  scan)
    set -euo pipefail
    shift 2
    DIRECTED_SSID=""
    if [ "${1:-}" = "--ssid" ]; then
        [ "$#" -ge 2 ] && [ -n "${2:-}" ] \
            || { echo "Error: --ssid requires a non-empty SSID" >&2; exit 1; }
        DIRECTED_SSID=$2
        shift 2
    fi
    scan_report_start_marker() {
        local scan_start_ms
        [ "${WIFI_SCAN_REPORT_START_MS:-}" = 1 ] && [ -n "$DIRECTED_SSID" ] \
            || return 0
        scan_start_ms=$(wifi_wpa_monotonic_ms) || return 1
        printf 'WIFI_SCAN_START_MS=%s\n' "$scan_start_ms"
    }
    # Band shortcut: 2G/5G must be used alone (no mixing with channel/freq args)
    BAND_FREQS="$(band_freqs "${1:-}")"
    if [ -n "$BAND_FREQS" ]; then
        if [ $# -ne 1 ]; then
            echo "Error: 2G/5G must be used alone (no other channel/freq args)" >&2; exit 1
        fi
        echo "scanning band $1 for $IFACE: $BAND_FREQS"
        if ! wifi_scan_transition_lock_acquire "$IFACE"; then
            echo "Error: scan/association transition busy for $IFACE" >&2; exit 6
        fi
        if ! wifi_wpa_abort_scan_quiesce "$IFACE"; then
            echo "Error: native scan did not quiesce for $IFACE" >&2; exit 6
        fi
        scan_report_start_marker \
            || { echo "Error: failed to read monotonic scan start" >&2; exit 1; }
        if [ -n "$DIRECTED_SSID" ]; then
            iw "$IFACE" scan freq $BAND_FREQS ssid "$DIRECTED_SSID"
        else
            iw "$IFACE" scan freq $BAND_FREQS
        fi
        exit 0
    fi
    for arg in "$@"; do
        [ -n "$(band_freqs "$arg")" ] && { echo "Error: 2G/5G must be used alone (no other channel/freq args)" >&2; exit 1; }
    done
    FREQS=()
    # persist 경로는 아니지만 동일한 재검사 — 오타는 iw에 넘기기 전에 잡는다.
    for arg in "$@"; do
        _f="$(to_freq_mhz_checked "$arg")" || exit 1
        FREQS+=( "$_f" )
    done
    if [ ${#FREQS[@]} -eq 0 ] && [ -z "$DIRECTED_SSID" ]; then
        echo "configure freq not exist" >&2
        exit 1
    fi
    FREQ_STR="${FREQS[*]}"
    if [ -n "$FREQ_STR" ]; then
        echo "scanning freq_list $FREQ_STR for $IFACE"
    else
        echo "scanning all frequencies for $IFACE"
    fi
    if ! wifi_scan_transition_lock_acquire "$IFACE"; then
        echo "Error: scan/association transition busy for $IFACE" >&2; exit 6
    fi
    if ! wifi_wpa_abort_scan_quiesce "$IFACE"; then
        echo "Error: native scan did not quiesce for $IFACE" >&2; exit 6
    fi
    scan_report_start_marker \
        || { echo "Error: failed to read monotonic scan start" >&2; exit 1; }
    if [ -n "$FREQ_STR" ] && [ -n "$DIRECTED_SSID" ]; then
        iw "$IFACE" scan freq "${FREQS[@]}" ssid "$DIRECTED_SSID"
    elif [ -n "$FREQ_STR" ]; then
        iw "$IFACE" scan freq "${FREQS[@]}"
    else
        iw "$IFACE" scan ssid "$DIRECTED_SSID"
    fi
    ;;
  mscan)
    set -euo pipefail
    shift 2
    # "get" => dump scan results (getscantable)
    if [ "${1:-}" == "get" ]; then
        mlanutl "$IFACE" getscantable
        exit 0
    fi
    # mlanutl setuserscan based scan. Same arg style as scan (channels / 2G / 5G),
    # converted to setuserscan chan tokens (channel#+band: 2.4G->'g', 5G->'a').
    # chan= 을 빼면 드라이버가 국가 설정이 허용한 채널을 모두 스캔한다.
    SCAN_ARGS=()
    if [ "${1:-}" = "--ssid" ]; then
        # mlanutl 은 32바이트 뒤를 말없이 잘라 다른 이름을 찾는다. 넘기기 전에 거부한다.
        wifi_wpa_run_child_call wifi_ssid_to_conf_value "${2:-}" >/dev/null || {
            echo "Error: --ssid requires an SSID of valid UTF-8, 1-32 bytes, without C0 controls or DEL" >&2
            exit 1
        }
        SCAN_ARGS+=( "ssid=$2" )
        shift 2
    fi
    CHAN_STR=""
    BAND_CHANS="$(band_chans "${1:-}")"
    if [ -n "$BAND_CHANS" ]; then
        if [ $# -ne 1 ]; then
            echo "Error: 2G/5G must be used alone (no other channel args)" >&2; exit 1
        fi
        CHAN_STR="$BAND_CHANS"
    else
        for arg in "$@"; do
            [ -n "$(band_chans "$arg")" ] && { echo "Error: 2G/5G must be used alone (no other channel args)" >&2; exit 1; }
        done
        CHANS=()
        for arg in "$@"; do
            ch="$(freq_to_channel "$arg")"
            if ! [[ "$ch" =~ ^[0-9]+$ ]]; then
                echo "Error: invalid channel/freq '$arg'" >&2; exit 1
            fi
            if (( ch <= 14 )); then
                CHANS+=( "${ch}g" )
            else
                CHANS+=( "${ch}a" )
            fi
        done
        CHAN_STR="$(IFS=,; echo "${CHANS[*]}")"
    fi
    [ -z "$CHAN_STR" ] || SCAN_ARGS+=( "chan=$CHAN_STR" )
    SCAN_DESC="${SCAN_ARGS[*]}"
    [ -n "$CHAN_STR" ] || SCAN_DESC="${SCAN_DESC:+$SCAN_DESC }(all channels)"
    echo "mscan (setuserscan) $SCAN_DESC for $IFACE"
    if ! wifi_scan_transition_lock_acquire "$IFACE"; then
        echo "Error: scan/association transition busy for $IFACE" >&2; exit 6
    fi
    if ! wifi_wpa_abort_scan_quiesce "$IFACE"; then
        echo "Error: native scan did not quiesce for $IFACE" >&2; exit 6
    fi
    mlanutl "$IFACE" setuserscan "${SCAN_ARGS[@]}"
    echo "(results: wifi $NUM mscan get)"
    ;;
  rate)
    if [ -z "${3:-}" ]; then
        echo "--- Configured rate_adapt ($WIFI_INIT_CONF_JSON) ---"
        if [ -f "$WIFI_INIT_CONF_JSON" ] && command -v jq >/dev/null 2>&1; then
            jq -r ".${IFACE}.rate_adapt // \"(not configured)\"" "$WIFI_INIT_CONF_JSON"
        else
            echo "(JSON or jq not available)"
        fi
        echo ""
        echo "--- Live rate_adapt_cfg ($IFACE) ---"
        mlanutl "$IFACE" rate_adapt_cfg 2>/dev/null || echo "(rate_adapt_cfg not available)"
        echo ""
        echo "Note: Connected-state SET is unsupported. Configured values reach the FW only through the"
        echo "      boot path, before association, and several gates can skip it (interface enable,"
        echo "      rate_adapt.enabled; see guide 11.5). The configured block above is an intent, not a"
        echo "      promise - read the live block above for the current FW state."
        echo "      fwcfg_watch, when the logger runs for this interface with fwcfg_watch_sec > 0, logs"
        echo "      later changes of the live value to syslog; it never compares live against JSON."
        if [ "$IFACE" = "mlan0" ]; then
            echo "      The documented 30/50 restore on roam COMPLETED did not reproduce here (0.5.6, 2026-08-31),"
            echo "      but a same-ESS BSS roam was not exercised, so it is not fully ruled out. See guide 11.5."
        else
            echo "      The documented 30/50 restore on association COMPLETED is untested on this interface;"
            echo "      treat a reset as still possible. See guide 11.5."
        fi
    else
        if [ "$#" -ne 6 ]; then
            echo "Usage: wifi $NUM rate <mode:0|1> <low:0..100|255> <high:0..100|255> <interval_ms>" >&2
            exit 1
        fi
        _rate_mode=$3
        _rate_low=$4
        _rate_high=$5
        _rate_interval=$6
        for _rate_value in "$_rate_mode" "$_rate_low" "$_rate_high" "$_rate_interval"; do
            case "$_rate_value" in ''|*[!0-9]*) echo "Error: rate values must be non-negative integers" >&2; exit 1 ;; esac
        done
        wifi_conf_json_lock "$IFACE.rate_adapt" || exit 1
        _rate_tmp=$(safe_tmp_for "$WIFI_INIT_CONF_JSON") || exit 1
        if ! jq --arg iface "$IFACE" \
                --argjson mode "$_rate_mode" --argjson low "$_rate_low" \
                --argjson high "$_rate_high" --argjson interval "$_rate_interval" '
                # 통째 대입은 동거 키(_comment, enabled)를 지운다 — 값만 덮어쓴다.
                .[$iface].rate_adapt = ((.[$iface].rate_adapt // {}) + {
                    mode: $mode, low_thresh: $low, high_thresh: $high, interval_ms: $interval
                })
            ' "$WIFI_INIT_CONF_JSON" > "$_rate_tmp"; then
            rm -f -- "$_rate_tmp"
            echo "Error: failed to stage rate_adapt JSON" >&2
            exit 1
        fi
        if ! declare -f wifi_fw_validate_rate_config >/dev/null 2>&1 \
           || ! wifi_fw_validate_rate_config "$_rate_tmp" "$IFACE"; then
            rm -f -- "$_rate_tmp"
            echo "Error: invalid rate config (mode 0|1; static 0..100 with low<high, or 255/255; interval positive 10ms multiple, and for mode 1 interval 100..655350 ms)" >&2
            exit 1
        fi
        # 위 검증은 문서를 하나씩 보므로 문서가 둘인 결과를 통과시킨다(#536).
        if ! wifi_json_object_ok "$_rate_tmp"; then
            rm -f -- "$_rate_tmp"
            echo "Error: $IFACE.rate_adapt not updated: jq output is not a single JSON object; $WIFI_INIT_CONF_JSON left unchanged" >&2
            exit 1
        fi
        if ! safe_install_sync "$_rate_tmp" "$WIFI_INIT_CONF_JSON"; then
            rm -f -- "$_rate_tmp"
            echo "Error: failed to persist rate_adapt JSON" >&2
            exit 1
        fi
        rm -f -- "$_rate_tmp"
        wifi_conf_json_unlock
        echo "rate_adapt configured for $IFACE: mode=$_rate_mode low=$_rate_low high=$_rate_high interval_ms=$_rate_interval"
        if [ "$(jq -r --arg i "$IFACE" '
                if (.[$i].rate_adapt.enabled == null) then "true"
                else (.[$i].rate_adapt.enabled | tostring) end' \
                "$WIFI_INIT_CONF_JSON" 2>/dev/null)" != "true" ]; then
            echo "Note: ${IFACE}.rate_adapt.enabled=false — 값은 저장되지만 부팅 시 적용되지 않는다."
        fi
        echo "Apply: next boot before association. Current connection is unchanged."
    fi
    ;;
  mcs)
    if [ -z "${3:-}" ]; then
        # GET: show current mcs_tier from JSON + live mcstiercfg
        echo "--- JSON config ($WIFI_INIT_CONF_JSON) ---"
        if [ -f "$WIFI_INIT_CONF_JSON" ] && command -v jq >/dev/null 2>&1; then
            jq -r ".${IFACE}.mcs_tier // \"(not configured)\"" "$WIFI_INIT_CONF_JSON"
        else
            echo "(JSON or jq not available)"
        fi
        echo ""
        echo "--- Live mcstiercfg ($IFACE) ---"
        mlanutl "$IFACE" mcstiercfg 2>/dev/null || echo "(mcstiercfg not available)"
        if [ "$IFACE" = "mlan0" ]; then
            echo ""
            echo "--- Live 11axcfg ($IFACE, HE capability map) ---"
            mlanutl "$IFACE" 11axcfg 2>/dev/null || echo "(11axcfg not available)"
        fi
    elif [ "$3" == "off" ] || [ "$3" == "0" ]; then
        # Disable mcs_tier
        wifi_conf_json_lock "$IFACE.mcs_tier.enabled" || exit 1
        # 성공 문구는 실제로 바꿨을 때만 — jq 실패·빈 결과에도 성공을 알렸다(#536).
        if jq --arg iface "$IFACE" '.[$iface].mcs_tier.enabled = false' \
                "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp" \
           && wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp" \
           && mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"; then
            wifi_conf_json_unlock
            echo "mcs_tier disabled for $IFACE in $WIFI_INIT_CONF_JSON"
            echo "(applies before association on next boot; current association is unchanged)"
        else
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: $IFACE.mcs_tier.enabled not updated; $WIFI_INIT_CONF_JSON left unchanged" >&2
            exit 1
        fi
    elif [ "$3" == "on" ] || [ "$3" == "1" ]; then
        # Enable mcs_tier with stored JSON values (re-apply ht/vht/he)
        wifi_conf_json_lock "$IFACE.mcs_tier.enabled" || exit 1
        if jq --arg iface "$IFACE" '.[$iface].mcs_tier.enabled = true' \
                "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp" \
           && wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp" \
           && mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"; then
            wifi_conf_json_unlock
            echo "mcs_tier enabled for $IFACE in $WIFI_INIT_CONF_JSON"
            echo "(applies and is GET-verified before association on next boot)"
        else
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: $IFACE.mcs_tier.enabled not updated; $WIFI_INIT_CONF_JSON left unchanged" >&2
            exit 1
        fi
    elif [ "$3" == "reset" ]; then
        # Reset: disable in JSON + restore live
        wifi_conf_json_lock "$IFACE.mcs_tier.enabled" || exit 1
        if jq --arg iface "$IFACE" '.[$iface].mcs_tier.enabled = false' \
                "$WIFI_INIT_CONF_JSON" > "${WIFI_INIT_CONF_JSON}.tmp" \
           && wifi_json_object_ok "${WIFI_INIT_CONF_JSON}.tmp" \
           && mv "${WIFI_INIT_CONF_JSON}.tmp" "$WIFI_INIT_CONF_JSON"; then
            wifi_conf_json_unlock
            echo "mcs_tier disabled for $IFACE (FW defaults return on next boot)"
        else
            rm -f "${WIFI_INIT_CONF_JSON}.tmp"
            echo "Error: $IFACE.mcs_tier.enabled not updated; $WIFI_INIT_CONF_JSON left unchanged" >&2
            exit 1
        fi
    else
        # SET: wifi 0 mcs ht 7 vht 7 he 7
        shift 2  # remove iface and "mcs"
        MCS_HT="" MCS_VHT="" MCS_HE=""
        MCS_ARGS=""
        while [ $# -gt 0 ]; do
            case "$1" in
                ht)
                    [ -z "${2:-}" ] && { echo "Error: ht requires a value (7 or 15)"; exit 1; }
                    case "$2" in
                        7|15) MCS_HT="$2"; MCS_ARGS="$MCS_ARGS ht $2" ;;
                        *) echo "Error: ht must be 7 or 15"; exit 1 ;;
                    esac
                    shift 2 ;;
                vht)
                    [ -z "${2:-}" ] && { echo "Error: vht requires a value (7/8/9)"; exit 1; }
                    case "$2" in
                        7|8|9) MCS_VHT="$2"; MCS_ARGS="$MCS_ARGS vht $2" ;;
                        *) echo "Error: vht must be 7, 8, or 9"; exit 1 ;;
                    esac
                    shift 2 ;;
                he)
                    [ -z "${2:-}" ] && { echo "Error: he requires a value (7/9/11)"; exit 1; }
                    if [ "$IFACE" != "mlan0" ]; then
                        echo "Error: $IFACE supports up to 802.11ac; HE is unsupported" >&2
                        exit 1
                    fi
                    case "$2" in
                        7|9|11) MCS_HE="both $2"; MCS_ARGS="$MCS_ARGS he both $2" ;;
                        *) echo "Error: he must be 7, 9, or 11"; exit 1 ;;
                    esac
                    shift 2 ;;
                *) usage_error "unknown option '$1' for 'mcs'" mcs ;;
            esac
        done
        if [ -z "$MCS_ARGS" ]; then
            echo "Error: specify at least one of: ht, vht, he"
            exit 1
        fi
        # 문자열 타입을 유지한 채 원자 갱신한다. FW live SET은 connected 상태의 현재
        # association capability를 바꾸지 못하므로 실행하지 않는다.
        wifi_conf_json_lock "$IFACE.mcs_tier" || exit 1
        _mcs_tmp=$(safe_tmp_for "$WIFI_INIT_CONF_JSON") || exit 1
        if ! jq --arg iface "$IFACE" --arg ht "$MCS_HT" --arg vht "$MCS_VHT" --arg he "$MCS_HE" '
                .[$iface].mcs_tier.enabled = true
                | if $ht != "" then .[$iface].mcs_tier.ht = $ht else . end
                | if $vht != "" then .[$iface].mcs_tier.vht = $vht else . end
                | if $he != "" then .[$iface].mcs_tier.he = $he else . end
            ' "$WIFI_INIT_CONF_JSON" > "$_mcs_tmp" \
           || ! wifi_json_object_ok "$_mcs_tmp" \
           || ! safe_install_sync "$_mcs_tmp" "$WIFI_INIT_CONF_JSON"; then
            rm -f -- "$_mcs_tmp"
            echo "Error: failed to update mcs_tier JSON" >&2
            exit 1
        fi
        rm -f -- "$_mcs_tmp"
        wifi_conf_json_unlock
        echo "mcs_tier updated for $IFACE:$MCS_ARGS"
        echo "JSON: enabled=true$( [ -n "$MCS_HT" ] && echo " ht=$MCS_HT" )$( [ -n "$MCS_VHT" ] && echo " vht=$MCS_VHT" )$( [ -n "$MCS_HE" ] && echo " he=$MCS_HE" )"
        echo "Apply: next boot before association (SET + mcstiercfg/11axcfg GET verification)"
    fi
    ;;
  nss)
    # #504: 광고 NSS intent(antcfgnss) 조회·설정. SET 은 JSON 만 바꾼다(fwcfg_update 참고).
    case "$IFACE" in mlan0|mlan1) ;; *) usage_error "$IFACE does not support 'nss'" nss ;; esac
    shift 2
    fwcfg_take_args antcfgnss "$@" || exit 1
    set -- ${FWCFG_ARGS[@]+"${FWCFG_ARGS[@]}"}
    [ "$#" -le 1 ] || usage_error "unexpected arguments for 'nss'" nss
    case "${1:-}" in
        ''|get)
            [ "$FWCFG_FORCE" = 0 ] || usage_error "unexpected arguments for 'nss'" nss
            fwcfg_show_nss
            ;;
        off)
            fwcfg_update antcfgnss off '.[$i].antcfgnss.enabled = false' || exit 1
            echo "antcfgnss disabled for $IFACE in $WIFI_INIT_CONF_JSON"
            echo "Apply: next wifi_init start (including reboot) keeps the driver default host NSS intent"
            ;;
        on)
            fwcfg_update antcfgnss enable '.[$i].antcfgnss.enabled = true' || exit 1
            fwcfg_report_nss
            ;;
        *)
            case "$1" in
                1) _nss_value=0x1111 ;;
                2) _nss_value=0x2222 ;;
                *) _nss_value="$1" ;;
            esac
            fwcfg_update antcfgnss enable '
                .[$i].antcfgnss.enabled = true
                | .[$i].antcfgnss.value = $v1
                | .[$i].antcfgnss.verify.user_htstream = $v1
            ' "$_nss_value" || exit 1
            fwcfg_report_nss
            ;;
    esac
    ;;
  antcfg)
    # #504: FW Tx/Rx 안테나 경로(antcfg) 조회·설정. SET 은 JSON 만 바꾼다(fwcfg_update 참고).
    case "$IFACE" in mlan0|mlan1) ;; *) usage_error "$IFACE does not support 'antcfg'" antcfg ;; esac
    shift 2
    fwcfg_take_args antcfg "$@" || exit 1
    set -- ${FWCFG_ARGS[@]+"${FWCFG_ARGS[@]}"}
    case "${1:-}" in
        ''|get)
            { [ "$#" -le 1 ] && [ "$FWCFG_FORCE" = 0 ]; } || usage_error "unexpected arguments for 'antcfg'" antcfg
            fwcfg_show_antcfg
            ;;
        off)
            [ "$#" -eq 1 ] || usage_error "unexpected arguments for 'antcfg'" antcfg
            fwcfg_update antcfg off '.[$i].antcfg.enabled = false' || exit 1
            echo "antcfg disabled for $IFACE in $WIFI_INIT_CONF_JSON"
            echo "Apply: next wifi_init start (including reboot) issues no antcfg SET (FW default antenna path)"
            ;;
        on)
            [ "$#" -eq 1 ] || usage_error "unexpected arguments for 'antcfg'" antcfg
            fwcfg_update antcfg enable '.[$i].antcfg.enabled = true' || exit 1
            fwcfg_report_antcfg
            ;;
        *)
            [ "$#" -le 2 ] || usage_error "unexpected arguments for 'antcfg'" antcfg
            # 바뀐 tx/rx 에 이전 verify 를 남기면 다음 부팅 GET 비교가 옛 기대값으로 실패한다 — 지우고
            # log-only 로 둔다(값이 같으면 verify 유지).
            fwcfg_update antcfg enable '
                (.[$i].antcfg // {}) as $old
                | .[$i].antcfg.enabled = true
                | .[$i].antcfg.tx = $v1
                | .[$i].antcfg.rx = $v2
                | if $old.tx != $v1 or $old.rx != $v2 then del(.[$i].antcfg.verify) else . end
            ' "$1" "${2:-}" || exit 1
            fwcfg_report_antcfg
            ;;
    esac
    ;;
  standard)
    if [[ "$3" == "4" ]] || [[ "$3" == "n" ]] || [[ "$3" == "N" ]]; then
        VAL="n"
    elif [[ "$3" == "5" ]] || [[ "$3" == "ac" ]] || [[ "$3" == "AC" ]]; then
        VAL="ac"
    elif [[ "$3" == "6" ]] || [[ "$3" == "ax" ]] || [[ "$3" == "AX" ]]; then
        VAL="ax"
    else
        usage_bad_value standard "$3"
    fi

    if [ "$IFACE" = "mlan1" ] && [ "$VAL" = "ax" ]; then
        echo "Error: mlan1 does not support ax (11ax). Use n or ac." >&2
        exit 1
    fi

    # persist/staged radio.mode가 새 STANDARD를 초과하면 부팅 후 bandcfg가 거부됨 — 경고
    R_MODE_CUR=$(radio_stage_get "$IFACE" mode)
    [ -z "$R_MODE_CUR" ] && \
        R_MODE_CUR=$(jq -r ".${IFACE}.radio.mode // empty" "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    if [ -n "$R_MODE_CUR" ] && [ "$(mode_rank "$R_MODE_CUR")" -gt "$(mode_rank "$VAL")" ]; then
        echo "Warning: persisted radio.mode=$R_MODE_CUR exceeds new STANDARD=$VAL." >&2
        echo "         Lower it with 'wifi $NUM mode $VAL' or bandcfg will fail after reboot." >&2
    fi

    update_json_iface "$IFACE" "STANDARD" "$VAL" || exit 1
    echo "STANDARD updated to $VAL for $IFACE in $WIFI_INIT_CONF_JSON"
    note_iface_radio_apply
    ;;
  mode)
    # 무선 모드(b/g/a/n/ac/ax) persist. 런타임 적용은 radio-apply.
    # exit: 0=ok 2=usage 9=json
    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: mode supports mlan0/mlan1 only" >&2
        exit 2
    fi
    MODE_VAL=$(echo "${3:-}" | tr '[:upper:]' '[:lower:]')
    if [ -z "$MODE_VAL" ] || [ "$MODE_VAL" = "get" ]; then
        echo "--- Committed ($WIFI_INIT_CONF_JSON) ---"
        jq -r ".${IFACE}.radio.mode // \"(not configured: chip default)\"" \
            "$WIFI_INIT_CONF_JSON" 2>/dev/null || echo "(JSON/jq not available)"
        MODE_PEND=$(radio_stage_get "$IFACE" mode)
        echo "--- Staged (radio-apply 대기) ---"
        echo "${MODE_PEND:-(none)}"
        echo "--- Effective STANDARD (dev_cap_mask, 부팅 적용) ---"
        jq -r "(.${IFACE}.STANDARD // \"\") as \$s | if \$s != \"\" then \$s else (.global.STANDARD // \"\") end
            | if . == \"\" then \"(not set: chip max)\" else . end" \
            "$WIFI_INIT_CONF_JSON" 2>/dev/null || echo "(JSON/jq not available)"
        echo "--- Live bandcfg ($IFACE) ---"
        mlanutl "$IFACE" bandcfg 2>/dev/null || echo "(bandcfg not available)"
        exit 0
    fi
    MODE_MASK=$(wifi_init_mode_to_bandcfg_mask "$MODE_VAL")
    if [ -z "$MODE_MASK" ]; then
        echo "Error: mode must be one of b|g|a|n|ac|ax" >&2
        exit 2
    fi
    if [ "$IFACE" = "mlan1" ] && [ "$MODE_VAL" = "ax" ]; then
        echo "Error: mlan1 does not support ax (11ax). Use n or ac." >&2
        exit 2
    fi
    # STANDARD(dev_cap_mask)가 더 낮으면 FW cap이 잘려 bandcfg가 거부됨 — 사전 경고
    EFF_STD=$(jq -r "(.${IFACE}.STANDARD // \"\") as \$s | if \$s != \"\" then \$s else (.global.STANDARD // \"\") end" "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    if [ -n "$EFF_STD" ] && [ "$(mode_rank "$MODE_VAL")" -gt "$(mode_rank "$EFF_STD")" ]; then
        echo "Warning: STANDARD=$EFF_STD caps FW capability below mode=$MODE_VAL." >&2
        echo "         radio-apply will fail (exit 4) until 'wifi $NUM standard $MODE_VAL' + reboot." >&2
    fi
    # b/g(2.4G 전용 마스크) + 5G 전용 freq_list는 연결 불가 조합 — 사전 경고
    # (persist는 허용: freq를 이후에 바꿀 수 있으므로. 강제 거부는 radio-apply exit 11)
    if [ "$MODE_VAL" = "b" ] || [ "$MODE_VAL" = "g" ]; then
        MODE_FREQ_BANDS=$(wifi_init_conf_freq_bands "${WPA_CONF_DIR:-/etc/wpa_supplicant}/wpa_supplicant-${IFACE}.conf")
        if [ "$MODE_FREQ_BANDS" = "5G" ]; then
            echo "Warning: freq_list is 5G-only but mode=$MODE_VAL is 2.4G-only — radio-apply will be rejected (exit 11)." >&2
            echo "         Change freq with 'wifi $NUM freq <2.4G ch>' before applying." >&2
        fi
    fi
    radio_stage_set "$IFACE" "mode" "$MODE_VAL" || { echo "Error: stage write failed" >&2; exit 9; }
    echo "radio.mode = $MODE_VAL (bandcfg $MODE_MASK) staged for $IFACE"
    echo "(apply: 'wifi $NUM radio-apply' — 성공 시에만 JSON persist, 취소: 'wifi $NUM radio-discard')"
    exit 0
    ;;
  bw)
    # 대역폭(20/40/80MHz) persist. 런타임 적용은 radio-apply.
    # exit: 0=ok 2=usage 9=json
    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: bw supports mlan0/mlan1 only" >&2
        exit 2
    fi
    BW_VAL=$(echo "${3:-}" | tr '[:upper:]' '[:lower:]')
    if [ -z "$BW_VAL" ] || [ "$BW_VAL" = "get" ]; then
        echo "--- Committed ($WIFI_INIT_CONF_JSON) ---"
        jq -r ".${IFACE}.radio.bw // \"(not configured: chip default)\"" \
            "$WIFI_INIT_CONF_JSON" 2>/dev/null || echo "(JSON/jq not available)"
        BW_PEND=$(radio_stage_get "$IFACE" bw)
        echo "--- Staged (radio-apply 대기) ---"
        echo "${BW_PEND:-(none)}"
        echo "--- Live htcapinfo/vhtcfg ($IFACE) ---"
        mlanutl "$IFACE" htcapinfo 2>/dev/null || echo "(htcapinfo not available)"
        mlanutl "$IFACE" vhtcfg 2 2 2>/dev/null || echo "(vhtcfg not available)"
        exit 0
    fi
    case "$BW_VAL" in
        20|40|80|auto|default) ;;  # default = AP 따라(committed 제거)
        *)
            echo "Error: bw must be one of 20|40|80|auto|default" >&2
            exit 2
            ;;
    esac
    radio_stage_set "$IFACE" "bw" "$BW_VAL" || { echo "Error: stage write failed" >&2; exit 9; }
    echo "radio.bw = $BW_VAL staged for $IFACE"
    echo "(apply: 'wifi $NUM radio-apply' — 성공 시에만 JSON persist, 취소: 'wifi $NUM radio-discard')"
    exit 0
    ;;
  radio-discard | radio_discard)
    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: radio-discard supports mlan0/mlan1 only" >&2
        exit 2
    fi
    rm -f "$(radio_pending_path "$IFACE" mode)" "$(radio_pending_path "$IFACE" bw)"
    echo "staged radio mode/bw changes discarded for $IFACE"
    exit 0
    ;;
  radio-apply | radio_apply)
    # staged(pending) radio.mode/radio.bw를 적용하고 성공 시에만 JSON에 commit하는
    # 트랜잭션 시퀀스. 실패 시 적용 전 스냅샷으로 라이브 롤백 + 재연결.
    # mode 변경: disconnect → bandcfg(재시도) → cap → reconfigure → reconnect
    # bw-only: cap(htcapinfo/vhtcfg, mlan0 ax 는 11axcfg HE 5G 폭 비트까지) → reassociate  (무중단, #510)
    #          성공 = reassociate 뒤 새 결합 이벤트(CONNECTED) + COMPLETED. 이미 COMPLETED 여도 이벤트가
    #          없으면 재결합이 없었던 것으로 보고 8(#513)
    # → assoc 대기(실제 시간 ASSOC_TIMEOUT) → commit(또는 bw=default면 radio.bw 삭제)
    # exit: 0=ok 2=usage 3=env 4=bandcfg 5=htcapinfo 6=vhtcfg 7=wpa_cli 8=assoc-timeout/no-new-assoc 9=json/commit 11=b/g+5G-freq 12=11axcfg
    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: radio-apply supports mlan0/mlan1 only" >&2
        exit 2
    fi
    ASSOC_TIMEOUT="${3:-$ASSOC_TIMEOUT_DEFAULT}"
    if ! [[ "$ASSOC_TIMEOUT" =~ ^[0-9]+$ ]] || [ "$ASSOC_TIMEOUT" -lt 1 ]; then
        echo "Error: timeout_s must be a positive integer" >&2
        exit 2
    fi
    ASSOC_TIMEOUT=$((10#$ASSOC_TIMEOUT))   # 08/09 등 선행 0 → 10진수 정규화 (폴링 *10 산술의 8진수 에러 방지)
    for _tool in mlanutl wpa_cli jq; do
        if ! command -v "$_tool" >/dev/null 2>&1; then
            echo "Error: $_tool not found" >&2
            exit 3
        fi
    done
    if [ ! -f "$WIFI_INIT_CONF_JSON" ]; then
        echo "Error: $WIFI_INIT_CONF_JSON not found" >&2
        exit 3
    fi
    # Lock before reading committed radio settings: OPC may update them while
    # a CLI caller waits for the interface transition. Keep global JSON FD8
    # through live apply/rollback and commit, in scan -> JSON order.
    if ! wifi_scan_transition_lock_acquire "$IFACE"; then
        echo "Error: scan/association transition busy for $IFACE" >&2
        exit 6
    fi
    wifi_radio_json_lock_acquire
    _json_lock_rc=$?
    if [ "$_json_lock_rc" -ne 0 ]; then
        echo "Error: $(wifi_radio_json_lock_failure "$_json_lock_rc")" >&2
        exit 9
    fi
    RADIO_JSON_LOCKED=1
    # bw-only 재결합 확인용 wpa_cli 이벤트 감시기도 어떤 종료 경로에서든 정리한다(#513, 안 붙였으면 no-op).
    trap 'connect_event_monitor_cleanup; wifi_wpa_run_child sync' EXIT
    # JSON 파손이 '설정 없음(exit 0)'으로 위장하지 않도록 유효성 선검사. 빈·공백·문서 두 개 설정도
    # 라이브 변경 전에 여기서 막는다 — `jq -e .` 는 jq 버전에 따라 이들을 통과시켰다(#540).
    if ! wifi_wpa_run_child_call wifi_json_object_ok "$WIFI_INIT_CONF_JSON" >/dev/null 2>&1; then
        echo "Error: invalid JSON in $WIFI_INIT_CONF_JSON" >&2
        exit 9
    fi
    R_MODE_JSON=$(wifi_wpa_child_exec jq -r ".${IFACE}.radio.mode // empty" "$WIFI_INIT_CONF_JSON" 2>/dev/null) || {
        echo "Error: cannot read .${IFACE}.radio.mode from $WIFI_INIT_CONF_JSON" >&2
        exit 9
    }
    R_BW_JSON=$(wifi_wpa_child_exec jq -r ".${IFACE}.radio.bw // empty" "$WIFI_INIT_CONF_JSON" 2>/dev/null) || {
        echo "Error: cannot read .${IFACE}.radio.bw from $WIFI_INIT_CONF_JSON" >&2
        exit 9
    }
    # 적용 대상 = staged(pending) 우선, 없으면 committed 재적용
    R_MODE_PEND=$(wifi_wpa_child_call radio_stage_get "$IFACE" mode)
    R_BW_PEND=$(wifi_wpa_child_call radio_stage_get "$IFACE" bw)
    R_MODE="${R_MODE_PEND:-$R_MODE_JSON}"
    R_BW="${R_BW_PEND:-$R_BW_JSON}"
    if [ -z "$R_MODE" ] && [ -z "$R_BW" ]; then
        echo "nothing to apply: radio.mode/radio.bw not staged or committed for $IFACE"
        exit 0
    fi
    # bw=default: cap은 AP 최대(80=0x05c20000/bwcfg1)로 열어 AP 따라가게 하고,
    # commit 시 radio.bw를 JSON에서 삭제(부팅 재적용 대상에서 제외 = 디폴트 복귀).
    R_BW_DEFAULT=""
    R_BW_CAP="$R_BW"
    if [ "$R_BW" = "default" ]; then
        R_BW_CAP=80
        # radio.bw 삭제(__del__)는 staged default일 때만 — committed 잔재가
        # 사용자 미요청 삭제를 유발하지 않도록 staged 입력에 한정.
        [ "$R_BW_PEND" = "default" ] && R_BW_DEFAULT=1
    fi
    # freq↔mode 교차 검증: b/g 마스크(0x1/0x3)는 5G 비트가 없어 freq_list가
    # 5G 전용이면 스캔 채널 0개("Scan: No channel configured")로 영구 SCANNING에
    # 빠진다 → 링크를 건드리기 전에 즉시 거부. 2G+5G 혼합이면 안내만 출력.
    if [ "$R_MODE" = "b" ] || [ "$R_MODE" = "g" ]; then
        R_CONF="${WPA_CONF_DIR:-/etc/wpa_supplicant}/wpa_supplicant-${IFACE}.conf"
        R_FREQ_BANDS=$(wifi_wpa_child_call wifi_init_conf_freq_bands "$R_CONF")
        if [ "$R_FREQ_BANDS" = "5G" ]; then
            echo "Error: mode=$R_MODE is 2.4G-only but common freq_list in $R_CONF is 5G-only — STA can never associate." >&2
            echo "       Fix with 'wifi $NUM freq <2.4G ch>' or 'wifi $NUM mode a' (or higher), then retry." >&2
            exit 11
        elif [ "$R_FREQ_BANDS" = "2G 5G" ]; then
            echo "Notice: mode=$R_MODE is 2.4G-only — 5G entries in freq_list will be silently ignored."
        fi
    fi
    if [ -n "$R_MODE" ]; then
        MODE_MASK=$(wifi_wpa_child_call wifi_init_mode_to_bandcfg_mask "$R_MODE")
        if [ -z "$MODE_MASK" ]; then
            echo "Error: invalid radio.mode '$R_MODE' in $WIFI_INIT_CONF_JSON" >&2
            exit 2
        fi
        if [ "$IFACE" = "mlan1" ] && [ "$R_MODE" = "ax" ]; then
            echo "Error: mlan1 does not support ax (11ax)" >&2
            exit 2
        fi
    fi
    # FD7/FD8 were acquired before the committed-setting read above.
    if ! wifi_wpa_abort_scan_quiesce "$IFACE"; then
        echo "Error: native scan did not quiesce for $IFACE" >&2
        exit 6
    fi
    # 실패 시 롤백용 적용 전 스냅샷
    SNAP_BAND=$(wifi_wpa_child_close; mlanutl "$IFACE" bandcfg 2>/dev/null | sed -n 's/.*Infra Band: \(0x[0-9a-fA-F]*\).*/\1/p' | head -1)
    SNAP_HT_OUT=$(wifi_wpa_child_exec mlanutl "$IFACE" htcapinfo 2>/dev/null)
    SNAP_HT_BG=$(wifi_wpa_child_close; printf '%s\n' "$SNAP_HT_OUT" | sed -n 's/^[[:space:]]*BG band:[[:space:]]*\(0x[0-9a-fA-F]*\).*/\1/p' | head -1)
    SNAP_HT_A=$(wifi_wpa_child_close; printf '%s\n' "$SNAP_HT_OUT" | sed -n 's/^[[:space:]]*A band:[[:space:]]*\(0x[0-9a-fA-F]*\).*/\1/p' | head -1)
    SNAP_VHT_OUT=$(wifi_wpa_child_exec mlanutl "$IFACE" vhtcfg 2 2 2>/dev/null)
    SNAP_VHTCAP=$(wifi_wpa_child_close; printf '%s\n' "$SNAP_VHT_OUT" | awk '/VHT Capabilities Info/ {print $NF; exit}')
    case "$SNAP_VHT_OUT" in
        *"Follow BW in the 11N"*) SNAP_VHTBW=0 ;;
        *"Follow BW in VHT"*)     SNAP_VHTBW=1 ;;
        *)                        SNAP_VHTBW="" ;;
    esac
    # HE 능력(11axcfg) 5 GHz 레코드 — 적용 대상(mlan0·STANDARD ax)일 때만. 롤백은 레코드 전체를 SET(#510)
    SNAP_HE=$(wifi_wpa_child_call wifi_init_he_bw_snapshot "$IFACE")
    # httxcfg 두 대역 값 — mlan0 일 때만. 롤백은 대역별로 되돌린다(#510)
    SNAP_HTTX=$(wifi_wpa_child_call wifi_httx_snapshot "$IFACE")

    # bandcfg(=mode 적용)는 disconnect가 필요하다. mode를 새로 stage했거나,
    # committed mode가 라이브 bandcfg와 달라 재적용이 필요할 때만 disconnect 경로.
    # bw만 바꾸는 경우는 cap 적용 후 reassociate — 실기에서 HE 80↔40↔20
    # 양방향 전환이 검증된 무중단 경로(disconnect/reconnect는 40에서 SCANNING).
    APPLY_MODE=""
    if [ -n "$R_MODE_PEND" ]; then
        APPLY_MODE=1
    elif [ -n "$R_MODE" ] && [ -n "$MODE_MASK" ]; then
        # committed mode가 라이브와 다르면 bandcfg 재적용 — 부팅 connected-skip
        # (wifi_init.sh) 후 'wifi N radio-apply' 복구 경로가 mode를 실제 적용하도록.
        _live_band=$(wifi_wpa_child_close; printf '%s' "${SNAP_BAND:-}" | tr 'ABCDEF' 'abcdef')
        _want_band=$(wifi_wpa_child_close; printf '%s' "$MODE_MASK" | tr 'ABCDEF' 'abcdef')
        if [ "$_live_band" != "$_want_band" ]; then
            APPLY_MODE=1
            wifi_wpa_run_child logger -p local0.info "[$tag:$LINENO] [$IFACE] committed mode=$R_MODE not live (band ${_live_band:-none} != $_want_band) — applying via bandcfg"
        fi
    fi
    wifi_wpa_run_child logger -p local0.info "[$tag:$LINENO] [$IFACE] radio-apply: mode=${R_MODE:-keep} bw=${R_BW:-keep} (pending: mode=${R_MODE_PEND:-no} bw=${R_BW_PEND:-no}, path=$([ -n "$APPLY_MODE" ] && echo mode || echo bw-only))"

    if [ -n "$APPLY_MODE" ]; then
        # === mode 변경 경로: disconnect → bandcfg(재시도) → cap → reconfigure → reconnect ===
        # disconnect 는 재연결(끊김)을 유발 — wifi_checker 가 과도기를 '불안정'으로 오판해
        # reassociate/restart 하지 않도록 grace flag 를 세운다(TTL 은 checker 의 RECONFIGURE_GRACE_SEC).
        wifi_wpa_run_child mkdir -p "$WIFI_RUN_DIR" 2>/dev/null || true
        : > "$WIFI_RUN_DIR/${IFACE}.reconfigure-grace" 2>/dev/null || true
        if ! wpa_cli_ok "$IFACE" disconnect; then
            echo "Error: wpa_cli disconnect failed for $IFACE" >&2
            exit 7
        fi
        # disconnect 직후 media_connected 해제가 비동기라 bandcfg가 -EOPNOTSUPP로
        # 실패할 수 있음 → 최대 3초(0.1s×30) 재시도
        BANDCFG_OK=""
        for ((_i = 1; _i <= 30; _i++)); do
            if wifi_wpa_run_child mlanutl "$IFACE" bandcfg "$MODE_MASK" >/dev/null 2>&1; then
                BANDCFG_OK=1
                break
            fi
            wifi_wpa_run_child sleep 0.1
        done
        if [ -z "$BANDCFG_OK" ]; then
            echo "Error: bandcfg $MODE_MASK failed for $IFACE (still connected, or band unsupported by FW — check 'wifi $NUM mode get' STANDARD)" >&2
            wifi_wpa_run_child logger -p local0.err "[$tag:$LINENO] [$IFACE] radio-apply: bandcfg $MODE_MASK failed"
            rollback_radio_live "$IFACE"
            exit 4
        fi
        echo "bandcfg $MODE_MASK applied (mode=$R_MODE)"
        [ -n "$R_BW" ] && apply_bw_or_exit "$IFACE" "$R_BW_CAP"
        # 2차 과도기(reconfigure→reconnect)도 grace 로 덮는다 — 1차(disconnect) set 으로부터
        # bandcfg 재시도+assoc 대기로 TTL 이 소모됐을 수 있어 여기서 flag mtime 을 다시 갱신한다.
        : > "$WIFI_RUN_DIR/${IFACE}.reconfigure-grace" 2>/dev/null || true
        if ! wpa_cli_ok "$IFACE" reconfigure; then
            echo "Error: wpa_cli reconfigure failed for $IFACE (check wpa_supplicant conf syntax)" >&2
            rollback_radio_live "$IFACE"
            exit 7
        fi
        if ! wpa_cli_ok "$IFACE" reconnect; then
            echo "Error: wpa_cli reconnect failed for $IFACE" >&2
            rollback_radio_live "$IFACE"
            exit 7
        fi
    else
        # === bw-only 경로: cap 적용 → reassociate (무중단, 실기 검증) ===
        # mode가 이미 라이브 일치 + bw 변경 없음이면 할 일이 없다 — 불필요한
        # reassociate(링크 끊김)를 막는다. (early-exit 가드는 R_MODE 있으면 통과 못 함)
        if [ -z "$R_BW" ]; then
            echo "nothing to apply for $IFACE (mode already live, no bw change)"
            exit 0
        fi
        # 결합이 진행 중이면 끝날 때까지 기다린다 — 진행 중이던 결합이 옛 능력으로 끝나 아래 이벤트
        # 확인을 거짓으로 통과하지 않게(#513). 마감까지 안 끝나면 아무것도 바꾸지 않고 8.
        if ! radio_apply_wait_settled "$IFACE" "$(( $(wifi_wpa_monotonic_ms) + ASSOC_TIMEOUT * 1000 ))"; then
            echo "Error: association on $IFACE still in progress after ${ASSOC_TIMEOUT}s — nothing applied (staged changes kept)" >&2
            wifi_wpa_run_child logger -p local0.err "[$tag:$LINENO] [$IFACE] radio-apply: association still in progress, nothing applied"
            exit 8
        fi
        # 기다리는 동안 새 native scan 이 시작됐을 수 있다 — cap 변경 전에 다시 멈춘다.
        if [ -n "$RADIO_SETTLE_WAITED" ] && ! wifi_wpa_abort_scan_quiesce "$IFACE"; then
            echo "Error: native scan did not quiesce for $IFACE" >&2
            exit 6
        fi
        # 위 가드로 R_BW는 항상 non-empty — apply_bw_or_exit 무조건 호출
        apply_bw_or_exit "$IFACE" "$R_BW_CAP"
        # 이미 COMPLETED 면 상태만으로는 reassociate 가 실제로 재결합했는지 모른다 — AP 가 freq_list 밖이면
        # 재결합 없이 COMPLETED 그대로다(#513). connect 의 이벤트 감시기를 붙여 arm 한 뒤 reassociate 하고,
        # arm 뒤 CONNECTED 가 와야 성공으로 본다. wpa_cli -a 는 같은 id 의 CONNECTED 를 DISCONNECTED 없이 다시
        # 받으면 action 에 넘기지 않으므로(2026-11-29 보드 실측) 감시기는 매번 새로, 명령 바로 앞에서 붙인다.
        if ! connect_event_monitor_start "$IFACE" "$ASSOC_TIMEOUT"; then
            echo "Error: cannot attach wpa_cli event monitor for $IFACE" >&2
            rollback_radio_live "$IFACE"
            exit 7
        fi
        if ! connect_event_monitor_arm || ! wpa_cli_ok "$IFACE" reassociate; then
            echo "Error: wpa_cli reassociate failed for $IFACE" >&2
            connect_event_monitor_cleanup
            rollback_radio_live "$IFACE"
            exit 7
        fi
        RADIO_EVENT_CHECK=1
    fi

    WPA_STATE=""
    ASSOC_OK=""
    # 마지막으로 읽힌 상태. 마감 근처의 status 는 시간 제한에 잘려 빈값일 수 있어 따로 둔다.
    RADIO_LAST_STATE=""; RADIO_LAST_ID=""; RADIO_LAST_FREQ=""
    # 결합 대기는 실제 시간으로 잰다 — 횟수 루프는 status 응답(wpa_ctrl 최대 10 s)이 늦으면 상한이 없고,
    # 회당 오버헤드로 '15 s' 가 보드에서 약 17.2 s 였다(#513). 마감 = 재결합 요청 직후 + ASSOC_TIMEOUT.
    RADIO_DEADLINE_MS=$(( $(wifi_wpa_monotonic_ms) + ASSOC_TIMEOUT * 1000 ))
    WIFI_WPA_DEADLINE_MS="$RADIO_DEADLINE_MS"
    while :; do
        if [ -n "${RADIO_EVENT_CHECK:-}" ]; then
            # arm 뒤 CONNECTED(connected-id) + 같은 id 의 COMPLETED. 대상 망은 가리지 않는다(HAS_TARGET=0).
            HAS_TARGET=0
            HAS_TARGET_ID=0
            if connect_association_poll_matches; then ASSOC_OK=1; break; fi
            if [ -n "$WPA_STATE" ]; then
                RADIO_LAST_STATE="$WPA_STATE"; RADIO_LAST_ID="$CUR_ID"; RADIO_LAST_FREQ="$CUR_FREQ"
            fi
        else
            WPA_STATE=$(wifi_wpa_child_exec wpa_cli -i "$IFACE" status 2>/dev/null | sed -n 's/^wpa_state=//p')
            if [ "$WPA_STATE" = "COMPLETED" ]; then ASSOC_OK=1; break; fi
            [ -z "$WPA_STATE" ] || RADIO_LAST_STATE="$WPA_STATE"
        fi
        wifi_wpa_run_child sleep 0.1
        # 마감이 지났으면 status 를 더 부르지 않는다(시간 제한으로 빈 응답만 남는다).
        [ "$(wifi_wpa_monotonic_ms)" -lt "$RADIO_DEADLINE_MS" ] || break
    done
    # 롤백의 wpa_cli 가 지난 마감에 막히지 않게 먼저 푼다.
    unset WIFI_WPA_DEADLINE_MS
    connect_event_monitor_cleanup
    if [ -z "$ASSOC_OK" ]; then
        WPA_STATE="$RADIO_LAST_STATE"
        if [ -n "${RADIO_EVENT_CHECK:-}" ] && [ "$WPA_STATE" = "COMPLETED" ]; then
            RADIO_HINT=$(wifi_wpa_child_call radio_apply_freq_hint "$IFACE" "$RADIO_LAST_ID" "$RADIO_LAST_FREQ")
            echo "Error: no new association confirmed within ${ASSOC_TIMEOUT}s — still COMPLETED but no CONNECTED event after reassociate (new capabilities are not on the link)" >&2
            if [ -n "$RADIO_HINT" ]; then
                echo "       $RADIO_HINT — wpa_supplicant will not reassociate to this AP; fix freq_list and retry" >&2
            fi
            wifi_wpa_run_child logger -p local0.err "[$tag:$LINENO] [$IFACE] radio-apply: no new association confirmed (state=COMPLETED, no CONNECTED event)${RADIO_HINT:+; $RADIO_HINT}"
        else
            echo "Error: association not completed within ${ASSOC_TIMEOUT}s (state=${WPA_STATE:-unknown})" >&2
            wifi_wpa_run_child logger -p local0.err "[$tag:$LINENO] [$IFACE] radio-apply: assoc timeout (state=${WPA_STATE:-unknown})"
        fi
        rollback_radio_live "$IFACE"
        echo "(previous settings restored; staged changes kept — fix and retry radio-apply, or radio-discard)" >&2
        exit 8
    fi

    # 트랜잭션 커밋: 적용 성공 시에만 staged → JSON persist (부팅 재적용 대상).
    # bw=default면 commit 대신 radio.bw 삭제(__del__). pending 키만 단일 jq로 원자 기록.
    COMMIT_BW="${R_BW_PEND:+$R_BW}"
    [ -n "$R_BW_DEFAULT" ] && COMMIT_BW="__del__"
    if ! update_json_radio "$IFACE" "${R_MODE_PEND:+$R_MODE}" "$COMMIT_BW"; then
        echo "Error: applied live but JSON commit failed — staged kept, retry radio-apply (boot persistence not updated)" >&2
        exit 9
    fi
    if [ -n "$R_MODE_PEND" ] || [ -n "$R_BW_PEND" ]; then
        wifi_wpa_run_child rm -f "$(radio_pending_path "$IFACE" mode)" "$(radio_pending_path "$IFACE" bw)"
        if [ -n "$R_BW_DEFAULT" ]; then
            echo "radio.bw reset to default (AP-driven) for $IFACE in $WIFI_INIT_CONF_JSON"
        else
            echo "committed to $WIFI_INIT_CONF_JSON (mode=${R_MODE:-keep} bw=${R_BW:-keep})"
        fi
    fi
    wifi_wpa_run_child logger -p local0.info "[$tag:$LINENO] [$IFACE] radio-apply: done (mode=${R_MODE:-keep} bw=${R_BW:-keep})"
    echo "radio-apply done for $IFACE (mode=${R_MODE:-keep} bw=${R_BW:-keep})"
    echo "--- link ---"
    # `iw link` 는 moal 에서 연결 중에도 "Not connected." 를 낼 수 있어 표시가 오해를 준다.
    wifi_wpa_run_child wpa_cli -i "$IFACE" status 2>/dev/null | wifi_wpa_run_child grep -E '^(bssid|freq|ssid|wpa_state)='
    wifi_wpa_run_child iw dev "$IFACE" station dump 2>/dev/null | wifi_wpa_run_child head -8
    echo "--- datarate ---"
    wifi_wpa_run_child mlanutl "$IFACE" getdatarate 2>/dev/null || true
    ;;
  log)
    case "${3:-}" in
      start|stop|restart|status|enable|disable)
        exec "$WIFI_LOGGER_CONTROL_SH" "$IFACE" "$3"
        ;;
    esac
    if [ "$IFACE" != "mlan0" ] && [ "$IFACE" != "mlan1" ]; then
        echo "Error: log cp/compress/extract/reset supports mlan0/mlan1 only" >&2
        exit 1
    fi
    LOG_BASE="${WIFI_LOG_BASE:-/var/log/cantops}"
    # cp/compress/extract 대상: 진단 편의로 전역 로그(cpu/logger/kern/sys/summary)도 함께 수집.
    # (log reset은 iface별 초기화라 전역 제외 — 전역 초기화는 'wifi log reset'이 담당)
    LOG_FILES=(
        "$LOG_BASE/cpu/cpu.log"
        "$LOG_BASE/logger.log"
        "$LOG_BASE/kern.log"
        "$LOG_BASE/sys.log"
        "$LOG_BASE/summary/summary.log"
        "$LOG_BASE/scan/$IFACE/ap.log"
        "$LOG_BASE/scan/$IFACE/freq.log"
        "$LOG_BASE/stat/$IFACE/stat.log"
        "$LOG_BASE/stat/$IFACE/snap.log"
        "$LOG_BASE/wpa/$IFACE/wpa.log"
    )
    EXIST=(); MISSING=()
    for _lf in "${LOG_FILES[@]}"; do
        if [ -f "$_lf" ]; then EXIST+=("$_lf"); else MISSING+=("$(basename "$_lf")"); fi
    done
    # 아래 분기는 스크립트 끝(esac)으로 빠져 마지막 명령의 상태가 종료 코드가 된다. 성공(일부 파일
    # 없음 포함)은 0, 실패는 exit 로 끝낸다 — `[ … ] && echo` 로 끝내면 성공이 1 이 된다(#494).
    case "$3" in
      cp)
        DEST="${4:-${IFACE}_log_$(date +%Y%m%d_%H%M%S)}"
        mkdir -p "$DEST" || { echo "Error: cannot create directory $DEST" >&2; exit 1; }
        _cp_fail=0
        for _lf in "${EXIST[@]}"; do
            cp -a "$_lf" "$DEST/" || { echo "Warning: copy failed: $_lf" >&2; _cp_fail=$((_cp_fail + 1)); }
        done
        echo "Copied $((${#EXIST[@]} - _cp_fail)) log(s) for $IFACE to $(pwd)/$DEST"
        if [ ${#MISSING[@]} -gt 0 ]; then echo "Skipped ${#MISSING[@]} missing: ${MISSING[*]}"; fi
        if [ "$_cp_fail" -ne 0 ]; then echo "Error: $_cp_fail log(s) failed to copy for $IFACE" >&2; exit 1; fi
        ;;
      extract)
        if [ "$#" -lt 5 ] || [ "$#" -gt 6 ]; then
            echo "Usage: wifi $1 log extract <start> <end> [dir]" >&2
            echo "  time only: HH:MM[:SS] (today's local date)" >&2
            echo "  full time: \"YYYY-MM-DD HH:MM[:SS]\"" >&2
            exit 2
        fi
        if [ ${#EXIST[@]} -eq 0 ]; then
            echo "Error: no log files found for $IFACE" >&2
            exit 1
        fi
        if ! command -v python3 >/dev/null 2>&1; then
            echo "Error: python3 not installed" >&2
            exit 1
        fi
        _extract_script="${WIFI_LOG_EXTRACT_SCRIPT:-/usr/local/scripts/wifi_log_extract.py}"
        if [ ! -f "$_extract_script" ]; then
            _extract_script="$SCRIPT_DIR/wifi_log_extract.py"
        fi
        if [ ! -f "$_extract_script" ]; then
            echo "Error: wifi_log_extract.py not found" >&2
            exit 1
        fi
        _extract_args=(
            --iface "$IFACE"
            --start "$4"
            --end "$5"
        )
        [ -n "${6:-}" ] && _extract_args+=(--output "$6")
        if python3 "$_extract_script" "${_extract_args[@]}" "${EXIST[@]}"; then
            if [ ${#MISSING[@]} -gt 0 ]; then echo "Skipped ${#MISSING[@]} missing: ${MISSING[*]}"; fi
        else
            exit $?
        fi
        ;;
      compress)
        if [ ${#EXIST[@]} -eq 0 ]; then
            echo "Error: no log files found for $IFACE" >&2
            exit 1
        fi
        if ! command -v tar >/dev/null 2>&1; then
            echo "Error: tar not installed" >&2
            exit 1
        fi
        ARCHIVE="${IFACE}_log_$(date +%Y%m%d_%H%M%S).tar.gz"
        REL=()
        for _lf in "${EXIST[@]}"; do REL+=("${_lf#"$LOG_BASE"/}"); done
        if tar -czf "$ARCHIVE" -C "$LOG_BASE" "${REL[@]}"; then
            echo "Compressed ${#EXIST[@]} log(s) for $IFACE to $(pwd)/$ARCHIVE"
            if [ ${#MISSING[@]} -gt 0 ]; then echo "Skipped ${#MISSING[@]} missing: ${MISSING[*]}"; fi
        else
            rm -f "$ARCHIVE"
            echo "Error: tar failed" >&2
            exit 1
        fi
        ;;
      reset)
        if [ -n "${4:-}" ]; then
            echo "Error: invalid log reset target '$4' (log reset takes no argument)" >&2
            exit 2
        fi

        # iface 전용 로그는 파일을 유지하고 내용만 비운다.
        # scan/stat은 파이썬 append(재오픈 불필요), wpa/mgmt/ping은 rsyslog omfile이라
        # truncate 후 HUP로 재오픈해야 sparse hole 없이 비워짐(HUP은 연결에 영향 없음).
        # 대상은 logrotate.rsyslog의 iface별 cantops 로그와 동기화.
        # 통계 누적(AP별)은 로거 메모리에 있어 여기서 비우지 않는다 — 'wifi <if> stat reset'이 맡는다.
        RESET_FILES=(
            "$LOG_BASE/scan/$IFACE/ap.log"
            "$LOG_BASE/scan/$IFACE/freq.log"
            "$LOG_BASE/stat/$IFACE/stat.log"
            "$LOG_BASE/stat/$IFACE/snap.log"
            "$LOG_BASE/wpa/$IFACE/wpa.log"
            "$LOG_BASE/mgmt/$IFACE/mgmt.log"
            "$LOG_BASE/mgmt/$IFACE/gmgmt.log"
            "$LOG_BASE/ping/$IFACE/ping.log"
        )
        _rn=0; _rfail=0; _rmiss=()
        for _lf in "${RESET_FILES[@]}"; do
            if [ -f "$_lf" ]; then
                if : > "$_lf"; then _rn=$((_rn+1)); else echo "Warning: truncate failed: $_lf" >&2; _rfail=1; fi
            else
                _rmiss+=("$(basename "$_lf")")
            fi
        done

        # wpa/mgmt/ping은 rsyslog 소유 → HUP로 재오픈(WiFi 연결엔 영향 없음)
        if systemctl kill -s HUP rsyslog 2>/dev/null; then
            echo "Reset $_rn log(s) for $IFACE, rsyslog reopened (HUP)"
        else
            echo "Reset $_rn log(s) for $IFACE"
            echo "Warning: rsyslog HUP failed — wpa/mgmt/ping may need manual reopen" >&2
        fi
        if [ ${#_rmiss[@]} -gt 0 ]; then echo "Skipped ${#_rmiss[@]} missing: ${_rmiss[*]}"; fi
        [ "$_rfail" -eq 0 ] || exit 1
        ;;
      *)
        usage_bad_value log "${3:-}"
        ;;
    esac
    ;;
  ip)
    set -euo pipefail
    shift 2
    CONF=$(find_network_conf "$IFACE") \
        || { echo "not found: no .network for $IFACE in /etc/systemd/network" >&2; exit 1; }
    if [ $# -lt 1 ]; then echo "usage: wifi <iface> ip <address/netmask>" >&2; exit 1; fi
    NEW_IP="$1"
    TMP_FILE="$(mktemp)"
    trap 'rm -f "$TMP_FILE"; sync 2>/dev/null || true' EXIT
    if [ "$NEW_IP" = "0" ]; then
        # Address 줄 삭제
        if awk '
            BEGIN { found = 0 }
            /^[[:space:]]*#/ { print; next }
            /^[[:space:]]*Address[[:space:]]*=/ { found = 1; next }
            { print }
            END { if (!found) exit 1 }
        ' "$CONF" > "$TMP_FILE"; then
            safe_install_sync "$TMP_FILE" "$CONF"
            echo "Address removed from $CONF"
            note_apply "'wifi $NUM net apply' or reboot."
        else echo "no Address= line found in $CONF" >&2; exit 1; fi
    else
        # 오타/범위 검사 — 여기가 없으면 'apply' 같은 서브커맨드 워드가 그대로
        # Address=apply/24 로 persist되고(아래 /24 기본값이 오타를 삼킨다),
        # systemd-networkd가 그 줄만 버려서 다음 부팅에 정적 IP가 사라진다.
        # /24를 붙이기 전에 검사해야 오류 메시지에 사용자가 친 값이 그대로 나온다.
        if ! is_valid_ipv4 "$NEW_IP" && ! is_valid_ipv4_cidr "$NEW_IP"; then
            echo "Error: invalid IP address '$NEW_IP' (expected A.B.C.D or A.B.C.D/0-32)" >&2
            # 'wifi <iface> ip apply'는 iface 인자 탓에 전역 apply arm에 닿지 못하고
            # 여기로 떨어진다 — 흔한 오타라 올바른 형태를 짚어준다. 전역 'wifi ip apply'는
            # networkd 전체 재시작이라 권하지 않는다.
            if [ "$NEW_IP" = "apply" ]; then
                echo "       저장된 설정을 반영하려면: wifi $IFACE net apply" >&2
            fi
            exit 1
        fi
        # subnet mask가 없으면 /24 기본 적용
        if [[ "$NEW_IP" != */* ]]; then
            NEW_IP="${NEW_IP}/24"
            echo "No subnet mask specified, using default /24"
        fi
        awk -v new_ip="$NEW_IP" '
            BEGIN { in_net = 0; done = 0 }
            /^[[:space:]]*#/ { print; next }
            /^[[:space:]]*\[/ {
                if (in_net && !done) { print "Address=" new_ip; done = 1 }
                in_net = ($0 ~ /^[[:space:]]*\[[Nn]etwork\]/)
                print; next
            }
            in_net && /^[[:space:]]*Address[[:space:]]*=/ {
                if (!done) { print "Address=" new_ip; done = 1 }
                next
            }
            { print }
            END {
                if (!done) {
                    if (in_net) print "Address=" new_ip
                    else { print "[Network]"; print "Address=" new_ip }
                }
            }
        ' "$CONF" > "$TMP_FILE"
        safe_install_sync "$TMP_FILE" "$CONF"
        echo "Address set to \"$NEW_IP\" in $CONF"
        note_apply "'wifi $NUM net apply' or reboot."
    fi
    ;;
  gt)
    set -euo pipefail
    shift 2
    CONF=$(find_network_conf "$IFACE") \
        || { echo "not found: no .network for $IFACE in /etc/systemd/network" >&2; exit 1; }
    if [ $# -lt 1 ]; then echo "usage: wifi <iface> gt <address>" >&2; exit 1; fi
    NEW_GT="$1"
    TMP_FILE="$(mktemp)"
    trap 'rm -f "$TMP_FILE"; sync 2>/dev/null || true' EXIT
    if [ "$NEW_GT" = "0" ]; then
        # Gateway 줄 삭제 — sibling인 `ip 0`(Address 삭제)과 대칭.
        if awk '
            BEGIN { found = 0 }
            /^[[:space:]]*#/ { print; next }
            /^[[:space:]]*Gateway[[:space:]]*=/ { found = 1; next }
            { print }
            END { if (!found) exit 1 }
        ' "$CONF" > "$TMP_FILE"; then
            safe_install_sync "$TMP_FILE" "$CONF"
            echo "Gateway removed from $CONF"
            note_apply "'wifi $NUM net apply' or reboot."
            exit 0
        else echo "no Gateway= line found in $CONF" >&2; exit 1; fi
    fi
    # 오타/범위 검사 — Gateway=는 prefix 없는 순수 주소. 이 가드가 없으면 임의
    # 문자열이 기존의 유효한 Gateway= 줄을 덮어써 기본 경로가 조용히 사라진다.
    # ip 커맨드가 {address/netmask}를 받는 탓에 /24를 딸려 치는 오타가 흔해 별도 안내.
    case "$NEW_GT" in
        */*) echo "Error: gateway must not carry a prefix — use '${NEW_GT%%/*}' (wifi <iface> gt <address>)" >&2; exit 1 ;;
    esac
    if ! is_valid_ipv4 "$NEW_GT"; then
        echo "Error: invalid gateway address '$NEW_GT' (expected A.B.C.D, or 0 to remove)" >&2
        exit 1
    fi
    awk -v new_gt="$NEW_GT" '
        BEGIN { in_net = 0; done = 0 }
        /^[[:space:]]*#/ { print; next }
        /^[[:space:]]*\[/ {
            if (in_net && !done) { print "Gateway=" new_gt; done = 1 }
            in_net = ($0 ~ /^[[:space:]]*\[[Nn]etwork\]/)
            print; next
        }
        in_net && /^[[:space:]]*Gateway[[:space:]]*=/ {
            if (!done) { print "Gateway=" new_gt; done = 1 }
            next
        }
        { print }
        END {
            if (!done) {
                if (in_net) print "Gateway=" new_gt
                else { print "[Network]"; print "Gateway=" new_gt }
            }
        }
    ' "$CONF" > "$TMP_FILE"
    safe_install_sync "$TMP_FILE" "$CONF"
    rm -f "$TMP_FILE"
    echo "Gateway set to \"$NEW_GT\" in $CONF"
    note_apply "'wifi $NUM net apply' or reboot."
    ;;
  *)
    usage_error "unknown command '$2' for $IFACE" "$2"
    ;;
esac
