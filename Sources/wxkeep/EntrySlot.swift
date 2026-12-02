import Foundation

/// T6（94 轮立项）：安装期入口补丁——macOS 27 封死进程内签名页写化
/// （T4/T5 机械定案：mprotect errno 13 / COW 写副本被 CS 击杀）后，
/// runtime hook 的唯一复活路径 = 装机时在磁盘上把 hook 目标函数入口前
/// 12 字节改写为「adrp x16, SLOT; ldr x16, [x16]; br x16」（x16 = linker
/// 惯例 intra-procedure scratch，__objc_stubs 同款），SLOT 落 `__DATA`
/// 段尾文件填充（装机件上可审计的真零区）；runtime dylib 启动时自解码
/// SLOT 地址并把蹦床地址写进去（数据写，合法）。
///
/// 自描述性：入口 12B 即为补丁形态本身——dylib 无需 config 扩展即可识别
/// 补丁态并解码 SLOT；恢复 = 写回 hooks 行 expected 前 12 字节。
enum EntrySlot {
    struct Plan: Equatable {
        let entryVA: UInt64
        let entryFileOffset: Int        // fat 文件绝对偏移（应用补丁处）
        let slotVA: UInt64
        let slotFileOffset: Int         // fat 文件绝对偏移（SLOT 预检/清零处）
        let original12: Data
        let patch12: Data
    }

    enum EntrySlotError: Error, CustomStringConvertible {
        case prologueMismatch(expected: String, actual: String)
        case noTailPadding(need: Int, have: Int)
        case slotUnaligned
        case outOfAdrpRange
        case dataSegmentNotFound

        var description: String {
            switch self {
            case .prologueMismatch(let e, let a):
                return "入口字节与 hooks 行 expected 前 12B 不符（expected \(e.prefix(24)) actual \(a.prefix(24))）——位点漂移或入口补丁已在"
            case .noTailPadding(let need, let have):
                return "__DATA 段尾文件填充不足（需 \(need)B 实得 \(have)B）"
            case .slotUnaligned:
                return "SLOT 未 8 对齐（ldr X 寄存器要求）"
            case .outOfAdrpRange:
                return "SLOT 超出 adrp ±4GB 可达范围"
            case .dataSegmentNotFound:
                return "切片内无 __DATA 段"
            }
        }
    }

    // MARK: - 指令编码（纯函数，golden 向量锁定在测试里）

    /// ADRP Xd, #imm（PC 相对页寻址，±4GB）
    static func encodeAdrp(rd: UInt32, pc: UInt64, target: UInt64) throws -> UInt32 {
        let pcPage = pc & ~UInt64(0xFFF)
        let tPage = target & ~UInt64(0xFFF)
        let diff = Int64(bitPattern: tPage) - Int64(bitPattern: pcPage)
        guard diff % 0x1000 == 0 else { throw EntrySlotError.outOfAdrpRange }
        let pages = diff / 0x1000
        guard pages >= -(1 << 20), pages < (1 << 20) else { throw EntrySlotError.outOfAdrpRange }
        let imm = UInt32(bitPattern: Int32(truncatingIfNeeded: pages)) & 0x1F_FFFF
        let immlo = (imm & 0b11) << 29
        let immhi = (imm >> 2) << 5
        return 0x9000_0000 | immlo | immhi | (rd & 0x1F)
    }

    /// LDR Xt, [Xn, #imm12]（64 位无偏移缩放形式，imm12 按 8 缩放）
    static func encodeLdr64(rt: UInt32, rn: UInt32, byteOffset: UInt64) throws -> UInt32 {
        guard byteOffset % 8 == 0, byteOffset / 8 < 0x1000 else {
            throw EntrySlotError.slotUnaligned
        }
        return 0xF940_0000 | (UInt32(byteOffset / 8) << 10) | ((rn & 0x1F) << 5) | (rt & 0x1F)
    }

    static let brX16: UInt32 = 0xD61F_0200

    /// 从指令流解码 adrp x16 + ldr x16,[x16,#imm] + br x16 → SLOT VA。
    /// runtime dylib 侧同构解码（C 实现）；Swift 版供测试与 CLI 校验。
    static func decodeSlotVA(pc: UInt64, w0: UInt32, w1: UInt32, w2: UInt32) -> UInt64? {
        // adrp x16: bit31=1, bits28-24=10000, Rd=16
        guard (w0 >> 31) == 1, ((w0 >> 24) & 0x1F) == 0x10, (w0 & 0x1F) == 16 else { return nil }
        // ldr x16,[x16,#imm]: 0xF9400000 族, Rn=16, Rt=16
        guard (w1 & 0xFFC0_0000) == 0xF940_0000,
              ((w1 >> 5) & 0x1F) == 16, (w1 & 0x1F) == 16 else { return nil }
        guard w2 == brX16 else { return nil }
        let immlo = (w0 >> 29) & 0x3
        let immhi = (w0 >> 5) & 0x7_FFFF
        var imm = (Int64(immhi) << 2) | Int64(immlo)
        if imm & (1 << 20) != 0 { imm -= (1 << 21) }
        let page = (pc & ~UInt64(0xFFF)) &+ (UInt64(bitPattern: Int64(imm)) << 12)
        let off = UInt64((w1 >> 10) & 0xFFF) << 3
        return page &+ off
    }

