#!/bin/bash
# file_manager.sh <폴더> <개수 한도> <크기 한도 MB> [이름 앞부분]
# 폴더 바로 아래에서 이름이 맞는 일반 파일을 오래된 것부터 지워, 그 파일 수와 폴더 전체 크기를
# 한도 안으로 줄인다. 이름이 맞지 않는 파일은 지우지 않는다. 더 지울 파일이 없으면 폴더가 아직
# 한도를 넘어도 끝낸다. 매시 cron 이 부르므로 끝나지 않으면 프로세스가 쌓인다(#627).
INPUT_PATH=$1
LIMIT=$2
SIZE=$3
KEY=$4
tag=$(basename "$0")

if [ -z "$INPUT_PATH" ];then
    logger -p local0.crit "[$tag:$LINENO] failed : you should input path"
    exit 1
fi

if [ ! -d "$INPUT_PATH" ]; then
    logger -p local0.crit "[$tag:$LINENO] failed : $INPUT_PATH is not directory"
    exit 1
fi

if [ $LIMIT -le 1 ]; then
    logger -p local0.crit "[$tag:$LINENO] failed : LIMIT:$LIMIT greater than 1"
    exit 1
fi

logger -p local0.info "[$tag:$LINENO] path : $INPUT_PATH/$KEY*, limit cnt : $LIMIT, limit size : $SIZE MB"

MAX_SIZE=$(($SIZE * 1024 * 1024))

delete_file() {
    logger -p local0.info "[$tag:$LINENO] deleting oldest log file: $1"
    rm -f -- "$1" && return 0
    logger -p local0.warn "[$tag:$LINENO] failed to delete $1, stopping"
    exit 1
}

# 오래된 것부터.
mapfile -t files < <(find "$INPUT_PATH/" -mindepth 1 -maxdepth 1 -type f -name "$KEY*" -printf '%T@ %p\n' | sort -n | cut -d' ' -f2-)

excess=$((${#files[@]} - LIMIT))
if [ "$excess" -gt 0 ]; then
    logger -p local0.info "[$tag:$LINENO] file cnt ${#files[@]} > $LIMIT"
    for f in "${files[@]:0:$excess}"; do
        delete_file "$f"
    done
    files=("${files[@]:$excess}")
fi

while :; do
    current_size=$(du -sb "$INPUT_PATH/" | awk '{print $1}')
    [ "${current_size:-0}" -gt "$MAX_SIZE" ] || break
    if [ ${#files[@]} -eq 0 ]; then
        logger -p local0.warn "[$tag:$LINENO] $INPUT_PATH dir $current_size byte over $MAX_SIZE byte, but no '$KEY*' file is left to delete"
        break
    fi
    logger -p local0.info "[$tag:$LINENO] $INPUT_PATH dir $current_size byte over $MAX_SIZE byte!"
    delete_file "${files[0]}"
    files=("${files[@]:1}")
done
