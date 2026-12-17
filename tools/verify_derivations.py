#!/usr/bin/env python3
"""
verify_derivations.py — 对指定构建做全位点回归验证（新脚本 vs 已登记数据）。

对单个构建重新派生全部位点家族，与 config.json（catalog）及
Sources/wxkeep/RuntimeConfig.swift（knownHooks）逐项对比：

  1. revoke x64/arm64   wxkeep locate（配方引擎，fake bundle）
  2. parse guard x64    tools/locate_x64_parse_guard.py
  3. keeptip x64        parse 函数内 E8+newmsgid store 扫描
  4. update x64         tools/locate_update_x64.py（XAppUpdateManager）
  5. hooks rows         tools/derive_runtime_hooks.py（x64 wrapper 世代口径）
                        + FUNCTION_STARTS parse 入口（parse 直挂现行口径）

用法: python3 tools/verify_derivations.py --build 270099
依赖: var/wxarm/<build>_x64.dylib、<build>_arm64.dylib（或 var/cdn 的 dmg
      自动挂载抽取）；仓库根的 config.json 与 Release 构建的 wxkeep。
"""
import argparse
import json
import struct
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import machutil  # noqa: E402

X64 = machutil.CPU_X86_64

# 146 轮 T-08：locate_update_x64 依赖 capstone——裸 python3（系统解释器）
# 无 capstone 时子进程 ImportError 死、update 域被误判成空集。与
# derive_build_from_cdn.py 同款：var/venv 解释器优先（145 轮 P3 先例）。
PY = (os.path.join(ROOT, "var/venv/bin/python3")
      if os.path.exists(os.path.join(ROOT, "var/venv/bin/python3"))
      else sys.executable)


def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def ensure_capstone(context):
    """capstone 预探针（146 轮 T-08）：缺失时给带上下文的干净报错（而非子
    进程裸 ImportError traceback / 空集假绿），由调用方决定降级形态。"""
    r = sh([PY, "-c", "import capstone"])
    if r.returncode != 0:
        print(f"✗ capstone 不可用（解释器 {PY}）——{context} 无法运行；"
              "pip install capstone 或改用 var/venv/bin/python", file=sys.stderr)
        return False
    return True


def load_catalog(path):
    return json.load(open(path), object_pairs_hook=None)


def load_merged_catalog(path, local_path=None):
    """与 Config.load 同语义：catalog + config.local.json 合并（local 优先追加）。"""
    cfg = json.load(open(path), object_pairs_hook=None)
    if local_path and os.path.exists(local_path):
        local = json.load(open(local_path), object_pairs_hook=None)
        for lv in local:
            sv = next((x for x in cfg if x['version'] == lv['version']), None)
            if sv is None:
                cfg.append(lv)
                continue
            for lt in lv['targets']:
                st = next((t for t in sv['targets']
                           if t['identifier'] == lt['identifier']
                           and (t.get('binary') or '') == (lt.get('binary') or '')), None)
                if st is None:
                    sv['targets'].append(lt)
                    continue
                have = {(e['arch'], e.get('addr')) for e in st['entries']}
                for e in lt['entries']:
                    if (e['arch'], e.get('addr')) not in have:
                        st['entries'].append(e)
    return cfg


def catalog_sites(cfg, build):
    """→ {family: {addr_str, ...}}（arm64/x64 混合，按 family 分）"""
    v = next((x for x in cfg if x['version'] == build), None)
    out = {}
    if v is None:
        return out
    for t in v['targets']:
        for e in t['entries']:
            out.setdefault(t['identifier'], set()).add(
                (e['arch'], e.get('addr', '').lower(), e.get('source', '')))
    return out


