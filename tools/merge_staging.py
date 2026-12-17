#!/usr/bin/env python3
"""
merge_staging.py — var/staging/<build>.json 合入 config.json。

语义与 Config.load 的本地合并一致（⑫ 轮 catalog 晋升同款）：
  - 目录既有条目优先：同 (identifier, binary, arch, addr) 不覆盖
  - 新 target / 新条目追加；staging 的 version entry 不存在则新建
  - 隔离回填（backfill 列表）对目录条目就地补 expected（值 = CDN 原版实读）
  - 写前备份 config.json；写后报告增量统计

146 轮 T-04：坏 staging 文件（缺 targets 键等结构病）单文件隔离 + 末尾汇总，
不再让 KeyError 杀整轮。146 轮 T-05：staging 输入带新鲜度隔离（mtime 超阈值
拒绝，--force 豁免）与同址冲突门（同 build/arch/addr 但 asm/expected 不一致
即整体报错拒写）——145 轮「同址静默跳过不比对」事故的工具层封堵。

用法: python3 tools/merge_staging.py [--staging-dir var/staging] [--dry-run] [--force]
"""
import argparse
import copy
import glob
import json
import os
import shutil
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import machutil  # noqa: E402

# 146 轮 T-05：staging 输入新鲜度阈值——超过即视为陈留（忘记轮转清理的
# 旧批次），拒绝并入。--force 显式豁免。
STALE_DAYS = 7


def _addr_key(e):
    """addr 去重/回填匹配键（149 轮 lane3 P2）：小写归一——目录早期派生
    形态含大写 addr，派生链产物恒小写；None（recipe 条目）原样返回。"""
    a = e.get("addr")
    return a.lower() if a else a


def _expected_set(x):
    """expected 归一为集合（152 轮 lane1 P2-2）：string 形（locate_x64_revoke
    旧写入/目录早期条目）按单元素集参与交集——否则「字符集 vs 字符串集」
    恒不相交 = 形伪冲突把同字节合并永久卡死（T-05 门被形劫持），反向
    string×string 时字符集碰巧相交会漏报真字节分歧。"""
    if x is None:
        return None
    if isinstance(x, str):
        return {x}
    return set(x)


def entry_conflicts(cur, new):
    """同址条目是否实质冲突（146 轮 T-05）。
    asm 双方在场且不同 → 冲突；expected 双方在场且零交集 → 冲突
    （expected 是多变体白名单，含通配形态——交集判兼容，宁误报不漏报）。
    一方缺字段不判冲突（隔离回填/增量形态，属既有「目录优先」语义）。"""
    ca, na = cur.get("asm"), new.get("asm")
    if ca is not None and na is not None and ca != na:
        return True
    ce, ne = cur.get("expected"), new.get("expected")
    if ce and ne and not (_expected_set(ce) & _expected_set(ne)):
        return True
    return False


