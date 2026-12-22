#!/bin/sh
# 88W9098/88Q9098 SDIO + Wi-Fi 브링업 점검 (읽기 전용)
#
# 보드에서 손으로 보던 SDIO 속도 모드, 전압, 드라이버, 펌웨어, 인터페이스 상태를
# 한 번에 읽어 항목마다 판정한다. 파일을 쓰거나 모듈을 내리거나 마운트하지 않는다.
#
# 사용:  sh diag-9098-sdio.sh [-m sdr104|sdr50] [-s mmcN] [-l 로그파일] [-v]
# 설명:  sh diag-9098-sdio.sh -h
#
# POSIX sh 문법만 쓴다(dash, busybox ash, bash). gawk 확장도 쓰지 않는다.
# WLAN_CHECK_ROOT(가짜 /sys, /proc, /lib 가 든 폴더)와 WLAN_CHECK_TIMEOUT 은 시험용이다.

LC_ALL=C; export LC_ALL
R="${WLAN_CHECK_ROOT:-}"
WANT=sdr104
SLOT=""
LOGFILE=""
VERBOSE=0
TMO="${WLAN_CHECK_TIMEOUT:-5}"

N_OK=0; N_WARN=0; N_FAIL=0; N_NA=0

usage() {
    cat <<'USAGE'
88W9098/88Q9098 SDIO + Wi-Fi 브링업 점검 (읽기 전용)

사용:  sh diag-9098-sdio.sh [옵션]     (root로 실행)
  -m sdr104|sdr50   목표 속도 모드 (기본 sdr104)
  -s mmcN           SDIO 슬롯을 직접 지정 (기본: 9098이 보이는 슬롯, 없으면 mmc2)
  -l 파일           커널 로그를 이 파일에서 읽음 (부팅 로그가 밀려났을 때)
  -v                판정에 쓴 원본 값도 출력
  -h                이 설명

결과 읽는 법:
  [정상]     기대한 값이에요.
  [주의]     동작은 하지만 목표보다 낮거나 오류 흔적이 있어요.
  [실패]     고쳐야 하는 상태예요. 다음 줄의 -> 가 먼저 볼 곳이에요.
  [확인불가] 권한, 도구, 경로가 없어 읽지 못했어요. 정상이라는 뜻이 아니에요.
  [참고]     판정하지 않는 정보예요.

종료 코드:  0 모두 정상 / 1 실패 있음 / 2 주의 있음 / 3 확인불가만 있음 / 64 옵션 오류
USAGE
}

while getopts m:s:l:vh opt; do
    case "$opt" in
        m) WANT=$OPTARG ;;
        s) SLOT=$OPTARG ;;
        l) LOGFILE=$OPTARG ;;
        v) VERBOSE=1 ;;
        h) usage; exit 0 ;;
        *) usage >&2; exit 64 ;;
    esac
done
shift $((OPTIND - 1))
[ $# -eq 0 ] || { usage >&2; exit 64; }
case "$WANT" in sdr104|sdr50) ;; *) echo "-m 은 sdr104 또는 sdr50 이에요." >&2; exit 64 ;; esac
case "$SLOT" in
    "") ;;
    mmc*[!0-9]*|mmc) case "${SLOT#mmc}" in ""|*[!0-9]*) echo "-s 는 mmc2 같은 형식이에요." >&2; exit 64 ;; esac ;;
    mmc[0-9]*) ;;
    *) echo "-s 는 mmc2 같은 형식이에요." >&2; exit 64 ;;
esac
if [ -n "$LOGFILE" ] && [ ! -r "$LOGFILE" ]; then
    echo "로그 파일을 읽을 수 없어요: $LOGFILE" >&2; exit 64
fi

# ── 출력 ────────────────────────────────────────────────────────────────
ok()   { N_OK=$((N_OK + 1));     printf '[정상]     %s: %s\n' "$1" "$2"; }
warn() { N_WARN=$((N_WARN + 1)); printf '[주의]     %s: %s\n' "$1" "$2"; hint "${3:-}"; }
fail() { N_FAIL=$((N_FAIL + 1)); printf '[실패]     %s: %s\n' "$1" "$2"; hint "${3:-}"; }
na()   { N_NA=$((N_NA + 1));     printf '[확인불가] %s: %s\n' "$1" "$2"; hint "${3:-}"; }
info() { printf '[참고]     %s: %s\n' "$1" "$2"; }
hint() { [ -z "$1" ] || printf '             -> %s\n' "$1"; }
sect() { printf '\n== %s ==\n' "$1"; }
raw()  { [ "$VERBOSE" = 0 ] || printf '%s\n' "$1" | sed 's/^/             | /'; }

