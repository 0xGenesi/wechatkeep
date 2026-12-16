#!/usr/bin/env python3
"""
verify_staging.py — 对 var/staging/<build>.json 跑引擎级往返验证。

分组语义（对应真实引擎的变体选择，互斥条目不得混组——silent 的 revoke
与 keeptip 的归一化恢复型同址互写，混组会在幂等步互相打架）：
  revoke.x64         staging revoke target 的 x86_64 条目（含 guard）
  revoke-keeptip.x64 staging keeptip target 的 x86_64 条目
  update.x64         staging update target 的 x86_64 条目
  revoke.arm         staging arm64 revoke（配方派生）+ 目录既有 arm64 revoke
  revoke-keeptip.arm 目录既有 arm64 keeptip（对 CDN 原版字节的首验）
  update.arm         目录既有 arm64 update

每组以 BackfillRoundtripTests（WXKEEP_BACKFILL_DYLIB/JSON）驱动：
pristine 已知 → patch → 幂等 → restoreAsm 反演 → 字节级一致。
绝对路径强制（相对路径在测试进程 cwd 漂移时静默跳过——2026-09-19 实证）；
输出含 "skipped:" 即判失败（环境变量/文件缺失不得伪装成通过）。

用法: python3 tools/verify_staging.py --build 269627
"""
import argparse
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
TM_DYLIB = ("/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins"
            "/testing/libTestingMacros.dylib")


