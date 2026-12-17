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
  version_map.py --ensure       # watcher/day-0 自愈：缺键补 null、陈旧键移除
判定: 无输出（PASS）/ "version_map FAIL" + 缺口清单。
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MAP_PATH = os.path.join(HERE, "version_map.json")


def _sort_key(b: str):
    # 153 轮 lane④ F-5：key=int 对非数字 version 手工条目直接 ValueError
    # 裸崩（145 轮已确认历史形态存在；watcher 脚本侧同轮已加 isdigit 容忍
    # ——此处对齐口径：非数字键排在数字键之后稳定排序，不崩）。
    return (0, int(b), "") if str(b).isdigit() else (1, 0, str(b))


def load():
    with open(MAP_PATH, encoding="utf-8") as f:
        return json.load(f)["map"]


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--ensure":
        # watcher/day-0 auto-PR 的自愈步：catalog 缺键的构建补 null 条目
        #（null = 无确证显示名，矩阵诚实 "?"）——INV8/--check 门保持绿，
        # 真实点分名由维护者后续补（152 轮：无此步则 auto-PR 必红新门）。
        with open(os.path.join(ROOT, "config.json"), encoding="utf-8") as f:
            catalog = sorted({str(e["version"]) for e in json.load(f)},
                             key=_sort_key)
        with open(MAP_PATH, encoding="utf-8") as f:
            doc = json.load(f)
        m = doc["map"]
        added = [b for b in catalog if b not in m]
        removed = [b for b in m if b not in set(catalog)]
        for b in added:
            m[b] = None
        for b in removed:
            del m[b]
        if added or removed:
            doc["map"] = {k: m[k] for k in sorted(m, key=_sort_key,
                                                  reverse=True)}
            # 153 轮 lane④ F-7：SSOT 原子写（直写被杀=半截 JSON 进 auto-PR）
            tmp = MAP_PATH + ".tmp.ensure"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(doc, f, indent=1, ensure_ascii=False)
                f.write("\n")
            os.replace(tmp, MAP_PATH)
            if added:
                print(f"version_map --ensure: 补 null 键 {len(added)} 个: "
                      + " ".join(added))
            if removed:
                print(f"version_map --ensure: 移除陈旧键 {len(removed)} 个: "
                      + " ".join(removed))
        else:
            print("version_map --ensure: 无缺口")
        return

    if len(sys.argv) >= 2 and sys.argv[1] == "--check":
        with open(os.path.join(ROOT, "config.json"), encoding="utf-8") as f:
            catalog = {str(e["version"]) for e in json.load(f)}
        m = load()
        missing = sorted(catalog - set(m), key=_sort_key)
        extra = sorted(set(m) - catalog, key=_sort_key)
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