    // MARK: - 计划（读取切片，产出补丁字节与文件偏移）

    /// 完整计划：arm64 切片 + hooks 行（hook_off/expected）→ Plan。
    /// 应用：`plan.patch12` 写入 `plan.entryFileOffset`；
    /// 恢复：`plan.original12` 写回同位（或已知补丁态时按行 expected 恢复）。
    /// `slotIndex`：多挂点共用同一填充区时的槽位序（0=主 hook，1=克隆写点
    /// ……每槽 8B，真零验证各自独立；V3-M2 第二挂点引入）。
    /// `file:` 变体（136 轮评审 P3）：单文件多挂点预检（主/克隆/lu/cm 四
    /// 槽）各调一次就各全量读一遍 340MB dylib——`image:` 注入变体供调用方
    /// 一次装载复用（runtime install 预检 ≥9 次全量读 → 1 次）。
    static func planArm64(file url: URL, hookOff: UInt64,
                          expectedHex: String, slotIndex: Int = 0) throws -> Plan {
        try planArm64(image: MachImage(file: url, arch: .arm64),
                      hookOff: hookOff, expectedHex: expectedHex, slotIndex: slotIndex)
    }

    static func planArm64(image: MachImage, hookOff: UInt64,
                          expectedHex: String, slotIndex: Int = 0) throws -> Plan {
        let entry = hookOff
        // 1) 现场字节 == expected 前 12B（原始态门）
        guard let cur = image.bytes(va: entry, count: 12) else {
            throw EntrySlotError.prologueMismatch(expected: expectedHex, actual: "<unreadable>")
        }
        guard let expected = Data(hex: String(expectedHex.prefix(24))) else {
            throw EntrySlotError.prologueMismatch(expected: expectedHex, actual: "expected 非 hex")
        }
        guard cur == expected else {
            throw EntrySlotError.prologueMismatch(
                expected: expected.map { String(format: "%02X", $0) }.joined(),
                actual: cur.map { String(format: "%02X", $0) }.joined())
        }
        // 2) __DATA 段：由任一 segment=="__DATA" 的 section 反查其所属段
        // 142 P3：与 detectPatched/scanTrampolines 的 offset>0 谓词对齐
        // ——首 __DATA section 头 offset=0 时 plan 出的位点 detect 永远
        // 认不得（install 幂等路径死胡同进 prologueMismatch）
        guard let dataSection = image.sections.first(where: { $0.segment == "__DATA" && $0.offset > 0 }) else {
            throw EntrySlotError.dataSegmentNotFound
        }
        guard let seg = image.segments.first(where: {
            // 111 轮修：减法式上界（同 MachImage）——加法式在病态段表下溢出 trap
            dataSection.addr >= $0.vmaddr && dataSection.addr - $0.vmaddr < $0.vmsize
        }) else {
            throw EntrySlotError.dataSegmentNotFound
        }
        // 3) 段内最后 file-backed section 的结尾 → 段文件尾之间的真填充
        let lastEnd = image.sections
            .filter { $0.segment == "__DATA" && $0.offset > 0 }
            // 111 轮修：size 强转前先以文件余量夹取（病态节头防 trap）
            .map { $0.offset + Int(min($0.size, UInt64(max(0, image.data.count - $0.offset)))) }
            .max() ?? 0
        guard lastEnd > 0 else { throw EntrySlotError.noTailPadding(need: 16, have: 0) }
        // 段文件尾 = 切片内下一个 file-backed 段的 fileoff（与切片尾取小）
        let nextFileOff = image.segments
            .map(\.fileoff)
            .filter { $0 > seg.fileoff }
            .min() ?? UInt64(image.data.count)
        let segFileEnd = min(nextFileOff, UInt64(image.data.count))
        // 145 轮 P3（111 轮 L3⑤ 的同型门补全）：detectPatched/scanTrampolines
        // 都有 fileoff ≤ Int.max 门，写侧 planArm64 漏挂——病态段表在
        // Int(seg.fileoff) 处直接 trap（runtime install 预检段崩死、journal
        // 残留）。与姊妹函数同款：先拒病态，抛 dataSegmentNotFound。
        guard seg.fileoff <= UInt64(Int.max) else {
            throw EntrySlotError.dataSegmentNotFound
        }
        let padStart = max(lastEnd, Int(seg.fileoff))
        let pad = Int(segFileEnd) - padStart
        guard pad >= 16 + slotIndex * 8 else {
            throw EntrySlotError.noTailPadding(need: 16 + slotIndex * 8, have: max(pad, 0))
        }
        // 8 对齐向上的 SLOT + 真零验证（不覆盖任何有值数据）；slotIndex
        // 线性推进（每槽 8B）——基址 8 对齐，slotIndex*8 后仍对齐。
        let slotBase = (padStart + 7) & ~7
        let slotOff = slotBase + slotIndex * 8
        guard slotOff + 8 <= segFileEnd else {
            throw EntrySlotError.noTailPadding(need: 8, have: Int(segFileEnd) - slotOff)
        }
        let slotVA = seg.vmaddr + UInt64(slotOff - Int(seg.fileoff))
        guard slotVA % 8 == 0 else { throw EntrySlotError.slotUnaligned }
        guard image.bytes(va: slotVA, count: 8) == Data(repeating: 0, count: 8) else {
            throw EntrySlotError.noTailPadding(need: 8, have: 0)
        }
        // 4) adrp 可达 + 组装 12B 补丁
        _ = try encodeAdrp(rd: 16, pc: entry, target: slotVA)
        var words: [UInt32] = [
            try encodeAdrp(rd: 16, pc: entry, target: slotVA),
            try encodeLdr64(rt: 16, rn: 16, byteOffset: slotVA & 0xFFF),
            brX16,
        ]
        var patch = Data()
        for x in words {
            var le = x.littleEndian
            withUnsafeBytes(of: &le) { patch.append(contentsOf: $0) }
        }
        // 5) 切片相对偏移 → fat 文件绝对偏移（VA==fileoff 的 dylib 上两者同值，
        //    仍走 sliceRelativeOffset 保守换算）
        guard let entryOff = image.sliceRelativeOffset(va: entry),
              let slotOffInSlice = image.sliceRelativeOffset(va: slotVA) else {
            throw EntrySlotError.prologueMismatch(expected: expectedHex, actual: "VA→off 失败")
        }
        let fatEntryOff = image.sliceOffset + entryOff
        let fatSlotOff = image.sliceOffset + slotOffInSlice
        return Plan(entryVA: entry, entryFileOffset: fatEntryOff,
                    slotVA: slotVA, slotFileOffset: fatSlotOff,
                    original12: expected.prefix(12), patch12: patch)
    }