def run_group(name, dylib, entries):
    if not entries:
        return True, "（无条目，跳过组）"
    jf = dylib + "." + name + ".json"
    # 151 轮 P3（lane2）：句柄不关依赖 CPython 引用计数 flush——下方
    # open(jf).read() 在其它实现下会读到空/半截（harness 判红不假绿，
    # 但属脆性写法）。with 显式关闭。
    with open(jf, "w") as f:
        json.dump(entries, f)
    # macOS 27 + Swift 6.4 实测：连发 swift test 时 TestingMacros 宏插件发现
    # 间歇失败（"plugin for module 'TestingMacros' not found" → Build failed，
    # 输出里没有任何 ✘ 测试失败行）。这是构建层抖动不是条目问题——同一命令
    # 立即重跑即过。判据：无 ✘ 且报错文本含编译失败痕迹 → 最多重试 2 次。
    # 2026-10-17 实证：抖动可以连发 3 次耗尽 2 档重试（270133 首跑整组假红、
    # 立即重跑全过）。加到 4 档重试 + 重试间 2s 冷却，压掉连发宏插件失败窗口。
    for attempt in range(5):
        try:
            # 150 轮：TestingMacros 显式装载（对齐 make test 的楔死可靠解
            # ——macOS 27 CLT 插件发现间歇失效；本轮 8 构建批量首组即楔死
            # 40 分钟实证）。CI 插件发现正常，多余 -Xswiftc 无害。
            r = subprocess.run(
                ["swift", "test", "--filter", "BackfillRoundtrip",
                 "-Xswiftc", "-load-plugin-library", "-Xswiftc", TM_DYLIB],
                capture_output=True, text=True, cwd=ROOT, timeout=600, env=dict(
                    os.environ,
                    WXKEEP_BACKFILL_DYLIB=dylib,
                    WXKEEP_BACKFILL_JSON=open(jf).read()))
        except subprocess.TimeoutExpired:
            # 146 轮 T-14：600s 超时此前裸抛 TimeoutExpired 杀整轮（后续组
            # 全部不跑、无汇总）。按组语义转干净 FAIL 行，其余组继续。
            return False, "swift test 600s 超时（挂死/机器过载；146 轮 T-14 转干净报错）"
        out = r.stdout + r.stderr
        if "skipped:" in out:
            return False, "harness 静默跳过（环境变量/路径问题）"
        build_flake = ("✘" not in out and "skipped" not in out
                       and ("Build failed" in out or "could not be found for macro" in out))
        if build_flake and attempt < 4:
            print(f"    （构建层抖动，重试 {attempt + 1}/4）")
            time.sleep(2)
            continue
        break
    if "failed" in out or r.returncode != 0:
        return False, out[out.find("✘"):][:600] if "✘" in out else out[-600:]
    return True, ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", required=True)
    args = ap.parse_args()
    build = args.build
    # 146 轮 T-23：--build 无数字校验——build 拼进 var/staging|var/wxarm
    # 路径（../ 逃逸面）。正则门 ^[0-9]+$。
    import re
    if not re.fullmatch(r"[0-9]+", build):
        sys.exit(f"--build 须为纯数字构建号（得到 {build!r}）——"
                 "防路径逃逸（146 轮 T-23）")
    staging = os.path.join(ROOT, "var/staging", f"{build}.json")
    x64 = os.path.join(ROOT, "var/wxarm", f"{build}_x64.dylib")
    arm = os.path.join(ROOT, "var/wxarm", f"{build}_arm64.dylib")
    st = json.load(open(staging))

    cfg = json.load(open(os.path.join(ROOT, "config.json")))
    v = next((x for x in cfg if x["version"] == build), None)
    old = {t["identifier"]: [e for e in t["entries"] if e["arch"] == "arm64"]
           for t in (v["targets"] if v else [])}

    def stag(identifier, arch):
        for t in st["targets"]:
            if t["identifier"] == identifier:
                return [e for e in t["entries"] if e["arch"] == arch]
        return []

    def dedupe(entries):
        # 151 轮（lane2 复跑实证）：arm 组 = staging + 目录既有条目的并集，
        # 设计语义是「staging 缺的面由目录补」（对 CDN 原版的首验）；但
        # merge 后复跑同一构建时目录已含同批条目——同址双条目被引擎
        # overlappingEntries 门拒绝（151 轮 270691 复跑 3 组假红实证）。
        # 按 (arch, addr) 去重、staging 胜出（新知识优先）。
        seen, out = set(), []
        for e in entries:
            key = (e.get("arch"), (e.get("addr") or "").lower())
            if key in seen:
                continue
            seen.add(key)
            out.append(e)
        return out

    groups = [
        ("revoke.x64", x64, dedupe(stag("revoke", "x86_64"))),
        ("revoke-keeptip.x64", x64, dedupe(stag("revoke-keeptip", "x86_64"))),
        ("update.x64", x64, dedupe(stag("update", "x86_64"))),
        ("revoke.arm", arm, dedupe(stag("revoke", "arm64") + old.get("revoke", []))),
        ("revoke-keeptip.arm", arm,
         dedupe(stag("revoke-keeptip", "arm64") + old.get("revoke-keeptip", []))),
        ("update.arm", arm, dedupe(stag("update", "arm64") + old.get("update", []))),
    ]
    fails = 0
    ran = 0
    for name, dylib, entries in groups:
        if not os.path.exists(dylib):
            # 148 轮复核（P3）：缺切片的组显式 skipped 行——此前静默 continue，
            # 双切片全缺时 0 组运行仍打「全部通过」exit 0，违背本工具自己的
            # 合同（「输出含 skipped: 即判失败」）。
            print(f"  [skipped] {build} {name} — 切片缺失: {dylib}")
            continue
        if not entries:
            print(f"  [skipped] {build} {name} — 无条目（staging/目录均无该面）")
            continue
        ran += 1
        ok, msg = run_group(f"{build}.{name}", dylib, entries)
        mark = "PASS" if ok else "FAIL"
        print(f"  [{mark}] {build} {name} ({len(entries)} 条){(' — ' + msg) if msg and not ok else ''}")
        fails += 0 if ok else 1
    if ran == 0:
        # 148 轮复核（P3）：0 组运行（切片全缺/条目全空）= vacuous green
        # ——拼写错误的 --build 此前也报「全部通过」。
        print(f"  {build}: FAIL — 0 组实际运行（切片/条目全缺；--build 拼错或派生未跑？）")
        sys.exit(1)
    print(f"  {build}: {'全部通过' if not fails else f'{fails} 组失败'}（{ran} 组运行）")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
