#!/bin/bash
# Deterministic roaming-condition driver for wifi_roam@IFACE.
#
# 로밍 판정은 두 게이트를 통과해야 일어난다 — ① 현재 링크 RSSI < TH(진입) ②
# 후보 RSSI - baseline >= DIFF_TH(선택). 이 하네스는 ①을 link.json 주입으로,
# ②를 DIFF_TH 로 통제해 같은 시나리오를 반복 재현한다.
#
# 실기 실측으로 확정된 전제(설계가 여기에 묶여 있다):
#   * 주입은 **진입 게이트만** 통제한다. 후보 비교의 baseline 은 wifi_roam 이 스캔
#     결과에서 재산출하므로(baseline_from_entries), 주입값이 선택을 지배하지 못한다.
#     "현재보다 강한 후보"는 실제 AP 배치로 만들어야 한다.
#   * link.json 은 30초 stale 가드가 있다. 생산자를 멈추고 한 번만 쓰면 판정이
#     보류되므로(`link.json stale (Ns > 30s)`), 주입은 **주기적 재기록**이어야 한다.
#   * 현재 붙은 AP 가 최강이면 전환이 없는 것이 정상이다. 사전조건에서 걸러낸다.
#   * wpa_cli select_network 는 다른 network 를 disable 한다 — 이동 후 반드시
#     enable_network all 로 복구해야 데몬이 그 SSID 를 다시 고를 수 있다.
#
# ── 원격 실행 안전 (2026-08-29 사고 반영) ────────────────────────────────────
# 이 하네스를 ssh 로 돌리다 로컬에서 세션을 끊었더니 **원격 스크립트가 살아남아**
# 주입 루프가 계속 돌고 link logger 가 정지된 채 방치됐다. 실기가 시험 상태로 남았다.
# 원인과 대책은 넷이다.
#   1. 백그라운드 주입 루프가 ssh 의 stdout/stderr 를 물고 있어 세션이 닫히지 않았다
#      → 주입 루프의 stdio 를 분리한다. 그래야 ssh 가 닫히고 sshd 가 SIGHUP 을 보낸다.
#   2. trap 이 EXIT 만 걸려 있어 SIGHUP/SIGTERM 에 복원이 돌지 않았다
#      → INT TERM HUP 까지 건다.
#   3. 부모가 SIGKILL 되면 자식 주입 루프는 고아로 남는다
#      → 주입 루프가 부모 생존(/proc/<pid>)을 매 주기 확인하고 없으면 스스로 끝낸다.
#   4. 신호가 끝내 도착하지 않는 경우가 있다
#      → 스케줄 합계로 **자체 마감시각**을 정하고 초과하면 스스로 복원·종료한다.
# 프로덕션 코드는 건드리지 않는다. 만지는 것은 link.json(로그/캐시)과 DIFF_TH(공식
# `wifi roam diff` CLI) 둘뿐이고 어느 경로로 끝나든 복원한다.
set -Eeuo pipefail

# ssh 가 끊기면 stdout/stderr 가 죽은 파이프가 된다. 기본 처분이면 그때의 write 가
# **복원 도중에** 프로세스를 죽인다(트랩은 이미 해제돼 있어 아무것도 남지 않는다).
# 실기에서 `restore: enter` 한 줄만 남고 장치가 시험 상태로 방치된 원인이다.
# 무시로 바꾸면 write 는 EPIPE 를 돌려줄 뿐이고, 복원은 끝까지 돈다.
trap '' PIPE

IFACE=""
SCHEDULE=""
ARTIFACT=""
SEED_WEAK=0
ACK=0
DRY_RUN=0
INJECT_PERIOD_SEC=1
STALE_GUARD_SEC=30
DEADLINE_MARGIN_SEC=60
CMD_TIMEOUT_SEC=5
# 실기 경로. 시험은 이 파일을 source 한 뒤 이 값을 바꿔 main 을 실행한다. 환경 변수로는
# 바꿀 수 없게 그냥 대입한다 — 실기에서 우연히 남은 변수가 다른 파일을 가리키지 않도록.
LINK_JSON_DIR="/var/log/cantops/json"
WIFI_INIT_CONF="/usr/local/etc/wifi_init_conf.json"
ROAM_LOG_SOURCE="/var/log/cantops/logger.log"

