import Foundation
import Testing
import CryptoKit
@testable import wxkeep

/// 146 轮 P0/P1 回归锁：隐式候选信任边界。
///
/// P0（X-1/D-1/A-1）：隐式发现（非显式 --config/--signatures）的数据文件
/// 只允许两类正当位置——userData 规范位（必有清单）与 exe 侧随包链；其余
/// （cwd、cwd 祖先等用户可写目录）在 RELEASE 下无清单即拒载。DEBUG 以
/// `Config.allowImplicitLegacyWithoutManifest` 开关放行 dev copy，测试以
/// 开关置 false 锁 RELEASE 语义。
@Suite(.serialized)
struct TrustBoundaryTests {
    /// 套件内统一开关翻转（进程级 static，串行套件内无竞态）。
    private static func withStrictMode<T>(_ body: () throws -> T) rethrows -> T {
        let original = Config.allowImplicitLegacyWithoutManifest
        Config.allowImplicitLegacyWithoutManifest = false
        defer { Config.allowImplicitLegacyWithoutManifest = original }
        return try body()
    }

    private static func makeDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-trust-\(tag)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 测试钥签发 fixture manifest（与 UpdateDataTests.signFixture 同构——
    /// 全量受保护文件集 config+signatures）。152 轮：结构性键门（schema==1
    /// + generated_at 在场）入役后 fixture 同步带 generated_at——生产签署
    /// 工具恒写该键，此前的省键形态恰是新门要拦的无效清单。
    static func signFixture(dir: URL, key: Curve25519.Signing.PrivateKey) throws {
        var files: [String: String] = [:]
        for rel in Manifest.protectedFiles {
            let url = dir.appendingPathComponent(rel)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            files[rel] = try Manifest.sha256(fileURL: url)
        }
        let generatedAt = "2026-12-17T00:00:00Z"
        let manifest = Manifest.LoadedManifest(schema: 1, generatedAt: generatedAt, files: files)
        let canonical = try #require(Manifest.canonicalData(manifest))
        let sig = try key.signature(for: canonical)
        let obj: [String: Any] = ["schema": 1, "generated_at": generatedAt, "files": manifest.files]
        let json = String(data: try JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
        try json.write(to: dir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try sig.base64EncodedString().write(to: dir.appendingPathComponent("manifest.sig"), atomically: true, encoding: .utf8)
    }

    private static func swapTestKey(_ key: Curve25519.Signing.PrivateKey) -> String {
        let original = Manifest.releasePublicKeyB64
        Manifest.releasePublicKeyB64 = key.publicKey.rawRepresentation.base64EncodedString()
        return original
    }

    // MARK: - P0 Config

    /// cwd 的无清单 config 在 RELEASE 语义下必须拒载（X-1/D-1 攻击面：
    /// 他人可写目录跑一次 `wxkeep patch` = 任意字节驱动定点写）。
    @Test func unsignedImplicitConfigInCwdIsRefusedUnderStrictMode() throws {
        try Self.withStrictMode {
            let dir = try Self.makeDir("cwd")
            defer { try? FileManager.default.removeItem(at: dir) }
            try "[{\"version\":\"1\",\"targets\":[]}]"
                .write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
            var refused = false
            do { _ = try Config.load(explicit: nil, cwd: dir.path) }
            catch let e as Config.LoadError {
                if case .untrustedImplicit = e { refused = true }
            }
            #expect(refused, "cwd 无清单 config 必须 untrustedImplicit 拒载")
            // 显式 --config 同一文件不受门约束（用户自担信任的设计内形态）。
            let cfg = try Config.load(explicit: dir.appendingPathComponent("config.json").path, cwd: dir.path)
            #expect(cfg.versions.first?.version == "1")
        }
    }

    /// exe 侧链的无清单 config 在 RELEASE 语义下同样拒载（147 补齐 145 轮
    /// 「exe 侧保留 legacy 提示」的半边门——合法 brew 布局 0.2.x 起自带
    /// manifest，无清单 exe 侧只剩旧分发/dev copy）。userData override 置空
    /// 目录：真实机器的 userData 装位在场时它先命中（搜索序在前），测不到
    /// exe 侧分支。
    @Test func unsignedImplicitConfigAtExeSideIsRefusedUnderStrictMode() throws {
        let dir = try Self.makeDir("exe")
        defer { try? FileManager.default.removeItem(at: dir) }
        try "[{\"version\":\"2\",\"targets\":[]}]"
            .write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let emptyCwd = try Self.makeDir("exe-cwd")
        defer { try? FileManager.default.removeItem(at: emptyCwd) }
        let emptyUserData = try Self.makeDir("exe-ud")
        defer { try? FileManager.default.removeItem(at: emptyUserData) }
        Config._userDataURLOverride = emptyUserData
        defer { Config._userDataURLOverride = nil }
        try Self.withStrictMode {
            var refused = false
            do {
                _ = try Config.load(explicit: nil, cwd: emptyCwd.path, exeChain: [dir])
            } catch let e as Config.LoadError {
                if case .untrustedImplicit = e { refused = true }
            }
            #expect(refused, "exe 侧无清单 config 在 RELEASE 语义必须拒载")
        }
        // DEBUG 放行形态（默认开关 true）：同一布局提示后装载。
        let cfg = try Config.load(explicit: nil, cwd: emptyCwd.path, exeChain: [dir])
        #expect(cfg.versions.first?.version == "2")
    }

    /// cwd 放置**带有效清单**的完整数据 = 字节与合法发布态恒等（Ed25519
    /// 不可伪造）→ 装载放行且无攻击面（拷贝无攻击力）。
    @Test func signedImplicitConfigInCwdLoads() throws {
        try Self.withStrictMode {
            let dir = try Self.makeDir("cwd-signed")
            defer { try? FileManager.default.removeItem(at: dir) }
            try "[{\"version\":\"3\",\"targets\":[]}]"
                .write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
            try "{\"recipes\":{}}"
                .write(to: dir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
            let key = Curve25519.Signing.PrivateKey()
            try Self.signFixture(dir: dir, key: key)
            let original = Self.swapTestKey(key)
            defer { Manifest.releasePublicKeyB64 = original }
            let cfg = try Config.load(explicit: nil, cwd: dir.path)
            #expect(cfg.versions.first?.version == "3")
        }
    }

    /// sudo 门按位置分类：cwd 候选（root 语境）拒载——清单在场也拒
    ///（纵深防御：特权写不被可写目录内容供给）。canonicalUserData 在场
    /// 时门先于 local 门（见 configLocalRefusedUnderSudo 的布景说明）。
    @Test func sudoGateRefusesCwdCandidateEvenWhenSigned() throws {
        try Self.withStrictMode {
            let dir = try Self.makeDir("cwd-sudo")
            defer { try? FileManager.default.removeItem(at: dir) }
            try "[{\"version\":\"4\",\"targets\":[]}]"
                .write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
            try "{\"recipes\":{}}"
                .write(to: dir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
            let key = Curve25519.Signing.PrivateKey()
            try Self.signFixture(dir: dir, key: key)
            let original = Self.swapTestKey(key)
            defer { Manifest.releasePublicKeyB64 = original }
            var refused = false
            do { _ = try Config.load(explicit: nil, cwd: dir.path, euid: 0) }
            catch let e as Config.LoadError {
                if case .refusedSudoCwd = e { refused = true }
            }
            #expect(refused, "sudo 下 cwd 候选必须拒载（清单在场也不例外）")
            // 非 root 同一目录装载放行（上一测试的正对照）。
            _ = try Config.load(explicit: nil, cwd: dir.path, euid: 501)
        }
    }

    /// sudo 门放行 canonicalUserData（145 轮收窄语义保持）：cwd=~ 的正规
    /// update-data 装位不被误杀。
    @Test func sudoGateAllowsCanonicalUserData() throws {
        let dir = try Self.makeDir("ud-sudo")
        defer { try? FileManager.default.removeItem(at: dir) }
        try "[{\"version\":\"5\",\"targets\":[]}]"
            .write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "{\"recipes\":{}}"
            .write(to: dir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        let key = Curve25519.Signing.PrivateKey()
        try Self.signFixture(dir: dir, key: key)
        let original = Self.swapTestKey(key)
        defer { Manifest.releasePublicKeyB64 = original }
        Config._userDataURLOverride = dir
        defer { Config._userDataURLOverride = nil }
        let emptyCwd = try Self.makeDir("ud-sudo-cwd")
        defer { try? FileManager.default.removeItem(at: emptyCwd) }
        let cfg = try Config.load(explicit: nil, cwd: emptyCwd.path, euid: 0)
        #expect(cfg.versions.first?.version == "5")
    }

    // MARK: - P0 Signatures 同型门

    @Test func unsignedImplicitSignaturesInCwdIsRefusedUnderStrictMode() throws {
        try Self.withStrictMode {
            let dir = try Self.makeDir("cwd-sig")
            defer { try? FileManager.default.removeItem(at: dir) }
            try "{\"recipes\":{}}"
                .write(to: dir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
            var refused = false
            do { _ = try Signatures.load(explicit: nil, cwd: dir.path, exeChain: []) }
            catch let e as Signatures.LoadError {
                if case .untrustedImplicit = e { refused = true }
            }
            #expect(refused)
            // sudo 同拒。
            var sudoRefused = false
            do { _ = try Signatures.load(explicit: nil, cwd: dir.path, euid: 0, exeChain: []) }
            catch let e as Signatures.LoadError {
                if case .refusedSudoCwd = e { sudoRefused = true }
            }
            #expect(sudoRefused)
        }
    }

    // MARK: - P1-2 config.local 的 sudo 门

    /// sudo 语境 config.local 拒载。布景：装位（canonicalUserData）持可验签
    /// 清单（先过 sudo 门与清单门），cwd 留空——若 cwd 有 config，sudo 门
    /// 会先以 refusedSudoCwd 拒（另一测试已锁），测不到 local 门。
    @Test func configLocalRefusedUnderSudo() throws {
        let userDir = try Self.makeDir("local-sudo-ud")
        defer { try? FileManager.default.removeItem(at: userDir) }
        try "[{\"version\":\"6\",\"targets\":[]}]"
            .write(to: userDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "{\"recipes\":{}}"
            .write(to: userDir.appendingPathComponent("signatures.json"), atomically: true, encoding: .utf8)
        let key = Curve25519.Signing.PrivateKey()
        try Self.signFixture(dir: userDir, key: key)
        let original = Self.swapTestKey(key)
        defer { Manifest.releasePublicKeyB64 = original }
        let localDir = try Self.makeDir("local-sudo-local")
        defer { try? FileManager.default.removeItem(at: localDir) }
        try "[{\"version\":\"7\",\"targets\":[]}]"
            .write(to: localDir.appendingPathComponent("config.local.json"), atomically: true, encoding: .utf8)
        let emptyCwd = try Self.makeDir("local-sudo-cwd")
        defer { try? FileManager.default.removeItem(at: emptyCwd) }
        Config._userDataURLOverride = userDir
        defer { Config._userDataURLOverride = nil }
        var refused = false
        do {
            _ = try Config.load(explicit: nil, cwd: emptyCwd.path,
                                localOverride: localDir.appendingPathComponent("config.local.json"),
                                euid: 0)
        } catch let e as Config.LoadError {
            if case .localRefusedUnderSudo = e { refused = true }
        }
        #expect(refused, "sudo 语境不得并入无签名 config.local.json")
        // 非 root 同形态正常并入（既有设计）。
        let cfg = try Config.load(explicit: nil, cwd: emptyCwd.path,
                                  localOverride: localDir.appendingPathComponent("config.local.json"),
                                  euid: 501)
        #expect(cfg.entry(build: "7") != nil)
    }
}

/// 146 轮 P1-1 回归锁：ExecutablePath 覆盖全部调用形态。
@Suite(.serialized)
struct ExecutablePathTests {
    @Test func bareArgv0ResolvesViaPATH() throws {
        let bin = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-pathbin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        let exe = bin.appendingPathComponent("wxkeep")
        try Data().write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let resolved = ExecutablePath.resolve(
            argv0: "wxkeep", envPATH: "/nonexistent:" + bin.path, kernelPath: nil)
        let expected = URL(fileURLWithPath: exe.path).resolvingSymlinksInPath().path
        #expect(resolved == expected, "裸名 argv[0] 按 PATH 查找解析，实得 \(resolved)")
    }

    @Test func bareArgv0SkipsDirectoriesInPATH() throws {
        let resolved = ExecutablePath.resolve(
            argv0: "no-such-binary-xyz", envPATH: "/tmp:/nonexistent", kernelPath: nil)
        // PATH 无命中 → 回落 argv[0] 原样（与旧行为兼容；Bundle.main 兜底
        // 在测试进程返回 runner 路径，故这里允许二者之一）。
        let runner = Bundle.main.executableURL?.path
        #expect(resolved == "no-such-binary-xyz" || resolved == runner)
    }

    @Test func absoluteArgv0IsSymlinkResolved() throws {
        let bin = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-abslink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        let target = bin.appendingPathComponent("real")
        try Data().write(to: target)
        let link = bin.appendingPathComponent("link")
        try? FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
        let resolved = ExecutablePath.resolve(argv0: link.path, envPATH: nil, kernelPath: nil)
        let expected = URL(fileURLWithPath: target.path).resolvingSymlinksInPath().path
        #expect(resolved == expected, "绝对 argv[0] 解析符号链接，实得 \(resolved)")
    }

    @Test func relativeArgv0WithSlashJoinsCwd() throws {
        let cwd = FileManager.default.currentDirectoryPath
        let resolved = ExecutablePath.resolve(argv0: "./no-such-xyz", envPATH: nil, kernelPath: nil)
        #expect(resolved == cwd + "/no-such-xyz", "带 / 的相对 argv[0] 按 cwd 展开，实得 \(resolved)")
    }

    @Test func pathLookupRequiresExecutableRegularFile() throws {
        let bin = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-nonexec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bin) }
        // 同名目录在场（无同名可执行文件）：不得命中目录。
        let resolved = ExecutablePath.resolve(argv0: "wxkeep", envPATH: bin.path, kernelPath: nil,
                                              executableRegularFile: { _ in false })
        let runner = Bundle.main.executableURL?.path
        #expect(resolved == "wxkeep" || resolved == runner)
    }
}

/// 146 轮 P1-2 回归锁：ExpectedPattern 全通配拒载（任意字节过门 = 隔离
/// 不变量被掏空）。
@Suite struct FullyWildcardExpectedTests {
    @Test func fullyWildcardPatternsAreRejected() {
        #expect(ExpectedPattern(spec: "????") == nil, "全 `?` 拒")
        #expect(ExpectedPattern(spec: "????????????") == nil, "全 `?` 12 nibble 拒")
        #expect(ExpectedPattern(spec: "??????????") == nil, "全 `?` 10 nibble 拒")
        #expect(ExpectedPattern(spec: "????????:mask00") == nil, "mask 全零 = 全通配拒")
        #expect(ExpectedPattern(spec: "????") == nil)
    }

    @Test func partiallyConcretePatternsAreAccepted() {
        #expect(ExpectedPattern(spec: "84C00F84????????") != nil, "既有 x64 守卫形态（通配尾部）")
        #expect(ExpectedPattern(spec: "????FF") != nil, "末字节具象 = 有锚点")
        // 语义注：mask 只作用于**具象** nibble（matches：nibble 为 `?` 即
        // don't-care，与 mask 无关）——全 `?` 体 + 任何 mask = 全通配，拒。
        #expect(ExpectedPattern(spec: "????????:maskF0") == nil)
        // mask 收窄具象 nibble 后仍有锚点 = 放行（FF:maskF0 = 只看高 nibble）。
        #expect(ExpectedPattern(spec: "FF??00??:maskF00F") != nil, "mask 后仍有具象 nibble")
        #expect(ExpectedPattern(spec: "554889E5") != nil, "全具象")
    }
}
