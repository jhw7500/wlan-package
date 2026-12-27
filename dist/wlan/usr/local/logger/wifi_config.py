import sys
import json
import logging
import os
import re
import stat
import tempfile
from sUTILS import Logger, _EXTRA_

IFACE = "mlan0"
WIFI_INIT_CONF_JSON = "/usr/local/etc/wifi_init_conf.json"

KEY = r"[a-z][a-z0-9]*(_[a-z0-9]+)+"
VALUE = r"([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}|0x[0-9A-Fa-f]{1,8}|[A-Za-z0-9._/-]+\.(conf|bin|bin\.se)"

def loggable(text, plain):
    """로그에 남길 키나 값. `wifi <iface> config` 에 비밀번호를 잘못 넣어도 남지 않게, 8바이트 이상이면 모양을 아는 것만 남긴다(#651)."""
    return text if len(text.encode("utf-8", "surrogateescape")) < 8 or re.fullmatch(plain, text) else "[redacted]"

def replace_file(path, lines):
    """옆에 만든 임시 파일에 다 쓴 뒤 바꿔 넣는다. 쓰다가 실패하면 원래 파일이 그대로 남는다."""
    path = os.path.realpath(path)
    old = os.stat(path)
    fd, tmp = tempfile.mkstemp(prefix=".wifi_config.", suffix=".tmp", dir=os.path.dirname(path))
    try:
        with os.fdopen(fd, "w") as f:
            f.writelines(lines)
            f.flush()
            os.fsync(f.fileno())
        os.chown(tmp, old.st_uid, old.st_gid)
        os.chmod(tmp, stat.S_IMODE(old.st_mode))
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise

def insert_config(conf_path, conf, val, target_block="SD9098_0"):
    """블록에 값을 기록하면 True, 블록이 없거나 기록하지 못하면 False."""
    try:
        with open(conf_path, "r") as f:
            lines = f.readlines()

        updated_lines = []
        inside_target = False
        block_indent = ""
        inserted = False

        for idx, line in enumerate(lines):
            stripped = line.strip()

            # 타겟 블록 시작
            if stripped.startswith(f"{target_block} ="):
                inside_target = True
                block_indent = line[:line.index(stripped)]
                updated_lines.append(line)
                continue

            if inside_target:
                # mac_addr 항목 수정
                if stripped.startswith(f"{conf}="):
                    updated_lines.append(f"{block_indent}    {conf}={val}\n")
                    inserted = True
                    continue

                # 블록 종료 시점에 값이 없으면 삽입
                if stripped == "}":
                    if not inserted:
                        updated_lines.append(f"{block_indent}    {conf}={val}\n")
                        inserted = True
                    inside_target = False

            updated_lines.append(line)

        if not inserted:
            raise ValueError(f"block {target_block} not found in {conf_path}")

        replace_file(conf_path, updated_lines)

        #print(f"[INFO] {conf}={val} successfully written into block {target_block}.")
        logger.message("info", f"[{IFACE}] {loggable(conf, KEY)}={loggable(val, VALUE)} successfully written into block {target_block}", _EXTRA_())
        return True

    except Exception as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        logger.message("err", f"[{IFACE}] {loggable(conf, KEY)}={loggable(val, VALUE)} not written into block {target_block}: {e}", _EXTRA_())
        return False

if __name__ == "__main__":
    logger = Logger(app_name="wifi_config", facility=logging.handlers.SysLogHandler.LOG_LOCAL0)

    if len(sys.argv) < 2:
        logger.message("err", f"No interface", _EXTRA_())
    else:
        IFACE = sys.argv[1]

    if len(sys.argv) < 4:
        logger.message("err", f"[{IFACE}] arg is wrong", _EXTRA_())
        sys.exit(1)
    else:
        IFACE = sys.argv[1]
        conf = sys.argv[2]
        val = sys.argv[3]

    # JSON에서 MOD_PARA 읽기. 블록은 i.MX93(SDIO) 전용이라 SD9098 이다(#551).
    conf_file = "/lib/firmware/cts/wifi_mod_para.conf"
    block_prefix = "SD9098"
    try:
        with open(WIFI_INIT_CONF_JSON, "r") as f:
            jcfg = json.load(f)
        g = jcfg.get("global", {})
        mod_para = g.get("MOD_PARA", "cts/wifi_mod_para.conf")
        conf_file = f"/lib/firmware/{mod_para}"
    except Exception:
        pass

    if IFACE == "mlan0" or IFACE == "0" :
        blocks = [f"{block_prefix}_0"]
    elif IFACE == "mlan1" or IFACE == "1" :
        blocks = [f"{block_prefix}_1"]
    elif IFACE == "2":
        blocks = [f"{block_prefix}_0", f"{block_prefix}_1"]
    else:
        logger.message("err", f"[{IFACE}] interface is wrong", _EXTRA_())
        sys.exit(1)

    results = [insert_config(conf_file, conf, val, block) for block in blocks]
    sys.exit(0 if all(results) else 1)

