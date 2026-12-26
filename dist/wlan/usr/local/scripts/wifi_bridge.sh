#!/bin/bash
set -euo pipefail

tag=$(basename "$0")
IFACE=$1
# TODO: Read wired interface from config.json instead of hardcoding eth0
WIRED_IF="eth0"

OPT_DIR="/usr/local/wlan-bridge/scripts"
CONF_JSON="/usr/local/etc/wifi_init_conf.json"

# wifi_init_conf.json에서 wbridge 기본값 로드
# 우선순위: wifi_init_conf.json (SSoT) > /etc/default/wbridge (fallback) > 스크립트 기본값
# JSON이 정상 파싱되면 JSON 값을 최종값으로 사용한다. JSON이 없거나 파싱 실패 시
# systemd EnvironmentFile로 이미 로드된 /etc/default/wbridge 값이 그대로 폴백으로 유지된다.
_load_wbridge_json_defaults() {
    command -v jq >/dev/null 2>&1 && [ -f "$CONF_JSON" ] || return 0
    # JSON 파싱 검증 — 실패 시 env 파일 값을 fallback으로 유지
    if ! jq -e . "$CONF_JSON" >/dev/null 2>&1; then
        logger -p local0.warn "[$tag:$LINENO] JSON parse failed ($CONF_JSON), falling back to /etc/default/wbridge values"
        return 0
    fi
    local key val
    while IFS='=' read -r key val; do
        [ -n "$key" ] || continue
        # JSON이 SSoT — env 파일 값을 덮어씀
        export "$key=$val"
    done < <(jq -r '
        (.wbridge |
        "WBRIDGE_ENABLED=\(if .enabled then 1 else 0 end)",
        "WBRIDGE_OPTIMIZE=\(if .optimize.enabled then 1 else 0 end)",
        "WBRIDGE_MODE=\(.optimize.mode // "normal")",
        "WBRIDGE_ENGINE=\(.engine // "pcap")",
        "WBRIDGE_IRQ_AFFINITY=\(.optimize.irq_affinity // "auto")",
        "WBRIDGE_MODE_FORCE=\(if .thermal.mode_force then 1 else 0 end)",
        "WBRIDGE_LINK_GUARD=\(if .link_guard.enabled then 1 else 0 end)",
        "WBRIDGE_LINK_DOWN_DEBOUNCE_SEC=\(.link_guard.link_down_debounce_sec // 2)",
        "WBRIDGE_LINK_UP_STABLE_SEC=\(.link_guard.link_up_stable_sec // 2)",
        "WBRIDGE_LINK_IDLE_POLL_SEC=\(.link_guard.link_idle_poll_sec // 2)",
        "WBRIDGE_WAIT_READY_TIMEOUT_SEC=\(.link_guard.wait_ready_timeout_sec // 20)",
        "WBRIDGE_WLAN_ROAM_GRACE_SEC=\(.link_guard.wlan_roam_grace_sec // 15)",
        "WBRIDGE_WLAN_DOWN_RESTART=\(if .link_guard.wlan_down_restart then 1 else 0 end)",
        "WBRIDGE_PROFILE_VERSION=\(.optimize.profile_version // 1)",
        "WBRIDGE_WLAN_TXQUEUELEN=\(.optimize.wlan_txqueuelen // 256)")
    ' "$CONF_JSON" 2>/dev/null)
}
_load_wbridge_json_defaults

if [ "${WBRIDGE_ENABLED:-1}" -eq 0 ]; then
    logger -p local0.info "[$tag:$LINENO] [$IFACE] wbridge disabled (WBRIDGE_ENABLED=0)"
    exit 0
fi

if [[ "$IFACE" != "mlan0" ]]; then
    exit 0
fi
# 최적화 활성화 여부 (1: 활성화, 0: 비활성화)
# 환경 변수 WBRIDGE_OPTIMIZE가 설정되어 있으면 그 값을 따름
USE_OPTIMIZATION=${WBRIDGE_OPTIMIZE:-0}
WBRIDGE_ENGINE=${WBRIDGE_ENGINE:-pcap}

REQUESTED_MODE=${WBRIDGE_MODE:-normal}
THERMAL_STATE=${WBRIDGE_THERMAL_STATE:-ok}
PROFILE_VERSION=${WBRIDGE_PROFILE_VERSION:-1}
WLAN_TXQUEUELEN=${WBRIDGE_WLAN_TXQUEUELEN:-256}
MODE_FORCE=${WBRIDGE_MODE_FORCE:-0}
LINK_GUARD=${WBRIDGE_LINK_GUARD:-1}
LINK_DOWN_DEBOUNCE_SEC=${WBRIDGE_LINK_DOWN_DEBOUNCE_SEC:-2}
LINK_UP_STABLE_SEC=${WBRIDGE_LINK_UP_STABLE_SEC:-2}
LINK_IDLE_POLL_SEC=${WBRIDGE_LINK_IDLE_POLL_SEC:-2}
WAIT_READY_TIMEOUT_SEC=${WBRIDGE_WAIT_READY_TIMEOUT_SEC:-20}
WLAN_ROAM_GRACE_SEC=${WBRIDGE_WLAN_ROAM_GRACE_SEC:-15}
WLAN_DOWN_RESTART=${WBRIDGE_WLAN_DOWN_RESTART:-0}

sanitize_positive_int() {
    local value=${1:-}
    local fallback=${2:-1}
    if [[ "$value" =~ ^[0-9]+$ ]] && [ "$value" -gt 0 ]; then
        echo "$value"
        return
    fi
    echo "$fallback"
}

case "$USE_OPTIMIZATION" in
    0|1) ;;
    *)
        logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_OPTIMIZE='$USE_OPTIMIZATION', fallback to 0"
        USE_OPTIMIZATION=0
        ;;
