# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-167-g728fb2c`
- 소스 commit: `728fb2c198e192f42a064a8cd89959161de8e989`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `c1482d3cef2287555456e5035613b43c5e22db08f973abf0010c12b44ba1736c` | 552.p22 | F3A7EA3BB32537EDC39C293 | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `f7e459f3e1898a65a43b9183afee2bad5b6601628badee4610058deddb019d03` | 552.p22 | 5DDE28174A4444C05ADDA50 | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `7a629ec1a02ee7036ed62d2751998b2a3c8d2ba2b902ea05f21f3a1518bbdeaf` | 552.p22 | F3A7EA3BB32537EDC39C293 | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `3099d1c0b84705bb20c3376b64d6859f56ee910fbfecc615e4140333590b55c2` | 552.p22 | 5DDE28174A4444C05ADDA50 | 6.6.3-lts-next-g1c0b4db17dce SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `7a629ec1a02ee7036ed62d2751998b2a3c8d2ba2b902ea05f21f3a1518bbdeaf` |
| opt/wlan/driver/moal_imx93.ko | `3099d1c0b84705bb20c3376b64d6859f56ee910fbfecc615e4140333590b55c2` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
