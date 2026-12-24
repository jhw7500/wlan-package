#!/bin/bash
# wifi_mod_para_restore.sh — 드라이버 파라미터 파일(wifi_mod_para.conf)을 검증해 백업하거나 복구한다.
#
# wifi_init.service 의 ExecStartPre. mfg_mode 를 읽는 wifi_apply_enabled.sh·wifi_init.sh 보다 먼저 돌아야
# 제조 모드 판정과 fw_name 이 드라이버가 실제로 읽는 파일과 맞는다(#622). 실패해도 부팅은 계속한다.

tag=$(basename "$0")
JSON="${WIFI_INIT_CONF_JSON:-/usr/local/etc/wifi_init_conf.json}"
MOD_PARA=$(jq -r '.global.MOD_PARA // "cts/wifi_mod_para.conf"' "$JSON" 2>/dev/null) || MOD_PARA=""
[ -n "$MOD_PARA" ] || MOD_PARA="cts/wifi_mod_para.conf"

# 검증 패턴은 i.MX93(SDIO) 전용(#551)이라 SD9098 블록이다.
/usr/local/scripts/backup_file.sh "/lib/firmware/$MOD_PARA" "SD9098_0" "/opt/wlan/config/wlan/wifi_mod_para.conf" \
    || logger -p local0.err "[$tag:$LINENO] backup failed: $MOD_PARA"
exit 0
