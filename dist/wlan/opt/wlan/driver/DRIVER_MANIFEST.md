# 드라이버 빌드 manifest

> `scripts/gen_driver_manifest.sh --write` 자동 생성 — 수동 편집 금지.
> board-qualified imx93 4-component exact identity는 `DRIVER_COMPONENTS.sha256`가 강제한다.

- 소스 저장소: `wlan-driver-v2` (required layout tracked-object verified)
- 소스 원격: `https://github.com/jhw7500/wlan-driver-v2.git`
- 소스 설명: `mwifiex-61820-0396-imx93-validated-20260822-205-g48b1334`
- 소스 commit: `48b1334e32759ec1b7ca211ac8f22680b041e80a`
- 소스 범위: declared commit tracks required layout and is contained by local origin/*; supplied outputs are external
- 소스 검증: supplied metadata matched; no remote/build attestation; exact board-qualified payload bytes locked below
- 대상 디렉토리: `dist/wlan/opt/wlan/driver`

## Kernel modules

| 파일 | SHA-256 | version | srcversion | vermagic |
|------|---------|---------|------------|----------|
| debug/mlan.ko | `b7e35c50bd404320f25c63a7c2ae15ef2b33ce303f633775c36d119905102281` | 552.p22 | 13D365729781ADBAF073CBB | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| debug/moal.ko | `5a0953f4f3656b40773a2663320ee98959a95c1b1ef7df0b931ce76545ffa638` | 552.p22 | 66A331C59FAB5B0DEE20712 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| mlan_imx93.ko | `9f04ead3e5c05300ea4980c980c71810c3ac66b77f7f3f1ce57a07282023f65a` | 552.p22 | 13D365729781ADBAF073CBB | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |
| moal_imx93.ko | `adc8bdce9d22a38be476f53b189c313af0a0b9563b4609d33a98bbb65cadc8e5` | 552.p22 | 66A331C59FAB5B0DEE20712 | 6.6.3-lts-next-g3238e2e0c47b SMP preempt mod_unload modversions aarch64 |

## Board-qualified component lock

| 패키지 경로 | SHA-256 |
|-------------|---------|
| opt/wlan/driver/mlan_imx93.ko | `9f04ead3e5c05300ea4980c980c71810c3ac66b77f7f3f1ce57a07282023f65a` |
| opt/wlan/driver/moal_imx93.ko | `adc8bdce9d22a38be476f53b189c313af0a0b9563b4609d33a98bbb65cadc8e5` |
| opt/wlan/bin/mlanutl_imx93 | `515b94525afa07aa3648de2b9de377cf4b40b5a301920628cb2c1046a0974d35` |
| usr/lib/firmware/cts/sd9098_wlan_v1.bin | `a05ba158efb0262791a471b90c0e0e616316097ccf6e17f6a170778ee4758813` |
