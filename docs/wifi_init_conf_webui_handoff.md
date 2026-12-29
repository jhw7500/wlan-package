# wifi_init_conf.json 웹 UI 핸드오프 필드 스펙

## 1. 문서 개요

- **목적**: 웹 UI "설정 프로그램"이 `wifi_init_conf.json`을 폼(form)으로 노출/편집할 때 참조하는 **완전한 필드 명세**. 각 필드의 경로·타입·기본값·허용값·UI 편집 가능 여부·적용 시점·소비 스크립트를 정리한다.
- **대상**: 웹 UI 설정 편집기 담당자.
- **단일 소스오브트루스(SSoT)**: 값/구조의 최종 기준은 항상 아래 실제 파일이다. 본 문서와 값이 다르면 JSON이 옳다.
  - `dist/wlan/opt/wlan/config/wifi_init_conf.json`

### 파일 경로

| 상황 | 경로 |
|---|---|
| 설치(패키지 내) | `/opt/wlan/config/wifi_init_conf.json` |
| 런타임(기기) | `/usr/local/etc/wifi_init_conf.json` (설치 시 위 파일과 동일 내용으로 연결) |

### 설정 로드 우선순위

```
환경변수(스크립트별 override)  >  JSON(wifi_init_conf.json)  >  스크립트 내장 기본값
```

- 인터페이스 활성화와 주파수 값도 `wifi_init_conf.json`만 읽는다. 별도 외부 설정 파일과의 우선순위 병합은 없다.
- 인터페이스별 값(`.mlanN.*`)이 있으면 전역(`.global.*`)보다 우선하며, 전역은 fallback이다.

### ⚠️ 업그레이드 시 기본값 미반영 주의

postinst의 `json_merge`는 **기존 값 보존** 방식이다. 따라서 이 문서의 "기본값"이 바뀌어도 **기존 기기 업그레이드에는 반영되지 않고**, 신규 설치 또는 factory reset에만 적용된다. 기존 기기에 새 기본값을 밀어넣으려면 별도 마이그레이션이 필요하다.

### 범례

> **기본값 컬럼은 생성된다**: §3 표의 기본값 셀은 `scripts/gen_config_defaults.py` 가
> 배포 템플릿(`dist/wlan/opt/wlan/config/wifi_init_conf.json`)에서 동기화한다.
> 기본값이 바뀌면 이 문서를 손으로 고치지 말고 **템플릿을 고친 뒤 `--write` 를 실행**할 것.
> CI 테스트(`test_config_default_sync.py`)가 불일치를 차단한다.

**apply_timing (적용 시점)**

| 값 | 의미 |
|---|---|
| `runtime` | 데몬이 매 주기/이벤트마다 JSON 재로드 → 재시작 없이 반영 |
| `daemon-restart` | 해당 데몬 재시작 시 반영(데몬 기동 시 1회 로드) |
| `boot` | 부팅 시(또는 wifi_init 재실행 시) 반영 |
| `reboot` | insmod 인자 등 드라이버 리로드/재부팅 필요 |
| `na` | 동작에 영향 없음(메타데이터/미구현) |

**ui_editable (UI 편집)**

| 값 | 의미 |
|---|---|
| `yes` | 일반 사용자 편집 가능 |
| `caution` | 고급/위험 — 하드웨어·안전·보안·재부팅 정책에 영향, 검증·경고 필요 |
| `no` | 읽기전용/자동설정 — UI에서 편집 금지 |

