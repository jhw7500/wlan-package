#!/bin/bash

tag=$(basename "$0")
key=LOG

LOGGER_COMMAND_LIB="${WIFI_LOGGER_COMMAND_LIB:-/usr/local/scripts/wifi_logger_command_lib.sh}"
if [ ! -r "$LOGGER_COMMAND_LIB" ]; then
    LOGGER_COMMAND_LIB="$(dirname "$0")/wifi_logger_command_lib.sh"
fi
# shellcheck source=wifi_logger_command_lib.sh
. "$LOGGER_COMMAND_LIB"

IFACE="${1:-}"
if [ -z "$IFACE" ]; then
    echo "usage: $0 <iface>" >&2
    logger -p local0.err "[$tag:$LINENO] usage: $0 <iface>"
    exit 2
fi
MODULE_NAME="moal"

WIFI_INIT_CONF_JSON="/usr/local/etc/wifi_init_conf.json"

# Defaults
MOD_PARA="cts/wifi_mod_para.conf"
MAX_UNSTABLE_DURATION=10
LIMIT_CNT=5
MAX_REBOOT_COUNT=3
REBOOT_COOLDOWN_SEC=300
MIN_UPTIME_SEC=120
FAULT_REASSOC_CNT=2
FAULT_RESTART_CNT=4
FAULT_REBOOT_CNT=6
RECONFIGURE_GRACE_SEC=20
HANDSHAKE_STALL_SEC=30
TX_STALL_RECONNECT=false
TX_STALL_CHECKED=true

