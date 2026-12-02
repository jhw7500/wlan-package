#!/bin/bash

# 설정 JSON 가용성 판정 — 파일/jq/파싱 세 가지를 한 곳에서 본다.
# wifi_init.sh 와 wifi_apply_enabled.sh 가 같은 판정을 각자 구현하던 것을 통일한 것이다.
# 종료코드로 사유를 구분해 호출자가 자기 정책(warn/crit, skip/abort, 폴백값)을 정한다.
#   0 = 읽고 파싱 가능
#   1 = 파일 없음
#   2 = jq 없음
#   3 = 파싱 실패 (파일은 존재) — JSON 객체 하나가 아닌 것(빈·공백·문서 두 개)도 여기다(#542)
# 0 이 아니면 "키가 없다"와 "설정을 못 읽는다"를 구분할 수 없다 — 모든 키가 null 로
# 평가되므로 부재 키의 기본값을 적용하면 운영자 의도를 통째로 덮어쓴다. 특히 인터페이스
# 활성 기본값을 false 로 떨어뜨리면 설정이 깨진 기기가 무선까지 잃어 원격 복구가 끊긴다.
wifi_init_conf_status() {
    local file="${1:-${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}}"

    [ -f "$file" ] || return 1
    command -v jq >/dev/null 2>&1 || return 2
    wifi_json_object_ok "$file" || return 3
    return 0
}

# 파일($1)에 JSON 객체가 정확히 하나 있을 때만 0 — 설정 JSON 을 jq 결과로 바꾸기 직전에 본다(#536).
# jq 는 비었거나 공백뿐인 입력에 아무것도 내지 않고 0 으로 끝나므로, jq 의 종료 코드만 보고 바꾸면
# 설정이 0바이트가 된다. jq 1.6 은 `jq empty`·`jq -e 'type=="object"'` 도 빈 파일·공백·개행·문서
# 두 개에 0 을 돌려주므로(실측) -s 로 문서 수까지 본다. 판정만 하고 파일은 옮기거나 지우지 않는다.
wifi_json_object_ok() {
    jq -s -e 'length == 1 and (.[0] | type == "object")' "$1" >/dev/null 2>&1
}

wifi_init_json_key_exists() {
    local file="$1"
    local query="$2"

    [ -f "$file" ] || return 1
    command -v jq >/dev/null 2>&1 || return 1
    jq -e "$query != null" "$file" >/dev/null 2>&1
}

wifi_init_json_read_raw() {
    local file="$1"
    local query="$2"

    jq -r "$query" "$file" 2>/dev/null
}

wifi_init_normalize_bool() {
    local value="${1:-}"
    local default="${2:-true}"
    local value_lc

    value_lc=$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')
    case "$value_lc" in
        true|1|yes|on|enabled)
            printf 'true\n'
            ;;
        false|0|no|off|disabled)
            printf 'false\n'
            ;;
        *)
            printf '%s\n' "$default"
            ;;
    esac
}

# === 부팅 roaming owner/topology snapshot ==================================
# /run은 reboot 때 비워지므로 최초 생성값이 이 boot의 owner/topology SoT다. JSON을
# 런타임에 편집하거나 daemon이 crash-restart되어도 이 파일은 덮어쓰지 않는다.
wifi_roam_policy_path() {
    printf '%s/%s.roam-policy.json\n' "${WIFI_RUN_DIR:-/run/wifi}" "$1"
}

# Snapshot 디렉터리와 독립적인 boot-latch. 기본 /run/wifi의
# 상위(/run)에 두어 /run/wifi만 삭제돼도 "이 boot에 이미 snapshot을
# 생성함"을 기억한다. /run 전체가 비워지는 재부팅에서만 둘 다 사라진다.
wifi_roam_policy_latch_path() {
    local iface="$1" run_dir="${WIFI_RUN_DIR:-/run/wifi}" latch_dir
    latch_dir="${WIFI_ROAM_POLICY_LATCH_DIR:-}"
    if [ -z "$latch_dir" ]; then
        latch_dir=$(dirname -- "$run_dir") || return 1
    fi
    printf '%s/.%s.roam-policy.latched\n' "$latch_dir" "$iface"
}

wifi_sync_path_or_global() {
    sync "$1" 2>/dev/null || sync 2>/dev/null
}

# Validate a JSON SSID array and print its stable de-duplicated form.  Identity
# bytes are never translated: the first extra occurrence wins, and an identity
# equal to the first supplicant network block is omitted because that base block
# already exists.
wifi_ssid_array_normalize_json() {
    local extras_json="$1" base_conf="${2:-}"
    python3 - "$extras_json" "$base_conf" 2>/dev/null <<'PY'
import json
import os
import re
import sys

def valid(value):
    if not isinstance(value, str):
        raise ValueError("SSID must be a string")
    raw = value.encode("utf-8")
    if not 1 <= len(raw) <= 32:
        raise ValueError("SSID must be 1..32 UTF-8 bytes")
    if any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in value):
        raise ValueError("SSID contains a C0 control or DEL")
    return value

def parse_value(token):
    token = token.strip()
    if len(token) >= 2 and token[0] == '"' and token[-1] == '"':
        return valid(token[1:-1])
    if not re.fullmatch(r"(?:[0-9A-Fa-f]{2})+", token):
        raise ValueError("unsupported base SSID representation")
    return valid(bytes.fromhex(token).decode("utf-8"))

values = json.loads(sys.argv[1])
if not isinstance(values, list):
    raise ValueError("extra_ssids must be an array")
checked = [valid(value) for value in values]

base_conf = sys.argv[2]
base = None
if base_conf and os.path.isfile(base_conf):
    in_network = False
    with open(base_conf, encoding="utf-8") as stream:
        for raw_line in stream:
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            if re.match(r"^network\s*=\s*\{", line):
                in_network = True
                continue
            if in_network and line.startswith("}"):
                break
            if in_network and re.match(r"^ssid\s*=", line):
                base = parse_value(line.split("=", 1)[1])
                break

result = []
seen = set()
for value in checked:
    if value == base or value in seen:
        continue
    seen.add(value)
    result.append(value)
print(json.dumps(result, ensure_ascii=False, separators=(",", ":")))
PY
}

# Emit one bounded success warning only after the boot snapshot commit.  SSID
# values are intentionally omitted from syslog.
wifi_ssid_array_warn_dedup() {
    local iface="$1" removed="$2"
    [ "$removed" -gt 0 ] 2>/dev/null || return 0
    logger -t wifi-init -p local0.warning -- \
        "[wifi_init_config_lib.sh:$LINENO] extra_ssids deduplicated: iface=$iface removed=$removed" \
        2>/dev/null || true
}

# Compatibility validator for callers that only need shape/byte validation.
wifi_ssid_array_validate_json() {
    wifi_ssid_array_normalize_json "$@" >/dev/null
}

# conf 에 쓸 SSID 직렬화. 읽을 수 있으면 따옴표, 위험하면 hex 로 떨어진다.
#
# wpa_supplicant v2.10 실측(빌드호스트 / 타깃 실사용 / 동봉 imx8 3종 동일):
# SSID 자체에 `"` 가 없으면 따옴표 표기가 **바이트 정확**하다 — 공백·앞뒤 공백·
# `#`·백슬래시·`'`·UTF-8 전부 그대로 복원된다(코퍼스 라운드트립 테스트가 고정).
# 반대로 SSID 안의 `"` 는 그 줄의 인용 패리티를 뒤집어, 뒤따르는 `#` 이 주석
# 시작으로 해석된다:
#     a"b#c → conf 전체 파싱 거부(supplicant 미기동 = 락아웃)
#     a"#b  → 조용히 `a` 로 손상
# 그래서 `"` 를 하나라도 담은 SSID 만 hex 로 보낸다. hex 는 언제나 안전하지만
# 사람이 못 읽으므로 필요한 경우로 좁힌다.
#
# 영문·숫자·`_`·`.`·`-`·공백만으로 된 1~32자 SSID 는 아래 python 과 출력이 같다
# (conf 는 따옴표 표기, wpa 텍스트는 원문). 타깃에서 python3 기동이 한 번에
# ~190ms 라 이 경우는 셸에서 끝낸다. 범위 표기(a-z)는 로케일에 따라 경계가
# 새므로 문자를 나열한다. conf-wpa 는 live `get_network ssid` 의 conf 표기(`"<ssid>"` 또는 hex)를
# wpa 텍스트로 되돌리며, 정확히 따옴표로만 감싼 플레인 SSID 는 그 안이 그대로 답이다.
# 그 밖의 문자·hex·앞뒤 공백은 python 이 판정한다.
_wifi_ssid_encode() {
    local plain
    case "$2" in
        conf|wpa|both) plain=$1 ;;
        conf-wpa) case "$1" in \"?*\") plain=${1#\"}; plain=${plain%\"} ;; *) plain= ;; esac ;;
        *) plain= ;;
    esac
    case "$plain" in
        ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.\ -]*) ;;
        *)
            if [ "${#plain}" -le 32 ]; then
                case "$2" in
                    conf) printf '"%s"\n' "$plain" ;;
                    wpa|conf-wpa) printf '%s\n' "$plain" ;;
                    both) printf '"%s"\n%s\n' "$plain" "$plain" ;;
                esac
                return 0
            fi
            ;;
    esac
    python3 - "$1" "$2" 2>/dev/null <<'PY'
