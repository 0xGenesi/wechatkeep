import Testing
import Foundation
@testable import wxkeep

/// T6（94 轮）：安装期入口补丁——编码 golden、编解码往返、真切片计划。
/// 机制背景：macOS 27 进程内代码页写化被策略封死（T4/T5 机械定案），
/// 入口补丁在磁盘预置「adrp x16,SLOT; ldr; br」跳板，dylib 启动时数据写
/// SLOT（唯一合法写路径）。判定语义探针（wxprobe）已另测。
struct EntrySlotTests {

    /// 150 轮 P2：真切片存在性/路径改 #filePath 派生绝对路径——相对路径在
    /// 测试进程 cwd ≠ repo 根时静默 skip（历史教训：0.001s 的「通过」全是
    /// 跳过）。CI 腿仍由 .disabled(if: CI) 显式排除，语义不变。
    static var realSlice270135: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("var/wxarm/270135_arm64.dylib").path
    }

    @Test func adrpLdrRoundTrip() throws {
        // 同页/跨页/负偏移/页界四种形态全部往返一致
        let cases: [(pc: UInt64, slot: UInt64)] = [
            (0x4d1f8d8, 0xa24dfc8),          // 270135 实际几何（正向 ~0x55 页）
            (0x1000, 0x2000),                // 相邻页
            (0x2FFF, 0x1000),                // 负向、PC 页内偏移跨页
            (0x8000_0000, 0x7FFF_F000),      // 负向大偏移
        ]
        for c in cases {
            let w0 = try EntrySlot.encodeAdrp(rd: 16, pc: c.pc, target: c.slot)
            let w1 = try EntrySlot.encodeLdr64(rt: 16, rn: 16, byteOffset: c.slot & 0xFFF)
            let back = EntrySlot.decodeSlotVA(pc: c.pc, w0: w0, w1: w1, w2: EntrySlot.brX16)
            #expect(back == c.slot, "round-trip \(c)")
        }
    }

    @Test func adrpEncodingKnownVector() throws {
        // ADRP x16, target：手算向量（immlo/immhi 拆分 + 0x90000000 基）
        // pc=0x4d1f8d8（页 0x4d1f000）→ slot 页 0xa24d000：pages=0x552E
        let w = try EntrySlot.encodeAdrp(rd: 16, pc: 0x4d1f8d8, target: 0xa24d000)
        // imm=0x552E → immlo=0b10(0x552E&3=2)、immhi=0x154B<<5
        #expect(w == 0x9000_0000 | ((0x552E & 3) << 29) | ((0x552E >> 2) << 5) | 16)
        // ldr x16,[x16,#0xfc8]：0xF9400000 | (0x1F9<<10) | (16<<5) | 16
        let l = try EntrySlot.encodeLdr64(rt: 16, rn: 16, byteOffset: 0xfc8)
        #expect(l == 0xF940_0000 | (0x1F9 << 10) | (16 << 5) | 16)
        #expect(EntrySlot.brX16 == 0xD61F_0200)
    }

    @Test func decodeRejectsNonPatchShapes() {
        // 非 adrp/非 ldr x16/非 br 形态一律 nil（dylib 侧识别补丁态的门）
        #expect(EntrySlot.decodeSlotVA(pc: 0x1000, w0: 0x1400_0001, w1: 0xF940_0000 | (16 << 5) | 16, w2: EntrySlot.brX16) == nil)   // b 非 adrp
        #expect(EntrySlot.decodeSlotVA(pc: 0x1000, w0: 0x9000_0000 | 16, w1: 0xF940_0000 | (17 << 5) | 16, w2: EntrySlot.brX16) == nil)   // Rn≠16
        #expect(EntrySlot.decodeSlotVA(pc: 0x1000, w0: 0x9000_0000 | 16, w1: 0xF940_0000 | (16 << 5) | 16, w2: 0xD65F_03C0) == nil)   // ret 非 br x16
    }

    /// 真切片计划（270135 arm64，开发机 var/ 在库时）：SLOT 应落在手算的
    /// __DATA 段尾填充 0xa24dfc8；入口=parse 0x4d1f8d8。
    @Test(.enabled(if: FileManager.default.fileExists(atPath: EntrySlotTests.realSlice270135)),
          .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
    func realSlicePlan270135() throws {
        let url = URL(fileURLWithPath: Self.realSlice270135)
        let plan = try EntrySlot.planArm64(
            file: url, hookOff: 0x4d1f8d8,
            expectedHex: "F85FBCA9F65701A9F44F02A9FD7B03A9")
        #expect(plan.entryVA == 0x4d1f8d8)
        #expect(plan.slotVA == 0xa24dfc8, "SLOT 应为 __DATA 段尾填充 8 对齐位（手算 94 轮）")
        #expect(plan.original12.count == 12)
        // 补丁自解码回 SLOT
        let w: [UInt32] = (0..<3).map { i in
            plan.patch12.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self) }
        }
        #expect(EntrySlot.decodeSlotVA(pc: plan.entryVA, w0: w[0], w1: w[1], w2: w[2]) == plan.slotVA)
        // 已补丁态识别
        #expect(EntrySlot.detectPatched(file: url, hookOff: 0x4d1f8d8) == nil)   // 原始态无补丁
    }

    /// detectPatched 落区门（P2 修复回归）：真补丁态识别 ✓；SLOT 区字节
    /// 非零（非 planArm64 选址不变量）→ 判非补丁。只有指令形态门时，
    /// __objc_stubs 原生三连会被误判成已补丁（install 跳武装/remove 误还原）。
    @Test(.enabled(if: FileManager.default.fileExists(atPath: EntrySlotTests.realSlice270135)),
          .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
    func detectPatchedRegionGateOnRealSlice() throws {
        let src = URL(fileURLWithPath: Self.realSlice270135)
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-eslot-\(UUID().uuidString).dylib")
        try FileManager.default.copyItem(at: src, to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let plan = try EntrySlot.planArm64(
            file: tmp, hookOff: 0x4d1f8d8,
            expectedHex: "F85FBCA9F65701A9F44F02A9FD7B03A9")
        var data = try Data(contentsOf: tmp)
        data.replaceSubrange(plan.entryFileOffset..<plan.entryFileOffset + 12, with: plan.patch12)
        try data.write(to: tmp)
        #expect(EntrySlot.detectPatched(file: tmp, hookOff: 0x4d1f8d8) == plan.slotVA,
                "真补丁态必须识别（SLOT 在段尾填充且内容为零）")

        // SLOT 区被写入非零值（非 planArm64 不变量）→ 指令形态再像也不是补丁
        var corrupted = try Data(contentsOf: tmp)
        corrupted.replaceSubrange(plan.slotFileOffset..<plan.slotFileOffset + 8,
                                  with: Data(repeating: 0xAA, count: 8))
        try corrupted.write(to: tmp)
        #expect(EntrySlot.detectPatched(file: tmp, hookOff: 0x4d1f8d8) == nil,
                "SLOT 内容非零 = 非 planArm64 选址（objc_stubs 的 ldr 目标不满足零内容）")
    }
}

