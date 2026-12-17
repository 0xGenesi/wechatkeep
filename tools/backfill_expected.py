#!/usr/bin/env python3
"""
backfill_expected.py — 为隔离区条目（缺 expected 溯源字节）回填原始字节。

隔离条目默认被引擎拒写（quarantine）。回填来源：zsbai/wechat-versions 归档的
官方 dmg → 提取 wechat.dylib → 按条目 (arch, addr) 现场读取原始字节。

用法:
  python3 tools/backfill_expected.py --config config.json --limit 3 [--dry-run]
  python3 tools/backfill_expected.py --config config.json --dylib <本地dylib> --version <构建号>
                                     # 后者用于本地验证逻辑（跳过下载）

安全: 只读官方归档与本地 dylib；写回前自动备份 config。
"""
import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request

import machutil

ARCH_CPU = {"arm64": machutil.CPU_ARM64, "x86_64": machutil.CPU_X86_64}

# 官方 CDN 构建归档直链（2026-09-19 发现）：按 营销版本_构建号 归档 dmg，
# 非 XZ、无速率限制——优先于 zsbai（XZ 损坏频发）。覆盖（2026-09-19 全线
# HEAD 实测）：4.1.15 全家族 + 4.1.13 的 .5-.11/.50-.63 段；4.1.13.12-.49
# 段（含 269602）、4.1.12 及更老线 404（回落 zsbai）。
CDN_URL_FMT = ("https://dldir1v6.qq.com/weixin/Universal/Mac/"
               "xWeChatMac_universal_{ver}_{build}.dmg")

# 构建号 → 归档 tag（= 展示版本号）。zsbai 的 DestVersion 字段存的是展示版本
# 而非构建号（实测 4.1.13.63 sidecar），构建号只能挂载 dmg 读 Info.plist。
# 此表使回填无需盲扫 108 个 release：直接下候选 tag 挂载验证即可。
# 4.1.13 线 20 条映射 = 2026-09-19 官方 CDN 归档直链逐一 HEAD 实证
# （xWeChatMac_universal_4.1.13.<N>_<269568+N>.dmg 全线 200/404 核对；
# 早期版本的 269578/579/619 等旧值是从 zsbai DestVersion 猜的邻接映射，
# 实为错位——4.1.13.59 是 269627 的 tag 而非 269579 的）。
# 更老线（4.1.12 及以下）CDN 无归档（2026-09-19 抽测全线 404），hints 仍为
# zsbai 猜测值，含已知自相矛盾（268849/268851 同标 4.1.10.31）——挂载后
# 构建号校验兜底，错 hints 只浪费一次下载。
BUILD_TO_TAG_HINTS = {
    "269631": "4.1.13.63", "269630": "4.1.13.62", "269629": "4.1.13.61",
    "269628": "4.1.13.60", "269627": "4.1.13.59", "269626": "4.1.13.58",
    "269625": "4.1.13.57", "269624": "4.1.13.56", "269622": "4.1.13.54",
    "269621": "4.1.13.53", "269620": "4.1.13.52", "269619": "4.1.13.51",
    "269618": "4.1.13.50", "269579": "4.1.13.11", "269578": "4.1.13.10",
    "269577": "4.1.13.9", "269576": "4.1.13.8", "269575": "4.1.13.7",
    "269574": "4.1.13.6", "269573": "4.1.13.5", "269602": "4.1.13",
    "269341": "4.1.12.53", "269340": "4.1.12.29", "269338": "4.1.12.28",
    "269337": "4.1.12.27", "269335": "4.1.12.26", "269334": "4.1.12.25",
    "269136": "4.1.11.55", "269111": "4.1.11.54", "269110": "4.1.11.53",
    "269079": "4.1.11.52", "269077": "4.1.11.51", "268880": "4.1.10.53",
    "268851": "4.1.10.31", "268850": "4.1.10.24", "268849": "4.1.10.31",
    "268831": "4.1.10.24", "268602": "4.1.9.58", "268601": "4.1.9.57",
    "268599": "4.1.9.31", "268597": "4.1.9.27", "268596": "4.1.9.26",
    "268575": "4.1.9.26", "37342": "4.1.8.106", "37335": "4.1.8.100",
    "37331": "4.1.8.67", "37303": "4.1.8.29", "37293": "4.1.8.28",
}


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def read_bytes_at(slices, arch, addr_hex, count):
    """按段表换算 VA→offset 后读 count 字节（不再依赖 VA==offset 假设——
    那只在 __TEXT 段成立，条目一旦落在 __DATA 即读错字节）。
    slices: machutil.load_slices 的 {cputype: bytes} 缓存。"""
    sb = slices.get(ARCH_CPU.get(arch))
    if sb is None:
        return None
    off = machutil.va2off(sb, int(addr_hex, 16))
    if off is None or off + count > len(sb):
        return None
    return sb[off:off + count]


