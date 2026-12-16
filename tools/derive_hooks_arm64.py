#!/usr/bin/env python3
"""derive_hooks_arm64.py — 从真实 wechat.dylib arm64 slice 派生 M-R2 runtime hook 行。

x64 侧同源工具是 derive_runtime_hooks.py（guard→FUNCTION_STARTS→parse 入口）。
arm64 的锚不同：catalog revoke 位点（cbz 翻转，gen5 五元组之一）落在 parse 函数
体内，hook 挂**所在函数起点**（145 轮定案：gen4=−0x278、gen5=−0x1B8——函数体
大重排后位点前移量随代变，几何常量不可硬编码，按 LC_FUNCTION_STARTS 实算）：

  revoke VA（catalog/staging） --LC_FUNCTION_STARTS--> 所在函数起点 →
  16B 序言家族门（F85FBCA9…，gen 跨代恒定）→ func_size（到下一函数起点）→
  LC_UUID → hooks 行

序言家族门：arm64 hook 挂点要求 16B 序言为蹦床可换址家族（runtime 侧
arm64_prologue_relocatable 还有一道编码级 PC 相对门）。现役家族值唯一：
F85FBCA9F65701A9F44F02A9FD7B03A9。不符即拒绝（新代 = 需人工分析 + 门扩展，
绝不静默放行）。

输出：一行 hooks 行 JSON（build/arch/uuid/hook_off/msg_arg/xml_sso_off/
expected/func_size）。与 x64 工具同样只产出数据——是否入表由人核对后编辑
RuntimeConfig.swift（位点字节/FUNCTION_STARTS 距离实测恒等才按同值入表，
不凭「同构」假设——149 轮纪律）。

用法: python3 tools/derive_hooks_arm64.py <thin-arm64.dylib> <revoke-va-hex> [build]
依赖 tools/machutil.py。
"""
import json
import sys

import machutil

LC_UUID = 0x1B
EXPECTED_PROLOGUE = bytes.fromhex("F85FBCA9F65701A9F44F02A9FD7B03A9")


def lc_uuid(d):
    for cmd, p in machutil._load_commands(d):
        if cmd == LC_UUID:
            raw = d[p + 8:p + 24]
            h = raw.hex()
            return f"{h[0:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:32]}"
    raise SystemExit("LC_UUID not found")


def main():
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    path, revoke_hex = sys.argv[1], sys.argv[2]
    # 151 轮 P3（lane2）：build 缺省 "?"（T-22/T-23 口径：构建号进
    # 行 JSON 与粘贴面）——缺省改为必填门，杜绝 "?" 行混进表。
    if len(sys.argv) < 4 or not sys.argv[3].isdigit():
        raise SystemExit("用法: derive_hooks_arm64.py <thin-arm64.dylib> <revoke-va-hex> <build纯数字>")
    build = sys.argv[3]
    d = machutil.load_slice(path, machutil.CPU_ARM64)

    uuid = lc_uuid(d)
    funcs = machutil.function_starts(d)
    if not funcs:
        raise SystemExit("LC_FUNCTION_STARTS 缺失——无法定位函数边界")

    revoke_va = int(revoke_hex, 16)
    entry = max((f for f in funcs if f <= revoke_va), default=None)
    if entry is None:
        raise SystemExit(f"revoke {revoke_hex} 不在任何函数内")
    nxt = min((f for f in funcs if f > entry), default=None)
    if nxt is None:
        raise SystemExit("所在函数是 __text 最后一个函数——func_size 不可定")
    size = nxt - entry

    off = machutil.va2off(d, entry)
    prologue = d[off:off + 16]
    if prologue != EXPECTED_PROLOGUE:
        raise SystemExit(
            f"序言家族门不符：{prologue.hex().upper()} ≠ F85FBCA9…——"
            "新代序言（蹦床换址面未核）需人工分析后再扩门，绝不静默入表")

    site_off = machutil.va2off(d, revoke_va)
    print(f"# revoke@{revoke_hex} ∈ 函数起点 {entry:#x}"
          f"（位点函数内偏移 +{revoke_va - entry:#x}，func_size {size}）",
          file=sys.stderr)
    _ = site_off  # 位点字节由 catalog expected 门核对，此处不再重复读
    row = {
        "build": build,
        "arch": "arm64",
        "uuid": uuid,
        "hook_off": f"0x{entry:x}",
        "msg_arg": 1,
        "xml_sso_off": 0,
        "expected": prologue.hex().upper(),
        "func_size": size,
    }
    print(json.dumps(row, ensure_ascii=False))


if __name__ == "__main__":
    main()
