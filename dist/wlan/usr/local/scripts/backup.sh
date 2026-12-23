#!/bin/bash
tag=$(basename "$0")
BACKUP_DIR="${1:-/var/log/cantops/backup}"
logger -p local0.info "[$tag:$LINENO] backup dir : $BACKUP_DIR"
mkdir -p "$BACKUP_DIR"
if [ ! -d "$BACKUP_DIR" ]; then
    logger -p local0.err "[$tag:$LINENO] $BACKUP_DIR is not dir"
    echo "$BACKUP_DIR is not dir"
    exit 1
fi

FAILED=""
# $1=파일 이름, 나머지=tar 인자. 실패하면 FAILED 에 모으고 다음 백업을 계속한다.
# rc=1: GNU tar 는 읽는 중에 파일이 바뀐 경고이고, 보드의 BusyBox tar 는 쓰기 실패나 중간에 그만둔 것도
# 1 이다. 묶음을 끝까지 읽어 보고 가른다(중간에 그만두면 압축은 정상으로 닫혀 gzip -t 로는 모른다).
make_archive() {
    local name="$1" rc
    shift
    tar -cvzf "$BACKUP_DIR/$name" "$@"
    rc=$?
    if [ "$rc" -eq 0 ] || { [ "$rc" -eq 1 ] && tar -tzf "$BACKUP_DIR/$name" >/dev/null 2>&1; }; then
        return 0
    fi
    logger -p local0.err "[$tag:$LINENO] $name failed (tar rc=$rc)"
    FAILED="$FAILED $name"
}

# /var/log/cantops 백업 시 출력 디렉토리($BACKUP_DIR)를 제외해 재귀 백업을 막는다.
# BusyBox tar 는 앞의 / 를 뗀 이름과 비교하므로 패턴에서도 뗀다(GNU tar 도 이 형태를 받는다).
make_archive logs.tar.gz --exclude="${BACKUP_DIR#/}" /var/log/cantops
if [ -d /var/log/cantops/journald ]; then
    make_archive journald.tar.gz /var/log/cantops/journald
fi
make_archive local.tar.gz /usr/local
make_archive wlan.tar.gz /opt/wlan
make_archive etc.tar.gz /etc

if [ -n "$FAILED" ]; then
    echo "Error: backup failed:$FAILED" >&2
    exit 1
fi

logger -p local0.info "[$tag:$LINENO] complete"
echo "complete"
