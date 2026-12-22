#!/bin/bash
# diag-9098-sdio.sh 판정 테스트.
# 가짜 /sys, /proc, /lib/firmware(WLAN_CHECK_ROOT)와 명령 셰임으로 비-root 에서 실행하고,
# 경우마다 판정 문구와 종료 코드를 sh, bash, busybox(있을 때) 로 확인한다.
# 사용: bash diag-9098-sdio_test.sh   (성공 시 exit 0)
set -uo pipefail

# grep 3.7(Ubuntu 22.04)은 UTF-8 로캘에서 '.' 이 '핀' 같은 일부 한글과 맞지 않는다.
# 점검 스크립트와 같은 C 로캘로 고정해 시험 결과가 실행 환경의 로캘에 따라 달라지지 않게 한다.
export LC_ALL=C

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DIAG="$SCRIPT_DIR/diag-9098-sdio.sh"

PASS_COUNT=0
FAIL_COUNT=0
log_pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo "[PASS] $*"; }
log_fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); echo "[FAIL] $*"; }

if [ ! -x "$DIAG" ]; then echo "missing/not-executable: $DIAG" >&2; exit 1; fi

WORK=$(mktemp -d)
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

SHELLS=("sh" "bash")
if command -v busybox >/dev/null 2>&1; then SHELLS+=("busybox sh"); fi

# busybox 는 빌드에 따라(busybox-static 등) 내장 dmesg, id 를 PATH 의 셰임보다 먼저 쓴다.
# 함수는 내장 명령보다 앞서므로, busybox 에서는 셰임을 부르는 함수를 정의한 뒤 스크립트를 읽어 들인다.
# shellcheck disable=SC2016  # 안쪽 셸이 펼친다
BB_WRAP='dmesg() { "$WLAN_CHECK_ROOT/bin/dmesg" "$@"; }; id() { "$WLAN_CHECK_ROOT/bin/id" "$@"; }; . "$0"'

run_diag() { # <셸> <root> [옵션...]
  local sh=$1 root=$2; shift 2
  local -a cmd=("$sh" "$DIAG")
  if [ "$sh" = "busybox sh" ]; then cmd=(busybox sh -c "$BB_WRAP" "$DIAG"); fi
  PATH="$root/bin:$PATH" WLAN_CHECK_ROOT="$root" WLAN_CHECK_TIMEOUT=1 "${cmd[@]}" "$@"
}

BOOT='[    0.000000] Booting Linux on physical CPU 0x0000000000 [0x412fd050]'

shim() { # <root> <명령> <본문>
  printf '#!/bin/sh\n%s\n' "$3" >"$1/bin/$2"; chmod +x "$1/bin/$2"
}