have() { command -v "$1" >/dev/null 2>&1; }
# 파일 첫 줄. 없거나 못 읽으면 실패로 돌려준다.
rd() { [ -r "$1" ] || return 1; sed -n 1p "$1" 2>/dev/null; }
# 드라이버나 펌웨어에 묻는 명령은 멈출 수 있어서 반드시 시간 제한을 건다.
bounded() { have timeout || return 127; timeout "$TMO" "$@" 2>/dev/null; }
is_num() { case "$1" in ""|*[!0-9]*) return 1 ;; esac; return 0; }
mhz() { printf '%s MHz' "$(($1 / 1000000))"; }

# ── 0. 환경 ─────────────────────────────────────────────────────────────
printf '9098 SDIO/Wi-Fi 브링업 점검  목표=%s\n' "$WANT"
sect "환경"
info "커널" "$(uname -r 2>/dev/null)"
info "SoC" "$(rd "$R/sys/devices/soc0/soc_id" || echo '알 수 없음')"
UIDN=$(id -u 2>/dev/null)
if [ "$UIDN" != 0 ]; then
    na "실행 권한" "root가 아니라서 SDIO 속도와 커널 로그를 못 읽을 수 있어요" "root로 다시 실행해 주세요"
fi

# ── 커널 로그 ───────────────────────────────────────────────────────────
LOG=""; LOGSRC=""
if [ -n "$LOGFILE" ]; then
    LOG=$(cat "$LOGFILE"); LOGSRC="$LOGFILE"
else
    if have dmesg; then LOG=$(dmesg 2>/dev/null) && LOGSRC=dmesg; fi
    # 링버퍼에서 부팅 기록이 밀려났으면 저널에서 이번 부팅 전체를 읽는다.
    if ! printf '%s\n' "$LOG" | grep -q 'Booting Linux'; then
        if have journalctl; then
            J=$(bounded journalctl -k -b --no-pager -o cat)
            if printf '%s\n' "$J" | grep -q 'Booting Linux'; then LOG=$J; LOGSRC=journalctl; fi
        fi
    fi
fi
LOG_FULL=0
printf '%s\n' "$LOG" | grep -q 'Booting Linux' && LOG_FULL=1
if [ -z "$LOG" ]; then
    LOGSRC=""
    na "커널 로그" "dmesg와 journalctl로 읽지 못했어요" "root로 실행하거나 -l 로 저장한 로그를 넘겨 주세요"
elif [ "$LOG_FULL" = 0 ]; then
    info "커널 로그" "$LOGSRC, 부팅 초반 기록이 없어 로그 판정은 남은 부분만 봐요"
else
    info "커널 로그" "$LOGSRC, 이번 부팅 처음부터 있어요"
fi
lg() { printf '%s\n' "$LOG" | grep -E "$1"; }
lc() { printf '%s\n' "$LOG" | grep -cE "$1"; }

# ── 1. 카드 인식 ────────────────────────────────────────────────────────
sect "SDIO 카드"
FN1=""; FN2=""; OTHER=""
for d in "$R"/sys/bus/sdio/devices/*; do
    [ -e "$d" ] || continue
    b=${d##*/}
    [ -z "$SLOT" ] || case "$b" in "$SLOT":*) ;; *) continue ;; esac
    v=$(rd "$d/vendor"); p=$(rd "$d/device")
    case "$v:$p" in
        0x02df:0x914[dD]) FN1=$b ;;
        0x02df:0x914[eE]) FN2=$b ;;
        *) OTHER="$OTHER $b($v:$p)" ;;
    esac
done
CARD=0
if [ -n "$FN1$FN2" ]; then
    CARD=1
    f=${FN1:-$FN2}
    [ -n "$SLOT" ] || SLOT=${f%%:*}
