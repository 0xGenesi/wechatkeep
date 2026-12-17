#!/usr/bin/env python3
"""verify_family_invariants.py — L18 目录自洽审计（V7-DEPTH D22/R22，134 轮）。

语料级不变量学派（Daikon / BinDiff 家族审计脉络）：day-0 派生依赖的
「家族同构」断言此前活在 ROADMAP 散文里——数据被机械改动（watcher
auto-PR / 键序重排事故类威胁）时无人守卫。本工具把它们变成对整个
config.json 常态机检的不变量：

  INV1 变体配对：有 revoke-keeptip 的构建必有 revoke；
  INV2 共享 VA 归一化耦合：revoke ∩ revoke-keeptip 共享位点上，
      revoke.asm 与 revoke pristine（expected[0]）都必须 ∈ keeptip.expected
      （172/172 实测零破例——变体互斥+归一化的结构前提）；
  INV3 restore 可达白名单：三域（revoke/keeptip/update）内不可还原条目
      仅允许出现在 28 个已定案构建（133 续㊃ 永久缺口）；
  INV4 重复 identifier 白名单：同构建同 identifier 多 target 仅限
      per-binary 拆分先例（8 构建）——undo 臂 first-only 语义的已知边界；
  INV5 家族指纹表：每构建的 (identifier, arch, asm 多重集) 指纹必须落在
      固化表内且计数吻合——新指纹（新派生轮）须显式登记后入表，
      计数缩水（条目丢失）即红；
  INV6 target 内 (arch, addr) 唯一（重叠写入运行时另有 Patcher 门，
      config 级先拒）。

用法: python3 tools/verify_family_invariants.py [--config config.json]
判定: "L18 PASS builds=123 fingerprints=23 exceptions=whitelisted" /
      FAIL + 逐项明细（evidence-ledger L18 族判定行）。
"""
import argparse
import collections
import json
import os
import sys
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)

# 133 续㊃ 永久缺口定案：quarantined 条目（无归档可回填 expected）的
# 28 构建——三域内不可还原条目仅此白名单合法。
QUARANTINED_BUILDS = {
    "269341", "269340", "269338", "269337", "269335", "269111", "269110",
    "269079", "269077", "268851", "268850", "268831", "268602", "268596",
    "268575", "37342", "37331", "37303", "37293", "36677", "36603", "36559",
    "34817", "34371", "32288", "32281", "31960", "31927",
}

# INV7（152 轮 lane3 P2-2）：跨 identifier 同址的变体耦合族——这些对在
# variant 互斥 + 归一化耦合（INV2）下运行期单写，同址合法。族外同址一律
# 要求白名单（Patcher overlap 门是 per-identifier 的，计划期互相不可见）。
INV7_VARIANT_FAMILY = {"revoke", "revoke-keeptip", "revoke-keeptip2"}
INV7_WHITELIST = {
    # 3.x 早期 update 域（32288/32281）：automaticallyDownloadsUpdates 与
    # canCheckForUpdate 同址 1001f59e0（同 asm、同 quarantine 态）——现值
    # 幂等无害；merge 事故若造出新分歧（last-writer-wins 形态）由此门拦。
    ("32288", "", "arm64", "1001f59e0"),
    ("32281", "", "arm64", "1001f59e0"),
}


# INV4（152 轮 lane3 P2-1 形态升级）：同构建同 identifier 多 target 不再
# 用静态构建白名单——改按形态判定，两形合法：
#   ① per-binary 拆分：不同 binary 各一套位点（37335 revoke 先例：
#      Resources/Frameworks 双 dylib——旧注释误把 269363 系归入此类）；
#   ② 同 binary 纯重复：entries payload 逐字节全等（269363 系 ×5——历史
#      merge 事故产物，引擎幂等无害；旧白名单的「拆分」语义为误诊凝固，
#      本门使「意外重复」与「合法重复」重新可分）。
# 同 binary 且 payload 有差 = 意外重复（真伤，一律红）。


EXPECTED_TOTALS = {"builds": 144, "entries": 2479}   # 153 轮：270692 (4.2.1.100) + 4.2.2 线 270851/270852 day-0 ×23×3 入目（141/2410 → +3/+69）

