#!/usr/bin/env python3
"""version_map.py — 构建号→点分版本 SSOT 查询与对账（152 轮 P1-1 收口）。

此前构建号↔点分版本映射活在三处（gen_matrix.py 的 KNOWN_DISPLAY、
arm64-verify.yml 的两份 case map、COMPATIBILITY.md 的 "?" 行），无机器锁：
yml 侧 day-0 漏补映射 = acceptance 工作流 exit 1；gen_matrix 侧漏补 =
矩阵 1/3 行显示 "?"（46/141 实测）。收敛后：

  - tools/version_map.json = 单一数据源（null = 无确证显示名，诚实 ?）；
  - 本工具 = 查询 CLI（yml 用）+ 对账门（CI/L18 用）。

用法:
  version_map.py <build>        # 打印点分版本；无映射 exit 1 带补录处方
  version_map.py --check        # config.json catalog ⊆ map 键集（INV8 同源）
判定: 无输出（PASS）/ "version_map FAIL" + 缺口清单。
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MAP_PATH = os.path.join(HERE, "version_map.json")


def load():
    with open(MAP_PATH, encoding="utf-8") as f:
        return json.load(f)["map"]


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--check":
        with open(os.path.join(ROOT, "config.json"), encoding="utf-8") as f:
            catalog = {str(e["version"]) for e in json.load(f)}
        m = load()
        missing = sorted(catalog - set(m), key=int)
        extra = sorted(set(m) - catalog, key=int)
        if missing or extra:
            print("version_map FAIL")
            for b in missing:
                print(f"  catalog 缺映射: {b}（tools/version_map.json 补条目，"
                      "null=无确证显示名）")
            for b in extra:
                print(f"  映射键不在 catalog（陈旧条目，删除）: {b}")
            sys.exit(1)
        print(f"version_map OK builds={len(catalog)}")
        return

    if len(sys.argv) != 2:
        sys.exit(__doc__)
    m = load()
    want = sys.argv[1]
    if want not in m or m[want] is None:
        print(f"::error::no CDN version mapping for {want} "
              f"(add to tools/version_map.json; null = genuinely unknown)", file=sys.stderr)
        sys.exit(1)
    print(m[want])


if __name__ == "__main__":
    main()
