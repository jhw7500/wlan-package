#!/bin/bash
# wifi_radio_setup_lib.sh — 인터페이스별 연결 전 무선 설정과, 장치가 다시 생겼을 때 쓰는 표식(#622)
#
# 펌웨어에만 들어가는 설정이라 장치가 새로 생기면 사라진다. 부팅(wifi_init.sh)과 펌웨어 복구 뒤
# (wlan_netdev_restore.sh)가 같은 함수를 쓴다. 부르는 쪽이 wifi_init_config_lib.sh, wifi_fw_config_lib.sh,
# wlan_link_lib.sh 를 먼저 source 하고 tag, WIFI_INIT_CONF_JSON, TXPWRLIMIT_PATH(전역 기본 파일)를 정해 둔다.

# thermal_mgmt FW hostcmd 정의 파일 (per-interface enable/disable_thermal_mgmt 블록, SUBID 0x113)
THERMAL_DEBUG_CONF="/lib/firmware/cts/config/debug.conf"

# /run/wifi/netdev_ready_<iface> : "<ifindex> <ignore_routes_with_linkdown>". wifi_init 이 설정을 다 넣은
#     장치의 표식이다. 지금 ifindex 와 다르면 그 뒤에 장치가 다시 생긴 것이다. 넣을 때 장치가 없었으면 0 이고,
#     늦게 나타난 장치가 설정을 받는다(#661). 파일이 없으면 복구 쪽은 아무것도 하지 않는다. wifi_init 만
#     만들고, wifi_init 시작과 과열 차단(wifi_logger_temp.sh)이 지운다.
# /run/wifi/netdev_applied_<iface> : 복구 뒤 설정을 다시 넣은 장치의 ifindex.
# /run/wifi/netdev_units_<iface> : 장치가 사라질 때 돌고 있던 유닛. 한 줄에 하나.
wlan_netdev_ready_path() { printf '%s/netdev_ready_%s\n' "${WIFI_RUN_DIR:-/run/wifi}" "$1"; }
wlan_netdev_applied_path() { printf '%s/netdev_applied_%s\n' "${WIFI_RUN_DIR:-/run/wifi}" "$1"; }
wlan_netdev_units_path() { printf '%s/netdev_units_%s\n' "${WIFI_RUN_DIR:-/run/wifi}" "$1"; }

wlan_netdev_ifindex() { cat "/sys/class/net/$1/ifindex" 2>/dev/null || true; }

# $1 iface, $2 설정을 받은 장치의 ifindex, $3 넣은 ignore_routes_with_linkdown. 지금 장치에서 읽지 않는다.
# 설정을 넣는 도중에 장치가 바뀌었으면 새 장치의 값은 부팅이 넣은 값이 아니다.
wlan_netdev_mark_ready() {
    local iface="$1" index="${2:-0}" linkdown="$3" path
    path=$(wlan_netdev_ready_path "$iface")
    mkdir -p -- "${path%/*}" && printf '%s %s\n' "$index" "$linkdown" > "$path.tmp" && mv -f -- "$path.tmp" "$path"
}

# wifi_init 이 처음부터 다시 넣을 때 부른다. 복구에 실패해 장치가 돌아오지 않은 기록도 여기서 버린다.
# 표식을 기록보다 먼저 지운다. wlan_netdev_restore.sh record 는 기록을 쓴 뒤 표식을 다시 본다.
wlan_netdev_forget() {
    rm -f -- "$(wlan_netdev_ready_path mlan0)" "$(wlan_netdev_ready_path mlan1)" \
        "$(wlan_netdev_applied_path mlan0)" "$(wlan_netdev_applied_path mlan1)" \
        "$(wlan_netdev_units_path mlan0)" "$(wlan_netdev_units_path mlan1)"
}

apply_iface_txpwrlimit() {
    local iface="$1"
    local enabled="$2"
    local path

    if [ "$enabled" != "true" ]; then
        logger -p local0.info "[$tag:$LINENO] [$iface] disabled; skip txpwrlimit"
        return 0
    fi

    # 인터페이스별 경로 우선, 비었으면 전역 fallback. none/빈값이면 skip.
    path=$(jq -r --arg i "$iface" '.[$i].TXPWRLIMIT_PATH // ""' "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    [ -z "$path" ] && path="${TXPWRLIMIT_PATH:-}"
    [ "$path" = "none" ] && path=""

    if [ -z "$path" ]; then
        logger -p local0.warn "[$tag:$LINENO] [$iface] TXPWRLIMIT_PATH empty; skip txpwrlimit hostcmd"
        return 0
    fi

    logger -p local0.info "[$tag:$LINENO] [$iface] TXPWRLIMIT_PATH : $path"
    mlanutl "$iface" hostcmd "$path" txpwrlimit_2g_cfg_set > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] txpwrlimit_2g_cfg_set failed"
    mlanutl "$iface" hostcmd "$path" txpwrlimit_5g_cfg_set_sub0 > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] txpwrlimit_5g_cfg_set_sub0 failed"
    mlanutl "$iface" hostcmd "$path" txpwrlimit_5g_cfg_set_sub1 > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] txpwrlimit_5g_cfg_set_sub1 failed"
    mlanutl "$iface" hostcmd "$path" txpwrlimit_5g_cfg_set_sub2 > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] txpwrlimit_5g_cfg_set_sub2 failed"
    mlanutl "$iface" hostcmd "$path" txpwrlimit_5g_cfg_set_sub3 > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] txpwrlimit_5g_cfg_set_sub3 failed"
}

