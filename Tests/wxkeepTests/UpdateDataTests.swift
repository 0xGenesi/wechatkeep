import Foundation
import Testing
import CryptoKit
@testable import wxkeep

/// serialized：`Config._userDataURLOverride` 是进程级全局（非隔离 unsafe
/// static），并发实例的 init/deinit 会互相清掉 override——本套件内测试必须
/// 串行（既有测试同款窗口，此前步骤短未炸）。
@Suite(.serialized)
final class UpdateDataTests {
    init() { Config._userDataURLOverride = nil }
    deinit { Config._userDataURLOverride = nil }

    @Test func userDataDirWinsOverBundledConfig() throws {
        // cwd 无 config 的场景：用户数据目录优先于可执行文件旁的随包数据。
        // 145 轮 P2 后：装位 config 必须有可验签清单（硬门）——fixture 用
        // 测试钥自签并临时换入 releasePublicKeyB64（发布私钥不在测试环境）。
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wxkeep-ud-\(UUID().uuidString)")
        let userDir = tmp.appendingPathComponent("user")
        let exeDir = tmp.appendingPathComponent("bundled/bin")
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exeDir, withIntermediateDirectories: true)
        try #" [{"version":"888888","targets":[]}] "#.write(to: userDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try #" [{"version":"777777","targets":[]}] "#.write(to: exeDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        // verifyCollecting 校验全部受保护文件（config+signatures 双件齐，
        // 与 update-data 四件套同装语义一致）
        try #"{"recipes":{}}"#.write(to: userDir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        let key = Curve25519.Signing.PrivateKey()
        try Self.signFixture(dir: userDir, key: key)
        let originalKey = Manifest.releasePublicKeyB64
        Manifest.releasePublicKeyB64 = key.publicKey.rawRepresentation.base64EncodedString()
        defer {
            Manifest.releasePublicKeyB64 = originalKey
            try? FileManager.default.removeItem(at: tmp)
        }
        Config._userDataURLOverride = userDir
        let emptyCwd = tmp.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: emptyCwd, withIntermediateDirectories: true)
        let cfg = try Config.load(explicit: nil, cwd: emptyCwd.path)
        #expect(cfg.versions.first?.version == "888888")
    }

    /// 145 轮 P2 回归锁：装位（userData）config 清单缺失 = 验前删签面——
    /// 必须 manifestMissing 拒载并指回 update-data；exe 侧（随包）无清单
    /// 仍是 legacy 提示后装载（旧分发的合法形态，行为不回退）。
    @Test func userDataConfigWithoutManifestIsRefused() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wxkeep-ud-\(UUID().uuidString)")
        let userDir = tmp.appendingPathComponent("user")
        let exeDir = tmp.appendingPathComponent("bundled/bin")
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exeDir, withIntermediateDirectories: true)
        try #" [{"version":"888888","targets":[]}] "#.write(to: userDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try #" [{"version":"777777","targets":[]}] "#.write(to: exeDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try #"{"recipes":{}}"#.write(to: userDir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        Config._userDataURLOverride = userDir
        defer { Config._userDataURLOverride = nil }
        let emptyCwd = tmp.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: emptyCwd, withIntermediateDirectories: true)
        var refused = false
        do { _ = try Config.load(explicit: nil, cwd: emptyCwd.path) }
        catch let e as Config.LoadError {
            if case .manifestMissing = e { refused = true }
        }
        #expect(refused, "装位 config 无清单必须 manifestMissing 拒载")
        // 正对照：补齐可验签清单（测试钥自签）后同一目录装载恢复——拒载
        // 是清单问题而非路径问题。
        let key2 = Curve25519.Signing.PrivateKey()
        try Self.signFixture(dir: userDir, key: key2)
        let originalKey = Manifest.releasePublicKeyB64
        Manifest.releasePublicKeyB64 = key2.publicKey.rawRepresentation.base64EncodedString()
        defer { Manifest.releasePublicKeyB64 = originalKey }
        let cfg = try Config.load(explicit: nil, cwd: emptyCwd.path)
        #expect(cfg.versions.first?.version == "888888", "补齐有效清单后装位装载恢复")
        try? FileManager.default.removeItem(at: tmp)
    }

    /// 测试钥签发的 fixture manifest（manifest.json + manifest.sig）。
    /// 全量受保护文件集（config+signatures）——verifyCollecting 对清单里
    /// 缺任一件的形态按「清单缺少 X 的哈希」拒绝（与生产四件套同装对齐）。
    private static func signFixture(dir: URL, key: Curve25519.Signing.PrivateKey) throws {
        var files: [String: String] = [:]
        for rel in Manifest.protectedFiles {
            files[rel] = try Manifest.sha256(fileURL: dir.appendingPathComponent(rel))
        }
        let manifest = Manifest.LoadedManifest(schema: 1, generatedAt: "2026-12-02T00:00:00Z",
                                               files: files)
        let canonical = Manifest.canonicalData(manifest)!
        let sig = try key.signature(for: canonical)
        let obj: [String: Any] = ["schema": 1, "generated_at": "2026-12-02T00:00:00Z",
                                  "files": manifest.files]
        let json = String(data: try JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
        try json.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try sig.base64EncodedString().write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
    }

    /// 显式 --config 不存在必须即时报错：静默回落候选链 = 拿另一份目录的
    /// expected 基准打补丁（P1 修复回归）。
    @Test func explicitConfigMustExist() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wxkeep-ud-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        Config._userDataURLOverride = tmp
        defer { try? FileManager.default.removeItem(at: tmp) }
        #expect(throws: Config.LoadError.self) {
            _ = try Config.load(explicit: "/nonexistent/path/config.json", cwd: tmp.path)
        }
    }

    /// legacy 迁移种子（writeTip 专线）：双目标全空而旧位置带 hooks/
    /// rewrite_self 时，首写必须并入 legacy 内容——dylib 是「首个可读文件」
    /// 选径，无种子的新文件会整体遮蔽旧位置 = hooks 外部表静默降级
    /// （P1 修复回归）。
    @Test func tipWriteSeedsLegacyWhenTargetsEmpty() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wxkeep-ud-\(UUID().uuidString)")
        let userDir = tmp.appendingPathComponent("user")
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        Config._userDataURLOverride = userDir
        defer { try? FileManager.default.removeItem(at: tmp) }
        let legacyDict: [String: Any] = [
            "hooks": [["build": "270099", "uuid": "legacy-row", "arch": "x86_64",
                       "hook_off": "0x1000", "expected": "deadbeef"]],
            "rewrite_self": true,
        ]
        let legacyData = try PropertyListSerialization.data(fromPropertyList: legacyDict, format: .xml, options: 0)
        try legacyData.write(to: userDir.appendingPathComponent("runtime.json"))
        let t1 = tmp.appendingPathComponent("t1.json")
        let t2 = tmp.appendingPathComponent("t2.json")

        _ = try RuntimeConfig.writeTip(text: "\"⚠️\" 撤回了一条消息", rewriteSelf: nil, at: [t1, t2])
        for target in [t1, t2] {
            let dict = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: target), options: [], format: nil) as? [String: Any]
            #expect((dict?["hooks"] as? [[String: Any]])?.count == 1,
                    "\(target.lastPathComponent): legacy hooks 行必须随种子保留")
            #expect((dict?["rewrite_self"] as? Bool) == true,
                    "\(target.lastPathComponent): legacy rewrite_self 必须随种子保留")
            #expect((dict?["tip_text"] as? String) == "\"⚠️\" 撤回了一条消息")
        }
    }

    /// staging 换位安装：成功路径内容正确且无 .staging/.bak 残留。
    @Test func stagedInstallSwapsAllAndCleansUp() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-stg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let src = dir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        for f in ["a.json", "b.json"] {
            try "old-\(f)".write(to: dest.appendingPathComponent(f), atomically: true, encoding: .utf8)
            try "new-\(f)".write(to: src.appendingPathComponent(f), atomically: true, encoding: .utf8)
        }
        try UpdateData.installStaged(from: src, to: dest, payload: ["a.json", "b.json"])
        for f in ["a.json", "b.json"] {
            #expect(try String(contentsOf: dest.appendingPathComponent(f), encoding: .utf8) == "new-\(f)")
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            .filter { $0.hasPrefix(".staging-") || $0.hasPrefix(".bak-") }
        #expect(leftovers.isEmpty, "成功后不留暂存/备份")
    }


    /// 124-② 崩溃残留启动清扫（134 轮）：applySwaps 单 rename 崩溃窗留下
    /// 「.bak 在场 + final 缺席」半套态——installStaged 入口清扫必须先修复
    /// （孤儿 .bak 放回 final = 恢复完整旧集），随后正常安装照常完成；
    /// 正常 .bak+final 并存态（上次成功换位的清理失败）不被误伤。
    @Test func stagedInstallSweepsCrashResidueBakOrphans() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-swp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let src = dir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        // 崩溃尸体：a 有孤儿 .bak（final 缺席）；b 正常 .bak+final 并存；
        // c 完整旧集。
        try "old-a".write(to: dest.appendingPathComponent(".bak-a.json"), atomically: true, encoding: .utf8)
        try "old-b".write(to: dest.appendingPathComponent("b.json"), atomically: true, encoding: .utf8)
        try "old-b-bak".write(to: dest.appendingPathComponent(".bak-b.json"), atomically: true, encoding: .utf8)
        try "old-c".write(to: dest.appendingPathComponent("c.json"), atomically: true, encoding: .utf8)
        for f in ["a.json", "b.json", "c.json"] {
            try "new-\(f)".write(to: src.appendingPathComponent(f), atomically: true, encoding: .utf8)
        }

        try UpdateData.installStaged(from: src, to: dest, payload: ["a.json", "b.json", "c.json"])

        // 全部换位完成 + 残留清光（孤儿 .bak 已被清扫消费，b 的并存 .bak
        // 被 applySwaps 预清处理）。
        for f in ["a.json", "b.json", "c.json"] {
            #expect(try String(contentsOf: dest.appendingPathComponent(f), encoding: .utf8) == "new-\(f)")
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            .filter { $0.hasPrefix(".staging-") || $0.hasPrefix(".bak-") }
        #expect(leftovers.isEmpty, "清扫+换位后不留残留：\(leftovers)")
    }

    /// 孤儿 .bak 修复的**前置可见性**：只调清扫（不装新集）也恢复完整旧集。
    @Test func sweepAloneHealsOrphanedBakToCompleteOldSet() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-swp2-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "old-a".write(to: dir.appendingPathComponent(".bak-a.json"), atomically: true, encoding: .utf8)
        UpdateData.sweepCrashResidue(dest: dir, payload: ["a.json"])
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.json").path),
                "孤儿 .bak 应已放回 final")
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".bak-a.json").path),
                "孤儿 .bak 应已消费")
    }

    /// staging 换位回滚：①payload 中途缺文件（阶段一失败）→ 既有安装集
    /// 一字未动 + 暂存清光；②换位中途失败（applySwaps 直驱：第二文件的
    /// stage 在换位时缺席）→ **已换位的第一文件回滚回旧内容**——目录停
    /// 在完整旧集。
    @Test func stagedInstallRollsBackToOldSet() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-stg2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dest = dir.appendingPathComponent("dest")
        let src = dir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        for f in ["a.json", "b.json"] {
            try "OLD".write(to: dest.appendingPathComponent(f), atomically: true, encoding: .utf8)
        }
        try "NEW".write(to: src.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)
        try "NEW".write(to: src.appendingPathComponent("b.json"), atomically: true, encoding: .utf8)

        // ①阶段一失败：c.json 在 src 缺失
        #expect(throws: (any Error).self) {
            try UpdateData.installStaged(from: src, to: dest, payload: ["a.json", "c.json"])
        }
        #expect(try String(contentsOf: dest.appendingPathComponent("a.json"), encoding: .utf8) == "OLD",
                "阶段一失败不得动旧集")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dest.path)
            .filter { $0.hasPrefix(".staging-") || $0.hasPrefix(".bak-") }
        #expect(leftovers.isEmpty, "失败路径暂存全清")

        // ②换位中途失败：构造 stage-b 缺席的 staged 数组直驱 applySwaps
        // （stage 文件在换位时消失=换位窗内被外力删除的等价形态）
        try "NEW".write(to: dest.appendingPathComponent(".staging-a.json"),
                        atomically: true, encoding: .utf8)
        let items = [
            UpdateData.StagedItem(stage: dest.appendingPathComponent(".staging-a.json"),
                                  final: dest.appendingPathComponent("a.json"),
                                  backup: dest.appendingPathComponent(".bak-a.json")),
            UpdateData.StagedItem(stage: dest.appendingPathComponent(".staging-b.json"),
                                  final: dest.appendingPathComponent("b.json"),
                                  backup: dest.appendingPathComponent(".bak-b.json")),
        ]
        #expect(throws: (any Error).self) {
            try UpdateData.applySwaps(items)
        }
        #expect(try String(contentsOf: dest.appendingPathComponent("a.json"), encoding: .utf8) == "OLD",
                "换位中途失败：已换位的 a 必须回滚到旧内容")
        #expect(try String(contentsOf: dest.appendingPathComponent("b.json"), encoding: .utf8) == "OLD",
                "b 未被换位，保持旧内容")
    }

    /// FAT_MAGIC_64 显式拒绝：MachImage/Injector 不再误判（P3 修复回归；
    /// Patcher 的 slices 是 private，inspect 经 resolveVA 同样会在头检查处
    /// 抛 fat64——由 MachImage 同款门覆盖）。错误类型未 Equatable，用
    /// String(describing:) 比对。
    @Test func fat64MagicRejectedExplicitly() throws {
        let fat64 = Data([0xCA, 0xFE, 0xBA, 0xBF]) + Data(repeating: 0, count: 60)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-fat64-\(UUID().uuidString).bin")
        try fat64.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect {
            _ = try MachImage(file: url, arch: .arm64)
        } throws: { error in
            String(describing: error).contains("FAT_MAGIC_64")
        }
        #expect {
            var d = fat64
            try MachOInjector.insertLoadDylib(data: &d, dylibInstallPath: "@x/y.dylib")
        } throws: { error in
            String(describing: error).contains("FAT_MAGIC_64")
        }
    }

    /// update-data 的旧值口径：只数签名 config.json 本体（安装位优先），
    /// 不合并 config.local.json——否则旧值虚高、显示增量失真（2026-09-19 修正）
    @Test func catalogBuildCountCountsOnlySignedCatalog() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("wxkeep-cnt-\(UUID().uuidString)")
        let userDir = tmp.appendingPathComponent("user")
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        // 安装位目录：2 构建 + 1 个 local 合并构建（不应计入）
        try #" [{"version":"270099","targets":[]},{"version":"270100","targets":[]}] "#
            .write(to: userDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try #" [{"version":"271000","targets":[]}] "#
            .write(to: userDir.appendingPathComponent("config.local.json"), atomically: true, encoding: .utf8)
        #expect(UpdateData.installedCatalogBuildCount(candidates: [
            userDir.appendingPathComponent("config.json"),
        ]) == 2)
        // 安装位无文件 → 回落候选（cwd），仍不合并 local
        let cwd = tmp.appendingPathComponent("cwd")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
        try #" [{"version":"269602","targets":[]},{"version":"269631","targets":[]},{"version":"270090","targets":[]}] "#
            .write(to: cwd.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        #expect(UpdateData.installedCatalogBuildCount(candidates: [
            userDir.appendingPathComponent("config-missing.json"),
            cwd.appendingPathComponent("config.json"),
        ]) == 3)
        // 全无 → nil（不显示对比行）
        #expect(UpdateData.installedCatalogBuildCount(candidates: []) == nil)
        try? FileManager.default.removeItem(at: tmp)
    }

    /// update-data 的 signatures 数据通道：安装位（用户级数据目录）必须在
    /// Signatures.load 搜索序里（与 Config.load 同序）——否则 OTA 下发的
    /// 配方与 verify 规格永远不被消费，brew 用户拿到「新 catalog + 随包冻结
    /// 旧 signatures」的混代数据。隐式发现的 signatures 同步过清单门：
    /// 无清单 = 旧分发（提示后装载）；清单不符 = 拒载；显式路径不做门。
    @Test func signaturesLoadSearchesUserDataDirAndHonorsManifest() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-sigsearch-\(UUID().uuidString)")
        let userDir = tmp.appendingPathComponent("user")
        let exeDir = tmp.appendingPathComponent("bundled/bin")
        let emptyCwd = tmp.appendingPathComponent("empty")
        for d in [userDir, exeDir, emptyCwd] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        func sig(_ name: String) -> String {
            #"{"recipes":{"\#(name)":{"arch":"x86_64","anchor":"imm64:revokems","derive":"padding-boundary","expected":"554889E5","asm":"31C0C3","binary":null}}}"#
        }
        try sig("from_user_dir").write(to: userDir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        try sig("from_bundled").write(to: exeDir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        // verifyCollecting 校验全部受保护文件——装位需 config+signatures 双件齐
        try #" [] "#.write(to: userDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        Config._userDataURLOverride = userDir

        // 1) 安装位优先于随包数据。145 轮 P2 后：装位 signatures 无清单 =
        // manifestMissing 拒载（update-data 四件套必同装，合法 legacy 态不
        // 存在）——先给装位配可验签清单（测试钥临时换入发布钥缝）。
        let goodKey = Curve25519.Signing.PrivateKey()
        var goodFiles: [String: String] = [:]
        for rel in Manifest.protectedFiles {
            goodFiles[rel] = try Manifest.sha256(fileURL: userDir.appendingPathComponent(rel))
        }
        let sigManifest = Manifest.LoadedManifest(schema: 1, generatedAt: "2026-12-02T00:00:00Z",
                                                  files: goodFiles)
        let goodSig = try goodKey.signature(for: Manifest.canonicalData(sigManifest)!)
        let goodObj: [String: Any] = ["schema": 1, "generated_at": "2026-12-02T00:00:00Z",
                                      "files": sigManifest.files]
        try String(data: JSONSerialization.data(withJSONObject: goodObj), encoding: .utf8)!
            .write(to: userDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try goodSig.base64EncodedString()
            .write(to: userDir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        let originalKey = Manifest.releasePublicKeyB64
        Manifest.releasePublicKeyB64 = goodKey.publicKey.rawRepresentation.base64EncodedString()
        defer { Manifest.releasePublicKeyB64 = originalKey }
        let loaded = try Signatures.load(explicit: nil, cwd: emptyCwd.path)
        #expect(loaded.recipes["from_user_dir"] != nil, "安装位的 signatures 必须胜出")
        #expect(loaded.recipes["from_bundled"] == nil)

        // 1b) 装位清单位被拆（rm manifest）→ manifestMissing 拒载（非 legacy）
        try FileManager.default.removeItem(at: userDir.appendingPathComponent("manifest.json"))
        try FileManager.default.removeItem(at: userDir.appendingPathComponent("manifest.sig"))
        var refused = false
        do { _ = try Signatures.load(explicit: nil, cwd: emptyCwd.path) }
        catch let e as Signatures.LoadError {
            if case .manifestMissing = e { refused = true }
        }
        #expect(refused, "装位 signatures 无清单必须 manifestMissing 拒载")

        // 2) 安装位出现清单但签名不符（无关键 = 篡改/不同源）→ 拒载
        let key = Curve25519.Signing.PrivateKey()
        let manifest = Manifest.LoadedManifest(
            schema: 1, generatedAt: "2026-09-23T00:00:00Z",
            files: ["config.json": String(repeating: "0", count: 64),
                    "signatures.json": String(repeating: "1", count: 64)])
        let sigBytes = try key.signature(for: Manifest.canonicalData(manifest)!)
        let obj: [String: Any] = ["schema": 1, "generated_at": "2026-09-23T00:00:00Z",
                                  "files": manifest.files]
        try String(data: JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
            .write(to: userDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try sigBytes.base64EncodedString()
            .write(to: userDir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) {
            _ = try Signatures.load(explicit: nil, cwd: emptyCwd.path)
        }

        // 3) 显式路径是用户自己的选择，不做清单门
        let explicit = try Signatures.load(
            explicit: userDir.appendingPathComponent("signatures.json").path, cwd: emptyCwd.path)
        #expect(explicit.recipes["from_user_dir"] != nil)
    }
}

// MARK: - 102 轮：FetchState 并发聚合（锁内读写，超时路径快照不竞争）

extension UpdateDataTests {
    @Test func fetchStateConcurrentAddsAndSnapshot() {
        let state = UpdateData.FetchState()
        let group = DispatchGroup()
        for i in 0..<200 {
            group.enter()
            DispatchQueue.global().async {
                state.addCompleted("f\(i).json")
                if i % 7 == 0 { state.addFailure("f\(i).json") }
                group.leave()
            }
        }
        group.wait()
        let snap = state.snapshot
        #expect(snap.completed.count == 200, "唯一名全部入集（Set 语义）")
        #expect(snap.failures.count == 29, "0,7,...,196 共 29 条")
    }
}
