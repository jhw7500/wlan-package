# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-153-g56e8f28`
- 소스 commit: `56e8f289659d8935dcb9a874380559922c75409e`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `fa4d61dfd29daa4985b69c0bdb146b7053969239523e16abbccbce363027e0f8` | 552.p22 | 94589E8E8DDAC4392A5AF9B | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `c4331a78f287a75422e806a3f83ffd4db53b58ca52d28b9acdc3ac47bf384d32` | 552.p22 | 6E1F62844C9EBD2C56A2195 | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `36dc36f2d279eea8b2233b7a8c70a166ee0539098e39808d202276dfbee5c3c8` | 552.p22 | 94589E8E8DDAC4392A5AF9B | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `5b85ab33f39ae569b627ae742318df6551a69793244e715fd858d519603be0cb` | 552.p22 | 6E1F62844C9EBD2C56A2195 | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `36dc36f2d279eea8b2233b7a8c70a166ee0539098e39808d202276dfbee5c3c8` |
| opt/wlan/driver/moal_imx93.ko | `5b85ab33f39ae569b627ae742318df6551a69793244e715fd858d519603be0cb` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
