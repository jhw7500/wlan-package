# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-281-g6d676d3`
- 소스 commit: `6d676d373e07b1e41577af210ca0a2ea398fd91e`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `b6b5ff5f5ea0bd5fc6a38919ec5ba442ea48740685c6e36b89a7569b46f93f50` | 552.p22 | 2201CFC40F5EC2D1DC4A5D1 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `5eb966028b1c3cbf420e3a13467303c012cafd51365467c6b1f72adce3f400b7` | 552.p22 | 27599FF642D35BC9C6837AB | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `9f3be039c9b90a0c7bb77ade3c44f0d91c63530a6ee57fde4bfd398bb299864f` | 552.p22 | 2201CFC40F5EC2D1DC4A5D1 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `3b29a9615be3b11727d86ce9363aa05098e51de323d86b3a2aa4693db59631f9` | 552.p22 | 27599FF642D35BC9C6837AB | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `9f3be039c9b90a0c7bb77ade3c44f0d91c63530a6ee57fde4bfd398bb299864f` |
| opt/wlan/driver/moal_imx93.ko | `3b29a9615be3b11727d86ce9363aa05098e51de323d86b3a2aa4693db59631f9` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