    /// 已补丁态识别：入口 12B 自解码出 SLOT 且 **SLOT 落在 __DATA 段尾填充
    /// 区内**。仅校验指令形态会把任何 `adrp x16/ldr x16/br x16` 三连（__objc_stubs
    /// 的原生形态）误判为已补丁——install 侧因此跳过武装、remove 侧因此走还
    /// 原路径，都是错动作。SLOT VA 的落区校验与 planArm64 同口径。
    static func detectPatched(file url: URL, hookOff: UInt64) -> UInt64? {
        // 136 轮评审 P3：单文件多挂点调用方用 `image:` 变体一次装载复用。
        guard let image = try? MachImage(file: url, arch: .arm64) else { return nil }
        return detectPatched(image: image, hookOff: hookOff)
    }

    static func detectPatched(image: MachImage, hookOff: UInt64) -> UInt64? {
        guard let raw = image.bytes(va: hookOff, count: 12) else { return nil }
        var w: [UInt32] = []
        for i in 0..<3 {
            let b0 = UInt32(raw[i * 4])
            let b1 = UInt32(raw[i * 4 + 1]) << 8
            let b2 = UInt32(raw[i * 4 + 2]) << 16
            let b3 = UInt32(raw[i * 4 + 3]) << 24
            w.append(b0 | b1 | b2 | b3)
        }
        guard let slotVA = decodeSlotVA(pc: hookOff, w0: w[0], w1: w[1], w2: w[2]) else {
            return nil
        }
        // 落区门：SLOT 必须在 __DATA 段尾填充区（lastEnd..段文件尾），且
        // 当前内容为全零（planArm64 的选址不变量——objc_stubs 的 ldr 目标
        // 不会满足这两条）。
        guard let dataSection = image.sections.first(where: { $0.segment == "__DATA" && $0.offset > 0 }),
              let seg = image.segments.first(where: {
                  // 123 轮体检 P2：减法式上界（对齐 planArm64 的 111 轮修——
                  // 加法式在 vmsize 接近 UInt64.max 的病态段表下溢出 trap，
                  // 把「未补丁」判读变成进程崩溃）
                  dataSection.addr >= $0.vmaddr && dataSection.addr - $0.vmaddr < $0.vmsize
              }) else { return nil }
        let lastEnd = image.sections
            .filter { $0.segment == "__DATA" && $0.offset > 0 }
            .map { $0.offset + Int(min($0.size, UInt64(max(0, image.data.count - $0.offset)))) }
            .max() ?? 0
        let nextFileOff = image.segments
            .map(\.fileoff)
            .filter { $0 > seg.fileoff }
            .min() ?? UInt64(image.data.count)
        let segFileEnd = min(nextFileOff, UInt64(image.data.count))
        // 111 轮修（L3⑤）：fileoff 越文件长的病态头使减法下溢/强转 trap——
        // 先拒；上界改减法式（slotVA ≥ seg.vmaddr 由 padStart ≥ fileoff 段
        // 内推导 + 前置命中检查保证，双保险再验一次）。
        guard seg.fileoff <= segFileEnd, seg.fileoff <= UInt64(Int.max),
              Int(seg.fileoff) <= image.data.count else { return nil }
        let padStart = max(lastEnd, Int(seg.fileoff))
        guard slotVA >= seg.vmaddr + UInt64(padStart - Int(seg.fileoff)),
              slotVA >= seg.vmaddr,
              slotVA - seg.vmaddr + 8 <= segFileEnd - seg.fileoff,
              image.bytes(va: slotVA, count: 8) == Data(repeating: 0, count: 8) else {
            return nil
        }
        return slotVA
    }

