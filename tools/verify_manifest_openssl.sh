#!/bin/bash
# verify_manifest_openssl.sh — 旁路项①（ROADMAP 72）：用 openssl 独立验证
# manifest 的 Ed25519 签名与受保护文件哈希——完全不经过 CryptoKit，防
# 「Swift 侧自证」（同一实现的可能共因缺陷测不出来）。
#
# 独立性说明：canonical 字节串重算与 sha256 用 python 标准库（OpenSSL 家
# 族实现），签名验证用 openssl pkeyutl（手构 SPKI DER，不从仓库工具导入
# 任何密码学代码）。与 sign_manifest.py 的 PyNaCl / Swift CryptoKit 三方
# 互异。
#
# 用法: bash tools/verify_manifest_openssl.sh [目录=仓库根]
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${1:-$(cd "$HERE/.." && pwd)}"
OPENSSL="${OPENSSL:-openssl}"   # 默认 PATH 里的（本机 OpenSSL 4.x；可覆写

# 149 轮（lane2 P3，T-24 孪生漏网）：/tmp/wxkeep-*.$$ 可预测名 + 失败分支
# 不清扫——sudo 跑本脚本时预置符号链接可劫持重定向写；签名失败 exit 1
# 时三个临时件滞留 /tmp。改 mktemp 私有目录 + trap EXIT 兜底清扫
#（ci.yml manifest-sign 的同款纪律）。
TMPD=$(mktemp -d /tmp/wxkeep-verify.XXXXXXXX)
trap 'rm -rf "$TMPD"' EXIT

cd "$ROOT"
python3 - "$ROOT" > "$TMPD/canonical.bin" <<'EOF'
import base64, json, sys, os
root = sys.argv[1]
m = json.load(open(os.path.join(root, "manifest.json")))
# 152 轮（lane3 P3-1/P3-5）：结构性键门——schema 必须 =1、generated_at
# 必须在场且为非空串。缺失时本投影会产 `"generated_at":null` 而 Swift
# 侧省键——独立验签器（PASS）与 CLI（invalid，152 轮起的结构门）结论
# 相反的第三态分叉。fail-closed 与 Swift verify 同轮收口。
if m.get("schema") != 1 or not isinstance(m.get("generated_at"), str) \
        or not m.get("generated_at"):
    sys.exit("结构性键缺失/不支持（schema=%r generated_at=%r）——"
             "按无效清单拒验" % (m.get("schema"), m.get("generated_at")))
# 与 Manifest.canonicalData / sign_manifest.py 同算法：sort_keys + 紧凑分隔
# 149 轮（T-26 孪生漏网）：ensure_ascii=False——两签署工具 124/146 轮均已
# 改，本独立验签器漏改：未来清单含非 ASCII 字符串时 canonical 不同 →
# 独立复核器自己成了假阴性来源（把维护者引向「清单被改」的错误方向）。
# 151 轮（CI 红实时抓的兄弟位点漏扫——T-26 同款教训第三课）：签名域
# 151 轮起 = base 三键投影（schema/files/generated_at；min_cli 等元数据
# 出域）。canonical 必须与两签署工具同域重算，对全键 dumps 会对 base
# 签名恒「验证失败」（独立复核器自己成了假阴性来源）。
canonical = json.dumps({"schema": m.get("schema"),
                        "generated_at": m.get("generated_at"),
                        "files": m.get("files")},
                       sort_keys=True, separators=(",", ":"),
                       ensure_ascii=False).encode()
sys.stdout.buffer.write(canonical)
EOF

# SPKI（SubjectPublicKeyInfo）Ed25519 DER：302a300506032b6570032100 + pub32
python3 - "$ROOT" > "$TMPD/pub.der" <<'EOF'
import base64, sys
raw = base64.b64decode(open(sys.argv[1] + "/keys/release.pub").read().strip())
assert len(raw) == 32, f"release.pub 非 raw32: {len(raw)}"
sys.stdout.buffer.write(bytes.fromhex("302a300506032b6570032100") + raw)
EOF
tr -d '\n' < "$ROOT/manifest.sig" | base64 -d > "$TMPD/sig.raw"

if "$OPENSSL" pkeyutl -verify -pubin -inkey "$TMPD/pub.der" \
     -sigfile "$TMPD/sig.raw" -rawin -in "$TMPD/canonical.bin" 2>&1 | grep -q "Signature Verified Successfully"; then
  echo "✓ Ed25519 签名验证通过（openssl $(${OPENSSL} version 2>/dev/null || echo '?')，独立于 CryptoKit）"
else
  echo "✗ 签名验证失败"; exit 1
fi

# 受保护文件哈希独立复算（sha256 命令，非 python/非 CryptoKit）。
# WXKEEP_HASH_WARN=1（CI master 腿用）：哈希失配降为 warning——manifest-sign
# 在 CI 之后才重签，push 改 config 的合法窗口里失配是预期（125 续双评审
# P1：硬门会堵死自动重签流）。签名验证（上节）任何环境都是硬门。
python3 - "$ROOT" <<'EOF'
import json, os, subprocess, sys
root = sys.argv[1]
warn_only = os.environ.get("WXKEEP_HASH_WARN") == "1"
m = json.load(open(os.path.join(root, "manifest.json")))
ok = True
for rel, want in sorted(m["files"].items()):
    got = subprocess.run(["shasum", "-a", "256", os.path.join(root, rel)],
                         capture_output=True, text=True).stdout.split()[0]
    mark = "✓" if got == want else ("⚠️" if warn_only else "✗")
    if got != want:
        ok = False
        if warn_only:
            print(f"  ⚠️ {rel}: {got} != {want}（重签窗口内预期失配，warning 态）")
            continue
    print(f"  {mark} {rel}: {got}")
sys.exit(0 if (ok or warn_only) else 1)
EOF
echo "✓ 独立验签完成（签名硬门通过；哈希面按环境严格/警告）"