# SDR104 로 붙고 AP 에 연결된 정상 보드. 경우마다 여기서 한 곳씩 바꾼다.
mk() { # <이름>  → 전역 r, sys, ios
  r="$WORK/$1"; sys="$r/sys"; ios="$sys/kernel/debug/mmc2/ios"
  local host="$sys/class/mmc_host/mmc2/device/of_node" d f k n
  mkdir -p "$sys"/{devices/soc0,bus/sdio/devices,kernel/debug/mmc2,module/mlan,module/moal,class/net/mlan0,class/net/mlan1} \
    "$host" "$r/proc/mwlan" "$r/lib/firmware/cts" "$r/bin"
  echo i.MX93 >"$sys/devices/soc0/soc_id"
  for f in 1:0x914d 2:0x914e; do
    d="$sys/bus/sdio/devices/mmc2:0001:${f%%:*}"; mkdir "$d"
    echo 0x02df >"$d/vendor"; echo "${f#*:}" >"$d/device"
  done
  cat >"$ios" <<'IOS'
clock:		208000000 Hz
actual clock:	200000000 Hz
vdd:		21 (3.3 ~ 3.4 V)
bus mode:	2 (push-pull)
chip select:	0 (don't care)
power mode:	2 (on)
bus width:	2 (4 bits)
timing spec:	6 (sd uhs SDR104)
signal voltage:	1 (1.80 V)
driver type:	0 (driver type B)
IOS
  echo 0x000f0008 >"$sys/kernel/debug/mmc2/caps"
  for k in "Command Timeout Occurred" "Command CRC Errors Occurred" "Data Timeout Occurred" \
           "Data CRC Errors Occurred" "Auto-Cmd Error Occurred" "ADMA Error Occurred" \
           "Tuning Error Occurred" "CMDQ RED Errors" "Request Timedout"; do
    printf '# %s:\t %d\n' "$k" 0
  done >"$sys/kernel/debug/mmc2/err_stats"
  printf 'default\0state_100mhz\0state_200mhz\0sleep\0' >"$host/pinctrl-names"
  echo 552.p22 >"$sys/module/mlan/version"; echo 552.p22 >"$sys/module/moal/version"
  echo 0 >"$r/proc/mwlan/wifi_status"
  cat >"$r/proc/interrupts" <<'IRQ'
           CPU0       CPU1
 11:       1000       2000     GICv3  30 Level     arch_timer
107:      55000          0     GICv3 237 Level     mmc2
108:       9000          0     GICv3 118 Level     mmc0
IRQ
  echo fw >"$r/lib/firmware/cts/sd9098_wlan_v1.bin"
  printf '#SD9098_0 comment\nPCIE9098_0 = {\n\tfw_name=cts/pcie9098_v1.bin\n}\nSD9098_0 = {\n\tdrv_mode=1\n\tfw_name=cts/sd9098_wlan_v1.bin  \n}\n' \
    >"$r/lib/firmware/cts/wifi_mod_para.conf"
  for n in 0 1; do
    d="$sys/class/net/mlan$n"
    echo up >"$d/operstate"; echo 0x1003 >"$d/flags"; echo "02:00:00:00:01:0$n" >"$d/address"
  done
  cat >"$r/log" <<LOG
$BOOT
[    2.1] mmc2: new ultra high speed SDR104 SDIO card at address 0001
[    9.1] vendor=0x02DF device=0x914D class=0 function=1
[    9.2] Request firmware: cts/sd9098_wlan_v1.bin
[    9.9] WLAN FW is active
LOG
  # 시험을 돌리는 PC 의 권한과 커널 로그가 섞이지 않게 id, journalctl 도 가로챈다.
  shim "$r" id 'echo 0'
  shim "$r" journalctl 'exit 1'
  shim "$r" dmesg "cat '$r/log'"
  shim "$r" wpa_cli 'printf "bssid=02:00:00:00:00:02\nfreq=5240\nwpa_state=COMPLETED\n"'
  shim "$r" iw 'printf "Station 02:00:00:00:00:02 (on mlan0)\n\tsignal:  \t-49 dBm\n"'
  shim "$r" mlanutl 'echo "Version string received: SD9098-17.92.1.p149.159-MM6X17552.p22-GPL-(FP92)"'
}

# 판정 확인. 패턴 앞의 ! 는 '나오면 안 된다'. ARGS 배열이 있으면 옵션으로 넘긴다.
ARGS=()
ck() { # <설명> <이름> <종료 코드> <패턴>...
  local desc=$1 root="$WORK/$2" want=$3 sh out rc err p; shift 3
  for sh in "${SHELLS[@]}"; do
    err=""
    out=$(run_diag "$sh" "$root" ${ARGS[@]+"${ARGS[@]}"} 2>"$root/stderr"); rc=$?
    [ "$rc" = "$want" ] || err="rc=$rc (expected $want)"
    if [ "$want" != 64 ] && [ -s "$root/stderr" ]; then err="$err stderr=$(head -n 2 "$root/stderr")"; fi
    for p in "$@"; do
      case "$p" in
        '!'*) if grep -qE -- "${p#!}" <<<"$out"; then err="$err unwanted[${p#!}]"; fi ;;
        *) grep -qE -- "$p" <<<"$out" || err="$err missing[$p]" ;;
      esac
    done
    if [ -z "$err" ]; then log_pass "$desc ($sh)"; else log_fail "$desc ($sh): $err"; fi
  done
}

echo "=== diag-9098-sdio.sh tests ==="

mk good
before=$(cd "$r" && find . -type f ! -name stderr -exec md5sum {} + | sort)
ck "정상 보드는 모두 정상" good 0 '정상.*속도 모드: SDR104' '정상.*버스 클럭: 200 MHz' '정상.*mlan0: 켜짐, 링크 있음' \
  '17\.92\.1\.p149\.159' 'mlan0 연결: 연결됨, 5240 MHz, 신호 -49 dBm' '정상.*mlan1: 켜짐' \
  'SDIO 속도는 목표\(sdr104\)에 맞아요' '!\[(실패|주의|확인불가)\]'