# 家族指纹表（134 轮实测固化；新派生轮 = 登记新指纹行 + 注出处）。
EXPECTED_FINGERPRINTS = {
    "automaticallyDownloadsUpdates|arm64|00008052C0035FD6x1;canCheckForUpdate|arm64|00008052C0035FD6x1;checkForUpdates|arm64|00008052C0035FD6x1;enableAutoUpdate|arm64|00008052C0035FD6x1;multiInstance|arm64|20008052C0035FD6x1;revoke|arm64|00008052C0035FD6x1;startBackgroundUpdatesCheck|arm64|00008052C0035FD6x1;startUpdater|arm64|00008052C0035FD6x1": 3,
    "multiInstance|arm64|20008052C0035FD6x1;revoke|arm64|00008052C0035FD6x1": 2,
    "multiInstance|arm64|20008052C0035FD6x1;revoke|arm64|00008052C0035FD6x1;revoke|x86_64|31C0C3909090909090x1;revoke-keeptip|arm64|40100034x1,7FE600F9x1,F44FBEA9FD7B01A9x1;revoke-keeptip|x86_64|4831C06690488983C8010000x1,4889C2x1,554889E553504889FBx1;revoke-keeptip2|x86_64|4831C090909090x1,4889C2x1,48C7C001000000C3x1,554889E553504889FBx1,9090909090x7,E812DC7D01x1;update|arm64|00008052C0035FD6x1;update|x86_64|31C0C3x1": 1,
    "multiInstance|x86_64|909090909090x1;revoke|arm64|7F000014x1;revoke|x86_64|B801000000C3x1;revoke-keeptip|arm64|7FB600F9x1,E00F0034x1": 2,
    "multiInstance|x86_64|909090909090x1;revoke|arm64|7F000014x1;revoke|x86_64|B801000000C3x1;revoke-keeptip|arm64|7FB600F9x1,E00F0034x1;update|arm64|00008052C0035FD6x2,C0035FD6x6": 3,
    "multiInstance|x86_64|909090909090x1;revoke|arm64|7F000014x1;revoke|x86_64|B801000000C3x1;revoke-keeptip|arm64|7FB600F9x1,E00F0034x1;update|arm64|00008052C0035FD6x2,C0035FD6x7": 5,
    "multiInstance|x86_64|909090909090x1;revoke|arm64|82000014x1;revoke|x86_64|30C0x1,31C0C3909090909090x1,B801000000C3x1;revoke-keeptip|arm64|40100034x1,7FE600F9x1;revoke-keeptip|x86_64|4831C06690488983C8010000x1,554889E553504889FBx1;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 5,
    "multiInstance|x86_64|909090909090x1;revoke|arm64|82000014x1;revoke|x86_64|B801000000C3x1;revoke-keeptip|arm64|40100034x1,7FCE00F9x1;update|arm64|00008052C0035FD6x2,C0035FD6x6": 3,
    "multiInstance|x86_64|909090909090x1;revoke|x86_64|31C0C3909090909090x1,B801000000C3x1;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 1,
    "multiInstance|x86_64|909090909090x1;revoke|x86_64|B801000000C3x1": 9,
    "multiInstance|x86_64|B801000000C3x1;revoke|x86_64|31C0909090x1": 1,
    "revoke|arm64|00008052C0035FD6x1;revoke|x86_64|31C0C3909090909090x1": 3,
    "revoke|arm64|7F000014x1": 1,
    "revoke|arm64|7F000014x1;revoke-keeptip|arm64|7FB600F9x1,E00F0034x1": 1,
    "revoke|arm64|7F000014x1;revoke-keeptip|arm64|7FB600F9x1,E00F0034x1;update|arm64|00008052C0035FD6x2,C0035FD6x7": 4,
    "revoke|arm64|7F000014x1;revoke|x86_64|31C0C3909090909090x1;revoke-keeptip|arm64|7FB600F9x5,E00F0034x5;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 3,
    "revoke|arm64|82000014x1;revoke-keeptip|arm64|40100034x1,7FCE00F9x1;update|arm64|00008052C0035FD6x2,C0035FD6x6": 3,
    # 143 轮：270390（4.2.0.54）入该家族（gen4 变代=地址偏移不同、asm
    # 多重集全同；guard 30C0 在位——4.2.0 线全五构建+270390 同构）50→51
    "revoke|arm64|82000014x1;revoke|x86_64|30C0x1,31C0C3909090909090x1;revoke-keeptip|arm64|40100034x1,7FE600F9x1;revoke-keeptip|x86_64|4831C06690488983C8010000x1,554889E553504889FBx1;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 51,
    "revoke|arm64|82000014x1;revoke|x86_64|30C0x1,31C0C3909090909090x1;revoke-keeptip|arm64|40100034x1,7FE600F9x1;revoke-keeptip|x86_64|4831C06690488983C8010000x1,554889E553504889FBx1;update|x86_64|31C0C3x2,C3x6": 2,
    "revoke|arm64|82000014x1;revoke|x86_64|31C0C3909090909090x1;revoke-keeptip|arm64|40100034x5,7FCE00F9x5;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 4,
    "revoke|arm64|C0035FD6x1;revoke|x86_64|C3x1;revoke-keeptip|arm64|C0035FD6x1;revoke-keeptip|x86_64|C3x1;update|arm64|C0035FD6x2;update|x86_64|C3x2": 8,
    "revoke|arm64|C0035FD6x1;revoke|x86_64|C3x1;revoke-keeptip|arm64|C0035FD6x1;revoke-keeptip|x86_64|C3x1;update|arm64|C0035FD6x3;update|x86_64|C3x3": 8,
    "revoke|x86_64|31C0C3909090909090x1;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 1,
    # 270353（watcher auto-locate PR #4 首审轮，2026-11-10）：revoke-only 两行
    # = gen3 几何未变代的又一实例；首例无 keeptip/update/multiInstance 伴行
    # 的「纯 revoke 双架构」指纹。出处：CDN xWeChatMac_universal_4.2.0.17_
    # 270353.dmg（sha256 e47d5e1c…），fat wechat.dylib d61eab4f…，expected
    # 字节本地独立复核（arm64@4E7D404=40100034 / x64@516E9F0=
    # 554889E553504889FB，wxkeep locate 本机重跑同址同值）。
    # 139 轮：五新构建（270353/270385-389）补 keeptip+update 域 → 组合指纹
    # ×5（revoke 双侧 + keeptip 双侧归一/置零/存储清零 + update 16 点；
    # 五构建 asm 多重集全同——仅地址与 270389 的 gen4 变代偏移不同）
    "revoke|arm64|82000014x1;revoke|x86_64|31C0C3909090909090x1;revoke-keeptip|arm64|40100034x1,7FE600F9x1;revoke-keeptip|x86_64|4831C06690488983C8010000x1,554889E553504889FBx1;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 5,
    # 2026-12-02 145 轮：4.2.1 线 day-0（270601/270604 同指纹）——gen5 变代
    #（arm64 翻转 33000014 + 守卫 cbz 60060034/store 7FE600F9）+ x64 叶子序言
    #（revoke expected 实读 0FB607A8…，keeptip normalize 覆盖双变体）+ 短跳
    # 守卫 30C0（4.2.1 新形）+ update 双架构 16 点。
    # 2026-12-03 148 轮：270605（4.2.1.13）入同指纹——全 23 条与 270604 同址
    # 同字节（CDN 独立派生与 watcher CI 双源互证），计数 2→3。
    # 2026-12-14 150 轮：4.2.1 放量批 270641-645/270688/689/690 八构建入同
    # 指纹（每构建独立派生+本机切片三重核对，计数 3→11；zengtianli 三构建
    # AGPL config 逐字互证 gen5 五元组一致）。
    # 2026-12-16 151 轮：270691 (4.2.1.99) day-0 入同指纹（本机 pristine
    # 切片独立派生全 23 条 + verify_staging 引擎往返 6 组 PASS +
    # verify_derivations 5/5，计数 11→12）。
    # 2026-12-17 153 轮：270692 (4.2.1.100) + 4.2.2 线 270851/270852 三构建
    # day-0 入同指纹（gen5 几何跨营销线恒等：4.2.2 二进制 +15MB 但
    # revoke/keeptip/update 三面 asm 多重集逐字同代；verify_staging
    # 6/6 ×3 构建，计数 12→15）。
    "revoke|arm64|33000014x1;revoke|x86_64|30C0x1,31C0C3909090909090x1;revoke-keeptip|arm64|60060034x1,7FE600F9x1;revoke-keeptip|x86_64|0FB607A801740D4883x1,4831C06690488983C8010000x1;update|arm64|00008052C0035FD6x2,C0035FD6x6;update|x86_64|31C0C3x2,C3x6": 15,
}