esac

case "$REQUESTED_MODE" in
    latency|normal|eco|thermal) ;;
    *)
        logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_MODE='$REQUESTED_MODE', fallback to normal"
        REQUESTED_MODE="normal"
        ;;
esac

case "$THERMAL_STATE" in
    ok|warm|hot) ;;
    *)
        logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_THERMAL_STATE='$THERMAL_STATE', fallback to ok"
        THERMAL_STATE="ok"
        ;;
esac

case "$MODE_FORCE" in
    0|1) ;;
    *)
        logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_MODE_FORCE='$MODE_FORCE', fallback to 0"
        MODE_FORCE=0
        ;;
esac

case "$LINK_GUARD" in
    0|1) ;;
    *)
        logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_LINK_GUARD='$LINK_GUARD', fallback to 1"
        LINK_GUARD=1
        ;;
esac

LINK_DOWN_DEBOUNCE_SEC=$(sanitize_positive_int "$LINK_DOWN_DEBOUNCE_SEC" 2)
LINK_UP_STABLE_SEC=$(sanitize_positive_int "$LINK_UP_STABLE_SEC" 2)
LINK_IDLE_POLL_SEC=$(sanitize_positive_int "$LINK_IDLE_POLL_SEC" 2)
WAIT_READY_TIMEOUT_SEC=$(sanitize_positive_int "$WAIT_READY_TIMEOUT_SEC" 20)
WLAN_ROAM_GRACE_SEC=$(sanitize_positive_int "$WLAN_ROAM_GRACE_SEC" 15)

case "$WLAN_DOWN_RESTART" in
    0|1) ;;
    *)
        logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_WLAN_DOWN_RESTART='$WLAN_DOWN_RESTART', fallback to 0"
        WLAN_DOWN_RESTART=0
        ;;
esac

BRIDGE_PID=""

case "$WBRIDGE_ENGINE" in
    pcap|tpacket|moal) ;;
    *)
        logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_ENGINE='$WBRIDGE_ENGINE', fallback to pcap"
        WBRIDGE_ENGINE="pcap"
        ;;
esac

if ! [[ "$WLAN_TXQUEUELEN" =~ ^[1-9][0-9]*$ ]] || [ "${#WLAN_TXQUEUELEN}" -gt 5 ] || [ "$WLAN_TXQUEUELEN" -lt 64 ] || [ "$WLAN_TXQUEUELEN" -gt 10000 ]; then
    logger -p local0.warn "[$tag:$LINENO] [$IFACE] Invalid WBRIDGE_WLAN_TXQUEUELEN='$WLAN_TXQUEUELEN', fallback to 256"
    WLAN_TXQUEUELEN=256