fi
[ -n "$SLOT" ] || SLOT=mmc2
HOST="$R/sys/class/mmc_host/$SLOT"
DBG="$R/sys/kernel/debug/$SLOT"

if [ ! -d "$R/sys/bus/sdio" ]; then
    na "9098 인식" "/sys/bus/sdio 가 없어요" "커널에 MMC/SDIO 지원이 있는지 확인해 주세요"
elif [ "$CARD" = 1 ]; then
    if [ -n "$FN1" ]; then ok "9098 인식" "$FN1 (02df:914d)"
    else fail "9098 인식" "기능 1(02df:914d)이 없고 $FN2 만 있어요"; fi
    if [ -n "$FN2" ]; then ok "두 번째 기능" "$FN2 (02df:914e, mlan1용)"
    else warn "두 번째 기능" "02df:914e 가 안 보여요" "mlan1을 쓴다면 카드 초기화 로그를 확인해 주세요"; fi
elif [ ! -d "$HOST" ]; then
    fail "9098 인식" "$SLOT 컨트롤러 자체가 없어요" "device tree에서 usdhc3 status와 mmc 별칭을 확인해 주세요"
else
    fail "9098 인식" "$SLOT 에 9098이 없어요${OTHER:+, 다른 카드:$OTHER}" \
         "모듈 전원과 리셋(PDn), vmmc, CMD/CLK 배선을 먼저 확인해 주세요"
fi
# 88W9098과 88Q9098은 드라이버가 같은 ID로 다뤄서 여기서는 구분하지 못한다.

# ── 2. 속도 모드 ────────────────────────────────────────────────────────
sect "SDIO 속도 ($SLOT)"
SPEED_OK=0   # 속도 모드, 클럭, 버스 폭, 전압 중 정상인 항목 수. 4면 요약에서 목표에 맞다고 한다.
speed_ok() { SPEED_OK=$((SPEED_OK + 1)); ok "$1" "$2"; }
if [ "$CARD" = 0 ]; then
    na "속도 모드" "카드가 없어 판정하지 않았어요"
elif [ ! -d "$DBG" ]; then
    na "속도 모드" "debugfs에서 $SLOT 를 볼 수 없어요" \
       "root로 실행하고, 그래도 안 보이면 mount -t debugfs none /sys/kernel/debug 를 먼저 해 주세요"
elif ! IOS=$(cat "$DBG/ios" 2>/dev/null) || [ -z "$IOS" ]; then
    na "속도 모드" "/sys/kernel/debug/$SLOT/ios 를 읽지 못했어요"
else
    raw "$IOS"
    fld() { printf '%s\n' "$IOS" | sed -n "s/^$1:[[:space:]]*//p" | sed -n 1p; }
    par() { printf '%s\n' "$1" | sed -n 's/.*(\(.*\)).*/\1/p'; }
    TIMING=$(par "$(fld 'timing spec')")
    VOLT=$(par "$(fld 'signal voltage')")
    WIDTH=$(par "$(fld 'bus width')")
    CLK=$(fld clock); CLK=${CLK%% *}
    ACT=$(fld 'actual clock'); ACT=${ACT%% *}

    case "$WANT:$TIMING" in
        sdr104:"sd uhs SDR104"|sdr50:"sd uhs SDR50"|sdr50:"sd uhs SDR104")
            speed_ok "속도 모드" "${TIMING#sd uhs }" ;;
        *:"sd uhs SDR50"|*:"sd uhs DDR50")
            warn "속도 모드" "${TIMING#sd uhs } (목표 $WANT 보다 낮아요)" "아래 컨트롤러 지원과 device tree 항목을 확인해 주세요" ;;
        *:"")
            na "속도 모드" "ios 형식을 해석하지 못했어요" "-v 로 원본을 확인해 주세요" ;;
        *)
            fail "속도 모드" "$TIMING (UHS 고속 모드로 못 올라갔어요)" "신호 전압이 1.8V인지, 로그에 voltage switch 문구가 있는지 확인해 주세요" ;;
    esac

    # 실제 클럭은 컨트롤러가 쉬는 동안 0이 되어 줄이 사라진다. 그때는 설정값으로 본다.
    case "$TIMING" in
        "sd uhs SDR104") MIN=150000000 ;;
        "sd uhs SDR50") MIN=80000000 ;;
        "sd uhs DDR50"|"sd uhs SDR25"|"sd high-speed") MIN=40000000 ;;
        *) MIN=0 ;;
    esac
    if is_num "$ACT" && [ "$ACT" -gt 0 ]; then C=$ACT; CS="실제"; else C=$CLK; CS="설정값, 지금은 버스가 쉬는 중"; fi
    if ! is_num "$C"; then
        na "버스 클럭" "값을 읽지 못했어요"
    elif [ "$C" -eq 0 ]; then
        warn "버스 클럭" "0 Hz 로 멈춰 있어요" "드라이버가 버스 클럭을 끈 상태인지 확인해 주세요"
    elif [ "$C" -lt "$MIN" ]; then
        warn "버스 클럭" "$(mhz "$C") ($CS), $TIMING 치고 낮아요" "device tree의 max-frequency와 usdhc 클럭 설정을 확인해 주세요"
    else
        speed_ok "버스 클럭" "$(mhz "$C") ($CS)"
    fi

    case "$WIDTH" in
        "4 bits") speed_ok "버스 폭" "4비트" ;;
        "") na "버스 폭" "값을 읽지 못했어요" ;;
        *) fail "버스 폭" "$WIDTH" "device tree의 bus-width = <4> 와 DAT1~DAT3 배선을 확인해 주세요" ;;
    esac
    case "$VOLT" in
        "1.80 V") speed_ok "신호 전압" "1.8V" ;;
        "") na "신호 전압" "값을 읽지 못했어요" ;;
        *) fail "신호 전압" "$VOLT (SDR50/SDR104에는 1.8V가 필요해요)" "no-1-8-v 설정과 IO 전원(vqmmc, VDDIO)을 확인해 주세요" ;;
    esac