import re
import sys
value = sys.argv[1]
mode = sys.argv[2]
if mode == "conf-wpa":
    token = value.strip()
    if len(token) >= 2 and token[0] == token[-1] == '"':
        value = token[1:-1]
    elif re.fullmatch(r"(?:[0-9a-fA-F]{2}){1,32}", token):
        value = bytes.fromhex(token).decode("utf-8")
    else:
        raise SystemExit(1)
    mode = "wpa"
raw = value.encode("utf-8")
if not 1 <= len(raw) <= 32:
    raise SystemExit(1)
if any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in value):
    raise SystemExit(1)
# 판정은 `"` 포함 여부 하나뿐이다. 정규식·문자 화이트리스트를 쓰지 않는다 —
# 로케일에 따라 경계가 새고, 실측상 위험 인자는 `"` 하나로 충분히 좁혀진다.
conf_value = raw.hex() if '"' in value else '"%s"' % value
out = []
for byte in raw:
    if byte == 0x22:
        out.append(r'\"')
    elif byte == 0x5c:
        out.append(r'\\')
    elif 0x20 <= byte <= 0x7e:
        out.append(chr(byte))
    else:
        out.append(f"\\x{byte:02x}")
wpa_text = "".join(out)
if mode == "conf":
    print(conf_value)
elif mode == "wpa":
    print(wpa_text)
elif mode == "both":
    print(conf_value)
    print(wpa_text)
else:
    raise SystemExit(2)
PY
}

wifi_ssid_to_conf_value() {
    _wifi_ssid_encode "$1" conf
}

# Match upstream wpa_ssid_txt()/printf_encode output used by CTRL_IFACE
# status/list_networks/scan_results.  Writers compare this form to status while
# retaining the original identity for config serialization and operator text.
wifi_ssid_to_wpa_text() {
    _wifi_ssid_encode "$1" wpa
}

wifi_ssid_conf_to_wpa_text() {
    _wifi_ssid_encode "$1" conf-wpa
}

# Connect needs both representations of the same already-validated identity.
# Emit them together so embedded targets pay the Python startup cost once.
wifi_ssid_encode_values() {
    _wifi_ssid_encode "$1" both
}

