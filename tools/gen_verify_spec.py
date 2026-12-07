#!/usr/bin/env python3
"""
gen_verify_spec.py — 从补丁点自动反解行为验证规格（verify spec）。

对 x64 比较函数（isRevokemsg 同构体）反汇编，自动提取：
  stubs        : 函数 call 的 PLT 桩（ff 25 → GOT 槽），按调用序映射
                 [strlen, memcmp]（第 1 个外部调用取全局常量长度、第 2 个做内容比较）
  zero_regions : movabs 懒初始化写入的字符串槽（mov [rip+X], rax 的 X，清 16 字节）
  probes       : 默认探针集（revokemsg→1 其余→0）

用法: python3 tools/gen_verify_spec.py <thin-x64-dylib> <site-VA-hex> [--variant BUILD]
输出: verify spec JSON（贴进 signatures.json 对应配方的 "verify" 字段；
--variant 则输出 verify_variants 条目形态——stubs/zero_regions 是绝对 VA，
逐构建漂移，新构建一律各自派生变体，不改写 legacy verify）。
"""
import argparse
import json
import sys

import machutil

try:
    from capstone import Cs, CS_ARCH_X86, CS_MODE_64
    from capstone.x86 import X86_OP_IMM
except ImportError:
    sys.exit('需要 capstone: pip3 install capstone')

def va2off(text, va):
    # text = machutil.text_range 的 (addr, size, fileoff) 三元组
    return text[2] + (va - text[0])

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dylib")
    ap.add_argument("site", help="isRevokemsg 位点 VA（hex）")
    ap.add_argument("--variant", metavar="BUILD",
                    help="输出包 verify_variants 条目形态（builds 绑定）")
    args = ap.parse_args()
    d = open(args.dylib, 'rb').read()
    site = int(args.site, 16)
    text = machutil.text_range(d)
    segs = machutil.segments(d)
    def seg_off(va):
        for name, vmaddr, vmsize, fileoff, filesize in segs:
            if vmaddr <= va < vmaddr + vmsize:
                return fileoff + (va - vmaddr)
        return None
    md = Cs(CS_ARCH_X86, CS_MODE_64); md.detail = True

    fn = d[va2off(text, site):va2off(text, site) + 0x120]
    stubs = {}          # stub VA hex -> semantic
    zero = []           # [hexVA, "16"]
    semantic_cycle = ["strlen", "memcmp", "memcmp", "memcmp"]

    # 两遍独立扫描（对同一 Cs 对象嵌套 disasm 会互相干扰迭代状态）
    insns = list(md.disasm(fn, site))

    unknown_stubs = 0   # 149 轮：超语义周期的桩计数（stderr 告警，不入 spec）
    for insn in insns:
        if insn.mnemonic == 'call' and insn.operands and insn.operands[0].type == X86_OP_IMM:
            tgt = insn.operands[0].imm
            toff = seg_off(tgt)   # 段级换算：桩可能位于 __stubs 等 text 外 section
            if toff is None or toff + 6 > len(d): continue
            if d[toff] == 0xFF and d[toff+1] == 0x25:   # PLT 桩
                key = format(tgt, 'X')
                if key not in stubs:
                    # 149 轮（lane3 P3）：fn{n} 形 worker 不认（只 memcmp/
                    # strlen，其余 exit 4 = 整场 verify 永久跳过）——显式
                    # 告警 + 不产出，派生失败可见而非装绿。
                    if len(stubs) < len(semantic_cycle):
                        stubs[key] = semantic_cycle[len(stubs)]
                    else:
                        print(f"⚠ 函数含第 {len(stubs)+1} 个桩 0x{tgt:X}——超出 "
                              f"strlen/memcmp 语义周期（worker 无法重定向，该 spec "
                              f"不可用）；请人工确认语义后手编 spec", file=sys.stderr)
                        unknown_stubs += 1

    for i, insn in enumerate(insns[:-1]):
        # 懒初始化: movabs rax, imm64 紧跟 mov qword [rip+X], rax → X 是字符串槽起点
        if insn.mnemonic == 'movabs' and insn.op_str.startswith('rax,') \
           and insns[i+1].mnemonic == 'mov' and insns[i+1].op_str.startswith('qword ptr [rip'):
            nxt = insns[i+1]
            tgt = nxt.address + nxt.size + nxt.operands[0].mem.disp
            zero.append([format(tgt, 'X'), "16"])

    spec = {
        "stubs": stubs,
        "zero_regions": zero,
        "probes": [["revokemsg", "1"], ["sysmsg", "0"], ["NewMsg", "0"], ["", "0"]],
        "_generated": f"site 0x{site:X} on {args.dylib}"
    }
    if args.variant:
        spec = {"builds": [args.variant], **spec}
    print(json.dumps(spec, indent=2))
    if unknown_stubs:
        print(f"⚠ {unknown_stubs} 个未知桩未入 spec——stubs 不完整，行为验证 "
              f"结论无效，勿入库", file=sys.stderr)

if __name__ == '__main__':
    main()
