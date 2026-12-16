#!/usr/bin/env python3
"""sign_manifest_openssl.py — OpenSSL 3.x/4.x Ed25519 路线的 manifest 签署。

来源：76 轮实验 staging（var/ab/sign_manifest_openssl.py 正化入库，原工件
保留 var/ab/）。定位 = tools/sign_manifest.py 的无 PyNaCl 环境替代
（本机 var/venv 无 pynacl，openssl 4.0.3 可用）：产出字节兼容——同
schema/规范字节串/签名格式，二者可互换使用。76 轮 var/ab/t{1,2,3}/ 双架构
staging 四件套即本工具产出。

语义（与 tools/sign_manifest.py 一致）：
  manifest.json = 受保护文件（config.json/signatures.json）的 sha256 集合
  manifest.sig = 对 manifest.json **规范字节串**（sort_keys+紧凑分隔符）
                 的 Ed25519 签名（raw, base64 单行）
  密钥 = PKCS8 Ed25519 PEM（openssl 生成的标准形，SEED 提取走固定 DER 前缀）

用法:
  python3 tools/sign_manifest_openssl.py --key keys/priv.pem            # 签署仓库根
  python3 tools/sign_manifest_openssl.py --key ... --root var/ab/t1     # 签署 staging 目录
客户端校验：`wxkeep manifest` / tools/verify_manifest_openssl.sh（三方互证）。
"""
import argparse, base64, hashlib, json, os, re, shutil, subprocess, sys, tempfile, time

# 150 轮 P3（供应链卫生）：openssl 承载 -inkey 原钥——PATH 劫持（恶意
# shim / wrapped openssl）= 发布根钥整把外泄。解析即回显 + OPENSSL_BIN
# 覆写：输出里恒有实际使用的二进制路径（CI 日志可审计），劫持形态从
# 静默变可见。verify_manifest_openssl.sh 的 OPENSSL 环境变量同名对齐。
OPENSSL = os.environ.get("OPENSSL_BIN") or shutil.which("openssl") or "openssl"
print(f"openssl: {OPENSSL}", file=sys.stderr)