# Load from JSON config
if [ -f "$WIFI_INIT_CONF_JSON" ] && command -v jq >/dev/null 2>&1; then
    MOD_PARA=$(jq -r '.global.MOD_PARA // "cts/wifi_mod_para.conf"' "$WIFI_INIT_CONF_JSON" 2>/dev/null) || MOD_PARA="cts/wifi_mod_para.conf"
    [ -n "$MOD_PARA" ] || MOD_PARA="cts/wifi_mod_para.conf"
    LIMIT_CNT=$(jq -r ".${IFACE}.checker.LIMIT_CNT // 3" "$WIFI_INIT_CONF_JSON")
    MAX_UNSTABLE_DURATION=$(jq -r ".${IFACE}.checker.MAX_UNSTABLE_DURATION // 10" "$WIFI_INIT_CONF_JSON")
    MAX_REBOOT_COUNT=$(jq -r ".${IFACE}.checker.MAX_REBOOT_COUNT // 3" "$WIFI_INIT_CONF_JSON")
    REBOOT_COOLDOWN_SEC=$(jq -r ".${IFACE}.checker.REBOOT_COOLDOWN_SEC // 300" "$WIFI_INIT_CONF_JSON")
    MIN_UPTIME_SEC=$(jq -r ".${IFACE}.checker.MIN_UPTIME_SEC // 120" "$WIFI_INIT_CONF_JSON")
    FAULT_REASSOC_CNT=$(jq -r ".${IFACE}.checker.FAULT_REASSOC_CNT // 2" "$WIFI_INIT_CONF_JSON")
    FAULT_RESTART_CNT=$(jq -r ".${IFACE}.checker.FAULT_RESTART_CNT // 4" "$WIFI_INIT_CONF_JSON")
    FAULT_REBOOT_CNT=$(jq -r ".${IFACE}.checker.FAULT_REBOOT_CNT // 6" "$WIFI_INIT_CONF_JSON")
    RECONFIGURE_GRACE_SEC=$(jq -r ".${IFACE}.checker.RECONFIGURE_GRACE_SEC // 20" "$WIFI_INIT_CONF_JSON")
    # JSON true 일 때만 켠다. 판정은 링크 로거가 하므로 그쪽 설정이 꺼져 있는지도 본다
    # (해석 순서는 wifi_logger_link.py 의 tx_stall_enabled_from_conf 와 같다).
    TX_STALL_RECONNECT=$(jq -r ".${IFACE}.checker.TX_STALL_RECONNECT == true" "$WIFI_INIT_CONF_JSON")
    TX_STALL_CHECKED=$(jq -r ".${IFACE}.logger.enabled != false and
        ([.${IFACE}.logger.tx_stall_enabled, .logger.tx_stall_enabled] | map(values) | first) != false" "$WIFI_INIT_CONF_JSON")
fi

# 미연결 상태가 MAX_UNSTABLE_DURATION 이상 지속되면 한 번만 재연결을 요청한다.
# AP 부재만으로 supplicant 고장으로 판정하지 않으며 자체 스캔·재시도에 맡긴다.
# jq 실패(손상/빈 JSON 등)로 임계값이 빈 값/비숫자가 되면 즉시 재연결을
# 유발할 수 있으므로 기본값으로 복구한다.
[[ "$MAX_UNSTABLE_DURATION" =~ ^[0-9]+$ ]] || MAX_UNSTABLE_DURATION=10
[[ "$RECONFIGURE_GRACE_SEC" =~ ^[0-9]+$ ]] || RECONFIGURE_GRACE_SEC=20

UNSTABLE_START=0
REASSOC_DONE=0   # 한 unstable 윈도우 내 재연결 1회만 발화하도록 가드
HANDSHAKE_STATE=""
HANDSHAKE_START=0
HANDSHAKE_LAST_RETRY=0
ERR_CNT=0
FAULT_CNT=0
STATE=""
PRE_STATE=""
BUS_LINK=""
REBOOT_F=0
BGSCAN_GUARD_TS=0   # bgscan 가드 최종 점검 시각(300s 주기, mlan0/mlan1)

cleanup() {
    logger -p local0.info "[$tag:$LINENO] [$IFACE] stop"
    exit 0
}
trap cleanup INT TERM

LOG_DIR="/var/log/cantops/err"

mkdir -p "$LOG_DIR"

logger -p local0.info "[$tag:$LINENO] [$IFACE] start"

if [[ "$IFACE" != "mlan0" && "$IFACE" != "mlan1" && "$IFACE" != "eth0" ]]; then
    logger -p local0.emerg "[$tag:$LINENO] [$IFACE] interface is wrong!!"
    exit 0
elif [ "$IFACE" == "mlan0" ]; then
    BUS_LINK="/sys/bus/sdio/devices/mmc2:0001:1"  # i.MX93(SDIO) 전용(#551)
elif [ "$IFACE" == "mlan1" ]; then
    BUS_LINK="/sys/bus/sdio/devices/mmc2:0001:2"
fi

# reconfigure(런타임 conf 재로드)는 재연결(disconnect→reconnect)을 유발한다. 이 정당한
# 과도기를 unstable 사다리가 끊지 않도록, reconfigure 트리거가 직전에 이 flag를 touch하고
# checker는 flag mtime이 TTL(RECONFIGURE_GRACE_SEC) 내면 사다리를 억제한다.
RECONFIGURE_GRACE_FLAG="/run/wifi/${IFACE}.reconfigure-grace"
reconfigure_grace_active() {
    # now 를 인자로 받으면 호출자의 루프 타임스탬프를 재사용(매 틱 date fork 회피); 없으면 자체 조회.
    [ -f "$RECONFIGURE_GRACE_FLAG" ] || return 1
    local mt now
    mt=$(stat -c %Y "$RECONFIGURE_GRACE_FLAG" 2>/dev/null) || return 1
    now="${1:-$(date +%s)}"
    (( now - mt >= 0 && now - mt < RECONFIGURE_GRACE_SEC ))
}

# 송신 멈춤 복구(#631, <iface>.checker.TX_STALL_RECONNECT). 링크 로거가 판정이 서 있는 동안
# TX_STALL_STATE 에 근거를 새로 쓰고(10초 창마다), 여기서는 그 파일을 보고 재연결만 한다. 재부팅은
# 하지 않는다. 재연결이 통하면 로거가 기준을 다시 잡으며 파일을 지운다.
TX_STALL_STATE="/run/wifi/${IFACE}.tx-stall"
# 재연결한 시각(uptime 초)을 한 줄에 하나씩. checker 가 다시 떠도 상한이 이어지게 파일에 둔다.
TX_STALL_HISTORY="/run/wifi/${IFACE}.tx-stall-reconnects"
TX_STALL_FRESH_SEC=30        # 이보다 오래된 근거는 쓰지 않는다(로거가 멈췄거나 통신이 없다)
TX_STALL_RETRY_SEC=30        # 재연결 뒤 이만큼 더 멈춰 있어야 다시 재연결한다
TX_STALL_MAX_PER_HOUR=3
TX_STALL_NOTED=""
TX_STALL_BUSY="reconnect skipped: another connect, scan or setting change is running"

# 재연결하지 않는 이유는 판정이 풀릴 때까지 한 번만 남긴다.
tx_stall_note() {
    [ "$TX_STALL_NOTED" != "$1" ] || return 0
    TX_STALL_NOTED=$1
    logger -p local0.warning "[$tag:$LINENO] [$IFACE] TX_STALL $1"
}

# 인자의 시각들과 함께 TX_STALL_HISTORY 를 새로 쓴다.
tx_stall_save_history() {
    if [ "$#" -gt 0 ]; then printf '%s\n' "$@"; fi > "$TX_STALL_HISTORY.tmp" \
        && mv -f "$TX_STALL_HISTORY.tmp" "$TX_STALL_HISTORY"
}

# wifi_roam 이 로밍 조건을 켜 둔 동안인지. lease 형식과 판정은 roam_state.py 의 lease_active 와 같다.
roam_condition_active() {
    local on="" pid="" start="" stat
    read -r on pid start 2>/dev/null < "/run/wifi/roam_condition_${IFACE}"
    [ "$on" = 1 ] && [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    stat=$(cat "/proc/$pid/stat" 2>/dev/null) || return 1
    # shellcheck disable=SC2086  # 필드로 나눈다. comm 에는 공백과 ')' 가 들 수 있어 마지막 ')' 뒤부터 센다.
    set -- ${stat##*) }
    [ "${20:-}" = "$start" ]
}

tx_stall_recover() {
    local uptime key value rc result ts status last=0
    local up="" bssid="" handed="" sent="" failed="" seconds="" signal=""
    local -a recent=()
    [ "$TX_STALL_RECONNECT" = true ] || return 0
    if [ ! -f "$TX_STALL_STATE" ]; then
        TX_STALL_NOTED=""
        return 0
    fi
    while IFS='=' read -r key value; do
        case "$key" in
            up) up=$value ;;
            bssid) bssid=$value ;;
            handed) handed=$value ;;
            sent) sent=$value ;;
            failed) failed=$value ;;
            seconds) seconds=$value ;;
            signal) signal=$value ;;
        esac
    done 2>/dev/null < "$TX_STALL_STATE"
    [[ "$up" =~ ^[0-9]+$ && -n "$bssid" ]] || return 0
    read -r uptime _ < /proc/uptime
    uptime=${uptime%%.*}
    (( uptime - up <= TX_STALL_FRESH_SEC )) || return 0
    if [ -f "$TX_STALL_HISTORY" ]; then
        while read -r ts; do
            [[ "$ts" =~ ^[0-9]+$ ]] || continue
            last=$ts
            (( uptime - ts >= 3600 )) || recent+=("$ts")
        done < "$TX_STALL_HISTORY"
    fi
    (( last == 0 || up - last >= TX_STALL_RETRY_SEC )) || return 0
    if roam_condition_active; then
        tx_stall_note "reconnect skipped: roam condition active"
        return 0
    fi
    if reconfigure_grace_active; then
        tx_stall_note "reconnect skipped: reconfigure in progress"
        return 0
    fi
    if (( ${#recent[@]} >= TX_STALL_MAX_PER_HOUR )); then
        tx_stall_note "persists: $TX_STALL_MAX_PER_HOUR reconnect attempts within an hour, limit reached"
        return 0
    fi
    # 근거를 쓴 뒤에 다른 AP 로 옮겼으면 그 근거는 지금 연결의 것이 아니다.
    status=$(wpa_cli -i "$IFACE" status 2>/dev/null)
    grep -qx "wpa_state=COMPLETED" <<< "$status" && grep -qix "bssid=$bssid" <<< "$status" || return 0
    # 로밍·스캔이 잠금을 쥐고 있으면 물러난다. 기다렸다가 재연결하면 방금 맺은 연결을 끊게 되므로
    # 아래 connect 도 잠금을 기다리지 않게 부른다(설정 파일 잠금까지, 잡혀 있으면 6).
    if ! flock -n "/run/wifi/${IFACE}.scan-transition.lock" true 2>/dev/null; then
        tx_stall_note "$TX_STALL_BUSY"
        return 0
    fi
    # 재연결 도중 checker 가 죽어도 상한에 들어가도록 먼저 적는다.
    tx_stall_save_history "${recent[@]}" "$uptime" || return 0
    WIFI_SCAN_TRANSITION_LOCK_TIMEOUT=0 WIFI_CONNECT_ORIGIN=checker wifi "$IFACE" connect >/dev/null 2>&1
    rc=$?
    if [ "$rc" -eq 6 ]; then
        # 설정·연결을 바꾸는 다른 작업이 진행 중이라 아무것도 하지 않았다. 세지 않고 다음 주기에 다시 본다.
        tx_stall_save_history "${recent[@]}"
        tx_stall_note "$TX_STALL_BUSY"
        return 0
    fi
    result=failed
    [ "$rc" -ne 0 ] || result="done"
    read -r uptime _ < /proc/uptime
    tx_stall_save_history "${recent[@]}" "${uptime%%.*}"
    logger -p local0.warning "[$tag:$LINENO] [$IFACE] TX_STALL reconnect $((${#recent[@]} + 1))/$TX_STALL_MAX_PER_HOUR $result (rc=$rc): handed=+$handed sent=+$sent failed=+$failed in ${seconds}s signal=$signal"
}

if [ "$TX_STALL_RECONNECT" = true ] && [ "$TX_STALL_CHECKED" = false ]; then
    logger -p local0.warning "[$tag:$LINENO] [$IFACE] TX_STALL_RECONNECT is on but the link logger does not check for TX_STALL (logger.enabled, logger.tx_stall_enabled)"
fi

# operstate 를 그대로 돌려준다: up / down / dormant / lowerlayerdown /
# notpresent / unknown. 예전에는 wpa_state 나 COMPLETED/DISCONNECTED 를
# 돌려줬고(위 주석) 호출부 비교문에 그 문자열이 남아 있었다.
get_state() {
    cat /sys/class/net/"$IFACE"/operstate
}

is_wpa_active() {
    systemctl is-active --quiet "wpa_supplicant@${IFACE}.service"
}

is_wpa_completed() {
    local s
    s=$(wpa_cli -i "$IFACE" status 2>/dev/null | grep "^wpa_state=" | cut -d= -f2)
    [[ "$s" == "COMPLETED" ]]
}

# 능동 연결 진행 상태를 반환한다. 상태가 바뀌면 진행 중으로 보고 stall 타이머를
# 다시 시작한다. SCANNING/DISCONNECTED 등은 진행으로 보지 않는다.
wpa_handshake_state() {
    local s
    s=$(wpa_cli -i "$IFACE" status 2>/dev/null | grep "^wpa_state=" | cut -d= -f2)
    case "$s" in
        AUTHENTICATING|ASSOCIATING|ASSOCIATED|4WAY_HANDSHAKE|GROUP_HANDSHAKE)
            printf '%s\n' "$s"; return 0 ;;
        *) return 1 ;;
    esac
}