extension EntrySlotTests {
    /// V3-M2-R4：克隆写点第二 SLOT（slotIndex 1）——与主槽同区不相交、
    /// 各自 8B、自解码回各自 SLOT；真切片上 270135 写点几何全链验证。
    @Test(.enabled(if: FileManager.default.fileExists(atPath: EntrySlotTests.realSlice270135)),
          .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
    func cloneSiteSecondSlotPlan270135() throws {
        let url = URL(fileURLWithPath: Self.realSlice270135)
        let main = try EntrySlot.planArm64(
            file: url, hookOff: 0x4d1f8d8,
            expectedHex: "F85FBCA9F65701A9F44F02A9FD7B03A9")
        let clone = try EntrySlot.planArm64(
            file: url, hookOff: 0x4cd5e8c,
            expectedHex: "FFC302D1FC6F05A9FA6706A9F85F07A9", slotIndex: 1)
        #expect(clone.entryVA == 0x4cd5e8c)
        #expect(clone.slotVA == main.slotVA + 8,
                "槽位 1 与槽位 0 相邻（同区 8B 步进）")
        #expect(clone.slotFileOffset == main.slotFileOffset + 8)
        // 双槽自解码回各自 SLOT
        func decode(_ p: EntrySlot.Plan) -> UInt64? {
            let w: [UInt32] = (0..<3).map { i in
                p.patch12.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self) }
            }
            return EntrySlot.decodeSlotVA(pc: p.entryVA, w0: w[0], w1: w[1], w2: w[2])
        }
        #expect(decode(clone) == clone.slotVA)
        #expect(decode(main) == main.slotVA)
        #expect(clone.original12.count == 12)
    }

    /// 135 轮体检 P2 回归锁：兜底跳板全扫——pristine 零命中（objc_stubs
    /// 原生三连被落区/零内容门排除）；打上真补丁后恰好命中该位点；
    /// 还原后回到零命中。remove 的「行缺失/偏移漂移漏还原」面由此可检。
    @Test(.enabled(if: FileManager.default.fileExists(atPath: EntrySlotTests.realSlice270135)),
          .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
    func scanTrampolinesOnRealSlice() throws {
        let src = URL(fileURLWithPath: Self.realSlice270135)
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-scan-\(UUID().uuidString).dylib")
        try FileManager.default.copyItem(at: src, to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        #expect(try EntrySlot.scanTrampolines(file: tmp).isEmpty,
                "pristine 切片零命中（__objc_stubs 等原生形态被落区门排除）")

        let plan = try EntrySlot.planArm64(
            file: tmp, hookOff: 0x4d1f8d8,
            expectedHex: "F85FBCA9F65701A9F44F02A9FD7B03A9")
        var data = try Data(contentsOf: tmp)
        data.replaceSubrange(plan.entryFileOffset..<plan.entryFileOffset + 12, with: plan.patch12)
        try data.write(to: tmp)

        let found = try EntrySlot.scanTrampolines(file: tmp)
        #expect(found.count == 1, "恰好命中补丁位点（objc_stubs 仍被排除）")
        #expect(found.first?.hookVA == 0x4d1f8d8)
        #expect(found.first?.slotVA == plan.slotVA)

        // 还原后回到零命中（remove 的行驱动还原覆盖面 == 扫描可见面）
        var restored = try Data(contentsOf: tmp)
        restored.replaceSubrange(plan.entryFileOffset..<plan.entryFileOffset + 12, with: plan.original12)
        try restored.write(to: tmp)
        #expect(try EntrySlot.scanTrampolines(file: tmp).isEmpty)
    }

    /// 108 轮 P0 数据回归：knownHooks 270135 行的 clone_expected 必须与
    /// pristine 切片 0x4cd5e8c 处的**完整 16B**逐字节一致——12B 行会让补丁态
    /// 蹦床把 4B 零当第 4 指令重放（UDF#0 = 首次撤回写点调用即 SIGILL）。
    /// 数据与二进制的一致性在此锁死，杜绝「行缩回 12B」的回归。
    @Test(.enabled(if: FileManager.default.fileExists(atPath: EntrySlotTests.realSlice270135)),
          .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
    func cloneRowMatchesPristineSlice16B() throws {
        guard let row = RuntimeConfig.knownHooks.first(where: {
            $0.build == "270135" && $0.arch == "arm64" }) else {
            Issue.record("270135 arm64 行缺失")
            return
        }
        let exp = try #require(row.clone_expected)
        #expect(exp.count == 32, "clone_expected 必须恰 16B（32 hex）——实际 \(exp.count/2)B")
        let url = URL(fileURLWithPath: Self.realSlice270135)
        let image = try MachImage(file: url, arch: .arm64)
        let real = try #require(image.bytes(va: 0x4cd5e8c, count: 16))
        #expect(real.hexUppercase == exp.uppercased(),
                "行字节与 pristine 切片不一致：行=\(exp) 实=\(real.hexUppercase)")
    }
}

