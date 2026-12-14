
import Foundation
import Testing
@testable import wxkeep

/// 本地定位文件（config.local.json）设计：签名目录与用户派生数据分信任域。
/// 本地文件固定位于 userDataURL（brew Cellar 用户也可写）；测试用 override 注入。
@Suite(.serialized)
struct ConfigLocalTests {
    @Test func localEntriesMergeIntoSignedCatalog() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 签名目录：269602 一个条目
        let signed = """
        [{"version":"269602","targets":[
          {"identifier":"revoke","binary":"Contents/Resources/wechat.dylib","entries":[
            {"arch":"x86_64","addr":"100","expected":"AAAA","asm":"BBBB"}
          ]}
        ]}]
        """
        try signed.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)

        // 本地定位：新构建 270099 + 同构建新位点
        let local = """
        [{"version":"270099","targets":[
          {"identifier":"revoke","binary":"Contents/Resources/wechat.dylib","entries":[
            {"arch":"x86_64","addr":"200","expected":"CCDD","asm":"EEFF"}
          ]}
        ]},
        {"version":"269602","targets":[
          {"identifier":"revoke","binary":"Contents/Resources/wechat.dylib","entries":[
            {"arch":"x86_64","addr":"100","expected":"AAAA","asm":"BBBB"},
            {"arch":"x86_64","addr":"300","expected":"AABB","asm":"CCDD"}
          ]}
        ]}]
        """
        try local.write(to: dir.appendingPathComponent("config.local.json"), atomically: true, encoding: .utf8)
        // 146 轮 P1-2 后：本地条目只在**隐式**装载时并入（explicit --config
        // = 完全使用那份文件）。cwd 指向该目录即隐式命中（DEBUG 下无清单
        // dev copy 走 legacy 提示放行）。
        let config = try Config.load(
            explicit: nil, cwd: dir.path,
            localOverride: dir.appendingPathComponent("config.local.json"))
        #expect(config.entry(build: "270099") != nil, "本地新构建已并入")
        let v = config.entry(build: "269602")
        #expect(v?.targets.first?.entries.count == 2, "同构建位点去重合并（原1+新1）")
        #expect(config.entry(build: "270099")?.targets.first?.entries.count == 1)
    }

    /// 146 轮 P1-2 回归锁：explicit --config 时 config.local.json 不并入——
    /// 显式指定 = 完全使用那份文件，隐式混入第二数据源是意外来源。
    @Test func localEntriesNotMergedWhenExplicit() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-local-exp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let signed = """
        [{"version":"269602","targets":[
          {"identifier":"revoke","entries":[
            {"arch":"x86_64","addr":"100","expected":"AAAA","asm":"BBBB"}
          ]}
        ]}]
        """
        try signed.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        let local = """
        [{"version":"270099","targets":[
          {"identifier":"revoke","entries":[
            {"arch":"x86_64","addr":"200","expected":"CCDD","asm":"EEFF"}
          ]}
        ]}]
        """
        try local.write(to: dir.appendingPathComponent("config.local.json"), atomically: true, encoding: .utf8)
        let config = try Config.load(
            explicit: dir.appendingPathComponent("config.json").path,
            localOverride: dir.appendingPathComponent("config.local.json"))
        #expect(config.entry(build: "270099") == nil, "显式 --config 不得并入 local 条目")
        #expect(config.versions.count == 1)
    }

    @Test func malformedLocalFileIsRejected() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wxkeep-local-bad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "[]".write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "{broken".write(to: dir.appendingPathComponent("config.local.json"), atomically: true, encoding: .utf8)
        // 146 轮 P1-2 后 local 并入走隐式装载路径（显式不并入 → 不读 local）
        #expect(throws: (any Error).self) {
            _ = try Config.load(
                explicit: nil, cwd: dir.path,
                localOverride: dir.appendingPathComponent("config.local.json"))
        }
    }
}