_wifi_roam_policy_mark_latched() {
    local iface="$1" latch latch_dir tmp
    latch=$(wifi_roam_policy_latch_path "$iface") || return 1
    [ -e "$latch" ] && return 0
    latch_dir=${latch%/*}
    mkdir -p "$latch_dir" || return 1
    tmp=$(mktemp "$latch_dir/.${iface}.roam-policy.latched.XXXXXX") || return 1
    if ! printf '1\n' > "$tmp" || ! chmod 0600 "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        return 1
    fi
    if ! wifi_sync_path_or_global "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if ! mv -f "$tmp" "$latch"; then
        rm -f "$tmp"
        return 1
    fi
    wifi_sync_path_or_global "$latch" || return 1
    wifi_sync_path_or_global "$latch_dir" || return 1
}

# Roam-policy snapshot schema as a jq condition ($iface bound by the caller).
# wifi_wpa_conf_is_multi_topology checks the same schema in its own jq call.
WIFI_ROAM_POLICY_JQ_VALID='type == "object" and
           .version == 1 and
           .iface == $iface and
           (.roaming_enabled | type == "boolean") and
           (.bgscan_enabled | type == "boolean") and
           (.generate_network_blocks | type == "boolean") and
           (.extra_ssids | type == "array") and
           all(.extra_ssids[]; type == "string")'

wifi_roam_policy_validate_file() {
    local file="$1" iface="$2" extras
    [ -f "$file" ] || return 1
    command -v jq >/dev/null 2>&1 || return 1
    extras=$(jq -ce --arg iface "$iface" "
        if $WIFI_ROAM_POLICY_JQ_VALID
        then .extra_ssids
        else error(\"invalid roam policy\")
        end
    " "$file" 2>/dev/null) || return 1
    # The schema check above completely validates an empty array.  Avoid a
    # Python startup when there are no SSID byte identities left to inspect.
    [ "$extras" = "[]" ] && return 0
    wifi_ssid_array_validate_json "$extras"
}

# 현재 JSON에서 snapshot을 **없을 때만** 원자 생성한다. 기존 파일이 valid면 그대로
# 유지하고, invalid면 추측/덮어쓰기 없이 실패한다(한 boot 안 owner hot-switch 차단).
wifi_roam_policy_ensure_snapshot() {
    local iface="$1"
    local conf_json="${2:-${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}}"
    local run_dir="${WIFI_RUN_DIR:-/run/wifi}" policy latch tmp base_conf
    local roaming_enabled bgscan_enabled generate extras
    local raw_extra_count normalized_extra_count dedup_removed=0

    policy=$(wifi_roam_policy_path "$iface") || return 1
    latch=$(wifi_roam_policy_latch_path "$iface") || return 1
    base_conf="${WPA_CONF_DIR:-/etc/wpa_supplicant}/wpa_supplicant-${iface}.conf"
    if [ ! -f "$base_conf" ]; then
        base_conf="${WIFI_WPA_DEFAULT_CONF_DIR:-${SCRIPT_DIR:-/usr/local/scripts}/../../../opt/wlan/config/wpa_supplicant}/wpa_supplicant-${iface}.conf"
    fi
    [ -f "$base_conf" ] || return 1
    command -v flock >/dev/null 2>&1 || return 1
    mkdir -p "$run_dir" || return 1
    # 두 apply 인스턴스가 동시에 'missing'을 보고 서로 다른 JSON으로 overwrite하지
    # 못하게 existence check부터 rename까지 직렬화한다.
    exec 8>"$run_dir/.roam-policy.lock" || return 1
    flock -x 8 || return 1
    if [ -e "$policy" ]; then
        # A policy without the tombstone is an untrusted policy-first crash
        # state.  Never promote it or reconstruct from mutable live JSON.
        [ -e "$latch" ] || return 1
        # Version-1 snapshots written by an older package may be non-canonical.
        # Keep the immutable bytes intact; effective consumers normalize them
        # against the first supplicant network block on read.
        wifi_roam_policy_validate_file "$policy" "$iface" || return 1
        return 0
    fi
    # 같은 boot에 snapshot을 삭제한 후 live JSON으로 owner/topology를
    # 재구성하면 hot-switch가 된다. 재생성 대신 fail-closed.
    [ ! -e "$latch" ] || return 1

    wifi_init_conf_status "$conf_json" || return 1

    roaming_enabled=$(wifi_init_normalize_bool \
        "$(wifi_init_json_read_raw "$conf_json" ".${iface}.roaming.enabled")" false) || return 1
    bgscan_enabled=$(wifi_init_normalize_bool \
        "$(wifi_init_json_read_raw "$conf_json" ".${iface}.bgscan.enabled")" false) || return 1
    generate=$(wifi_init_normalize_bool \
        "$(wifi_init_json_read_raw "$conf_json" ".${iface}.roaming.generate_network_blocks")" false) || return 1
    # Preserve Mode A and Mode B manual identities alike.  Topology generation
    # is gated separately; the immutable snapshot remains the manual policy SoT.
    extras=$(jq -c --arg iface "$iface" \
        '(.[$iface].roaming.extra_ssids // []) as $raw
         | if ($raw | type) == "array" then $raw else error("extra_ssids") end' \
        "$conf_json" 2>/dev/null) || return 1
    raw_extra_count=$(printf '%s' "$extras" | jq -r 'length' 2>/dev/null) || return 1
    extras=$(wifi_ssid_array_normalize_json "$extras" "$base_conf") || return 1
    normalized_extra_count=$(printf '%s' "$extras" | jq -r 'length' 2>/dev/null) || return 1
    dedup_removed=$((raw_extra_count - normalized_extra_count))

    tmp=$(mktemp "$run_dir/.${iface}.roam-policy.XXXXXX") || return 1
    if ! jq -cn \
        --arg iface "$iface" \
        --argjson roaming_enabled "$roaming_enabled" \
        --argjson bgscan_enabled "$bgscan_enabled" \
        --argjson generate "$generate" \
        --argjson extras "$extras" \
        '{version: 1, iface: $iface,
          roaming_enabled: $roaming_enabled,
          bgscan_enabled: $bgscan_enabled,
          generate_network_blocks: $generate,
          extra_ssids: $extras}' > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    chmod 0644 "$tmp" 2>/dev/null || {
        rm -f "$tmp"
        return 1
    }
    if ! wifi_sync_path_or_global "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    wifi_roam_policy_validate_file "$tmp" "$iface" || {
        rm -f "$tmp"
        return 1
    }

    # Commit tombstone first.  Any failure after its rename is a same-boot
    # fail-closed state; policy is never reconstructed from changed JSON.
    if ! _wifi_roam_policy_mark_latched "$iface"; then
        rm -f "$tmp"
        return 1
    fi
    if ! mv -f "$tmp" "$policy"; then
        rm -f "$tmp"
        return 1
    fi
    wifi_sync_path_or_global "$policy" || return 1
    wifi_sync_path_or_global "$run_dir" || return 1
    wifi_roam_policy_validate_file "$policy" "$iface" || return 1
    wifi_ssid_array_warn_dedup "$iface" "$dedup_removed"
    return 0
}

wifi_roam_policy_get_bool() {
    local iface="$1" key="$2" policy
    case "$key" in
        roaming_enabled|bgscan_enabled|generate_network_blocks) ;;
        *) return 1 ;;
    esac
    policy=$(wifi_roam_policy_path "$iface") || return 1
    wifi_roam_policy_validate_file "$policy" "$iface" || return 1
    jq -r ".${key}" "$policy" 2>/dev/null
}

# network block 수. 파싱이 깨져 닫히지 않은 block도 시작 토큰 기준으로 보수 집계한다.
wifi_wpa_conf_network_count() {
    local conf="$1"
    [ -f "$conf" ] || { printf '0\n'; return 0; }
    awk '/^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { n++ }
         END { print n+0 }' "$conf"
}

# 단일 SSID를 일괄 치환하면 안 되는 topology인지 판정한다.
# 우선순위: 이 boot snapshot > (테스트/boot 전) live JSON > 실제 conf shape/sentinel.
# snapshot이 존재하지만 invalid면 안전하게 multi로 판정해 mutation을 차단한다.
wifi_wpa_conf_is_multi_topology() {
    local iface="$1" conf="$2" policy latch gen="" count state extras
    local conf_json="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
    policy=$(wifi_roam_policy_path "$iface") || return 0
    if [ -e "$policy" ]; then
        # Same checks as wifi_roam_policy_validate_file, but one jq call also
        # returns generate_network_blocks. true is multi whether or not the
        # extras would validate, so only false needs the SSID check.
        [ -f "$policy" ] || return 0
        command -v jq >/dev/null 2>&1 || return 0
        state=$(jq -ce --arg iface "$iface" "
            if $WIFI_ROAM_POLICY_JQ_VALID
            then [.generate_network_blocks, .extra_ssids]
            else error(\"invalid roam policy\")
            end
        " "$policy" 2>/dev/null) || return 0
        case "$state" in
            '[false,'*']') extras=${state#'[false,'}; extras=${extras%']'} ;;
            *) return 0 ;;
        esac
        [ "$extras" = "[]" ] || wifi_ssid_array_validate_json "$extras" || return 0
    else
        # Snapshot이 이미 생성된 boot에 파일만 유실된 상태. live JSON으로
        # 단일 topology를 추측해 writer가 SSID를 일괄 치환하지 못하게 차단.
        latch=$(wifi_roam_policy_latch_path "$iface") || return 0
        [ ! -e "$latch" ] || return 0
        if wifi_init_conf_status "$conf_json"; then
            gen=$(wifi_init_normalize_bool \
                "$(wifi_init_json_read_raw "$conf_json" ".${iface}.roaming.generate_network_blocks")" \
                false)
        fi
        [ "$gen" = "true" ] && return 0
    fi
    # Sentinel and network block count (wifi_wpa_conf_network_count) in one awk.
    [ -f "$conf" ] || return 1
    count=$(awk '/^# >>> wifi_extra_ssid/ { sentinel = 1 }
                 /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { n++ }
                 END { print (sentinel ? "sentinel" : n + 0) }' "$conf") || return 0
    [ "$count" = sentinel ] && return 0
    [ "${count:-0}" -gt 1 ] 2>/dev/null && return 0
    return 1
}

# Ordinary writers share FD6; a manual fallback transaction takes it exclusively.
# Acquire before FD9/FD7, so competing mutations fail immediately rather than
# waiting behind a connect and unexpectedly applying after its rollback.
wifi_change_guard_acquire() {
    local iface="$1" mode="${2:-shared}" run_dir="${WIFI_RUN_DIR:-/run/wifi}"
    command -v flock >/dev/null 2>&1 || return 1
    [ -d "$run_dir" ] || mkdir -p "$run_dir" || return 1
    # POSIX sh(opc_wlan_apply.sh)는 특수 내장 exec 의 리다이렉션 실패에 셸째 끝난다.
    # command 를 붙이면 실패를 돌려받는다(#507). 아래 잠금들도 같다.
    command exec 6>"$run_dir/${iface}.change.lock" || return 1
    case "$mode" in
        exclusive) ( exec 7>&- 8>&- 9>&-; flock -n -x 6 ) ;;
        shared) ( exec 7>&- 8>&- 9>&-; flock -n -s 6 ) ;;
        *) return 1 ;;
    esac
}

# wifi CLI와 OPC writer가 공유하는 per-interface advisory lock. FD 9는 process
# 종료까지 열린 채 유지되어 render/install/reconfigure/rollback 전체를 직렬화한다.
wifi_wpa_conf_lock_acquire() {
    local iface="$1" run_dir="${WIFI_RUN_DIR:-/run/wifi}" lock_file mode="${2:-wait}"
    command -v flock >/dev/null 2>&1 || return 1
    [ -d "$run_dir" ] || mkdir -p "$run_dir" || return 1
    lock_file="$run_dir/${iface}.wpa-conf.lock"
    command exec 9>"$lock_file" || return 1
    if [ "$mode" = try ]; then
        ( exec 6>&- 7>&- 8>&-; flock -n -x 9 )
    else
        ( exec 6>&- 7>&- 8>&-; flock -x 9 )
    fi
}

# Close the connect transaction's private descriptors in the current child.
# The owning transaction shell never calls this directly and remains the sole
# lock owner until exit.
wifi_wpa_child_close() {
    exec 6>&- 7>&- 8>&- 9>&-
}

wifi_wpa_monotonic_ms() {
    local sec centi rest
    IFS=' .' read -r sec centi rest < /proc/uptime || return 1
    centi=${centi#0}
    printf '%s\n' "$((sec * 1000 + ${centi:-0} * 10))"
}

# Radio writers use one JSON file for both interfaces. Keep FD 8 on the
# transaction owner only, after the per-interface conf/transition locks.
# 0=잡음, 1=다른 트랜잭션이 잡고 있음, 2=잠금을 준비하지 못함(#507). 2 의 원인은
# WIFI_RADIO_JSON_LOCK_ERROR 에 둔다. flock 이 1 밖의 값으로 끝나면(util-linux 의 다른 오류)
# 충돌이 아니므로 2 다. 호출부는 wifi_radio_json_lock_failure 로 알린다.
wifi_radio_json_lock_acquire() {
    local run_dir="${WIFI_RUN_DIR:-/run/wifi}" rc
    WIFI_RADIO_JSON_LOCK_ERROR=""
    if ! command -v flock >/dev/null 2>&1; then
        WIFI_RADIO_JSON_LOCK_ERROR="flock not found"
        return 2
    fi
    if ! wifi_wpa_run_child mkdir -p "$run_dir"; then
        WIFI_RADIO_JSON_LOCK_ERROR="cannot create $run_dir"
        return 2
    fi
    if ! command exec 8>"$run_dir/radio-json.lock"; then
        WIFI_RADIO_JSON_LOCK_ERROR="cannot open $run_dir/radio-json.lock"
        return 2
    fi
    ( exec 6>&- 7>&- 9>&-; flock -n -x 8 )
    rc=$?
    case "$rc" in
        0|1) return "$rc" ;;
    esac
    WIFI_RADIO_JSON_LOCK_ERROR="flock failed (exit $rc)"
    return 2
}

# wifi_radio_json_lock_acquire 의 실패 rc 를 알리는 문구. 충돌(1)만 busy 라고 쓴다(#507).
wifi_radio_json_lock_failure() {
    if [ "$1" = 1 ]; then
        printf '%s' "radio JSON transaction busy"
    else
        printf 'radio JSON lock unavailable (%s)' "${WIFI_RADIO_JSON_LOCK_ERROR:-unknown}"
    fi
}

# Replace the current child shell with an external command.  Direct command
# substitutions use this form so no intermediate substitution shell retains
# the locks.
wifi_wpa_child_exec() {
    wifi_wpa_child_close
    if [ "$1" = wpa_cli ] && [ -n "${WIFI_WPA_DEADLINE_MS:-}" ]; then
        local remaining
        remaining=$((WIFI_WPA_DEADLINE_MS - $(wifi_wpa_monotonic_ms)))
        [ "$remaining" -gt 0 ] || return 124
        # Integer seconds also work with the target BusyBox timeout. At most
        # one final call rounds up; elapsed-time polling never resets a budget.
        exec timeout -k 1 "$(((remaining + 999) / 1000))" "$@"
    fi
    exec "$@"
}

# A command substitution that must invoke a shell function closes immediately
# in that substitution shell; every transitive external child therefore
# inherits both descriptors closed while stdout and status remain unchanged.
wifi_wpa_child_call() {
    wifi_wpa_child_close
    "$@"
}

# Normal external calls get exactly one close-and-exec child.
wifi_wpa_run_child() (
    wifi_wpa_child_exec "$@"
)

# Normal calls into shared shell helpers get one close-first child.  The helper
# may spawn multiple external commands, all of which inherit closed FDs, while
# unrelated direct callers of those helpers retain their existing behavior.
wifi_wpa_run_child_call() (
    wifi_wpa_child_call "$@"
)

# Exact plain FAIL is the deployed "no active scan" result.  OK only accepts
# the abort request; the scan teardown can still be in progress, so reissue a
# small fixed number of times until FAIL proves quiescence.  Every other reply,
# transport failure, or bound exhaustion is fail-closed.  This is deliberately
# not a runtime knob and is independent of the association proof budget.
wifi_wpa_abort_scan_quiesce() {
    local iface="$1" reply attempt
    for attempt in 1 2 3 4 5; do
        if ! reply=$(wifi_wpa_child_exec wpa_cli -i "$iface" abort_scan 2>/dev/null); then
            return 1
        fi
        case "$reply" in
            FAIL)
                return 0
                ;;
            OK)
                [ "$attempt" -lt 5 ] || return 1
                wifi_wpa_run_child sleep 0.05 || return 1
                ;;
            *)
                return 1
                ;;
        esac
    done
    return 1
}

# FD 7 serializes live scans with association-changing operations.  Callers
# already hold FD 9, so the global order is always conf -> scan-transition.
# Tests may use a zero timeout; production defaults to a bounded 15 seconds.
wifi_scan_transition_lock_acquire() {
    local iface="$1" run_dir="${WIFI_RUN_DIR:-/run/wifi}" lock_file timeout
    timeout="${2:-${WIFI_SCAN_TRANSITION_LOCK_TIMEOUT:-15}}"
    case "$timeout" in
        0) ;;
        ''|*[!0-9]*|*) timeout=15 ;;
    esac
    command -v flock >/dev/null 2>&1 || return 1
    [ -d "$run_dir" ] || wifi_wpa_run_child mkdir -p "$run_dir" || return 1
    lock_file="$run_dir/${iface}.scan-transition.lock"
    command exec 7>"$lock_file" || return 1
    ( exec 9>&-; exec 6>&- 8>&-; flock -w "$timeout" -x 7 )
}

wifi_init_get_iface_enabled() {
    local iface="$1"
    local default="${2:-true}"
    local value="$default"
    local conf_json="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
    local query=".${iface}.enabled"

    if wifi_init_json_key_exists "$conf_json" "$query"; then
        value=$(wifi_init_json_read_raw "$conf_json" "$query")
    fi

    wifi_init_normalize_bool "$value" "$default"
}

wifi_init_get_iface_frequency() {
    local iface="$1"
    local default="${2:-auto}"
    local value="$default"
    local conf_json="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
    local query=".${iface}.Frequency"

    if wifi_init_json_key_exists "$conf_json" "$query"; then
        value=$(wifi_init_json_read_raw "$conf_json" "$query")
    fi

    if [ -z "$value" ] || [ "$value" = "null" ]; then
        value="$default"
    fi

    printf '%s\n' "$value"
}

# mlanN.wpa_supplicant.scan_res_valid_for_connect(초) — wpa_supplicant가 연결 요청에서
# 새 스캔 없이 마지막 스캔 결과를 쓰는 유효시간. 키가 없으면 기본값을 출력한다.
#   0 = 설정값 또는 기본값 출력
#   1 = 설정을 읽지 못함(출력 없음 — 호출자는 conf의 기존 값을 그대로 둔다)
#   2 = 0~3600 정수가 아니어서 기본값 출력
WIFI_SCAN_RES_VALID_DEFAULT=180
wifi_init_get_scan_res_valid_for_connect() {
    local iface="$1" value
    local conf_json="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"

    wifi_init_conf_status "$conf_json" || return 1
    value=$(jq -r --arg i "$iface" '
        (.[$i] | if type == "object" then .wpa_supplicant else null end
               | if type == "object" then .scan_res_valid_for_connect else null end) as $v
        | if $v == null then "default"
          elif ($v | type) == "number" and $v == ($v | floor) and $v >= 0 and $v <= 3600
          then ($v | floor | tostring)
          else "invalid" end
    ' "$conf_json" 2>/dev/null) || return 1
    case "$value" in
        default) printf '%s\n' "$WIFI_SCAN_RES_VALID_DEFAULT" ;;
        invalid) printf '%s\n' "$WIFI_SCAN_RES_VALID_DEFAULT"; return 2 ;;
        *) printf '%s\n' "$value" ;;
    esac
}

wifi_init_iface_is_enabled() {
    [ "$(wifi_init_get_iface_enabled "$1" "${2:-true}")" = "true" ]
}

# bandcfg 모드 상한 마스크 — wifi.sh(mode/radio-apply)와 wifi_init.sh(부팅 재적용)
# 공용 단일 정의. 모드는 "상한(cap)" 모델: 밴드 선택은 freq(freq_list)가 담당하므로
# 양 밴드 비트를 함께 켠다. GAC(2.4G 11ac, 비표준)은 FW fw_bands 검증 거부
# 가능성이 있어 제외.
wifi_init_mode_to_bandcfg_mask() {
    case "$1" in
        b)  echo 0x1 ;;    # B
        g)  echo 0x3 ;;    # B|G
        a)  echo 0x7 ;;    # B|G|A (legacy 상한: 5G=a, 2.4G=g)
        n)  echo 0x1F ;;   # +GN|AN
        ac) echo 0x5F ;;   # +AAC
        ax) echo 0x35F ;;  # +GAX|AAX
        *)  return 1 ;;    # unknown mode (출력 없음)
    esac
}

# 대역폭 → htcapinfo / vhtcfg bwcfg 매핑 — wifi.sh(radio-apply)와
# wifi_init.sh(부팅 재적용) 공용 단일 정의.
# 0x05c20000 = 부팅 기본 htcapinfo와 동일, 20은 bit17(20/40 enable)만 클리어.
wifi_init_bw_to_htcap() {
    case "$1" in
        20)         echo 0x05c00000 ;;  # bit17 clear → 20MHz 전용
        40|80|auto) echo 0x05c20000 ;;
        *)          return 1 ;;
    esac
}

wifi_init_bw_to_vhtbw() {
    case "$1" in
        20|40)   echo 0 ;;  # VHT BW는 11N CFG(20/40)를 따름
        80|auto) echo 1 ;;  # VHT cap BW(80)를 따름
        *)       return 1 ;;
    esac
}

# 대역폭 → 5 GHz HE PHY capability byte0 B2(40/80 MHz 지원) 목표값 — 위 두 매핑과 같은 입력(#510).
# HT/VHT cap 만 내리면 AP→보드 폭은 결합 요청의 운영 모드 통지에 맡겨진다. 20 은 HE 능력에서도
# B2 를 내려 통지를 따르지 않는 AP 에도 20 MHz 를 보장하고, 그 밖의 값은 원래 값(1)으로 둔다.
# 40 만 따로 광고하는 비트는 없다(B2 = 40·80) — 40 의 AP→보드 폭은 운영 모드 통지에 맡긴다.
wifi_init_bw_to_he_b2() {
    case "$1" in
        20)         echo 0 ;;
        40|80|auto) echo 1 ;;
        *)          return 1 ;;
    esac
}

# 대역폭 → httxcfg(HT Tx cfg) 값 — 보드 송신 폭(#510). README_MLAN: Bit 1(20/40)이 켜져 있으면 펌웨어가
# 전송률 적응으로 20/40 MHz 중 골라 송신하고, 꺼져 있으면 20 MHz 로만 송신한다. 위 능력 값(htcapinfo bit17·
# HE B2)만 내리면 HE 연결의 보드 송신은 40 MHz 로 남았다(2026-12-02 보드 1, 80 MHz HE AP: bw 40 바로 뒤
# bw 20 에서 AP 수신 폭 40 MHz, 같은 상태에서 0x61 → 바로 20, 0x63 → 다시 40). 0x63 은 부팅 기본값
# (wifi_init.sh apply_iface_radio_defaults)과 같다.
wifi_init_bw_to_httx() {
    case "$1" in
        20)         echo 0x00000061 ;;  # Bit 1 clear → 20 MHz 송신만
        40|80|auto) echo 0x00000063 ;;
        *)          return 1 ;;
    esac
}

# 유효 STANDARD: iface 값, 비어 있거나 없으면 global 값(jq `//` 는 빈 문자열을 넘기지 않아 직접 거른다). 소문자.
_wifi_iface_effective_standard() { # $1 iface, $2 json
    jq -r --arg i "$1" '(.[$i].STANDARD // "" | tostring) as $s
        | if $s == "" then (.global.STANDARD // "" | tostring) else $s end | ascii_downcase' \
        "$2" 2>/dev/null
}

# iface 에 HE(5 GHz HE 능력·mcs_tier HE)를 다루는지 — wifi_init.sh 의 _apply_dev_cap_mask 와 같은 STANDARD
# 해석의 단일 판정(#516). HE 폭 단계와 mcs_tier 의 HE 가 이 함수를 쓴다.
# mlan0 만 11ax 가 될 수 있다(mlan1 은 제품에서 ax 미지원). 유효 STANDARD 는 iface → global(빈 값 건너뜀),
# 4·5·6 은 n·ac·ax 별칭이다. n·ac 는 dev_cap_mask 로 11ax 를 끄고, 그 밖의 값(알 수 없는 값 포함)은
# 부팅이 dev_cap_mask 를 지워 칩 기본 = 11ax 이다. 두 STANDARD 가 모두 비면 global.DEV_CAP_MASK 원시값을
# 보고, 11ax 를 끄는 값(bit 16 = 0)이나 5 GHz 를 끄는 값(bit 10 = 0)이면 다루지 않는다(못 읽거나 없으면 칩
# 기본 = 다룬다). 그때도 11axcfg GET 은 5 GHz HE 레코드를 주지만 SET 은 종료 코드 0 으로 반영되지 않는다(보드
# 1 실기, 커널 "FW don't support 5G AX") — HE 폭 SET 도, 그 레코드로 확인하는 mcs_tier HE 도 실패한다.
# 0 = 다룬다, 1 = 아님.
wifi_iface_he_applicable() { # $1 iface, $2 json(기본 WIFI_INIT_CONF_JSON)
    local json="${2:-${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}}" std devcap
    [ "$1" = mlan0 ] || return 1
    std=$(_wifi_iface_effective_standard "$1" "$json") || std=""
    case "$std" in
        n|4|ac|5) return 1 ;;
        "")
            devcap=$(jq -r '.global.DEV_CAP_MASK // "" | tostring' "$json" 2>/dev/null) || devcap=""
            if [ -n "$devcap" ] && { wifi_devcap_bit_clear "$devcap" 16 ||
                                     wifi_devcap_bit_clear "$devcap" 10; }; then
                return 1
            fi
            return 0 ;;
        *)        return 0 ;;
    esac
}

# HE 능력 폭은 mlan0 의 11ax 연결에만 쓰인다. 다룰지는 wifi_iface_he_applicable 이 정한다(#513, #516).
wifi_init_he_bw_applicable() { # $1 iface
    wifi_iface_he_applicable "$1" "${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
}

# awk 공용: 두 자리 hex → 정수. POSIX awk(busybox 포함)에는 strtonum·비트 연산이 없다.
_WIFI_HE_AWK_HX='function hx(s,   i, v) { v = 0; for (i = 1; i <= length(s); i++) v = v * 16 + index("0123456789abcdef", substr(s, i, 1)) - 1; return v }'

# dev_cap_mask 원시값의 한 비트가 0 인지: 0 = 0 이다, 1 = 1 이다 또는 숫자로 못 읽음.
# 드라이버는 bit 16 이 0 이면 11ax 를, bit 17 이 0 이면 6 GHz 를 끄고(mlan wlan_update_fw_ext_cap),
# bit 10 이 0 이면 5 GHz(BAND_A)를 끈다(mlan DISABLE_5G_MASK).
# moal 처럼 값의 공백·탭을 모두 지운 뒤(moal_init.c 설정 줄 읽기), woal_atoi 처럼 소문자 0x 뒤
# 16진수(대소문자 숫자)나 10진수(앞 - 허용)를 32비트로 읽는다(#516).
wifi_devcap_bit_clear() { # $1 원시값, $2 비트 번호(0-31)
    printf '%s\n' "$1" | awk -v p="$((1 << $2))" "$_WIFI_HE_AWK_HX"'
        { gsub(/[ \t]/, "") }
        NR > 1 { bad = 1 }
        NR == 1 && /^0x[0-9a-fA-F]+$/ { v = hx(tolower(substr($0, 3))); ok = 1 }
        NR == 1 && /^-?[0-9]+$/ { v = $0 + 0; ok = 1 }
        END {
            if (!ok || bad) exit 1
            v = v % 4294967296
            if (v < 0) v += 4294967296
            exit (int(v / p) % 2 == 0) ? 0 : 1
        }'
}

# 11axcfg GET 출력(헤더 한 줄 + hex 16바이트씩) → 55바이트 토큰 한 줄. 5 GHz HE 능력 레코드
# (band 의 5G 비트, TLV id ff 00, ext id 0x23, TLV 길이가 레코드 안)가 아니면 실패한다.
# 오프셋(0부터): 0 band, 1–2 TLV id, 3–4 길이(LE), 5 ext id, 6–11 MAC, 12–22 PHY(12 = byte0),
# 23–26 HE-MCS 맵(Rx·Tx LE). 실측 출력 형식은 2026-11-28 보드 1 프로브(#510).
wifi_he_cap_parse() { # stdin → stdout 토큰
    awk "$_WIFI_HE_AWK_HX"'
        NR > 1 { for (i = 1; i <= NF; i++) t[n++] = tolower($i) }
        END {
            if (n != 55) exit 1
            for (i = 0; i < n; i++) if (t[i] !~ /^[0-9a-f][0-9a-f]$/) exit 1
            if (int(hx(t[0]) / 2) % 2 != 1) exit 1
            if (t[1] != "ff" || t[2] != "00" || t[5] != "23") exit 1
            len = hx(t[3]) + 256 * hx(t[4])
            if (len < 22 || 5 + len > 55) exit 1
            for (i = 0; i < n; i++) printf "%s%s", t[i], (i < n - 1) ? " " : "\n"
        }'
}

wifi_he_cap_get() { # $1 iface → stdout 토큰
    local out
    out=$(mlanutl "$1" 11axcfg 2>/dev/null) || return 1
    printf '%s\n' "$out" | wifi_he_cap_parse
}

wifi_he_cap_b2() { # $1 토큰 → 0|1
    printf '%s\n' "$1" | awk "$_WIFI_HE_AWK_HX"'{ print int(hx($13) / 4) % 2 }'
}

wifi_he_cap_mcs() { # $1 토큰 → HE-MCS 맵 4바이트
    printf '%s\n' "$1" | awk '{ print $24, $25, $26, $27 }'
}

# 토큰 → 11axcfg SET conf(출하 11axcfg.conf 와 같은 절 형식). GET 의 TLV 길이만큼만 쓰고
# (길이 필드가 드라이버 복사량을 정한다), $2(0|1)가 있으면 PHY byte0 의 B2 만 바꾼다.
wifi_he_cap_conf() { # $1 토큰 [$2 B2 목표]
    printf '%s\n' "$1" | awk -v want="${2:-}" "$_WIFI_HE_AWK_HX"'
        function line(a, b,   i, s) { s = ""; for (i = a; i < b && i < m; i++) s = s (s == "" ? "" : " ") h[i]; if (s != "") print s }
        {
            if (NF != 55) exit 1
            m = 4 + hx($4) + 256 * hx($5)
            for (i = 0; i < m; i++) h[i] = $(i + 2)
            if (want != "") {
                v = hx(h[11]); b = int(v / 4) % 2
                if (want == 0 && b == 1) v -= 4
                if (want == 1 && b == 0) v += 4
                h[11] = sprintf("%02x", v)
            }
            print "[Band]"; print $1; print "[/Band]"; print "[HECap]"
            line(0, 2); line(2, 4); line(4, 5); line(5, 11); line(11, 22); line(22, 26); line(26, m)
            print "[/HECap]"
        }'
}

# 토큰(+ 선택적 B2 목표)으로 11axcfg SET 한다. SET 은 conf 파일만 받는다. 확인은 호출자가 GET 으로 한다.
wifi_he_cap_set() { # $1 iface $2 토큰 [$3 B2 목표]
    local conf rc
    conf=$(mktemp "${TMPDIR:-/tmp}/wifi_he_cap.XXXXXX") || return 1
    if wifi_he_cap_conf "$2" "${3:-}" > "$conf" && mlanutl "$1" 11axcfg "$conf" >/dev/null 2>&1; then
        rc=0
    else
        rc=1
    fi
    rm -f "$conf"
    return "$rc"
}

# bw 를 HE 능력 폭(B2)에 맞춘다(#510). 0 = 적용했거나 이미 같음, 3 = 해당 없음(mlan0 아님·
# 유효 STANDARD 가 n·ac), 4 = 적용 대상인데 HE 레코드를 못 읽음(GET 실패·5 GHz HE 레코드 아님 —
# 결합 전 GET 을 호스트 사본으로 채우는 드라이버 수정 wlan-driver-v2 d741f1b 가 없는 i.MX8MM
# 505.p14 는 결합 전 GET 의 HE TLV 가 비어 이 값이 된다: 출하 바이너리 판독, 보드 미실측),
# 1 = 실패. B2 가 다를 때만 GET 바이트로 SET 하고, 다시 GET 해 B2 와 HE-MCS 맵(mcs_tier he)이
# 그대로인지 본다. 2026-11-28 실측: 연결 중 GET 은 마지막 SET 을 그대로 보여 주고, 결합·
# mcstiercfg 도 B2 를 되돌리지 않는다.
wifi_init_apply_he_bw() { # $1 iface $2 bw
    local want before after
    want=$(wifi_init_bw_to_he_b2 "$2") || return 1
    wifi_init_he_bw_applicable "$1" || return 3
    before=$(wifi_he_cap_get "$1") || return 4
    [ "$(wifi_he_cap_b2 "$before")" = "$want" ] && return 0
    wifi_he_cap_set "$1" "$before" "$want" || return 1
    after=$(wifi_he_cap_get "$1") || return 1
    [ "$(wifi_he_cap_b2 "$after")" = "$want" ] || return 1
    [ "$(wifi_he_cap_mcs "$after")" = "$(wifi_he_cap_mcs "$before")" ] || return 1
    return 0
}

# 롤백용 스냅샷: 적용 대상이면 지금의 5 GHz HE 레코드(토큰), 아니면 빈 출력.
wifi_init_he_bw_snapshot() { # $1 iface
    wifi_init_he_bw_applicable "$1" || return 0
    wifi_he_cap_get "$1" || return 0
}

# 롤백·복원: 스냅샷 레코드 전체를 SET 하고 다시 GET 해 B2 와 HE-MCS 맵이 스냅샷과 같은지 본다.
# 0 = 확인됨, 1 = SET 실패·불일치, 2 = 확인 불가(SET 뒤 GET 을 못 읽음 — 연결을 끊은 뒤 등).
# 호출자는 2 를 복원 실패로 치지 않고 경고만 남긴다(i.MX8MM 의 연결 끊긴 GET 은 확인하지 못했다).
wifi_he_cap_restore() { # $1 iface $2 스냅샷 토큰
    local after
    wifi_he_cap_set "$1" "$2" || return 1
    after=$(wifi_he_cap_get "$1") || return 2
    [ "$(wifi_he_cap_b2 "$after")" = "$(wifi_he_cap_b2 "$2")" ] || return 1
    [ "$(wifi_he_cap_mcs "$after")" = "$(wifi_he_cap_mcs "$2")" ] || return 1
    return 0
}

# httxcfg GET("HT Tx cfg:" 뒤 "BG band:"·"A band:" 줄, 2026-12-02 보드 1 실기 형식) → "BG A"(소문자).
# 두 대역 값을 다 읽지 못하면 실패한다.
wifi_httx_get() { # $1 iface → stdout "BG A"
    local out
    out=$(mlanutl "$1" httxcfg 2>/dev/null) || return 1
    printf '%s\n' "$out" | awk '
        $1 == "BG" && $2 == "band:" { bg = tolower($3) }
        $1 == "A" && $2 == "band:" { a = tolower($3) }
        END { if (bg !~ /^0x[0-9a-f]+$/ || a !~ /^0x[0-9a-f]+$/) exit 1; print bg, a }'
}

# iface·bw 의 httxcfg 목표값(#510). mlan0 의 11ax(HE 폭 단계와 같은 판정)에서만 bw 를 따르고, 그 밖의 mlan0
# (n·ac 등)은 부팅 기본값을 둔다 — n·ac 의 송신 처리는 지금과 같고, 앞선 ax bw 20 이 남긴 값만 되돌린다.
# 1 = bw 무효, 3 = 해당 없음(mlan0 아님 — mlan1 은 부팅 기본값 그대로 둔다).
wifi_init_httx_target() { # $1 iface $2 bw → stdout 값
    local want
    want=$(wifi_init_bw_to_httx "$2") || return 1
    [ "$1" = mlan0 ] || return 3
    wifi_init_he_bw_applicable "$1" || want=$(wifi_init_bw_to_httx 40)
    echo "$want"
}

# bw 를 httxcfg 에 맞춘다(#510). 0 = 적용했거나 이미 같음, 3 = 해당 없음, 1 = 실패(GET·SET 실패, SET 뒤
# 다시 읽은 두 대역 값이 목표와 다름). 대역 인자 없이 SET 해 두 대역에 같은 값을 넣는다(htcapinfo 와 같다).
# 2026-12-02 보드 1: 값은 인터페이스마다 따로이고(mlan0 SET 이 mlan1 을 바꾸지 않음), 연결 중 SET 은
# 재결합 없이 바로 송신 폭에 반영됐다. 드라이버는 이 값을 다시 넣지 않는다(wlan-driver-v2 f0e2118 에서
# 11N_CFG_TX 를 보내는 곳은 사용자 ioctl 처리기뿐) — 펌웨어가 다시 올라오면 사라질 수 있고(추정), 다음
# 부팅·radio-apply 가 다시 맞춘다.
wifi_init_apply_httx_bw() { # $1 iface $2 bw
    local want cur
    want=$(wifi_init_httx_target "$1" "$2") || return $?
    cur=$(wifi_httx_get "$1") || return 1
    [ "$cur" = "$want $want" ] && return 0
    mlanutl "$1" httxcfg "$want" >/dev/null 2>&1 || return 1
    cur=$(wifi_httx_get "$1") || return 1
    [ "$cur" = "$want $want" ] || return 1
    return 0
}

# 롤백용 스냅샷: mlan0 이면 지금 두 대역 값("BG A"), 아니면(또는 못 읽으면) 빈 출력.
wifi_httx_snapshot() { # $1 iface
    [ "$1" = mlan0 ] || return 0
    wifi_httx_get "$1" || return 0
}

# 롤백·복원: 스냅샷의 두 대역 값을 대역별로 SET 하고 다시 읽어 같은지 본다. 0 = 확인됨, 1 = 실패.
wifi_httx_restore() { # $1 iface $2 "BG A"
    local cur
    mlanutl "$1" httxcfg "${2% *}" 1 >/dev/null 2>&1 || return 1
    mlanutl "$1" httxcfg "${2#* }" 2 >/dev/null 2>&1 || return 1
    cur=$(wifi_httx_get "$1") || return 1
    [ "$cur" = "$2" ] || return 1
    return 0
}

# wpa_supplicant conf에서 패키지 공통 주파수 목록을 결정한다.
# 우선순위: 전역 freq_list > 첫 network 블록 freq_list > 첫 블록 legacy scan_freq fallback.
# 마지막 두 항목은 canonical 형식으로 이행하기 전 배포 conf를 위한 부팅 호환 경로다.
# 출력은 원래 순서를 보존한 공백 구분 목록이며, 제한이 없거나 파일이 없으면 무출력.
wifi_wpa_conf_common_freqs() {
    local conf="$1"
    [ -f "$conf" ] || return 0

    awk '
        function trim(s) {
            sub(/^[[:space:]]+/, "", s)
            sub(/[[:space:]]+$/, "", s)
            return s
        }
        function setting_value(line, key, value) {
            value = line
            sub(/^[[:space:]]*/, "", value)
            sub("^" key "[[:space:]]*=[[:space:]]*", "", value)
            sub(/[[:space:]]+#[^"]*$/, "", value)
            return trim(value)
        }
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ {
            in_net = 1
            net_count++
            next
        }
        in_net && /^[[:space:]]*\}/ {
            in_net = 0
            next
        }
        !in_net && /^[[:space:]]*freq_list[[:space:]]*=/ {
            if (global_list == "")
                global_list = setting_value($0, "freq_list")
            next
        }
        in_net && net_count == 1 && /^[[:space:]]*freq_list[[:space:]]*=/ {
            if (base_list == "")
                base_list = setting_value($0, "freq_list")
            next
        }
        in_net && net_count == 1 && /^[[:space:]]*scan_freq[[:space:]]*=/ {
            if (base_scan == "")
                base_scan = setting_value($0, "scan_freq")
            next
        }
        END {
            if (global_list != "") print global_list
            else if (base_list != "") print base_list
            else if (base_scan != "") print base_scan
        }
    ' "$conf"
}

