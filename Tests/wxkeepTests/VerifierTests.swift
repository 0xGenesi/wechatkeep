import Foundation
import Testing
@testable import wxkeep

/// Behavioral-verifier tests against a synthetic mini image (no Mach-O
/// structure needed — the worker maps the whole file with VA == file offset).
/// The worker host is the built wxkeep binary (the test runner has no
/// __verify-worker dispatch). Skipped only where the real worker probe says
/// executable memory is unavailable (arm64 uses MAP_JIT, so stock machines
/// qualify; hardened runtime without the JIT entitlement does not).
struct VerifierTests {
    /// Behavioral-mapping gate keyed on a REAL worker probe, not boot-arg
    /// archaeology: spawn `__verify-worker` once on a ret-only blob — exit 0
    /// means this environment can map executable memory (arm64 takes the
    /// MAP_JIT route — entitlement-free for non-hardened processes; x64 maps
    /// RWX directly). Exit 126 = environment refused → skip.
    /// Static-let: the probe spawns one process; memoize for the whole run.
    private static let workerProbeBlocked: Bool = {
        guard let bin = wxkeepBinary else { return true }
        return !Verifier.workerCanExecute(binary: bin)
    }()

    private static var environmentUnsuitable: Bool {
        VerifierTests.wxkeepBinary == nil || VerifierTests.workerProbeBlocked
    }

    private static let hostIsARM64: Bool = Verifier.ImageArch.host == .arm64

    private static let hostIsNotARM64: Bool = !hostIsARM64

    private static var wxkeepBinary: URL? {
        // Tests/wxkeepTests/VerifierTests.swift → repo root → .build/debug/wxkeep
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = here.appendingPathComponent(".build/debug/wxkeep")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// isRevokemsg-shaped synthetic function (semantics mirror the real one):
    ///   fn(arg): strlen(GLOBAL) == arg.ssoSize && memcmp(arg.data, GLOBAL, len) == 0
    /// Two PLT stubs (strlen@0x140, memcmp@0x150) through junk GOT slots
    /// (0x180/0x188) — redirection is load-bearing; GLOBAL "revokems" @0x200.
    private func miniImage() -> Data {
        var blob = Data(count: 0x400)
        func emit(_ off: Int, _ bytes: [UInt8]) { blob.replaceSubrange(off..<off + bytes.count, with: Data(bytes)) }
        func rel32(_ from: Int, _ to: Int) -> [UInt8] {
            withUnsafeBytes(of: Int32(to - from).littleEndian) { Array($0) }
        }
        emit(0x100, [0x53])                              // push rbx
        emit(0x101, [0x48, 0x89, 0xFB])                  // mov rbx, rdi
        emit(0x104, [0x48, 0x8D, 0x3D] + rel32(0x10B, 0x200))  // lea rdi,[rip+GLOBAL]
        emit(0x10B, [0xE8] + rel32(0x110, 0x140))        // call strlen-stub
        emit(0x110, [0x8A, 0x0B])                        // mov cl, byte [rbx]
        emit(0x112, [0xC0, 0xE9, 0x01])                  // shr cl, 1
        emit(0x115, [0x48, 0x0F, 0xBE, 0xC9])            // movsx rcx, cl
        emit(0x119, [0x48, 0x39, 0xC8])                  // cmp rax, rcx
        emit(0x11C, [0x75, 0x1A])                        // jne ret0 (0x138)
        emit(0x11E, [0x48, 0x8D, 0x7B, 0x01])            // lea rdi, [rbx+1]
        emit(0x122, [0x48, 0x8D, 0x35] + rel32(0x129, 0x200))  // lea rsi,[rip+GLOBAL]
        emit(0x129, [0x48, 0x89, 0xC2])                  // mov rdx, rax
        emit(0x12C, [0xE8] + rel32(0x131, 0x150))        // call memcmp-stub
        emit(0x131, [0x85, 0xC0])                        // test eax, eax
        emit(0x133, [0x0F, 0x94, 0xC0])                  // sete al
        emit(0x136, [0x5B, 0xC3])                        // pop rbx; ret
        emit(0x138, [0x31, 0xC0, 0x5B, 0xC3])            // ret0: xor eax; pop; ret
        emit(0x140, [0xFF, 0x25] + rel32(0x146, 0x180))  // jmp [rip+GOT1]
        emit(0x150, [0xFF, 0x25] + rel32(0x156, 0x188))  // jmp [rip+GOT2]
        emit(0x180, [0xDE, 0xAD, 0xBE, 0xEF, 0x0B, 0xAD, 0xF0, 0x0D])
        emit(0x188, [0xEF, 0xBE, 0xAD, 0xDE, 0xD0, 0x0F, 0xAA, 0x0E])
        emit(0x200, Array("revokems\0".utf8))
        return blob
    }

    private var spec: Verifier.VerifySpec {
        .init(stubs: ["140": "strlen", "150": "memcmp"],
              zeroRegions: [["1C0", "16"]],
              probes: [["revokems", "1"], ["other", "0"], ["", "0"]])
    }

    @Test(.disabled(if: VerifierTests.environmentUnsuitable || VerifierTests.hostIsARM64,
                   "x86_64 host required — this fixture is raw x64 code; the worker executes it natively"))
    func pristineImageClassifiesCorrectly() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let dylib = work.appendingPathComponent("mini.bin")
        try miniImage().write(to: dylib)

        let results = try Verifier.run(binary: dylib, targetVA: 0x100, spec: spec,
                                       executable: Self.wxkeepBinary)
        #expect(results.map(\.returned) == [true, false, false])
        #expect(Verifier.verdict(results: results, spec: spec, state: .pristine) == nil)
    }

