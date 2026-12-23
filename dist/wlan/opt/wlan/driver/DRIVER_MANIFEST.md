# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-185-g305ade5`
- 소스 commit: `305ade55021920ff62665282d49a2b9070a55beb`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `05e7a274975c6e7cde74dbaefa57c7b302b709b8ff96b760cda80b0cff3a4d69` | 552.p22 | D3C47F52F765232AF099718 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `3564a2ffb3001934deb78034f2a09010e20548631b459e600f8232d23a2d4269` | 552.p22 | F76562E2CCC6980D6F4D141 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `57be6c3f47345f0e956120eca53719d6423e23640742229eef568cf0f6a4b89c` | 552.p22 | D3C47F52F765232AF099718 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `a3d810a1123d41e4a3d3fe307897de5e5540351bbdd95913ec84c36684dd8800` | 552.p22 | F76562E2CCC6980D6F4D141 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `57be6c3f47345f0e956120eca53719d6423e23640742229eef568cf0f6a4b89c` |
| opt/wlan/driver/moal_imx93.ko | `a3d810a1123d41e4a3d3fe307897de5e5540351bbdd95913ec84c36684dd8800` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