fi

EFFECTIVE_MODE="$REQUESTED_MODE"
if [ "$MODE_FORCE" -ne 1 ]; then
    if [ "$THERMAL_STATE" = "hot" ]; then
        EFFECTIVE_MODE="thermal"
    elif [ "$THERMAL_STATE" = "warm" ] && [ "$REQUESTED_MODE" = "latency" ]; then
        EFFECTIVE_MODE="normal"
    fi
fi

WBRIDGE_MODE_REQUESTED="$REQUESTED_MODE"
WBRIDGE_PROFILE_EFFECTIVE="$EFFECTIVE_MODE"
WBRIDGE_THERMAL_STATE="$THERMAL_STATE"
WBRIDGE_PROFILE_VERSION="$PROFILE_VERSION"
WBRIDGE_MODE_FORCE="$MODE_FORCE"
WBRIDGE_LINK_GUARD="$LINK_GUARD"

if [ "$MODE_FORCE" -eq 1 ]; then
    logger -p local0.warn "[$tag:$LINENO] [$IFACE] WBRIDGE_MODE_FORCE=1 bypasses thermal clamp (requested=$REQUESTED_MODE, thermal=$THERMAL_STATE, effective=$EFFECTIVE_MODE)"
fi

logger -p local0.info "[$tag:$LINENO] [$IFACE] wbridge startup sequence initiated (opt=$USE_OPTIMIZATION, requested=$REQUESTED_MODE, effective=$EFFECTIVE_MODE, thermal=$THERMAL_STATE, force=$MODE_FORCE, profile_ver=$PROFILE_VERSION, link_guard=$LINK_GUARD, down_debounce=${LINK_DOWN_DEBOUNCE_SEC}s, up_stable=${LINK_UP_STABLE_SEC}s, roam_grace=${WLAN_ROAM_GRACE_SEC}s, wlan_down_restart=$WLAN_DOWN_RESTART)"

UDP_OPT_RESULT="not_requested"
IRQ_OPT_RESULT="not_requested"
TXQ_OPT_RESULT="not_requested"

if [[ "$IFACE" != "mlan0" && "$IFACE" != "mlan1" ]]; then
    logger -p local0.emerg "[$tag:$LINENO] [$IFACE] interface is wrong!!"
    exit 0
fi

wired_up() {
    ip link show "$WIRED_IF" | grep -q "state UP" || return 1
    cat /sys/class/net/"$WIRED_IF"/carrier 2>/dev/null | grep -q 1 || return 1
}

wireless_up() {
    ip link show "$IFACE" | grep -q "state UP" || return 1
    cat /sys/class/net/"$IFACE"/carrier 2>/dev/null | grep -q 1 || return 1
}

both_up() {
    wired_up || return 1
    wireless_up || return 1
}

# 경과 시간을 잴 때 쓴다. 벽시계는 시각 동기가 뒤로 옮길 수 있고, 그러면 그만큼 더 기다린다.
uptime_sec() {
    local up
    read -r up _ < /proc/uptime
    echo "${up%%.*}"
}

wait_for_link_ready() {
    local down_since=0
    local up_since=0
    local next_log_ts=0
    local now down_elapsed up_elapsed

    while true; do
        now=$(uptime_sec)

        if wired_up; then
            down_since=0
            if [ "$up_since" -eq 0 ]; then
                up_since=$now
            fi
            up_elapsed=$((now - up_since))
            if [ "$up_elapsed" -ge "$LINK_UP_STABLE_SEC" ]; then
                return 0
            fi
            sleep 1
            continue
        fi

        up_since=0
        if [ "$down_since" -eq 0 ]; then
            down_since=$now
            next_log_ts=$now
        fi
        down_elapsed=$((now - down_since))

        if [ "$down_elapsed" -ge "$WAIT_READY_TIMEOUT_SEC" ]; then
            return 1
        fi

        if [ "$down_elapsed" -ge "$LINK_DOWN_DEBOUNCE_SEC" ]; then
            if [ "$now" -ge "$next_log_ts" ]; then
                logger -p local0.info "[$tag:$LINENO] [$IFACE] Link incomplete for ${down_elapsed}s, waiting (${LINK_IDLE_POLL_SEC}s poll)"
                next_log_ts=$((now + LINK_IDLE_POLL_SEC))
            fi
            sleep "$LINK_IDLE_POLL_SEC"
        else
            sleep 1
        fi
    done
}