// MARK: - 136 轮：image 注入变体与 file 变体等价（单实例复用回归锁）

extension EntrySlotTests {
    /// runtime install 预检（≥9 次全量读 → 1 次）的重构锁：`image:` 注入
    /// 变体与 `file:` 变体对同一切片产出恒等 Plan / 同一 detect 判读。
    @Test(.enabled(if: FileManager.default.fileExists(atPath: EntrySlotTests.realSlice270135)),
          .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
    func imageInjectionMatchesFileVariant() throws {
        let url = URL(fileURLWithPath: Self.realSlice270135)
        let expected = "F85FBCA9F65701A9F44F02A9FD7B03A9"
        let fromFile = try EntrySlot.planArm64(file: url, hookOff: 0x4d1f8d8, expectedHex: expected)
        let image = try MachImage(file: url, arch: .arm64)
        // 同参对比（slotIndex 会按设计推进 SLOT 位——等价性断言必须同参）
        let fromImage = try EntrySlot.planArm64(
            image: image, hookOff: 0x4d1f8d8, expectedHex: expected, slotIndex: 0)
        #expect(fromImage.entryVA == fromFile.entryVA)
        #expect(fromImage.entryFileOffset == fromFile.entryFileOffset)
        #expect(fromImage.slotVA == fromFile.slotVA)
        #expect(fromImage.slotFileOffset == fromFile.slotFileOffset)
        #expect(fromImage.patch12 == fromFile.patch12)
        #expect(fromImage.original12 == fromFile.original12)
        // detect 判读恒等（原始态双双 nil）
        #expect(EntrySlot.detectPatched(image: image, hookOff: 0x4d1f8d8) == nil)
        #expect(EntrySlot.detectPatched(file: url, hookOff: 0x4d1f8d8) == nil)
    }
}
