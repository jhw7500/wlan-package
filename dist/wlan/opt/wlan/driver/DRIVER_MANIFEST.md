# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-266-g8fb6adf`
- 소스 commit: `8fb6adfa3b9a07631e8fab49100a1c05b663ccd6`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `fe832cd126bfa2d3df2d6f85ffe1df54f2ad1f07d95b862c4d4069b1fb37efd2` | 552.p22 | 25CAE9DCC89B1132BFF74EE | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `a72a9c83a8355dc933d2f0901749085b14f02bb6946bd7556a78814845ceeb27` | 552.p22 | EA45DB9534F1B825E5D5058 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `41dad7c97b3ab4c15ace5d0d027e867e1fa9fb8b76aaf77513e3b0c33a7dc399` | 552.p22 | 25CAE9DCC89B1132BFF74EE | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `1141ad8efed4419013162b40bea95d8a31e68c99ffa444878774531ff9d13103` | 552.p22 | EA45DB9534F1B825E5D5058 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `41dad7c97b3ab4c15ace5d0d027e867e1fa9fb8b76aaf77513e3b0c33a7dc399` |
| opt/wlan/driver/moal_imx93.ko | `1141ad8efed4419013162b40bea95d8a31e68c99ffa444878774531ff9d13103` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