/// 安全不变量回归：asm 写入跨度不得超过 expected 溯源跨度。
/// expected 门只校验 expected 长度的前缀——asm 更长的条目会覆盖无出处的
/// 尾部字节且 restore 无法回补（catalog 拒载是唯一安全侧）。
extension ConfigLocalTests {
    /// 72·L4 变异测试揭出的缺口（M05）：装载期坏 hex asm 拒绝此前无直接
    /// 测试（Patcher 的 malformedAsm 门是第二层防线，掩盖了第一层）。
    @Test func badHexAsmIsRejectedAtLoad() {
        let bad = """
        [{"version":"999998","targets":[{"identifier":"revoke","entries":[
          {"arch":"x86_64","addr":"100","expected":"554889E5","asm":"ZZGG"}]}]}]
        """
        do {
            _ = try Config(data: Data(bad.utf8), origin: "inline")
            Issue.record("坏 hex asm 必须在装载期被拒")
        } catch let e as Config.LoadError {
            if case .malformed(let detail) = e {
                #expect(detail.contains("bad hex asm"))
            } else {
                Issue.record("应报 malformed(bad hex asm)，实得 \(e)")
            }
        } catch {
            Issue.record("应报 LoadError.malformed，实得 \(error)")
        }
    }

    /// 123 轮 P2-3 回归锁：空 asm 此前经 Data(hex:"")==空 Data 过门 →
    /// prefix(0)==空 恒真 → 条目永远 alreadyPatched（静默 no-op 假成功）。
    @Test func emptyAsmIsRejectedAtLoad() {
        let empty = """
        [{"version":"999997","targets":[{"identifier":"revoke","entries":[
          {"arch":"x86_64","addr":"100","expected":"554889E5","asm":""}]}]}]
        """
        #expect(throws: (any Error).self) {
            _ = try Config(data: Data(empty.utf8), origin: "inline")
        }
    }

    @Test func asmSpanBeyondProvenanceIsRejected() {
        // asm 6B > expected 4B：必须拒载
        let over = """
        [{"version":"900001","targets":[
          {"identifier":"revoke","binary":"x","entries":[
            {"arch":"x86_64","addr":"100","expected":"AABBCCDD","asm":"112233445566"}]}]}]
        """
        #expect(throws: (any Error).self) {
            _ = try Config(data: Data(over.utf8), origin: "inline")
        }
        // 通配 expected 同规（通配不影响字节计数）
        let wild = """
        [{"version":"900002","targets":[
          {"identifier":"revoke","binary":"x","entries":[
            {"arch":"x86_64","addr":"100","expected":"84C00F84????????","asm":"30C0CCDDEEFF00112233"}]}]}]
        """
        #expect(throws: (any Error).self) {
            _ = try Config(data: Data(wild.utf8), origin: "inline")
        }
        // 等长（silent 形态 9B=9B）与短于（守卫形态 2B≤8B）均放行
        let ok = """
        [{"version":"900003","targets":[
          {"identifier":"revoke","binary":"x","entries":[
            {"arch":"x86_64","addr":"100","expected":"554889E553504889FB","asm":"31C0C3909090909090"},
            {"arch":"x86_64","addr":"200","expected":"84C00F84????????","asm":"30C0"}]}]}]
        """
        do { _ = try Config(data: Data(ok.utf8), origin: "inline") }
        catch { Issue.record("等长/短于溯源跨度必须放行: \(error)") }
    }

    /// 目录数据不变量：silent 与 keeptip 共享位点（同构建同 arch 同 addr）上，
    /// keeptip 条目的 expected 必须包含 silent 的 asm（pristine + 已打补丁双态）。
    /// 单 expected 会让 keeptip 在 silent 补丁态上过不了 expected 门——变体切换
    /// 的 dry-run 预览误报「wrong WeChat build」，`--only` 路径无法直接过渡
    /// （2026-09-23 实测 23 构建全是 arm64 cbz 条目缺 silent 翻转字节 82000014；
    /// fzlzjerry 导入的 270090/269628 与全部 x64 normalize 条目本就是双态）。
    /// 锁死目录数据防未来派生轮（derive_build_from_cdn）重新引入单 expected。
    @Test func catalogCrossVariantExpectedIsComplete() throws {
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: here.appendingPathComponent("config.json"))
        let config = try Config(data: data, origin: "repo catalog")
        var gaps: [String] = []
        for version in config.versions {
            guard let revoke = version.targets.first(where: { $0.identifier == "revoke" }),
                  let keeptip = version.targets.first(where: { $0.identifier == "revoke-keeptip" })
            else { continue }
            var revokeBySite: [String: Config.PatchEntry] = [:]
            for e in revoke.entries {
                if let addr = e.addr {
                    revokeBySite["\(e.arch.rawValue):\(addr.lowercased())"] = e
                }
            }
            for entry in keeptip.entries {
                guard let addr = entry.addr, let variants = entry.expected else { continue }
                let key = "\(entry.arch.rawValue):\(addr.lowercased())"
                guard let sibling = revokeBySite[key] else { continue }
                let siblingAsm = sibling.asm.uppercased()
                if !variants.values.contains(where: { $0.uppercased() == siblingAsm }) {
                    gaps.append("\(version.version) \(key)")
                }
            }
        }
        #expect(gaps.isEmpty, "共享位点缺跨变体 expected: \(gaps.joined(separator: ", "))")
    }
}