# thermal_mgmt: FW thermal management 제어 (debug.conf의 SUBID 0x113 hostcmd).
# .mlanN.thermal_mgmt 기본 true(=enable). 명시적 false일 때만 disable.
# TXPWRLIMIT처럼 insmod 직후(인터페이스 생성 후) per-interface 1회 적용.
apply_iface_thermal_mgmt() {
    local iface="$1"
    local enabled="$2"
    local tm block

    if [ "$enabled" != "true" ]; then
        logger -p local0.info "[$tag:$LINENO] [$iface] disabled; skip thermal_mgmt"
        return 0
    fi

    # config/jq 부재(degraded)면 thermal_mgmt 값을 읽을 수 없어 skip — FW는 power-on
    # 기본 상태(통상 enable)를 유지한다(명시 enable/disable은 config가 있을 때만 송신).
    # 다른 per-iface 설정과 동일하게 config 없으면 미적용이되, silent가 아니라 로그로 남긴다.
    if [ ! -f "$WIFI_INIT_CONF_JSON" ] || ! command -v jq >/dev/null 2>&1; then
        logger -p local0.warn "[$tag:$LINENO] [$iface] thermal_mgmt: config/jq unavailable - skipped (keeping firmware power-on default)"
        return 0
    fi

    # jq의 `//`는 false도 alternative 대상이라 raw 값을 가져와 shell case로 분기.
    # true/누락/invalid → factory default(enable), 명시적 false만 disable.
    tm=$(jq -r --arg i "$iface" '.[$i].thermal_mgmt' "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    case "$tm" in
        false) block="disable_thermal_mgmt" ;;
        *)     block="enable_thermal_mgmt" ;;
    esac

    if [ ! -f "$THERMAL_DEBUG_CONF" ]; then
        logger -p local0.warn "[$tag:$LINENO] [$iface] thermal_mgmt: $THERMAL_DEBUG_CONF not found; skip"
        return 0
    fi

    logger -p local0.info "[$tag:$LINENO] [$iface] thermal_mgmt: $block"
    mlanutl "$iface" hostcmd "$THERMAL_DEBUG_CONF" "$block" > /dev/null 2>&1 || \
        logger -p local0.err "[$tag:$LINENO] [$iface] thermal_mgmt $block failed"
}