# 이 인터페이스의 MAC 이 없으면 참이다. LOST 에 로그에 남길 이유를 둔다.
# 첫째 MAC 이 시작하지 못하면 둘째 MAC 이 mlan0 이름을 받는다(#652). 인터페이스가 있어도 통신이 되지
# 않으므로 없는 것과 같게 본다. 둘째 MAC 으로 연결돼 있으면 한 번 알리고 그대로 둔다.
# SDIO 기능 번호(:2)로 가린다. 장치 경로를 읽지 못하거나 모르는 모양이면 둘째로 보지 않는다.
# 연결은 wlan_link_lib.sh 의 wlan_is_connected 와 같은 순서로 본다. supplicant 가 답하지 않아도
# station 항목이 있으면 연결돼 있는 것이다.
LOST=""
LOST_FIRST_MAC="is the second MAC, the first MAC did not start"
SECOND_MAC_NOTED=0
mac_lost() {
    if [ ! -d "/sys/class/net/$IFACE" ]; then
        LOST="is not exist becase F/W dump..."
        return 0
    fi
    [ "$IFACE" = mlan0 ] || return 1
    [[ "$(readlink "/sys/class/net/$IFACE/device")" =~ /mmc[0-9]+:[0-9a-f]+:2$ ]] || return 1
    if ! is_wpa_completed && ! check_station_dump; then
        LOST=$LOST_FIRST_MAC
        return 0
    fi
    if (( SECOND_MAC_NOTED == 0 )); then
        logger -p local0.err "[$tag:$LINENO] [$IFACE] $LOST_FIRST_MAC (connected, left as it is)"
        SECOND_MAC_NOTED=1
    fi
    return 1
}