wait_for_links_or_timeout() {
    logger -p local0.info "[$tag:$LINENO] [$IFACE] Waiting for interfaces to be ready..."
    if wait_for_link_ready; then
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Links are stable for ${LINK_UP_STABLE_SEC}s"
        return 0
    fi
    logger -p local0.warn "[$tag:$LINENO] [$IFACE] Link ready timeout (${WAIT_READY_TIMEOUT_SEC}s), continuing without guard"
    return 1
}

# --- [ 시스템 최적화 단계 ] ---
if [ "$USE_OPTIMIZATION" -eq 1 ]; then
    if [ "$EFFECTIVE_MODE" = "thermal" ] && [ "$MODE_FORCE" -ne 1 ]; then
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Skip UDP optimization due to thermal effective profile"
        UDP_OPT_RESULT="skipped_thermal"
    elif [ -x "$OPT_DIR/optimize-for-udp.sh" ]; then
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Running UDP optimization..."
        if "$OPT_DIR/optimize-for-udp.sh" "$WIRED_IF" "$IFACE" > /dev/null 2>&1; then
            UDP_OPT_RESULT="applied"
        else
            UDP_OPT_RESULT="failed"
            logger -p local0.warn "[$tag:$LINENO] [$IFACE] Optimization script returned error"
        fi
    else
        UDP_OPT_RESULT="script_missing"
    fi

    # 2. IRQ Affinity 최적화 (모드별)
    if [ -x "$OPT_DIR/setup-irq-affinity.sh" ]; then
        IRQ_AFFINITY_POLICY=${WBRIDGE_IRQ_AFFINITY:-auto}
        # i.MX93(SDIO) 전용(#551). wlan-bridge setup-irq-affinity.sh 는 --bus-type 이 없으면
        # pcie 로 보므로 늘 sdio 를 넘긴다.
        BUS_TYPE=sdio
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Setting up IRQ affinity (effective mode: $EFFECTIVE_MODE, affinity: $IRQ_AFFINITY_POLICY, bus: $BUS_TYPE)..."
        if WBRIDGE_IRQ_AFFINITY="$IRQ_AFFINITY_POLICY" "$OPT_DIR/setup-irq-affinity.sh" --mode "$EFFECTIVE_MODE" --bus-type "$BUS_TYPE" "$WIRED_IF" "$IFACE" > /dev/null 2>&1; then
            IRQ_OPT_RESULT="applied"
        else
            IRQ_OPT_RESULT="failed"
            logger -p local0.warn "[$tag:$LINENO] [$IFACE] IRQ affinity script returned error"
        fi
    else
        IRQ_OPT_RESULT="script_missing"
    fi
else
    logger -p local0.info "[$tag:$LINENO] [$IFACE] System optimization skipped by user request"
    UDP_OPT_RESULT="skipped_by_user"
    IRQ_OPT_RESULT="skipped_by_user"
fi

# 3. moal STA 무선 송신 큐 길이 (UDP 최적화가 올린 값을 되돌려 놓는다)
if [ "$USE_OPTIMIZATION" -ne 1 ]; then
    TXQ_OPT_RESULT="skipped_by_user"
elif [ "$WBRIDGE_ENGINE" != "moal" ]; then
    TXQ_OPT_RESULT="skipped_not_moal"
elif [[ "$(iw dev "$IFACE" info 2>/dev/null)" != *"type managed"* ]]; then
    TXQ_OPT_RESULT="skipped_not_sta"
elif ip link set dev "$IFACE" txqueuelen "$WLAN_TXQUEUELEN" > /dev/null 2>&1; then
    TXQ_OPT_RESULT="applied"
    logger -p local0.info "[$tag:$LINENO] [$IFACE] Applied wlan txqueuelen=$WLAN_TXQUEUELEN"