def archive_releases():
    """优先读随仓库的 tools/archive_index.json（zsbai 历史版本不变，仅新增），
    runner 对外部仓库的 GITHUB_TOKEN 等于匿名（60/h 共享 IP 必 403）。
    缺 index 时才拉 API（GH_TOKEN 环境变量可提供 PAT 级配额）。
    → [(tag, url, digest)]；digest 为 GitHub API 的 "sha256:<hex>"（146 轮
    T-12：zsbai asset 下载校验用；index 老条目无该字段则空串 → 落魔数门）。"""
    idx = os.path.join(os.path.dirname(os.path.abspath(__file__)), "archive_index.json")
    if os.path.exists(idx):
        data = json.load(open(idx))
        print("  归档 index（本地）:", len(data))
        return [(d["tag"], d["url"], d.get("digest", "")) for d in data]
    headers = {"User-Agent": "wxkeep-backfill"}
    if os.environ.get("GH_TOKEN"):
        headers["Authorization"] = f"Bearer {os.environ['GH_TOKEN']}"
    out = []
    for page in (1, 2, 3):
        url = (f"https://api.github.com/repos/zsbai/wechat-versions/releases"
               f"?per_page=100&page={page}")
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "wxkeep-backfill"})
            with urllib.request.urlopen(req, timeout=30) as r:
                rels = json.load(r)
        except Exception as e:
            print(f"  归档列表拉取失败(page {page}): {e}")
            break
        if not rels:
            break
        for rel in rels:
            for a in rel.get("assets", []):
                if a["name"].endswith(".dmg"):
                    out.append((rel["tag_name"], a["browser_download_url"],
                                a.get("digest", "")))
    return out


def verify_dmg_download(path, digest):
    """146 轮 T-12：下载完整性门。digest（GitHub API "sha256:<hex>"）在
    场 → sha256 硬校验；缺席 → 魔数弱校验（xz 流头/UDIF koly 尾块）并在
    日志明示「未校验哈希」。返回 (ok, note)。"""
    if digest:
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        want = digest[7:] if digest.startswith("sha256:") else digest
        if h.hexdigest() != want:
            return False, "sha256 不符（下载损坏）"
        return True, "sha256 校验通过"
    if not machutil.dmg_magic_ok(path):
        return False, "魔数校验失败（非 xz/非 UDIF dmg——半截或内容漂移）"
    return True, "未校验哈希（源无 digest）——已验魔数（xz/koly）"


def decompress_if_xz(path):
    """zsbai 归档的 dmg 是 XZ 重压缩的（省空间）——hdiutil 不识别，先解压。
    返回解压后路径（原文件删除）；非 XZ 原样返回。"""
    with open(path, "rb") as f:
        if f.read(6) != b"\xfd7zXZ\x00":
            return path
    # xz -d 要求 .xz 后缀（"Filename has an unknown suffix"）——重命名再解压
    xz = next((c for c in ("/opt/homebrew/bin/xz", "/usr/local/bin/xz", "/usr/bin/xz")
               if os.path.exists(c)), None)
    if not xz:
        raise RuntimeError("xz 不可用（brew install xz）")
    xzpath = path + ".xz"
    os.rename(path, xzpath)
    out = path  # 解压后恢复原名
    r = subprocess.run([xz, "-dk", xzpath], capture_output=True, text=True)
    if r.returncode != 0:
        os.rename(xzpath, path)
        raise RuntimeError(f"xz 解压失败: {(r.stderr or '')[:120]}")
    os.unlink(xzpath)   # 删 .xz 原件（此前误删刚解压出的 dmg——2026-09 审计修复）
    return out


