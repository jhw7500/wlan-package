# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-239-g3fa0a92`
- 소스 commit: `3fa0a927af71b634df0c1ecfc0500a7a67e01475`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `7319e8fcaec5e41cc059a07d3e37f70a4814b1ce9df61f7b1d2a9453e416b8ee` | 552.p22 | 4BFC5A66C885AA02B06B625 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `888ad89f621fc94b0ed15ec4cfff3ae576cb737e16626212e56e2cfda7e5efc9` | 552.p22 | 6A0061D20EF6496D205F152 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `a19d09b90b7a3275ffbe199881eb6d72c19039ada848ff90aba4fe355b54d360` | 552.p22 | 4BFC5A66C885AA02B06B625 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `5788ebdef436f3f58ecd2f2b83f8dc2eee35660fefc16e3cf2137d6ec81fd837` | 552.p22 | 6A0061D20EF6496D205F152 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `a19d09b90b7a3275ffbe199881eb6d72c19039ada848ff90aba4fe355b54d360` |
| opt/wlan/driver/moal_imx93.ko | `5788ebdef436f3f58ecd2f2b83f8dc2eee35660fefc16e3cf2137d6ec81fd837` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
