# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-181-g0786970`
- 소스 commit: `07869705eb91502ba35c5e1cfe06540f008cd1ea`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `07e4dea5c3f0c811776d196b02244c4b6343ce136c1cac6319ce0bd1e39f310b` | 552.p22 | F3A7EA3BB32537EDC39C293 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `76ed2e46337c58bb732eba5fe1fae6cf235991f3280cbc183cb93db9c844cdc3` | 552.p22 | CA5924B4E76BDE7BDED267F | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `bcc5f4fe11ea849eda70423adcf3d7bf2a0dcaddd59c05f00a9f2bde6e8eafa7` | 552.p22 | F3A7EA3BB32537EDC39C293 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `28a327253b72b317fd96ea14deb9123a3b88623ff9a76b42c82823f6bbb06aaa` | 552.p22 | CA5924B4E76BDE7BDED267F | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `bcc5f4fe11ea849eda70423adcf3d7bf2a0dcaddd59c05f00a9f2bde6e8eafa7` |
| opt/wlan/driver/moal_imx93.ko | `28a327253b72b317fd96ea14deb9123a3b88623ff9a76b42c82823f6bbb06aaa` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