def fingerprint(version_entry):
    per = collections.defaultdict(collections.Counter)
    for t in version_entry["targets"]:
        for e in t["entries"]:
            per[(t["identifier"], e.get("arch"))][e.get("asm", "")] += 1
    return ";".join(f"{i}|{a}|{','.join(f'{x}x{c}' for x, c in sorted(cnt.items()))}"
                    for (i, a), cnt in sorted(per.items()))


def entry_unrestorable(e):
    exp = e.get("expected")
    if not exp:
        return True
    exps = exp if isinstance(exp, list) else [exp]
    asm = e.get("asm", "")
    if asm in exps:
        return False
    first = exps[0]
    n = len(asm) // 2
    if not isinstance(first, str) or len(first) % 2:
        return True
    return any(first[i] == "?" or first[i + 1] == "?"
               for i in range(0, min(len(first), n * 2), 2))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", default=os.path.join(ROOT, "config.json"))
    ap.add_argument("--log-dir", default=os.path.join(ROOT, "var", "logs"))
    args = ap.parse_args()

    catalog = json.load(open(args.config))
    versions = catalog if isinstance(catalog, list) else catalog.get("versions", catalog)

    problems = []
    seen_fp = collections.Counter()

    for v in versions:
        build = v.get("version", "?")
        tmap = collections.defaultdict(list)
        for t in v["targets"]:
            tmap[t["identifier"]].append(t)

        # INV1 变体配对
        if tmap.get("revoke-keeptip") and not tmap.get("revoke"):
            problems.append(f"INV1 {build}: 有 revoke-keeptip 无 revoke")

        # INV2 共享 VA 归一化耦合
        ridx = {(e.get("arch"), e["addr"]): e
                for ts in tmap.get("revoke", []) for e in ts["entries"]}
        for e in [e for ts in tmap.get("revoke-keeptip", []) for e in ts["entries"]]:
            k = (e.get("arch"), e["addr"])
            if k in ridx:
                r = ridx[k]
                exp = e.get("expected")
                exps = exp if isinstance(exp, list) else ([exp] if exp else [])
                rexp = r.get("expected")
                rpristine = (rexp[0] if isinstance(rexp, list) else rexp) if rexp else None
                if r.get("asm") not in exps or (rpristine and rpristine not in exps):
                    problems.append(f"INV2 {build} {k}: keeptip.expected 未覆盖 "
                                    f"revoke.asm={r.get('asm')} / pristine={rpristine}")

        # INV3 三域 restore 可达白名单
        if build not in QUARANTINED_BUILDS:
            for tid in ("revoke", "revoke-keeptip", "update"):
                for e in [e for ts in tmap.get(tid, []) for e in ts["entries"]]:
                    if entry_unrestorable(e):
                        problems.append(f"INV3 {build} {tid}@{e['addr']}: 不可还原条目"
                                        f"不在 133 续㊃ 白名单")

        # INV4 重复 identifier（152 轮形态升级，见顶部注释）：两形合法
        # ——①per-binary 拆分 ②同 binary 纯重复（payload 全等）。
        idents = collections.defaultdict(list)
        for t in v["targets"]:
            idents[t["identifier"]].append(t)
        for ident, ts in idents.items():
            if len(ts) < 2:
                continue
            by_bin = collections.defaultdict(list)
            for t in ts:
                by_bin[t.get("binary", "")].append(t)
            for binary, bts in by_bin.items():
                if len(bts) < 2:
                    continue   # 单 target 的 binary 归 ①
                payloads = {json.dumps(t["entries"], sort_keys=True) for t in bts}
                if len(payloads) > 1:
                    problems.append(
                        f"INV4 {build} {ident}: 同 binary {binary or '<空>'} 的 "
                        f"{len(bts)} 个 target payload 有差（意外重复，非拆分/纯重复）")

        # INV6 target 内 (arch, addr) 唯一
        for t in v["targets"]:
            keys = collections.Counter((e.get("arch"), e["addr"]) for e in t["entries"])
            for k, c in keys.items():
                if c > 1:
                    problems.append(f"INV6 {build} {t['identifier']}: {k} ×{c} 重叠")

        # INV7 跨 identifier 同址（152 轮 lane3 P2-2）：同构建同 binary 同
        # (arch,addr) 落在变体耦合族之外 ≥2 个 identifier 下 = 计划期互相
        # 不可见的重叠双写面（Patcher overlap 门 per-identifier）。白名单
        # 外即红。
        xidx = collections.defaultdict(set)
        for t in v["targets"]:
            for e in t["entries"]:
                xidx[(t.get("binary", ""), e.get("arch"), e["addr"])].add(t["identifier"])
        for k, idents_set in xidx.items():
            if len(idents_set) < 2:
                continue
            if idents_set <= INV7_VARIANT_FAMILY:
                continue
            if (str(build), k[0], k[1], k[2]) in INV7_WHITELIST:
                continue
            problems.append(
                f"INV7 {build} {k[1]}@{k[2]} (binary={k[0] or '<空>'}): 跨 identifier "
                f"同址 {'+'.join(sorted(idents_set))} 不在变体族/白名单")

        seen_fp[fingerprint(v)] += 1

    # INV5 指纹表
    for fp_key, count in seen_fp.items():
        if fp_key not in EXPECTED_FINGERPRINTS:
            problems.append(f"INV5 新指纹未登记（新派生轮须显式入表+出处）: "
                            f"{fp_key[:120]}…")
    for fp_key, want in EXPECTED_FINGERPRINTS.items():
        got = seen_fp.get(fp_key, 0)
        if got != want:
            problems.append(f"INV5 指纹计数漂移: 期望 {want} 实测 {got} —— {fp_key[:100]}…")

    # 总量 tripwire
    if len(versions) != EXPECTED_TOTALS["builds"]:
        problems.append(f"总量漂移: builds {len(versions)} ≠ {EXPECTED_TOTALS['builds']}")
    total_entries = sum(len(t["entries"]) for v in versions for t in v["targets"])
    if total_entries != EXPECTED_TOTALS["entries"]:
        problems.append(f"总量漂移: entries {total_entries} ≠ {EXPECTED_TOTALS['entries']}")

    # INV8 版本映射全覆盖（152 轮 lane3 P1-1）：catalog 每个构建必须在
    # tools/version_map.json（SSOT）有键——值可为 null（无确证显示名，
    # 矩阵诚实 ?）；gen_matrix 与 arm64-verify 工作流同读此表，缺键 =
    # COMPATIBILITY 出 "?" 或 acceptance dispatch exit 1。反向（陈旧键）
    # 也在 version_map.py --check 报，此处只查正向全覆盖。
    try:
        with open(os.path.join(ROOT, "tools", "version_map.json"), encoding="utf-8") as f:
            vmap = set(json.load(f)["map"])
        for v in versions:
            if str(v.get("version")) not in vmap:
                problems.append(f"INV8 {v.get('version')}: 构建号不在 version_map.json"
                                "（补条目；无确证显示名填 null）")
    except (OSError, ValueError, KeyError) as exc:
        problems.append(f"INV8 version_map.json 不可读/形态坏: {exc}")

    os.makedirs(args.log_dir, exist_ok=True)
    ts = datetime.now().strftime("%Y%m%d-%H%M%S")
    log_path = os.path.join(args.log_dir, f"family-invariants-{ts}.txt")
    with open(log_path, "w") as log:
        for p in problems:
            log.write(p + "\n")
        verdict = "L18 FAIL" if problems else "L18 PASS"
        line = (f"{verdict} builds={len(versions)} fingerprints={len(seen_fp)} "
                f"quarantined_whitelist={len(QUARANTINED_BUILDS)} "
                f"inv7_whitelist={len(INV7_WHITELIST)} entries={total_entries}")
        log.write(line + "\n")
    print(line)
    print(f"台账: {log_path}")
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
