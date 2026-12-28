#!/bin/bash
# wlan_netdev_restore.sh — 펌웨어 복구로 mlan* 장치가 다시 생겼을 때 유닛과 무선 설정을 되돌린다(#622)
#
# Usage: wlan_netdev_restore.sh record|settings|units <mlanN>
#   record    장치가 사라질 때(udev remove): 장치에 묶인 유닛 가운데 돌던 것을 적는다. systemd 는 이 훅이
#             끝난 뒤에 제거를 알게 되므로, 유닛은 아직 멈추지 않았다.
#   settings  wpa_supplicant@ 의 ExecStartPre: 장치가 바뀌었으면 연결 전에 부팅 때의 설정을 다시 넣는다.
#   units     wlan_netdev_restore@.service: 적어 둔 유닛만 시작한다. 끈 유닛과 멈춘 유닛은 켜지 않는다.
#
# 부팅 때 늦게 나타나 설정을 받지 못한 장치에도 settings 가 넣는다(#661).
# wifi_init 이 설정을 다 넣은 표식이 있을 때만 움직이고, 표식을 만들거나 고치지 않는다. 첫 부팅, wifi_init
# 재시작, 제조 모드에서는 표식이 없거나 ifindex 가 같아 아무 일도 하지 않는다. 복구에 실패하면
# wlan_fw_watch.sh 가 wifi_init 을 다시 시작하고, 그때 기록을 버린다. 브리지가 꺼져 있던 장치의 송신 큐
# 길이와 rps_cpus 는 브리지가 시작할 때 넣는 값이라 여기서 되돌리지 않는다.
set -uo pipefail

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
SYSTEMCTL=/usr/bin/systemctl
LOGGER=/usr/bin/logger
WIFI_INIT_CONF_JSON="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
# 설정이 늦어도 연결은 다시 맺는다. 부팅 기록으로는 약 2초 걸린다.
SETTINGS_LIMIT_SEC=20
tag="wlan_netdev_restore"

usage() {
    printf 'usage: %s record|settings|units <mlanN>\n' "$tag" >&2
    exit 64
}

action="${1:-}"
iface="${2:-}"
case "$iface" in
    mlan[0-9]|mlan[0-9][0-9]) ;;
    *) usage ;;
esac

_log() {
    "$LOGGER" -p "local0.$1" "[$tag] [$iface] $2" 2>/dev/null || printf '[%s] [%s] %s\n' "$tag" "$iface" "$2" >&2
}

# shellcheck source=./wifi_radio_setup_lib.sh
. "$SCRIPT_DIR/wifi_radio_setup_lib.sh" || exit 1
ready=$(wlan_netdev_ready_path "$iface")
applied=$(wlan_netdev_applied_path "$iface")
record=$(wlan_netdev_units_path "$iface")

record_units() {
    local bound=() states=() running=() u i
    [ -s "$ready" ] || return 0
    for u in $("$SYSTEMCTL" show -p BoundBy --value "sys-subsystem-net-devices-${iface}.device" 2>/dev/null); do
        case "$u" in wlan_netdev_restore@*) ;; *) bound+=("$u") ;; esac
    done
    [ "${#bound[@]}" -gt 0 ] || return 0
    # 인자 순서대로 한 줄씩 나온다.
    mapfile -t states < <("$SYSTEMCTL" is-active "${bound[@]}" 2>/dev/null)
    for i in "${!bound[@]}"; do
        # activating 에는 장치가 사라져 스스로 죽고 재시작을 기다리는 유닛이 들어간다.
        case "${states[$i]:-}" in active|activating|reloading) running+=("${bound[$i]}") ;; esac
    done
    [ "${#running[@]}" -gt 0 ] || return 0
    # 앞선 복구에서 아직 켜지 못한 유닛이 있으면 합친다.
    if ! { cat "$record" 2>/dev/null; printf '%s\n' "${running[@]}"; } | sort -u > "$record.tmp" ||
       ! mv -f -- "$record.tmp" "$record"; then
        _log err "cannot record running units: ${running[*]}"
        return 1
    fi
    # 적는 사이에 wifi_init 이 다시 시작했거나 과열 차단이 걸렸으면 표식이 없다. 늦게 쓴 기록을 남기지 않는다.
    if [ ! -s "$ready" ]; then
        rm -f -- "$record"
        return 0
    fi
    _log info "device removed; units to start again: ${running[*]}"
}

settings_needed() {
    local index
    [ -s "$ready" ] || return 1
    index=$(wlan_netdev_ifindex "$iface")
    [ -n "$index" ] && [ "$(cut -d' ' -f1 "$ready")" != "$index" ] && [ "$(cat "$applied" 2>/dev/null)" != "$index" ]
}