    @Test(.disabled(if: VerifierTests.environmentUnsuitable || VerifierTests.hostIsARM64,
                   "x86_64 host required — this fixture is raw x64 code; the worker executes it natively"))
    func patchedImageNeutralized() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var blob = miniImage()
        blob.replaceSubrange(0x100..<0x103, with: Data([0x31, 0xC0, 0xC3]))  // xor eax,eax; ret
        let dylib = work.appendingPathComponent("mini-patched.bin")
        try blob.write(to: dylib)

        let results = try Verifier.run(binary: dylib, targetVA: 0x100, spec: spec,
                                       executable: Self.wxkeepBinary)
        #expect(results.map(\.returned) == [false, false, false])
        #expect(Verifier.verdict(results: results, spec: spec, state: .patched) == nil)
    }

    @Test func verdictFlagsIneffectivePatch() {
        let spec2 = Verifier.VerifySpec(stubs: [:], zeroRegions: [], probes: [["revokems", "1"]])
        let bad = [Verifier.ProbeResult(text: "revokemsg", returned: true)]
        let failure = Verifier.verdict(results: bad, spec: spec2, state: .patched)
        #expect(failure != nil)
    }

    /// 探针跳过（skip）不再造成错位比较（P1 修复回归）：位置 zip 会把
    /// skip 行之后的结果整体前移一格——期望 A 配上结果 B。文本对位 + 未
    /// 执行豁免后，skip 行既不参与比较也不挤占他人的对位槽。
    @Test func verdictToleratesSkippedProbeWithoutShift() {
        let spec = Verifier.VerifySpec(stubs: [:], zeroRegions: [],
                                       probes: [["revokemsg", "1"], ["plain", "0"], ["other", "1"]])
        let results = [
            Verifier.ProbeResult(text: "revokemsg", returned: true),
            Verifier.ProbeResult(text: "plain", returned: false, executed: false),   // skip
            Verifier.ProbeResult(text: "other", returned: true),
        ]
        // 旧行为：plain 的位置滑到 other 上（plain=false 对 expected=nil 豁免、
        // other=true 对上 plain 的 0 → mismatch 假阴转假阳）；文本对位后无错配
        #expect(Verifier.verdict(results: results, spec: spec, state: .pristine) == nil)
        #expect(Verifier.verdictPredicate(results: results, spec: spec) == nil)
        // 乱序到达同样按文本对位
        #expect(Verifier.verdict(results: results.reversed(), spec: spec, state: .pristine) == nil)
    }

    /// arm64 worker 崩溃属环境受限（良性，不阻塞）：CI macos-15 全绿、真机
    /// （更新 macOS）SIGBUS 实测——arm64 探针语义是加成项，字节级 strict
    /// verify 才是补丁效果证明。数据类错误（mismatch/specRejected）仍异常。
    @Test func arm64WorkerFailureBenignity() {
        #expect(Verifier.arm64WorkerFailureIsBenign(.workerCrashed(signal: 10)))
        #expect(Verifier.arm64WorkerFailureIsBenign(.environmentBlocked))
        #expect(!Verifier.arm64WorkerFailureIsBenign(.mismatch(detail: "x")))
        #expect(!Verifier.arm64WorkerFailureIsBenign(.specRejected("x")))
        #expect(!Verifier.arm64WorkerFailureIsBenign(.archMismatch(image: "a", host: "b")))
    }

    /// 越界 stub VA 的优雅跳过：旧构建的 verify spec 用在新（更小）镜像上时
    /// stub VA 落在映射外——修复前 worker 越界读 → SIGSEGV → 被判读成
    /// workerCrashed「函数摸了未建模状态」（排障方向被带偏）；后经 exit(3)
    /// specRejected（仍是报错）演进为 exit(4) specNotApplicable：spec 绑定
    /// 单一构建家族，不适用 = 跳过语义，对所有架构一致。
    @Test(.disabled(if: VerifierTests.environmentUnsuitable || VerifierTests.hostIsARM64,
                   "x86_64 host required — this fixture is raw x64 code; the worker executes it natively"))
    func outOfBoundsStubVAIsSpecNotApplicableNotCrash() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-oob-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let dylib = work.appendingPathComponent("mini-oob.bin")
        try miniImage().write(to: dylib)   // 0x400 字节

        let badSpec = Verifier.VerifySpec(
            stubs: ["3FFFF0": "strlen"],   // stub VA 超出映射（0x400）
            zeroRegions: [], probes: [["revokems", "1"]])
        do {
            _ = try Verifier.run(binary: dylib, targetVA: 0x100, spec: badSpec,
                                 executable: Self.wxkeepBinary)
            Issue.record("expected specNotApplicable for out-of-bounds stub VA")
        } catch let e as Verifier.VerifyError {
            guard case .specNotApplicable = e else {
                Issue.record("wrong error: \(e) — must be specNotApplicable, not a crash")
                return
            }
        }
    }

    /// 适用范围门（集成，269631 实测链的回归锁）：spec 桩 VA 指向非桩字节
    /// （此处为 GLOBAL "revokems"）时，worker 必须 exit(4) = specNotApplicable，
    /// 而非旧实现的静默跳过重定向（GOT 槽留 chained-fixup 原始值 → 调用即
    /// SIGSEGV → 被误判读成「函数摸了未建模状态」）。
    @Test(.disabled(if: VerifierTests.environmentUnsuitable || VerifierTests.hostIsARM64,
                   "x86_64 host required — this fixture is raw x64 code; the worker executes it natively"))
    func foreignStubShapeIsSpecNotApplicable() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-fgn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let dylib = work.appendingPathComponent("mini-foreign.bin")
        try miniImage().write(to: dylib)

        let foreignSpec = Verifier.VerifySpec(
            stubs: ["200": "strlen"],   // 0x200 = "revokems\0"，非 ff 25 形态
            zeroRegions: [], probes: [["revokems", "1"]])
        do {
            _ = try Verifier.run(binary: dylib, targetVA: 0x100, spec: foreignSpec,
                                 executable: Self.wxkeepBinary)
            Issue.record("expected specNotApplicable for a stub VA that is not a PLT stub")
        } catch let e as Verifier.VerifyError {
            guard case .specNotApplicable = e else {
                Issue.record("wrong error: \(e) — must be specNotApplicable, not a crash")
                return
            }
        }
    }

    // MARK: - arm64 decoders (pure logic — runs on any host arch)

    @Test func arm64StubSlotDecodeMatchesGroundTruth() {
        // 270100 strlen 桩 @0x6FD28EC 的真实 12 字节（adrp x16,0x998c000;
        // ldr x16,[x16,#0x1e0]; br x16）→ GOT 槽 0x998C1E0。
        let bytes: [UInt8] = [0xD0, 0x4D, 0x01, 0xD0, 0x10, 0xF2, 0x40, 0xF9, 0x00, 0x02, 0x1F, 0xD6]
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0x6FD2_8EC, bytes: bytes) == 0x998C_1E0)
        // memcmp 桩 @0x6FD1D70 → 0x998B000 + 0x9B0
        let m: [UInt8] = [0xD0, 0x4D, 0x01, 0xD0, 0x10, 0xDA, 0x44, 0xF9, 0x00, 0x02, 0x1F, 0xD6]
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0x6FD1_D70, bytes: m) == 0x998B_9B0)
        // 形态守卫：垃圾字节必须拒绝（坏 spec 静默跳过 = 槽位留原始值必崩）
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0, bytes: [UInt8](repeating: 0, count: 12)) == nil)
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0, bytes: [0xFF, 0x25]) == nil)
        // Rd 守卫：非 x16 目标寄存器的同形态指令不是桩（防误匹配无关
        // adrp+ldr 对——重定向会写坏无辜数据）
        var wrongAdrpRd = m
        wrongAdrpRd[0] = m[0] | 1                          // adrp x17（Rd 0x10→0x11）
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0x6FD1_D70, bytes: wrongAdrpRd) == nil)
        var wrongLdrRt = m
        wrongLdrRt[4] = m[4] & 0b1110_0000                 // ldr x0（Rt 低 5 位清零）
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0x6FD1_D70, bytes: wrongLdrRt) == nil)
    }

    @Test func arm64SSOProbeLayout() {        // arm64 短串：数据 @0、直接长度 @0x17（270100 谓词 ldrsb [x19,#0x17] 实证）
        guard let sso = Verifier.ARM64.ssoProbe("revokemsg") else {
            Issue.record("probe rejected"); return
        }
        #expect(sso.count == 24)
        #expect(Array(sso[0..<9].prefix(9)) == Array("revokemsg".utf8))
        #expect(sso[0x17] == 9)
        #expect(sso[0] == UInt8(ascii: "r"))   // 数据在偏移 0（非 x64 的 +1）
        // 长串拒绝（谓词只做短串路径的验证；长串构造未建模）
        #expect(Verifier.ARM64.ssoProbe(String(repeating: "a", count: 0x40)) == nil)
    }

    @Test func arm64PredicateVADecode() {
        // gen3 形态：cbz 位点 -4 处 BL。构造 BL +0x10（imm26=4）@site-4。
        // BL 编码 = 0x94000000 | imm26
        var blob = Data(count: 0x100)
        let site: UInt64 = 0x80
        let word: UInt32 = 0x9400_0000 | 4   // bl +0x10 → 谓词 = site-4+0x10
        blob.withUnsafeMutableBytes { $0.loadUnaligned(as: UInt32.self) }
        blob.replaceSubrange(Int(site - 4)..<Int(site), with: withUnsafeBytes(of: word.littleEndian) { Data($0) })
        #expect(Verifier.ARM64.predicateVA(fileData: blob, site: site) == site - 4 + 0x10)
        // 负位移：bl -0x10（imm26 = 2^26 - 4）
        let back: UInt32 = 0x9400_0000 | (UInt32(1) << 26 - 4)
        blob.replaceSubrange(Int(site - 4)..<Int(site), with: withUnsafeBytes(of: back.littleEndian) { Data($0) })
        #expect(Verifier.ARM64.predicateVA(fileData: blob, site: site) == site - 4 - 0x10)
        // 非 BL 拒绝
        blob.replaceSubrange(Int(site - 4)..<Int(site), with: Data([0x00, 0x00, 0x00, 0x14]))  // b (非 bl)
        #expect(Verifier.ARM64.predicateVA(fileData: blob, site: site) == nil)
    }

    @Test func verdictPredicateSemantics() {
        // arm64 语义：谓词在两态下行为相同（补丁在下游 cbz）——
        // spec 预期恒为判据，patched 态不要求"归零"。
        let spec2 = Verifier.VerifySpec(stubs: [:], zeroRegions: [], probes: [["revokemsg", "1"]])
        let good = [Verifier.ProbeResult(text: "revokemsg", returned: true)]
        #expect(Verifier.verdictPredicate(results: good, spec: spec2) == nil)
        let bad = [Verifier.ProbeResult(text: "revokemsg", returned: false)]
        #expect(Verifier.verdictPredicate(results: bad, spec: spec2) != nil)
    }

    // MARK: - predicateVA on real-world fat images (any host arch)

    /// 装机 wechat.dylib 是 fat 双架构：arm64 切片起点 ≠ 0，原始文件字节
    /// 按 VA 直索引会读错位置。CLI verify 的 arm64 分支必须走 MachImage
    /// 切片路径——本测试锁死该行为（首次实机验收前静态拦下的缺陷）。
    @Test func arm64PredicateVAOnFatImageUsesSliceBytes() throws {
        // BL +0x40 @0x100，cbz site @0x104 → 谓词 VA 0x140
        let bl: UInt32 = 0x9400_0000 | 0x10
        let code: [(offset: Int, bytes: [UInt8])] =
            [(0x100, withUnsafeBytes(of: bl.littleEndian) { Array($0) })]
        let armThin = MachOFixture.thin(cputype: MachOFixture.arm64CPU, code: code)
        let x64Thin = MachOFixture.thin(cputype: MachOFixture.x64CPU)
        let fat = MachOFixture.fat(arm64: armThin, x64: x64Thin)

        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-pred-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let thinURL = work.appendingPathComponent("thin.dylib")
        let fatURL = work.appendingPathComponent("fat.dylib")
        try armThin.write(to: thinURL)
        try fat.image.write(to: fatURL)

        let viaThin = try MachImage(file: thinURL, arch: .arm64)
        let viaFat = try MachImage(file: fatURL, arch: .arm64)
        #expect(Verifier.ARM64.predicateVA(image: viaThin, site: 0x104) == 0x140)
        #expect(Verifier.ARM64.predicateVA(image: viaFat, site: 0x104) == 0x140)
        // 病理证明：fat 里 0x100 处是 0xCC 填充（arm64 切片在 0x400 起），
        // 旧路径（原始字节直读）在这里必反解失败。
        #expect(fat.image[0x100...0x103] == Data(repeating: 0xCC, count: 4))
        #expect(Verifier.ARM64.predicateVA(fileData: fat.image, site: 0x104) == nil)
    }

    /// fat 切片按 fat_arch.size 截取：旧实现截到文件尾，把后续架构的字节/
    /// 填充算进 data（越界搜索与 size 判断被污染）。fixture 里 arm64 切片
    /// 后是 0xCC 填充 + x64 切片——不截则 arm64 视图的 data 会多出两段。
    @Test func fatSliceIsTruncatedToDeclaredSize() throws {
        let armThin = MachOFixture.thin(cputype: MachOFixture.arm64CPU)
        let x64Thin = MachOFixture.thin(cputype: MachOFixture.x64CPU)
        let fat = MachOFixture.fat(arm64: armThin, x64: x64Thin)
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-fatslice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let fatURL = work.appendingPathComponent("fat.dylib")
        try fat.image.write(to: fatURL)

        let arm = try MachImage(file: fatURL, arch: .arm64)
        #expect(arm.sliceOffset == fat.arm64Offset)
        #expect(arm.data.count == armThin.count)
        let x64 = try MachImage(file: fatURL, arch: .x86_64)
        #expect(x64.sliceOffset == fat.x64Offset)
        #expect(x64.data.count == x64Thin.count)
    }

    // MARK: - arm64 synthetic mini image (worker-path acceptance harness)

    /// isRevokemsg-shaped arm64 predicate, mirror of the x64 mini image:
    ///   fn(arg): strlen(GLOBAL) == arg.lenByte@0x17 && memcmp(arg.data@0, GLOBAL, len) == 0
    /// Real Mach-O arm64 thin (via MachOFixture) so the worker takes the
    /// segment-faithful mapping + arm64 SSO layout path; imports go through
    /// adrp x16/ldr x16,[x16,#imm]/br x16 stubs at 0x180/0x190 into junk GOT
    /// slots 0x1C0/0x1C8 (redirection is load-bearing); GLOBAL "revokems" @0x200.
    /// The argument must live in a CALLEE-SAVED register across the strlen
    /// call (x19, spilled in the prologue — mirror of the x64 twin's rbx):
    /// the first cut kept it in x8, which the PCS makes caller-saved, and
    /// the first arm64 execution (CI 2026-09-21) came back all-false when
    /// libc's strlen left a different value there.
    private func arm64MiniImage() -> Data {
        func le32(_ v: UInt32) -> [UInt8] {
            withUnsafeBytes(of: v.littleEndian) { Array($0) }
        }
        let code: [(offset: Int, bytes: [UInt8])] = [
            (0x100, le32(0xA9BF_7BFD)),  // stp x29,x30,[sp,#-16]!
            (0x104, le32(0xA9BF_53F3)),  // stp x19,x20,[sp,#-16]!  (save arg reg)
            (0x108, le32(0xAA00_03F3)),  // mov x19, x0            (save arg, callee-saved)
            (0x10C, le32(0x9000_0000)),  // adrp x0, #0
            (0x110, le32(0x9108_0000)),  // add x0, x0, #0x200    (GLOBAL)
            (0x114, le32(0x9400_001B)),  // bl strlen-stub (0x180)
            (0x118, le32(0x3940_5E69)),  // ldrb w9, [x19, #0x17] (arm64 SSO len)
            (0x11C, le32(0x6B09_001F)),  // cmp w0, w9
            (0x120, le32(0x5400_0161)),  // b.ne ret0 (0x14C)
            (0x124, le32(0xAA13_03E0)),  // mov x0, x19           (arg.data @0)
            (0x128, le32(0x9000_0001)),  // adrp x1, #0
            (0x12C, le32(0x9108_0021)),  // add x1, x1, #0x200    (GLOBAL)
            (0x130, le32(0x2A09_03E2)),  // mov w2, w9            (len)
            (0x134, le32(0x9400_0017)),  // bl memcmp-stub (0x190)
            (0x138, le32(0x7100_001F)),  // cmp w0, #0
            (0x13C, le32(0x1A9F_17E0)),  // cset w0, eq
            (0x140, le32(0xA8C1_53F3)),  // ldp x19,x20,[sp],#16
            (0x144, le32(0xA8C1_7BFD)),  // ldp x29,x30,[sp],#16
            (0x148, le32(0xD65F_03C0)),  // ret
            (0x14C, le32(0x5280_0000)),  // ret0: mov w0, #0
            (0x150, le32(0x17FF_FFFC)),  // b 0x140 (shared epilogue)
            // strlen stub → GOT 0x1C0
            (0x180, le32(0x9000_0010)),  // adrp x16, #0
            (0x184, le32(0xF940_E210)),  // ldr x16, [x16, #0x1C0]
            (0x188, le32(0xD61F_0200)),  // br x16
            // memcmp stub → GOT 0x1C8
            (0x190, le32(0x9000_0010)),  // adrp x16, #0
            (0x194, le32(0xF940_E610)),  // ldr x16, [x16, #0x1C8]
            (0x198, le32(0xD61F_0200)),  // br x16
            // junk GOT slots (worker redirection replaces them)
            (0x1C0, [0x0D, 0xF0, 0xAD, 0x0B, 0xEF, 0xBE, 0xAD, 0xDE]),
            (0x1C8, [0xDE, 0xAD, 0xBE, 0xEF, 0x0E, 0xAA, 0x0F, 0xD0]),
            (0x200, Array("revokems\0".utf8)),
        ]
        return MachOFixture.thin(cputype: MachOFixture.arm64CPU, code: code)
    }

    private var arm64Spec: Verifier.VerifySpec {
        .init(stubs: ["180": "strlen", "190": "memcmp"],
              zeroRegions: [],
              probes: [["revokems", "1"], ["other", "0"], ["", "0"]])
    }

    /// Stub encodings decode against the same decoder the worker uses —
    /// runs on ANY host (this is the local verification of the hand-assembled
    /// arm64 image; execution itself needs an arm64 host).
    @Test func arm64MiniImageStubEncodingsDecode() throws {
        let image = arm64MiniImage()
        func word(_ off: Int) -> UInt32 {
            image.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: off, as: UInt32.self) }
        }
        // stub 形态门：adrp x16 / ldr x16 / br x16 三件套 + 槽位 = 0x1C0 / 0x1C8
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0x180, w0: word(0x180), w1: word(0x184), w2: word(0x188)) == 0x1C0)
        #expect(Verifier.ARM64.stubSlotOffset(pcOffset: 0x190, w0: word(0x190), w1: word(0x194), w2: word(0x198)) == 0x1C8)
        // 桽内的 BL 目标与 MachImage 反解一致（谓词路径同款解码器）
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-armmini-\(UUID().uuidString).dylib")
        try image.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let mach = try MachImage(file: url, arch: .arm64)
        #expect(mach.word32(va: 0x114) == 0x9400_001B)
        #expect(Verifier.ARM64.blTargetVA(word: 0x9400_001B, blVA: 0x114) == 0x180)
    }

    /// Full worker round-trip on the arm64 mini image — the arm64 execution
    /// path acceptance harness. Runs only on arm64 hosts whose environment
    /// passes the executable-memory probe (ARM dev machine, CI runner, or any stock arm64 Mac via MAP_JIT).
    @Test(.disabled(if: VerifierTests.environmentUnsuitable || VerifierTests.hostIsNotARM64,
                   "arm64 host + executable-memory-capable environment required — worker executes mapped code natively"))
    func arm64MiniPredicateClassifiesCorrectly() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-arm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let dylib = work.appendingPathComponent("arm-mini.dylib")
        try arm64MiniImage().write(to: dylib)

        let results = try Verifier.run(binary: dylib, targetVA: 0x100, spec: arm64Spec,
                                       executable: Self.wxkeepBinary)
        #expect(results.map(\.returned) == [true, false, false])
        #expect(Verifier.verdictPredicate(results: results, spec: arm64Spec) == nil)
    }

    /// arm64 适用范围门（集成）：spec 桩 VA 指向非桩字节（此处为 GLOBAL
    /// "revokems"）时 worker 必须 exit(4) = specNotApplicable——与 x64 侧
    /// foreignStubShapeIsSpecNotApplicable 同语义。旧实现静默跳过重定向，
    /// 调用即崩且被 arm64 良性化降级成「请回报系统版本」（269631 误导链
    /// 的 arm64 侧）。
    @Test(.disabled(if: VerifierTests.environmentUnsuitable || VerifierTests.hostIsNotARM64,
                   "arm64 host + executable-memory-capable environment required — worker executes mapped code natively"))
    func arm64ForeignStubShapeIsSpecNotApplicable() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-armfgn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let dylib = work.appendingPathComponent("arm-mini-foreign.dylib")
        try arm64MiniImage().write(to: dylib)

        let foreignSpec = Verifier.VerifySpec(
            stubs: ["200": "strlen"],   // 0x200 = "revokems\0"，非 adrp/ldr/br 桩
            zeroRegions: [], probes: [["revokems", "1"]])
        do {
            _ = try Verifier.run(binary: dylib, targetVA: 0x100, spec: foreignSpec,
                                 executable: Self.wxkeepBinary)
            Issue.record("expected specNotApplicable for a stub VA that is not an arm64 stub")
        } catch let e as Verifier.VerifyError {
            guard case .specNotApplicable = e else {
                Issue.record("wrong error: \(e) — must be specNotApplicable, not a crash")
                return
            }
        }
    }

    // MARK: - x64 探针条目选择（纯逻辑，无需 worker）

    /// 269629/269631/269578/579 及 3.x 旧代构建的 revoke 目标里，首个
    /// x64 条目是 parse 入口 silent（B801000000C3）而非 isRevokemsg——
    /// verify spec 的 stubs/probe 语义描述的是 isRevokemsg，按配方 asm
    /// 选条目才能把探针 VA 放到 spec 描述的函数上。
    @Test func x64ProbeEntryPrefersRecipeAsmMatch() {
        func entry(_ addr: String, _ asm: String) -> Config.PatchEntry {
            Config.PatchEntry(arch: .x86_64, addr: addr, recipe: nil,
                              expected: Config.ExpectedVariants(["554889E54157"]),
                              asm: asm, source: nil)
        }
        let parseSilent = entry("512be50", "B801000000C3")
        let isRevoke = entry("4c42480", "31C0C3909090909090")
        let guardFlip = entry("512c139", "30C0")

        // 配方 asm 命中 → 取 isRevokemsg 条目（旧实现 entries.first 会取 parse）
        let picked = Verifier.selectX64ProbeEntry(
            in: [parseSilent, isRevoke, guardFlip], recipeAsm: "31C0C3909090909090")
        #expect(picked?.addr == "4c42480")

        // 旧代数据无 asm 匹配 → nil（回落首个条目会把探针放到 spec 未描述
        // 的函数上：探的是别的代码，结果无意义且崩溃误导排障——269631
        // SIGSEGV 误导链的一环。调用方以优雅跳过收场）
        #expect(Verifier.selectX64ProbeEntry(
            in: [parseSilent, guardFlip], recipeAsm: "31C0C3909090909090") == nil)
        #expect(Verifier.selectX64ProbeEntry(in: [parseSilent], recipeAsm: nil) == nil)

        // 无 x64 条目（arm64-only 目标）→ nil
        let arm = Config.PatchEntry(arch: .arm64, addr: "4bc4fa4", recipe: nil,
                                    expected: nil, asm: "82000014", source: nil)
        #expect(Verifier.selectX64ProbeEntry(in: [arm], recipeAsm: "31C0C3909090909090") == nil)
        #expect(Verifier.selectX64ProbeEntry(in: [], recipeAsm: nil) == nil)
    }

    // MARK: - Worker 退出码判读（退出语义矩阵）

    private func repr(_ e: Verifier.VerifyError?) -> String {
        e.map { String(describing: $0) } ?? "nil"
    }

    /// 直 exec 拓扑下 Darwin Foundation 对信号死给**裸信号号**（非 shell
    /// 约定的 128+n）——旧实现的 `status > 128` / `status == 137` 分支均
    /// 不可达，AMFI/taskgated 的 SIGKILL 被误报成「函数摸了未建模状态」。
    /// 矩阵锁死新判读：SIGKILL=环境击杀；SIGSEGV/SIGBUS=真 crash；
    /// 126=mmap 拒绝 / harness 解析失败；2/3=spec 数据问题；4=spec 不适用
    /// （优雅跳过路径）；137=shell 包装拓扑防御位。裸信号 4（SIGILL）与
    /// 干净 exit(4) 靠 signalled 区分。
    @Test func workerExitInterpretation() {
        #expect(repr(Verifier.interpretWorkerExit(0, signalled: false)) == "nil")
        #expect(repr(Verifier.interpretWorkerExit(9, signalled: true))
                .hasPrefix("environment blocked"),
                "SIGKILL 是环境击杀（AMFI/taskgated），映射函数不可能自杀 SIGKILL")
        #expect(repr(Verifier.interpretWorkerExit(11, signalled: true))
                .hasPrefix("verification worker crashed (signal 11)"),
                "SIGSEGV 才是「摸了未建模状态」")
        #expect(repr(Verifier.interpretWorkerExit(7, signalled: true))
                .hasPrefix("verification worker crashed (signal 7)"))
        #expect(repr(Verifier.interpretWorkerExit(4, signalled: true))
                .hasPrefix("verification worker crashed (signal 4)"),
                "signalled 4 = 裸 SIGILL（真 crash），与干净的 exit(4) 靠 signalled 区分")
        #expect(repr(Verifier.interpretWorkerExit(126, signalled: false))
                .hasPrefix("environment blocked"),
                "126 = worker 自己 mmap 拒绝的 exit")
        #expect(repr(Verifier.interpretWorkerExit(137, signalled: false))
                .hasPrefix("environment blocked"),
                "137 = shell 包装拓扑（128+SIGKILL）防御位")
        #expect(repr(Verifier.interpretWorkerExit(3, signalled: false))
                .hasPrefix("verify spec rejected"),
                "exit 3 = 探针目标 VA 越界（wxkeep 数据 bug，防御位）")
        #expect(repr(Verifier.interpretWorkerExit(2, signalled: false))
                .hasPrefix("verify spec rejected"))
        #expect(repr(Verifier.interpretWorkerExit(4, signalled: false))
                .hasPrefix("verify spec does not fit"),
                "exit 4 = spec 不适用（stub 形态/越界门）——优雅跳过路径，不是 crash")
    }

    /// Shell 直 exec 的信号死亡语义实测锁：signalled=true 且 status=裸信号
    /// 号（MAINTAINING 曾记录 SIGILL=132 的 128+n 观测——当前 Foundation
    /// 行为已非如此，退出码判读不得依赖 128+n 约定，判读必须走 signalled）。
    @Test func shellSignalDeathReportsRawSignalAndFlag() {
        let killed = Shell.run("/bin/sh", ["-c", "kill -9 $$"])
        #expect(killed.signalled)
        #expect(killed.status == 9)
        let exited = Shell.run("/bin/sh", ["-c", "exit 126"])
        #expect(!exited.signalled)
        #expect(exited.status == 126)
    }
}