    // MARK: - 兜底扫描（135 轮体检 P2）

    /// 未知 hook_off 的跳板全扫（remove 的漏还原兜底）：__text 内所有
    /// `adrp x16 / ldr x16,[x16,#imm] / br x16` 三连，其解码 SLOT 落
    /// __DATA 段尾填充区且当前内容全零——与 detectPatched 同落区/零内容
    /// 门（排除 __objc_stubs 原生形态：其 ldr 目标在 GOT/__DATA_CONST，
    /// 非零且不在段尾填充）。hooks 行缺失（工具降级）或行内偏移漂移
    /// （数据修正轮）时，remove 的行驱动还原探不到这些跳板——静默删
    /// dylib 即留「跳板 + 空 SLOT = 撤回解析即崩」必崩态。本扫描把该面
    /// 变成显式失败（调用方回滚主程序保安装态）。
    static func scanTrampolines(file url: URL) throws -> [(hookVA: UInt64, slotVA: UInt64)] {
        let image = try MachImage(file: url, arch: .arm64)
        guard let text = try? image.section("__text") else { return [] }
        guard let dataSection = image.sections.first(where: { $0.segment == "__DATA" && $0.offset > 0 }),
              let seg = image.segments.first(where: {
                  dataSection.addr >= $0.vmaddr && dataSection.addr - $0.vmaddr < $0.vmsize
              }) else { return [] }
        let lastEnd = image.sections
            .filter { $0.segment == "__DATA" && $0.offset > 0 }
            .map { $0.offset + Int(min($0.size, UInt64(max(0, image.data.count - $0.offset)))) }
            .max() ?? 0
        let nextFileOff = image.segments.map(\.fileoff).filter { $0 > seg.fileoff }.min()
            ?? UInt64(image.data.count)
        let segFileEnd = min(nextFileOff, UInt64(image.data.count))
        guard seg.fileoff <= segFileEnd, seg.fileoff <= UInt64(Int.max),
              Int(seg.fileoff) <= image.data.count, lastEnd > 0 else { return [] }
        let padStart = max(lastEnd, Int(seg.fileoff))
        let padStartVA = seg.vmaddr + UInt64(padStart - Int(seg.fileoff))
        let padEndVA = seg.vmaddr + (segFileEnd - seg.fileoff)

        var out: [(hookVA: UInt64, slotVA: UInt64)] = []
        let size = Int(min(text.size, UInt64(image.data.count)))
        let end = min(text.offset + size, image.data.count) - 12
        func le32(_ at: Int) -> UInt32 {
            UInt32(image.data[at]) | UInt32(image.data[at + 1]) << 8
                | UInt32(image.data[at + 2]) << 16 | UInt32(image.data[at + 3]) << 24
        }
        var o = text.offset
        while o <= end {
            // 先比 br x16（每 4B 一次单比较），命中才全套解码——全 __text
            // 扫描的代价面控制在字面量过滤级。
            if le32(o + 8) == brX16 {
                let pc = text.addr + UInt64(o - text.offset)
                if let slot = decodeSlotVA(pc: pc, w0: le32(o), w1: le32(o + 4), w2: brX16),
                   slot >= padStartVA, slot % 8 == 0,
                   slot - padStartVA <= padEndVA - padStartVA - 8,
                   image.bytes(va: slot, count: 8) == Data(repeating: 0, count: 8) {
                    out.append((pc, slot))
                }
            }
            o += 4
        }
        return out
    }
}
