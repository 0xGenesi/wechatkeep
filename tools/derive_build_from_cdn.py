#!/usr/bin/env python3
"""
derive_build_from_cdn.py — CDN 归档构建 → 全位点派生 → staging config。

4.1.13 全线回捞轮（2026-09-19）的驱动脚本：对 var/cdn 的官方归档 dmg
（xWeChatMac_universal_<点分>_<构建>.dmg）执行完整派生链并产出
var/staging/<build>.json（后续合入 config.json 前的暂存产物）：

  1. 切片抽取    dmg → var/wxarm/<build>_{x64,arm64}.dylib（thin，不留 fat）
  2. revoke      wxkeep locate --append（配方引擎，双架构；fake bundle）
  3. guard       locate_x64_parse_guard.py（test→xor 条目）
  4. keeptip x64 parse 入口内 E8+newmsgid store 唯一命中（expected 按实读字节）
                 + isRevokemsg 归一化恢复型条目
  5. update      locate_update_x64.py + locate_update_arm64.py（XAppUpdateManager
                 四方法 + 访问器对，双架构；类不存在的构建诚实跳过——arm64 面
                 2026-10-19 并入，65/66 两轮均为手工跑 + 手工拼 JSON）
  6. arm64 keeptip（仅目录外新构建）：按命中配方的代际几何派生
                 （cbz 归一化 + newmsgid 存储清零对）
  7. 隔离回填    目录内已有条目缺 expected 者，按 (arch, addr) 实读字节回填

用法:
  python3 tools/derive_build_from_cdn.py --build 269627 --dotted 4.1.13.59 \
      [--download] [--prune-dmg] [--staging-dir var/staging]

安全: 只读官方 dmg 与本地切片；staging 不直接进 config.json（合并与
manifest 重签由收尾轮统一做）。
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import machutil  # noqa: E402

X64, ARM64 = machutil.CPU_X86_64, machutil.CPU_ARM64
CDN_URL_FMT = ("https://dldir1v6.qq.com/weixin/Universal/Mac/"
               "xWeChatMac_universal_{dotted}_{build}.dmg")

# arm64 各代 keeptip 几何（与 signatures.json 配方 confirm 同源）：
#   代 → (anchor 后存储偏移, 原始存储字节, 清零 asm, cbz 原始字节, silent 翻转 asm)
#   cbz 条目 expected 必须双态 [pristine, silent 翻转]——单 expected 会让
#   keeptip 在 silent 补丁态上过不了 expected 门（变体切换 dry-run 预览
#   误报 wrong build；--only 路径无法直接过渡），x64 normalize 条目同款。
ARM64_GEN_KEEPTIP = {
    "revoke_arm64_gen1": (0x794, "60B600F9", "7FB600F9", "E00F0034", "7F000014"),
    "revoke_arm64_gen2": (0x7A0, "60CE00F9", "7FCE00F9", "40100034", "82000014"),
    "revoke_arm64_gen3": (0x7A0, "60E600F9", "7FE600F9", "40100034", "82000014"),
    # gen4（137 轮 270389 定案）：函数体前段扩 0x28，store 位 +0x28 平移
    # （+7A0→+7C8），指令字 0xF900E660 不变；270390 实证延续 gen4。
    "revoke_arm64_gen4": (0x7C8, "60E600F9", "7FE600F9", "40100034", "82000014"),
    # gen5（145 轮 4.2.1 线定案）：函数体重排，守卫 cbz 变代（60060034，
    # cbz w0,+0xCC），store 位 +0x3D8（指令字/字段偏移恒定）；唯一命中
    # 270601/270604，对 gen1-4 域零误命中（双向互斥实测）。
    "revoke_arm64_gen5": (0x3D8, "60E600F9", "7FE600F9", "60060034", "33000014"),
}

REV_X64_EXPECTED = "554889E553504889FB"      # isRevokemsg 序言（家族恒定）
# 2026-10-29：270152（4.1.15.72）isRevokemsg 换序言形态——SSO 检查前移
# （554889E5 0FB607 A801…=movzx eax,[rdi];test al,1）。锚（imm64:revokems +
# 唯一正调用者）与函数语义不变，expected 按实读即可（白名单防锚误命中）。
REV_X64_FAMILY = {"554889E553504889FB", "554889E50FB607A8",
                  # 4.2.1 线（270601/270604，145 轮实弹人工复核入册）：叶子形
                  # ——帧序言整体消失，SSO 检查（movzx+test+9 长度堆指针换位）
                  # 前移到函数最前；movabs "revokemsg"+异或比较保持原语义。
                  "0FB607A801740D4883"}
REV_X64_ASM = "31C0C3909090909090"
KEEPTIP_STORE_ASM = "4831C06690488983C8010000"
STORE_TAIL = b"\x48\x89\x83\xc8\x01\x00\x00"  # mov [rbx+0x1C8],rax


# locate_update* 依赖 capstone——系统 python 无此模块时 ImportError 会被
# "not found" 分支误吞成「类不存在」假阴性（2026-10-29 实证：4.2.0 全部
# update 条目被漏）。优先 venv 解释器。145 轮 P3：路径改相对 ROOT 推导
# （硬编码 /Users/0xgenesi 换机即静默降级到系统 python——假阴性事故复燃面）。
PY = (os.path.join(ROOT, "var/venv/bin/python3")
      if os.path.exists(os.path.join(ROOT, "var/venv/bin/python3"))
      else sys.executable)


def sh(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def die(msg):
    print(f"  ✗ {msg}", file=sys.stderr)
    sys.exit(1)


# ---------------------------------------------------------------- 切片抽取
def decompress_if_xz(path):
    """CDN dmg 的两种形态（2026-10-29 实测）：
    a) 旧派单流 xz-of-dmg（4.1.13 时代）→ xz -d 可解；
    b) 新派 xz 分块 UDIF（270152/4.2.0 起的分发形态，sha256 与 zsbai 权威
       逐位一致）——xz CLI 报 corrupt（尾部 raw plist+koly 非流内容），但
       macOS hdiutil **原生支持直接挂载**。本函数只处理 a：xz 失败即返回
       原路径交由调用方挂载（b 不需要也无法预先解压）。"""
    with open(path, "rb") as f:
        if f.read(6) != b"\xfd7zXZ\x00":
            return path
    out = path + ".out"
    # 153 轮 lane④ F-20：xz 绝对路径三候选（PATH 裸名调用/投毒面，与
    # backfill_expected 同口径）；在场性前置检查（ FileNotFoundError 兜底
    # 保留为防御臂）。
    xz = next((c for c in ("/opt/homebrew/bin/xz", "/usr/local/bin/xz",
                           "/usr/bin/xz") if os.path.exists(c)), None)
    if xz is None:
        raise SystemExit("xz 命令不可用（旧派单流 xz-of-dmg 解压需要它；"
                         "brew install xz 或确认 PATH）")
    try:
        with open(path, "rb") as fi, open(out, "wb") as fo:
            r = subprocess.run([xz, "-dc", "-T0"], stdin=fi, stdout=fo)
    except FileNotFoundError:
        # 151 轮 P3（lane2）：xz 不在场此前裸 traceback（backfill_expected
        # 同场景 145 轮已显式 RuntimeError）——形态 a 需要它，缺了要指路。
        raise SystemExit("xz 命令不可用（旧派单流 xz-of-dmg 解压需要它；"
                         "brew install xz 或确认 PATH）")
    if r.returncode != 0:
        os.unlink(out)          # 形态 b：原生挂载，原文件直通
        return path
    os.replace(out, path)
    print("  已解压（单流 xz 形态）")
    return path


def ensure_thins(build, dotted, download, prune_dmg):
    x64 = os.path.join(ROOT, "var/wxarm", f"{build}_x64.dylib")
    arm = os.path.join(ROOT, "var/wxarm", f"{build}_arm64.dylib")
    if os.path.exists(x64) and os.path.exists(arm):
        # 146 轮 T-11：exists() 即信任 → 有效件判定（非空 + Mach-O 魔数）。
        # 中断遗留的半截 thin 此前会被当权威切片喂进整条派生链。
        if machutil.thin_ok(x64) and machutil.thin_ok(arm):
            return x64, arm
        print("  ⚠ 在场 thin 切片无效（半截/损坏）——重新抽取覆盖")
    dmg = os.path.join(ROOT, "var/cdn", f"xWeChatMac_universal_{dotted}_{build}.dmg")
    if not os.path.exists(dmg):
        if not download:
            die(f"无 {dmg}（--download 可自动拉取）")
        url = CDN_URL_FMT.format(dotted=dotted, build=build)
        print(f"  下载 {url}")
        # 145 轮 P3：直写最终路径在中断时留下半截 dmg——下次 exists() 误信
        # 半截件（挂载失败才暴露，且 sha 无对账）。走 .part + 完成后 rename。
        part = dmg + ".part"
        # 分时限速（2026-11-05 用户指示，同 backfill_expected）：白天
        # （08:00–23:00 本地）≤3MB/s——整兆带宽挤占正常网络；夜间解除。
        # 本工具此前未接入（148 轮补齐：策略明文要求新下载工具照 backfill 模式）。
        hour = time.localtime().tm_hour
        throttle = 8 <= hour < 23
        pace = 0.0216   # 64KB / 3MB/s
        with urllib.request.urlopen(
                urllib.request.Request(url, headers={"User-Agent": "wxkeep"}),
                timeout=1800) as r, open(part, "wb") as f:
            while True:
                chunk = r.read(65536)
                if not chunk:
                    break
                f.write(chunk)
                if throttle:
                    time.sleep(pace)
        os.replace(part, dmg)
        if throttle:
            print("  白天时段限速 3MB/s（夜间自动解除）")
        # 146 轮 T-12：官方 CDN 无 digest 可比——至少验魔数（xz 流头或 UDIF
        # koly 尾块），半截件/错误页当场拒绝；哈希面明示未校验。
        if not machutil.dmg_magic_ok(dmg):
            os.unlink(dmg)
            die("下载件魔数校验失败（非 xz/非 UDIF dmg——半截或内容漂移？）")
        print("  未校验哈希（CDN 源无 digest）——已验魔数（xz/koly）")
    dmg = decompress_if_xz(dmg)
    mount = tempfile.mkdtemp(prefix="wxkeep-mount-")
    # 152 轮 lane1 P3-2：attach 失败的 die 在 try 之前 = 空挂载点目录泄漏
    #（151 轮修复的 finally 从 attach 之后才开始）——attach 纳入 try/finally。
    r = sh(["/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mount, dmg], timeout=300)
    try:
        if r.returncode != 0:
            die(f"挂载失败: {r.stderr.strip()[:120]}")
        src = None
        for root, _dirs, files in os.walk(mount):
            if "wechat.dylib" in files:
                src = os.path.join(root, "wechat.dylib")
                break
        if not src:
            die("dmg 内无 wechat.dylib")
        fat = os.path.join(ROOT, "var/wxarm", f"{build}_fat.tmp.dylib")
        shutil.copy(src, fat)
        for thin, cpu, name in ((x64, "x86_64", "x64"), (arm, "arm64", "arm64")):
            r = sh(["/usr/bin/lipo", "-thin", cpu, fat, "-output", thin])
            if r.returncode != 0:
                die(f"lipo {name} 失败: {r.stderr.strip()[:120]}")
            # 146 轮 T-11：lipo 产物即刻有效性门（非空 + Mach-O 魔数）——
            # 损坏 dmg 抽出的垃圾件不再以 0 退出码混过抽取步。
            if not machutil.thin_ok(thin):
                die(f"lipo {name} 产物无效（非 Mach-O）——dmg 损坏？")
        os.unlink(fat)
    finally:
        sh(["/usr/bin/hdiutil", "detach", mount, "-force"])
        # 151 轮 P3（lane2）：挂载点目录本体不清理 = 每次派生泄漏一个
        shutil.rmtree(mount, ignore_errors=True)
    if prune_dmg:
        os.unlink(dmg)
        print(f"  已抽取并删除 dmg（省磁盘策略）")
    return x64, arm


# ---------------------------------------------------------------- revoke（配方引擎）
def run_locate(build, x64thin, armthin, staging):
    """fake bundle（双 thin 合成的临时 fat）→ locate --append → staging。
    返回 {recipe_name: site_va}。"""
    work = tempfile.mkdtemp(prefix="wxkeep-locate-")
    # 152 轮 lane1 P3-2：mkdtemp 后的全部路径纳入 try/finally（151 轮修复
    # 的 finally 从 locate 调用才开始——Ctrl-C 于 lipo -create 数秒窗内 =
    # 数百 MB fat 泄漏）。
    try:
        app = os.path.join(work, f"WeChat_{build}.app")
        res = os.path.join(app, "Contents", "Resources")
        os.makedirs(res, exist_ok=True)
        fat = os.path.join(work, "fat.dylib")
        r = sh(["/usr/bin/lipo", "-create", x64thin, armthin, "-output", fat])
        if r.returncode != 0:
            die(f"lipo -create 失败: {r.stderr.strip()[:120]}")
        shutil.copy(fat, os.path.join(res, "wechat.dylib"))
        with open(os.path.join(app, "Contents", "Info.plist"), "w") as f:
            f.write(f'<?xml version="1.0"?><plist version="1.0"><dict>'
                    f'<key>CFBundleVersion</key><string>{build}</string></dict></plist>')
        wxkeep = os.path.join(ROOT, ".build/release/wxkeep")
        r = sh([wxkeep, "locate", "-a", app, "--append", "--config", staging])
        sites = {}
        for m in re.finditer(r"\[(\w+)\] ✓ site 0x([0-9A-Fa-f]+)", r.stdout):
            sites[m.group(1)] = int(m.group(2), 16)
        if r.returncode != 0:
            print(r.stdout, r.stderr)
            die("locate 失败")
        return sites
    finally:
        # 151 轮 P3（lane2）：失败路径此前不清理——work 含整份 fat dylib
        # 拷贝（几百 MB），day-0 排障期反复失败会持续吃盘。
        shutil.rmtree(work, ignore_errors=True)


# ---------------------------------------------------------------- guard + keeptip x64
def derive_guard_and_keeptip(x64thin, rev_x64_site):
    r = sh([PY, os.path.join(HERE, "locate_x64_parse_guard.py"), x64thin])
    m = re.search(r"条目: addr=([0-9a-f]+)\s+expected=(\S+)\s+asm=(\S+)", r.stdout)
    if not m:
        return None, None, r.stdout[-400:]
    guard = {"addr": m.group(1), "expected": [m.group(2)], "asm": m.group(3)}

    d = machutil.load_slice(x64thin, X64)
    funcs = machutil.function_starts(d)
    g = int(guard["addr"], 16)
    parse_entry = max((f for f in funcs if f <= g), default=None)
    if parse_entry is None:
        return guard, None, "parse 入口未找到"
    nxt = min((f for f in funcs if f > parse_entry), default=None)
    off = machutil.va2off(d, parse_entry)
    end = machutil.va2off(d, nxt) if nxt else off + 0x2000
    hits, o = [], off
    while o + 12 <= end:
        if d[o] == 0xE8 and d[o + 5:o + 12] == STORE_TAIL:
            hits.append(parse_entry + (o - off))
        o += 1
    if len(hits) != 1:
        return guard, None, f"keeptip store 命中 {len(hits)} 处（需唯一）"
    site = hits[0]
    so = machutil.va2off(d, site)
    expected = d[so:so + 12].hex().upper()
    if not expected.endswith(STORE_TAIL.hex().upper()):
        return guard, None, f"store 尾字节异常: {expected}"
    d2 = machutil.load_slice(x64thin, X64)
    ro = machutil.va2off(d2, rev_x64_site)
    pro = d2[ro:ro + 9].hex().upper()
    keeptip = {
        "store": {"addr": format(site, "x"), "expected": [expected],
                  "asm": KEEPTIP_STORE_ASM},
        "normalize": {"addr": format(rev_x64_site, "x"), "asm": pro,
                      "expected": [REV_X64_ASM, pro]},
    }
    return guard, keeptip, None


def check_rev_x64_bytes(x64thin, site):
    d = machutil.load_slice(x64thin, X64)
    off = machutil.va2off(d, site)
    actual = d[off:off + 9].hex().upper()
    if not any(actual.startswith(f[:18]) for f in REV_X64_FAMILY):
        die(f"isRevokemsg 序言家族漂移: {actual}（未知形态，防锚误命中人工复核）")


# ---------------------------------------------------------------- update
def derive_update(x64thin, build):
    r = sh([PY, os.path.join(HERE, "locate_update_x64.py"), x64thin])
    if "not found" in (r.stdout + r.stderr):
        return None, "XAppUpdateManager 不存在（该构建更新器走 C++/其他类）"
    entries = []
    m = re.search(r"=== config\.json update target.*?===\s*(\{.*\})\s*$",
                  r.stdout, re.S)
    if m:
        # 145 轮 P3 + 146 轮 T-06：子工具输出格式漂移此前裸 json.loads →
        # traceback；降级为 note（派生其余面继续），尾段附上供人工看。
        # 146 轮 T-06 补 IndexError 入元组：source 无冒号形态时 split(':')[1]
        # 越界，与 KeyError/ValueError 同属「输出格式漂移」。
        try:
            for e in json.loads(m.group(1))["entries"]:
                entries.append({
                    "arch": "x86_64", "addr": e["addr"],
                    "expected": [e["expected"]], "asm": e["asm"],
                    "source": f"wxkeep:objc:{e['source'].split(':', 1)[1]}@{build}"})
            return entries, None
        except (KeyError, IndexError, ValueError) as err:
            return None, f"update JSON 段解析失败（{err}），工具输出尾: {r.stdout[-200:]}"
    # 工具因 problems 退出（无 JSON 段）→ 只收形态良好的 ret 方法行
    for sel, imp, exp in re.findall(
            r"ret  (\S+)\s+imp 0x([0-9A-Fa-f]+) expected ([0-9A-F]+)(?![ 0-9A-Fa-f])", r.stdout):
        entries.append({
            "arch": "x86_64", "addr": format(int(imp, 16), "x"),
            "expected": [exp], "asm": "C3",
            "source": f"wxkeep:objc:{sel}@{build}"})
    note = "访问器对形态不符已跳过（只入 ret 方法）" if entries else "无可用 update 条目"
    return entries or None, note + (f"; 工具输出尾: {r.stdout[-200:]}" if not entries else "")


def derive_update_arm64(armthin, build):
    """update 目标的 arm64 面（65/66 两轮手工跑 locate_update_arm64 + 手工
    拼 JSON，2026-10-19 并进脚本）。策略与 x64 面同构：JSON 段优先，工具因
    problems 退出时只收形态良好的 ret 方法行，类不存在诚实跳过。"""
    r = sh([PY, os.path.join(HERE, "locate_update_arm64.py"), armthin])
    if "not found" in (r.stdout + r.stderr):
        return None, "XAppUpdateManager（arm64）不存在"
    entries = []
    m = re.search(r"=== config\.json update target.*?===\s*(\{.*\})\s*$",
                  r.stdout, re.S)
    if m:
        # 146 轮 T-06：arm64 面此前裸 json.loads/裸取键——子工具输出格式
        # 漂移即 traceback 杀整轮；对齐 x64 面 145 轮的降级语义（note +
        # 输出尾段供人工），捕获元组含 IndexError（source 无冒号形态 split
        # 越界，与 x64 面同型）。
        try:
            for e in json.loads(m.group(1))["entries"]:
                entries.append({
                    "arch": "arm64", "addr": e["addr"],
                    "expected": [e["expected"]], "asm": e["asm"],
                    "source": f"wxkeep:{e['source']}@{build}"})
            return entries, None
        except (KeyError, IndexError, ValueError) as err:
            return None, (f"update arm64 JSON 段解析失败（{err}），"
                          f"工具输出尾: {r.stdout[-200:]}")
    for sel, imp, exp in re.findall(
            r"ret  (\S+)\s+imp 0x([0-9A-Fa-f]+) expected ([0-9A-F]+)(?![ 0-9A-Fa-f])", r.stdout):
        entries.append({
            "arch": "arm64", "addr": format(int(imp, 16), "x"),
            "expected": [exp], "asm": "C0035FD6",
            "source": f"wxkeep:objc:{sel}@{build}"})
    note = "arm64 访问器对形态不符已跳过（只入 ret 方法）" if entries else "无可用 arm64 update 条目"
    return entries or None, note + (f"; 工具输出尾: {r.stdout[-200:]}" if not entries else "")


# ---------------------------------------------------------------- arm64 keeptip（新构建）
def derive_arm64_keeptip(armthin, recipe_name, site):
    geo = ARM64_GEN_KEEPTIP.get(recipe_name)
    if geo is None:
        return None, f"配方 {recipe_name} 无 keeptip 几何"
    off, store_bytes, zero_asm, cbz, flip = geo
    d = machutil.load_slice(armthin, ARM64)
    so = machutil.va2off(d, site + off)
    actual = d[so:so + 4].hex().upper()
    if actual != store_bytes:
        return None, f"arm64 store 字节 {actual} ≠ 家族 {store_bytes}"
    return [
        {"arch": "arm64", "addr": format(site, "x"), "asm": cbz,
         "expected": [cbz, flip]},
        {"arch": "arm64", "addr": format(site + off, "x"), "asm": zero_asm,
         "expected": [store_bytes]},
    ], None


# ---------------------------------------------------------------- 隔离回填
def quarantine_backfill(build, x64thin, armthin):
    cfg_path = os.path.join(ROOT, "config.json")
    cfg = json.load(open(cfg_path))
    v = next((x for x in cfg if x["version"] == build), None)
    if not v:
        return []
    slices = {X64: machutil.load_slice(x64thin, X64),
              ARM64: machutil.load_slice(armthin, ARM64)}
    out = []
    for t in v["targets"]:
        for e in t["entries"]:
            if e.get("expected"):
                continue
            cpu = ARM64 if e["arch"] == "arm64" else X64
            d = slices[cpu]
            off = machutil.va2off(d, int(e["addr"], 16))
            n = len(bytes.fromhex(e["asm"]))
            raw = d[off:off + n] if off is not None else None
            if raw is None or len(raw) != n:
                out.append({"identifier": t["identifier"], "arch": e["arch"],
                            "addr": e["addr"], "error": "读取失败"})
                continue
            out.append({"identifier": t["identifier"], "arch": e["arch"],
                        "addr": e["addr"], "expected": [raw.hex().upper()]})
    return out


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--build", required=True)
    ap.add_argument("--dotted", required=True, help="点分营销版本（CDN 文件名用）")
    ap.add_argument("--new-build", action="store_true",
                    help="目录外新构建（额外派生 arm64 revoke+keeptip）")
    ap.add_argument("--download", action="store_true")
    ap.add_argument("--prune-dmg", action="store_true", help="抽取后删除 dmg（省磁盘）")
    ap.add_argument("--staging-dir", default=os.path.join(ROOT, "var/staging"))
    args = ap.parse_args()

    # 146 轮 T-23：--build 无数字校验——非数字形态会进 Info.plist 注入
    #（CFBundleVersion XML）与 var/wxarm|var/cdn|var/staging 路径拼接
    #（../ 逃逸）。正则门 ^[0-9]+$。
    if not re.fullmatch(r"[0-9]+", args.build):
        sys.exit(f"--build 须为纯数字构建号（得到 {args.build!r}）——"
                 "防 Info.plist 注入/路径逃逸（146 轮 T-23）")
    # 152 轮 lane1 P3-6：--dotted 同门（T-23 只门了 --build）——点分名进
    # var/cdn 路径拼接与 CDN URL，非 [0-9.] 形态可写逃逸路径。
    if not re.fullmatch(r"[0-9.]+", args.dotted):
        sys.exit(f"--dotted 须为点分数字版本（得到 {args.dotted!r}）——"
                 "防路径逃逸（152 轮 lane1 P3-6）")

    # 152 轮（151 day-0 事故代码化收口）：目录外新构建（config.json 无此
    # 版本）而 --new-build 未带 = arm64 keeptip 臂被静默跳过——151 首跑
    # 实录：revoke×3 + update×16 全对而 keeptip 缺 2 条，靠 verify_
    # derivations 对账门才抓到（当时只入台账未改码）。目录内重派生（回填
    # /复验场景）不受影响：config 已有该版本 → 门放行。
    if not args.new_build:
        known = False
        try:
            with open(os.path.join(ROOT, "config.json")) as f:
                known = any(e.get("version") == int(args.build)
                            for e in json.load(f))
        except (OSError, ValueError, json.JSONDecodeError):
            known = False
        if not known:
            sys.exit(f"--new-build 缺失：{args.build} 不在 config.json"
                     "（目录外新构建）——不带该 flag 会静默跳过 arm64 keeptip"
                     " 派生臂（151 轮 day-0 事故同型）。新构建一律带"
                     " --new-build 重跑。")

    os.makedirs(args.staging_dir, exist_ok=True)
    x64thin, armthin = ensure_thins(args.build, args.dotted,
                                    args.download, args.prune_dmg)
    print(f"[{args.build}] 切片就绪")

    staging = os.path.join(args.staging_dir, f"{args.build}.locate.json")
    if os.path.exists(staging):
        os.unlink(staging)
    sites = run_locate(args.build, x64thin, armthin, staging)
    print(f"[{args.build}] locate 命中: " +
          ", ".join(f"{k}=0x{v:x}" for k, v in sorted(sites.items())))

    report = {"build": args.build, "dotted": args.dotted, "notes": []}
    targets = []   # 最终 target 组装（从 locate 产物起步）

    # revoke target（locate 已写 staging；读回并整形）
    located = json.load(open(staging))
    # 145 轮 P3：locate 无产物（staging 空数组）此前 IndexError traceback；
    # 定位失败是 day-0 的常见态（新签名代）——诚实 die 带方向。
    if not located or not located[0].get("targets"):
        die("locate 无产物（staging 为空/无 targets）——新签名代需人工分析"
            "（见 docs/MAINTAINING.md 配方节）")
    rev_t = next((t for t in located[0]["targets"] if t["identifier"] == "revoke"), None)
    if rev_t:
        for e in rev_t["entries"]:
            e["expected"] = [e["expected"]] if isinstance(e["expected"], str) else e["expected"]
        # x64 序言按实读校正：locate 产物带配方常量 expected，序言换代构建
        # （如 270152 SSO 前移）重派生时会回退成通用形态 → 引擎门 FAIL。
        # 白名单门已在 check_rev_x64_bytes 保证形态可信，实读即权威。
        dx = machutil.load_slice(x64thin, X64)
        for e in rev_t["entries"]:
            # 145 轮勘误：entries 的 arch 是字符串 "x86_64"（locate/配方产物
            # 形态），与 machutil.CPU_X86_64（cputype int 0x01000007）恒不等
            # ——实读校正从未生效（270152 代的「已校正」实为手工拼 JSON）。
            if e.get("arch") == "x86_64" and e.get("asm") == REV_X64_ASM:
                off = machutil.va2off(dx, int(e["addr"], 16))
                e["expected"] = [dx[off:off + 9].hex().upper()]
        targets.append(rev_t)
    else:
        rev_t = None

    # guard（并入 revoke target）
    rev_site = sites.get("revoke_x64")
    if rev_site:
        check_rev_x64_bytes(x64thin, rev_site)
        guard, keeptip, err = derive_guard_and_keeptip(x64thin, rev_site)
        if guard:
            if rev_t is None:
                rev_t = {"identifier": "revoke",
                         "binary": "Contents/Resources/wechat.dylib", "entries": []}
                targets.append(rev_t)
            guard.update({
                "arch": "x86_64",
                "source": (f"wxkeep:parse-guard test→xor 翻转（{args.build} 冗余 silent，"
                           "locate_x64_parse_guard 几何派生）")})
            rev_t["entries"].append(guard)
        else:
            report["notes"].append(f"guard/keeptip 未派生: {err}")

        if keeptip:
            kt = {"identifier": "revoke-keeptip",
                  "binary": "Contents/Resources/wechat.dylib", "entries": [
                {"arch": "x86_64", "addr": keeptip["normalize"]["addr"],
                 "asm": keeptip["normalize"]["asm"],
                 "expected": keeptip["normalize"]["expected"],
                 "source": f"wxkeep:{args.build} keeptip——还原 isRevokemsg（解除 silent）"},
                {"arch": "x86_64", "addr": keeptip["store"]["addr"],
                 "asm": keeptip["store"]["asm"],
                 "expected": keeptip["store"]["expected"],
                 "source": (f"wxkeep:{args.build} keeptip——v1语义：parse 内 newmsgid "
                            "转换call置零（expected 按实读字节；家族恒定 E8+store 形态）")},
            ]}
            targets.append(kt)
    else:
        report["notes"].append("revoke_x64 配方未命中（无 guard/keeptip 派生）")

    # update（x64 + arm64 双面；arm64 面缺类/形态不符各自诚实降级）
    upd_entries, upd_note = derive_update(x64thin, args.build)
    upd_arm_entries, upd_arm_note = derive_update_arm64(armthin, args.build)
    upd_entries = (upd_entries or []) + (upd_arm_entries or [])
    if upd_entries:
        targets.append({"identifier": "update",
                        "binary": "Contents/Resources/wechat.dylib",
                        "entries": upd_entries})
    if upd_note:
        report["notes"].append(f"update x64: {upd_note}")
    if upd_arm_note:
        report["notes"].append(f"update arm64: {upd_arm_note}")

    # arm64 keeptip（仅新构建；arm64 revoke 已由 locate 产出）
    if args.new_build:
        arm_recipe = next((k for k in sites if k.startswith("revoke_arm64_gen")
                           and not k.endswith("gen0")), None)
        if arm_recipe:
            kt_arm, err = derive_arm64_keeptip(armthin, arm_recipe, sites[arm_recipe])
            if kt_arm:
                kt = next((t for t in targets if t["identifier"] == "revoke-keeptip"),
                          {"identifier": "revoke-keeptip", "entries": []})
                for e in kt_arm:
                    e["source"] = (f"wxkeep:{args.build} keeptip arm64——"
                                   f"{arm_recipe} 几何派生（cbz 归一 + 存储清零）")
                    kt["entries"].append(e)
                if not any(t is kt for t in targets):
                    targets.append(kt)
            else:
                report["notes"].append(f"arm64 keeptip: {err}")
        else:
            report["notes"].append("arm64 配方未命中（keeptip 未派生）")

    # 隔离回填
    backfill = quarantine_backfill(args.build, x64thin, armthin)
    ok = [b for b in backfill if "expected" in b]
    report["backfill"] = ok
    report["backfill_failed"] = len(backfill) - len(ok)

    report["targets"] = targets
    out = os.path.join(args.staging_dir, f"{args.build}.json")
    # 153 轮 lane④ F-8：staging 产物原子写（崩溃半截 JSON 此前静默留盘，
    # 下轮 merge 以「坏文件跳过」一笔归零整轮派生）。
    machutil.atomic_write(out,
                          json.dumps(report, indent=1, ensure_ascii=False) + "\n")
    os.unlink(staging)

    n = {t["identifier"]: len(t["entries"]) for t in targets}
    print(f"[{args.build}] 派生完成 → {out}")
    print(f"  条目: {n}  隔离回填: {len(report['backfill'])} 条"
          + (f"（失败 {report['backfill_failed']}）" if report["backfill_failed"] else ""))
    for note in report["notes"]:
        print(f"  note: {note}")


if __name__ == "__main__":
    main()
