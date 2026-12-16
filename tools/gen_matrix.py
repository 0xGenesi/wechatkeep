#!/usr/bin/env python3
"""
gen_matrix.py — 从 config.json 自动生成版本兼容矩阵（docs/COMPATIBILITY.md）。

用法: python3 tools/gen_matrix.py [--config config.json] [--output docs/COMPATIBILITY.md]
"""
import argparse
import json
import os
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# 已知构建号 → 展示版本（来自公开更新源与上游 catalog 备注）
KNOWN_DISPLAY = {
    "270100": "4.1.15", "270099": "4.1.15.19", "270098": "4.1.15.18",
    "270097": "4.1.15.17", "270096": "4.1.15.16", "270095": "4.1.15.15",
    "270094": "4.1.15.14", "270093": "4.1.15.13", "270092": "4.1.15.12",
    "270091": "4.1.15.11", "270090": "4.1.15.10",
    # 4.1.15 低段（.4-.9 = 270084-270089，.7=270087 从未发布——2026-09-19
    # 一致性轮对 CDN 家族前段补 HEAD 探测所发现）
    "270089": "4.1.15.9", "270088": "4.1.15.8", "270086": "4.1.15.6",
    "270085": "4.1.15.5", "270084": "4.1.15.4",
    # 4.1.13 线：WeChatBundleVersion N ↔ 269568+N（2026-09-19 CDN 归档直链
    # 全线 HEAD 实证；269602=.34 落在 CDN 缺口段，维持 4.1.13 简称）
    "269632": "4.1.13.64",
    "269631": "4.1.13.63", "269630": "4.1.13.62", "269629": "4.1.13.61",
    "269628": "4.1.13.60", "269627": "4.1.13.59", "269626": "4.1.13.58",
    "269625": "4.1.13.57", "269624": "4.1.13.56", "269622": "4.1.13.54",
    "269621": "4.1.13.53", "269620": "4.1.13.52", "269619": "4.1.13.51",
    "269618": "4.1.13.50", "269602": "4.1.13", "269579": "4.1.13.11",
    "269578": "4.1.13.10", "269577": "4.1.13.9", "269576": "4.1.13.8",
    "269575": "4.1.13.7", "269574": "4.1.13.6", "269573": "4.1.13.5",
    "269136": "4.1.11", "269111": "4.1.11", "269110": "4.1.11",
    "268880": "4.1.10", "268575": "4.1.10", "34371": "4.1.5",
    # 85 轮谱系修正：31927-32288 旧标「3.8.x」错误——3.8.10.17=28632，
    # 31xxx-32xxx 落在 4.0.3.93(29123) 与 4.1.5(34371) 之间 = 4.x 早期序列；
    # 无确证显示名，诚实标 ?
    "32288": "?", "32281": "?", "31960": "?", "31927": "?",
    # 2026-10-29 全版本对齐轮（CDN Universal 路径翻案 + X1a0He 表 + 实测 Info.plist）
    "270348": "4.2.0.12", "270345": "4.2.0.9", "270152": "4.1.15.72",
    # 2026-11-10 PR #4 首审轮补齐 4.2.0 线显示名：270349-270351 = CDN 线名
    # HEAD 探测（Range 0-0 全线唯一命中）；270352 = 本地归档件名（var/cdn/
    # 270352/WeChat-4.2.0.16-270352.dmg）；270353 = 下载实测（dmg sha256
    # e47d5e1c…，Info.plist CFBundleVersion=270353/ShortVersion=4.2.0）
    "270353": "4.2.0.17", "270352": "4.2.0.16", "270351": "4.2.0.15",
    "270350": "4.2.0.14", "270349": "4.2.0.13",
    # 2026-11-14 PR #5 首审轮：CDN 线名 HEAD 探测唯一命中（.49-.53；.48/
    # .52 缺口=官方未发布段，zsbai 收 .52 时挂载判构建为准）
    "270385": "4.2.0.49", "270386": "4.2.0.50", "270387": "4.2.0.51",
    "270389": "4.2.0.53",
    # 2026-11-18 143 轮：CDN 归档文件名 + zsbai release 双源一致
    "270390": "4.2.0.54",
    # 2026-12-02 145 轮：4.2.1 线 day-0——zsbai tag（4.2.1.9/4.2.1.12）↔
    # CDN 归档文件名双源一致（xWeChatMac_universal_4.2.1.9_270601 /
    # _4.2.1.12_270604，sha256 与 zsbai API digest 恒等）
    "270601": "4.2.1.9", "270604": "4.2.1.12",
    # 2026-12-07 149 轮：270605=4.2.1.13（148 轮 CDN 直链 day-0 入目时漏了
    # 显示名映射——矩阵首行版本列一直显示 "?"）
    "270605": "4.2.1.13",
    # 2026-12-14 150 轮：4.2.1 线放量批（CDN 归档直链点分名双源一致；
    # 空档 270646-687 探测全 404）
    "270641": "4.2.1.49", "270642": "4.2.1.50", "270643": "4.2.1.51",
    "270644": "4.2.1.52", "270645": "4.2.1.53",
    "270688": "4.2.1.96", "270689": "4.2.1.97", "270690": "4.2.1.98",
    # 2026-12-16 151 轮：CDN 归档直链文件名（xWeChatMac_universal_
    # 4.2.1.99_270691，挂载 Info.plist CFBundleVersion 同值互证）
    "270691": "4.2.1.99",
    "269365": "4.1.12.53", "269364": "4.1.12.52", "269363": "4.1.12.51",
    "269362": "4.1.12.50", "269336": "4.1.12.24", "42530": "4.1.12.22",
    "41754": "4.1.11.54", "38959": "4.1.9.58", "39917": "4.1.10.53",
    "29123": "4.0.3.93", "34888": "4.1.7.57",
    # 2026-10-30 3.x 派生轮（83 轮）：zsbai 15 tag + Rodert 归档 3.8.10.17
    "23440": "3.5.5", "24160": "3.6.0", "24205": "3.6.1", "24456": "3.6.2",
    "25067": "3.7.0", "25668": "3.7.1", "26239": "3.8.0", "26638": "3.8.1",
    "27289": "3.8.2", "27725": "3.8.4", "27885": "3.8.5", "28076": "3.8.6",
    "28245": "3.8.7", "28486": "3.8.8.18", "28564": "3.8.9.17",
    "28632": "3.8.10.17",
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", default=os.path.join(ROOT, "config.json"))
    ap.add_argument("--output", default=os.path.join(ROOT, "docs", "COMPATIBILITY.md"))
    args = ap.parse_args()

    catalog = json.load(open(args.config))
    rows = []
    for v in catalog:
        build = v["version"]
        targets = defaultdict(set)          # identifier -> {arch}
        quarantined = set()                 # (identifier, arch) 缺 expected
        for t in v["targets"]:
            for e in t["entries"]:
                targets[t["identifier"]].add(e["arch"])
                if not e.get("expected"):
                    quarantined.add((t["identifier"], e["arch"]))

        def mark(ident):
            archs = targets.get(ident, set())
            if not archs:
                return "—"
            cell = "/".join(sorted(archs, reverse=True))
            if (ident, "x86_64") in quarantined or (ident, "arm64") in quarantined:
                cell += " ⚠︎"        # 有条目缺溯源字节（隔离区）
            return cell

        display = v.get("_display") or KNOWN_DISPLAY.get(build, "")
        note = v.get("note", "")
        rows.append((int(build) if build.isdigit() else 0, build, display, mark("revoke"),
                     mark("revoke-keeptip"), mark("revoke-keeptip2"), mark("update"),
                     mark("multiInstance"), note))

    rows.sort(reverse=True)
    out = ["# 版本兼容矩阵", "",
           "> 由 `tools/gen_matrix.py` 从 config.json 自动生成，请勿手改。",
           "> `arm64/x86_64` = 该架构有条目；`⚠︎` = 条目缺 expected 溯源字节（默认隔离，需补验后放行）。",
           "", "| 构建号 | 微信版本 | 防撤回(silent) | keeptip | keeptip2 | 屏蔽更新 | 多开 | 备注 |",
           "|---|---|---|---|---|---|---|---|"]
    for _, build, display, revoke, keeptip, keeptip2, update, multi, note in rows:
        out.append(f"| {build} | {display or '?'} | {revoke} | {keeptip} | {keeptip2} | {update} | {multi} | {note} |")
    out += ["", f"共 {len(rows)} 个构建号。未知构建号可用 `wxkeep locate` / patch 时的 auto-locate 自动适配（配方签名代不变时）。"]

    os.makedirs(os.path.dirname(args.output), exist_ok=True)
    open(args.output, "w").write("\n".join(out) + "\n")
    print(f"{args.output}: {len(rows)} builds")


if __name__ == "__main__":
    main()