else
    TXQ_OPT_RESULT="failed"
    logger -p local0.warn "[$tag:$LINENO] [$IFACE] Failed to set wlan txqueuelen=$WLAN_TXQUEUELEN (continuing)"
fi

# --- [ 브리지 실행 ] ---

# setup-irq-affinity.sh가 생성한 환경변수 파일 로드
# 모드별(latency/normal/thermal) wbridge 설정이 포함됨
WBRIDGE_ENV="/run/wbridge.env"
if [ "$USE_OPTIMIZATION" -eq 1 ] && [ "$IRQ_OPT_RESULT" = "applied" ] && [ -f "$WBRIDGE_ENV" ]; then
    # shellcheck source=/dev/null
    . "$WBRIDGE_ENV"
    logger -p local0.info "[$tag:$LINENO] [$IFACE] Loaded wbridge env from $WBRIDGE_ENV (req=${WBRIDGE_MODE_REQUESTED:-$REQUESTED_MODE}, eff=${WBRIDGE_PROFILE_EFFECTIVE:-$EFFECTIVE_MODE}, thermal=${WBRIDGE_THERMAL_STATE:-$THERMAL_STATE}, force=${WBRIDGE_MODE_FORCE:-$MODE_FORCE}, budget=$WBRIDGE_DISPATCH_BUDGET, immediate=$WBRIDGE_IMMEDIATE, timeout=$WBRIDGE_TIMEOUT_MS, rt=$WBRIDGE_RT_PRIORITY)"
elif [ -f "$WBRIDGE_ENV" ]; then
    if [ "$USE_OPTIMIZATION" -ne 1 ]; then
        rm -f "$WBRIDGE_ENV" 2>/dev/null || true
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Ignored and cleared stale $WBRIDGE_ENV because optimization is disabled"
    else
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Ignored $WBRIDGE_ENV because setup-irq-affinity was not applied in this run (result=$IRQ_OPT_RESULT)"
    fi
else
    logger -p local0.info "[$tag:$LINENO] [$IFACE] No $WBRIDGE_ENV found, using wbridge defaults"
fi

WBRIDGE_MODE_REQUESTED=${WBRIDGE_MODE_REQUESTED:-$REQUESTED_MODE}
WBRIDGE_PROFILE_EFFECTIVE=${WBRIDGE_PROFILE_EFFECTIVE:-$EFFECTIVE_MODE}
WBRIDGE_THERMAL_STATE=${WBRIDGE_THERMAL_STATE:-$THERMAL_STATE}
WBRIDGE_PROFILE_VERSION=${WBRIDGE_PROFILE_VERSION:-$PROFILE_VERSION}
WBRIDGE_MODE_FORCE=${WBRIDGE_MODE_FORCE:-$MODE_FORCE}

export WBRIDGE_PROFILE_VERSION WBRIDGE_MODE_REQUESTED WBRIDGE_PROFILE_EFFECTIVE WBRIDGE_THERMAL_STATE WBRIDGE_MODE_FORCE WBRIDGE_LINK_GUARD 2>/dev/null || true
export WBRIDGE_DISPATCH_BUDGET WBRIDGE_IMMEDIATE WBRIDGE_TIMEOUT_MS WBRIDGE_RT_PRIORITY WBRIDGE_PCAP_BUFFER WBRIDGE_TPACKET_RETIRE_TOV WBRIDGE_TPACKET_BLOCK_SIZE WBRIDGE_TPACKET_BLOCK_NR WBRIDGE_TPACKET_POLL_TIMEOUT_MS 2>/dev/null || true
# ethtool 지원여부 (apply.json 노출용)
export WBRIDGE_ETHTOOL_COALESCE_ETH WBRIDGE_ETHTOOL_COALESCE_WLAN \
       WBRIDGE_ETHTOOL_RING_ETH WBRIDGE_ETHTOOL_RING_WLAN \
       WBRIDGE_ETHTOOL_OFFLOAD_ETH WBRIDGE_ETHTOOL_OFFLOAD_WLAN \
       WBRIDGE_CPUFREQ_SUPPORTED 2>/dev/null || true

