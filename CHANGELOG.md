# Changelog

wlan-proc 패키지의 상세 변경 이력입니다. 버전당 한 줄 요약과 전체 버전 목록은
`dist/wlan/DEBIAN/control`의 Description 필드를 참조하세요.

## Unreleased

- **설치 중 파일 복사가 실패하면 옛 파일을 지키고, 설치 끝에 빠진 파일을 알린다**(#653, SemVer patch)
  - 전에는 `postinst` 가 설정 파일 복사의 결과를 확인하지 않았다. 공간이 모자라면 옛 파일이 잘린 채 남았고 설치는 성공으로 끝났다.
  - 이제 새 파일을 옆에 다 쓴 뒤 바꿔 넣는다. 실패하면 옛 파일을 그대로 두고 다음 단계로 넘어간다. 설치가 어느 단계에서 끝나든 빠진 파일의 이름을 화면 마지막 줄과 시스템 로그에 남기고 1 로 끝난다. 이때 `dpkg` 상태는 `half-configured` 이고, 공간을 비운 뒤 다시 설치하면 정상으로 돌아온다.
  - 운영자가 `/dev/null` 링크로 막아 둔 설정 파일은 건드리지 않는다.
  - 모두 성공하면 설치된 파일의 내용·권한과 종료 코드는 전과 같다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_postinst_copy_failure.py`.
- **`wifi` 가 틀린 명령을 짚어 주고, 저장한 설정이 언제 적용되는지 알린다**(#650, SemVer patch)
  - 전에는 명령을 잘못 치면 도움말 71줄 전체가 나왔고, 어느 단어가 틀렸는지는 나오지 않았다. 이제 틀린 단어와 그 명령의 도움말만 표준 오류로 나온다. 종료 코드는 그대로 1 이다.
  - `wifi help`, `wifi -h`, `wifi --help` 는 전체 도움말을 내고 0 으로 끝난다. 인자 없는 `wifi` 는 전처럼 전체 도움말을 내고 1 로 끝난다.
  - 저장만 하는 명령 16개가 적용 시점을 표준 오류로 한 줄 알린다. 예를 들어 `wifi 0 psk <값>` 은 `Apply: 'wifi 0 restart' or reboot.` 을 낸다. 저장하지 못했으면 내지 않는다. 표준 출력과 종료 코드는 그대로다.
  - 저장해도 쓰이지 않는 값이면 그 사실을 알린다. 출하 설정에서는 인터페이스마다 `STANDARD` 가 있어 `wifi stand` 로 바꾼 전역 값이 쓰이지 않는다. `wifi 0 config` 로 바꾼 `net_rx` 같은 값은 부팅 때 `wifi_init_conf.json` 의 값으로 다시 쓰인다.
  - 꺼진 인터페이스는 켜야 적용된다고 알리고, 유선(eth0)에 준 CAL·STANDARD 는 쓰이지 않는다고 알린다. 제조 모드에서 무시되는 값은 따로 알리지 않는다.
  - README 가 아무도 읽지 않는 `bridge_init.conf` 대신 `wifi_init_conf.json` 의 `wbridge` 절을 가리킨다. 패키지에 없는 `wifi-dumb` 안내와 0.4.0 에서 멈춘 버전 이력을 뺀다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_cli_guidance.py`.
- **`wifi` 명령을 잘못 쳐도 비밀번호가 시스템 로그에 남지 않는다**(#651, SemVer patch)
  - 전에는 `wifi psk <비밀번호>` 처럼 인터페이스를 빠뜨리거나 `wifi 0 pks <비밀번호>` 처럼 잘못 치면 비밀번호가 `/var/log/cantops/logger.log` 에 남았다. `wifi 0 key <비밀번호>`, `wifi 0 connect <SSID> <비밀번호>` 도 같았다.
  - 모르는 명령은 받은 단어를 남기지 않는다. `psk`·`key`·`password` 같은 이름 뒤는 모두 가린다. 그 밖의 단어는 8바이트보다 짧거나 주소·파일 이름처럼 뜻을 아는 모양일 때만 남긴다(WPA 비밀번호는 8바이트 이상이다). 도움말에 있는 바른 명령의 로그는 전과 같다.
  - `wifi 0 config psk <값>` 은 드라이버 설정이 아니므로 저장하지 않고 `wifi 0 psk` 를 안내하며 1 로 끝난다. 전에는 드라이버 설정 파일과 로그에 값이 남았다.
  - `config` 의 값과, `mac base`·`br route`·`connectraw` 에 준 잘못된 값은 하위 스크립트도 로그에 남기지 않는다. 화면에는 전처럼 나온다.
  - 이미 남은 비밀번호는 지우지 않는다. 의심되면 `wifi log clear all` 로 로그를 지우거나 비밀번호를 바꾼다.
  - 남는 한계: SSID 자리에 비밀번호를 치면 SSID 와 구별할 수 없어 로그에 남는다. `connectraw` 는 띄어 쓴 단어를 모두 SSID 로 받는다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_command_log.py`.
- **펌웨어 복구 도중 무선 장치가 잠깐 나타났다 사라져도 무선이 돌아온다**(#656, SemVer patch)
  - 무선 MAC 을 지정한 설정(유선 장치의 MAC 을 쓰는 `mac_mode=dynamic` 포함)에서 생긴다. 전에는 그 순간에 다시 시작된 `wpa_supplicant@mlanN` 이 MAC 확인(`wlan_mac_ready.sh`)에서 건너뛰기로 끝나 꺼진 채 남았다. 진짜 장치가 돌아와도 켜지지 않았고, 브리지와 로거도 함께 꺼져 있었다. 재부팅해야 풀렸다.
  - 장치를 확인하지 못한 경우는 실패(종료 코드 255)로 알려 systemd 가 다시 시도하게 한다. 장치가 없거나, MAC 을 읽지 못하거나, MAC 이 다르거나, `wifi_init` 의 상태나 `.link` 파일을 읽지 못한 때다. MAC 이 확인되지 않은 장치로는 전처럼 시작하지 않는다.
  - MAC 초기화가 막혀 일부러 시작하지 않는 경우(`mac-contract-blocked`, `wifi_init` 종료 코드 78)는 전처럼 건너뛴다.
  - 장치를 끝내 확인하지 못하면 유닛이 `failed` 로 보인다(5분에 10번까지 시도). 전에는 `inactive` 였다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_init_mac.py`.
- **무선 칩의 한쪽 MAC 이 시작하지 못해도 드라이버가 카드를 다시 인식시켜 되살린다**(#659, wlan-driver-v2 #206·#212, SemVer patch)
  - 패키지 드라이버 고정이 da4ce21(0.8.21)에서 3fa0a92 로 바뀐다(moal srcversion E68EAA47… → 6A0061D2…). `mlan_imx93.ko`, `mlanutl_imx93`, 펌웨어는 그대로다. 재부팅해야 새 드라이버가 올라온다.
  - 전에는 펌웨어 복구 중에 한쪽 MAC 이 시작하지 못하면 카드를 다시 인식시키지 못해 무선 인터페이스가 사라진 채 남을 수 있었다(0.8.21 의 알려진 문제). 이제 3번까지 다시 인식시킨다. 둘째 MAC 때문에 첫째까지 멈췄으면 한 번 더 인식시켜 첫째만 띄운다.
  - 첫째 MAC 이 끝내 시작하지 못하면 둘째도 띄우지 않는다. `mlan0` 과 `mlan1` 이 모두 없고 드라이버는 더 시도하지 않는다. 모듈을 다시 올리거나 재부팅해야 돌아온다.
  - 펌웨어가 답하지 않아 시작하지 못한 MAC 은 `mlan0` 을 만들지 않는다. 전에는 쓸 수 없는 `mlan0` 이 잠깐 나타났다 사라졌고, 이것이 무선이 꺼진 채 남는 계기가 됐다(#656). 이제 첫째 MAC 이 실패하면 카드를 다시 인식해 시작할 때까지 `mlan0` 과 `mlan1` 이 모두 없다. 실패한 시작마다 커널 메모리에 남던 버퍼도 해제한다.
  - 달라지는 동작: 카드를 다시 인식시키는 일이 2분 안의 간격으로 이어지면, 매번 회복되던 카드도 네 번째에는 둘째 MAC 이, 그다음에는 첫째 MAC 도 빠진다. 끝없이 되풀이하는 것을 막는 기준이다.
  - 2026-12-27 랩 보드에서 0.8.21 의 모듈만 바꾸고 펌웨어의 답을 일부러 버려 시험했다(`mlan` 은 답을 버리는 시험용이다). 이 패키지와 같은 `moal` 로는 첫째 MAC 이 두 번 실패한 다섯 번 모두 두 MAC 이 12.8~13.8초에 돌아왔고 15.4~19.1초에 다시 연결됐다. 둘째 MAC 이 한 번 실패한 때는 7.2초에 돌아왔다. 커널 경고는 없었다.
  - 계속 실패하는 경우는 #212 를 더하기 전의 `moal` 로 같은 날 시험했다. 둘째가 계속 실패하면 25.8초에 첫째만 돌아왔다. 첫째가 계속 실패하면 두 장치가 모두 없는 채로 끝났고, `wifi_init.service` 를 다시 시작하자 24.4초에 다시 연결됐다.
  - 같은 날 이 패키지를 보드에 설치해 시험했다. 접속, 로밍, 양방향 전송은 0.8.21 과 비슷했다. 정상 복구 5번과 드라이버를 내렸다 올리기 1번이 모두 성공했다.
  - 첫째 MAC 이 계속 실패하게 만들면 약 30초 뒤 `wifi_checker@mlan0` 이 재부팅을 요청했고, 재부팅한 뒤 다시 연결됐다. 부팅할 때마다 실패하게 만들면 두 번 재부팅한 뒤 세 번째 요청은 재부팅 정책이 거절했다. 거절하고 약 6분이 지나면 다시 요청할 수 있다(코드로 확인했고, 보드에서는 약 5분까지만 봤다).
  - 남는 한계: 부팅할 때 첫 시작이 실패하면 드라이버가 펌웨어 덤프를 받는 중에 그 버퍼를 해제해, 커널 오류로 재부팅할 수 있다(wlan-driver-v2 #218). 첫 시작을 일부러 실패시킨 부팅 13번 중 2번 났다. 0.8.21 에도 같은 코드가 있다.
  - 남는 한계: 첫째 MAC 이 펌웨어를 시작하기 전에 실패하면 둘째 MAC 만 `mlan0` 이름으로 뜰 수 있다(#652). `mlan0` 을 만든 뒤에 실패하는 시작에서는 전처럼 나타났다 사라지며, 이때는 #656 의 수정이 무선을 다시 켠다.

## 0.8.21 (2026-12-27)

> SemVer **patch** — 0.8.20 이후 이슈 3건(#643·#645·#648). 설치할 때 보드 시계의 하한을 패키지를 빌드한 시각으로 바꾸고, 시계가 뒤로 가도 로밍과 주기 스캔이 멈추지 않는다. i.MX93 드라이버를 wlan-driver-v2 da4ce21 로 올린다. 설정 키와 기본값은 0.8.20 과 같다.

**업그레이드 때 달라지는 것**
- `dpkg -i` 만으로는 실행 중인 드라이버와 부팅 때 도는 유닛이 바뀌지 않는다. 재부팅해야 적용된다.
- 시각 서버에 닿지 않아 시계가 늦은 보드는 설치할 때 시계가 패키지를 빌드한 시각으로 뛴다. 로그 시각도 그만큼 건너뛴다.
- `mlanutl` 은 읽기 명령까지 관리자 권한(`CAP_NET_ADMIN`)이 있어야 실행된다. root 로 실행하는 `wifi` 명령, FTP 명령, 패키지 서비스는 그대로다(#648).

**알려진 문제**
- 펌웨어가 스스로 시작하지 못한 직후에 명령의 답까지 없으면 무선 인터페이스가 사라질 수 있다. 기본 설정에서는 `wifi_checker` 가 보드를 재부팅해 되살린다(#648, wlan-driver-v2 #206).
- 0.8.20 의 알려진 문제 두 가지는 그대로다. 펌웨어가 한 번 스스로 멈춘 원인은 모르고(wlan-driver-v2 #199), 송신 멈춤을 약한 신호에서 잘못 기록하지 않는지는 확인하지 않았다(#631).

- **설치할 때 보드 시계의 하한을 패키지를 빌드한 시각으로 바꾼다**(#643, SemVer patch)
  - 전에는 시계가 2026-01-01 이전일 때만 그 시각으로 올렸다. 시각 서버에 닿지 않는 보드는 최신 패키지를 설치해도 시계가 2026년 1월 초에 머물렀다.
  - `build.sh` 가 패키지의 `control` 에 `Build-Epoch: <초>` 한 줄을 넣고, postinst 가 `dpkg-query` 로 읽는다. 저장소의 `control` 에는 넣지 않는다. `SOURCE_DATE_EPOCH` 가 있으면 그 값을 쓴다. `dpkg-deb -f <deb> Build-Epoch` 로 볼 수 있다.
  - 시계가 이미 빌드 시각 이후이면 건드리지 않는다. 이 줄이 없거나 형식이 틀리면 2026-01-01 00:00 UTC 를 하한으로 쓴다.
  - 시간대가 UTC 인 보드에 처음 설치할 때 하한의 비교와 설정이 9시간 어긋나던 것도 고친다.
  - 정확한 시각은 전처럼 시각 동기나 `wtime sync` 가 맞춘다. 빌드 PC 의 시계가 미래면 보드도 그 시각으로 간다.
  - 릴리스 게이트는 `control` 에서 이 한 줄만 저장소와 다른 것을 허용한다. 줄이 없거나 형식이 틀리면 거부한다. 같은 커밋을 다시 빌드해도 이 줄은 달라진다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_build_epoch.py`, `scripts/validate_release_test.sh`.
  - 2026-12-26 시계가 1월 8일이던 랩 보드에 설치하자 빌드 시각으로 올라갔고, 재부팅한 뒤에도 뒤로 가지 않았다.
- **시계가 뒤로 가도 로밍·bgscan·통계 로그·브리지 시작이 멈추지 않는다**(#645, SemVer patch)
  - 전에는 지난 시간을 벽시계로 쟀다. 시각 동기나 `wtime sync` 가 시계를 뒤로 옮기면 그만큼 더 기다렸다. 예를 들어 10분 뒤로 가면 다음 bgscan 이 11분 뒤에 돌고, 직전 AP 로 돌아가는 로밍이 10분 동안 막혔다.
  - 시계 설정의 영향을 받지 않는 단조 시계로 잰다. 대상은 로밍의 왕복·횟수 억제와 신호 추세, 다른 SSID 전환 실패 뒤의 대기, bgscan 주기, 통계 로그 주기, 브리지의 유선 링크 대기와 끊김 판정이다. 설정 키와 기본값은 그대로다.
  - `/run/wifi/last_roam_scan_<iface>` 의 값이 epoch 초에서 부팅 뒤 지난 초로 바뀐다. 읽는 곳은 bgscan 뿐이다. 업데이트하고 재부팅하기 전에 옛 값이 섞이면 무시한다.
  - 끊긴 뒤의 재연결 요청(`wifi_checker.sh`)과 재부팅을 넘어 남는 대기 시간(`wlan_reboot_policy.sh`, `wlan_fw_watch.sh`)은 그대로 벽시계를 쓴다.
  - 고정하는 테스트: `dist/wlan/usr/local/logger/tests/test_clock_step.py`, `dist/wlan/usr/local/scripts/tests/test_bridge_clock_step.py`.
  - 2026-12-26 랩 보드에서 시계를 10분 뒤로 옮겨도 주기 스캔이 60.7초 간격으로 이어졌다. 0.8.20 의 데몬은 같은 조건에서 152초 동안 한 번도 스캔하지 않았다. 통계 로그와 브리지 시작은 자동 시험으로만 확인했다.
- **i.MX93 드라이버가 펌웨어 복구 중에 끝없이 기다리는 문제를 고치고, 전용 명령을 관리자만 쓰게 한다**(#648, wlan-driver-v2 #193·#194·#201·#202, SemVer patch)
  - 패키지 드라이버 고정이 a72371e(0.8.20)에서 da4ce21 로 바뀐다(moal srcversion 582F117E… → E68EAA47…). `mlan_imx93.ko`, `mlanutl_imx93`, 펌웨어는 그대로다. 재부팅해야 새 드라이버가 올라온다.
  - 펌웨어 복구 중에 펌웨어가 명령에 답하지 않아도 복구를 끝낸다. 전에는 답을 끝없이 기다릴 수 있었다. 2026-12-26 랩 보드에서 답을 버리는 시험 코드로 재현했다. 이 수정만 빠진 드라이버는 두 번째 멈춤에서 1분이 지나도 돌아오지 않아 강제로 재부팅했고, 새 드라이버는 4번 중 3번 7.7~12.6초에 돌아왔다.
  - 나머지 1번은 남은 문제다(wlan-driver-v2 #206). 펌웨어가 스스로 시작하지 못한(`0xf003`) 직후에 답까지 없으면 무선 인터페이스가 사라진 채 남을 수 있다. `systemctl restart wifi_init.service` 로 16.5초 만에 돌아왔다. 기본 설정에서는 `wifi_checker` 가 보드를 재부팅해 되살린다. 랩 보드에서 카드를 드라이버에서 떼어 무선 인터페이스를 없애자 약 35초 뒤 재부팅했고 스스로 다시 연결됐다.
  - 펌웨어 복구가 실패해도 온도 zone 과 타이머를 남기지 않는다. 시작 마지막 단계의 실패도 실패로 처리해 카드 리셋으로 이어진다.
  - 관리자가 아닌 사용자가 `mlanutl` 로 카드를 초기화하거나 카드 메모리를 읽고 쓸 수 있던 것을 막는다. `/proc/mwlan/adapterN/` 의 `drv_dump`, `fw_dump`, `ssu_dump` 도 root 만 읽는다.
  - 메모리가 부족하거나 명령이 실패했을 때 재연결 잠금을 쥔 채 끝나던 경로를 고친다. PC 시험으로만 확인했다.
  - 달라지는 동작: 둘째 MAC 의 온도 zone 이름이 `nxp-wifi-tz1` 이 되고, 그 온도는 `temp2_input` 대신 별도 hwmon 장치의 `temp1_input` 에 나온다. `mlanutl` 에 준 숫자가 32비트를 넘으면 거절한다.
  - 같은 날 0.8.20 의 드라이버만 바꿔 `fw_reload=1` 을 40번 실행했다(온도 zone 수정까지 25번, 복구 수정을 더해 10번, 마지막 드라이버로 5번). 모두 돌아왔고 커널 경고는 없었다. 그중 2번은 펌웨어가 시작하지 못해 카드 리셋을 거쳤고 다시 연결될 때까지 약 40초 걸렸다. 왜 시작하지 못하는지는 모른다.
  - 이 드라이버를 넣은 시험용 패키지를 랩 보드에 설치하고 재부팅해 접속, 유선·무선 브리지 양방향, 대량 전송, 재연결 10번, 전체 스캔 5번, `fw_reload=1` 5번을 확인했다. 모두 0.8.20 과 같았고 커널 문제는 없었다. 로밍은 같은 날 0.8.20 과 같은 순서로 14번 시도해 똑같이 9번 옮겨졌고, 실패한 5번은 모두 원래 AP 로 돌아갔다.
  - 2026-12-26~27 랩 보드에서 0.8.21 후보 패키지로 14시간 연속 시험을 했다. 두 AP 사이의 로밍 30번, 같은 AP 재연결 15번, 스캔과 양방향 트래픽을 섞은 92주기 동안 저절로 끊긴 일, 펌웨어 멈춤, 커널 오류, 송신 멈춤 오판이 모두 0건이었다. 데몬 7개의 메모리 합계는 78,084 KiB 에서 79,836 KiB 로 늘었다. 0.8.20 의 같은 시험과 비슷하다(78,220 → 79,520 KiB). 시험 앞뒤에 송신을 일부러 막자 각각 31.0초와 35.0초 만에 기록했다. 이어서 `fw_reload=1` 을 5번 실행했고 모두 4.2~6.4초 만에 다시 연결됐다.
  - 보드에서 확인하지 않은 것: WPA3·802.1X 연결, AP 모드.

## 0.8.20 (2026-12-26)

> SemVer **patch** — 0.8.19 이후 이슈 7건(#627·#630·#631·#633·#634·#638·#640). 50 MB 를 넘은 로그가 그날 안에 회전하고, 연결은 유지되는데 송신만 멈춘 상태를 기록하며, 데몬이 메모리를 덜 쓴다. i.MX93 드라이버를 wlan-driver-v2 a72371e 로 올린다. 새 설정 키는 `<iface>.logger.tx_stall_enabled`(기본 `true`)와 `<iface>.checker.TX_STALL_RECONNECT`(기본 `false`) 둘이고, 기존 키의 기본값은 0.8.19 와 같다.

**업그레이드 때 달라지는 것**
- `dpkg -i` 만으로는 실행 중인 드라이버와 부팅 때 도는 유닛이 바뀌지 않는다. 재부팅해야 적용된다.
- 로그 회전본 이름이 `<로그>-YYYYMMDD` 에서 `<로그>-YYYYMMDD-HHMMSS` 로 바뀐다. 업그레이드하면 남아 있던 회전본의 이름 끝에도 `-000000` 이 붙는다. 이 이름을 직접 읽는 외부 도구가 있으면 함께 고쳐야 한다.
- 이미지의 `/etc/cron.hourly` 에 다른 스크립트가 있으면 그것도 매시 실행되기 시작한다. 확인한 랩 보드에는 이 패키지의 `logrotate-wlan` 하나뿐이었다.
- `/var/log/cantops/err` 에 `module*` 파일이 100개를 넘게 쌓인 장비에서는 오래된 것부터 지워져 100개가 남는다.
- 0.8.19 이하로 내리면 새 이름의 회전본은 자동으로 정리되지 않는다.
- `wifi <if> mscan` 을 인자 없이 실행하면 오류로 끝나지 않고 전체 채널을 스캔한다.
- 제조 모드로 바꾸고 재부팅하지 않으면 `/run/wifi/mfg_loaded` 가 생기지 않는다. 전에는 칩에 일반 펌웨어가 남아 있어도 생겼다. 칩의 펌웨어를 알 수 없을 때는 전과 같다.
- 연결 중에 FTP `ifcdown`(`wifcdown`) 뒤 곧바로 `ifcup`(`wifcup`)을 하면, 쓰던 AP 를 10초 동안 피해 다른 AP 에 붙을 수 있다. 랩 보드에서 AP 3대로 3초 뒤에 올리자 8번 모두 다른 AP 에 붙었다(0.8.19 는 8번 중 4번). 12초 뒤에 올리면 0.8.19 와 비슷하고, AP 가 하나뿐이면 같다(#640).

**알려진 문제**
- 2026-12-25 랩 보드 시험에서 칩의 펌웨어가 한 번 스스로 멈췄다. 재부팅 없이 약 7초 만에 다시 연결됐고, 같은 조건을 반복해도 다시 나지 않았다. 원인은 모른다(#640, wlan-driver-v2 #199).
- 연결은 유지되는데 송신만 멈춘 상태를 약한 신호에서 잘못 기록하지 않는지는 확인하지 않았다. 그래서 자동 재연결은 기본으로 꺼 둔다(#631).

- **50 MB 를 넘은 로그가 그날 안에 회전한다**(#627, SemVer patch)
  - `maxsize 50M` 은 동작하지 않았다. 매시 회전을 부르는 `crontab` 줄이 주석이었고, 실행하더라도 회전본 이름에 날짜만 들어가 같은 날 두 번째 회전을 logrotate 가 건너뛰었다. 랩 보드의 6일치 기록에서 매시 회전은 0번이었다.
  - 이제 매시 1분에 검사해 50 MB 를 넘은 로그만 회전한다. 나머지는 전처럼 하루 한 번 회전한다. 50 MB 보다 빨리 커지는 로그는 다음 검사 때까지 커진다.
  - 로그 파티션이 90% 이상일 때 10분마다 도는 `log_watchdog.sh` 도 50 MB 를 넘은 로그만 회전한다. 전에는 모든 로그를 강제로 회전하게 돼 있었고, 같은 이유로 그날 두 번째부터는 효과가 없었다. 이름에 시각이 들어가면 그 회전이 매번 동작해, 약 5시간이면 회전본 30개가 그날 것으로 차고 이전 날짜가 지워지므로 바꿨다.
  - `stat` 폴더의 로그가 회전하면 통계 누적이 0 부터 다시 시작한다. 전에는 하루 한 번이었고, 이제 50 MB 를 넘으면 그날 안에도 그렇다.
  - 회전본은 로그마다 14개에서 30개로, journald 날짜별 스냅샷은 14일에서 30일로 늘린다. 기준은 개수라서, 하루에 여러 번 회전한 로그는 30일 치가 남지 않는다. 랩 보드의 하루치 크기로 계산하면 30일 치는 약 150~200 MB 다(추정, 로그 파티션 10 GB).
  - `wifi log dump today`·`clear all`·`reset` 은 옛 이름과 새 이름의 회전본을 모두 찾는다.
  - `wifi <if> log extract` 는 회전본도 읽는다. 전에는 현재 파일만 읽어서, 로그가 낮에 회전하면 그날 앞부분이 빠졌을 것이다. 보관 중인 지난 날짜도 뽑힌다. 읽는 도중 로그가 회전해도 줄이 빠지지 않으며, `wifi log dump today` 도 같다.
  - `wifi <if> log cp`·`compress` 는 전처럼 현재 파일만 담는다. 그날 회전한 앞부분까지 필요하면 `wifi log dump today` 를 쓴다.
  - 알려진 한계: 회전본이 30개 찬 상태에서 장비 시계가 과거로 돌아가면, 이름이 가장 오래돼 보이는 새 회전본이 먼저 지워진다. 전에도 같았다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_log_rotation.py`, `test_wifi_log_scope.py`, `test_wifi_log_extract.py`. CI 가 `logrotate` 를 직접 설치하므로 도구가 없어 건너뛰는 일이 없다.
  - 2026-12-24 랩 보드에서 0.8.19 위에 설치하자 예전 회전본 53개의 이름이 새 형식으로 바뀌었고 내용은 같았다. 51 MB 로 만든 로그는 매시 1분의 검사에서 회전했고, 같은 날 다시 51 MB 로 키우고 같은 명령을 손으로 실행하자 한 번 더 회전했다. 회전본이 30개를 넘어 지워지는 것과 `clear all`·`reset` 은 PC 시험으로만 확인했다.

- **`file_manager.sh` 가 지울 파일이 없으면 끝나고, 개수 한도를 지킨다**(#627, SemVer patch)
  - 폴더가 크기 한도를 넘었는데 이름이 맞는 파일이 없으면 끝나지 않았고, 매시 cron 이 새로 띄웠다. 이제 경고를 한 번 남기고 끝난다. 파일을 지우지 못할 때도 끝난다.
  - 개수 한도는 비교하는 값이 0 으로 고정돼 있어 한 번도 동작하지 않았다. 이제 이름이 맞는 파일을 세어 오래된 것부터 지운다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_file_manager.py`.

- **제조 모드나 블루투스 설정을 바꾸고 재부팅하지 않으면 알려 준다**(#630, SemVer patch)
  - 칩은 재부팅하거나 리셋될 때만 펌웨어를 새로 받는다. 설정을 바꾸고 `wifi_init` 만 재시작하면 칩에는 전에 있던 펌웨어가 그대로 남는데, 아무 표시가 없었다. 제조 모드는 적용된 것처럼 보였고, 제조 모드에서 돌아올 때는 무선 장치가 생기지 않았다. 랩 보드에서 확인했다.
  - `wifi mfg on|off` 가 재부팅해야 적용된다고 출력한다.
  - `wifi_init` 이 칩에 마지막으로 내려받은 펌웨어를 `/run/wifi/chip_fw` 에 적고, 설정한 `fw_name` 과 다르면 `local0.err` 로그를 남긴다. 이때는 제조 모드로 올라왔다는 표시(`mfg_loaded`)도 만들지 않는다.
  - `wifi info` 의 `[MFG]` 절에 `chip_fw` 줄이 생기고, 설정과 다르면 `profile` 줄에 재부팅이 필요하다고 나온다. 블루투스 설정은 `wifi_init` 이 한 번 돌아야 비교된다.
  - 펌웨어를 강제로 다시 받거나 자동으로 재부팅하지는 않는다.
  - 0.4.1 의 설명과 달리, 제조 모드로 바꾸는 것은 `wifi_init` 재시작만으로 적용되지 않는다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_chip_firmware.py`.
  - 2026-12-24 랩 보드에서 제조 모드 켜기와 끄기, 블루투스 켜기를 각각 재시작과 재부팅으로 확인했다. 재시작만 하면 칩의 펌웨어가 그대로였고 오류 로그가 남았으며, 재부팅하면 설정한 펌웨어를 받았다. 제조 모드를 끄고 재시작만 하면 `mlan0` 이 없어 약 30초 뒤 `wifi_checker` 가 재부팅했다.

- **데몬이 메모리를 덜 쓰고, 바뀐 유닛이 없으면 `wifi_init` 이 systemd 재로딩을 기다리지 않는다**(#633, SemVer patch)
  - 로거·로밍·bgscan 데몬이 쓰지 않는 numpy 와 paho-mqtt 를 메모리에 올리고 있었다. 공용 파일 `sUTILS.py` 가 맨 위에서 읽었기 때문이다. 이 라이브러리를 쓰는 함수와 클래스 10개는 부르는 곳이 없어 import 와 함께 지웠다. 2026-12-24 랩 보드에서 기본 데몬 7개의 전용 메모리 합계가 163.4 MiB 에서 74.3 MiB 로 줄었다(부팅 3회 평균).
  - `sUTILS.py` 에서 `MQTTClient`, `shift_and_convert`, `parse_s24be_to_32bit`, `parse_s24le_to_32bit`, `convert_to_hex`, `convert_to_hex_float`, `hex_to_float_array`, `check_serial_connection`, `check_connection`, `check_interface_type` 이 없어졌다. 패키지 밖의 스크립트가 이것을 가져다 쓰면 `ImportError` 가 난다.
  - `wifi_apply_enabled.sh` 가 끝에서 항상 부르던 `systemctl daemon-reload` 를 뺐다. 랩 보드의 부팅에서 1.4초가 걸렸다. 유닛을 켜거나 끄면 `systemctl` 이 스스로 재로딩한다. 같은 보드에서 부팅 중 `wifi_init` 이 도는 시간은 25.8초에서 약 23.4초로 줄었다.
  - 유닛 파일을 손으로 고쳤다면 `systemctl daemon-reload` 를 직접 실행해야 한다. 전에는 `wifi_init` 재시작이 대신 해 주었다.
  - 고정하는 테스트: `dist/wlan/usr/local/logger/tests/test_sutils_light_import.py`, `dist/wlan/usr/local/scripts/tests/test_apply_enabled_no_reload.py`.

- **`wifi <if> mscan` 이 SSID 를 지정해 찾고, 채널을 안 주면 전체 채널을 스캔한다**(#634, SemVer patch)
  - `mscan --ssid <이름> [채널·MHz 목록|2G|5G]` 을 받는다. 형식은 `scan --ssid` 와 같다. 채널·MHz 목록이나 `2G`·`5G` 만 주는 형식과 `mscan get` 은 그대로다.
  - 이름은 `connect` 와 같은 규칙으로 검사한다. `mlanutl` 은 32바이트를 넘는 이름을 말없이 잘라 다른 이름을 찾으므로 넘기기 전에 거부한다. `*` 는 와일드카드가 아니라 글자 그대로 찾는다.
  - 국가 설정이 막은 채널은 전체 스캔과 `2G`·`5G` 에서 빠진다. 번호로 지정하면 도는 채널도 있고 돌지 않는 채널도 있으므로(보드에서 169 는 돌고 14·173 은 돌지 않음) 출력 끝의 채널 통계로 확인한다.
  - AP 에 연결된 채로 여러 채널을 돌면 통신이 약 3초 끊긴다(보드 실측). 통신 중이면 `scan --ssid` 를 쓴다. 실측값과 `scan` 과의 차이는 `docs/roaming_scan_guide.md` §6.1 에 있다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_mscan_cli.py`.

- **연결은 유지되는데 송신만 멈춘 상태를 기록하고, 설정하면 재연결한다**(#631, SemVer patch)
  - 신호와 연결 표시는 정상인데 보낸 프레임이 나가지 않는 상태는 끊김도 station dump 결함도 아니라서 지금까지 아무 기록이 남지 않았다.
  - `wifi_logger_link.py` 가 드라이버가 펌웨어에 넘긴 프레임 수와 펌웨어가 보낸 수를 10초마다 비교한다. 넘긴 수가 10 이상인데 보낸 수가 1/2 미만인 창이 3번 이어지고(30초) 셋을 합쳐 1/4 미만이면 `logger.log` 에 `TX_STALL suspect` 를, 회복되면 `TX_STALL cleared` 를 한 줄씩 남긴다. 끄려면 `<iface>.logger.tx_stall_enabled` 를 `false` 로 한다.
  - `<iface>.checker.TX_STALL_RECONNECT` 를 `true` 로 하면 `wifi_checker` 가 재연결한다. 한 시간에 최대 3번이고 재부팅은 하지 않는다. 기본은 꺼짐이다.
  - 알려진 한계: 10초에 10개도 보내지 않는 동안에는 판정하지 않는다. A-MSDU 로 묶어 보내도록 설정한 보드에서는 대량 전송 중의 멈춤을 놓칠 수 있다. 물리 안테나를 1x1 로 제한한 상태에서 생긴 멈춤은 재연결로 풀리지 않고 재부팅해야 한다. 멈춘 동안에도 어느 10초에 절반 넘게 나가면 `cleared` 가 남고, 계속 멈춰 있으면 약 30초 뒤 `suspect` 가 다시 남는다. 같은 MAC 을 쓰는 보드가 둘일 때의 수신 불가(`RX_MISMATCH`)는 전처럼 기록만 한다.
  - 랩 보드에서 받지 못하는 고정 속도를 걸어 송신 멈춤을 7번 만들었다. 재연결을 켠 3번은 모두 재연결로 통신이 돌아왔고, 정상 통신·로밍·전체 스캔 중에는 기록이 남지 않았다.
  - 처음 규칙(1/4 미만인 창 3번)은 7번 가운데 한 번을 72초 동안 놓쳤다. 멈춘 동안에도 일부가 나간 창이 있으면 처음부터 다시 셌기 때문이다. 지금 규칙으로 랩 보드에서 통신 중에 고장을 53번 만들어 모두 기록했고, 자동 재연결 44번 모두 다시 연결됐다. 한 시간에 3번을 채운 뒤에는 재연결하지 않고 `limit reached` 를 한 줄 남긴다.
  - 고정하는 테스트: `dist/wlan/usr/local/logger/tests/test_link_tx_stall.py`, `dist/wlan/usr/local/scripts/tests/test_wifi_checker_tx_stall.py`.

- **i.MX93 드라이버의 펌웨어 복구가 실패하거나 멈추는 문제를 고친다**(#638, wlan-driver-v2 #175·#176·#177·#182, SemVer patch)
  - wlan-driver-v2 48b1334 까지의 수정이다. 이 항목의 보드 결과도 48b1334 로 확인한 것이다. 이번 버전에 들어가는 드라이버는 그 뒤의 a72371e 다(아래 #640).
  - 새 펌웨어가 시작하지 못하면(`0xf003`) 카드를 한 번 하드웨어 리셋해 되살린다. 이전 드라이버에서는 복구가 실패로 끝날 수 있었고, 보드를 재부팅해야 돌아온 경우가 있었다. 송신 출력을 조회하던 명령이 복구를 최대 20초 막던 것도 고쳤다.
  - 카드 리셋이 시작되면 응답을 기다리던 `mlanutl` 요청이 0.1초 안에 포기한다. 이전에는 요청과 리셋이 서로를 기다려 멈출 수 있었다(코드와 PC 시험으로 확인했고 보드에서 재현하지는 않았다).
  - 달라지는 동작: 응답을 받지 못하고 포기한 명령은 성공이 아니라 실패로 끝난다. MAC 변경이 실패하면 드라이버가 옛 주소를 다시 넣는다.
  - 2026-12-25 랩 보드에서 0.8.19 의 드라이버만 바꿔 `fw_reload=1` 을 42번 실행했다. 42번 모두 유닛·무선 설정·통신이 돌아왔고, 그중 `0xf003` 이 난 2번은 11~14초 걸렸다. `0xf003` 이 왜 나는지는 모르며, 나는 비율이 줄었는지도 확인하지 않았다.
  - 같은 날 이 드라이버를 넣은 시험용 패키지를 랩 보드에 설치하고 재부팅해 접속, 유선·무선 브리지 양방향, 대량 전송, 재연결 10회를 확인했다. 로밍은 같은 순서로 14번 시도해 0.8.19 와 똑같이 9번 옮겨졌다. 두 버전 모두 한쪽 AP 로 가는 첫 시도가 실패했고, 다시 시도하면 됐다.
  - #182 가 고친 `stats` 명령의 길이 검사와 요청 누수, 포기한 요청의 처리는 PC 시험으로만 확인했다. 제품용 `mlanutl` 에는 `stats` 명령이 없다.

- **로밍에 실패한 뒤 원래 AP 로 돌아가지 못하던 문제를 고치고, 드라이버가 명령의 길이와 개수를 검사하게 한다**(#640, wlan-driver-v2 #196·#186, SemVer patch)
  - 패키지 드라이버 고정이 305ade55(0.8.19)에서 a72371e 로 바뀐다(mlan srcversion D3C47F52… → 4BFC5A66…, moal F76562E2… → 582F117E…). `mlanutl_imx93` 과 펌웨어는 그대로다. 재부팅해야 새 드라이버가 올라온다.
  - 옮겨 갈 AP 가 인증에 답하지 않으면 원래 AP 로 돌아가야 한다. 이전 드라이버는 연결을 끊은 사실을 커널에 늦게 알려 다시 하는 인증이 거절됐고, 그러면 다른 AP 에 붙었다. 2026-12-25 랩 보드에서 인증 시간 초과가 난 7번 가운데 0.8.19 는 1번, 새 드라이버는 7번 모두 원래 AP 로 돌아갔다.
  - 시간 초과가 나는 횟수(로밍 21번 중 7번)와 그때 다시 연결될 때까지 걸리는 시간(약 2.5~2.6초)은 0.8.19 와 같다. 모두 한쪽 AP 로 가는 첫 시도에서 났고 다음 시도는 됐다. 원인은 모른다.
  - 사용자가 준 길이나 개수가 버퍼나 받은 데이터와 맞지 않을 때 커널 메모리를 넘겨 쓰거나 읽을 수 있던 곳을 고친다. 그런 명령은 이제 거절하거나, 버퍼에 맞게 자르거나, 버퍼를 충분히 잡아 처리한다. PC 시험으로만 확인했고, 보드에는 잘못된 길이를 보내지 않았다.
  - 달라지는 동작: 장비가 스스로 연결을 끊으면 `wifi_event` 로그에 `DEAUTH` 가 한 줄 더 남고 `DISCONNECTED` 에 `reason` 값이 나온다. 링크 끊김 트랩은 전처럼 한 번이다.
  - 같은 날 랩 보드에서 0.8.19 의 드라이버만 바꿔 재연결 10번과 `fw_reload=1` 3번을 실행했다. 모두 다시 연결됐고 커널 오류는 없었다.
  - 이 드라이버를 넣은 시험용 패키지를 랩 보드에 설치하고 재부팅해 접속, 유선·무선 브리지 양방향, 대량 전송을 확인했다. AP 가 하나일 때 `ifcdown` 뒤 `ifcup` 은 11번 모두 0.6초 만에 다시 붙어 0.8.19 와 같았다. 로밍은 14번 중 9번 옮겨져 0.8.19 와 같았고, 실패한 5번은 모두 원래 AP 로 돌아갔다.
  - 이 시험에서 송신 멈춤 뒤의 자동 재연결(#631) 9초 뒤에 칩의 펌웨어가 한 번 스스로 멈췄다. 드라이버가 펌웨어를 다시 올려 재부팅 없이 약 7초 만에 다시 연결됐다. 같은 조건을 이 드라이버로 23번, 48b1334 로 20번 반복했지만 다시 나지 않았다. 원인과, 새 드라이버 때문인지는 모른다.
  - 2026-12-25~26 랩 보드에서 이 버전의 후보 패키지로 14시간 연속 시험을 했다. 두 AP 사이의 로밍 30번, 같은 AP 재연결 15번, 스캔과 양방향 트래픽을 섞은 92주기 동안 저절로 끊긴 일, 펌웨어 멈춤, 커널 오류, 송신 멈춤 오판이 모두 0건이었다. 데몬 7개의 메모리 합계는 78,220 KiB 에서 79,520 KiB 로 늘었고, 늘어난 양의 대부분은 첫 1시간에 생겼다. 시험 앞뒤에 송신을 일부러 막자 각각 28.8초와 35.6초 만에 기록했다.
  - 보드에서 확인하지 않은 것: WPA3·802.1X 연결, AP 모드.

## 0.8.19 (2026-12-24)

> SemVer **patch** — 0.8.18 이후 PR 3건(#621·#624·#625). 드라이버가 펌웨어를 복구한 뒤 재부팅하지 않아도 로거·브리지 유닛과 무선 설정이 돌아온다. `wifi log dump` 는 무선 비밀번호가 든 설정 백업을 담지 않고, 설정 파일에 쓰지 못한 명령은 실패로 끝난다. i.MX93 드라이버를 wlan-driver-v2 305ade55 로 올린다. 설정 키·기본값은 0.8.18 과 같다.

**업그레이드 때 달라지는 것**
- `dpkg -i` 만으로는 실행 중인 드라이버와 부팅 때 도는 유닛이 바뀌지 않는다. 재부팅해야 적용된다.
- 펌웨어를 복구할 때 통신이 끊기는 시간이 약 1.8초 길어진다. 연결하기 전에 무선 설정을 다시 넣기 때문이다.

**알려진 문제**
- 펌웨어 복구 자체가 실패할 수 있다. 2026-12-24 랩 보드에서 드라이버 305ade55 로 7회 일으킨 복구 중 1회(#622 를 고치기 전 패키지)가 실패했고, `wifi_checker` 가 보드를 재부팅해 돌아왔다. 원인은 모르며, 0.8.18 의 드라이버에서도 나는지는 확인하지 않았다(wlan-driver-v2 #175).

- **펌웨어 복구가 성공하면 재부팅하지 않아도 유닛과 무선 설정이 돌아온다**(#622, SemVer patch)
  - 드라이버가 펌웨어를 복구하면 `mlan0` 이 지워졌다가 다시 생긴다. 그 뒤 로거 5개와 `wifi_bridge` 가 꺼진 채 남고, 송신 출력 한도·`antcfgnss`·`mcs_tier`·`rate_adapt`·송신 큐 길이가 초기값으로 돌아갔다. 통신은 되므로 알아차리기 어려웠다.
  - 이제 장치가 사라질 때 돌고 있던 유닛을 적어 두었다가 다시 시작하고, 부팅 때 넣는 무선 설정을 연결 전에 다시 넣는다. 장치가 사라지기 전에 꺼져 있던 유닛과 운영자가 멈춘 유닛은 켜지 않는다. `mlanutl` 로 직접 바꾼 값은 재부팅 때처럼 JSON 값으로 돌아간다.
  - 설정을 넣는 동안 연결이 그만큼 늦어진다. 20초를 넘으면 오류를 남기고 그대로 연결한다.
  - 첫 부팅, `wifi_init` 재시작, 제조 모드, 복구 실패 때의 동작은 바뀌지 않는다. 업그레이드한 뒤 재부팅해야 적용된다.
  - 과열 차단은 이 재시작도 함께 멈춘다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_netdev_restore.py`.
  - 2026-12-24 랩 보드(5 GHz 20 MHz, VHT 연결)에서 `fw_reload=1` 로 복구를 4회 일으켰다. 4회 모두 꺼졌던 유닛 6개와 `link.json` 이 돌아왔고, 새 연결은 NSS 1·VHT-MCS 7 이하였다. 로밍 판정은 그중 1회 뒤에 이어지는 것을 확인했다. 손으로 멈춘 유닛은 꺼진 채 남았고, 켜지 못하게 만든 유닛은 이름이 오류 로그에 남았다.
  - 같은 시험에서 ARP 응답이 끊긴 시간은 고치기 전 2.45·2.47초, 고친 뒤 4.27~4.30초(3회)였다.
  - 알려진 한계: 복구 직후 5 GHz 채널 7~34 와 183~196 의 송신 출력 한도가 복구 전보다 1~3 dB 낮게 읽힌다(1,869개 항목 중 266개, 높아진 항목은 없다). 채널 36~165 와 2.4 GHz 의 한도는 복구 전과 같다. 원인은 모른다(#622).
  - 제조 모드, HE 연결, 20초 제한, 과열 차단과 겹친 복구는 보드에서 확인하지 않았다.

- **부팅 중에 `wifi_mod_para.conf` 를 복구하면 제조 모드와 펌웨어 이름을 복구된 파일로 정한다**(#622, SemVer patch)
  - 복구보다 판정이 먼저여서, 파일이 없거나 비어 있으면 제조 모드 백업본을 되살리고도 일반 모드로 계속했다. 블루투스를 켠 설정에서는 복구된 파일의 펌웨어 이름이 설정과 달랐다. 이제 `wifi_init.service` 가 유닛 활성화와 드라이버 로드보다 먼저 파일을 복구한다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_config_result.py`.
  - 2026-12-24 랩 보드에서 파일을 비우고 `wifi_init` 을 다시 시작하자, 드라이버를 올리기 전에 백업본으로 복구되고 다시 연결됐다. 실제 부팅 중의 복구와, 백업본이 제조 모드이거나 블루투스를 켠 경우는 보드에서 확인하지 않았다.

- **`wifi log dump` 에서 설정 백업을 빼고, 깨진 묶음을 성공으로 알리지 않는다**(SemVer patch)
  - `wifi backup` 은 `/etc`·`/usr/local` 전체를 `/var/log/cantops/backup` 에 묶어 두는데, `wifi log dump` 가 이 폴더까지 담아 무선 비밀번호가 로그와 함께 나갈 수 있었다. 이제 `backup/` 을 빼고, 폴더가 있으면 뺐다고 알린다. 로그 폴더에 남아 있는 예전 묶음(`cantops_log_*.tar.gz`)도 그 안에 설정 백업이 있을 수 있어 담지 않는다. 파일은 그대로 두고, 있으면 뺐다고 알린다. `wifi log dump today` 는 원래 담지 않았다.
  - 제품 이미지의 tar 는 BusyBox 1.36.1 이고 디스크가 차서 쓰다 말아도 종료 코드가 1 이다. `wifi log dump` 는 1 을 경고로 보고 잘린 묶음을 성공으로 알렸다. 묶는 중에 로그가 줄어 중간에 그만둔 때도 같다. 이제 1 이면 묶음을 끝까지 읽어 보고, 잘렸으면 지우고 종료 코드 1 로 끝난다.
  - `wifi backup` 은 결과와 관계없이 성공으로 끝났다. 이제 실패한 묶음의 이름을 알리고 종료 코드 1 로 끝난다. 자기 폴더를 빼는 패턴이 BusyBox tar 에서는 맞지 않아 이전 백업이 새 백업 안에 쌓이던 것도 고친다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_log_scope.py`. 같은 버전의 BusyBox 를 PC 에서 빌드해 고치기 전과 후도 비교했다.
  - 2026-12-24 랩 보드에서 `wifi backup` 뒤에 `wifi log dump` 를 실행하자 묶음에 `backup/` 과 무선 비밀번호가 없었다. 디스크를 채우면 둘 다 종료 코드 1 로 끝났고, 잘린 로그 묶음은 남지 않았다. 묶는 중에 로그가 줄어드는 경우는 보드에서 만들지 않았다.

- **`wifi <iface> config`·`wifi [iface] mfg` 가 설정 파일에 쓰지 못하면 실패로 끝난다**(SemVer patch)
  - 쓰기 전에 성공을 알렸고, 드라이버 설정 파일(`wifi_mod_para.conf`)을 읽거나 쓰지 못해도, 대상 블록이 없어도 종료 코드가 0 이었다. 이제 쓴 뒤에 알리고, 실패하면 표준 오류에 이유를 내고 종료 코드 1 로 끝난다. 성공했을 때의 출력은 그대로다.
  - 디스크가 차서 쓰지 못하면 설정 파일이 비워지던 것도 고친다. 옆에 새 파일을 다 쓴 뒤 바꿔 넣으므로 실패하면 원래 내용이 남는다.
  - `mfg` 는 값 두 개를 차례로 쓴다. 중간에 실패하면 일부가 바뀌었을 수 있다고 알린다.
  - 부팅 때 펌웨어 이름을 맞추는 `wifi_init.sh` 도 같은 도구를 쓴다. 기록하지 못하면 오류를 남기고 부팅을 계속한다. 예전에는 실패해도 바꿨다고 남겼다. 이 파일이 없거나 비었거나 `SD9098_0` 블록이 없으면 파일을 복구하는 단계에 가기 전에 부팅 스크립트가 끝나던 것도 고친다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_config_result.py`.

- **`iw event` 가 죽으면 `wifi_event` 가 다시 시작된다**(SemVer patch)
  - `wifi_event@` 는 실패했을 때만 다시 시작하는데, 스크립트는 `iw event` 가 죽어도 종료 코드 0 으로 끝났다. 그 뒤로 접속·끊김 기록, on_connect 명령, SNMP 트랩이 재부팅하거나 `wifi_init` 을 다시 시작할 때까지 멈췄다. 이제 오류를 남기고 종료 코드 1 로 끝나 5초 뒤 다시 시작된다. 서비스를 멈출 때는 전과 같이 0 이다.
  - 다시 시작될 때 이미 접속해 있으면 부팅 때처럼 on_connect 명령을 한 번 더 실행한다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_event_garp.py`.
  - 2026-12-24 랩 보드에서 `iw event` 를 종료시키자 고친 버전은 9초 뒤 다시 돌고 있었고, 0.8.18 은 꺼진 채였다.

- **`wifi info` 가 인터페이스별 CAL·송신 출력 파일을 보인다**(SemVer patch)
  - 부팅은 `mlanN` 값이 있으면 전역 값 대신 쓰는데 `wifi info` 는 전역 값만 보였다. `wifi 0 cal 1` 로 바꾼 뒤에도 `wifi 0 info` 에는 바뀌지 않은 것처럼 나왔다. 이제 `wifi 0 info` 는 mlan0 에 쓰일 값을 보이고, `wifi info` 는 전역 값 아래에 인터페이스별 값을 따로 보인다. 인터페이스별 값이 없으면 출력은 그대로다. 전역 CAL 값이 없거나 비었으면 부팅과 같이 `none` 으로 보인다. 제조 모드 부팅은 이 값과 관계없이 CAL 파일을 쓰지 않는다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_info_driver_config.py`.
  - 2026-12-24 랩 보드에서 `wifi 0 cal` 로 바꾼 값이 `wifi 0 info` 에 나왔고, `wifi info` 의 전역 값은 그대로였다.

- **`wifi <iface> ip apply` 의 안내가 전체 네트워크 재시작을 권하지 않는다**(SemVer patch)
  - 이 오타에 폐기 예정인 `wifi ip apply`(모든 인터페이스가 잠시 끊긴다)를 권했다. 이제 `wifi <iface> net apply` 를 권한다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_net_cli.py`.

- **i.MX93 드라이버를 wlan-driver-v2 305ade55 로 올려, 짧은 수신 프레임에서 프레임 뒤의 메모리를 읽지 않게 한다**(#623, wlan-driver-v2 #173, PR #174, SemVer patch)
  - 패키지 드라이버 고정이 0786970 에서 305ade55 로 바뀐다. 그 사이에 바뀐 드라이버 소스는 `mlan/mlan_11n_aggr.c`·`mlan/mlan_sta_rx.c`·`mlan/mlan_uap_txrx.c`·`mlinux/moal_shim.c` 네 개다(mlan srcversion F3A7EA3B… → D3C47F52…, moal CA5924B4… → F76562E2…). `mlanutl_imx93` 과 펌웨어는 그대로다.
  - 이전 드라이버는 페이로드가 8바이트보다 짧은 프레임에서도 SNAP 헤더를 비교하고 8바이트를 떼어 냈다. 프레임 뒤의 메모리 값에 따라 위로 올라가는 프레임의 타입과 길이가 달라졌다. 이제 짧은 프레임은 언제나 원래 길이 그대로 올라간다. 길이 필드가 실제보다 큰 A-MSDU 조각은 버린다.
  - 2026-12-23 랩 보드(5 GHz 20 MHz)에서 두 드라이버의 A-MSDU 하향 수신을 비교했다. UDP 세 부하의 처리량 차이는 -0.1~+0.1%였다. 작은 조각 TCP(전후 32회씩)는 +2.2%였지만 흔들림이 커서 10% 안쪽의 차이는 가리지 못했다.
  - 현장에서 이 결함으로 생긴 문제가 확인된 적은 없고, 짧은 프레임을 실제 무선으로 보내는 재현도 하지 않았다.

## 0.8.18 (2026-12-23)

> SemVer **patch** — 0.8.17 이후 변경 5건(#614·#616·#618·#619). i.MX93 드라이버를 wlan-driver-v2 0786970 으로 올려 스캔이 운용 채널을 건너뛰어도 survey `[in use]` 행이 남고, SDIO·Wi-Fi 브링업 상태를 판정하는 `diag-9098-sdio.sh` 가 들어간다. `wifi <iface> mon` 은 띄어 쓴 옵션 값을 받고, `wifi net apply`·`net status` 의 인터페이스는 `wifi` 바로 다음에 쓴다. 설정 키·기본값은 0.8.17 과 같다.

**업그레이드 때 달라지는 것**
- `dpkg -i` 만으로는 실행 중인 드라이버가 바뀌지 않는다. 재부팅 뒤에 새 `mlan`·`moal` 이 올라간다.

- **i.MX93 드라이버를 wlan-driver-v2 0786970 으로 올려, 마지막 스캔이 운용 채널을 건너뛰어도 survey `[in use]` 행이 남게 한다**(wlan-driver-v2 #162, PR #169, SemVer patch)
  - 패키지 드라이버 고정이 728fb2c 에서 0786970 으로 바뀐다. 그 사이에 바뀐 드라이버 소스는 `mlinux/moal_sta_cfg80211.c` 하나다(moal srcversion 5DDE2817… → CA5924B4…). mlan 은 소스와 srcversion 이 그대로지만, vermagic 이 `6.6.3-lts-next-g1c0b4db17dce` 에서 `6.6.3-lts-next-g3238e2e0c47b` 로 바뀌므로 `mlan_imx93.ko` 와 debug 사본도 함께 바꾼다. `mlanutl_imx93` 과 FW 는 바이트가 그대로다.
  - 직전 스캔 결과를 받은 지 20초가 넘은 뒤의 스캔이 운용 채널을 건너뛰면, 다음에 운용 채널을 스캔할 때까지 `iw dev mlan0 survey dump` 에서 운용 채널 행이 사라졌다. 그동안 link.json `survey_in_use` 가 비고, `wifi <iface> mon c` 의 ChUtil 은 `n/a`, opcd Network 혼잡도는 UNKNOWN 이 됐다. 이제 연결 중(STA·uAP)이면 스캔 표에 운용 채널이 없을 때 마지막 행 뒤에 운용 채널 행을 하나 더 낸다. 값은 지금처럼 연결 이후 누적값이고 다른 행의 값과 순서는 그대로다.
  - 운용 채널을 드라이버가 기억한 값이 아니라 펌웨어에 물어 번호와 대역으로 정한다. 조회가 실패하면 어느 행에도 `[in use]` 를 붙이지 않는다. 연결 중에는 행마다 조회가 한 번 늘어, 38행 dump 한 번이 평균 6.8 ms 에서 11.2 ms 가 됐다.
  - 알려진 한계: 조회 도중에 스캔이 겹치면 운용 채널 행이 두 번 나올 수 있다(고치는 중의 시험본에서 299회 중 1회, 두 행의 누적 시간 차이 2 ms). logger 는 첫 행만 읽는다.
  - 2026-12-22 랩 보드(5240 MHz 연결, 주기 스캔 정지)에서 5500~5560 MHz 네 채널만 계속 스캔하며 조회했다. 운용 채널 행이 이전 드라이버에서는 575회 모두 없었고, 새 `moal` 에서는 426회 모두 하나였다. 이 시험은 새 `moal` 과 이전 `mlan` 조합이다. 드라이버가 스스로 로밍한 뒤의 동작과 uAP 는 드라이버 저장소의 호스트 시험(`survey_in_use_host_test.sh`)으로만 확인했다.
  - 같은 날 새 `mlan`·`moal` 이 함께 들어간 개발 빌드를 설치하고 재부팅한 뒤에도 확인했다. 운용 채널을 뺀 스캔 동안 395회, 운용 채널이 섞인 스캔 동안 298회 모두 `[in use]` 행이 하나였고 5240 MHz 였다.

- **SDIO·Wi-Fi 브링업 상태를 한 번에 읽어 항목마다 판정하는 `diag-9098-sdio.sh` 를 넣는다**(SemVer patch)
  - `sh /usr/local/scripts/diag-9098-sdio.sh` 가 9098 인식, SDIO 속도 모드·클럭·버스 폭·신호 전압, 컨트롤러 지원과 device tree 고속 핀 설정, 오류 카운터와 커널 로그, `mlan`·`moal` 상태, 펌웨어 파일과 버전, `mlan*` 인터페이스를 `[정상]`·`[주의]`·`[실패]`·`[확인불가]`·`[참고]` 로 출력한다. 목표 속도는 `-m sdr104|sdr50`(기본 sdr104)이다.
  - 읽기만 한다. 파일·모듈·마운트·설정을 바꾸지 않고, 펌웨어나 supplicant 에 묻는 명령에는 5초 제한을 건다. 드라이버 상태가 정상이 아니면 그 명령을 건너뛴다.
  - 읽지 못한 값은 정상으로 치지 않고 `[확인불가]` 로 낸다. 종료 코드는 0=모두 정상 1=실패 있음 2=주의 있음 3=확인불가만 있음 64=옵션 오류다.
  - 자동으로 실행되지 않는다. 기존 서비스·설정·CLI 의 동작은 그대로다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/diag-9098-sdio_test.sh`(가짜 `/sys`·`/proc` 에서 경우마다 판정 문구와 종료 코드, 파일을 바꾸지 않는지).
  - 2026-12-22 랩 보드(i.MX93) 2대에서 실행했다. 둘 다 SDR104·200 MHz·4비트·1.8 V·오류 카운터 0 을 정상으로 판정했고, 정상 17·주의 0·실패 0·확인불가 2, 종료 코드 3 이었다. 확인불가 2건은 부팅 로그가 밀려나 있던 로그 항목이다.
  - 같은 날 개발 빌드를 보드 1대에 설치하고 재부팅한 뒤 실행하자, 재부팅 직후와 AP 에 연결한 상태 모두 정상 20·주의 0·실패 0·확인불가 0, 종료 코드 0 이었다. 실제 고장 상태의 `[주의]`·`[실패]` 판정과 mlan1 을 연결한 상태는 보드에서 확인하지 못했다.
  - 그 뒤 심사 지적 4건을 고쳤다. 연결 조회·operstate·오류 카운터를 읽지 못하면 `[확인불가]`, 두 번째 SDIO 기능은 있는데 `mlan1` 이 없으면 `[주의]`, 드라이버 상태 12(비상 온도 도달)는 `[실패]` 로 내고, 속도 모드·클럭·버스 폭·전압이 모두 정상일 때만 요약에서 목표에 맞다고 한다. 고친 스크립트를 보드 2대에서 다시 실행하자 부팅 로그가 남은 보드는 정상 20·종료 코드 0, 부팅 로그가 밀려난 보드는 정상 17·확인불가 2(로그 항목)·종료 코드 3 이었고 주의·실패는 없었다. 두 보드 모두 AP 에 연결되지 않은 상태라, 고친 스크립트의 연결된 상태 표시는 보드에서 확인하지 않았다.

- **`wifi <iface> mon` 이 띄어 쓴 옵션 값을 받는다**(SemVer patch)
  - `wifi 0 mon c --roam-display 10` 처럼 도움말이 안내하는 형식으로 쓰면 값 10 을 갱신 주기로 읽고 옵션에는 값을 넘기지 않아, 모니터가 뜨지 않고 종료 코드 2 로 끝났다. `--roam-display=10` 처럼 붙여 써야만 됐다.
  - 이제 `--path`·`--interval`·`--summary-lines`·`--ping-lines`·`--roam-display` 는 다음 인자를 값으로 함께 넘긴다. 붙여 쓴 형식과 `mon c 2` 같은 주기 지정은 그대로다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_mon_cli.py`(모니터가 받는 인자를 비교).
  - 2026-12-23 랩 보드(0.8.14 설치)에서 고친 `wifi.sh` 만 임시 경로로 실행했다. 설치본이 종료 코드 2 로 끝나던 `mon c --roam-display 10`·`mon c --summary-lines 3 0.5` 에서 화면이 떴고, `mon c --roam-display=10`·`mon c 2` 는 설치본과 같은 인자로 떴다.

- **`wifi net apply`·`net status` 도 인터페이스를 `wifi` 바로 다음에 쓴다**(SemVer patch)
  - `wifi` 명령은 인터페이스를 `wifi` 바로 다음에 쓰고, 없으면 전체 대상이다. 이 둘만 `wifi net apply 0` 처럼 뒤에 받았고, `wifi 0 net apply` 는 사용법만 내고 종료 코드 1 이었다. 이제 `wifi 0 net apply`·`wifi 0 net status` 로 쓴다.
  - 인터페이스가 없을 때는 그대로다. `wifi net status` 는 mlan0·mlan1·eth0 을 모두 보이고, `wifi net apply` 는 설정 파일을 다시 읽어 바뀐 인터페이스에 적용한다. `net restart` 는 전체 대상이라 앞에 인터페이스를 쓰면 종료 코드 1 이다.
  - 옛 형식(`wifi net apply 0`)도 같은 동작을 하며 표준 오류에 새 형식을 안내한다. FTP 로 유선 LAN 설정을 바꿀 때 도는 `wifi_lan_apply.service` 는 새 형식을 쓴다.
  - `wifi <iface> net apply` 의 출력과 도움말이 "다른 인터페이스는 그대로"라고 한 것을 고친다. 동작은 그대로다. `networkctl reload` 는 `.network` 가 바뀐 인터페이스를 모두 다시 설정하므로, 저장만 해 둔 다른 인터페이스의 변경도 함께 적용된다. 예를 들어 `wifi 2 ip <주소>` 로 저장만 해 둔 상태에서 `wifi 0 net apply` 를 하면 eth0 주소도 바뀐다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_net_cli.py`.
  - 2026-12-23 랩 보드(0.8.14 설치)에서 고친 `wifi.sh` 만 임시 경로로 실행했다. AP 에 연결되지 않은 mlan0 에 `wifi 0 net apply` 를 하자 mlan0 만 다시 설정되고 eth0 주소와 접속은 그대로였다.
  - 같은 날 문구를 고치기 전의 개발 빌드(e3399012)를 랩 보드 1대에 설치하고 재부팅한 뒤 확인했다. AP 에 연결된 mlan0 에 `wifi 0 net apply` 를 하자 저장한 주소가 적용됐고, 커널의 링크 끊김 횟수(`carrier_down_count`)는 늘지 않았다. 보드 안에서 FTP 로 `LAN_IPADDR` 를 바꾸고 되돌리자 두 번 모두 응답 2.2초 뒤 eth0 주소가 바뀌었고, `wifi_lan_apply.service` 로그에 `wifi eth0 net apply` 의 결과가 남았다. eth0 주소를 저장만 해 둔 상태의 `wifi 0 net apply` 는 eth0 주소도 바꿨다.

- **mlan0 로거를 멈출 때 남던 틀린 캡처 정지 기록을 없앤다**(SemVer patch)
  - `wifi_logger_stop.sh` 가 `systemctl stop wifi_capture` 를 불렀지만 패키지에는 `wifi_capture@.service` 만 있어 실패했고, 로그에는 멈춘 것처럼 남았다. 그 줄을 지웠다. 동작은 그대로다. 캡처는 운영자가 `systemctl start|stop wifi_capture@mlan0` 으로 켜고 끈다.
  - 2026-12-23 랩 보드(0.8.14 설치)에서 캡처를 켠 채 mlan0 로거를 멈추자 캡처는 같은 프로세스로 계속 돌았고, `systemctl stop wifi_capture` 는 `not loaded` 로 종료 코드 5 였다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wifi_logger_control.py`.

## 0.8.17 (2026-12-22)

> SemVer **patch** — 0.8.16 이후 수정 1건(#611). `wifi 2 mac find` 로 eth0 에 직결된 유선 장치 MAC 을 듣기·IP(ARP)·링크 재연결 세 방식으로 찾고, `wifi {0|1} br peer` 를 없앤다. 설정 키·기본값과 드라이버는 0.8.16 과 같다.

**업그레이드 때 달라지는 것**
- `wifi {0|1} br peer [초]` 가 없어졌다. 같은 듣기는 `wifi 2 mac find [2..10]` 이다. 예전 `br peer 1`(1초 듣기)을 `mac find 1` 로 옮기면 eth0 를 재연결하는 link 방식이 되므로 그렇게 바꾸지 않는다. 이 명령을 부르던 Web UI 등은 바꿔야 한다(#611).

- **`wifi 2 mac find` 로 eth0 에 직결된 유선 장치 MAC 을 듣기·IP(ARP)·링크 재연결 세 방식으로 찾는다** (#611, SemVer patch)
  - 예전 `br peer` 는 듣기만 해서 관찰 시간 동안 아무것도 보내지 않는 장치를 찾지 못했다. 2026-12-21 랩 보드에 IPC 를 직결하자 IPC 는 링크 업 직후 0.1초 동안만 알림을 보내고 그 뒤로 조용해 `br peer`·`spoof static` 이 종료 코드 1 로 끝났다.
  - `wifi 2 mac find [초]`: 지금 `br peer` 와 같은 듣기(기본 3초). 첫 인자 `0`·`1` 은 방식 선택이라 초로는 2..10 을 쓴다.
  - `wifi 2 mac find 0|ip [IP]`: 대상 IP(인자 → `wbridge.eth_client_ip`, 빈 인자는 생략과 같다. 둘 다 없으면 종료 코드 2 와 link 안내)의 MAC 을 eth0 neigh 표(PERMANENT·NOARP 제외)에서 먼저 찾고, 없으면 arping 을 보낸다. 같은 대역 eth0 주소가 있으면 그 주소에서, 없으면 DAD 프로브(발신 0.0.0.0)로 보낸다. 같은 날 랩 IPC 는 대역 밖 발신자의 ARP 에는 답하지 않고 DAD 프로브에는 답했다. DAD 모드의 arping 은 응답을 받으면 1 로 끝나므로 MAC 은 출력 줄에서 읽는다.
  - `wifi 2 mac find 1|link [초]`: eth0 change lock 을 잡고, 관찰을 시작한 채 eth0 를 1초 내렸다 올린 뒤 캐리어가 돌아온 때부터 관찰한다(기본 10초, 1..10). 내리기 전에 eth0 IPv4 경로(table 100 포함, `proto kernel` 제외)와 PERMANENT neigh 를 기록했다가 끝에 빠진 항목만 다시 넣는다. 그사이 다른 경로가 같은 키(대상·table·metric)의 경로나 같은 IP 의 PERMANENT neigh 를 넣었으면 그 값을 그대로 두고, 같은 IP 에 동적 neigh 만 있으면 기록한 값으로 다시 고정한다. 링크가 내려가 있는 동안에는 종료 신호를 막는다. eth0 링크가 몇 초 끊기므로 브리지 통신과 eth0 관리 세션도 그동안 멈춘다.
  - 종료 코드는 세 방식 모두 0=찾음 1=없음 2=사용법 3=eth0 링크 down 4=오류다. link 가 이미 실행 중이거나 경로 복원에 실패하면 4 다. 무선 iface(`wifi 0|1 mac find`)는 사용법 오류다.
  - 등록은 지금처럼 `wifi 0 mac target <MAC>` 이 따로 한다. `mac target`·`spoof static`·부팅 탐색과 듣기 헬퍼 `wired_peer_mac.py` 의 동작은 바꾸지 않았다(헬퍼 머리말의 명령 이름만 고쳤다). ip·link 는 새 헬퍼 `usr/local/scripts/wired_peer_find.py` 가 맡는다.
  - 고정하는 테스트: `dist/wlan/usr/local/scripts/tests/test_wired_peer_find.py`(ip 방식의 neigh 우선·PERMANENT 제외·발신 IP/DAD 전환·출력 파싱, link 방식의 순서·ENETDOWN 견디기·경로 복원과 그사이 다른 경로가 쓴 새 값 유지·신호), `dist/wlan/usr/local/scripts/tests/test_wifi_mac_find.py`(세 방식 위임·eth0 잠금·내려간 링크 올리기·무선 iface 거부·`br peer` 제거).
  - 2026-12-21 랩 보드(i.MX93)에서 이 변경의 시험 빌드로 확인했다. eth0 에 직결한 IPC 는 eth0 와 다른 IPv4 대역이고 링크 업 직후 뒤로 조용했다. 듣기(3초)는 종료 코드 1, `ip <IPC IP>` 는 neigh 표에 항목이 없는 상태에서 DAD 프로브로 IPC MAC 을 찾아 0, `link` 도 IPC MAC 을 찾아 0 이었다. link 전후 `ip route show table all`(10줄)과 `ip rule`(3줄)이 같았고, eth0 는 up, `wifi_init`·`wifi_bridge@mlan0`·`wifi_logger` 는 active 였다. 인자도 `eth_client_ip` 도 없는 `ip` 와 `wifi 0 mac find` 는 2, 없어진 `br peer` 는 1 이었다. 그날은 고정 neigh 가 없었고 무선이 AP 에 붙지 않아(브리지 비활성) neigh 복원과 link 뒤 브리지 재부착을 보드에서 보지 못했다.
  - 2026-12-22 랩 보드에서 머지된 이 변경과 패키지 내용이 같은 시험 빌드(060fd010)로 다시 확인했다. 시험용 PERMANENT neigh 를 하나 넣고 `link` 를 돌리자 IPC MAC 을 찾아 0 이었고, 전후 경로(10줄)·PERMANENT neigh(1줄)·rule(3줄)이 같았다. link 뒤 브리지 재부착은 여전히 보지 못했다.

## 0.8.16 (2026-12-20)

> SemVer **patch** — 0.8.15 이후 수정 묶음(#603·#604·#607). `spoof static` 이 지금 eth0 에 보이는 유선 장치 MAC 을 그 자리에서 관찰해 하나일 때만 고정하고, 설정 파일을 고쳐 쓰는 CLI 명령(`mac base`·`wifi log` 포함)과 FTP `wconfig apply` 가 라디오 쓰기와 같은 잠금을 잡으며, `wifi eth0 spoof` 를 거부하고 쓰지 않던 `wifi_mac_get.py` 를 뺀다. 설정 키·기본값과 드라이버는 0.8.15 와 같다.

**업그레이드 때 달라지는 것**
- `wifi <iface> spoof static` 이 부팅 때 남은 `/tmp/eth0_client_mac` 대신 그 자리에서 3초 관찰한다. 후보가 0개·여럿이거나 eth0 링크가 down 이면 설정을 바꾸지 않고 종료 코드 1 로 끝나며, 예전에 파일로 성공하던 경우도 포함된다(#603).
- `wifi_init_conf.json` 을 고쳐 쓰는 CLI 명령(`mac base`·`wifi log … enable|disable` 포함)과 FTP `wconfig apply` 가 라디오 쓰기·OPC 와 같은 `radio-json.lock` 을 비차단으로 잡는다. 겹치면 설정을 바꾸지 않고 `radio JSON transaction busy` 로 실패하므로 다시 실행하면 된다. 이 명령을 부르는 Web UI 등이 실패를 처리하는지는 저장소 밖이라 확인하지 않았다(#604·#607).
- `wifi eth0 spoof static|dynamic` 을 거부한다(종료 코드 1, 설정 그대로)(#604).
- 부르는 곳이 없던 `usr/local/logger/wifi_mac_get.py` 가 업그레이드 때 지워진다(#604).

- **`wifi <iface> spoof static` 이 부팅 때 남은 파일 대신 지금 eth0 에 보이는 유선 장치 MAC 을 고정한다** (#603, SemVer patch)
  - 예전에는 부팅 탐색이 남긴 `/tmp/eth0_client_mac` 만 읽었다. 부팅 탐색을 하지 않는 구성(브리지가 켜져 있어도 `mac_mode` 가 static·default 이고 `ip_discovery=false`)에서는 재부팅 뒤 파일이 없어 다시 고정할 수 없었다. 부팅 뒤 유선 장치를 바꾸면 지금 연결되지 않은 옛 MAC 을 성공으로 기록했다.
  - 이제 `br peer` 와 같은 헬퍼(`wired_peer_mac.py`, 3초)로 그 자리에서 관찰해 후보가 정확히 하나일 때만 기록한다. 부팅 때 찾은 값과 다르면 두 값을 stderr Note 로 알린다.
  - 동작 변경: 후보가 0개(3초 동안 아무것도 보내지 않는 장치)이거나 여럿(스위치 뒤 여러 장치)이거나, eth0 링크가 down 이거나 관찰에 실패하면 설정을 바꾸지 않고 종료 코드 1 로 끝난다. 예전에 파일로 성공하던 경우도 포함된다. stderr 에 이유·후보·부팅 때 찾은 값과 고정 방법을 적는다. 고정 방법은 이미 `wbridge.mac_mode=static` 인 브리지 iface 면 `wifi <iface> mac target <MAC>` 이고, static 이 아닌 브리지 iface 면 Web UI·설정 파일에서 `mac.<iface>.target` 과 `wbridge.mac_mode=static` 을 함께 저장하는 것이다(`mac target` 은 `mac_mode` 를 바꾸지 않는다). 브리지 iface 가 아니면 target 이 부팅 때 쓰이지 않는다는 것만 알린다.
  - 실행 시간이 3초 늘고, 그동안 같은 인터페이스의 설정 변경 잠금(shared)을 쥔다. 그 사이 psk·key·stage-psk, `connect --no-save` 같은 독점 명령은 busy(종료 코드 6)로 끝날 수 있다.
  - `spoof dynamic`·`mac target`·부팅 탐색·`br peer` 는 그대로다. 적용 시점도 지금처럼 다음 부팅이다.
  - `dist/wlan/usr/local/scripts/tests/test_wifi_spoof_mac_mode.py` 가 가짜 관찰 헬퍼로 고정하는 것: 후보 하나인 경우(부팅 파일 없음·깨짐·같음·다름), 거부하는 경우(0개·여럿·링크 down·오류·사용법·형식 오류, 부팅 파일 있음·없음, 브리지 iface 가 아닐 때의 안내), 링크·라우트·neigh 명령을 부르지 않고 부팅 파일을 바꾸지 않는 것.
  - 2026-12-20 랩 보드에서 master 512d3876 정규 빌드로 확인했다. 브리지를 켜고 `mac_mode=static`·`ip_discovery=false` 로 재부팅한 뒤, 아무도 보내지 않을 때와 두 유선 장치가 함께 보낼 때(후보 2개)는 종료 코드 1 로 설정이 그대로였고, 새 유선 장치만 보낼 때 그 MAC 을 기록해 다시 재부팅하자 mlan0 이 그 MAC(`source=target`)이 됐다.
- **설정 파일을 고쳐 쓰는 CLI 명령이 라디오 쓰기와 같은 잠금을 잡고, MAC·브리지 안내를 실제 동작에 맞춘다** (#604, SemVer patch)
  - 설정 기록 잠금: `wifi_init_conf.json` 을 읽고 고쳐 쓰는 CLI 경로가 라디오 쓰기·OPC 와 같은 `radio-json.lock`(비차단)을 잡는다. 대상은 `set`·`cal`·`txpwrlimit`·`stand`, `<iface>`(eth0 포함) 의 `standard`·`txpwrlimit`·`cal`·`roam`·`mac target`·`spoof`·`br txq`·`br <engine>`·`br profile … apply`·`stat interval`·`rate`·`mcs` 다. FW 송신출력 적용(`<iface> txpwrlimit`)이나 보정·송신출력 파일 반입(`cal`·`txpwrlimit` 의 `*.conf`)이 있는 명령은 그보다 먼저 잠금을 잡는다. 예전에는 라디오 쓰기(radio-apply·nss·antcfg·OPC)와 읽기~기록 구간이 겹치면 한쪽 변경이 사라질 수 있었다.
  - 동작 변경: 다른 프로세스가 잠금을 쥐고 있으면 설정을 바꾸지 않고 `Error: radio JSON transaction busy; <키> not changed` 와 종료 코드 1 로 끝난다. 라디오·OPC 트랜잭션과 겹칠 때뿐 아니라 위 명령끼리 동시에 돌 때, nss·antcfg 가 도는 동안에도 그렇다. 이때 FW 송신출력과 반입할 파일도 바꾸지 않는다. 다시 실행하면 된다. 전역 명령(`set`·`cal`·`txpwrlimit`·`stand`)과 eth0 대상 명령(`wifi eth0 cal`·`standard` 등)도 이제 잠금 디렉터리(`/run/wifi`)를 만들 수 있어야 한다.
  - `br status` 의 `eth_sweep_subnet` 안내를 `ip_discovery=true` 이면 `mac_mode` 와 상관없이 낸다. #597 부터 부팅 탐색이 도는 조건과 같다.
  - 브리지 iface 가 아닌 iface 에서 `mac target` 의 MAC 오류 안내가 `mac_mode=dynamic` 으로 되돌린다고 하지 않고, 그 iface 는 부팅 때 target 대신 base MAC 을 쓴다고 알린다. 브리지 iface 의 안내는 그대로다.
  - `wifi eth0 spoof static|dynamic` 을 `mac target` 처럼 거부한다(설정 그대로, 종료 코드 1, 유선 관찰도 하지 않음). eth0 는 부팅 때 base MAC 만 써서 기록한 target 이 쓰이지 않았다.
  - 부르는 곳이 없던 `usr/local/logger/wifi_mac_get.py` 를 패키지에서 뺐다. 업그레이드하면 dpkg 가 기존 파일을 지운다.
  - 인계 문서(`docs/wifi_init_conf_webui_handoff.md`) 6절의 "타겟 보드에서는 아직 시험하지 않았다" 를 #600 보드 시험 결과로 바꿨다.
  - 이번에 고치지 않은 같은 부류(잠금 없이 설정 파일을 쓰는 경로): `mac base`(`write_mac.sh`, 자체 MAC 잠금만 잡음), `wifi log`(`wifi_logger_control.sh`), FTP `wconfig apply`. 이 셋은 #607 에서 고쳤다.
  - `test_wifi_conf_json_guard.py` 가 위 경로마다 잠금이 차 있으면 설정을 그대로 두는 것, 그때 FW 적용·파일 반입·`Updated:` 출력도 없는 것, mv 실패가 실패로 끝나는 것을, `test_wifi_spoof_mac_mode.py` 가 `spoof static` 의 잠금, eth0 거부, `mac target` 안내, `br status` 안내를 고정한다. `wifi_cal_backup_test.sh` 는 잠금 디렉터리를 작업 디렉터리로 옮긴다.
  - 2026-12-20 랩 보드에서 master 512d3876 정규 빌드로 확인했다. 다른 프로세스가 `/run/wifi/radio-json.lock` 을 쥔 동안 `wifi mlan0 roam diff`·`br txq` 는 종료 코드 1 과 busy 문구로 끝나고 JSON 이 그대로였으며, 잠금이 풀린 뒤에는 기록됐다. `wifi eth0 spoof static` 은 종료 코드 1 로 거부되고 JSON 이 그대로였다.
- **`mac base`·`wifi log … enable|disable`·FTP `wconfig apply` 도 라디오 쓰기와 같은 잠금을 잡고 설정 파일을 고쳐 쓴다** (#607, SemVer patch)
  - #604 에서 남긴 세 경로다. 각 경로가 `wifi_init_conf.json` 을 읽기 직전부터 고쳐 쓴 직후(mv)까지만 `radio-json.lock`(비차단)을 쥔다. 뒤이은 `.link`·`.bak` 기록이나 systemd 동기화 동안은 풀어 둔다.
  - 동작 변경: 다른 프로세스가 잠금을 쥐고 있으면 설정을 바꾸지 않고 실패로 끝난다. 다시 실행하면 된다.
    - `wifi <iface> mac base <MAC>`: JSON·`.link`·`.bak` 를 모두 그대로 두고, `Error: radio JSON transaction busy; mac.<iface>.base not changed` 다음 줄에 기존 `Error: write_mac.sh failed …` 를 내고 종료 코드 1 로 끝난다. 설정 파일이 없어 JSON 을 쓰지 않을 때는 잠금을 잡지 않는다.
    - `wifi log system enable|disable`·`wifi <iface> log enable|disable`: 설정과 systemd 를 그대로 두고 `Error: radio JSON transaction busy; <키> not changed`(키는 `logger.enabled` 또는 `<iface>.logger.enabled`)와 종료 코드 1 로 끝난다.
    - `quote wconfig apply`: JSON 에 저장하는 키(`NTP_FUNC`·`SNMP_FUNC`·`SNMP_TRAP_IPADDR`·`SNMP_TRAP_WLAN`·`SNMP_TRAP_CHAN`·`SNMP_COMMUNITY`)가 `wconfig.result` 에 `failed settings save failed: radio JSON transaction busy` 로 남는다. 활성화 키(`NTP_FUNC`·`SNMP_FUNC`·`SNMP_TRAP_WLAN`·`SNMP_TRAP_CHAN`)는 뒤이은 `wifi_apply_enabled.sh` 가 실패하면 지금처럼 그 실패 이유로 바뀐다. 나머지(timesyncd·snmpd·rsyslog·eth0 등)는 JSON 저장이 실패할 때와 같이 처리한다.
  - 세 경로 모두 잠금 디렉터리(`/run/wifi`, `WIFI_RUN_DIR` 로 바꿀 수 있음)를 만들 수 있어야 한다. 이 명령을 부르는 Web UI 등이 실패를 처리하는지는 저장소 밖이라 확인하지 않았다.
  - `update_mac_test.sh`(T32)·`test_wifi_logger_control.py`·`test_ftpcmd_wconfig.py` 가 잠금이 차 있으면 설정을 그대로 두는 것과 잠금이 풀리면 기록하는 것을 고정한다. `wifi.sh` 가 `write_mac.sh` 경로를 고정해 부르므로 `mac base` 는 `write_mac.sh` 를 직접 실행해 확인한다.
  - 2026-12-20 랩 보드에서 master 1762de44 정규 빌드로 확인했다. 다른 프로세스가 잠금을 쥔 동안 `mac base`·`wifi log system enable`·`wifi mlan0 log enable` 은 종료 코드 1 로, FTP `quote wconfig apply`(`SNMP_TRAP_IPADDR` 한 키)는 `550 Failed: wconfig exited 4` 와 위 `wconfig.result` 줄로 끝났고 JSON·`.link`·`.bak` 이 그대로였다. 잠금이 풀린 뒤에는 모두 기록됐다. vsftpd 가 실행한 `wconfig` 도 같은 잠금을 봤다.

## 0.8.15 (2026-12-19)

> SemVer **patch** — 0.8.14 이후 수정 묶음(#573·#574·#577·#580·#583·#586·#592~#595·#597·#600). `wifi br peer` 로 eth0 에 보이는 유선 장치 MAC 후보를 읽고, `spoof static|dynamic` 이 부팅 때 MAC 결정 방식(`wbridge.mac_mode`)까지 바꾸며, `txpwr` dBm 설정·`mon c` 업스트림 단계 대조·로그인 셸 `reboot` 기록을 더하고, bgscan 이 운용 주파수와 연결 SSID 를 스캔해 survey `[in use]` 행이 사라지지 않게 한다. 양산 발급 도구(패키지 밖 `scripts/factory`)는 opcd 의 실제 제어 포트로 대조한다. 드라이버는 0.8.14 와 같다.

**업그레이드 때 달라지는 것**
- `wifi <iface> spoof static|dynamic` 이 `wbridge.mac_mode` 도 함께 쓴다. 이전 버전에서 `spoof static` 을 했지만 `mac_mode` 가 dynamic 으로 남은 장치는 업그레이드만으로 바뀌지 않으므로 다시 실행해야 한다(#597).
- `wbridge.ip_discovery=true` 이면 `mac_mode` 가 static·default 여도 부팅 때 유선 peer 탐색이 돌고, dynamic 이 아니면 그 전에 `/tmp/eth0_client_ip`·`/tmp/eth0_client_mac` 을 비운다(#597).
- bgscan 이 conf `freq_list` 밖의 운용 주파수와 conf 에 없는 연결 SSID 도 스캔한다. wpa native owner(`roaming.enabled=false`)에서는 스캔 주기마다 `wpa_cli get_network` 를 한 번 더 부른다(#580·#583).
- 운용 채널 survey 행이 없으면 `mon c` 의 ChUtil 은 `n/a` 와 사유를, SNMP noise 는 빈 값을 낸다. 종전에는 다른 채널 값을 보였다(#580).
- SSH·콘솔 로그인 셸에서 인자 없이 실행한 `reboot`·`systemctl reboot` 이 logger.log 에 `event=reboot_request` 로 남는다. 이미 열린 세션은 다시 로그인해야 적용된다(#586).
- `wifi_init_conf.json` 의 `wbridge._comment` 설명 두 줄(`ip_discovery`·`eth_link_wait_sec`)이 새 문구로 바뀐다. 설정 값은 그대로다(#597).

- **`wifi {0|1} br peer [초]` 로 지금 eth0 에 보이는 유선 장치 MAC 후보를 읽기 전용으로 출력한다** (#600, SemVer patch)
  - 웹 UI 의 "현재 유선 장치 MAC 읽기" 버튼용이다. 새 헬퍼 `wired_peer_mac.py` 가 정해진 시간(기본 3초, 1..10초) 동안 eth0 로 들어오는 프레임의 출발지 MAC 을 모아, 관찰한 프레임 수가 많은 순으로 한 줄에 하나씩 낸다. 종료 코드는 0=후보 있음, 1=없음(stdout 비어 있음), 2=인자 오류, 3=eth0 링크 down, 4=오류다.
  - 보드가 eth0 로 내보낸 프레임(브리지가 무선 쪽에서 넘긴 프레임), eth0 자신의 MAC, zero·그룹 출발지, 목적지가 IEEE 802.1 link-local(STP·LLDP 등)인 프레임은 뺀다. mlan0·mlan1 MAC 과 target MAC 은 빼지 않는다(dynamic 은 유선 장치 MAC 을 브리지 인터페이스에 복제한다).
  - eth0 링크·promisc·라우트·neigh·`/tmp` 파일·설정은 바꾸지 않고, 설정 변경 잠금도 잡지 않는다. 부팅 때 도는 `wired_mac_ip_get.py` 와 `/tmp/eth0_client_mac` 은 그대로다.
  - 계약(출력 검사 규칙, 옛 패키지 구분, 한계, 웹 UI 쪽과 맞출 권한·제한 시간)은 `docs/wifi_init_conf_webui_handoff.md` §6 에 적었다. `dist/wlan/usr/local/scripts/tests/test_wired_peer_mac.py` 가 가짜 소켓으로 후보 거르기·종료 코드·관찰 시간 상한·소켓 옵션을 보고, `test_wifi_br_peer.py` 가 `wifi.sh` 위임·종료 코드 전달·설정 변경 잠금 면제를 본다. 2026-12-19 랩 보드에서 master a4923892 정규 빌드로 확인했다. 브리지를 끈 상태에서 후보에 유선 장치 MAC 이 나오고 eth0 MAC 은 없었으며, 인자 11 은 2, 트래픽 없는 3초는 1 로 끝났다. 브리지를 켠 상태에서는 보드가 eth0 로 내보낸 무선 쪽 출발지 프레임이 후보에 들지 않았다. 무트래픽 종료 코드 1 과 `/tmp/eth0_*` 불변은 브리지를 끈 상태에서만 봤다.

- **`wifi <iface> spoof static|dynamic` 이 출력한 대로 부팅 때 MAC 결정 방식(`wbridge.mac_mode`)까지 바꾼다** (#597, SemVer patch)
  - 예전에는 `mac.<iface>.target` 만 고쳐, 기본값(`mac_mode=dynamic`)에서 `spoof static` 을 해도 부팅 때 계속 동적 복제를 했고, `mac_mode=static` 에서 `spoof dynamic` 을 하면 동적 복제가 아니라 base MAC 을 썼다.
  - 브리지 iface(`wbridge.bridge_iface`, 빈 값·알 수 없는 값은 `wifi_init.sh` 처럼 mlan0)에서는 target 과 `wbridge.mac_mode` 를 jq 한 번으로 함께 쓴다. 기록에 실패하면 설정은 바뀌지 않고 0 이 아닌 코드로 끝난다. 다른 iface 에서는 target 만 쓰고 부팅 때 쓰이지 않는다고 안내한다.
  - `spoof static` 은 유선 peer MAC 파일(`/tmp/eth0_client_mac`)이 비었거나 유니캐스트 MAC 이 아니면 설정을 바꾸지 않고 실패한다.
  - `wifi <iface> mac target <MAC>` 은 지금처럼 target 만 저장한다. `mac_mode` 가 static 이 아니거나 브리지 iface 가 아니면 부팅 때 쓰이지 않는다는 안내를 stderr 로 낸다. 성공 출력과 종료 코드는 그대로다.
  - 브리지가 꺼져 있으면(`wbridge.enabled` 또는 브리지 iface 의 `enabled` 가 true 가 아님) `spoof`·`mac target` 은 설정을 저장하되 부팅 때 base MAC 을 쓴다고 stderr 로 안내한다.
  - 적용 시점은 지금처럼 다음 부팅이다. 이미 `spoof static` 을 했지만 `mac_mode` 가 dynamic 인 장치는 업그레이드로 바뀌지 않으므로 다시 실행해야 한다.
  - `wbridge.ip_discovery=true` 이면 `mac_mode` 가 static·default 여도 부팅 때 유선 peer 탐색(`wired_mac_ip_get.py`)을 돌린다. 예전에는 dynamic 에서만 돌아, peer_route 구성에서 `mac_mode=static`(웹 UI 또는 `spoof static`)이면 peer host route 가 등록되지 않아 BD↔유선 peer IP 통신이 끊겼다. dynamic 이 아니면 탐색 전에 `/tmp/eth0_client_ip`·`/tmp/eth0_client_mac` 을 비워 직전 실행의 peer 로 route·neigh 가 다시 걸리지 않게 한다. 유선 peer 가 보드보다 늦게 켜지거나, 재부팅 없이 wifi_init 을 다시 실행한 뒤 탐색이 peer 를 놓치면 지금처럼 `wifi <0|1> br route auto` 로 다시 등록해야 한다.
  - `dist/wlan/usr/local/scripts/tests/test_wifi_spoof_mac_mode.py` 가 기록된 설정을 `wifi_init.sh` 원문의 설정 읽기·브리지 활성 게이트·`resolve_mac` 에 넣어 부팅 때 고를 MAC 과 출처까지 본다. `test_wifi_init_mac.py` 는 `wifi_init.sh` 원문의 MAC 단계로 탐색 게이트와 파일 비우기를 보고, `ip_discovery` 읽기를 `wired_mac_ip_get.py` 와 같은 판정으로 대조한다. 2026-12-19 랩 보드에서 master a4923892 정규 빌드로 `spoof static` 뒤 재부팅하면 `source=target`, `spoof dynamic` 뒤에는 `source=dynamic` 인 것을 확인했다. static 이면서 peer_route 인 장치의 peer host route 생성은 보드에서 보지 않았다.

- **양산 발급 도구가 opcd의 실제 제어 포트로 대조하고 기록 후 SSH 실패를 원장에 남긴다** (#592, #593, #594, #595, SemVer patch)
  - 대조용 SSH 실행 실패와 시간 초과는 종료 코드 6으로 구분해 기록한다. SSH가 잘못 해석할 임시 경로는 첫 연결 전에 거부한다. 확인·암호 입력 종료, 미지원 키 알고리즘과 잘못된 UID를 기존 종료 코드로 처리한다.

- **`wifi <iface> txpwr`에서 현재 링크 또는 지정 PHY의 송신 출력을 dBm 단위로 설정한다** (#574, SemVer patch)
  - `set`·`status`·`auto`로 런타임 출력 설정, 조회, 자동 복원을 지원한다. `set`에서 대상을 생략하면 현재 링크의 PHY 그룹에 적용한다. 기존 프로파일 저장 동작을 유지하고 공백이 있는 설정 파일 경로도 드라이버 도구에 한 인자로 전달한다.

- **SSH·콘솔 로그인 셸에서 직접 실행한 `reboot`와 `systemctl reboot`의 요청을 기록한다** (#586, SemVer patch)
  - 인자 없이 실행할 때 명령, 실행 계정, 접속 유형, 가동 시간을 `local0.notice`로 보낸다. 기록에 실패해도 원래 명령을 실행한다. 기존 세션에서는 다시 로그인해야 적용된다.

- **`wifi <iface> mon c` 한 화면에서 브리지 업스트림(유선 입력 → 브리지 → 무선 송신 큐 → FW 송신)을 단계별로 대조한다**(#577, SemVer patch)
  - compact 화면에 `[Upstream]` 줄을 더한다. 유선 RX(pkt/s, Mbps, 유선 인터페이스는 `wbridge.moal.peer`, 기본 eth0), 브리지 p2w fwd·err·drop 초당 변화, 무선 qdisc 의 현재 backlog(패킷)와 dropped 초당 변화(`tc -s qdisc` root 항목), 최근 60초 qdisc 드롭 합계와 마지막 드롭 시각·건수, FW TX·RETRY·FAIL 초당 변화(link.json `mwlan_log`)다.
  - 초당 값은 표본 사이의 실제 경과 시간으로 나눈다. FW 값은 link.json 을 연 파일의 mtime 을 표본 시각으로 쓰고, 로거가 다시 쓰기 전에는 직전 값을 유지한다. 첫 표본은 `wait`, 카운터 감소는 `reset`, link.json 이 5초 넘게 갱신되지 않으면 `stale`, 읽기 실패는 `n/a` 로 보여 유효한 0 과 구별한다.
  - `d` 키로 장애 상세를 열고 닫는다. 상세는 Summary·Ping 자리에 드라이버 debug 의 BE 송신 대기(`wmm_tx_pending[2]`, q0..q3 함께), 호스트→카드 송신 실패(`num_tx_h2c_fail`), FW 명령 타임아웃(`num_cmd_timeout`)을 보인다. 타임아웃이 기록된 드라이버는 debug 를 읽을 때마다 dmesg 에 오류 줄을 남기므로 상세가 열려 있을 때만 5초마다 읽는다.
  - 80×24 처럼 작은 터미널에서는 열린 상세가 위로 올라와 Scan·Roam 줄과 `[Upstream]` 끝부분을 덮는다. 링크·보드 줄까지 덮어야 하면 `terminal too small` 한 줄만 보이고 debug 를 읽지 않는다. Summary 를 놓을 자리가 없으면 필요한 행 수를 적은 한 줄로 접는다. `d` 외의 키는 갱신 주기를 당기지 않고, 브리지 통계는 한 주기에 한 번만 읽는다.
  - `wifi <iface> mon c help` 는 curses·장치 조회 없이 한국어 현장 매뉴얼(화면 순서, 단위와 누적·초당·현재값 구분, 최근 드롭 읽는 법, 카운터를 세는 곳, 장애 판독 예시 4개)을 출력하고 0 으로 끝난다. 기존 `mon`·`mon c [interval]` 호출과 갱신 주기 인자는 그대로다.
  - 2026-12-13 랩 보드(0.8.14 설치본에서 바뀐 `wifi_link_monitor.py` 만 임시 경로로 실행)에서 같은 30 Mbps 브리지 업스트림을 기존 화면과 180초씩 비교했다. 모니터 CPU 는 코어 1개 기준 1.18 % 에서 2.11 % 로 늘었고, 표시값은 같은 시점의 독립 계수와 맞았다. 수신 손실 차이는 회차당 1회 측정이라 무선 변동과 구분되지 않는다.
- **운용 채널의 survey `[in use]` 행이 빠졌을 때 다른 채널 값을 현재 채널 값처럼 보이지 않고, 주기 bgscan 이 그 행을 지우지 않게 한다**(#580, SemVer patch)
  - moal 은 마지막 스캔 표에 운용 채널이 있을 때만 `[in use]` 행(연결 이후 누적 점유율)을 만든다. 실행 중 wpa 설정이 conf 파일과 갈라지면(`wifi connect --no-save` 등) bgscan 이 conf 의 `freq_list` 만 스캔해 매 주기 그 행을 지웠다. 그동안 link.json `survey_in_use` 가 비어 opcd Network 혼잡도가 UNKNOWN 으로 남았다.
  - `wifi <iface> mon c` 의 ChUtil 과 SNMP noise 는 다른 채널 행으로 대체하지 않는다. 운용 채널 행이 없으면 ChUtil 은 `n/a` 와 사유를, SNMP noise 는 빈 값을 낸다.
  - bgscan 은 연결 중이고 conf `freq_list` 가 있을 때 운용 주파수가 목록 밖이면 맨 앞에 더해 스캔하고, (주파수, 목록) 조합이 바뀔 때 한 번 warn 로그를 남긴다. 목록이 없는 전 대역 스캔은 그대로다.
  - 설정이 갈라진 동안 bgscan 이 conf 의 SSID 로 스캔하는 점은 아래 #583 항목에서 고친다. opcd 로그 문구는 아래 OPCd 항목에서 고친다.
- **OPCd(wlan-opc 30fb7d8 → 59f3572, PR #234): 운용 채널 survey 행이 없을 때 진단 로그가 펌웨어를 탓하지 않고 스캔 원인을 적는다**(#580, SemVer patch)
  - 연결 중인데 survey 의 운용 채널 행이 없는 표본이 이어지면 opcd 가 stderr 에 한 번 남기는 진단 줄이 "the firmware may not report the channel busy time (CCA)" 대신, 드라이버는 마지막 스캔 결과에 운용 채널이 있을 때만 그 행을 보고하므로 다른 채널 스캔이 행을 가린다고 적는다. 진단을 남기는 조건·횟수와 Network 혼잡도 UNKNOWN 판정은 그대로다.
  - 함께 들어오는 wlan-opc PR #225·#227(시험 Makefile·시험 코드), #231(주석·문서)은 동작을 바꾸지 않고, #228·#232·#233 은 CI 워크플로(`.github/`)만 바꾼다.
- **테스트**: wlan-opc `opcd/tests/test_fault_probe.c` 가 진단 줄이 스캔 원인을 적고 "firmware" 를 담지 않는지 본다. `59f3572` 에서 `make check` 는 종료 코드 0 이다. 2026-12-14 랩 보드(머지된 60db348 개발 빌드, opcd 는 `systemctl start` 로 띄우고 시험 문턱 1 %)에서 운용 채널 행이 빠진 동안 새 진단 줄이 저널에 한 번 남고 옛 문구는 없는 것을 확인했다.
- **bgscan 이 실행 중 wpa 설정과 conf 파일이 갈라져도 연결 중인 네트워크를 스캔하고, conf 를 다시 읽지 못해도 지난 운용 주파수로 스캔하지 않는다**(#583, SemVer patch)
  - 연결 SSID(`wpa_cli status` 의 `ssid=`)가 conf 의 기본 SSID·추가 SSID 에 없으면 기본 SSID 바로 뒤에 지정 probe 한다. 조건은 기본 SSID probe 와 같아서 `ssid_filter=false`(추가 SSID 없음)의 와일드카드 스캔과 wpa native owner 의 passive 스캔은 그대로다. (연결 SSID, conf 기본 SSID, probe 여부) 조합이 바뀔 때 한 번 warn 로그를 남기며, 문구는 만든 스캔 명령이 그 SSID 를 실제로 probe 하는지에 맞춘다.
  - wpa native owner(`roaming.enabled=false`)에서는 연결 network 의 실행 중 `freq_list` 가운데 conf 목록에 없는 주파수를 앞에 더한다. 그 owner 의 wpa_supplicant 는 실행 중 설정으로 후보를 고르기 때문이다. 이 때문에 스캔 주기마다 `wpa_cli get_network` 를 한 번 더 부른다. wifi_roam owner 는 로밍이 conf `freq_list` 채널의 후보만 받으므로 conf 목록과 운용 주파수(#580)를 그대로 쓴다.
  - conf 를 다시 읽지 못하면 직전 스캔 명령을 그대로 쓰지 않고, 마지막으로 읽은 conf 값에 현재 운용 주파수와 연결 SSID 를 붙여 다시 만든다. 시작한 뒤 한 번도 읽지 못했으면 지금처럼 스캔하지 않는다.
  - conf 와 실행 중 설정이 같으면 스캔 명령은 바뀌지 않는다. conf 작성기가 전역과 각 network 에 같은 `freq_list` 를 쓰기 때문이다.
  - `dist/wlan/usr/local/logger/tests/test_bgscan_run_scan.py` 에 두 backend, 설정이 같을 때 같은 명령, `ssid_filter=false`, passive, 재로드 실패, status 해석, warn 문구가 만든 명령과 맞는지 보는 시험을 더했다. 2026-12-14 랩 보드(머지된 9fb9ea0 개발 빌드, iw backend)에서 conf 와 실행 중 연결이 갈라진 상태로 bgscan 이 운용 주파수와 연결 SSID 를 함께 스캔하고, survey `[in use]` 행이 16회 관측 내내 남는 것을 확인했다. wpa native owner 경로와 conf 재로드 실패 경로는 보드에서 보지 않았다.
- **새 클론에서 개발 빌드 없이 `./build.sh --release` 한 번으로 공식 산출물을 만든다**(#573, SemVer patch)
  - 릴리스 게이트(`validate_release.sh pre`)가 빌드 앞에서 돌아, 이전 개발 빌드가 남긴 스테이징이 없으면 게이트 2/4 가 wlan-bridge 파일 12개를 찾지 못해 멈췄다. bridge 없는 빌드처럼 2/4 를 통과해도 3/4 자체 시험이 스테이징된 실행 파일(opcd·vhlctl·vhld, bridge 가 있으면 wbridge 도)을 복사하지 못해 멈췄다. 게이트를 wbridge·wlan-opc·vhld 스테이징 뒤, 패키징 앞으로 옮겼다. 게이트는 이제 이전 빌드가 남긴 사본이 아니라 이번 빌드의 산출물을 검사한다. 검사 항목은 그대로다.
  - 게이트가 실패하는 빌드는 빌드를 마친 뒤 멈춘다. 패키지 payload 는 바뀌지 않는다.
  - 네이티브 ARM64 빌드는 3/4 가 cross 이름(`wbridge_imx93`)을 요구해 여전히 멈춘다. 이번 변경의 범위 밖이다.
  - `scripts/qa/test_release_gate_coverage.py` 에 스테이징이 없는 임시 루트에서 게이트가 불릴 때 2/4·3/4 가 읽는 산출물이 모두 있는지 보는 시험을 더했다.

## 0.8.14 (2026-12-07)

> SemVer **patch** — 0.8.13 이후 수정 묶음(#566·#570·#571). i.MX93 드라이버를 wlan-driver-v2 728fb2c 로 바꿔 스캔·결합·uAP·TDLS 설정 프레임에서 받은 요소를 요소 길이 안에서만 읽고 Multiple BSSID 에서 거절된 프로파일의 버퍼 누수를 막으며(wlan-driver-v2 #141·#143·#145·#147·#151·#152·#156), 호출하는 곳이 없던 i.MX8 고정 MAC 도구 두 개를 뺀다.

**업그레이드 때 달라지는 것**
- `dpkg -i` 만으로는 실행 중인 드라이버가 바뀌지 않는다. 재부팅 뒤에 새 `mlan`·`moal` 이 올라간다.
- 스캔한 AP 의 WPA·RSN 요소가 pairwise 목록을 다 담지 못하면 그 AP 에는 해당 cipher 가 없는 것으로 판정된다. 종전에는 요소 밖 바이트에 따라 결과가 정해졌다(wlan-driver-v2#151).
- 모르는 OUI 의 벤더 요소가 OUI 3바이트뿐인 것만 있는 AP 와 결합할 때 결합 명령에 `TLV_TYPE_AP_INFO` 가 실리지 않는다(wlan-driver-v2#145). uAP 로 쓸 때 벤더 요소가 OUI 3바이트짜리뿐인 단말에는 단말 추가 명령에 `VENDOR_IE_OUIS_TLV_ID` 가 실리지 않는다(wlan-driver-v2#147).
- TDLS 상대가 보낸 짧은 요소는 무시되고, 짧은 WMM 요소를 보낸 상대는 WMM 으로 표시되지 않는다(wlan-driver-v2#147·#152).
- dpkg 가 `wifi_mac_save.py`·`wifi_mac_set.py` 를 지운다. target MAC 을 고르고 적용하는 동작은 그대로다(#566).

- 호출하는 곳이 없던 i.MX8(`PCIE9098` 블록) 고정 MAC 도구 `wifi_mac_save.py`·`wifi_mac_set.py` 를 패키지에서 뺀다(#566, SemVer patch). target MAC 은 지금처럼 `wifi_init.sh` 가 고르고 `update_mac.sh` 가 systemd `.link` 에 기록해 적용하며 동작은 바뀌지 않는다. 업그레이드하면 dpkg 가 두 파일을 지운다. 스키마·가이드·WebUI 인계 문서·knob 감사 표의 target MAC 소비자와 "mod_para 블록 `mac_addr=` 주입" 서술, `wifi.sh` 주석을 지금 경로에 맞추고, i.MX8 금지 시험이 `usr/local/logger/*.py` 전체를 예외 없이 검사한다.
- **i.MX93 드라이버를 wlan-driver-v2 56e8f28 로 올린다**(wlan-driver-v2 #141·#143·#145, PR #142·#144·#146, SemVer patch)
  - 패키지 드라이버 고정이 f0e2118 에서 56e8f28 로 바뀐다. 그 사이에 바뀐 모듈·도구 소스는 `mlan/mlan_scan.c` 하나라 `mlan_imx93.ko` 와 debug 사본 `mlan.ko` 만 바뀐다(srcversion A3447C78… → 94589E8E…). 같은 ref 로 다시 빌드한 `moal_imx93.ko`·`mlanutl_imx93` 은 바이트가 그대로이고 FW 도 그대로다.
  - 담긴 드라이버 수정은 모두 스캔으로 받은 비콘·프로브 응답의 요소 해석에 있다.
    - Multiple BSSID 요소의 nonTx 프로파일이 요소 길이 검사에서 거절될 때 그 프로파일의 beacon 버퍼를 해제한다. 종전에는 거절된 프로파일마다 버퍼 하나가 해제되지 않고 남았다(wlan-driver-v2#141).
    - OWE transition 요소를 요소 길이 안에서만 읽는다. 길이가 모자라거나 SSID 길이가 0 이거나 32 를 넘는 요소는 그 요소만 건너뛰고 뒤따르는 요소를 계속 해석한다. 종전에는 요소 밖을 읽었고, SSID 길이가 틀리면 뒤따르는 요소를 해석하지 않은 채 성공으로 끝났다(wlan-driver-v2#143).
    - OUI 와 OUI 종류 4바이트를 담지 못하는 벤더 요소를 건너뛴다. 종전에는 요소 밖 바이트를 OUI 로 비교했다. nonTx 프로파일의 SSID 를 받을 때 OWE 전환 BSSID 의 앞 4바이트까지 지우던 초기화도 `ssid` 필드만 지우게 고쳤다(wlan-driver-v2#145).
- **업그레이드 때 달라지는 것**: `dpkg -i` 만으로는 실행 중인 드라이버가 바뀌지 않고 재부팅 뒤에 올라간다.
  - 모르는 OUI 의 벤더 요소가 OUI 3바이트뿐인 것만 있는 AP 와 결합할 때 결합 명령에 `TLV_TYPE_AP_INFO` 가 실리지 않는다. 종전에는 그런 요소도 벤더 OUI 목록에 들어가 이 TLV 가 실렸다.
- **테스트**: 드라이버 저장소의 호스트 테스트 3개(`mbssid_nontx_leak`·`owe_transition_len`·`scan_elem_bounds`)가 세 수정을 고정한다. 보드에서는 재지 않았다.
- **i.MX93 드라이버를 wlan-driver-v2 728fb2c 로 올린다**(wlan-driver-v2 #147·#151·#152·#156, PR #148·#149·#150·#153·#154·#155·#157, SemVer patch)
  - 패키지 드라이버 고정이 56e8f28 에서 728fb2c 로 바뀐다. 그 사이에 mlan(`mlan_misc.c`·`mlan_scan.c`·`mlan_sta_rx.c`)과 mlinux(`moal_cfg80211.c`·`moal_sta_cfg80211.c`·`moal_uap_cfg80211.c`) 소스가 바뀌어 `mlan_imx93.ko`·`moal_imx93.ko` 와 debug 사본 `mlan.ko`·`moal.ko` 가 바뀐다(srcversion mlan 94589E8E… → F3A7EA3B…, moal 6E1F6284… → 5DDE2817…). 같은 ref 로 다시 빌드한 `mlanutl_imx93` 은 바이트가 그대로이고 FW 도 그대로다.
  - 담긴 드라이버 수정은 모두 받은 요소를 요소 길이 안에서만 읽게 하는 것이다.
    - OUI 를 다 담지 못하는 짧은 벤더 요소를 건너뛰거나 아는 OUI 가 아닌 것으로 다룬다. uAP 가 받은 결합 요청(Apple·WMM 판정, 벤더 OUI 목록, 다중 AP 요소), 사용자 공간이 넘긴 결합·스캔·비콘 요소(mlinux 일곱 함수), TDLS 설정 프레임의 벤더 요소가 대상이다. TDLS 의 WMM 요소는 QoS 정보까지 담지 못하면(본문 7바이트 미만) WMM 으로 받지 않는다. 종전에는 요소 밖 바이트를 OUI 로 비교했다(wlan-driver-v2#147).
    - 스캔으로 받은 WPA·RSN 요소에서 pairwise cipher 를 요소 길이 안에서만 찾는다. 그룹 cipher·개수가 들지 않거나 개수만큼의 suite 가 요소 안에 없으면 어느 cipher 도 없는 것으로 본다(wlan-driver-v2#151, PR #153).
    - uAP 시작 때 비콘 tail 의 WPA·RSN 요소에 pairwise 목록이 다 들지 않으면 그 요소를 거부한다. 제품 커널(6.6)이 컴파일하는 분기는 이 결과를 쓰지 않으므로 바뀌는 것은 요소 밖 읽기가 없어지는 것뿐이다(wlan-driver-v2#151, PR #154).
    - TDLS 설정 프레임의 HT 능력·HT 동작·20/40·Link ID·VHT 능력·VHT 동작·AID·QoS 정보·확장 요소가 최소 길이보다 짧으면 무시한다. 종전에는 구조체 크기만큼 요소 밖을 읽었다(wlan-driver-v2#152).
    - TDLS 설정 프레임의 HE 동작 요소가 16바이트보다 길면 받은 프레임은 그대로 두고 저장한 복사본의 길이만 16 으로 줄인다. 종전에는 받은 프레임의 길이 바이트를 고쳐 뒤따르는 요소의 경계가 어긋났고, 링크 설정 명령의 HE 동작 TLV 길이에 원래 길이를 썼다(wlan-driver-v2#156).
- **업그레이드 때 달라지는 것**: `dpkg -i` 만으로는 실행 중인 드라이버가 바뀌지 않고 재부팅 뒤에 올라간다.
  - 스캔한 AP 의 WPA·RSN 요소가 pairwise 목록을 다 담지 못하면 그 AP 에는 해당 cipher 가 없는 것으로 판정된다. 종전에는 요소 밖 바이트에 따라 결과가 정해졌다.
  - uAP 로 쓸 때, 벤더 요소가 OUI 3바이트짜리뿐인 단말에는 단말 추가 명령에 `VENDOR_IE_OUIS_TLV_ID` 가 실리지 않는다. 종전에는 넷째 바이트를 요소 밖에서 가져와 OUI 목록에 넣었다.
  - TDLS 상대가 보낸 짧은 요소는 무시되고, 짧은 WMM 요소를 보낸 상대는 WMM 으로 표시되지 않는다. 출하 펌웨어가 TDLS 설정 프레임을 호스트로 넘기는지는 확인하지 않았다.
- **테스트**: 드라이버 저장소의 호스트 테스트 넷(`vendor_ie_oui_len`·`uap_wpa_ie_bounds`·`tdls_elem_bounds`·`tdls_he_op_len`)과 `scan_elem_bounds` 의 #151 시나리오가 수정을 고정하고 `make upstream-port-check` 에 들어 있다. 보드에서는 재지 않았다.

## 0.8.13 (2026-12-02)

> SemVer **patch** — 0.8.12 이후 수정 묶음(#510·#551·#554·#555·#558). 패키지를 i.MX93(SDIO) 전용으로 정리하고, moal 브리지의 무선 송신 큐 기본값을 256 으로 낮춰 0.8.12 이하에서 올릴 때 한 번 맞추며, ax 에서 `radio.bw 20` 이 보드 송신도 20 MHz 로 묶고, OPC IP 리스트의 정의 밖 플래그를 거절한다.

**업그레이드 때 달라지는 것**
- 0.8.12 이하에서 올리면 `wbridge.optimize.wlan_txqueuelen` 과 mlan0 송신 큐가 한 번 256 이 된다. `wifi mlan0 br txq` 로 바꿔 둔 값(10000 포함)도 바뀌고, 0.8.13 이후의 재설치·업그레이드에서는 그대로 둔다(#555).
- i.MX8 전용 파일(드라이버·`mlanutl_imx8`·`mlanevent_imx8`·wpa `.imx8`·i.MX8 wbridge), PCIe 전용 펌웨어 4개, `chk_mmc.sh` 와 그 cron 줄이 지워진다. i.MX8MM 에서는 설치·부팅이 미지원 SoC 로 끝난다(#551).
- 설정 스키마에서 `global.BOARD_TYPE`·`global.BUS_TYPE` 의 `x-ui-editable` 이 `no`(읽기 전용, 감지값)가 되고 보드별 편집 표기 `x-ui-editable-by-board` 가 없어진다. 두 필드는 부팅마다 감지값으로 다시 쓰여 편집해도 되돌아갔다(#551).
- ax 연결에서 `radio.bw 20` 이면 보드 송신도 20 MHz 로 묶인다(`httxcfg` 0x61). 이전에는 `bw 40` 바로 뒤의 `bw 20` 에서 보드 송신이 40 MHz 로 남았다(#510).
- OPC SetIpConfigList 흐름이 열려 있을 때 정의되지 않은 List Boundary Flag 를 보내는 호스트는 OK 대신 NG 0x0018 을 받고, 그때까지 보낸 리스트가 버려진다. 개시 항목부터 다시 보내야 한다(#554).
- 소스에서 빌드하는 경우: 기존 체크아웃에 남은 gitignore i.MX8 산출물(`mlanutl_imx8`, `*_imx8.ko`, `wbridge*_imx8`)을 지워야 빌드가 통과한다(#551).

- ax 연결에서 `radio.bw` `20` 이 보드 송신도 20 MHz 로 묶는다. HE 능력·htcapinfo 만 내리던 때는 `bw 40` 바로 뒤의 `bw 20` 에서 보드 송신이 40 MHz 로 남았다(80 MHz HE AP 실측). mlan0 의 11ax 에서 radio-apply·부팅·OPC 가 `httxcfg` Bit 1(20/40 MHz 송신 허용)을 `20` 이면 끄고(0x61) 그 밖의 값이면 부팅 기본값(0x63)으로 둔다. n·ac 송신과 mlan1 은 바꾸지 않는다. 이 단계의 실패는 경고만 남기고, radio-apply 롤백·OPC 복원은 적용 전 값을 대역별로 되돌린다(#510).
- **OPCd(wlan-opc ba070c6 → 30fb7d8, PR #222 / #221·PR #223 / #220): SetIpConfigList 가 정의되지 않은 List Boundary Flag 값을 NG 0x0018 로 거절한다**(#554, SemVer patch)
  - List Boundary Flag 가 0x0000 ~ 0x0003 이외의 값인 항목은 흐름이 열려 있든 아니든 NG 0x0018 로 응답하고, 그때까지 받은 흐름을 버린다. 종전에는 흐름이 열려 있으면 계속(0x0000) 항목처럼 받아 OK 로 응답했다. 흐름이 없을 때의 응답(NG 0x0018)과 정의된 네 값의 동작, 저장된 리스트는 그대로다.
  - 함께 들어오는 wlan-opc PR #222 는 동작을 바꾸지 않는다(쓰이지 않는 `no_ack` 경로 제거, 주석·시험 정리).
- **동작 변경**: 흐름이 열려 있을 때 정의되지 않은 플래그 값을 보내던 호스트는 OK 대신 NG 0x0018 을 받고, 그때까지 보낸 리스트가 버려진다. 개시 항목부터 다시 보내야 한다.
- **테스트**: wlan-opc `opcd/tests/test_handler.c` 가 흐름이 없을 때와 열려 있을 때(0x0004, 0xFFFF), 한 요청 안에서 개시 뒤 이외의 값이 올 때의 NG 0x0018, 흐름 폐기, 저장 리스트와 파일 불변을 확인한다.
- 패키지에 실리는 문구 3곳(패키지 설명의 0.7.1 이력 줄, `wifi_event.sh` 주석, `wifi_init_conf.json` 설명 문장)에서 발주처 약칭을 뺐다. 동작과 설정 값은 그대로다(#558, SemVer patch).
- 런타임을 i.MX93(SDIO) 전용으로 정리한다(#551 ①). i.MX8MM SoC 는 다른 미지원 SoC 와 같이 감지에서 거부되고(설치·부팅이 미지원 SoC 로 끝난다), 그 SoC 에서는 `wifi <iface> antcfg|nss` 의 켜는 요청도 "보드 감지 불가"로 거부된다. 설정을 못 읽어도 i.MX8 경로로 빠지지 않는다 — `switchd`·`wifi_logger_mmc`·브리지 IRQ(`--bus-type sdio`)·`wifi_checker`·mod_para 블록·펌웨어 이름·`wifi_config.py` 가 i.MX93 값만 쓴다(이전에는 설정이 깨지면 switchd 가 i.MX8MM PMIC 경로, logger_mmc 가 mmc2 를 읽었다). `wifi-capture`·`wifi-logger` 는 moal `505.*` 를 자동으로 비트맵 형식으로 보지 않는다(`NETMON_BAND_MODE=bitmap` 으로는 그대로 쓸 수 있다). i.MX93 은 설정이 정상이면 동작이 같다.
- **moal STA 브리지의 무선 송신 큐 기본값을 512 에서 256 패킷으로 낮추고, 0.8.12 이하에서 업그레이드하면 설정값을 한 번 256 으로 바꾼다**(#555, SemVer patch)
  - 링크 용량을 넘는 상향 포화에서 ping 중앙값이 26 Mbps 512 → 406 ms, 52 Mbps 265 → 216 ms 로 줄었다. HT20 부터 ax 80 MHz 2스트림까지 TCP 처리량은 512 와 같았다(2026-12-02 실측).
  - `json_merge` 는 기존 값을 보존하므로, postinst 가 dpkg 가 넘기는 이전 버전이 0.8.13 보다 낮을 때만 `wbridge.optimize.wlan_txqueuelen` 을 템플릿 값으로 바꾼다. 브리지는 업데이트 뒤 재부팅(필수)에서 새 값을 적용한다. 신규 설치·그 뒤의 업그레이드·같은 버전 재설치는 운영자 값을 건드리지 않는다. 경계 0.8.13 은 이 변경을 싣는 릴리스 버전이다.
- **동작 변경**: 0.8.12 이하에서 올리면 `wifi mlan0 br txq` 로 바꿔 둔 값(10000 포함)도 256 이 된다. 다른 값이 필요하면 업그레이드 뒤 `wifi mlan0 br txq <값>` 으로 다시 둔다.
- 빌드·릴리스 게이트·패키지를 i.MX93 산출물로 줄인다(#551 ②). cross 빌드는 i.MX93 wbridge 만 만들고, 게이트는 i.MX8 wbridge 를 요구하지 않는다. 패키지에서 i.MX8 드라이버(`mlan_imx8.ko`·`moal_imx8.ko`)·`mlanutl_imx8`·`mlanevent_imx8`·`wpa_supplicant.imx8`·`wpa_cli.imx8`·i.MX8 wbridge, PCIe 전용 펌웨어 4개(`pcie9098_wlan*.bin`·`pcieuart9098_combo*.bin`), i.MX8MM eMMC(`mmc2`)를 읽던 `chk_mmc.sh` 와 그 매시 cron 항목을 뺀다. 업그레이드하면 dpkg 가 빠진 파일을 지우고(conffile 없음) postinst 가 crontab 을 새 것으로 바꾼다. 기존 체크아웃에 남은 gitignore 산출물(`mlanutl_imx8`, `mlan_imx8.ko`·`moal_imx8.ko`, `wbridge_imx8`·`wbridge-tpacket_imx8`)은 지워야 빌드가 통과한다(payload 검사가 막는다).
- 설정 스키마·WebUI 인계 문서·가이드·템플릿 주석·README 를 i.MX93(SDIO) 전용으로 고친다(#551 ③). 스키마의 `global.BOARD_TYPE` enum 은 `imx93`, `global.BUS_TYPE` 은 `sdio` 하나이고, 두 필드는 감지값이라 `x-ui-editable` 을 `no`(읽기 전용)로 바꾼다 — 부팅마다 감지값으로 다시 쓰이므로 편집해도 되돌아갔다. 보드별 편집 표기 `x-ui-editable-by-board` 7개를 지운다. 해당 필드의 `x-ui-editable` 은 이미 `no` 라 WebUI 가 보는 값은 같다. net_rx·STANDARD·CAL_DATA_CFG 블록 표는 `SD9098_N` 하나로 적는다.

## 0.8.12 (2026-12-01)

> SemVer **patch** — 0.8.11 이후 수정 묶음(#534·#536·#540·#542·#543·#544). i.MX93 드라이버를 wlan-driver-v2 f0e2118 로 올리고, 설정 JSON 이 비었거나 공백뿐이거나 문서가 둘일 때 쓰기 경로·radio-apply·설정 유효성 게이트가 그 설정을 받아들이지 않으며, OPC SetIpConfigList 가 IP 주소 리스트 전체를 바꾸고, 소스 아카이브에 빠져 있던 opcd 소스·시험 소스를 더한다. i.MX8 드라이버·FW 는 0.8.11 과 같다.

**업그레이드 때 달라지는 것**
- OPC SetIpConfigList 가 받은 리스트로 IP 주소 리스트 전체를 바꾼다. 번호 일부만 보내 리스트를 고치던 호스트 절차는 보내지 않은 번호를 잃으므로 리스트 전체를 한 흐름으로 보내야 한다. 장치 IP 0.0.0.0 으로 번호를 비우던 요청은 NG 0x0011 이 되고, NG 를 받은 뒤에는 개시 항목부터 다시 보낸다(#544).
- 설정(`wifi_init_conf.json`)이 비었거나 공백뿐이거나 문서가 둘이면 설정을 바꾸는 CLI 명령이 성공 대신 오류와 종료 코드 1 로 끝나고 설정을 그대로 둔다. radio-apply 는 라이브 변경 전에 종료 코드 9, `opc_wlan_apply.sh` 는 4 로 끝난다. 설정 유효성 게이트도 그런 설정을 깨진 설정으로 보아 부팅 때 `.bak` 부터 복구한다. 정상 설정의 동작과 출력은 같다(#536·#540·#542).
- `wifi set fem|azure` 는 `CAL_DATA_CFG`·`TXPWRLIMIT_PATH` 를 한 번에 바꾸고, 쓰기가 실패하면 둘 다 바꾸지 않는다(#540).
- i.MX93 드라이버(`mlan_imx93.ko`·`moal_imx93.ko`·`mlanutl_imx93`)가 f0e2118 로 바뀐다. 로드된 모듈은 재부팅 때 바뀐다(보드 실측: 설치 직후 그대로, 재부팅 뒤 매니페스트 srcversion). antcfg 를 켠 i.MX93 커스텀 구성만 동작이 달라지고, 제품 기본(antcfg 비활성)과 i.MX8 은 같다(#534).
- 업그레이드 전에 이미 빈·공백·문서 두 개 설정으로 부팅해 그것이 `.bak` 으로 회전된 기기는 업그레이드 뒤 첫 부팅에서 `.bak.1` 이나 패키지 기본값으로 되돌릴 수 있다(SSID·IP 가 바뀌면 유선 eth0 으로 복구한다, 코드 기준)(#542).

- **설정 JSON 을 jq 결과로 바꾸는 경로가 빈 결과나 JSON 객체 하나가 아닌 결과를 쓰지 않고 실패를 알린다**(#536, SemVer patch)
  - #525 가 `stat interval` 한 곳에서 고친 결함이 다른 경로에 남아 있었다. jq 는 비었거나 공백뿐인 설정에 아무것도 내지 않고 종료 코드 0 으로 끝나는데, 각 경로가 그 결과를 그대로 바꿔 써 설정이 0바이트가 되고 성공을 알렸다. `wifi <iface> mcs off|on|reset` 은 jq 가 실패해도 성공 문구를 찍고 `.tmp` 를 남겼다.
  - init lib 에 판정 함수 `wifi_json_object_ok`(JSON 객체가 정확히 하나일 때만 0)를 두고, `wifi.sh` 의 `update_json_*`(mac·global·iface·roaming·wbridge txq·radio)·`fwcfg_update`(nss·antcfg)·`br profile … apply`·`br <engine>`·`mcs`·`stat interval`·`rate`, `write_mac.sh`, `wifi_logger_control.sh`, `opc_wlan_apply.sh`(OPC mode·bw 의 입력 검사·stage·롤백 — stage 결과는 드라이버·wpa 를 바꾸기 전에 본다), wbridge-bench 의 `set_engine` 이 바꾸기 직전에 부른다. jq 1.6 은 `jq empty`·`jq -e 'type=="object"'` 도 빈 파일·공백·문서 두 개에 0 을 돌려준다(실측). 각 경로의 쓰기 방식(`mv`·`safe_install_sync`·sync 뒤 `mv`)은 그대로다.
  - `wifi set`·`wifi <iface> standard`·`txpwrlimit`·`cal`·`mac target`·`spoof` 는 갱신 실패를 무시하고 성공 문구와 종료 코드 0 을 냈다. 이제 실패를 그대로 넘기고, `mac target`·`spoof` 는 갱신한 뒤에 성공 문구를 낸다.
  - postinst 의 `atomic_json_install`(json_merge·antcfg·MCS 마이그레이션이 쓴다)이 같은 판정을 쓰고, `cleanup_retired_roaming_keys` 는 변경 여부를 비교하기 전에 판정한다.
- **동작 변경**: 설정이 비었거나 공백뿐이거나 문서가 둘이면 위 명령이 성공 대신 오류 문구와 종료 코드 1 로 끝나고 설정을 그대로 둔다(radio-apply 는 9, staged 값 유지, `opc_wlan_apply.sh` 는 4). `mcs off|on|reset` 과 위 호출부 명령은 깨진 JSON 에서도 1 로 끝난다. `write_mac.sh` 는 설정이 비었으면 `.link` 를 쓰기 전에 멈춘다. postinst 는 빈 내용 대신 설치본을 둔다. 업그레이드 때 설치본이 비어 있으면 json_merge 는 병합하지 못해 설치본을 두고, antcfg 마이그레이션이 빈 내용을 쓰지 않아 1 로 끝나 postinst 가 그 단계에서 멈춘다. 종전에는 빈 내용을 쓰고 이어 가다 보드 설정 단계에서 멈췄을 것이다(코드 기준 추정).
- **테스트**: `test_wifi_conf_json_guard.py` 를 더해 판정 함수(빈·공백·개행·문서 두 개·배열·null·문자열·깨진 JSON·없는 파일)와 `wifi.sh` 경로별 빈·공백·깨진·두 문서 설정, 정상 설정의 기록·성공 출력(양성 대조)을 본다. `wifi_radio_test.sh` 에 T76(문서 두 개 설정)·T77(공백 설정 — jq 버전과 무관하게 radio-apply → 9), `update_mac_test.sh` 에 T31, `test_wifi_logger_control.py` 에 빈·공백 설정, `wifi_fw_config_test.sh` 에 `atomic_json_install`·세 마이그레이션의 빈·공백 설치본 사례, `test_opc_radio_apply.py` 에 빈·공백·두 문서 설정 거부와 빈 stage 결과가 드라이버·wpa 를 바꾸기 전에 거부되는 사례를 더했다. wbridge-bench `set_engine` 의 정상·불량 설정 사례는 `test_wifi_conf_json_guard.py` 에 있다.
- **radio-apply 가 깨진 설정을 라이브 변경 전에 거부하고, `wifi set fem|azure` 는 두 키를 함께 바꾼다**(#540, SemVer patch)
  - #536 의 후속이다. radio-apply 앞단 검사 `jq -e .` 는 jq 1.6 에서 빈·공백·문서 두 개 설정을, jq 1.7.1 에서도 문서 두 개 설정을 통과시켜(실측), 능력을 라이브로 바꾸고 재결합한 뒤에야 커밋 판정이 `applied live but JSON commit failed` 로 거부했다. 앞단 검사가 `wifi_json_object_ok` 를 쓴다.
  - postinst 의 `atomic_json_install`·`cleanup_retired_roaming_keys` 가 각각 적던 판정식을 postinst 안 함수 `json_object_ok` 하나로 모았다(postinst 는 init lib 을 source 하지 않는다).
  - `wifi set fem|azure` 는 `CAL_DATA_CFG`·`TXPWRLIMIT_PATH` 를 키마다 따로 써서, 두 번째 쓰기가 실패하면 `CAL_DATA_CFG` 만 바뀐 채 1 로 끝났다. `update_json_global` 이 키·값 쌍을 여럿 받아 jq 한 번으로 쓰고 `set fem|azure` 가 두 키를 한 번에 넘긴다. 정상 설정의 출력은 같다.
- **동작 변경**: 설정이 비었거나 공백뿐이거나 문서가 둘이면 radio-apply 가 능력 변경·재결합 없이 `Error: invalid JSON in <설정 파일>` 과 종료 코드 9 로 끝나고 staged 값을 둔다. 종전에는 라이브로 적용한 뒤 커밋을 거부해(역시 9) 동작 중 상태와 저장된 설정이 어긋난 채 남았다. `set fem|azure` 는 쓰기가 실패하면 두 키 모두 바꾸지 않는다(종료 코드 1 은 같다).
- **테스트**: `wifi_radio_test.sh` 의 T76(문서 두 개)·T77(공백)을 앞단 거부로 바꾸고 T78(빈 설정)을 더해 종료 코드 9·`invalid JSON` 문구·설정과 staged bw 유지·mlanutl·wpa_cli·iw 호출 없음을 본다. `wifi_fw_config_test.sh` 에 `json_object_ok` 의 jq 호출이 `wifi_json_object_ok` 와 바이트 단위로 같은지, postinst 가 그 식을 helper 밖에 다시 적지 않는지, 빈·공백·문서 두 개 거부와 객체 하나 통과를 더했다. `test_wifi_conf_json_guard.py` 에 `set fem|azure` 의 두 키 기록·성공 출력과, `TXPWRLIMIT_PATH` 쓰기가 실패하거나 문서 두 개를 낼 때 설정이 그대로인 사례를 더했다.
- **i.MX93 드라이버를 wlan-driver-v2 f0e2118 로 올린다**(#534, SemVer patch)
  - 패키지 드라이버 고정이 7ed1efd 에서 f0e2118 로 바뀐다. `mlan_imx93.ko` 의 srcversion 이 3B7FDEE3… 에서 A3447C78… 로 바뀌고, `moal_imx93.ko`·`mlanutl_imx93` 도 같은 ref 로 다시 빌드했다. imx8 모듈과 FW 는 그대로다.
  - 담긴 드라이버 수정
    - antcfg(RF_ANTENNA) SET 응답이 광고 NSS intent(`user_htstream`)를 안테나 비트 수로 다시 쓰지 않는다(wlan-driver-v2#133).
    - 보조 인터페이스 잠금이나 인터페이스 구조체 할당이 실패하면 드라이버 초기화가 실패로 끝나고, 초기화되지 않은 인터페이스의 잠금을 잡지 않는다(wlan-driver-v2#132·#136).
    - 7ed1efd 뒤에 들어온 mlanutl 조회 명령(wlan-driver-v2 PR #128)도 함께 실린다.
  - antcfg 서술 여섯 곳(가이드 §11.4b·§11.4c, schema, WebUI 인계, 템플릿 `_comment`, `wifi_init.sh` 주석)을 i.MX93 새 동작에 맞추고, i.MX8(505.p14 드라이버, 이번에 그대로)은 SET 때 여전히 intent 를 다시 계산한다고 구분했다. 적용 순서(antcfg → antcfgnss)는 그대로다.
- **업그레이드 때 달라지는 것**: 제품 기본(antcfg 비활성)의 동작은 같다. antcfg 를 켠 i.MX93 커스텀 구성만 달라진다(i.MX8 은 드라이버가 그대로라 같다).
  - antcfg SET 이 antcfgnss 로 건 광고 NSS 를 덮어쓰지 않는다.
  - antcfgnss 를 끈 채 antcfg 만 켠 구성은 광고 NSS 를 더 이상 안테나 마스크에서 유도하지 않고, SET 전 intent(하드웨어 기본)를 그대로 광고한다.
  - `antcfg.verify.user_htstream` 은 SET 전 intent 와 비교된다. 옛 재계산값(마스크 비트 수)을 넣어 둔 구성은 검증이 어긋나 재시도 뒤 미반영으로 기록된다(association 은 계속).
- **소스 아카이브(`wlan-package.tar`)에 opcd 소스 8개와 시험 소스 5개를 더한다**(SemVer patch)
  - `wlan-opc/opcd/` 의 `devinfo_cfg`·`essid_marker`·`iplist_text`·`route_lookup` `.c/.h` 가 목록에 없었다. 목록의 파일만으로는 opcd 가 `essid_marker.h` 를 찾지 못해 빌드되지 않았다.
  - 같은 이유로 `wlan-opc/opcd/tests/` 의 `test_devinfo_cfg`·`test_essid_marker`·`test_iplist`·`test_nxp_ap_disconnect`·`test_route_lookup` `.c` 도 없어 `make check` 가 돌지 않았다.
- **설정 유효성 게이트가 빈·공백·문서 두 개 설정을 깨진 설정으로 본다**(#542, SemVer patch)
  - #536·#540 의 후속이다. 설정이 JSON 객체 하나인지를 jq 종료 코드만으로 보던 게이트(`jq empty`·`jq -e .`·`jq -e 'type == "object"'`, 구조 검사의 `jq -e`)는 빈·공백(jq 1.6)·문서 두 개(1.7.1 도) 설정을 통과시켜(실측), 뒤 단계가 키 부재 기본값을 적용하거나 그 설정을 그대로 커밋했다. 공용 판정 `wifi_init_conf_status` 와 `wifi_logger_control.sh` status 가 `wifi_json_object_ok` 를 쓴다.
  - init lib 을 source 하지 않는 `wifi_acl.sh`·`wifi_config_backup.sh`·`wifi_cal_backup.sh`·`wifi_conf_preserve.sh`·`wifi_factory_reset_lib.sh` 는 postinst(#540)처럼 같은 jq 호출의 `json_object_ok` 사본을 두고 게이트가 그것을 먼저 부른다. 구조 검사는 그 뒤에 그대로 둔다. lib 을 source 하게 하면 부분 갱신으로 옛 lib 이 남은 기기에서 부팅 복구가 모든 후보를 거부한다.
  - 공장초기화 전 `wifi_conf_preserve.sh save` 는 active 가 JSON 객체 하나가 아니면 부팅 복구(`wifi_config_backup.sh restore`)와 같은 순서·JSON 검사(`.bak` → `.bak.1`, 객체 하나이고 필수 최상위 객체 다섯 개 — restore 가 더 보는 보드 설정 적용 성공은 보지 않는다)로 첫 정상본에서 보존 값을 뽑고, 어느 파일을 썼는지 로그에 남긴다. save 가 실패하면 `factory_reset.sh` 가 템플릿 CAL(`cts/WlanCalData_ext_RD.conf`)로 stage 하고, 이어지는 `wifi_cal_backup.sh reset` 이 선택되지 않은 `.user-cal` 표식의 교정 파일과 그 `.bak` 을 지워 유닛의 생산 CAL 선택과 파일을 잃는다. 문서 두 개 active 는 종전 게이트가 통과시켜 보존됐는데 새 게이트가 save 를 거부해 잃게 된 회귀였고, 잘린 JSON active 는 종전에도 같은 경로로 잃었다. 정상 active 는 정상본을 보지 않는다.
- **동작 변경**: 빈·공백·문서 두 개 설정에서 각 게이트가 깨진 JSON 과 같은 경로를 탄다. `wifi_init_conf_status` 가 3 을 돌려 `wifi_init.sh` 는 인터페이스 기동을 유지하고 `wifi_apply_enabled.sh` 는 CRITICAL 로 중단해 유닛을 바꾸지 않는다(종전에는 부팅 첫 호출은 roam 정책 스냅샷 단계에서 멈췄지만, 로거 CLI·postinst·종료 동기화처럼 같은 부팅에서 다시 부르면 활성 키를 false 로 읽어 mlan0 유닛까지 disable 했다 — 호스트 대역 실측). `wifi_acl.sh apply` 는 nft 규칙을 두고 1 로 끝나고, `wifi_config_backup.sh` 는 부팅 때 `.bak` 부터 복구하며 commit 이 `.bak` 을 덮지 않는다. `wifi_cal_backup.sh` protect·reset 과 공장초기화 템플릿 검사는 거부하고 사용자 CAL·`.bak`·표식을 지우지 않는다. `wifi_conf_preserve.sh` apply 는 거부하고, save 는 `.bak`·`.bak.1` 에서 보존 값을 뽑는다. 정상본도 못 쓰면 save 는 종전처럼 실패해 템플릿 CAL 로 진행하고, cal reset 이 표식된 사용자 CAL 과 그 `.bak` 을 지운다(남는 손실, 종전과 같다). logger status 는 malformed(2)를 낸다. 정상 설정의 동작과 출력은 같다. 업그레이드 전에 이미 그런 설정으로 부팅해 옛 commit 이 그것을 `.bak` 으로 회전시킨 기기는, 업그레이드 뒤 첫 부팅에서 restore 가 active 와 `.bak` 을 모두 거부해 `.bak.1` 이나 패키지 기본값으로 되돌릴 수 있다(SSID·IP 가 바뀌면 유선 eth0 으로 복구한다, 코드 기준).
- **테스트**: `wifi_fw_config_test.sh` 의 #540 동일성 시험을 다섯 사본으로 넓혀 jq 호출이 lib 과 바이트 단위로 같은지, 함수 밖에 다시 적지 않는지, dist/wlan 에서 그 식이 lib·postinst·다섯 파일에만 있는지 보고, 이 파일들에 옛 게이트(`jq empty`·`jq -e .`·`jq -e 'type == "object"'`)가 다시 생기면 실패하게 했다(허용 목록은 logger update_policy 의 `jq empty` 하나). 같은 파일에 `wifi_acl.sh apply` 사례(nft 대역)를 더했다. `wifi_init_config_test.sh`(상태 코드·`scan_res_valid_for_connect`), `test_iface_enabled_default_parity.py`(mlan0 기동 유지·apply_enabled 중단과 정상 설정 양성 대조), `test_wifi_logger_control.py`(status), `wifi_config_backup_test.sh`·`wifi_cal_backup_test.sh`·`wifi_factory_reset_test.sh`·`wifi_conf_preserve_test.sh` 에 빈·공백·문서 두 개 사례를 더했다. `wifi_conf_preserve_test.sh` 에는 리뷰 재현 순서(mark → save → 템플릿 stage → apply → cal reset)로 문서 두 개·잘린 active 가 `.bak`·`.bak.1` 에서 유닛 CAL 선택과 그 파일·`.bak` 을 지키는 사례, restore 가 건너뛰는 구조 불완전 `.bak` 을 건너뛰는 사례, 정상본이 없거나 깨졌을 때 종전처럼 잃는 사례(남는 손실), 정상 active 가 정상본을 보지 않는 사례(스냅샷·로그 바이트 동일)도 더했다. 새 사례는 jq 1.6·1.7.1 에서 같은 결과를 낸다.
- **`wifi_radio_test.sh` 가 공유 `/tmp/.radio_pending_*` 를 쓰지 않아, 같은 호스트에서 동시에 돌려도 서로 실패시키지 않는다**(#543, SemVer patch)
  - `wifi.sh` 의 미커밋 radio stage(mode/bw) 디렉터리를 `WIFI_RADIO_PENDING_DIR` 로 바꿀 수 있게 했다. 지정하지 않거나 빈 값이면 지금과 같은 `/tmp` 다(`WIFI_RUN_DIR` 과 같은 방식). 없는 디렉터리를 지정하면 지금처럼 stage 쓰기 실패(종료 코드 9)로 끝난다.
  - 시험은 `mktemp -d` 아래 자기 디렉터리를 지정하고, 준비 단계와 EXIT 트랩에서 `/tmp/.radio_pending_*` 를 지우지 않는다. 고치기 전에는 같은 호스트의 다른 실행이 쓰던 staged 값(보드에서는 실제 staged 값)을 지워, 바뀐 코드와 무관한 시험이 실행마다 다르게 실패했다.
- **테스트**: `wifi_radio_test.sh` 에 T79(지정하지 않음·빈 값은 `/tmp`, 지정하면 그 디렉터리)와 T80(없는 디렉터리면 `stage write failed`, 9)을 더했다.
- **OPCd(wlan-opc a180939 → ba070c6, PR #217 / #216·PR #219 / #218): SetIpConfigList 가 받은 리스트로 IP 주소 리스트 전체를 바꾼다**(#544, SemVer patch)
  - 종전에는 보낸 번호만 갱신하고 보내지 않은 번호를 남겼다(0.4.0 에서 "전체 교체 → 지정 슬롯 merge"로 바꾼 동작). 발주처가 저장 방식을 확인해 주어 전체 교체로 되돌린다. opcd 는 개시 항목(List Boundary Flag 0x0001·0x0003)에서 빈 리스트로 시작하고, 종료 항목(0x0002·0x0003)에서 그 흐름에서 받은 항목만 확정해 저장한다.
  - 장치 IP 0.0.0.0 항목은 NG 0x0011 로 응답하고 반영하지 않는다. 종전(wlan-opc #163)에는 그 번호를 비우고 OK 로 응답했다.
  - 항목 오류로 NG 응답하는 요청은 받던 흐름을 버리고 아무것도 저장하지 않는다. 로그인한 세션이 보낸 요청이 항목 수 오류(NG 0x0017 — 본문이 64 B 항목 1~20개가 아님)이거나 길이 위반(NG 0x0003 — 받은 크기가 헤더의 Length 보다 짧거나 Length 가 허용 범위 밖)일 때도 받던 흐름을 버린다. 로그인하지 않았거나 다른 IP 가 보낸 요청은 흐름을 건드리지 않는다. 고정 헤더 8 B 를 읽을 수 없는 데이터그램은 지금처럼 응답 없이 버린다. 흐름이 버려진 뒤의 계속·종료 항목은 0x0018 이 된다. 종전에는 오류 뒤에도 흐름이 열려 있어 종료 항목을 이어 보내면 오류 앞의 항목까지만 반영된 리스트가 확정됐고, 한 요청 안에서 종료 항목 뒤에 오류 항목이 오면 종료 항목까지를 저장에 걸고 NG 로 응답했다.
  - 텍스트 파일 `/home/admin/iplist.txt` 를 읽어 적용하는 경로(0.7.4, wlan-opc #194)는 이미 파일이 리스트 전체여서 그대로다.
  - `factory_reset.sh` 의 한계 주석을 새 동작에 맞췄다. 초기화가 OPC 저장값을 지운 뒤 opcd 가 멈추기 전에 SetIpConfigList 가 오면, 종전에는 초기화 전 목록에 덧붙여 다시 썼고 이제는 그 흐름에서 받은 항목만 쓴다. 스크립트 동작은 같다.
  - 함께 들어오는 wlan-opc PR #215 는 CI 워크플로(`.github/`)만 바꾼다.
- **동작 변경**: 번호 일부만 보내 리스트를 고치던 호스트 절차는 보내지 않은 번호를 잃는다. 리스트 전체를 한 흐름으로 보내야 한다. 장치 IP 0.0.0.0 으로 번호를 비우던 요청은 NG 0x0011 이 되므로, 번호를 비우려면 그 번호를 뺀 리스트 전체를 보낸다. 마지막 남은 번호는 이 요청으로 비울 수 없다(항목 0개 요청은 NG 0x0017). 리스트를 모두 비우려면 `/home/admin/iplist.txt` 를 빈 파일로 바꾸고 opcd 를 다시 시작한다. NG 를 받은 뒤에는 개시 항목부터 다시 보낸다.
- **테스트**: wlan-opc `opcd/tests/test_handler.c` 가 뒤 흐름이 보내지 않은 번호가 지워지는 것, 장치 IP 0.0.0.0 의 NG 0x0011, 오류 항목과 세션 소유자의 0x0017·0x0003 요청 뒤에 흐름이 버려져 종료 항목이 0x0018 이 되는 것, 다른 IP 의 프레임이 열린 흐름을 건드리지 않는 것, NG 요청이 저장을 걸지 않는 것을 본다. `ba070c6` 에서 `make check` 는 종료 코드 0 이고 `make arm64 PLATFORM=nxp` 교차 빌드가 된다. 타겟 보드에서는 아직 시험하지 않았다.

## 0.8.11 (2026-12-01)

> SemVer **patch** — 0.8.10 이후 수정 묶음(#507·#508·#513·#516·#520·#521·#525·#529). radio-apply 가 bw 를 바꾼 뒤 실제 재결합을 확인하고, moal STA 브리지의 무선 송신 큐를 512 패킷으로 줄이며(`wifi N br txq`), nss·antcfg·roam·stat interval CLI 의 입력 검증과 HE 판정(`DEV_CAP_MASK`·`mcs_tier`)을 바로잡고, 같은 버전을 다시 설치할 때 설정을 다시 쓰지 않으며, 호출처 없는 `eth_mac_get.sh` 를 뺀다. 드라이버·FW 는 0.8.10 과 같다.

**업그레이드 때 달라지는 것**
- bw 만 바꾸는 radio-apply 가 실제 재결합(CONNECTED 이벤트)을 확인한다. 이미 연결된 상태에서 재결합이 일어나지 않으면 rc 0 대신 `8` 로 끝나고 능력을 되돌리며 JSON 에 저장하지 않는다. 결합 대기(기본 15 s)는 실제 시간으로 잰다(#513).
- `optimize.enabled=true`·`engine=moal` 인 bridge STA 의 무선 송신 큐가 10000 에서 512 패킷으로 줄어든다. 키가 없는 기존 설정도 다음 bridge 시작부터 512 다. 종전 값은 `wifi mlan0 br txq 10000` 으로 되돌린다(#508).
- `wifi N nss` 는 니블마다 1..2 밖의 값을 거부한다. `nss`·`antcfg` 는 `--force` 를 어느 자리에서든 받고 그 밖의 `-` 옵션은 거부한다(#507).
- `wifi <iface> roam th`·`roam diff` 는 개행이 붙은 값과 정수 범위를 넘는 긴 숫자를, `stat interval` 은 1..2147483647 밖의 값을 종료 코드 1 로 거부한다. `stat interval` 은 설정을 갱신하지 못하면 원래 파일을 두고 종료 코드 1 로 끝난다(#520·#521·#525).
- HE 판정이 드라이버·부팅과 같아진다. STANDARD 가 비고 `DEV_CAP_MASK` 가 11ax 를 끈 구성에서 `bw 20` 이 실패하지 않고(#513), `DEV_CAP_MASK` 원시값의 공백·5 GHz 끔을 드라이버처럼 판정하며, `mcs_tier` 의 HE 판정이 iface → global → `DEV_CAP_MASK` 순으로 STANDARD 를 읽는다(#516).
- 같은 버전을 다시 설치할 때 postinst 의 설정 마이그레이션 세 곳이 바꿀 것이 없으면 설치본을 다시 쓰지 않고 로그도 남기지 않는다(#507).
- `/usr/local/scripts/eth_mac_get.sh` 가 업그레이드 때 지워진다(#529).

- **radio-apply 가 bw 를 바꾼 뒤 실제 새 결합을 확인하고, 확인하지 못하면 성공으로 보고하지 않는다**(#513, SemVer patch)
  - 지금까지 bw 만 바꾸는 경로는 능력을 바꾼 뒤 `wpa_cli reassociate` 하고 `wpa_state=COMPLETED` 만 기다렸다.
  - 그래서 AP 가 런타임 freq_list 밖 채널에 있어 재결합이 일어나지 않아도 rc 0 으로 끝나고 JSON 에 저장했다. 새 능력은 링크에 실리지 않았다.
  - 이제 `wifi connect` 의 wpa_cli 이벤트 감시기를 매번 새로 붙여 arm 한 뒤 reassociate 하고, CONNECTED 이벤트가 와야 성공으로 본다.
- **동작 변경**:
  - 이미 연결된 상태에서 재결합이 일어나지 않으면 rc 0 대신 `8` 로 끝난다. 능력을 되돌리고 JSON 에 저장하지 않는다. 현재 채널이 freq_list 밖이면 원인을 출력과 로그로 알린다.
  - 결합 대기(`radio-apply [timeout_s]`, 기본 15 s)는 재결합 요청 뒤 실제 시간으로 잰다. 지금까지는 횟수로 세어 보드에서 약 17 s 걸렸고, status 응답이 늦으면 상한이 없었다.
  - 결합이 진행 중일 때 실행하면 끝날 때까지 기다린다. 마감까지 안 끝나면 아무것도 바꾸지 않고 `8` 로 끝난다.
  - mode 경로의 판정(disconnect 뒤 COMPLETED)과 OPC(`opc_wlan_apply.sh`)는 그대로다. OPC 는 결합을 기다리지 않고 저장한다.
- **테스트**: `wifi_radio_test.sh` 의 wpa_cli 스텁에 `-a` 데몬 모드와 status `id`·`freq` 를 넣고 T60~T66 을 더했다.
  - 새 결합 없음 → 8·롤백·재결합 다시 요청
  - 감시기 arm 순서와 정리
  - freq_list 원인 안내
  - 실제 시간 마감
  - 결합 진행 중
  - 미연결 보존
  - 감시기 실패 → 7
- **STANDARD 가 모두 비고 `DEV_CAP_MASK` 원시값이 11ax 를 끈 구성에서 `bw 20` 이 실패하지 않는다**(#513, SemVer patch)
  - HE 능력 폭 단계(#510)는 두 STANDARD 가 비면 적용 대상으로 보고, `DEV_CAP_MASK` 원시값은 보지 않았다.
  - 드라이버는 `dev_cap_mask` bit 16 이 0 이면 11ax 를 끈다. 그래도 `11axcfg` GET 은 5 GHz 레코드를 주지만, SET 은 종료 코드 0 으로 끝나고 반영되지 않는다.
  - 그래서 B2 를 내리는 `bw 20` 에서 radio-apply 가 종료 코드 12 로 끝났다(i.MX93 보드 실기). 부팅 경로는 경고를 남기고, OPC 는 같은 결과를 적용 실패로 돌려준다(코드 기준).
  - 이제 두 STANDARD 가 비면 부팅의 `_apply_dev_cap_mask` 처럼 `global.DEV_CAP_MASK` 를 읽는다(드라이버처럼 소문자 `0x` 16진수나 10진수). bit 16 이 0 이면 HE 단계를 건너뛴다.
  - 2.4 GHz 로 연결된 동안에도 `11axcfg` GET 은 5 GHz 레코드를 줘 HE 단계가 경고 없이 돈다(보드 실기, 코드 변경 없음).
- **테스트**: `wifi_init_config_test.sh` 에 `DEV_CAP_MASK` 판정(16진·10진·음수, bit 16·17, STANDARD 우선)과 부팅 경로 시험을 더했다.
- **`wifi N nss`·`wifi N antcfg` 가 `--force` 를 어느 자리에서든 받고, nss 는 드라이버가 거부할 니블 값을 기록하지 않는다**(#507, SemVer patch)
  - 지금까지 `--force` 는 마지막 인자일 때만 인식했다. 다른 자리면 usage 로 끝나거나(`nss --force 2`) tx 값으로 들어가 엉뚱한 이유로 거부됐다(`antcfg --force 0x303`).
  - 이제 위치와 무관하게 떼어 낸다. 그 밖에 `-` 로 시작하는 인자는 모르는 옵션으로 이름을 밝혀 거부한다.
  - `nss 0xHHHH` 는 형식만 봐서 `0x3333`·`0x1101` 같은 값도 기록했다. 다음 `wifi_init` 의 SET 은 재시도 끝에 실패하고 미반영 마커만 남겼다.
  - 이제 CLI 가 니블마다 1..2 를 확인한다. 이 범위는 i.MX93 보드에서 공식 0.8.10(드라이버 7ed1efd)으로 실측했다(`0x3222`·`0x2322`·`0x2232`·`0x2223`·`0x1101` 거부, `0x2222`·`0x1111` 수락). 범위 밖 값이 저장된 채 켜는 `nss on` 도 거부한다.
  - 부팅 검증은 그대로 형식만 본다. 이미 저장된 범위 밖 값의 부팅 동작(SET 실패와 미반영 마커)은 바뀌지 않는다.
- **테스트**: `wifi_nss_antcfg_test.sh` 에 L1~L11 을 더했다. `--force` 위치·반복, 모르는 옵션, 범위 밖 니블 8가지와 범위 안 5가지, `nss on`, imx8 의 오류 순서를 다룬다.
- **moal STA 브리지의 무선 송신 큐 길이를 10000 에서 512 패킷으로 줄이고 `wbridge.optimize.wlan_txqueuelen` 키와 `wifi <iface> br txq [N]` 명령을 더한다**(#508, SemVer patch)
  - `optimize.enabled=true`·`engine=moal` 로 STA 브리지를 시작하면 UDP 최적화 스크립트가 무선 `txqueuelen` 을 10000 패킷(약 15 MB)으로 올려, 업링크가 포화되면 수 초 지연이 생겼다.
  - `wifi_bridge.sh` 가 UDP 최적화 뒤에 설정값(기본 512, 범위 64..10000)을 적용하고 결과를 `/run/wbridge.apply.json` 의 `wlan_txqueuelen`·`wlan_txqueuelen_result` 에 남긴다. 최적화를 끈 구성·다른 엔진·AP 모드에는 적용하지 않는다.
  - `wifi <iface> br txq` 는 설정값과 현재 큐 길이를 보인다. `wifi <iface> br txq <N>` 은 JSON 에 저장하고, 위 조건에 더해 `bridge_iface` 가 그 인터페이스인 브리지가 실행 중이면 재시작 없이 적용한다. 그 밖에는 저장만 하고 이유를 출력한다.
- **동작 변경**: `optimize.enabled=true`·`engine=moal` 인 bridge STA 의 무선 송신 큐가 10000 에서 512 패킷으로 줄어든다. 키가 없는 기존 설정도 다음 bridge 시작부터 512 가 된다. `wifi mlan0 br txq 10000` 으로 종전 동작을 되돌린다.
- **테스트**: 새 `wifi_br_txq_test.sh` 가 조회·경계값·거부·적용 조건·적용 실패를 확인한다.
- **radio JSON 잠금 실패를 원인과 관계없이 busy 로 알리지 않고, `/bin/sh` 의 OPC 헬퍼가 잠금 파일을 열지 못해도 셸째 끝나지 않는다**(#507, SemVer patch)
  - `wifi_radio_json_lock_acquire` 는 flock 없음, run 디렉터리 생성 실패, 잠금 파일 열기 실패, `flock -n` 충돌을 모두 1 로 돌려줬다. 호출부 네 곳(nss·antcfg, radio 커밋, radio-apply, OPC)은 늘 `radio JSON transaction busy` 를 냈다.
  - 이제 충돌은 1, 준비 실패는 2 와 원인(`WIFI_RADIO_JSON_LOCK_ERROR`)이다. flock 이 1 밖의 값으로 끝나면 충돌이 아니므로 2 다. 호출부는 충돌만 busy 로, 그 밖은 `radio JSON lock unavailable (<원인>)` 로 알린다. 종료 코드는 그대로다(radio-apply 9, OPC 4, CLI 1).
  - 잠금 함수 네 개(change guard·wpa conf·radio JSON·scan transition)가 `exec N>파일` 로 열었다. POSIX sh(`opc_wlan_apply.sh`, dash·busybox sh·sh 로 실행한 bash)는 이 리다이렉션이 실패하면 셸째 끝나 메시지도 종료 코드 4 도 없이 끝났다(종료 코드는 dash 2, busybox sh 와 sh 로 실행한 bash 1). 이제 `command exec` 로 열어 실패를 돌려받는다.
  - change guard·wpa conf·scan transition 잠금의 실패 문구 구분은 이번 범위가 아니다. 같은 run 디렉터리·flock 문제는 이 앞 잠금들에서 먼저 걸린다.
- **테스트**: `wifi_init_config_test.sh` 에 radio JSON 잠금 반환값·원인 6가지를, `wifi_nss_antcfg_test.sh` 에 J5(잠금 파일 열기 실패)를, `wifi_radio_test.sh` 에 T70·T71(radio-apply 충돌·열기 실패)을, `test_opc_radio_apply.py` 에 dash 로 돈 헬퍼가 잠금 네 개를 열지 못해도 종료 코드 4 와 문구를 내는 시험을 더했다.
- **`wifi <iface> roam th`·`roam diff` 가 개행이 붙은 값과 정수 범위를 넘는 긴 숫자를 거부한다**(#520, SemVer patch)
  - 두 명령은 값을 `echo | grep` 으로 줄 단위로 검사하고 범위 비교를 `||` 로 이었다. 그래서 끝에 개행이 붙은 값(`$'-150\n'`)이나 자릿수가 많은 값(`-99999999999999999999`)은 `[` 의 정수 오류가 범위 안으로 읽혀, -150·99 같은 범위 밖 값과 그 긴 숫자가 `roaming.DEFAULT_TH_2G`·`DEFAULT_TH_5G`·`DIFF_TH` 에 저장됐다.
  - 이제 값 문자열 전체를 `[[ =~ ]]` 로 보고 범위 조건을 `&&` 로 이어, 그런 값은 종료 코드 1 로 거부하고 JSON 을 바꾸지 않는다. 앞자리 0(`-070` → -70, `08` → 8)은 지금처럼 받는다.
- **동작 변경**: 개행이 붙은 값은 범위 안이어도(`$'-70\n'`, `$'3\n'`) 거부한다.
- **테스트**: 새 `wifi_roam_cli_test.sh` 가 두 명령의 정상 값·경계·거부·SIGHUP 반영·조회를 확인한다.
- **postinst 의 설정 마이그레이션 세 곳이 바꿀 것이 없으면 설치본을 다시 쓰지 않고 바꿨다는 로그도 남기지 않는다**(#507, SemVer patch)
  - `migrate_product_antcfg`·`normalize_legacy_mcs_tier`·`cleanup_retired_roaming_keys` 는 결과가 설치본과 같아도 늘 다시 쓰고 `migrated product antcfg compatibility values` 같은 로그를 남겼다. 이미 이전된 기기를 재설치할 때마다 마이그레이션이 일어난 것처럼 보였다.
  - 이제 새 결과를 설치본과 비교해(`jq -S -c`, 객체 키 순서 무관) 같으면 건너뛴다. 비교하지 못하면 종전대로 쓴다. 바꿀 값이 있을 때의 동작과 로그는 그대로다. 설치본의 권한은 바로 앞 `json_merge` 가 다시 쓸 때 맞춘다.
  - antcfg 는 이 비교만으로 멈추지 않았다. 템플릿의 빈 `mlan1.antcfg.verify` 를 `json_merge` 가 설치마다 다시 넣고 `wifi_fw_migrate_product_antcfg_json` 이 지워 결과가 늘 달랐다. 템플릿에서 이 빈 `verify` 를 뺐다. 빈 `verify` 가 남은 설치본은 다음 설치 때 한 번 정리되고, 그 뒤로는 다시 쓰지 않는다.
  - 공장초기화는 템플릿을 그대로 복사하고 마이그레이션을 거치지 않는다. 지금까지는 그 뒤 mlan1 antcfg 를 켜면 빈 `verify` 가 검증에 걸려, 다음 패키지 설치가 지우기 전까지 부팅이 SET 을 건너뛰었다(`invalid antcfg section`). 이제는 `verify` 가 없어 SET 뒤 GET 을 로그로 남기는 종전 동작이다. imx93 은 제품 스캔 프로파일이 mlan1 antcfg 활성을 막는다.
  - `scripts/gen_config_defaults.py` 의 handoff 허용목록에서 `mlanN.antcfg.verify.*` 를 뺐다. 템플릿에 `antcfg.verify` 가 다시 들어오면 `--check` 가 실패한다.
- **테스트**: `wifi_fw_config_test.sh` 가 postinst 의 세 함수 원문을 꺼내 돌린다. 이미 이전된 설치본은 inode·내용이 그대로이고 로그가 없는지, 바꿀 값이 있으면 다시 쓰고 로그를 남기는지 본다.
  - `JSON_MERGE_JQ`·`json_merge` 원문으로 출하 템플릿을 실제 설치 순서대로 두 번 설치한다. 두 번째 설치에서 세 마이그레이션 모두 호출 앞뒤로 쓰지도 기록하지도 않는지(imx93·imx8mm), 빈 `verify` 가 남은 설치본은 한 번만 다시 쓰는지, antcfg 마이그레이션이 템플릿의 경로를 지우지 않는지 본다.
  - `wifi_nss_antcfg_test.sh` 의 E5 는 빈 `verify` 를 직접 넣어 시험한다.
- **문서**: WebUI 인계 문서가 업그레이드 때 비어 있는 `mlan0.antcfgnss` 만 `0x1111` 로 채우고 운영자 값과 `wifi 0 nss off` 는 보존한다고 적고, `antcfgnss.enabled` 의 "imx93 mlan0 `true` 고정" 을 기본값 `true`·`wifi 0 nss off` 로 끌 수 있음으로 고쳤다(#507). 가이드 §11.4b 는 연결 해제 상태 antcfg SET 의 `user_htstream` 재계산을 0.8.10 보드 실측(`0x303 0x303` 뒤 `0x2222`)으로 적고, 연결 중 SET 서술은 현재 드라이버로 확인되지 않았다고 고쳤다. 스키마의 antcfgnss 설명도 같은 사실(제품값 `0x1111`·ht 15, mlan0 `enabled` 는 기본 `true`·`wifi 0 nss off` 로 끌 수 있음, mlan1 은 `false` 고정)로 맞췄다.
- **`wifi <iface> stat interval` 이 1..2147483647 초 밖의 값을 거부한다**(#521, SemVer patch)
  - 이 명령은 값이 숫자로만 됐는지 본 뒤 bash 산술 `$((10#…))` 로 바꿔 1 미만만 거부했다. 산술은 64비트를 넘으면 오류 없이 값이 돌아, `18446744073709551617` 은 1초로, `99999999999999999999` 는 7766279631452242000 으로 `<iface>.logger.stat_reset_interval_sec` 에 저장됐다(종료 코드 0).
  - 이제 범위를 산술이 아니라 `[` 로 보고 조건을 `&&` 로 이어, 1..2147483647(약 68년) 밖이거나 `[` 가 정수로 읽지 못하는 값은 종료 코드 1 로 거부하고 JSON 을 바꾸지 않는다. 앞자리 0(`08` → 8)은 지금처럼 10진수로 받는다.
- **동작 변경**: 2147483647 보다 큰 값은 거부한다. 오류 문구가 `interval must be an integer in 1..2147483647 (seconds)` 로 바뀐다.
- **테스트**: `test_wifi_iface_log_stat_reset.py` 에 거부(넘치는 값·범위 밖·형식·개행)와 저장(경계·앞자리 0)을 더했다.
- **`DEV_CAP_MASK` 원시값에 공백이 있거나 5 GHz 를 끄는 값이어도 HE 폭 단계가 드라이버와 같이 판정하고, bw 만 바꾼 radio-apply 롤백이 bandcfg 를 다시 쓰지 않는다**(#516, SemVer patch)
  - 두 STANDARD 가 비어 `DEV_CAP_MASK` 원시값을 쓰는 구성에서, HE 폭 판정은 공백·탭이 든 값(`"0xfffcffff "` 등)을 숫자로 못 읽어 적용 대상으로 봤다. 드라이버(moal)는 공백·탭을 지우고 읽어 11ax 를 끈다. 그래서 `bw 20` 이 HE SET 무시로 종료 코드 12 가 될 수 있었다(추정, 공백 값 보드 실측 없음). 이제 같은 방식으로 지우고 읽는다.
  - 5 GHz 를 끄는 값(bit 10 = 0)이면 드라이버가 5 GHz AX 를 없애 5 GHz HE 레코드 SET 을 거부한다(드라이버 소스). 이제 이 값도 HE 폭 단계의 대상이 아니다.
  - `radio-apply` 롤백은 bw 만 바꾼 경로에서도 적용 전 bandcfg 를 다시 SET 했다. 연결 중에는 드라이버가 bandcfg SET 을 거부해 `rollback: bandcfg … restore failed` 경고만 남겼다(#513 보드 실기). 이제 mode 를 바꾼 경로에서만 되돌린다. 복원이 실패하면 mlanutl 출력을 같은 경고 줄에 붙인다.
- **동작 변경**: 위 두 `DEV_CAP_MASK` 구성에서 부팅·radio-apply·OPC 의 HE 폭 단계가 `11axcfg` 를 부르지 않는다(해당 없음). STANDARD 가 있는 구성(제품 기본)은 그대로다. bw 만 바꾼 radio-apply 의 롤백은 bandcfg 를 SET 하지 않고, bandcfg 를 못 읽었다는 경고도 남기지 않는다.
- **테스트**: `wifi_init_config_test.sh` 에 해당 없음 사례(공백·탭 값 5가지, bit 10 값 2가지, 5 GHz 를 끈 값의 스냅샷)와 적용 사례(bit 13 만 끈 값, 대문자 `0X`, STANDARD 가 있는 bit 10 값)를 더했다. `wifi_radio_test.sh` 에 T72~T75 를 더했다(bw-only 롤백의 bandcfg SET·경고 없음, mode 경로 복원 실패 출력, mode 경로 SNAP_BAND 경고 보존).
- **문서**: WebUI 인계 문서의 HE 폭 규칙에 bit 10 과 공백·탭 처리를 적었다.
- **`wifi <iface> stat interval` 이 설정을 갱신하지 못하면 원래 설정 파일을 그대로 두고 실패를 알린다**(#525, SemVer patch)
  - jq 의 결과를 보지 않고 임시 파일을 `mv` 해, 설정 JSON 이 깨졌거나 없으면 `wifi_init_conf.json` 이 0바이트가 되고 성공 문구와 종료 코드 0 이 나왔다.
  - 이제 jq 가 내용을 내고 `mv` 까지 성공할 때만 성공을 알린다. 빈 설정·공백뿐인 설정은 jq 가 아무것도 내지 않고 0 으로 끝나므로 실패로 본다. 실패하면 임시 파일을 지우고 종료 코드 1 로 끝나며, 설정 파일이 없으면 새로 만들지 않는다.
- **호출처가 없는 `eth_mac_get.sh` 를 패키지에서 뺀다**(#529, SemVer patch)
  - 유일한 호출(`wifi_logger.sh`)이 2025-09 에 주석 처리되고 2025-12 에 지워진 뒤에도 출하됐다. jq 가 실패하면 설정 파일을 비우거나, MAC 을 읽지 못하면 `.mac.eth0.base` 에 빈 값을 쓸 수 있었다. `.mac.<iface>.base` 는 `wifi <iface> mac base <MAC>` 이 부르는 `write_mac.sh` 가 기록한다.
- **테스트**: `test_wifi_iface_log_stat_reset.py` 에 깨진 설정·빈 설정·없는 설정·쓸 수 없는 디렉터리·`mv` 실패 시험을 더했다.
- **`mcs_tier` 의 HE 판정이 부팅·HE 폭 판정과 같이 iface → global → `DEV_CAP_MASK` 순으로 STANDARD 를 읽는다**(#516, SemVer patch)
  - 설정 검증·적용·연결 뒤 확인·`wifi_event@` 기동 조건 네 곳이 `.<iface>.STANDARD` 만 보고 `ax`·`6` 인지 따졌다. `global.STANDARD=ax` 에 `mlan0.STANDARD` 가 빈 구성은 11ax 가 켜지는데도 HE 상한이 적용되지 않았다(`STANDARD= has no HE support` 경고).
  - init lib 에 `wifi_iface_he_applicable` 를 두어 mlan0 만, iface 값이 비면 global, 둘 다 비면 `DEV_CAP_MASK` 원시값으로 판정한다. 11ax 를 끄는 값(bit 16 = 0)과 5 GHz 를 끄는 값(bit 10 = 0)은 HE 없음이다. 5 GHz 를 끈 구성은 확인에 쓰는 `11axcfg` 5 GHz 레코드를 드라이버가 바꾸지 않아 HE 상한도 다루지 않는다(보드 실측, #516 코멘트). 알 수 없는 값은 부팅처럼 칩 기본(11ax)이다. HE 폭 판정과 네 곳이 이 함수를 쓴다. fw lib 은 함수가 없을 때만 옆 디렉터리(없으면 `/usr/local/scripts`)의 init lib 을 불러오고, 못 불러오면 경고를 남기고 HE 를 적용하지 않는다.
  - `wifi <iface> mode` 의 Effective STANDARD 표시와 mode 가 STANDARD 보다 높을 때의 사전 경고도 iface 값이 빈 문자열이면 global 값으로 넘어간다(jq `//` 는 빈 문자열을 넘기지 않았다).
- **동작 변경**: iface `STANDARD` 를 비워 둔 구성이 global·`DEV_CAP_MASK` 로 11ax 가 켜지면 HE 상한이 새로 적용된다(연결 뒤 확인·`wifi_event@` 기동 포함). 명시적 `mlan1.STANDARD=ax` 는 mcs_tier HE 를 더 시도하지 않는다(`mlan1.mcs_tier.he` 가 빈 문자열이어도 검증을 통과한다).
- **테스트**: `wifi_init_config_test.sh` 에 판정 표(mlan0 ax·빈 값+global·`DEV_CAP_MASK` 11ax·5 GHz 끔·n·ac·4·5·6·알 수 없는 값, mlan1 ac·ax·빈 값+global)를, `wifi_fw_config_test.sh` 에 global ax + 빈 iface 의 검증·적용·연결 뒤 확인, 두 STANDARD 가 빈 `DEV_CAP_MASK` 구성(11ax 끔·켬·5 GHz 끔), mlan1 ax, fw lib 단독 지연 로드와 로드 실패 시 안전 동작을, `test_roam_owner_service_policy.py` 에 `wifi_event@` 기동을, `wifi_radio_test.sh` 에 T19b(사전 경고·표시)를 더했다.
- **문서**: 가이드 §11.6 과 WebUI 인계 문서의 `mcs_tier.he` 행에 HE 적용 판정 규칙(mlan0 만, iface → global → `DEV_CAP_MASK` bit 16·10, mlan1 은 늘 HE 없음)을 적었다.

## 0.8.10 (2026-11-29)

> SemVer **patch** — 무선 기능 묶음(#503·#504·#505·#510). imx93 드라이버를 wlan-driver-v2 7ed1efd 로 바꿔 monitor 모드 radiotap 의 HE GI·형식·대역폭·LDPC 표시를 바로잡고, `wifi N nss`·`wifi N antcfg` 로 광고 NSS 와 FW 안테나 경로를 조회·설정하며, ax 에서 `bw 20` 이 HE 능력의 5 GHz 40/80 MHz 비트도 내려 AP→보드 수신 폭까지 20 MHz 로 묶는다. WebUI 인계 문서·스키마에 현장 전송 제한(대역폭·MCS 상한)과 시험용 고정 전송률의 구분을 적었다.

**업그레이드 때 달라지는 것**
- imx93 드라이버가 7ed1efd 로 바뀐다. `dpkg -i` 만으로는 실행 중인 드라이버가 바뀌지 않고 `wifi_init` 재시작이나 재부팅 때 올라간다. FW 는 0.8.9 와 같다.
- imx93 마이그레이션이 `mlan0.antcfgnss` 를 값이 비어 있을 때만 제품값 `0x1111` 로 채운다. 운영자가 넣은 값과 `off` 는 그대로 둔다.
- mlan0 의 11ax 가 켜진 장치(유효 STANDARD 가 `n`·`ac` 가 아님)에서 `mlan0.radio.bw` 가 `20` 이면 다음 `wifi_init` 시작(재부팅 포함)·radio-apply·OPC 적용 때부터 HE 능력의 5 GHz 40/80 MHz 비트도 내린다. i.MX8MM(505.p14)은 부팅 때 이 비트를 내리지 못하고 경고만 남길 것으로 보며(추정), 연결 중 radio-apply·OPC 로 내린 비트도 재부팅하면 돌아간다(#510 항목의 한계 참고).
- radio-apply 에 종료 코드 `12`(HE 능력 적용 실패, 롤백함)가 생겼다.

- **imx93 드라이버를 wlan-driver-v2 7ed1efd 로 바꿔 monitor 모드(netmon) radiotap 의 HE GI·형식·대역폭과 LDPC 표시를 바로잡는다**(wlan-driver-v2 #125·PR #126, SemVer patch): netmon 캡처의 radiotap 에서 GI 가 0 이 아닌 HE-SU 프레임이 EXT_SU 형식·106-tone RU 대역폭으로, HE-MU 의 0.8 us 가 3.2 us 로 표시되고, HE·HT 모두 LDPC 표시가 빠지던 것을 고친다. 데이터 경로·`iw` 출력·LL-stats 는 바뀌지 않는다. 바뀌는 payload 는 `opt/wlan/driver/mlan_imx93.ko`·`moal_imx93.ko` 와 `debug/` 사본이고, `mlanutl_imx93`·FW·imx8 모듈은 그대로다(`DRIVER_MANIFEST.md`·`DRIVER_COMPONENTS.sha256` 갱신).
- **동작 변경**: `dpkg -i` 만으로는 실행 중인 드라이버가 바뀌지 않는다. 새 드라이버는 `wifi_init` 재시작이나 재부팅 때 올라간다. FW 는 0.8.9 와 같아 `wifi_init` 재시작으로 적용해도 된다(시험 보드에서 확인).
- **`wifi N nss`·`wifi N antcfg` 로 광고 NSS(antcfgnss)와 FW 안테나 경로(antcfg)를 조회·설정한다**(#504, SemVer patch): 인자 없이 부르면 JSON 섹션과 인자 없는 `mlanutl <iface> antcfg`(읽기 전용 GET) 결과를 보여 주고, `nss` 는 `wifi_init` 이 적용하는 `mcs_tier.ht` 를 반영한 밴드별 실효 TX NSS 상한도 보여 준다. 설정은 `radio-json.lock` 을 잡고 JSON 만 원자 기록하며(`safe_install_sync`, 라이브 `mlanutl` SET 없음) 다음 `wifi_init` 시작의 association 전 기존 apply·verify 경로에서 적용된다. 값·`on` 설정은 기록 전에 `wifi_init` 과 같은 검증 함수(`wifi_fw_validate_antcfg_config`·`wifi_fw_validate_antcfgnss_config`)를 통과해야 한다. imx93 부팅 게이트 대상(`mlan0.antcfg`·`mlan1.antcfg`·`mlan1.antcfgnss`)을 켜는 설정은 `--force` 없이 거부하고, i.MX8MM 은 antcfgnss ABI 가 없어 `nss` 값·`on` 을 거부한다(`off` 는 항상 허용). 꺼진 인터페이스(`.<iface>.enabled` 가 true 가 아님)에는 적용되지 않는다고 알린다. 조회는 CHANGE_GUARD 면제이고 설정은 guard 대상이다. `docs/wifi_init_conf_guide.md` §11.4b·§11.4c 에 사용법을 적고, §11.4c 의 낡은 제품값 문장(`0x2121`·`ht 7`)을 현재 값(`0x1111`·`ht 15`)으로 고쳤다.
- **동작 변경**: imx93 패키지 설치·업그레이드 마이그레이션(`wifi_fw_migrate_product_antcfg_json`, postinst)이 `mlan0.antcfgnss` 를 값이 비어 있을 때만 제품값 `0x1111` 로 채운다. 종전에는 `mlan0.antcfg` 가 제품 기본 모양이면 값과 무관하게 `0x1111`·enabled 로 덮어써, 운영자가 정한 값과 `off` 가 업그레이드 때 사라졌다. 출하 패키지에 들어간 적이 없는 #220 후보 빌드의 `0x2121` 도 운영자 값과 구별할 수 없어 이제 그대로 남는다.
- **테스트**: 새 `wifi_nss_antcfg_test.sh` 가 패키지 템플릿 사본과 가짜 `mlanutl`·`install`·`logger`, `WIFI_SOC_ID_PATH`(i.MX93·i.MX8MM·미지원 SoC)로 `wifi.sh` 를 실행해 조회 무변경, 값·on/off 기록, 무효 값 거부, `ht 7` 경고(무효 `mcs_tier` 제외), 게이트와 `--force`, imx8 거부, `verify` 처리, CHANGE_GUARD, radio JSON 잠금, 꺼진 인터페이스 안내, 업그레이드 마이그레이션 뒤 값 유지를 확인한다. `wifi_fw_config_test.sh` 에 운영자 antcfgnss 보존(값·`off`)과 빈 값 채우기 시험을 더했다. `validate_release.sh source` 의 셸 시험 목록과 소스 아카이브 목록에 새 시험을 넣었다.
- **WebUI 인계 문서와 스키마에 현장 전송 제한(대역폭 `mlanN.radio.bw`·MCS 상한)과 시험용 고정 전송률의 구분을 적는다**(#505, SemVer patch): `mlanN.radio.mode`·`radio.bw` 를 스키마(`docs/wifi_init_conf.schema.json`)와 인계 문서 §3.10.1 에 정식 키로 올렸다. 템플릿에는 넣지 않아 업그레이드가 값을 주입하지 않고, 키가 없으면 지금처럼 제한하지 않는다. ac·ax 에서 MCS 7 밑으로 제한할 수 없는 점, 고정 전송률·DCM 은 시험 전용이며 단일 고정 상태로는 다른 BSS 로 결합하지 못하는 점(wlan-driver-v2 #129, 수정하지 않음)을 적었다. `on_connect` 적용 시점을 스키마·문서 모두 `daemon-restart` 로 바로잡고, `wifi N mcs` usage(`persist+runtime`)와 `wifi.sh` bw 주석("HE 포함 양방향")을 실제 동작에 맞췄다. 리뷰 반영으로 현장 UI 가 ac·ax 에서 `radio.bw` 를 좁힐 때 `on_connect` 의 고정 전송률과 겹치지 않게 하는 규칙, 시험용 n 모드 절차의 `radio-apply`, 시험 정리 절차(on_connect 항목 제거·`wifi_event` 재시작·데몬 재시작)를 더했다.
- **테스트**: 새 `test_radio_schema_parity.py` 가 스키마의 radio enum 을 부팅 매핑 함수(`wifi_init_mode_to_bandcfg_mask`·`wifi_init_bw_to_htcap`·`wifi_init_bw_to_vhtbw`)의 실제 결과와 비교하고, on_connect 적용 시점을 `wifi_event.sh` 의 한 번 읽기 구조·인계 문서 표와 맞춘다. 템플릿에 radio 가 없음을 보존 검사로 둔다. 리뷰 반영 문구(on_connect 충돌 규칙, n 모드 `radio-apply`, 정리 절차)도 고정한다.
- **ax 에서 `wifi N bw 20`(`mlanN.radio.bw` `20`)이 HE 능력의 5 GHz 40/80 MHz 비트도 내려 AP→보드 수신 폭까지 20 MHz 로 묶는다**(#510, SemVer patch): 지금까지 bw 는 HT·VHT 능력(htcapinfo·vhtcfg)만 바꿔, ax 연결의 AP→보드 폭은 AP 가 결합 요청의 운영 모드 통지를 따를 때만 좁아졌다. mlan0 의 11ax 가 켜져 있으면(유효 STANDARD 가 `n`·`ac`(`4`·`5`)가 아니면 — iface 값이 비면 global 값으로, `_apply_dev_cap_mask` 의 STANDARD 해석과 같다. 두 STANDARD 가 모두 비었을 때 그 함수가 쓰는 `DEV_CAP_MASK` 원시값은 보지 않는다) `11axcfg` GET → PHY byte0 B2 만 바꿔 SET → GET 확인(HE-MCS 맵 보존)을 radio-apply·부팅(`apply_radio_mode_bw`)·OPC(`opc_wlan_apply.sh`) 세 경로에 넣었다. `20` 이면 내리고 `40`·`80`·`auto`·`default` 면 되돌리며, B2 가 이미 같으면 SET 하지 않는다. radio-apply 롤백과 OPC 복원은 적용 전 레코드 전체를 SET 하고 다시 GET 해 B2·HE-MCS 맵을 확인한다(다르면 복원 실패, SET 뒤 GET 을 못 읽으면 경고만). 인계 문서·스키마의 "ax 에서 AP→보드 폭은 AP 판단" 서술을 실측(B2 를 내리면 HE 20 MHz, 되돌리면 HE 80 MHz)과 `40` 의 한계로 바로잡았다(#505 에서 넘어온 완료 조건). **한계**(추정, 보드 미실측): 출하 i.MX8MM 드라이버(`mlan_imx8.ko`, 505.p14)에는 결합 전 GET 을 호스트 사본으로 채우는 수정(wlan-driver-v2 d741f1b)의 로그 문자열이 없다. 그래서 i.MX8MM 은 부팅 때 B2 를 내리지 못하고 경고만 남길 것으로 보며, 그때 AP→보드 폭은 운영 모드 통지에 맡기고 연결 중 radio-apply 로 내린 B2 도 재부팅하면 돌아간다. (i.MX93 은 2026-11-29 시험 보드에서 재부팅 뒤 결합 전에 B2 가 내려가고 첫 결합의 AP→보드 폭이 HE 20 MHz 임을 확인했다.)
- **동작 변경**: radio-apply 가 HE 능력 적용에 실패하면 롤백하고 종료 코드 `12` 로 끝난다. 부팅 경로는 실패를 로그로만 남긴다. 적용 대상인데 HE 레코드를 못 읽으면(GET 실패·5 GHz HE 레코드 아님) 해당 없음과 구분해 HT·VHT 제한만 두고 경고한다 — 부팅은 warn 로그, radio-apply 는 출력과 로그, OPC 는 stderr(opcd 저널).
- **테스트**: `wifi_init_config_test.sh` 가 헬퍼(매핑·conf·적용·생략·대상 판정·못 읽음·실패·스냅샷 복원·복원 확인)와 `wifi_init.sh` 의 `apply_radio_mode_bw` 본문 실행을, `wifi_radio_test.sh` T52–T59 가 radio-apply 경로를, `test_opc_radio_apply.py` 가 OPC 적용·복원·복원 확인과 경고를, `test_radio_schema_parity.py` 가 새 매핑, 문서 정정, usage 의 종료 코드 12 를 고정한다. 가짜 `mlanutl` 은 2026-11-28 보드 실측 `11axcfg` 출력 형식을 따른다.

## 0.8.9 (2026-11-24)

> SemVer **patch** — 로거·로그 명령 정리 묶음(#494·#495·#497·#498). stat 로그를 `stat.log` 하나로 쓰고, stat 누적을 카운터마다 직전 표본 대비 증가분으로 세어 재연결·로밍 뒤에도 줄거나 두 번 더해지지 않게 한다. radio.log 는 bcn·miss 를 총개수(+증가분)로 쓰고 비콘 수신 카운터 감소를 재연결로 본다. `wifi <if> log cp` 가 실제 복사 개수를 알리고, wlan-bridge README·유닛 파일을 0644 로 싣는다. 출하 고정값 발급 도구(패키지 밖)의 Product Code 값 규칙을 새 형식으로 바꾼다.

**업그레이드 때 달라지는 것**
- postinst 가 `stat/mlan0/`·`stat/mlan1/` 의 AP별 `[MAC].log` 와 그 회전본을 지운다. 되돌릴 수 없다. `stat.log`·`snap.log` 와 그 회전본은 남는다.
- stat·link 로거가 새 코드로 다시 뜬다. AP별 누적은 0 부터 다시 세고, `FAIL` 은 로거 시작·초기화 뒤의 새 실패만 세어 종전보다 작게 찍힌다. `BW:0 MHz` 줄은 더 나오지 않는다.
- `wifi <if> log reset mac` 이 없어지고(종료 코드 2), `log reset`·`cp`·`extract`·`compress` 는 성공하면 0 으로 끝난다.
- 재부팅은 필요 없다(드라이버·FW·wpa_supplicant 변경 없음).

- **stat 누적을 카운터마다 직전 표본 대비 증가분으로 세고, radio.log 는 비콘 수신 카운터 감소를 재연결로 본다**(#497, SemVer patch): `wifi_logger_stat.py` 는 다섯 누적 카운터(tx·rx 바이트·패킷과 `FAIL` 의 드라이버 `tx failed`)를 카운터마다 직전 표본 대비 증가분으로 더한다. 드라이버 값이 직전 값보다 작으면 그 카운터를 드라이버가 다시 센 것(재연결)으로 보고 현재값을 더한다. 카운터 하나가 줄었다고 다른 카운터까지 초기화로 보지 않는다 — 드라이버가 카운터마다 다시 세는 시점이 다르다(보드 1 로밍: `tx failed`·tx 패킷은 이어지고 비콘 수신 카운터는 0 부터 다시 셌다). AP 가 바뀌면 기준만 그 표본의 드라이버 값으로 다시 잡고 AP별 누적은 이어진다(#494). link.json 에 없거나 정수로 읽을 수 없는 카운터는 0 이 아니라 모르는 값으로 보아 더하지도 기준을 바꾸지도 않는다. 대역폭을 모르는 표본(link.json 에 `info`·`width` 가 없거나 `0 MHz`)으로는 stat 줄을 쓰지 않는다(종전: `BW:0 MHz` 줄, `info` 가 없으면 예외). 그 구간의 누적·시간은 다음 줄에 들어가고, 줄을 연달아 3 번 건너뛰면 그 연속마다 한 번 `warn` 로그(`stat line skipped 3 times in a row: bandwidth unknown`)를 남긴다. radio.log 는 비콘 수신 카운터(beaconReceivedCount)가 줄면 재연결로 보고 그 구간의 bcn·miss·cu 를 모두 증가분 없이 쓴다. 미스 카운터만 줄면 종전처럼 miss 만 `(-)` 다. 두 로그의 줄 형식은 그대로다.
- **동작 변경**:
  - stat 의 `FAIL` 은 로거 시작, 매일 회전·`wifi <if> stat reset [MAC]`·`stat_reset_interval_sec` 초기화 뒤 0 에서 시작해 그 뒤의 새 실패만 센다(종전: AP 가 바뀔 때의 그 AP 누적에 드라이버 `tx failed` 값을 더했고, 초기화 뒤에는 드라이버 `tx failed` 값이 그대로 찍혔다). 같은 기기에서도 `FAIL` 이 종전보다 작게 찍힌다.
  - 로밍으로 다른 AP 에 갔다가 돌아와도 `FAIL` 에 같은 실패가 다시 더해지지 않고, 같은 AP 재연결로 드라이버 카운터가 0 으로 돌아가도 `FAIL`·바이트·패킷 누적이 줄지 않는다.
  - connected time 이 없는 보드(보드 1)에서 같은 AP 재연결 구간의 radio.log 줄이 `miss=0(+0)` 대신 `miss=0(-) cu=-` 꼴이 된다.
  - 저장소 밖에서 stat.log·radio.log 를 파싱하는 쪽이 있는지는 확인하지 못했다. 저장소 안(`dist/`·`scripts/`)에는 stat.log 의 `FAIL` 값을 읽는 코드가 없다.
- **테스트**: `logger/tests/test_stat_logger_ap_totals.py` 가 드라이버 카운터를 그대로 주는 표본열로 로밍 A → B → A 에서 `tx failed` 가 이어질 때 A 의 `FAIL` 이 새 실패만큼만 느는 것, 같은 AP 재연결에서 모든 카운터가 0 으로 돌아가도 누적이 줄지 않는 것, `tx failed` 만 줄 때 바이트·패킷이 실제 증가분만 더하는 것, 빠진 카운터가 다시 보일 때 다시 더해지지 않는 것, 로거 시작과 세 가지 초기화(iface 플래그·MAC 플래그·`STAT_RESET_INTERVAL`) 뒤 `FAIL` 이 0 에서 새 실패만 세는 것, 대역폭을 모르는 표본(`info`·`width` 없음, 빈 값, `0 MHz`)의 줄을 쓰지 않고 다음 줄에 그 구간을 담으며 연속마다 경고를 한 번 남기는 것을 고정한다. 기존 시험의 `FAIL` 기대값(A·B → A 7 → 5, B 3 → 2, iface 플래그 뒤 A 2 → 1)은 각 연결의 첫 표본이 기준이 되는 새 규칙에 맞췄다. `test_link_radio_log.py` 는 bcn 만 준 구간이 connected time 유무와 관계없이 세 값 모두 `(-)`·`-` 인 것과 miss 만 준 구간은 miss 만 `(-)` 인 것을 고정한다.
- **`wifi <if> log cp` 가 실제로 복사한 개수를 알리고 wlan-bridge README·유닛 파일을 0644 로 싣는다**(#498, SemVer patch): `log cp` 는 복사에 실패한 파일을 빼고 "Copied N" 을 출력하고, 실패가 있으면 stderr 에 실패 개수(`Error: N log(s) failed to copy for <if>`)를 알린다(종료 코드 1 은 그대로). `build.sh` 는 `wlan-bridge/wbridge/README.md`·`wifi_bridge@.service` 와 `wlan-bridge/docs/` 의 파일을 작업 사본 모드와 무관하게 0644 로 staging 한다(wlan-bridge 인덱스 모드가 모두 100644 다)(종전에는 작업 사본이 755 이면 deb 에 0755 로 실렸다). 다음 빌드부터 두 파일의 deb 권한이 0755 에서 0644 로 바뀐다.
- **출하 고정값 발급 도구의 Product Code 값 규칙을 새 형식으로 바꾼다**(#495, SemVer patch): Product Code 는 bit15~12 제품 분류(`0x1` = Bridge A type), bit11~8 무선 규격(`0x1` = 802.11n, `0x2` = 802.11ac, `0x3` = 802.11ax), bit7~0 개정 번호(`0x00` = 최초)다. 현행 값은 `0x1100`·`0x1200`·`0x1300` 이다.
- **동작 변경**: 발급 도구(`scripts/factory/devinfo_issue.py`)가 종전 값 `0x0101`·`0x0102`·`0x0103` 을 입력 오류(종료 코드 2)로 거부한다. 레코드 구조·서명·장치의 읽기 경로는 그대로라, 종전 값으로 기록한 장치는 계속 읽힌다. 새 값을 쓰려면 다시 발급한다. SNMP 의 ProductNumber 는 `product_code` 의 정수 값이라 새 값으로 기록한 장치에서는 따라 바뀐다.
- **stat 로그를 `stat.log` 하나로 쓰고 radio.log 의 bcn·miss 를 총개수(+증가분)로 쓴다**(#494, SemVer patch): `wifi_logger_stat.py` 가 같은 줄을 AP별 파일 `stat/<if>/<BSSID 의 : 를 _ 로 바꾼 이름>.log` 와 `stat.log` 에 두 번 쓰던 것을 `stat.log` 하나로 줄였다. 통계 줄에 `MAC:` 이 있어 AP별 줄은 `stat.log` 에서 뽑는다. 통계 줄·`AP changed` 줄·`stat init!!` 줄의 형식과 계산식은 그대로다. AP별 누적(바이트·패킷·평균 속도·시간·`FAIL`·RSSI 최소·최대)은 AP별 파일의 마지막 줄을 되읽는 대신 로거 프로세스 메모리에서 이어 센다. radio.log 는 `bcn=12345(+50) miss=3(+0)` 처럼 그 줄 시점의 드라이버 카운터 값과 직전 줄 이후 증가분을 함께 쓴다. 증가분을 낼 수 없는 구간(재연결·로밍·카운터 감소)은 `bcn=37(-)`, 카운터를 읽지 못하면 종전처럼 `bcn=-` 다.
- **동작 변경**:
  - AP별 누적은 로거 재시작·재부팅·업그레이드 때 0 부터 다시 센다(종전에는 AP별 파일에서 되읽었다). `wifi <if> log reset`·`wifi log clear`·`wifi log reset` 은 더 이상 AP별 통계 누적을 초기화하지 않는다. 누적 초기화는 `wifi <if> stat reset` 과 매일 회전이 맡는다.
  - 매일 회전 플래그가 iface별 `/tmp/wifi_stat_init_f_mlan0`·`_mlan1` 로 바뀌어 mlan0·mlan1 로거 모두에서 현재 AP 와 끊겨 있던 AP 의 누적을 함께 비운다(종전: 플래그를 먼저 본 로거의 현재 AP 만). `wifi <if> stat reset`(MAC 생략)은 그 iface 로거의 AP 전체를 비운다. 끊겨 있는 동안 받은 요청은 다음 연결 때 반영된다. `wifi <if> stat reset <MAC>` 은 MAC 을 소문자로 바꿔 플래그를 만들어 대문자로 주어도 그 AP 에 적용된다.
  - `wifi <if> log reset mac` 을 없앴다(인자 오류, 종료 코드 2). `wifi <if> log reset` 은 iface 로그만 비운다.
  - `wifi <if> log reset`·`log cp`·`log extract`·`log compress` 가 성공(일부 파일 없음 포함)하면 0, truncate·복사·추출·압축 실패와 기존 오류 조건에서는 0 이 아닌 값으로 끝난다(종전에는 모든 파일이 있을 때의 성공이 1 이었다). `dist/`·`scripts/`·`wlan-opc/` 에서 이 종료 코드를 보는 호출자는 찾지 못했다.
  - 업그레이드 때 postinst 가 `stat/mlan0/`·`stat/mlan1/` 의 MAC 형식 이름 파일(`xx_xx_xx_xx_xx_xx.log` 와 `-YYYYMMDD`·`-YYYYMMDD.gz` 회전본)을 지운다. `stat.log`·`snap.log` 와 그 회전본은 남는다. 지운 파일은 되돌릴 수 없다. `stat.log` 회전본 보관 범위(14회) 안의 줄은 `stat.log` 와 그 회전본에 남지만, 그보다 오래된 AP별 회전본(원본이 없어 logrotate 가 정리하지 못하고 남아 있던 것)은 다른 사본 없이 지워진다. 옛 stat 로거는 preinst 가 `wifi_logger@mlanN` 을 멈출 때 함께 멈추고(PartOf) postinst 의 자식 유닛 복구가 새 코드로 올리므로, 정리 뒤 AP별 파일이 다시 생기지 않는다(보드 1 업그레이드에서 확인).
  - radio.log 줄이 카운터 자릿수만큼 길어진다. 총개수는 그 연결의 드라이버 카운터 값이다 — 보드 1 에서 같은 AP 로 재연결하자 비콘 수신 카운터가 7075108 → 2 로 다시 셌고, 그 구간 줄은 `bcn=8(-) miss=0(+0) cu=-`, 다음 줄부터 `bcn=60(+52)` 였다. 그 보드에는 connected time 이 없어 같은 AP 재연결이 bcn 감소로만 드러나, 줄지 않은 miss 가 증가분으로 찍혔다(#459 의 판정 그대로였고, #497 이 이 구간도 세 값 모두 증가분 없이 쓰도록 바꿨다). 다른 AP 로 로밍했을 때도 카운터가 7011 → 2 로 다시 셌고, 그 구간 줄은 bssid·채널 변경으로 `bcn=15(-) miss=0(-) cu=-` 였다.
  - stat 의 FAIL 계산식은 이 변경에서 바꾸지 않았다. 보드 1 시험에서 드러난 FAIL 오계산(드라이버 `tx failed` 가 로밍 때 이어져(로밍 전후 5) 다른 AP 에 갔다가 돌아오면 같은 값이 한 번 더 더해지고(새 실패 없이 5 → 10), 같은 AP 재연결로 0 이 되면 누적이 줄던 것)은 #497 이 고쳤다.
- **테스트**: `logger/tests/test_stat_logger_ap_totals.py` 가 실제 `log_stats()` 루프를 가짜 링크 정보로 돌려 AP별 파일이 생기지 않는 것, A → B → A 에서 A 의 바이트·패킷·시간·`FAIL` 이 이어지는 것, iface 플래그가 현재·끊겨 있던 AP 를 함께 비우고 지워지는 것(다른 iface 플래그는 무시, 끊겨 있는 동안의 요청은 다음 연결 때 반영), MAC 플래그를 소문자로 찾는 것을 고정한다. `scripts/tests/test_wifi_iface_log_stat_reset.py` 는 `log reset` 대상과 `mac` 거절, 네 명령의 성공·일부 없음·실패 종료 코드, `stat reset` 플래그 이름을 실제 `wifi.sh` 로 확인한다. `scripts/tests/test_postinst_stat_ap_log_cleanup.py` 는 postinst 정리가 MAC 형식 이름만 지우는 것, 설치·업그레이드 모두 정리만 하는 것, 그 근거인 preinst 의 `wifi_logger@` 정지·stat 유닛 PartOf·정리 전 자식 유닛 복구를 본다. `test_link_radio_log.py` 가 `총개수(+증가분)`·`총개수(-)`·`-` 세 경우를 고정한다.

## 0.8.8 (2026-11-15)

> SemVer **patch** — 출하 고정값 서명 레코드(#481)를 싣는다. 장치가 eMMC boot1 의 Ed25519 서명 레코드를 부팅 때 검증해 `device_info.json`(opcd·SNMP)에 반영하고, 레코드를 기록하는 장치 쪽 도구와 양산 PC 발급 도구(패키지 밖)를 더한다(#489·#490·#491·#492).

**업그레이드 때 달라지는 것**
- 새 `wifi_devinfo.service`(oneshot)가 enable 되어 부팅 때 opcd·snmpd 보다 먼저 돈다. 설치·업그레이드 때는 postinst 가 한 번 직접 실행한다. boot1 에 레코드가 없는 기존 기기는 `device_info.json` 을 바꾸지 않고 `레코드 없음: unsigned 수동 파일 사용` 로그만 남긴다.
- `Recommends` 에 `python3-cryptography`·`mmc-utils` 가 추가된다. 없으면 서비스는 `판정 불가` 로그만 남기고 파일을 바꾸지 않으며, 기록 도구는 9 로 끝난다. 설치는 막지 않는다.
- 재부팅은 필요 없다(드라이버·FW·wpa_supplicant 변경 없음).

- **출하 고정값 서명 레코드 형식·모듈**(#481 PR-1, SemVer patch): 장치마다 출하 때 기록하는 고정값(Vendor·Product Code, 시리얼, 제조·출하일, IEEE 802.11r/ai/k/v)을 eMMC boot1 에 두는 512 바이트 Ed25519 서명 레코드 형식 v1 을 `docs/devinfo_record_format.md` 로 정했다. 같은 문서에 판정 순서(없음·무효·모르는 키·판정 불가), UID 정본(i.MX93 OCOTP 퓨즈 워드 48~51), 사양서 R2 6.2·6.3절 값 규칙, `device_info.json` 으로 옮기는 규칙, 키 관리를 적었다. 레코드를 만들고 판정하는 `usr/local/scripts/devinfo_record.py` 를 더했다. 문자열의 `"`·`\` 와 1970 년 이전 날짜는 opcd 가 그대로 읽지 못하므로(JSON 이스케이프를 풀지 않고, 1970 년 미만 날짜를 거부) v1 이 만들지도 받지도 않는다. 아직 이 모듈을 부르는 곳은 없어 장치 동작은 바뀌지 않는다(부팅 검증 서비스는 PR-2).
- **테스트**: `tests/test_devinfo_record.py` 가 모듈과 별개로 만든 골든 레코드(시험 전용 키)를 바이트 단위로 고정한다. 판정 순서별 결과(magic 없음, 512 바이트가 아니면 판정 불가, 버전, 모르는 키, 서명, 다시 서명한 구조 위반 17종, UID 불일치와 양쪽 값 로그, cryptography 없음), `device_info.json` 형식, R2 규칙, UID 읽기 위치를 확인한다. wlan-opc 서브모듈의 opcd 로더(`inventory.c`·`json_util.c`)를 실제로 컴파일해, v1 이 허용하는 모든 문자와 날짜·코드 경계가 그대로 읽히는지와 거부하는 값이 실제로 깨지는지를 확인한다. Source Gate CI 가 `python3-cryptography` 를 설치한다.
- **부팅 검증 서비스**(#481 PR-2, SemVer patch): 새 `wifi_devinfo.service`(oneshot)가 부팅 때 opcd·snmpd 보다 먼저 eMMC boot1 의 서명 레코드를 판정해 `/usr/local/opc/etc/device_info.json` 에 반영한다. 판정이 확정됐을 때만 파일을 바꾼다. 레코드가 유효하면 값을 `"source": "boot1-record"` 표식과 함께 쓰고(같은 디렉터리 임시 파일 → rename, 내용이 같으면 쓰지 않는다. 패키지가 만들지 않는 `/usr/local/opc/etc` 가 없으면 0755 로 만든다), 없음·무효·모르는 키면 표식 있는 파일만 지운다. 표식 없는 수동 파일(개발 보드)은 그대로 두고 "unsigned 수동 파일 사용" 로그를 남긴다. 읽기 오류나 검증 라이브러리 부재 같은 판정 불가에서는 아무것도 바꾸지 않는다. 장치 UID 는 판정 7단계(UID 비교)에서만 읽으므로, UID 를 읽지 못해도 없음·무효·모르는 키는 판정한다(`devinfo_record.check()` 가 UID 읽기 함수를 받는다). 장치가 믿는 출하 공개키 key_id 1 을 `usr/local/scripts/wifi_devinfo.py` 에 넣었다(개인키는 사내에서만 보관한다). postinst 가 유닛을 항상 enable 하고, 설치·업그레이드 때 opcd 를 띄우거나(`wifi_services.sh start`) 재시작하기 전에 같은 스크립트를 직접 실행한다. 결과는 로그로만 남기고 설치를 막지 않는다. prerm 이 유닛을 멈추고 끈다. `python3-cryptography` 는 `Recommends` 에 두었다. `Depends` 로 두면 이 패키지가 없는 이미지에서 업그레이드가 configure 단계에서 멈추고, prerm 이 멈춘 브리지가 다시 올라오지 않는다. 라이브러리가 없으면 서비스는 "판정 불가" 로그만 남기고 파일을 바꾸지 않는다. boot1 이 없는 보드는 유닛과 postinst 모두 건너뛴다. 레코드를 기록하는 도구는 아직 없다(PR-3). 그래서 boot1 이 빈 장치는 "레코드 없음"으로 판정되고, 기존 수동 파일을 그대로 쓴다.
- **테스트**: `tests/test_wifi_devinfo.py` 가 판정별 파일 처리를 확인한다(유효·변경 없음·교체, 없음·무효·모르는 키 × 표식 파일·수동 파일·파일 없음, 판정 불가 4종 × 3). 원자적 쓰기·모드 0644·쓰기 실패·없는 디렉터리 생성, UID 를 읽지 못할 때 7단계 전에 결론 나는 레코드, 출하 키 목록, 서비스가 쓴 파일을 컴파일한 opcd 로더가 그대로 읽는지도 본다. 패키지 쪽으로는 유닛 순서 계약, 두 manifest, enable 줄·prerm·`Recommends`(Depends 아님), postinst 블록의 위치(모든 `wifi_services.sh start` 앞)와 실제 실행(rc 0·1, boot1 없음)을 확인한다. `tests/test_devinfo_record.py` 는 `check()` 가 UID 를 7단계에서만 읽는지 확인한다.
- **boot1 기록 도구**(#481 PR-3, SemVer patch): 새 `usr/local/scripts/wifi_devinfo_write.py` 가 양산 PC 도구가 SSH 로 부를 장치 쪽 명령을 제공한다. `uid` 는 장치 UID 를 `uid_source=1 uid=<hex>` 로 출력한다. `write <레코드> [--replace]` 는 서명 레코드를 eMMC boot1 에 기록하고 바로 반영한다. 먼저 레코드가 이 장치의 키·UID 로 유효한지, 루트FS 디스크가 `mmcblk0` 인지, PARTITION_CONFIG 가 boot0 부팅인지, boot1 앞 512 B 가 비었거나 레코드인지 확인한다. 거부할 때는 boot1 과 `force_ro` 를 건드리지 않는다. boot1 은 블록 캐시를 비운 뒤 읽어, 앞 실행의 실패한 쓰기가 캐시에만 남은 경우를 같은 레코드로 오인하지 않는다. 기록은 `force_ro` 해제 → O_SYNC 쓰기 → 블록 캐시 비우기 → 되읽기 비교 → `force_ro` 복원 순서다. 이 구간에는 SIGHUP·SIGTERM 을 막아 두고, 실패해도 복원한다. 남아 있던 `force_ro=0` 도 되돌린다. 기록 뒤(같은 레코드라 건너뛴 경우도) `device_info.json` 에 반영하고 값을 확인한 뒤, 잠금을 푼 뒤 opcd 가 active 면 try-restart 해 재부팅 없이 GetDeviceInfo 가 새 값을 낸다. 다른 레코드를 덮어쓰려면 `--replace` 가 필요하고, 이때 이전 512 B 를 hex 로 출력한다. 종료 코드는 형식 문서의 "기록 도구" 절에 있다. 부팅 서비스와 기록 도구는 `/run/wifi_devinfo.lock` 을 같이 잡아 겹치지 않는다. `mmc-utils` 는 `python3-cryptography` 와 같은 이유로 `Recommends` 에 두었다(#481 완료 조건도 고쳤다).
- **테스트**: `tests/test_wifi_devinfo_write.py` 를 새로 넣었다. 성공 경로(빈 0x00·0xFF, 같은 레코드는 반영만, `--replace`, 키 교체 뒤 재기록)를 확인한다. 쓰기 전 거부(키·UID·서명·크기, 루트FS 디스크, PARTITION_CONFIG 6종, mmc 없음, 알 수 없는 내용, 잠금)에서 boot1·`force_ro` 가 그대로인지 본다. 쓰기 실패(되읽기 불일치, 쓰기 오류, `force_ro` 미복원)와 반영 실패(서비스, JSON 불일치, opcd 재시작)도 확인한다. `uid` 출력과 종료 코드 문서화, 시그널 처리, 패키지 연결도 고정한다. PARTITION_CONFIG 고정값은 i.MX93 보드의 실제 `mmc extcsd read` 출력에서 따왔다. `tests/test_wifi_devinfo.py` 에는 서비스가 잠금을 쥔 채 판정하는지 보는 시험을 더했다.
- **양산 PC 레코드 발급 도구**(#481 PR-4, SemVer patch): 새 `scripts/factory/devinfo_issue.py`(패키지 밖, Windows·Linux)가 장치 하나에 서명 레코드를 발급한다. 입력값을 값 규칙과 레코드 형식으로 검사한다. 시리얼·날짜 등에는 기본값이 없다. 개인키의 공개키로 장치가 믿는 key_id 를 찾는다. 이어서 SSH 로 세 번 연결한다. 기록 도구 `uid` 로 UID 를 받아 서명하고, 레코드를 표준입력으로 `write` 에 보낸다. 마지막으로 고정 대조 스크립트로 `device_info.json` 과 opcd GetDeviceInfo 응답을 레코드 값과 대조한다. 원격 명령은 고정 문자열뿐이고 입력값은 서명된 레코드로만 보낸다. 호스트 키는 실행마다 임시 known_hosts 에 받는다. opcd 가 꺼져 있으면(`inactive`·`failed`) 대조하는 동안만 띄우고, 예외나 SSH 단절 시그널에도 다시 멈춘다. 멈춘 뒤에는 opcd 가 만드는 알려진 잔여물 세 개(`temp`, 고객 `iplist.txt` 와 그 기록 `iplist.user.last`) 가운데 전에 없던 것만 지우고, 그 밖의 새 파일(`iplist.txt.rejected` 등)은 남겨 로그로 보여 준다. CSV 원장(`--ledger`)은 덧붙이기만 하고, 장치에 쓰기 전에 `signed` 행부터 적는다. 같은 시리얼·UID·값으로 다시 실행하면 이어서 처리하고, 이미 쓴 시리얼이나 UID 로 다른 레코드를 만들거나 대체된 옛 레코드로 되돌리려면 `--reissue --reason` 이 필요하다. 다른 프로그램(Excel 등)이 저장해 열이나 내용이 바뀐 원장은 연결 전에 거부하고, 빈 시리얼·앞뒤 공백도 거부한다. 원장 검사는 잠금을 잡은 직후, 장치에 연결하기 전에 한다. 장치가 돌려준 `result`·`previous` 는 기록 도구의 형식일 때만 원장에 그대로 적고, 그 밖은 `invalid` 로 적는다. 호스트 키는 실행마다 새로 받으므로 격리된 유선 구간에서 발급한다는 전제를 문서에 적었다. 출하 공개키 목록은 Windows 에서도 import 할 수 있도록 `devinfo_record.py` 로 옮겼다. 장치의 `wifi_devinfo.py` 는 같은 목록을 가리킨다. CLI, 원장 열, 종료 코드, Windows 사용법은 형식 문서의 "양산 발급 도구" 절에 있다.
- **테스트**: `scripts/factory/test_devinfo_issue.py` 가 가짜 ssh 실행기로 순서(연결 3번, 쓰기 전 `signed` 행), 원격 명령에 입력값이 섞이지 않는지, ssh 인자, 값 규칙 위반의 사전 거부, 키(짝 없음·암호·key_id), 원장(이어서 하기·재발급·잠금·쓰기 실패), 장치 거부·ssh 실패, 대조 불일치를 확인한다. `fcntl` 없이(Windows 처럼) import 되는지도 본다. source 게이트가 이 스위트를 실행하고, 소스 아카이브 목록에 두 파일을 넣었다.

## 0.8.7 (2026-11-13)

> SemVer **patch** — imx93 무선 스택(드라이버 552.p22, 88W9098 FW 17.92.1.p149.159, wpa_supplicant)을 올리고 0.8.6 이후 수정(#456~#482)을 묶는다.

**업그레이드 때 달라지는 것**
- `wifi log reset`이 전체 초기화로 바뀐다(#462). 회전본·압축본, journald 날짜별 스냅샷, `err/` 파일까지 지운다. 종전처럼 현재 파일만 비우려면 `wifi log clear today`를 쓴다.
- 패키지가 싣던 `/etc/rsyslog.d/10-udp-out.conf`(전송 줄이 모두 주석)가 빠지고 업그레이드 때 지워진다(#482). wpa.log 원격 전송은 FTP `quote wconfig`의 `LOG_FUNC`·`LOG_SERVER`로 켜며, UDP라 서버나 무선 경로가 끊긴 동안의 줄은 사라진다.
- postinst가 업그레이드·재설치 때 시간대를 `Asia/Seoul`로 덮어쓰지 않는다(#464). 최초 설치와 공장 초기화만 `Asia/Seoul`로 둔다.
- **설치 뒤에는 재부팅한다.** 드라이버·FW·wpa_supplicant는 설치 때 파일만 바뀌고, 실행 중인 것은 그대로다. 재부팅하면 칩이 리셋되어 새 FW를 내려받는다. 재부팅 대신 `wifi_init`만 재시작하면 새 드라이버(552.p22)가 아직 돌고 있는 이전 FW(p149.115)에 붙는다. 그러면 FW 초기화에 실패하고(`Firmware Init Failed`, mlan0 없음), `wifi_checker`의 재부팅 정책이 약 1분 뒤 재부팅해 복구한다(보드 실측). 적용은 `/sys/module/moal/srcversion`이 `346707AE542F054C95411FA`이고 `mlanutl mlan0 version`이 `17.92.1.p149.159`를 보이는지로 확인한다.

- **imx93 드라이버 552.p22**(wlan-driver-v2 `21427ad`, SemVer patch): `mlan_imx93.ko`·`moal_imx93.ko`를 543.p18에서 552.p22로 올린다. wlan-driver-v2 PR #122(NXP 552.p22 갱신과 심사 결함 수정)와 #124(수신·TDLS 속도 단위, HE GI·CFP 전력표 응답 수정)가 머지된 `origin/ported` 커밋이다. srcversion은 mlan `85407268EE457EA142491CC`, moal `346707AE542F054C95411FA`이다. `DRIVER_MANIFEST.md`·`DRIVER_COMPONENTS.sha256`을 `scripts/gen_driver_manifest.sh --write`로 다시 만들었다. 출처는 GitHub 정본에서 받은 21427ad 클린 재빌드이고, 재빌드한 두 모듈은 싣는 파일과 바이트까지 같다. `debug/`의 비스트립 모듈도 같은 빌드로 맞췄다(0.8.6까지는 405.p61 사본이 남아 있었다).
- **`mlanutl_imx93`**: 21427ad의 정본 빌드(`make_for_imx93.sh mlanutl`)로 바꿨다. 0.8.6(220496b1) 대비 소스 변경은 `mlanutl.c`의 세 가지 수정뿐이다: netlink 번호를 읽는 루프가 `fgets` 실패에서 멈추고, 명령 이름을 그 길이만큼만 복사하고, 프레임 헤더 포인터를 버퍼 할당 뒤에 잡는다. 빌드 플래그도 같아 명령 구성은 그대로다.
- **88W9098 FW 17.92.1.p149.159**: NXP imx-firmware `90b39424`의 v1 이미지 셋을 싣는다. `sd9098_wlan_v1.bin`은 p149.115에서, `sduart9098_combo_v1.bin`은 p149.81에서 p149.159로 바뀐다. `uart9098_bt_v1.bin`은 FP26 17.26.1.p149.81에서 FP92 17.92.1.p149.159로 바뀐다. BT가 꺼져 있으면 WLAN 전용 이미지를, 켜져 있으면 combo 이미지를 읽는다(`wifi.sh`). 보드 시험은 WLAN 전용 경로만 했고 combo·UART BT 이미지는 하지 않았다. 동봉 라이선스는 같은 커밋의 `LICENSE.txt`(v64.2, Vector 소프트웨어 조항 추가)이고 `SCR-imx-firmware.txt`는 그대로다. `firmware-source.json`은 세 이미지의 출처·Git blob·크기·SHA-256·버전을 적는다. 릴리스 게이트의 FW·라이선스·출처 문서 해시 고정값을 맞췄다.
- **wpa_supplicant·wpa_cli(imx93)**: jhw7500/wpa-supplicant `f24b0fc`(v2.12 기반)로 다시 빌드한 바이너리로 바꿨다. 보드 시험한 빌드와 비교하면 적재 섹션은 build-id만 다르다. `wpa_cli`는 0.8.6과도 build-id만 다르다.
- **보드 시험**(i.MX93 보드 1, 0.8.6 공식 deb에서 0.8.7 공식 deb로 업그레이드한 뒤 재부팅): 실행 중인 드라이버·FW·wpa_supplicant가 새 것인지 확인했다. 연결·재연결, 로거, radio.log, antcfgnss 검증, rate_adapt, mcstiercfg, txpwrlimit hostcmd 읽기, netmon(552 형식), FTP `quote wconfig`, `ftp_quote_verify` 31/31을 시험했다. 같은 deb를 다시 설치해도 설정 6항목(시간대 포함)이 그대로였다. combo·UART BT 이미지와 i.MX8은 시험하지 않았다.

- **`rate_adapt.interval_ms` 범위**(#461, SemVer patch): `wifi_fw_validate_rate_config`와 `wifi <iface> rate`가 SR 모드(`mode: 1`)의 `interval_ms`를 드라이버가 받는 100~655350 ms(10 ms 배수)로 검증한다. 펌웨어 주기는 10 ms 단위이고 moal `rate_adapt_cfg`는 SR 모드에서 10 미만·0xffff 초과를 거부하는데, 종전 검증은 양수·10 배수만 봐서 `10` 같은 값이 저장·부팅 검증을 통과했고 SET 거부로 임계값까지 섹션 전체가 FW 기본값으로 남았다. 이제 `wifi <iface> rate`는 설정을 바꾸지 않고 허용 범위를 알리며 실패한다. legacy(`mode: 0`)는 드라이버가 임계값·주기를 검사하지도 쓰지도 않으므로 종전 규칙(양수·10 ms 배수)을 그대로 둔다. SR 모드에 이미 범위 밖 값이 저장된 장치는 업그레이드 뒤에도 값이 남지만(postinst `json_merge`는 기존 값을 보존), 부팅 검증이 `invalid/partial rate_adapt section; skip entire section`을 남기고 섹션을 건너뛰어 원인이 로그에 드러난다. 스키마(`minimum: 100`, `maximum: 655350` — SR 기준의 UI 안내로 두 모드에 같이 걸린다), 가이드, Web UI 인계 문서, 템플릿 주석을 고쳤다.
- **테스트**: `wifi_fw_config_test.sh`에 SR 경계값 시험(10·90·655360 거부, 100·655350 허용), legacy 시험(10·90·655360 허용, 0·105 거부, 주기 10 ms 섹션의 부팅 SET), `wifi mlan0 rate 1 40 65 10` 거부와 `wifi mlan0 rate 0 40 65 10` 저장을 실제로 실행하는 시험을 추가했다.
- **끈 PartOf 유닛 정지**(#458, SemVer patch): `wifi_init` 시작 경로에서 `wifi_apply_enabled.sh`가 끄는 값인 `PartOf=wifi_init` 유닛(`wifi_mgmt_log.timer`, `wifi_thermal_state.timer`, `wifi_ping_monitor`, `wifi_logger@`(eth0·mlanN), `wifi_checker@`, `wifi_event@`, `wifi_arping@`)을 disable 뒤 stop한다. 이 유닛들은 `wifi_init` 재시작에 함께 재시작되는데 disable은 그 job을 취소하지 못해, `net_rx`를 0으로 바꾸고 `wifi_init`을 재시작해도 `wifi_mgmt_log.timer`가 `disabled`/`active`로 남아 10초마다 빈 flush를 했다(`After=wifi_init`인 `wifi_ping_monitor`도 같았다). stop은 대기 job을 취소하고 inactive 유닛에는 무비용이다(MFG 경로·owner 유닛과 같은 방식). stop은 `wifi_init.service`의 `Environment=WIFI_APPLY_STOP_PARTOF=1`로만 켜지고, 같은 스크립트를 부르는 로거 CLI(`wifi <scope> log enable|disable`)·postinst·공장초기화·종료 동기화는 종전처럼 enable 상태만 바꾼다(로거 CLI의 "즉시 start/stop하지 않음" 계약 유지). `wpa_supplicant@`·`wifi_bridge@`도 `PartOf=wifi_init`이지만 disable만 한다 — `wifi_init.sh`가 모듈 재적재 전에 supplicant를 직접 stop하고, bridge는 BindsTo 한 netdev와 함께 내려간다. `wlan_fw_watch`·`snmpd`·`opcd`는 PartOf가 아니다. stop 실패는 err 로그와 실패 목록에 남고, strict 모드에서만 실패로 끝난다.
- **테스트**: `tests/test_apply_enabled_partof_stop.py`가 가짜 `systemctl`로 스크립트를 실행해 네 가지를 확인한다. opt-in이 있으면 출하 유닛 파일의 `PartOf=wifi_init.service`로 고른 계열이 끄는 값일 때 전부 stop된다(예외 `wpa_supplicant@`·`wifi_bridge@`). opt-in이 없으면 아무것도 stop되지 않는다. 실제 로거 CLI가 실제 스크립트로 정책을 바꿔도 로거를 stop하지 않는다. opt-in을 켜는 것은 `wifi_init.service`뿐이다. `test_wifi_logger_control.py`의 eth0 매핑 문자열을 `apply_partof`로 맞췄다.
- **가이드 net_rx 절 정정**(#457, 문서만): flush 유닛을 `wifi_mgmt_log.timer`, 출력 파일을 `/var/log/cantops/mgmt/mlanX/mgmt.log`로 고쳤다(종전의 `mgmt-log-flush.timer`·`gmgmt.log`는 실제 유닛·파일이 아니다). 블록 매핑에 `.global.BUS_TYPE`에 따른 SDIO 블록 `SD9098_N`을 더했고, 0 값은 정상 모드에서 `net_rx=0`으로 기록되며 MFG 프로파일에서만 키가 지워진다고 고쳤다. `tests/test_guide_net_rx_section.py`가 세 문장을 유닛·스크립트 원문과 대조한다.

- **wifi-sniff netmon 밴드 형식**(#456, SemVer patch): `wifi-capture.sh`와 `wifi-logger.sh`가 로드된 moal 버전(`/sys/module/moal/version`)으로 netmon 밴드 형식을 정한다. 505.*(i.MX8)에는 종전 비트맵을 그대로 넘기고, 543.*·552.*(i.MX93)에는 2.4GHz → `0`, 5GHz → `1`로 바꿔 넘긴다(552.p22는 i.MX93 보드 실측으로 같은 형식임을 확인했다). 543.p18 드라이버는 `0`·`1`·`2` 밖의 밴드를 `-EINVAL`로 거부해, 종전에는 i.MX93에서 자동 감지(`20`·`11`)와 도움말 예시(`-b AN` 등)가 `netmon 활성화 실패`로 끝났다. 표에 없는 버전이거나 버전을 읽지 못하면 STA 연결을 끊기 전에 멈추고 `NETMON_BAND_MODE=bitmap|enum`(환경변수, 버전 표보다 우선, `-H` 원격 실행에도 전달)을 안내한다. `-b`의 이름·숫자는 계속 옛 비트맵 뜻이고(i.MX93에서 `-b 1`은 B=2.4GHz), 0/1로 바꿀 수 없는 값(2.4·5GHz 혼합, 0)은 연결을 끊기 전에 거부한다. netmon 활성화 실패 메시지는 실제로 넘긴 `mlanutl` 인자를 출력한다. 도움말과 `wifi-sniff/README.md`의 밴드 설명을 고쳤다.
- **테스트**: `tests/test_wifi_sniff_netmon_band.py`가 두 계열의 밴드 검사를 흉내 내는 가짜 `mlanutl`로 두 스크립트를 실행해 넘긴 밴드·채널·대역폭을 고정한다. 자동 감지, 이름·숫자 변환, 505 비트맵 유지, 모르는 버전·버전 없음·잘못된 `NETMON_BAND_MODE`에서 연결 해제 전 중단, 변환 불가 값 거부, 실패 메시지의 인자, `-H` 전달, 도움말·README 예시를 두 계열에서 실행하는 경우를 다룬다.

- **wpa.log 연결 단계 줄**(#459, SemVer patch): rsyslog의 `wpa.log` 필터에 `SME:`·`Associated with`·`timed out`을 더했다. 이제 인증 시도(`SME: Trying to authenticate with`)와 응답(`SME: Authentication response`), 연결(`Associated with`), 시간 초과 세 종류(인증 무응답 `SME: Authentication timed out`, 연결 응답 미수신 `SME: Association timed out`, EAPOL 미완료 `Authentication with … timed out.`)가 남는다. 종전에는 세 실패가 모두 `CTRL-EVENT-DISCONNECTED reason=3 locally_generated=1`로만 남아 서로도, 사용자의 연결 해제와도 구분되지 않았다. wpa_supplicant는 `-d`로 실행되므로(`wpa_supplicant@.service`) MSG_DEBUG인 시간 초과 줄도 출력 대상이고, 필터가 이 줄들을 버리고 있었다. 인터페이스 접두(`mlan0:`)가 없는 SME hexdump 줄은 종전처럼 남지 않는다. `rlogf` 별칭이 아무도 쓰지 않는 `$WPADIR0/mgmt.log`를 따라가던 것을 다른 `rlog` 별칭과 같은 `wpa.log`로 고쳤다. 두 파일은 업그레이드 때 덮어쓰인다(postinst가 `rsyslog.conf`를 `/etc`로 복사하고 rsyslog를 재시작한다).
- **테스트**: `tests/test_wpa_log_filter.py`가 운영 `rsyslog.conf`의 wpa_supplicant 블록과 `myformat` 템플릿을 그대로 잘라 실제 rsyslogd에 먹인다. 출하 wpa_supplicant 문구로 만든 줄이 인터페이스별 `wpa.log`에 남는지, hexdump와 키워드 없는 디버그 줄은 어디에도 남지 않는지, 종전 줄과 줄 형식이 그대로인지 확인한다. 그 `wpa.log`를 실제 `rlogt`·`rlogh`·`rlogg` 별칭으로 읽고, `rlogf`는 `tail -f`를 한 번 읽는 대역으로 바꿔 `wpa.log`를 읽는지 확인한다. rsyslogd가 없으면 시험은 건너뛰지 않고 실패하며, Source Gate는 설치 단계에서 rsyslog를 설치한다. Ubuntu 24.04 rsyslog의 AppArmor 프로파일은 `/usr/sbin/rsyslogd` 경로에 붙어 /tmp 하네스 설정 읽기를 막으므로, 시험은 같은 바이너리를 임시 디렉터리에 복사해 실행한다.
- **radio.log(local4)**(#459, SemVer patch): 링크 로거(`wifi_logger_link.py`)가 `radio_log_interval_sec`(기본 5초, 0=끔)마다 인터페이스별로 syslog local4에 한 줄을 쓰고, rsyslog가 이를 `/var/log/cantops/radio.log`로 보낸다. 줄은 `mlan0 bssid=… ch=36 bw=80 bcn=+50 miss=+0 cu=13%` 꼴이다. bcn·miss는 직전 줄 이후 드라이버 로그(`/proc/mwlan/…/log`)의 `beaconReceivedCount`·`beaconMissedCount` 증가분이고, cu는 운용 채널 survey의 Δbusy/Δactive다. cu는 opcd(#192)와 같은 규칙으로만 낸다: busy·active·단조 시각이 모두 늘고 |Δactive − Δmono| ≤ 500 ms일 때만 계산하며, busy가 active 이상이면 100%로 둔다. 재연결·로밍(bssid·채널 변경, connected time 감소, survey 누적값 감소)이 구간에 끼면 세 값 모두, 카운터 하나가 줄면 그 값만 `-`로 쓰고, 다음 줄은 새 기준에서 센다. 연결이 끊긴 동안은 쓰지 않는다. 종전에는 비콘 카운터와 survey가 `link.json`에 현재값으로만 있어, 실패가 몰린 시각의 비콘 누락이나 채널 혼잡을 사후에 볼 수 없었다. 태그는 `RADIO`다 — `wifi_`로 시작하는 태그는 `rsyslog.conf`의 `^wifi_` 규칙이 `logger.log`로 보내고 멈춘다. `rsyslog.conf`에 `local4.*` 선택자를 더하고 `sys.log` 제외 목록에 `local4.none`을 넣었으며, logrotate 목록에 `radio.log`를 더했다. 새 설정 키 `mlanN.logger.radio_log_interval_sec`(정수 0 이상, 로거 재시작 때 적용)는 템플릿·스키마·Web UI 인계 문서·가이드에 넣었고, 기존 설치에는 postinst `json_merge`가 기본값 5를 보충한다(운영자 값 유지). eth0 로거는 radio 줄을 쓰지 않는다.
- **테스트**: `logger/tests/test_link_radio_log.py`가 `RadioLog`를 고정한다. 대상은 증가분·주기·0(끔), 카운터 감소, 재연결 4종(로밍, 채널 변경, connected time 감소, survey 재시작), opcd 사용률 규칙(시계 어긋남, 100% 포화), 끊김 뒤 새 기준, 설정 해석이다. 실제 syslog 데이터그램(`<166>RADIO …`)과 `main()` 연결(1초 주기 10회: 5초에 한 줄, 끊김 뒤 새 기준)은 실행해서 확인한다. `scripts/tests/test_rsyslog_radio_log.py`는 운영 `rsyslog.conf`의 선택자를 실제 rsyslogd에 먹여, radio 줄이 `radio.log`에만 남고 local0·user·`wifi_` 태그의 기존 경로는 그대로인지 본다. `test_defaults_template_consistency.py`는 코드 기본값을 템플릿 값과 대조한다.

- **wifi log dump today·clear·reset**(#462, SemVer patch): 대상 로그를 `logrotate.rsyslog`의 `/var/log/cantops/` 항목(글롭 포함, AP별 MAC 로그 포함)과 전역 `ping.log`로 정하고, `dump today`·`clear`·`reset`이 실행 때 그 설정에서 읽은 목록 하나를 쓴다. 종전 `wifi log reset`의 손 목록에 빠져 있던 `radio.log`와 AP별 MAC 로그도 이제 대상이다. `wifi log dump today`는 현재 파일, 이름 날짜가 오늘 이후이거나 오늘도 기록된 회전본(평문·`.gz`), 오늘 journald 스냅샷에서 줄 머리 날짜가 오늘인 레코드만 골라 상대 경로 그대로 현재 디렉터리의 `cantops_log_today_<시각>.tar.gz`에 담는다(`dump`·`dump all`은 종전과 같다). `wifi log clear [today|all]`을 새로 두었다. `today`(기본)는 대상의 현재 파일을 비우고 rsyslog를 HUP하며, `all`은 회전본·압축본도 지운다. **`wifi log reset`의 뜻이 바뀐다**: 종전의 현재 파일 truncate가 아니라, `clear all`에 journald 날짜별 스냅샷(스냅샷과 같은 잠금 아래) 삭제와 `err/` 파일 삭제를 더한 전체 초기화다. 상태 파일(`json/`, `base_mac`, `.fake-hwclock.data`, `backup/`)과 journald 커서(`.cursor`, `.cursor.bak`)는 남긴다. 종전 범위가 필요하면 `wifi log clear today`를 쓴다. `logctl clean`은 `wifi log clear today`로 위임하고, iface 명령 `wifi <if> log reset`은 그대로다.
- **테스트**: `tests/test_wifi_log_scope.py`가 가짜 로그 트리와 고정 날짜(`date` 스텁, `TZ=UTC`)로 wifi.sh를 실행한다. 출하 `logrotate.rsyslog`를 시험 쪽 파서로 읽은 대상 집합과 `clear today`가 비운 파일 집합이 같은지, 설정에 경로를 더하면 자동으로 대상이 되는지, `clear all`·`reset`이 지우는 것과 남기는 것, journald 잠금 대기, 설정을 못 읽으면 아무것도 건드리지 않는지, `dump`·`dump all`의 목록 보존, `dump today`의 레코드·경로·회전본 선택, rsyslog의 파일 대상이 모두 logrotate 대상인지를 고정한다. `test_wifi_logger_control.py`의 `logctl clean` 기대값을 `log clear today`로 바꿨다.

- **pcap-analyzer 연결·4-way 판정**(#460, SemVer patch): 새 섹션 "13. 연결·4-way 판정"이 AP→STA (재)연결 응답마다 상태 코드, 같은 응답의 AP 재전송(Retry=1) 수, 바로 다음 번호 프레임으로 본 STA ACK 수(번호가 캡처에 없으면 판정 불가), 응답 뒤 M1~M4 첫 도착 시각을 한 줄로 내고 판정한다(`OK`, `AP_NO_M1`, `STA_NO_M2`, `AP_NO_M3`, `STA_NO_M4`, `ASSOC_REJECTED`, `CAPTURE_END`). 응답은 Retry=0·seq 변화·0.5초 넘는 간격으로 시도를 나눈다(랩 ax AP는 모든 응답을 seq=0으로 보낸다). 판정은 관측된 가장 높은 메시지로 정하고, 그 아래 빠진 메시지는 "캡처 누락"으로 적는다. 간결 모드에는 요약 한 줄이 들어간다. 추출기가 `wlan.fixed.status_code`(16진 → 10진)와 `wlan_rsna_eapol.keydes.msgnr`를 필드 끝에 더 읽는다. 기존 섹션 출력은 그대로다.
- **테스트**: `tools/pcap-analyzer/tests/test_assoc_4way.py`가 시도 묶음(seq=0·Retry=0·간격), 가장 높은 메시지 판정, 다음 시도·10초 창 경계, EAPOL 방향, ACK와 판정 불가, 캡처 끝 보류, 상태 거부를 고정하고, 시험 중에 만든 합성 pcap(linktype 105, 가짜 MAC)을 실제 tshark와 `pcap_analyzer.py --brief`로 돌려 추출부터 요약 줄까지 확인한다. `test_extractor.py`에 새 열 파싱을 더했다. 이 시험 때문에 Source Gate CI가 tshark를 설치한다(릴리스 빌드 호스트도 tshark 필요).

- **FTP `quote wconfig` 1단계**(#464, SemVer patch): 새 핸들러 `wconfig`가 `/home/admin/wconfig.txt`(KEY=VALUE, CONTEC 설정 내보내기의 키 이름)를 `get`(현재 값을 파일로)·`get <KEY>`·`put <KEY>=<VALUE>`(파일만 고침)·`apply`로 다룬다. `apply`는 파일 전체를 먼저 검증하고 하나라도 틀리면 아무것도 바꾸지 않는다. 이번 단계가 적용하는 키는 `NTP_FUNC`·`NTP_SERVER`·`SNMP_FUNC`·`SNMP_TRAP_IPADDR`다(`NTP_SERVER=0.0.0.0`은 `NTP=`만 비운 장치 지정 서버 없음이고, systemd 254는 빈 `FallbackNTP=`를 컴파일 기본 목록으로 채우므로 동기를 끄려면 `NTP_FUNC=disabled`를 쓴다. 트랩 대상은 기존 `:port` 유지). 나머지 대응 키 11개는 `pending`(종료 코드 5), 대응 기능이 없는 10개(#463)는 `unsupported`, 그 밖은 `unknown`으로 결과 파일 `wconfig.result`에 남긴다. 서비스는 `wifi_apply_enabled.sh`(`SYSTEMCTL_FORCE_BUS=1 WIFI_APPLY_STRICT=1`)로 enable 상태를 맞춘 뒤 서비스마다 `systemctl --no-block` 동작 하나(enable이면 start, `NTP_SERVER`가 있으면 timesyncd restart, disable이면 stop)로 넘긴다. 쓰는 파일은 링크를 따라가지 않고 admin 소유로 만들며, 공장 초기화가 두 파일을 지운다. `whelp`와 FTP 문서에 명령을 더했다.
- **테스트**: `tests/test_ftpcmd_wconfig.py`가 가짜 홈·JSON·timesyncd.conf와 가짜 systemctl로 핸들러를 실행해 고정한다. 틀린 값·25개 키의 중복·`KEY=VALUE`가 아닌 줄이면 아무것도 바꾸지 않는 것, 저장 내용과 서비스별 동작 하나(disable은 stop, 서버 변경은 restart), `get` 뒤 `apply`의 무변경과 서비스 재동기화, `0.0.0.0` 해석(`FallbackNTP=` 유지), 서비스 단계 실패 뒤 재적용의 restart, 트랩 포트 유지, 분류별 결과와 종료 코드, BOM·CRLF, `put`의 한 키 교체와 단어 잇기, 링크 미추적과 홈 소유자 이관, 다른 FTP 세션의 임시 파일 보존, 서비스 실패의 `failed`다. `test_ftpcmd_whelp.py`·`test_ftpcmd_start_log.py`의 명령 목록과 `wifi_factory_reset_test.sh`에 wconfig를 더했다.
- **FTP `quote wconfig` 2단계 — 유선 LAN**(#464, SemVer patch): `LAN_MODE`·`LAN_IPADDR`·`LAN_NETMASK`·`LAN_GATEWAY`를 적용한다. `22-eth0.network` `[Network]`의 `DHCP=no`·`Address=<IP>/<prefix>`·`Gateway=`를 한 번에 교체하고(`wifi eth0 ip`·`gt`와 같은 편집 규칙), 새 유닛 `wifi_lan_apply.service`를 `systemctl --no-block restart`로 넘겨 `scheduled`로 보고한다. 유닛은 2초 기다려 FTP 응답이 먼저 나가게 한 뒤 `wifi net apply eth0`과 `wifi_peer_net_reapply.sh`를 실행한다. `LAN_MODE`는 `static`만 받는다(DHCP 미지원). 값이 바뀔 때만 네 값을 합쳐 검증한다(넷마스크 /8~/30, 네트워크·브로드캐스트 주소 제외, 게이트웨이는 같은 서브넷의 다른 주소 또는 `0.0.0.0`). eth0 서브넷이 바뀌면 mlan0의 현재 주소와 정적 `Address=`와 짧은 prefix 기준으로 겹치는지 보고, 겹치면 `invalid`다(opcd ChangeIp와 같은 관리 IP 규칙, `/32` 제외). 유닛을 넘기지 못하면 `22-eth0.network`를 되돌려 `failed`로 남긴다. `get`은 LAN 키를 더해 8개를 쓴다. `wifi_peer_net_reapply.sh`의 호출 경로 주석에 이 유닛을 더했다.
- **테스트**: `tests/test_ftpcmd_wconfig.py`에 LAN 38건을 더했다. eth0 파일에서 읽는 `get`, 같은 값 재적용이 이미 있는 충돌이나 DHCP eth0으로 막히지 않는 것, LAN 유닛을 다른 서비스 동작 뒤 마지막에 넘기는 것, 주소·prefix·게이트웨이 기록과 주석·다른 키 보존, `Gateway=` 삭제와 여분 `Address=` 정리, DHCP 장치의 `LAN_MODE=static` 요구, 키별·합친 값 검증과 거부 사유(DHCP 미지원, 넷마스크 범위), mlan0 겹침(정적·현재·넓은 prefix)과 예외(`/32`, mlan1), 게이트웨이만 바꿀 때 규칙 생략, 유닛 등록 실패의 되돌리기와 재시도, eth0 파일이 없을 때 새로 만들지 않는 것, 유닛 파일 계약(`[Install]` 없음, `StartLimitIntervalSec=0`, 2초 대기, 실행 순서)이다.
- **FTP `quote wconfig` 3단계 — SNMP 트랩 종류별**(#464, SemVer patch): `SNMP_TRAP_WLAN`(무선 링크 up/down 트랩)·`SNMP_TRAP_CHAN`(채널 변경 트랩)을 적용한다. `wifi_init_conf.json`에 종류별 스위치 `snmp.trap.link`·`snmp.trap.channel`(기본 true, 스키마·handoff 행·guide 추가)을 더했고, `wifi_snmp_trap.sh`가 null만 기본값으로 바꾸는 jq로 종류를 거른다(`//`는 false도 덮음). `get`은 `snmp.trap.enabled`와 종류 스위치가 모두 켜졌을 때만 `enabled`를 돌려준다. 하나라도 켜면 세 키를 함께 쓰고(파일에 없는 쪽은 보고된 상태 유지), 둘 다 끄면 `snmp.trap.enabled`만 꺼서 웹 UI가 다시 켤 때 종류 선택이 남는다. 두 키는 enable 동기화(`wifi_apply_enabled.sh`, `wifi_event@`)만 따르고 유닛 동작은 없다. `get`은 10개를 쓴다.
- **테스트**: `tests/test_ftpcmd_wconfig.py`에 트랩 8건(실효값 `get`, 한 종류만 켜기, 둘 다 끄기의 종류 보존, 다시 켤 때 다른 쪽 유지, `get` 재적용 무변경, 잘못된 값, enable 동기화 실패)을, `tests/test_wifi_snmp_trap.py`에 3건(링크 끔, 채널만 끔, 키 없음=켜짐)을 더했다.
- **FTP `quote wconfig` 4단계 — SNMP 문자열**(#464, SemVer patch): `SNMP_COMMUNITY`(조회·트랩 공용)·`SNMP_SYSCONTACT`·`SNMP_SYSLOCATION`·`SNMP_SYSNAME`을 적용한다. 정본은 snmpd가 `snmpd.conf` 뒤에 읽는 `/etc/snmp/snmpd.local.conf`다. 템플릿 `snmpd.conf`의 `rocommunity public  default`를 새 템플릿 `opt/wlan/config/snmp/snmpd.local.conf`로 옮겼다. postinst는 `snmpd.conf`를 덮은 직후, snmpd try-restart 전에 local이 없거나 비면 템플릿을 복사하고 커뮤니티 줄이 없는 기존 local에는 그 줄을 덧붙인다. 공장 초기화는 local을 템플릿으로 되돌린다. `SNMP_COMMUNITY`는 1~32자의 보이는 ASCII(`#`·따옴표·`\` 제외, `-`로 시작하지 않음)이며, `snmp.trap.community`를 먼저 쓰고 `rocommunity` 줄마다 community 단어만 바꾼다(줄이 없으면 `default`로 추가, JSON 저장 실패면 그대로). local과 트랩 커뮤니티가 모두 같을 때만 `unchanged`다. sys*는 UTF-8 255바이트 이하, 제어 문자 없음, `#` 시작 금지이고(한글·따옴표 허용, `ftp put`으로 넣음) 빈 값은 지시어를 지워 기본값으로 돌린다. 파일이 바뀔 때만 `systemctl --no-block try-restart snmpd.service`로 실행 중인 snmpd를 재시작하고(sysUpTime 리셋 방지, 멈춰 있으면 다음 기동 때 읽음), 넘기지 못하면(systemd 연결 실패 포함) local을 되돌려 `failed`로 남긴다. `get`은 14개를 쓰고, 응답 한 줄(인쇄 가능한 ASCII 256바이트)에 실을 수 없는 값의 `get <KEY>`는 코드 2로 끝난다. `pending`은 `TIMEZONE`만 남는다.
- **테스트**: `tests/test_ftpcmd_wconfig.py`에 SNMP 문자열 38건(local 읽기와 파일 없음, 지시어 줄 교체·삭제, 재시작 조건, community 단어만 교체·추가, 트랩 커뮤니티 불일치, JSON 저장 실패, 재시작 실패 되돌림·재시도, systemd 연결 실패, `-` 시작 커뮤니티, 값 검증과 경계, UTF-8 아닌 값, `get <KEY>` 응답 한도)을, 새 `tests/test_snmpd_local_conf.py`에 13건(템플릿 이동, postinst 블록의 순서와 실제 실행, 정의 전 `cpchk` 호출 없음, 공장 초기화 복원)을 더했다.

- **FTP `quote wconfig` 5단계 — 시간대**(#464, SemVer patch): `TIMEZONE`을 적용한다. 값은 CONTEC의 POSIX 표기 `<이름><시차>`이며 정시 시차만 받는다(`-14`~`12`). `KST-9`→`Asia/Seoul`, `JST-9`→`Asia/Tokyo`, `UTC0`→`UTC`, `GMT0`→`Etc/GMT`이고 그 밖은 부호가 같은 `Etc/GMT±N`이다. 분 단위 시차와 일광절약 규칙이 붙은 값, 장치에 zone 파일이 없는 값은 `invalid`다. `timedatectl set-timezone`으로 바꾸며 저장소는 `/etc/localtime` 하나다(JSON 키 없음). `get`은 현재 zone 파일 끝의 POSIX 문자열을 돌려주므로 `get` 파일은 다시 적용해도 `unchanged`다. **postinst는 매 설치마다 `Asia/Seoul`로 덮어쓰던 것을 최초 설치(활성 `wifi_init_conf.json`이 아직 없을 때)에만 하도록 바꿨다.** 업그레이드·재설치는 시간대를 건드리지 않는다. 공장 초기화는 `Asia/Seoul`로 되돌린다. 실행 중인 프로세스는 시작할 때의 시차를 계속 쓴다(보드 실측). 그래서 시간대가 바뀌면 rsyslog를 `--no-block try-restart`해 rsyslog가 찍는 cantops 로그도 새 시차를 따르게 한다. 그 밖의 실행 중 데몬이 직접 쓰는 로그까지 맞추려면 `quote rst`로 재부팅한다. `get`은 15개를 쓰고 `pending` 키는 남지 않는다.

- **fake-hwclock 상태를 UTC로 저장**(#464, SemVer patch): `/var/log/cantops/.fake-hwclock.data`를 `YYYY-MM-DD HH:MM:SS UTC`로 적는다. 예전처럼 현지 문자열로 적으면, 시간대를 서쪽으로 바꿨을 때 그 값이 시차만큼 미래로 읽힌다. 그러면 NTP가 없는 장치에서는 save가 갱신을 멈추고, 다음 부팅의 load가 시계를 그만큼 앞으로 맞춘다. 읽는 쪽은 예전 현지 문자열도 그대로 읽으므로, 업그레이드한 장치는 다음 save부터 UTC로 이어 쓴다.

- **기본 cal 데이터·txpwrlimit 출력 테이블 갱신**(#480, SemVer patch): `usr/lib/firmware/cts/WlanCalData_ext_RD.conf`와 `usr/lib/firmware/cts/txpwrlimit_cfg_9098.conf`를 담당자가 준 새 기준값으로 바꿨다. 공장 초기화가 `opt/wlan/config/wlan/txpwrlimit_cfg_9098.conf`를 펌웨어 위치로 복사하므로 `opt/wlan/config/wlan/`의 두 사본도 같은 값으로 맞췄다. txpwrlimit은 기존대로 LF 줄 끝을 유지한다. 보드에서 txpwrlimit hostcmd 적용은 배치 릴리스 보드 시험에서 확인한다.

- **FTP `quote wconfig` — wpa.log 원격 syslog**(#482, SemVer patch): `LOG_FUNC`·`LOG_SERVER`를 적용한다(#463에서 분리). `LOG_FUNC=enabled`이고 서버가 `0.0.0.0`이 아니면 wpa.log에 쓰는 `mlan0:`·`mlan1:` 줄을 그 서버의 UDP 514번으로 보낸다(형식은 rsyslog 전송 기본값 RFC 3164). `rsyslog.conf`의 wpa.log 블록이 `stop` 전에 `include(file="/etc/rsyslog.d/wpa-remote.inc" mode="optional")`를 부르고, 이 파일은 wconfig만 쓴다(`# LOG_FUNC=`·`# LOG_SERVER=` 주석 + 보낼 때만 `omfwd` 한 줄). 전송은 자체 큐(1000줄, 가득 차면 버림)를 써서 전송 경로가 막혀도 장치 로그 기록을 멈추지 않는다. 파일이 없으면 보내지 않는다. 패키지는 이 파일을 싣지 않아 업그레이드가 값을 바꾸지 않고, 공장 초기화는 파일을 지운다. **패키지가 싣던 `/etc/rsyslog.d/10-udp-out.conf`(전송 줄이 모두 주석)는 빠지며 업그레이드 때 지워진다.** 값이 바뀔 때만 rsyslog를 `try-restart`하고, `TIMEZONE`과 함께 바뀌어도 한 번만 넘긴다. 넘기지 못하면 파일을 되돌려 `failed`로 남긴다. UDP라 서버나 무선 경로가 끊긴 동안의 줄은 사라진다. `get`은 17개를 쓴다.

- **로거 경고 9곳이 원문을 남긴다**(#470, SemVer patch): `sUTILS.Logger`에 없는 레벨 이름 `'warning'`으로 기록하던 9곳을 `'warn'`으로 바꿨다. 대상은 `wifi_logger_link.py`(radio 줄 기록을 오류로 끌 때, radio 줄 출력기를 만들지 못했을 때, 잠금 파일 열기 실패, 중복 실행), `wifi_logger_scan.py`·`wifi_logger_stat.py`(잠금 파일 열기 실패, 중복 실행), `wired_mac_ip_get.py`(`.network` 주소 파싱 실패)다. 지금까지는 로그에 `Unknown logging level: warning`만 err로 남고 원문은 버려졌다. 기록 뒤의 동작(종료·폴백)은 그대로다.
- **테스트**: `logger/tests/test_logger_levels.py`가 패키지 Python 소스(테스트 제외)의 `.message(<문자열 레벨>, …)` 호출을 AST로 모아 레벨이 모두 `Logger.levels`에 있는지 검사하고, 실제 `Logger`로 `'warn'` 원문이 WARNING으로 기록되는지 확인한다.

- **pcap-analyzer 연결·4-way 판정 — 캡처 끝·쌍 키**(#474, SemVer patch): 창(10초)이 다 들어왔는지를 필터를 통과한 마지막 프레임 대신, 캡처 파일 헤더에서 읽은 캡처 끝 시각으로 판단한다. `--end`가 있으면 그 시각(미포함)을 넘지 않는다. 그래서 `--mac`·`--sta`를 써도 캡처가 창을 덮으면 마지막 시도가 `CAPTURE_END` 대신 판정된다. 캡처 끝은 tshark를 다시 돌리지 않고 새 `capture_bounds.py`가 classic pcap·pcapng 레코드 헤더만 읽어 파일 순서상 마지막 패킷 시각으로 얻는다. 일반 파일이 아니거나(파이프·표준 입력) 읽지 못하면(gzip, 잘린 파일, `if_tsoffset` 등) 예전 동작으로 돌아간다. M1~M4는 쌍(pairwise) 키 EAPOL-Key만 센다. 그룹 키 메시지(Group Message 1·2)는 tshark가 1·2를 매겨도 키 종류(`wlan_rsna_eapol.keydes.key_info.key_type`, 보드 4.0.10은 `1`/`0`, 4.4는 `True`/`False`)로 뺀다.
- **테스트**: `tools/pcap-analyzer/tests/test_assoc_4way.py`가 classic pcap(µs·ns, LE·BE)·pcapng(tsresol, 통계 블록, 섹션 두 개)의 캡처 끝과 읽지 못하는 경우, 실제 tshark의 마지막 프레임 시각과의 일치, `--end` 해석·경계(배타), `--sta` 필터와 `--end`를 준 CLI 판정, 그룹 키 메시지 제외, 두 키 종류 표기, 파이프 입력·FIFO, 시계가 뒤로 간 캡처를 확인한다.

## 0.8.6 (2026-11-03)

> SemVer **patch** — `wifi_init.sh`가 `wbridge.mac_clone_require_peer: false`를 무시하고 항상 `true`로 읽던 결함을 고친다(#452).

- **`wbridge.mac_clone_require_peer`**: jq의 `//`가 `false`도 대체하는 탓에 `(.k // true)`로 읽던 값이 항상 `true`였다. `== false` 명시 비교로 바꿔 운영자가 쓴 `false`가 반영된다. 누락·null·true는 종전대로 `true`(기본)다. 영향은 `mac_mode=dynamic`이면서 이 키를 `false`로 바꾼 설치뿐이고, 기본 템플릿(`true`)에서는 동작이 같다. 이제 `false`이면 유선 peer도 base MAC(`mac.<bridge_iface>.base`)도 없는 부팅에서 `.link`의 직전 클론 MAC을 지우지 않아 다음 부팅에 재적용되고, `systemctl restart wifi_init` 때 `/tmp/eth0_client_mac`도 지우지 않는다. base가 있으면 peer 없는 부팅에서 `true`·`false` 모두 base를 기록한다(`resolve_mac` 폴백, `docs/wifi_init_conf_guide.md` 3절).
- **테스트**: `test_wifi_init_mac.py`에 `wifi_init.sh` 설정 읽기 블록을 실제 jq로 실행하는 하네스와 false·기본값 테스트를 추가했다.

## 0.8.5 (2026-11-03)

> SemVer **patch** — `wifi_init_conf.json`에 `wbridge.moal.loop_guard` 키를 두어 moal 루프 가드(`bridge_loop_guard`, 0.8.4부터 기본 on)를 재부팅·`wifi_init` 재시작 뒤에도 유지되게 끌 수 있다(#448). `apply_iface_radio_defaults`의 `mlanutl reassoctrl 1` 호출은 host MLME=1에서 영향이 없는 설정이라 제거한다.

- **`wbridge.moal.loop_guard`(string `"0"`|`"1"`|`""`, 기본 `""`)**: 기존 `local_hairpin`·`roam_announce`와 같은 형식이다. 빈값이면 insmod 인자를 넘기지 않아 드라이버 기본(1=on)이고 0.8.4와 동작이 같다. `"0"`을 쓰면 `wifi_init.sh`가 moal insmod 인자 `bridge_loop_guard=0`을 붙이므로 sysfs 토글과 달리 재부팅·`wifi_init` 재시작(`wlan_fw_watch` 복구 포함) 뒤에도 꺼진 채 유지된다. 로드 대상 `.ko`가 `bridge_loop_guard` param을 선언한 경우에만 전달하는 parmtype 게이트(기존 `tr '\000' '\n' | grep -F` 방식)를 거치므로 param이 없는 모듈(imx8 505.p14, 0.8.3 imx93)에서는 인자를 생략하고 `lacks bridge_loop_guard param; skip` 경고만 남긴다. 템플릿·`docs/wifi_init_conf.schema.json`·`docs/wifi_init_conf_webui_handoff.md`·`docs/wifi_init_conf_guide.md`에 같은 키를 추가했고, 기존 설치에는 postinst `json_merge`가 빈값으로 주입한다. 0.8.4 CHANGELOG의 "영속 해제는 0.8.3 다운그레이드뿐"은 이 키로 대체된다.
- **테스트**: `test_wifi_init_mac.py`에 moal_args 하네스의 `loop_guard` 인자와 가짜 `.ko`의 param 선언 여부를 넣어 세 경우(param 있는 모듈에 `"0"` → `bridge_loop_guard=0` 전달, param 없는 모듈 → 생략 + 경고, 빈값 → 미전달)를 고정한다.
- **`wifi_init.sh` `apply_iface_radio_defaults`**: `mlanutl reassoctrl 1`과 그 앞의 `sleep 0.2`를 제거하고 로그 문구를 정리한다. 드라이버는 host MLME(`host_mlme=1`)로 동작하므로 펌웨어 reassoc 제어 값은 효과가 없다.

## 0.8.4 (2026-11-02)

> SemVer **patch** — imx93 moal 드라이버를 wlan-driver-v2 522f9ed → 220496b1로 올려 브리지 루프 가드 `bridge_loop_guard`(wlan-driver-v2 #117, PR #118)를 싣는다. 브리지 보드 두 대의 eth0가 같은 유선 세그먼트에 있고 두 STA가 같은 ESS에 붙을 때 생기는 유니캐스트 순환(AP가 멀티캐스트를 STA별 유니캐스트로 바꿔 보내 한쪽의 w2p와 다른 쪽의 p2w 사이를 돈다)을 드라이버가 끊는다.

- **moal_imx93.ko(543.p18, srcversion 69D92F25… → B3E3FC43…)**: 방향(w2p·p2w)별 중복 억제. L2 유니캐스트의 앞 128 B + 프레임 길이를 해시해 첫 관측부터 고정 50 ms 창 안에 같은 키가 세 번째로 오면 버린다. 그룹 주소(브로드캐스트·멀티캐스트)는 판정하지 않고, 24비트 tick 리산을 막기 위해 2^23 tick마다 테이블을 비운다. 모듈 파라미터 `bridge_loop_guard`(기본 1, `/sys/module/moal/parameters/bridge_loop_guard`로 런타임 토글)와 `/sys/kernel/moal_bridge/stats`의 `loop on= w2p_dup= w2p_drop= p2w_dup= p2w_drop=` 줄이 추가된다. 패키지에 실린 바이트는 보드 1에서 두 보드 재현(guard를 한쪽만 켜도 수 초 안에 고리 소멸, 재형성 없음)과 1:1 클론 경로 부하 시험(가드 폐기는 TCP 연결 종료 때의 동일 RST 폭주 억제 외 0, UDP·ping 폐기 0, 처리량·지연은 guard=0과 같은 범위)을 통과한 모듈 그대로다.
- **DRIVER_MANIFEST.md · DRIVER_COMPONENTS.sha256**: 소스 commit 220496b1, `moal_imx93.ko` 잠금 해시를 `scripts/gen_driver_manifest.sh --write`로 갱신(220496b1 클린 재빌드와 version/srcversion/vermagic, `mlanutl_imx93` 정규화 ELF 대조). `mlan_imx93.ko`·`mlanutl_imx93`·펌웨어·imx8 모듈은 바뀌지 않는다.
- **한계(wlan-driver-v2 `docs/moal-bridge-loop-guard.md` §4)**: 앞 128 B와 길이가 같은 유니캐스트를 25 ms 미만 주기로 계속 보내는 스트림은 50 ms 창마다 2개만 통과한다(산업용 주기 트래픽 표본은 아직 없음). 재귀 간격 25 ms를 넘는 고리와 그룹 주소 고리는 끊지 못한다. 문제가 보이면 `/sys/module/moal/parameters/bridge_loop_guard`에 0을 써서 즉시 끌 수 있지만 이 토글은 **런타임 전용**이다. wifi_init은 재시작(`Restart=on-failure`, `wlan_fw_watch.sh`의 복구 재시작 포함)과 재부팅마다 moal을 다시 insmod하고 이 노브는 `wifi_init_conf.json`·moal 인자 생성기에 없어 기본값 1로 돌아온다. 영속적으로 끄는 수단은 현재 0.8.3으로 내리는 것뿐이며, `bridge_local_hairpin`처럼 `wifi_init_conf.json` 키로 insmod 인자에 싣는 일은 후속 이슈로 다룬다.
- **업그레이드**: 모듈 파일은 설치 때 바뀌지만 실행 중인 드라이버는 wifi_init 재시작 또는 재부팅 뒤에 바뀐다. `/sys/module/moal/srcversion`이 `B3E3FC437B1ACCCF3F3CBCF`인지로 확인한다.

## 0.8.3 (2026-11-01)

> SemVer **patch** — OPCd를 wlan-opc 6b84326 → a1809392로 올려 SetRadioConfig에 트랜잭션 표식 `radio.txn`을 둔다(wlan-opc#178, PR #214). 공장초기화가 지우는 OPC 저장값 목록에 `radio.txn`을 추가한다.

- **OPCd(wlan-opc 6b84326 → a1809392, PR #214 / #178)**: SetRadioConfig는 wlan-package 헬퍼 `opc_wlan_apply.sh`가 새 wpa_supplicant conf를 durable하게 쓴 뒤에야 `radio.conf`를 저장하므로, 그 사이에 전원이 끊기면 conf는 새 설정·`radio.conf`는 옛 설정으로 갈라지고 다음 부팅이 옛 설정을 committed로 읽어 구 설정 재전송이 apply 없이 OK로 끝났다(2026-11-01 공식 0.8.2 보드에서 sysrq-b로 재현). opcd는 이제 apply 직전 `/usr/local/opc/etc/radio.txn`을 durable하게 만들고 `radio.conf`가 durable이 된 뒤에만 지운다. 기동 시 표식이 남아 있으면 저장 설정을 uncommitted로 읽어 같은 설정 재전송이 apply + 저장을 타고, 표식을 쓸 수 없으면 apply를 거절하고 NG 0x0004로 답한다(ChangeIp ESSID 표식과 같은 규칙). 정상 경로에서는 표식이 응답 전에 지워지므로 파일이 남지 않는다. 수정 opcd로 같은 보드 절차를 반복해 표식 동작을 확인했다.
- **factory_reset**: `wifi_factory_reset_lib.sh`의 OPC 저장값 삭제 목록에 `radio.txn`을 추가한다. 표식이 남은 상태로 공장초기화하면 다음 기동이 (이미 지운) 무선 설정과 무관하게 uncommitted로 시작할 뿐이지만, 초기화 뒤에는 OPC 저장값이 남지 않아야 하므로 함께 지운다. `wifi_factory_reset_test.sh`의 `OPC_CLEARED`와 postrm의 런타임 생성 파일 주석도 갱신한다.

## 0.8.2 (2026-11-01)

> SemVer **patch** — 공장초기화가 `fake-hwclock.timer`를 끄지 않고 postinst와 같이 켠다(#443). 공장초기화 뒤에도 1분 주기 시각 저장이 유지된다.

- **factory_reset.sh**: `customctl disable fake-hwclock.timer`를 제거하고 `customctl enable fake-hwclock.timer`를 추가해 postinst의 enable 목록과 같은 상태를 만든다. 타이머는 `fake-hwclock-save.service`를 1분마다 돌리는 유일한 주기 저장 경로이고, 서비스 단독으로는 부팅 load와 정상 종료 save만 한다. 2025-11(e0e9aac)에 cron으로 대체하며 타이머를 끈 목록을 공장초기화 구현(e0ec7c0)이 복사했고, 2026-03-20 cron→timer 복귀(b5f863f·eebbb16)에서 postinst만 갱신돼 생긴 drift다. 2026-11-01 공식 0.8.0 보드 공장초기화 실기에서 타이머가 enabled→disabled로 바뀌는 것을 확인했다.
- **테스트**: `wifi_factory_reset_test.sh`가 공장초기화 스크립트의 `customctl enable fake-hwclock.timer` 존재와 `customctl disable fake-hwclock.timer` 부재를 고정한다.

## 0.8.1 (2026-11-01)

> SemVer **patch** — OPCd를 wlan-opc 11262bd → 6b84326으로 올린다. ChangeIp 뒤 indication 비활성을 `platform_nxp.c`·`handler.c` 주석에 실제 동작대로 적는 변경만 담겨 바이너리 동작은 0.8.0과 같다(wlan-opc#211, PR #213).

- **OPCd(wlan-opc 11262bd → 6b84326, PR #213 / #211)**: ChangeIpAddress의 ESSID 적용 주석이 "재연결 결과는 WlanStatusChange로 따로 보고된다"고 적던 것을 실제 동작으로 고쳤다. IP 적용 성공 시 indication 대상이 지워져 WlanStatusChange는 송신되지 않고 opcd 로그에도 남지 않으며(재연결은 wpa_supplicant journal에만 보임), IP 적용 파이프라인이 실패하면 ESSID 블록은 그대로 실행되고 indication은 유지된다. 발주처 사양 Rev1.02 §4.3.9(IP 변경 시 통지 설정 파기)가 현행 동작을 지지하므로 코드는 바꾸지 않았다(코드 토큰 변화 0, `make check` PASS). 2026-10-31 공식 0.8.0 보드 실기로 미전달을 확인했다.
- **CHANGELOG 보충**: 0.7.8(2026-10-29)에 포함된 PR #425(#423 — wifi_manager가 소유한 인터페이스의 supplicant 부팅 중복 기동 방지: `wpa_supplicant@.service`를 `wifi-supplicant-manual.target`으로 옮기고, `wifi_services.sh`가 매니저 소유 유닛의 패키지 시작을 건너뛰며, postinst가 옛 `multi-user.target.wants` 링크를 제거한다. 테스트 파일 1개 `test_wifi_manager_supplicant_owner.py`: 함수 11개·수집 26건)이 당시 절에 기재되지 않아 여기에 적는다.

## 0.8.0 (2026-10-31)

> SemVer **minor** — 0.7.16~0.7.19의 FTP 망 전환·저장 순서·Mode B extra_ssids 스캔·compact 모니터 변경을 묶어 발행하고, OPCd를 wlan-opc 11262bd로 올려 `opc_wlan_apply.sh` 실패 사유를 로그에 남긴다(wlan-opc#210). 동작 계약은 각 패치 절과 같고 이 절은 묶음 경계와 opcd 변경만 적는다.

- **묶음 범위**: 0.7.16(#437 `wconnect --no-save` 지연), 0.7.17(#435 `wconnect --save`를 연결 확인 뒤 저장), 0.7.18(#419 Mode B `extra_ssids` bgscan·roam probe, `extra_ssids_in_roam_scan`), 0.7.19(compact 모니터 beacon count 우선, #427 후속). 각 절의 동작·응답 계약은 그대로다.
- **OPCd(wlan-opc ee47738 → 11262bd, PR #212 / #210)**: ChangeIpAddress ESSID·SetRadioConfig 적용 헬퍼 `opc_wlan_apply.sh`가 0이 아닌 코드로 끝나면 `opcd: opc_wlan_apply: exit=<n> reason=<사유>`(2 usage·다중 network 거부, 3 ctrl_interface 부재, 4 conf/JSON/드라이버 적용 실패, 5 reconfigure 실패, 6 transaction 취소·rollback 실패·복원 표식 부재, 그 밖 unknown, 시그널 종료 `signal=<n>`) 한 줄을 추가로 남긴다. 반환값·응답·표식 계약은 바뀌지 않는다.
- **문서**: `docs/wifi_init_conf_guide.md` opcd ChangeIp ESSID 절에 런타임 전용 연결 API(`connect --no-save`)를 ChangeIp에 쓰지 않는 이유와 재검토 조건을 기록했다(#440, wlan-opc#209).

## 0.7.19 (2026-10-31)

> SemVer **patch** — compact 모니터의 같은 행에서 `beacon count`를 먼저, `RoamAP`를 뒤에 표시한다(#427, PR #428 후속).

- `wifi 0 mon c`와 `wifi 1 mon c`의 beacon 누락/수신 누적값을 로밍 이력 앞에 둔다. 값이 없을 때의 `없음` 표기와 터미널 너비에 맞춘 잘림은 유지한다.

## 0.7.18 (2026-10-31)

> SemVer **patch** — Mode B에서 `roaming.extra_ssids`를 bgscan에 지정 probe로 추가하고 로밍 active probe는 선택할 수 있게 하되 자동 로밍은 현재/base SSID로 제한한다(#419).

- Mode B의 boot snapshot에 있는 추가 SSID를 `iw`/`wpa_cli` active bgscan에 포함한다. 기본 설정에서는 `wifi_roam`의 홈·다중채널 active scan에도 포함한다. 후보 필터와 단일 network 블록은 유지하며 `extra_ssids=[]`일 때의 스캔 명령은 그대로다. 기존 Mode B 설정에 extras가 있다면 업그레이드 후 재부팅부터 해당 SSID도 스캔한다.
- Mode B에서 `ssid_filter=false`와 extras가 함께 있으면 wildcard 탐색과 기본 SSID·extras 지정 probe를 함께 요청한다. extras가 비면 기존 명령을 유지한다. native owner의 `bgscan.passive=true`는 지정 probe를 보내지 않는다. `extra_ssids` 변경은 재부팅해야 적용된다.
- `roaming.extra_ssids_in_roam_scan`(기본 `true`)으로 두 모드의 wifi_roam active scan에서 extras directed probe를 끌 수 있다. `false`여도 현재/base SSID probe, bgscan probe와 로밍 후보 정책은 그대로다. Mode A에서는 숨김 extra SSID의 자동 발견이 늦거나 실패할 수 있다. JSON 변경 후 wifi_roam SIGHUP으로 적용한다.
- wifi_roam 시작 시 와일드카드 슬롯을 포함한 probe 수가 드라이버 상한 10을 넘으면 경고한다. 실제 스캔은 상한에 맞춰 잘라 hidden SSID가 누락될 수 있다. 부팅 base A에서 extra B로 수동 전환한 뒤 A로의 복귀 probe는 보장하지 않는다.

## 0.7.17 (2026-10-30)

> SemVer **patch** — FTP `wconnect --save`의 캐시 전환이 목표 연결을 확인한 뒤에만 설정 파일을 저장하고, 실패하면 저장 파일을 바꾸지 않고 이전 SSID로 런타임 연결을 복구한다(#435).

- 캐시 조건(단일 network에 연결된 상태, 요청 SSID가 마지막 스캔에 있음, 새 설정 파일이 SSID 줄만 다름, 인증 변경 대기·fallback 없음)을 만족하는 FTP SSID 전환은 설정 파일을 먼저 설치하지 않는다. supplicant 메모리의 SSID만 바꿔 `reassociate`한 뒤 목표 SSID·network ID·주파수·COMPLETED를 새 CONNECTED 이벤트로 확인하고(`--no-save`와 같은 확인), 그때 렌더된 설정 파일을 원자적으로 설치하고 OPC 복원 표식을 지운다. trace는 `association_verified` 뒤에 `profile_saved`를 남긴다.
- 확인 제한 시간 초과나 설치 실패에서는 설정 파일과 OPC 표식을 그대로 두고 `--no-save`의 런타임 복구로 이전 SSID에 다시 연결한 뒤 기존 코드(8 또는 1)로 실패한다. 전환 요청이 시작 전에 거절되면 기존처럼 설정 파일을 설치하고 `reconfigure`한다. 설정 파일이 교체된 뒤의 동기화·OPC 표식 삭제 실패는 새 설정과 연결을 그대로 두고 1로 응답한다(이전 버전도 이 실패에 1로 응답했지만 설정 파일만 새 SSID로 바뀌고 연결은 이전 SSID에 남았다. 이제는 저장된 설정과 연결이 모두 새 SSID다). HUP/INT/TERM은 슬롯 대기 중 지연되고 같은 런타임 복구를 수행하며, 이미 교체된 설정은 되돌리지 않는다.
- 캐시 조건 밖의 경로(`reconfigure`, `--freq`, 인증 변경 대기, 다중망, fallback 활성)와 CLI `wifi connect`, `--no-save`, `wconnectraw`의 동작과 응답 계약은 바뀌지 않는다. 롤백 스냅샷은 캐시 판정이 읽은 라이브 값을 재사용하므로 프로필 조회가 늘지 않는다.

## 0.7.16 (2026-10-30)

> SemVer **patch** — `wconnect --no-save`와 `wifi <iface> connect --no-save`의 런타임 전환에서 SSID 변환의 Python 기동과 연결 확인의 고정 대기를 줄인다(#437).

- 런타임 전환 준비에서 현재 network의 `ssid`(conf 표기)를 wpa 텍스트로 되돌릴 때, 정확히 따옴표로만 감싼 영문·숫자·`_`·`.`·`-`·공백 1~32자 SSID는 셸에서 변환한다. hex·`"`·비ASCII·앞뒤 공백·길이 초과는 기존 Python 판정을 그대로 사용하므로 인코딩·검증 결과는 바뀌지 않는다.
- 런타임 전환·staged PSK 전환·실패 시 원복의 연결 확인 대기는 save 캐시 경로와 같은 이벤트 대기 슬롯을 사용한다. 마지막 조회가 보지 못한 새 CONNECTED 기록이 오면 0.1 s 슬롯을 일찍 끝내고 status를 다시 확인하며, 이미 본 기록·이벤트 없음·작업기한은 기존과 같이 처리한다. 목표 SSID·network ID·주파수·COMPLETED·fresh 이벤트 확인과 snapshot·rollback 계약은 그대로다.
- 런타임 전환의 HUP/INT/TERM 처리기는 슬롯이 `read -t`로 대기하는 동안 상태만 기록하고, 슬롯이 끝난 뒤 같은 처리기가 원복을 수행한다. save 캐시 경로의 connect 처리기와 같은 규칙이며, 슬롯 대기 중 트랩이 바로 종료해 EXIT 정리가 비정상 종료하지 않게 한다.
- i.MX93 A/B 실측(0.7.15 동결 하네스 그대로, 매 회 A 연결 유지 → 대상 `wscan` → 선행 disconnect 없이 전환, 방향별 5회·셀당 n=10, PSK 변환 제외, 중앙값 ms): 보드 그룹 `wconnect --no-save` 명령→CONNECTED 731.651 → 550.564, 명령→FTP 응답 967.612 → 709.857; 유선 호스트 명령→응답 978.958 → 734.621. `--save`는 보드 588.214 → 588.128, 유선 759.092 → 762.448로 변화 없고 `wconnectraw` 두 행도 범위 안이다. 전환 명령부터 목표 CONNECTED까지 추가 스캔은 80회 모두 0건. 제품 trace(10 ms 해상도) runtime-only 경로는 wifi.sh→CONNECTED 590 → 380, CONNECTED→연결 확인 140 → 60이고 save 캐시 경로 단계는 그대로다(#437).

## 0.7.15 (2026-10-30)

> SemVer **patch** — `wconnectraw`의 FTP 제어 연결·인증 정보 저장을 보호하고, 셸 FTP 명령의 Python 시작 로그 기동 지연을 줄인다(#422 후속).

- FTP 제어 연결이 대상 무선 인터페이스를 사용하거나, 제어 주소가 누락·빈 값이거나, 주소 조회가 실패·미확인·다중 인터페이스로 모호하면 무선 명령과 저장 요청 변경 전에 코드 `3`으로 거절한다. 제어 주소는 정확히 일치하는 값으로 확인하며, 유선 또는 다른 무선 인터페이스 하나로 확인된 요청은 기존 공통 raw 경로를 사용한다. 로컬 `wifi connectraw`는 FTP 제어 주소를 요구하지 않는다.
- 비동기 저장 작업은 연결 확인 뒤 저장 프로필과 런타임의 키 관리 방식·PSK 및 명시한 보안 제약을 비교한다. 일치하지 않거나 확인할 수 없으면 설정 파일과 OPC 복원 표식을 보존하며 고정된 사유만 기록한다. 인증값 자체는 로그에 남기지 않는다.
- 인증 정보 검사는 별도 저장 작업에서 수행하므로 raw 명령의 연결 요청 제출·응답 앞에 인증 조회나 연결 대기를 추가하지 않는다. `--no-save`는 저장 작업을 만들지 않는다.
- 셸 FTP 핸들러는 libc만 사용하는 작은 C 헬퍼로 시작 로그를 기록해 명령마다 Python을 새로 실행하던 비용을 없앤다. 밀리초 현지 시각·UTC 오프셋·입력 명령명과 위임 시 한 건 기록을 유지한다. Python 핸들러는 기존 프로세스 안에서 기록한다. 패키지 빌드·검증은 AArch64 헬퍼의 포함과 실행 권한을 필수로 확인한다.

## 0.7.14 (2026-10-29)

> SemVer **patch** — `wifi <iface> connectraw <SSID>`와 FTP `wconnectraw`의 빠른 전환을 공통화하고, 연결 실패 뒤 checker의 변경 락 때문에 수동 재시도가 거절되던 경합을 막는다(#422 후속).

- CLI와 FTP가 같은 검증·무선 명령·성공 후 비동기 SSID 저장 경로를 사용한다. 일반 `wifi connect`의 초기화·설정 적용·연결 대기를 raw 요청 앞에 추가하지 않는다.
- 유효한 요청은 변경 락 획득 전에 명령·인터페이스·대상 SSID를 기록한다. 같은 trace의 제출 시간은 각 진입점 시작부터 측정한다.
- 무선 변경 전에 기존 `reconfigure-grace`를 갱신해 checker가 연결 확인 중 자동 재연결로 개입하지 않게 한다. 다른 실제 설정 변경과 미검증 인증 정보에 대한 코드 `6` 거절은 유지한다.
- `wconnect`·`wconnectraw`와 해당 `wifi` 명령은 저장 기본값을 유지하며 `--no-save`로 런타임 적용을 선택한다. 이 경로는 WPA conf·OPC 복원 표식을 변경하지 않고, 이전의 미완료 raw 저장 요청도 취소한다.
- master의 FTP 시작 로그를 raw 공통 엔진에서도 유지하고, `whelp`에 저장 옵션과 런타임 전용 적용을 안내한다(PR #434).
- `--no-save` 연결도 기존 런타임 작업기한 동안 이벤트 모니터를 유지한다. 짧은 연결 제한시간에 설정 조회가 지연돼도 목표 연결과 실패 후 원래 AP 복구가 모니터 만료 때문에 실패하지 않게 한다(PR #434).
- SSID 없는 `connect --no-save`도 단일망·다중망에서 설정한 연결 제한시간으로 폴링과 `wpa_cli` 호출을 제한한다. 이전 기본 폴링 횟수에 따른 조기 실패·초과 대기와 제한시간 뒤 반환된 연결 증거의 성공 처리를 막는다(PR #434).

## 0.7.13 (2026-10-29)

> SemVer **patch** — FTP에서 커스텀 명령 도움말과 NTP·시각 제어를 제공하고, 명령 처리 시작 시각을 밀리초까지 기록한다(#432).

- `quote whelp`는 설치된 실행 가능한 명령을 나열하고 `quote whelp <command>`는 역할·사용법·예제를 ASCII 한 줄로 반환한다. 실제 제어 명령을 실행하거나 인증 정보를 읽지 않는다.
- `quote wntp`는 서비스·enable·커널 동기화 상태와 저장 서버·선택 서버를 구분한다. `ip <IP>`는 장치 기본 서버만 원자적으로 저장하고 `apply`가 timesyncd를 재시작한다. enable·JSON 설정과 OPC/runtime/link 서버는 기존 소유자가 관리한다.
- `quote wtime`은 현지 시각과 UTC 오프셋을 밀리초까지 표시한다. `sync YYYY-MM-DD HH:MM:SS[.mmm]`는 기존 fake-hwclock 경로로 수동 설정·영속 저장·RTC 쓰기를 시도하며 NTP 상태는 유지한다. 재부팅용 저장값·RTC는 기존 초 단위 정밀도이고 FTP 전달 지연은 보상하지 않는다.
- FTP 실행 환경의 systemctl 조회는 public system bus를 사용하고, 조회 실패 진단은 syslog에만 남겨 성공 응답의 첫 줄이 오염되지 않게 한다. 세 명령은 인터페이스 인자를 받지 않는다.
- 모든 커스텀 핸들러는 인자 검사 전에 명령명과 밀리초 현지 시각·UTC 오프셋을 `local0.info`로 기록한다. 위임 명령도 입력한 이름으로 한 건만 남기며 인자는 기록하지 않는다. 시각은 보드의 처리 시작 기준이고, FTP 디스패처가 실행 전에 거부한 입력은 포함되지 않는다.

## 0.7.11 (2026-10-29)

> SemVer **patch** — `wconnectraw` 저장 감시 path가 `paths.target`을 막아 `wifi_init`과 networkd가 서로 기다리던 부팅 지연을 없앤다(#422, PR #424 후속).

- path의 기본 의존성 중 `Before=paths.target`만 제외하고, sysinit 뒤 시작·`wifi_init` 뒤 감시·셧다운 시 정지 순서는 명시적으로 유지한다. 연결 확인과 비동기 설정 저장 동작은 그대로다.

## 0.7.10 (2026-10-29)

> SemVer **patch** — i.MX8·i.MX93의 `wpa_supplicant`를 갱신해 `GET_NETWORK`가 PSK·비밀번호·PIN 등 인증 비밀값을 설정 파일 형식으로 반환한다([wpa-supplicant#49](https://github.com/jhw7500/wpa-supplicant/issues/49)).

- 두 플랫폼 바이너리를 [wpa-supplicant 29a017c](https://github.com/jhw7500/wpa-supplicant/commit/29a017c39ec8b27068bfeecc28b1a3b1fe49e679) 소스로 빌드했다. PSK는 따옴표로 감싼 문자열 또는 64자리 원시 키로 반환되며, 제어 소켓 접근자는 설정된 인증 비밀값을 읽을 수 있다.
- i.MX93은 실기에서 비밀 필드 조회·실패 응답·설정 보존 등 28개 검사를 통과했고, 서비스 재시작 뒤 무선 연결이 `COMPLETED`로 복구됐다. i.MX8은 SDK 빌드와 AArch64 ELF 검증을 수행했으며 실제 i.MX8 장치에서의 동작은 검증하지 않았다.

## 0.7.9 (2026-10-29)

> SemVer **patch** — Wi-Fi 상태 조회에 패키지·펌웨어·드라이버·mlanutl 버전을 추가하고 compact 모니터의 RoamAP 행에 beacon 누락/수신 누적값을 표시한다(#427).

- `wifi 0`과 `wifi 1`에 wlan-proc·wifi-manager·WLAN F/W·WLAN driver·mlanutl 버전을 표시한다. 조회할 수 없는 항목은 `없음`으로 표시한다.
- `wifi 0 mon c`의 기존 `RoamAP:` 행에 `beacon count : miss/receive`를 표시한다. 값 0을 유지하며, 유효한 값이 없으면 `없음/없음`으로 표시한다. 로밍 이력과 한 행을 공유하고 터미널 너비에 맞춰 자른다.

## 0.7.8 (2026-10-29)

> SemVer **patch** — `wconnectraw` 비동기 설정 저장 서비스의 500ms 고정 대기를 제거해 저장 확인을 앞당긴다(#422).

- 저장 작업자는 목표 연결이 아직 완료되지 않았으면 기존처럼 100ms 간격으로 재확인하고, 일치하는 연결만 저장한다. `wconnectraw`의 응답 의미와 저장 검증 조건은 그대로다.

## 0.7.7 (2026-10-28)

> SemVer **patch** — FTP `wscan`으로 지정 SSID의 최신 스캔 결과를 조회하고, `wpsk`로 PSK를 저장하거나 전환용으로 준비한다. 준비한 PSK를 쓰는 `wconnect`는 연결 성공 뒤 저장하며, `wconnectraw`는 빠른 SSID 전환 뒤 독립 작업에서 성공을 확인해 저장한다(#422).

- `wscan <iface> <SSID>`은 현재 프로필의 공통 주파수 목록으로 지정 스캔하고, 이번 스캔의 유효한 BSS 중 신호가 가장 강한 항목의 SSID·RSSI·주파수를 반환한다. 연결 설정은 바꾸지 않는다.
- `wpsk <iface> <비밀번호>`는 설정 파일의 PSK를 저장한다. `wpsk <iface> --stage <비밀번호>`와 `wconnect <iface> <SSID>`를 함께 쓰면 런타임에서 다른 PSK로 먼저 연결을 시도하고, 확인된 전환만 설정 파일에 저장한다. 실패·중단 시 이전 설정과 연결 복구를 시도한다.
- staged PSK 전환은 상태 조회가 느려도 연결 확인을 절대 마감 시각에 중단해 이전 연결의 복구 시간을 보존한다.
- staged PSK의 저장 자격 증명 사전 검증이 길어져도 이벤트 모니터가 전체 전환·원복 기간 동안 유지된다.
- `wconnectraw`는 검증 전 PSK·인증 설정 변경이 대기 중이면 전환을 거절하고, 비동기 저장 작업도 같은 상태에서 SSID를 저장하지 않는다.
- `wconnectraw`의 비동기 저장은 현재 연결 주파수가 저장 프로필의 전역·네트워크 주파수 제한이나 기존 스캔 주파수 제한 밖이면 SSID를 확정하지 않는다.
- `wconnectraw <iface> <SSID>`는 기존 PSK로 `set_network`·`disconnect`·`reassociate`를 제출하고 즉시 응답한다. 별도 systemd path/service가 실제 연결을 확인한 뒤 단일 `network`의 Mode B 프로필에서 SSID만 원자적으로 저장한다. `SUCCESS`는 저장 완료가 아니므로 `wstatus`와 `wssid`로 각각 연결과 저장을 확인한다. 저장 전 재부팅·연속 전환의 앞선 미완료 요청·다중망/Mode A에서는 새 SSID가 저장되지 않을 수 있다.
- 실기(유선 관리, 같은 PSK의 두 AP, 사전 지정 스캔 후 PID 격리 명령 6회): 명령 응답 130~200 ms, 연결 확인 상한 160~250 ms, 설정 저장 1080~1160 ms. 원래 프로필 SHA-256과 연결 상태를 복구했다. 수치는 랩 조건의 관측값이며 FTP 디스패처 왕복시간은 포함하지 않는다.

## 0.7.6 (2026-10-26)

> SemVer **patch** — 로밍 직후 IPv4 재부여 경쟁을 해결하고(#234), 유선 패시브 IP 탐색이 대역 밖 주소를 채택하지 않게 하며(#417), 업그레이드에서 `wifi_event@`를 재시작하고 완전 적용에 필요한 재부팅을 알린다(#418).

- `roam_garp.enabled=true`일 때 CONNECTED/ROAMED 뒤 무선 IPv4가 늦게 돌아오면 최대 2초(100 ms 간격) 기다린 다음 GARP를 보낸다. 끝내 주소가 없으면 송신을 건너뛰고 `ROAM_GARP skipped reason=no_ipv4`를 기록한다. 대기는 백그라운드에서 실행해 다음 이벤트를 막지 않는다(#234).
- 유선 peer의 패시브 탐색 IP가 `get_sweep_network()` 밖이면 경고를 남기고 기존 유니캐스트·스윕 탐색으로 진행한다. 주소가 여러 개인 유선 호스트는 `eth_client_ip`를 지정한다(#417).
- 패키지 업그레이드 뒤 실행 중인 `wifi_event@` 인스턴스를 재시작해 새 이벤트 스크립트를 적용한다. `wpa_supplicant@` 등의 전체 런타임 갱신과 새 패키지의 완전 적용에는 재부팅이 필요하며, 설치 로그와 운영 가이드에 이를 명시한다(#418).

## 0.7.5 (2026-10-26)

> SemVer **patch** — FaultDetect Network 혼잡(0x0004)을 유선 송수신량 대신 운용 채널의 무선 점유율로 판정한다(logger `link.json` 의 `survey_in_use` 와 OPCd). pcap-analyzer 의 랩 접속 설정을 출하물에서 뺀다(업그레이드하면 기기의 `network.json` 이 지워진다). 로밍 GARP 를 보내면 journal 에 한 줄을 남긴다. OPCd 를 wlan-opc ee47738 로 올린다.

### FaultDetect Network 혼잡을 무선 채널 점유율로 판정 (wlan-opc #192; PR #414, wlan-opc PR #207)

- **동작 변경**: Network(0x0004)를 eth0 송수신량 ÷ 링크 속도가 아니라 운용 채널 survey 의 Δbusy ÷ Δactive 로 판정한다. 진입 80 %·해제 70 % 는 그대로다. 출하 구성에서 유선 포트는 호스트와 1:1 이라, 대역이 모자라는 곳은 무선이다.
- logger 가 `link.json` 최상위에 `survey_in_use` 를 싣는다. 운용 채널의 연결 이후 누적 `active_time_ms`·`busy_time_ms` 와 survey 를 읽은 단조 시각 `mono_ms` 다. 기존 `channel_info` 는 그대로다.
- opcd 는 다음 표본을 UNKNOWN 으로 버리고 기준을 다시 잡는다(래치는 유지): 카운터 감소(로밍·재연결), 파일 미갱신, active 증가와 `mono_ms` 경과가 0.5초 넘게 어긋난 표본(벽시계 조정). `survey_in_use` 가 없어도 UNKNOWN 이다.
- 설정: `congestion_net_if` 는 `mlan0`·`mlan1` 만 받고, 다른 값(종전 기본 `eth0` 포함)은 경고 뒤 `mlan0` 이다. `congestion_net_capacity_mbps` 는 받되 무시하고 경고한다. 출하 설정에는 두 키가 없다.
- 실기(랩 보드, 원천 PR 통합 시험 2회): 무선 UDP 포화(채널 busy 94~95 %)에서 Network 통지 1회와 해제 뒤 재진입 1회, 유선 iperf3 941~943 Mbit/s 에서는 통지 없음.
- 한계: 채널 점유율은 같은 채널의 다른 단말과 이웃 BSS 트래픽도 포함한다. 다운링크 포화와 `congestion_probe_interval_s` 1초 운용은 확인하지 않았다.

### pcap-analyzer 접속 설정을 출하물에서 제외 (#411; PR #413)

- 빌드 호스트의 gitignore 파일 `usr/local/tools/pcap-analyzer/network.json` 이 `.deb` 와 `wlan-package.tar` 에 실리던 것을 뺐다. 패키지에는 자리표시 값의 `network.json.example` 만 실린다.
- **업그레이드하면 dpkg 가 기기의 `/usr/local/tools/pcap-analyzer/network.json` 을 지운다**(conffile 이 아니다). 장치에서 분석에 쓰려면 `network.json` 을 다시 만들거나 `pcap_analyzer.py --config` 로 지정한다.
- payload 목록 항목은 git 이 추적하거나 빌드가 채우는 파일이어야 한다는 검사를 넣었다(`test_source_archive_manifest.py`).

### 로밍 GARP 기록 (#234; PR #415)

- `<iface>.roam_garp.enabled` 가 켜져 있으면 로밍 GARP 를 보낸 뒤 journal 에 `ROAM_GARP ip=<IP> rc=<arping 종료 코드>` 한 줄을 남긴다. 기본값(off)과 발사 조건은 그대로다.
- 문서: DFK 사양의 peer-route 프로파일(관리 IP 를 mlan0 에 둠)에서는 GARP 가 나가고, mlan0 에 IP 가 없는 구성에서는 no-op 이다.

### OPCd 서브모듈 ee47738 (wlan-opc PR #207·#208)

- #192 (위 절).
- 비동기 저장 eventfd 가 논블로킹이 아니면 생성을 실패시켜 동기 쓰기로 넘어간다(현재 빌드에는 해당 없음). 쓰이지 않던 no-ack 토큰과 낡은 주석을 정리했다(#178).

## 0.7.4 (2026-10-26)

> SemVer **patch** — 수동 CLI/FTP 망 전환이 실패하면 직전 검증된 프로필로 복귀하는 opt-in 정책(`<iface>.connect_fallback`, 기본 비활성)을 넣고 FTP SSID 전환 지연을 줄인다(`<iface>.wpa_supplicant.scan_res_valid_for_connect` 기본 180초 포함). 공장 초기화가 OPC 저장값과 IP 주소 리스트 파일을 지우고, opcd 유닛을 실제 파일로 설치해 OPC 를 다시 켤 수 있게 한다. `wbridge.enabled=false` 이면 moal 브리지 인자를 넘기지 않는다. OPCd 를 wlan-opc d048403 으로 올린다(통신 사양서 0.7.4 판 동작).

### 수동 망 전환 실패 시 이전 프로필 복귀 (PR #382)

- CLI·FTP 의 수동 SSID·주파수 전환이 실패하면, 이번 부팅에서 마지막으로 검증된 전체 프로필로 되돌린다. 되돌림에 성공해도 요청한 새 연결은 실패로 응답한다. 종전에는 실패하면 끊긴 채로 남았다.
- 정책이 켜져 있으면 수동 connect 가 진행되는 동안(새 연결 시도와 되돌림 모두) 같은 인터페이스의 설정 변경은 즉시 거부한다(CLI/FTP 코드 6, OPC helper 코드 4). 상태 조회는 된다. checker·roam·OPC helper 는 되돌림을 시작하지 않고, Mode A 다중 network 구성은 대상이 아니다.
- 설정: `<iface>.connect_fallback.{enabled(기본 false), attempt_timeout_sec(15, 1..15), rollback_timeout_sec(5, 1..5)}`. 업그레이드하면 postinst json_merge 가 기본값으로 넣으며, 기본이 false 라 동작은 바뀌지 않는다.
- 실기(랩, 같은 SSID/PSK 의 AP 두 대): 5 GHz 두 채널 사이 양방향 전환, 실패 3종(사용 불가 주파수·잘못된 PSK·없는 SSID)에서 이전 연결과 WPA 프로필이 바이트 단위로 복원됐다.
- 한계: 타임아웃은 userspace 경과 시간 예산이라 커널 I/O 정지의 상한은 아니다.

### FTP SSID 전환 지연 단축 (#384·#385·#387·#388·#392·#394·#396·#399; PR #386·#389·#390·#391·#393·#395·#401·#403)

- 준비 구간: ASCII SSID 는 python3 없이 인코딩하고, 실제 전환에서는 이미-연결 조회를 건너뛰며, 구성 검사 jq 를 1회로 합쳤다(#386·#390).
- 최근 스캔 결과로 연결: 마지막 스캔에 대상 AP 가 있으면 새 스캔 없이 연결한다. 없으면 연결을 끊기 전에 대상 SSID 지정 스캔을 겹쳐 돌린 뒤 캐시로 연결한다. 스캔이 실패하거나 상한을 넘으면 종전 reconfigure 경로로 간다(#391·#403). 연결을 끊은 뒤에 SSID 를 바꿔, 중간에 멈춰도 이전 AP 가 새 SSID 로 보고되지 않는다.
- 설정: `<iface>.wpa_supplicant.scan_res_valid_for_connect`(기본 180, 0~3600 초, 0 = 항상 스캔). wpa_supplicant 의 같은 이름 전역 값(종전 5초)으로 부팅 때 적용한다. 업그레이드하면 json_merge 가 180 을 넣고 다음 부팅부터 적용된다. wpa 전역 값이라 checker 재연결·대역폭 변경 reassociate 에도 적용된다(#393).
- 연결 확인 뒤 정리: 시스템 전체 sync 대신 conf·표식 디렉터리만 sync 하고 감시 wpa_cli 종료 대기를 줄였다(#395). CONNECTED 감지를 FIFO 로 바꾸고, 연결 대기 중 신호를 받으면 EXIT 정리가 끊기던 문제를 고쳤다(#401).
- 시험용 `wconnectraw` 는 set_network 뒤 disconnect → reassociate 로 동작한다. 인터페이스가 비활성이면 코드 1, set_network 가 실패하면 코드 7 로 끝난다(#389). 운영 경로 `wconnect` 와 일반 `wifi connect <ssid>` 의 계약은 그대로다.
- 실측(랩, 원천 PR 인용):
  - #386·#389·#390·#391·#393 합산: `wconnect` 1209→661 ms, `wconnectraw` 772→286 ms
  - #403(대상을 최근에 보지 못한 경우): 링크 끊김 538→152 ms, 클라이언트 왕복 1108→815 ms
- 한계: 기본 `bgscan.ssid_filter=true` 에서는 캐시 연결 효과가 작다. 대상이 없으면 사전 스캔 대기(약 210 ms)만큼 늦고, 연결 중 스캔이 채널을 잠깐 비운다. moal 은 지정 스캔에도 내부 스캔 표를 다시 보고하므로 스캔 성공이 "이번에 대상을 들었다"를 보증하지 않는다.

### 공장 초기화와 OPC 상태 (#383·#380·#400·#381; PR #397·#404·#410)

- 공장 초기화가 OPC 저장값을 지워 opcd 가 초기 비밀번호·빈 IP 주소 리스트·미설정 무선 설정으로 시작한다(#383). wlan-opc #194 의 텍스트 리스트 파일(장치 사본·기록·변환 흔적)과 고객 파일 `/home/admin/iplist.txt`(·`.rejected`)도 지워, 다음 기동 때 빈 리스트와 빈 고객 파일(0 B)이 된다(#410). `systemctl reboot` 가 실패하면 Reset Cause 파일을 지운다(#380).
- postinst 가 `/etc/systemd/system/opcd.service` 를 링크가 아닌 실제 파일로 설치한다. 종전에는 OPC 를 끄면(공장 초기화 포함) 유닛 링크가 지워져 다시 켤 수 없었고, 공장 초기화 재부팅의 ResetNotice(0x40)도 호스트에 오지 않았다(#400). 실기(QA 패키지): 공장 초기화 뒤 호스트가 0x40 을 받았고 `.opc.enabled=true` 만으로 opcd 가 active 가 됐다.
- Reset Cause 값을 wlan-opc `protocol/ids.h`(상위 니블 분류·재사용 금지 규칙의 정본)와 `wlan_reboot_policy.sh`·`factory_reset.sh` 사이에서 대조하는 테스트를 넣었다(#381).
- 한계: 초기화 직전 몇 초 안의 호스트 저장 요청은 파일을 다시 만들 수 있다. 유닛이 실제 파일이라 `systemctl mask opcd` 는 실패한다(`dpkg -r` 때는 postrm 이 이 파일을 지운다). 패키지 purge 는 고객 홈의 `iplist.txt` 를 지우지 않는다.

### 브리지 끄기와 결선 금지 (#402·#376; PR #405·#407·#408)

- **동작 변경**: `wbridge.enabled=false` 또는 `bridge_iface=none` 인데 `engine=moal` 이면 moal 의 `bridge_mode`·`bridge_*`·`wq_sched_*` insmod 인자를 넘기지 않는다. 종전에는 드라이버 브리지가 꺼지지 않았다. 이 조합으로 쓰는 기기는 업그레이드 뒤 재부팅(또는 드라이버 리로드)부터 드라이버 브리지가 실제로 꺼진다.
- 문서: 브리지가 켜진 보드 두 대의 eth0 을 같은 스위치에 두고 두 무선을 같은 AP 에 붙이면 프레임이 순환한다(결선 금지). moal·pcap 엔진 모두에서 재현했고 tpacket 은 확인하지 않았다(`docs/wifi_init_conf_guide.md`).

### AP 미연결 시 자기 무선 MAC 보고 (#406; PR #409)

- AP 에 붙지 않아도 link.json 에 인터페이스의 현재 MAC 을 남긴다(`{"date","info":{"address":...}}`, `link` 섹션 없음). 그래서 opcd GetDeviceInfo WLAN#1 MAC 과 SNMP 무선 MAC 이 0 대신 자기 MAC 을 보고한다. 접속 판정은 `link.address` 기준이라 바뀌지 않는다.

### OPCd 서브모듈 d048403 (PR #398·#410; wlan-opc PR #188~#191·#197·#199·#201~#206)

통신 사양서 0.7.4 판이 고객에게 먼저 알린 동작이다.

- GetDeviceInfo 의 ESSID·Mode·BW 를 접속 링크 값이 아니라 설정값으로 보고한다. 미연결에도 ESSID 가 나온다(#193). Firmware Version 은 기동 때 읽어 첫 요청 지연과 빈 값 고착을 없앤다(#187).
- IP 주소 리스트를 사양 6.5 의 텍스트 파일로 보유한다. 고객 파일 `/home/admin/iplist.txt`(FTP admin 접속의 `/iplist.txt`)를 교체하면 다음 opcd 기동 때 일괄 적용되고, 잘못된 파일은 `iplist.txt.rejected` 로 남긴다. 기존 바이너리 `iplist.cfg` 는 첫 기동 때 한 번 변환한다(#194). 0.7.4 이전 판으로 되돌리면 리스트가 빈다. `iplist.cfg.migrated` 를 `iplist.cfg` 로 이름을 바꾸면(`mv`, 복사가 아니다) 0.7.4 첫 기동의 변환 시점 리스트가 돌아오고, 그 뒤의 변경은 돌아오지 않는다.
- 응답 코드: SetRadioConfig Station Type Dual → NG 0x0010, 적용·저장 안 함(#198). 11a + 2.4 GHz → 0x0013(#186). SetPassword 빈 새 비밀번호 → 0x0013(#200). 형식이 맞지 않는 GetBasicInfo → 68 B NG 0x0003(#195). GetDeviceInfo 길이 위반 → 416 B NG 0x0003, 채널을 모르는 접속·채널 변경·로밍 통지 → CH 0xFFFF(#185).
- ChangeIpAddress 슬롯의 Gateway·NTP 0.0.0.0 은 "설정하지 않음"이다. 관리 인터페이스의 기본 경로와 ChangeIp NTP 설정을 지워 장치 설정으로 돌아간다(#196).
- 디렉터리 fsync 실패(0x0004) 뒤 같은 SetPassword 재전송은 OK 로 수렴한다(#184).
- 실기: #193·#194·#195·#196·#198·#200 은 원천 PR 마다 랩 보드에 임시로 올려 확인했다. #184~#187 은 단위 테스트만 했다.

### 문서·지침 (PR #346)

- 저장소 지침을 `AGENTS.md` 로 합쳤다(`CLAUDE.md` 는 import). 패키지에는 들어가지 않는다.

## 0.7.3 (2026-10-21)

> SemVer **patch** — logger 가 같은 클론 MAC 중복으로 의심되는 RX 불일치를 logger.log 에 남긴다. OPCd 를 wlan-opc 0787633 으로 올려 FaultDetect Memory(0x0002)를 전체 메모리 사용률로 판정해 보낸다. 빌드 서버 배포 스크립트가 `wlan.deb` 만 복사한다.

### RX 불일치(같은 MAC 중복 의심) 로그 (#375, PR #377)

- 같은 AP 에 같은 클론 MAC 을 쓰는 브리지 보드 두 대가 붙으면, 한쪽이 wpa COMPLETED 인 채 유니캐스트를 받지 못한다. 종전에는 이 상태를 알려 주는 로그가 없었다.
- `wifi_logger_link.py` 의 `RxMismatchDetector` 가 10초 창마다 두 값을 비교한다.
  - 펌웨어 유니캐스트: `dot11ReceivedFragmentCount` − 그룹 수신 카운터
  - 호스트 유니캐스트: netdev + 브리지 w2p − 2·min(group, netdev, w2p). 브리지가 비활성이면 netdev − min(group, netdev).
- 판정 결과는 logger.log 에 남긴다.
  - 호스트 유니캐스트가 펌웨어 유니캐스트의 1/4 미만이면 의심(warn), 1/2 이상이면 해소(info)를 남긴다. 의심 보고는 60초에 1번이다.
  - 판정하지 않는 창: 카운터가 리셋된 창, 미연결 창, 브리지 유무가 바뀐 창. 펌웨어 유니캐스트가 20 미만인 창은 판정을 보류한다.
  - 감지 코드에서 예외가 나면 한 번 기록하고 기능을 끈다. link.json 생산에는 영향을 주지 않는다.
- 그룹 수신 카운터는 `dot11GroupReceivedFrameCount` 를 먼저 찾고, 없으면 `dot11MulticastReceivedFrameCount` 를 쓴다.
- 설정: `wifi_init_conf.json` 의 `<iface>.logger.rx_mismatch_enabled`(기본 `true`)로 켜고 끈다. 업그레이드하면 postinst json_merge 가 기존 기기에도 `true` 로 넣는다. 시작 로그에 `rx_mismatch: on|off` 를 남긴다.
- 실기(랩 보드, 0.7.2 위에 임시 배포):
  - 실측한 10초 창 값을 테스트 fixture 로 고정했다.
  - 첫 재현 때의 1초 카운터 샘플을 재생하면 좀비 구간을 검출했다. 정상 샘플과 트래픽 폭주 샘플을 재생하면 0줄이었다.
  - 최종 식을 배포한 뒤 정상 트래픽 14분 동안 새 줄은 0줄이었다.
  - 세 번째 재현(2026-10-21)에서 최종 식이 좀비 상태를 실시간으로 감지했다. 10초 창에서 펌웨어 유니캐스트는 +58, 호스트 유니캐스트는 +0 이었다. 그 재현에서 트래픽 폭주는 일어나지 않았다(#376).
- 알려진 한계:
  - 브리지가 비활성이면서 멀티캐스트가 많은 망에서는 오탐이 날 수 있다.
  - `link_interval_sec` 가 20초를 넘으면 감지가 꺼진다.

### OPCd 서브모듈 0787633 (PR #378; wlan-opc PR #181·#183)

- FaultDetect Memory(0x0002)(wlan-opc#182, PR #183):
  - 종전: 이 장치는 스왑을 쓰지 않는다. 그래서 사양의 Memory 정의(스왑 페이징 증대)가 성립하지 않아 Memory 통지를 보내지 않았다.
  - 이제: 전체 메모리 사용률 (MemTotal − MemFree − Buffers − Cached − Slab) ÷ MemTotal 로 판정한다. 측정은 10초마다 하고, 진입 80 % / 해제 70 % 이며, 진입할 때 1회 보낸다. 이 식은 logger cpu.log 의 MEM(sysstat `sar -r` %memused)과 같다.
  - Cached 에 tmpfs(Shmem)가 들어 있어서, tmpfs 로 찬 RAM 은 사용량에서 빠진다.
  - 판정 기준과 임계값은 아직 발주처 합의 전이다.
  - 실기(랩 보드, 0.7.2 위에 opcd 를 임시 배포했다가 원복): 임계를 20/10 % 로 낮추고 익명 메모리 300 MB 를 점유했다. FaultDetect 1개(Congestion ID 0x0002, Current Val 28)가 나갔고, 부하가 이어지는 동안 재통지는 없었다. 출하 기본값 80 % 와 Period ≥ 1 s 경로는 실기로 확인하지 않았다.
- wlan-opc PR #181: 로밍 통지 설계·시험 문서를 현행 동작(#368)에 맞게 고쳤다. 문서만 바뀌었다.

### 빌드 서버 배포 스크립트

- `scripts/update_host.sh` 가 imx93 빌드 트리로 `release/wlan.deb` 하나만 복사한다. 종전의 `release/wlan*` 글롭은 과거 버전 `.deb` 까지 복사했다. mini-6.6.3 복사 줄은 주석으로 바꿨다. 패키지 내용에는 영향이 없다.

## 0.7.2 (2026-10-20)

> SemVer **patch** — 로밍 통지(0x0004)를 로밍 조건 진입 시점에 현재 AP 값으로 보내고, 정상 재부팅의 서비스 정지 구간을 journal 내보내기에 담으며, OPCd Reset 이 정상 재부팅을 "재부팅 없음"으로 기록하던 분류를 고친다. OPCd 를 wlan-opc 31a6c70 으로 올린다.

### 로밍 통지 시점과 필드 정합 (#368, PR #369·#370)

- `wifi_roam.py` 가 로밍 조건에 들어서는 순간(로밍 임계 하회) 현재 접속 AP 의 BSSID 와 판정 RSSI 로 Roaming(0x0004) 을 1회 보낸다. 조건이 이어지는 동안에는 다시 보내지 않고, 임계 위로 회복하거나 연결이 끊기면 재무장하며, 조건 중 BSSID 가 바뀌면 새 AP 로 1회 보낸다. 종전에는 로밍 성공이 확인된 뒤에만 대상 AP 값으로 보내 임계를 밑돌았지만 로밍하지 않으면 통지가 없었다. 로밍 성공 뒤 통지 4곳(`_roam_to_bssid_locked`, `route_cross_ssid_transition`, `passive_roam` 의 성공·timeout 경로)을 없앴고, 수동·주기 로밍은 임계 하회 계기가 아니므로 통지하지 않는다.
- 조건 진입 통지는 `notify_roam(..., require_link_match=True)` 로 보낸다. CH·SNR 은 보내기 직전 link.json 에서 읽으므로, 그 사이 다른 AP 로 재결합했으면 두 AP 의 값이 한 통지에 섞일 수 있었다. 이제 link.json 의 접속 AP 가 통지할 BSSID 와 다르면 보내지 않고 기록도 하지 않아, 같은 AP 에서 조건이 이어지면 다음 판정 때 다시 시도한다(PR #370).
- 실기(랩 보드, QA 0.7.1 패키지 위에 세 파일 임시 배포 후 원복): link.json RSSI 를 good → bad → good → bad 로 주입하자 bad 진입마다 1회씩 2회 나갔고 AP MAC·CH·RSSI·SNR 은 현재 AP 값이었다. 조건 판정 6회 중 재통지와 로밍 실행은 없었다(PR #369). PR #370 의 재결합 경합은 보드에서 만들기 어려워 호스트 테스트로만 고정했다.

### 정상 재부팅의 서비스 정지 구간 journal 내보내기 (#371, PR #372)

- 새 `journald-snapshot-shutdown.service` 가 셧다운 때 journal 을 내보낸다. `DefaultDependencies=no`, `After=systemd-journald.service local-fs.target`, 로그 경로 `RequiresMountsFor=`, `Before=sysinit.target`, `Conflicts=`/`Before=shutdown.target`, `WantedBy=sysinit.target` 로, sysinit 뒤에 시작한 유닛(wifi_checker@·wlan_fw_watch 포함)이 모두 정지한 다음 `ExecStop=journald_snapshot.sh` 가 돈다. 종전에는 부팅 완료 스냅샷 유닛의 ExecStop 이 이 일을 했는데, 그 유닛이 셧다운 초반에 정지해 재부팅 직전 구간이 내보내기에 빠졌다. `journald-snapshot-boundary.service` 는 ExecStop 을 빼고 부팅 완료 스냅샷만 맡는다.
- postinst 가 새 유닛을 enable 하고 `start --no-block` 으로 올려, 설치 뒤 첫 재부팅부터 적용된다. payload·소스 아카이브 manifest 와 유닛 순서 테스트를 추가했다.
- 실기(랩 보드, 유닛 임시 배포 후 원복): 정상 재부팅에서 wifi_checker@·wlan_fw_watch·D-Bus 의 정지 줄이 모두 스냅샷 유닛 정지보다 앞서 내보내기에 담겼고, 재부팅 뒤 유닛이 부팅 때 자동 시작(active)됐으며 ordering cycle 경고는 없었다.

### OPCd 서브모듈 31a6c70 (PR #367·#373; wlan-opc PR #177·#180)

- Reset 분류(#179, wlan-opc PR #180): 셧다운이 D-Bus 를 먼저 내리면 재부팅 정책 클라이언트(`systemd-run --wait`)가 연결 끊김으로 exit 1 을 돌려, opcd 가 정상 재부팅을 "no reboot started" 로 기록했다. 이제 비0 종료 뒤 opcd 자신의 SIGTERM 을 최대 5초 기다려, 오면 재부팅 진행 중으로 분류한다. 126/127 은 종전대로 실행 실패, 그 밖에 SIGTERM 이 오지 않으면 재부팅 없음이다. 점검 스크립트 `test-all.sh` §8 도 새 분류 문구를 셈한다.
- wlan-opc PR #177: 클라이언트가 SIGTERM 이 아닌 시그널로 죽으면 "미확인"(`OPC_RESET_UNCONFIRMED`, WARN)으로 구분한다. `bd_provision.sh --ssid` 가 ChangeIp ESSID 복원 표식을 지워, 운영자의 영구 SSID 지정이 ChangeIp 체인을 끝낸다(wlan-opc#176). 연기된 ChangeIp 적용의 주석을 코드 동작대로 고치고 apply 실패 시 세션·indication 유지를 테스트로 고정했다.
- 실기: #179 는 랩 보드 Reset 2회로 두 분기를 확인했다 — stop job 의 TERM 이 클라이언트에 먼저 닿은 회차는 `policy client terminated by signal 15`, D-Bus 가 먼저 끊긴 회차는 `policy client exited 1, then opcd received its stop signal (SIGTERM)` 으로 재부팅 진행 중에 분류됐다. PR #177 은 실기를 하지 않았다.

## 0.7.1 (2026-10-20)

> SemVer **patch** — 시각 동기 서비스를 JSON 토글로 켜고 시험용 기본 경로 스크립트를 제품 패키지에서 뺀다. OPC ChangeIp 가 바꾼 ESSID 를 부팅 때 되돌리는 유닛과 표식 소유 규칙을 넣고, 출하 토폴로지 보존·MAC 검증·초기화 복구를 보강하며, CONTEC SNMP MAC 을 원시 6바이트로 돌려준다. OPCd 를 DFK 사양 정합 머지본(wlan-opc 0b4dfe7)으로 올린다.

### 시각 동기 서비스와 시험용 기본 경로 스크립트 (#361, PR #363)

- `global.ntp.enabled`(기본 `true`)를 두고 `wifi_apply_enabled.sh` 가 `systemd-timesyncd.service` 의 enable/disable 을 동기화한다. MFG early-return 앞에서 적용하며, `false` 면 실행 중 인스턴스도 내린다. postinst 는 json_merge 뒤 게이트를 한 번 더 돌리고, enable 로 끝났을 때만 `restart --no-block` 으로 기동한다(복사·보존된 `timesyncd.conf` 를 읽게). 종전에는 postinst 의 안전시각 분기가 `set-ntp false` 로 내린 서비스를 다시 켜지 않아 꺼진 채 남았다. prerm 은 패키지 제거 때 stop+disable 로 이미지 기본으로 되돌린다.
- 시험용 AP BSSID 와 고정 fallback 주소를 하드코딩한 `etc/networkd-dispatcher/routable.d/10-set-gateway.sh` 를 payload·소스 아카이브 manifest 에서 뺐다. mlan0 routable 이벤트마다 기본 경로를 바꿔 wlan-opc#162 의 ChangeIpAddress 기본 경로를 덮어쓸 수 있었다. conffile 이 아니므로 업그레이드에서 dpkg 가 기존 파일을 제거한다.
- 실기(cts-wlan, 0.7.0+qa.20261016 → 로컬 QA 후보 업그레이드): 설치 직후 timesyncd enabled/active·`NTPSynchronized=yes`(시계 5일 보정), 스크립트 부재·기본 경로 없음, 재부팅 뒤 유지.

### OPC ChangeIp ESSID 복원 부팅 유닛과 표식 소유 (#362, PR #364)

- `opcd-essid-restore.service`(`Type=oneshot`, `ExecStart=/usr/local/opc/bin/opcd -R`, `DefaultDependencies=no`, `After=local-fs.target sysinit.target`, `Before=wifi_init.service wpa_supplicant@mlan0.service`, `ConditionPathExists=` 표식, `WantedBy=wifi-stack.target`)를 추가한다. postinst 가 항상 enable 하며 `opc.enabled` 게이트에 걸지 않는다 — 게이트에 걸면 OPC 를 끈 뒤 정상 종료 동기화가 유닛을 먼저 꺼 ChangeIp ESSID 가 영구화되고 전원 단절 재부팅과 결과가 갈린다. 표식이 없으면 실행되지 않는다. prerm 은 remove 경로에서 opcd 와 함께 stop/disable 한다.
- 표식 소유: `factory_reset.sh` 는 필수 payload commit 뒤 표식을 지우고, `wifi.sh` 의 `ssid`·`connect`(SSID 인자)는 mlan0 conf 설치 뒤 표식을 지워 ChangeIp 체인을 끝낸다(FTP `wssid` 포함). `opc_wlan_apply.sh` 는 mlan0 `ssid` 설치 때 conf writer lock 안에서 표식 존재를 확인하고 없으면 conf 를 건드리지 않고 exit 6 으로 거부한다 — opcd 는 비0 종료를 settle 로 처리해 표식이 없으면 커밋하지 않는다. `bd_provision.sh --ssid` 는 wlan-opc#176 으로 추적한다.
- 실기: ChangeIp(ESSID) → 재부팅 → 유닛이 wifi_init 앞에서 `-R ChangeIp ESSID restore: original ESSID restored (rc=1)`, conf·연결 원상, 표식 삭제. `wifi 0 ssid` 뒤 재부팅에서는 유닛이 조건 미충족으로 건너뛰고 conf 가 유지된다. 공장초기화 뒤 표식 부재는 호스트 셸 테스트로 고정했고 실기는 #324 공장초기화 실기 때 수행한다.

### OPCd 서브모듈 0b4dfe7 — DFK 사양 정합 (PR #365; wlan-opc PR #168~#175)

- wlan-opc gitlink 를 912c172 에서 0b4dfe7 로 올린다. 반영: Logout·idle auto-logout 뒤 indication config 유지(#160), Roaming SNR/RSSI 를 2바이트 int16 으로(-128 = 값 없음, #158), disconnect 에 마지막 CH 전달·RadioUp 은 associated 일 때만, zero-IP slot clear·idle refresh on receipt·off-segment 0x0012, ChangeIp ESSID 복원 표식·휘발 게이트웨이(/32 onlink)·NTP 적용(#161·#162), ChangeIp 후속(중단된 ESSID 적용 복원·idempotent address), indication/route 후속(이벤트 래치 RadioUp·disconnect CH 시드·no-interface 경로·Logout 시 in-flight slot clear), Reset 이 reboot policy 스크립트로 보드를 재부팅하고 ResetNotice 는 ack 뒤(#164), 리뷰 후속(연기된 IP 적용 시 구주소 세션 종료·SIGTERM 전용 reboot hand-off·InitComplete 순서).
- 와이어 포맷 변경(Roaming int16, off-segment 0x0012)은 DFK 클라이언트 쪽 호환 주의가 필요하다.

### 출하 토폴로지 보존·MAC 검증·초기화 복구 (#324·#234, PR #359)

- 프로비저닝된 출하 토폴로지 선택자를 영속화하고 공장초기화·롤백이 관련 파일을 함께 되돌린다(legacy eth0-ip 동작 유지).
- 새 netdev 를 만든 뒤 실제 적용된 MAC 을 검증하고 나서 station 서비스를 시작한다. status78 association/recovery 가드를 유지하고 FW cooldown 은 수락된 재시작 뒤에만 기록한다. 확인된 일반 초기화 종료 실패는 stale 표식이 있어도 복구한다.
- `wifi_event` 는 GARP 만 소비자인 엄격 불리언 설정에서도 켠다(GARP 기본값 OFF 유지). 소스 아카이브 회귀와 GARP 테스트의 비특권 실행 경로를 추가했다.
- wlan-opc 1908a1be 의 persistence admission/outcome 처리와 최신 완료 프로비저닝 백업 선택을 포함한다(이후 PR #360·#365 로 912c172·0b4dfe7 로 갱신).

### CONTEC SNMP MAC 원시 6바이트와 OPC AP MAC (#215, PR #360; wlan-opc#130)

- CONTEC 루트의 MAC 4개 OID 를 기존 pass_persist 의 octet/ASCII hex 로 원시 6바이트로 돌려준다. 결측·형식 오류는 6개 0바이트다. 자체 CanTops 루트는 DisplayString 계약을 유지한다.
- wlan-opc 를 912c172 로 고정해 AP 해제 통지의 MAC 누락 보완을 포함한다.

## 0.7.0 (2026-10-09)

> SemVer **minor** — FTP `quote`의 `wrst`를 제외한 모든 `w` 명령에 인터페이스를 필수로 받고 `0`/`1` 별칭을 지원한다. 기존 인터페이스·재부팅 명령의 계약을 유지하며 대응하는 `w` 명령을 추가한다.

### FTP quote 인터페이스 필수 계약 (#351, PR #341 후속)

- `wssid`, `wfreq`, `wconnect`, `wconnectraw`, `wstatus`의 첫 인자는 `mlan0`, `mlan1`, `0`, `1` 중 하나여야 한다. `0`은 `mlan0`, `1`은 `mlan1`로 변환하며, 누락하거나 잘못된 값을 주면 하위 명령 실행 전에 code 2로 거부한다. 기존의 인터페이스 생략 호출은 이제 실패한다.
- 인터페이스 뒤의 SSID·주파수 인자와 조회·설정·연결 응답 계약은 유지한다. 예를 들어 `quote wconnect 1 Office AP`는 `mlan1`에서 `Office AP` 연결을 시도하고, `quote wssid 0`은 `mlan0`의 저장 SSID를 조회한다.
- 인터페이스 한 개를 필수로 받는 `wgetifstate`, `wifcdown`, `wifcup`을 추가한다. 기존 핸들러를 호출하여 성공 응답, 실패 코드와 `ifcdown`의 FTP 제어 연결 보호를 유지한다. `wrst`는 인터페이스를 생략할 수 있으며, 지정하면 `mlan0`, `mlan1`, `0`, `1` 중 하나인지 검증한다. `quote wrst`와 `quote wrst 0` 모두 `rst`와 동일하게 장비 전체 재부팅을 요청하며, 잘못된 값이나 추가 인자는 code 2로 거부한다.
- 기존 `getifstate`, `ifcdown`, `ifcup`의 선택적 인터페이스·기본 `mlan0` 및 `rst`의 무인자 계약은 그대로다. 숫자 별칭은 `w` 명령에 적용한다.
- 내부·외부 배포용 FTP 프로토콜 문서와 payload·소스 아카이브 manifest를 동기화하고 필수 인터페이스, 숫자 별칭, 기존 응답·보호 동작의 실행 회귀 테스트를 추가했다.
- 기존 vsftpd의 ASCII 입력·8개 토큰·255바이트 제한과 `501`/`550` 응답 차이를 실기 결과로 문서에 구체화했다. FTP 자동 검증 프로그램 `scripts/qa/ftp_quote_verify.py`와 소켓 기반 회귀 테스트를 추가하여 입력 경계·오류 후 세션 유지·타임아웃 후 새 연결 검사를 반복하고 JSON으로 기록할 수 있다. 선택적 망 전환 모드는 목표 SSID·주파수를 실행 인자로 받아 실제 연결을 확인하고, 테스트 후 원래 SSID·주파수와 연결을 복원해 결과를 별도로 기록한다. 두 프로토콜 문서와 검증 프로그램·테스트를 소스 아카이브에 포함한다(PR #353 후속).

### OPCd 무선 설정과 복구 경로 보강

- OPCd의 NXP 무선 설정 적용 결과와 오류 원인을 구분하고, 설정 파일·드라이버·JSON 적용 실패 시 이전 상태로 되돌린다. 지원하지 않는 무선 설정은 실제 변경 전에 거부한다.
- OPCd는 systemd READY·watchdog 통지를 사용한다. 업그레이드 때 기존에 실행 중이며 설정 게이트가 허용한 OPCd를 새 ELF와 unit으로 교체하고, READY 실패를 설치 실패로 전달한다.
- 재부팅 정책은 호출 서비스와 독립된 systemd executor에서 실행한다. 진단 I/O 시간 제한을 적용하며 일반 자동 요청은 재부팅 횟수 기록 오류 시 종료 코드 14로 거부한다. 횟수 기록은 원자적으로 저장하고 기존 `--force` 긴급 복구 예외를 유지한다.
- logger·checker·firmware monitor의 진단 명령과 설정 쓰기 경로를 보강하고 실행 회귀 테스트를 추가했다. 실기 확인 범위와 실제 패키지 설치·HW watchdog 만료 등 미검증 범위는 릴리즈 검증 보고서에 구분한다.

## 0.6.9 (2026-10-02)

> SemVer **patch** — FTP `quote`에 저장 프로필 조회·설정 명령(`wssid`·`wfreq`·`wstatus`)을 추가하고 `wconnect` 계약을 SSID 전용으로 정리한다. `wlan-bridge` 서브모듈이 없는 소스에서도 bridge 없는 패키지를 빌드할 수 있게 하며, handshake 정체 재시도·공장 초기화 LED 상태·`wstatus` SSID 디코딩을 고친다.

### FTP quote 프로필 명령 정렬 (#339, #341)

- 신규 `quote wssid [mlan0|mlan1] [ssid words...]`는 인자가 없으면 저장 프로필의 첫 `network={}` SSID를 조회하고(quoted·hex 형식을 디코딩하며 빈 값이나 제어문자는 거부), 인자가 있으면 `wifi <iface> ssid`로 저장만 한다. 저장은 연결을 바꾸지 않으며 `wconnect`로 적용한다.
- 신규 `quote wfreq [mlan0|mlan1] [freq_or_channel...]`는 인자가 없으면 저장된 공통 `freq_list`를 쉼표 목록으로(없으면 `ANY`) 조회하고, 인자가 있으면 `wifi <iface> freq`로 저장한다.
- 신규 `quote wstatus [mlan0|mlan1]`는 저장 프로필이 아니라 현재 association을 `<ssid> <freq>` 한 줄로 응답한다. `wpa_state`가 `COMPLETED`가 아니면 code 8, 인터페이스 인자 오류는 code 2, 그 밖의 조회 실패는 code 7로 실패한다. 라이브 SSID는 `roam_policy.decode_wpa_ssid_text`로 디코딩하며, 디코딩에 실패하면 code 7이다.
- `wconnect`는 인터페이스(`mlan0`/`mlan1`, 생략 시 `mlan0`) 뒤의 모든 단어를 숫자 단어까지 포함해 하나의 SSID로 합친다. 주파수 인자는 받지 않으며 주파수는 `quote wfreq`로만 저장하므로, `wconnect`가 `wfreq`로 저장한 `freq_list`를 덮어쓰지 않는다(#341). 셸 CLI `wifi <iface> connect <ssid> <freq...>`는 바뀌지 않았다.
- 인자 없는 `wconnect`는 `FTPCMD_APPLY_CONF=1`로 저장 프로필을 다시 적재한다. 이미 단일 network가 `COMPLETED`이고 저장 SSID, 라이브 SSID, 공통 `freq_list`, 현재 주파수가 모두 일치하면 reconfigure 없이 연결을 유지하고 `SUCCESS`로 응답한다. 그렇지 않으면 `wssid`·`wfreq`로 저장한 변경을 reconfigure로 적용한다. 일반 `wifi connect`의 강제 재연결 동작은 유지한다.
- `wifi <iface> psk`·`key_mgmt` 변경은 `<iface>.credential-pending` 표식을 남겨, 자격 변경이 대기 중이면 `wconnect`가 already-associated 단축 경로를 타지 않게 한다. 프로필 reload 전에는 `reconfigure-grace` 표식을 갱신해 `wifi_checker`가 경쟁 재연결이나 재시작을 걸지 않게 한다.
- `wconnectraw`는 `wpa_cli -i <iface> status` 응답에 `id`가 없는 미연결 상태에서 `list_networks`를 조회해 `[CURRENT]` network 하나, 또는 `[DISABLED`가 아닌 network가 하나뿐일 때 그 network를 선택한다. 하나로 정할 수 없으면 code 1로 실패한다. 인터페이스 뒤 SSID 단어도 합쳐서 받는다.
- `wifi ... freq` 호출은 인자 전체를 로그에 남긴다.
- `docs/ftp_quote_protocol.md`를 재작성하고 `docs/ftp_quote_protocol_distribution.md`를 신설했다.

### wifi_checker handshake 정체 재시도 (#339)

- `wpa_state`가 `AUTHENTICATING`·`ASSOCIATING`·`ASSOCIATED`·`4WAY_HANDSHAKE`·`GROUP_HANDSHAKE` 중 같은 값에 `HANDSHAKE_STALL_SEC`(30초) 이상 머물면, supplicant를 재시작하지 않고 `wifi <iface> connect`로 직렬화된 재연결을 30초 간격으로 반복 요청한다. 종전에는 handshake 진행 중이면 상태와 무관하게 개입을 영구 보류했다.
- 상태가 바뀌면 stall 타이머를 다시 시작한다. `SCANNING`·`DISCONNECTED` 같은 AP 부재 상태는 기존처럼 unstable 윈도우당 한 번만 재연결을 요청하고 supplicant 자체 스캔에 맡긴다. 연결 복구, 인터페이스 소멸, `reconfigure` grace 구간에서는 stall 상태를 초기화한다.

### 공장 초기화 LED 상태

- `factory_reset.sh`에 `factory_reset_led_error`(status 점등, LAN/WLAN 소등)를 추가해 preflight·staging·`critical_failures`·`systemctl reboot` 실패를 포함한 모든 명시적 중단 경로에서 호출한다. 세 LED 전부 점등은 필수 검증이 통과한 뒤에만 한다. 종전에는 `critical_failures`로 중단하는 경우에도 성공과 같은 점등 상태가 먼저 켜졌다. LED sysfs 쓰기 실패는 reset 실패를 가리지 않는다.
- `wifi_factory_reset_test.sh`에 LED 쓰기 순서와 모든 실패 exit 경로 회귀 검사를 추가했다.

### wlan-bridge 서브모듈 없는 패키지 빌드 (#339)

- `build.sh`는 `wlan-bridge/wbridge`가 없으면 오류로 중단하는 대신 `WLAN_PACKAGE_NO_BRIDGE=1`로 bridge 빌드를 건너뛰고, 이전 전체 빌드가 남긴 `dist/wlan/usr/local/wlan-bridge`를 지운다. 패키지에는 `opt/wlan/config/no-wbridge` 표식을 넣고 `payload-manifest.txt`와 소스 아카이브 manifest에서 `wlan-bridge/` 항목을 제외하며, 패키지 stage의 `wifi_init_conf.json`에서 `wbridge.enabled`를 `false`로 둔다.
- `postinst`는 표식이 있으면 `wbridge.enabled=false`를 설정에 반영하고, `wifi_bridge@mlan0/mlan1` 서비스와 `wifi-stack.target.wants/` 링크, bridge 바이너리를 제거한다. `wifi_apply_enabled.sh`·`wifi_services.sh start`는 설정이 비활성화된 뒤에 실행하도록 순서를 옮겼다.
- `validate_release.sh`는 `PACKAGE_SOURCE_TREE`로 stage 소스 트리를 기준 삼고, bridge 없는 패키지에서는 bridge 파일·`wbridge` 바이너리 부재와 `wbridge.enabled=false`를 검사한다. `package_tar_test.sh`·`validate_release_test.sh`에 bridge 없는 산출물과 추출된 소스 아카이브 인식 검증을 추가했다. README에 이 동작을 한 단락 설명했다.
- 정규 릴리스 패키지는 bridge를 포함해 빌드한다. 빌드 전에 `git submodule update --init wlan-bridge`로 서브모듈을 준비한다.

## 0.6.8 (2026-09-29)

> SemVer **patch** — FTP `quote wconnect`를 SSID 전환과 실제 연결 완료 응답까지 확장하고, 시험용 raw 경로와 phase 타이밍을 추가한다. `link.json`의 managed-STA SSID 누락과 wlan-opc 후속 결함을 고치며, imx93 드라이버 payload를 `wlan-driver-v2` `522f9ed` 기준으로 갱신한다.

### FTP quote 무선 전환 확장 (#337)

- `quote wconnect [mlan0|mlan1] [ssid words...]`에서 인터페이스를 생략하면 `mlan0`을 사용한다. 인터페이스 뒤의 모든 단어는 숫자 단어를 포함해 하나의 SSID로 합쳐지며, 주파수 인자는 받지 않는다. 주파수는 `quote wfreq`로 저장한 뒤 `wconnect`로 적용하고, `wconnect`는 기존 공통 주파수 정책을 보존한다.
- 정식 경로는 SSID와 기존 공통 `freq_list`를 canonical conf에 영속 저장한 뒤 전체 profile을 `reconfigure`한다. PSK·`key_mgmt`·legacy `scan_freq`가 supplicant 메모리와 디스크에서 어긋나지 않게 하고, fresh `CONNECTED` 이벤트와 `COMPLETED` 상태의 SSID·ID·주파수 착지를 확인한 뒤 응답한다.
- Mode A 또는 실제 다중 `network={}` topology에서 명시적 SSID 호출은 모든 블록의 identity를 한 값으로 덮어쓰지 않도록 `FAIL code=1`로 거부한다. 인자 없는 재연결은 enabled network를 유지하고 supplicant가 선택한 ID의 fresh association을 확인한다.
- 시험용 `wconnectraw`는 현재 network ID에 `set_network ... ssid`와 `reassociate`만 제출하고 즉시 반환한다. 응답 성공은 명령 접수만 의미하며 실제 연결 완료나 영속 적용을 뜻하지 않는다.
- `wconnect`와 `wconnectraw` 응답은 `SUCCESS` 또는 `FAIL code=N`으로 단순화했다. dispatch·인자 파싱·profile reload·disconnect/connect·association 검증·reply 구간은 동일 trace의 rsyslog 타이밍으로 남긴다.
- `docs/ftp_quote_protocol.md`에 전체 quote 명령 형식, 응답 코드, 안전 가드, 타이밍 로그와 다중 topology 제약을 정리했다.

### managed STA SSID 및 wlan-opc 반영

- managed STA의 `iw <iface> info`에는 SSID가 없으므로 `wifi_logger_link.py`가 이미 수집하는 `wpa_cli status`의 `ssid=`를 디코딩해 `link.json`의 `info.ssid`를 복구한다. OPC device-info의 ESSID가 비던 문제를 추가 subprocess 없이 해결했다(#336).
- wlan-opc를 `28f4a5a`로 갱신했다. 저장 큐 포화 시 UDP 루프 블로킹을 줄이고, 동작하지 않던 nl80211 managed-STA SSID 폴백을 제거하며, 폭주 임계에 진입 80%·해제 70% 히스테리시스를 적용한다.

### imx93 드라이버 payload 갱신

- `wlan-driver-v2` source commit을 `53cfcf3`에서 `522f9ed`로 갱신했다. 핵심 드라이버 변경은 `c0d0de7`(`fix(moal): preserve txpwrlimit private-command ABI`)이며, 내부 `pt_base_version` metadata가 기존 private-command wire 응답에 섞이지 않도록 한다.
- `moal_imx93.ko` SHA-256은 `898b6d1594e82039a1157b9cb17958e21dc19f87b266936088637aedd9f57fcb`다. `.ko` 자체는 외부 supplied output으로 유지하고, `DRIVER_COMPONENTS.sha256`과 `DRIVER_MANIFEST.md`에 최종 source commit·component identity를 기록한다.

## 0.6.7 (2026-09-14)

> SemVer **patch** — 출하 `rate_adapt` 기본값을 `70/90` 에서 `40/65` 로 바꾼다. 근거는 regime 별로 세기가 다르다 — 부트 게이트 조건의 light arm(15/15)에서는 FW 가 `70/90` 을 트래픽 2~3 초 뒤 `40/65` 로 덮어쓰고 그 값이 실사용 상태이므로 **그 arm 들에서는 두 설정의 귀결이 같다**(전환 관측). light 라고 항상 그렇지는 않다 — 조사 문서 §12.8 참조. 무거운 트래픽에서는 `70/90` 이 살아남고 선택 rate 가 45.53 vs 45.65 Mbps 로 나왔으나 **그 비교는 미해결**이다 — 설정당 1 회 측정이었고 허용오차 1.39 가 잡음에 대해 검증되지 않았다(아래 2026-09-14 정정). 기본값 변경은 **light regime 근거만으로** 유지된다. **신규 설치·factory reset 한정** — 기존 기기는 의도적으로 손대지 않는다.

### FW 가 정적 rate_adapt pair 를 덮어쓴다 (실측)

- 캠페인 3건, 총 17 arm, 부팅마다 fresh FW 다운로드, 배경 WLAN 서비스 9종 정지, 60 초 트래픽, `rate_adapt_cfg` 를 50ms 로 조밀 폴링했다. 측정 요약은 `docs/rate_adapt_cfg_investigation_2026-09-12.md` §12. 원시 trace 와 arm 별 audit 는 빌드 호스트의 `release/rate-*-20260914-*/` 에만 있고 저장소에는 넣지 않는다(`release/` 는 gitignore).
- **트리거는 association 이 아니라 집계 Tx 트래픽**이다. 송신 개시 2~3 초 후 50~60ms 창 안에서 단일 계단으로 바뀐다. 2026-08-31 재검증이 재현하지 못한 이유가 이것이다 — 당시 자극은 association 5 회뿐이었다.
- **설정 `LOW` 가 지배하고 `HIGH` 는 무관**하다. `HIGH=90` 이 전환 arm(`70/90`)과 무전환 arm(`58/90`·`55/90`·`50/90`) 양쪽에 나타난다.
- **경계는 링크 상태에 따라 움직인다.** 가벼운 트래픽에서 `58<LOW<=60`, 몇 시간 뒤 더 나쁜 링크에서 58 이하, 무거운 트래픽(1000pps/1400B)에서 `75<LOW<=80`. 고정 상수가 아니다.
- **도착값은 대개 `40/65` 다** — 그러나 불변은 아니다. 출발값 5 종(`70/90`x14, `58/90`, `60/80`, `65/90`, `80/90`)에서 관측된 전환 18 회는 전부 `[40,65]` 였으나, 후속 시험에서 `60/90` 이 **`[30,50]`** 으로 착지하는 반례가 나왔다(아래 정정 참조).
- **덮어쓴 값은 실사용 상태다.** `mlanutl getdatarate` 를 200ms 로 표본화해, `70/90` 으로 설정해 `40/65` 로 덮어써진 인터페이스의 선택 전송 rate 평균이 58.66 Mbps 로 진짜 `40/65` 설정(58.11)과 구분되지 않고 `40/90`(53.95)과는 명확히 달랐다(사전 선언 허용오차 1.39, MCS 히스토그램도 독립적으로 일치). 표시만의 문제가 아니다.
- **dynamic(`0xff/0xff`)과 FW 기본값 상태는 면제**다. SET 을 한 번도 받지 않은 상태는 967/967 표본 전부 dynamic 을 유지했다. 정적 pair 만 덮어써진다.
- **무거운 트래픽에서는 `70/90` 이 덮어써지지 않는다**(경계가 `75<LOW<=80`. 설정 `70/90` 인 heavy arm 은 3 개 모두 무전환이고, 이 절이 비교한 §12.9 의 두 arm 도 각각 무전환). 그 regime 에서 두 설정을 직접 비교한 결과 **선택 rate 가 구분되지 않았다** — `70/90` 45.5300 Mbps {MCS4:108, MCS5:109} vs `40/65` 45.6498 Mbps {MCS4:106, MCS5:111}, 차이 0.1198 Mbps 로 사전 선언한 허용오차 1.39 Mbps 의 약 1/12 다. 두 arm 모두 전환 0 회로 각 설정이 창 전체에서 live 였다(PR #332 Codex P1 지적에 대한 실측 답변). **[정정 2026-09-14, PR #335 Codex P1]** 이 항목은 원래 이를 "regime 별로 각각 확인된 중립"이라고 불렀다. 그 표현은 과대주장이다 — 이 비교는 설정당 1 회 측정이고 허용오차 1.39 가 잡음에 대해 검증되지 않았다. 설정 내 산포를 재 보니(5 번째 캠페인) light 프로파일에서 최대 3.83 Mbps 였고, 이는 관측된 차이 0.1198 보다 훨씬 크다. 따라서 heavy regime 비교는 **미해결(반복 측정 대기)** 이며 두 설정이 같다는 증거도 다르다는 증거도 없다. 상세는 조사 문서 §12.11.
- **연결 중 재설정은 불가**하다. 연결 상태 SET 은 출력만 바뀌고 즉시 GET 은 덮어쓴 값을 그대로 반환한다(벤더 계약도 pre-association 한정). 따라서 모니터링 기반 자동 교정은 성립하지 않는다 — `fwcfg_watch` 는 관측·경고 용도로만 쓴다.

### 출하 기본값 `40/65` (신규 설치 한정)

- `dist/wlan/opt/wlan/config/wifi_init_conf.json` 의 `mlan0`·`mlan1` `rate_adapt.low_thresh` 70→40, `high_thresh` 90→65. `mode`(1)·`interval_ms`(100)·`enabled`(true) 는 그대로다. `docs/wifi_init_conf.schema.json` 의 해당 `default` 4 개도 같이 옮겼다(값 범위 `0..100|255` 는 변경 없음, 검증기의 `low<high` 요구도 충족).
- **기존 기기는 바뀌지 않는다.** `DEBIAN/postinst` 의 JSON deep merge 는 "새 키는 기본값에서 추가, 기존 키는 사용자 값 유지" 규칙이고 `low_thresh`/`high_thresh` 는 이미 모든 배포 기기에 존재한다. 마이그레이션은 **의도적으로 넣지 않았다** — 부트 게이트 조건의 light arm 에서는 귀결이 같았고(15/15, 중간 트래픽은 arm 1 개), heavy 트래픽에서는 `70/90` 이 살아남으므로 차이가 있을 수 있으나 **그 차이를 우리가 측정하지 못했다**. 경계 하한이 미측정이므로 경계가 70 위에 앉는 세션에서는 light 에서도 동작 변경이다(아래 2026-09-14 정정, 조사 문서 §12.8). 즉 근거 없이 사이트가 의도적으로 넣은 값을 덮어쓰지 않는다는 뜻이다. 종전에 적었던 "기존 기기는 이미 실질적으로 `40/65` 로 동작하고 있어 이득이 없다"는 heavy regime 에서 거짓이므로 철회한다.
- **기존 기기를 전환하려면** 운용자가 `wifi <iface> rate 1 40 65 100` 으로 JSON 을 바꾸고 **재부팅**한다(적용 시점이 boot 이고 연결 중 SET 은 먹지 않는다). 부트 게이트 조건의 light arm(15/15)에서는 전환하지 않아도 동작이 같고 설정 표기만 실제와 달라졌다. heavy 트래픽에서는 `70/90` 이 살아남으므로 **동작이 다를 수 있으며 그 차이는 미측정**이다. 경계 하한이 미측정이므로 경계가 70 위인 세션에서는 light 에서도 동작이 다를 수 있다.
- 근본 수정은 FW 몫이다. 벤더 요청서는 `docs/rate_adapt_cfg_nxp_request.md` 에 질문 8 개로 정리돼 있다(무엇과 비교하는지, `40/65` 가 명명된 프로파일인지, 정적 pair 가 override 되는 것이 의도인지 등).

### 정정 (2026-09-14 후속 시험, 4 번째 캠페인)

`release/rate-txpwr-inverse-20260914-c38b243a` (4 arm, 부팅마다 fresh FW, 연결 전 부트 드롭인 게이트,
Tx 전력을 레버로 사용). 위 절의 두 주장을 정정한다.

- **착지값 불변은 거짓이다.** `60/90` 이 단일 계단으로 **`[30,50]`** 에 착지했다(50ms 폴링 1009 표본,
  `[40,65]` 경유 없음). 전 캠페인 표본 시퀀스 전수 재계수 결과 48 arm 중 전환 21 회이고
  `[40,65]` 20 회 + `[30,50]` 1 회, **21 회 모두 단일 계단**이다. 따라서 `[40,65]` 는 지배적 착지값일
  뿐 유일한 값이 아니다.
- **`HIGH` 무관은 전환 여부에만 적용된다.** 같은 `LOW=60` 이 `HIGH=80` 에서는 `[40,65]`,
  `HIGH=90` 에서는 `[30,50]` 로 갔다. 착지값에는 `HIGH` 가 관여한다.
- **2026-08-31 의 `30/50` 관측은 실재였다.** 아래 "문서 정정" 절과 가이드 §11.5 는 그 관측을
  "미재현"으로 설명해 치웠으나, `30/50` 은 재현됐다. 당시 자극(association 5 회)이 트리거를
  만들지 못했을 뿐 값 자체는 허구가 아니었다.
- **경계가 링크 품질을 따른다는 첫 통제 인과 증거.** 같은 `LOW=60` 에서 기본 전력(재시도/MPDU
  0.7225)은 전환했고 2 dBm(0.0050, 약 145 배 개선)은 전환하지 않았다. 즉 경계가 기본 전력의
  `<60` 에서 2 dBm 의 `60<LOW<=70` 으로 **올라갔다**. 종전 근거는 "몇 시간 뒤 더 나쁜 링크"라는
  기회적 관측뿐이었다.
- **부수 관측**: 이 근거리 링크(-48 dBm)에서 Tx 전력 저감은 링크를 **개선**한다(기본 20 dBm 이
  최악: 재시도/MPDU 0.68~0.72 vs 2 dBm 0.005~0.013). 20/2/20/2 교대 실행으로 순서 교란을 배제했다.
- **설명되지 않은 사실**: `LOW=60` 이 `LOW=70` 보다 **더 빨리** 전환했다(0.24s vs 2.90s). 낮은 임계가
  만족하기 쉬우므로 직관과 반대다. 자체 모델은 이미 2 건 반증됐으므로 수정 모델을 제안하지 않고
  벤더 질문으로 넘긴다.

출하 기본값 `40/65` 자체는 유지한다 — 이 정정은 착지값·`HIGH` 적용범위에 대한 것이고, 부트 게이트 조건 light arm 의 전환 관측(15/15, 덮어써지므로 그 arm 들에서는 귀결이 같다)에는 영향이 없다. heavy regime 비교의 상태는 아래 2026-09-14 정정을 참조한다.

### 현장 튜닝 가능값 검증 (2026-09-14, 5 번째 캠페인)

`release/rate-tune-4560-20260914-384f81e5` (8 arm, 4 설정 x 2 반복, arm 마다 fresh FW, 연결 전 부트 드롭인 게이트,
light 프로파일 60 초 창, `getdatarate` 200ms 표본화). 출하 기본값은 `40/65` 를 **유지**한다.

- **`45/60` 과 `50/70` 은 시험한 랩 링크에서 덮어써지지 않았다.** 각 2 회 독립 부팅에서 전환 0 회로 재현됐다.
  이로써 `LOW<=55` 설정의 무전환 arm 이 **15 개**가 됐다 — `40/65` x4, `40/90` x3, `45/60` x2,
  `50/70` x4, `50/90` x1, `55/90` x1 (합 15, 이 중 1 개만 heavy 프로파일). 같은 조건에서 전환이
  관측된 arm 은 0 개다. `45` 는 이번에 처음 시험된 값이다.
  **이것은 현장 보증이 아니다** — 경계 하한이 미측정이므로(아래 주의 항목) 랩보다 나쁜 현장
  링크에서는 덮어써질 수 있다. 조사 문서 §12.11 과 같은 범위 한정을 쓴다.
- **성능 차이는 이 계기로 분해되지 않았다.** 사전 등록한 계기 교정이 실패했다 —
  같은 설정의 두 측정 산포(최대 3.8326 Mbps, `45/60`)가 기준 설정쌍 간격(`40/65` vs `40/90`
  = 3.4684 Mbps)보다 크다. 따라서 설정 간 성능 차이를 주장하지 않는다. 분해에는 창을
  300 초 이상으로 늘리고 설정당 3 회 이상 반복해야 하며 약 2 시간이 든다.
- **출하 기본값을 `40/65` 로 유지하는 근거**: 성능으로는 후보들을 가릴 수 없으므로 남는 근거가
  ⓐ light 에서 관측된 최저 경계(58) 대비 여유가 가장 크고(18 포인트 vs `45/60` 13, `50/70` 8 — 증명된 하한이 아니라 관측값 기준이며 heavy 경계는 `75<LOW<=80` 로 별개),
  ⓑ 전환이 일어나는 조건에서는 FW 자신의 착지값이어서 설정 표기와 실제 동작이 일치하고(heavy 처럼 전환이 없는 조건에서는 착지가 없으므로 이 근거가 적용되지 않는다), ⓒ 설정 내 산포가 가장 작다
  (0.4376 vs `45/60` 3.8326)는 것이다. `45/60` 은 측정으로 뒷받침되지 않는 동작점이다.
- **주의**: 경계 하한은 여전히 미측정이다. 이 랩 링크에서 무전환이라는 사실이 더 나쁜 현장
  링크에서의 무전환을 보장하지 않는다(Tx 전력으로는 링크를 악화시킬 수 없어 시험 불가).

### 문서 정정

- `docs/wifi_init_conf_guide.md` §11.5 에 2026-09-14 정정 노트를 추가한다. 기존 2026-08-31 노트("30/50 복귀 미재현")는 **그 자극(association 5 회)에 대해서만** 사실이므로 지우지 않고 남기되, 값 자체를 부정하는 뜻이 아니라는 단서를 붙인다 — `30/50` 은 후속 시험에서 재현됐다(위 정정 참조).
- `docs/wifi_init_conf_webui_handoff.md` 의 `rate_adapt.low_thresh`/`high_thresh` 기본값 행과 `interval_ms` 행의 트리거 설명을 고친다.
- 코드·테스트의 `70/90` 은 그대로 둔다. `scripts/qa/test_fwcfg_watch.py` 의 `RATE_ADAPT_STATIC` 은 mlanutl 출력 파서를 고정하는 실측 샘플이고, `wifi_fw_config_test.sh` 의 `70/90` 은 자체 fixture 다 — 둘 다 출하 기본값과 무관하다.

## 0.6.6 (2026-09-04)

> SemVer **patch** — ftpcmd 핸들러가 도는 PID 네임스페이스에서 `wifi connect` 의 재연결 이벤트 모니터가 남의 `/proc` 을 보던 것을 바로잡는다. FTP `quote wconnect` 가 같은 입력에 200 과 550 을 오가던 원인이다.

### PID 네임스페이스에서의 모니터 신원 판정 (#297 / #298)

- vsftpd 는 커넥션마다 ftpcmd 핸들러를 별도 PID 네임스페이스에서 실행하지만 `/proc` 은 재마운트하지 않아 호스트 것이 그대로 보인다. 그래서 `connect_event_monitor_start` 의 `/proc/<pid>/stat` 신원 고정이 네임스페이스 PID 를 호스트 프로세스에 대조했다.
- 실측(cts-wlan 0.6.5): 핸들러의 `$$` 는 4, 호스트 PID 는 63895, `/proc/4/comm` 은 `kworker/R-rcu_g`. 부모 판정이 무관한 커널 스레드와 잘못 일치했고, `wpa_cli -B -P` 가 pidfile 에 쓴 네임스페이스 PID(26·50)는 호스트에 없어 `failed to attach reconnect event monitor` 로 `exit 7` 이 났다. 보드는 프로세스가 163개뿐이라 부재가 흔하고, 그래서 같은 명령이 200(우연 통과)과 550 을 오갔다.
- `connect_monitor_proc_is_local` 이 `$$` 와 `/proc` 이 보고하는 자기 PID 가 같은지 한 번 판정한다. 커맨드 치환은 자기 자식을 보고하므로 builtin + 리다이렉션으로 읽는다.
- `/proc` 이 우리 것이면 기존 시작 토큰 고정을 그대로 쓴다 — SSH 경로 동작은 바뀌지 않는다. 남의 `/proc` 이면 얻을 수 없는 보장을 흉내내지 않고 `kill -0` 생존 확인으로 내린다. `kill` 은 이 네임스페이스에서 해석되므로 탐지도 시그널도 네임스페이스 밖으로 나가지 않는다.
- 테스트는 `unshare -Upf` 로 같은 조건을 만든다. 프로세스가 많은 빌드 호스트는 낮은 네임스페이스 PID 가 우연히 존재해 조건이 성립하지 않으므로, 자식이 호스트에 없는 번호를 받도록 PID 를 미리 소진하고 그래도 조건이 안 되면 통과시키지 않고 skip 한다. 수정을 되돌리면 두 케이스 모두 실패한다(양쪽 arm 확인).

## 0.6.5 (2026-09-04)

> SemVer **patch** — `wifi connect` 의 stdout 첫 줄을 ASCII 로 고정하고, 다중 network 블록(모드 A)에서 인자 없는 재연결이 supplicant 가 고른 다른 블록에 착지해도 성공으로 판정한다. 0.6.4 항목에 없던 factory reset 콘솔·print.py 변경(#290)도 여기에 적는다(2026-09-04 이후의 0.6.4 빌드에는 이미 포함).

### wifi connect 첫 stdout 줄 ASCII 화 (#292 / #294)

- `wifi <iface> connect` 의 첫 stdout 줄은 ftpcmd `wconnect` 의 `200` 응답 본문이 된다. vsftpd 는 비ASCII 바이트를 `?` 로 살균하므로 `freq_list 유지` · `없음` · em-dash 가 `??????` 로 도착했다(cts-wlan 실측 2026-09-04).
- `(global/block freq_list kept: ...)`, `(no frequency restriction)`, `no ssid given - reassociating ...` 로 바꾼다. stderr 의 한글 안내는 FTP 응답에 실리지 않으므로 그대로 둔다.

### 다중 network 블록에서 인자 없는 connect 의 착지 판정 (#293 / #294)

- 모드 A(`generate_network_blocks=true`) 또는 실제 다중 블록 conf 에서는 REASSOCIATE 뒤 supplicant 가 enable 된 모든 블록 중 best BSS 를 고른다(로밍 데몬이 cross-SSID `select_network` 뒤 `enable_network all` 로 복원하므로 시작 시점 id 에 머문다는 보장이 없다). 종전에는 그 id 를 target 으로 못 박아 다른 블록에 COMPLETED 로 붙어도 15초 뒤 exit 8 을 냈고, FTP `wconnect` 는 550 이 됐다.
- 이제 다중 블록에서는 fresh CONNECTED event 가 가리킨 id 의 COMPLETED 를 성공으로 본다(`associated: ssid=... id=N`). 이벤트 없는 stale COMPLETED 는 여전히 exit 8, SSID 인자 지정은 여전히 exit 1 거부, 단일 블록(모드 B) 판정은 불변.
- 실행 기반 테스트 `usr/local/scripts/tests/test_wifi_connect_cli.py` — 스텁 `wpa_cli`(데몬 모드·CONNECTED 이벤트·착지)와 `install` 스텁으로 핸들러를 실제 실행한다. 실기: cts-wlan 에서 jhw_wlan_ 파킹 → 인자 없는 connect → jhw_wlan 착지 exit 0 재현.

### factory reset 콘솔·print.py (#290)

- `factory_reset.sh` 진행 표시를 81줄에서 `[factory] reset 100% (40/40) ... done` 한 줄로 줄이고, `print.py` 에 CR 규칙과 단위테스트 10건을 추가한다. 빌드 도구 기본값 반전(`--release` 명시)·게이트 진행 표시는 패키지 외 변경.

## 0.6.4 (2026-09-03)

> SemVer **patch** — vsftpd 의 quote 커맨드 핸들러를 이미지에서 이 패키지로 옮긴다. 기존 이미지에 deb 만 얹는 배포 경로에서 핸들러가 오지 않던 갭을 메운다.

### ftpcmd 핸들러를 패키지 소유로 이관

- 종전에는 meta-cts-wlan 의 `ftpcmd-handlers` 레시피가 `/opt/ftpcmd/bin` 을 채웠다. 이미지를 새로 구워 플래싱하는 경로에서는 문제가 없지만, **기존 이미지에 `wlan-proc` + `vsftpd` 만 설치하는 배포 경로에서는 핸들러가 오지 않는다.** vsftpd 는 `ftpcmd_enable=YES` / `ftpcmd_dir=/opt/ftpcmd/bin` 인 채로 뜨고, 디렉터리를 채우는 것이 없어 `quote rst` / `ifcup` / `ifcdown` 이 전부 `550` 이 된다.
- `rst` / `ifcup` / `ifcdown` / `wconnect` 4종을 `dist/wlan/opt/ftpcmd/bin` 으로 옮긴다. `dpkg-deb --build --root-owner-group` 과 `chmod -R a-s,go-w` 덕에 vsftpd 가 요구하는 root:root · 그룹/기타 쓰기 불가 조건이 빌드에서 자동 보장된다.
- `Conflicts` / `Replaces` 에 `ftpcmd-handlers` 를 추가한다. 그 패키지가 이미 설치된 기기에서 같은 경로를 덮으면 dpkg 가 거부하므로 대체 관계를 선언해야 한다.
- `Depends` 에 `vsftpd` 와 `iproute2` 를 추가한다. 핸들러를 실행하는 주체가 vsftpd 이고, `ifcup` / `ifcdown` / `wconnect` 가 `ip` 를 쓴다.

### wconnect — wifi 재연결 핸들러 (신규)

- `quote wconnect [iface] [ssid]` 가 `wifi <iface> connect [ssid]` 를 부른다. **패스프레이즈는 FTP 를 타지 않는다** — `wifi connect` 는 SSID 만 받고 보드의 wpa_supplicant 프로필에 있는 PSK 를 그대로 쓴다.
- 이름이 `connect` 가 아닌 이유: vsftpd 는 `GET` / `POST` / `HEAD` / `OPTIONS` / `CONNECT` 를 HTTP 교차 프로토콜 공격으로 보고 **제어 연결을 끊는다**. 그 검사가 핸들러 디스패치보다 먼저 돈다(`postlogin.c:443-451` 이 `452` 행의 `vsf_extcmd_try` 보다 앞).
- 핸들러가 받는 PATH 는 `/usr/sbin:/usr/bin:/sbin:/bin` 으로 `/usr/local/bin` 이 없다. 그래서 `wifi` 를 절대경로로 부른다 — 실행 파일 위치를 옮기면 조용히 죽는다.
- 제어 연결이 타는 인터페이스는 재연관을 거부한다(exit 3). 응답이 핸들러 종료 뒤에 쓰이므로 그 인터페이스를 끊으면 응답을 잃고 조작자가 갇힌다.
- 다중 network topology conf(`# >>> wifi_extra_ssid` sentinel 또는 network 블록 2개 이상)에서는 `wifi connect <ssid>` 가 `wifi_wpa_conf_is_multi_topology()` 가드에 막혀 exit 1 로 끝나고 conf 는 건드려지지 않는다. SSID 인자 없는 재연결은 두 경우 모두 동작한다. 현 시점에 다중 topology 에서의 SSID 전환은 요구되지 않으므로 그대로 둔다.

### getifstate — 인터페이스 상태 조회 핸들러 (신규)

- `quote getifstate [iface]` 가 `<iface> UP` 또는 `<iface> DOWN` 한 줄을 돌려준다. 인자가 없으면 `mlan0`.
- **응답 모양은 호환 계약이다.** 이 보드가 대체하는 FXE3000 카드가 `200 ath0 UP` / `200 ath0 DOWN` 로 답하고 상위 툴이 그 한 줄을 파싱한다. 그래서 같은 모양 한 줄만 내보내고 다른 출력은 붙이지 않는다(`ifcup` 이 `ip -o link show` 를 덧붙이는 것과 다르다).
- 판정은 **관리 플래그**(`/sys/class/net/<if>/flags` 의 IFF_UP)다. `ifcup` / `ifcdown` 이 토글하는 축이고, 레퍼런스 기록도 `IFCUP` 직후에 곧바로 `UP` 을 보고한다.
- `operstate` 를 쓰지 않는 이유는 실측이다 — 온타겟에서 `lo` 는 `operstate=unknown` 인데 IFF_UP=1 이고, bridge 인터페이스는 `ip link set up` 직후에도 `operstate=unknown` 이었다. operstate 로 판정했으면 두 경우 모두 UP 을 놓친다.
- 인자 검증·존재 확인·exit code 관례는 `ifcup` / `ifcdown` 과 동일하다(잘못된 이름·없는 인터페이스 = exit 2).

### opc_wlan_apply.sh `freq none` — 미설정 SCAN band 밴드락 제거 (#111)

- opcd 가 미설정 SCAN Frequency Band(0xFFFF)를 "밴드락 없음" 으로 적용할 때, 종전에는 지원 대역 채널 전부를 열거해 근사했다. 이 집합은 Rev1.01 비트표(5GHz ch165)에서 끝나 장치 라이브 채널표(ch169+)보다 좁아, "미설정" 인데도 상위 채널이 잠긴 채 남았다.
- `opc_wlan_apply.sh` 에 `freq none`(및 `freq ""`) 형식을 추가한다 — 전역·블록 `freq_list` 와 legacy `scan_freq` 를 전부 삭제하고 `wpa_cli reconfigure` 로 밴드락을 완전히 해제한다. opcd 는 미설정 band 에서 센티널 `"none"` 을 보낸다(wlan-opc #117).
- **동작 변경**: `freq ""` + ssid 는 종전 "SSID-only(밴드락 보존)" 에서 "밴드락 제거 + SSID" 로, `freq ""` 단독은 usage 오류(exit 2)에서 제거로 바뀐다. opcd 는 정수 MHz 목록 또는 소문자 `none` 만 보내므로 실운영 경로에는 영향이 없다(`freq NONE` 등 변형은 방어적으로 exit 2 거부).

## 0.6.3 (2026-09-02)

> SemVer **patch** — NSS 제한의 강제 지점을 `mcs_tier` 에서 `antcfgnss` 니블로 옮기고, 부팅 scan profile 게이트를 wedge 와 인과가 확인된 `antcfg` 축으로 좁힌다. 미반영 FW 설정 축을 `wifi <iface> info` 에서 확인할 수 있다.

### NSS 제한을 antcfgnss 니블로 위임 (#246)

- `mlanutl mcstiercfg ht` 는 이름과 달리 HT 전용이 아니다. `antcfgnss=0x2222`(양 밴드 rx=2 tx=2)로 니블 제약을 걷어낸 뒤 `ht` 만 바꿔 실측하면 VHT·HE 의 TX NSS 까지 함께 내려간다 — VHT `ht15 → NSS2 144.4M` / `ht7 → NSS1 72.2M`, HE `ht15 → NSS2 720.6M` / `ht7 → NSS1 360.3M`. 레이트가 정확히 절반이 된다(driver-v2#41).
- 종전 제품값 `antcfgnss 0x2121` + `ht 7` 은 NSS1 을 ht 티어와 Rx 니블 양쪽에서 만들고 있었다. 역할을 분리해 `mcs_tier` 는 순수 MCS 상한만 담당(`ht 15`)하고 NSS 제한은 `antcfgnss` 니블(`0x1111` = 양 밴드 Tx1/Rx1)이 전담한다. 광고 Rx NSS1 intent 는 그대로이므로 p149.115 scan wedge 회피 성질은 유지된다(Tx 는 2→1 로 더 좁아진다).

### 부팅 scan profile 게이트 축소 (#248)

- `wifi_fw_validate_product_scan_profile` 이 10개 키의 정확 일치를 요구했다. `wifi_init_conf.json` 은 현장 조정 가능한 파일이라, 정당한 튜닝이 매 부팅 `local0.err` 를 만들어 진짜 위반이 그 안에 묻혔다.
- 검사를 wedge 와 인과가 확인된 축으로 한정한다 — `mlan0/mlan1 antcfg` 비활성 + `mlan1.antcfgnss` 비활성. 광고 Rx NSS 1SS 제한 단독으로는 wedge 가 재현되지 않았고(`docs/ant_rx_nss_scan_gate_2026-08-25.md:100`), `mcs_tier` 는 wedge 와 인과가 없다.
- 문서 5곳이 `c5f1bdd` 이전의 fail-closed 동작("불일치 시 association 중단")을 서술하고 있어 실제 동작(재시도 후 로그 + 미반영 마커, association 계속)으로 정정했다.

### 미반영 FW 설정 축을 wifi info 에 노출 (#251)

- `/run/wifi/fwcfg_unapplied_<iface>` 기록을 읽는 코드가 없어 기록이 아무 데도 닿지 않았다. `wifi_fw_unapplied_read()` 를 신설하고 `wifi <iface> info` 에 `[FW Config Unapplied]` 섹션을 추가한다.
- 특히 `antcfg` 를 physical 1-path 로 켜면 scan 을 반복하다 비결정적 시점에 조용히 Tx 가 멎는다 — disconnect 도 auth error 도 FW reset 도 없이 `COMPLETED` 를 유지한 채다. 부팅 로그 한 줄이 유일한 단서였다.

### QA 하니스 (#242 / #243)

- `product_wifi_bgscan_soak.sh` cleanup 이 test-only bgscan drop-in 을 아티팩트로 백업한 뒤 제거한다. `/etc` 의 게이트와 `/run` 의 조건 파일이 분리돼 있어, 남겨두면 재부팅부터 `wifi_bgscan` 이 영구히 fail-closed 됐다.
- QA 러너 5종이 `100644` 로 커밋돼 있어 파괴적 러너의 안전 계약 테스트 17건이 신선한 체크아웃에서 항상 실패했다. 실행 비트를 부여해 되살린다.

## 0.6.2 (2026-09-01)

> SemVer **patch** — 상위 툴용 FTP 계정 `admin` 의 SSH 로그인을 차단한다. FTP 경로(vsftpd 로컬 로그인 + `/opt/ftpcmd/bin` 디스패치)와 로그인 셸은 그대로이므로 상위 툴 동작에는 영향이 없지만, `admin` 으로 SSH 셸에 붙던 경로는 사라진다.

### admin 계정 SSH 차단 (sshd 드롭인)

- `admin` 은 상위 툴의 FTP 제어 전용 계정이다 — vsftpd 로컬 로그인과 `/opt/ftpcmd/bin` 의 `rst`/`ifcup`/`ifcdown` 디스패치가 그 용도다. 비밀번호가 상위 툴 규격으로 고정된 값이라, SSH 셸까지 열어두면 **알려진 자격증명만으로 uid 1000 셸을 얻는 경로**가 된다. 온타겟 실측에서 `sshd_config` 에 `AllowUsers`/`DenyUsers` 가 없어 이를 막는 것이 아무것도 없었다.
- payload 에 `/etc/ssh/sshd_config.d/10-wlan-admin.conf`(`DenyUsers admin`)를 추가했다. `sshd_config` 의 `Include /etc/ssh/sshd_config.d/*.conf` 가 이를 읽는다.
- **로그인 셸은 바꾸지 않는다.** `/sbin/nologin` 으로 바꾸는 방식은 vsftpd 의 `pam_shells` 가 `admin` 을 거부하게 만들어 `/etc/shells`(base-files 소유)까지 함께 고쳐야 하고, 이미 `admin` 이 있는 기기에는 postinst 의 계정 생성 가드(`id admin` 분기)에 막혀 적용되지 않는다. `DenyUsers` 는 계정 존재 여부와 무관하게 걸리므로 **기존 기기에도 적용**되고, 시리얼 콘솔 복구 경로도 그대로 남는다.
- sshd 는 socket-activated 다(`sshd.socket` + `sshd@.service`; `sshd.service` 는 not-found). 연결마다 설정을 새로 읽으므로 reload/restart 가 필요 없고, 설치 중 기존 SSH 세션도 끊기지 않는다.
- postinst 는 드롭인 배치 후 `sshd -t` 로 한 번 검사하고 실패하면 드롭인을 제거한다. 드롭인이 sshd 설정을 깨뜨리면 그 다음 연결부터 **모든** SSH 가 거부되어 원격 복구 경로까지 함께 막히기 때문이다. 제거 후에도 `sshd -t` 가 실패하면 기존 설정 문제로 구분해 기록한다.
- `hosts.allow` 망 분리(FTP 자체의 접근 대역 제한)는 이 변경으로 대체되지 않는 별개 항목으로 남는다.

### FW 설정 미반영이 더 이상 재부팅·드라이버 재로드를 부르지 않는다

- 종전에는 `antcfg`/`antcfgnss`/`mcs_tier` 중 하나라도 검증에 실패하면 `wifi_init` 이 죽고, `OnFailure` 가 `wlan_emergency_reboot` 를 걸어 **재부팅**했다(콜드부팅 1회는 `exit 75` 로 드라이버 lifecycle 전체 재실행). 설정 하나가 안 먹었다고 무선 스택을 통째로 내렸다 올리거나 보드를 재부팅하는 것은 과하고, **재부팅으로 나아지지도 않는다** — 실기에서 이 경로가 37회 재부팅 루프를 만들었다.
- 세 축 모두 **재시도 후 관측**으로 바꿨다. `WIFI_FW_VERIFY_ATTEMPTS`(기본 5) 회 SET→read-back→비교를 반복하고, 성공하면 몇 번째 시도였는지 `info` 로 남긴다. `mcs_tier` 가 이미 쓰던 방식을 `antcfg`/`antcfgnss` 로 넓힌 것이다(둘은 종전 1-shot).
- 재시도를 소진해도 반영되지 않으면 **`local0.err` 로그 + 미반영 마커**를 남기고 `0` 을 돌려준다. 부팅은 계속된다. `wifi_fw_apply_rate` 가 이미 쓰던 규약과 같다.
- **미반영 상태를 파일로 노출한다** — `/run/wifi/fwcfg_unapplied_<iface>` 에 `축=사유` 한 줄씩. 로그는 흘러가지만 "지금 이 보드가 의도한 RF 설정인가" 는 상태로 물을 수 있어야 한다. 성공하면 해당 축의 줄을 지운다. tmpfs 라 부팅마다 초기화된다.
- **제품 scan profile 게이트**(`wifi_fw_validate_product_scan_profile`)도 하드 `exit 1` 을 걷어냈다. 설정 파일이 제품 계약과 다른 것은 재부팅으로 낫지 않는다 — `err` 로그와 `product_scan_profile` 미반영 마커로 남기고 부팅을 계속한다.
- `wifi_init` 의 `exit 75`/`exit 1` 분기는 제거했다. 개별 축이 모두 `0` 을 돌려주므로 도달하지 않으며, 예상치 못한 비-0 은 `err` 로 기록만 하고 부팅을 막지 않는다.
- **남긴 것**: 기동 실패(드라이버 insmod, 인터페이스 부재)의 fail-closed, `wlan_reboot_policy.sh` 루프 차단, `wlan_fw_watch` 의 드라이버 wedge 감지 → 재로드. 이들은 실제로 재시도·재부팅이 유효한 경로다.

### fallback_antcfg(레거시 antcfg 위임) 제거

- read-back 을 올바른 명령으로 고친 뒤 이 위임은 발동 경로가 없어졌다. 남겨둘 이유도 없다 — **위임은 `antcfg` SET 을 수행해 RF_ANTENNA HostCmd 를 발행**하므로 driver#41 의 "물리 불변" 계약을 깨고, `fallback_antcfg.rx=0x0101` 은 문서가 p149.115 scan wedge cofactor 라고 경고한 1-path 값이다. 게다가 read-back 이 불가한 드라이버에서는 `fallback_antcfg.verify` 도 같은 `user_htstream` 을 요구하므로 **물리만 건드리고 결국 같은 검증에 걸려 실패**했다.
- imx8/505 계열은 레거시로 정리되어 이 경로의 잠재 소비자도 없다. `wifi_fw_validate_product_scan_profile()` 은 `imx93*` 만 대상이고 `wifi_board_config.sh` 가 비-imx93 에서 제품 antcfgnss 를 중화한다.
- 새 계약: `antcfgnss` SET 실패 또는 `user_htstream` read-back 불가 → **err 로그 + fail-closed**(verify 가 있을 때). 확인할 수 없는 intent 는 통과시키지 않는다. **어느 경로에서도 RF_ANTENNA 를 발행하지 않는다** — 테스트가 이를 직접 고정한다.
- 코드·템플릿·스키마·§3 행·`gen_config_defaults` allowlist·가이드 문서에서 모두 제거했다. allowlist 는 커버리지 9→4, 미해결 4→3 으로 줄었다.
- **기존 기기 마이그레이션**: 템플릿에서 빼도 `json_merge` 가 기존값을 보존하므로 죽은 키가 남는다. `wifi_fw_migrate_product_antcfg_json` 이 `mlan0`/`mlan1` 의 `fallback_antcfg` 를 지우도록 했다(이 저장소의 퇴역 키 정리 관례와 동일).

### antcfgnss read-back 을 올바른 명령(antcfg)으로 바로잡음

- 앞 항목의 진짜 원인이 드러났다. `antcfgnss` 는 mlanutl 에서 **SET 전용**이다 — 인자 없이 부르면 값이 아니라 `antcfgnss command response received: !!` 만 돌아온다(실측). `user_htstream` read-back 을 제공하는 것은 **`antcfg`** 이고, 출력 형식이 `NSS limit (antcfg): 2G rx=.. tx=.., 5G rx=.. tx=..  [user_htstream=0x....]` 다.
- 즉 **`antcfgnss` SET 은 처음부터 정상 동작하고 있었고**, 검증만 존재하지 않는 GET 을 두드리고 있었다. 실기에서 `mlanutl mlan0 antcfgnss 0x2121` 직후 `mlanutl mlan0 antcfg` 가 `[user_htstream=0x2121]` 을 보고하는 것으로 확인했다.
- read-back 을 `antcfg` 로 바꿨다. **인자 없는 `antcfg` 는 읽기 전용이라 RF_ANTENNA HostCmd 를 발행하지 않는다** — driver#41 의 "물리 불변" 계약을 지키면서 intent 를 확인할 수 있는 경로가 이것뿐이다.
- 이 수정으로 `fallback_antcfg` 위임은 실질적으로 발동하지 않는다. 앞 항목의 위임은 부팅 붕괴는 막았지만 `antcfg` SET 을 수행해 **RF_ANTENNA 를 발행**했고, 이는 제품이 피하려던 경로였다(`fallback_antcfg.rx=0x0101` 은 p149.115 scan wedge cofactor 인 1-path 값이다).
- **테스트 스텁이 실기와 달랐던 것이 이 버그를 통과시킨 원인**이다. 스텁은 `antcfgnss` GET 이 `user_htstream=` 을 반환하도록 되어 있었다. 실기 동작에 맞춰 정정했다 — `antcfgnss` GET 은 SET 전용 응답만 내고, `antcfg` GET 이 항상 NSS limit 줄을 내며 그 값은 `antcfgnss` SET 을 반영한다. 정정된 스텁에서 수정 전 코드는 **4건 실패**한다.
- read-back 이 아예 불가한 드라이버(=`antcfg` 도 `user_htstream` 을 안 냄)는 **fail-closed 를 유지**한다. 그 경우 `fallback_antcfg.verify` 도 같은 값을 요구하므로 위임해도 검증할 수단이 없다 — 확인 불가능한 intent 를 통과시키지 않는다.

### antcfgnss read-back 미지원 드라이버에서 부팅이 무너지던 것 수정

- `wifi_fw_apply_antcfgnss` 의 레거시 위임(`fallback_antcfg`)은 **SET 실패**일 때만 트리거됐다. 그런데 `moal_imx93` 은 **SET 은 받아들이고(rc=0) read-back 은 값을 담지 않는** 중간 상태다(`antcfgnss command response received: ""`). 이 경우가 위임 조건에 없어 곧장 fail-closed verify 로 떨어졌다.
- 결과는 부팅 붕괴였다 — `antcfgnss verification failed: expected=0x2121 actual=<missing>` → `wifi_init` 종료 → `OnFailure` 가 `wlan_emergency_reboot` 를 걸어 **재부팅 루프**. cts-wlan 실측에서 `wlan_reboot_policy.sh` 의 루프 차단기가 37회에서 막아 보드가 살아남았고, 무선은 죽은 채(`mlan0` 미생성) 유선으로만 접근 가능했다.
- **read-back 에서 `user_htstream` 을 뽑지 못하면 SET 실패와 같은 신호로 보고 `fallback_antcfg` 로 위임**한다. 실기에서 위임 경로가 `antcfg verified: physical_tx=0x303 physical_rx=0x303 user_htstream=0x2121` 로 **제품 의도값을 그대로 달성**함을 확인했다 — 새 우회층이 아니라 기존 위임의 진입 조건을 채운 것이다.
- `fallback_antcfg` 가 없으면 종전대로 fail-closed(`return 1`)를 유지한다.
- 설정만으로는 회피할 수 없는 구조임도 확인했다: `wifi_fw_validate_product_scan_profile()` 이 `antcfgnss.enabled==true` + `value=="0x2121"` + `verify.user_htstream=="0x2121"` 을 모두 요구하므로, 게이트를 통과하는 설정은 반드시 read-back 검증을 탄다.

### admin 계정 비밀번호 변경

- 신규 설치 시 `postinst` 가 넣는 `admin` 비밀번호를 바꾼다. SHA-512 해시로만 넣는 계약은 그대로다(`chpasswd -e`, 주석에도 값 미기재).
- **적용 범위는 신규 설치뿐이다.** 이 분기는 `id admin` 이 실패할 때만 타므로, 이미지가 계정을 만들었거나 이미 존재하는 기기는 `already exists; left untouched` 로 빠지고 값이 유지된다. 실질 효과를 보려면 이미지(`meta-cts-wlan`) 쪽 값과 일치시켜야 한다.
- 종전 주석의 "값 자체는 상위 툴 규격으로 고정되어 바꿀 수 없다" 는 서술을 정정했다 — 값은 상위 툴과 합의 대상이고, 접근 범위 제한(`hosts.allow`)은 자격증명으로 대체되지 않는다는 부분만 유지한다.

### root 빈 비밀번호 경로 차단

- 출하 이미지의 `root` 는 **비밀번호가 비어 있다**(`passwd -S root` → `NP`, shadow 2번째 필드가 빈 문자열 — cts-wlan 실측). `sshd_config` 는 `PermitEmptyPasswords yes` 라 그 상태로 비밀번호 인증이 통과한다. postinst 가 값을 채워 이 경로를 닫는다.
- **이미 설정(`P`)되었거나 잠긴(`L`) 계정은 건드리지 않는다.** 현장에서 바꾼 값이나 의도적으로 잠근 상태를 패키지가 되돌리면 안 된다. `passwd -S` 를 읽지 못하면 아무것도 하지 않고 warn 을 남긴다.
- `chpasswd` 가 실패하면 root 는 **빈 비밀번호로 남는다** — `admin` 처럼 잠긴 채 남는 fail-closed 가 아니다. 그래서 실패를 `local0.crit` 으로 알린다. 계정을 잠그는(`passwd -l`) 쪽은 시리얼 콘솔 root 로그인까지 막아 복구 경로를 끊으므로 택하지 않았고, 설치를 실패시키지도 않는다(half-configured 로 남으면 나머지 복구 로직도 죽는다).
- 비밀번호는 SHA-512 해시로 넣는다(`chpasswd -e`). postinst 는 기기의 `/var/lib/dpkg/info/` 아래 world-readable(0755)로 설치되므로 평문을 두면 비-root 사용자가 그대로 읽는다 — `admin` 계정과 같은 이유다.
- `hosts.allow` 대역 제한이 없는 현재 상태에서는 root SSH 가 도달 가능한 모든 망에 열려 있다는 점은 변하지 않는다. 이 변경은 **빈 비밀번호 경로를 닫는 것**이고, 접근 범위 제한은 여전히 별개 과제다.


## 0.6.1 (2026-08-31)

> SemVer **patch** — 패키지 업그레이드 후 `wifi_init` 자식 유닛이 내려간 채 남던 것을 고친다. 동작 계약 변경 없음.

### 업그레이드 후 로거 미기동 수리 (#218)

- `prerm` 이 `wifi-stack.target` 을 stop 하면 `PartOf=` 로 묶인 자식 유닛(`wifi_logger@mlanN`, `wifi_logger_link@mlanN` 등)이 함께 내려간다. `postinst` 가 부르는 `wifi_apply_enabled.sh` 는 **enable/disable 상태만** 다루고 start 는 하지 않아(`no change (all units already in desired state)`) 내린 주체는 있는데 올리는 주체가 없었다. 결과적으로 **재부팅 전까지 로거가 죽은 채** 남았다.
- 증상이 조용하다. `wpa_supplicant` 는 살아 있어 무선 통신은 계속되고 관측만 죽는다 — `link.json` 이 사라져 로밍 판정 소스가 없어지고, SNMP 는 실제 연결 중인데 `StaLoginState=notConnected(1)` 로 보고하며 walk 객체수가 39에서 30으로 준다.
- `postinst` 가 `wifi_apply_enabled.sh` 직후 `wifi_services.sh start` 를 호출한다. 부팅 경로(`wifi_init.service` 의 `ExecStartPre` → `ExecStartPost`)와 **같은 스크립트를 같은 순서로** 재사용해, 업그레이드 직후 상태가 부팅 직후 상태와 같아지게 한다.
- `wifi_services.sh` 는 `is-enabled` 인 유닛만 `start --no-block` 하므로 멱등하고(이미 떠 있으면 no-op) disable 된 유닛은 건드리지 않는다. MFG 프로파일 가드도 그대로 적용된다.
- `wifi_init` 이 active 일 때만 호출한다. "자식만 내려간 상태"를 복구한다는 뜻이며, `wifi_init` 자체가 정지 중이면 다음 부팅에 함께 올라오는 것이 맞다.
- 0.4.0 배포 기록에도 설치 후 게이트를 수동 실행한 흔적이 있어, 이 갭은 이번에 생긴 것이 아니라 계속 있었다.

## 0.6.0 (2026-08-31)

> SemVer **minor** — SNMP 벤더 OID 트리를 CanTops 자체 PEN(66620)으로 이전하고 CONTEC 호환을 병행한다. 폴링은 두 루트를 모두 서빙하므로 기존 NMS 는 설정 변경 없이 계속 동작하지만, **트랩 OID 는 `.672.65.1.1.x` 에서 `.66620.1.1.1.x` 로 바뀐다**(트랩은 `snmp.trap.enabled` 기본 false 라 opt-in 한 기기에만 영향). 상위 툴용 FTP 계정 `admin` 을 postinst 가 생성한다.

### SNMP — CanTops PEN 66620 정본 루트 (#212)

- IANA PEN **66620 = CanTops Co., LTD.** 아래 `.1.3.6.1.4.1.66620.1`(product 1 = CTS-WLAN)을 정본 루트로 노출한다. 서브OID 구조는 종전과 동일해 루트만 바뀐다(예: FirmwareVersion = `.1.3.6.1.4.1.66620.1.2.2.0`).
- CONTEC FXE3000 `.672.65` 는 레거시 NMS 호환을 위해 **폴링에서 병행 서빙**한다. 같은 데이터를 두 이름으로 준다.
- 담당 루트는 `snmpd.conf` 의 `pass_persist` 가 PROG 인자로 넘기고 백엔드가 `sys.argv[1]` 로 받는다. `pass_persist` 는 등록 루트마다 별도 프로세스를 띄우므로 각 프로세스가 자기 루트만 서빙한다. 두 루트를 한 맵에 담으면 수치정렬상 `.672 < .66620` 이라 `.672.65` 트리 끝의 GETNEXT 가 등록 범위 밖 OID 를 반환하게 되므로, 프로세스 분리가 정확성 요구다.
- 인자가 숫자 OID 가 아니면 하위호환 루트로 폴백한다. 그대로 쓰면 매 요청 예외로 프로세스는 살아있는데 아무것도 서빙하지 않는 조용한 고장이 된다.
- **CONTEC 호환 종료 시**: `snmpd.conf` 의 해당 `pass_persist` 줄 1개만 지우면 된다(백엔드·트랩 무수정). `postinst` 가 `cp` 로 `/etc/snmp/snmpd.conf` 를 덮어쓰므로 업그레이드만으로 전파되며 별도 마이그레이션이 필요 없다.
- 병행 비용은 백엔드 프로세스 2개(온타겟 RSS 36MB x 2, 보드 available 1,551MB 대비 4.6퍼센트).

### SNMP — CONTEC MIB 정합 및 트랩 varbind 갭 (#214)

- MIB 의 `fxe3000TrapChannelChange` 는 `OBJECTS { fxe3000WIFInfoApChannel }` 로 `.3.3.1.10.2` 를 varbind 에 지정하는데, 폴링이 `.3.3.1.10.x`(AP 그룹)를 "AP 모드용이라 STA 에 무의미"로 보고 서빙하지 않았다. 그 결과 **트랩을 받은 NMS 가 varbind 의 OID 를 조회하면 noSuchInstance** 가 났다.
- `.3.3.1.10.1 ApEssId` / `.3.3.1.10.2 ApChannel` 을 접속 중인 AP 의 SSID·채널로 채운다(값은 Sta 계열 `.11.3`/`.11.4` 와 동일). `.10.3 ApLoginNum` 은 AP 가 세는 접속 단말 수라 STA 가 알 수 없어 계속 미노출한다.
- 노출 인스턴스 28 -> 30(연결 상태 기준). 접근가능 MIB leaf 61개 중 **37개 구현**.

### SNMP — CanTops MIB 정의 파일 (#216)

- `/opt/wlan/config/snmp/CANTOPS-CTS-WLAN-MIB.txt` 신설. NMS 가 우리 트리를 숫자 OID 로만 보던 문제를 없앤다. OID 트리는 CONTEC FXE3000 을 arc 단위로 미러링해, FXE3000 을 폴링하던 매니저가 enterprise arc 두 개만 바꾸면 같은 객체에 닿는다.
- **실제로 서빙하는 것만 선언한다** — 37객체 + 트랩 2종. FXE3000 에 있으나 우리가 주지 않는 24개는 파일 끝에 사유와 함께 주석으로 남겼다(ConnectedNode·WIFCert·DipSwitch·LoaderVersion·드라이버 미제공 통계 등). MIB 는 계약이므로 미지원 객체를 선언하면 매니저가 noSuchInstance 를 받는다.
- **MacAddress 4종은 `DisplayString` 으로 선언한다.** FXE3000 은 이들을 `OCTET STRING (SIZE (6))` 로 타이핑하지만 구현은 콜론헥사 텍스트를 반환하므로, "선언한 대로"가 아니라 "주는 대로" 적었다. 규격 정합은 AgentX 전환이 필요하며 별도 과제로 둔다.
- DESCRIPTION 에 값의 성격을 명시했다 — 고정값(LedPower 상수 on / WLM `managed` / UnitType `Station`), 유도값(LED 는 링크 상태 파생, WirelessMode 는 tx bitrate 파생), 근사값(octet 카운터는 멀티캐스트 포함·재연결 시 0 리셋으로 가짜 wrap 가능), 결측 시 0 대신 noSuchInstance 를 주는 이유.
- MIB 와 구현이 따로 놀지 않도록 회귀 테스트 4종을 둔다(선언 집합 == 서빙 집합 양방향 / MIB 트랩 == 트랩 스크립트 / MacAddress SYNTAX / SMIv1 `ACCESS` 잔존 금지).

### FTP 계정 정비 (#210, #211)

- **상위 툴용 FTP 계정 `admin` 을 postinst 가 생성한다.** ftpcmd 디스패치(`quote rst`/`ifcup`/`ifcdown`)를 호출하려면 전용 계정으로 FTP 로그인해야 하는데 그 계정을 만드는 곳이 아무 데도 없었다. 이미지 레시피의 `extrausers` 는 rootfs 조립 시점에만 도는 클래스라 .deb 배포 경로에서는 계정이 생기지 않고, `ftpcmd-handlers` 패키지에는 postinst 가 없다. 이 제품은 이미지 교체 없이 .deb 로 배포하므로 종전 상태로는 필드에서 상위 툴이 로그인할 수 없었다.
- 비밀번호는 **SHA-512 해시로 넣는다**(`chpasswd -e`). postinst 는 기기에 `/var/lib/dpkg/info/wlan-proc.postinst` 로 0755 권한으로 설치되어 비-root 사용자가 읽을 수 있으므로, 평문을 두면 그대로 노출된다. 주석에도 값을 적지 않는다 — 규칙은 "해시를 쓴다"가 아니라 "기기에 실리는 산출물에 평문을 두지 않는다"다.
- **소비자 없던 root FTP 개방을 제거한다.** postinst 가 `/etc/vsftpd.ftpusers` 와 `/etc/vsftpd.user_list` 의 root 줄을 주석 처리해 왔으나, 두 파일은 vsftpd 패키지 소유이면서 conffile 이 아니라 vsftpd 설치·업그레이드 시 무조건 덮어써진다. 실기에서 이미 효과가 사라져 있었고(USER root 는 530 반환), 우리 툴링은 root FTP 를 쓰지 않는다.

### 문서 정정 (#209)

- `wifi rate` 출력과 노트에서 미검증 단정을 조건부·정본 안내로 고치고, mlan1 은 관측으로도 메워지지 않는 범위임을 명시한다.

## 0.5.5 (2026-08-14)

> SemVer **patch** — Factory Reset의 nginx enable을 유닛 존재 가드로 감싼다. 동작 계약은 변하지 않는다.

### Factory Reset nginx 처리 정리

- `customctl enable nginx`를 `systemctl cat nginx.service` 성공 시에만 실행한다. nginx 미탑재 이미지에서 남던 `systemctl enable failed: nginx` err 로그가 사라진다. 유닛이 있는데 enable이 실패하면 종전대로 err만 남기고 Factory Reset은 계속한다.
- `FACTORY_OPTIONAL_UNITS`를 쓰지 않은 이유를 코드 주석에 남겼다. 그 경로는 유닛이 존재하는데 enable이나 후조건이 실패하면 `critical_failures`로 이어져 `reboot inhibited` + `exit 1`로 Factory Reset을 중단시킨다. 0.5.4가 `FACTORY_REQUIRED_UNITS`에서 nginx를 뺀 취지 — "nginx가 없거나 비정상이어도 Factory Reset은 실패하지 않는다" — 와 어긋나므로 채택하지 않았다.

## 0.5.4 (2026-08-14)

> SemVer **patch** — nginx를 Factory Reset 필수 유닛에서 분리하고, Factory Reset 유선 공장 주소를 제품 기본값으로 되돌린다. `config.json` 완전 제거 계약은 유지한다.

### Factory Reset 소유권·기본값 정정

- Factory Reset의 `eth0` 공장 기본 주소를 임시 타겟 검증값 `192.168.214.5/24`에서 제품값 `192.168.1.1/24`로 복원한다. 이 주소는 **Factory Reset 후 복구 경로**다. Factory Reset은 WPA 설정까지 기본값으로 되돌리므로 기본 SSID가 현장에 없으면 무선이 붙지 않는 것이 정상이며, 이때 `192.168.1.0/24` 호스트를 `eth0`에 연결해 `192.168.1.1`로 접속하여 재설정한다. 0.5.2가 이 값을 시험용 `192.168.214.5/24`로 승격시켜 복구 경로가 사이트 시험값으로 바뀌어 있었다.
- 일반 패키지 업그레이드는 active 네트워크 설정을 계속 보존하므로(`postinst`의 `cpchk`), 이 값은 신규 설치와 Factory Reset에만 적용된다.
- nginx는 표준 제품 이미지가 제공하는 선행조건이므로 `FACTORY_REQUIRED_UNITS`에서 제외한다. nginx가 없거나 비정상이어도 Factory Reset은 실패하지 않는다.
- 다만 0.5.0 이하의 Factory Reset이 `customctl disable nginx`로 영속 disable 시킨 기기는 스스로 복구되지 않으므로, `customctl enable nginx`는 그대로 유지한다. `wlan-proc`이 만든 피해만 되돌리는 범위다.
- `/usr/local/etc/config.json`은 호환 유지 대상이 아니라 완전 제거 대상이라는 기존 계약을 유지한다. 업그레이드 시 active 잔재를 삭제하고, 패키지·CI·release gate의 재유입 금지 검사도 유지한다.

## 0.5.3 (2026-08-14)

> SemVer **patch** — 시스템/인터페이스 로거 제어를 대칭화하고, 시스템 로거 자식을 개별 감독하며 외부 명령 hang을 제한한다. 로그 포맷·무선 설정·와이어 프로토콜 변경 없음.

### 로거 그룹 제어·장애 격리

- `wifi log system ...`과 `wifi {mlan0|mlan1|eth0} log ...`에 `start|stop|restart|status|enable|disable` 6개 동작을 제공한다. 런타임 동작과 부팅 정책을 분리했으며 인터페이스 일괄 명령은 두지 않는다. 기존 `logctl.sh`는 system 명령 호환 래퍼로 유지한다.
- 시스템 로거를 CPU/MMC/TEMP/MCP/SUMMARY 5개 systemd 자식으로 분리하고 `wifi_logger.service`를 중앙 controller로 전환했다. 각 자식 장애는 독립적으로 관측·복구되며, 인터페이스 link/scan/stat/snapshot을 포함한 재시작은 300초당 10회·3초 간격으로 제한한다.
- `.logger.enabled=true`, `.eth0.logger.enabled=true`를 명시하고 mlan0=true/mlan1=false 기존 정책과 함께 `wifi_apply_enabled.sh`에서 단일 동기화한다. 시스템 `stop|disable`은 TEMP와 과열 보호를 함께 중단하므로 CLI가 명시적으로 경고한다.

### Hang 제한·온도 안전성

- stat/snapshot/CPU/MMC/MCP 외부 명령과 sysfs 읽기를 5초로 제한하고, WLAN 온도 조회는 인터페이스당 3초로 제한했다. `bc`와 `sysstat`을 명시적 런타임 의존성으로 승격했다.
- 온도 timeout·비정상 응답을 `0°C`로 변환하지 않고 유효성 상태와 `unknown`으로 기록한다. 임계값 비교는 유효 샘플에만 수행하며, cooldown 복구는 CPU와 존재하는 WLAN 센서가 모두 유효하고 복구 임계 미만일 때만 기존 snapshot→reboot 경로를 실행한다.
- 로컬 단위·release gate 검증까지 수행하며, 실제 타겟 설치·재부팅 검증은 별도 배포 단계로 유보한다.

## 0.5.2 (2026-08-13)

> SemVer **patch** — Factory Reset 복구 트랜잭션·CAL/backup 정책·재부팅 게이트를 양산 수준으로 강화하고, 공장 유선 관리 주소와 i.MX93 SDIO/WLAN-only 펌웨어를 타겟 검증값으로 고정한다. 설정 키·와이어 포맷 변경 없음.

### Factory Reset 복구 강화

- **유선 관리 경로 유지** — Factory Reset 기본 `eth0` 주소를 `192.168.214.5/24`로 통일해 reset/reboot 뒤에도 동일 유선 경로로 재접속한다. 일반 업그레이드는 active 주소를 보존하며 reset 시 공장값이 적용된다.
- **필수 WLAN payload 원자 복원·후조건 검증** — FW 설정, WPA service/conf, 3개 `.network`를 staged install·sync·atomic rename·내용/owner/mode 후조건으로 복구한다. WPA/network/mod_para/txpower `.bak`도 공장값으로 재시드해 이전 자격증명·IP·FW 설정 부활을 막는다. 중간 실패는 전체 rollback하고 reboot을 금지한다.
- **생산 CAL 보존 정합화** — 선택된 custom CAL은 포맷 검증 후 active/backup/marker를 보존·복구하고, package CAL 및 선택되지 않은 잔재는 baseline으로 재시드하거나 제거한다. CAL helper/sync/후조건 실패는 reset 실패로 처리한다.
- **재부팅·서비스 계약** — 장시간 버튼 경로가 reset 실패 rc를 보존하며 `factory_reset.sh`만 reboot을 소유한다. 표준 이미지 선행조건인 `nginx.service`와 핵심 WLAN 유닛을 preflight·enable·후조건에서 검증한다.
- WPA active/backup을 `root:root 0600`, 나머지 관리 payload를 `root:root 0644`로 정규화하고, MOD_PARA 최종 self-healing source를 canonical `/opt/wlan/config/wlan/wifi_mod_para.conf`로 수정했다.

### SDIO WLAN firmware·출하 게이트

- i.MX93 **SDIO/WLAN-only** `sd9098_wlan_v1.bin`을 NXP `lf-6.18.20_2.0.0/FwImage_9098_SD`의 17.92.1.p149.115로 갱신했다(SHA256 `7c3ef6e12d3cfc9bd638d1571ccf6ddd2e96e0ed179ec70664ccb1df0ba29e57`). PCIe, combo/BT, MFG firmware는 이번 변경 범위가 아니며 p149.115로 주장하지 않는다.
- NXP branch-matched `LICENSE.txt`, `SCR-imx-firmware.txt`, immutable source/commit/blob/hash manifest를 패키지에 포함하고 빌드·패키지 게이트에서 검증한다. 펌웨어는 NXP 기반 Authorized System의 일부로만 배포해야 한다.
- release gate가 FW SHA256/size, factory eth0 주소, 네트워크 템플릿 0644, firmware notice/provenance를 검증한다.

## 0.5.1 (2026-08-10)

> SemVer **patch** — DBDC 선행 정비(다중 iface 격리) + factory reset 위생 + 실기 튜닝 기본값 승격 + link.json 마감 스케줄링. 설정 키 추가/제거 없음(값·템플릿 변경만), 와이어 포맷 변경 없음.

### DBDC 선행 정비 (#157~#159)

- **roam 상태 파일 iface별 분리** — `/run/wifi/{roam_condition,last_roam_scan}_<iface>` + atomic write. 기본 인자 def-시점 바인딩 탓에 재대입이 bgscan `get_flag()`에 반영되지 않던 실버그를 센티널로 수정, reader 데몬의 미호출 writer 제거(#157).
- **dmesg 스캔 소유 시간창(30s) 판정** — COMPLETED에 iface가 없는 실측 포맷에서 동시 스캔 오귀속을 먼저/나중 관찰자 양방향 차단(즉시-리셋 방식의 사각지대 교체)(#158).
- **autonomous-bgscan 가드 mlan1 확장** + 보조 탐지를 현재 supplicant 실행(InvocationID) journal로 한정 — wpa.log 누적에 의한 구 릴리스 잔재 오경고 제거(#159).

### factory reset 위생 (#160)

- 공장 초기화가 하드웨어·생산 설정(보드 감지, MAC base 등)을 보존하고, 클론 MAC 잔재로 여러 기기가 같은 MAC으로 부팅하던 문제 수정. `.link` 대상 판정 견고화(다중 OriginalName·판정불가 드롭인).

### 기본값 승격·설정 (#161, #162)

- **실기 튜닝값 승격**: rate_adapt 70/90, DIFF_TH 7, ping_pong detection_time 10, mcs_tier 기본 적용(ht/vht "7", he "both 7"), mlan1 로밍 키를 mlan0과 정렬. 코드 상수·wifi.sh fallback·스키마·handoff 4축 동기화(#161).
- **config.json overlay 템플릿 신설** + factory_reset 배포 + nginx 명시 enable(과거 리셋으로 disabled된 기기 복구)(#161).
- **link.json 생산 0.95→0.9s + 마감(deadline) 스케줄링** — 고정 sleep의 실주기 초과(작업시간+interval)를 수정해 roam tick(1s) 대비 신선도를 실제로 보장. `Device.Country` KR(#162).

### MCS association 전 검증 안정화

- AP가 없는 factory reset 부팅에서 88W9098 mlan0의 HE GET이 `0x0000`으로만 보여 `wifi_init` 재시작·비상 reboot가 반복되던 문제 수정. HT/VHT가 일치하고 HE Tx/Rx만 0x0000인 경우에 한해 association을 허용하고 per-iface pending을 남긴다.
- `wifi_event@mlan0`이 INITIAL CONNECTED/CONNECTED/ROAMED에서 검증한다. 첫 association이 HE를 FW 기본값으로 되돌리면 connected SET으로 다음 association 값을 저장하고 1회만 reassociate한 뒤 GET으로 확정한다. 성공 시 pending/마커 제거, 실패 시 반복 재연결·reboot 없이 링크와 관측 상태를 보존한다. 실제 로드된 SDIO p149.115 cold boot와 동일 SSID BSSID roam에서 HE/VHT `0xFFF0` 유지 실증. 비영 HE 오설정과 HT/VHT 불일치는 기존 fail-closed 정책을 유지하며, AC 전용 mlan1은 deferred HE 서비스 대상에서 제외한다.

## 0.5.0 (2026-08-07)

> SemVer **minor** — 로밍 엔진 개편 + 설정키 정리(제거 키는 postinst가 자동 마이그레이션) + 로거 systemd 감독화 + `wifi br route`·MAC 반영 정비. 와이어 포맷 변경 없음. 제거된 설정 키(LOAD_BASED_ROAM·ADAPTIVE_INTERVAL·POST_ROAM_ARP_OPTIMIZATION 등)는 업그레이드 시 자동 삭제되며 수동 조치 불필요.

### 로밍 엔진 개편 (#102~#137, #149~#152)

- **판정 스캔을 iw scan 기반 fresh 결과로 전환** — mlanutl setuserscan이 wpa_supplicant BSS 테이블을 채우지 않아 `wpa_cli roam`이 FAIL하던 근본원인 수정(#102~#106). 스캔 단위 BSS freshness 게이트(`last seen` 대조)로 stale BSS 오판 차단, Stage 2 bgscan 캐시 판정 제거 — 매 tick 직접 fresh 스캔이 1차 설계(#152). 스캔 로그 src(scan/cache) 라벨(#137), LAST_SCAN_TIME 기록을 bgscan 동등 커버리지로 게이트(#130).
- **cross-SSID 모드 A(select_network)** — extra_ssids 다중 SSID를 conf 교체 없이 select_network로 전환(2AP same-SSID + cross-SSID 양방향 온타겟 실증), cross ping-pong cooldown(#149), same-SSID ping-pong은 후보 선정 단계에서 BSSID 단위 제외.
- **backoff·게이트** — 후보없음 플래토 backoff 곡선(3,3,3,6,…,30 상한)(#150), good-signal 리셋 게이트(Δ2dB, 임계 진동 오리셋 차단) 신설(#138) 후 기본 on + mlan0 CHECK_INTERVAL=1(#151).
- **SIGHUP 런타임 reload** — 폴링 제거, self-pipe interruptible sleep 기반 즉시 반영(`wifi roam th` 연동, 프로덕션 유휴 비용 0)(#112).

### 설정 체계 정리 (#146~#148)

- 실험 노브 3종 제거(197→175키, −627줄)(#147). retired key는 postinst `cleanup_retired_roaming_keys`가 업그레이드 장비에서 자동 삭제. 설정 기본값 생성기 `gen_config_defaults.py --check/--write` + 역방향 커버리지 게이트로 코드/템플릿/스키마/handoff 4축 drift 해소(#148), 스키마 일관성 테스트 축(#146).

### 로거 systemd 감독화 (#118, #156)

- link(#118)에 이어 scan/stat/snapshot 로거를 Restart=always 감독 템플릿 유닛으로 분리 — `wifi_logger@` Wants pull-in, eth0 인스턴스 Condition 스킵, flock-loss exit 3(RestartPreventExitStatus 연동), start.sh `&` 기동/stop.sh pkill 제거(#156). passive_roam에 150s stale 가드 — 죽은 scan 로거의 옛 데이터로 수동 roam 하는 것을 차단.
- 온타겟 실증 완료(cts-wlan): 유닛 기동·kill 자동재시작·중복 exit3·stop 전파·stale 가드 양방향.

### 이슈 트리아지 안정성 픽스 (#153~#155)

- **select_network 성공 판정 강화**(#154) — wpa_cli "FAIL"+exit 0 오수락 차단(응답 "OK" 게이트) + 폴링을 wpa_state/ssid/id 3중 대조로 강화(구 AP COMPLETED 잔존 오판 → 핑퐁 카운터 오염·허위 opcd 통지 차단). FAIL 경로 방어적 블록 복원.
- **roam 실패 backoff**(#155) — 실패 tick도 후보없음 곡선을 전진(성공 확정 시에만 리셋), 후보 발견 시 good-signal baseline 재앵커로 임계 진동에 의한 에스컬레이션 무효화 차단.
- **mlan1 supplicant bgscan 제거**(#153) — 자율 로밍이 외부 roam 데몬·Roaming notify를 우회하던 지뢰 제거(템플릿 + 기존 기기 postinst 마이그레이션), `wifi status` 표시 fallback 템플릿 정렬.

### 브릿지 라우팅·MAC (`wifi br route`·update_mac)

- **`wifi {0|1} br route {find|set|auto}` 신설** — peer_route=on 토폴로지에서 **이더넷 미연결로 부팅**하면 `wired_mac_ip_get.py`가 `wait_for_eth_link()`에서 early-return 해 **peer host route(`<peer>/32 dev eth0`)만 누락**된다(나머지 인프라는 링크 무관하게 세팅됨). 이후 eth 연결 시 이 라우트를 사후 등록하는 수동 커맨드. 독립 bash 2개(`wifi_eth_peer_find.sh` 탐색기, `wifi_eth_peer_route.sh` 등록기)로 구현하고 부팅크리티컬 `wired_mac_ip_get.py`는 무수정. `find [<subnet>]`=peer sweep 탐색(읽기 전용, self·GW 제외), `set <ip>`=`ip route replace <ip>/32 dev eth0` 등록, `auto [<subnet>]`=정확히 1건 발견 시 등록(0/2+는 에러). 서브넷 생략 시 `eth_client_ip`→`eth_sweep_subnet`→mlanN CIDR 순 결정. `peer_route.enabled=false`면 경고 후 진행. 스텁 기반 단위/통합 테스트 추가. (자동 링크업 트리거는 후속 Phase 2)
- **`br route find`/`auto` 실기 무출력 버그 픽스** — 탐색기가 arping sweep 후 `ip neigh show`로 응답자를 읽었으나, `arping`(iputils)은 raw PF_PACKET 소켓이라 **응답을 받아도 커널 neigh 테이블을 채우지 않는다**(온타겟 실측 2026-07-20: `arping` exit=0인데 `ip neigh show`엔 없음, `ping`은 채움). 그 결과 유선 peer가 실제로 응답해도 항상 무출력이었다. `ip neigh show` 읽기·`ip neigh flush`를 폐기하고 **arping exit code로 응답자를 직접 수집**하도록 교체(온타겟 `find`가 유선 peer 192.168.0.21/122 발견 검증). 부수 효과: 스윕 범위 내 IP만 probe하므로 대역 필터가 불필요해지고, live 응답만 잡으므로 STALE 잔존 오등록도 원천 차단(직전 `neigh flush` 가드 제거). 스텁 테스트를 arping-응답자 모델로 재작성 — 기존 테스트는 arping과 neigh 스텁을 분리해 이 버그를 가렸다.
- **MAC 반영 로직 재설계 + `update_mac.sh` 견고성** (#110) — mlan0/mlan1 모두 `enabled` 여부와 무관하게 `mac.<iface>.base`를 항상 반영(baseline)하고, 실제 bridge 활성(`wbridge.enabled` & bridge iface enable) + dynamic/static 변환 성공 시에만 bridge 인터페이스 MAC을 base 대신 override(기존: iface `enabled=false` 시 MAC 설정 전체 skip → mlan1 비활성에서 base 미반영). `update_mac.sh`는 `.link`가 없을 때 `[Match]/[Link]/MACAddress`를 갖춘 파일을 자동 생성하고(기존: 빈 0바이트 파일 생성 후 성공 로그만 → MAC 미적용), 백업을 인터페이스당 최대 5개 회전(`.bak.1`~`.bak.5`) + 동일 MAC 중복 방지로 전환.
- **`update_mac.sh` 리뷰 후속 + 테스트** (#111) — 빈(0바이트)·섹션 없는 `.link`도 재생성(구버전 버그로 남은 0바이트 파일이 그대로 방치돼 MAC 미적용되던 회귀 차단), `mktemp` 실패 시 에러 로그 후 종료, 잘못된 MAC 입력 시 현재 `.link`가 이미 유효하면 오래된 백업 복구 skip. `SYSTEMD_NETWORK_DIR` 오버라이드로 테스트 가능화(기본 동작 불변), `update_mac_test.sh` 신설(21 케이스).
- **`br route find`/`auto` — eth0 타서브넷 peer 발견 수정** (#113) — 탐색기 `wifi_eth_peer_find.sh`가 `arping`을 `-s`(source) 없이 호출해 eth0 IP를 sender로 써, eth0가 sweep 대역과 다른 서브넷이면(예: eth0=192.168.1.1/24, peer=192.168.0.220) same-subnet source에만 응답하는 peer를 못 찾던 문제(서브넷 인자는 sweep 범위만 바꾸고 source는 안 바꿈). eth0가 대역 밖이면 대역 내 우리 IP(mlanN)를 `-s`로 지정하도록 보정. 온타겟(192.168.0.20/peer .220) 발견 검증, `wifi_eth_peer_find_test.sh` 신설(8 케이스).

## 0.4.4 (2026-07-17)

> SemVer **patch** — peer_route 진단·안정화 + 부팅 race 수리 + tpacket 배리어 + 로그 명령. 와이어 포맷·설정키 호환 변경 없음.

### wlan-package (메인)

- **peer_route 진단·안정화** (#100) — `wifi <0|1> br status` 진단 명령 신설(3종 토글 `peer_route.enabled`/`ip_discovery`/`arp_ignore_always` + 런타임 실측 + 정합성 판정, 읽기 전용). `eth_sweep_subnet` 미설정 시 sweep 폴백을 mlan0 대역 우선으로 정정(기존 eth0 관리대역 오판). `br status`의 `wbridge.enabled=false`가 jq `//`에 흡수돼 `true`로 오표시되던 버그 픽스.
- **부팅 race OHT 미발견 수리** (#101) — `mac_mode=dynamic` 부팅 경로에서 `wired_mac_ip_get.py`가 mlan0 IP 부여 **전**에 sweep를 실행하면 런타임 폴백이 `None`→eth0 관리대역(`192.168.1.0/24`)을 sweep해 OHT(유선 peer)를 못 찾았다. sweep 대역/source를 `mlanN.network`의 `Address` **설정값** 기반(`get_iface_config_addr`, glob·case-insensitive)으로 바꿔 부팅 타이밍과 무관하게 만들고, arp `psrc`를 mlan0 IP로 고정(eth0 primary/secondary 순서 의존 제거). 파싱 실패는 로깅. 온타겟 실측으로 OHT 발견 확인, 단위테스트 11개 추가.
- **moal deliver_rt_prio 노브** — RX deliver leg(NAPI `woal_netdev_poll_rx`)를 전용 kthread `SCHED_FIFO`로 올려 sparse/idle 시 다운스트림 RX jitter를 저감(Direction B). `wq_sched_policy`/`wq_sched_prio`로 전달(capability-gate).
- **로그 명령 정비** (#98) — 로그 수집 tar.gz 전환, `wifi log reset`(iface/전역 truncate + rsyslog HUP) 신설.
- **stat.log 손상 수리** (#99) — 로거 단일 인스턴스 락 + stop 종료로 라인 겹침 제거.

### wlan-bridge (서브모듈)

- **tpacket TX/RX 링버퍼 메모리 배리어** (#29) — ARM(weak-memory) + `-O3 -flto`에서 TPACKET v2 공유 링버퍼 `status`에 atomic acquire/release 적용(4곳). user↔kernel 레이스로 미완성 프레임/블록을 읽거나 덮어쓰는 것을 차단. `tx_frame_is_available`은 `const` 계약을 `(__u32 *)` 캐스트로 유지.

## 0.4.3 (2026-07-13)

> SemVer **patch** — factory_reset 버그픽스. 신규 설정 키 1개(`.mcp.max_probe_fail`), 와이어 포맷 변경 없음.

### wlan-package (메인)

- **factory_reset이 보드 감지 결과를 날리던 버그 수정** — `.mcp.iio_device`는 postinst가 SoC를 감지해 활성 설정에 주입하는 값인데(iMX93=`iio:device1`, iMX8MM=`iio:device0`), `factory_reset.sh`가 템플릿을 `json_merge` 없이 통째로 덮어써 이 키가 사라졌다. 템플릿에는 해당 키가 아예 없다. 그 결과 iMX93에서 `wifi_logger_mcp.sh`가 `iio:device0`으로 fallback해 ADC를 못 읽고, 빈 값이 `printf '%.3f'`를 거쳐 `0.000`으로 찍히면서 전원 규격(5V/24V) 판별 루프를 영영 빠져나오지 못한 채 `Invalid Voltage!!`를 **emerg로 5초마다 무한 로깅**했다(emerg는 journald가 모든 콘솔에 wall broadcast). 온타겟 실측 결과 설치본과 리셋본의 유일한 내용 차이가 `.mcp.iio_device`였음을 확인. 부수적으로 템플릿의 `.global.BOARD_TYPE`이 `imx93` 고정값이라 **iMX8MM에서 factory_reset 시 BOARD_TYPE이 뒤바뀌어 드라이버 선택이 어긋나는** 잠복 버그도 함께 해소.
  - SoC 감지 + JSON 주입을 신규 `wifi_board_config.sh`로 분리해 postinst와 `factory_reset.sh`가 공유. 이로써 **factory_reset 결과 == 신규 설치 결과**(템플릿 + 보드 감지)가 된다.
  - **iio 디바이스를 인덱스가 아니라 capability로 탐색** — `in_voltage0/1_raw`와 `in_voltage0/1_scale` 4개를 모두 가진 디바이스를 찾는다. iMX93 실기기 실측 결과 SoC 내장 `imx93-adc`가 `device0`, 외장 ADC(I2C `0-0068`)가 `device1`이며, 내장 ADC는 채널별 scale 없이 공용 `in_voltage_scale`만 있어 이 검사에서 걸러진다. 인덱스는 프로브 순서·IMU 유무에 밀리므로(i.MX93 EVK에서는 `device1`이 `lsm6dso_gyro`) 하드코딩은 취약하다. 후보가 유일하지 않으면 기존 보드별 인덱스로 폴백.
  - 원 버그의 기전도 실기기에서 확정: fallback한 `device0`(내장 ADC)은 `in_voltage0_scale`이 없어 `cat`이 실패 → `bc`가 빈 값을 받아 계산 실패 → `printf '%.3f' ""`가 `0.000` 출력 → 전원 규격 판별 실패 → 무한 emerg.
  - `.mac.*`(mlan0/mlan1/eth0)은 factory_reset이 템플릿의 빈 값으로 되돌린다. 의도된 동작이며, 필요 시 `wifi mac <iface> <base|target> <MAC>`으로 재설정한다(자동 복구 경로 없음).
- **wifi_logger_mcp.sh 방어** — `read_adc()`로 sysfs/bc 실패를 감지해 빈 값이 `0.000`으로 흘러 "0V 이상전압"으로 오인되던 경로를 차단. `Invalid Voltage`/읽기 실패 로그를 emerg→err로 강등(콘솔 wall broadcast 방지)하고 backoff 적용. 전원 규격 판별 루프는 `max_probe_fail`(기본 12회, ≈5.5분) 후 종료하고, **과전류 감시 루프는 종료하지 않는다** — `wifi_logger.service`가 `Type=oneshot`이라 exit하면 재부팅 전까지 재시작되지 않아 emerg 감시를 영구히 잃기 때문. ADC 복구 시 감시가 자동 재개된다.

## 0.4.2 (2026-07-10)

> SemVer **patch** — `wifi info` 관측성 개선 (런타임 동작 변경 없음).

### wlan-package (메인)

- **wifi info에 [MFG] 섹션·부가 데몬 표시** — `wifi info` 출력에 MFG 상태 섹션(mfg_mode SoT 판독, 활성 버스 블록의 fw_name, `/run/wifi/mfg_loaded` 멱등 flag, 프로파일 요약)과 [Services]의 snmpd/opcd 상태 표시를 추가. mfg 판정은 정책 스크립트 5종과 동일한 라인앵커 grep(`^[[:space:]]*mfg_mode=`)·동일 SoT(mod_para.conf)를 사용해 표시와 정책 간 판정 불일치를 방지.

## 0.4.1 (2026-07-10)

> SemVer **patch** — MFG(제조) 모드 정책 전환 버그픽스. 신규 설정 키/와이어 포맷 없음.

### wlan-package (메인)

- **MFG 모드 정책 전환 (드라이버 반복 리로드 루프 수정)** — mfg_mode=1에서 wifi_init.sh가 exit 1로 종료 → Restart=on-failure가 10초마다 재실행 → 매회 moal/mlan rmmod/insmod + mlan 점유 프로세스 kill(fuser)로 mfgbridge 제조 테스트가 간헐 실패하고, StartLimit 소진 시 wlan_emergency_reboot 요청까지 이어지던 체인을 차단. MFG 프로파일 동작: wifi_init.sh는 mfg 로드 완료 시 성공 종료(exit 0)하고 재실행 시 이미 mfg로 로드된 드라이버를 건드리지 않으며(멱등 가드 flag `/run/wifi/mfg_loaded` — mfg insmod 성공 시에만 생성, 일반 FW 로드 상태에서 mfg 전환 시에는 재로드 정상 수행), wifi_apply_enabled.sh가 STA/FW 접촉 유닛(per-iface 9종 wpa_supplicant@·wifi_logger@·wifi_checker@·wifi_event@·wifi_bridge@·wifi_bgscan@·wifi_roam@·wifi_periodic_roam@·wifi_arping@ + wifi_ping_monitor + thermal/mgmt_log 타이머 + snmpd/opcd)을 disable+stop, wifi_services.sh는 start를 skip(이중 안전장치), wifi_checker.sh는 idle 대기(Restart=always 재스폰 방지 위해 내부 sleep), wlan_reboot_policy.sh는 mfg 중 재부팅 요청을 거부(신규 exit 12; overtemp/`--force`/wifi_init emergency는 통과 — 과열 보호와 실제 드라이버 로드 실패 복구 유지). mfg_mode=0 복귀 후 wifi_init 재실행 시 JSON 기준으로 자동 재-enable(자기치유). mfg 판정 SoT는 기존과 동일하게 `mod_para.conf`의 `mfg_mode=`.
- **MFG 로드 경로 최소화** — mfg_mode=1일 때 wifi_init.sh의 로드 절차에서 운영용 설정을 배제: moal bridge insmod 인자(bridge_mode=1 등) 미전달(moal bridge의 eth0 attach/promisc가 labtool 이더넷 링크를 건드리는 것 방지), MAC 설정 전체 skip(동적/정적 spoofing·wired_mac_ip_get.py IP discovery·eth0 base MAC — eth0 MAC 변경은 진행 중 labtool 연결을 끊을 수 있음), mod_para 블록의 운영키 제거(net_rx/mgmt_hex_dump/dev_cap_mask ← STANDARD — 드라이버/FW 기본값으로 로드), `cal_data_cfg=none` 강제(제조에서는 labtool이 cal data를 직접 로드/OTP 기록하므로 드라이버 선주입은 OTP 검증을 가리고 캘 기록과 충돌). 안테나 mux(ANT_TYPE)는 제조 RF 측정 경로에 영향이 있어 유지. txpwrlimit/thermal_mgmt/peer_route/radio defaults 등 post-insmod 설정은 기존대로 skip.

## 0.4.0 (2026-06-22)

> 0.3.1 이후 **메인 105 + wlan-opc 53 + wlan-bridge 6 = 164 커밋**.
> SemVer **minor** — 운영자 체감 신기능 대거 추가 + wlan-opc OPC 와이어 포맷·입력검증·에러코드 사양 정합(비호환).

### wlan-package (메인)

- **무선 대역폭(BW)·모드 변경 명령 재설계** — wifi mode/bw/radio-apply/ip apply 명령을 신설하고 HE 80↔40↔20 전환을 OMI(tx_omi) 대신 htcapinfo/vhtcfg cap 적용 후 reassociate(무중단)로 재설계. mode 변경 시에만 disconnect+bandcfg+reconnect를 수행하고 bw default(AP 최대로 cap 개방)·라이브 불일치 시 재적용 복구 경로를 추가.
- **wpa 무선설정 런타임 적용 파이프라인 전환** — opcd의 freq/essid 적용을 set_network+save_config 대신 wpa conf 직접편집(awk)+wpa_cli reconfigure 방식(opc_wlan_apply.sh 신설)으로 전환해 v2.10에서 freq_list가 영속되지 않던 문제 해소. conf 권한 보존·SSID 이스케이프·reconfigure 실패 롤백·busybox awk ENVIRON 미지원 시 SSID 무음손상 차단 추가.
- **wifi connect 명령 + association 폴링 개선** — ssid/scan_freq/freq_list를 한 번에 기록하고 reconfigure→reassociate까지 일원화하는 wifi connect 명령 추가. connect·radio-apply의 assoc 대기 폴링을 1s→0.1s 그리드로 통일, 타임아웃 상수화·8진수 산술오류 방지.
- **extra_ssids 다중 SSID 스캔·로밍** — roaming.extra_ssids 배열(기본 [])로 추가 로밍 후보를 지정해 같은 SSID는 wpa_cli roam(무중단)·다른 SSID는 wifi connect(재연결)로 전환. bgscan이 ssid_filter와 무관하게 extra_ssids를 항상 directed probe(hidden 포함)하도록 하여 스캔↔로밍 후보를 일치.
- **reconfigure 재연결 과도기 안정화** — wpa_cli reconfigure가 유발하는 disconnect→reconnect 과도기를 wifi_checker가 오판하지 않도록 grace flag(/run/wifi/<iface>.reconfigure-grace)를 도입. wifi_roam이 conf mtime 변화 시 재파싱해 stale SSID 로밍을 방지하고, disconnect 복구를 handshake hold→reassociate→restart로 단계화(reboot 미진입).
- **bgscan 동작 개선** — 미연결(wpa_state!=COMPLETED) 시 iw scan을 skip해 재연결 스캔과의 라디오 경합을 차단. mlanN.bgscan.ssid_filter/freq_filter 옵션과 스캔 직전 wpa conf+JSON 재로드를 추가해 런타임 무선설정 변경을 다음 스캔부터 반영.
- **moal 드라이버 파라미터·thermal 설정 추가** — mlanN.thermal_mgmt(per-iface)·wbridge.moal.keepalive_idle_ms·global.tx_work 설정을 추가해 moal insmod 인자로 배선하되, 미선언 .ko에 인자가 전달돼 부팅이 깨지지 않도록 capability-gate를 strings|grep parmtype= / tr 기반으로 통일. 발열 임계(CPU/WiFi) 상향, mlan1 기본 비활성화.
- **모니터·로깅 관찰성 개선** — wifi mon c(compact)에 현재 채널 점유율(ChUtil busy%/noise) 표시 추가, NXP moal survey가 누적이 아닌 스캔 구간값임을 반영해 순간 점유율로 정정. link.json의 ssid stale 캐시(같은 BSSID에서 SSID 변경 시 영구 소실)를 매주기 iw info 호출로 제거하고 extra_ssids 로드 여부를 로그로 노출.
- **부팅 안전 가드·CI·드라이버 이력 관리** — arp_ignore_always+peer_route 위험 조합을 부팅 시 경고로 가시화, .ko 드라이버 버전을 DRIVER_MANIFEST.md+pre-commit hook으로 약식 추적. claude/gemini 워크플로의 pull_request_review 트리거 제거(봇 리뷰 루프 차단), 서브모듈 포인터 최신화.

### wlan-opc

- **OPC 프로토콜 와이어 포맷 사양 정합 정정** *(비호환)* — List Boundary Flag(START/CONTINUE swap·START_END 제거), Set Radio Config WLAN#2 필드순서(CH→FREQ를 WLAN#1과 대칭인 FREQ→CH로), 공통 헤더 크기·Length 정의(원본 docx 도면 교차확인으로 64B/전체−8 최종 확정)를 바로잡아 VHL 측과 정합화.
- **입력값 검증·에러코드 사양 적합성 구현** *(비호환)* — 누락돼 있던 입력 검증(IP/넷마스크/GW/NTP/ESSID NULL종단·list-size·loopback/네트워크/브로드캐스트 거부, 주파수 범위·밴드 검증으로 6G/미지 밴드 거부)과 에러코드 정정(0x0018 LIST_SEQUENCE 신설, A14 타-IP 통지 0x0013, D9 0x0011, D10 0x0012) 추가. SetIPConfigList를 전체 교체에서 지정 슬롯 merge로 바꿔 미지정 슬롯 소실 차단, 1424B 초과/9~63B 부정 길이 프레임 처리 정정.
- **무선/IP 설정 런타임 실적용** — OK만 응답하고 반영되지 않던 ChangeIpAddress의 eth0 IP를 ip addr로 실제 교체. SetRadioConfig freq·ChangeIp essid를 conf rewrite에서 wpa_cli 런타임 적용(opc_wlan_apply.sh 위임)으로 전환하고, ChangeIp가 ACK 직후 조기 전환되던 A12 위반을 명시적 Logout 시점 write-once 스냅샷으로 확정. deferred apply를 UDP drain 내부로 옮겨 same-drain 윈도우 제거.
- **nl80211 기반 indication 이벤트 발행** — no-op이던 WlanStatusChange/Roaming/ApDisconnect 등을 커널 nl80211 mlme 멀티캐스트를 raw netlink로 구독해 실제 발행. CONNECT 시 WIPHY_FREQ 누락으로 채널이 0으로 나가던 문제를 link.json/GET_INTERFACE 폴백·커널 직접조회로 보강, AP 절단을 deauth(39)/disassoc(40)로 구분.
- **device-info 인벤토리 분리·tmpfs publish·출처 토글** — device-info Ack의 정적 ID를 device_info.json 인벤토리로 분리하고 firmware(dpkg-query)·NTP(timesyncd.conf) 동적 조회 추가. GetDeviceInfo 응답을 /dev/shm/opcd/device_info.json으로 원자적 publish해 외부 도구가 프로토콜 없이 관찰 가능, FREQ/CH 출처를 config|live|auto로 고르는 device_info_freq_source 토글(기본 config) 추가.
- **보안 하드닝 — 빈 비밀번호 차단·세션 수명 결합** — 빈 저장 비밀번호 로그인 통과 실구멍을 fail-closed 차단하고 빈 새 비밀번호 설정 거부. ErrorCause를 의미별 명명상수로 정리(와이어 값 불변)하고 SECURITY.md 추가, indication 리플렉터를 인증 세션 수명에 묶어 세션 종료 시 통지 중지(teardown 단일화)·수신처 검증 추가.
- **NVRAM 비동기 쓰기·재송 응답 정합** — 동기 fsync가 최대 120s 전 제어평면을 정지시키던 문제를 pthread 워커 1개+FIFO 큐+eventfd 기반 비동기 쓰기로 전환하고 NVRAM 결과를 deferred ack로 송신. A19에 따라 처리 중 동일 커맨드 재송(새 SN) 도착 시 기존 대기 응답을 폐기하고 새 SN으로만 응답.
- **FaultDetect 장애검출 통지 구현** — 사양 §3.4 장치 장애 검출 통지의 폭주 판별을 구현해 CPU(/proc/stat)·Disk(io_ticks)·Network(rx+tx vs 링크속도) 사용률을 indication 보고 주기마다 샘플링, 임계(기본 80%, congestion_* 키 가변) 초과 리소스 통지·지속 시 재통지(운영값은 발주처 확인 전 임시 정책).
- **내부 구조·빌드·CI 정비** — 명령 디스패치 정적 테이블화(ARCH-004)·station_type 권위 중앙화, T7 와이어 응답 소요시간 실측 로그, Makefile 헤더 의존성 추적(-MMD -MP)·native/arm64 빌드 분리·platform_nxp 리팩토링, automation v1.31 핀(PR 자동리뷰 RCE 차단)·봇 리뷰 루프 차단.

### wlan-bridge

- **EAPOL·802.1D link-local 프레임 무조건 차단 (moal 가드 패리티)** — pcap 엔진(wifi-wbridge)이 브릿징하던 802.1X EAPOL(0x888E, unicast 4-way handshake 포함)과 IEEE 802.1D link-local 목적지(01:80:C2:00:00:00~0F, STP/LACP/LLDP/PAE group)를 enable_* 플래그와 무관하게 filter_should_drop에서 무조건 드롭하도록 추가해 토폴로지 루프·STP 혼란을 차단하고 moal_bridge 가드와 의미론 일치.
- **봇 리뷰 자동화 무한 루프 차단** — claude.yml·gemini-dispatch.yml·gemini-chat.yml에서 pull_request_review:submitted 트리거를 제거해 봇 리뷰가 다시 봇을 트리거하던 무한 반복 차단.
- **automation 워크플로우 v1.31 핀 + gemini-auto-review 활성화** — 모든 uses 참조·automation_ref를 v1.31로 올리고(PR 자동리뷰 셸 인젝션 RCE 차단) gemini-auto-review를 enabled/auto로 켜 Gemini 자동 리뷰 파이프라인 가동.

### ⚠️ 호환성 주의 (Breaking changes)

- **[wlan-opc] OPC 와이어 포맷 비호환**: List Boundary Flag 값 swap(START/CONTINUE)·START_END 제거, Set Radio Config WLAN#2 필드순서를 FREQ→CH로 변경, 공통 헤더 64B/Length(전체−8) 재확정. 구버전 클라이언트/VHL과 프레임 해석이 어긋나므로 양측 동시 갱신 필요.
- **[wlan-opc] 에러코드 의미 변경**: 0x0018 LIST_SEQUENCE 신설, A14 타-IP 통지 0x0013, D9 0x0011, D10 0x0012로 정정. 에러코드를 하드코딩한 상위 시스템은 매핑 갱신 필요.
- **[wlan-opc] SetIPConfigList 동작 변경**: 전체 교체 → 지정 슬롯 merge. 기존에 전체 교체를 전제로 빈 리스트로 초기화하던 운용 절차는 더 이상 미지정 슬롯을 비우지 않음.
- **[wlan-opc] 입력 검증 강화**: 기존에 통과되던 일부 요청(loopback/네트워크/브로드캐스트 주소, 6G/미지 밴드, 부정 길이 프레임)이 NG로 거부됨.
- **[wlan-opc] 빈 비밀번호 로그인 차단**: fail-closed로 거부됨. 빈 비밀번호로 운용하던 장치는 사전에 비밀번호 설정 필요.
- **[wlan-package] mlan1 기본 비활성화**: mlan1을 사용하던 구성은 명시적 enable 필요.

---

이전 버전(0.3.1 이하) 요약은 `dist/wlan/DEBIAN/control`을 참조하세요.