ARGS=(-m sdr50); ck "목표 sdr50 이면 SDR104 도 정상" good 0 '정상.*속도 모드: SDR104'; ARGS=()

# --- SDIO 속도 ---
mk idle; sed -i '/^actual/d' "$ios"
ck "버스가 쉬면 설정 클럭으로 본다" idle 0 '버스 클럭: 208 MHz \(설정값'
mk sdr50
sed -i 's/6 (sd uhs SDR104)/5 (sd uhs SDR50)/; s/^clock.*/clock:\t\t100000000 Hz/; s/^actual.*/actual clock:\t100000000 Hz/' "$ios"
ck "목표 sdr104 인데 SDR50 이면 주의" sdr50 2 '주의.*속도 모드: SDR50' '!\[실패\]'
ARGS=(-m sdr50); ck "목표 sdr50 이면 SDR50 은 정상" sdr50 0 '정상.*속도 모드: SDR50'; ARGS=()
mk hs
sed -i 's/6 (sd uhs SDR104)/2 (sd high-speed)/; s/^clock.*/clock:\t\t50000000 Hz/; s/^actual.*/actual clock:\t50000000 Hz/; s/1 (1.80 V)/0 (3.30 V)/' "$ios"
sed -i '2i [    2.0] mmc2: Skipping voltage switch' "$r/log"
ck "3.3V high-speed 에 머물면 실패" hs 1 '실패.*속도 모드: sd high-speed' '실패.*신호 전압: 3\.30' '주의.*커널 로그 오류: mmc2 관련 1줄.*Skipping voltage'
mk no18; touch "$sys/class/mmc_host/mmc2/device/of_node/no-1-8-v"; echo 0x00000008 >"$sys/kernel/debug/mmc2/caps"
ck "DT no-1-8-v 와 컨트롤러 미지원은 실패" no18 1 '실패.*no-1-8-v' '실패.*컨트롤러 지원'
mk nopin; printf 'default\0' >"$sys/class/mmc_host/mmc2/device/of_node/pinctrl-names"
ck "고속 핀 상태가 없으면 실패" nopin 1 '실패.*없는 상태: state_100mhz state_200mhz'
mk lowclk; sed -i 's/^actual.*/actual clock:\t133333333 Hz/' "$ios"
ck "SDR104 치고 낮은 클럭은 주의" lowclk 2 '주의.*버스 클럭: 133 MHz' '정상.*속도 모드' '!목표\(sdr104\)에 맞아요'
mk onebit; sed -i 's/2 (4 bits)/0 (1 bits)/' "$ios"
ck "1비트 버스는 실패" onebit 1 '실패.*버스 폭: 1 bits' '정상.*속도 모드' '!목표\(sdr104\)에 맞아요'

# --- 오류 흔적 ---
mk crc
sed -i 's/^\(# Data CRC.*\) 0/\1 37/; s/^\(# Tuning.*\) 0/\1 2/; s/^\(# Command Timeout.*\) 0/\1 9/' "$sys/kernel/debug/mmc2/err_stats"
ck "CRC, 튜닝 오류는 주의, 명령 타임아웃은 제외" crc 2 '주의.*Data CRC Errors Occurred=37, Tuning Error Occurred=2' '!Timeout Occurred=9'
mk oddstats; printf 'crc_errors=0\ntuning_errors=0\n' >"$sys/kernel/debug/mmc2/err_stats"
ck "err_stats 형식이 다르면 0 이라 하지 않는다" oddstats 3 '확인불가.*오류 카운터: err_stats 형식을 해석하지 못했어요 \(2줄\)' '!정상.*오류 카운터'
mk partstats; sed -i 's/^\(# Data CRC.*\) 0/\1 -5/' "$sys/kernel/debug/mmc2/err_stats"
ck "err_stats 한 줄만 못 읽어도 확인불가" partstats 3 '확인불가.*오류 카운터.*\(1줄\)'