fi

# 컨트롤러가 광고하는 모드. 비트 위치는 include/linux/mmc/host.h 의 MMC_CAP_UHS_*.
CAPS=$(rd "$DBG/caps")
case "$CAPS" in
    0x*)
        case "${CAPS#0x}" in ""|*[!0-9a-fA-F]*) CAPS="" ;; esac ;;
    *) CAPS="" ;;
esac
if [ -n "$CAPS" ]; then
    raw "caps=$CAPS"
    c104=$(( (CAPS >> 19) & 1 )); c50=$(( (CAPS >> 18) & 1 ))
    if [ "$WANT" = sdr104 ] && [ "$c104" = 0 ]; then
        fail "컨트롤러 지원" "SDR104가 꺼져 있어요 (SDR50=$c50)" "device tree의 state_200mhz pinctrl과 no-1-8-v 를 확인해 주세요"
    elif [ "$c104$c50" = 00 ]; then
        fail "컨트롤러 지원" "SDR50과 SDR104가 모두 꺼져 있어요" "device tree의 state_100mhz/state_200mhz pinctrl과 no-1-8-v 를 확인해 주세요"
    else
        ok "컨트롤러 지원" "SDR104=$c104 SDR50=$c50"
    fi
else
    na "컨트롤러 지원" "/sys/kernel/debug/$SLOT/caps 를 읽지 못했어요"
fi

# device tree. i.MX usdhc 드라이버는 100/200MHz 핀 상태가 없으면 SDR50/SDR104를 끈다.
DT="$HOST/device/of_node"
if [ ! -d "$DT" ]; then
    na "device tree" "$SLOT 의 of_node를 찾지 못했어요"
else
    if [ -e "$DT/no-1-8-v" ]; then
        fail "DT no-1-8-v" "설정돼 있어서 UHS 모드를 못 써요" "보드 IO가 1.8V를 지원하면 이 속성을 빼 주세요"
    else
        ok "DT no-1-8-v" "없음"
    fi
    PN=$(tr '\000' ' ' < "$DT/pinctrl-names" 2>/dev/null)
    miss=""
    case " $PN " in *" state_100mhz "*) ;; *) miss="$miss state_100mhz" ;; esac
    case " $PN " in *" state_200mhz "*) ;; *) miss="$miss state_200mhz" ;; esac
    if [ -z "$PN" ]; then na "DT 고속 핀 설정" "pinctrl-names를 읽지 못했어요"
    elif [ -z "$miss" ]; then ok "DT 고속 핀 설정" "state_100mhz, state_200mhz 있음"
    elif [ "$WANT" = sdr50 ] && [ "$miss" = " state_200mhz" ]; then info "DT 고속 핀 설정" "state_200mhz 없음 (목표 sdr50에는 필요 없어요)"
    else fail "DT 고속 핀 설정" "없는 상태:$miss" "핀 상태가 없으면 드라이버가 그 속도 모드를 꺼요"; fi