def known_hooks(path):
    src = open(path).read()
    rows = re.findall(
        r'HookRow\(build: "(\d+)", uuid: "([0-9a-f\-]+)",\s*'
        r'arch: "(arm64|x86_64)", hook_off: "(0x[0-9a-f]+)", msg_arg: \d+, '
        r'xml_sso_off: (\d+),\s*expected: "([0-9A-F]+)"', src)
    # 149 轮（lane3 P3）：正则与 RuntimeConfig.swift 源码形态强耦合——字段
    # 重排/引号形态微调会让 findall 静默 0 命中 → hooks=[] → hook 检查整域
    # 从结果清单消失 → 「N/N PASS」在缩水清单上假绿（148 修的 gs=None 同
    # 族、本输入面无守卫）。对账门：**字符串字面形** HookRow(build: " 计数
    # 与解析数恒等（:1031 的动态构造 `HookRow(build: (row[…` 不带引号，
    # 天然排除），漂移即硬失败。
    literal = len(re.findall(r'HookRow\(build: "', src))
    if literal != len(rows):
        sys.exit(f'known_hooks 解析不完整：源码 {literal} 个数据行字面，'
                 f'正则仅命中 {len(rows)}——RuntimeConfig.swift 形态漂移，'
                 '请同步本正则（hooks 域检查已中止，宁假红不假绿）')
    return [dict(build=b, uuid=u, arch=a, hook_off=h, sso=int(o), expected=e)
            for b, u, a, h, o, e in rows]


def fake_bundle(build, fat_dylib, work):
    app = os.path.join(work, f'WeChat_{build}.app')
    res = os.path.join(app, 'Contents', 'Resources')
    os.makedirs(res, exist_ok=True)
    shutil.copy(fat_dylib, os.path.join(res, 'wechat.dylib'))
    plist = os.path.join(app, 'Contents', 'Info.plist')
    open(plist, 'w').write(
        f'<?xml version="1.0"?><plist version="1.0"><dict>'
        f'<key>CFBundleVersion</key><string>{build}</string></dict></plist>')
    return app


def locate_sites(wxkeep, app):
    """wxkeep locate → {arch: revoke_site_va}"""
    out = {}
    r = sh([wxkeep, 'locate', '-a', app])
    for line in r.stdout.splitlines():
        m = re.match(r'\s+\[(\w+)\] ✓ site 0x([0-9A-Fa-f]+)', line)
        if m:
            out[m.group(1)] = int(m.group(2), 16)
    return out


def guard_site(dylib_fat):
    # 146 轮 T-08：子工具统一走 venv 优先解释器（parse guard 本身不依赖
    # capstone，但口径统一防「混用两个解释器跑出不一致结果」）。
    r = sh([PY, os.path.join(HERE, 'locate_x64_parse_guard.py'), dylib_fat])
    m = re.search(r'条目: addr=([0-9a-f]+)', r.stdout)
    return int(m.group(1), 16) if m else None


def guard_parse_entry(dylib_fat, guard_hex):
    """guard 位点（parse 函数体内）→ FUNCTION_STARTS → parse 入口"""
    d = machutil.load_slice(dylib_fat, X64)
    funcs = machutil.function_starts(d)
    g = int(guard_hex, 16)
    return max((f for f in funcs if f <= g), default=None)


def keeptip_site(dylib_fat, parse_entry):
    """parse 函数范围内 E8(5B call) + 48 89 83 C8 01 00 00（newmsgid 存储）唯一命中"""
    d = machutil.load_slice(dylib_fat, X64)
    funcs = machutil.function_starts(d)
    nxt = min((f for f in funcs if f > parse_entry), default=None)
    off = machutil.va2off(d, parse_entry)
    end = machutil.va2off(d, nxt) if nxt else off + 0x2000
    text_addr, text_size, text_off = machutil.text_range(d)
    hits = []
    o = off
    while o + 12 <= end:
        if d[o] == 0xE8 and d[o+5:o+12] == b'\x48\x89\x83\xc8\x01\x00\x00':
            hits.append(parse_entry + (o - off))   # E8+store 即 keeptip 位点
        o += 1
    return hits


def update_imps(dylib_thin):
    # 146 轮 T-08：capstone 预探针先行——venv 缺席回落系统解释器时不再裸调
    # （子进程 ImportError 死 → 空集 → 与 T-09 的恒真门叠加成 vacuous PASS）。
    if not ensure_capstone("locate_update_x64"):
        return {}
    r = sh([PY, os.path.join(HERE, 'locate_update_x64.py'), dylib_thin])
    imps = re.findall(r'ret  (\S+)\s+imp 0x([0-9A-Fa-f]+)', r.stdout)
    return {name: int(imp, 16) for name, imp in imps}


