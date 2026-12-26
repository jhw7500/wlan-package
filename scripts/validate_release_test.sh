#!/bin/bash
set -euo pipefail

REPO=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
VALIDATE="$REPO/scripts/validate_release.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PKG="$WORK/pkg"
SOURCE_TREE="$REPO/dist/wlan"
if [ "${WLAN_PACKAGE_NO_BRIDGE:-0}" = 1 ]; then
    SOURCE_TREE="$WORK/source"
    mkdir -p "$SOURCE_TREE/opt/wlan/config"
    cp -a "$REPO/dist/wlan/DEBIAN" "$SOURCE_TREE/DEBIAN"
    python3 - "$SOURCE_TREE" <<'PY'
import sys
from pathlib import Path

tree = Path(sys.argv[1])
manifest = tree / "DEBIAN/payload-manifest.txt"
entries = manifest.read_text(encoding="utf-8").splitlines()
entries = [entry for entry in entries if not entry.startswith("usr/local/wlan-bridge/")]
entries.append("opt/wlan/config/no-wbridge")
manifest.write_text("\n".join(sorted(entries)) + "\n", encoding="utf-8")
PY
    printf 'bridge-less fixture\n' > "$SOURCE_TREE/opt/wlan/config/no-wbridge"
    jq '.wbridge.enabled = false' "$REPO/dist/wlan/opt/wlan/config/wifi_init_conf.json" \
        > "$SOURCE_TREE/opt/wlan/config/wifi_init_conf.json"
fi
validate_pkg() {
    PACKAGE_SOURCE_TREE="$SOURCE_TREE" bash "$VALIDATE" package "$@"
}
SOURCE_NETWORK="$REPO/dist/wlan/opt/wlan/config/systemd/network/22-eth0.network"
SOURCE_MLANUTL_IMX93="$REPO/dist/wlan/opt/wlan/bin/mlanutl_imx93"
SOURCE_MLAN_IMX93="$REPO/dist/wlan/opt/wlan/driver/mlan_imx93.ko"
GEN_DRIVER_MANIFEST="$REPO/scripts/gen_driver_manifest.sh"

# 이 스크립트 실행 시간의 대부분은 패키지 픽스처 구간이다 — 케이스마다 트리를
# 새로 만들고(payload manifest 전량) dpkg-deb 로 압축한다. make_tree 가 그 구간의
# 유일한 공통 진입점이므로 여기 하나만 계측하면 전 구간 진행이 보인다.
# 총 개수는 호출부를 세어 구하므로 케이스를 늘려도 따로 고칠 곳이 없다.
SELF_TEST_TOTAL=$(grep -c '^make_tree$' "$0" || true)
SELF_TEST_N=0

# DEBIAN/control is the release-version SSoT.  Documentation and build logic
# must not introduce a second concrete version that every release has to edit.
if grep -Eq 'Current Version:\*\*[[:space:]]*[0-9]+(\.[0-9]+)+' "$REPO/README.md"; then
    echo "FAIL: README contains a duplicated concrete current version" >&2
    exit 1
fi
if grep -Eq 'wlan-proc-[0-9]+\.[0-9]+\.[0-9]+\.deb' "$REPO/README.md"; then
    echo "FAIL: README deployment examples pin a concrete package version" >&2
    exit 1
fi
if grep -q 'readme_version=' "$REPO/build.sh"; then
    echo "FAIL: build parses a duplicate README version instead of control" >&2
    exit 1
fi

# Git stores only executable vs non-executable and `git archive` materializes a
# non-executable file as 0664.  The source gate must accept that representation;
# the package gate below still requires the shipped payload to be exactly 0644.
if ! (
    original_mode=$(stat -c '%a' "$SOURCE_NETWORK")
    trap 'chmod "$original_mode" "$SOURCE_NETWORK"' EXIT
    chmod 0664 "$SOURCE_NETWORK"
    # shellcheck source=validate_release.sh
    source "$VALIDATE"
    validate_source_product_defaults >/dev/null
); then
    echo "FAIL: non-executable Git source mode 0664 was rejected" >&2
    exit 1
fi