fi

# ── 3. 버스 오류 ────────────────────────────────────────────────────────
sect "SDIO 오류 흔적"
ES=$(cat "$DBG/err_stats" 2>/dev/null)
if [ -z "$ES" ]; then
    na "오류 카운터" "/sys/kernel/debug/$SLOT/err_stats 를 읽지 못했어요" "root와 debugfs가 필요하고, 오래된 커널에는 이 파일이 없어요"
else
    # 명령 타임아웃은 카드가 없는 슬롯을 탐색할 때도 늘어서 판정에서 뺀다.
    BAD=$(printf '%s\n' "$ES" | sed -n 's/^# \(.*\):[[:space:]]*\([0-9][0-9]*\)$/\2 \1/p' | grep -v '^0 ' | grep -v 'Command Timeout Occurred')
    # 해석하지 못한 줄이 있으면 0이라고 말할 수 없다.
    UNP=$(printf '%s\n' "$ES" | grep -cv '^# .*:[[:space:]]*[0-9][0-9]*$')
    raw "$ES"
    if [ -z "$BAD" ] && [ "$UNP" -gt 0 ]; then na "오류 카운터" "err_stats 형식을 해석하지 못했어요 ($UNP줄)" "-v 로 원본을 확인해 주세요"
    elif [ -z "$BAD" ]; then ok "오류 카운터" "CRC, 튜닝, 데이터 오류 0"
    else warn "오류 카운터" "$(printf '%s\n' "$BAD" | sed 's/^\([0-9]*\) \(.*\)$/\2=\1/' | tr '\n' ',' | sed 's/,$//; s/,/, /g')" \
        "부하를 준 뒤 다시 실행해 값이 늘면 배선 길이, 풀업, 구동 세기를 의심해 주세요"; fi
fi
if [ -z "$LOGSRC" ]; then
    na "커널 로그 오류" "로그가 없어요"
else
    E="$SLOT: (tuning execution failed|Tuning failed, falling back|Skipping voltage switch|cannot verify signal voltage switch|Switching to 1.8V signalling voltage failed|error -?[0-9]+ whilst initialising|Failed to initialize a non-removable card|Timeout waiting for hardware|ADMA error|Controller never released)"
    n=$(lc "$E")
    if [ "$n" -gt 0 ]; then
        warn "커널 로그 오류" "$SLOT 관련 $n줄, 마지막: $(lg "$E" | tail -n 1 | sed 's/^\[[^]]*\] *//')" "부팅 뒤 누적이라 지금 상태와 다를 수 있어요. -v 로 전체를 볼 수 있어요"
        raw "$(lg "$E" | tail -n 20)"
    elif [ "$LOG_FULL" = 1 ]; then ok "커널 로그 오류" "$SLOT 초기화와 튜닝 오류 없음"
    else na "커널 로그 오류" "남은 로그에는 없지만 부팅 초반이 빠져 있어요" "재부팅 직후 다시 실행하거나, 그때 저장한 로그를 -l 로 넘겨 주세요"; fi
    CARDLN=$(lg "$SLOT: new .* card at address" | tail -n 1 | sed 's/^\[[^]]*\] *//')
    [ -z "$CARDLN" ] || info "카드 인식 로그" "$CARDLN"
fi
IRQ=$(awk -v s="$SLOT" '{h=0; for(i=2;i<=NF;i++){x=$i; sub(/,$/,"",x); if(x==s)h=1}
        if(h){t=0; for(i=2;i<=NF&&$i~/^[0-9]+$/;i++)t+=$i; print t; exit}}' "$R/proc/interrupts" 2>/dev/null)
if [ -z "$IRQ" ]; then na "인터럽트" "/proc/interrupts 에서 $SLOT 를 찾지 못했어요"
elif [ "$IRQ" = 0 ]; then fail "인터럽트" "$SLOT 0회" "컨트롤러 인터럽트가 전혀 안 들어와요"
else ok "인터럽트" "$SLOT 누적 $IRQ회"; fi