# Check if station dump works (returns 0=ok, 1=fault)
# rc 가 아니라 출력으로 판정한다. nl80211 DUMP 계열은 드라이버 에러를
# NLMSG_ERROR 가 아니라 NLMSG_DONE 페이로드로 돌려주고, iw/libnl 의 finish
# 핸들러가 이를 정상 종료로 덮어써 exit 0 이 된다(대조: dump 계열 rc=0,
# doit 계열 `iw <if> info` rc=237). 드라이버가 wedge 되어 모든 IOCTL 이
# 거부되는 동안에도 rc 는 0 이라 FAULT_CNT 가 영원히 오르지 않았다.
check_station_dump() {
    [ -n "$(iw "$IFACE" station dump 2>/dev/null | sed -n 's/^Station .*/x/p' | head -1)" ]
}

# MFG 프로파일 판정 (SoT: mod_para.conf의 mfg_mode=). MFG FW에서는 scan/connect가
# 동작하지 않아 모든 헬스체크가 오판이 되므로 루프에서 감시를 보류하는 데 쓴다.
is_mfg_mode() {
    local m
    m=$(grep -m1 '^[[:space:]]*mfg_mode=' "/lib/firmware/$MOD_PARA" 2>/dev/null | sed 's/.*mfg_mode=//' | tr -d ' ')
    [ "${m:-0}" = "1" ]
}
MFG_IDLE_LOGGED=0

