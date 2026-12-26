# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-227-gda4ce21`
- 소스 commit: `da4ce218e291d47460000864915656fa2d6a1725`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `7319e8fcaec5e41cc059a07d3e37f70a4814b1ce9df61f7b1d2a9453e416b8ee` | 552.p22 | 4BFC5A66C885AA02B06B625 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `4c1fbb47453de60ffbd311e940a853e1053ca25ee6fa05cfb4ad3e1de8861e38` | 552.p22 | E68EAA4735D63D8B95FE24C | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `a19d09b90b7a3275ffbe199881eb6d72c19039ada848ff90aba4fe355b54d360` | 552.p22 | 4BFC5A66C885AA02B06B625 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `5a7bc3821feb01c513b110f540630180808c2078fb4c847af332b8b8688d6781` | 552.p22 | E68EAA4735D63D8B95FE24C | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `a19d09b90b7a3275ffbe199881eb6d72c19039ada848ff90aba4fe355b54d360` |
| opt/wlan/driver/moal_imx93.ko | `5a7bc3821feb01c513b110f540630180808c2078fb4c847af332b8b8688d6781` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