if (
    original_mode=$(stat -c '%a' "$SOURCE_NETWORK")
    trap 'chmod "$original_mode" "$SOURCE_NETWORK"' EXIT
    chmod 0755 "$SOURCE_NETWORK"
    # shellcheck source=validate_release.sh
    source "$VALIDATE"
    validate_source_product_defaults >/dev/null 2>&1
); then
    echo "FAIL: executable factory network source was accepted" >&2
    exit 1
fi

# The source gate must lock the exact board-qualified component bytes.  Module
# binaries are intentionally gitignored, so metadata/version checks alone do
# not detect an accidental local replacement.
if (
    backup="$WORK/mlan_imx93.backup"
    cp -p "$SOURCE_MLAN_IMX93" "$backup"
    trap 'cp -p "$backup" "$SOURCE_MLAN_IMX93"' EXIT
    printf '\nrelease-gate-corruption\n' >> "$SOURCE_MLAN_IMX93"
    # shellcheck source=validate_release.sh
    source "$VALIDATE"
    validate_source_product_defaults >/dev/null 2>&1
); then
    echo "FAIL: source mlan_imx93 outside the qualified SHA lock was accepted" >&2
    exit 1
fi

# An unrelated Git repository must never be recorded as wlan-driver-v2 source
# provenance, even when its caller supplies a fake filesystem layout and copied
# qualified build outputs.  Required source paths must belong to the declared
# commit and the declared remote must match the canonical source repository.
if (
    manifest="$REPO/dist/wlan/opt/wlan/driver/DRIVER_MANIFEST.md"
    lock="$REPO/dist/wlan/opt/wlan/driver/DRIVER_COMPONENTS.sha256"
    manifest_backup="$WORK/DRIVER_MANIFEST.backup"
    lock_backup="$WORK/DRIVER_COMPONENTS.backup"
    fake_repo="$WORK/unrelated-driver"
    cp -p "$manifest" "$manifest_backup"
    cp -p "$lock" "$lock_backup"
    trap 'cp -p "$manifest_backup" "$manifest"; cp -p "$lock_backup" "$lock"' EXIT
    git init -q "$fake_repo"
    git -C "$fake_repo" config user.name release-test
    git -C "$fake_repo" config user.email release-test@example.invalid
    mkdir -p "$fake_repo/mlan" "$fake_repo/mlinux" \
        "$fake_repo/mapp/mlanutl" "$fake_repo/bin_wlan"
    printf 'fake\n' > "$fake_repo/mlan/mlan_main.h"
    printf 'fake\n' > "$fake_repo/mlinux/moal_main.c"
    printf 'fake\n' > "$fake_repo/mapp/mlanutl/mlanutl.c"
    git -C "$fake_repo" add mlan mlinux mapp
    git -C "$fake_repo" commit -qm 'fake driver layout'
    # A remote URL is only local configuration.  Without a fetched
    # origin/* ref containing this commit it must not establish provenance.
    git -C "$fake_repo" remote add origin \
        https://github.com/jhw7500/wlan-driver-v2.git
    cp -p "$REPO/dist/wlan/opt/wlan/driver/mlan_imx93.ko" \
        "$REPO/dist/wlan/opt/wlan/driver/moal_imx93.ko" \
        "$REPO/dist/wlan/opt/wlan/bin/mlanutl_imx93" \
        "$fake_repo/bin_wlan/"
    "$GEN_DRIVER_MANIFEST" --write "$fake_repo" HEAD >/dev/null 2>&1
); then
    echo "FAIL: unrelated repository with fake layout/output was accepted as wlan-driver-v2 provenance" >&2
    exit 1
fi

# 비대칭 antcfg 제품 검증은 matching 543 utility의 private `antcfgnss` 조회가
# 필수다. staging이 구형 mlanutl로 되돌아가면 wifi_init이 다음 부팅에서 fail-closed
# 하므로 release source gate가 패키징 전에 막아야 한다.
if (
    backup="$WORK/mlanutl_imx93.backup"
    cp -p "$SOURCE_MLANUTL_IMX93" "$backup"
    trap 'cp -p "$backup" "$SOURCE_MLANUTL_IMX93"' EXIT
    printf '#!/bin/sh\necho legacy-utility\n' \
        > "$SOURCE_MLANUTL_IMX93"
    chmod 0755 "$SOURCE_MLANUTL_IMX93"
    # shellcheck source=validate_release.sh
    source "$VALIDATE"
    validate_source_product_defaults >/dev/null 2>&1
); then
    echo "FAIL: imx93 mlanutl without antcfgnss support was accepted" >&2
    exit 1