def derive_wrapper(dylib_thin, guard_hex, build):
    r = sh([PY, os.path.join(HERE, 'derive_runtime_hooks.py'),
            dylib_thin, guard_hex, build])
    m = re.search(r'"hook_off": "(0x[0-9a-f]+)"', r.stdout)
    return int(m.group(1), 16) if m else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--build', required=True)
    ap.add_argument('--wxkeep', default=os.path.join(ROOT, '.build/release/wxkeep'))
    ap.add_argument('--skip-locate', action='store_true', help='跳过配方引擎（最慢步）')
    args = ap.parse_args()
    build = args.build
    # 146 轮 T-23：--build 无数字校验——build 拼进 var/wxarm 路径与
    # fake bundle 的 Info.plist（XML 注入/路径逃逸面）。正则门 ^[0-9]+$。
    if not re.fullmatch(r"[0-9]+", build):
        raise SystemExit(f"--build 须为纯数字构建号（得到 {build!r}）——"
                         "防 Info.plist 注入/路径逃逸（146 轮 T-23）")

    local_cfg = os.path.expanduser(
        '~/Library/Application Support/wxkeep/config.local.json')
    cfg = load_merged_catalog(os.path.join(ROOT, 'config.json'), local_cfg)
    sites = catalog_sites(cfg, build)
    cfg_for_build = next((x for x in cfg if x['version'] == build), {})
    if not sites:
        raise SystemExit(f'catalog 无 {build}')
    hooks = [h for h in known_hooks(os.path.join(
        ROOT, 'Sources/wxkeep/RuntimeConfig.swift')) if h['build'] == build]

    x64thin = os.path.join(ROOT, 'var/wxarm', f'{build}_x64.dylib')
    fat = os.path.join(ROOT, 'var/wxarm', f'{build}_fat.dylib')
    fat_synthesized = not os.path.exists(fat)
    if not os.path.exists(fat):
        # thin-only 工件（derive_build_from_cdn 的省磁盘策略）→ lipo 合成；
        # 无 thin 再回落 var/cdn dmg 自动挂载抽取
        armthin = os.path.join(ROOT, 'var/wxarm', f'{build}_arm64.dylib')
        if os.path.exists(x64thin) and os.path.exists(armthin):
            r = sh(['lipo', '-create', x64thin, armthin, '-output', fat])
            if r.returncode != 0:
                raise SystemExit(f'lipo 合成 fat 失败: {r.stderr.strip()[:120]}')
        else:
            # 152 轮 lane1 P2-6：回落路径此前硬编码卷名 `/Volumes/微信 WeChat`
            # 且无 mountpoint/finally——attach 失败不 detach、同卷名占用时挂到
            # 「微信 WeChat 1」copy 抛错=已挂卷永久泄漏 + detach 误卸他人卷。
            # 对齐 backfill/derive_from_zsbai：mkdtemp mountpoint + try/finally。
            dmgs = [p for p in os.listdir(os.path.join(ROOT, 'var/cdn'))
                    if p.endswith(f'_{build}.dmg')] if os.path.isdir(os.path.join(ROOT, 'var/cdn')) else []
            if not dmgs:
                raise SystemExit(f'需要 {fat}/双 thin 或 var/cdn 的 dmg')
            mnt = tempfile.mkdtemp(prefix='wxkeep-vderiv-')
            try:
                r = sh(['hdiutil', 'attach', '-nobrowse', '-readonly',
                        '-mountpoint', mnt,
                        os.path.join(ROOT, 'var/cdn', dmgs[0]), '-quiet'])
                if r.returncode != 0:
                    raise SystemExit(f'dmg 挂载失败: {r.stderr.strip()[:120]}')
                src = os.path.join(
                    mnt, 'WeChat.app', 'Contents', 'Resources', 'wechat.dylib')
                if not os.path.exists(src):
                    raise SystemExit(f'挂载卷内无 wechat.dylib: {src}')
                shutil.copy(src, fat)
            finally:
                sh(['hdiutil', 'detach', mnt, '-quiet'], timeout=60)
                shutil.rmtree(mnt, ignore_errors=True)

    results = []

    def check(name, catalog_val, derived, ok=None):
        ok = (catalog_val == derived) if ok is None else ok
        results.append((name, catalog_val, derived, ok))

    def cat_addr(family, arch, source_has=None):
        for ar, a, src in sites.get(family, set()):
            if ar == arch and (source_has is None or source_has in src):
                return int(a, 16)
        return None

    def cat_addrs(family, arch):
        return {int(a, 16) for ar, a, _ in sites.get(family, set()) if ar == arch}

    # 1. revoke 配方（双架构，fake bundle）
    if not args.skip_locate:
        work = tempfile.mkdtemp(prefix='wxkeep-verify-')
        # 153 轮 lane④ F-3：work 目录含 fat 完整拷贝（fake_bundle shutil.copy
        # 整 fat 进 work）——152 给合成 fat 加了 atexit，本目录漏网=每跑
        # 泄漏 ~340MB。同款 atexit 兜底。
        import atexit
        atexit.register(
            lambda p=work: shutil.rmtree(p, ignore_errors=True))
        app = fake_bundle(build, fat, work)
        loc = locate_sites(args.wxkeep, app)
        rev_x64_set = cat_addrs('revoke', 'x86_64')
        check('revoke x86_64 (recipe)',
              '/'.join(format(v, 'x') for v in sorted(rev_x64_set)),
              format(loc['revoke_x64'], 'x') if 'revoke_x64' in loc else None,
              'revoke_x64' in loc and loc['revoke_x64'] in rev_x64_set)
        # 148 轮：arm64 检查按代归一——gen3 硬编码让 4.2.1 线（gen5 命中）
        # derived=None 恒 FAIL（145 轮 day-0 后 verify_derivations 对新线
        # 不可用）。任一 revoke_arm64_genN（N≥1）命中即与 catalog arm64 位点
        # 对比；命中代与 catalog source 交叉核对（防代错位误 PASS）。
        arm_loc_name = next((k for k in loc
                             if k.startswith('revoke_arm64_gen')
                             and not k.endswith('gen0')), None)
        arm_loc = loc.get(arm_loc_name) if arm_loc_name else None
        cat_arm = cat_addr('revoke', 'arm64')
        cat_arm_src = next((src for ar, a, src in sites.get('revoke', set())
                            if ar == 'arm64'), '')
        gen_matches = (arm_loc_name is None or arm_loc_name in cat_arm_src
                       or cat_arm_src == '')
        check('revoke arm64 (recipe)',
              format(cat_arm, 'x') if cat_arm else None,
              format(arm_loc, 'x') if arm_loc else None,
              arm_loc is not None and cat_arm is not None
              and arm_loc == cat_arm and gen_matches)

    # 2. parse guard（守卫条目按 source 识别）
    # 148 轮复核（P3）：gs=None 时旧代码 check(None,None) 恒真绿，下游
    # keeptip 整块跳过、x64 hook 行静默缩表——「N/N PASS」在缩水后的清单上
    # 假绿（T-09 同族残留）。目录带守卫/keeptip/hook 行而子工具零命中 =
    # 输出漂移或家族换代，显式 FAIL。
    gs = guard_site(fat)
    cat_guard = cat_addr('revoke', 'x86_64', 'parse-guard')
    guard_dependents = (cat_guard is not None
                        or bool(cat_addrs('revoke-keeptip', 'x86_64'))
                        or any(h['arch'] == 'x86_64' for h in hooks))
    if gs is None and guard_dependents:
        check('parse guard x86_64',
              format(cat_guard, 'x') if cat_guard else None,
              None, False)
        if cat_addrs('revoke-keeptip', 'x86_64'):
            check('keeptip store x86_64', None, None, False)   # 守卫缺席→keeptip 不可推导，如实 FAIL
    else:
        check('parse guard x86_64',
              format(cat_guard, 'x') if cat_guard else None,
              format(gs, 'x') if gs else None)

        # 3. keeptip store（parse 从 guard 独立推导）
        if gs:
            pe = guard_parse_entry(fat, format(gs, 'x'))
            rev_x64 = cat_addrs('revoke', 'x86_64')
            kt = next((a for a in cat_addrs('revoke-keeptip', 'x86_64') if a not in rev_x64), None)
            kt_sites = keeptip_site(fat, pe) if pe else []
            check('keeptip store x86_64', format(kt, 'x') if kt else None,
                  format(kt_sites[0], 'x') if len(kt_sites) == 1 else f'{len(kt_sites)} hits')

    # 4. update 方法表
    imps = update_imps(x64thin)
    upd = cat_addrs('update', 'x86_64')
    # 子集语义：工具只产出 ret 方法（访问器对等非纯 stub 形态的条目为
    # 手工补充），derived ⊆ catalog 即通过。
    # 146 轮 T-09：补 bool(imps)——all() 对空派生集恒真，此前 derived 为空
    # （capstone 缺/子工具死）时仍判 PASS = vacuous 绿。空派生集显式 FAIL。
    derived_empty = not imps
    check('update imps x86_64 (derived subset)',
          '/'.join(format(v, 'x') for v in sorted(upd)),
          '/'.join(format(v, 'x') for v in sorted(imps.values())),
          bool(imps) and all(v in upd for v in imps.values()) and len(upd) > 0)
    if derived_empty:
        print("  ⚠ update 派生集为空——146 轮 T-09：vacuous 子集语义不再判 PASS"
              "（capstone 缺失或子工具未产出）", file=sys.stderr)

    # 5. hooks rows（parse 直挂）：x64 行 = guard 独立推导的 parse 入口；
    #    arm64 行 = catalog arm64 revoke 位点 → FUNCTION_STARTS parse 入口
    for h in hooks:
        if h['arch'] == 'x86_64' and gs:
            pe = guard_parse_entry(fat, format(gs, 'x'))
            # 149 轮 lane4 复核（P3）：check(name, catalog_val, derived) 的
            # 形参序——catalog=knownHooks 登记值、derived=本机新派生值。两处
            # 实参此前对调（等值判定不受影响），FAIL 行会把新派生值标成
            # catalog、登记值标成 derived，day-0 排障会「修」错一侧。
            check(f"hook parse x86_64", format(int(h['hook_off'], 16), 'x'),
                  format(pe, 'x') if pe else None)
        elif h['arch'] == 'arm64':
            g = next((int(e['addr'], 16) for t in cfg_for_build['targets']
                      if t['identifier'] == 'revoke'
                      for e in t['entries'] if e['arch'] == 'arm64'), None)
            d = machutil.load_slice(x64thin.replace('_x64', '_arm64'), machutil.CPU_ARM64)
            funcs = machutil.function_starts(d)
            pe = max((f for f in funcs if f <= g), default=None) if g else None
            check(f"hook parse arm64", format(int(h['hook_off'], 16), 'x'),
                  format(pe, 'x') if pe else None)

    # thin-only 工件策略：合成的临时 fat 用完即删（18 构建全留会 +6GB）。
    # 152 轮 lane1 P3-3：中途异常此前泄漏 ~340MB——atexit 兜底（SIGKILL 面
    # 与 finally 同级，正常/异常退出路径均覆盖；既有显式 unlink 保留）。
    if fat_synthesized and os.path.exists(fat):
        import atexit
        atexit.register(lambda p=fat: os.path.exists(p) and os.unlink(p))
        os.unlink(fat)

    print(f'\n===== {build} 回归验证 =====')
    fails = 0
    for name, cat, der, ok in results:
        mark = 'PASS' if ok else 'FAIL'
        if not ok:
            fails += 1
        print(f'  [{mark}] {name}: catalog={cat} derived={der}')
    print(f'  {len(results) - fails}/{len(results)} PASS')
    sys.exit(1 if fails else 0)


if __name__ == '__main__':
    main()