# ── 4. 드라이버와 펌웨어 ────────────────────────────────────────────────
sect "드라이버와 펌웨어"
DRV=1
for m in mlan moal; do
    if [ -d "$R/sys/module/$m" ]; then ok "모듈 $m" "올라와 있음 (버전 $(rd "$R/sys/module/$m/version" || echo '알 수 없음'))"
    else DRV=0; fail "모듈 $m" "안 올라와 있어요" "insmod 순서는 mlan 다음 moal 이에요"; fi
done
WS=""
if [ "$DRV" = 0 ]; then
    na "드라이버 상태" "모듈이 없어 판정하지 않았어요"
elif ! WS=$(rd "$R/proc/mwlan/wifi_status") || [ -z "$WS" ]; then
    WS=""
    na "드라이버 상태" "/proc/mwlan/wifi_status 를 읽지 못했어요" "카드 probe가 안 됐거나 procfs를 뺀 드라이버일 수 있어요"
else
    # 값의 뜻은 mwifiex mlinux/moal_main.h 의 WIFI_STATUS_*.
    case "$WS" in
        0) ok "드라이버 상태" "0 (정상)" ;;
        1|2|3) warn "드라이버 상태" "$WS (펌웨어 올리는 중)" "몇 초 뒤 다시 실행해 주세요" ;;
        10) warn "드라이버 상태" "10 (펌웨어 다시 올리는 중)" "몇 초 뒤 다시 실행해 주세요" ;;
        4) fail "드라이버 상태" "4 (펌웨어 다운로드 실패)" "펌웨어 종류와 SDIO 오류를 확인해 주세요" ;;
        5) fail "드라이버 상태" "5 (펌웨어 초기화 실패)" "펌웨어 종류와 보정 데이터 설정을 확인해 주세요" ;;
        6) fail "드라이버 상태" "6 (송신 타임아웃)" ;;
        7) fail "드라이버 상태" "7 (Wi-Fi 멈춤)" ;;
        8) fail "드라이버 상태" "8 (스캔 타임아웃)" ;;
        9) fail "드라이버 상태" "9 (펌웨어 덤프 중)" ;;
        11) fail "드라이버 상태" "11 (펌웨어 복구 실패)" ;;
        12) fail "드라이버 상태" "12 (비상 온도 도달)" "모듈이 너무 뜨거워 드라이버가 펌웨어를 리셋했어요. 방열과 주변 온도를 확인해 주세요" ;;
        *) warn "드라이버 상태" "$WS (모르는 값)" ;;
    esac
fi

# 드라이버가 실제로 요청한 이름을 먼저 믿고, 로그가 없으면 설정 파일을 본다.
FW=$(lg 'Request firmware: .*9098.*\.bin' | tail -n 1 | sed 's/.*Request firmware: *//; s/[[:space:]]*$//')
FWSRC="드라이버 로그"
if [ -z "$FW" ]; then
    for c in cts/wifi_mod_para.conf nxp/wifi_mod_para.conf; do
        [ -r "$R/lib/firmware/$c" ] || continue
        FW=$(awk '/^[[:space:]]*SD9098_0[[:space:]]*=/{b=1;next} b&&/}/{exit} b&&/^[[:space:]]*fw_name=/{sub(/^[[:space:]]*fw_name=/,"");sub(/[[:space:]]*$/,"");print;exit}' "$R/lib/firmware/$c")
        [ -z "$FW" ] || { FWSRC="설정 파일 $c"; break; }
    done
fi
if [ -z "$FW" ]; then
    na "펌웨어 파일" "어떤 파일을 쓰는지 찾지 못했어요" "부팅 로그를 -l 로 넘겨 주세요"
else
    case "${FW##*/}" in
        sd9098_wlan*) T="Wi-Fi 전용" ;;
        sduart9098*|sdiouart9098*|sdsd9098*) T="Wi-Fi+BT 콤보" ;;
        pcie*) T="PCIe용" ;;
        *) T="종류 모름" ;;
    esac
    if [ ! -s "$R/lib/firmware/$FW" ]; then fail "펌웨어 파일" "$FW 이 /lib/firmware 에 없거나 비었어요 ($FWSRC)"
    elif [ "$T" = "PCIe용" ]; then fail "펌웨어 파일" "$FW 은 PCIe용이에요 ($FWSRC)" "SDIO용 펌웨어로 바꿔 주세요"
    else ok "펌웨어 파일" "$FW, $T ($FWSRC)"; fi
