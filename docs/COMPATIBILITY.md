# 版本兼容矩阵

> 由 `tools/gen_matrix.py` 从 config.json 自动生成，请勿手改。
> `arm64/x86_64` = 该架构有条目；`⚠︎` = 条目缺 expected 溯源字节（默认隔离，需补验后放行）。

| 构建号 | 微信版本 | 防撤回(silent) | keeptip | keeptip2 | 屏蔽更新 | 多开 | 备注 |
|---|---|---|---|---|---|---|---|
| 270691 | 4.2.1.99 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270690 | 4.2.1.98 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270689 | 4.2.1.97 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — | 150 轮 day-0（4.2.1.97）：官方 CDN 件体积异常（532,309,914B，对 270690 的 523,594,295B +8.7MB）——位点/序言/fs 本机 pristine 切片实测仍 gen5 家族恒等，全 23 条按实值入表（禁邻居同构捷径）。 |
| 270688 | 4.2.1.96 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270645 | 4.2.1.53 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270644 | 4.2.1.52 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270643 | 4.2.1.51 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270642 | 4.2.1.50 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270641 | 4.2.1.49 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270605 | 4.2.1.13 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270604 | 4.2.1.12 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270601 | 4.2.1.9 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270390 | 4.2.0.54 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270389 | 4.2.0.53 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270387 | 4.2.0.51 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270386 | 4.2.0.50 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270385 | 4.2.0.49 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270353 | 4.2.0.17 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270352 | 4.2.0.16 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270351 | 4.2.0.15 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270350 | 4.2.0.14 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270349 | 4.2.0.13 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270348 | 4.2.0.12 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270346 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270345 | 4.2.0.9 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270344 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270343 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270342 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270341 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270340 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270152 | 4.1.15.72 | x86_64 | — | — | x86_64/arm64 | — |  |
| 270135 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270134 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270133 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270132 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270131 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270102 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64 | — | CDN 归档派生（derive_build_from_cdn 全套：revoke/guard/keeptip 双架构/update 8 点） |
| 270101 | ? | x86_64/arm64 | x86_64/arm64 | — | x86_64 | — | CDN 归档派生（derive_build_from_cdn 全套：revoke/guard/keeptip 双架构/update 8 点） |
| 270100 | 4.1.15 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270099 | 4.1.15.19 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270098 | 4.1.15.18 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270097 | 4.1.15.17 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270096 | 4.1.15.16 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270095 | 4.1.15.15 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270094 | 4.1.15.14 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270093 | 4.1.15.13 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270091 | 4.1.15.11 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270090 | 4.1.15.10 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — | merged from fzlzjerry/wechat-antirecall (runtime-tip trampolines excluded) |
| 270089 | 4.1.15.9 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270088 | 4.1.15.8 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270086 | 4.1.15.6 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270085 | 4.1.15.5 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 270084 | 4.1.15.4 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269632 | 4.1.13.64 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269631 | 4.1.13.63 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | x86_64 |  |
| 269630 | 4.1.13.62 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269629 | 4.1.13.61 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | x86_64 |  |
| 269628 | 4.1.13.60 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — | merged from fzlzjerry/wechat-antirecall (runtime-tip trampolines excluded) |
| 269627 | 4.1.13.59 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269626 | 4.1.13.58 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269625 | 4.1.13.57 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269624 | 4.1.13.56 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269622 | 4.1.13.54 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269621 | 4.1.13.53 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269620 | 4.1.13.52 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269619 | 4.1.13.51 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269618 | 4.1.13.50 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269602 | 4.1.13 | x86_64/arm64 | x86_64/arm64 | x86_64 | x86_64/arm64 | arm64 |  |
| 269579 | 4.1.13.11 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | x86_64 |  |
| 269578 | 4.1.13.10 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | x86_64 |  |
| 269577 | 4.1.13.9 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269576 | 4.1.13.8 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269575 | 4.1.13.7 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269574 | 4.1.13.6 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269573 | 4.1.13.5 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269365 | 4.1.12.53 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | x86_64 | 2 entries lack expected bytes (quarantined) |
| 269364 | 4.1.12.52 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 269363 | 4.1.12.51 | x86_64/arm64 | arm64 | — | x86_64/arm64 | — |  |
| 269362 | 4.1.12.50 | x86_64/arm64 | arm64 | — | x86_64/arm64 | — |  |
| 269341 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269340 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269338 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269337 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269336 | 4.1.12.24 | x86_64/arm64 | arm64 | — | x86_64/arm64 | — |  |
| 269335 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269334 | ? | arm64 | arm64 | — | arm64 | — |  |
| 269333 | ? | arm64 | arm64 | — | arm64 | — |  |
| 269332 | ? | arm64 | arm64 | — | arm64 | — |  |
| 269136 | 4.1.11 | arm64 | arm64 | — | — | — |  |
| 269111 | 4.1.11 | x86_64/arm64 ⚠︎ | arm64 | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269110 | 4.1.11 | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269079 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 269077 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 268880 | 4.1.10 | arm64 | — | — | — | — |  |
| 268851 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 268850 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 268849 | ? | arm64 | arm64 | — | arm64 | — |  |
| 268831 | ? | x86_64/arm64 ⚠︎ | arm64 | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 268602 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 268601 | ? | arm64 | arm64 | — | arm64 | — |  |
| 268599 | ? | arm64 | arm64 | — | arm64 | — |  |
| 268597 | ? | arm64 | arm64 | — | arm64 | — |  |
| 268596 | ? | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 268575 | 4.1.10 | x86_64/arm64 ⚠︎ | arm64 | — | arm64 | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 42530 | 4.1.12.22 | x86_64/arm64 | arm64 | — | x86_64/arm64 | — |  |
| 41754 | 4.1.11.54 | x86_64/arm64 | arm64 | — | x86_64/arm64 | — |  |
| 39917 | 4.1.10.53 | x86_64/arm64 | arm64 | — | x86_64/arm64 | — |  |
| 38959 | 4.1.9.58 | x86_64/arm64 | arm64 | — | x86_64/arm64 | — |  |
| 37342 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 37335 | ? | x86_64 | — | — | x86_64/arm64 | x86_64 | 2 entries lack expected bytes (quarantined) |
| 37331 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 37303 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 37293 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 36677 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 36603 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 36559 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 34888 | 4.1.7.57 | x86_64/arm64 | — | — | — | — |  |
| 34817 | ? | x86_64 ⚠︎ | — | — | — | x86_64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 34371 | 4.1.5 | arm64 ⚠︎ | — | — | — | arm64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 33480 | ? | x86_64/arm64 | — | — | — | — | 4.1.6 夹缝构建（revoke 在主程序，桩代布局）；VA 含 PIE 基址 0x100000000 |
| 32288 | ? | arm64 ⚠︎ | — | — | — | arm64 ⚠︎ | 8 entries lack expected bytes (quarantined) |
| 32281 | ? | arm64 ⚠︎ | — | — | — | arm64 ⚠︎ | 8 entries lack expected bytes (quarantined) |
| 31960 | ? | arm64 ⚠︎ | — | — | — | arm64 ⚠︎ | 2 entries lack expected bytes (quarantined) |
| 31927 | ? | arm64 ⚠︎ | — | — | — | arm64 ⚠︎ | 8 entries lack expected bytes (quarantined) |
| 29123 | 4.0.3.93 | x86_64/arm64 | — | — | — | — |  |
| 28632 | 3.8.10.17 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 28564 | 3.8.9.17 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 28486 | 3.8.8.18 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 28245 | 3.8.7 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 28076 | 3.8.6 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 27885 | 3.8.5 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 27725 | 3.8.4 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 27289 | 3.8.2 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 26638 | 3.8.1 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 26239 | 3.8.0 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 25668 | 3.7.1 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 25067 | 3.7.0 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 24456 | 3.6.2 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 24205 | 3.6.1 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 24160 | 3.6.0 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |
| 23440 | 3.5.5 | x86_64/arm64 | x86_64/arm64 | — | x86_64/arm64 | — |  |

共 141 个构建号。未知构建号可用 `wxkeep locate` / patch 时的 auto-locate 自动适配（配方签名代不变时）。