# .{iface}.radio.{mode,bw} 부팅 재적용 (wifi.sh의 mode/bw/radio-apply와 동기 유지).
# bandcfg/htcapinfo/vhtcfg는 드라이버 RAM 전용이라 insmod마다 FW 기본값으로
# 복원되므로 여기서 다시 적용한다. 부팅 경로이므로 실패해도 항상 0을 반환
# (wifi_init.service OnFailure=emergency reboot 방지) — 실패는 logger로만 남긴다.
apply_radio_mode_bw() {
    local iface="$1"
    local mode bw mask htcap vhtbw vhtcap ok i freq_bands he_rc httx_rc

    [ -f "$WIFI_INIT_CONF_JSON" ] && command -v jq >/dev/null 2>&1 || return 0

    mode=$(jq -r ".${iface}.radio.mode // empty" "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    bw=$(jq -r ".${iface}.radio.bw // empty" "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    [ -z "$mode" ] && [ -z "$bw" ] && return 0

    # 이미 연결된 상태면 bandcfg는 무조건 실패(-EOPNOTSUPP)하고 htcapinfo/vhtcfg만
    # 적용돼 mode/bw split-brain이 됨 → 둘 다 건너뛰고 radio-apply 안내만 남긴다.
    # 연결 판정에 `iw dev link` 를 쓰지 않는다 — moal 이 연결 중에도 "Not connected." 를
    # 반환하면 이 skip 이 통과돼 bandcfg 가 실행되고, 그 결과가 바로 위 주석이 경고하는
    # mode/bw split-brain 이다.
    if wlan_is_connected "$iface"; then
        logger -p local0.info "[$tag:$LINENO] [$iface] connected; skip radio mode/bw re-apply (use 'wifi N radio-apply')"
        return 0
    fi

    # freq↔mode 교차 검증 (wifi.sh radio-apply exit 11 가드와 동기 유지):
    # b/g(2.4G 전용 마스크) + 5G 전용 freq_list는 연결 불가 조합 — mode 적용을
    # 건너뛰어 연결성을 보존한다 (부팅 비치명 원칙, skip+log).
    if { [ "$mode" = "b" ] || [ "$mode" = "g" ]; }; then
        freq_bands=$(wifi_init_conf_freq_bands "${WPA_CONF_DIR:-/etc/wpa_supplicant}/wpa_supplicant-${iface}.conf")
        if [ "$freq_bands" = "5G" ]; then
            logger -p local0.err "[$tag:$LINENO] [$iface] radio.mode=$mode with 5G-only freq_list - dead combo; skip mode (fix freq or mode, then 'wifi N radio-apply')"
            mode=""
            # bw는 모드와 독립이라 계속 적용 — 모드 미변경 상태(기존 5G 연결)에서도
            # HT/VHT BW 제한은 유효하다 (의도된 동작).
            [ -z "$bw" ] && return 0
        fi
    fi

    # bw는 htcapinfo/vhtcfg cap으로 적용한다(아래). 실기 검증(2026-06-15):
    # HE 연결도 이 cap에서 BW가 파생되며(20=0x05c00000/bwcfg0, 40=0x05c20000/bwcfg0,
    # 80=0x05c20000/bwcfg1), 부팅 disconnected 상태에서 cap 설정 후 wpa_supplicant
    # 첫 assoc이 해당 폭으로 협상된다. OMI 경로는 폐기(NXP FW가 STA BW 미반영).
    # mlan0 ax 는 11axcfg HE 5 GHz 폭 비트(B2)도 맞춘다(#510) — 결합 전 GET 은 d741f1b 이후 드라이버에서 호스트 사본이고,
    # 뒤의 mcstiercfg(GET→수정→SET)도 이 비트를 보존한다(결합 전 GET 은 호스트 사본 백필 — 드라이버
    # d741f1b 코드 판독, 부팅 경로 미실측; 연결 중 보존은 2026-11-28 실측). 결합 전 GET 의 HE TLV 가
    # 비면 4(못 읽음)가 되고, 그때는 warn 만 남기며 AP→보드 폭은 결합 요청의 운영 모드 통지에 맡긴다.

    if [ -n "$mode" ]; then
        # 마스크 테이블은 wifi_init_config_lib.sh 단일 정의 사용
        mask=$(wifi_init_mode_to_bandcfg_mask "$mode")
        if [ -z "$mask" ]; then
            logger -p local0.err "[$tag:$LINENO] [$iface] radio.mode invalid: $mode (skip)"
            mask=""
        fi
        if [ "$iface" = "mlan1" ] && [ "$mode" = "ax" ]; then
            logger -p local0.err "[$tag:$LINENO] [$iface] radio.mode=ax not supported on mlan1 (skip)"
            mask=""
        fi
        if [ -n "$mask" ]; then
            # 부팅 직후 첫 assoc과 경합 가능(-EOPNOTSUPP) → 0.2s×10 재시도
            ok=""
            for i in 1 2 3 4 5 6 7 8 9 10; do
                if mlanutl "$iface" bandcfg "$mask" > /dev/null 2>&1; then
                    ok=1
                    break
                fi
                sleep 0.2
            done
            if [ -n "$ok" ]; then
                logger -p local0.info "[$tag:$LINENO] [$iface] bandcfg $mask (mode=$mode)"
            else
                logger -p local0.err "[$tag:$LINENO] [$iface] bandcfg $mask failed (mode=$mode; run 'wifi N radio-apply' to retry)"
            fi
        fi
    fi

    if [ -n "$bw" ]; then
        # BW 매핑 테이블은 wifi_init_config_lib.sh 단일 정의 사용
        htcap=$(wifi_init_bw_to_htcap "$bw")
        vhtbw=$(wifi_init_bw_to_vhtbw "$bw")
        if [ -z "$htcap" ] || [ -z "$vhtbw" ]; then
            logger -p local0.err "[$tag:$LINENO] [$iface] radio.bw invalid: $bw (skip)"
            return 0
        fi
        # apply_iface_radio_defaults의 mlanutl 연속 호출 간격 관례와 동일
        sleep 0.2
        mlanutl "$iface" htcapinfo "$htcap" > /dev/null 2>&1 || \
            logger -p local0.err "[$tag:$LINENO] [$iface] htcapinfo $htcap failed (bw=$bw)"
        vhtcap=$(mlanutl "$iface" vhtcfg 2 2 2>/dev/null | awk '/VHT Capabilities Info/ {print $NF; exit}')
        if [ -n "$vhtcap" ]; then
            mlanutl "$iface" vhtcfg 2 2 "$vhtbw" "$vhtcap" > /dev/null 2>&1 || \
                logger -p local0.err "[$tag:$LINENO] [$iface] vhtcfg 2 2 $vhtbw $vhtcap failed (bw=$bw)"
        else
            logger -p local0.err "[$tag:$LINENO] [$iface] vhtcfg GET failed; skip vht bw (bw=$bw)"
        fi
        he_rc=0
        wifi_init_apply_he_bw "$iface" "$bw" || he_rc=$?
        case "$he_rc" in
            0) logger -p local0.info "[$tag:$LINENO] [$iface] 11axcfg HE 5G 40/80 bit=$(wifi_init_bw_to_he_b2 "$bw") (bw=$bw)" ;;
            3) ;;
            4) logger -p local0.warn "[$tag:$LINENO] [$iface] 11axcfg HE capability unreadable before association; HE 5G 40/80 bit not applied (bw=$bw)" ;;
            *) logger -p local0.err "[$tag:$LINENO] [$iface] 11axcfg HE width failed (bw=$bw; run 'wifi N radio-apply' to retry)" ;;
        esac
        # 보드 송신 폭(httxcfg Bit 1, #510) — 위 apply_iface_radio_defaults 의 부팅 기본값(0x63)을 ax bw 20 이면 0x61 로 덮는다.
        httx_rc=0
        wifi_init_apply_httx_bw "$iface" "$bw" || httx_rc=$?
        case "$httx_rc" in
            0|3) ;;
            *) logger -p local0.err "[$tag:$LINENO] [$iface] httxcfg TX 20/40 setting failed (bw=$bw; run 'wifi N radio-apply' to retry)" ;;
        esac
        logger -p local0.info "[$tag:$LINENO] [$iface] radio bw=$bw (htcapinfo $htcap, vht bwcfg=$vhtbw)"
    fi

    return 0
}