# 복원에 필요한 상태는 **전역**이어야 한다. EXIT 트랩은 main 이 반환한 뒤 최상위
# 스코프에서 돌기 때문에, main 의 local 을 참조하면 `set -u` 가 복원을 중단시킨다
# (정상 완주 경로만 깨지고 신호 경로는 멀쩡해서 눈에 띄지 않는다).
RESTORE_UNIT=""
RESTORE_ORIG_DIFF=""
RESTORE_WAS_ACTIVE=0
RESTORE_INJ_PID=""
# `wifi roam diff` 는 변경 가드를 기다리지 않고 잡아, 다른 변경이 진행 중이면 곧바로
# 종료 코드 6 으로 끝난다. 적용 실패로 일찍 복원에 들어오면 그 가드가 아직 잡혀 있을
# 수 있으므로, DIFF_TH 원복은 종료 코드 6 일 때만 이 횟수·간격으로 다시 시도한다.
RESTORE_DIFF_TRIES=10
RESTORE_DIFF_RETRY_SEC=2
# 하네스를 띄운 ssh 세션. 사라지면 관측자가 없으므로 즉시 복원하고 끝낸다.
HARNESS_PARENT="$PPID"

# 복원 감사 로그. stdout/stderr 가 죽은 파이프여도(ssh 절단) 남아야 하므로 파일이다.
# "복원이 안 됐다"를 만났을 때 **복원이 돌기는 했는지**를 추측 없이 가른다.
RESTORE_LOG="${RESTORE_LOG:-/var/log/cantops/roam_scenario_restore.log}"
rlog() { printf '%s [%s] %s\n' "$(date -Is 2>/dev/null)" "$$" "$*" >> "$RESTORE_LOG" 2>/dev/null || true; }

usage() {
    cat >&2 <<'USAGE'
usage: roam_scenario_driver.sh --iface <mlan0|mlan1> --schedule <file> --ack
                               [--seed-weak] [--artifact <dir>] [--dry-run]

  --schedule  TSV: <rssi> <hold_sec> <diff_th> [note...]   ('#' 주석, 빈 줄 무시)
  --ack       실기 상태를 바꾼다는 확인. 없으면 아무것도 하지 않는다.
  --seed-weak 시작 전 가장 약한 후보 AP 로 이동한다(전환 여지를 만든다).
  --dry-run   스케줄 검증과 계획만 출력하고 장치를 건드리지 않는다.
USAGE
    exit 64
}

# ── 순수 함수(테스트 대상) ───────────────────────────────────────────────────
validate_schedule_line() {
    local rssi="${1-}" hold="${2-}" diff="${3-}"

    [[ "$rssi" =~ ^-[0-9]+$ ]] || { echo "rssi must be a negative integer: '$rssi'" >&2; return 1; }
    [ "$rssi" -ge -100 ] && [ "$rssi" -le -10 ] || { echo "rssi out of range (-100..-10): $rssi" >&2; return 1; }
    [[ "$hold" =~ ^[0-9]+$ ]] && [ "$hold" -ge 1 ] || { echo "hold_sec must be a positive integer: '$hold'" >&2; return 1; }
    [ "$INJECT_PERIOD_SEC" -lt "$STALE_GUARD_SEC" ] || { echo "inject period must stay under the stale guard" >&2; return 1; }
    [[ "$diff" =~ ^[0-9]+$ ]] || { echo "diff_th must be a non-negative integer: '$diff'" >&2; return 1; }
    # `wifi <if> roam diff` 가 받는 범위와 같아야 한다. 넓게 받으면 CLI 가 거부한 구간이
    # 이전 DIFF_TH 로 돌고 결과 줄에는 요청 값이 찍힌다(#522).
    [ "$diff" -le 30 ] || { echo "diff_th out of range (0..30): $diff" >&2; return 1; }

    # 위 검사는 `[` 라 10진수로 읽는다. 앞자리 0 을 그대로 내보내면 합계와 hold 루프의 산술이
    # 8진수로 읽어 `08` 은 오류, `010` 은 조용히 8 초가 된다(#528). 그래서 10진수로 맞춰 내보낸다.
    # `10#` 은 부호를 받지 않으므로 rssi 는 부호를 떼고 맞춘다.
    printf '%s\t%s\t%s\n' "-$((10#${rssi#-}))" "$((10#$hold))" "$((10#$diff))"
}