보드별 조건부 표기 `x-ui-editable-by-board`는 쓰지 않는다(제품은 i.MX93 전용, #551). 각 필드의
`x-ui-editable`만 본다: `mlan0.antcfg.*`·`mlan0.mcs_tier.*`·`mlanN.antcfgnss.*`는 `no`,
`mlan1.antcfg.*`·`mlan1.mcs_tier.*`는 `caution`이다.

**inert_in_mode (현재 모드에서 무효)**

`x-inert-in-mode`가 있으면 그 키는 해당 topology 모드에서 **동작에 효과가 없다** —
저장은 되고 값 검증도 그대로 받지만 정책 결과에 반영되지 않는다. 값은 `A` 또는 `B`이며
모드는 `mlanN.roaming.generate_network_blocks`가 정한다(`false`=모드B, `true`=모드A).

- 이 키는 **편집 가능 여부와 무관하다.** `x-ui-editable`을 덮어쓰지 않으며, 무효인
  모드에서도 편집은 계속 허용해야 한다 — 일부 키의 잘못된 값은 부팅 스냅샷
  생성을 실패시키므로 UI에서 고칠 길을
  막으면 안 된다. 회색처리·숨김이 아니라 "현재 모드에서 적용 안 됨" 안내가 맞다.
- runtime 키는 **실행 중 boot snapshot의 topology**, reboot 키는 **저장된 JSON의 다음
  부팅 topology**를 기준으로 효과를 표시한다. 저장값과 현재 모드가 다를 때는 적용
  시점을 함께 안내한다.
- 키를 모르는 구 UI는 무시하면 된다(현행 동작 유지).
- 현재 적용: `mlanN.roaming.ROAM_CROSS_FAIL_RETRY_COUNT` (`B` — 모드B에서 무효).
  `extra_ssids`와 `extra_ssids_in_roam_scan`은 두 모드의 스캔 probe에 적용되므로 무효 표시를 하지 않는다.

---

## 2. 최근 변경점 (웹 UI 반영 필요)

이전 연동/구 가이드 대비 달라진 부분. **UI 폼 구조와 기본값을 아래에 맞춰 갱신해야 한다.**

### 2.1 구조 변경

- **`checker`, `arping`가 최상위 → `mlan0`/`mlan1` 하위(인터페이스별)로 이동**. 이제 `mlan0.checker.*`, `mlan1.arping.*` 형태다.
- **`global` 개편**:
  - `FW_NAME`, `MFG_MODE` **제거**. 펌웨어는 i.MX93(SDIO) 펌웨어 중에서 `global.BLUETOOTH.enable`로 **자동 선택**된다(`BOARD_TYPE`·`BUS_TYPE`은 감지값 기록). `MFG_MODE`는 JSON이 아니라 `mod_para.conf`의 `mfg_mode=`에서 읽는다.
  - `global.rate_adapt` 블록과 코드 fallback 모두 **제거**. per-iface(`mlanN.rate_adapt`) section만 유효하며 4개 필드는 한 묶음이다.

### 2.2 신규 섹션/키

- **`snmp` 섹션 신규**: `snmp.enabled` + `snmp.trap.{enabled, dest, community, version}`.
- **`mgmt_acl` 섹션 신규 (2026-09-03, #256)**: `mgmt_acl.enabled` + `mgmt_acl.allowed_hosts` — 무선측 관리 포트 인바운드 화이트리스트(기본 off/opt-in). §3.12 참조.
- **OPC IP 주소 리스트 파일 (0.7.4, wlan-opc #194)**: JSON 키가 아니라 `/home/admin/iplist.txt` 텍스트 파일. 파일을 쓴 뒤 opcd 재시작으로 적용. §3.14 참조.
- **`global`**: `BOARD_TYPE`, `BUS_TYPE`, `BLUETOOTH.enable`, `tx_work`, `ping_monitor.enabled`.
- **`wbridge`**: `ip_discovery`, `eth_client_ip`, `eth_sweep_subnet`, `peer_route.enabled`, `arp_ignore_always.enabled`, `engine`(pcap|tpacket|moal), `moal.{keepalive_ms, keepalive_idle_ms, debug, peer, consume_link_local}`, `optimize.*`, `thermal.*` 재구성.
- **`mlanN`**: `connect_threshold`(-100), `connect_fallback.{enabled, attempt_timeout_sec, rollback_timeout_sec}`, `mgmt_hex_dump_enable`(false), `thermal_mgmt`(true), `rate_adapt`, `logger.enabled`.
- **`mlanN.roaming`**: `generate_network_blocks`(false), `ROAM_CROSS_FAIL_RETRY_COUNT`(2), `extra_ssids`([]), `extra_ssids_in_roam_scan`(true), `enabled`.
- **`mlanN.bgscan`**: `ssid_filter`(true), `freq_filter`(true), `enabled`.
- **`mlanN.periodic_roam`**: `scan_before_roam`(true).
- **`mlanN.checker`**: `RECONFIGURE_GRACE_SEC`(20), `TX_STALL_RECONNECT`(false), `enabled`; **`mlanN.arping`**: `enabled`.

### 2.2a 로밍 owner/topology 계약

- `roaming.enabled=true`: `wifi_roam` owner + `iw` bgscan.
- `roaming.enabled=false`: wpa_supplicant native owner + `wpa_cli` bgscan.
- backend 선택용 신규 키는 없다. owner/backend/topology는 부팅 최초
  `/run/wifi/<iface>.roam-policy.json` snapshot에 latch되고 daemon 재시작에도 불변이므로
  UI 변경은 **재부팅 필요**로 표시한다.
- snapshot이 same boot에 삭제돼도 `/run/.<iface>.roam-policy.latched`가 live JSON
  fallback을 차단한다. UI가 일부 데몬/wifi_init만 재시작해 반영하려 하면 안 된다.
- `generate_network_blocks`와 `extra_ssids`도 부팅 topology이므로 **재부팅 필요**다.
- `extra_ssids_in_roam_scan`은 두 모드의 wifi_roam active probe만 바꾸며 JSON 저장 후 wifi_roam SIGHUP으로 반영한다. bgscan·network 블록·로밍 후보 정책은 그대로다. Mode A에서 끄면 숨김 extra SSID의 자동 발견이 늦거나 실패할 수 있다.
- `bgscan.enabled=false`는 package 주기 scan만 끈다. wpa 장애 복구 scan은 유지된다.
- `bgscan.freq_filter=false`는 deprecated다. 공통 `freq_list`가 있으면 계속 강제한다.
- `periodic_roam.*`은 deprecated/read-only다. `enabled=true`도 경고 후 강제 off된다.

### 2.2b 전송률·대역폭 제한 계약 (2026-11-27, #505)

- 현장 WebUI 는 **대역폭 상한(`mlanN.radio.bw`)과 MCS 상한(`mlanN.mcs_tier.*`)만** 제공한다. 고정 MCS(`txratecfg`·`ratebitmapcfg`)와 DCM 은 제공하지 않는다 — 시험 전용(§3.10.6a).
- `mlanN.radio.mode`·`mlanN.radio.bw` 를 정식 키로 문서화했다(§3.10.1). 템플릿에 없는 키라 **키가 없으면 제한하지 않는다**. UI 는 JSON 에 저장한 뒤 재부팅하거나, `wifi <iface> mode|bw` 로 올려 두고 `wifi <iface> radio-apply` 로 즉시 적용한다.
- MCS 상한으로는 ac·ax 에서 MCS 7 밑으로 내릴 수 없다. ax 에서 `20` 은 HE 능력 폭과 보드 송신(`httxcfg`)도 20 MHz 로 내리고, `40` 의 AP→보드 폭은 결합 요청의 운영 모드 통지에 맡긴다(§3.10.5a, #510).
- `on_connect` 는 `wifi_event` 시작 때 한 번 읽는다 — 적용 시점을 `daemon-restart` 로 바로잡았다(§3.10.6).

### 2.3 기본값 변동

- **`temperature.*` 임계 전반 상향**:

  | 키 | 이전 | 현재 |
  |---|---|---|
  | emerg_cpu | 93 | **100** |
  | crit_cpu | 90 | **95** |
  | error_cpu | 85 | **90** |
  | warn_cpu | 80 | **85** |
  | emerg_mlan | 85 | **95** |
  | crit_mlan | 80 | **90** |
  | error_mlan | 75 | **85** |
  | warn_mlan | 70 | **80** |

- **`wbridge.thermal.thresholds.*` 상향**:

  | 키 | 이전 | 현재 |
  |---|---|---|
  | warm_cpu_enter | 80 | **90** |
  | hot_cpu_enter | 90 | **95** |
  | warm_cpu_exit | 75 | **85** |
  | hot_cpu_exit | 85 | **90** |
  | warm_wifi_enter | 70 | **85** |
  | hot_wifi_enter | 80 | **90** |
  | warm_wifi_exit | 65 | **80** |
  | hot_wifi_exit | 75 | **85** |

- **`wbridge.eth_link_wait_sec`**: 3 → **5**.
- **로밍 고급기능 정리**:
  - `roaming.PREDICTIVE_ROAM.enable` → false (보류 — 2층 판정 이력 소스)
  - `roaming.ADAPTIVE_INTERVAL` / `POST_ROAM_ARP_OPTIMIZATION`(+`PEER_WARMUP`) /
    `LOAD_BASED_ROAM` → **제거됨** (감사 D1 2026-07-31, `knob_audit_2026-07.md`)
  - `mlan0.roaming.enabled` = **true** (mlan0 로밍 기본 활성화), `mlan1.roaming.enabled` = false

### 2.4 제거/유령(phantom)

- `global.rate_adapt` — 데이터와 코드 fallback 모두 없음.
- `logger.link_retry_count` / `logger.link_retry_delay_sec` — **JSON 키가 아님**. 스키마에 넣지 말 것(아래 ⚠️ 주의 박스 및 각주 참조).

---

## 3. 필드 스펙 (섹션별)

표 컬럼: 경로(key) | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명

> 인터페이스별 값이 다르면 기본값 칸에 `mlan0=X / mlan1=Y`로 분리 표기. 우선순위/override/capability-gate/히스테리시스 등 세부는 각 섹션 아래 **비고 각주**에 정리.

### 3.1 global (드라이버 초기화 전역)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `global.BOARD_TYPE` | 보드 타입 | enum | `imx93` | `imx93` | no | reboot | 실제 SoC 감지값. 설치·공장초기화·매 부팅에 다시 기록되므로 편집하지 않는다. 드라이버는 imx93 .ko |
| `global.BUS_TYPE` | 버스 타입 | enum | `sdio` | `sdio` | no | reboot | 감지값 기록. 펌웨어 이름과 mod_para 블록(SD9098)은 이 값으로 고르지 않는다 |
| `global.BLUETOOTH.enable` | 블루투스 콤보 FW | bool | `false` | true\|false | caution | reboot | BT combo 펌웨어 사용 여부(fw_name 자동선택에 반영) |
| `global.MOD_PARA` | 모듈 파라미터 파일 | string | `cts/wifi_mod_para.conf` | `/lib/firmware/` 기준 상대경로 | caution | reboot | moal insmod 인자 `mod_para=`로 전달. dev_cap/cal/mac/net_rx/fw_name 주입 대상 파일 |
| `global.CAL_DATA_CFG` | 캘리브레이션 데이터 파일(fallback) | string | `cts/WlanCalData_ext_RD.conf` | 상대경로, 빈값/`none`→`cal_data_cfg=none` | caution | reboot | `mlanN.CAL_DATA_CFG`가 우선, 비었을 때 fallback |
| `global.TXPWRLIMIT_PATH` | TX 파워 리밋 파일(fallback) | string | `/lib/firmware/cts/txpwrlimit_cfg_9098.conf` | 절대경로, `none`/빈값→skip | caution | boot | `mlanN.TXPWRLIMIT_PATH`가 우선. 부팅 시 mlanutl hostcmd로 적용 |
| `global.STANDARD` | WiFi 표준 제한(fallback) | enum | `""` | `""`\|`n`\|`ac`\|`ax` (또는 4\|5\|6). 빈값=칩 기본 | caution | reboot | dev_cap_mask로 변환되어 mod_para에 주입. `mlanN.STANDARD`가 우선 |
| `global.DEV_CAP_MASK` | dev_cap_mask raw(fallback) | string | `""` | raw hex(예: `0xfffcffff`), 빈값=미설정 | caution | reboot | 최하위 fallback: iface/global STANDARD가 모두 비어야 사용 |
| `global.ANT_TYPE` | 안테나 경로 | enum | `""` | `""`\|`internal`\|`external` (또는 0\|1). 빈값=설정 안 함 | caution | boot | 부팅 시 GPIO(SW_SEL1/2)로 적용. 런타임 변경은 `wifi ant` |
| `global.tx_work` | moal TX 제출 방식 | int | `0` | `0`\|`1` (빈값/형식위반=미전달) | caution | reboot | 0=동기 제출(홉1), 1=tx_workqueue 비동기(홉2, NXP iMX 기본). capability-gate |
| `global.ping_monitor.enabled` | ping 모니터 서비스 | bool | `false` | true\|false | yes | daemon-restart | `wifi_ping_monitor.service` enable/disable |
| `global.ntp.enabled` | 시각 동기(NTP) 서비스 | bool | `true` | true\|false | yes | boot | `systemd-timesyncd.service` enable/disable. 서버는 `timesyncd.conf`. false 면 게이트가 도는 시점(부팅·설치·정상 종료)에 실행 중 인스턴스도 내림 |
| `global.fw_watch.enabled` | 드라이버 wedge 감시 | bool | `true` | true\|false | yes | daemon-restart | `wlan_fw_watch.service` enable/disable |
| `global.fw_watch.CHECK_INTERVAL_SEC` | wedge 폴링 주기 | int | `5` | 1~60 | yes | daemon-restart | `wifi_status` 확인 간격(초) |
| `global.fw_watch.INITIAL_DELAY_SEC` | 감시 시작 유예 | int | `60` | 0~600 | yes | daemon-restart | 부팅 중 FW 다운로드 창 회피(초) |
| `global.fw_watch.TERM_FAULT_CNT` | 확정 판정 틱 | int | `3` | 1~60 | yes | daemon-restart | `wifi_status=11` 연속 관측 횟수 |
| `global.fw_watch.ABNORMAL_FAULT_CNT` | 비정상 판정 틱 | int | `36` | 0~600 | yes | daemon-restart | 그 외 비정상 값 연속 횟수. 0=비활성 |
| `global.fw_watch.CONFIRM_TIMEOUT_SEC` | 확인 읽기 제한 | int | `3` | 1~30 | yes | daemon-restart | `hardware_status` 읽기 타임아웃(초) |
| `global.fw_watch.RELOAD_ENABLED` | 리로드 우선 | int | `1` | 0\|1 | yes | daemon-restart | 1이면 재부팅 전 `wifi_init.service` 재시작 |
| `global.fw_watch.RELOAD_COOLDOWN_SEC` | 리로드 쿨다운 | int | `900` | 60~86400 | yes | daemon-restart | 리로드 간 최소 간격(초) |
| `global.fw_watch.VERIFY_TIMEOUT_SEC` | 회복 확인 제한 | int | `90` | 10~600 | yes | daemon-restart | 리로드 후 회복 대기(초) |
| `global.fw_watch.VERIFY_INTERVAL_SEC` | 회복 확인 주기 | int | `3` | 1~30 | yes | daemon-restart | 회복 폴링 간격(초) |
| `global.fw_watch.MAX_REBOOT_COUNT` | 재부팅 상한 | int | `3` | 1~10 | yes | daemon-restart | 정책에 전달 |
| `global.fw_watch.REBOOT_COOLDOWN_SEC` | 재부팅 쿨다운 | int | `300` | 60~86400 | yes | daemon-restart | 정책에 전달(초) |
| `global.fw_watch.MIN_UPTIME_SEC` | 최소 uptime | int | `60` | 0~3600 | yes | daemon-restart | 정책에 전달(초) |

**비고 (global)** — 소비: 대부분 `wifi_init.sh`(부팅). `ping_monitor.enabled`·`ntp.enabled`는 `wifi_apply_enabled.sh`.
- `BLUETOOTH.enable`은 하드웨어와 일치해야 함(fw_name 선택 결정). `BOARD_TYPE`·`BUS_TYPE`은 감지값이라 편집하지 않는다. fw_name이 바뀌면 `wifi_config.py`가 `mod_para.conf`에 자동 기입.
- `tx_work`: .ko의 `.modinfo`에 `tx_work` param이 선언된 경우에만 insmod 인자로 전달(미선언 .ko면 skip해 붕괴 방지). 런타임 sysfs는 init 때 latch라 무효.
- `STANDARD`: n→`0xfffcdfff`, ac→`0xfffcffff`. native max 이상이면 dev_cap_mask 라인 삭제(제한 없음). mlan1의 ax는 미지원(경고).

### 3.2 mac (MAC 주소 설정)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `mac.mlan0.base` | mlan0 base MAC | string | `""` | `^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$`, 빈값=생략 | caution | boot | enable 무관 항상 반영 baseline (#110); bridge 활성+dynamic/static 성공 시에만 override |
| `mac.mlan0.target` | mlan0 target MAC | string | `""` | 위 MAC 포맷, 빈값=생략 | caution | reboot | static 모드 소스 |
| `mac.mlan1.base` | mlan1 base MAC | string | `""` | 위 MAC 포맷, 빈값=생략 | caution | boot | enable 무관 항상 반영 baseline (#110); bridge 활성+dynamic/static 성공 시에만 override |
| `mac.mlan1.target` | mlan1 target MAC | string | `""` | 위 MAC 포맷, 빈값=생략 | caution | reboot | static 모드 소스 |
| `mac.eth0.base` | eth0 base MAC | string | `""` | 위 MAC 포맷, 빈값=생략 | caution | boot | 유효 시 `update_mac.sh eth0`로 설정 |

**비고 (mac)** — 소비: `wifi_init.sh`(적용), `wifi.sh`(`wifi <iface> mac` 저장).
- `base`는 mlan0/mlan1 모두 **enable 여부와 무관하게 항상 반영**(baseline, #110). **실제 bridge 활성**(`wbridge.enabled` & bridge iface enable) **+ dynamic/static 변환 성공 시에만** bridge 인터페이스 MAC을 base 대신 override.
- resolve_mac 우선순위(bridge iface): dynamic(`/tmp/eth0_client_mac`) → static이면 target → base. 형식 위반은 warn 로그 후 무시.
- 적용: `update_mac.sh`가 systemd `.link`의 `MACAddress=` 기록 → udev가 **netdev 생성(부팅/드라이버 리로드) 시에만** 적용(런타임 즉시 반영 아님). `.link` 부재/빈 파일이면 재생성, 변경 시 최대 5개 회전 백업(#111).

### 3.3 wbridge (WiFi Bridge)

#### 3.3.1 wbridge 기본

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `wbridge.enabled` | 브릿지 전체 활성화 | bool | `true` | true\|false | yes | boot | false면 bridge 서비스 전부 stop+disable, engine=moal이면 드라이버 브리지 인자도 넘기지 않음(재부팅 후 반영) |
| `wbridge.bridge_iface` | 브릿지 무선 인터페이스 | enum | `mlan0` | `mlan0`\|`mlan1` | caution | boot | mlan1이면 moal `bridge_wlan_idx=1`. pcap 트랙은 mlan0 하드코딩 |
| `wbridge.mac_mode` | 브릿지 MAC 결정 방식 | enum | `dynamic` | `default`\|`dynamic`\|`static` | caution | boot | dynamic=유선측 MAC 동적 획득 |
| `wbridge.mac_clone_require_peer` | 클론 MAC 유선 peer 필수 | bool | `true` | true\|false | caution | boot | `mac_mode=dynamic` 전용. true=유선 peer를 찾은 부팅에서만 클론 유지(없으면 `mac.<iface>.base` → base도 없으면 `.link` MACAddress 제거 → 드라이버 기본 MAC). false=직전 클론이 `.link`에 남아 다음 부팅에도 재적용(같은 PC로 여러 기기 설정 시 MAC 중복) |
| `wbridge.ip_discovery` | 클라이언트 IP 탐색 | bool | `false` | true\|false | yes | boot | 부팅 유선 peer 탐색에서 클라이언트 IP 탐색+host route(/32 dev eth0) 등록. true=mac_mode와 관계없이(static·default 포함) 탐색, false=dynamic에서만 MAC만 확보(부팅 가속) |
| `wbridge.eth_client_ip` | 유선 클라이언트 고정 IP | string | `""` | IPv4 또는 `""`(=비활성) | caution | boot | 빈값이면 quick ARP probe 비활성 |
| `wbridge.eth_link_wait_sec` | 유선 링크 대기(초) | int | `5` | 양의 정수 | yes | boot | 부팅 유선 peer 탐색(dynamic MAC 모드 또는 ip_discovery=true)에서 유선 링크 up 대기 |
| `wbridge.eth_sweep_subnet` | peer sweep 대역(CIDR) | string | `""` | CIDR(예: `192.168.1.0/24`) 또는 `""` | caution | boot | 빈값이면 eth0→mlan0 inet 순 폴백. 정적 CIDR 권장 |
| `wbridge.peer_route.enabled` | 양방향 peer 라우팅 마스터 | bool | `false` | true\|false | caution | boot | 옵션 X. false=기본 투명 브릿지(토폴로지 무관 안전). BD가 유선 peer와 직접 통신하는 mlan0-IP 토폴로지에서만 true(+ip_discovery=true, arp_ignore_always=false). **토폴로지=IP 배치는 `wifi <iface> ip`/webui로 별도 결정** |
| `wbridge.arp_ignore_always.enabled` | ARP 정책(토폴로지 종속) | bool | `true` | true\|false | caution | boot | `peer_route`와 독립. 클론 MAC 이중 ARP 레이스 차단(`arp_ignore=1`/`arp_announce=2`). eth0-IP/동일서브넷=true, 순수 mlan0-IP=false. **아래 주의** |
| `wbridge.eth_fallback.enabled` | 무선 down 시 eth0 절체 | bool | `false` | true\|false | caution | boot | mlan0 IP의 eth0 /32 미러 + fallback route(metric 200), 무선 복구 시 환원. mlan0-IP 토폴로지 전용(hairpin/dual 프로파일에 기본 포함) |
| `wbridge.engine` | 브릿지 엔진 | enum | `moal` | `pcap`\|`tpacket`\|`moal` | caution | daemon-restart | pcap/tpacket=유저스페이스, moal=드라이버 레벨. moal↔전환은 reboot |

**비고 (wbridge 기본)** — 소비: `wifi_bridge.sh`, `wifi_init.sh`, `wired_mac_ip_get.py`, `wifi_apply_enabled.sh`.
- SSoT는 이 JSON. JSON 파싱 실패 시에만 `/etc/default/wbridge`가 폴백.
- `ip_discovery`=true는 `peer_route.enabled`=true와 조합해야 양방향 라우팅 완성.
- `engine=moal`이면 `link_guard`는 무시된다.
- **⚠️ `arp_ignore_always.enabled`**: IP 배치(토폴로지)에 종속된 값. 출하 기본 **true**는 eth0-IP 기본 토폴로지 전제다. **토폴로지는 이 JSON이 아니라 `wifi <iface> ip`/webui로 결정**하므로 배치 변경 시 함께 점검. 순수 mlan0-IP + 유선↔BD 직접통신이 필요하면 `peer_route=true`+`ip_discovery=true`+`arp_ignore_always=false` 3종 세트. 아래 5장 주의 박스 참조.

#### 3.3.2 wbridge.moal (engine=moal 전용)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `wbridge.moal.keepalive_ms` | keepalive 주기(ms) | int | `1` | 음이 아닌 정수, 0=off | caution | reboot | 발열↔레이턴시 노브(클수록 발열↓/레이턴시↑) |
| `wbridge.moal.keepalive_idle_ms` | keepalive idle cutoff(ms) | int | `20` | 음이 아닌 정수, 0=free-running | caution | reboot | >0=idle 지속 시 타이머 자동 정지(발열↓) |
| `wbridge.moal.debug` | 브릿지 디버그 | int | `0` | `0`\|`1` | caution | reboot | BR_DBG/[DBG-RXDROP] dmesg 로그. 런타임도 sysfs로 가능 |
| `wbridge.moal.peer` | 유선 peer 인터페이스 | string | `""` | 인터페이스명(≤15자) 또는 `""` | caution | reboot | 빈값=드라이버 기본(eth0), insmod 인자 미전달 |
| `wbridge.moal.consume_link_local` | link-local 폐기 토글 | string | `""` | `0`\|`1` 또는 `""`(=기본 0) | caution | reboot | 차단된 link-local 프레임 드라이버 내 폐기(A/B 진단) |
| `wbridge.moal.deliver_rt_prio` | RX deliver RT 우선순위 | int | `45` | 0~99, 0=RT 미적용 | caution | reboot | threaded NAPI deliver leg 의 SCHED_FIFO 우선순위 |
| `wbridge.moal.local_hairpin` | 로컬발 hairpin | string | `0` | `0`\|`1` 또는 `""`(=드라이버 기본) | caution | reboot | 로컬발 TX(dst==클론 MAC) 유선 divert + ARP tee/inject(BD↔유선 peer). CLI(`br profile apply`)는 숫자로 기록 — 문자열·숫자 모두 유효 |
| `wbridge.moal.roam_announce` | 로밍 announce | string | `""` | `0`\|`1` 또는 `""`(=드라이버 기본) | caution | reboot | 로밍/링크업 시 클론 MAC L2 update(XID)로 상단 유선 스위치 재학습 강제(driver#47). parmtype 게이트 통과 시에만 insmod 인자. 런타임: `/sys/module/moal/parameters/bridge_roam_announce` |
| `wbridge.moal.loop_guard` | 브리지 루프 가드 | string | `""` | `0`\|`1` 또는 `""`(=드라이버 기본 1) | caution | reboot | 브리지 두 대가 같은 유선 세그먼트·ESS에 있을 때의 유니캐스트·브로드캐스트 순환 차단(wlan-driver-v2#117·#172). `0`=영속 해제(재부팅 뒤 유지, #448). parmtype 게이트 통과 시에만 insmod 인자 `bridge_loop_guard` 전달 |

**비고 (moal)** — 소비: `wifi_init.sh`. `engine=moal`일 때만 insmod 인자로 전달.
- `keepalive_idle_ms`는 대상 .ko가 `bridge_keepalive_idle_ms` param을 선언한 경우에만 전달(미선언 드라이버엔 자동 미전달).
- `peer`/`consume_link_local`은 빈 문자열이면 insmod 인자 미전달(구버전 드라이버 호환 센티널).

#### 3.3.3 wbridge.optimize (커널 튜닝)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `wbridge.optimize.enabled` | 커널 튜닝 활성화 | bool | `true` | true\|false | yes | daemon-restart | false면 하위 무효, wbridge 바이너리 기본값만 |
| `wbridge.optimize.mode` | 최적화 프로파일 | enum | `normal` | `latency`\|`normal`\|`eco`\|`thermal` | yes | daemon-restart | latency=최소지연/최대발열, normal=균형(권장), eco=저전력, thermal=최소발열 |
| `wbridge.optimize.irq_affinity` | IRQ/RPS 핀 정책 | enum | `auto` | `auto`\|`pinned`\|`none` | caution | daemon-restart | auto=코어수 자동판단, pinned=ETH/WLAN 코어 고정 |
| `wbridge.optimize.profile_version` | 프로파일 스키마 버전 | int | `1` | 정수 | no | na | 로깅/메타데이터용(동작 영향 없음) |
| `wbridge.optimize.wlan_txqueuelen` | 무선 송신 큐 길이 | int | `256` | 64..10000 | caution | daemon-restart | `optimize.enabled=true`·engine=moal STA 에만 적용(UDP 최적화 뒤 설정), 10000=종전 동작. 런타임은 `wifi <iface> br txq <N>`(`bridge_iface` 가 그 인터페이스인 브리지가 실행 중일 때 즉시 적용) |

**비고 (optimize)** — 소비: `wifi_bridge.sh`(→optimize-for-udp.sh, setup-irq-affinity.sh).
- thermal 상태(warm/hot)+`mode_force=0`이면 `mode`가 EFFECTIVE_MODE로 클램프될 수 있음.

#### 3.3.4 wbridge.link_guard (링크 상태 감시, engine=pcap|tpacket 전용)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `wbridge.link_guard.enabled` | 링크 가드 활성화 | bool | `true` | true\|false | yes | daemon-restart | false면 링크 상태 무관하게 wbridge 실행 |
| `wbridge.link_guard.link_down_debounce_sec` | 유선 down 디바운스(초) | int | `2` | 양의 정수 | yes | daemon-restart | 유선 down 감지 후 bridge 중지까지 대기 |
| `wbridge.link_guard.link_up_stable_sec` | 유선 up 안정 확인(초) | int | `2` | 양의 정수 | yes | daemon-restart | up이 이 시간 유지되면 bridge 시작 |
| `wbridge.link_guard.link_idle_poll_sec` | 링크 미준비 폴링(초) | int | `5` | 양의 정수 | yes | daemon-restart | 링크 미준비 시 폴링 주기 |
| `wbridge.link_guard.wait_ready_timeout_sec` | 인터페이스 준비 대기(초) | int | `10` | 양의 정수 | yes | daemon-restart | 초과 시 guard 없이 진행 |
| `wbridge.link_guard.wlan_roam_grace_sec` | 무선 down 로밍 유예(초) | int | `15` | 양의 정수 | yes | daemon-restart | 무선 down 시 로밍 복구 대기 |
| `wbridge.link_guard.wlan_down_restart` | 무선 down 시 재시작 | bool | `false` | true\|false | yes | daemon-restart | true면 roam grace 초과 시 bridge 재시작 |

**비고 (link_guard)** — 소비: `wifi_bridge.sh`. `engine=moal`이면 전체 무시.

#### 3.3.5 wbridge.thermal (Thermal 상태 관리)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `wbridge.thermal.enabled` | thermal 모니터링 활성화 | bool | `false` | true\|false | yes | boot | false면 상태 갱신 정지→thermal clamp 사실상 비활성 |
| `wbridge.thermal.mode_force` | thermal 반응 억제 | bool | `true` | true\|false | caution | daemon-restart | true면 클램핑 무시(hot에서도 요청 모드 강제)+재시작 skip |
| `wbridge.thermal.auto_restart` | thermal 자동 재시작 | bool | `false` | true\|false | yes | runtime | 상태 변경 시 bridge 자동 재시작 여부 |
| `wbridge.thermal.restart_cooldown_sec` | 재시작 쿨다운(초) | int | `60` | 양의 정수 | yes | runtime | 재시작 루프 방지 쿨다운 |
| `wbridge.thermal.bridge_units` | 재시작 대상 유닛 | string | `wifi_bridge@mlan0.service wifi_bridge@mlan1.service` | 유닛명 공백 구분 | caution | runtime | 상태 변경 시 재시작할 systemd 유닛 목록 |
| `wbridge.thermal.thresholds.warm_cpu_enter` | CPU warm 진입(°C) | int | `90` | 정수 °C (enter>exit, 5도 갭) | caution | runtime | CPU warm 진입 임계 |
| `wbridge.thermal.thresholds.hot_cpu_enter` | CPU hot 진입(°C) | int | `95` | 정수 °C | caution | runtime | CPU hot 진입 임계 |
| `wbridge.thermal.thresholds.warm_cpu_exit` | CPU warm 해제(°C) | int | `85` | 정수 °C | caution | runtime | CPU warm 해제 임계 |
| `wbridge.thermal.thresholds.hot_cpu_exit` | CPU hot 해제(°C) | int | `90` | 정수 °C | caution | runtime | CPU hot 해제 임계 |
| `wbridge.thermal.thresholds.warm_wifi_enter` | WiFi warm 진입(°C) | int | `85` | 정수 °C | caution | runtime | WiFi(mlan) warm 진입 임계 |
| `wbridge.thermal.thresholds.hot_wifi_enter` | WiFi hot 진입(°C) | int | `90` | 정수 °C | caution | runtime | WiFi(mlan) hot 진입 임계 |
| `wbridge.thermal.thresholds.warm_wifi_exit` | WiFi warm 해제(°C) | int | `80` | 정수 °C | caution | runtime | WiFi(mlan) warm 해제 임계 |
| `wbridge.thermal.thresholds.hot_wifi_exit` | WiFi hot 해제(°C) | int | `85` | 정수 °C | caution | runtime | WiFi(mlan) hot 해제 임계 |

**비고 (thermal)** — 소비: `wifi_thermal_state_update.sh`(매 틱 JSON 재파싱→runtime), `wifi_bridge.sh`(mode_force 클램프 바이패스는 서비스 재시작), `wifi_apply_enabled.sh`(`thermal.enabled`→timer enable/disable).
- 히스테리시스: enter/exit 사이 5도 갭. `mode_force`는 발열 안전 클램프를 무력화하므로 편집 신중.
- `thermal.enabled=false`(출하 기본)면 thresholds/bridge_units 등 하위값은 채워져 있어도 실질 무효(dead config).

### 3.4 temperature (wifi_logger_temp.sh 온도 임계)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `temperature.emerg_cpu` | CPU 긴급 온도 | int | `100` | °C 정수 | caution | daemon-restart | 이상이면 emerg 카운트↑, 임계 초과 시 wifi/bridge 정지+강제 재부팅 |
| `temperature.crit_cpu` | CPU 위험 온도 | int | `95` | °C 정수 | caution | daemon-restart | crit 로그(동작 없음). recover_cpu 미지정 시 복구 임계 fallback |
| `temperature.error_cpu` | CPU 에러 온도 | int | `90` | °C 정수 | caution | daemon-restart | err 로그(로깅만) |
| `temperature.warn_cpu` | CPU 경고 온도 | int | `85` | °C 정수 | caution | daemon-restart | warn 로그(로깅만) |
| `temperature.emerg_mlan` | mlan 긴급 온도 | int | `95` | °C 정수 | caution | daemon-restart | JSON에 존재하나 emerg 분기는 CPU만 사용(mlan은 crit/err/warn만 참조) |
| `temperature.crit_mlan` | mlan 위험 온도 | int | `90` | °C 정수 | caution | daemon-restart | crit 로그. recover_mlan 미지정 시 복구 임계 fallback |
| `temperature.error_mlan` | mlan 에러 온도 | int | `85` | °C 정수 | caution | daemon-restart | err 로그(로깅만) |
| `temperature.warn_mlan` | mlan 경고 온도 | int | `80` | °C 정수 | caution | daemon-restart | warn 로그(로깅만) |
| `temperature.cooldown_sec` | 과열 쿨다운(초) | int | `60` | 초 정수 | caution | daemon-restart | 과열 정지 후 대기 시간. 재부팅 루프에 직접 영향 |
| `temperature.recover_cpu` | CPU 복구 온도 | int | `90` | °C 정수 | caution | daemon-restart | 쿨다운 후 이 값 미만이면 복구 판정 후 강제 재부팅 |
| `temperature.recover_mlan` | mlan 복구 온도 | int | `85` | °C 정수 | caution | daemon-restart | 쿨다운 후 mlan 모두 이 값 미만이면 복구 판정 |
| `temperature.check_interval_sec` | 온도 점검 주기(초) | int | `5` | 양의 정수 | yes | daemon-restart | 온도 폴링/로그 주기. 클수록 감지 지연 |
| `temperature.emerg_count_threshold` | 긴급 연속 카운트 임계 | int | `2` | 정수 | caution | daemon-restart | 엄격 초과 비교(기본 2면 3회째 발동). 낮추면 재부팅 쉽게 트리거 |

**비고 (temperature)** — 소비: `wifi_logger_temp.sh`. 환경변수 `RECOVER_CPU_TEMP`/`RECOVER_MLAN_TEMP`/`WIFI_STOP_UNITS`가 우선. emerg 발동 시 `wlan_reboot_policy.sh --force`로 재부팅되므로 신중.

### 3.5 mmc (eMMC 헬스)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `mmc.check_interval_sec` | eMMC 점검 주기(초) | int | `300` | 양의 정수 | yes | daemon-restart | eMMC 수명(PRE_EOL/LifeTime) 점검·로그 주기(로깅만) |

**비고 (mmc)** — 소비: `wifi_logger_mmc.sh`. ext_csd 경로는 i.MX93 eMMC(`mmc0`)로 고정이다(`BOARD_TYPE`을 읽지 않는다).

### 3.6 mcp (전류/전압 센서)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `mcp.gain_current` | 전류 채널 게인 | float | `0.5203` | 실수(HW 캘리브레이션) | caution | daemon-restart | iio CH0 전류(A) 환산 게인 |
| `mcp.gain_voltage` | 전압 채널 게인 | float | `15.6552` | 실수(HW 캘리브레이션) | caution | daemon-restart | iio CH1 전압(V) 환산 게인. 5V/24V 자동 판별에 사용 |
| `mcp.check_interval_sec` | 전류/전압 점검 주기(초) | int | `5` | 양의 정수 | yes | daemon-restart | 센서 폴링/로그 주기 |
| `mcp.max_probe_fail` | probe 연속 실패 한도 | int | `12` | >=1 | yes | daemon-restart | ADC probe 연속 실패 초과 시 데몬 종료(센서 비장착 보드 무한 재시도 방지) |
| `mcp.iio_device` | iio 디바이스 경로 | string | (JSON 미존재; 자동설정) | sysfs 경로 | no | boot | i.MX93=device1. wifi_init.sh가 자동 주입 — **편집 금지** |
| `mcp.system_5v.warn_a` | 5V계 경고 전류(A) | float | `1` | A 실수 | yes | daemon-restart | 이상이면 warn 로그(분류만) |
| `mcp.system_5v.error_a` | 5V계 에러 전류(A) | float | `1.5` | A 실수 | yes | daemon-restart | 이상이면 err 로그 |
| `mcp.system_5v.crit_a` | 5V계 위험 전류(A) | float | `2` | A 실수 | yes | daemon-restart | 이상이면 crit 로그 |
| `mcp.system_5v.emerg_a` | 5V계 긴급 전류(A) | float | `2.5` | A 실수 | yes | daemon-restart | 이상이면 emerg 로그(동작 없음) |
| `mcp.system_24v.warn_a` | 24V계 경고 전류(A) | float | `0.2` | A 실수 | yes | daemon-restart | 이상이면 warn 로그 |
| `mcp.system_24v.error_a` | 24V계 에러 전류(A) | float | `0.3` | A 실수 | yes | daemon-restart | 이상이면 err 로그 |
| `mcp.system_24v.crit_a` | 24V계 위험 전류(A) | float | `0.4` | A 실수 | yes | daemon-restart | 이상이면 crit 로그 |
| `mcp.system_24v.emerg_a` | 24V계 긴급 전류(A) | float | `0.5` | A 실수 | yes | daemon-restart | 이상이면 emerg 로그(동작 없음) |

**비고 (mcp)** — 소비: `wifi_logger_mcp.sh`. `gain_*`는 HW 캘리브레이션 상수라 임의 변경 금지(오설정 시 전류 오판정·임계셋 오선택). system_*는 로그 레벨 분류만(차단/재부팅 없음). `iio_device`는 JSON 기본엔 없고 자동 주입되므로 UI에 노출하지 않음(읽기전용).

### 3.7 monitor (wifi_link_monitor.py 표시 설정)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `monitor.interval_sec` | 모니터 갱신 주기(초) | float | `1` | 양의 실수 | yes | daemon-restart | 화면 갱신 주기 |
| `monitor.summary_lines` | 요약 표시 줄수 | int | `5` | 양의 정수 | yes | daemon-restart | summary.log 최근 줄 수 |
| `monitor.ping_lines` | ping 표시 줄수 | int | `5` | 양의 정수 | yes | daemon-restart | ping 로그 최근 줄 수 |
| `monitor.roam_display_sec` | 로밍 표시 유지(초) | int | `5` | 정수 | yes | daemon-restart | 로밍 이벤트 강조 유지 시간 |

**비고 (monitor)** — 소비: `wifi_link_monitor.py`. **CLI 인자가 JSON보다 우선**. 온디맨드 curses 도구라 다음 실행 시 반영.

### 3.8 logger (시스템 로거 — 비인터페이스)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `logger.enabled` | 시스템 로거 그룹 활성화 | bool | `true` | true\|false | yes | boot | CPU/MMC/TEMP/MCP/SUMMARY 그룹. false면 온도 로그와 과열 보호도 중단 |
| `logger.cpu_interval_sec` | CPU 로그 주기 | int | `60` | 양의 정수 | yes | daemon-restart | CPU/메모리/클럭 로그 주기(per-iface 개념 없음) |

**비고 (logger)** — 소비: `wifi_apply_enabled.sh`·`wifi_logger_control.sh`(`enabled`), `wifi_logger_cpu.sh`(`cpu_interval_sec`).
- 이 절은 **인터페이스 개념이 없는 시스템 로거**만 다룬다. 인터페이스별 주기·활성화 키는 §3.9(eth0)·§3.10.2(mlanN)에 있다.
- `logger.enabled=false`는 `wifi_logger.service` 그룹(cpu/mmc/temp/mcp/summary)만 멈춘다 — `wifi_logger@<iface>`는 `PartOf=wifi_logger.service`가 주석 처리돼 있어 계속 동작한다. 인터페이스 로거를 끄려면 `<iface>.logger.enabled`를 쓴다.
- **① 유령 키 주의**: `logger.link_retry_count` / `logger.link_retry_delay_sec`는 **JSON 키가 아니다.** 스키마에 넣지 말 것. `wifi_logger_link.py`의 모듈/CLI 기본값(각각 `4` / `0.05`)이며, 필요 시 CLI `--link-retry-count` / `--link-retry-delay`로만 조정한다.
- **② 인터페이스별로 이관됨**: `link_interval_sec` / `stat_log_interval_sec` / `stat_check_interval_sec` / `stat_reset_interval_sec` / `bgscan_stale_threshold_sec`는 전역에서 제거되고 `<iface>.logger.*`로 옮겨졌다. 업그레이드 시 postinst 의 `migrate_retired_global_logger_keys` 가 구 전역값을 per-iface 키가 없는 인터페이스로 승격시킨 뒤 전역 키를 삭제하므로, **정상 경로에서는 전역 잔존 키가 없다** — WebUI 는 전역 레거시 편집 UI 를 둘 필요가 없다. 소비 코드에 남은 `{iface}.logger.*` → `logger.*` 폴백 체인은 그 마이그레이션이 돌지 못한 기기(jq 부재/실패/구버전 postinst)용 안전망일 뿐이다. 전역에 값을 다시 써 넣으면 per-iface 가 우선하므로 조용히 무시되는 유령 노브가 된다.

### 3.9 eth0 (eth0 인터페이스)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `eth0.logger.enabled` | eth0 로거 그룹 활성화 | bool | `true` | true\|false | yes | boot | `wifi_logger@eth0.service` 부팅 정책 |
| `eth0.logger.link_interval_sec` | eth0 링크 폴링 주기(초) | int | `1` | 양의 실수/정수 | yes | daemon-restart | eth0 의 링크 폴링 주기. 전역 기본값은 없다(§3.8 참조) — 값이 없으면 코드 기본 0.9 |

**비고 (eth0)** — 소비: `wifi_logger_link.py`, `wifi_apply_enabled.sh`. `wifi_logger@eth0` 재시작 시 반영.

### 3.10 mlan0 / mlan1 (무선 인터페이스)

> 아래 표의 기본값이 인터페이스별로 다르면 `mlan0=X / mlan1=Y`로 표기한다. 표기가 단일값이면 두 인터페이스 동일.

#### 3.10.1 인터페이스 기본 + radio

| 경로(`mlanN.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `STANDARD` | WiFi 표준 제한 | enum | `mlan0="ax" / mlan1="ac"` | `n`\|`ac`\|`ax` (또는 4\|5\|6), 빈값=칩 기본. mlan1은 ax 미지원 | caution | reboot | dev_cap_mask로 변환. mlanN>global 우선 |
| `CAL_DATA_CFG` | 캘리브레이션 파일(per-iface) | string | `""` | 경로\|`none`\|빈값 | caution | reboot | mlanN>global 우선. 빈값/none→`cal_data_cfg=none` |
| `TXPWRLIMIT_PATH` | TX 파워 리밋(per-iface) | string | `""` | 절대경로\|`none`\|빈값 | caution | boot | mlanN>global 우선. 부팅 시 mlanutl hostcmd |
| `connect_threshold` | 연결 임계값(RSSI) | int | `-100` | 음의 정수 dBm(예 -100~-40). -100=사실상 무필터 | caution | daemon-restart | **커스텀 wpa_supplicant 바이너리**가 `/usr/local/etc/wifi_init_conf.json`을 직접 읽어, 신호레벨이 이 값 미만인 BSS를 연결 후보에서 제외(로그 `BSS: … level N < connect threshold M`). 과설정 시 미연결 위험 |
| `enabled` | 인터페이스 활성화 | bool | `mlan0=true / mlan1=false` | true\|false | yes | boot | false면 부팅 초기화·모든 자식 데몬 disable |
| `wpa_supplicant.enabled` | supplicant 패키지 시작·복구 정책 | bool | `true` | true\|false | yes | boot | enable 링크는 부팅되지 않는 `wifi-supplicant-manual.target`에 둔다. `wifi_manager`/`wifi-manager`가 enabled이면 bridge 인터페이스의 패키지 start만 skip하고 JSON에 따른 enable 상태는 유지해 netdev 재생성 시 failed 유닛을 복구한다. 매니저의 같은 유닛 restart는 가능하다. `mlanN.enabled=false`면 이 값과 무관하게 disable |
| `wpa_supplicant.scan_res_valid_for_connect` | 스캔 결과 연결 유효시간(초) | int | `180` | 0~3600 정수. 0=항상 스캔 | caution | boot | 연결 요청(`reassociate`, `select_network` 등) 때 이 시간 안의 마지막 스캔 결과에 대상 AP가 있으면 새 스캔 없이 연결. `wifi_init.sh`가 `wpa_supplicant-mlanN.conf` 전역 줄로 적용하고 supplicant가 시작·`reconfigure` 때 읽음. 범위 밖이면 경고 후 180 |
| `Frequency` | 주파수 대역 | enum | `auto` | `auto`\|`2.4GHz`\|`5GHz` (검증 없음) | caution | boot | 현재는 로그/상태표시에만 사용(HW 밴드제한 미적용) |
| `net_rx` | MGMT 프레임 로깅 비트맵 | int | `0` | `0`\|`2`\|`3`\|`6`\|`7` (bit[1:0]=RX모드, bit[2]=TX로그) | caution | reboot | mod_para 블록 `net_rx=`. 로그는 커널 링버퍼→10초마다 flush |
| `mgmt_hex_dump_enable` | MGMT hex dump 로깅 | bool | `false` | true\|false | caution | reboot | 디버그용. mod_para 블록 `mgmt_hex_dump=1/0` |
| `thermal_mgmt` | FW 열관리 | bool | `true` | true\|false | caution | boot | FW thermal management(SUBID 0x113). 명시적 false만 disable |
| `antcfg.enabled` | 물리 안테나 경로 적용 | bool | `false` | true\|false | mlan0=no / mlan1=caution | boot | **제품 기본 비활성(비움)** — 부팅에서 RF_ANTENNA를 발행하지 않고 물리를 FW 기본(2x2)에 둔다(driver#41). physical 1-path가 p149.115 scan wedge cofactor라 비활성 자체가 안전 불변식. i.MX93(드라이버 f0e2118부터)에서는 켜도 intent(antcfgnss)가 바뀌지 않는다(순서는 antcfg→antcfgnss로 둔다). **어댑터 단위 설정**. `global.ANT_TYPE`과는 별개 |
| `antcfg.tx` | Tx 경로 비트맵 | string | `""` | 빈값, 또는 10진/`0x` 16진 1..0xFFFF (0 거부) | mlan0=no / mlan1=caution | boot | 커스텀으로 켤 때만 사용. `rx`가 비면 Tx/Rx 공통. 9098은 LOW BYTE=2G / HIGH BYTE=5G, 각 바이트 bit0=path A·bit1=path B |
| `antcfg.rx` | Rx 경로 비트맵 | string | `""` | 빈값 또는 tx와 동일 범위 | mlan0=no / mlan1=caution | boot | 커스텀으로 켤 때만 사용 |
| `antcfg.verify.*` | antcfg 검증 계약(선택) | string×3 | (템플릿 없음) | 10진 또는 `0x` 16진, 1..0xFFFF | no | boot | 커스텀/fallback 경로에서만 의미. 존재하면 physical_tx/physical_rx/user_htstream 3필드 모두 필수, 불일치 시 재시도 후 미반영 기록(association 은 계속) |
| `antcfgnss.enabled` | 광고 NSS intent 적용 | bool | `mlan0=true / mlan1=false` | true\|false | no | boot | imx93 mlan0 은 제품 기본이 `true` 이고 `wifi 0 nss off` 로 끌 수 있다(끄면 부팅이 SET 을 건너뛰어 기본 host NSS intent 를 둔다, 부팅 게이트 대상 아님). mlan1은 어댑터 덮어쓰기 방지로 `false` 고정(부팅이 검사). RF_ANTENNA 미발행 — 물리 불변 |
| `antcfgnss.value` | user_htstream 값 | string | `mlan0="0x1111" / mlan1=""` | `0x` 접두 필수, 1..0xFFFF | no | boot | 니블 [15:12]5Gtx/[11:8]5Grx/[7:4]2Gtx/[3:0]2Grx. 제품값 0x1111=양 밴드 Tx1/Rx1 — 실효 TX NSS=min(mcstiercfg ht 티어, Rx니블, Tx니블) OTA 실측(driver#41). **mcstiercfg ht 는 HT 전용이 아니라 VHT·HE TX NSS 까지 지배**하므로(실측 driver-v2#41: ht7→VHT-NSS1 72.2M·HE-NSS1 360.3M / ht15→VHT-NSS2 144.4M·HE-NSS2 720.6M), mcs_tier 는 순수 MCS 상한만 두고(ht=15) NSS 제한은 이 니블이 전담한다. 반영은 다음 (re)association |
| `antcfgnss.verify.user_htstream` | antcfgnss read-back 기대값 | string | `mlan0="0x1111"` | `0x` 접두, 1..0xFFFF | no | boot | 불일치는 재시도 후 `local0.err` + `/run/wifi/fwcfg_unapplied_<iface>` 마커로만 남고 association 은 계속된다 |
| `rate_adapt.enabled` | 레이트 적응 적용 | bool | `true` | true\|false | caution | boot | false면 `rate_adapt_cfg`를 SET하지 않는다 — 남는 값은 FW 기본값이 아니라 마지막 SET값이다(콜드부팅 후에만 FW 기본값). 키 부재 시 true(종전 동작). `wifi <iface> rate`로 값을 바꿔도 이 값이 false면 부팅 시 적용되지 않는다 |
| `rate_adapt.mode` | 레이트 적응 모드 | int | `1` | `0`=legacy\|`1`=SR | caution | boot | section 존재 시 mode/low/high/interval 4개 필수(enabled는 선택) |
| `rate_adapt.low_thresh` | 레이트 적응 low 임계 | int | `40` | 0..100 또는 255 | caution | boot | static은 low<high, dynamic은 low/high 모두 255 |
| `rate_adapt.high_thresh` | 레이트 적응 high 임계 | int | `65` | 0..100 또는 255 | caution | boot | 0.6.7에서 `70/90`→`40/65`. FW가 정적 pair를 트래픽 2~3초 뒤 `40/65`로 덮어쓰고 그 값이 실사용 상태이므로 기본값을 실제 동작에 맞춘 것이다 — 가이드 §11.5 참조 |
| `rate_adapt.interval_ms` | 레이트 적응 평가주기(ms) | int | `100` | 100~655350, 10ms 배수 | caution | boot | association 전 SET+GET. 정적 pair 덮어쓰기의 트리거는 association이 아니라 **집계 Tx 트래픽**이다 — 가이드 §11.5 참조. 범위는 SR(`mode` 1) 드라이버 기준이며, legacy(`mode` 0)는 주기를 쓰지 않아 장치 검증이 양수·10ms 배수만 본다 |
| `radio.mode` | 무선 모드 상한(bandcfg) | enum | (템플릿 없음) | `b`\|`g`\|`a`\|`n`\|`ac`\|`ax`, mlan1 은 `ax` 불가. 키 없음=칩 기본 | caution | boot | `wifi <iface> mode` + `radio-apply` 성공 시 저장되고, 부팅 때 `wifi_init.sh` 가 연결 전에 다시 적용한다(이미 연결돼 있으면 건너뜀). b/g 와 5G 전용 freq_list 조합은 적용을 건너뛴다. `STANDARD`(dev_cap_mask, reboot)와 별개 |
| `radio.bw` | 대역폭 상한 | enum | (템플릿 없음) | `20`\|`40`\|`80`\|`auto`, 키 없음=AP 따름 | yes | boot | HT/VHT cap(htcapinfo·vhtcfg)으로 적용하며 `80` 과 `auto` 는 같은 cap 이다. `wifi <iface> bw` 는 값을 올려 두기만 하고, `wifi <iface> radio-apply` 가 재결합으로 적용한 뒤 성공하면 저장한다(`default` 는 키를 지운다, 취소는 `radio-discard`). mlan0 이 ax 면 `20` 은 HE 능력의 5 GHz 40/80 MHz 비트(`11axcfg` PHY byte0 B2)와 보드 송신의 20/40 MHz 허용(`httxcfg` Bit 1)도 내리고 그 밖의 값은 되돌린다. ac·ax 에서 `20`·`40` 으로 좁힐 때 `on_connect.commands` 에 `txratecfg`·`ratebitmapcfg` 가 있으면 송신이 무너지므로 먼저 걷어 낸다(§3.10.5a) |

**비고 (antcfg 업그레이드)** — `postinst`는 active 우선 deep merge 뒤 과거 제품 이력
(구제품 비대칭 계약 `0x0303/0x0101(+verify)`, 그 이전의 `false/empty`, 알려진 physical 1x1
`0x0101`)만 **새 계약 — antcfg 비움 — 으로** 멱등 승격한다. 이때 `mlan0.antcfgnss` 는
`value` 가 비어 있을 때만 제품값 `0x1111`(enabled·verify 포함)로 채우고, 값이 있으면 운영자 값으로
보존한다 — `wifi <iface> nss` 로 정한 값과 `wifi 0 nss off`(value 를 남긴 채 `enabled=false`)도
그대로 남는다(#504). 결과가 설치본과 같으면 다시 쓰지 않는다(#507).
다른 명시적 Tx/Rx 조합은 사용자 커스텀으로 보존하며(antcfgnss 미주입), deep merge가 거기에
제품용 verify를 주입했으면 그 verify만 제거한다. verify/fallback 필드는 제품 호환성
계약이므로 WebUI에서 개별 편집하지 않는다.
이 처리는 **forward-only safety migration**이며 downgrade 시 구 릴리스와 함께 저장한 구
설정/backup을 복원해야 한다. imx93에서는 antcfg와 mlan0 MCS 7 조합 전체가 association 전
불변식이므로 해당 필드들을 읽기 전용으로 표시한다.

#### 3.10.1a mlanN.connect_fallback (수동 연결 실패 복구)

| 경로(`mlanN.connect_fallback.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `enabled` | 수동 연결 실패 복구 | bool | `false` | true\|false | yes | next-command | `wifi <iface> connect`와 이를 호출하는 FTP `wconnect`의 실패 복구를 opt-in. false면 기존처럼 실패한 대상 설정을 유지 |
| `attempt_timeout_sec` | 새 연결 확인 예산 | int | `15` | 1~15초 | yes | next-command | `enabled=true`일 때의 목표 association 확인 예산. FTP 30초 제한 안에 복원 예산을 남기도록 최대 15초. false이면 기존 `ASSOC_TIMEOUT_DEFAULT` 유지 |
| `rollback_timeout_sec` | 이전 연결 복원 확인 예산 | int | `5` | 1~5초 | yes | next-command | 이전 프로필 복원·reconfigure 후 이전 association 확인 예산 |

**비고 (connect_fallback)** — 소비: `wifi.sh`. 이 정책은 사용자가 직접 실행한 CLI/FTP
connect에만 적용된다. OPC의 경쟁 wireless profile/radio helper write는 같은 인터페이스의
active fallback과 충돌하면 busy로 거부되지만 OPC helper가 스스로 fallback을 시작하지는
않는다. ChangeIp의 IP/route 처리는 기존의 별도 계약을 유지한다. checker/background reconnect/roam도 실행
주체가 아니며, Mode A(`generate_network_blocks=true`)와 다중 `network` 구성의 선택·복구는
supplicant가 소유하므로 이 정책에서 제외된다.

마지막으로 association까지 검증된 완전한 프로필(SSID, 주파수 정책, 인증 설정)만
`/run/wifi` 아래 인터페이스별 mode `0600` 상태로 보관한다. 재부팅 뒤에는 유지되지 않는다.
가능하면 `wssid`/`wfreq` 및 CLI의 PSK/key 변경을 staging하기 전에 현재 연결 프로필을
검증해 저장하고, 목표 연결 성공 뒤 새 프로필로 갱신한다. 검증되지 않은 설정 사본은
known-good으로 승격하지 않는다. known-good이 없어도 새 연결 시도는 허용하되 실패 시
`fallback-unavailable`을 로그에 명시한다.

복구 가능한 실패면 이전 프로필을 되쓰고 reconfigure한 뒤 이전 association까지 확인한다.
복원 성공 여부와 무관하게 원래 nonzero connect 결과를 반환한다(일반 association/control
오류는 7/8). 사용자 출력은 `fallback restored`/`fallback failed`/`fallback unavailable`,
syslog는 `outcome=restored`/`outcome=restore-failed`/`outcome=fallback-unavailable`로
구분한다. active fallback 동안 같은 인터페이스의 설정 변경과 런타임 연결 변경(OPC의
wireless profile/radio helper write 포함)은 busy(코드 6)로 거부하고 조회는
허용한다. 시간값은 userspace의 경과 시간 예산이며 커널 I/O가 멈춘 경우까지 강제로
중단하는 hard cap을 보장하지 않는다.

#### 3.10.2 mlanN.logger (per-iface 로거)

| 경로(`mlanN.logger.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `link_interval_sec` | 링크 로거 주기 | float | `0.9` | 초(>0) | yes | daemon-restart | mlanN>global 우선 |
| `stat_log_interval_sec` | 통계 로그 기록 주기 | int | `1` | 초(>0) | yes | daemon-restart | mlanN>global 우선 |
| `stat_check_interval_sec` | 통계 체크 주기 | int | `1` | 초(>0) | yes | daemon-restart | mlanN>global 우선 |
| `stat_reset_interval_sec` | 통계 리셋 주기 | int | `604800` | 초(7일) | yes | daemon-restart | mlanN>global 우선 |
| `bgscan_stale_threshold_sec` | bgscan stale 임계 | int | `600` | 초(양의 정수) | yes | daemon-restart | `beacon.json` stale 엔트리 프루닝 기준. 소비 `wifi_logger_scan.py`. 양의 int 아니면 코드 기본 600 + warn |
| `fwcfg_watch_sec` | FW 설정 변화 감시 주기 | float | `60` | 초(>=0, 0=끔) | yes | daemon-restart | `rate_adapt`/`antcfg`/`mcs_tier` 를 라운드로빈 관측해 변화 시 syslog `warn`. 소비 `wifi_logger_link.py`. 복구는 하지 않는다 |
| `radio_log_interval_sec` | radio.log 기록 주기 | int | `5` | 초(>=0, 0=끔) | yes | daemon-restart | syslog local4 → `/var/log/cantops/radio.log` 한 줄: bssid·채널·대역폭, 비콘 수신·미스 총개수(드라이버 카운터)와 직전 줄 이후 증가분(`bcn=12345(+50)`), 운용 채널 사용률(Δbusy/Δactive). 증가분을 낼 수 없으면 `bcn=37(-)`처럼 총개수만, 계산할 수 없는 값은 `-`, 연결이 끊긴 동안은 쓰지 않는다. 소비 `wifi_logger_link.py` (#459) |
| `rx_mismatch_enabled` | RX 불일치(MAC 중복 의심) 감지 로그 | bool | `true` | true\|false | yes | daemon-restart | 10초 창마다 펌웨어 유니캐스트 대비 호스트 유니캐스트가 1/4 미만이면 logger.log `warn` 1줄(최대 1분 1줄), 회복 시 `info`. 무선 인터페이스와 브리지가 받은 수 가운데 큰 쪽이 펌웨어 유니캐스트의 3/4 이상인 창은 경고하지 않는다(#667). 소비 `wifi_logger_link.py`. 복구는 하지 않는다 (#375) |
| `tx_stall_enabled` | 송신 멈춤 감지 로그 | bool | `true` | true\|false | yes | daemon-restart | 10초 창마다 드라이버가 펌웨어에 넘긴 프레임 수와 펌웨어가 보낸 수를 비교해, 넘긴 수가 10 이상인데 보낸 수가 1/2 미만인 창이 3번 이어지고 셋을 합쳐 1/4 미만이면 logger.log `warn` 1줄, 회복 시 `info`. 소비 `wifi_logger_link.py`. 복구는 `checker.TX_STALL_RECONNECT` (#631) |
| `logger.enabled` | 로거 데몬 활성화 | bool | `mlan0=true / mlan1=false` | true\|false | yes | daemon-restart | `wifi_logger@mlanN` enable/disable. `mlanN.enabled=false`면 강제 disable |

#### 3.10.3 mlanN.periodic_roam / bgscan

| 경로(`mlanN.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `periodic_roam.interval` | legacy 주기 값 | int | `60` | 호환 보존 | no | na | **DEPRECATED/미사용** |
| `periodic_roam.scan_before_roam` | legacy 스캔 값 | bool | `true` | 호환 보존 | no | na | **DEPRECATED/미사용** |
| `periodic_roam.enabled` | legacy periodic owner | bool | `false` | true\|false | no | na | **DEPRECATED**. true도 경고 후 `wifi_periodic_roam@mlanN` 강제 disable+stop, unit ExecCondition으로 실행 차단 |
| `bgscan.interval` | 백그라운드 스캔 주기 | int | `60` | >0 | yes | runtime | 매 스캔 직전 재로드(무재시작) |
| `bgscan.ssid_filter` | SSID directed probe | bool | `true` | true\|false | yes | runtime | false면 광범위 undirected 스캔 |
| `bgscan.freq_filter` | 주파수 필터(legacy) | bool | `true` | true\|false | no | runtime | **DEPRECATED**. 공통 global `freq_list`가 있으면 false도 무시하고 iw/wpa_cli 모두 같은 목록 강제 |
| `bgscan.passive` | iw safety compatibility | bool | `true` | true\|false | yes | runtime | `wifi_roam` owner/`iw` periodic bgscan에서는 `bgscan.passive=true`를 수용하지만 supported mlan hardware의 data-plane safety를 위해 once-per-process warning 후 active scan으로 강제한다. wpa native owner/`wpa_cli`는 계속 `passive=1`을 보낸다. `STAGED_SCAN.home_passive`와 별개이며 변경하지 않는다 |
| `bgscan.emit_roam_hint` | roam hint 발행 | bool | `true` | true\|false | yes | runtime | iw/wifi_roam owner에서만 유효. wpa native owner에서는 강제 비활성 |
| `bgscan.enabled` | package 백그라운드 스캔 | bool | `mlan0=true / mlan1=false` | true\|false | yes | boot | `wifi_bgscan@mlanN` enable/disable. false여도 wpa 장애 복구 scan 유지 |

**비고 (bgscan owner)** — 별도 backend 필드를 만들지 않는다. 부팅 정책 적용기가
`roaming.enabled`/`bgscan.enabled`/topology/extra를 `/run` snapshot으로 한 번 고정하고
`wifi_bgscan.py`와 `wifi_roam.py`가 이를 읽는다. persisted JSON 편집 뒤 daemon을
재시작해도 snapshot이 우선하므로 이 토글은 아래 표처럼 **reboot 항목**이다.

#### 3.10.4 mlanN.roaming (wifi_roam.py 로밍)

| 경로(`mlanN.roaming.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `use_signal_avg` | 평균 신호 사용 | bool | `true` | true\|false | yes | daemon-restart | true=평균(안정), false=순간값 |
| `DEFAULT_TH_2G` | 2.4GHz 로밍 임계값 | int | `-75` | 음수 dBm | yes | daemon-restart | 이 값 이하이면 로밍 시도 (JSON 단일 소스, conf `#!TH_2G=` 마커 미사용) |
| `DEFAULT_TH_5G` | 5GHz 로밍 임계값 | int | `-75` | 음수 dBm | yes | daemon-restart | 이 값 이하이면 로밍 시도 (JSON 단일 소스, conf `#!TH_5G=` 마커 미사용) |
| `DIFF_TH` | 후보 AP 최소 RSSI 차 | int | `7` | >=0 dB | yes | daemon-restart | 클수록 보수적 |
| `CHECK_INTERVAL` | 로밍 체크 주기 | int | `1` | >=1 초 | yes | daemon-restart | 고정 체크 주기(ADAPTIVE_INTERVAL 은 감사 D1로 제거됨) |
| `extra_ssids` | 추가 스캔 대상 SSID | array | `[]` | 문자열 배열, 각 UTF-8 1..32 encoded bytes(같은 psk/key_mgmt) | caution | reboot | base/extra 중복을 제거한다. 두 모드의 bgscan active probe에 추가한다. 모드A에서는 추가 network 블록과 자동 로밍 후보를 만들고, 모드B에서는 후보를 현재/base SSID로 제한한다. wifi_roam active probe는 별도 옵션으로 제어한다 |
| `extra_ssids_in_roam_scan` | 추가 SSID 로밍 스캔 probe | bool | `true` | true\|false | yes | runtime | 두 모드의 wifi_roam active scan에 적용. false여도 현재/base SSID probe, bgscan probe, network 블록과 로밍 후보는 그대로. Mode A에서 끄면 숨김 extra SSID 발견이 늦거나 실패할 수 있다. JSON 저장 후 wifi_roam SIGHUP 적용 |
| `generate_network_blocks` | topology 결정자 | bool | `false` | true\|false | caution | reboot | false=모드B(단일 블록, cross-SSID 자동전환 없음), true=모드A(다중 블록/자동 cross-SSID) |
| `ROAM_CROSS_FAIL_RETRY_COUNT` | cross-SSID 재시도 횟수 | int | `2` | >=0 (모드A 전용) | yes | daemon-restart | 초과 시 지수 backoff로 후보 제외. **모드B 무효**(`x-inert-in-mode: B`) |
| `ROAM_NO_RESULT_FAST_COUNT` | backoff 레벨당 반복 횟수 | int | `3` | >=1 | yes | daemon-restart | 각 주기를 N tick 유지 후 2배(플래토 곡선, 기본 3,3,3,6,6,6,…). 1=레거시(매 tick 2배) |
| `SCAN_NO_RESULT_SLEEP` | 스캔 무결과 대기 | int | `3` | >=1 초 | yes | daemon-restart | 지수 backoff 시작값 |
| `ROAM_SUCCESS_SLEEP` | 로밍 성공 후 대기 | int | `3` | >=1 초 | yes | daemon-restart | 성공 후 재체크 대기 |
| `enabled` | proactive roam owner | bool | `mlan0=true / mlan1=false` | true\|false | yes | reboot | true=`wifi_roam`+iw, false=wpa native+wpa_cli. boot snapshot에 latch |
| `PREDICTIVE_ROAM.enable` | 예측 로밍 | bool | `false` | true\|false | yes | daemon-restart | RSSI 하락 추세 시 조기 로밍 |
| `PREDICTIVE_ROAM.threshold_boost` | 예측 임계 부스트 | int | `5` | >=0 dB | yes | daemon-restart | 하락 추세 시 임계값에 더하는 부스트 |
| `PREDICTIVE_ROAM.trend_window_size` | 추세 샘플 수 | int | `5` | >=1 | yes | daemon-restart | 추세 계산 RSSI 샘플 수 |
| `PREDICTIVE_ROAM.trend_history_max_age` | 추세 샘플 최대 수명 | int | `30` | >=1 초 | yes | daemon-restart | 이 시간 지난 샘플 폐기 |

> `LOAD_BASED_ROAM`·`ADAPTIVE_INTERVAL`·`POST_ROAM_ARP_OPTIMIZATION`(+`PEER_WARMUP`) 키는 감사 D1(2026-07-31)로 제거됨 — WebUI 에 노출하지 말 것.
| `PING_PONG_PREVENTION.enable` | 핑퐁 방지 | bool | `true` | true\|false | yes | daemon-restart | AP 간 반복 로밍 방지 |
| `PING_PONG_PREVENTION.window` | 핑퐁 감시 구간 | int | `20` | >=1 초 | yes | daemon-restart | 로밍 횟수 감시 구간 |
| `PING_PONG_PREVENTION.max_roams_in_window` | 구간 내 최대 로밍 | int | `3` | >=1 | yes | daemon-restart | 초과 시 detection_time 동안 억제 |
| `PING_PONG_PREVENTION.detection_time` | 핑퐁 억제 시간 | int | `10` | >=1 초 | yes | daemon-restart | 감지 후 로밍 억제 시간 |
| `STAGED_SCAN.enable` | 로밍 판정 스캔 | bool | `true` | true\|false | yes | runtime | 단일 freq=홈채널 우선, 다중 freq=전체 directed active |
| `STAGED_SCAN.skip_redundant_active` | 단일채널 중복 스킵 | bool | `true` | true\|false | yes | runtime | 단일채널 passive 모드에서 이웃을 관측하면 추가 active 생략. home_passive=false는 항상 active 1회 |
| `STAGED_SCAN.home_passive` | 단일채널 홈 passive | bool | `true` | true\|false | yes | runtime | 단일 freq 전용. false=directed active; 다중 freq에서는 무시 |
| `GOOD_SIGNAL_RESET_GATE.enable` | good-signal 리셋 게이트 | bool | `true` | true\|false | yes | runtime | 정체 시 backoff streak 유지. 판정 2dB/결합 유예 40초는 코드 고정. CLI `wifi <n> roam gate` |

**비고 (roaming)** — owner/topology는 부팅 시 확정하며 runtime hot switch하지 않는다.
- `mlanN.enabled=false`면 하위 로밍/스캔/logger/checker/arping 데몬은 상위 게이트로 강제 disable.
- Mode A는 `extra_ssids`를 다중 블록으로 생성한다. wifi_roam owner는 exact BSSID를 pin/확인하고, wpa native owner는 wpa 기본 cross-SSID 선택 정책을 수용한다. `extra_ssids_in_roam_scan=false`여도 extra는 wifi_roam 자동 로밍 후보로 남지만 directed probe가 없어 숨김 SSID의 발견이 늦거나 실패할 수 있다.
- Mode B는 단일 블록이다. `extra_ssids`는 boot snapshot에서 bgscan active scan에 들어가고, `extra_ssids_in_roam_scan=true`일 때 wifi_roam active scan에도 들어간다(현재 연결 SSID는 항상 유지). 자동 로밍 후보와 network 블록은 늘리지 않는다. `ssid_filter=false`와 extras가 함께 있으면 bgscan은 기본 SSID와 extras를 지정 probe하고 wildcard로 광범위 탐색도 유지한다. extras가 비면 기존 스캔 명령을 유지한다. native owner에서 `bgscan.passive=true`면 probe를 보내지 않는다. 수동 `passive_roam`은 같은 SSID 전용이며 망 전환은 `wifi <iface> connect <ssid>`로 한다.
- Mode B에서 부팅 base A·extra B로 시작한 뒤 수동으로 B에 연결하면 conf의 현재 base가 B로 바뀐다. 다음 스캔은 B를 probe하지만 A가 extra에 없으면 A로의 복귀를 미리 probe하지 않는다. `extra_ssids` 변경은 재부팅해야 적용된다.
- 부팅 snapshot은 base와 같은 항목 및 extra 간 중복을 첫 출현 순서를 보존해 제거하고, 새 snapshot 커밋 성공 뒤 제거 개수를 warning으로 한 번 남긴다. 이전 패키지가 만든 비정규 v1 snapshot은 덮어쓰지 않고 소비 시 같은 규칙으로 정규화한다. 다만 Mode B에서 `wifi connect` 전환 후 live base가 boot-latched 후보와 같아지는 것은 정상이며, 같은 SSID 내 수동 BSSID 로밍을 계속 지원한다.
- 수동 `passive_roam`(`wifi <n> roam`)은 두 모드 모두 같은 SSID 안의 BSS 전환 전용이다. cross-SSID는 Mode A에서 자동 owner가, Mode B에서 `wifi connect`가 수행한다.
- 모든 블록은 전역과 동일한 공통 `freq_list`를 사용한다. SSID별 주파수 분리는 UI에서 제공하지 않는다.

#### 3.10.4a mlanN.roam_garp (로밍 직후 gratuitous ARP)

| 경로(`mlanN.roam_garp.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `enabled` | 로밍 후 GARP 발사 | bool | `false` | true\|false | caution | event | 로밍(connected/roamed) 시 무선 iface IP로 `arping -U` 발사해 스위치 FDB 재학습을 강제한다(#234). 기본 false(opt-in). 무선전용·관리-IP 스코프 — iface에 IPv4가 있을 때만 발사한다. DFK peer-route는 관리 IP를 mlan0에 두므로 발사하고, mlan0에 IP가 없는 순수 브리지 구성에서는 no-op. 발사 뒤 journal에 `ROAM_GARP ip=<IP> rc=<종료 코드>`를 남긴다. 갭 소멸 검증=#234, IP 없는 브리지의 근본책=wlan-driver-v2#47 |

#### 3.10.5 mlanN.mcs_tier

| 경로(`mlanN.mcs_tier.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `enabled` | MCS tier 제한 활성화 | bool | `true` | true\|false | mlan0=no / mlan1=caution | boot + link verify/reconnect | association 전 SET 후 GET 검증. imx93 mlan0 제품 기본은 true — 부팅 게이트 대상은 아니라(antcfg 축만 검사) 현장 조정은 가능하나, ht 를 내리면 VHT·HE TX NSS 까지 함께 깎인다 |
| `ht` | MCS HT tier 값 | string | `mlan0="15" / mlan1="7"` | `"7"`\|`"15"` | mlan0=no / mlan1=caution | boot | imx93 mlan0은 `"15"` 고정 — mcs_tier 는 순수 MCS 상한만 담당하고 NSS 제한은 antcfgnss 니블이 전담한다. `"7"` 로 내리면 HT 뿐 아니라 **VHT·HE TX NSS 까지 1 로 떨어진다**(실측). mlan1은 `"7"`. 양쪽 iface 필수 |
| `vht` | MCS VHT tier 값 | string | `7` | `"7"`\|`"8"`\|`"9"` | mlan0=no / mlan1=caution | boot | imx93 mlan0은 `"7"` 고정 |
| `he` | MCS HE tier 값 | string | `mlan0="both 7" / mlan1=""` | mlan0=`"both 7"`\|`"both 9"`\|`"both 11"`; mlan1=`""` | mlan0=no / mlan1=caution | boot | imx93 mlan0은 `"both 7"` 고정. mlan1(ac)은 HE 미지원. HE 는 **mlan0 에서 11ax 가 켜질 때만** 적용한다 — `mlan0.STANDARD`, 비면 `global.STANDARD`, 둘 다 비면 `global.DEV_CAP_MASK` 원시값(bit 16 = 0 이면 11ax 꺼짐, bit 10 = 0 이면 5 GHz 꺼짐 — 둘 중 하나면 HE 없음, 못 읽음·없음=칩 기본=11ax) 순으로 읽고(`n`·`ac` 는 11ax 아님), mlan1 은 `STANDARD` 와 무관하게 늘 HE 없음(#516) |

**비고 (mcs_tier)** — 소비: `wifi_init.sh`, `wifi_event.sh`, `wifi_apply_enabled.sh`, `wifi.sh`.
HE 적용 판정은 위 `he` 행의 규칙을 설정 검증·적용·연결 뒤 확인·`wifi_event@` 기동 조건이 한 함수로 공유한다. UI 는 `mlan0.STANDARD` 가 비어 있어도 `global.STANDARD`·`DEV_CAP_MASK` 로 11ax 가 켜지면 `he` 를 필수 입력으로 다룬다.
`enabled=true`인데 필드가 partial/invalid이면 해당 MCS section을 경고 후 skip한다. HT/VHT 또는 명확한
비영 HE 불일치는 supplicant 시작을 차단한다. 단, mlan0의 association 전 HE Tx/Rx가 모두 0x0000이면
pending으로 기록한다. 첫 연결 GET이 FW 기본값이면 connected SET으로 다음 association 값을 저장하고
MCS lock 해제 뒤 `wifi <iface> connect`를 한 번만 요청한다. 이 경로는 scan-transition lock과 fresh
association proof를 사용한다. 다음 CONNECTED 검증 성공 시 pending/1회 마커를 제거한다. 실패 시
반복 재연결이나 reboot 없이 링크와 pending을 유지한다. CLI 수정은 다음 부팅에 적용된다.

#### 3.10.5a 대역폭·MCS 상한 (현장 설정, #505)

현장 WebUI 가 제공하는 전송 제한은 아래 두 가지다. 고정 MCS·DCM 은 제공하지 않는다(§3.10.6a).

| 설정 | 저장 키 | 즉시 적용(CLI) | 재부팅 적용 |
|---|---|---|---|
| 대역폭 상한 | `mlanN.radio.bw` (`20`\|`40`\|`80`\|`auto`, 키 없음=AP 따름) | `wifi <iface> bw <값>` 으로 올려 두고 `wifi <iface> radio-apply` — cap 을 바꾸고 재결합을 요청한 뒤 새 결합(CONNECTED 이벤트)이 확인되면 저장한다. 재결합 요청 뒤 실제 시간 15 s(`radio-apply <초>` 로 조정) 안에 확인되지 않으면(재결합 없음·미연결) cap 을 되돌리고 종료 코드 8 로 끝나며 저장하지 않는다. `default` 는 키를 지운다 | `wifi_init.sh` 가 연결 전에 cap 을 다시 건다 |
| MCS 상한 | `mlanN.mcs_tier.{ht,vht,he}` (§3.10.5) | 없음 — `wifi <iface> mcs ...` 는 JSON 만 바꾼다(연결 중 SET 은 현재 association 을 바꾸지 못한다) | association 전 SET 후 GET 검증 |

**한계 (UI 에 그대로 알릴 것)**
- **CLI 와 OPC 의 저장 기준이 다르다.** CLI `radio-apply` 는 새 결합을 확인해야 저장한다. 그래서 연결되지 않은 장치나 AP 채널이 freq_list 밖인 장치에서는 종료 코드 8 로 끝나고 저장하지 않는다. OPC 적용(`opc_wlan_apply.sh`)은 결합을 기다리지 않고 저장하며, 결합은 비동기로 이어진다.
- **MCS 7 밑으로는 제한할 수 없다.** mcstiercfg 단계는 ht `7`/`15`(사실상 NSS 1/2), vht `7`/`8`/`9`, he `7`/`9`/`11` 뿐이고 제품 기본(vht `7`, he `both 7`)이 이미 가장 낮다. imx93 mlan0 은 이 값이 제품 불변식이라 편집 대상도 아니다. 비트맵(`ratemaxcfg`·`ratebitmapcfg`)으로 더 낮추면 대역폭 제한과 겹쳐 송신이 무너질 수 있어 현장에 쓰지 않는다.
- **ax 의 AP→보드 폭.** `radio.bw` 는 HT·VHT 능력(htcapinfo·vhtcfg)과 함께, mlan0 의 11ax 가 켜져 있으면(유효 STANDARD 가 `n`·`ac` 가 아니면 — iface 값이 비면 global 값. 두 STANDARD 가 모두 비면 부팅 때처럼 `DEV_CAP_MASK` 원시값을 드라이버처럼 공백·탭을 지우고 읽어, 11ax 를 끄는 값(bit 16 = 0, 예: `0xfffcffff`)이나 5 GHz 를 끄는 값(bit 10 = 0)이면 다루지 않는다) HE 능력의 5 GHz 40/80 MHz 비트(`11axcfg` PHY byte0 B2)를 `20` 에서 내리고 `40`·`80`·`auto`·`default` 에서 되돌린다(HE-MCS 맵은 그대로). 80 MHz HE AP 실측(bw 기본, 2026-11-28): B2 를 내리면 AP→보드가 HE 20 MHz, 되돌리면 HE 80 MHz 였다. 2.4 GHz 로 연결된 동안에도 `11axcfg` GET 이 5 GHz 레코드를 줘 같은 단계가 경고 없이 돈다(i.MX93, 2026-11-29 실측). `40` 은 HE 능력에 따로 표시할 비트가 없어(B2 = 40·80) AP→보드 폭을 결합 요청의 운영 모드 통지에 맡긴다 — 랩 AP 는 HE 40 MHz 로 좁혔지만 통지를 따르지 않는 AP 는 80 MHz 로 보낼 수 있다(추정, 관측 없음). HT·VHT 만 바꾸던 때 랩 시험 1회(2026-11-23)에서 `20` 뒤에도 AP→보드가 HE 80 MHz 로 남은 적이 있다(조건 차이 미확인). 결합 전 GET 에 HE 레코드가 비면 부팅 때 B2 를 내리지 못하고 warn 로그만 남으며, 이때 AP→보드 폭은 운영 모드 통지에 맡긴다. i.MX93 은 결합 전 GET 을 호스트 사본으로 채워, 재부팅 뒤 부팅 경로가 결합 전에 B2 를 내리고 첫 결합의 AP→보드 폭이 HE 20 MHz 였다(2026-11-29 실측). radio-apply·OPC 도 HE 레코드를 못 읽으면 HT·VHT 제한만 적용하고 경고를 남긴다(radio-apply 는 출력과 로그, OPC 는 stderr — opcd 저널).
- **ax 의 보드 송신 폭.** 위 능력 값은 AP 가 보드에 보내는 폭만 정한다. 보드가 보내는 폭은 펌웨어 전송률 적응이 `httxcfg` Bit 1(20/40 MHz 송신 허용, 부팅 기본값 0x63 = 켜짐)에 따라 고른다. 80 MHz HE AP 실측(i.MX93, 2026-12-02): HE 능력·htcapinfo 를 20 으로 내려도 `bw 40` 바로 뒤의 `bw 20` 에서 보드 송신은 4번 모두 40 MHz 였다(AP 수신 폭, 상향 129.6~139.5 Mbps — 20 MHz 1SS MCS7 PHY 86 Mbps 초과). 같은 상태에서 `httxcfg 0x61`(Bit 1 끔)을 넣자 재결합 없이 20 MHz 로 내려갔고 0x63 으로 되돌리자 40 MHz 로 돌아왔다. 그래서 mlan0 의 11ax(위 HE 단계와 같은 판정)에서는 `20` 이 `httxcfg` 를 0x61 로, `40`·`80`·`auto`·`default` 가 부팅 기본값 0x63 으로 둔다. n·ac 의 송신 처리와 mlan1 은 바꾸지 않는다(mlan0 이 n·ac 면 앞선 ax `20` 이 남긴 값만 부팅 기본값으로 돌린다). radio-apply 롤백·OPC 복원은 적용 전 값을 대역별로 되돌린다. 이 단계가 실패해도 bw 적용은 되돌리지 않고 경고만 남긴다(radio-apply 출력·로그, OPC stderr, 부팅 err 로그). 드라이버는 이 값을 다시 넣지 않으므로 펌웨어가 다시 올라오면 사라질 수 있고(추정), 다음 부팅이나 radio-apply 가 다시 맞춘다. README_MLAN 은 htcapinfo 에서 20/40 을 끄면 `httxcfg` 와 상관없이 40 MHz 로 보내지 않는다고 적지만 위 HE 실측과는 맞지 않았다.
- **대역폭을 좁히기 전에 on_connect 고정 전송률을 걷어 낸다.** ac·ax 에서 대역폭 상한과 고정 MCS(`txratecfg`·`ratebitmapcfg`)가 겹치면 송신이 무너진다(§3.10.6a 금지 조합). 기존 현장 설정의 `mlanN.on_connect.commands` 에 이런 명령이 남아 있을 수 있으므로, UI·Save API 는 ac·ax 인터페이스에서 `radio.bw` 를 `20`·`40` 으로 저장·적용하려 할 때(또는 좁혀진 상태에서 그런 명령을 추가하려 할 때) 거부하거나 경고하고, 먼저 그 항목을 지운 뒤 `wifi_event@<iface>` 를 재시작하게 한다(§3.10.6).

#### 3.10.6 mlanN.on_connect

| 경로(`mlanN.on_connect.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `enabled` | 연결 후 명령 실행 활성화 | bool | `mlan0=true / mlan1=false` | true\|false | yes | daemon-restart | AP 연결/로밍 후 commands 실행 여부 |
| `commands` | 연결 후 실행 명령 목록 | array | `[]` | shell 명령 문자열 배열 | caution | daemon-restart | 순서대로 실행(실패는 로그만). **command injection 위험** |

**비고 (on_connect)** — 소비: `wifi_event.sh`. 서비스 시작 때 한 번 읽으므로 바꾼 뒤 `wifi_event@<iface>` 를 재시작해야 반영된다. 명령은 `connected to` 이벤트와 시작 시 이미 연결돼 있을 때 실행되고, FW 가 직접 로밍해 `roamed to` 로 알리는 경로에서는 실행되지 않는다. JSON이 group/world-writable이면 `on_connect` 무력화(권한 가드). UI 편집 시 명령 내용 검증 필요.

#### 3.10.6a 시험용 고정 전송률 (현장 미제공, #505)

`txratecfg`·`ratebitmapcfg` 고정은 **시험 전용**이다. WebUI 메뉴로 만들지 않는다. 시험 때는 `on_connect.commands` 나 수동 `mlanutl` 로 건다. 같은 BSS 재결합 뒤 고정이 Auto 로 풀린 관측이 있어, 유지하려면 연결마다 다시 거는 `on_connect` 가 필요하다.

| 시험 목적 | 명령 | 비고 |
|---|---|---|
| MCS 만 고정 | `ratebitmapcfg` 2-word(OFDM 6M 바닥 + HT·VHT·HE word 에 같은 `1<<MCS`) | 드라이버가 Auto 로 판정해 다른 BSS 로밍도 된다 |
| AP 보다 좁은 대역폭 + MCS, 표준 n | `wifi <iface> mode n` + `wifi <iface> bw 20` → `wifi <iface> radio-apply` → 2-word | `mode`·`bw` 는 올려 두기만 하므로 `radio-apply` 로 적용해야 한다. 적용에 성공하면 JSON 에 저장돼 재부팅 뒤에도 남는다 |
| AP 보다 좁은 대역폭 + MCS, 표준 ac·ax | `txratecfg <format> <index> <nss> <rate_setting>`(예: HE MCS3 20 MHz `3 3 1 0x200`, VHT `2 3 1 0x200`. rate_setting 은 bit2-4 대역폭 0/1/2=20/40/80, bit8 DCM, bit9 LDPC) | 단일 고정 — 아래 로밍 주의 |
| 레거시 a·g·b | 비트맵 또는 `txratecfg 0 <idx>` | |

- **HT·VHT·HE 단일 고정(`txratecfg`) 상태로는 다른 BSS 로 결합하지 못한다**(드라이버 결합 검사, jhw7500/wlan-driver-v2#129 — 현장 미사용이라 수정하지 않음). BSS 가 하나인 환경에서 시험하거나 로밍·재연결 데몬(`wifi_roam@`, `wifi_bgscan@`, `wifi_checker@`)을 멈추고 시험한다.
- **시험이 끝나면** `on_connect.commands` 에서 고정 전송률 항목을 지우고 `wifi_event@<iface>` 를 재시작한다(시작 때 한 번 읽으므로 남겨 두면 다음 연결 때 고정이 다시 걸린다). 멈춘 `wifi_roam@`·`wifi_bgscan@`·`wifi_checker@` 를 다시 시작하거나 재부팅하고, `mlanutl <iface> txratecfg 0xff` 로 라이브 고정을 푼다. n 모드 시험으로 바꾼 `mode`·`bw` 도 원래 값으로 올려 `radio-apply` 한다(`bw default` 등).
- **금지 조합**: ac·ax 에서 대역폭 제한(`wifi <iface> bw 20` 등)과 고정 MCS 를 함께 쓰지 않는다. HE `txratecfg` 고정은 LG 1 Mbps 로 무너지고, 2-word 는 6M 바닥이 되며 HE 80 MHz AP 에서는 12~60초 뒤 송신이 멈춰 재연결로만 회복된다. n 모드에서는 정상이다.
- 11b 속도를 끈 AP 에서 b 를 고정하면 연결은 되지만 1 Mbps 로만 나간다(설정 실패로 드러나지 않는다).
- 조회 한계: `getdatarate` 는 스캔 뒤 링크 폭(예: 80 MHz)을 보이지만 공중 데이터는 고정한 폭(20 MHz)을 유지한다. DCM 은 보드 조회로 보이지 않는다.
- DCM 고정은 시험에서도 피한다. 80 MHz 링크에서 A-MSDU 송신 실패(jhw7500/wlan-driver-v2#130)와 스캔 뒤 송신 불가가 있었고, Auto 는 약전계에서 스스로 DCM 까지 내려간다.

#### 3.10.7 mlanN.checker (연결 감시·복구·재부팅 정책)

| 경로(`mlanN.checker.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `LIMIT_CNT` | F/W 부재 감내 카운트 | int | `5` | 양의 정수 | caution | daemon-restart | 초과 시 재부팅 정책 트리거 |
| `MAX_UNSTABLE_DURATION` | 불안정 감내 시간(초) | int | `10` | 양의 정수 | yes | daemon-restart | 미연결 지속 시 한 번 재연결 요청. AP 부재만으로 wpa 재시작하지 않음 |
| `MAX_REBOOT_COUNT` | 재부팅 루프 상한 | int | `3` | 양의 정수 | caution | daemon-restart | 쿨다운 창 내 재부팅 초과 시 거부(exit 11) |
| `REBOOT_COOLDOWN_SEC` | 재부팅 쿨다운(초) | int | `300` | 양의 정수 | caution | daemon-restart | 이 창 내 재시도는 루프 카운트↑ |
| `MIN_UPTIME_SEC` | 최소 부팅 후 시간(초) | int | `30` | 0 이상 정수 | caution | daemon-restart | 미만이면 재부팅 거부(exit 10). 커널 uptime 기준 |
| `FAULT_REASSOC_CNT` | 결함 reassoc 임계 | int | `2` | 양의 정수(<RESTART) | yes | daemon-restart | station dump 결함 사다리 1단계 |
| `FAULT_RESTART_CNT` | 결함 재시작 임계 | int | `4` | 양의 정수(<REBOOT) | yes | daemon-restart | 사다리 2단계(wpa 재시작) |
| `FAULT_REBOOT_CNT` | 결함 재부팅 임계 | int | `6` | 양의 정수 | caution | daemon-restart | 사다리 최종 단계(재부팅) |
| `RECONFIGURE_GRACE_SEC` | reconfigure 유예(초) | int | `20` | 양의 정수 | yes | daemon-restart | conf 재로드 직후 불안정 사다리 억제 |
| `TX_STALL_RECONNECT` | 송신 멈춤 시 재연결 | bool | `false` | true\|false | yes | daemon-restart | `logger.tx_stall_enabled` 가 감지한 송신 멈춤을 재연결로 푼다. 한 시간에 최대 3번, 재부팅 없음 (#631) |
| `enabled` | checker 데몬 활성화 | bool | `mlan0=true / mlan1=false` | true\|false | yes | boot | `wifi_checker@mlanN` enable/disable |

**비고 (checker)** — 소비: `wifi_checker.sh`, `MAX_REBOOT_COUNT`/`REBOOT_COOLDOWN_SEC`/`MIN_UPTIME_SEC`는 `wlan_reboot_policy.sh`(env로 전달), `enabled`는 `wifi_apply_enabled.sh`. 재부팅 정책에 직접 영향하는 항목은 caution.

#### 3.10.8 mlanN.arping (게이트웨이 도달성 감시)

| 경로(`mlanN.arping.`) | 라벨 | 타입 | 기본값 (mlan0 / mlan1) | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `threshold` | ARP 무응답 임계 | int | `10` | 양의 정수 | yes | daemon-restart | 연속 무응답 도달 시 임계 처리(현재 로그만) |
| `cooldown_sec` | 임계 도달 후 쿨다운(초) | int | `10` | 양의 정수 | yes | daemon-restart | 다음 시도 전 대기 |
| `loop_delay_sec` | 메인 루프 주기(초) | int | `10` | 양의 정수 | yes | daemon-restart | 성공 시/대기 폴링 주기 |
| `timeout_sec` | arping 응답 타임아웃(초) | int | `3` | 양의 정수 | yes | daemon-restart | 단건 arping `-w` 값 |
| `sweep_timeout_sec` | sweep arping 타임아웃(초) | int | `1` | 양의 정수 | yes | daemon-restart | 서브넷 스윕 개별 대상 타임아웃 |
| `sweep_parallel_limit` | sweep 병렬 상한 | int | `50` | 양의 정수 | yes | daemon-restart | 동시 arping 백그라운드 프로세스 최대 |
| `enabled` | arping 데몬 활성화 | bool | `false` | true\|false | yes | boot | `wifi_arping@mlanN` enable/disable |

**비고 (arping)** — 소비: `wifi_arping.sh`, sweep은 `wifi_arping_sweep.sh`, `enabled`는 `wifi_apply_enabled.sh`.
- (참고) 코드가 JSON 값을 무조건 대입하므로 `THRESHOLD`/`LOOPDELAY` 등 **환경변수 override는 사실상 무시**되고 JSON이 우선한다(구 주석의 "하위 호환"은 stale).
- `wifi_arping_sweep.sh`는 CIDR을 항상 mlan0 기준으로 산출하므로, mlan1에서도 mlan0 서브넷을 스윕한다.

### 3.11 snmp (snmpd 조건부 기동 + 트랩)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `snmp.enabled` | snmpd 서비스 활성화 | bool | `false` | true\|false | caution | boot | `wifi_apply_enabled.sh`가 `snmpd.service` enable/disable 동기화 + `wifi_services.sh` start. **기본 off(opt-in, UDP161 보안)** |
| `snmp.trap.enabled` | SNMP 트랩 송신 활성화 | bool | `false` | true\|false | yes | runtime | 무선 링크/채널 이벤트 시 snmptrap 송신 |
| `snmp.trap.link` | 무선 링크 트랩 송신 | bool | `true` | true\|false | yes | runtime | `snmp.trap.enabled`가 켜졌을 때 링크 up/down 트랩을 보낼지(FTP `SNMP_TRAP_WLAN`) |
| `snmp.trap.channel` | 채널 변경 트랩 송신 | bool | `true` | true\|false | yes | runtime | `snmp.trap.enabled`가 켜졌을 때 채널 변경 트랩을 보낼지(FTP `SNMP_TRAP_CHAN`) |
| `snmp.trap.dest` | 트랩 수신지 | string | `""` | `host` 또는 `host:port` | yes | runtime | 빈값이면 트랩 미송신 |
| `snmp.trap.community` | 트랩 community | string | `public` | 문자열 | yes | runtime | SNMP community 문자열 |
| `snmp.trap.version` | 트랩 SNMP 버전 | enum | `2c` | `1`\|`2c` | yes | runtime | SNMP 프로토콜 버전 |

**비고 (snmp)** — 소비: `snmp.enabled`는 `wifi_apply_enabled.sh`(snmpd enable/disable) + `wifi_services.sh`(start), `snmp.trap.*`는 `wifi_event.sh`(링크/채널 이벤트 시 snmptrap 송신). `snmp.enabled`는 UDP 161 포트를 여므로 caution.

---

### 3.12 mgmt_acl (무선측 관리 접점 화이트리스트)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `mgmt_acl.enabled` | 무선 관리 ACL 활성화 | bool | `false` | true\|false | caution | boot | 무선(mlan0/mlan1) 인바운드의 관리 포트(tcp 22/21/80, udp 50607/50000/161/162)를 `allowed_hosts` 화이트리스트로 제한(nft 전용 테이블). **기본 off(opt-in)**. 유선 eth0은 구조적으로 제외 — 오구성 시에도 유선 복구 경로 잔존 |
| `mgmt_acl.allowed_hosts` | 허용 관리 호스트 | string[] | `[]` | IPv4 주소 또는 IPv4/CIDR | caution | boot | 빈 목록+enabled=true는 무선측 관리 포트 전면 차단. IPv6는 게이트 포트 무조건 차단(#255 정합). 무효 항목 존재 시 전체 적용 거부(원자) |

**비고 (mgmt_acl)** — 소비: `wifi_acl.sh`(`wifi_acl.service` oneshot, boot). UDP는 소스 스푸핑 미방어(스캐닝/우발 접근 차단용 — 인증 대체재 아님, #256 리뷰 M1). nft 실패 시 fail-open(패킷 통과) + 유닛 failed 표면화. `enabled`·`allowed_hosts` 모두 caution — 무선 경유 관리 중 자기 자신을 잠글 수 있음(유선 경로로 복구).

---

### 3.13 opc (OPC 제어 데몬)

| 경로 | 라벨 | 타입 | 기본값 | 허용값/범위 | UI편집 | 적용시점 | 설명 |
|---|---|---|---|---|---|---|---|
| `opc.enabled` | opcd 서비스 | bool | `false` | true\|false | caution | boot | wlan-opc OPC 제어 데몬 조건부 기동. `wifi_apply_enabled.sh`가 systemctl 상태 동기화. 기본 opt-in off. 부팅 1회 `opcd-essid-restore.service`(ChangeIp ESSID 복원)는 이 키와 무관하게 항상 enable(표식 있을 때만 실행) |

### 3.14 OPC IP 주소 리스트 파일 (JSON 밖, wlan-opc #194)

ChangeIpAddress 가 고르는 IP 주소 리스트(통신 사양서 6.5)는 `wifi_init_conf.json` 이 아니라 별도 텍스트 파일이다. 웹 UI 가 리스트를 보여 주거나 바꿀 때는 아래 계약을 따른다.

| 항목 | 내용 |
|---|---|
| 파일 | `/home/admin/iplist.txt` (admin 소유. FTP admin 접속에서는 `/iplist.txt`) |
| 형식 | 통신 사양서 6.5. 번호(1~128)마다 `IPAddressN`·`IPSubnetMaskN`·`IPDefaultGatewayN`·`WL54EssIdN`(값은 큰따옴표)·`NTPServerN` 다섯 줄, 순서 자유. 쓰지 않는 번호는 줄이 없다. ASCII(맨 앞 UTF-8 BOM 무시), LF·CRLF 모두 허용, 마지막 줄 줄바꿈 생략 가능, 빈 줄 허용, 주석 줄 불가(잘못된 줄) |
| 적용 | 파일을 다 쓴 뒤 `systemctl restart opcd`. opcd 는 기동할 때만 이 파일을 읽는다(재부팅 때도 적용). 적용시점은 daemon-restart |
| 결과 | 유효한 파일 → 리스트 전체 교체. 잘못된 줄이 하나라도 있으면 → 적용하지 않고 이전 리스트 유지, 그 파일은 `iplist.txt.rejected` 로 이름이 바뀌고(이전 것 덮어씀) `iplist.txt` 는 유지된 리스트로 다시 써진다. 사유(줄 번호)는 장치 로그. 0 B 또는 빈 줄뿐 → 모든 번호가 빈 리스트. 파일 없음 → 이전 리스트 유지, 그 리스트로 파일 재생성 |
| 읽기 | 현재 리스트는 이 파일을 읽어 보여 준다. SetIpConfigList 로 바뀐 리스트도 opcd 가 이 파일에 다시 쓴다. opcd 자체 사본 `/usr/local/opc/etc/iplist.txt` 와 기록 `iplist.user.last` 에는 쓰지 않는다 |
| 소유 | 쓴 뒤에도 admin 소유를 유지한다(FTP 로 다시 덮어쓸 수 있게). 방법은 아래 "파일 다루기" |
| 파일 다루기(root) | 이 디렉터리는 admin 이 쓸 수 있으므로, root 백엔드는 opcd 와 같은 규칙으로 다룬다. 읽기: `O_NOFOLLOW` 로 열고 `fstat` 으로 일반 파일이고 65536 B(opcd 가 읽는 상한) 이하인지 확인한다. 쓰기: 같은 디렉터리에 `mkstemp`(또는 `O_CREAT\|O_EXCL\|O_NOFOLLOW`)로 임시 파일을 만들어 쓰고, 그 fd 에 `fchown`(admin)·`fchmod`(0644)·`fsync` 를 한 뒤 rename 한다. rename 뒤에 경로로 chown·chmod 하지 않는다. 또는 읽기·쓰기를 admin 사용자 권한으로 한다 |
| 공장 초기화 | 장치 사본·기록·변환 흔적과 이 파일(`.rejected` 포함)을 모두 지운다. 다음 기동 때 빈 리스트로 시작하고 빈 파일(0 B)을 만든다 |
| 업그레이드 | 0.7.4 이전의 바이너리 `iplist.cfg` 는 처음 기동 때 이 형식으로 바뀌고 `iplist.cfg.migrated` 로 이름이 바뀐다(보존). 0.7.4 이전 판으로 되돌리면 리스트는 비어 있다 |

**주의 (iplist.txt)** — 파일 전송·쓰기가 끝난 것을 확인한 뒤 opcd 를 재시작한다. 중간에 끊긴 파일이 리스트 경계에서 끝나면 그 앞까지만 적용되고, 0 B 로 남으면 리스트가 모두 비워진다.


## 4. 웹 UI 그룹핑 권장

폼을 아래 화면 그룹으로 나눌 것을 권장한다. `caution`/`no` 항목은 각 그룹 내 "고급/읽기전용" 하위 섹션으로 분리한다.

| UI 그룹 | 포함 경로(요약) | 비고 |
|---|---|---|
| **기본/드라이버** | `global.*`(BOARD_TYPE, BUS_TYPE, BLUETOOTH.enable, MOD_PARA, CAL/TXPWR, STANDARD, DEV_CAP_MASK, ANT_TYPE, tx_work), `mac.*`, `mlanN.{STANDARD, CAL_DATA_CFG, TXPWRLIMIT_PATH, Frequency, net_rx, mgmt_hex_dump_enable, rate_adapt.*}` | 대부분 caution/reboot. MAC·펌웨어·표준은 고급 |
| **인터페이스 활성화** | `mlanN.enabled`, `global.ping_monitor.enabled`, 각 `*.enabled` 토글 | mlan1 기본 off |
| **브릿지** | `wbridge.{enabled, bridge_iface, mac_mode, ip_discovery, eth_client_ip, eth_link_wait_sec, eth_sweep_subnet, peer_route.enabled, arp_ignore_always.enabled, engine}`, `wbridge.moal.*`(고급), `wbridge.optimize.*`, `wbridge.link_guard.*` | moal.*/arp_ignore_always는 고급 |
| **로밍·연결** | `mlanN.roaming.*`, `mlanN.bgscan.*`, `mlanN.radio.{mode, bw}`, `mlanN.mcs_tier.*`, `mlanN.connect_threshold`, `mlanN.connect_fallback.*` | owner/topology는 reboot 표시. connect_fallback은 next-command 표시. `periodic_roam.*`은 deprecated read-only. 고급기능(PREDICTIVE_ROAM)은 "고급 로밍" 하위로 |
| **모니터링·발열** | `temperature.*`, `wbridge.thermal.*`, `mmc.*`, `mcp.*`, `monitor.*`, `logger.*`, `mlanN.logger.*`, `eth0.logger.*`, `mlanN.thermal_mgmt` | 온도 임계·게인은 고급/읽기전용 |
| **헬스·리부트** | `mlanN.checker.*`, `mlanN.arping.*` | 재부팅 정책 항목(MAX_REBOOT_COUNT 등)은 고급 |
| **SNMP** | `snmp.enabled`, `snmp.trap.*` | snmp.enabled는 고급(포트 오픈) |
| **읽기전용/자동** | `mcp.iio_device`, `wbridge.optimize.profile_version` | UI 노출하되 편집 잠금 권장 |

---

## 5. ⚠️ 주의 박스

> **① `wbridge.arp_ignore_always.enabled`는 IP 배치(토폴로지) 종속**
> 출하 기본값은 **`true`**(eth0-IP 기본 토폴로지 전제)다. **토폴로지(IP 배치)는 이 JSON이 아니라 `wifi <iface> ip`/webui로 결정**되므로, 배치를 바꾸면 이 값도 함께 점검해야 한다. 순수 mlan0-IP에서 BD↔유선peer 직접통신이 필요하면 `peer_route.enabled=true` + `ip_discovery=true` + `arp_ignore_always.enabled=false` 3종 세트로 설정한다(`arp_ignore_always=true` + `peer_route=off` + mlan0-IP + 유선↔BD 필요 조합에서는 `wifi_init.sh`가 `[GUARD]` 경고).

> **② mlan1 기본 비활성 (`mlan1.enabled=false`)**
> mlan1은 출하 시 비활성이다. mlan1의 하위 데몬(logger/roaming/bgscan/checker/on_connect 등)은 `mlan1.enabled=false`인 동안 모두 강제 disable된다. UI에서 mlan1 설정을 노출할 때 "인터페이스 비활성" 상태를 명확히 표시할 것.

> **③ caution 항목 편집 위험 (온도·게인·펌웨어경로 등)**
> `temperature.*`/`wbridge.thermal.thresholds.*`(과열 시 강제 재부팅), `mcp.gain_current`/`gain_voltage`(HW 캘리브레이션 상수 — 오설정 시 전류 오판정), `global.CAL_DATA_CFG`/`TXPWRLIMIT_PATH`(펌웨어·RF 경로), `mlanN.checker.{MAX_REBOOT_COUNT, MIN_UPTIME_SEC, ...}`(재부팅 정책), `mlanN.on_connect.commands`(command injection)은 잘못 편집 시 부팅 불가·과열 미보호·재부팅 루프·보안 사고로 이어질 수 있다. UI에서 경고·범위 검증을 반드시 둘 것.

> **④ 유령 키 (`logger.link_retry_count` / `logger.link_retry_delay_sec`)**
> 이 두 키는 **JSON에 존재하지 않는다.** 스키마/폼에 넣지 말 것. `wifi_logger_link.py`의 모듈/CLI 기본값(각각 `4` / `0.05`)이며, 조정이 필요하면 CLI `--link-retry-count` / `--link-retry-delay`로만 가능하다.

> **⑤ `mcs_tier.ht/vht/he`는 문자열**
> 정수처럼 보이지만 타입은 **문자열**이다(`"7"`, `"both 7"`, `""`). 빈 문자열은 "해당 prefix skip" 센티널이며 값은 `mlanutl mcstiercfg`에 verbatim 전달된다. 숫자 입력 컨트롤이 아니라 문자열 입력으로 다룰 것.

> **⑥ 로밍 owner/topology는 runtime 토글이 아님**
> `roaming.enabled`, `generate_network_blocks`, `extra_ssids`는 저장 후 **재부팅 필요**로
> 표시할 것. 일부 unit만 재시작해 owner/backend 또는 network block topology를 바꾸는
> UI 동작은 지원하지 않는다. `periodic_roam.*`은 deprecated read-only로 표시한다.

> **⑦ `extra_ssids` 길이는 문자 수가 아니라 UTF-8 encoded byte 수**
> JSON Schema의 표준 `maxLength`는 Unicode code point 수를 세므로 32바이트 제한을 단독으로
> 표현하지 못한다. mlan0/mlan1의 `extra_ssids.items.x-utf8-maxBytes=32`를 UI 계약으로 읽고,
> 브라우저에서는 먼저 `unpaired surrogate`가 없는 Unicode scalar value 문자열인지 검사한 뒤
> `new TextEncoder().encode(value).length`로 저장 전에 검사할 것. 표준 validator는 `x-*`
> custom keyword를 자동 집행하지 않으므로 validator adapter 없이 저장 기능을 활성화하면 안 된다.
> 중복 판단에는 trim·대소문자 변환·Unicode 정규화를 적용하지 않는다. UI는 정확히 같은
> identity의 첫 항목만 유지할 수 있고, 장치도 부팅 시 같은 방식으로 방어 정규화한다.
> **32바이트 허용, 33바이트 거부**가 경계 계약이다. Save API는 UI 결과를 신뢰하지 말고
> server-side authority로서 valid UTF-8, 1..32바이트, C0/DEL 금지, 중복을 다시 검사해야 한다.
> identity 보존을 위해 자동 Unicode normalization은 하지 않는다. 제품의
> `wifi_init_config_lib.sh` 검사는 최종 fail-closed 방어선이지 UI/Save API 검사를 대신하지 않는다.
> 이 문서는 외부 WebUI/Save API의 구현 계약이며 해당 consumer의 통합시험 완료를 뜻하지 않는다.

> **⑧ 고정 전송률·DCM 메뉴를 만들지 말 것 (#505)**
> 현장 전송 제한은 대역폭 상한(`radio.bw`)과 MCS 상한(`mcs_tier`)뿐이다(§3.10.5a). `txratecfg`·`ratebitmapcfg` 고정과 DCM 은 시험 전용이고(§3.10.6a), 단일 고정 상태에서는 다른 BSS 로 로밍하지 못하며 대역폭 제한과 겹치면 송신이 무너진다. MCS 상한으로는 ac·ax 에서 MCS 7 밑으로 내릴 수 없다는 점도 UI 에 그대로 알린다. 기존 현장 설정의 `on_connect` 에 고정 전송률 명령이 남아 있으면 `radio.bw` 를 `20`·`40` 으로 좁히기 전에 걷어 내야 한다(§3.10.5a).

---

## 6. 유선 장치 MAC 찾기 명령 (`wifi 2 mac find`, #600·#611)

웹 UI 의 "현재 유선 장치 MAC 찾기" 버튼이 부르는 명령이다. eth0 에 직결된 유선 장치의 MAC 을 찾아 출력만 하고 아무것도 저장하지 않는다. 결과를 `mac.<iface>.target` 입력란에 채워 보여 줄 수는 있지만, 등록은 기존 경로(`wifi 0 mac target <MAC>` 또는 JSON 저장)가 따로 한다.

```text
wifi 2 mac find [초]          # 듣기: 초 2..10, 생략하면 3
wifi 2 mac find 0|ip [IP]     # ip: ARP 로 찾기. IP 를 생략하면 wbridge.eth_client_ip
wifi 2 mac find 1|link [초]   # link: eth0 를 1초 내렸다 올린 뒤 관찰. 초 1..10, 생략하면 10
```

- `2` 대신 `eth0` 를 써도 된다. `0`·`1`(무선 iface)에서는 사용법 오류(`2`)다.
- 첫 인자 `0`·`1` 은 방식 선택이다. 그래서 듣기 시간으로는 2..10 을 쓴다.
- 0.8.15·0.8.16 의 `wifi {0|1} br peer [초]` 는 없어졌다. 같은 듣기는 `wifi 2 mac find [2..10]` 이다. 예전 `br peer 1`(1초 듣기)을 `mac find 1` 로 옮기면 link 방식(eth0 재연결)이 되므로 그렇게 바꾸지 않는다.

어느 방식을 쓸지:

- **ip** — 유선 장치가 보통 IP 로 웹 UI 에 접속하므로 웹 UI 는 그 장치의 IP 를 안다. 그 IP 를 넘기는 것이 기본 경로다. 링크를 건드리지 않는다.
- **link** — 장치의 IP 를 모르거나, ip 로 못 찾았을 때 쓴다. eth0 를 잠깐 끊으므로 아래 주의를 화면에 알린다.
- **듣기** — 링크도 건드리지 않고 패킷도 보내지 않는다. 관찰 시간 동안 프레임을 보내는 장치만 찾는다. 조용한 장치는 못 찾는다(2026-12-21 랩 IPC: 링크 업 직후 0.1초 동안만 알림을 보내고 그 뒤로 조용했다).

방식별 동작:

- ip
  - 대상 IP 는 인자, 없으면 `wbridge.eth_client_ip` 다. 인자를 빈 문자열로 넘기면 생략과 같다. 둘 다 없으면 `2` 로 끝나고 stderr 로 link 방식을 안내한다.
  - eth0 neigh 표에 장치에게서 배운 항목(`PERMANENT`·`NOARP` 가 아닌 것)이 있으면 패킷을 보내지 않고 그 MAC 을 낸다.
  - 없으면 arping 을 보낸다. 대상과 같은 대역의 eth0 주소가 있으면 그 주소에서 보내고, 없으면 발신 0.0.0.0 의 DAD 프로브로 보낸다. 대역 밖 발신자의 ARP 에 답하지 않는 장치가 있어서다(2026-12-21 랩 IPC: 대역 밖 발신 ARP 에는 무응답, DAD 프로브에는 응답).
- link
  - eth0 를 1초 내렸다 올리고, 캐리어가 돌아온 때부터 정한 시간 동안 eth0 로 들어오는 프레임의 출발지 MAC 을 모은다. 관찰은 링크를 내리기 전에 시작하므로 링크 업 직후의 알림도 받는다.
  - 링크를 내리면 지워지는 eth0 IPv4 경로(table 100 포함, `proto kernel` 제외)와 고정 neigh 를 미리 기록했다가 끝에 빠진 항목만 다시 넣는다. 그사이 다른 경로가 같은 키(대상·table·metric)의 경로나 같은 IP 의 PERMANENT neigh 를 넣었으면 그 값을 그대로 두고, 같은 IP 에 동적 neigh 만 있으면 기록한 값으로 다시 고정한다.
  - 동시에 두 개를 실행하지 못한다(eth0 change lock). 이미 실행 중이면 stderr 에 `busy` 를 내고 `4` 로 끝난다.
  - 캐리어가 10초 안에 돌아오지 않으면 `3` 으로 끝난다.
- 듣기: 설정 변경 잠금을 잡지 않는다. 정해진 시간 동안 eth0 로 들어오는 프레임의 출발지 MAC 을 모은다. eth0 링크·promisc·라우트·neigh·`/tmp` 파일·설정은 바꾸지 않는다.

출력:

- stdout 에 한 줄에 MAC 하나(소문자, 콜론 구분)를 낸다. ip 는 한 줄이다. 듣기·link 는 관찰한 프레임 수가 많은 순이고, 순서는 추천이 아니다. 진단 메시지는 stderr 로 간다.
- **stdout 의 각 줄을 MAC(`^[0-9a-f]{2}(:[0-9a-f]{2}){5}$`)으로 검사할 것.** MAC 이 아닌 줄이 있으면 이 명령이 없는 옛 패키지로 본다. 옛 패키지는 사용법을 stdout 에 내고 1 로 끝나므로, 종료 코드만 보면 "없음"과 구분되지 않는다.

| 종료 코드 | 뜻 | stdout |
|---|---|---|
| `0` | 찾음 | MAC 한 줄 이상 |
| `1` | 없음(듣기·link: 관찰 시간 동안 후보 없음, ip: ARP 응답 없음) | 비어 있음 |
| `2` | 인자 오류, 무선 iface, ip 방식에서 대상 IP 없음 | 비어 있음 |
| `3` | eth0 링크 down(carrier 없음). link 는 재연결 뒤 캐리어가 돌아오지 않을 때도 | 비어 있음 |
| `4` | 오류: eth0 없음, 권한 없음, python3·헬퍼·arping 없음, 소켓·출력 쓰기 오류, link 실행 중(busy), link 의 경로·neigh 복원 실패(찾은 MAC 은 stderr 에 적는다) 등 | 비어 있음 |

표에 없는 종료 코드는 오류로 처리한다. 시그널로 끝나면 `128+n` 이 된다. link 는 링크를 내린 뒤 종료 신호(TERM·HUP·INT)를 받아도 링크를 올리고 경로를 되돌린 다음에 끝난다. 이때 종료 코드는 `4` 또는 `128+n` 이다.

후보에서 빼는 것과 빼지 않는 것(듣기·link):

- 뺀다: eth0 자신의 MAC, zero·그룹(멀티캐스트·브로드캐스트) 출발지, 보드가 eth0 로 내보낸 프레임(브리지가 무선 쪽에서 넘긴 프레임 — 출발지가 무선 쪽 호스트다), 목적지가 IEEE 802.1 link-local(`01:80:c2:00:00:00`~`0f`, STP·LLDP 등)인 프레임(관리형 스위치의 MAC).
- 빼지 않는다: mlan0·mlan1 의 MAC 과 설정된 target MAC. `mac_mode=dynamic`(출하 기본)은 유선 장치 MAC 을 브리지 인터페이스에 복제하므로, 그 MAC 이 바로 찾는 유선 장치일 수 있다.

주의·한계:

- **link 는 eth0 링크를 몇 초 끊는다.** 브리지가 동작 중이면 유선 장치와 AP 사이의 통신이 그동안 끊기고, eth0 로 들어온 관리 세션(웹 UI 접속 포함)도 잠깐 멈춘다. 웹 UI 는 실행 전에 이를 알린다.
- link 는 보드와 장치 사이에 스위치가 있으면 장치 쪽 링크가 흔들리지 않아 효과가 없다. 직결일 때만 쓴다.
- link 가 도는 동안(최대 약 21초) eth0 경로·고정 neigh 를 쓰는 다른 명령과 함께 실행하지 않는다. `br route set|auto`, `wifi eth0 net apply`·`wifi net restart`, FTP `wconfig apply` 의 LAN 설정(`wifi_lan_apply.service`), peer 경로 재적용(`wlan-peer-net.service`)은 eth0 change lock 을 잡지 않아 link 와 겹칠 수 있다. 그사이 그 명령이 같은 키의 경로나 같은 IP 의 PERMANENT neigh 로 쓴 값은 남지만, 그 명령이 지운 항목은 link 가 끝날 때 기록해 둔 값으로 다시 들어간다.
- 스위치를 거쳐 여러 장치가 붙어 있으면 듣기·link 후보가 여러 개 나온다. 위에서 빼지 않는 스위치 고유 프로토콜 프레임의 출발지도 섞일 수 있다.
- eth0 가 promisc 가 아니면(브리지가 꺼진 경우 등) 듣기·link 는 보드로 오는 프레임과 브로드캐스트·멀티캐스트만 본다. moal 브리지(`engine=moal`)가 켜져 있으면 드라이버가 eth0 를 promisc 로 붙여 둔다. 다른 엔진은 확인하지 않았다.

웹 UI 쪽과 맞출 것(정해지지 않음):

- 원시 소켓·링크 조작을 하므로 root(CAP_NET_RAW·CAP_NET_ADMIN) 권한이 필요하다. 웹 UI 가 이 명령을 어떤 경로·권한으로 부를지.
- HTTP 요청 제한 시간. 듣기는 최대 10초, link 는 1초 + 캐리어 복귀(최대 10초) + 관찰(최대 10초), ip 는 arping 최대 2초다. 여기에 `wifi.sh` 적재·파이썬 기동·`wifi.sh` 가 끝날 때 도는 `sync` 시간이 더해진다. 이 시간들은 타겟 보드에서 재지 않았다.
- 2026-12-19 타겟 보드(i.MX93)에서 듣기를 브리지를 끈 상태와 켠 상태로 시험했다(#600, 당시 이름 `br peer`). 두 상태 모두 후보에 유선 장치 MAC 이 나왔고 보드 eth0 MAC 은 나오지 않았으며, 실행 중 ping 손실이 없었다.
- 2026-12-21 타겟 보드에서 ip·link 를 시험했다(#611). eth0 에 직결한 IPC 가 eth0 와 다른 대역이고 링크 업 직후 뒤로 조용한 상태에서 듣기(3초)는 `1`, ip(neigh 표 항목 없음 → DAD 프로브)와 link 는 IPC MAC 을 냈고, link 전후 eth0 경로·rule 이 같았다. 고정 neigh 복원과 link 뒤 브리지 재부착은 시험 조건(고정 neigh 없음, 무선 AP 미결합)이라 보드에서 확인하지 못했다.

---

## 부록: 소비 스크립트 요약

- 부팅/초기화: `wifi_init.sh`, `wifi_init_config_lib.sh`, `wifi_apply_enabled.sh`
- 브릿지: `wifi_bridge.sh`, `wired_mac_ip_get.py`, `optimize-for-udp.sh`, `setup-irq-affinity.sh`, `wifi_thermal_state_update.sh`
- 로깅: `wifi_logger_temp.sh`, `wifi_logger_mmc.sh`, `wifi_logger_mcp.sh`, `wifi_logger_cpu.sh`, `wifi_logger_link.py`, `wifi_logger_stat.py`, `wifi_link_monitor.py`
- 로밍/스캔: `wifi_roam.py`, `wifi_bgscan.py`, `wifi_periodic_roam.sh`, `passive_roam.py`
- 헬스: `wifi_checker.sh`, `wlan_reboot_policy.sh`, `wifi_arping.sh`, `wifi_arping_sweep.sh`
- 이벤트/MAC/SNMP: `wifi_event.sh`, `wifi_services.sh`, `snmpd`