# wpa_supplicant conf를 canonical 주파수 형식으로 순수 변환한다.
# 사용: wifi_wpa_conf_render_canonical <source> <destination> <common-freqs>
# - 전역 update_config=0 및 (목록이 있으면) 전역 freq_list 1개
# - 각 network 블록에 같은 freq_list 1개
# - 모든 network 블록의 legacy active scan_freq 제거
# 설치/권한/롤백은 호출자 책임이라 wifi.sh와 OPC가 같은 변환을 각자 트랜잭션에 넣을 수 있다.
wifi_wpa_conf_render_canonical() {
    local source="$1" destination="$2" freqs="${3-}"
    [ -f "$source" ] || return 1
    [ "$source" != "$destination" ] || return 1

    awk -v freqs="$freqs" '
        function emit_global_policy() {
            if (global_emitted) return
            print "update_config=0"
            if (freqs != "") print "freq_list=" freqs
            global_emitted = 1
        }
        /^[[:space:]]*#/ { print; next }
        !in_net && /^[[:space:]]*update_config[[:space:]]*=/ { next }
        !in_net && /^[[:space:]]*freq_list[[:space:]]*=/ { next }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ {
            emit_global_policy()
            in_net = 1
            blocks++
            print
            next
        }
        in_net && /^[[:space:]]*scan_freq[[:space:]]*=/ { next }
        in_net && /^[[:space:]]*freq_list[[:space:]]*=/ { next }
        in_net && /^[[:space:]]*\}/ {
            if (freqs != "") print "    freq_list=" freqs
            in_net = 0
            print
            next
        }
        { print }
        END {
            if (blocks == 0 || in_net) exit 1
        }
    ' "$source" > "$destination"
}