// MARK: - 144 轮回归锁：sudo-cwd 门收窄

/// 门只拒「字面 cwd 候选」——用户从 ~ 跑 sudo 时，update-data 装到 userData
/// 的正规 config（~/Library/Application Support/wxkeep/config.json）带 ~
/// 前缀但不是 cwd 文件，不得误杀（143 轮实弹误伤：restore 拒载）。
/// userData/exe 侧候选的把关由下一道 Ed25519 清单门承担（本门不越权）。
@Test func sudoCwdGateTargetsLiteralCwdCandidateOnly() {
    let home = "/Users/someone"
    let userDataConfig = home + "/Library/Application Support/wxkeep/config.json"
    // userData 候选：cwd=~ 时带前缀但非字面 cwd 文件 → 放行
    #expect(!Config.sudoCwdRefusal(configPath: userDataConfig, cwd: home))
    // 字面 cwd 文件（root）→ 拒
    #expect(Config.sudoCwdRefusal(configPath: home + "/config.json", cwd: home, euid: 0))
    // 显式指定 → 永不拒（显式即用户自担信任）
    #expect(!Config.sudoCwdRefusal(configPath: home + "/config.json", cwd: home,
                                   explicit: home + "/config.json"))
    // 非 root → 永不拒
    #expect(!Config.sudoCwdRefusal(configPath: home + "/config.json", cwd: home, euid: 501))
    // fileName 参数化（Signatures 同型门）：字面拒 / userData 放
    #expect(Config.sudoCwdRefusal(configPath: home + "/signatures.json", cwd: home,
                                  euid: 0, fileName: "signatures.json"))
    #expect(!Config.sudoCwdRefusal(configPath: userDataConfig, cwd: home,
                                   euid: 0, fileName: "signatures.json"))
}

// MARK: - 150 轮回归锁：chown 收域边界

/// 裸 hasPrefix 会把兄弟目录判成「域内」（userData=…/wxkeep 时
/// …/wxkeepnote/… 带前缀）→ sudo 下对既有目录树 chown -R，违反
/// 「域外既有目录不动」不变量。150 轮抽纯函数后按边界钉死。
@Test func chownDomainExcludesSiblingPrefixes() {
    let user = "/Users/someone/Library/Application Support/wxkeep"
    // 域内既有子树 → 收域内（142/148/149 语义保持）
    #expect(Config.chownDomainCovers(user + "/backups", userDataPath: user,
                                     preExisting: true))
    #expect(Config.chownDomainCovers(user, userDataPath: user, preExisting: true))
    // 本次新建链 → 恒收（域外新建也归我们，149 语义保持）
    #expect(Config.chownDomainCovers("/tmp/x.json", userDataPath: user,
                                     preExisting: false))
    // 兄弟前缀陷阱（本轮修复本体）：wxkeepnote / wxkeepfoo 都不得判域内
    #expect(!Config.chownDomainCovers(
        user + "note/sub", userDataPath: user, preExisting: true))
    #expect(!Config.chownDomainCovers(
        user + "foo/backups", userDataPath: user, preExisting: true))
    // 域外既有目录 → 不动
    #expect(!Config.chownDomainCovers("/tmp/x", userDataPath: user,
                                      preExisting: true))
}