# --- 카드 인식 ---
mk nocard; rm -rf "$sys"/bus/sdio/devices/* "$sys"/class/net/mlan* "$r/proc/mwlan"
printf '%s\n' "$BOOT" '[ 2.0] mmc2: error -110 whilst initialising SDIO card' \
  '[ 2.1] mmc2: Failed to initialize a non-removable card' >"$r/log"
ck "카드가 없으면 속도를 정상이라 하지 않는다" nocard 1 '실패.*9098 인식: mmc2 에 9098이 없어요' '확인불가.*속도 모드: 카드가 없어' \
  '!정상.*속도 모드' '실패.*인터페이스' '커널 로그 오류: mmc2 관련 2줄'
mk nohost; rm -rf "$sys"/bus/sdio/devices/* "$sys/class/mmc_host/mmc2"
ck "컨트롤러가 없으면 실패" nohost 1 '컨트롤러 자체가 없어요'
mk slot1; mv "$sys/bus/sdio/devices/mmc2:0001:1" "$sys/bus/sdio/devices/mmc1:0001:1"; rm -r "$sys/bus/sdio/devices/mmc2:0001:2"
mv "$sys/kernel/debug/mmc2" "$sys/kernel/debug/mmc1"; mv "$sys/class/mmc_host/mmc2" "$sys/class/mmc_host/mmc1"
sed -i s/mmc2/mmc1/ "$r/proc/interrupts" "$r/log"
ck "다른 슬롯을 스스로 찾고 두 번째 기능 누락은 주의" slot1 2 'SDIO 속도 \(mmc1\)' '정상.*SDR104' '주의.*두 번째 기능'

# --- 드라이버와 펌웨어 ---
mk fwfail; echo 4 >"$r/proc/mwlan/wifi_status"
sed -i 's/.*WLAN FW is active/[ 9.9] WLAN: Fail download FW with nowwait: 1/' "$r/log"
ck "펌웨어 다운로드 실패, 펌웨어 조회는 건너뛴다" fwfail 1 '실패.*드라이버 상태: 4' '실패.*펌웨어 기동 로그' '주의.*드라이버 로그 오류' '건너뛰었어요' '!신호 -49'
mk hot; echo 12 >"$r/proc/mwlan/wifi_status"
ck "비상 온도 도달은 실패" hot 1 '실패.*드라이버 상태: 12 \(비상 온도 도달\)' '!모르는 값'
mk nofw; rm "$r/lib/firmware/cts/sd9098_wlan_v1.bin"
ck "펌웨어 파일이 없으면 실패" nofw 1 '실패.*펌웨어 파일'
mk combo; sed -i 's/sd9098_wlan_v1/sduart9098_combo_v1/' "$r/log"; echo x >"$r/lib/firmware/cts/sduart9098_combo_v1.bin"
ck "콤보 펌웨어를 구분한다" combo 0 'Wi-Fi\+BT 콤보'
mk nodrv; rm -rf "$sys/module/moal" "$r/proc/mwlan" "$sys"/class/net/mlan*
ck "moal 이 없으면 실패" nodrv 1 '실패.*모듈 moal' '확인불가.*드라이버 상태'
mk hang; shim "$r" mlanutl 'exec sleep 30'
ck "멈춘 펌웨어 조회는 시간 제한으로 끝난다" hang 3 '확인불가.*펌웨어 버전'

# --- 인터페이스와 연결 (wlan_link_lib.sh 와 같은 규칙) ---
mk ifdown; echo 0x1002 >"$sys/class/net/mlan0/flags"
ck "꺼진 인터페이스는 주의" ifdown 2 '주의.*mlan0: 꺼져'
mk nomlan1; rm -r "$sys/class/net/mlan1"
ck "두 번째 기능은 있는데 mlan1 이 없으면 주의" nomlan1 2 '주의.*mlan1: 두 번째 기능\(mmc2:0001:2\)은 있는데 인터페이스가 없어요' '정상.*mlan0'
mk nomlan0; rm -r "$sys/class/net/mlan0"
ck "첫 번째 기능은 있는데 mlan0 이 없으면 주의" nomlan0 2 '주의.*mlan0: 첫 번째 기능' '정상.*mlan1'
mk nooper; rm "$sys/class/net/mlan0/operstate"
ck "operstate 를 못 읽으면 확인불가" nooper 3 '확인불가.*mlan0: 켜져 있지만 operstate' '!정상.*mlan0:' '!모름'
mk nomac; rm "$sys/class/net/mlan0/address"
ck "MAC 을 못 읽으면 확인불가" nomac 3 '확인불가.*mlan0: MAC 주소를 읽지 못했어요'
mk nolink; echo dormant >"$sys/class/net/mlan0/operstate"
shim "$r" wpa_cli 'echo wpa_state=SCANNING'; shim "$r" iw 'exit 0'
ck "미연결은 판정하지 않고 알린다" nolink 0 'mlan0: 켜짐, 링크 없음\(operstate dormant\)' 'mlan0 연결: 연결 안 됨, wpa_state=SCANNING'
mk zerobssid; shim "$r" wpa_cli 'printf "bssid=00:00:00:00:00:00\nwpa_state=COMPLETED\n"'; shim "$r" iw 'exit 0'
ck "BSSID 가 0 이면 COMPLETED 여도 연결이 아니다" zerobssid 0 '연결 안 됨, wpa_state=COMPLETED' '!연결됨'
mk linkhang; shim "$r" wpa_cli 'exec sleep 30'; shim "$r" iw 'exec sleep 30'
ck "wpa_cli 와 iw 가 모두 시간 초과면 확인불가" linkhang 3 '확인불가.*mlan0 연결' '확인불가.*mlan1 연결' '!연결 안 됨'
mk linkerr; shim "$r" wpa_cli 'exit 1'; shim "$r" iw 'exit 1'
ck "wpa_cli 와 iw 가 모두 실패해도 확인불가" linkerr 3 '확인불가.*mlan0 연결' '!연결 안 됨'
mk nosta; shim "$r" wpa_cli 'exit 1'; shim "$r" iw 'exit 0'
ck "iw 가 빈 목록을 답하면 연결 안 됨" nosta 0 'mlan0 연결: 연결 안 됨$'
mk staonly; shim "$r" wpa_cli 'exit 1'
ck "wpa_cli 가 답하지 않으면 station dump 로 본다" staonly 0 'mlan0 연결: 연결됨, 신호 -49 dBm'

# --- 읽지 못한 값은 정상이라 하지 않는다 ---
mk rotated; printf '[ 99.] something\n' >"$r/log"
ck "부팅 로그가 밀려나면 로그 판정은 확인불가" rotated 3 '확인불가.*커널 로그 오류' '재부팅 직후 다시 실행' '정상.*펌웨어 파일.*설정 파일 cts' '!\[실패\]'
mk nodbg; rm -rf "$sys/kernel/debug/mmc2"
ck "debugfs 가 없으면 확인불가" nodbg 3 '확인불가.*속도 모드' '확인불가.*오류 카운터' '!정상.*속도 모드' '정상이라고 볼 수 없어요'
mk nolog; shim "$r" dmesg 'exit 1'
ck "커널 로그를 못 읽으면 확인불가" nolog 3 '확인불가.*커널 로그'
ARGS=(-l "$WORK/good/log"); ck "-l 로 저장한 로그를 읽는다" nolog 0 '정상.*커널 로그 오류'; ARGS=()
mk nonroot; shim "$r" id 'echo 1000'
ck "root 가 아니면 확인불가로 알린다" nonroot 3 '확인불가.*실행 권한'

# --- 옵션 ---
for bad in "-m sdr999" "-s mmcx" "-s mmc" "-s mmc2x" "-l $WORK/none" "extra"; do
  read -r -a ARGS <<<"$bad"
  ck "잘못된 옵션 거부: ${bad/$WORK\//}" good 64
done
ARGS=(-s mmc12); ck "지정한 슬롯에 카드가 없으면 실패" good 1 'SDIO 속도 \(mmc12\)'; ARGS=()

after=$(cd "$WORK/good" && find . -type f ! -name stderr -exec md5sum {} + | sort)
if [ "$before" = "$after" ]; then log_pass "점검이 파일을 바꾸거나 만들지 않는다"
else log_fail "점검이 파일을 바꿨다"; fi

echo "=== PASS=$PASS_COUNT FAIL=$FAIL_COUNT ==="
[ "$FAIL_COUNT" -eq 0 ]