parse_schedule() {
    local file="$1" line no=0 rc=0
    [ -f "$file" ] || { echo "schedule not found: $file" >&2; return 1; }
    while IFS= read -r line || [ -n "$line" ]; do
        no=$((no + 1))
        line="${line%%#*}"
        # shellcheck disable=SC2086  # 공백 분리가 목적
        set -- $line
        [ "$#" -eq 0 ] && continue
        if ! validate_schedule_line "${1-}" "${2-}" "${3-}"; then
            echo "  ↳ schedule line $no" >&2
            rc=1
        fi
    done < "$file"
    [ "$rc" -eq 0 ] || return 1
}

# 정규화된 스케줄(rssi\thold\tdiff 줄들)의 총 hold 초. 자체 마감시각의 근거다.
schedule_total_seconds() {
    local total=0 rssi hold diff
    while IFS=$'\t' read -r rssi hold diff; do
        [ -n "${hold:-}" ] || continue
        total=$((total + hold))
    done
    printf '%s\n' "$total"
}

current_is_strongest() {
    local cur="$1" best_b="" best_r=-999 b r
    while read -r b r; do
        [ -n "$b" ] || continue
        if [ "$r" -gt "$best_r" ]; then best_r="$r"; best_b="$b"; fi
    done
    [ "$best_b" = "$cur" ]
}

weakest_other_bssid() {
    local cur="$1" worst_b="" worst_r=999 b r
    while read -r b r; do
        [ -n "$b" ] || continue
        [ "$b" = "$cur" ] && continue
        if [ "$r" -lt "$worst_r" ]; then worst_r="$r"; worst_b="$b"; fi
    done
    [ -n "$worst_b" ] || return 1
    printf '%s\n' "$worst_b"
}

# 하네스를 띄운 세션이 아직 살아 있나. 죽었으면 관측자가 없으므로 조기 복원한다.
harness_session_alive() { [ -e "/proc/${1}" ]; }

# 로밍 판정 데몬이 돌고 있나. 꺼져 있으면 `wifi roam diff` 가 값만 저장하고 0 으로 끝나
# (`inactive (applies on next start)`), 결과 줄이 판정 없이 나온다(#528).
roam_daemon_active() { systemctl is-active --quiet "wifi_roam@${1}"; }

restore_unit_active_state() {
    local unit="$1" was_active="$2"
    if [ "$was_active" = 1 ]; then
        systemctl start "$unit" && systemctl is-active --quiet "$unit"
    else
        systemctl stop "$unit" && ! systemctl is-active --quiet "$unit"
    fi
}

# 주입 루프. **부모가 사라지면 스스로 끝낸다** — 부모가 SIGKILL 돼도 고아로 남지 않는다.
# 호출부는 stdio 를 분리해 띄운다(그래야 ssh 세션이 닫히고 sshd 가 SIGHUP 을 보낸다).
inject_loop() {
    local link="$1" rssi="$2" parent="$3"
    while [ -e "/proc/$parent" ]; do
        if jq --arg v "${rssi} dBm" '.link.signal = $v | .link.signal_avg = $v' \
              "$link" > "${link}.inj" 2>/dev/null; then
            mv "${link}.inj" "$link"
        else
            rm -f "${link}.inj"
        fi
        sleep "$INJECT_PERIOD_SEC"
    done
}

