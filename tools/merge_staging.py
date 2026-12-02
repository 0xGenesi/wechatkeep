#!/usr/bin/env python3
"""
merge_staging.py — var/staging/<build>.json 合入 config.json。

语义与 Config.load 的本地合并一致（⑫ 轮 catalog 晋升同款）：
  - 目录既有条目优先：同 (identifier, binary, arch, addr) 不覆盖
  - 新 target / 新条目追加；staging 的 version entry 不存在则新建
  - 隔离回填（backfill 列表）对目录条目就地补 expected（值 = CDN 原版实读）
  - 写前备份 config.json；写后报告增量统计

用法: python3 tools/merge_staging.py [--staging-dir var/staging] [--dry-run]
"""
import argparse
import glob
import json
import os
import shutil
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def merge(cfg, report):
    added = backfilled = new_versions = 0
    for path in sorted(glob.glob(
            os.path.join(args.staging_dir, "*.json"))):
        name = os.path.basename(path)
        # 145 轮 P3：坏 staging 文件此前毁掉整次合并（json.load 裸抛）——
        # 单文件隔离 + 汇总（fetch_zsbai_full.py:313 故障隔离同款范式）。
        try:
            st = json.load(open(path))
        except (OSError, ValueError) as e:
            print(f"  ⚠ 跳过坏 staging 文件 {name}: {e}")
            continue
        if "build" not in st:
            # 单 target 文件（<build>.<family>.<arch>.json，locate_*/几何派生
            # 的裸 target 对象）→ 包装成整建形态；其余点号文件 = 验证分组，跳过
            if not ("identifier" in st and "entries" in st
                    and name.split(".")[0].isdigit()):
                continue
            st = {"build": name.split(".")[0], "targets": [st]}
        build = st["build"]
        v = next((x for x in cfg if x["version"] == build), None)
        if v is None:
            v = {"version": build, "targets": []}
            cfg.append(v)
            new_versions += 1
        for t in st["targets"]:
            ct = next((x for x in v["targets"]
                       if x["identifier"] == t["identifier"]
                       and (x.get("binary") or "") == (t.get("binary") or "")), None)
            if ct is None:
                nt = {"identifier": t["identifier"],
                      "binary": t.get("binary", "Contents/Resources/wechat.dylib"),
                      "entries": t["entries"]}
                v["targets"].append(nt)
                added += len(t["entries"])
                continue
            have = {(e["arch"], e.get("addr")) for e in ct["entries"]}
            for e in t["entries"]:
                if (e["arch"], e.get("addr")) not in have:
                    ct["entries"].append(e)
                    added += 1
        for b in st.get("backfill", []):
            if "expected" not in b:
                continue
            for ct in v["targets"]:
                if ct["identifier"] != b["identifier"]:
                    continue
                for e in ct["entries"]:
                    if (e["arch"] == b["arch"] and e.get("addr") == b["addr"]
                            and not e.get("expected")):
                        e["expected"] = b["expected"]
                        backfilled += 1
    return added, backfilled, new_versions


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--staging-dir", default=os.path.join(ROOT, "var/staging"))
    ap.add_argument("--config", default=os.path.join(ROOT, "config.json"))
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    cfg = json.load(open(args.config))
    added, backfilled, new_versions = merge(cfg, args)
    print(f"新增条目 {added}，隔离回填 {backfilled}，新构建号 {new_versions}")
    if args.dry_run:
        print("dry-run: 不写回")
        raise SystemExit(0)
    # 目录惯例：构建号数值降序
    cfg.sort(key=lambda v: int(v["version"]) if v["version"].isdigit() else 0,
             reverse=True)
    bak = args.config + ".bak." + time.strftime("%Y%m%d%H%M%S")
    shutil.copy(args.config, bak)
    # 备份轮换 keep=3（111 轮：与 Backup.swift / locate --append 同款——
    # 此前无轮换，仓库根目录已堆积 7 份 .bak.*）
    baks = sorted(glob.glob(args.config + ".bak.*"))
    for old in baks[:-3]:
        os.remove(old)
    # 145 轮 P2：SSOT 数据文件走原子写（tempfile+os.replace，与 Swift 侧
    # SafeWrite 同款纪律）——磁盘满/进程被杀留下的半截 config.json 此前
    # 会连 manifest 门一起烂（半截哈希必失配）。
    tmp = args.config + ".tmp.merge"
    with open(tmp, "w") as f:
        json.dump(cfg, f, indent=1, ensure_ascii=False)
    os.replace(tmp, args.config)
    print(f"已写回 {args.config}（备份 {os.path.basename(bak)}；原子写）")
    # MAINTAINING.md 正序要求固化进脚本：改 config 后必须重签清单，
    # 否则 Ed25519 门拒载随包数据（145 轮 watcher-merge 忘签事故同款）。
    print("下一步：python3 tools/sign_manifest_openssl.py --key keys/release.key 重签清单")