fi
if [ -n "$LOGSRC" ]; then
    A=$(lc 'WLAN FW is active')
    D='Fail download FW|wlan_dnld_fw fail|FW failed to be active in time|woal_request_fw failed|request firmware failed|sdio_enable_func\(\) failed|cmd53 (write|read) error=|CMD53 .*cmd_error|Firmware Init Failed'
    n=$(lc "$D")
    if [ "$A" -gt 0 ]; then ok "펌웨어 기동 로그" "WLAN FW is active 있음"
    elif [ "$WS" = 0 ]; then info "펌웨어 기동 로그" "문구는 없지만 드라이버 상태는 정상이에요"
    elif [ "$LOG_FULL" = 1 ]; then fail "펌웨어 기동 로그" "WLAN FW is active 가 없어요" "펌웨어 다운로드 단계까지 못 갔어요"
    else na "펌웨어 기동 로그" "남은 로그에서 찾지 못했어요"; fi
    if [ "$n" -gt 0 ]; then
        warn "드라이버 로그 오류" "$n줄, 마지막: $(lg "$D" | tail -n 1 | sed 's/^\[[^]]*\] *//')" "부팅 뒤 누적이에요. -v 로 전체를 볼 수 있어요"
        raw "$(lg "$D" | tail -n 20)"
    elif [ "$LOG_FULL" = 1 ]; then ok "드라이버 로그 오류" "다운로드와 CMD53 오류 없음"
    else na "드라이버 로그 오류" "남은 로그에는 없지만 부팅 초반이 빠져 있어요"; fi
fi

# ── 5. 인터페이스 ───────────────────────────────────────────────────────
sect "Wi-Fi 인터페이스"
IFS_FOUND=""
for d in "$R"/sys/class/net/mlan*; do [ -e "$d" ] && IFS_FOUND="$IFS_FOUND ${d##*/}"; done
MU=/usr/local/bin/mlanutl; [ -x "$MU" ] || MU=$(command -v mlanutl 2>/dev/null)
if [ -z "$IFS_FOUND" ]; then
    fail "인터페이스" "mlan0, mlan1 이 없어요" "위의 카드 인식과 드라이버 항목부터 봐 주세요"