PROTECTED = ["config.json", "signatures.json"]
PKCS8_PREFIX = bytes.fromhex('302e020100300506032b657004220420')


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def pem_seed(pem_path):
    pem = open(pem_path).read()
    b64 = re.sub('-----[^-]+-----|\\s', '', pem)
    der = base64.b64decode(b64)
    assert der[:len(PKCS8_PREFIX)] == PKCS8_PREFIX, 'not PKCS8 Ed25519'
    return der[len(PKCS8_PREFIX):]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--key', required=True, help='Ed25519 私钥 PEM 路径（PKCS8）')
    ap.add_argument('--root', default='.', help='待签署目录（含受保护文件）')
    ap.add_argument('--min-cli', default=None, metavar='VER',
                    help='清单 min_cli（缺省从 WxkeepCLI.swift SSOT 提取，'
                         '提取失败硬失败——147 续④剥键事故同门）')
    args = ap.parse_args()
    root = os.path.abspath(args.root)

    # 148 轮（147 续④同门）：本工具此前不携带 min_cli——本地按 merge_staging
    # 提示语跑一次重签就会把清单里的 min_cli 剥掉（CLI 落后提示面失明）。
    # 缺省走 CI 同款 SSOT 提取（WxkeepVersion.current），失败即退出不裸签。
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

    files = {rel: sha256_file(os.path.join(root, rel)) for rel in PROTECTED}
    manifest = {'schema': 1, 'generated_at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()),
                'files': files, 'min_cli': min_cli}
    # 146 轮 T-26：canonical 规范形补 ensure_ascii=False——兄弟实现
    # sign_manifest.py 在 124 轮已改（Swift JSONSerialization 对齐），本处
    # 默认 True 未同步：非 ASCII 字段上两工具签出不同字节 = 签名互不兼容。
    # 151 轮（lane1 F-1/F-2 同步）：签名域 = **base 三键投影**（无 min_cli
    # 等元数据）——与 sign_manifest.py 同轮切换。全键签名曾使 ≤0.2.19 CLI
    # 的 update-data 恒 invalid（假篡改+OTA 断），且下一个可选键会让全部
    # 现役 CLI 整代复发；base 签名对两代 CLI 同时成立（旧 CLI 直验过、
    # 新 CLI 走 149 轮 base 回退），完整性零放松。
    canonical = json.dumps({'schema': manifest['schema'],
                            'generated_at': manifest['generated_at'],
                            'files': manifest['files']},
                           sort_keys=True, separators=(',', ':'),
                           ensure_ascii=False).encode()
    # 钥型校验（错钥早失败，防静默垃圾签名）——openssl 3/4 的 pkeyutl 支持
    # -rawin Ed25519，直接用原钥签名；不重建临时 PEM（源文件也不得出现
    # PEM 头字面量——CI 的私钥材料防泄漏门会拦，2026-10-26 实历）。
    pem_seed(args.key)

    # 幂等门（146 轮 T-13 同轮扫兄弟位点，与 sign_manifest.py 同语义）：
    # 哈希一致 **且** 旧 sig 对现有 manifest.json 的 canonical 字节可验才跳过
    # 重签；验不过（旧 canonical 形/换钥）或验证器不可用 → 保守重签。
    mpath = os.path.join(root, 'manifest.json')
    sig_path = os.path.join(root, 'manifest.sig')
    try:
        cur = json.load(open(mpath))
        if isinstance(cur, dict) and cur.get('schema') == manifest['schema'] \
                and cur.get('files') == files \
                and cur.get('min_cli') == manifest.get('min_cli'):
            cur_canonical = json.dumps({'schema': cur.get('schema'),
                                        'generated_at': cur.get('generated_at'),
                                        'files': cur.get('files')},
                                       sort_keys=True, separators=(',', ':'),
                                       ensure_ascii=False).encode()
            verdict = None
            try:
                old_sig = base64.b64decode(open(sig_path).read().strip())
                verdict = verify_openssl(args.key, cur_canonical, old_sig)
            except (OSError, ValueError):
                verdict = False   # sig 缺失/非法 base64 → 重签
            if verdict is True:
                print(f'清单无变化（哈希一致且旧签名可验，保留 {root} 现有 manifest）')
                return
            reason = ('旧签名验证器不可用（LibreSSL？）——保守重签' if verdict is None
                      else '旧签名验不过 canonical 字节（旧序列化形/换钥）')
            print(f'⚠ 哈希一致但{reason}（146 轮 T-13）', file=sys.stderr)
    except (OSError, ValueError):
        pass

    # openssl 4.1.0 起 pkeyutl 对 -in /dev/stdin 走 mmap，管道不可映射即
    # 「failed to use memory-mapped file」（2026-12-02 实证）——落临时文件
    # 再签，3.x 老路径同样兼容。
    with tempfile.NamedTemporaryFile(delete=False) as tf:
        tf.write(canonical)
        to_sign = tf.name
    try:
        p = subprocess.run([OPENSSL, 'pkeyutl', '-sign', '-inkey', args.key,
                            '-rawin', '-in', to_sign],
                           capture_output=True, check=True)
    finally:
        os.unlink(to_sign)
    sig = base64.b64encode(p.stdout).decode()
    # 146 轮 T-07/T-13 同轮：manifest.json/manifest.sig 直写改 tmp+os.replace
    # 原子写（merge_staging.py 145 轮先例；sign_manifest.py 同轮已改）。
    for path, content in ((mpath, json.dumps(manifest, indent=1,
                                              ensure_ascii=False) + '\n'),
                          (sig_path, sig + '\n')):
        tmp = path + '.tmp.sign'
        with open(tmp, 'w') as f:
            f.write(content)
        os.replace(tmp, path)
    print(f'manifest.json + manifest.sig written to {root}')
    print(f'  config.json    {files["config.json"][:16]}…')
    print(f'  signatures.json {files["signatures.json"][:16]}…')


def verify_openssl(pem_path, message, signature):
    """旧 sig 对 canonical 字节的 openssl 验签（146 轮 T-13 兄弟位点）。
    → True / False（签名无效）/ None（验证器不可用——如 LibreSSL 无 -rawin，
    调用方保守重签）。"""
    td = tempfile.mkdtemp(prefix='wxkeep-openssl-verify-')
    try:
        payload = os.path.join(td, 'm.bin')
        sigf = os.path.join(td, 'm.sig')
        pubf = os.path.join(td, 'pub.pem')
        open(payload, 'wb').write(message)
        open(sigf, 'wb').write(signature)
        if subprocess.run([OPENSSL, 'pkey', '-in', pem_path,
                           '-pubout', '-out', pubf],
                          capture_output=True).returncode != 0:
            return None
        r = subprocess.run([OPENSSL, 'pkeyutl', '-verify', '-pubin',
                            '-inkey', pubf, '-rawin', '-in', payload,
                            '-sigfile', sigf], capture_output=True)
        if r.returncode == 0:
            return True
        err = (r.stderr or b'').lower()
        if b'rawin' in err or b'not supported' in err or b'usage' in err:
            return None
        return False
    finally:
        import shutil
        shutil.rmtree(td, ignore_errors=True)


if __name__ == '__main__':
    main()