def mount_read_build_and_extract(dmg_path):
    """挂载 dmg → 读 WeChat.app 的 CFBundleVersion（构建号）→ 拷出 wechat.dylib。
    返回 (dylib_path, build) 或 (None, build) 或 (None, None)。"""
    dmg_path = decompress_if_xz(dmg_path)
    mount = tempfile.mkdtemp(prefix="wxkeep-mount-")
    r = run(["/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly",
             "-mountpoint", mount, dmg_path], timeout=300)
    if r.returncode != 0:
        print(f"      hdiutil 挂载失败: {r.stderr.strip()[:100]}")
        shutil.rmtree(mount, ignore_errors=True)
        return None, None
    try:
        app = None
        dylib = None
        for root, dirs, files in os.walk(mount):
            if "Info.plist" in files and root.endswith(".app/Contents"):
                app = os.path.dirname(root)
            if "wechat.dylib" in files:
                dylib = os.path.join(root, "wechat.dylib")
        build = None
        if app:
            b = run(["/usr/bin/defaults", "read",
                     os.path.join(app, "Info.plist"), "CFBundleVersion"])
            if b.returncode == 0:
                build = b.stdout.strip()
        if not dylib:
            return None, build
        out = tempfile.NamedTemporaryFile(prefix="wxkeep-dylib-", delete=False)
        out.close()
        shutil.copy2(dylib, out.name)
        return out.name, build
    finally:
        run(["/usr/bin/hdiutil", "detach", mount, "-force"], timeout=60)
        shutil.rmtree(mount, ignore_errors=True)   # 152 轮 lane1 P3-2：挂载点目录本体同步清理
        try: os.unlink(dmg_path)
        except FileNotFoundError: pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--config", default="config.json")
    ap.add_argument("--limit", type=int, default=3, help="本次最多处理的构建号数")
    ap.add_argument("--only", help="逗号分隔构建号白名单（133 续实证：268-269 老"
                   "线 8 构建全灭烧 2-3GB/个——3.x/4.0 早期线在 zsbai dated tag，"
                   "用 --only 直达避免降序排序先烧无归档线）")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--dylib", help="本地 dylib（跳过下载，逻辑验证用）")
    ap.add_argument("--version", help="配合 --dylib 指定构建号")
    args = ap.parse_args()

    cfg = json.load(open(args.config))
    # 152 轮 lane1 P2-1：小时级下载循环的陈旧快照整文件回写门——读入后
    # 其他写手（day-0 merge / locate --append）动过 config 则回写前拒写。
    cfg_mtime_ns = machutil.snapshot_mtime_ns(args.config)

    # 收集隔离条目: version -> [(target_idx, entry_idx, arch, addr, asm_len)]
    quarantined = {}
    for vi, v in enumerate(cfg):
        for ti, t in enumerate(v["targets"]):
            for ei, e in enumerate(t["entries"]):
                if not e.get("expected"):
                    quarantined.setdefault(v["version"], []).append((vi, ti, ei, e))

    if not quarantined:
        print("隔离区为空，无需回填")
        return

    print(f"隔离区: {len(quarantined)} 个构建号, "
          f"{sum(len(x) for x in quarantined.values())} 条 entry")

    only = set(args.only.split(",")) if args.only else None
    if only:
        quarantined = {k: v for k, v in quarantined.items() if k in only}
        if not quarantined:
            print("--only 白名单内无隔离条目")
            return
    todo = {}
    if args.dylib and args.version:
        todo[args.version] = args.dylib
    else:
        releases = archive_releases()
        print(f"  归档 release: {len(releases)} 个")
        # tag→build 缓存（.wxkeep-tagmap.json），一次探明终身受用
        cachepath = os.path.join(os.path.dirname(os.path.abspath(args.config)),
                                 ".wxkeep-tagmap.json")
        tagmap = {}
        if os.path.exists(cachepath):
            try:
                tagmap = json.load(open(cachepath))
            except Exception:
                tagmap = {}
        for version in sorted(quarantined, key=lambda x: int(x) if x.isdigit() else 0,
                              reverse=True)[:args.limit]:
            # 候选：缓存命中的 tag 优先，其余按归档顺序（新→旧）
            hit_tag = next((t for t, b in tagmap.items() if b == version), None)
            hint = BUILD_TO_TAG_HINTS.get(version)
            # 提示优先 → 缓存命中 → 提示的邻近 tag；最多 3 个候选（不再全扫 108 个）
            cands = []
            for t in ([hit_tag] if hit_tag else []) + ([hint] if hint and hint != hit_tag else []):
                if t and t not in cands: cands.append(t)
            if hint:
                base = hint.rsplit(".", 1)[0]
                for t, _u, _dg in releases:
                    if t.startswith(base) and t not in cands and len(cands) < 8:
                        cands.append(t)
            # CDN 构建归档直链排最前（hints 给出营销版本即可构造）
            if hint and hint.count(".") >= 2:
                cands.insert(0, "cdn:" + hint)
            candidates = cands
            done = False
            for tag in candidates:
                digest = ""      # CDN 直链无 digest 源——落魔数门（146 轮 T-12）
                if tag.startswith("cdn:"):
                    url = CDN_URL_FMT.format(ver=tag[4:], build=version)
                else:
                    url, digest = next(((u, dg) for t, u, dg in releases if t == tag),
                                       (None, ""))
                if not url:
                    continue
                if tag in tagmap and tagmap[tag] != version and hit_tag is None:
                    continue  # 已知不匹配且非命中项
                dmg = tempfile.NamedTemporaryFile(prefix="wxkeep-", suffix=".dmg", delete=False)
                dmg.close()
                print(f"  [{version}] 尝试 {tag} …")
                try:
                    req = urllib.request.Request(url, headers={"User-Agent": "wxkeep-backfill"})
                    with urllib.request.urlopen(req, timeout=900) as r, open(dmg.name, "wb") as f:
                        # 分时限速（2026-11-05 用户指示）：白天（08:00–23:00
                        # 本地时间）≤3MB/s——整兆带宽挤占正常网络；夜间解除。
                        # 64KB 块 + 节流 sleep 实现。
                        expected = int(r.headers.get("Content-Length") or 0)
                        got = 0
                        pace = 0.0216   # 64KB / 3MB/s
                        hour = time.localtime().tm_hour
                        throttle = 8 <= hour < 23
                        while True:
                            chunk = r.read(65536)
                            if not chunk:
                                break
                            f.write(chunk)
                            got += len(chunk)
                            if throttle:
                                time.sleep(pace)
                    actual = os.path.getsize(dmg.name)
                    if expected and actual != expected:
                        print(f"      下载不完整: {actual}/{expected} 字节，跳过 {tag}")
                        continue
                    print(f"      下载 {actual/1048576:.0f}MB")
                    # 146 轮 T-12：下载完整性门——digest 在场 sha256 硬校验，
                    # 缺席至少魔数校验并明示「未校验哈希」。
                    ok_dl, note_dl = verify_dmg_download(dmg.name, digest)
                    if not ok_dl:
                        print(f"      {note_dl}，跳过 {tag}")
                        continue
                    print(f"      {note_dl}")
                    dylib, build = mount_read_build_and_extract(dmg.name)
                except Exception as e:
                    # 单个归档损坏（XZ corrupt 等）只跳过该候选，不中止整轮
                    print(f"      处理失败，跳过 {tag}: {e}")
                    continue
                finally:
                    # mount 内部已删 dmg；xz 失败路径可能改名为 .xz——全部容错清理
                    for leftover in (dmg.name, dmg.name + ".xz"):
                        try:
                            os.unlink(leftover)
                        except FileNotFoundError:
                            pass
                if build:
                    tagmap[tag] = build
                    json.dump(tagmap, open(cachepath, "w"))
                    print(f"      {tag} 实际构建号 {build}")
                if build == version and dylib:
                    todo[version] = dylib
                    done = True
                    break
                if dylib:
                    os.unlink(dylib)
            if not done:
                print(f"  [{version}] 归档中未找到匹配构建号")

    if args.dry_run:
        print("dry-run: 不写回")
        return

    filled = missed = 0
    for version, dylib in todo.items():
        entries = quarantined.get(version)
        if not entries:
            os.unlink(dylib)   # --dylib 指定的构建无隔离条目：无物可回填
            continue
        slices = machutil.load_slices(dylib)   # 每 dylib 只解析一次，双 arch 共享
        for vi, ti, ei, e in entries:
            count = len(bytes.fromhex(e["asm"]))
            raw = read_bytes_at(slices, e["arch"], e["addr"], count)
            if raw is None:
                print(f"  [{version}] {e['arch']}@{e['addr']}: 读取失败")
                missed += 1
                continue
            cfg[vi]["targets"][ti]["entries"][ei]["expected"] = [raw.hex().upper()]
            # 回填后去掉隔离 note 里这一条的影响（note 保留，版本级重算由 merge 脚本管）
            filled += 1
        os.unlink(dylib)
        print(f"  [{version}] 回填完成")

    # 零回填不写盘：写了就会在 git 里产生 diff，no-op 轮也会被 CI 当成
    # 「有变化」走 commit+push（2026-09 起的每日失败邮件根源）。
    if filled == 0:
        print(f"回填 0 条, 失败 {missed} 条; config 未改动")
        return
    # 152 轮 lane1 P2-1：回写前的陈旧基线门（守卫在备份之后、写盘之前——
    # 备份的是当前磁盘真值，拒写不留新 bak）。
    machutil.stale_write_guard(args.config, cfg_mtime_ns)
    bak = args.config + ".bak." + time.strftime("%Y%m%d%H%M%S")
    shutil.copy(args.config, bak)
    # indent 与仓库 SSOT 写手一致（merge_staging.py / derive_build_from_cdn.py
    # 均为 indent=1）——不一致时一次回填会以纯格式差异重排整个文件
    # 146 轮 T-07：直写改 tmp + os.replace 原子写（merge_staging.py 145 轮
    # 先例）——磁盘满/进程被杀不再留半截 config.json。
    tmp = args.config + ".tmp.backfill"
    with open(tmp, "w") as f:
        json.dump(cfg, f, indent=1, ensure_ascii=False)
    os.replace(tmp, args.config)
    print(f"回填 {filled} 条, 失败 {missed} 条; 备份 {bak}")


if __name__ == "__main__":
    main()