mac_contract_blocked() {
    local metadata active_state="" status="" key value marker=0
    [ -e /run/wifi/mac-contract-blocked ] && marker=1
    metadata=$(logger_run_bounded 2 systemctl show wifi_init.service -p ActiveState -p ExecMainStatus 2>/dev/null) || {
        [ "$marker" -eq 1 ]
        return
    }
    while IFS='=' read -r key value; do
        case "$key" in
            ActiveState) active_state=$value ;;
            ExecMainStatus) status=$value ;;
        esac
    done <<< "$metadata"
    [ "$status" = "78" ] && return 0
    if [ "$marker" -eq 1 ]; then
        [ "$active_state" = "failed" ] && [[ "$status" =~ ^[0-9]+$ ]] && [ "$status" -ne 0 ] && return 1
        return 0
    fi
    return 1
}

if [ "$IFACE" != "eth0" ]; then
    for i in {1..3}; do
        if lsmod |grep -q "^$MODULE_NAME"; then
            #logger -p local0.info "[$tag:$LINENO] [$IFACE] $MODULE_NAME is loading?"
            break
        fi
        sleep 5
    done
fi

while true; do
    #sleep 3
    # MFG 가드: mfg_mode=1이면 헬스체크/복구 사다리 전체를 보류하고 idle 대기.
    # exit하면 Restart=always(StartLimitIntervalSec=0)가 즉시 재스폰하므로
    # 스크립트 내부에서 대기한다. 모드 해제 시 다음 틱부터 정상 감시 재개.
    if [[ "$IFACE" != "eth0" ]] && is_mfg_mode; then
        if (( MFG_IDLE_LOGGED == 0 )); then
            logger -p local0.info "[$tag:$LINENO] [$IFACE] mfg_mode=1 -> checker idle (MFG profile)"
            MFG_IDLE_LOGGED=1
        fi
        ERR_CNT=0; FAULT_CNT=0; UNSTABLE_START=0; REASSOC_DONE=0; REBOOT_F=0
        HANDSHAKE_STATE=""; HANDSHAKE_START=0; HANDSHAKE_LAST_RETRY=0
        sleep 10
        continue
    fi
    MFG_IDLE_LOGGED=0
    # MAC 초기화 실패는 FW crash가 아니다. parent가 실패해도 독립 기동하는
    # checker가 장치 부재/미연결을 재부팅 사유로 누적하지 않도록 기다린다.
    if [[ "$IFACE" != "eth0" ]] && mac_contract_blocked; then
        ERR_CNT=0; FAULT_CNT=0; UNSTABLE_START=0; REASSOC_DONE=0; REBOOT_F=0
        HANDSHAKE_STATE=""; HANDSHAKE_START=0; HANDSHAKE_LAST_RETRY=0
        sleep 3
        continue
    fi
    if [[ "$IFACE" == "eth0" ]]; then
          #STATE=$(jq -r '.eth_stats.phy.link' "/var/log/cantops/json/eth0/link.json")
          STATE=$(cat /sys/class/net/eth0/operstate)
          if [[ "$STATE" == "up" && "$PRE_STATE" != "up" ]]; then
              logger -p local0.info "[$tag:$LINENO] [$IFACE] link change down -> up"
              #systemctl stop wifi_bridge@mlan0
              #sleep 0.5
              #systemctl start wifi_bridge@mlan0
              #ACTIVE_BRIDGE=$(systemctl list-units --type=service --state=running | grep -oE 'wifi_bridge@[^ ]+')
              #if [[ -n "$ACTIVE_BRIDGE" ]]; then
              #    logger -p local0.info "[$tag:$LINENO] [$IFACE] $ACTIVE_BRIDGE restart"
              #    touch /tmp/bridge_en
              #    systemctl restart $ACTIVE_BRIDGE
              #fi
          elif [[ "$STATE" == "down" && "$PRE_STATE" == "up" ]]; then
              logger -p local0.info "[$tag:$LINENO] [$IFACE] link change up -> down"
          fi
          PRE_STATE=$STATE
          sleep 1
          continue
    elif mac_lost; then
        HANDSHAKE_STATE=""; HANDSHAKE_START=0; HANDSHAKE_LAST_RETRY=0
        ((ERR_CNT++))
        logger -p local0.err "[$tag:$LINENO] [$IFACE] $LOST(ERR_CNT:$ERR_CNT)"
        if [ "$ERR_CNT" -gt "$LIMIT_CNT" ]; then
            TIMESTAMP=$(date +"%Y%m%d_%H%M%S")
            LOG_FILE="$LOG_DIR/module_${TIMESTAMP}.log"
            if [ "$LOST" = "$LOST_FIRST_MAC" ]; then
                CAUSE="first_mac_down"
            elif [ -n "$BUS_LINK" ] && [ ! -d "$BUS_LINK" ]; then
                CAUSE="link"
            else
                CAUSE="fw_crash"
            fi
            logger -p local0.emerg "[$tag:$LINENO] [$IFACE] Requesting reboot via policy: $CAUSE error ($ERR_CNT > $LIMIT_CNT)"
            print red "Requesting reboot via policy: $CAUSE error ($ERR_CNT > $LIMIT_CNT)"
            #logger -p local0.info "[$tag:$LINENO] [$IFACE] dmesg |tail -1000 > $LOG_FILE"
            #dmesg |tail -1000 > "$LOG_FILE"
            #LOG_FILE="$LOG_DIR/${TIMESTAMP}_jo.log"
            logger -p local0.info "[$tag:$LINENO] [$IFACE] saving kernel logs to '$LOG_FILE'"
            #journalctl -k --since "1 min ago" > "$LOG_FILE"
            dmesg > $LOG_FILE
            logger_run_bounded 10 /usr/local/scripts/journald_snapshot.sh >/dev/null 2>&1 || true
            logger_run_bounded 2 sync >/dev/null 2>&1 || true
            REBOOT_F=1
        fi
    else
        ERR_CNT=0
        if ! is_wpa_active; then
            UNSTABLE_START=0
            REASSOC_DONE=0
            FAULT_CNT=0
            HANDSHAKE_STATE=""; HANDSHAKE_START=0; HANDSHAKE_LAST_RETRY=0
            sleep 3
            continue
        fi

        STATE=$(get_state)
        TIMESTAMP=$(date +%s)

        # bgscan 가드(경고-only, 300s 주기, mlan0/mlan1): built-in bgscan은 package
        # wifi_bgscan과 별도 scan/roam 스케줄을 만들어 어느 owner에서도 지원하지 않는다.
        # 전 network id 순회(모드A extra 블록 포함). 한계: 전역 `wpa_cli set bgscan`은 ctrl
        # 조회 불가(hostap 2.10 전역 getter 없음) → wpa.log의 모듈 초기화 로그로 보조 탐지.
        # DBDC 재평가 완료(2026-08-07): checker@mlan1 인스턴스도 자기 iface conf/wpa.log를
        # 검사한다(conf·로그 경로는 $IFACE 파생). mlan0 단독 출하에선 checker@mlan1 비활성.
        if [[ "$IFACE" == "mlan0" || "$IFACE" == "mlan1" ]] && (( TIMESTAMP - BGSCAN_GUARD_TS >= 300 )); then
            BGSCAN_GUARD_TS=$TIMESTAMP
            while read -r _nid _; do
                [[ "$_nid" =~ ^[0-9]+$ ]] || continue
                _bg=$(wpa_cli -i "$IFACE" get_network "$_nid" bgscan 2>/dev/null)
                if [[ -n "$_bg" && "$_bg" != "FAIL" && "$_bg" != '""' ]]; then
                    logger -p local0.warning "[$tag:$LINENO] [$IFACE] network $_nid has unsupported built-in bgscan=$_bg - remove it; package wifi_bgscan owns periodic scan scheduling"
                fi
            done < <(wpa_cli -i "$IFACE" list_networks 2>/dev/null | tail -n +2)
            # 보조 탐지는 현재 supplicant 실행(InvocationID)의 journal 로 한정 —
            # wpa.log 는 회전 전까지 누적이라 구 릴리스가 남긴 'Initialized module'
            # 라인이 conf 정리(postinst) 후에도 300s 마다 오경고를 만든다(#159 리뷰).
            # 업그레이드 후 재시작 전의 supplicant 는 메모리에 bgscan 모듈이 살아
            # 있으므로 현재 실행 journal 에 그 라인이 있고, 여전히 경고된다(정당).
            _inv=$(systemctl show -p InvocationID --value "wpa_supplicant@${IFACE}" 2>/dev/null)
            if [[ -n "$_inv" ]] && journalctl -q _SYSTEMD_INVOCATION_ID="$_inv" 2>/dev/null | grep -q "bgscan: Initialized module"; then
                logger -p local0.warning "[$tag:$LINENO] [$IFACE] journal: unsupported built-in bgscan module initialized - runtime global 'set bgscan' suspected (ctrl-undetectable)"
            fi
            unset _inv
        fi

        # operstate 값으로 판정한다. "DISCONNECTED"/"SCANNING" 은 get_state 가
        # wpa_state 를 돌려주던 시절의 잔재라 절대 매치되지 않았다. unknown 은
        # 연결 여부를 알 수 없다는 뜻이므로 종전대로 개입하지 않는다(정상 연결
        # 중에 reassociate 로 끊는 것을 피한다).
        if [[ "$STATE" == "down" || "$STATE" == "dormant" || \
              "$STATE" == "lowerlayerdown" || "$STATE" == "notpresent" ]]; then
            FAULT_CNT=0
            if reconfigure_grace_active "$TIMESTAMP"; then
                # reconfigure 재연결 과도기 — 정당한 재연결을 끊지 않도록 타이머 억제
                UNSTABLE_START=0
                REASSOC_DONE=0
                HANDSHAKE_STATE=""; HANDSHAKE_START=0; HANDSHAKE_LAST_RETRY=0
            else
                if [[ $UNSTABLE_START -eq 0 ]]; then
                    UNSTABLE_START=$TIMESTAMP
                    REASSOC_DONE=0
                fi

                DURATION=$((TIMESTAMP - UNSTABLE_START))

                # 같은 handshake 상태가 30초 넘게 멈춘 경우에만 재연결을
                # 주기적으로 요청한다. AP 부재(SCANNING/DISCONNECTED)는 기존처럼
                # 한 번만 요청하고 supplicant 자체 스캔에 맡긴다.
                CAN_REASSOC=1
                RECONNECT_REASON="no progress"
                if CURRENT_HANDSHAKE=$(wpa_handshake_state); then
                    CAN_REASSOC=0
                    if [ "$CURRENT_HANDSHAKE" != "$HANDSHAKE_STATE" ]; then
                        HANDSHAKE_STATE=$CURRENT_HANDSHAKE
                        HANDSHAKE_START=$TIMESTAMP
                    elif (( TIMESTAMP - HANDSHAKE_START >= HANDSHAKE_STALL_SEC )) \
                         && (( TIMESTAMP - HANDSHAKE_LAST_RETRY >= HANDSHAKE_STALL_SEC )); then
                        CAN_REASSOC=1
                        REASSOC_DONE=0
                        HANDSHAKE_LAST_RETRY=$TIMESTAMP
                        RECONNECT_REASON="handshake stalled state=$CURRENT_HANDSHAKE"
                    fi
                else
                    HANDSHAKE_STATE=""; HANDSHAKE_START=0; HANDSHAKE_LAST_RETRY=0
                fi
                if (( CAN_REASSOC == 1 )) \
                   && (( DURATION >= MAX_UNSTABLE_DURATION )) \
                   && (( REASSOC_DONE == 0 )); then
                    # 공용 transition lock과 fresh association proof를
                    # 소유하는 wifi connect로 owner-neutral reassociate를 요청한다.
                    logger -p local0.warning "[$tag:$LINENO] [$IFACE] serialized reconnect (disconnected ${DURATION}s >= ${MAX_UNSTABLE_DURATION}s, $RECONNECT_REASON)"
                    WIFI_CONNECT_ORIGIN=checker wifi "$IFACE" connect >/dev/null 2>&1
                    REASSOC_DONE=1
                fi
            fi
        else
            UNSTABLE_START=0
            REASSOC_DONE=0
            HANDSHAKE_STATE=""; HANDSHAKE_START=0; HANDSHAKE_LAST_RETRY=0
            # 연결완료(operstate up) — 단 grace 윈도(TTL) 안에서는 carrier 가 잠깐 up 으로 튀어도
            # flag 를 지우지 않는다. reconfigure 재연결 중 up→down 토글로 grace 가 조기 해제되어
            # 사다리가 false-trigger 되는 것을 막고, TTL 자연 만료에 해제를 위임한다.
            if ! reconfigure_grace_active "$TIMESTAMP"; then
                rm -f "$RECONFIGURE_GRACE_FLAG" 2>/dev/null || true
            fi

            # Station dump fault detection (only when wpa_state=COMPLETED)
            if is_wpa_completed && ! check_station_dump; then
                ((FAULT_CNT++))
                logger -p local0.err "[$tag:$LINENO] [$IFACE] station dump EFAULT (FAULT_CNT=$FAULT_CNT)"

                if (( FAULT_CNT >= FAULT_REBOOT_CNT )); then
                    logger -p local0.emerg "[$tag:$LINENO] [$IFACE] station dump fault persistent ($FAULT_CNT >= $FAULT_REBOOT_CNT), requesting reboot"
                    CAUSE="station_dump_fault"
                    REBOOT_F=1
                    FAULT_CNT=0
                elif (( FAULT_CNT >= FAULT_RESTART_CNT )); then
                    logger -p local0.err "[$tag:$LINENO] [$IFACE] station dump fault ($FAULT_CNT >= $FAULT_RESTART_CNT), restarting wpa_supplicant"
                    wifi "$IFACE" restart
                elif (( FAULT_CNT >= FAULT_REASSOC_CNT )); then
                    logger -p local0.warning "[$tag:$LINENO] [$IFACE] station dump fault ($FAULT_CNT >= $FAULT_REASSOC_CNT), serialized reconnect"
                    WIFI_CONNECT_ORIGIN=checker wifi "$IFACE" connect >/dev/null 2>&1
                fi
            else
                FAULT_CNT=0
                tx_stall_recover
            fi
        fi
    fi

    sleep 5

    if (( REBOOT_F == 1 )) && ! mac_contract_blocked; then
        reason=${CAUSE:-unknown}
        now=$(date +"%Y-%m-%d %H:%M:%S")
        reboot_at=$(date -d "+${REBOOT_COOLDOWN_SEC} seconds" +"%Y-%m-%d %H:%M:%S")
        logger -p local0.emerg "[$tag:$LINENO] [$IFACE] Requesting reboot via policy (cause=$reason, attempts<=${MAX_REBOOT_COUNT}, cooldown=${REBOOT_COOLDOWN_SEC}s, now=$now, reboot_at=$reboot_at)"
        logger_run_bounded 2 sync >/dev/null 2>&1 || true
        ERR_CNT=0
        REBOOT_F=0
        MAX_REBOOT_COUNT="$MAX_REBOOT_COUNT" REBOOT_COOLDOWN_SEC="$REBOOT_COOLDOWN_SEC" MIN_UPTIME_SEC="$MIN_UPTIME_SEC" \
          /usr/local/scripts/wlan_reboot_policy.sh \
            --source wifi_checker \
            --iface "$IFACE" \
            --reason "wifi_checker fatal: $reason"
        rc=$?
        # `if ! cmd; then rc=$?`는 부정된 상태(항상 0)를 캡처하므로 직접 $?를 받는다
        # — 정책의 실제 거부 코드(10/11/12)가 로그에 남아야 진단 가능.
        if [ "$rc" -ne 0 ]; then
          logger -p local0.warning "[$tag:$LINENO] [$IFACE] Reboot refused by policy (rc=$rc)"
          # rc=11(loop) 은 쿨다운보다 길게 물러난다. 정책은 거부하기 전에
          # state 를 먼저 쓰므로(wlan_reboot_policy.sh), 쿨다운보다 짧은 주기로
          # 재요청하면 last_ts 가 계속 밀려 count 가 영구히 래칫된다.
          if [ "$rc" -eq 11 ]; then sleep $((REBOOT_COOLDOWN_SEC + 30)); else sleep 60; fi
        fi
    fi
done