def merge(cfg, staging_dir, force=False):
    """→ (added, backfilled, new_versions, skipped_files, stale_files, conflicts)。
    146 轮 T-17：staging_dir/force 参数化（此前读全局 args）。
    146 轮 T-04：逐文件独立 try/except——坏文件 stderr 报告跳过并计数。"""
    added = backfilled = new_versions = 0
    skipped = stale = 0
    conflicts = []
    now = time.time()
    for path in sorted(glob.glob(os.path.join(staging_dir, "*.json"))):
        name = os.path.basename(path)
        # 146 轮 T-05：merge 前对每个输入报 mtime 年龄；超阈值拒绝并入
        # （--force 豁免或轮转清理 var/staging）。148 轮复核（P3）：getmtime
        # 移入隔离区——glob 与 stat 之间文件被删/断链时 OSError 此前裸杀整轮
        # （恰是 T-04 隔离要防的失败类）。
        try:
            age_days = (now - os.path.getmtime(path)) / 86400
        except OSError as e:
            print(f"  ⚠ 跳过不可 stat 的 staging 文件 {name}: {e}")
            skipped += 1
            continue
        print(f"  staging {name}: mtime 年龄 {age_days:.1f} 天")
        if age_days > STALE_DAYS and not force:
            print(f"  ⚠ 陈旧 staging 隔离：{name} 超过 {STALE_DAYS} 天——跳过"
                  f"（--force 豁免，或轮转清理 {staging_dir}）")
            stale += 1
            continue
        # 151 轮 P2（lane2）：逐文件事务化——此前 append 类变更（版本容器/
        # target/条目/回填）就地落 cfg，文件中后段结构病抛错被隔离后该文件
        # 计「跳过」，但**前半段已并入的变更留在 cfg 里照常写盘**：「跳过 =
        # 未并入」的账面与 SSOT 实态分叉。现改为对版本容器深拷贝工作、整
        # 文件处理成功才提交（新容器仅在成功后 append），异常分支零残留。
        try:
            st = json.load(open(path))
            if "build" not in st:
                # 单 target 文件（<build>.<family>.<arch>.json，locate_*/几何派生
                # 的裸 target 对象）→ 包装成整建形态；其余点号文件 = 验证分组，跳过
                if not ("identifier" in st and "entries" in st
                        and name.split(".")[0].isdigit()):
                    continue
                st = {"build": name.split(".")[0], "targets": [st]}
            build = st["build"]
            # 146 轮 T-04：try 此前只包 json.load——缺 targets 键等结构病在
            # 下面 KeyError 杀整轮；现在整个逐文件处理都在隔离区内。
            targets = st["targets"]
            v_idx = next((i for i, x in enumerate(cfg) if x.get("version") == build), None)
            created_new = v_idx is None
            work = copy.deepcopy(cfg[v_idx]) if v_idx is not None else {"version": build, "targets": []}
            for t in targets:
                # 148 轮复核（P3）：匹配与写入用同一默认值——此前匹配按
                # `(binary or "")` 归一、追加写 `binary 默认 wechat.dylib`，
                # 无 binary 键的 staging target（derive 的 arm64-only keeptip
                # dict / 单 target 包装）永不匹配有 binary 的既有 target →
                # 同 identifier 双 target 追加（config.json 现存两种形态混有）。
                # 151 轮 lane2 P3 同源补：`(x.get("binary") or D)` 的 or 归一
                # 此前只用于目录侧，staging 侧 `t.get("binary", D)` 键在场值
                # null 时得 None——同 identifier 双 target 追加的潜伏态封死。
                t_binary = t.get("binary") or "Contents/Resources/wechat.dylib"
                ct = next((x for x in work["targets"]
                           if x["identifier"] == t["identifier"]
                           and (x.get("binary") or "Contents/Resources/wechat.dylib") == t_binary), None)
                if ct is None:
                    nt = {"identifier": t["identifier"],
                          "binary": t_binary,
                          "entries": t["entries"]}
                    work["targets"].append(nt)
                    added += len(t["entries"])
                    continue
                have = {}
                for e in ct["entries"]:
                    # 149 轮（lane3 P2）：addr 键小写归一——目录 50 条大写
                    # addr（269336/269631 等早期派生形态）× 派生链恒小写产物
                    # 同址异形时键不命中 → 绕过 T-05 冲突门直接追加双条目
                    #（该构建 overlappingEntries 恒拒，patch 永久打不上）；
                    # 下方 backfill 匹配同病 → 回填静默 0 条。对齐 Swift
                    # Config merge 的 D-3 修法。None（recipe 条目）原样作键。
                    have.setdefault((e["arch"], _addr_key(e)), e)
                for e in t["entries"]:
                    key = (e["arch"], _addr_key(e))
                    if key not in have:
                        ct["entries"].append(e)
                        added += 1
                    elif entry_conflicts(have[key], e):
                        # 146 轮 T-05：同址不再静默跳过——asm/expected 不同即
                        # 冲突登记（写盘前整体报错，145 轮事故根因封堵）。
                        cur = have[key]
                        conflicts.append(
                            f"{name} build={build} {t['identifier']} "
                            f"{e['arch']}@{e.get('addr')}: 目录 asm={cur.get('asm')}"
                            f"/expected={cur.get('expected')} vs staging asm={e.get('asm')}"
                            f"/expected={e.get('expected')}")
            for b in st.get("backfill", []):
                if "expected" not in b:
                    continue
                for ct in work["targets"]:
                    if ct["identifier"] != b["identifier"]:
                        continue
                    for e in ct["entries"]:
                        if (e["arch"] == b["arch"]
                                and _addr_key(e) == _addr_key(b)
                                and not e.get("expected")):
                            e["expected"] = b["expected"]
                            backfilled += 1
            # 整文件处理成功才提交（151 轮 lane2 P2：逐文件事务）
            if created_new:
                cfg.append(work)
                new_versions += 1
            else:
                cfg[v_idx] = work
        except (OSError, ValueError, KeyError, TypeError, IndexError) as e:
            # created_new 的新容器只会在成功路径 append——异常分支无需回滚。
            print(f"  ⚠ 跳过坏 staging 文件 {name}: "
                  f"{type(e).__name__}: {e}")
            skipped += 1
    return added, backfilled, new_versions, skipped, stale, conflicts


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--staging-dir", default=os.path.join(ROOT, "var/staging"))
    ap.add_argument("--config", default=os.path.join(ROOT, "config.json"))
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--force", action="store_true",
                    help="豁免陈旧 staging 隔离（>7 天仍并入；146 轮 T-05）")
    args = ap.parse_args()

    cfg = json.load(open(args.config))
    # 152 轮 lane1 P2-1：合并循环期间的陈旧快照门（同 backfill_expected）。
    cfg_mtime_ns = machutil.snapshot_mtime_ns(args.config)
    added, backfilled, new_versions, skipped, stale, conflicts = \
        merge(cfg, args.staging_dir, force=args.force)
    # 146 轮 T-04：末尾汇总（坏文件/陈旧隔离计数与新增统计同行可见）
    print(f"新增条目 {added}，隔离回填 {backfilled}，新构建号 {new_versions}"
          f"；坏文件跳过 {skipped}，陈旧隔离 {stale}")
    # 153 轮 lane④ F-21 记账（退出码在写盘后统一给）：坏文件跳过此前不进
    # 退出码——手动合并轮把整批派生静默归零 exit 0 也不自知。zsbai_*.json
    # （有 build 键无 targets）是已知常驻形态，会每轮入账 skip——staging
    # schema 单点缺登记（F-21 附注，登记项）；因此 skip>0 不阻断写盘，
    # 只在末尾给退出码 1（--dry-run 豁免），让操作者清点 staging 后重跑。
    if conflicts:
        # 146 轮 T-05：同址冲突必须报错而非静默跳过——数据面两套字节必然
        # 有一套是错的，人工裁决前拒绝写盘（--force 不豁免冲突，只豁免陈旧）。
        print(f"\n✗ {len(conflicts)} 条同址冲突（146 轮 T-05）：", file=sys.stderr)
        for c in conflicts:
            print(f"  ✗ {c}", file=sys.stderr)
        sys.exit("同址冲突——拒绝合并写盘（人工核对 staging 与目录哪套字节为真）")
    if args.dry_run:
        print("dry-run: 不写回")
        raise SystemExit(0)
    # 目录惯例：构建号数值降序
    cfg.sort(key=lambda v: int(v["version"]) if v["version"].isdigit() else 0,
             reverse=True)
    # 152 轮 lane1 P2-1：回写前陈旧基线门（备份之前——拒写不留新 bak）。
    machutil.stale_write_guard(args.config, cfg_mtime_ns)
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
    # 153 轮 lane④ F-21：skip 账面在写盘后给退出码（写盘保住、信号为红）。
    if skipped:
        sys.exit(1)