else
    if [ -n "$FN1" ] && [ ! -e "$R/sys/class/net/mlan0" ]; then
        warn "mlan0" "첫 번째 기능($FN1)은 있는데 인터페이스가 없어요" "드라이버 로그에서 인터페이스 생성 오류를 확인해 주세요"
    fi
    if [ -n "$FN2" ] && [ ! -e "$R/sys/class/net/mlan1" ]; then
        warn "mlan1" "두 번째 기능($FN2)은 있는데 인터페이스가 없어요" "mlan1을 안 쓰도록 설정했다면 괜찮아요. 쓴다면 드라이버 로그를 확인해 주세요"
    fi
    first=1
    for i in $IFS_FOUND; do
        n="$R/sys/class/net/$i"
        st=$(rd "$n/operstate"); ma=$(rd "$n/address"); fl=$(rd "$n/flags")
        up=알수없음
        case "$fl" in 0x*) if [ $((fl & 1)) = 1 ]; then up=켜짐; else up=꺼짐; fi ;; esac
        case "$ma" in
            "") na "$i" "MAC 주소를 읽지 못했어요 ($up, operstate ${st:-모름})" ;;
            00:00:00:00:00:00) fail "$i" "MAC 주소가 없어요 ($up, operstate ${st:-모름})" ;;
            *) case "$up" in
                켜짐)
                    case "$st" in
                        up) ok "$i" "켜짐, 링크 있음, MAC $ma" ;;
                        "") na "$i" "켜져 있지만 operstate를 읽지 못했어요, MAC $ma" ;;
                        unknown) ok "$i" "켜짐, 드라이버가 링크 상태를 알리지 않음(operstate unknown), MAC $ma" ;;
                        *) ok "$i" "켜짐, 링크 없음(operstate $st), MAC $ma" ;;
                    esac ;;
                꺼짐) warn "$i" "꺼져 있어요, MAC $ma" "안 쓰는 인터페이스면 괜찮아요. 쓴다면 ip link set $i up" ;;
                *) na "$i" "켜졌는지 읽지 못했어요, MAC $ma" ;;
               esac ;;
        esac
        # 드라이버가 비정상이면 펌웨어에 묻는 명령은 멈출 수 있어 건너뛴다.
        [ "$WS" = 0 ] || continue
        if [ "$first" = 1 ]; then
            first=0
            if [ -z "$MU" ]; then na "펌웨어 버전" "mlanutl이 없어요"
            else
                FV=$(bounded "$MU" "$i" version | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.p[0-9]+(\.[0-9]+)?' | sed -n 1p)
                if [ -n "$FV" ]; then info "펌웨어 버전" "$FV"
                else na "펌웨어 버전" "mlanutl $i version 에서 값을 못 얻었어요"; fi
            fi
        fi
        # 연결 판정은 wlan_link_lib.sh 와 같은 규칙이다(iw link 를 쓰지 않는다): COMPLETED 이고
        # BSSID 가 0이 아니거나, station dump 에 Station 이 있으면 연결로 본다. 단독으로 복사해
        # 돌릴 수 있고 조회마다 시간 제한이 필요해 라이브러리를 불러오지 않는다.
        # 둘 다 답하지 않으면(시간 초과, 도구 없음) 미연결이 아니라 확인불가다.
        S=""; CONN=0; ANS=0
        if have wpa_cli; then
            W=$(bounded wpa_cli -i "$i" status)
            WST=$(printf '%s\n' "$W" | sed -n 's/^wpa_state=//p' | sed -n 1p)
            BS=$(printf '%s\n' "$W" | sed -n 's/^bssid=//p' | sed -n 1p)
            FQ=$(printf '%s\n' "$W" | sed -n 's/^freq=//p' | sed -n 1p)
            if [ "$WST" = COMPLETED ] && [ -n "$BS" ] && [ "$BS" != 00:00:00:00:00:00 ]; then
                CONN=1; S="${FQ:+, $FQ MHz}"
            elif [ -n "$WST" ]; then S=", wpa_state=$WST"; fi
            [ -z "$WST" ] || ANS=1
        fi
        if have iw; then
            Q=$(bounded iw dev "$i" station dump) && ANS=1
            if printf '%s\n' "$Q" | grep -q '^Station '; then
                [ "$CONN" = 1 ] || S=""
                CONN=1
                SG=$(printf '%s\n' "$Q" | sed -n 's/^[[:space:]]*signal:[[:space:]]*\(-*[0-9]*\).*/\1/p' | sed -n 1p)
                S="$S${SG:+, 신호 $SG dBm}"
            fi
        fi
        if [ "$CONN" = 1 ]; then info "$i 연결" "연결됨$S"
        elif [ "$ANS" = 1 ]; then info "$i 연결" "연결 안 됨$S"
        else na "$i 연결" "wpa_cli와 iw가 모두 답하지 않아 연결 여부를 몰라요" "잠시 뒤 다시 실행하고, 계속되면 드라이버와 wpa_supplicant 상태를 확인해 주세요"; fi
    done
    if [ -n "$WS" ] && [ "$WS" != 0 ]; then info "펌웨어 조회" "드라이버 상태가 정상이 아니라 건너뛰었어요"; fi
fi

# ── 요약 ────────────────────────────────────────────────────────────────
sect "요약"
printf '정상 %s, 주의 %s, 실패 %s, 확인불가 %s\n' "$N_OK" "$N_WARN" "$N_FAIL" "$N_NA"
[ "$SPEED_OK" = 4 ] && printf 'SDIO 속도는 목표(%s)에 맞아요.\n' "$WANT"
if [ "$N_FAIL" -gt 0 ]; then echo "위에서부터 첫 [실패] 항목부터 보시면 돼요."; exit 1; fi
[ "$N_WARN" -gt 0 ] && exit 2
[ "$N_NA" -gt 0 ] && { echo "읽지 못한 항목이 있어 정상이라고 볼 수 없어요."; exit 3; }
exit 0