// MARK: - 102 轮：arm64 SSO 探针上限与 storage 绑定（24B：长度字节占 [0x17]）

extension VerifierTests {
    @Test func arm64SSOProbeBoundaryMatchesStorage() {
        #expect(Verifier.ARM64.ssoProbe(String(repeating: "a", count: 23)) != nil,
                "23B 是 storage 的最大有效载荷")
        #expect(Verifier.ARM64.ssoProbe(String(repeating: "a", count: 24)) == nil,
                "24B 超出 storage（此前守卫 0x40 会在 worker 内越界写崩）")
        // 中文 3B/汉字：8 字 = 24B 恰好越界（spec 演进的真实可达面）
        #expect(Verifier.ARM64.ssoProbe("一二三四五六七八") == nil)
        #expect(Verifier.ARM64.ssoProbe("一二三四五六七") != nil)
    }
}

// MARK: - 136 轮评审：execMap 输入边界（截断镜像段拷贝 + spec VA 差值上溢）

extension VerifierTests {
    /// P1 回归锁：fileoff+filesize 超文件长的段不得进 segs——旧码 Phase-B
    /// 段拷贝按 mappedSize（段表声明）钳位 memcpy，不看文件实长 → 截断
    /// 镜像（头+命令区完整、尾部缺失）源侧越界读 SIGSEGV，被父进程误报成
    /// workerCrashed。收敛语义与 135 病态段表一致：越界段按不存在。
    @Test func execMapRejectsSegmentsBeyondEOF() throws {
        var img = [UInt8](repeating: 0x90, count: 0x200)
        func u32(_ off: Int, _ v: UInt32) {
            for i in 0..<4 { img[off + i] = UInt8((v >> (8 * UInt32(i))) & 0xFF) }
        }
        func u64(_ off: Int, _ v: UInt64) {
            for i in 0..<8 { img[off + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) }
        }
        u32(0, 0xFEEDFACF)   // MH_MAGIC_64
        u32(4, 0x0100_000C)  // arm64
        u32(16, 2)           // ncmds
        u32(20, 144)         // sizeofcmds
        // 段 A（@32）：完整在文件内（fileoff 0 + filesize 0x100 ≤ 0x200）
        u32(32, 0x19); u32(36, 72)
        u64(56, 0); u64(64, 0x100); u64(72, 0); u64(80, 0x100)
        u32(92, 5)           // initprot RX
        // 段 B（@104）：声明超出文件（fileoff 0x100 + filesize 0x400 = 0x500 > 0x200）
        u32(104, 0x19); u32(108, 72)
        u64(128, 0x100); u64(136, 0x400); u64(144, 0x100); u64(152, 0x400)
        u32(164, 3)
        let map = try #require(Verifier.execMap(data: Data(img)))
        #expect(map.segs.count == 1, "越界段必须被拒（按不存在收敛）；实测 \(map.segs)")
        #expect(map.segs.first?.fileoff == 0 && map.segs.first?.filesize == 0x100)
        #expect(map.segs.first?.exec == true, "initprot RX 位保留")
    }

