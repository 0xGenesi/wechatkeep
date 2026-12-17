#!/usr/bin/env python3
"""
sign_manifest.py — 生成并签署发布清单（供应链防篡改，RecallKeeper 模式的开源版）。

清单：manifest.json = 受保护文件的 sha256 集合（config.json / signatures.json 等）
签名：manifest.sig = 对 manifest.json **规范字节串**的 Ed25519 签名（raw, base64）
密钥：openssl 生成的 Ed25519 PEM；公钥的 raw 32 字节 base64 存 keys/release.pub

用法:
  python3 tools/sign_manifest.py --key /path/to/priv.pem            # 签署仓库当前状态
  python3 tools/sign_manifest.py --key ... --dry-run                # 只打印

客户端校验：`wxkeep manifest`（CryptoKit Ed25519，公钥内嵌于二进制 + keys/release.pub）
"""
import argparse, base64, hashlib, json, shutil, subprocess, sys, tempfile, os, time, re

# openssl 可执行解析单点（151 轮 P2：verify_with_key 的 openssl 回落分支
# 此前引用了从未定义的 OPENSSL_FALLBACK——无 PyNaCl 的机器上幂等门
# NameError 裸崩，而该分支的设计语义恰是「验证器不可用 → verdict=None
# → 保守重签」（146 轮 T-13）。命名与 sign_manifest_openssl.py 的
# OPENSSL_BIN 覆写面同源。）
OPENSSL_FALLBACK = os.environ.get("OPENSSL_BIN") or shutil.which("openssl") or "openssl"

PROTECTED = [
    "config.json",
    "signatures.json",
]

def sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()

# PKCS8 Ed25519 DER 恒为 48 字节：302e020100300506032b657004220420 <seed32>。
PKCS8_ED25519_PREFIX = bytes.fromhex('302e020100300506032b657004220420')


def load_seed(pem_path: str) -> bytes:
    """PKCS8 Ed25519 PEM → 32B seed（sign/verify 共用）。旧版 der[-32:] 切片
    恒 32 字节、长度检查形同虚设——传错 PEM 类型（如 RSA/EC）会静默抠出
    32 字节垃圾签出无效签名（2026-09 审计修复；146 轮 T-13 重构提取共用）。"""
    pem = open(pem_path).read()
    b64 = re.sub(r'-----[^-]+-----|\s', '', pem)
    der = base64.b64decode(b64)
    if not der.startswith(PKCS8_ED25519_PREFIX) or len(der) != 48:
        raise ValueError('not an Ed25519 PKCS8 key '
                         '(expect: openssl genpkey -algorithm ed25519)')
    return der[16:48]


def canonical_bytes(manifest: dict) -> bytes:
    """规范字节串：sorted keys、无缩进、紧凑分隔符——与 Swift 侧 canonicalData()
    一致。ensure_ascii=False（124 轮体检 P3）：Swift 侧 canonicalData 用
    JSONSerialization 原生 UTF-8 重序列化——默认 True 的 \\uXXXX 转义在
    非 ASCII 字段（未来中文备注/文件名）上与 Swift 规范形分叉 = 签名恒
    invalid（响亮失败）。ASCII 数据两者等价，现役清单零影响。
    （146 轮 T-26：兄弟实现 sign_manifest_openssl.py 的 canonical 此前漏带
    ensure_ascii=False——两处默认值同步。）"""
    return json.dumps(manifest, sort_keys=True, separators=(',', ':'),
                      ensure_ascii=False).encode()


def sign_with_key(pem_path: str, message: bytes) -> bytes:
    """Ed25519 签名：PyNaCl 优先；ImportError 回落 openssl pkeyutl -rawin
    （macOS 自带 LibreSSL 不支持 -rawin，此路线依赖 brew openssl 3+）。"""
    try:
        from nacl.signing import SigningKey
        return SigningKey(load_seed(pem_path)).sign(message).signature
    except ImportError:
        # 150 轮 P3（供应链卫生）：openssl 承载 -inkey 原钥——解析即回显
        # + OPENSSL_BIN 覆写（对齐 sign_manifest_openssl.py 同名修复）。
        openssl = os.environ.get("OPENSSL_BIN") or shutil.which("openssl") or "openssl"
        print(f"openssl: {openssl}", file=sys.stderr)
        with tempfile.NamedTemporaryFile(delete=False) as tf:
            tf.write(message)
            payload = tf.name
        try:
            return subprocess.run(
                [openssl, 'pkeyutl', '-sign', '-inkey', pem_path, '-rawin', '-in', payload],
                capture_output=True, check=True).stdout
        finally:
            os.unlink(payload)