# ── 실기 경로 ────────────────────────────────────────────────────────────────
# 외부 명령이 멈춰도 마감시각 검사가 돌 수 있도록 전부 시간 상한을 씌운다.
wpa() { timeout "$CMD_TIMEOUT_SEC" wpa_cli -i "$IFACE" "$@"; }
status_field() { wpa status 2>/dev/null | sed -n "s/^$1=//p"; }
scan_candidates() { wpa scan_results 2>/dev/null | awk 'NR>1 && NF>=5 {print $1, $3}'; }

# 구간의 DIFF_TH 를 CLI 로 바꾼다. CLI 가 거부하면(범위·잠금·시간 초과) 그 구간은 이전
# DIFF_TH 로 돌고 결과 줄과 실제 조건이 달라지므로, 알리고 실패를 돌려준다(#522).
apply_diff_th() {
    local diff="$1" err rc
    err="$(timeout 20 /usr/local/bin/wifi "$IFACE" roam diff "$diff" 2>&1 >/dev/null)" && return 0 || rc=$?
    # 거부 원인(범위·잠금·시간 초과)을 가르도록 종료 코드와 CLI 오류의 마지막 줄을 남긴다.
    err="${err##*$'\n'}"
    err="${err:0:200}"
    rlog "apply: roam diff $diff rc=$rc $err"
    echo "!! roam diff $diff 적용 실패(rc=$rc${err:+: $err}) — 남은 구간을 중단하고 복원한다" >&2 || true
    return 1
}

# 복원 경로. **최상위 함수 + 전역 상태**여야 한다 — EXIT 트랩은 main 반환 뒤에 돌고,
# 그때 main 의 local 은 이미 사라져 있다.
restore() {
    # 신호 트랩은 종료 코드를 인자로 넘긴다. 인자가 없으면(EXIT) 직전 종료 코드를 쓴다.
    local rc=${1:-$?} step_rc diff_rc=0 try=1 net_out="" net_ok=0 unit_ok=1 summary
    trap - EXIT INT TERM HUP
    rlog "restore: enter rc=$rc"
    echo "== restore ==" || true

    if [ -n "$RESTORE_INJ_PID" ]; then
        kill "$RESTORE_INJ_PID" 2>/dev/null && step_rc=0 || step_rc=$?
        rlog "restore: kill inject pid=$RESTORE_INJ_PID rc=$step_rc"
    fi

    if [ -n "$RESTORE_ORIG_DIFF" ]; then
        timeout 20 /usr/local/bin/wifi "$IFACE" roam diff "$RESTORE_ORIG_DIFF" >/dev/null 2>&1 \
            && diff_rc=0 || diff_rc=$?
        rlog "restore: diff_th=$RESTORE_ORIG_DIFF rc=$diff_rc"
    fi

    # wpa_cli 는 요청이 거부돼도(FAIL) 0 으로 끝날 수 있어(추정, 확인하지 않음) 응답의 마지막
    # 줄이 OK 인지까지 본다. 다시 켜지 못하면 데몬이 그 SSID 를 고르지 못하는 채로 남는다.
    net_out="$(wpa enable_network all 2>/dev/null)" && step_rc=0 || step_rc=$?
    [ "$step_rc" = 0 ] && [ "${net_out##*$'\n'}" = OK ] && net_ok=1
    rlog "restore: enable_network all rc=$step_rc reply=${net_out:0:40}"
    [ "$net_ok" = 1 ] || { echo "restore failed: networks not re-enabled (rc=$step_rc)" >&2 || true; rc=70; }

    if [ -n "$RESTORE_UNIT" ]; then
        restore_unit_active_state "$RESTORE_UNIT" "$RESTORE_WAS_ACTIVE" \
            && step_rc=0 || step_rc=$?
        rlog "restore: unit=$RESTORE_UNIT was_active=$RESTORE_WAS_ACTIVE rc=$step_rc"
        [ "$step_rc" = 0 ] || { unit_ok=0; echo "restore failed for $RESTORE_UNIT" >&2 || true; rc=70; }
    fi

    # 변경 가드가 잡혀 있어(종료 코드 6) DIFF_TH 를 되돌리지 못했으면, 네트워크·유닛을 먼저
    # 되돌린 뒤 여기서 다시 시도한다. 그래도 실패하면 복원됐다고 하지 않는다 — 시험값이
    # 설정 파일에 남아 재부팅 뒤에도 유지되기 때문이다.
    while [ "$diff_rc" = 6 ] && [ "$try" -lt "$RESTORE_DIFF_TRIES" ]; do
        sleep "$RESTORE_DIFF_RETRY_SEC" || true
        try=$((try + 1))
        timeout 20 /usr/local/bin/wifi "$IFACE" roam diff "$RESTORE_ORIG_DIFF" >/dev/null 2>&1 \
            && diff_rc=0 || diff_rc=$?
        rlog "restore: diff_th=$RESTORE_ORIG_DIFF retry=$try rc=$diff_rc"
    done
    if [ "$diff_rc" != 0 ]; then
        echo "restore failed: DIFF_TH is not back to $RESTORE_ORIG_DIFF (rc=$diff_rc)" >&2 || true
        rc=70
    fi

    rlog "restore: leave rc=$rc"
    # 요약 줄은 실제로 되돌린 것만 되돌렸다고 쓴다(#528).
    if [ "$diff_rc" = 0 ]; then
        summary="DIFF_TH=$RESTORE_ORIG_DIFF"
    else
        summary="DIFF_TH NOT restored (wanted $RESTORE_ORIG_DIFF)"
    fi
    if [ "$net_ok" = 1 ]; then summary+=", all networks enabled"; else summary+=", networks NOT re-enabled"; fi
    if [ "$unit_ok" = 1 ]; then summary+=", $RESTORE_UNIT restored"; else summary+=", $RESTORE_UNIT NOT restored"; fi
    echo "$summary" || true
    exit "$rc"
}

main() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --iface) IFACE="${2-}"; shift 2 ;;
            --schedule) SCHEDULE="${2-}"; shift 2 ;;
            --artifact) ARTIFACT="${2-}"; shift 2 ;;
            --seed-weak) SEED_WEAK=1; shift ;;
            --ack) ACK=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) usage ;;
        esac
    done
    case "$IFACE" in mlan0|mlan1) ;; *) usage ;; esac
    [ -n "$SCHEDULE" ] || usage

    local plan total deadline
    plan="$(parse_schedule "$SCHEDULE")" || { echo "schedule rejected" >&2; exit 65; }
    total="$(printf '%s\n' "$plan" | schedule_total_seconds)"
    echo "== schedule (rssi / hold_sec / diff_th) — total ${total}s =="
    printf '%s\n' "$plan"

    if [ "$DRY_RUN" = 1 ]; then
        echo "dry-run: 장치를 건드리지 않고 종료한다."
        exit 0
    fi
    [ "$ACK" = 1 ] || { echo "refusing to touch the device without --ack" >&2; exit 66; }
    [ "$(id -u)" = 0 ] || { echo "must run as root on the target" >&2; exit 67; }

    local link="${LINK_JSON_DIR}/${IFACE}/link.json"
    local conf="$WIFI_INIT_CONF"
    local unit="wifi_logger_link@${IFACE}"
    [ -f "$link" ] || { echo "missing $link" >&2; exit 68; }
    # 트랩을 걸기 전에 본다. 트랩 뒤에 끝나면 복원이 DIFF_TH 를 다시 쓰고 유닛을 시작한다.
    roam_daemon_active "$IFACE" || {
        echo "wifi_roam@${IFACE} is not active — 로밍 판정 데몬 없이 돌면 결과 줄이 판정 없이 나온다" >&2
        exit 72
    }

    # 복원이 되돌릴 원래 DIFF_TH 다. `wifi roam diff` 가 받는 값(0..30 정수, 같은 검사)이 아니면
    # 복원이 거부돼 시험값이 설정에 남으므로, 트랩을 걸기 전에 멈춘다(#537).
    local orig_diff
    orig_diff="$(jq -r --arg i "$IFACE" '.[$i].roaming.DIFF_TH' "$conf" 2>/dev/null)" || orig_diff=""
    if ! { [[ "$orig_diff" =~ ^[0-9]+$ ]] && [ "$orig_diff" -le 30 ] 2>/dev/null; }; then
        echo "cannot read the original ${IFACE} DIFF_TH (0..30) from $conf (got '${orig_diff:0:40}') — 복원할 값이 없어 시작하지 않는다" >&2
        exit 74
    fi
    RESTORE_UNIT="$unit"
    RESTORE_ORIG_DIFF="$orig_diff"
    RESTORE_WAS_ACTIVE=0; systemctl is-active --quiet "$unit" && RESTORE_WAS_ACTIVE=1

    # EXIT 만으로는 ssh 절단(SIGHUP)·외부 종료(SIGTERM)에서 복원이 돌지 않는다.
    # 신호 트랩에서 $? 는 직전 명령(대개 sleep)의 0 이라, 남은 구간을 버린 실행이 완주처럼 0 으로
    # 끝난다. 그래서 신호마다 128+번호를 넘긴다(#537, Tribunal A-R1-001).
    trap restore EXIT
    trap 'restore 129' HUP
    trap 'restore 130' INT
    trap 'restore 143' TERM

    # 신호가 끝내 오지 않아도 하네스가 무한히 남지 않도록 자체 마감시각을 둔다.
    deadline=$(( $(date +%s) + total + DEADLINE_MARGIN_SEC ))

    wpa scan >/dev/null 2>&1 || true; sleep 3
    local cur; cur="$(status_field bssid)"
    echo "== start: bssid=$cur ssid=$(status_field ssid) DIFF_TH=$RESTORE_ORIG_DIFF deadline=+$((total + DEADLINE_MARGIN_SEC))s =="

    if scan_candidates | current_is_strongest "$cur"; then
        if [ "$SEED_WEAK" = 1 ]; then
            local weak; weak="$(scan_candidates | weakest_other_bssid "$cur")" || {
                echo "no other candidate to seed onto" >&2; exit 69; }
            echo "seed-weak: $cur -> $weak"
            wpa roam "$weak" >/dev/null 2>&1 || true
            sleep 5
            wpa enable_network all >/dev/null 2>&1 || true
            cur="$(status_field bssid)"
            echo "seeded: bssid=$cur"
            # 이동하지 못했으면 전환이 없는 것이 정상인 상태로 구간이 돈다 — 사전조건을 다시 본다(#537).
            if scan_candidates | current_is_strongest "$cur"; then
                echo "!! seed-weak 이동 뒤에도 현재 AP($cur)가 최강이다 — 구간을 돌리지 않고 복원한다" >&2 || true
                exit 69
            fi
        else
            echo "!! 현재 AP 가 최강이라 전환이 일어나지 않는 것이 정상이다." >&2
            echo "   --seed-weak 로 약한 AP 로 이동한 뒤 실행하라." >&2
            exit 69
        fi
    fi

    systemctl stop "$unit"
    local rssi hold diff from_b to_b i
    while IFS=$'\t' read -r rssi hold diff; do
        [ -n "$rssi" ] || continue
        apply_diff_th "$diff" || exit 71
        # 도중에 데몬이 멈추면 위 적용이 `inactive (applies on next start)` 로 0 을 낸다.
        roam_daemon_active "$IFACE" || {
            echo "!! wifi_roam@${IFACE} 가 멈췄다 — 남은 구간을 중단하고 복원한다" >&2 || true
            exit 72
        }
        # 구간 시작 BSSID 는 적용 **뒤에** 읽는다. 적용하는 동안(최대 20 초) 일어난 로밍을
        # 이 구간의 결과로 세지 않는다(#528).
        from_b="$(status_field bssid)"
        if [ -n "$RESTORE_INJ_PID" ]; then kill "$RESTORE_INJ_PID" 2>/dev/null || true; fi
        # stdio 분리 — 이게 없으면 ssh 세션이 닫히지 않아 원격에 하네스가 남는다.
        inject_loop "$link" "$rssi" "$$" </dev/null >/dev/null 2>&1 &
        RESTORE_INJ_PID=$!

        to_b=""
        for ((i = 1; i <= hold; i++)); do
            # 남은 구간을 버린 실행은 완주와 구분되게 0 이 아닌 코드로 끝낸다. 복원이 실패하면
            # 복원 쪽 70 이 이 코드를 덮는다(#537).
            if [ "$(date +%s)" -ge "$deadline" ]; then
                echo "!! deadline exceeded — 남은 구간을 중단하고 복원한다" >&2 || true
                exit 73
            fi
            if ! harness_session_alive "$HARNESS_PARENT"; then
                rlog "parent $HARNESS_PARENT gone — 조기 복원"
                echo "!! 실행 세션이 사라졌다 — 남은 구간을 중단하고 복원한다" >&2 || true
                exit 73
            fi
            sleep 1
            # 읽지 못한 BSSID(미연결 등으로 빈 값)는 전환이 아니다(#528). 판정은 마지막으로
            # 읽은 값으로 한다 — 보유 끝에 끊겼으면 앞서 읽은 값으로 "still" 이라 쓰지 않는다.
            to_b="$(status_field bssid)"
            [ -n "$from_b" ] && [ -n "$to_b" ] && [ "$to_b" != "$from_b" ] && break
        done
        # 보유 중에 데몬이 멈췄으면 이 구간의 결과는 판정 데몬 없이 나온 것이다 — 결과 줄을
        # 쓰지 않고 멈춰 복원한다(Tribunal A-R1-001).
        roam_daemon_active "$IFACE" || {
            echo "!! wifi_roam@${IFACE} 가 보유 중 멈췄다 — 이 구간 결과를 쓰지 않고 복원한다" >&2 || true
            exit 72
        }
        if [ -z "$from_b" ]; then
            echo "rssi=$rssi diff_th=$diff hold=${hold}s -> undetermined (no bssid at segment start)"
        elif [ -z "$to_b" ]; then
            echo "rssi=$rssi diff_th=$diff hold=${hold}s -> undetermined (no bssid at end of hold, started on $from_b)"
        elif [ "$to_b" != "$from_b" ]; then
            echo "rssi=$rssi diff_th=$diff hold=${hold}s -> ROAMED @${i}s $from_b -> $to_b (ssid=$(status_field ssid))"
        else
            echo "rssi=$rssi diff_th=$diff hold=${hold}s -> no transition (still $from_b)"
        fi
    done <<< "$plan"

    if [ -n "$ARTIFACT" ]; then
        # 자격증명·원본 설정은 남기지 않는다 — 판정에 필요한 사실만.
        mkdir -p "$ARTIFACT"
        # 로그를 못 읽었거나 ROAM 줄이 없으면 빈 파일을 결과물로 알리지 않는다(#537).
        rm -f "$ARTIFACT/roam.log"
        if [ ! -r "$ROAM_LOG_SOURCE" ]; then
            echo "!! cannot read $ROAM_LOG_SOURCE — roam.log not written" >&2
        elif grep -a ROAM "$ROAM_LOG_SOURCE" | tail -200 > "$ARTIFACT/roam.log.tmp" \
                && [ -s "$ARTIFACT/roam.log.tmp" ]; then
            mv "$ARTIFACT/roam.log.tmp" "$ARTIFACT/roam.log"
            echo "artifact: $ARTIFACT/roam.log"
        else
            echo "!! no ROAM lines collected from $ROAM_LOG_SOURCE — roam.log not written" >&2
        fi
        rm -f "$ARTIFACT/roam.log.tmp"
    fi
}

# 테스트가 순수 함수만 가져다 쓸 수 있도록 실행을 가드한다.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
    main "$@"
fi