    /// P2 回归锁（stub 面）：spec 桩 VA - base 超 Int.max 的 UInt64→Int 强转
    /// 旧码是 SIGTRAP → 父进程误报 workerCrashed(5)；现在干净落 exit(4) =
    /// specNotApplicable（manifest 链内数据事故 ≠ 镜像问题）。exit(4) 先于
    /// 架构解码分支——两宿主同一判据。
    @Test(.disabled(if: VerifierTests.environmentUnsuitable,
                   "worker-capable environment required"))
    func stubVAOverflowIsSpecNotApplicableNotTrap() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-ovf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let dylib = work.appendingPathComponent("mini-ovf.bin")
        try miniImage().write(to: dylib)
        let overflowSpec = Verifier.VerifySpec(
            stubs: ["8000000000": "strlen"],   // 0x8000_0000_0000 > Int.max（base=0）
            zeroRegions: [], probes: [["revokems", "1"]])
        do {
            _ = try Verifier.run(binary: dylib, targetVA: 0x100, spec: overflowSpec,
                                 executable: Self.wxkeepBinary)
            Issue.record("expected specNotApplicable for an overflow stub VA")
        } catch let e as Verifier.VerifyError {
            guard case .specNotApplicable = e else {
                Issue.record("wrong error: \(e) — must be specNotApplicable, not a trap/crash")
                return
            }
        }
    }

    /// P2 回归锁（zeros 面）：zero_regions VA 差值上溢同族——旧码 `Int(vaHex - base)`
    /// 强转 SIGTRAP；现在先夹 Int.max 再转，干净落 exit(4)。
    @Test(.disabled(if: VerifierTests.environmentUnsuitable,
                   "worker-capable environment required"))
    func zeroRegionVAOverflowIsSpecNotApplicableNotTrap() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-verifier-zovf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let dylib = work.appendingPathComponent("mini-zovf.bin")
        try miniImage().write(to: dylib)
        let overflowSpec = Verifier.VerifySpec(
            stubs: [:], zeroRegions: [["8000000000", "16"]],
            probes: [["revokems", "1"]])
        do {
            _ = try Verifier.run(binary: dylib, targetVA: 0x100, spec: overflowSpec,
                                 executable: Self.wxkeepBinary)
            Issue.record("expected specNotApplicable for an overflow zero-region VA")
        } catch let e as Verifier.VerifyError {
            guard case .specNotApplicable = e else {
                Issue.record("wrong error: \(e) — must be specNotApplicable, not a trap/crash")
                return
            }
        }
    }
}

