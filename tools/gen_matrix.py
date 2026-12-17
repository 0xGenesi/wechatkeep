#!/usr/bin/env python3
"""
gen_matrix.py — 从 config.json 自动生成版本兼容矩阵（docs/COMPATIBILITY.md）。

用法: python3 tools/gen_matrix.py [--config config.json] [--output docs/COMPATIBILITY.md]

152 轮 P1-1：构建号→显示名映射已收敛到 tools/version_map.json 单源
（此前本文件的 KNOWN_DISPLAY 与 arm64-verify.yml case map 三源漂移，
矩阵 46/141 行 "?"；catalog 全覆盖由 L18 INV8 + version_map --check 锁）。
"""
import argparse
import json
import os
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# 已知构建号 → 展示版本：SSOT 在 tools/version_map.json（152 轮 P1-1）。
# 本处只做加载；null 值 = 无确证显示名（矩阵显示 ?）。
def _load_known_display():
    with open(os.path.join(HERE, "version_map.json"), encoding="utf-8") as f:
        return json.load(f)["map"]


KNOWN_DISPLAY = _load_known_display()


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
    # 153 轮 lane④ F-22：auto-PR 链产物原子写（直写被杀=半截 COMPATIBILITY
    # 进提交）。
    tmp = args.output + ".tmp"
    with open(tmp, "w") as f:
        f.write("\n".join(out) + "\n")
    os.replace(tmp, args.output)
    print(f"{args.output}: {len(rows)} builds")


if __name__ == "__main__":
    main()