# 원본 conf의 소유권을 임시파일에 먼저 적용하고 mode를 마지막에 복원한다.
# chown은 setuid/setgid bit를 지울 수 있으므로 chmod 순서가 뒤여야 mode도 정확하다.
wifi_wpa_conf_preserve_metadata() {
    local source="$1" destination="$2"
    chown --reference="$source" "$destination" 2>/dev/null || return 1
    chmod --reference="$source" "$destination" 2>/dev/null || return 1
}

# Checked same-directory publication for every boot topology transform.
# Content must already be fully rendered in $1; metadata is copied from the
# installed destination before staged sync and atomic rename.
wifi_wpa_conf_atomic_install() {
    local staged="$1" destination="$2" destination_dir staged_dir
    [ -f "$staged" ] || return 1
    [ -f "$destination" ] || return 1
    destination_dir=${destination%/*}
    staged_dir=${staged%/*}
    [ "$destination_dir" = "$staged_dir" ] || return 1
    wifi_wpa_conf_preserve_metadata "$destination" "$staged" || return 1
    wifi_sync_path_or_global "$staged" || return 1
    mv -f "$staged" "$destination" || return 1
    wifi_sync_path_or_global "$destination" || return 1
    wifi_sync_path_or_global "$destination_dir" || return 1
}

# 배포/사용 중 conf를 같은 파일시스템에서 원자적으로 canonical 형식으로 정규화한다.
# 파일 부재는 부팅 복원 경로와의 호환을 위해 no-op 성공, 파싱/설치 실패는 nonzero다.
wifi_wpa_conf_normalize_file() {
    local conf="$1" freqs tmp
    [ -f "$conf" ] || return 0

    freqs=$(wifi_wpa_conf_common_freqs "$conf") || return 1
    tmp=$(mktemp "${conf}.normalize.XXXXXX") || return 1

    if ! wifi_wpa_conf_render_canonical "$conf" "$tmp" "$freqs"; then
        rm -f "$tmp"
        return 1
    fi

    if cmp -s "$tmp" "$conf"; then
        rm -f "$tmp"
        return 0
    fi
    if ! wifi_wpa_conf_atomic_install "$tmp" "$conf"; then
        rm -f "$tmp"
        return 1
    fi
    return 0
}

# wpa_supplicant conf에 전역 설정 한 줄(key=value)을 넣거나 바꾼다.
# 같은 키의 전역 줄은 모두 지우고 첫 전역 update_config/freq_list 또는 첫 network 블록
# 앞에 한 줄을 둔다(셋 다 없으면 끝). render_canonical이 update_config/freq_list를 첫
# network 직전으로 옮겨도 이 줄은 그 앞에 남으므로, 다른 writer를 거친 뒤 다시 적용해도
# 내용이 같다. 파일 부재는 no-op 성공, 변환/설치 실패는 nonzero다.
wifi_wpa_conf_set_global() {
    local conf="$1" key="$2" value="$3" tmp
    [ -f "$conf" ] || return 0

    tmp=$(mktemp "${conf}.global.XXXXXX") || return 1
    if ! awk -v key="$key" -v value="$value" '
        function emit() {
            if (done) return
            print key "=" value
            done = 1
        }
        /^[[:space:]]*#/ { print; next }
        !in_net && $0 ~ ("^[[:space:]]*" key "[[:space:]]*=") { next }
        !in_net && /^[[:space:]]*(update_config|freq_list)[[:space:]]*=/ { emit() }
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { emit(); in_net = 1 }
        in_net && /^[[:space:]]*\}/ { in_net = 0 }
        { print }
        END { emit() }
    ' "$conf" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi

    if cmp -s "$tmp" "$conf"; then
        rm -f "$tmp"
        return 0
    fi
    if ! wifi_wpa_conf_atomic_install "$tmp" "$conf"; then
        rm -f "$tmp"
        return 1
    fi
    return 0
}

# wpa_supplicant conf의 canonical 공통 주파수에 등장하는 밴드 집합을 출력.
# 출력: ""(제한 없음/파일 없음), "2G", "5G", "2G 5G".
# wifi.sh(radio-apply exit 11 가드)와 wifi_init.sh(부팅 가드) 공용.
# 부팅 정규화 전 legacy conf도 wifi_wpa_conf_common_freqs의 우선순위로 해석한다.
# Note: 6GHz(5925-7125MHz)는 미분류 — 현 칩(9098/IW612)이 6GHz 미지원.
#       6E 칩 도입 시 분류 추가 필요.
wifi_init_conf_freq_bands() {
    local conf="$1" f freqs has2="" has5=""
    [ -f "$conf" ] || return 0
    freqs=$(wifi_wpa_conf_common_freqs "$conf") || return 1
    for f in $freqs; do
        # 비숫자 토큰 필터: trailing comment("# ...") 등 word-splitting으로
        # 들어온 잡토큰도 여기서 걸러진다 (의도된 가드)
        case "$f" in
            *[!0-9]*) continue ;;
        esac
        if [ "$f" -ge 2400 ] && [ "$f" -le 2500 ]; then
            has2=1
        elif [ "$f" -ge 4900 ] && [ "$f" -le 5925 ]; then
            has5=1
        fi
    done
    if [ -n "$has2" ] && [ -n "$has5" ]; then
        echo "2G 5G"
    elif [ -n "$has2" ]; then
        echo "2G"
    elif [ -n "$has5" ]; then
        echo "5G"
    fi
}

# === wifi_extra_ssid 자동 network 블록 멱등 생성 ===
# 모드 A(boot snapshot generate_network_blocks=true) + extra_ssids 비어있지 않을 때만,
# 센티넬 주석으로 감싼 자동 network 블록을 conf에 멱등 재생성한다.
# 모드 B/빈 배열 → 기존 자동 블록만 제거(무회귀). 사용자 수동 블록(센티넬 없음)은 보존하되
# runtime 단일-SSID writer는 실제 block 수를 검사해 일괄 mutation을 거부한다.
# 첫(센티넬 밖) network 블록을 템플릿으로 고정 필드(key_mgmt/psk/proto/pairwise/group/
# scan_ssid/freq_list)를 상속하고 ssid만 extra 값으로 바꿔 append. ssid 권위 소스는 json.
WIFI_EXTRA_SSID_BEGIN='# >>> wifi_extra_ssid auto-generated (do not edit) >>>'
WIFI_EXTRA_SSID_END='# <<< wifi_extra_ssid auto-generated <<<'

# 센티넬 구간을 제거한 conf를 stdout으로 출력 (자동 블록만 삭제, 수동 블록 보존)
_wifi_extra_ssid_strip() {
    awk -v b="$WIFI_EXTRA_SSID_BEGIN" -v e="$WIFI_EXTRA_SSID_END" '
        $0 == b { skip = 1; next }
        $0 == e { skip = 0; next }
        skip { next }
        { print }
    ' "$1"
}

# 첫 network 블록에서 키 1개의 값(= 뒤 전체)을 추출. 없으면 빈 문자열.
_wifi_extra_ssid_template_field() {
    awk -v key="$2" '
        /^[[:space:]]*network[[:space:]]*=[[:space:]]*\{/ { if (!seen) { in_net = 1; seen = 1 }; next }
        in_net && /^[[:space:]]*\}/ { in_net = 0 }
        in_net {
            line = $0
            sub(/^[[:space:]]*/, "", line)
            if (match(line, "^" key "[[:space:]]*=")) {
                rest = substr(line, length(key) + 1)
                sub(/^[[:space:]]*=[[:space:]]*/, "", rest)
                print rest
                exit
            }
        }
    ' "$1"
}

