import Foundation
import Testing
@testable import wxkeep

/// 146 轮 P1-10 测试缺口①：doctor 退出码合同锁（WxkeepCLI.DoctorCommand
/// 尾部 2963-2969 的五条件表此前零断言——KillMatrix 对 doctor 用
/// expectExit0:false，doctor 崩了矩阵也绿）。
///
/// 合同（145 轮收窄口径）：exit 1 ⟺ journal != nil ∨ signature_valid ==
/// false ∨ overall ∈ {mixed, unsupported_build} ∨ manifest invalid:。
/// 普通「需注意」状态（watch 级、audit stale、unprotected/partial）不算。
#if DEBUG
@Suite(.serialized)
struct DoctorExitContractTests {
    private struct CLIResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    private func cliBinary() throws -> URL {
        let here = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for rel in [".build/out/Products/Debug/wxkeep", ".build/debug/wxkeep"] {
            let p = here.appendingPathComponent(rel)
            if FileManager.default.isExecutableFile(atPath: p.path) { return p }
        }
        throw CocoaError(.fileNoSuchFile,
                         userInfo: [NSFilePathErrorKey: "wxkeep CLI binary not built"])
    }

    private func runCLI(_ args: [String], env extra: [String: String] = [:]) throws -> CLIResult {
        let p = Process()
        p.executableURL = try cliBinary()
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        for (k, v) in extra { env[k] = v }
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        return CLIResult(
            status: p.terminationStatus,
            stdout: String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
            stderr: String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
    }

    /// 与 KillMatrixTests.makeRig 同构的 fake bundle + 独立目录。
    /// build 999997（独立段避免与其它套件的 999998/999999 相互污染）。
    private static let catalogJSON = """
    [{"version":"999997","targets":[
      {"identifier":"revoke","binary":"Contents/Resources/wechat.dylib","entries":[
        {"arch":"arm64","addr":"100","expected":"F44FBEA9FD7B01A9","asm":"00008052C0035FD6"}
      ]}
    ]}]
    """

    private struct Rig {
        let appPath: String
        let configPath: String
        let dataDir: URL
        let work: URL
    }

    private func makeRig(name: String) throws -> Rig {
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-doctorexit-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let image = MachOFixture.thin(cputype: MachOFixture.arm64CPU, size: 0x400, code: [
            (0x100, [0xF4, 0x4F, 0xBE, 0xA9, 0xFD, 0x7B, 0x01, 0xA9]),
        ])
        let app = work.appendingPathComponent("Rig.app", isDirectory: true)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try image.write(to: resources.appendingPathComponent("wechat.dylib"))
        let plist: [String: String] = ["CFBundleVersion": "999997",
                                       "CFBundleShortVersionString": "9.9.7",
                                       "CFBundleExecutable": "Rig"]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist,
                                                           format: .xml, options: 0)
        try plistData.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let macosDir = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macosDir, withIntermediateDirectories: true)
        var mainExe = MachOFixture.thin(cputype: MachOFixture.arm64CPU, size: 0x200)
        mainExe[12] = 0x02
        try mainExe.write(to: macosDir.appendingPathComponent("Rig"))
        let configURL = work.appendingPathComponent("config.json")
        try Data(Self.catalogJSON.utf8).write(to: configURL)
        let dataDir = work.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        return Rig(appPath: app.path, configPath: configURL.path, dataDir: dataDir, work: work)
    }

    private func baseEnv(_ rig: Rig) -> [String: String] {
        ["WXKEEP_DATA_DIR": rig.dataDir.path]
    }

    private func cleanup(_ rig: Rig) {
        try? FileManager.default.removeItem(at: rig.work)
    }

    /// 干净 Report 构造（needsAttention 合同矩阵的基底）。overall/manifest
    /// 是 let，作工厂参数；journal/signatureValid/auditState 是 var，矩阵里
    /// 直接赋值。
    private static func cleanReport(overall: String = Doctor.Overall.protected,
                                    manifest: String? = "verified") -> Doctor.Report {
        Doctor.Report(
            overall: overall, nativeArch: "arm64", build: "999997", appPath: "/tmp/Rig.app",
            configKnown: true, configTargets: ["revoke"], sip: "enabled", amfiRisk: nil,
            running: false, writable: true, signature: "valid", signatureValid: true,
            entitlementsOk: true, entitlementKeyCount: 2, restrictedEntitlements: false,
            patchStates: ["revoke": "patched"], manifest: manifest,
            verdicts: [], nextCommand: nil)
    }

    /// 退出码合同矩阵（needsAttention 纯函数）：五条件各一例 + 干净面 +
    /// 「普通状态不算错」反例。CLI 子进程面（下组测试）只能覆盖非零分支
    ///（fake bundle 不可 codesign——pristine 零分支的完整覆盖在纯函数面）。
    @Test func needsAttentionContractMatrix() {
        // 干净面 → exit 0
        #expect(!Doctor.needsAttention(Self.cleanReport()))
        // 五个 exit-1 条件逐例
        var r = Self.cleanReport()
        r.journal = "patch @ 2026-12-03"
        #expect(Doctor.needsAttention(r), "journal 残留 → 1")
        r = Self.cleanReport(); r.signatureValid = false
        #expect(Doctor.needsAttention(r), "签名失效（启动必崩态）→ 1")
        #expect(Doctor.needsAttention(Self.cleanReport(overall: Doctor.Overall.mixed)), "mixed → 1")
        #expect(Doctor.needsAttention(Self.cleanReport(overall: Doctor.Overall.unsupportedBuild)), "unsupported_build → 1")
        #expect(Doctor.needsAttention(Self.cleanReport(manifest: "invalid:签名校验失败")), "manifest invalid → 1")
        // runtimeLcMixed（146 轮 C-02 第六条件；151 轮 lane4 复核坐实其
        // CodingKeys 漏登记 = JSON 合同静默缺位后的双向回归锁）
        r = Self.cleanReport(); r.runtimeLcMixed = true
        #expect(Doctor.needsAttention(r), "dyld 必崩混合态（LC 在场 dylib 缺）→ 1")
        #expect(!Doctor.needsAttention(Self.cleanReport()), "runtimeLcMixed 缺省 false 不参与退出码")
        // 「普通状态不算错」反例（145 轮收窄口径的回归面）
        #expect(!Doctor.needsAttention(Self.cleanReport(overall: Doctor.Overall.partial)), "partial 是事实不是故障")
        #expect(!Doctor.needsAttention(Self.cleanReport(overall: Doctor.Overall.unprotected)), "unprotected 是事实不是故障")
        #expect(!Doctor.needsAttention(Self.cleanReport(manifest: "legacy")), "legacy 分发不参与退出码")
        #expect(!Doctor.needsAttention(Self.cleanReport(manifest: nil)), "manifest 缺席不参与退出码")
        r = Self.cleanReport(); r.signatureValid = nil
        #expect(!Doctor.needsAttention(r), "签名未检（nil）不判必崩")
        r = Self.cleanReport(); r.auditState = "stale"
        #expect(!Doctor.needsAttention(r), "audit stale 是 watch 级提示，不参与退出码")
    }

    @Test func mixedStateExitsNonZero() throws {
        let rig = try makeRig(name: "mixed")
        defer { cleanup(rig) }
        // silent 直打（无 --no-resign 也无真签名链——fake bundle 上重签失败会
        // 走 recovery 报错？不：--no-resign 保持半套态语义最小化。半套态 =
        // overall mixed → exit 1。
        let patch = try runCLI(["patch", "--no-resign", "-a", rig.appPath, "-c", rig.configPath],
                               env: baseEnv(rig))
        #expect(patch.status == 0, "patch 前置失败则本测无效: \(patch.stdout)\(patch.stderr)")
        let r = try runCLI(["doctor", "-a", rig.appPath, "-c", rig.configPath], env: baseEnv(rig))
        #expect(r.status != 0, "半套态（mixed）必须 exit 1，status=\(r.status)\n\(r.stdout)")
    }

    @Test func pendingJournalExitsNonZero() throws {
        let rig = try makeRig(name: "journal")
        defer { cleanup(rig) }
        // journal 残留（未收口事务）→ exit 1：经 PatchJournal.begin 在
        // rig.dataDir 落一份真实 schema 的 pending（override 指向后 begin，
        // 不 complete = 合法的「进程死于事务窗口」形态）。
        let saved = Config._userDataURLOverride
        Config._userDataURLOverride = rig.dataDir
        do {
            try PatchJournal.begin(kind: .patch, build: "999997", variant: "silent",
                                   app: rig.appPath)
        } catch {
            Config._userDataURLOverride = saved
            throw error
        }
        Config._userDataURLOverride = saved
        let r = try runCLI(["doctor", "-a", rig.appPath, "-c", rig.configPath], env: baseEnv(rig))
        #expect(r.status != 0, "journal 残留必须 exit 1，status=\(r.status)\n\(r.stdout)")
    }

    @Test func unsupportedBuildExitsNonZero() throws {
        let rig = try makeRig(name: "unknown")
        defer { cleanup(rig) }
        // 目录不识的构建：catalog 无 888888 条目 → overall unsupported_build。
        let app = URL(fileURLWithPath: rig.appPath)
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        let raw = try Data(contentsOf: plistURL)
        var plist = try PropertyListSerialization.propertyList(from: raw, format: nil) as! [String: String]
        plist["CFBundleVersion"] = "888888"
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: plistURL)
        let r = try runCLI(["doctor", "-a", rig.appPath, "-c", rig.configPath], env: baseEnv(rig))
        #expect(r.status != 0, "unsupported_build 必须 exit 1，status=\(r.status)\n\(r.stdout)")
    }

    @Test func jsonContractEmitsSingleVerdictDocument() throws {
        let rig = try makeRig(name: "json")
        defer { cleanup(rig) }
        let r = try runCLI(["doctor", "--json", "-a", rig.appPath, "-c", rig.configPath],
                           env: baseEnv(rig))
        // single-verdict 合同：stdout 必须是纯 JSON 文档（jq 可解析）——
        // Config.load 的提示行混 stdout 即毁此合同（124 轮 P2 修的回归面）。
        guard let doc = try JSONSerialization.jsonObject(
            with: Data(r.stdout.utf8)) as? [String: Any] else {
            Issue.record("doctor --json stdout 必须是纯 JSON：\(r.stdout.prefix(400))")
            return
        }
        #expect(doc["overall"] != nil, "verdict 键必须在场")
        // 151 轮（lane4 P2 回归锁）：runtime_lc_mixed 必须在 JSON 合同里
        //（146 轮 C-02 的退出码条件之一——CodingKeys 漏登记时合成编码器
        // 静默跳过该属性，机器消费方无法复现判警）。keyedContainer 显式
        // 枚举的「声明≠编码」事故形态在此钉死。
        #expect(doc["runtime_lc_mixed"] != nil,
                "runtimeLcMixed 漏 CodingKeys = doctor --json 永不含该键（151 轮事故形态）")
        // 字节级：stdout 首字符必须是 JSON 起始（非提示文本）。
        #expect(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"),
                "stdout 不得混入人话提示行")
    }
}
#endif