fi

make_tree() {
    SELF_TEST_N=$((SELF_TEST_N + 1))
    printf '  [gate 3/4] self-test package fixture %d/%d\n' \
        "$SELF_TEST_N" "$SELF_TEST_TOTAL" >&2
    rm -rf "$PKG"
    mkdir -p "$PKG/DEBIAN" \
        "$PKG/opt/wlan/config/wpa_supplicant" \
        "$PKG/opt/wlan/config/systemd/network" \
        "$PKG/usr/lib/firmware/cts" \
        "$PKG/usr/share/doc/wlan-proc/nxp-imx-firmware"
    # Package identity is part of the release contract.  Keep the positive
    # fixture version-agnostic by deriving it from the source control file.
    cp "$SOURCE_TREE/DEBIAN/control" "$PKG/DEBIAN/control"
    # build.sh adds the build time to the staged control.
    sed -i 's/^Version:.*/&\nBuild-Epoch: 1790000000/' "$PKG/DEBIAN/control"
    for rel in config templates preinst postinst prerm postrm; do
        cp -p "$SOURCE_TREE/DEBIAN/$rel" "$PKG/DEBIAN/$rel"
    done
    # 매니페스트 370줄마다 dirname/mkdir 을 서브프로세스로 부르면 호출당 프로세스가
    # 740개 뜬다(실측 1.29초 × 31 케이스 = 40초로, 이 스크립트의 최대 비용이었다).
    # 셸 빌트인 치환 + 디렉터리 중복 제거로 같은 트리를 0.08초에 만든다.
    local -A made=()
    local dir
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        dir="${rel%/*}"
        if [ "$dir" != "$rel" ] && [ -z "${made[$dir]:-}" ]; then
            mkdir -p "$PKG/$dir"
            made["$dir"]=1
        fi
        if [ "$rel" = "DEBIAN/payload-manifest.txt" ]; then
            cp "$SOURCE_TREE/$rel" "$PKG/$rel"
        else
            printf 'fixture\n' > "$PKG/$rel"
        fi
    done < "$SOURCE_TREE/DEBIAN/payload-manifest.txt"

    cp "$SOURCE_TREE/opt/wlan/config/wifi_init_conf.json" \
        "$PKG/opt/wlan/config/wifi_init_conf.json"

    cp "$REPO/dist/wlan/opt/wlan/config/systemd/network/22-eth0.network" \
        "$PKG/opt/wlan/config/systemd/network/22-eth0.network"
    cp "$REPO/dist/wlan/usr/lib/firmware/cts/sd9098_wlan_v1.bin" \
        "$PKG/usr/lib/firmware/cts/sd9098_wlan_v1.bin"
    cp "$REPO/dist/wlan/opt/wlan/driver/DRIVER_COMPONENTS.sha256" \
        "$PKG/opt/wlan/driver/DRIVER_COMPONENTS.sha256"
    cp "$REPO/dist/wlan/opt/wlan/driver/mlan_imx93.ko" \
        "$PKG/opt/wlan/driver/mlan_imx93.ko"
    cp "$REPO/dist/wlan/opt/wlan/driver/moal_imx93.ko" \
        "$PKG/opt/wlan/driver/moal_imx93.ko"
    cp "$REPO/dist/wlan/opt/wlan/bin/mlanutl_imx93" \
        "$PKG/opt/wlan/bin/mlanutl_imx93"
    cp "$REPO/dist/wlan/usr/share/doc/wlan-proc/nxp-imx-firmware/"* \
        "$PKG/usr/share/doc/wlan-proc/nxp-imx-firmware/"
    mkdir -p "$PKG/etc/systemd/system"
    cp "$REPO/dist/wlan/etc/systemd/system/wifi_init.service" \
        "$PKG/etc/systemd/system/wifi_init.service"
    # wifi_init.service 가 부르는 스크립트는 유닛에서 읽는다. 목록을 따로 두면 유닛에 줄을 더할 때 어긋난다.
    for rel in usr/local/scripts/wifi_logger_control.sh \
        $(sed -nE 's#^Exec[A-Za-z]+=[-+!:@]*/(usr/local/scripts/[^[:space:]]+).*#\1#p' \
            "$PKG/etc/systemd/system/wifi_init.service" | sort -u); do
        cp "$REPO/dist/wlan/$rel" "$PKG/$rel"
        chmod 0755 "$PKG/$rel"
    done
    for rel in \
        opt/ftpcmd/lib/ftpcmd_start_log \
        usr/local/opc/bin/opcd \
        usr/local/opc/bin/vhlctl \
        usr/local/vhl_daemon/vhld \
        usr/local/wlan-bridge/wbridge/wbridge_imx93 \
        usr/local/wlan-bridge/wbridge/wbridge-tpacket_imx93; do
        if [ "${WLAN_PACKAGE_NO_BRIDGE:-0}" = 1 ] && [[ "$rel" = usr/local/wlan-bridge/* ]]; then
            continue
        fi
        mkdir -p "$PKG/$(dirname "$rel")"
        cp "$REPO/dist/wlan/$rel" "$PKG/$rel"
        chmod 0755 "$PKG/$rel"
    done
    chmod -R a-s,go-w "$PKG"
    chmod 0600 "$PKG/opt/wlan/config/wpa_supplicant/"*.conf
    chmod 0644 "$PKG/opt/wlan/config/wifi_init_conf.json" \
        "$PKG/opt/wlan/config/systemd/network/22-eth0.network" \
        "$PKG/usr/lib/firmware/cts/sd9098_wlan_v1.bin" \
        "$PKG/opt/wlan/driver/DRIVER_COMPONENTS.sha256" \
        "$PKG/opt/wlan/driver/mlan_imx93.ko" \
        "$PKG/opt/wlan/driver/moal_imx93.ko"
    chmod 0755 "$PKG/opt/wlan/bin/mlanutl_imx93"
    find "$PKG" -type d -exec chmod 0755 {} +
}

build() {
    dpkg-deb --build --root-owner-group "$PKG" "$1" >/dev/null
}

make_tree
build "$WORK/good.deb"
validate_pkg "$WORK/good.deb" >/dev/null

make_tree
rm "$PKG/opt/ftpcmd/lib/ftpcmd_start_log"
build "$WORK/missing-ftpcmd-start-log.deb"
missing_start_log_err="$WORK/missing-ftpcmd-start-log.err"
if validate_pkg "$WORK/missing-ftpcmd-start-log.deb" \
    >/dev/null 2>"$missing_start_log_err"; then
    echo "FAIL: package without ftpcmd_start_log runtime binary accepted" >&2
    exit 1
fi
if ! grep -Fxq \
    'release gate: runtime binary is missing/empty/non-regular: opt/ftpcmd/lib/ftpcmd_start_log' \
    "$missing_start_log_err"; then
    echo "FAIL: missing ftpcmd_start_log rejection did not identify the runtime binary" >&2
    cat "$missing_start_log_err" >&2
    exit 1
fi

make_tree
printf '\076\000' | dd of="$PKG/opt/ftpcmd/lib/ftpcmd_start_log" \
    bs=1 seek=18 conv=notrunc status=none
build "$WORK/wrong-arch-ftpcmd-start-log.deb"
wrong_arch_start_log_err="$WORK/wrong-arch-ftpcmd-start-log.err"
if validate_pkg "$WORK/wrong-arch-ftpcmd-start-log.deb" \
    >/dev/null 2>"$wrong_arch_start_log_err"; then
    echo "FAIL: non-AArch64 ftpcmd_start_log runtime binary accepted" >&2
    exit 1
fi
if ! grep -Fxq \
    'release gate: runtime binary is not AArch64: opt/ftpcmd/lib/ftpcmd_start_log' \
    "$wrong_arch_start_log_err"; then
    echo "FAIL: ftpcmd_start_log architecture rejection did not identify the runtime binary" >&2
    cat "$wrong_arch_start_log_err" >&2
    exit 1
fi

make_tree
chmod 0644 "$PKG/opt/ftpcmd/lib/ftpcmd_start_log"
build "$WORK/nonexec-ftpcmd-start-log.deb"
nonexec_start_log_err="$WORK/nonexec-ftpcmd-start-log.err"
if validate_pkg "$WORK/nonexec-ftpcmd-start-log.deb" \
    >/dev/null 2>"$nonexec_start_log_err"; then
    echo "FAIL: non-executable ftpcmd_start_log runtime binary accepted" >&2
    exit 1
fi
if ! grep -Fxq \
    'release gate: runtime binary is not executable: opt/ftpcmd/lib/ftpcmd_start_log' \
    "$nonexec_start_log_err"; then
    echo "FAIL: ftpcmd_start_log mode rejection did not identify the runtime binary" >&2
    cat "$nonexec_start_log_err" >&2
    exit 1
fi

# wlan-proc does not own the product image's web server.  A future Factory
# Reset change must not enable, disable, mask, or otherwise manage nginx.
make_tree
printf '#!/bin/bash\nsystemctl enable nginx\n' \
    > "$PKG/usr/local/scripts/factory_reset.sh"
chmod 0755 "$PKG/usr/local/scripts/factory_reset.sh"
build "$WORK/nginx-owned.deb"
nginx_err="$WORK/nginx-owned.err"
if validate_pkg "$WORK/nginx-owned.deb" >/dev/null 2>"$nginx_err"; then
    echo "FAIL: package factory reset was allowed to manage nginx" >&2
    exit 1
fi
if ! grep -Fxq 'release gate: package factory reset must not manage nginx' "$nginx_err"; then
    echo "FAIL: nginx ownership rejection did not identify the violated contract" >&2
    cat "$nginx_err" >&2
    exit 1
fi

make_tree
printf '#!/bin/bash\nFACTORY_REQUIRED_UNITS=(nginx.service)\n' \
    > "$PKG/usr/local/scripts/wifi_factory_reset_lib.sh"
build "$WORK/nginx-owned-lib.deb"
nginx_lib_err="$WORK/nginx-owned-lib.err"
if validate_pkg "$WORK/nginx-owned-lib.deb" >/dev/null 2>"$nginx_lib_err"; then
    echo "FAIL: package factory reset library was allowed to manage nginx" >&2
    exit 1
fi
if ! grep -Fxq 'release gate: package factory reset must not manage nginx' "$nginx_lib_err"; then
    echo "FAIL: nginx library ownership rejection did not identify the violated contract" >&2
    cat "$nginx_lib_err" >&2
    exit 1
fi

make_tree
printf '\npackage-component-corruption\n' >> "$PKG/opt/wlan/driver/moal_imx93.ko"
build "$WORK/wrong-qualified-component.deb"
if validate_pkg "$WORK/wrong-qualified-component.deb" >/dev/null 2>&1; then
    echo "FAIL: package component outside the qualified SHA lock was accepted" >&2
    exit 1
fi

make_tree
printf '# package-lock-drift\n' >> "$PKG/opt/wlan/driver/DRIVER_COMPONENTS.sha256"
build "$WORK/wrong-component-lock.deb"
if validate_pkg "$WORK/wrong-component-lock.deb" >/dev/null 2>&1; then
    echo "FAIL: packaged component lock differing from source was accepted" >&2
    exit 1
fi

expect_metadata_rejected() {
    local field="$1" deb="$2" err
    err="$WORK/metadata-${field}.err"
    if validate_pkg "$deb" >/dev/null 2>"$err"; then
        echo "FAIL: mismatched package metadata accepted: $field" >&2
        exit 1
    fi
    if ! grep -Fq "package metadata mismatch: $field=" "$err"; then
        echo "FAIL: $field rejection did not identify the metadata mismatch" >&2
        cat "$err" >&2
        exit 1
    fi
}

make_tree
sed -i 's/^Package: .*/&-identity-mismatch/' "$PKG/DEBIAN/control"
build "$WORK/wrong-package.deb"
expect_metadata_rejected Package "$WORK/wrong-package.deb"

make_tree
sed -i 's/^Version: .*/&+identity-mismatch/' "$PKG/DEBIAN/control"
build "$WORK/wrong-version.deb"
expect_metadata_rejected Version "$WORK/wrong-version.deb"

make_tree
sed -i 's/^Architecture: .*/Architecture: all/' "$PKG/DEBIAN/control"
build "$WORK/wrong-architecture.deb"
expect_metadata_rejected Architecture "$WORK/wrong-architecture.deb"

expect_control_rejected() {
    local message="$1" deb="$2" err="$WORK/control-rejected.err"
    if validate_pkg "$deb" >/dev/null 2>"$err"; then
        echo "FAIL: package control accepted: $deb" >&2
        exit 1
    fi
    if ! grep -Fq "$message" "$err"; then
        echo "FAIL: control rejection did not say: $message" >&2
        cat "$err" >&2
        exit 1
    fi
}

make_tree
sed -i '/^Build-Epoch:/d' "$PKG/DEBIAN/control"
build "$WORK/no-build-epoch.deb"
expect_control_rejected "package control must have one 'Build-Epoch:" "$WORK/no-build-epoch.deb"

make_tree
sed -i 's/^Build-Epoch: .*/Build-Epoch: 2026-12-26/' "$PKG/DEBIAN/control"
build "$WORK/bad-build-epoch.deb"
expect_control_rejected "package control must have one 'Build-Epoch:" "$WORK/bad-build-epoch.deb"

make_tree
sed -i '/^Build-Epoch:/d; s/^Description: .*/&\nBuild-Epoch: 1790000000/' "$PKG/DEBIAN/control"
build "$WORK/build-epoch-in-description.deb"
expect_control_rejected "package control must have one 'Build-Epoch:" "$WORK/build-epoch-in-description.deb"

make_tree
sed -i 's/^Section: .*/Section: misc/' "$PKG/DEBIAN/control"
build "$WORK/control-field-drift.deb"
expect_control_rejected "package control member differs from source: control" "$WORK/control-field-drift.deb"

# 직전 케이스가 control 의 Architecture 를 오염시킨 채로 남기므로 트리를 되돌린 뒤
# 검사한다. 되돌리지 않으면 config.json 이 아니라 Architecture 게이트가 거부해
# 이 fixture 가 통과한 것처럼 보인다.
make_tree
mkdir -p "$PKG/opt/wlan/config"
printf '{}\n' > "$PKG/opt/wlan/config/config.json"
build "$WORK/config.deb"
if validate_pkg "$WORK/config.deb" >/dev/null 2>&1; then
    echo "FAIL: retired config.json accepted" >&2; exit 1
fi

make_tree
ln -s /etc/passwd "$PKG/opt/wlan/config/config.json"
build "$WORK/config-symlink.deb"
if validate_pkg "$WORK/config-symlink.deb" >/dev/null 2>&1; then
    echo "FAIL: retired config.json symlink accepted" >&2; exit 1
fi

make_tree
rm "$PKG/usr/local/opc/bin/opcd"
ln -s /bin/true "$PKG/usr/local/opc/bin/opcd"
build "$WORK/manifest-symlink.deb"
if validate_pkg "$WORK/manifest-symlink.deb" >/dev/null 2>&1; then
    echo "FAIL: manifest payload symlink accepted" >&2; exit 1
fi

make_tree
rm "$PKG/usr/local/opc/bin/opcd"
mkfifo "$PKG/usr/local/opc/bin/opcd"
build "$WORK/manifest-fifo.deb"
if validate_pkg "$WORK/manifest-fifo.deb" >/dev/null 2>&1; then
    echo "FAIL: manifest payload FIFO accepted" >&2; exit 1
fi

make_tree
: > "$PKG/usr/local/opc/bin/opcd"
chmod 0755 "$PKG/usr/local/opc/bin/opcd"
build "$WORK/empty-runtime-binary.deb"
if validate_pkg "$WORK/empty-runtime-binary.deb" >/dev/null 2>&1; then
    echo "FAIL: empty runtime binary accepted" >&2; exit 1
fi

make_tree
printf '#!/bin/sh\nexit 0\n' > "$PKG/usr/local/opc/bin/opcd"
chmod 0755 "$PKG/usr/local/opc/bin/opcd"
build "$WORK/non-elf-runtime-binary.deb"
if validate_pkg "$WORK/non-elf-runtime-binary.deb" >/dev/null 2>&1; then
    echo "FAIL: non-AArch64 runtime binary accepted" >&2; exit 1
fi

make_tree
python3 - <<'PY2' > "$PKG/usr/local/opc/bin/opcd"
import struct, sys
h = bytearray(64)
h[:4] = b'\x7fELF'
h[4:6] = b'\x02\x01'
struct.pack_into('<H', h, 16, 3)
struct.pack_into('<H', h, 18, 183)
struct.pack_into('<Q', h, 32, 64)
struct.pack_into('<H', h, 52, 64)
struct.pack_into('<H', h, 54, 56)
struct.pack_into('<H', h, 56, 1)
sys.stdout.buffer.write(h)
PY2
chmod 0644 "$PKG/usr/local/opc/bin/opcd"
build "$WORK/nonexec-runtime-binary.deb"
if validate_pkg "$WORK/nonexec-runtime-binary.deb" >/dev/null 2>&1; then
    echo "FAIL: non-executable runtime binary accepted" >&2; exit 1
fi

make_tree
python3 - <<'PY2' > "$PKG/usr/local/opc/bin/opcd"
import struct, sys
h = bytearray(64)
h[:4] = b'\x7fELF'
h[4:6] = b'\x02\x01'
struct.pack_into('<H', h, 16, 3)
struct.pack_into('<H', h, 18, 183)
struct.pack_into('<Q', h, 32, 64)
struct.pack_into('<H', h, 52, 64)
struct.pack_into('<H', h, 54, 56)
struct.pack_into('<H', h, 56, 1)
sys.stdout.buffer.write(h)
PY2
chmod 0755 "$PKG/usr/local/opc/bin/opcd"
build "$WORK/truncated-elf-runtime-binary.deb"
if validate_pkg "$WORK/truncated-elf-runtime-binary.deb" >/dev/null 2>&1; then
    echo "FAIL: truncated AArch64 ELF runtime binary accepted" >&2; exit 1
fi

make_tree
chmod 0644 "$PKG/usr/local/scripts/wifi_init.sh"
build "$WORK/nonexec-service-command.deb"
if validate_pkg "$WORK/nonexec-service-command.deb" >/dev/null 2>&1; then
    echo "FAIL: non-executable systemd service command accepted" >&2; exit 1
fi

make_tree
chmod 0644 "$PKG/usr/local/scripts/wifi_logger_control.sh"
build "$WORK/nonexec-wifi-cli-helper.deb"
if validate_pkg "$WORK/nonexec-wifi-cli-helper.deb" >/dev/null 2>&1; then
    echo "FAIL: non-executable wifi CLI helper accepted" >&2; exit 1
fi

make_tree
mkdir -p "$PKG/usr/local/opc"
cat > "$PKG/usr/local/opc/opcd.service" <<'EOF'
[Service]
ExecStop=/usr/local/scripts/wifi_bridge_stop.sh
EOF
printf '#!/bin/sh\nexit 0\n' > "$PKG/usr/local/scripts/wifi_bridge_stop.sh"
chmod 0644 "$PKG/usr/local/scripts/wifi_bridge_stop.sh"
build "$WORK/nonexec-installed-unit-command.deb"
if validate_pkg "$WORK/nonexec-installed-unit-command.deb" >/dev/null 2>&1; then
    echo "FAIL: non-executable installed unit command accepted" >&2; exit 1
fi

make_tree
mkdir -p "$PKG/usr/local/opc"
cat > "$PKG/usr/local/opc/opcd.service" <<'EOF'
[Service]
ExecStop=/usr/local/scripts/does-not-exist.sh
EOF
build "$WORK/missing-installed-unit-command.deb"
if validate_pkg "$WORK/missing-installed-unit-command.deb" >/dev/null 2>&1; then
    echo "FAIL: missing package-owned installed unit command accepted" >&2; exit 1
fi

make_tree
printf '\nprintf injected-control-script-marker\\n' >> "$PKG/DEBIAN/postinst"
build "$WORK/control-drift.deb"
if validate_pkg "$WORK/control-drift.deb" >/dev/null 2>&1; then
    echo "FAIL: maintainer-script drift accepted" >&2; exit 1
fi

make_tree
mkdir -p "$PKG/usr/local/__pycache__"
printf x > "$PKG/usr/local/__pycache__/x.pyc"
build "$WORK/dev.deb"
if validate_pkg "$WORK/dev.deb" >/dev/null 2>&1; then
    echo "FAIL: dev artifact accepted" >&2; exit 1
fi

make_tree
mkdir -p "$PKG/usr/local/runtime/.git" "$PKG/usr/local/runtime/.claude"
printf secret > "$PKG/usr/local/runtime/.git/config"
printf secret > "$PKG/usr/local/runtime/.claude/session.json"
printf secret > "$PKG/usr/local/runtime/target-credentials.txt"
chmod 0600 "$PKG/usr/local/runtime/.git/config" \
    "$PKG/usr/local/runtime/.claude/session.json" \
    "$PKG/usr/local/runtime/target-credentials.txt"
build "$WORK/unapproved-payload.deb"
if validate_pkg "$WORK/unapproved-payload.deb" >/dev/null 2>&1; then
    echo "FAIL: unapproved payload files accepted" >&2; exit 1
fi

make_tree
chmod 0664 "$PKG/opt/wlan/config/wifi_init_conf.json"
build "$WORK/writable.deb"
if validate_pkg "$WORK/writable.deb" >/dev/null 2>&1; then
    echo "FAIL: group-writable payload accepted" >&2; exit 1
fi

# A large listing must not turn the writable-file rejection into a false PASS
# through an early-exiting pipeline/SIGPIPE interaction.
make_tree
mkdir -p "$PKG/usr/share/wlan-release-gate-volume"
for i in $(seq 1 12000); do
    printf x > "$PKG/usr/share/wlan-release-gate-volume/$i"
done
chmod 0664 "$PKG/usr/share/wlan-release-gate-volume/"*
build "$WORK/many-writable.deb"
if validate_pkg "$WORK/many-writable.deb" >/dev/null 2>&1; then
    echo "FAIL: high-volume group-writable payload accepted" >&2; exit 1
fi

make_tree
printf x > "$PKG/usr/lib/setuid-helper"
chmod 4755 "$PKG/usr/lib/setuid-helper"
build "$WORK/setuid.deb"
if validate_pkg "$WORK/setuid.deb" >/dev/null 2>&1; then
    echo "FAIL: setuid payload accepted" >&2; exit 1
fi

make_tree
printf x > "$PKG/usr/lib/setgid-helper"
chmod 2755 "$PKG/usr/lib/setgid-helper"
build "$WORK/setgid.deb"
if validate_pkg "$WORK/setgid.deb" >/dev/null 2>&1; then
    echo "FAIL: setgid payload accepted" >&2; exit 1
fi

make_tree
printf 'not-p149.115\n' > "$PKG/usr/lib/firmware/cts/sd9098_wlan_v1.bin"
build "$WORK/wrong-fw.deb"
if validate_pkg "$WORK/wrong-fw.deb" >/dev/null 2>&1; then
    echo "FAIL: unexpected SDIO firmware accepted" >&2; exit 1
fi

make_tree
sed -i 's/Address=192\.168\.1\.1\/24/Address=192.168.214.5\/24/' \
    "$PKG/opt/wlan/config/systemd/network/22-eth0.network"
build "$WORK/wrong-factory-ip.deb"
if validate_pkg "$WORK/wrong-factory-ip.deb" >/dev/null 2>&1; then
    echo "FAIL: wrong factory eth0 address accepted" >&2; exit 1
fi

make_tree
chmod 0755 "$PKG/opt/wlan/config/systemd/network/22-eth0.network"
build "$WORK/executable-factory-network.deb"
if validate_pkg "$WORK/executable-factory-network.deb" >/dev/null 2>&1; then
    echo "FAIL: executable factory network template accepted" >&2; exit 1
fi

make_tree
rm -rf "$PKG/usr/share/doc/wlan-proc/nxp-imx-firmware"
build "$WORK/missing-fw-provenance.deb"
if validate_pkg "$WORK/missing-fw-provenance.deb" >/dev/null 2>&1; then
    echo "FAIL: package without NXP firmware license/provenance accepted" >&2; exit 1
fi

echo "release gate self-test: PASS"