wifi_init_sync_extra_ssid_blocks() {
    local iface="$1" conf="$2"
    local conf_json="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
    local policy latch extras_json extras

    [ -f "$conf" ] || return 0
    command -v jq >/dev/null 2>&1 || return 1

    local gen
    policy=$(wifi_roam_policy_path "$iface") || return 1
    latch=$(wifi_roam_policy_latch_path "$iface") || return 1
    if [ -e "$policy" ]; then
        wifi_roam_policy_validate_file "$policy" "$iface" || return 1
        gen=$(jq -r '.generate_network_blocks' "$policy" 2>/dev/null) || return 1
        extras_json=$(jq -c '.extra_ssids' "$policy" 2>/dev/null) || return 1
    else
        # 이 boot에 snapshot을 이미 생성했다면 유실 후 live JSON으로
        # extra block을 재해석하지 않는다(수동 wifi_init 재실행 hot-switch 차단).
        [ ! -e "$latch" ] || return 1
        gen=$(wifi_init_normalize_bool \
            "$(wifi_init_json_read_raw "$conf_json" ".${iface}.roaming.generate_network_blocks")" \
            false) || return 1
        extras_json=$(jq -c --arg iface "$iface" \
            '(.[$iface].roaming.extra_ssids // []) as $raw
             | if ($raw | type) == "array" then $raw else error("extra_ssids") end' \
            "$conf_json" 2>/dev/null) || return 1
    fi
    extras_json=$(wifi_ssid_array_normalize_json "$extras_json" "$conf") || return 1

    local tmp
    tmp=$(mktemp "${conf}.extra.XXXXXX") || return 1
    local stripfile=""
    # 함수 종료(정상/비정상 모두) 시 임시파일 자동 정리
    trap 'rm -f "$tmp" "$stripfile"' RETURN

    # 모드 B 또는 generate=false → 자동 블록만 제거 후 설치(무회귀: extra 비면 byte 불변)
    if [ "$gen" != "true" ]; then
        _wifi_extra_ssid_strip "$conf" > "$tmp" || return 1
        if ! cmp -s "$tmp" "$conf"; then
            wifi_wpa_conf_atomic_install "$tmp" "$conf" || return 1
        fi
        return 0
    fi

    # 모드 A: extra_ssids 읽기 (각 줄 1 SSID)
    extras=$(printf '%s' "$extras_json" | jq -r '.[]' 2>/dev/null) || return 1

    # extra 없으면 자동 블록만 제거
    if [ -z "$extras" ]; then
        _wifi_extra_ssid_strip "$conf" > "$tmp" || return 1
        if ! cmp -s "$tmp" "$conf"; then
            wifi_wpa_conf_atomic_install "$tmp" "$conf" || return 1
        fi
        return 0
    fi

    # 템플릿 필드 상속 (첫 블록 기준)
    local stripped t_keymgmt t_psk t_proto t_pair t_group t_scanssid t_freqlist
    stripped=$(_wifi_extra_ssid_strip "$conf")
    stripfile=$(mktemp "${conf}.strip.XXXXXX") || return 1
    printf '%s\n' "$stripped" > "$stripfile"

    t_keymgmt=$(_wifi_extra_ssid_template_field "$stripfile" "key_mgmt")
    t_psk=$(_wifi_extra_ssid_template_field "$stripfile" "psk")
    t_proto=$(_wifi_extra_ssid_template_field "$stripfile" "proto")
    t_pair=$(_wifi_extra_ssid_template_field "$stripfile" "pairwise")
    t_group=$(_wifi_extra_ssid_template_field "$stripfile" "group")
    t_scanssid=$(_wifi_extra_ssid_template_field "$stripfile" "scan_ssid")
    t_freqlist=$(_wifi_extra_ssid_template_field "$stripfile" "freq_list")

    # 템플릿 필수 필드(key_mgmt/psk) 부재 → 안전하게 자동 블록 미생성(제거만)
    if [ -z "$t_keymgmt" ] || [ -z "$t_psk" ]; then
        printf '%s\n' "$stripped" > "$tmp"
        if ! cmp -s "$tmp" "$conf"; then
            wifi_wpa_conf_atomic_install "$tmp" "$conf" || return 1
        fi
        return 0
    fi

    # 자동 블록 본문 생성 (센티넬 밖 conf + 센티넬 구간)
    {
        cat "$stripfile"
        printf '%s\n' "$WIFI_EXTRA_SSID_BEGIN"
        local ssid ssid_value
        while IFS= read -r ssid; do
            ssid_value=$(wifi_ssid_to_conf_value "$ssid") || return 1
            printf 'network={\n'
            printf '    ssid=%s\n' "$ssid_value"
            printf '    key_mgmt=%s\n' "$t_keymgmt"
            printf '    psk=%s\n' "$t_psk"
            [ -n "$t_proto" ]    && printf '    proto=%s\n' "$t_proto"
            [ -n "$t_pair" ]     && printf '    pairwise=%s\n' "$t_pair"
            [ -n "$t_group" ]    && printf '    group=%s\n' "$t_group"
            [ -n "$t_scanssid" ] && printf '    scan_ssid=%s\n' "$t_scanssid"
            [ -n "$t_freqlist" ] && printf '    freq_list=%s\n' "$t_freqlist"
            printf '    priority=0\n'
            printf '}\n'
        done <<EOF
$extras
EOF
        printf '%s\n' "$WIFI_EXTRA_SSID_END"
    } > "$tmp"

    # 문법 sanity: 전체 { 와 } 균형 + 최소 1개 network 블록 존재
    # opens/closes는 network 블록 한정이 아닌 전체 중괄호 집계.
    # 이렇게 해야 cred={...} 등 다른 블록이 있어도 정상 conf를 오판하지 않는다.
    local opens closes net_blocks
    opens=$(grep -c '{' "$tmp" 2>/dev/null || echo 0)
    closes=$(grep -c '}' "$tmp" 2>/dev/null || echo 0)
    net_blocks=$(grep -c '^[[:space:]]*network[[:space:]]*=[[:space:]]*{' "$tmp" 2>/dev/null || echo 0)
    if [ "$net_blocks" -lt 1 ] || [ "$opens" != "$closes" ]; then
        return 1
    fi

    if ! cmp -s "$tmp" "$conf"; then
        wifi_wpa_conf_atomic_install "$tmp" "$conf" || return 1
    fi
    return 0
}