def verify_with_key(pem_path: str, message: bytes, signature: bytes):
    """旧 sig 对 canonical 字节的可验性（146 轮 T-13 幂等门第二半）。
    → True（验过）/ False（签名无效）/ None（验证器不可用，调用方保守重签）。
    PyNaCl：同钥 VerifyKey 复核。openssl 回落：-pubout 推公钥再
    pkeyutl -verify -rawin；验证器本身不支持 rawin（LibreSSL 等）→ None。"""
    try:
        from nacl.signing import SigningKey
        verify_key = SigningKey(load_seed(pem_path)).verify_key
        try:
            verify_key.verify(message, signature)
            return True
        except Exception:
            return False
    except ImportError:
        td = tempfile.mkdtemp(prefix='wxkeep-verify-')
        try:
            payload = os.path.join(td, 'm.bin')
            sigf = os.path.join(td, 'm.sig')
            pubf = os.path.join(td, 'pub.pem')
            open(payload, 'wb').write(message)
            open(sigf, 'wb').write(signature)
            if subprocess.run([OPENSSL_FALLBACK, 'pkey', '-in', pem_path,
                               '-pubout', '-out', pubf],
                              capture_output=True).returncode != 0:
                return None
            r = subprocess.run([OPENSSL_FALLBACK, 'pkeyutl', '-verify', '-pubin',
                                '-inkey', pubf, '-rawin', '-in', payload,
                                '-sigfile', sigf], capture_output=True)
            if r.returncode == 0:
                return True
            # 「签名无效」与「验证器不支持」区分：rawin 相关报错 → None
            # （保守重签），其余 → False（真无效）。
            err = (r.stderr or b'').lower()
            if b'rawin' in err or b'not supported' in err or b'usage' in err:
                return None
            return False
        finally:
            shutil.rmtree(td, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--key', required=True, help='Ed25519 私钥 PEM 路径')
    ap.add_argument('--root', default='.', help='仓库根目录')
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--min-cli', default=None, metavar='VER',
                    help='清单 min_cli（缺省从 WxkeepCLI.swift SSOT 提取，'
                         '提取失败硬失败——147 续④剥键事故同门）')
    args = ap.parse_args()

    root = os.path.abspath(args.root)

    # 149 轮（lane2 P3，148 只修了 openssl 孪生——双实现行为分叉收口）：
    # 本工具不带 --min-cli 裸跑会静默剥掉清单 min_cli 键（幂等门跳过后照
    # 落盘，stderr 零提示）——147 续④ bot 事故的本地复刻门。缺省走 CI
    # 同款 SSOT 提取（WxkeepVersion.current），失败即退出不裸签。
    min_cli = args.min_cli
    if min_cli is None:
        swift = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                             'Sources', 'wxkeep', 'WxkeepCLI.swift')
        try:
            src = open(swift).read()
        except OSError:
            sys.exit(f'无法读取 {swift}（min_cli SSOT 提取失败）——用 --min-cli 显式指定')
        m = re.search(r'static let current = "([0-9][0-9.]*)"', src)
        if not m:
            sys.exit('无法从 WxkeepCLI.swift 提取版本号（min_cli SSOT）——用 --min-cli 显式指定')
        min_cli = m.group(1)
    if not re.fullmatch(r'[0-9]+(\.[0-9]+)*', min_cli):
        sys.exit(f'--min-cli 须为点分数字版本形（如 0.2.20），得到: {min_cli}')

    files = {}
    for rel in PROTECTED:
        p = os.path.join(root, rel)
        if not os.path.isfile(p):
            sys.exit(f'缺少受保护文件: {rel}')
        files[rel] = sha256_file(p)

    manifest = {
        'schema': 1,
        'generated_at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
        'files': files,
    }
    # 146 安装面：min_cli 进清单（可选键，旧 CLI 解码缺省 nil——向后兼容）。
    # 与 Swift LoadedManifest.minCli / tools 侧 canonical 三方对齐。
    manifest['min_cli'] = min_cli
    # 151 轮（lane1 F-1/F-2 复核拍板）：**签名域 = base 三键投影**
    # （schema/files/generated_at，不含 min_cli 等元数据键）。此前对全键
    # canonical 签名，两个结构性后果：
    #   a) ≤0.2.19 CLI（无 min_cli 字段、无 base 回退）对现役清单恒
    #      invalid = 假篡改指控 + update-data OTA 通道对该人群永久断裂
    #      （149 lane2 只救了新 CLI 侧，旧 CLI 是已发布二进制无从修）；
    #   b) 下一个可选键出现时全键签名会在**全部**现役 CLI 上整代复发
    #      同款假篡改（F-2）。
    # base 签名对两代 CLI 同时成立：旧 CLI 的 canonical 恰等于 base（直验
    # 过）；新 CLI 现役投影失败 → 149 轮 base 回退（过 = 真实清单含未知
    # 可选键）。files 哈希/schema/generated_at 全在 base 内——完整性零
    # 放松；min_cli 是文档化的建议性字段（KEY-ROTATION §8），出签名域
    # 正是「未签名建议字段」既有结论的兑现。
    canonical = canonical_bytes({
        'schema': manifest['schema'],
        'generated_at': manifest['generated_at'],
        'files': manifest['files'],
    })

    try:
        sig = sign_with_key(args.key, canonical)
    except (ImportError, ValueError, subprocess.CalledProcessError) as e:
        sys.exit(f'签名失败: {type(e).__name__}: {e}')

    sig_b64 = base64.standard_b64encode(sig).decode()
    if args.dry_run:
        print(json.dumps(manifest, indent=2))
        print('sig:', sig_b64)
        return

    # 幂等门：受保护文件哈希与现有清单一致 = 数据未变，保留现有清单
    # （generated_at 每次重写都会让 CI 产生空转 bot 提交，迫使下次推送
    # rebase——2026-09-19 连续三轮实历）。
    # 146 轮 T-13：只比哈希不够——旧 manifest.sig 可能是对旧 canonical 字节
    # （旧序列化形）或旧密钥签的，内容没变 ≠ 签名仍有效。补第二半：旧 sig
    # 须能对**现有 manifest.json 的 canonical 字节**验过才跳过，否则重签。
    mpath = os.path.join(root, 'manifest.json')
    sig_path = os.path.join(root, 'manifest.sig')
    try:
        cur = json.load(open(mpath))
        if isinstance(cur, dict) and cur.get('schema') == manifest['schema'] \
                and cur.get('files') == files \
                and cur.get('min_cli') == manifest.get('min_cli'):
            verdict = None
            try:
                old_sig = base64.standard_b64decode(open(sig_path).read().strip())
                # 151 轮：幂等门对 base 投影复核（与签名域同域——151 轮起
                # 签名对 base 三键；对全键 cur 复核会恒 False 造成重签循环）
                verdict = verify_with_key(args.key, canonical_bytes({
                    'schema': cur.get('schema'),
                    'generated_at': cur.get('generated_at'),
                    'files': cur.get('files'),
                }), old_sig)
            except (OSError, ValueError):
                verdict = False   # sig 缺失/不可读/非法 base64 → 重签
            if verdict is True:
                print('清单无变化（哈希一致且旧签名对 canonical 字节可验，保留现有 manifest）')
                for k, v in files.items():
                    print(f'  {k}: {v[:16]}…')
                return
            reason = ('旧签名验证器不可用——保守重签' if verdict is None
                      else '旧签名验不过 canonical 字节（旧序列化形/换钥）')
            print(f'⚠ 哈希一致但{reason}——重签（146 轮 T-13）', file=sys.stderr)
    except (OSError, ValueError):
        pass

    # 146 轮 T-07：manifest.json/manifest.sig 直写非原子（进程被杀/磁盘满
    # 留半截件，且两文件可能只写了一半）——tmp + os.replace 原子写
    # （merge_staging.py 145 轮先例）。
    for path, content in ((mpath, json.dumps(manifest, indent=1,
                                             ensure_ascii=False) + '\n'),
                          (sig_path, sig_b64 + '\n')):
        tmp = path + '.tmp.sign'
        with open(tmp, 'w') as f:
            f.write(content)
        os.replace(tmp, path)
    print('已写 manifest.json + manifest.sig')
    print('受保护文件:')
    for k, v in files.items():
        print(f'  {k}: {v[:16]}…')

if __name__ == '__main__':
    main()