// MARK: - 150 轮回归锁：worker 探针行数合同门

extension VerifierTests {
    /// 149 轮收口的行数合同门（149 轮本体）此前零测试钉——全量测试走真
    /// worker（行数恒相等），删掉该 guard 照样全绿 = 门自身处于它所防的
    /// 同款假绿暴露。假 worker（shell 脚本，零可执行内存依赖 → CI/arm64
    /// 全窗可跑，不吃 environmentUnsuitable 跳过）三形：少行/协议漂移行
    /// fail-closed、足行放行。
    @Test func workerRowContractGateFailsClosedOnDroppedRows() throws {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-rowgate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let blob = work.appendingPathComponent("mini.bin")
        try Data(repeating: 0xC3, count: 32).write(to: blob)
        let twoProbeSpec = Verifier.VerifySpec(
            stubs: [:], zeroRegions: [],
            probes: [["first-probe", "1"], ["second-probe", "0"]])

        func fakeWorker(_ body: String) throws -> URL {
            let exe = work.appendingPathComponent("fake-worker-\(UUID().uuidString).sh")
            try body.write(to: exe, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: exe.path)
            return exe
        }

        // ① 少行：2 探针 spec 只回 1 行 → 合同门 fail-closed
        let short = try fakeWorker("#!/bin/sh\necho \"probe|first-probe|1\"\nexit 0\n")
        do {
            _ = try Verifier.run(binary: blob, targetVA: 0x100, spec: twoProbeSpec,
                                 executable: short)
            Issue.record("row-contract gate must reject a 1-row output for a 2-probe spec")
        } catch let e as Verifier.VerifyError {
            guard case .mismatch(let detail) = e, detail.contains("probe-row contract") else {
                Issue.record("wrong error: \(e)")
                return
            }
        }
        // ② 协议漂移：探针文本含 `|` → 4 段行被 compactMap 静默蒸发 → 0 行
        let drift = try fakeWorker(
            "#!/bin/sh\necho \"probe|first-probe|1\"\necho \"probe|with|pipe|1\"\nexit 0\n")
        #expect(throws: Verifier.VerifyError.self) {
            try Verifier.run(binary: blob, targetVA: 0x100, spec: twoProbeSpec,
                             executable: drift)
        }
        // ③ 足行：2 探针 2 行 → 放行（门只看行数，不越权判值）
        let ok = try fakeWorker(
            "#!/bin/sh\necho \"probe|first-probe|1\"\necho \"probe|second-probe|0\"\nexit 0\n")
        let rows = try Verifier.run(binary: blob, targetVA: 0x100, spec: twoProbeSpec,
                                    executable: ok)
        #expect(rows.map(\.text) == ["first-probe", "second-probe"])
        #expect(rows.map(\.returned) == [true, false])
    }
}