apply_iface_radio_defaults() {
    local iface="$1"
    local enabled="$2"

    if [ "$enabled" != "true" ]; then
        logger -p local0.info "[$tag:$LINENO] [$iface] disabled; skip radio defaults"
        return 0
    fi

    sleep 0.2
    #logger -p local0.info "[$tag:$LINENO] [$iface] macctrl 0x00010e13"
    mlanutl "$iface" macctrl 0x00010e13 > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] macctrl failed"

    sleep 0.2
    #logger -p local0.info "[$tag:$LINENO] [$iface] httxcfg 0x00000063"
    mlanutl "$iface" httxcfg 0x00000063 > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] httxcfg failed"

    sleep 0.2
    #logger -p local0.info "[$tag:$LINENO] [$iface] htcapinfo 0x05c20000"
    mlanutl "$iface" htcapinfo 0x05c20000 > /dev/null 2>&1 || logger -p local0.err "[$tag:$LINENO] [$iface] htcapinfo failed"

    logger -p local0.info "[$tag:$LINENO] [$iface] macctrl: 0x00010e13, httxcfg: 0x00000063, htcapinfo: 0x05c20000"

    # Re-apply persisted radio mode/bw (위 htcapinfo 기본값을 의도적으로 덮어씀).
    # 함수는 부팅 보호를 위해 항상 0을 반환하고 실패는 내부에서 logger로 남긴다.
    apply_radio_mode_bw "$iface"

    # 안테나 경로(FW Tx/Rx path)는 rate/MCS보다 근본이라 먼저 적용한다. opt-in이며
    # 꺼져 있으면 FW/보드 기본 경로를 그대로 둔다. global.ANT_TYPE(GPIO mux)과는 별개다.
    wifi_fw_apply_antcfg "$WIFI_INIT_CONF_JSON" "$iface" || return 1

    # 광고 NSS intent(user_htstream)는 antcfgnss 로 건다(driver#41 — RF_ANTENNA 미발행,
    # 물리 불변). antcfg SET 은 i.MX93 드라이버 f0e2118 부터 intent 를 바꾸지 않지만(wlan-driver-v2#133)
    # 순서는 그대로 antcfg 다음이다.
    wifi_fw_apply_antcfgnss "$WIFI_INIT_CONF_JSON" "$iface" || return 1

    # rate는 association 전에만 설정 가능하며 partial/default 혼합을 금지한다.
    wifi_fw_apply_rate "$WIFI_INIT_CONF_JSON" "$iface"

    # MCS는 SET 성공 코드만 믿지 않고 GET(mcstiercfg + mlan0 11axcfg)을 확인한다.
    # HT/VHT까지 불일치하면 supplicant 시작을 막는다. association 전 HE만 0x0000으로
    # 보이면 pending으로 defer하고 wifi_event가 연결 후 검증/1회 제한 복구한다.
    wifi_fw_apply_mcs_verified "$WIFI_INIT_CONF_JSON" "$iface"
}