EFFECTIVE_SNAPSHOT="/run/wbridge.effective.json"
cat > "$EFFECTIVE_SNAPSHOT" <<EOF
{
  "profile_version": "${WBRIDGE_PROFILE_VERSION}",
  "mode_requested": "${WBRIDGE_MODE_REQUESTED}",
  "thermal_state": "${WBRIDGE_THERMAL_STATE}",
  "mode_force": "${WBRIDGE_MODE_FORCE}",
  "link_guard": "${LINK_GUARD}",
  "link_down_debounce_sec": "${LINK_DOWN_DEBOUNCE_SEC}",
  "link_up_stable_sec": "${LINK_UP_STABLE_SEC}",
  "link_idle_poll_sec": "${LINK_IDLE_POLL_SEC}",
  "wait_ready_timeout_sec": "${WAIT_READY_TIMEOUT_SEC}",
  "wlan_roam_grace_sec": "${WLAN_ROAM_GRACE_SEC}",
  "wlan_down_restart": "${WLAN_DOWN_RESTART}",
  "profile_effective": "${WBRIDGE_PROFILE_EFFECTIVE}",
  "dispatch_budget": "${WBRIDGE_DISPATCH_BUDGET:-}",
  "immediate": "${WBRIDGE_IMMEDIATE:-}",
  "timeout_ms": "${WBRIDGE_TIMEOUT_MS:-}",
  "rt_priority": "${WBRIDGE_RT_PRIORITY:-}",
  "pcap_buffer": "${WBRIDGE_PCAP_BUFFER:-}",
  "tpacket_retire_tov": "${WBRIDGE_TPACKET_RETIRE_TOV:-}"
}
EOF
logger -p local0.info "[$tag:$LINENO] [$IFACE] Wrote effective profile snapshot to $EFFECTIVE_SNAPSHOT"

APPLY_SNAPSHOT="/run/wbridge.apply.json"
write_apply_snapshot() {
cat > "$APPLY_SNAPSHOT" <<EOF
{
  "engine": "${WBRIDGE_ENGINE}",
  "optimize_enabled": "${USE_OPTIMIZATION}",
  "udp_optimization": "${UDP_OPT_RESULT}",
  "irq_optimization": "${IRQ_OPT_RESULT}",
  "wlan_txqueuelen": "${WLAN_TXQUEUELEN}",
  "wlan_txqueuelen_result": "${TXQ_OPT_RESULT}",
  "mode_requested": "${WBRIDGE_MODE_REQUESTED}",
  "mode_effective": "${WBRIDGE_PROFILE_EFFECTIVE}",
  "thermal_state": "${WBRIDGE_THERMAL_STATE}",
  "mode_force": "${WBRIDGE_MODE_FORCE}",
  "link_guard": "${LINK_GUARD}",
  "ethtool_coalesce_eth": "${WBRIDGE_ETHTOOL_COALESCE_ETH:-unknown}",
  "ethtool_coalesce_wlan": "${WBRIDGE_ETHTOOL_COALESCE_WLAN:-unknown}",
  "ethtool_ring_eth": "${WBRIDGE_ETHTOOL_RING_ETH:-unknown}",
  "ethtool_ring_wlan": "${WBRIDGE_ETHTOOL_RING_WLAN:-unknown}",
  "ethtool_offload_eth": "${WBRIDGE_ETHTOOL_OFFLOAD_ETH:-unknown}",
  "ethtool_offload_wlan": "${WBRIDGE_ETHTOOL_OFFLOAD_WLAN:-unknown}",
  "cpufreq_supported": "${WBRIDGE_CPUFREQ_SUPPORTED:-unknown}",
  "updated_at": "$(date +%s)"
}
EOF
logger -p local0.info "[$tag:$LINENO] [$IFACE] Wrote optimization apply snapshot to $APPLY_SNAPSHOT"
}

start_bridge_process() {
    write_apply_snapshot
    if [ "$WBRIDGE_ENGINE" = "tpacket" ]; then
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Starting wbridge-tpacket binary..."
        /usr/local/bin/wifi-wbridge-tpacket "$WIRED_IF" "$IFACE" &
    else
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Starting wbridge binary..."
        /usr/local/bin/wifi-wbridge --ip-filter --no-debug "$WIRED_IF" "$IFACE" &
    fi
    BRIDGE_PID=$!
    logger -p local0.info "[$tag:$LINENO] [$IFACE] Bridge process running (pid=$BRIDGE_PID, engine=$WBRIDGE_ENGINE)"
}