apply_settings() {
    local index before linkdown status n lock_fd
    # shellcheck source=./wifi_init_config_lib.sh
    . "$SCRIPT_DIR/wifi_init_config_lib.sh" || return 1
    # shellcheck source=./wifi_fw_config_lib.sh
    . "$SCRIPT_DIR/wifi_fw_config_lib.sh" || return 1
    # shellcheck source=./wlan_link_lib.sh
    . "$SCRIPT_DIR/wlan_link_lib.sh" || return 1

    # antcfgnss 는 두 인터페이스가 함께 쓰는 값이다. 부팅 때처럼 한 인터페이스씩 넣는다.
    exec {lock_fd}> "${ready%/*}/netdev_restore.lock" || return 1
    flock "$lock_fd" || return 1
    settings_needed || return 0
    index=$(wlan_netdev_ifindex "$iface")
    # 마지막으로 설정을 받은 장치. 이 부팅에서 다시 넣은 적이 없으면 부팅이 넣은 장치다.
    before=$(cat "$applied" 2>/dev/null) || before=$(cut -d' ' -f1 "$ready")
    linkdown=$(cut -d' ' -f2 "$ready")

    # 드라이버는 장치를 먼저 만들고 복구를 마친다(0=정상). 3초까지 기다린다.
    for ((n = 0; n < 15; n++)); do
        status=$(cat /proc/mwlan/wifi_status 2>/dev/null) || break
        [ "$status" != 0 ] || break
        sleep 0.2
    done
    [ "${status:-0}" = 0 ] || _log warn "driver still busy (wifi_status=$status); applying settings anyway"

    if [ "$before" = 0 ]; then
        _log info "device appeared after boot setup (ifindex $index); applying boot settings before connecting"
    else
        _log info "device recreated (ifindex $before -> $index); applying boot settings before connecting"
    fi
    TXPWRLIMIT_PATH=$(jq -r '.global.TXPWRLIMIT_PATH // "/lib/firmware/cts/txpwrlimit_cfg_9098.conf"' \
        "$WIFI_INIT_CONF_JSON" 2>/dev/null)
    apply_iface_txpwrlimit "$iface" true
    apply_iface_thermal_mgmt "$iface" true
    if [ "$linkdown" = 1 ]; then
        echo 1 > "/proc/sys/net/ipv4/conf/$iface/ignore_routes_with_linkdown" ||
            _log warn "cannot restore ignore_routes_with_linkdown"
    fi
    apply_iface_radio_defaults "$iface" true || _log err "radio settings not fully applied"
    # 그사이 지워졌을 수 있는 표식은 건드리지 않는다. ifindex 는 다시 쓰이지 않아 이 파일은 남아도 해가 없다.
    printf '%s\n' "$index" > "$applied.tmp" && mv -f -- "$applied.tmp" "$applied"
}

start_units() {
    local units=() states=() failed=() index i
    [ -s "$record" ] || return 0
    # 그사이 wifi_init 을 멈췄으면 딸린 유닛도 멈춘 것이 맞다. 표식이 없으면 과열 차단이 걸린 것이다.
    if [ ! -s "$ready" ] || [ "$("$SYSTEMCTL" is-active wifi_init.service 2>/dev/null)" != active ]; then
        rm -f -- "$record"
        _log info "wifi_init is not active or wifi was shut down; leaving units stopped"
        return 0
    fi
    mapfile -t units < "$record"
    index=$(wlan_netdev_ifindex "$iface")
    # 장치가 이미 또 사라졌으면 기록을 남겨 다음 복구에 맡긴다.
    [ -n "$index" ] || return 0
    # 브리지는 5분에 3번까지만 시작된다. 복구 횟수가 그 한도에 걸리지 않게 센 값을 지운다.
    "$SYSTEMCTL" reset-failed "${units[@]}" 2>/dev/null || true
    # 그냥 시작하면 wifi_logger@ 의 Wants 가 운영자가 따로 멈춘 로거까지 켠다.
    "$SYSTEMCTL" --job-mode=ignore-dependencies start "${units[@]}" || true
    mapfile -t states < <("$SYSTEMCTL" is-active "${units[@]}" 2>/dev/null)
    # 시작하는 사이에 장치가 또 사라졌으면 기록을 남겨 다음 복구에서 이어 간다.
    [ "$(wlan_netdev_ifindex "$iface")" = "$index" ] || return 0
    rm -f -- "$record"
    for i in "${!units[@]}"; do
        case "${states[$i]:-}" in
            active|activating|reloading) ;;
            *) failed+=("${units[$i]}(${states[$i]:-unknown})") ;;
        esac
    done
    if [ "${#failed[@]}" -gt 0 ]; then
        _log err "units not running after the device came back: ${failed[*]}"
        return 1
    fi
    _log info "units started again: ${units[*]}"
}

case "$action" in
    record) record_units ;;
    settings)
        settings_needed || exit 0
        timeout -k 2 "$SETTINGS_LIMIT_SEC" bash "$0" apply-settings "$iface"
        rc=$?
        [ "$rc" -eq 0 ] || _log err "settings not fully restored (rc=$rc, limit ${SETTINGS_LIMIT_SEC}s); connecting anyway"
        exit "$rc"
        ;;
    apply-settings) apply_settings ;; # settings 가 시간 제한을 걸어 부른다
    units) start_units ;;
    *) usage ;;
esac