// MARK: - 150 轮回归锁：CI 环境不得静默 skip 集成面

extension VerifierTests {
    /// 8 个集成测吃 environmentUnsuitable 跳过（.build/debug/wxkeep 不在
    /// 场或 worker probe 拒绝）——二进制路径派生或 probe 形态一旦漂移，
    /// CI 退出码仍 0、无任何机器可判信号（跳过只在日志文本里）。本守卫：
    /// CI 环境在场时二进制必须可寻址（fail-red 而非 skip）；本地窗无
    /// CI 变量即恒跳过（不折腾非 CI 环境）。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] != nil))
    func ciEnvironmentMustHaveCLIProductBinary() {
        #expect(VerifierTests.wxkeepBinary != nil,
                "CI 腿上 wxkeep CLI 二进制不可寻址（8 个 Verifier 集成测静默 skip）——检查 ci.yml 构建产物路径")
        // 152 轮 lane4 P3：worker probe blocked 的分支也让 8 个集成测静默
        // skip（environmentUnsuitable 的第二个析取项）——二进制在场但
        // runner AMFI 收紧时守卫照绿。CI 上 probe 必须通（与 arm64-verify
        // 工作流的 rwx 门同一判据）。
        #expect(!VerifierTests.workerProbeBlocked,
                "CI 腿上 worker RWX 探针被拒（集成测将静默 skip）——runner AMFI 政策变化，对照 arm64-verify 工作流 rwx 门")
    }
}