stop_bridge_process() {
    if [ -n "${BRIDGE_PID:-}" ] && kill -0 "$BRIDGE_PID" 2>/dev/null; then
        kill "$BRIDGE_PID" 2>/dev/null || true
        wait "$BRIDGE_PID" 2>/dev/null || true
    fi
    BRIDGE_PID=""
}

monitor_bridge_process() {
    local wired_down_since=0
    local wlan_down_since=0
    local next_wlan_log=0
    local now wired_down_elapsed wlan_down_elapsed rc

    if [ "$LINK_GUARD" -eq 0 ]; then
        if wait "$BRIDGE_PID"; then
            rc=0
        else
            rc=$?
        fi
        BRIDGE_PID=""
        return "$rc"
    fi

    while true; do
        if ! kill -0 "$BRIDGE_PID" 2>/dev/null; then
            if wait "$BRIDGE_PID"; then
                rc=0
            else
                rc=$?
            fi
            BRIDGE_PID=""
            return "$rc"
        fi

        now=$(uptime_sec)

        if wired_up; then
            wired_down_since=0
        else
            if [ "$wired_down_since" -eq 0 ]; then
                wired_down_since=$now
            fi
            wired_down_elapsed=$((now - wired_down_since))
            if [ "$wired_down_elapsed" -ge "$LINK_DOWN_DEBOUNCE_SEC" ]; then
                logger -p local0.warn "[$tag:$LINENO] [$IFACE] Wired link down for ${wired_down_elapsed}s, stopping bridge process"
                stop_bridge_process
                return 0
            fi
        fi

        if wireless_up; then
            wlan_down_since=0
            next_wlan_log=0
        else
            if [ "$wlan_down_since" -eq 0 ]; then
                wlan_down_since=$now
                next_wlan_log=$now
            fi

            wlan_down_elapsed=$((now - wlan_down_since))
            if [ "$wlan_down_elapsed" -ge "$WLAN_ROAM_GRACE_SEC" ]; then
                if [ "$WLAN_DOWN_RESTART" -eq 1 ]; then
                    logger -p local0.warn "[$tag:$LINENO] [$IFACE] Wireless link down for ${wlan_down_elapsed}s, restarting bridge process"
                    stop_bridge_process
                    return 0
                fi

                if [ "$now" -ge "$next_wlan_log" ]; then
                    logger -p local0.info "[$tag:$LINENO] [$IFACE] Wireless link down for ${wlan_down_elapsed}s, keeping bridge process alive for roaming recovery"
                    next_wlan_log=$((now + LINK_IDLE_POLL_SEC))
                fi
            fi
        fi

        sleep 1
    done
}

handle_shutdown() {
    stop_bridge_process
    exit 0
}

trap handle_shutdown TERM INT
trap stop_bridge_process EXIT

# engine=moal: 드라이버 레벨 bridge — 유저스페이스 프로세스 불필요
# 최적화는 이미 위에서 실행됨, 서비스 유지를 위해 대기
if [ "$WBRIDGE_ENGINE" = "moal" ]; then
    write_apply_snapshot
    logger -p local0.info "[$tag:$LINENO] [$IFACE] engine=moal: driver-level bridge active, no userspace process needed. Waiting for shutdown signal."
    while true; do
        sleep 60 &
        wait $! || break
    done
    exit 0
fi

while true; do
    wait_for_links_or_timeout || true

    if ! wired_up; then
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Wired link is not ready, delaying bridge start"
        sleep "$LINK_IDLE_POLL_SEC"
        continue
    fi

    start_bridge_process
    if monitor_bridge_process; then
        logger -p local0.info "[$tag:$LINENO] [$IFACE] Bridge cycle ended, waiting for link recovery"
        sleep 1
        continue
    fi

    rc=$?
    logger -p local0.warn "[$tag:$LINENO] [$IFACE] Bridge process exited with code $rc"
    exit "$rc"
done
